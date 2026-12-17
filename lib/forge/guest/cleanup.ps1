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
# Remove the job store before you copy the base image. A linked
# path or remaining job files cause cleanup to fail.
#
#   powershell -ExecutionPolicy Bypass -File .\cleanup.ps1
#   powershell -ExecutionPolicy Bypass -File .\cleanup.ps1 -WhatIfOnly
param(
    [string]$Msys = 'C:\msys64',
    [string]$TempDir = 'C:\temp',
    # Empty means "ask the registered task", which is the only place that
    # knows where the runner actually keeps jobs. install-visible.ps1 takes
    # -Store and the installer recommends relocating it, so a second copy of
    # the default here checked a directory the jobs were not in and reported
    # success with job files still in the image.
    [string]$JobStore = '',
    [string]$JobTask = 'draugr-visible',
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

# A reparse point can redirect a path. Refuse it before using
# the path. Keep this helper in sync with lib/forge/layerpath.ps1.
# Each guest script runs on its own. tests/forge.bats checks the copies.
function Test-ReparsePoint([string]$p) {
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

# Check each part of the store path. A junction at C:\Draugr
# can redirect an ordinary jobs directory. Return false if an
# existing part of the path cannot be read.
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

# Count files that remain. Get-ChildItem -Recurse -File also
# returns the file itself when given a file path.
#
# A directory this cannot read answered 0, which reads as "nothing is left"
# and passes the cleanup. Failing to look is not the same as finding nothing,
# so an enumeration error returns -1 and the caller treats that as a failure.
function Get-FileCount([string[]]$paths) {
    $n = 0
    foreach ($p in $paths) {
        if (-not (Test-Path $p)) { continue }
        $errs = @()
        $items = @(Get-ChildItem -LiteralPath $p -Recurse -File -Force `
            -ErrorAction SilentlyContinue -ErrorVariable +errs)
        if ($errs.Count -gt 0) {
            Write-Host ("  could not read {0}: {1}" -f $p, $errs[0].Exception.Message)
            return -1
        }
        $n += $items.Count
    }
    return $n
}

# Measure the size before and after each removal. A locked log
# once stayed on disk after the report counted it as freed.
# Return the remaining file count so the caller can detect failures.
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

# Make sure that the job store path has no links before deleting it.
# In a test, Remove-Item -Recurse -Force removed a junction and
# left the target intact. The linked path appeared empty even
# though the logs stayed on disk.
$jobStoreLinked = $false
function Remove-JobStore([string]$Path) {
    if (-not (Test-PathLinkFree $Path)) {
        $script:jobStoreLinked = $true
        Report 'job store' 0
        Write-Host ("  Job store path contains a junction or symbolic link. {0}" -f $Path)
        Write-Host '  Cleanup skipped the job store. The link can point to logs elsewhere on the disk.'
        return 0
    }
    return (Remove-Measured 'job store' @($Path))
}

# The store the runner uses. The registered task carries it in its own
# arguments, so it is one definition rather than a copy that can disagree.
function Get-RegisteredJobStore([string]$Name) {
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    if (-not $t) { return '' }
    foreach ($a in @($t.Actions)) {
        $argText = "$($a.Arguments)"
        if ($argText -match '-Store\s+"([^"]+)"') { return $Matches[1] }
        if ($argText -match '-Store\s+(\S+)') { return $Matches[1] }
    }
    return ''
}

# Set before use. No guest script sets StrictMode, so an unset variable would
# read as $false here and the check would pass by accident.
$jobRunnerUp = $false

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

# Fail cleanup if job files remain. They can contain build data
# from this guest. dr-layer provision reports the phase as FAILED
# and exits with status 1.
$jobStore = $JobStore
$jobStoreFrom = 'the -JobStore argument'
if (-not $jobStore) {
    $jobStore = Get-RegisteredJobStore $JobTask
    $jobStoreFrom = "the $JobTask task"
}
if (-not $jobStore) {
    $jobStore = 'C:\Draugr\jobs'
    $jobStoreFrom = 'the default, because no task is registered'
}
Write-Host ("  job store   {0}  (from {1})" -f $jobStore, $jobStoreFrom)

# Stop the runner before deleting its store. A job that starts during cleanup
# writes a new log into a directory this has already counted, and the image
# then carries it.
if (-not $WhatIfOnly) {
    $runnerTask = Get-ScheduledTask -TaskName $JobTask -ErrorAction SilentlyContinue
    if ($runnerTask) {
        Stop-ScheduledTask -TaskName $JobTask -ErrorAction SilentlyContinue
        Disable-ScheduledTask -TaskName $JobTask -ErrorAction SilentlyContinue | Out-Null
        $after = Get-ScheduledTask -TaskName $JobTask -ErrorAction SilentlyContinue
        if ($after -and "$($after.State)" -eq 'Running') {
            Write-Host '  the visible job runner is still running'
            $script:jobRunnerUp = $true
        } else {
            Write-Host ("  stopped and disabled the {0} task" -f $JobTask)
        }
    }
}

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

# Finish the other cleanup steps first. Report any job store
# problem before the operator saves the image.
if (-not $WhatIfOnly -and $jobStoreLinked) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED. The job store path contains a junction or symbolic link. {0}" -f $jobStore) -ForegroundColor Red
    Write-Host '  Job logs at the link target can remain in the image.'
    Write-Host '  Inspect the target and put the job store in a real directory at that path.'
    Write-Host '  Then run cleanup again.'
    exit 1
}
# Count again, after every other step. The first count was taken before the
# rest of cleanup ran, and a job that was still finishing then could have
# written since.
if (-not $WhatIfOnly -and $jobsLeft -eq 0) { $jobsLeft = Get-FileCount @($jobStore) }

if (-not $WhatIfOnly -and $jobRunnerUp) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED. The {0} task is still running." -f $JobTask) -ForegroundColor Red
    Write-Host '  A job that starts during cleanup leaves its log in the image.'
    Write-Host '  Stop it, then run cleanup again.'
    exit 1
}
if (-not $WhatIfOnly -and $jobsLeft -lt 0) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED. The job store could not be read. {0}" -f $jobStore) -ForegroundColor Red
    Write-Host '  Cleanup cannot report an unreadable directory as empty.'
    Write-Host '  Check who can read it, then run cleanup again.'
    exit 1
}
if (-not $WhatIfOnly -and $jobsLeft -gt 0) {
    Write-Host ''
    Write-Host ("Image cleanup FAILED. {0} file(s) remain in {1}." -f $jobsLeft, $jobStore) -ForegroundColor Red
    Write-Host '  Clear the job store before you save the base image.'
    Write-Host '  Run draugr-job list to see if jobs still hold logs open.'
    Write-Host '  If a running job can stop, run this command.'
    Write-Host '    draugr-job stop <id>'
    Write-Host '  Then run cleanup again. Other processes can also hold logs open briefly.'
    exit 1
}
