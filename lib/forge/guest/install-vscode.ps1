# Install Visual Studio Code in the Forge guest from the vault or the internet.
#
# The Windows base image includes VS Code. Install an extension in the VM
# that needs it. For Unreal Angelscript, run these words as one command:
# code --install-extension Hazelight.unreal-angelscript
#
# A vault copy saves a 233 MB download through the SSH proxy on each rebuild.
# This script runs over SSH in session 0. Drive V: belongs to a logon session,
# so use the vault UNC path and the credential from mount-vault.ps1.
#
#   powershell -ExecutionPolicy Bypass -File .\install-vscode.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-vscode.ps1 -VerifyOnly
#   powershell -ExecutionPolicy Bypass -File .\install-vscode.ps1 -Installer D:\mine.exe
param(
    # MEASURED on the copy in D:\VaultHolder\installers: 244,372,864 bytes,
    # ProductVersion 1.140.0, Authenticode Valid, CN=Microsoft Corporation.
    # If you change the expected installer, update -Version and -Sha256 together.
    [string]$Version  = '1.140.0',
    [string]$Sha256   = 'f2580caea258d6d6be9342717973eff4624d5e05439e77daab2dcecf68c8b2f1',
    [string]$Share    = '\\127.0.0.1\vault',
    [string]$SubDir   = 'installers',
    [string]$User     = 'agent',
    [string]$PassFile = "$env:ProgramData\draugr-vault\smb.pass",
    [string]$Installer = '',            # an explicit path. The pin is still tested
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$codeExe = 'C:\Program Files\Microsoft VS Code\Code.exe'
$url = "https://code.visualstudio.com/sha/download?build=stable&os=win32-x64"

function Get-InstalledVersion {
    if (Test-Path $codeExe) { (Get-Item $codeExe).VersionInfo.ProductVersion } else { $null }
}

# --- already here? -------------------------------------------------------------------
$have = Get-InstalledVersion
if ($have) {
    Write-Host "VS Code $have already installed: $codeExe"
    if (-not $VerifyOnly -and $have -ne $Version) {
        Write-Host "  The expected version is $Version. To change the installed version, use -Installer."
    }
}

if ($VerifyOnly) {
    Write-Host ''
    Write-Host '--- verification ---'
    $v = Get-InstalledVersion
    Write-Host ("  code        {0}" -f $(if ($v) { "$v  ($codeExe)" } else { 'NOT INSTALLED' }))
    $cmd = Get-Command code -ErrorAction SilentlyContinue
    Write-Host ("  on PATH     {0}" -f $(if ($cmd) { $cmd.Source } else { 'code is missing from this session''s PATH' }))
    if (-not $v) { exit 1 }
    exit 0
}

if (-not $have) {
    # --- find the installer: the vault first, then the internet ----------------------
    $local = Join-Path $env:TEMP "VSCodeSetup-x64-$Version.exe"
    $source = $null

    if ($Installer) {
        if (-not (Test-Path $Installer)) { throw "missing: $Installer" }
        Copy-Item $Installer $local -Force
        $source = "the file that you gave ($Installer)"
    } else {
        # The share is possibly not connected in this session yet. mount-vault
        # does `net use` with the credential. EAP is relaxed, because "already
        # connected" goes to stderr, and otherwise stops the script.
        if (Test-Path $PassFile) {
            $pw = (Get-Content $PassFile -Raw).Trim()
            $old = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { & net use $Share $pw "/user:$User" 2>&1 | Out-Null } finally { $ErrorActionPreference = $old }
        }

        # Both names. The vault can hold it with a version, as its neighbors
        # (EpicInstaller-20.3.3-unrealEngine.exe), or with the name of the
        # vendor.
        foreach ($name in "VSCodeSetup-x64-$Version.exe", 'VSCodeSetup-x64.exe') {
            $cand = Join-Path (Join-Path $Share $SubDir) $name
            if (Test-Path $cand) {
                Write-Host "copying $name from the vault..."
                # Copy the installer, then hash the local file. Hashing it
                # over the share would transfer the same bytes twice.
                Copy-Item $cand $local -Force
                $source = "the vault ($cand)"
                break
            }
        }

        if (-not $source) {
            Write-Host "The vault has no installer. Downloading $Version from code.visualstudio.com."
            Write-Host '  Download size is 233 MB through the proxy. A vault copy avoids this download.'
            Invoke-WebRequest -UseBasicParsing $url -OutFile $local
            $source = 'code.visualstudio.com'
        }
    }

    # --- the pin, then the signature -------------------------------------------------
    # Match the installer to the expected hash. Then check its signature.
    $got = (Get-FileHash $local -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $Sha256.ToLower()) {
        # Remove the failed installer from TEMP so nobody can run it by mistake.
        Remove-Item $local -Force -EA SilentlyContinue
        throw ("VS Code installer hash mismatch. NOTHING was installed, and the file was deleted." +
               "`n  from     $source" +
               "`n  expected $($Sha256.ToLower())" +
               "`n  got      $got" +
               "`n  The vendor made the build again (then change -Version and" +
               " -Sha256 together), or this is not the file that it claims to be.")
    }
    Write-Host "  SHA-256 matches the expected value ($([math]::Round((Get-Item $local).Length/1MB,1)) MB, from $source)"

    $sig = Get-AuthenticodeSignature $local
    if ($sig.Status -ne 'Valid') { throw "the signature of the installer is '$($sig.Status)', not Valid: $local" }
    Write-Host "  signed by: $($sig.SignerCertificate.Subject -replace ',.*','')"

    # --- install ---------------------------------------------------------------------
    # Use Start-Process -Wait for a GUI installer. A direct call can return
    # $LASTEXITCODE 0 before the installer finishes. See the Visual Studio
    # section in docs/FORGE.md for the same result with vs_setup.exe.
    #
    # !runcode:  do not start the editor at the end. Nobody is at the screen.
    # addtopath: `code` on PATH. That is the only way that an agent uses it.
    Write-Host "installing VS Code $Version..."
    $p = Start-Process -FilePath $local `
         -ArgumentList '/VERYSILENT','/NORESTART','/MERGETASKS=!runcode,addtopath' -Wait -PassThru
    Remove-Item $local -Force -EA SilentlyContinue
    if ($p.ExitCode -ne 0) { throw "the VS Code installer exited $($p.ExitCode)" }
}

# --- verification: by effect ----------------------------------------------------------
Write-Host ''
Write-Host '--- verification ---'
$bad = @()
$v = Get-InstalledVersion
if ($v) { Write-Host "  code        $v  ($codeExe)" }
else    { Write-Host '  code        MISSING' -ForegroundColor Red; $bad += 'code' }

# The installer updates the machine PATH in the registry. Read it there
# because this process still uses the PATH that it inherited at startup.
$binDir = 'C:\Program Files\Microsoft VS Code\bin'
$onPath = ([Environment]::GetEnvironmentVariable('Path','Machine') -split ';') |
          Where-Object { $_.TrimEnd('\') -ieq $binDir }
Write-Host ("  on PATH     {0}" -f $(if ($onPath) { "$binDir (new processes)" }
                                     else { 'NOT on the machine PATH' }))
if (-not $onPath) { $bad += 'PATH' }

Write-Host ''
Write-Host 'If a VM needs the "Unreal Angelscript" extension, run this in that VM:'
Write-Host '  code --install-extension Hazelight.unreal-angelscript'
Write-Host ''
if ($bad.Count) { Write-Host "INCOMPLETE: $($bad -join ', ')" -ForegroundColor Red; exit 1 }
Write-Host 'VS Code is installed and reachable.' -ForegroundColor Green
