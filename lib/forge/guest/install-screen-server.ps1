# install-screen-server.ps1: install TightVNC in the Forge guest.
#
# screen-access.ps1 copies this script, the MSI, and the password to
# %ProgramData%\draugr-screen and runs the script in the guest.
#
# TightVNC shares the console desktop that the agent uses for UI
# Automation. Windows Home has no RDP server. A test found that
# changing fDenyTSConnections could not add a listener.
#
# Bind TightVNC to loopback so it only accepts connections through
# the guest's SSH forward. VNC uses at most eight password characters.
# Access relies on the SSH key.
param(
    [string]$Dir      = 'C:\ProgramData\draugr-screen',
    [string]$Msi      = '',
    [string]$PassFile = ''
)

$ErrorActionPreference = 'Stop'
if (-not $Msi)      { $Msi      = Join-Path $Dir 'tightvnc-setup.msi' }
if (-not $PassFile) { $PassFile = Join-Path $Dir 'vnc.pass' }
foreach ($f in $Msi, $PassFile) { if (-not (Test-Path $f)) { throw "Cannot find $f." } }

$pw = (Get-Content $PassFile -Raw).Trim()
if (-not $pw) { throw "The password file at $PassFile is empty." }

$log = Join-Path $Dir 'install.log'
$props = @(
    'ADDLOCAL=Server',
    'SET_USEVNCAUTHENTICATION=1', 'VALUE_OF_USEVNCAUTHENTICATION=1',
    'SET_PASSWORD=1',             "VALUE_OF_PASSWORD=$pw",
    'SET_ALLOWLOOPBACK=1',        'VALUE_OF_ALLOWLOOPBACK=1',
    'SET_LOOPBACKONLY=1',         'VALUE_OF_LOOPBACKONLY=1',
    'SET_ACCEPTHTTPCONNECTIONS=1','VALUE_OF_ACCEPTHTTPCONNECTIONS=0',
    'SET_ENABLEFILETRANSFERS=1',  'VALUE_OF_ENABLEFILETRANSFERS=0',
    'SET_RUNCONTROLINTERFACE=1',  'VALUE_OF_RUNCONTROLINTERFACE=1'
)
Write-Host 'Installing the TightVNC server.'
$p = Start-Process msiexec.exe -Wait -PassThru -ArgumentList (
    @('/i', "`"$Msi`"", '/quiet', '/norestart', '/l*v', "`"$log`"") + $props)
if ($p.ExitCode -ne 0) { throw "msiexec returned status $($p.ExitCode). Check $log." }

# Check the registry because the service reads those values.
$key = 'HKLM:\SOFTWARE\TightVNC\Server'
$want = @{ AllowLoopback = 1; LoopbackOnly = 1; AcceptHttpConnections = 0
           UseVncAuthentication = 1; AcceptRfbConnections = 1 }
foreach ($k in $want.Keys) {
    $have = (Get-ItemProperty $key -Name $k -ErrorAction SilentlyContinue).$k
    if ($have -ne $want[$k]) {
        Write-Host "  Setting $k from $have to $($want[$k])."
        New-ItemProperty $key -Name $k -Value $want[$k] -PropertyType DWord -Force | Out-Null
        $restart = $true
    }
}
$hasPw = (Get-ItemProperty $key -Name Password -ErrorAction SilentlyContinue).Password
if (-not $hasPw) { throw 'The MSI did not save a password. Setup stopped before starting the service.' }

Set-Service tvnserver -StartupType Automatic
if ($restart) { Restart-Service tvnserver } else { Start-Service tvnserver -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 3

Write-Host ''
Write-Host 'TightVNC settings'
Get-Service tvnserver | Select-Object Name, Status, StartType | Format-Table -AutoSize
foreach ($k in ($want.Keys | Sort-Object)) {
    "  {0,-22} {1}" -f $k, (Get-ItemProperty $key -Name $k -ErrorAction SilentlyContinue).$k
}
"  {0,-22} {1}" -f 'Password', $(if ($hasPw) { 'set' } else { 'MISSING' })
Write-Host ''
Write-Host 'Listeners on ports 5900 and 5800'
$l = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
     Where-Object { $_.LocalPort -in 5900, 5800 }
if ($l) { $l | ForEach-Object { "  $($_.LocalAddress):$($_.LocalPort)" } } else { '  none' }

# Remove the installer and password file after configuring the service.
Remove-Item $PassFile -Force -ErrorAction SilentlyContinue
Remove-Item $Msi -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host 'Guest setup finished.'
