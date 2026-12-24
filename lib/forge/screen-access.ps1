# Set up TightVNC access to the Forge desktop.
# Run this on the Windows host. The screen phase of lib/forge/provision.ps1
# calls it. You can also run it for a guest that lacks that phase.
#
# Create or reuse an eight-character password in
# %USERPROFILE%\.ssh\draugr_vnc.pass. VNC uses at most eight characters.
# The guest server listens only on loopback. The admin SSH key protects
# access to the forward.
#
# Copy the TightVNC MSI, password, and guest\install-screen-server.ps1
# to %ProgramData%\draugr-screen in the guest. The guest script configures
# and starts the server, then removes the temporary installer and password.
#
# The script can also install the viewer on this host. That step requires
# elevation. Use -SkipHostViewer to skip it during unattended provisioning.
# Run dr-forge screen to open the desktop later.
#
# The downloaded TightVNC 2.8.88 MSI must match the pinned SHA-256 hash
# and carry a valid signature. TightVNC did not publish checksums for the
# 2.5 MB installer. Tests matched the vendor copy with the recorded hash.
# If you supply -Msi, the script checks the signature and skips the pin.
#
# The guest installer expects the TightVNC registry layout. In tests,
# the UltraVNC 1.8.3.0 download page returned HTML and required a session.
# UltraVNC uses ultravnc.ini for its configuration. RealVNC requires an
# account, and the TigerVNC Windows server came from TightVNC 1.3.
#
#   powershell -ExecutionPolicy Bypass -File .\lib\forge\screen-access.ps1 -Vm UE5-Test -AdminKey <path>
#   powershell -ExecutionPolicy Bypass -File .\lib\forge\screen-access.ps1 -Vm UE5-Test -AdminKey <path> -Msi <my-own.msi>
param(
    [string]$Vm       = 'UE5-Test',
    [Parameter(Mandatory)][string]$AdminKey,
    # WHERE THE GUEST IS, if the caller already knows. provision.ps1 got both
    # from the daemon before its first phase. Thus they cost nothing, and the
    # two host-side scripts and provision use ONE answer, not three lookups.
    # Without them, this asks the daemon itself, as before.
    [int]   $SshPort   = 0,
    [string]$GuestUser = '',
    [string]$Msi,
    [ValidateSet('TightVNC')][string]$Vnc = 'TightVNC',
    # NOT in the repository, for a reason. A mound can read a 2.5 MB vendor MSI
    # in the checkout, and git must ignore it. The other host-side state of the
    # forge is already in %LOCALAPPDATA%\Draugr (the tunnel and screen logs),
    # and it stays after you delete a clone.
    [string]$CacheDir = "$env:LOCALAPPDATA\Draugr\vnc",
    [string]$PassFile = "$env:USERPROFILE\.ssh\draugr_vnc.pass",
    [switch]$SkipHostViewer
)

$ErrorActionPreference = 'Stop'

# Get-GuestMkdirCommand. Its unquoted form is the one that survives the
# trip from WSL through powershell.exe to ssh.exe. See the mkdir below.
. (Join-Path $PSScriptRoot 'guestexec.ps1')

if (-not (Test-Path $AdminKey)) { throw "Admin SSH key not found at $AdminKey" }

# One pinned build for each supported server. Change all three fields together.
# Before you commit the change, compare the hash with the vendor again.
$pins = @{
    TightVNC = @{
        Version = '2.8.88'
        File    = 'tightvnc-2.8.88-gpl-setup-64bit.msi'
        Url     = 'https://www.tightvnc.com/download/2.8.88/tightvnc-2.8.88-gpl-setup-64bit.msi'
        Sha256  = 'fa86d817ac29c5ffe1e8e7095e738d9ba5ca28aa62304ac234580916622a8ca2'
    }
}

if ($Msi) {
    if (-not (Test-Path $Msi)) { throw "Installer file not found at $Msi" }
    Write-Host "Using $Msi. This file must pass the signature check."
} else {
    $pin = $pins[$Vnc]
    if (-not (Test-Path $CacheDir)) { New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null }
    $Msi = Join-Path $CacheDir $pin.File

    # If a cached file still matches the pin, this uses it. If not, it
    # downloads again. From here, a half-written download and a changed one look
    # the same.
    $have = (Test-Path $Msi) -and ((Get-FileHash $Msi -Algorithm SHA256).Hash -eq $pin.Sha256)
    if ($have) {
        Write-Host "$Vnc $($pin.Version): the cached installer matches the expected SHA-256"
    } else {
        Write-Host "downloading $Vnc $($pin.Version) from $($pin.Url)"
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing $pin.Url -OutFile $Msi
        $got = (Get-FileHash $Msi -Algorithm SHA256).Hash
        if ($got -ne $pin.Sha256) {
            Remove-Item $Msi -Force -EA SilentlyContinue
            throw ("$Vnc checksum mismatch. NOT installing. expected $($pin.Sha256), got $got. " +
                   'Either the vendor re-rolled the build (update the pin deliberately) or this ' +
                   'is not the file it should be.')
        }
        Write-Host "  SHA-256 matches the expected value ($([math]::Round((Get-Item $Msi).Length/1MB,1)) MB)"
    }
}

