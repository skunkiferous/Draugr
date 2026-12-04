# Install the Unix tools in the default Forge base image.
#
# Run this in the guest after you install MSYS2 and start the tunnel.
# The base kit allows the pinned MSYS2 repository. Put tools for a
# specific engine, account, or project in a separate layer.
#
# Redirect stdin from /dev/null. If pacman prompts over SSH, the request
# can hang even with --noconfirm. Closing stdin lets the command fail.
#
# The native packages use the mingw-w64-ucrt-x86_64- prefix and install
# binaries in /ucrt64/bin. The older mingw-w64-x86_64- prefix returns
# "target not found".
#
# This set increased MSYS2 from 439 MB to 487 MB in the test.
#
#   powershell -ExecutionPolicy Bypass -File .\install-base-tools.ps1            # install and verify
#   powershell -ExecutionPolicy Bypass -File .\install-base-tools.ps1 -VerifyOnly
param(
    [string]$Msys = 'C:\msys64',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Continue'

# msys packages: POSIX builds, as a shell session wants.
$msysPkgs = @(
    'git',                      # projects have versions. git is the replication path
    'rsync',                    # artifacts and logs without a share
    'openssh',                  # keys, ssh-keygen, scp
    'curl', 'wget',             # downloads through the gateway proxy
    'unzip', 'zip', 'p7zip',    # assets arrive as archives
    'jq',                       # .uproject is JSON. jq sets EngineAssociation
    'diffutils', 'patch',       # compare and patch configuration between engine versions
    'make',                     # build glue
    'openssl',                  # hashes and certificates
    'less', 'file', 'tree', 'nano'   # the minimum for a person who looks around through ssh
)
# Native Windows builds, for tools that walk Windows paths fast.
$ucrtPkgs = @(
    'mingw-w64-ucrt-x86_64-ripgrep',
    'mingw-w64-ucrt-x86_64-fd'
)

$bash = Join-Path $Msys 'usr\bin\bash.exe'
if (-not (Test-Path $bash)) { throw "no MSYS2 bash at $bash" }

# Redirect stdin for the entire Bash command. If the redirect follows
# a pipeline, it applies only to the last stage. That can hide a result
# and make the verification report programs as missing.
#
# Add MSYS2 to the machine PATH just before System32. That gives the
# GNU find.exe and sort.exe priority over the Windows versions.
# Entries that already precede System32, including OpenSSH, keep priority.
# If System32 is absent, insert MSYS2 at the start.
#
# vcvars64.bat puts the MSVC linker before the MSYS2 link.exe.
# UnrealBuildTool uses the absolute linker path. MSYS2 curl.exe can hide
# the Windows curl.exe. In a test, the MSYS2 call lost the braces in
# -w '%{http_code}'. Use C:\Windows\System32\curl.exe in preflight.ps1.
#
# The machine PATH precedes the user PATH, including
# %USERPROFILE%\.local\bin. MSYS2 does not ship python.exe here.
#
# If you change this function, update the copy in install-automation.ps1.
# Each guest script runs on its own.
function Add-ToMachinePath([string]$Dir, [string]$Before = "$env:SystemRoot\system32") {
    $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $parts = @($cur -split ';' | Where-Object { $_ })
    $norm = $parts | ForEach-Object { $_.TrimEnd('\').ToLower() }
    if ($norm -contains $Dir.TrimEnd('\').ToLower()) {
        Write-Host "  PATH already has $Dir"
        return $false
    }
    $at = [Array]::IndexOf($norm, $Before.TrimEnd('\').ToLower())
    if ($at -lt 0) { $at = 0 }
    $new = @()
    if ($at -gt 0) { $new += $parts[0..($at - 1)] }
    $new += $Dir
    $new += $parts[$at..($parts.Count - 1)]
    [Environment]::SetEnvironmentVariable('Path', ($new -join ';'), 'Machine')
    Write-Host "  PATH += $Dir (machine, just before $Before)"
    return $true
}

# Save the status as well as output. A pipeline reports its last stage,
# so git --version | head -1 can return 0 even if git is missing.
# Check for tools with command -v. Use $script:rc for pacman.
$script:rc = 0
function Invoke-Msys([string]$cmd) {
    $out = & $bash -lc "( $cmd ) < /dev/null" 2>&1
    $script:rc = $LASTEXITCODE
    return $out
}
function Get-MsysMb { (Invoke-Msys "du -sm /c/msys64 2>/dev/null | cut -f1" | Select-Object -First 1) }

if (-not $VerifyOnly) {
    Write-Host "MSYS2 before: $(Get-MsysMb) MB"
    foreach ($set in @(@{ n = 'msys'; p = $msysPkgs }, @{ n = 'ucrt64'; p = $ucrtPkgs })) {
        Write-Host ''
        Write-Host "installing $($set.n) packages..."
        $list = $set.p -join ' '
        $out = Invoke-Msys "timeout 600 pacman -S --needed --noconfirm --disable-download-timeout $list"
        $rc = $script:rc
        $out | Where-Object { $_ -match 'error|warning:|target not found' } |
            ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        # Stop on a failed pacman exit, including a timeout. The text
        # above can contain warnings even when the install succeeds.
        if ($rc -ne 0) {
            $why = if ($rc -eq 124) { 'it ran into the 600 s timeout' } else { "pacman exited $rc" }
            throw ("the $($set.n) packages were not installed: $why. The lines above are what " +
                   'it said. Nothing after this point was tested, so the script stops here.')
        }
        Write-Host "  done"
    }
    Write-Host ''
    Write-Host "MSYS2 after : $(Get-MsysMb) MB"
}

# Add the tools to PATH after installation so new processes can find them.
if (-not $VerifyOnly) {
    Write-Host ''
    Write-Host 'PATH'
    [void](Add-ToMachinePath (Join-Path $Msys 'usr\bin'))
}

# Test by a RUN of each tool, not by a question to pacman. A package that is
# recorded as present is not the same as a binary that starts.
Write-Host ''
Write-Host '--- verification ---'
$checks = [ordered]@{
    'git' = 'git --version'; 'rsync' = 'rsync --version | head -1'
    'ssh' = 'ssh -V 2>&1 | head -1'; 'curl' = 'curl --version | head -1'
    'wget' = 'wget --version | head -1'; 'unzip' = 'unzip -v | head -1'
    'zip' = 'zip -v 2>&1 | sed -n 2p'; '7z' = '7z i 2>&1 | sed -n 2p'
    'jq' = 'jq --version'; 'diff' = 'diff --version | head -1'
    'patch' = 'patch --version | head -1'; 'make' = 'make --version | head -1'
    'openssl' = 'openssl version'; 'less' = 'less --version | head -1'
    'file' = 'file --version | head -1'; 'tree' = 'tree --version'
    'nano' = 'nano --version | head -1'
    'rg' = '/ucrt64/bin/rg --version | head -1'
    'fd' = '/ucrt64/bin/fd --version'
}
# Use command -v to find each executable. If it exists, run its version
# command. A line of output alone can be an error such as
# "bash: line 1: git: command not found". The version commands use pipes,
# so their exit status can come from head or sed.
$missing = @()
foreach ($name in $checks.Keys) {
    # The first word of the version command is the binary, which is a plain
    # name for most and an absolute path for rg and fd. `command -v` takes
    # either.
    $bin = ($checks[$name] -split '\s+')[0]
    $probe = Invoke-Msys "command -v $bin >/dev/null 2>&1 && echo DRAUGR_FOUND"
    $found = @($probe) -match 'DRAUGR_FOUND'
    $out = Invoke-Msys $checks[$name] | Where-Object { $_ } | Select-Object -First 1
    if (-not $found) {
        Write-Host ("  {0,-9} MISSING (no $bin in the guest)" -f $name) -ForegroundColor Red
        $missing += $name
    } elseif (-not $out) {
        Write-Host ("  {0,-9} SILENT ($bin is there and printed no version)" -f $name) `
            -ForegroundColor Red
        $missing += $name
    } else {
        Write-Host ("  {0,-9} {1}" -f $name, ($out -replace '\s+', ' ').Trim())
    }
}
Write-Host ''
if ($missing.Count) { Write-Host "MISSING: $($missing -join ', ')" -ForegroundColor Red; exit 1 }
# Reported, not judged. This script can run before a reboot, and the PATH that
# it just set reaches only new processes. Thus a "missing" here is about this
# session, not about the machine.
$onPath = ([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';') |
          Where-Object { $_.TrimEnd('\') -ieq (Join-Path $Msys 'usr\bin').TrimEnd('\') }
Write-Host ("  {0,-9} {1}" -f 'PATH', $(if ($onPath) { "$Msys\usr\bin is on the machine PATH" }
                                        else { 'NOT on the machine PATH' }))
Write-Host ''
Write-Host 'all tools are present and run.' -ForegroundColor Green
