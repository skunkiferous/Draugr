# Open the Forge desktop in a VNC viewer.
#
# lib/forge/vm.ps1 -Mode screen starts this script in a separate process.
# The command can return while the viewer runs. This script logs failures
# and closes the temporary SSH forward when the viewer closes.
#
# The Forge VM uses networkMode=0. The viewer reaches the guest TCP port
# through the AppSandbox SSH relay over Hyper-V sockets.
#
# Use VNC for GPU-PV VMs. In tests on AppSandbox 0.1.4 and 0.1.8, open_display
# returned 200, then crashed the daemon and stopped the VM about 30 s later.
# See docs/FORGE.md for gpuMode=1.
#
# This temporary forward uses the admin key. The permanent tunnel key
# keeps its separate list of allowed forwards.
param(
    [string]$Vm        = '',
    [string]$AdminKey  = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    [int]   $LocalPort = 15900,
    [int]   $GuestPort = 5900,
    [string]$Viewer    = '',
    [switch]$KeepForward,
    [string]$LogFile   = "$env:LOCALAPPDATA\Draugr\forge-screen.log",
    [int]   $MaxLogKb  = 256
)

# No [Parameter()] attribute. One makes this cmdlet-bound, and then
# $PSScriptRoot is empty while PowerShell evaluates the defaults. A Mandatory
# parameter also PROMPTS. A hidden, detached process that prompts hangs forever,
# and nothing shows why.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$dir = Split-Path $LogFile -Parent
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
function Write-Log([string]$msg) {
    if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt ($MaxLogKb * 1KB))) {
        Move-Item $LogFile "$LogFile.1" -Force
    }
    Add-Content -Path $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg)
}

if (-not $Vm) { Write-Log 'screen: -Vm is required'; exit 2 }
Write-Log "opening the desktop for VM '$Vm' (pid $PID)"

if (-not (Test-Path $AdminKey)) { Write-Log "admin SSH key not found at $AdminKey"; exit 13 }

