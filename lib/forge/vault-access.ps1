# vault-access.ps1: set up the Forge guest to connect to gateway shares.
#
# Run on the Windows host. provision.ps1 calls it through the vault phase.
#
# The script uses admin SSH to copy the mapper and password into
# %ProgramData%\draugr-vault. Only SYSTEM and Administrators should read
# the password in the guest. The gateway uses it for the read-only
# vault and the writable scratch share.
#
# The Windows SMB client connects to port 445. Stop and disable the
# guest's SMB server, LanmanServer, so the SSH tunnel can use that port.
# In a test, srv2 and srvnet kept the port until the guest restarted.
#
# Create a password once on the Windows host:
#   $b = New-Object byte[] 18
#   [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
#   [IO.File]::WriteAllText("$env:USERPROFILE\.ssh\draugr_vault_smb.pass",
#                           ([Convert]::ToBase64String($b) -replace '[/+=]',''))
#
# The gateway hook reads the same password after a rebuild. If the
# gateway has no vault directory, it serves no shares. provision.ps1
# checks the pinned vault port before setting up the guest.
#
#   powershell -ExecutionPolicy Bypass -File .\lib\forge\vault-access.ps1 -Vm UE5-Test -User <guest user> -AdminKey <path>
param([Parameter(Mandatory)][string]$Vm,
      [Parameter(Mandatory)][string]$User,
      [Parameter(Mandatory)][string]$AdminKey,
      # Use the caller's port when available. Otherwise read vms.cfg.
      [int]$SshPort = 0,
      [string]$PassFile = "$env:USERPROFILE\.ssh\draugr_vault_smb.pass",
      [switch]$SkipReboot)

$ErrorActionPreference = 'Stop'

# Load Get-GuestMkdirCommand for the remote mkdir below.
. (Join-Path $PSScriptRoot 'guestexec.ps1')

foreach ($f in $PassFile, $AdminKey) {
    if (-not (Test-Path $f)) { throw "Cannot find $f." }
}

# Read one port without using the layer writer's exit handling.
# Reset the VM record at every section so settings from another block
# cannot be counted as part of this VM.
function Get-SshPort([string]$Name) {
    $vm = $null
    foreach ($line in Get-Content "$env:ProgramData\AppSandbox\vms.cfg") {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            $vm = if ($Matches[1] -eq 'VM') { @{} } else { $null }
        } elseif ($null -ne $vm -and $line -match '^(\w+)=(.*)$') {
            $vm[$Matches[1]] = $Matches[2].Trim()
            if ($vm.Name -eq $Name -and $vm.SshPort) { return [int]$vm.SshPort }
        }
    }
}

$port = if ($SshPort) { $SshPort } else { Get-SshPort $Vm }
if (-not $port) { throw "Cannot find SshPort for VM '$Vm' in vms.cfg." }

# Use a host key alias for the VM, since relay ports can change.
$opts = @('-o', 'StrictHostKeyChecking=accept-new', '-o', "HostKeyAlias=draugr-$Vm",
          '-o', 'BatchMode=yes')
$dest = 'C:/ProgramData/draugr-vault'

$destWin = $dest -replace '/', '\'

# Use Get-GuestMkdirCommand for this fixed path. The quoted path lost its
# backslashes between WSL, powershell.exe and ssh.exe. The old exit 0 hid
# the mkdir failure. The copies then failed with "No such file or
# directory".
& ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" (Get-GuestMkdirCommand $destWin)
if ($LASTEXITCODE -ne 0) {
    throw "Could not create $destWin in the guest (ssh $LASTEXITCODE)."
}

# Restrict the directory before copying the password. The new file inherits
# these permissions even if a later step fails.
#
# Grant access to $User as well as Administrators and SYSTEM. A
# nonadministrator can create a directory under ProgramData but cannot write
# to one restricted to administrators. The same account runs mount-vault.ps1
# and must read the password.
& ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" `
    "powershell -NoProfile -Command `"icacls $dest /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' /grant '*S-1-5-18:(OI)(CI)F' /grant '${User}:(OI)(CI)F'`""
if ($LASTEXITCODE -ne 0) {
    throw "Could not restrict access to $destWin in the guest (icacls $LASTEXITCODE)."
}

& scp.exe -i $AdminKey -P $port @opts $PassFile "${User}@127.0.0.1:$dest/smb.pass"
if ($LASTEXITCODE -ne 0) {
    throw "Could not copy the share password into $destWin (scp $LASTEXITCODE)."
}

