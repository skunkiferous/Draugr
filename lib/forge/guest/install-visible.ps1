# Install the visible job runner in the Forge guest.
# lib/forge/init.ps1 runs this script in the guest. You can also run it there.
#
# SSH commands run in session 0, which has no desktop. The VNC viewer shows
# session 1. So a program an agent starts over ssh runs where the operator
# cannot see it, and when it stops in front of a dialog the one person who
# could clear it does not know it is there.
#
#   agent (session 0) -> draugr-visible.cmd -> submit.ps1 -> the scheduled task
#                                                                   |
#                                           runner.ps1 (session 1) <+
#                                                 |
#                             C:\Draugr\jobs\<id> <+  script, logs, status
#
# This is draugr-shot's mechanism with the hard-coded screenshot taken out of
# it. It installs four files and one task:
#
#   submit.ps1       session 0: takes the script on stdin and queues a job
#   runner.ps1       session 1: drains the queue, one job at a time, visibly
#   jobwrap.ps1      sets the encodings and preserves the job's exit code
#   draugr-visible.cmd  what an agent actually types
#
#   powershell -ExecutionPolicy Bypass -File .\install-visible.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-visible.ps1 -VerifyOnly
#
# Afterwards, from anywhere including ssh:
#
#   draugr-visible            < job.ps1   wait, stream the output, return its code
#   draugr-visible --detach   < job.ps1   print the job id and return at once
#   draugr-visible --check                is anybody signed in at the console?
#
# draugr-job, which install-exec.ps1 installs, reads what this leaves behind.
#
# init reads DRAUGR_CHANGED=0 or DRAUGR_CHANGED=1 to tell whether this run
# changed the installation.
param(
    [string]$Dir = 'C:\ProgramData\draugr-visible',
    # The SAME store draugr-job reads, and the one a headless detached launcher
    # would write to as well. One store, one inspector: the directory layout is
    # defined once, and tests/forge.bats checks that every file naming this path
    # spells it the same way.
    [string]$Store = 'C:\Draugr\jobs',
    [string]$TaskName = 'draugr-visible',
    # A kernel object, so session 0 and session 1 share it. Global\ because the
    # submitter runs in another session, and a session-local name would give
    # the two of them separate locks that each work perfectly and guard nothing.
    [string]$QueueMutex = 'Global\draugr-visible-queue',
    [int]$LogCapBytes = 33554432,
    # Long enough for a cold build, and configurable. MEASURED: a cold Unreal
    # Editor build took 3 h 56 min, so the two-minute limit draugr-shot uses
    # and even a two-hour one would kill a successful build. 0 means no limit.
    [int]$TimeLimitHours = 8,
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

$submit = Join-Path $Dir 'submit.ps1'
$runner = Join-Path $Dir 'runner.ps1'
$wrap = Join-Path $Dir 'jobwrap.ps1'
$trigger = Join-Path $Dir 'draugr-visible.cmd'

# The task's action and account, worked out ONCE and used twice: the
# verification below compares a registered task against these, and the install
# registers them. Two copies of the expected action would drift, and then
# verify would pass a task that install would replace.
#
# $jobScript is where draugr-job lives, which install-exec.ps1 installs. The
# runner runs it to apply retention when the queue empties, because pruning has
# exactly one definition and a second copy of the rule here would drift from
# it. The two files spell this path the same way, and tests/forge.bats checks
# that they do.
$jobScript = 'C:\ProgramData\draugr-exec\job.ps1'
$taskExec = 'powershell.exe'
$taskArgs = ("-NoProfile -ExecutionPolicy Bypass -File `"$runner`" " +
             "-Store `"$Store`" -Wrap `"$wrap`" -QueueMutex `"$QueueMutex`" " +
             "-LogCapBytes $LogCapBytes -JobScript `"$jobScript`"")
# A SID, not a name, for the two reasons install-shot.ps1 found by testing: in
# an ssh session on a machine with no domain $env:USERDOMAIN is "WORKGROUP", so
# "$env:USERDOMAIN\$env:USERNAME" does not resolve and Register-ScheduledTask
# fails with 0x80070534; and a SID survives the rename of the machine that
# lib/forge/init.ps1 performs in the same run.
$taskSid = ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User.Value

# A task's UserId comes back as a SID or as a name, depending on who registered
# it and how. Compare SIDs, or one account under two spellings reads as two.
function Resolve-Sid([string]$Id) {
    if (-not $Id) { return '' }
    try { return (New-Object System.Security.Principal.SecurityIdentifier($Id)).Value } catch { }
    try {
        return (New-Object System.Security.Principal.NTAccount($Id)).Translate(
            [System.Security.Principal.SecurityIdentifier]).Value
    } catch { }
    return $Id
}

# What, if anything, differs between the registered task and what this install
# would register. An empty result means they agree.
#
# This exists because the task runs in this account's own interactive session.
# Anything already registered under this name decides what appears on the
# operator's desktop, so it is compared rather than trusted.
function Get-TaskMismatch($Task) {
    if ($null -eq $Task) { return @('it is not registered') }
    $out = @()
    $acts = @($Task.Actions)
    if ($acts.Count -ne 1) {
        $out += ("it has {0} actions, not one" -f $acts.Count)
    } else {
        $got = "$($acts[0].Execute)".Trim().Trim('"')
        if ($got -ne $taskExec) { $out += "it runs '$got', not '$taskExec'" }
        $gotArgs = "$($acts[0].Arguments)".Trim()
        if ($gotArgs -ne $taskArgs.Trim()) {
            $out += "its arguments are not this install's"
            $out += "  registered: $gotArgs"
            $out += "  expected:   $($taskArgs.Trim())"
        }
    }
    $who = "$($Task.Principal.UserId)"
    if ((Resolve-Sid $who) -ne $taskSid) {
        $out += "it runs as '$who', which is not this account"
    }
    $lt = "$($Task.Principal.LogonType)"
    # Interactive is the whole mechanism: a window in the signed-in session.
    # Anything else runs somewhere the operator cannot see.
    if ($lt -ne 'Interactive') { $out += "its logon type is '$lt', not Interactive" }
    return $out
}

# NO `schtasks /query ... 2>$null` HERE, for the reason install-shot.ps1
# records at length: PowerShell 5.1 wraps a REDIRECTED native stderr line as a
# NativeCommandError, and the Stop preference above makes it terminating. For a
# task that does not exist, schtasks writes to stderr, so the redirect form
# threw on every first install. tests/lint-native-stderr.sh looks for it.
function Get-TaskStatus([string]$Name) {
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    if ($t) { return "$($t.State)" }
    return ''
}
function Test-OnPath([string]$D) {
    return [bool](([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';') |
        Where-Object { $_.TrimEnd('\') -ieq $D.TrimEnd('\') })
}

# Is this path a junction, a symbolic link or any other reparse point?
#
# Draugr sets no permissions on anything, so where a file IS is the only thing
# it can vouch for. A link here means the script that runs, or the directory a
# script is written into, is really somewhere else -- somewhere nobody chose
# and that another local account may be able to write. Every caller refuses
# rather than repairs.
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
# Test-ReparsePoint answers about one level, and the store is C:\Draugr\jobs:
# a junction at C:\Draugr with a plain jobs directory inside it passes a check
# of the leaf alone and still puts every job somewhere else. layerpath.ps1
# walks the levels the same way, in Test-UnderRoot, for the same reason.
#
# Below the store a leaf test is enough, because a job directory's parent is
# the store and a script's parent is that job directory, both already checked.
#
# A level that exists but cannot be read answers false. "I cannot tell" is not
# a reason to write a script somewhere and then run it.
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

# Who can write to the job store, as its access list says.
#
# The store holds scripts that are RUN: draugr-visible runs them in the
# installing account's own interactive session. An account that can write there
# chooses what runs. Draugr sets no permissions, so this reports and repairs
# nothing, and it does not fail an install either -- the cure is a store in a
# location only this account and administrators can write, not an ACL applied
# from here.
#
# WHAT THIS IS NOT: an effective-permissions calculation. It lists allow
# entries carrying write access, or a right that amounts to it, whose identity
# is outside the expected set. It does not resolve group membership, deny
# entries or privileges, so an entry below is something to look at and not a
# proven hole.
#
# The expected set: this account, SYSTEM, Administrators, and CREATOR OWNER.
function Get-StoreWriters([string]$Path) {
    $acl = $null
    try { $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop } catch { }
    if ($null -eq $acl) { return @('the access list could not be read') }
    $known = @(
        ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User.Value,
        'S-1-5-18',      # SYSTEM
        'S-1-5-32-544',  # Administrators
        'S-1-3-0'        # CREATOR OWNER
    )
    # Write alone is WriteData|AppendData|WriteExtendedAttributes|
    # WriteAttributes. Four rights outside it give the same power over a
    # directory of scripts: Delete and DeleteSubdirectoriesAndFiles allow
    # delete-and-replace, ChangePermissions allows granting yourself write,
    # and TakeOwnership allows becoming the owner and then granting it.
    # FullControl and Modify already carry the Write bits, so this only adds
    # the entries that carry one of the four alone.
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

# One place that prints it, so the install and the verification say the same
# thing in the same words.
function Show-StoreAccess([string]$Path, [string]$What = 'job store') {
    $owner = '(unreadable)'
    try { $owner = (Get-Acl -LiteralPath $Path -ErrorAction Stop).Owner } catch { }
    Write-Host ("  {0,-11} owner {1}" -f $What, $owner)
    $writers = @(Get-StoreWriters $Path)
    if ($writers.Count -eq 0) { return }
    Write-Host ("  NOTE: the $What holds scripts that this account runs. Its access")
    Write-Host '        list also grants write to:'
    foreach ($w in $writers) { Write-Host "          $w" }
    Write-Host '        Draugr sets no permissions. If that is wrong for this guest, move'
    Write-Host ("        the $What to a location only this account and administrators")
    Write-Host '        can write. This is an entry listing, not an effective-permissions'
    Write-Host '        check: group membership and deny entries are not resolved.'
}

if ($VerifyOnly) {
    Write-Host '--- verification ---'
    $bad = @()
    # All four, because checking two of them would report a half-installed
    # guest as installed.
    foreach ($f in @($submit, $runner, $wrap, $trigger)) {
        if (Test-Path $f) { Write-Host "  present     $f" }
        else { Write-Host "  MISSING     $f"; $bad += $f }
    }
    $st = Get-TaskStatus $TaskName
    if ($st) {
        # Present is not the same as right. A task registered by something else
        # under this name would pass a presence check and run its own action in
        # this account's session.
        $diff = Get-TaskMismatch (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
        if ($diff.Count) {
            Write-Host "  task        $TaskName ($st) DOES NOT MATCH THIS INSTALL"
            foreach ($d in $diff) { Write-Host "                $d" }
            $bad += 'task'
        } else {
            Write-Host "  task        $TaskName ($st)"
        }
    }
    else { Write-Host '  task        MISSING'; $bad += 'task' }
    # The code directory holds the scripts that run. A link there is a FAILED
    # verification for the same reason a linked store is.
    if (-not (Test-PathLinkFree $Dir)) {
        Write-Host "  code dir    A JUNCTION OR LINK, OR UNDER ONE  $Dir"
        $bad += 'code'
    } elseif (Test-Path $Dir) {
        Show-StoreAccess $Dir 'code dir'
    }
    if (-not (Test-PathLinkFree $Store)) {
        Write-Host "  job store   A JUNCTION OR LINK, OR UNDER ONE  $Store"
        $bad += 'store'
    } elseif (Test-Path $Store) {
        Write-Host "  job store   $Store"
        Show-StoreAccess $Store
    }
    else { Write-Host "  job store   MISSING $Store"; $bad += 'store' }
    Write-Host ("  on PATH     {0}" -f $(if (Test-OnPath $Dir) { $Dir } else { 'NO' }))
    if (-not (Test-OnPath $Dir)) { $bad += 'PATH' }
    Write-Host 'DRAUGR_CHANGED=0'
    if ($bad.Count) { exit 1 }
    exit 0
}

# Refuse a code directory that is a junction or a link, BEFORE anything is
# written into it. This is where the scripts the task RUNS live, so a link here
# writes every one of them wherever it points and the task then runs them from
# there. New-Item -Force on a link happily writes through it.
if (-not (Test-PathLinkFree $Dir)) {
    Write-Host "the code directory '$Dir' is a junction or a link, or lies under one."
    Write-Host '  The scripts written there are the ones this install runs, so they'
    Write-Host '  would be written wherever it points and run from there, which may be'
    Write-Host '  writable by another account. Remove it so the code directory is a real'
    Write-Host '  directory at that path, then run this again.'
    exit 1
}
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
Show-StoreAccess $Dir 'code dir'
# Refuse a store that is a junction or a link, BEFORE anything is written into
# it. New-Item -Force on a link happily writes through it, and the task below
# runs whatever script it finds there in the operator's own desktop session.
if (-not (Test-PathLinkFree $Store)) {
    Write-Host "the job store '$Store' is a junction or a link, or lies under one."
    Write-Host '  A job published there would land wherever it points, which may be'
    Write-Host '  writable by another account, and this task would then run it in'
    Write-Host '  this account''s interactive session. Remove it so the store is a'
    Write-Host '  real directory at that path, then run this again.'
    exit 1
}
# Made now rather than by the first job, so draugr-job list answers before
# anything has run. install-exec.ps1 makes it too; both are idempotent, and
# either command may be installed first.
New-Item -ItemType Directory -Force -Path $Store | Out-Null
Show-StoreAccess $Store

$changed = $false

# Compare before writing, so init reports a change only when something really
# changed. One function instead of the same ten lines per file.
function Write-IfDifferent([string]$Path, [string]$Body, [string]$Encoding) {
    if ((-not (Test-Path $Path)) -or ((Get-Content $Path -Raw) -ne ($Body + "`r`n"))) {
        Set-Content -Path $Path -Value $Body -Encoding $Encoding
        Write-Host "wrote $Path"
        return $true
    }
    Write-Host "already current: $Path"
    return $false
}

# --- the three PowerShell halves ----------------------------------------------
# Written from here, not shipped as their own files, so there is one file to
# copy into the guest and the installed scripts cannot become different from
# the installer.
#
# @' '@ is LITERAL. Every $ in the scripts below must go into the file
# unchanged; an interpolating @" "@ would expand them here.
#
# Set-Content -Encoding UTF8 writes a BOM in PowerShell 5.1, and that is
# wanted: MEASURED, a BOM-less file is read as ANSI, so a script with a
# non-ASCII character in it becomes mojibake and fails to parse.

$submitBody = @'
# submit.ps1: take a PowerShell script on standard input and have it run in the
# session the operator can see. draugr-visible.cmd starts it.
# Draugr made this with lib/forge/guest/install-visible.ps1. Do not edit it.
#
# This half runs in session 0, where ssh lands. It never runs the script
# itself: it writes the job into the store and starts the scheduled task, and
# runner.ps1 runs it in session 1 with a window.
#
#   draugr-visible            < job.ps1   wait, stream the output, return its code
#   draugr-visible --detach   < job.ps1   print the job id and return at once
#   draugr-visible --check                is there a session to show a window in?
#
# Exit codes:
#
#   the job's own    when it was waited for
#   0                --detach accepted the job, or --check found a session
#   1                --check found nobody signed in at the guest console
#   2                --check could not tell
#   125              draugr-visible itself refused
#
# 125 is the code draugr-exec and draugr-job use for their own refusals, so one
# rule covers the family, and as there every diagnostic line begins
# "draugr-visible:".
param(
    [string]$Store = 'C:\Draugr\jobs',
    [string]$TaskName = 'draugr-visible',
    [string]$QueueMutex = 'Global\draugr-visible-queue',
    [int]$LockWaitSeconds = 30,
    [int]$LogCapBytes = 33554432,
    [int]$PollMs = 300,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Argv = @()
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# The same two encodings, and for the same measured reasons as draugr-exec's
# run.ps1: with the console code page left alone a U+2713 leaves stdout as the
# single byte 0x56, the letter V.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Err([string]$Line) { [Console]::Error.WriteLine("draugr-visible: $Line") }

# Is this path a junction, a symbolic link or any other reparse point?
#
# Draugr sets no permissions on anything, so where a file IS is the only thing
# it can vouch for. A link here means the script that runs, or the directory a
# script is written into, is really somewhere else -- somewhere nobody chose
# and that another local account may be able to write. Every caller refuses
# rather than repairs.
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
# Test-ReparsePoint answers about one level, and the store is C:\Draugr\jobs:
# a junction at C:\Draugr with a plain jobs directory inside it passes a check
# of the leaf alone and still puts every job somewhere else. layerpath.ps1
# walks the levels the same way, in Test-UnderRoot, for the same reason.
#
# Below the store a leaf test is enough, because a job directory's parent is
# the store and a script's parent is that job directory, both already checked.
#
# A level that exists but cannot be read answers false. "I cannot tell" is not
# a reason to write a script somewhere and then run it.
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

function Show-Usage {
    Write-Err 'run a PowerShell script in the session the operator can see.'
    Write-Err ''
    Write-Err '  draugr-visible            < job.ps1   wait and return the job exit code'
    Write-Err '  draugr-visible --detach   < job.ps1   print the job id and return'
    Write-Err '  draugr-visible --check                is anybody signed in at the console?'
    Write-Err ''
    Write-Err '  --cwd <path>        where the job runs. The default is the user profile.'
    Write-Err '  --timeout <seconds> give up waiting. 0, the default, waits as long as it takes.'
    Write-Err ''
    Write-Err 'The script arrives on standard input, so nothing has to be quoted.'
    Write-Err 'draugr-job list, status, log and stop read what this leaves behind.'
}

# --- the options --------------------------------------------------------------
#
# if/elseif rather than switch, because PowerShell's switch evaluates every
# condition unless a case breaks out, and break and continue inside a switch
# inside a loop do not read the way they look.
$detach = $false
$check = $false
$cwd = ''
$timeout = 0
for ($i = 0; $i -lt $Argv.Count; $i++) {
    $a = $Argv[$i]
    if ($a -eq '--detach') { $detach = $true }
    elseif ($a -eq '--check') { $check = $true }
    elseif ($a -eq '--cwd') {
        $i++
        if ($i -ge $Argv.Count) { Write-Err '--cwd needs a path.'; exit 125 }
        $cwd = $Argv[$i]
    }
    elseif ($a -eq '--timeout') {
        $i++
        if ($i -ge $Argv.Count -or $Argv[$i] -notmatch '^[0-9]+$') {
            Write-Err '--timeout needs a number of seconds, for example --timeout 600.'
            exit 125
        }
        $timeout = [int]$Argv[$i]
    }
    elseif ($a -eq '--help' -or $a -eq '-h' -or $a -eq '/?') { Show-Usage; exit 0 }
    else {
        Write-Err "unknown option '$a'."
        Show-Usage
        exit 125
    }
}

if ($detach -and $check) {
    Write-Err '--detach and --check do different things and cannot be combined.'
    Write-Err '  --check asks a question. --detach submits a job.'
    exit 125
}

# --- is there a session to show a window in? ----------------------------------
#
# The task runs with LogonType Interactive, so schtasks /run SUCCEEDS when
# nobody is signed in and nothing happens afterwards. --check exists so an
# agent can ask first instead of discovering it through a timeout, and it
# follows the project's three-answer convention: 0 ready, 1 not signed in,
# 2 unknown, the shape dr-sync --check-only and dr-mem check already use.
#
# explorer.exe is the test because it is the interactive shell: it runs in the
# session a person is signed in to and in no other.
function Get-InteractiveSession {
    $procs = @(Get-Process -Name explorer -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -gt 0 })
    if ($procs.Count) { return $procs[0].SessionId }
    return 0
}

if ($check) {
    $session = 0
    try {
        $session = Get-InteractiveSession
    } catch {
        Write-Err 'could not tell whether anybody is signed in at the console.'
        Write-Err ('  ' + $_.Exception.Message)
        exit 2
    }
    if ($session -gt 0) {
        Write-Output "a session is signed in at the guest console (session $session)"
        exit 0
    }
    Write-Err 'nobody is signed in at the guest console, so there is no session to show a window in.'
    Write-Err '  Sign in at the console, or through the VNC viewer, and ask again.'
    Write-Err '  draugr-exec runs a script without a window and needs no session.'
    exit 1
}

# --- read the script ----------------------------------------------------------
#
# An explicit StreamReader over the standard input handle, because
# [Console]::In decodes through the console INPUT code page, which through ssh
# is never UTF-8: measured, it turned three non-ASCII characters into seven.
$reader = $null
$text = ''
try {
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $Utf8NoBom)
    $text = $reader.ReadToEnd()
} finally {
    if ($reader) { $reader.Dispose() }
}

if ([string]::IsNullOrWhiteSpace($text)) {
    Write-Err 'no script arrived on standard input.'
    Write-Err '  ssh vm.forge draugr-visible < open-editor.ps1'
    exit 125
}

if ([string]::IsNullOrWhiteSpace($cwd)) { $cwd = $env:USERPROFILE }
if (-not (Test-Path $cwd)) {
    Write-Err "the working directory '$cwd' is not there."
    exit 125
}

# --- build the job ------------------------------------------------------------
#
# The id starts with a fixed-width UTC timestamp, so sorting by name sorts by
# age: the queue is first come first served and nothing has to be parsed to
# order a listing. The suffix keeps two jobs submitted in the same second apart.
$id = ([datetime]::UtcNow.ToString('yyyyMMddTHHmmssZ') + '-' +
    [guid]::NewGuid().ToString('N').Substring(0, 4))
if (-not (Test-PathLinkFree $Store)) {
    Write-Err "the job store '$Store' is a junction or a link, or lies under one, so this refuses to publish into it."
    Write-Err '  Remove it so the store is a real directory at that path.'
    exit 125
}
$dir = Join-Path $Store $id
New-Item -ItemType Directory -Force -Path $dir | Out-Null

$outLog = Join-Path $dir 'stdout.log'
$errLog = Join-Path $dir 'stderr.log'

# WITH a BOM, and this one is measured: PowerShell 5.1 reads a BOM-less file as
# ANSI, so a script with a non-ASCII character in it becomes mojibake and fails
# to parse. run.ps1 compiles its script in memory and needs no BOM; this one
# has to be a FILE, because schtasks /run cannot pass an argument and the job
# therefore travels through the filesystem.
$script = Join-Path $dir 'script.ps1'
[System.IO.File]::WriteAllText($script, $text, (New-Object System.Text.UTF8Encoding($true)))

$rec = [ordered]@{
    schema = 1
    id = $id
    mode = 'visible'
    state = 'accepted'
    acceptedUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    startedUtc = $null
    endedUtc = $null
    exitCode = $null
    cwd = $cwd
    pid = $null
    taskName = $null
    stdoutPath = $outLog
    stderrPath = $errLog
    stdoutTruncatedAtBytes = $null
    stderrTruncatedAtBytes = $null
    logCapBytes = $LogCapBytes
}

# --- publish it, and start the task, both under the queue lock ----------------
#
# THE LOCK COVERS BOTH, and that is the point. runner.ps1 scans for work and
# decides to exit while holding this same lock, and it EXITS WITHOUT RELEASING
# it, so the operating system frees it only when that process is gone. So by
# the time this code holds the lock, either a runner is alive and will scan
# again, or no runner is alive and the schtasks /run below starts one.
#
# Without that, there is a window: the runner finds nothing, releases the lock,
# and is still a running process when schtasks /run arrives, so
# MultipleInstances IgnoreNew drops the trigger and the runner exits with the
# job still queued. A synchronous caller could notice and re-trigger. A
# DETACHED caller has already returned and cannot.
function Enter-Queue($Name, [int]$WaitSeconds) {
    $m = New-Object System.Threading.Mutex($false, $Name)
    try {
        if ($m.WaitOne([timespan]::FromSeconds($WaitSeconds))) { return $m }
    } catch [System.Threading.AbandonedMutexException] {
        # A runner left while holding it. .NET hands the lock over, which is
        # exactly the handover this design relies on.
        return $m
    }
    $m.Dispose()
    return $null
}

$m = Enter-Queue $QueueMutex $LockWaitSeconds
if ($null -eq $m) {
    Write-Err "could not take the queue lock '$QueueMutex' within $LockWaitSeconds seconds."
    Write-Err '  Nothing was submitted. draugr-job list shows what is in the queue.'
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    exit 125
}
$started = $false
$why = ''
try {
    # The record is the last thing written, because the runner looks for a
    # record with a script beside it. In the other order a runner could claim a
    # job whose script was not there yet.
    $sp = Join-Path $dir 'status.json'
    $tmp = "$sp.tmp"
    [System.IO.File]::WriteAllText($tmp,
        (ConvertTo-Json -InputObject ([pscustomobject]$rec) -Depth 6), $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $sp -Force

    # Start-ScheduledTask, and NOT `schtasks /run ... 2>&1`.
    #
    # PowerShell 5.1 wraps a redirected native stderr line as a
    # NativeCommandError, and the Stop preference above makes it terminating.
    # install-shot.ps1 records what that cost: the same pattern with nothing to
    # catch it made that installer fail on every first install, and
    # tests/lint-native-stderr.sh exists to find it.
    #
    # MEASURED here, and worth being exact about: the try/catch below WOULD
    # catch it, so the redirect form does not break this particular call. The
    # cmdlet is still what this uses, for two reasons that do survive: the
    # message comes from the task API rather than from a wrapped stderr line,
    # and a call whose correctness depends on a catch somebody might later
    # tighten is a trap for the next reader.
    #
    # A dropped duplicate is not an error: it means an instance is already
    # draining the queue, and the lock above is what makes that safe.
    try {
        Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        $started = $true
    } catch {
        $why = $_.Exception.Message
    }
} finally {
    try { $m.ReleaseMutex() } catch { }
    $m.Dispose()
}

if (-not $started) {
    Write-Err "could not start the task '$TaskName'. Is it registered?"
    if ($why) { Write-Err ('  ' + $why) }
    Write-Err '  powershell -ExecutionPolicy Bypass -File install-visible.ps1 -VerifyOnly'
    Write-Err "  The job is in the store as $id and will run when the task does."
    exit 125
}

if ($detach) {
    Write-Output $id
    [Console]::Error.WriteLine("draugr-visible: accepted $id. draugr-job status $id")
    exit 0
}

# --- wait, showing the output as it arrives -----------------------------------

function Read-Record([string]$Dir) {
    $p = Join-Path $Dir 'status.json'
    if (-not (Test-Path $p)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($p, $Utf8NoBom)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

# MEASURED: a log the operating system is still writing CAN be opened with
# FileShare.ReadWrite and its length grows as the child writes, so the caller
# sees the job's output while it runs rather than in one lump at the end.
function Copy-New([string]$Path, [ref]$Offset, [bool]$ToStdErr) {
    if (-not (Test-Path $Path)) { return }
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -le $Offset.Value) { return }
        $fs.Position = $Offset.Value
        $buf = New-Object byte[] ($fs.Length - $Offset.Value)
        $read = $fs.Read($buf, 0, $buf.Length)
        $Offset.Value += $read
        $chunk = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
        foreach ($line in ($chunk -split "`r?`n")) {
            if (-not $line.Length) { continue }
            if ($ToStdErr) { [Console]::Error.WriteLine($line) } else { Write-Output $line }
        }
    } catch {
        # Shown on the next pass instead.
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

$outAt = 0
$errAt = 0
$deadline = $null
if ($timeout -gt 0) { $deadline = [datetime]::UtcNow.AddSeconds($timeout) }

while ($true) {
    Copy-New $outLog ([ref]$outAt) $false
    Copy-New $errLog ([ref]$errAt) $true

    $rec = Read-Record $dir
    if ($null -ne $rec -and $null -ne $rec.endedUtc) {
        # One more pass, for whatever landed between the last read and the end.
        Copy-New $outLog ([ref]$outAt) $false
        Copy-New $errLog ([ref]$errAt) $true
        $code = $rec.exitCode
        if ($null -eq $code) { $code = 1 }
        exit $code
    }

    if ($null -ne $deadline -and [datetime]::UtcNow -gt $deadline) {
        Write-Err "gave up waiting for $id after $timeout seconds. The job is still in the store."
        Write-Err "  draugr-job status $id"
        Write-Err "  draugr-job stop $id"
        exit 125
    }

    # The message names the cause that is almost always true, and it can only
    # be checked once the job has failed to start -- not before, because a
    # queued job behind a long one looks exactly the same from here.
    if ($null -ne $rec -and "$($rec.state)" -eq 'accepted') {
        $waited = ([datetime]::UtcNow - [datetime]::Parse($rec.acceptedUtc,
            [cultureinfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind)).TotalSeconds
        if ($waited -gt 20 -and (Get-InteractiveSession) -eq 0) {
            Write-Err "nobody is signed in at the guest console, so $id cannot be shown."
            Write-Err '  The task runs in the interactive session and there is none.'
            Write-Err '  Sign in at the console, or through the VNC viewer, and the job runs.'
            Write-Err "  draugr-exec runs a script without a window and needs no session."
            Write-Err "  draugr-job stop $id  discards it."
            exit 125
        }
    }

    Start-Sleep -Milliseconds $PollMs
}
'@
if (Write-IfDifferent $submit $submitBody 'UTF8') { $changed = $true }

$runnerBody = @'
# runner.ps1: run the jobs draugr-visible submits, in THIS session, in a window
# the operator can see. The draugr-visible scheduled task starts it.
# Draugr made this with lib/forge/guest/install-visible.ps1. Do not edit it.
#
# Do not call it from ssh. It works there, but session 0 has no desktop, so the
# window nobody can see defeats the only reason this file exists.
#
#   agent (session 0) -> draugr-visible.cmd -> submit.ps1 -> schtasks /run
#                                                                 |
#                                     runner.ps1 (session 1) <----+
#
# THE DRAIN LOOP, and why this is not "run one job and exit".
#
# The task is registered MultipleInstances IgnoreNew, so a second schtasks /run
# while an instance is up is dropped without a word. A job submitted in that
# moment would never run. So this runner looks for another job before it
# leaves, and THE LOOK AND THE EXIT DECISION BOTH HAPPEN WHILE HOLDING THE
# QUEUE LOCK. A submitter takes the same lock to publish, so only two orders
# are possible:
#
#   published first  -> this runner finds the job and runs it
#   exited first     -> the submitter's schtasks /run starts a new instance,
#                       and that instance finds the job
#
# There is no third order in which a job is published, the trigger is dropped
# as a duplicate, and the running instance exits without seeing it. That window
# is the one worth closing, because a DETACHED submitter has already returned
# and cannot poll or re-trigger anything on its own behalf.
param(
    [string]$Store = 'C:\Draugr\jobs',
    [string]$Wrap = 'C:\ProgramData\draugr-visible\jobwrap.ps1',
    # A kernel object, so session 0 and session 1 share it. Global\ because the
    # submitter runs in another session and a session-local name would give the
    # two of them separate locks that each work perfectly and guard nothing.
    [string]$QueueMutex = 'Global\draugr-visible-queue',
    [int]$LockWaitSeconds = 30,
    [int]$LogCapBytes = 33554432,
    # draugr-job, which this runs to apply retention when the queue empties.
    # Absent is not an error: install-visible.ps1 can be installed without
    # install-exec.ps1, and then there is nothing to prune with.
    [string]$JobScript = 'C:\ProgramData\draugr-exec\job.ps1',
    [int]$TailMs = 250,
    # How the window of each job this runner starts comes up. Normal, because
    # in a guest that window is the whole reason this file exists: the task's
    # action passes nothing and gets a window the operator can see.
    #
    # Hidden exists for the test suite, which starts real jobs on the
    # developer's own desktop and opened a window for each one. MEASURED:
    # -WindowStyle combines with -RedirectStandardOutput even though the
    # redirection sets UseShellExecute=false, and the child then reports its
    # own console window as not visible. Minimized is NOT a third option worth
    # having: measured, the window still exists and comes up as the FOREGROUND
    # window, so it interrupts more than the one it would replace.
    [ValidateSet('Normal', 'Hidden')]
    [string]$WindowStyle = 'Normal'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# MEASURED: a redirect to a FILE still goes through the console output code
# page. Without this, a job that prints an accented character writes cp850 into
# its log and a check mark becomes the single letter V. This runner's own
# output is read by a person, and jobwrap.ps1 sets the same two for the job.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Err([string]$Line) { [Console]::Error.WriteLine("draugr-visible: $Line") }

# Straight to the standard output HANDLE, and not through Write-Output.
#
# A PowerShell function returns everything written to the pipeline, so a
# Write-Output inside a function that also returns a value makes the note part
# of that value. This cost a job: the "taking over" line below was written with
# Write-Output inside Find-AndClaim, so the caller received an array of the note
# AND the directory, and Join-Path then failed on a drive called
# "-- taking over ... C". Writing to the handle cannot do that from anywhere,
# which is the same reason Write-Err uses [Console]::Error.
#
# It also honours [Console]::OutputEncoding, which is the handle that setting
# governs.
function Write-Note([string]$Line) { [Console]::Out.WriteLine("-- $Line") }

function Write-Line([string]$Line) { [Console]::Out.WriteLine($Line) }

# --- the window the operator is meant to notice -------------------------------
#
# A title and a colour, so the operator can tell the agent's window from their
# own. install-automation.ps1 does exactly this for the MCP server's console,
# which makes it the house pattern rather than an invention.
#
# Wrapped, because this file also runs with no console at all: under the task
# before the desktop is ready, and in the tests. A runner that died setting its
# own background colour would be a window nobody sees for a different reason.
# Is this path a junction, a symbolic link or any other reparse point?
#
# Draugr sets no permissions on anything, so where a file IS is the only thing
# it can vouch for. A link here means the script that runs, or the directory a
# script is written into, is really somewhere else -- somewhere nobody chose
# and that another local account may be able to write. Every caller refuses
# rather than repairs.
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
# Test-ReparsePoint answers about one level, and the store is C:\Draugr\jobs:
# a junction at C:\Draugr with a plain jobs directory inside it passes a check
# of the leaf alone and still puts every job somewhere else. layerpath.ps1
# walks the levels the same way, in Test-UnderRoot, for the same reason.
#
# Below the store a leaf test is enough, because a job directory's parent is
# the store and a script's parent is that job directory, both already checked.
#
# A level that exists but cannot be read answers false. "I cannot tell" is not
# a reason to write a script somewhere and then run it.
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

function Set-Chrome([string]$Title) {
    try { $Host.UI.RawUI.WindowTitle = $Title } catch { }
    try {
        $Host.UI.RawUI.BackgroundColor = 'DarkBlue'
        $Host.UI.RawUI.ForegroundColor = 'White'
    } catch { }
}

# --- the queue lock -----------------------------------------------------------
#
# MEASURED: a holder that dies without releasing does NOT normally leave an
# abandoned mutex behind. The kernel object lives as long as its handles, so
# when the last one closes the name is simply free again and the next waiter
# creates a new object. AbandonedMutexException happens only while another
# process still holds a handle open, and then .NET hands the lock over, so the
# catch is here to take it rather than to recover from a wedge.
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

# --- the store ----------------------------------------------------------------

function Read-Record([string]$Dir) {
    $p = Join-Path $Dir 'status.json'
    if (-not (Test-Path $p)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($p, $Utf8NoBom)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

# Written to a temporary name and renamed, so a reader polling for the record
# never sees half of one. draugr-job stop does the same, and capture.ps1 moves
# shot.png into place for the same reason.
function Write-Record([string]$Dir, $Rec) {
    $sp = Join-Path $Dir 'status.json'
    $tmp = "$sp.tmp"
    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $Rec -Depth 6), $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $sp -Force
}

# Is the process that wrote this claim still running?
#
# A claim left behind by a runner that was killed must not hold a job forever.
# The pid alone would not settle it, for the reason draugr-job records: Windows
# reuses process ids. So the claim carries the claiming process's own start
# time, and the comparison is the same window draugr-job uses.
function Test-ClaimLive($Claim) {
    if ($null -eq $Claim) { return $false }
    if ($null -eq $Claim.pid) { return $false }
    $p = Get-Process -Id $Claim.pid -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if ($null -eq $Claim.startedUtc) { return $true }
    try {
        $want = [datetime]::Parse($Claim.startedUtc, [cultureinfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $began = $p.StartTime.ToUniversalTime()
        return ($began -ge $want.AddMinutes(-1) -and $began -le $want.AddMinutes(5))
    } catch {
        return $true
    }
}

function Read-Claim([string]$Dir) {
    $p = Join-Path $Dir 'claim.json'
    if (-not (Test-Path $p)) { return $null }
    try { return ([System.IO.File]::ReadAllText($p, $Utf8NoBom) | ConvertFrom-Json) }
    catch { return $null }
}

# Take the oldest job nobody is running, or $null when there is none.
#
# The CALLER holds the queue lock around this, and the exit decision is made
# while still holding it. See the loop at the bottom: that asymmetry is the
# mechanism, not an oversight.
function Find-AndClaim {
    if (-not (Test-Path $Store)) { return $null }
    # Oldest first. The id starts with a fixed-width UTC timestamp, so sorting
    # by name sorts by age and the queue is first come, first served.
    $dirs = @(Get-ChildItem -LiteralPath $Store -Directory -ErrorAction SilentlyContinue |
        Sort-Object -Property Name)
    foreach ($d in $dirs) {
        $rec = Read-Record $d.FullName
        if ($null -eq $rec) { continue }
        if ("$($rec.mode)" -ne 'visible') { continue }
        if ("$($rec.state)" -ne 'accepted') { continue }
        # The record is published last, but a half-copied store is still worth
        # being careful about: no script, no claim.
        if (-not (Test-Path (Join-Path $d.FullName 'script.ps1'))) { continue }
        # A link anywhere on the path to the script means the file that would
        # RUN, in this account's own desktop session, is not the file that was
        # submitted. Skipped, and said out loud: a job that silently never runs
        # is worse than one that reports why.
        if (Test-ReparsePoint $d.FullName) {
            Write-Note ("skipping {0}: the job directory is a junction or a link" -f $d.Name)
            continue
        }
        if (Test-ReparsePoint (Join-Path $d.FullName 'script.ps1')) {
            Write-Note ("skipping {0}: its script.ps1 is a junction or a link" -f $d.Name)
            continue
        }

        # A live claim means another instance is on it. A dead one is taken
        # over, or a runner that was killed would hold a job for the life of
        # the VM and the job would never run and never prune.
        $claim = Read-Claim $d.FullName
        if ($null -ne $claim) {
            if (Test-ClaimLive $claim) { continue }
            Write-Note ("taking over {0}, whose runner is gone" -f $d.Name)
        }

        $me = Get-Process -Id $PID
        $mine = [ordered]@{
            pid = $PID
            startedUtc = $me.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            taskName = 'draugr-visible'
        }
        [System.IO.File]::WriteAllText((Join-Path $d.FullName 'claim.json'),
            (ConvertTo-Json -InputObject ([pscustomobject]$mine) -Depth 4), $Utf8NoBom)
        return $d.FullName
    }
    return $null
}

# --- showing a log while it is still being written ----------------------------
#
# MEASURED: the file the OS redirect is writing CAN be opened for reading with
# FileShare.ReadWrite, and its length grows as the child writes. So the window
# shows the same bytes the agent fetches later, and nothing is captured twice.
function New-Tail([string]$Path) {
    return [pscustomobject]@{ Path = $Path; Offset = [long]0 }
}

function Show-Tail($Tail, [string]$Prefix) {
    if (-not (Test-Path $Tail.Path)) { return }
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($Tail.Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -le $Tail.Offset) { return }
        $fs.Position = $Tail.Offset
        $buf = New-Object byte[] ($fs.Length - $Tail.Offset)
        $read = $fs.Read($buf, 0, $buf.Length)
        $Tail.Offset += $read
        $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
        foreach ($line in ($text -split "`r?`n")) {
            if ($line.Length) { Write-Line ($Prefix + $line) }
        }
    } catch {
        # A log that cannot be read right now is shown on the next pass. It is
        # not a reason to stop running the job.
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

# Keep the NEWEST bytes. For a build log the end is what says what went wrong,
# so trimming the front is the one that keeps the useful half. The record says
# which end went, because a log that is quietly shorter than the build is worse
# than no log.
function Limit-Log([string]$Path, [int]$Cap) {
    if ($Cap -le 0) { return $null }
    if (-not (Test-Path $Path)) { return $null }
    $len = (Get-Item -LiteralPath $Path).Length
    if ($len -le $Cap) { return $null }
    $fs = $null
    $keep = $null
    try {
        $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $fs.Position = $len - $Cap
        $keep = New-Object byte[] $Cap
        [void]$fs.Read($keep, 0, $Cap)
    } finally {
        if ($fs) { $fs.Dispose() }
    }
    if ($null -eq $keep) { return $null }
    [System.IO.File]::WriteAllBytes($Path, $keep)
    return $len
}

# --- running one job ----------------------------------------------------------

# Start the claimed job, with the queue lock STILL HELD by the caller.
#
# The record is read again here and its state checked. With draugr-job stop
# taking the same lock, nothing can change the record between the claim and
# this read, so the check cannot fire through stop. It is here so the rule
# "this runner never starts a job that is not accepted" holds inside this
# function, rather than resting on every present and future writer of a record
# taking the lock. A job reported stopped must not run.
#
# Returns $null when nothing was started, and clears the claim in that case, so
# the job does not sit in the store looking like somebody is on it.
function Start-OneJob([string]$Dir) {
    $id = Split-Path $Dir -Leaf
    $rec = Read-Record $Dir
    if ($null -eq $rec) {
        Write-Err "job '$id' lost its record between the claim and the start."
        Remove-Item -LiteralPath (Join-Path $Dir 'claim.json') -Force -ErrorAction SilentlyContinue
        return $null
    }
    if ("$($rec.state)" -ne 'accepted') {
        Write-Note ("job      $id is $($rec.state) and will not be started")
        Remove-Item -LiteralPath (Join-Path $Dir 'claim.json') -Force -ErrorAction SilentlyContinue
        return $null
    }
    $script = Join-Path $Dir 'script.ps1'
    $outLog = Join-Path $Dir 'stdout.log'
    $errLog = Join-Path $Dir 'stderr.log'
    $cwd = "$($rec.cwd)"
    if ([string]::IsNullOrWhiteSpace($cwd) -or -not (Test-Path $cwd)) { $cwd = $env:USERPROFILE }

    Set-Chrome ("Draugr job $id - the agent is working here")
    Write-Note ("job      $id")
    Write-Note ("script   $script")
    Write-Note ("cwd      $cwd")
    if ($WindowStyle -eq 'Hidden') {
        Write-Note 'This job runs with no window of its own.'
    } else {
        Write-Note 'This window belongs to the agent. Closing it stops the job.'
    }
    Write-Line ''

    $p = Start-Process -FilePath 'powershell.exe' -PassThru -WorkingDirectory $cwd `
        -WindowStyle $WindowStyle `
        -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Wrap, '-Script', $script `
        -RedirectStandardOutput $outLog -RedirectStandardError $errLog
    # MEASURED, and this line is the whole reason the exit code works: with
    # -PassThru the ExitCode is EMPTY after WaitForExit unless the Handle has
    # been touched while the process was alive. Touching it makes .NET keep the
    # handle, and the code is then readable after the process is gone. Without
    # it every visible job reports no result at all.
    $null = $p.Handle

    $rec | Add-Member -NotePropertyName state -NotePropertyValue 'started' -Force
    $rec | Add-Member -NotePropertyName pid -NotePropertyValue $p.Id -Force
    $rec | Add-Member -NotePropertyName startedUtc `
        -NotePropertyValue ($p.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')) -Force
    $rec | Add-Member -NotePropertyName taskName -NotePropertyValue 'draugr-visible' -Force
    Write-Record $Dir $rec

    # The caller releases the queue lock once this has returned, so the pid is
    # in the record before any other process can read it.
    return [pscustomobject]@{
        Dir = $Dir; Id = $id; Proc = $p; Rec = $rec; OutLog = $outLog; ErrLog = $errLog
    }
}

# Wait for the job Start-OneJob started, OUTSIDE the queue lock. A job can run
# for hours and the queue cannot be held for that, which is the whole reason
# starting and waiting are two functions.
function Wait-OneJob($Job) {
    $Dir = $Job.Dir
    $id = $Job.Id
    $p = $Job.Proc
    $rec = $Job.Rec
    $outLog = $Job.OutLog
    $errLog = $Job.ErrLog
    # The pid and the start time are the CHILD's, not this runner's. A runner
    # that drains several jobs started long before the later ones, and
    # draugr-job checks a recorded pid against the recorded start time, so the
    # runner's own pair would report a running job as lost.

    $outTail = New-Tail $outLog
    $errTail = New-Tail $errLog
    # A log that passes the cap while the job runs is NOT trimmed here. The
    # child owns the handle: MEASURED, reading the file works and a rewrite
    # fails with "because it is being used by another process", and a
    # truncation the child knew nothing about would leave it writing at its own
    # old offset. So the trim happens when the job ends, and this says the log
    # is over its cap while it is still growing -- a build that fills the
    # guest's disk used to do it in silence. Once per stream, because a note
    # every quarter second is the same as no note at all.
    $said = @{}
    while (-not $p.HasExited) {
        Show-Tail $outTail ''
        Show-Tail $errTail '!! '
        if ($LogCapBytes -gt 0) {
            foreach ($s in @(@{ n = 'stdout'; f = $outLog }, @{ n = 'stderr'; f = $errLog })) {
                if ($said[$s.n]) { continue }
                $now = 0
                try { $now = (Get-Item -LiteralPath $s.f -ErrorAction Stop).Length } catch { }
                if ($now -gt $LogCapBytes) {
                    $said[$s.n] = $true
                    Write-Note ("{0,-8} is over the {1}-byte cap and still growing." -f
                                $s.n, $LogCapBytes)
                    Write-Note ("         it is trimmed to the newest {0} bytes when the job ends," -f
                                $LogCapBytes)
                    Write-Note  '         not before: the job holds the file open while it runs.'
                }
            }
        }
        Start-Sleep -Milliseconds $TailMs
    }
    $p.WaitForExit()
    # Once more after it exited, for whatever landed in the last interval.
    Show-Tail $outTail ''
    Show-Tail $errTail '!! '

    $code = $p.ExitCode
    if ($null -eq $code) { $code = 1 }

    $outWas = Limit-Log $outLog $LogCapBytes
    $errWas = Limit-Log $errLog $LogCapBytes

    $rec | Add-Member -NotePropertyName state -NotePropertyValue 'exited' -Force
    $rec | Add-Member -NotePropertyName exitCode -NotePropertyValue $code -Force
    $rec | Add-Member -NotePropertyName endedUtc `
        -NotePropertyValue ([datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')) -Force
    $rec | Add-Member -NotePropertyName stdoutTruncatedAtBytes -NotePropertyValue $outWas -Force
    $rec | Add-Member -NotePropertyName stderrTruncatedAtBytes -NotePropertyValue $errWas -Force
    Write-Record $Dir $rec

    # The claim goes only after the record says the job ended. In the other
    # order a second runner could claim a job this one had already finished.
    Remove-Item -LiteralPath (Join-Path $Dir 'claim.json') -Force -ErrorAction SilentlyContinue

    Write-Line ''
    Write-Note ("job      $id finished with exit code $code")
    if ($null -ne $outWas) {
        Write-Note ("stdout   trimmed to the newest $LogCapBytes bytes of $outWas")
    }
    if ($null -ne $errWas) {
        Write-Note ("stderr   trimmed to the newest $LogCapBytes bytes of $errWas")
    }
}

# --- the loop -----------------------------------------------------------------

Set-Chrome 'Draugr jobs - waiting for work'
$ran = 0
while ($true) {
    $m = Enter-Queue $QueueMutex $LockWaitSeconds
    if ($null -eq $m) {
        # Not a reason to drain the queue silently. Nothing here holds the lock
        # for more than a few file writes, so a wait this long means something
        # is badly wrong, and leaving the jobs where they are is the honest
        # answer. The next submitter's trigger starts a fresh instance.
        Write-Err "could not take the queue lock '$QueueMutex' within $LockWaitSeconds seconds."
        Write-Err '  The queued jobs are left where they are. draugr-job list shows them.'
        exit 1
    }

    $next = Find-AndClaim

    if ($null -eq $next) {
        # EXIT WITHOUT RELEASING THE LOCK. This is deliberate and it is the
        # whole mechanism, so do not "fix" it by adding a release here.
        #
        # The operating system frees a mutex when the holding process dies, and
        # not before. So a submitter can only take this lock once this process
        # is GONE -- at which point its schtasks /run starts a fresh instance
        # that will see the new job.
        #
        # Release it here instead, and there is a window: this process is still
        # alive and still counts as a running instance, so MultipleInstances
        # IgnoreNew drops the submitter's trigger, and then this process exits
        # with the job still queued. A synchronous caller could notice and
        # re-trigger. A DETACHED caller has already returned and cannot, so the
        # job would sit in the store with nobody coming for it.
        Set-Chrome 'Draugr jobs - idle'
        Write-Note ("no more jobs. Ran $ran in this instance.")
        # Retention, applied by RUNNING draugr-job: the rule has one
        # definition and this is not a second copy of it. The queue lock is
        # still held, which is what keeps a submitter out of the store while
        # directories go. prune never touches a job that is not in a terminal
        # state, so a job queued but unclaimed is safe either way.
        if (-not ($JobScript -and (Test-Path $JobScript))) {
            Write-Note ("no draugr-job at $JobScript, so nothing was pruned.")
        } elseif (-not (Test-PathLinkFree $JobScript)) {
            # Not a prune that is skipped for tidiness: this would run a script
            # from wherever the link points, in this account's own session.
            Write-Note ("draugr-job at $JobScript is a junction or a link, or lies under one, so nothing was pruned.")
        } else {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $JobScript `
                prune -Store $Store 2>&1 | ForEach-Object { Write-Note "$_" }
        }
        exit 0
    }

    # Start it with the lock STILL HELD, so a cancellation cannot land between
    # the claim and the recorded pid. Only the wait happens outside the lock.
    $job = Start-OneJob $next
    Exit-Queue $m
    if ($null -ne $job) {
        Wait-OneJob $job
        $ran++
    }
}
'@
if (Write-IfDifferent $runner $runnerBody 'UTF8') { $changed = $true }

$wrapBody = @'
# jobwrap.ps1: run one job's script with the encodings set and its exit code
# preserved. runner.ps1 starts this as a child, one per job.
# Draugr made this with lib/forge/guest/install-visible.ps1. Do not edit it.
#
# It exists for one measured reason. The job's two streams are redirected to
# files by the operating system, and a redirect to a FILE still passes through
# the console output code page: without the two lines below, a job that prints
# an accented character writes cp850 into its log, and a check mark becomes the
# single letter V -- valid text with the wrong content. The job script cannot be
# asked to set this itself, because an agent writes it.
param([Parameter(Mandatory = $true)][string]$Script)

[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

# The job's own choice is what decides, exactly as in draugr-exec. This wrapper
# imposes no preference and replays nothing from $Error, so a script that
# handles an error and then succeeds exits 0 and says nothing.
$ErrorActionPreference = 'Continue'
$global:LASTEXITCODE = 0

$DraugrJobCode = 0
try {
    # & and not . : the job gets its own scope, and $PSScriptRoot inside it is
    # the job's own directory, which is a place it may write.
    & $Script
    $DraugrJobCode = $LASTEXITCODE
} catch {
    # Without this, an unhandled throw leaves nothing but an exit code, and the
    # reason it failed is the one thing the operator wanted.
    $DraugrJobCode = 1
    [Console]::Error.WriteLine('draugr-visible: the script raised an unhandled exception.')
    [Console]::Error.WriteLine('  ' + $_.Exception.Message)
    if ($_.InvocationInfo) {
        foreach ($l in ("$($_.InvocationInfo.PositionMessage)" -split "`r?`n")) {
            if ($l.Trim()) { [Console]::Error.WriteLine('  ' + $l.TrimEnd()) }
        }
    }
}

if ($null -eq $DraugrJobCode) { $DraugrJobCode = 0 }
exit $DraugrJobCode
'@
if (Write-IfDifferent $wrap $wrapBody 'UTF8') { $changed = $true }

# --- the half each agent calls ------------------------------------------------
# cmd, not PowerShell. It is the simplest common way to run one thing through
# ssh, and an agent that knows nothing about this machine can still call it.
# All it does is hand standard input and the arguments to submit.ps1.
$triggerBody = @"
@echo off
rem draugr-visible: run a PowerShell script where the operator can see it.
rem Draugr made this with lib/forge/guest/install-visible.ps1. Do not edit it.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$submit" -Store "$Store" -TaskName "$TaskName" -QueueMutex "$QueueMutex" -LogCapBytes $LogCapBytes %*
exit /b %ERRORLEVEL%
"@
# ASCII: cmd.exe reads a .cmd in the console code page and would echo a BOM.
if (Write-IfDifferent $trigger $triggerBody 'ASCII') { $changed = $true }

# --- the task: session 0 may start it, session 1 runs it ----------------------
#
# LogonType Interactive is the whole mechanism, exactly as in install-shot.ps1.
# What differs from that file is every other setting, and each difference has a
# reason:
#
#   no -WindowStyle Hidden   draugr-shot hides its console so the screenshot
#                            does not photograph it. Here the window IS the
#                            point, so the action uses a normal one.
#   MultipleInstances        IgnoreNew, and the runner's drain loop is what
#                            makes a dropped duplicate harmless. See runner.ps1.
#   ExecutionTimeLimit       hours, not two minutes. A cold Editor build took
#                            3 h 56 min.
#
# REGISTERED AGAIN FOR A MISSING TASK, OR ONE THAT DOES NOT MATCH. A task that
# matches is left alone, so a run that changed nothing still reports no change
# -- which is what -Force on its own would have ruined.
#
# A mismatched task is replaced rather than refused. The name is Draugr's own,
# an older version of this installer wrote different arguments, and refusing
# would leave the guest with no way forward. What differed is printed, so a
# replacement is never silent.
$existingDiff = Get-TaskMismatch (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
if ($existingDiff.Count) {
    $action = New-ScheduledTaskAction -Execute $taskExec -Argument $taskArgs
    $principal = New-ScheduledTaskPrincipal -UserId $taskSid -LogonType Interactive
    # [timespan]::Zero is Task Scheduler's "no limit", which is what 0 means
    # here. A build that is allowed to take four hours must not be stopped at
    # the three-hour mark by a default nobody chose.
    $limit = [timespan]::Zero
    if ($TimeLimitHours -gt 0) { $limit = New-TimeSpan -Hours $TimeLimitHours }
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit $limit -MultipleInstances IgnoreNew
    if ($existingDiff -join '' -ne 'it is not registered') {
        Write-Host "the task '$TaskName' exists but does not match this install:"
        foreach ($d in $existingDiff) { Write-Host "  $d" }
    }
    Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal `
        -Settings $settings -Force | Out-Null
    Write-Host "registered the task '$TaskName'. It runs only when a caller starts it."
    $changed = $true
} else {
    Write-Host "task '$TaskName' already registered, with this install's action and account"
}

if (Add-ToMachinePath $Dir) { $changed = $true }

Write-Host '--- verification ---'
Write-Host "  submit      $submit"
Write-Host "  runner      $runner"
Write-Host "  job wrapper $wrap"
Write-Host "  trigger     $trigger"
Write-Host "  job store   $Store"
$st = Get-TaskStatus $TaskName
Write-Host ("  task        {0}" -f $(if ($st) { "$TaskName ($st)" } else { 'MISSING' }))
Write-Host ("  time limit  {0}" -f $(if ($TimeLimitHours -gt 0) { "$TimeLimitHours h" } else { 'none' }))
Write-Host ("  on PATH     {0}" -f $(if (Test-OnPath $Dir) { $Dir } else { 'NO' }))
Write-Host ''
Write-Host 'Any agent with a shell on this guest can now run:'
Write-Host '  ssh vm.forge draugr-visible < job.ps1'
Write-Host '  ssh vm.forge draugr-visible --check'
Write-Host 'The job runs in the INTERACTIVE session, so somebody has to be signed in at'
Write-Host 'the guest console. On this guest, that is the autologin session. draugr-exec'
Write-Host 'runs a script without a window and needs no session.'
Write-Host 'Through ssh, the PATH change needs a NEW session.'
Write-Host ("DRAUGR_CHANGED={0}" -f $(if ($changed) { 1 } else { 0 }))
