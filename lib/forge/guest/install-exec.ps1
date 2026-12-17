# Install a script runner in the Forge guest, so an agent can pipe a
# PowerShell script in over SSH instead of quoting one on a command line.
# lib/forge/init.ps1 runs this script in the guest. You can also run it there.
#
# The problem it solves. An agent in a mound reaches the guest with
# `ssh <vm>.forge <command>`. Everything after the host name is one string that
# travels through the agent's shell, through SSH, through cmd.exe and into
# PowerShell, and each of those four has its own idea of a quote. A script of
# any size cannot survive that, so the agent ends up writing one line at a
# time, and each line is a separate logon with its own working directory and
# its own view of any mounted share.
#
# A script on standard input has no quoting at all, no length limit, and runs
# as ONE logon, so a share mounted on line 1 is still there on line 9.
#
#   agent (session 0)  ->  draugr-exec.cmd  ->  run.ps1  (same logon)
#
# It also installs draugr-job, which inspects and stops the jobs that a
# detached launcher leaves in C:\Draugr\jobs. One installer for both, because
# they share the job store, the directory and the machine PATH entry.
#
#   powershell -ExecutionPolicy Bypass -File .\install-exec.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-exec.ps1 -VerifyOnly
#
# Afterwards, from anywhere including SSH:
#
#   ssh vm.forge draugr-exec < build.ps1
#
# init reads DRAUGR_CHANGED=0 or DRAUGR_CHANGED=1 to tell whether this
# run changed the installation.
param(
    [string]$Dir = 'C:\ProgramData\draugr-exec',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Each guest script must run alone through ssh, with no imports. Thus this is a
# copy, not shared. It goes BEFORE system32, so that the directory wins over
# each file with the same name that Windows ships.
function Add-ToMachinePath([string]$Dir, [string]$Before = "$env:SystemRoot\system32") {
    $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $parts = @($cur -split ';' | Where-Object { $_ })
    $norm = $parts | ForEach-Object { $_.TrimEnd('\').ToLower() }
    if ($norm -contains $Dir.TrimEnd('\').ToLower()) { Write-Host "  PATH already has $Dir"; return $false }
    $at = [Array]::IndexOf($norm, $Before.TrimEnd('\').ToLower())
    if ($at -lt 0) { $at = 0 }
    $new = @()
    if ($at -gt 0) { $new += $parts[0..($at - 1)] }
    $new += $Dir
    $new += $parts[$at..($parts.Count - 1)]
    [Environment]::SetEnvironmentVariable('Path', ($new -join ';'), 'Machine')
    Write-Host "  added $Dir to machine PATH before $Before"
    return $true
}

function Test-OnPath([string]$D) {
    return [bool](([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';') |
        Where-Object { $_.TrimEnd('\') -ieq $D.TrimEnd('\') })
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

# List unexpected allow entries for a directory that holds scripts.
# The report reads the access list. Actual access also depends on
# group membership, deny entries, and privileges.
# The expected set is the current account, SYSTEM, Administrators,
# and CREATOR OWNER.
function Get-StoreWriters([string]$Path) {
    $acl = $null
    try { $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop } catch { }
    if ($null -eq $acl) { return @('Draugr could not read the access list.') }
    $known = @(
        ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User.Value,
        'S-1-5-18',      # SYSTEM
        'S-1-5-32-544',  # Administrators
        'S-1-3-0'        # CREATOR OWNER
    )
    # Include rights that let an account replace scripts. Delete and
    # DeleteSubdirectoriesAndFiles can remove them. ChangePermissions
    # and TakeOwnership can give the account write access.
    $rights = [System.Security.AccessControl.FileSystemRights]
    $wanted = [int](
        $rights::Write -bor
        $rights::Delete -bor
        $rights::DeleteSubdirectoriesAndFiles -bor
        $rights::ChangePermissions -bor
        $rights::TakeOwnership)
    $out = @()
    foreach ($ace in @($acl.Access)) {
        if ("$($ace.AccessControlType)" -ne 'Allow') { continue }
        if (-not ([int]$ace.FileSystemRights -band $wanted)) { continue }
        $sid = "$($ace.IdentityReference)"
        try {
            $sid = $ace.IdentityReference.Translate(
                [System.Security.Principal.SecurityIdentifier]).Value
        } catch { }
        if ($known -contains $sid) { continue }
        $out += ("{0} ({1})" -f $ace.IdentityReference, $ace.FileSystemRights)
    }
    return $out
}

# Print the same access report during installation and verification.
function Show-StoreAccess([string]$Path, [string]$What = 'job store') {
    $owner = '(unreadable)'
    try { $owner = (Get-Acl -LiteralPath $Path -ErrorAction Stop).Owner } catch { }
    Write-Host ("  {0,-11} owner {1}" -f $What, $owner)
    $writers = @(Get-StoreWriters $Path)
    if ($writers.Count -eq 0) { return }
    Write-Host "  The $What holds scripts that this account runs."
    Write-Host '  Review these entries for write access or related rights.'
    foreach ($w in $writers) { Write-Host "          $w" }
    Write-Host "  If an unexpected account can write there, move the $What."
    Write-Host '  Use a location that only this account and administrators can write to.'
    Write-Host '  Actual access also depends on group membership and deny entries.'
}

$runner = Join-Path $Dir 'run.ps1'
$trigger = Join-Path $Dir 'draugr-exec.cmd'
$job = Join-Path $Dir 'job.ps1'
$jobTrigger = Join-Path $Dir 'draugr-job.cmd'

# Data the agent reads lives under C:\Draugr, which is the guest's convention
# and is consistent eight times each way: code in C:\ProgramData\draugr-<name>,
# agent-readable data in C:\Draugr, as shot.png and manifest.json already are.
# A job record and its logs are data the agent reads.
$jobStore = 'C:\Draugr\jobs'

if ($VerifyOnly) {
    Write-Host '--- verification ---'
    $bad = @()
    foreach ($f in @($runner, $trigger, $job, $jobTrigger)) {
        if (Test-Path $f) { Write-Host "  present     $f" }
        else { Write-Host "  MISSING     $f"; $bad += $f }
    }
    # Fail verification if a link redirects the code directory.
    if (-not (Test-PathLinkFree $Dir)) {
        Write-Host "  code dir    path contains a junction or symbolic link  $Dir"
        $bad += 'code'
    } elseif (Test-Path $Dir) {
        Show-StoreAccess $Dir 'code dir'
    }
    Write-Host ("  on PATH     {0}" -f $(if (Test-OnPath $Dir) { $Dir } else { 'NO' }))
    if (-not (Test-OnPath $Dir)) { $bad += 'PATH' }
    # Fail provisioning verification if a link redirects the job store.
    if (-not (Test-PathLinkFree $jobStore)) {
        Write-Host "  job store   path contains a junction or symbolic link  $jobStore"
        $bad += 'store'
    } elseif (Test-Path $jobStore) {
        Show-StoreAccess $jobStore
    }
    Write-Host 'DRAUGR_CHANGED=0'
    if ($bad.Count) { exit 1 }
    exit 0
}

# Check the code directory before writing the launcher scripts.
# New-Item -Force can write through a link.
if (-not (Test-PathLinkFree $Dir)) {
    Write-Host "The code directory path contains a junction or symbolic link. $Dir"
    Write-Host '  A link can redirect launcher scripts to a directory another account can write to.'
    Write-Host '  Use a real directory at the code directory path, then run this installer again.'
    exit 1
}
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
Show-StoreAccess $Dir 'code dir'
# Check the job store before creating or writing files in it.
# A link can redirect the scripts that the interactive task runs.
if (-not (Test-PathLinkFree $jobStore)) {
    Write-Host "The job store path contains a junction or symbolic link. $jobStore"
    Write-Host '  A link can redirect queued scripts to a directory another account can write to.'
    Write-Host '  Use a real directory at the job store path, then run this installer again.'
    exit 1
}
# Made now rather than on the first job, so `draugr-job list` answers before
# anything has run and the operator can find the place over VNC.
New-Item -ItemType Directory -Force -Path $jobStore | Out-Null
Show-StoreAccess $jobStore

# --- the runner ---------------------------------------------------------------
# Written from here, not shipped as its own file. Thus there is one file to copy
# into the guest, and the installed file cannot become different from the
# installer.
#
# @' '@ is LITERAL. Every $ below belongs to the generated script. An
# interpolating @" "@ would expand them here and write a file full of blanks.
$runnerBody = @'
# run.ps1: run a PowerShell script that arrived on standard input, in THIS
# logon session. draugr-exec.cmd starts it.
# Draugr made this with lib/forge/guest/install-exec.ps1. Do not edit it.
#
# The contract, because an agent reads the output of this and nothing else:
#
#   * stdout is whatever the script emitted, unchanged. Put machine-readable
#     output there.
#   * every diagnostic of this wrapper goes to stderr and begins "draugr-exec:",
#     on every line. The script's own errors also reach stderr, without that
#     prefix, which is how the two are told apart.
#   * the exit code is the script's own, passed through unchanged. 125 means
#     the wrapper itself refused, the way GNU env and timeout use it. A script
#     may of course also return 125, which is why the stderr line is what
#     tells the two apart.
#   * the script's own $ErrorActionPreference is respected. This wrapper does
#     not impose SilentlyContinue and never replays handled errors. A script
#     that handles an error and then succeeds exits 0 and says nothing.
#   * the code comes from $LASTEXITCODE, which has two consequences worth
#     knowing before the first build. Both MEASURED:
#       - a native command that fails EARLY still decides the exit code, even
#         when later statements succeed: `cmd /c exit 3` followed by a
#         successful Write-Output exits 3. So nothing quietly hides a failed
#         build. To decide the status yourself, end the script with `exit 0`.
#       - a NON-TERMINATING PowerShell error does not reach the exit code at
#         all. A failing Get-Item as the last statement exits 0, exactly as it
#         would at an interactive prompt. A script that wants those counted
#         sets `$ErrorActionPreference = 'Stop'` itself; measured, it then
#         arrives here as an exception and exits 1.
#   * STANDARD INPUT IS CONSUMED. The submitted script occupies it. MEASURED
#     over a pipe, which is what ssh gives: a child process that reads stdin
#     finds end of file. `set /p` left its variable unset, a child
#     powershell.exe read 0 characters, and `more` returned nothing. Give a
#     child a file or a here-string instead.
#     One caveat, and it cannot happen through ssh: when stdin is a seekable
#     FILE rather than a pipe, a child that SEEKS instead of reading can rewind
#     and get the submitted script back. `more` does exactly that. ssh always
#     gives a pipe, so this is a trap only when testing with a `<` redirect.
#   * $PSScriptRoot and $PSCommandPath are EMPTY, and `#Requires` is not
#     honoured. There is no script FILE: the text that arrived is compiled in
#     memory. A script that needs a directory of its own has to be given one.
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Argv = @())

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Err([string]$Line) { [Console]::Error.WriteLine("draugr-exec: $Line") }

function Show-Usage {
    Write-Err 'run a PowerShell script that arrives on standard input.'
    Write-Err ''
    Write-Err '  ssh vm.forge draugr-exec < build.ps1'
    Write-Err ''
    Write-Err 'The whole script runs in one logon, so a share mounted on the first'
    Write-Err 'line is still mounted on the last. Standard input is consumed by the'
    Write-Err 'script itself. The exit code is the script own; 125 means this'
    Write-Err 'wrapper refused.'
}

foreach ($a in $Argv) {
    if ($a -eq '--help' -or $a -eq '-h' -or $a -eq '/?') { Show-Usage; exit 0 }
    Write-Err "unknown argument '$a'."
    Write-Err 'This command takes its script on standard input and no arguments.'
    exit 125
}

# --- the outgoing encoding ----------------------------------------------------
# MEASURED on PowerShell 5.1, and it is a silent corruption rather than a loud
# one. With the console code page left alone (437 or 850 on an English install)
# a U+2713 written to stdout leaves as the single byte 0x56: the letter V. Not
# mojibake a reader would notice, but valid text with the wrong content.
#
# [Console]::OutputEncoding is the setting that fixes it, for stdout AND
# stderr. $OutputEncoding alone was measured to change nothing: it is what
# PowerShell uses when it pipes a string into a NATIVE command's standard
# input, which is a different thing the submitted script may still need.
# So both are set, for their two separate reasons.
#
# No byte-order mark, so the first line of output stays the first line of
# output.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

# --- read the script ----------------------------------------------------------
# MEASURED: [Console]::In decodes through the console INPUT code page, which
# through ssh is never UTF-8. The three characters U+00E9 U+00FC U+2713 arrived
# as seven: U+251C U+00AE U+251C U+255D U+00D4 U+00A3 U+00F4. A script with a
# non-ASCII character in a string or a path is then wrong before it runs.
# An explicit UTF-8 StreamReader over the standard input HANDLE read the same
# bytes back as exactly those three code points.
$reader = $null
try {
    $reader = New-Object System.IO.StreamReader(
        [Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding($false)))
    $text = $reader.ReadToEnd()
} finally {
    if ($reader) { $reader.Dispose() }
}

if ([string]::IsNullOrWhiteSpace($text)) {
    Write-Err 'no script arrived on standard input.'
    Write-Err '  ssh vm.forge draugr-exec < build.ps1'
    exit 125
}

# --- run it -------------------------------------------------------------------
# The text is compiled in memory and invoked. NO TEMPORARY FILE, and that is a
# decision with three measured reasons behind it.
#
# The first draft wrote the text to a temporary .ps1 and dot-sourced it, which
# is what the plan called for, on the grounds that the two methods differ on
# exit-code propagation. MEASURED, they do not: once the invocation is wrapped
# in try/catch, both return 7 for a script that calls `exit 7`, both return 6
# for a native command that fails, and both run the block afterwards. The
# earlier reading that said otherwise was taken BEFORE the try/catch existed.
#
# With that reason gone, compiling in memory is the better of the two:
#
#   1. There is no file, so nothing can be left behind, nothing depends on
#      $env:TEMP being writable, and no new .ps1 appears on disk for a virus
#      scanner to open on every single call. In a guest running Defender, that
#      last one is a real cost and a real intermittent failure.
#   2. The byte-order-mark trap disappears. PowerShell 5.1 reads a BOM-less
#      .ps1 as ANSI, and a non-ASCII script written without one FAILS TO PARSE
#      (measured: the error showed the UTF-8 bytes as Windows-1252 mojibake).
#      Writing the text out and reading it back was an encoding round trip that
#      had to be got right. The string is already correct here, so it is not
#      made at all.
#   3. The variable-collision hazard goes with the file. Under the temp-file
#      design the cleanup read $tmp AFTER the script had had its chance to
#      assign that name -- and $tmp is a name an ordinary script really does
#      use -- so a script could send the cleanup at its own path and leave the
#      real file behind. With no file there is no cleanup and nothing of this
#      wrapper's is read after the script runs except $LASTEXITCODE, which a
#      script may legitimately set.
#
# `&` rather than `.` for the invocation, because a child scope is the closer
# match to "run this script" and keeps the submitted script away from this
# file's variables. That is defence in depth and NOT what makes the above
# safe: measured, dot-sourcing the same block reports the same exit code for a
# script that assigns every variable here. The claim is kept this small on
# purpose, because the first version of this comment said the scope was what
# removed the hazard, and a mutation run showed it was not.
#
# What it costs, both measured and both acceptable: an error reports
# "At line:3 char:1" rather than naming a temporary file that is deleted
# anyway, and $PSScriptRoot is empty instead of pointing at $env:TEMP, which
# was a wrong answer rather than a useful one.
#
# try/catch, because an uncaught throw escapes the invocation either way, and
# because [scriptblock]::Create raises a PARSE error from the submitted text
# here rather than at the call. Both are terminating, so one catch covers them.
#
# Hand the script the error preference a typed session would have, not this
# wrapper's Stop. Under Stop a non-terminating error in the script would become
# terminating and land in the catch below, which is not what the same lines
# would do typed at a prompt.
$ErrorActionPreference = 'Continue'

# Start from a known value, so what is reported below is something the SCRIPT
# set. In PowerShell $LASTEXITCODE keeps the last native exit code and is not
# reset per statement, so without this the value could only ever come from
# somewhere other than the script. In a fresh -File process it happens to be
# $null, which the guard at the end turns into 0; this makes that explicit
# rather than depending on it.
$global:LASTEXITCODE = 0

$DraugrExecCode = 0
try {
    & ([scriptblock]::Create($text))
    $DraugrExecCode = $LASTEXITCODE
} catch {
    $DraugrExecCode = 1
    Write-Err 'the script raised an unhandled exception.'
    Write-Err ('  ' + $_.Exception.Message)
    # One Write-Err per line, so EVERY line of a wrapper diagnostic begins
    # "draugr-exec:" at column 0. Replacing the newlines inside a single string
    # indents the continuation lines past the prefix instead, and a reader
    # grepping for the prefix then misses them.
    if ($_.InvocationInfo) {
        foreach ($l in ("$($_.InvocationInfo.PositionMessage)" -split "`r?`n")) {
            if ($l.Trim()) { Write-Err ('  ' + $l.TrimEnd()) }
        }
    }
}

# $LASTEXITCODE only, and deliberately NOT $? as well.
#
# The review asked for both to be captured, and for a command SPLICED INTO a
# wrapper, which is the shape dr_forge_exec uses, that is right: there $?
# reports the command's own last statement. It is not right here.
#
# MEASURED: after the invocation, $? was True for every failing last statement
# tried -- a failing Get-Item, a Get-ChildItem on a missing drive, a
# Write-Error, a bare $false, and a native command that returned 0 followed by
# a Write-Error. $? reports whether the INVOCATION succeeded, not what the
# script did, so it carries no information about the script. The ways the
# invocation itself can fail, a text that will not parse among them, are all
# TERMINATING and arrive in the catch above.
#
# So a line like `if (-not $ok -and $code -eq 0) { $code = 1 }` would never
# run, and the comment above it would be claiming a guard that does not exist.
if ($null -eq $DraugrExecCode) { $DraugrExecCode = 0 }
exit $DraugrExecCode
'@

# Compare the file before writing. init then reports a change only when
# the runner needs an update.
$changed = $false
if ((-not (Test-Path $runner)) -or ((Get-Content $runner -Raw) -ne ($runnerBody + "`r`n"))) {
    Set-Content -Path $runner -Value $runnerBody -Encoding UTF8
    Write-Host "wrote $runner"
    $changed = $true
} else {
    Write-Host "already current: $runner"
}

# --- the half that each agent calls -------------------------------------------
# cmd, not PowerShell. cmd.exe is the sshd default shell, so this is the
# simplest common way to "run one thing through ssh", and an agent that knows
# nothing about this machine can still call it. It exists only to start
# PowerShell; it passes its own standard input through unchanged.
#
# No setlocal: this sets no variable, and %ERRORLEVEL% on the last line expands
# when that line is reached, which is after powershell.exe has returned.
$triggerBody = @"
@echo off
rem draugr-exec: run a PowerShell script that arrives on standard input.
rem Draugr made this with lib/forge/guest/install-exec.ps1. Do not edit it.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$runner" %*
exit /b %ERRORLEVEL%
"@
if ((-not (Test-Path $trigger)) -or ((Get-Content $trigger -Raw) -ne ($triggerBody + "`r`n"))) {
    Set-Content -Path $trigger -Value $triggerBody -Encoding ASCII
    Write-Host "wrote $trigger"
    $changed = $true
} else {
    Write-Host "already current: $trigger"
}

# --- the job inspector --------------------------------------------------------
# Keep the job inspector separate from run.ps1. The visible runner
# calls it to prune finished jobs when the queue empties. It holds
# the queue lock during pruning.
$jobBody = @'
# job.ps1: inspect and stop the jobs a detached launcher leaves in the store.
# draugr-job.cmd starts it.
# Draugr made this with lib/forge/guest/install-exec.ps1. Do not edit it.
#
# It never LAUNCHES anything. There is exactly one place per mode where a job
# is created, and this is not it. It is also not a session: nothing here stays
# attached to a running process, and `wait` is deliberately absent, because
# waiting is the synchronous launchers' job and a wait here would be a session
# by another name.
#
#   draugr-job list                  one line per job, newest first
#   draugr-job list --json           an array of records
#   draugr-job status <id>           the record as text, with the guest's offset
#   draugr-job status <id> --json    the record
#   draugr-job log <id> [--stderr] [--tail N]
#   draugr-job stop <id>
#   draugr-job prune [--all]         apply retention to finished jobs
#
# Exit codes, because an agent reads this and a status has to be
# distinguishable from a failure:
#
#   0    the verb did what it says
#   1    the job id is not in the store
#   125  draugr-job itself refused: a bad verb, a missing argument, no store
#
# 125 is the same code draugr-exec uses for its own refusals, so one rule
# covers the family, and as there every diagnostic line begins "draugr-job:".
param(
    [Parameter(Position = 0)][string]$Verb,
    [Parameter(Position = 1)][string]$Id,
    # Where the store is. The default is the real one and an agent never passes
    # this; it is here so the tests can build a store of their own instead of
    # writing into the guest's. capture.ps1 takes -Out for the same reason.
    [string]$Store = 'C:\Draugr\jobs',
    # Use the same mutex name as the visible runner. Stop takes
    # this lock so that a job cannot start while it is canceled.
    # tests/forge.bats keeps the two names in sync.
    [string]$QueueMutex = 'Global\draugr-visible-queue',
    [int]$LockWaitSeconds = 10,
    # Set how long stop waits for the process to end.
    [int]$ConfirmSeconds = 10,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Argv = @()
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Same two encodings, and for the same measured reasons as run.ps1: with the
# console code page left alone a U+2713 leaves stdout as the single byte 0x56,
# the letter V, and a path with a non-ASCII character in a record would come
# back wrong rather than obviously broken.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

# The two retention numbers, and they are COUNTS rather than ages because this
# guest is often off for days at a time. An age rule either deletes a burst of
# history the moment the guest comes back, or keeps everything through a long
# gap. A count is predictable about disk either way.
$KeepLogs = 20
$KeepRecords = 200

function Write-Err([string]$Line) { [Console]::Error.WriteLine("draugr-job: $Line") }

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

# Check the store path before any verb can read or remove files.
if (-not (Test-PathLinkFree $Store)) {
    Write-Err "The job store path contains a junction or symbolic link. $Store"
    Write-Err '  Draugr skipped the job command. Use a real directory at the job store path.'
    exit 125
}

function Show-Usage {
    Write-Err 'inspect and stop detached Forge jobs.'
    Write-Err ''
    Write-Err '  draugr-job list [--json]'
    Write-Err '  draugr-job status <id> [--json]'
    Write-Err '  draugr-job log <id> [--stderr] [--tail N]'
    Write-Err '  draugr-job stop <id>'
    Write-Err '  draugr-job prune [--all]'
    Write-Err ''
    Write-Err 'It never starts a job. draugr-visible --detach does that.'
}

# --- the queue lock -----------------------------------------------------------
#
# Use the mutex from install-visible.ps1. If its holder exits,
# .NET gives the lock to the waiter with AbandonedMutexException
# when another handle keeps the object alive. If the last handle
# closes, the next waiter creates a new mutex.
#
# The runner holds the lock until it exits when the queue is empty.
function Enter-Queue($Name, [int]$WaitSeconds) {
    $m = New-Object System.Threading.Mutex($false, $Name)
    try {
        if ($m.WaitOne([timespan]::FromSeconds($WaitSeconds))) { return $m }
    } catch [System.Threading.AbandonedMutexException] {
        return $m
    }
    $m.Dispose()
    return $null
}

function Exit-Queue($M) {
    if ($null -eq $M) { return }
    try { $M.ReleaseMutex() } catch { }
    $M.Dispose()
}

# The process to stop, or nothing and a reason.
#
# Test-JobAlive above answers "is this job running", and when it cannot tell it
# answers yes, because reporting a running job as finished is its own kind of
# wrong. Killing is different: an unverifiable identity must stop the kill, not
# proceed on a guess. So this is a separate, stricter question, and it returns
# the Process object it verified rather than the number, so the caller can act
# on the same handle instead of looking the number up again.
function Get-VerifiedJobProcess($Rec) {
    if ($null -eq $Rec.pid) {
        return @{ Process = $null; Reason = '' }
    }
    $p = Get-Process -Id $Rec.pid -ErrorAction SilentlyContinue
    if (-not $p) {
        return @{ Process = $null; Reason = '' }
    }
    $began = $null
    try { $began = $p.StartTime.ToUniversalTime() } catch {
        return @{ Process = $null; Reason = ("could not read the creation time of process " +
            "$($Rec.pid), so Draugr did not stop it") }
    }
    if ($null -ne $Rec.startedTicksUtc) {
        if ([int64]$Rec.startedTicksUtc -ne $began.Ticks) {
            return @{ Process = $null; Reason = ("process $($Rec.pid) is not this job's process any " +
                'more; its number has been reused, and Draugr did not stop it') }
        }
        return @{ Process = $p; Reason = '' }
    }
    # A record written before startedTicksUtc existed. startedUtc comes from
    # the same Process.StartTime, truncated to whole seconds, so comparing it
    # is still exact to the second. That is not the window Test-JobAlive falls
    # back to: a reused number has to have been created in the same second as
    # the job's own process to pass here.
    if ($null -eq $Rec.startedUtc) {
        return @{ Process = $null; Reason = ("job record has no process creation time, so process " +
            "$($Rec.pid) cannot be confirmed as this job's; Draugr did not stop it") }
    }
    if ($began.ToString('yyyy-MM-ddTHH:mm:ssZ') -ne "$($Rec.startedUtc)") {
        return @{ Process = $null; Reason = ("process $($Rec.pid) is not this job's process any " +
            'more; its number has been reused, and Draugr did not stop it') }
    }
    return @{ Process = $p; Reason = '' }
}

# --- reading the store --------------------------------------------------------

# Newest first. The job id begins with a UTC timestamp in a fixed width, so
# sorting by name sorts by time and nothing has to be parsed to order the list.
function Get-JobDirs {
    if (-not (Test-Path $Store)) { return @() }
    # Skip linked job directories in every verb, including prune.
    return @(Get-ChildItem -LiteralPath $Store -Directory -ErrorAction SilentlyContinue |
        Where-Object { -not (Test-ReparsePoint $_.FullName) } |
        Sort-Object -Property Name -Descending)
}

# $null for a directory with no readable record, so a half-created job or one
# someone deleted a file from is skipped rather than crashing the listing.
function Read-Record($Dir) {
    $p = Join-Path $Dir.FullName 'status.json'
    if (-not (Test-Path $p)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($p, (New-Object System.Text.UTF8Encoding($false)))
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

# Is the process named by the record still our job's process?
#
# A PID ALONE IS NOT ENOUGH. Windows reuses process ids, so a long-dead job
# whose number came round again would report itself as running, and an agent
# would wait for it forever. The start time settles it: a process that started
# BEFORE the job was recorded as started is a different process wearing the
# same number.
function Test-JobAlive($Rec) {
    if ($null -eq $Rec.pid) { return $false }
    $p = Get-Process -Id $Rec.pid -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    # The creation time at full precision settles it outright: both sides read
    # the same Process.StartTime, so the two values are equal or this is a
    # different process wearing the same number. No window is needed and none
    # is allowed.
    if ($null -ne $Rec.startedTicksUtc) {
        try {
            return ([int64]$Rec.startedTicksUtc -eq $p.StartTime.ToUniversalTime().Ticks)
        } catch {
            return $false
        }
    }
    if ($null -eq $Rec.startedUtc) { return $true }
    try {
        $started = [datetime]::Parse($Rec.startedUtc, [cultureinfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $began = $p.StartTime.ToUniversalTime()
        # A WINDOW, and not a floor. A launcher records startedUtc as it starts
        # the process, so the two times are close together. A floor rejects a
        # process that was already running when the job began, but accepts one
        # that started afterwards -- and that is the reuse that happens: the
        # job's process dies, the number comes round again later, and the new
        # process started after the job did.
        #
        # One minute below, because that side is clock skew only: the same
        # clock read twice. Five minutes above, because a scheduled task does
        # not always start its process the moment it is told to, and a visible
        # job is started by a task.
        #
        # The limit, stated rather than hidden: a number reused within five
        # minutes of the job's own start is not told apart by this means. That
        # is why startedTicksUtc exists and is preferred above. Only a record
        # written before that field existed reaches this line. `stop` never
        # uses this window: it compares the creation time to the second and
        # refuses when that does not match. See Get-VerifiedJobProcess.
        return ($began -ge $started.AddMinutes(-1) -and $began -le $started.AddMinutes(5))
    } catch {
        return $true
    }
}

# 'lost' is DERIVED here and never stored, because the thing that would write
# it is the process that died. A reader is the only one that can report it.
function Resolve-State($Rec) {
    if ($null -eq $Rec) { return 'unknown' }
    if ($Rec.state -ne 'started') { return "$($Rec.state)" }
    if ($null -ne $Rec.endedUtc) { return "$($Rec.state)" }
    if (Test-JobAlive $Rec) { return 'started' }
    return 'lost'
}

# accepted and started are not terminal, so pruning must never touch them.
# stopped IS terminal: the job is not running and will not run again.
function Test-Terminal($Rec) {
    $s = Resolve-State $Rec
    return ($s -eq 'exited' -or $s -eq 'stopped' -or $s -eq 'lost')
}

function Find-Job([string]$WantId) {
    if ([string]::IsNullOrWhiteSpace($WantId)) {
        Write-Err 'this verb needs a job id.  draugr-job list'
        exit 125
    }
    $d = Get-JobDirs | Where-Object { $_.Name -eq $WantId }
    if (-not $d) {
        Write-Err "no job '$WantId' in $Store."
        Write-Err '  draugr-job list'
        exit 1
    }
    return @($d)[0]
}

# --- printing -----------------------------------------------------------------

# Shown once, on its own line, and not per field. Every stored time is UTC, and
# a reader comparing against their own clock needs to know by how much; they do
# not need it repeated six times.
function Get-OffsetLine {
    $off = [System.TimeZoneInfo]::Local.GetUtcOffset([datetime]::UtcNow)
    $sign = '+'
    if ($off.Ticks -lt 0) { $sign = '-' }
    return ("times are UTC; this guest is at UTC{0}{1:00}:{2:00} ({3})" -f
        $sign, [math]::Abs($off.Hours), [math]::Abs($off.Minutes),
        [System.TimeZoneInfo]::Local.Id)
}

function Format-Line($Rec, $Dir) {
    if ($null -eq $Rec) { return ("{0,-26}  {1,-9}  (no readable record)" -f $Dir.Name, '?') }
    $code = ''
    if ($null -ne $Rec.exitCode) { $code = "exit $($Rec.exitCode)" }
    return ("{0,-26}  {1,-9}  {2,-8}  {3,-9}  {4}" -f
        $Rec.id, (Resolve-State $Rec), $Rec.mode, $code, $Rec.acceptedUtc)
}

function Show-Status($Rec, $Dir) {
    if ($null -eq $Rec) {
        Write-Output ("id          {0}" -f $Dir.Name)
        Write-Output  'state       unknown (no readable status.json)'
        return
    }
    $state = Resolve-State $Rec
    Write-Output ("id          {0}" -f $Rec.id)
    Write-Output ("state       {0}" -f $state)
    if ($state -eq 'lost') {
        Write-Output  '            it recorded a start and its process is gone with no end.'
        Write-Output  '            Nothing wrote a result, so there is no exit code to report.'
    }
    Write-Output ("mode        {0}" -f $Rec.mode)
    if ($null -ne $Rec.exitCode) { Write-Output ("exit code   {0}" -f $Rec.exitCode) }
    Write-Output ("accepted    {0}" -f $Rec.acceptedUtc)
    if ($null -ne $Rec.startedUtc) { Write-Output ("started     {0}" -f $Rec.startedUtc) }
    if ($null -ne $Rec.endedUtc)   { Write-Output ("ended       {0}" -f $Rec.endedUtc) }
    if ($null -ne $Rec.cwd)        { Write-Output ("cwd         {0}" -f $Rec.cwd) }
    if ($null -ne $Rec.pid)        { Write-Output ("pid         {0}" -f $Rec.pid) }
    if ($null -ne $Rec.taskName)   { Write-Output ("task        {0}" -f $Rec.taskName) }

    # Say whether each log is there, and say when it was capped. A log that
    # stops without saying it stopped is worse than no log, because the reader
    # concludes the build stopped there.
    foreach ($pair in @(@{ n = 'stdout'; p = $Rec.stdoutPath; t = $Rec.stdoutTruncatedAtBytes },
                        @{ n = 'stderr'; p = $Rec.stderrPath; t = $Rec.stderrTruncatedAtBytes })) {
        if ($null -eq $pair.p) { continue }
        if (Test-Path $pair.p) {
            $len = (Get-Item -LiteralPath $pair.p).Length
            # Use the cap saved in the job record at submission.
            $cap = 0
            if ($null -ne $Rec.logCapBytes) { $cap = [int]$Rec.logCapBytes }
            $note = ''
            if ($null -ne $pair.t) {
                # The original size is in $pair.t. The log keeps its newest bytes.
                $note = "  TRUNCATED. The log had $($pair.t) bytes. Draugr kept the end."
            } elseif ($cap -gt 0 -and $len -gt $cap) {
                # Wait for the job to close the file before trimming the log.
                $note = "  over the $cap-byte cap. Draugr trims the beginning when the job ends."
            }
            Write-Output ("{0,-11} {1} ({2} bytes){3}" -f $pair.n, $pair.p, $len, $note)
        } else {
            Write-Output ("{0,-11} reclaimed by pruning; the record outlives the log" -f $pair.n)
        }
    }
    Write-Output ''
    Write-Output (Get-OffsetLine)
}

# --- the verbs ----------------------------------------------------------------

$wantJson = $false
$wantStderr = $false
$tail = 0
$all = $false

# if/elseif rather than switch, because PowerShell's switch evaluates every
# condition unless a case breaks out, and `break` and `continue` inside a
# switch that is inside a loop do not read the way they look. An option parser
# is the wrong place to be clever.
#
# --tail takes the NEXT argument and that argument must be a number. An earlier
# version accepted any bare number anywhere, which made --tail decorative and
# would have read `draugr-job log <id> --stderr 50` as a tail of 50 whether the
# caller meant it or not.
for ($i = 0; $i -lt $Argv.Count; $i++) {
    $a = $Argv[$i]
    if ($a -eq '--json') { $wantJson = $true }
    elseif ($a -eq '--stderr') { $wantStderr = $true }
    elseif ($a -eq '--all') { $all = $true }
    elseif ($a -eq '--tail') {
        $i++
        if ($i -ge $Argv.Count -or $Argv[$i] -notmatch '^[1-9][0-9]*$') {
            Write-Err '--tail needs a number of lines, for example --tail 50.'
            exit 125
        }
        $tail = [int]$Argv[$i]
    }
    elseif ($a -eq '--help' -or $a -eq '-h' -or $a -eq '/?') { Show-Usage; exit 0 }
    else {
        Write-Err "unknown option '$a'."
        Show-Usage
        exit 125
    }
}

if ($Verb -eq '--help' -or $Verb -eq '-h' -or $Verb -eq '/?') { Show-Usage; exit 0 }

switch ($Verb) {

'list' {
    $dirs = Get-JobDirs
    if ($wantJson) {
        $recs = @()
        foreach ($d in $dirs) {
            $r = Read-Record $d
            if ($null -eq $r) { continue }
            # The derived state goes into the JSON too, so a machine reader and
            # a human reader never disagree about whether a job is lost.
            $r | Add-Member -NotePropertyName resolvedState -NotePropertyValue (Resolve-State $r) -Force
            $recs += $r
        }
        # -InputObject, and not the pipeline. The single-element unwrap that
        # PowerShell 5.1 is warned about is a PIPELINE effect: measured on
        # 5.1.26100.9818, `$recs | ConvertTo-Json` answers with an OBJECT when
        # the store holds one job and with NOTHING AT ALL when it is empty,
        # while `ConvertTo-Json -InputObject $recs` keeps the array in both
        # cases. An agent parsing an object where it expects a list gets an
        # error it cannot act on, so the form matters more than it looks.
        #
        # -Depth because ConvertTo-Json stops at 2 levels by default and
        # silently replaces anything deeper with its type name.
        Write-Output (ConvertTo-Json -InputObject $recs -Depth 6)
        exit 0
    }
    if (-not $dirs.Count) {
        Write-Output "no jobs in $Store"
        exit 0
    }
    Write-Output ("{0,-26}  {1,-9}  {2,-8}  {3,-9}  {4}" -f 'ID', 'STATE', 'MODE', 'CODE', 'ACCEPTED (UTC)')
    foreach ($d in $dirs) { Write-Output (Format-Line (Read-Record $d) $d) }
    Write-Output ''
    Write-Output (Get-OffsetLine)
    exit 0
}

'status' {
    $d = Find-Job $Id
    $r = Read-Record $d
    if ($wantJson) {
        if ($null -eq $r) {
            Write-Err "job '$($d.Name)' has no readable status.json."
            exit 1
        }
        $r | Add-Member -NotePropertyName resolvedState -NotePropertyValue (Resolve-State $r) -Force
        Write-Output (ConvertTo-Json -InputObject $r -Depth 6)
        exit 0
    }
    Show-Status $r $d
    exit 0
}

'log' {
    $d = Find-Job $Id
    $r = Read-Record $d
    $leaf = 'stdout.log'
    if ($wantStderr) { $leaf = 'stderr.log' }
    $p = Join-Path $d.FullName $leaf
    if (-not (Test-Path $p)) {
        Write-Err "no $leaf for '$($d.Name)'."
        Write-Err '  Pruning reclaims logs before records, so an old job can have a status and no log.'
        exit 1
    }
    if ($tail -gt 0) { Get-Content -LiteralPath $p -Tail $tail }
    else { Get-Content -LiteralPath $p }
    # The truncation note goes to stderr, so it cannot be mistaken for part of
    # the log by something reading stdout.
    if ($null -ne $r) {
        $t = $r.stdoutTruncatedAtBytes
        if ($wantStderr) { $t = $r.stderrTruncatedAtBytes }
        if ($null -ne $t) {
            # Report the original size and say which part remains.
            Write-Err "Log TRUNCATED. It had $t bytes. Draugr kept the end."
        }
    }
    exit 0
}

'stop' {
    $d = Find-Job $Id
    # Hold the queue lock from the status read through the final write.
    # If stop wins the lock first, the runner sees the canceled state.
    # If the runner wins first, it records the PID before stop reads it.
    $m = Enter-Queue $QueueMutex $LockWaitSeconds
    if ($null -eq $m) {
        Write-Err "Could not acquire the queue lock '$QueueMutex' within $LockWaitSeconds seconds."
        Write-Err '  Nothing was changed. Run draugr-job status to see the current job state.'
        exit 1
    }
    # Each path releases the mutex before exit. Windows also releases
    # it if this process ends while holding it.
    $r = Read-Record $d
    if ($null -eq $r) {
        Exit-Queue $m
        Write-Err "job '$($d.Name)' has no readable status.json, so there is nothing to stop."
        exit 1
    }
    # Already terminal is 0 and says so, not an error. The caller's goal is
    # "this job is not running", and it is not running.
    if (Test-Terminal $r) {
        Exit-Queue $m
        Write-Output ("{0} is already {1}; nothing to stop" -f $r.id, (Resolve-State $r))
        exit 0
    }
    # Stop the scheduled task first so it releases its slot.
    # Collect errors from both the task and process stop.
    $trouble = @()
    if ($null -ne $r.taskName) {
        $t = Get-ScheduledTask -TaskName "$($r.taskName)" -ErrorAction SilentlyContinue
        if ($t) {
            try { Stop-ScheduledTask -TaskName "$($r.taskName)" -ErrorAction Stop }
            catch { $trouble += "could not stop the task '$($r.taskName)': $($_.Exception.Message)" }
        }
    }
    $verified = Get-VerifiedJobProcess $r
    # An unverifiable process ends the stop. Recording the stopped state here
    # would say the job is finished while its process keeps running, and
    # nothing would come back to it: stopped is terminal, so status reports it
    # as finished and pruning may reclaim its directory.
    if ($verified.Reason) {
        Exit-Queue $m
        Write-Err ("job '$($r.id)': " + $verified.Reason)
        foreach ($line in $trouble) { Write-Err "  $line" }
        Write-Err '  The job record is unchanged and still shows the started state.'
        Write-Err "  Check process $($r.pid) yourself, and stop it if it is this job's."
        exit 1
    }
    if ($null -ne $verified.Process) {
        $target = $verified.Process
        # Kill through the object whose creation time was just checked. Going
        # back to the number would ask the operating system to resolve it a
        # second time, and the answer can differ from the one that was verified.
        try { $target.Kill() }
        catch { $trouble += "could not stop process $($r.pid): $($_.Exception.Message)" }
        # Wait for the process to end. A kill returns while the process is
        # still shutting down.
        $deadline = [datetime]::UtcNow.AddSeconds($ConfirmSeconds)
        while ((-not $target.HasExited) -and ([datetime]::UtcNow -lt $deadline)) {
            Start-Sleep -Milliseconds 200
        }
        if (-not $target.HasExited) {
            Exit-Queue $m
            Write-Err "job '$($r.id)' is still running as process $($r.pid) after $ConfirmSeconds seconds."
            foreach ($line in $trouble) { Write-Err "  $line" }
            Write-Err '  The job record still shows the started state.'
            exit 1
        }
    }
    $now = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $r | Add-Member -NotePropertyName state -NotePropertyValue 'stopped' -Force
    $r | Add-Member -NotePropertyName endedUtc -NotePropertyValue $now -Force
    # Written to a temporary name and renamed. A reader polling for the record
    # otherwise reads a half-written one, and that race almost never gives a
    # damaged read until the one time it matters. capture.ps1 moves shot.png
    # into place for the same reason.
    $sp = Join-Path $d.FullName 'status.json'
    $tmp = "$sp.tmp"
    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $r -Depth 6),
        (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $sp -Force
    Exit-Queue $m
    # Report errors from the stop attempts after saving the final state.
    foreach ($line in $trouble) { Write-Err $line }
    Write-Output ("{0} stopped" -f $r.id)
    exit 0
}

'prune' {
    # A job directory is named for its id: a fixed-width UTC timestamp and a
    # four-character suffix. Pruning runs by itself whenever the queue drains,
    # and it deletes recursively, so it may only delete directories it
    # recognizes. An operator can point -Store at a directory of their own,
    # and anything else in there is not Draugr's to remove.
    $jobDirName = '\A\d{8}T\d{6}Z-[0-9a-f]{4}\z'
    $dirs = Get-JobDirs
    $terminal = @()
    $unknown = @()
    $noRecord = 0
    $held = 0
    foreach ($d in $dirs) {
        if ($d.Name -notmatch $jobDirName) { $unknown += $d; continue }
        $r = Read-Record $d
        # A job directory with no readable record is terminal for this
        # purpose: nothing can be running under it, and leaving it forever
        # would mean a half-created job never gets reclaimed. The name is what
        # says it is Draugr's to reclaim.
        if ($null -eq $r) { $noRecord++; $terminal += $d; continue }
        if (Test-Terminal $r) { $terminal += $d }
        else { $held++ }
    }
    $logsGone = 0
    $recsGone = 0
    $failed = 0
    for ($i = 0; $i -lt $terminal.Count; $i++) {
        $d = $terminal[$i]
        if ($all -or $i -ge $KeepRecords) {
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
            # Count what went, not what was attempted. A locked log leaves the
            # directory in place, and a count that rises anyway reports a store
            # as reclaimed while the files are still in it.
            if (Test-Path -LiteralPath $d.FullName) {
                $failed++
                Write-Err ("could not remove the job directory {0}" -f $d.Name)
            } else {
                $recsGone++
            }
            continue
        }
        if ($i -ge $KeepLogs) {
            foreach ($leaf in @('stdout.log', 'stderr.log')) {
                $p = Join-Path $d.FullName $leaf
                if (Test-Path $p) {
                    Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
                    if (Test-Path -LiteralPath $p) {
                        $failed++
                        Write-Err ("could not remove {0} of job {1}" -f $leaf, $d.Name)
                    } else {
                        $logsGone++
                    }
                }
            }
        }
    }
    Write-Output ("pruned: {0} job directories removed, {1} logs reclaimed" -f $recsGone, $logsGone)
    if ($failed -gt 0) {
        Write-Output ("{0} item(s) could not be removed and are still in the store" -f $failed)
    }
    if ($noRecord -gt 0) {
        Write-Output ("{0} job director(ies) had no readable record" -f $noRecord)
    }
    if ($unknown.Count -gt 0) {
        # Named, never deleted. Something that is not a job in the job store is
        # worth an operator's attention, and is not Draugr's to remove.
        Write-Output ("{0} director(ies) in the store are not jobs and were left alone:" -f $unknown.Count)
        foreach ($d in $unknown) { Write-Output ("  " + $d.Name) }
    }
    Write-Output ("kept: logs for the newest {0} finished jobs, records for the newest {1}" -f
        $KeepLogs, $KeepRecords)
    if ($held) { Write-Output ("left alone: {0} job(s) not in a terminal state" -f $held) }
    exit 0
}

default {
    if ([string]::IsNullOrWhiteSpace($Verb)) { Write-Err 'no verb given.' }
    else { Write-Err "unknown verb '$Verb'." }
    Show-Usage
    exit 125
}

}
'@
if ((-not (Test-Path $job)) -or ((Get-Content $job -Raw) -ne ($jobBody + "`r`n"))) {
    Set-Content -Path $job -Value $jobBody -Encoding UTF8
    Write-Host "wrote $job"
    $changed = $true
} else {
    Write-Host "already current: $job"
}

$jobTriggerBody = @"
@echo off
rem draugr-job: inspect and stop detached Forge jobs.
rem Draugr made this with lib/forge/guest/install-exec.ps1. Do not edit it.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$job" %*
exit /b %ERRORLEVEL%
"@
if ((-not (Test-Path $jobTrigger)) -or
    ((Get-Content $jobTrigger -Raw) -ne ($jobTriggerBody + "`r`n"))) {
    Set-Content -Path $jobTrigger -Value $jobTriggerBody -Encoding ASCII
    Write-Host "wrote $jobTrigger"
    $changed = $true
} else {
    Write-Host "already current: $jobTrigger"
}

if (Add-ToMachinePath $Dir) { $changed = $true }

Write-Host '--- verification ---'
Write-Host "  runner      $runner"
Write-Host "  trigger     $trigger"
Write-Host "  job script  $job"
Write-Host "  job trigger $jobTrigger"
Write-Host "  job store   $jobStore"
Write-Host ("  on PATH     {0}" -f $(if (Test-OnPath $Dir) { $Dir } else { 'NO' }))
Write-Host ''
Write-Host 'Any agent with a shell on this guest can now run:'
Write-Host '  ssh vm.forge draugr-exec < build.ps1'
Write-Host '  ssh vm.forge draugr-job list'
Write-Host 'Through ssh, the PATH change needs a NEW session.'
Write-Host ("DRAUGR_CHANGED={0}" -f $(if ($changed) { 1 } else { 0 }))