# The relay port comes from the daemon, not from vms.cfg. That file has no
# documentation, and a test showed it was old (it said 57351, but the guest was
# on 54501).
$hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
if (-not (Test-Path $hostJson)) { Write-Log 'the AppSandbox daemon is not running'; exit 10 }
try {
    $h = Get-Content $hostJson -Raw | ConvertFrom-Json
    $si = Invoke-RestMethod -Uri "$($h.endpoint)/v1/vms/$Vm/sshInfo" -TimeoutSec 20 `
              -Headers @{ Authorization = "Bearer $($h.token)" }
} catch {
    Write-Log "the daemon did not tell which port serves '$Vm': $($_.Exception.Message)"
    exit 10
}
if (-not $si.port) { Write-Log "the daemon reports no ssh port for '$Vm'"; exit 11 }
$user = if ($si.user) { $si.user } else { 'forge' }

function Test-TcpPort([int]$Port) {
    $c = New-Object Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $Port); return $true }
    catch { return $false }
    finally { $c.Dispose() }
}

if (Test-TcpPort $LocalPort) {
    Write-Log "127.0.0.1:$LocalPort is already in use. Close the other viewer or choose a free port with -LocalPort."
    exit 12
}

# A LOCAL LISTENER PROVES NOTHING. ssh -L opens it, and does not wait for an
# answer from the far side. Thus a guest with no screen server looks the same as
# a working one, until the viewer gets an instant disconnect. A test showed
# this, after the VM moved to a base older than the VNC install. The result is
# 'alive' for a greeting from the guest end. Returns 'refused' on an immediate
# EOF, which is ssh that closes the channel because nothing listened. Returns
# 'unknown' on a timeout, because in a protocol where the client speaks first,
# the server can stay silent.
$script:Greeting = ''
function Test-ForwardReachesGuest([int]$Port) {
    $c = New-Object Net.Sockets.TcpClient
    try {
        $c.Connect('127.0.0.1', $Port)
        $s = $c.GetStream()
        # Tested through this relay: a live server greets in 0.50 s, and a
        # refused forward gets EOF at 2.01 s. 6 s is more than enough. It costs
        # the healthy path nothing, because it returns at the first bytes.
        $s.ReadTimeout = 6000
        $buf = New-Object byte[] 16
        try {
            $n = $s.Read($buf, 0, 16)
            if ($n -gt 0) {
                $script:Greeting = ([Text.Encoding]::ASCII.GetString($buf, 0, $n) -replace '[^\x20-\x7e]', '').Trim()
                return 'alive'
            }
            return 'refused'
        } catch [IO.IOException] { return 'unknown' }
    } catch { return 'refused' }
    finally { $c.Dispose() }
}

$errLog = Join-Path $env:TEMP "draugr-screen-ssh-$PID.log"
# ONE QUOTED STRING, NOT AN ARRAY. Start-Process -ArgumentList joins an array
# with spaces, and does NOT quote the parts. Thus a key under "C:\Users\First
# Last\" splits in two, and ssh reads the rest as a hostname ("hostname contains
# invalid characters"). The profile on this host has a space in it, so this is a
# real case.
$sshArgs = @(
    '-N', '-i', "`"$AdminKey`"", '-p', $si.port,
    '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes',
    '-o', 'StrictHostKeyChecking=accept-new',
    # The key belongs to the VM, not to a port that guests use in turn.
    # docs/FORGE.md.
    '-o', "HostKeyAlias=draugr-$Vm",
    '-o', 'ExitOnForwardFailure=yes',
    '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=3',
    '-L', "127.0.0.1:${LocalPort}:127.0.0.1:${GuestPort}",
    "$user@127.0.0.1"
) -join ' '
Write-Log "forwarding 127.0.0.1:$LocalPort -> guest 127.0.0.1:$GuestPort over relay port $($si.port)"
$ssh = Start-Process -FilePath 'ssh.exe' -ArgumentList $sshArgs -PassThru `
    -WindowStyle Hidden -RedirectStandardError $errLog

try {
    $t0 = Get-Date
    while (-not (Test-TcpPort $LocalPort) -and ((Get-Date) - $t0).TotalSeconds -lt 25) {
        Start-Sleep -Milliseconds 400
    }
    if (-not (Test-TcpPort $LocalPort)) {
        $why = '(nothing)'
        if (Test-Path $errLog) { $t = (Get-Content $errLog -Raw).Trim(); if ($t) { $why = $t } }
        # "Permission denied" is a DIFFERENT failure from "connected, but
        # nothing listens". A mix of the two once made a wrong key look like a
        # missing screen server.
        if ($why -match 'Permission denied') {
            Write-Log "the guest REFUSED ssh, so no forward was tried: $why"
            Write-Log "  That is AUTHENTICATION, not the screen server. The screen server can be fine."
            Write-Log "  The key offered was $AdminKey"
            Write-Log "  Ask the guest which keys it accepts:  dr-forge exec type C:\ProgramData\ssh\administrators_authorized_keys"
            exit 13
        }
        Write-Log "SSH could not open the forward. SSH reported: $why"
        exit 12
    }

    switch (Test-ForwardReachesGuest $LocalPort) {
        'alive'   { Write-Log "the guest answered: $script:Greeting" }
        'refused' {
            Write-Log "the forward is open here, but NOTHING IS LISTENING on 127.0.0.1:$GuestPort inside the guest."
            Write-Log '  The viewer only disconnects. Usually, the guest is older than the screen'
            Write-Log '  server: a restore, or a move to an older base. Make sure with:'
            Write-Log "    dr-forge exec Get-Service tvnserver"
            Write-Log '  If the guest has none, install it. That takes a minute, and needs only the'
            Write-Log '  admin key (it is phase 10 of a provisioning run):'
            Write-Log '    powershell -ExecutionPolicy Bypass -File .\lib\forge\screen-access.ps1 -Vm <vm> -AdminKey <key>'
            exit 12
        }
        default   { Write-Log 'The guest did not send a greeting. Some protocols wait for the client to speak first.' }
    }

    if (-not $Viewer) {
        $Viewer = @(
            "$env:ProgramFiles\TightVNC\tvnviewer.exe",
            "${env:ProgramFiles(x86)}\TightVNC\tvnviewer.exe",
            "$env:ProgramFiles\TigerVNC\vncviewer.exe",
            "$env:ProgramFiles\uvnc bvba\UltraVNC\vncviewer.exe"
        ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if (-not $Viewer) {
        Write-Log 'no VNC viewer on this host. Install one (the TightVNC installer has both'
        Write-Log "  halves), or give -Viewer. The forward stays up, so each viewer that points"
        Write-Log "  to 127.0.0.1:$LocalPort works."
        # Only in this case, the forward STAYS UP on purpose. It works, and the
        # missing part is on this side. A close of the forward removes the half
        # that works.
        $KeepForward = $true
        exit 14
    }

    Write-Log "viewer: $Viewer"
    if ($Viewer -eq 'mstsc') {
        Start-Process mstsc -ArgumentList "/v:127.0.0.1:$LocalPort" -Wait
    } else {
        # TightVNC and TigerVNC take host::port for a non-default port.
        Start-Process -FilePath $Viewer -ArgumentList "127.0.0.1::$LocalPort" -Wait
    }
    Write-Log 'viewer closed'
}
finally {
    if ($KeepForward) {
        Write-Log "the forward is still up on 127.0.0.1:$LocalPort (ssh pid $($ssh.Id))"
    } else {
        if ($ssh -and -not $ssh.HasExited) { $ssh.Kill() }
        Write-Log 'forward closed'
    }
    Remove-Item $errLog -Force -ErrorAction SilentlyContinue
    # The VM continues to run, on purpose. A look at the screen must change
    # nothing, and the agent keeps the API all the time.
}
