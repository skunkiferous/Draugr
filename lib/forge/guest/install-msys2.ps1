# Install MSYS2 in the Forge guest and limit pacman to repo.msys2.org.
#
# Run this through SSH in the guest after install-guest-base.ps1 sets the
# proxy and the tunnel starts. The kits/base policy already allows
# repo.msys2.org for pacman.
#
# Keep only the repo.msys2.org server in each active mirror list before
# the first package sync. The installer ships a rotating list of about
# 21 mirrors. Without the change, pacman can pick a host the policy denies.
#
# Close stdin before pacman runs over SSH. A prompt can hang even with
# --noconfirm. Run pacman -Syu twice because the first run can update
# pacman itself and stop.
#
# pacman writes warnings and errors to stderr. Windows PowerShell 5.1 can
# stop the whole script if it redirects that stream under Stop. Invoke-Msys
# changes the preference for each call and restores it afterwards.
#
# The installer can report "keyserver refresh failed: Try again later" or
# "ERROR: Could not update key" when it cannot reach hkps://keyserver.ubuntu.com.
# Package signatures still passed in a test because msys2.gpg supplied
# the keyring locally.
#
# Match the installer to its date and SHA-256 hash. MSYS2 publishes a GPG
# signature, and gpg comes with the package it verifies. A request for
# msys2-x86_64-latest.exe.sha256 returned 404 in a test. Keep the dated
# installer so the base uses a recorded version. The package sync updates it.
#
# Update -Version and -Sha256 together. Find dated builds at
# https://repo.msys2.org/distrib/x86_64/. Use Get-FileHash -Algorithm SHA256
# to read the hash of the installer you downloaded.
#
#   powershell -ExecutionPolicy Bypass -File .\install-msys2.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-msys2.ps1 -VerifyOnly
param(
    [string]$Msys = 'C:\msys64',
    [string]$Mirror = 'repo.msys2.org',
    # Measured: 85,046,168 bytes. The Content-Length of the server is the same.
    [string]$Version = '20260927',
    [string]$Sha256 = '416d506c839a2da4bc184eeec8cbaaf1055ee698618228c62dfc4232a6970f0e',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$bash = Join-Path $Msys 'usr\bin\bash.exe'
$base = "https://$Mirror/distrib"

# Close stdin for the entire Bash command, including the first stage of a pipe.
# Capture stderr with 2>&1. Restore the error preference in finally.
# Save the native exit status in $script:rc. If $cmd contains a pipeline,
# that status belongs to its last stage.
$script:rc = 0
function Invoke-Msys([string]$cmd) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $bash -lc "( $cmd ) < /dev/null" 2>&1
        $script:rc = $LASTEXITCODE
        return $out
    } finally { $ErrorActionPreference = $old }
}

# Only the mirrorlists that pacman really reads. A glob of
# etc/pacman.d/mirrorlist.* also finds .orig and .pacnew copies that nothing
# loads. Then the pin rewrites files with no effect, and the test reports a
# pinned guest as not pinned.
function Get-IncludedMirrorlist {
    $out = @()
    foreach ($l in (Get-Content (Join-Path $Msys 'etc\pacman.conf') -EA SilentlyContinue)) {
        if ($l -match '^\s*Include\s*=\s*(\S+)') {
            $p = $Matches[1] -replace '^/etc/', "$($Msys -replace '\\','/')/etc/"
            if ((Test-Path $p) -and ($out -notcontains $p)) { $out += $p }
        }
    }
    return $out
}

if (-not $VerifyOnly -and -not (Test-Path $bash)) {
    # --- fetch, and check what arrived ----------------------------------------------
    $exe = Join-Path $env:TEMP "msys2-x86_64-$Version.exe"
    $url = "$base/x86_64/msys2-x86_64-$Version.exe"
    Write-Host "downloading the MSYS2 installer $Version from $Mirror..."
    Invoke-WebRequest -UseBasicParsing $url -OutFile $exe

    $got = (Get-FileHash $exe -Algorithm SHA256).Hash.ToLower()
    if ($Sha256 -and $got -ne $Sha256.ToLower()) {
        # Delete it. A refused installer in TEMP is one careless double-click
        # from a run. The test exists to prevent exactly that.
        Remove-Item $exe -Force -EA SilentlyContinue
        throw ("MSYS2 installer hash mismatch for $Version" +
               "`n  expected $($Sha256.ToLower())" +
               "`n  got      $got" +
               "`n  Nothing was installed, and the download was deleted. The pin is old" +
               " (to move it, give -Version and -Sha256 together), or this is not the" +
               " file that it claims to be.")
    }
    Write-Host "  $Version, SHA-256 matches the expected value ($([math]::Round((Get-Item $exe).Length/1MB,1)) MB)"

    # --- install headlessly ----------------------------------------------------------
    # The installer is a Qt Installer Framework binary. `in` is its
    # non-interactive install verb. Start-Process -Wait, because otherwise it
    # returns before the end.
    Write-Host "installing to $Msys..."
    $p = Start-Process -FilePath $exe -ArgumentList @('in', '--confirm-command',
            '--accept-messages', '--root', $Msys) -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ne 0) { throw "the MSYS2 installer exited $($p.ExitCode)" }
    Remove-Item $exe -Force -EA SilentlyContinue
    if (-not (Test-Path $bash)) { throw "no bash at $bash after installing" }
}

