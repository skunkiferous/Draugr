# cleanup.ps1: remove provisioning files and caches before saving an image.
#
# Run inside the guest after installation and testing. Each copy of
# the base can include its caches and installers. A test took almost
# 11 minutes to flatten the disk, so remove unneeded files first.
#
# The report estimates sizes with -WhatIfOnly. Actual cleanup measures
# the before and after sizes of package caches and temp directories.
# It keeps the MSYS2 package databases, uv tool environments, logs under
# C:\Draugr, and Windows component store. The manifest needs pacman -Q.
#
# C:\Draugr\jobs is the one exception to keeping logs under C:\Draugr, and it
# is removed below. A job log is a build log, and a build log must not be baked
# into a base image that every other VM is copied from. It is also the one
# removal here that is CHECKED rather than costed, and the one that refuses a
# path that is a junction or a link, because both of those end in logs inside
# an image that every other VM is copied from.
#
#   powershell -ExecutionPolicy Bypass -File .\cleanup.ps1
#   powershell -ExecutionPolicy Bypass -File .\cleanup.ps1 -WhatIfOnly
param(
    [string]$Msys = 'C:\msys64',
    [string]$TempDir = 'C:\temp',
    [switch]$SkipPacmanCache,
    [switch]$SkipUvCache,
    [switch]$WhatIfOnly
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

function Get-Mb([string]$p) {
    if (-not (Test-Path $p)) { return 0 }
    [math]::Round((Get-ChildItem $p -Recurse -File -Force -EA SilentlyContinue |
        Measure-Object Length -Sum).Sum / 1MB, 1)
}
$total = 0.0
function Report([string]$what, [double]$mb) {
    $script:total += $mb
    $verb = if ($WhatIfOnly) { 'would free' } else { 'freed' }
    Write-Host ("  {0,-34} {1} {2} MB" -f $what, $verb, $mb)
}

# Is this path a junction, a symbolic link or any other reparse point?
#
# Draugr sets no permissions on anything, so where a file IS is the only thing
# it can vouch for. A link here means the directory this script is about to
# empty is really somewhere else -- somewhere nobody chose.
#
# The same name and the same body as lib/forge/layerpath.ps1 uses on the host.
# Each guest script runs alone through ssh with no imports, so this is repeated
# rather than shared, and tests/forge.bats checks every copy is the same copy.
function Test-ReparsePoint([string]$p) {
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

# Is EVERY level of this path free of links?
#
# Test-ReparsePoint answers about one level, and the store is C:\Draugr\jobs: a
# junction at C:\Draugr with a plain jobs directory inside it passes a check of
# the leaf alone and still holds every job somewhere else.
#
# A level that exists but cannot be read answers false. "I cannot tell" is not
# a reason to remove a directory tree.
function Test-PathLinkFree([string]$Path) {
    $full = try { [IO.Path]::GetFullPath($Path) } catch { return $false }
    $walk = $full.TrimEnd('\')
    while ($walk) {
        if (Test-Path -LiteralPath $walk) {
            if (-not (Get-Item -LiteralPath $walk -Force -ErrorAction SilentlyContinue)) {
                return $false
            }
            if (Test-ReparsePoint $walk) { return $false }
        }
        $parent = Split-Path $walk -Parent
        if ($parent -eq $walk) { break }
        $walk = $parent
    }
    return $true
}

# How many files are still at these paths. A FILE path counts as one, which is
# measured: Get-ChildItem -Recurse -File on a file returns that file.
function Get-FileCount([string[]]$paths) {
    $n = 0
    foreach ($p in $paths) {
        if (-not (Test-Path $p)) { continue }
        $n += @(Get-ChildItem -LiteralPath $p -Recurse -File -Force -EA SilentlyContinue).Count
    }
    return $n
}

# What a removal actually freed, and what is left after it.
#
# Report called BEFORE a Remove-Item is a claim that the removal worked, and
# -EA SilentlyContinue throws away the error that would say otherwise. A
# locked log showed as reclaimed space while the file stayed where it was. The
# cache sections further down already measured before and after; the three
# outright deletions do it the same way now, and the count returned is what
# lets a caller refuse instead of printing a number nobody can check.
function Remove-Measured([string]$what, [string[]]$paths) {
    $before = 0.0
    foreach ($p in $paths) { $before += Get-Mb $p }
    if ($WhatIfOnly) { Report $what $before; return 0 }
    foreach ($p in $paths) { Remove-Item $p -Recurse -Force -EA SilentlyContinue }
    $after = 0.0
    foreach ($p in $paths) { $after += Get-Mb $p }
    Report $what ($before - $after)
    return (Get-FileCount $paths)
}

# The job store, removed unless the path is a link.
#
# A link defeats the leftover check below, which is the only checked removal in
# this script. Measured: Remove-Item -Recurse -Force on a junction removes the
# LINK, so the logs stay at the target, Get-Mb reports the target's size as
# freed, and Get-FileCount then finds nothing at a path that no longer exists.
# The check would pass over a store that is still on the disk.
#
# So the link is refused rather than followed and nothing is removed: where the
# logs actually went is what an operator has to see before imaging this disk.
$jobStoreLinked = $false
function Remove-JobStore([string]$Path) {
    if (-not (Test-PathLinkFree $Path)) {
        $script:jobStoreLinked = $true
        Report 'job store' 0
        Write-Host ("  job store IS A JUNCTION OR LINK, OR UNDER ONE  {0}" -f $Path)
        Write-Host '  Nothing was removed from it. A removal would have deleted the link'
        Write-Host '  and reported the size of whatever it points to as freed, while'
        Write-Host '  every job log stayed on this disk.'
        return 0
    }
    return (Remove-Measured 'job store' @($Path))
}

Write-Host 'Image cleanup'

# Find copies of guest scripts. Current runs stage them in
# C:\Windows\Temp\draugr-<id>\. Earlier versions used C:\Windows\Temp.
$stagedNames = '^(install-|preflight|write-manifest|cleanup|audit)'
$staged = @(Get-ChildItem 'C:\Windows\Temp' -Filter '*.ps1' -EA SilentlyContinue |
            Where-Object { $_.Name -match $stagedNames })
$staged += @(Get-ChildItem 'C:\Windows\Temp' -Directory -Filter 'draugr-*' -EA SilentlyContinue |
             ForEach-Object { Get-ChildItem $_.FullName -Filter '*.ps1' -Recurse -EA SilentlyContinue } |
             Where-Object { $_.Name -match $stagedNames })
$stagedPaths = @($staged.FullName)
if ($stagedPaths.Count) {
    Remove-Measured "staged scripts ($($staged.Count))" $stagedPaths | Out-Null
} else {
    Report "staged scripts (0)" 0
}

# Remove the installer directory and any files left by a failed run.
$screen = 'C:\ProgramData\draugr-screen'
Remove-Measured 'screen installer directory' @($screen) | Out-Null

# Remove the job store. This script otherwise KEEPS logs under C:\Draugr, and
# this is the exception: a job log is a build log, and a build log
# must not travel inside a base image. The status records go with the logs,
# because a record naming a log that is gone, in a guest that never ran the
# job, is worse than no record at all.
#
# This is the one removal here that is CHECKED rather than costed. Everywhere
# else a leftover file is wasted space in the image. Here it is another
# machine's build log inside a base that every VM is copied from, so a store
# that survives fails this script at the end instead of being reported as
# freed. dr-layer provision then marks the phase FAILED and exits 1, which is
# how an operator learns not to image this disk.
$jobStore = 'C:\Draugr\jobs'
$jobsLeft = Remove-JobStore $jobStore

# Remove downloaded package archives without deleting the pacman
# databases. pacman -Sc left the cache of installed packages intact
# in a test. pacman -Scc can also ask to remove the sync databases.
# The manifest reads the local database with pacman -Q.
$bash = Join-Path $Msys 'usr\bin\bash.exe'
if (-not $SkipPacmanCache -and (Test-Path $bash)) {
    $cache = Join-Path $Msys 'var\cache\pacman\pkg'
    $before = Get-Mb $cache
    if ($WhatIfOnly) {
        Report 'pacman package cache' $before
    } else {
        # Wrap the command so the input redirect applies to it as a whole.
        & $bash -lc '( rm -f /var/cache/pacman/pkg/*.pkg.tar.* ) < /dev/null' 2>&1 | Out-Null
        Report 'pacman package cache' ($before - (Get-Mb $cache))
    }
}

# Clear the uv wheel cache. A test found that uv cache prune kept
# all 150.7 MB because the installed tool still used each entry.
$uv = "$env:USERPROFILE\.local\bin\uv.exe"
if (-not $SkipUvCache -and (Test-Path $uv)) {
    $uvCache = "$env:LOCALAPPDATA\uv\cache"
    $before = Get-Mb $uvCache
    if ($WhatIfOnly) {
        Report 'uv wheel cache' $before
    } else {
        & $uv cache clean --quiet 2>&1 | Out-Null
        Report 'uv wheel cache' ($before - (Get-Mb $uvCache))
    }
}

# Clear current and old temp locations. A guest can keep files in
# the earlier locations after TEMP moves to C:\temp.
foreach ($p in @($TempDir, "$env:LOCALAPPDATA\Temp", 'C:\Windows\Temp')) {
    if (-not (Test-Path $p)) { continue }
    $before = Get-Mb $p
    if ($WhatIfOnly) {
        Report "temp: $p" $before
    } else {
        # Leave the directories in place for Windows services. Handles
        # can keep files in use, so measure what cleanup freed.
        Get-ChildItem $p -Force -EA SilentlyContinue | ForEach-Object {
            Remove-Item $_.FullName -Recurse -Force -EA SilentlyContinue
        }
        Report "temp: $p" ($before - (Get-Mb $p))
    }
}

# Empty the recycle bin before the base copy can include it.
if (-not $WhatIfOnly) { Clear-RecycleBin -Force -EA SilentlyContinue }
Write-Host '  Recycle bin included in cleanup'

Write-Host ''
$free = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
if ($WhatIfOnly) {
    Write-Host ("Would free about {0} MB. C: currently has {1} GB free." -f [math]::Round($script:total,1), $free)
} else {
    Write-Host ("Freed about {0} MB. C: now has {1} GB free." -f [math]::Round($script:total,1), $free) -ForegroundColor Green
    Write-Host 'Run guest\write-manifest.ps1 again to record the guest after cleanup.'
}

# The refusal comes last, after the rest of the cleanup has run: a store that
# will not go is a reason not to image the disk, not a reason to leave the
# caches in it.
if (-not $WhatIfOnly -and $jobStoreLinked) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED: {0} is a junction or a link, or lies under one." -f $jobStore) -ForegroundColor Red
    Write-Host '  The job logs are at whatever it points to, so they are still on this'
    Write-Host '  disk and would travel inside the image. Nothing was removed, because'
    Write-Host '  removing the link would have deleted the link and reported the space'
    Write-Host '  as freed. Find what put the link there, remove it so the store is a'
    Write-Host '  real directory at that path, and run this again.'
    exit 1
}
if (-not $WhatIfOnly -and $jobsLeft -gt 0) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED: {0} file(s) still in {1}." -f $jobsLeft, $jobStore) -ForegroundColor Red
    Write-Host '  A job log is a build log, and a build log must not travel inside a'
    Write-Host '  base image. A live job holds its logs open, so end the jobs that are'
    Write-Host '  still running and then run this again:'
    Write-Host '    draugr-job list'
    Write-Host '    draugr-job stop <id>'
    Write-Host '  Another process can also hold a file for a moment. A second run is'
    Write-Host '  what tells that apart from a job that is still going.'
    exit 1
}