# The signature is always tested. The pin says "this exact build". The signature
# says "and the vendor signed it". Each answers a different question.
$sig = Get-AuthenticodeSignature $Msi
if ($sig.Status -ne 'Valid') { throw "the MSI's signature is '$($sig.Status)', not Valid: $Msi" }
Write-Host "MSI signed by: $($sig.SignerCertificate.Subject)"

# --- the password ----------------------------------------------------------
if (-not (Test-Path $PassFile)) {
    $bytes = New-Object byte[] 16
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $alphabet = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $pw = -join (0..7 | ForEach-Object { $alphabet[$bytes[$_] % $alphabet.Length] })
    [IO.File]::WriteAllText($PassFile, $pw)
    Write-Host "new VNC password written to $PassFile"
} else {
    Write-Host "reusing the VNC password in $PassFile"
}

# --- where is the guest? ---------------------------------------------------
# Read the current SSH port and user from AppSandbox unless the caller
# supplied both values.
function Get-SshFromApi([string]$Name) {
    $hj = Join-Path $env:ProgramData 'AppSandbox\host.json'
    if (-not (Test-Path $hj)) { return $null }
    try {
        $h = Get-Content $hj -Raw | ConvertFrom-Json
        return Invoke-RestMethod -Uri "$($h.endpoint)/v1/vms/$Name/sshInfo" -TimeoutSec 10 `
            -Headers @{ Authorization = "Bearer $($h.token)" }
    } catch { return $null }
}
# To skip the daemon lookup, pass -SshPort and -GuestUser together.
# Use -GuestUser because PowerShell treats $User and $user as one variable.
if ($SshPort -and $GuestUser) {
    $port = $SshPort
    $user = $GuestUser
} else {
    $ssh = Get-SshFromApi $Vm
    if (-not $ssh) { throw "The AppSandbox daemon did not answer. Start it with --headless, then start the VM." }
    $port = $ssh.port
    $user = $ssh.user
}
Write-Host "guest: $user@127.0.0.1:$port"

# HostKeyAlias: the key belongs to the VM, not to a port that guests use in
# turn.
$opts = @('-o', 'StrictHostKeyChecking=accept-new', '-o', "HostKeyAlias=draugr-$Vm",
          '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes')
$dest = 'C:/ProgramData/draugr-screen'

$destWin = $dest -replace '/', '\'

# DO NOT QUOTE THE PATH HERE, for the reason given in vault-access.ps1:
# the quotes cost the backslashes between WSL, powershell.exe and
# ssh.exe, so mkdir made nothing while the trailing `exit 0` called it a
# success, and all three copies below then failed with "No such file or
# directory". Get-GuestMkdirCommand is the bare form that survives.
& ssh.exe -i $AdminKey -p $port @opts "$user@127.0.0.1" (Get-GuestMkdirCommand $destWin)
if ($LASTEXITCODE -ne 0) {
    throw "Could not create $destWin in the guest (ssh $LASTEXITCODE)."
}

& scp.exe -i $AdminKey -P $port @opts $Msi      "${user}@127.0.0.1:$dest/tightvnc-setup.msi"
if ($LASTEXITCODE -ne 0) { throw "Could not copy the VNC installer into $destWin (scp $LASTEXITCODE)." }
& scp.exe -i $AdminKey -P $port @opts $PassFile "${user}@127.0.0.1:$dest/vnc.pass"
if ($LASTEXITCODE -ne 0) { throw "Could not copy the VNC password into $destWin (scp $LASTEXITCODE)." }
& scp.exe -i $AdminKey -P $port @opts (Join-Path $PSScriptRoot 'guest\install-screen-server.ps1') `
    "${user}@127.0.0.1:$dest/install-screen-server.ps1"
if ($LASTEXITCODE -ne 0) { throw "Could not copy install-screen-server.ps1 into $destWin (scp $LASTEXITCODE)." }

& ssh.exe -i $AdminKey -p $port @opts "$user@127.0.0.1" `
    "powershell -NoProfile -ExecutionPolicy Bypass -File $($dest -replace '/','\')\install-screen-server.ps1"
if ($LASTEXITCODE -ne 0) { throw "the guest installer failed (exit $LASTEXITCODE)" }

# --- the viewer, on this host ----------------------------------------------
if (-not $SkipHostViewer) {
    $viewer = "$env:ProgramFiles\TightVNC\tvnviewer.exe"
    if (Test-Path $viewer) {
        Write-Host "the host viewer is already present: $viewer"
    } else {
        Write-Host 'Installing the viewer on this host. Windows will ask for elevation.'
        $p = Start-Process msiexec.exe -Wait -PassThru -Verb RunAs -ArgumentList `
            @('/i', "`"$Msi`"", '/quiet', '/norestart', 'ADDLOCAL=Viewer')
        if ($p.ExitCode -ne 0) { throw "viewer install exited $($p.ExitCode)" }
        Write-Host "installed: $viewer"
    }
}

Write-Host ''
Write-Host 'To open the VM desktop, run'
Write-Host '    dr-forge screen'
Write-Host "The password is in $PassFile. The viewer asks for it."
# Said here, because only this script knows that it just wrote the file. Also,
# draugr_vnc.pass is often the only record of the VNC password of a guest.
# Nothing in Draugr deletes it, and the guest keeps the password in the
# registry, not in a file.
Write-Host 'Keep that file. It is the only copy on this side.'