if (-not (Test-Path $bash)) { throw "MSYS2 is not installed at $Msys (run without -VerifyOnly)" }

# --- pin each mirrorlist, before the first sync ---------------------------------------
$pinned = @()
if (-not $VerifyOnly) {
    foreach ($p in Get-IncludedMirrorlist) {
        $lines = Get-Content $p
        $out = foreach ($l in $lines) {
            if ($l -match '^\s*Server\s*=' -and $l -notmatch [regex]::Escape($Mirror)) {
                # A comment, not a delete, so that you can still read what was
                # removed.
                "#draugr-pinned# $l"
            } else { $l }
        }
        if (($out -join "`n") -ne ($lines -join "`n")) {
            Copy-Item $p "$p.draugr-backup" -Force
            Set-Content -Path $p -Value $out -Encoding ascii
            $pinned += (Split-Path $p -Leaf)
        }
    }
    if ($pinned.Count) { Write-Host "pinned to ${Mirror}: $($pinned -join ', ')" }

    Write-Host 'Running two package sync passes. The first can stop after updating pacman.'
    foreach ($pass in 1, 2) {
        $out = Invoke-Msys 'timeout 900 pacman -Syu --noconfirm --disable-download-timeout'
        $rc = $script:rc
        $out | Where-Object { $_ -match 'error|warning: config file|target not found' } |
            ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        # THE STATUS, NOT A GREP FOR WORDS. "pass $pass done" was printed
        # whatever pacman answered, and the yellow lines above were a courtesy.
        #
        # The two passes are not judged alike, and that is the reason the loop
        # exists: the first sync can update pacman itself and stop, which is a
        # non-zero status for a normal thing. The second pass is the retry, so a
        # non-zero status there is the answer.
        if ($rc -ne 0) {
            if ($pass -eq 1) {
                Write-Host "  Package sync pass 1 exited with status $rc. Starting pass 2." `
                    -ForegroundColor Yellow
                continue
            }
            $why = if ($rc -eq 124) { 'it ran into the 900 s timeout' } else { "pacman exited $rc" }
            throw ("the first package sync failed on its second pass: $why. The lines above " +
                   'are what it said. A guest with an unsynced pacman database installs ' +
                   'nothing, so the script stops here.')
        }
        Write-Host "  pass $pass done"
    }
}

# --- verification: by effect ---------------------------------------------------------
Write-Host ''
Write-Host '--- msys2 ---'
$bad = @()

# The STATUS and the line. `uname -srm` has no pipe in it, so the status is
# the one of bash itself: a shell that cannot start, or a uname that is not there, is a
# non-zero status, and a line of text is not the test for either.
$ver = Invoke-Msys 'uname -srm' | Where-Object { $_ } | Select-Object -First 1
$verRc = $script:rc
if ($verRc -eq 0 -and $ver) {
    Write-Host "  bash          $ver"
} else {
    Write-Host "  bash          NOT RUNNABLE (exit $verRc) $ver" -ForegroundColor Red
    $bad += 'bash'
}

# Each Server line that stays must name the pinned host. Each other line is a
# mirror that pacman can connect to, and the policy refuses it later, at a less
# clear time.
#
# The code tests only the files that pacman.conf Includes. A glob of
# mirrorlist.* also finds .orig and .pacnew copies that pacman never reads, and
# reports a pinned guest as not pinned: 58 extra mirrors, all in backups that
# nothing loads. Only the Included files are enforced, so only that list needs a
# test.
$stray = @()
$included = @(Get-IncludedMirrorlist)
if (-not $included.Count) { $stray += 'pacman.conf Includes no mirrorlist' }
foreach ($p in $included) {
    foreach ($l in (Get-Content $p)) {
        if ($l -match '^\s*Server\s*=' -and $l -notmatch [regex]::Escape($Mirror)) {
            $stray += "$(Split-Path $p -Leaf): $l"
        }
    }
}
if ($stray.Count) {
    Write-Host "  mirrors       $($stray.Count) NOT pinned to $Mirror" -ForegroundColor Red
    $stray | Select-Object -First 3 | ForEach-Object { Write-Host "                  $_" -ForegroundColor Red }
    $bad += 'mirrors'
} else {
    Write-Host "  mirrors       pinned to $Mirror only"
}

$n = Invoke-Msys 'pacman -Qq | wc -l' | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
# Said plainly, instead of leaving the row out. A pacman that cannot read its
# own database prints nothing here, and a missing row is not a message.
if ($n) { Write-Host "  packages      $n installed" }
else { Write-Host '  packages      pacman did not report a package count' -ForegroundColor Yellow }

$mb = Invoke-Msys "du -sm '$($Msys -replace '\\','/' -replace '^C:','/c')' 2>/dev/null | cut -f1" |
      Where-Object { $_ -match '^\d+$' } | Select-Object -First 1
if ($mb) { Write-Host "  size          $mb MB" }

Write-Host ''
if ($bad.Count) { Write-Host "FAILED: $($bad -join ', ')" -ForegroundColor Red; exit 1 }
Write-Host 'msys2 ready.' -ForegroundColor Green