# If a later step fails, remove the password from the guest.
try {
    # Set permissions on the file as well as the directory.
    & ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" `
        "powershell -NoProfile -Command `"icacls $dest/smb.pass /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F'`""
    if ($LASTEXITCODE -ne 0) {
        throw "Could not restrict access to the share password (icacls $LASTEXITCODE)."
    }

    # Read back the access list. Reject entries for broad groups. This test
    # does not audit every permission.
    $acl = & ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" `
        "powershell -NoProfile -Command `"icacls $dest/smb.pass`""
    if ($LASTEXITCODE -ne 0) {
        throw "Could not read back the access list of the share password (icacls $LASTEXITCODE)."
    }
    if ("$acl" -match '(?i)(Everyone|\\Users:|Authenticated Users|\\Everyone)') {
        throw "The share password is still readable by other accounts in the guest. icacls reported: $acl"
    }

    & scp.exe -i $AdminKey -P $port @opts (Join-Path $PSScriptRoot 'guest\mount-vault.ps1') `
        "${User}@127.0.0.1:$dest/mount-vault.ps1"
    if ($LASTEXITCODE -ne 0) {
        throw "Could not copy mount-vault.ps1 into $destWin (scp $LASTEXITCODE)."
    }
} catch {
    # Use the same unquoted path as mkdir above.
    & ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" `
        "cmd /c del /f /q $destWin\smb.pass"
    throw
}

& ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" `
    "powershell -NoProfile -Command `"Stop-Service LanmanServer -Force; Set-Service LanmanServer -StartupType Disabled`""

# Read EnableLinkedConnections while the guest still runs. After the
# reboot starts, a failed SSH call can leave the value unknown.
# Capture stderr without a terminating PowerShell error.
$elcQuery = "powershell -NoProfile -Command `"(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name EnableLinkedConnections -ErrorAction SilentlyContinue).EnableLinkedConnections`""
$elc = ''
$eapWas = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $elc = (& ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" $elcQuery 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { $elc = '' }
} catch { $elc = '' } finally { $ErrorActionPreference = $eapWas }

Write-Host ""
if ($SkipReboot) {
    Write-Host "The guest must restart before the SMB server releases port 445."
} else {
    Write-Host "Restarting the guest to release SMB port 445."
    # SSH can write to stderr when the guest disconnects for restart.
    # Let that disconnect finish without a terminating error.
    $eapWas = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & ssh.exe -i $AdminKey -p $port @opts "$User@127.0.0.1" "shutdown /r /t 0" 2>&1 | Out-Null }
    finally { $ErrorActionPreference = $eapWas }
    Write-Host "  The tunnel reconnects when SSH answers again."
    Write-Host "  The restart also applies the EnableLinkedConnections setting."
}

Write-Host ""
Write-Host "After restart, run the mapper in the Windows logon that needs the shares. Use the desktop for Explorer."
Write-Host "  powershell -ExecutionPolicy Bypass -File $($dest -replace '/','\')\mount-vault.ps1"
if (-not $elc) {
    Write-Host ""
    Write-Host "  Draugr could not read EnableLinkedConnections from the guest." -ForegroundColor Yellow
    Write-Host "  Draugr could not tell whether Explorer can see the mapped drives." -ForegroundColor Yellow
    Write-Host "  install-guest-base.ps1 sets the value." -ForegroundColor Yellow
    Write-Host "  If the drive is missing, run this check in the guest." -ForegroundColor Yellow
    Write-Host "    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' ``" -ForegroundColor Yellow
    Write-Host "      -Name EnableLinkedConnections" -ForegroundColor Yellow
} elseif ($elc -ne '1') {
    Write-Host ""
    Write-Host "  EnableLinkedConnections is '$elc'. Explorer needs 1 to share these drive letters." -ForegroundColor Yellow
    Write-Host "  Run the mapper as an administrator so it can read the password." -ForegroundColor Yellow
    Write-Host "  To share the drives with Explorer in the same logon, set" -ForegroundColor Yellow
    Write-Host "  EnableLinkedConnections to 1 in the guest and restart Windows." -ForegroundColor Yellow
    Write-Host "  install-guest-base.ps1 uses this command." -ForegroundColor Yellow
    Write-Host "    New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' ``" -ForegroundColor Yellow
    Write-Host "      -Name EnableLinkedConnections -PropertyType DWord -Value 1 -Force" -ForegroundColor Yellow
}
