# mount-vault.ps1: connect to the gateway shares from the Forge VM.
#
# The SSH tunnel forwards the gateway's SMB port to guest loopback.
# Windows connects with its built-in SMB client.
#
#   \\127.0.0.1\vault     Fab assets, read-only
#   \\127.0.0.1\scratch   scratch files, writable
#
# The mound mounts the vault read-only. The kernel blocks writes, and
# Samba also marks the share read-only. A test listed 1,516 folders in
# 0.6 seconds and copied an asset at 46.7 MB/s. A denied delete reported
# an error. The earlier sshfs setup had reported success.
#
# Run this in the logon that needs the shares. Use the desktop for
# Explorer or the current SSH logon for agent commands. A new SSH
# logon needs a new SMB connection. cmdkey cannot save it in session 0.
#
#   powershell -ExecutionPolicy Bypass -File .\mount-vault.ps1              map V: (vault) and S: (scratch)
#   powershell -ExecutionPolicy Bypass -File .\mount-vault.ps1 -Unmap       remove the mappings
param([string]$VaultDrive = 'V',
      [string]$ScratchDrive = 'S',
      [string]$Server = '127.0.0.1',
      [string]$User = 'agent',
      [string]$PassFile = "$env:ProgramData\draugr-vault\smb.pass",
      [switch]$Unmap)

$ErrorActionPreference = 'Stop'

if ($Unmap) {
    foreach ($d in $VaultDrive, $ScratchDrive) {
        Get-PSDrive -Name $d -ErrorAction SilentlyContinue | Remove-PSDrive -Force -ErrorAction SilentlyContinue
        # net use writes an error to stderr if the drive is absent.
        # Let both deletions run even if a drive is already unmapped.
        # PowerShell 5.1 can turn redirected native stderr into a
        # terminating error while ErrorActionPreference is Stop.
        $old = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { & net use "${d}:" /delete /y 2>&1 | Out-Null }
        finally { $ErrorActionPreference = $old }
    }
    Write-Host "Unmap finished for this logon."
    return
}

if (-not (Test-Path $PassFile)) {
    throw ("Cannot find the SMB password file at $PassFile. " +
           "Run dr-layer provision <vm> from the host, or run lib/forge/vault-access.ps1.")
}

# Each logon has its own drive mappings. A successful map through SSH
# did not make V: available in the desktop's Explorer in a test.
# EnableLinkedConnections cannot share drives across logons.
if ((Get-Process -Id $PID).SessionId -eq 0) {
    Write-Host ('Use the SMB shares from this SSH or service logon. ' +
        'For Explorer, run the mapper in the interactive desktop logon.')
}
# Within one logon, a mapping made at one elevation level can be
# invisible to the other. The password file requires administrator
# access. install-guest-base.ps1 sets EnableLinkedConnections to share
# mapped drives across elevation levels. Older guests may need it
# set before a reboot.
$elc = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
        -Name EnableLinkedConnections -ErrorAction SilentlyContinue).EnableLinkedConnections
if ($elc -ne 1) {
    Write-Warning ('EnableLinkedConnections is off. These drives are visible only at this elevation level. ' +
        'To share them with Explorer in this logon, run the command below and restart Windows.' + "`n" +
        "    New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' " +
        "-Name EnableLinkedConnections -PropertyType DWord -Value 1 -Force")
}

# Read the password into this process so it stays out of the command line.
$secret = ConvertTo-SecureString (Get-Content $PassFile -Raw).Trim() -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential($User, $secret)

foreach ($m in @(@{ d = $VaultDrive; share = 'vault' }, @{ d = $ScratchDrive; share = 'scratch' })) {
    $drive = $m.d
    if (Get-PSDrive -Name $drive -ErrorAction SilentlyContinue) {
        Write-Host "${drive}: already mapped"
        continue
    }
    # -Persist keeps the drive after this PowerShell process exits.
    # -Scope Global alone only applies to this process. In a test, the
    # script listed the vault, but the calling shell could not open V:.
    # The persistent drive remains tied to this logon and its elevation.
    New-PSDrive -Name $drive -PSProvider FileSystem -Root "\\$Server\$($m.share)" `
        -Credential $cred -Scope Global -Persist -ErrorAction Stop | Out-Null
    Write-Host "${drive}: -> \\$Server\$($m.share)"
}

Write-Host ""
Write-Host "vault entries:   $((Get-ChildItem "${VaultDrive}:\" -ErrorAction SilentlyContinue).Count)"
Write-Host "scratch entries: $((Get-ChildItem "${ScratchDrive}:\" -ErrorAction SilentlyContinue).Count)"
