# Build and manage Forge disk layers. Run bin/dr-layer to call this
# script with -Mode and the matching flags. See docs/FORGE.md,
# "The layer mechanism as a command".
#
# A differencing VHDX stores changes to its parent. AppSandbox uses
# the top disk. Keep the parents outside the VM folder because
# deleting the VM removes that whole folder.
#
#   layer-0\disk.vhdx              Windows + the default base
#     \__ layer-1\disk.vhdx        accounts, Visual Studio       frozen
#           \__ layer-2-ue427\disk.vhdx   one engine version     frozen
#                 \__ layer-3-tabulua\disk.vhdx   the work       the VM points here
#
# The layer number gives its depth. The person who builds the
# layer decides what it contains.
#
# Build a base VM with provision and leave its disk outside the
# layer store. Stop the VM and close AppSandbox. Then run
# dr-layer adopt layer-0.
#
# adopt saves the VM configuration before it moves the disk.
# It checks that the moved disk is readable and makes it read-only.
# Then it removes the VM registration, which leaves the disk files
# in place. It removes the empty VM folder last.
#
# AppSandbox's first snapshot captures the current VM state. A later
# snapshot can point to the first baseline instead of the previous
# snapshot. See issue #152 and PR #199. Build layers directly until
# the fix ships.
#
# A child starts at the parent's capacity. Use -DiskGb with new to
# grow a child. The command rejects a capacity below its parent's.
#
# In a test, three New-VHD -Differencing calls used a 512 MB dynamic
# base. Resize-VHD grew the top disk to 1 GB. It reported Differencing,
# Size 1073741824, and parent L2.vhdx. Each file used 4 MB on disk.
# The test covered disk creation and resize. Booting with HCS and
# measuring reads across four levels still need tests.
#
# Exit codes
#   0   finished
#   2   invalid arguments
#   3   AppSandbox is running
#   20  a check stopped the action, for example a writable parent,
#       dependent layer, name or port in use, or a child size below its parent
#   21  a named item is missing
#   24  the user declined elevation

param(
    # bin/dr-layer passes the operation as a named parameter.
    [ValidateSet('list', 'adopt', 'new', 'freeze', 'thaw', 'drop', 'set')]
    [string]$Mode = 'list',

    [string]$Name,                          # the layer, e.g. layer-1. Also the VM name.
    [string]$Parent,                        # a layer name under -Root, or a full .vhdx path
    # Put parent disks on fast storage. Reads from the top disk can
    # pass through several parents to reach Windows, Visual Studio,
    # or the engine. Archives can use slower storage until a restore.
    #
    # Keep the layer store outside the AppSandbox directory to
    # protect it from an uninstall or reset. A registered VM's disk
    # folder can still be deleted regardless of where it lives.
    # freeze -Unregister removes the registration and keeps the files.
    #
    # bin/dr-layer passes -Root if DRAUGR_FORGE_LAYERS is set.
    # Otherwise use and report the default below.
    [string]$Root = 'C:\ForgeLayers',
    [string]$From,                          # the VM block for RAM/cores/GPU/network
    [int]$DiskGb = 0,                       # 0 = the capacity of the parent
    [int]$SshPort = 0,                      # 0 = one above the highest in vms.cfg
    # Use 0 to keep inherited RAM and CPU values. new and set share
    # the rules in sizing.ps1 with provision.ps1.
    #
    # A child inherits RamMB and CpuCores. Provisioning uses 8192 MB
    # for the build. A working Forge can use about 48 GB.
    [int]$Ram = 0,                          # megabytes, a multiple of 2, 512 or more
    [int]$Cores = 0,
    [switch]$Unregister,                    # freeze: also remove the VM block
    [switch]$NoRegister,                    # thaw: clear read-only but add no VM block
    [switch]$Force,                         # thaw: proceed even though a child exists
    [switch]$KeepRegistered,                # new: create the disk, but add no VM block
    [switch]$KeepVmFolder,                  # adopt: keep the empty VM folder
    [switch]$NoElevate,
    # The elevated child writes its output here for the parent shell.
    [string]$TranscriptTo = '',
    [switch]$WhatIfOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Load the vms.cfg format, path, and settings that children inherit.
. (Join-Path $PSScriptRoot 'vmscfg.ps1')
# Share the SSH host key cleanup with rm.ps1. A user can reuse a layer name.
. (Join-Path $PSScriptRoot 'hostkey.ps1')
# Check the layer name and resolved location before drop can delete it.
. (Join-Path $PSScriptRoot 'layerpath.ps1')
# Use the same RAM and CPU limits as provision.ps1.
. (Join-Path $PSScriptRoot 'sizing.ps1')
# The parent index helps thaw and drop find children outside scanned
# stores. Tests can run the index checks directly.
. (Join-Path $PSScriptRoot 'parents.ps1')
# Resolve the index path once so every operation reports the same path.
$script:parentIndex = Get-ParentIndexPath

function Say($m)  { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Note($m) { Write-Host "  $m" }
function Warn($m) { Write-Host "  $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  $m" -ForegroundColor Red }


# Record -Root at script scope. Inside a function, $PSBoundParameters
# contains the arguments for that function.
$script:rootGiven = $PSBoundParameters.ContainsKey('Root')

# The elevated process opens a separate window that closes at exit.
# Start-Process cannot combine -RedirectStandardOutput with -Verb RunAs,
# so use a transcript to bring its output back to the caller.
# PowerShell closes and flushes the transcript when the process exits.
if ($TranscriptTo) { try { Start-Transcript -Path $TranscriptTo -Force | Out-Null } catch { } }

# ------------------------------------------------------------------- AppSandbox must be off
# Stop before editing vms.cfg if AppSandbox can overwrite the edit.
# Freezing a disk also requires a stopped VM.
function Assert-AppSandboxClosed {
    $p = @(Get-Process -Name 'appsandbox' -ErrorAction SilentlyContinue)
    if (-not $p.Count) { return }

    Fail "AppSandbox is running (PID $($p[0].Id)). It can overwrite changes to vms.cfg."
    Fail '  Close the AppSandbox window or stop the headless daemon. Then run this command again.'
    Write-Host ''

    # Report how to stop AppSandbox without stopping it here. The user
    # chooses when to shut down the VMs. The daemon can run without a window.
    #
    # POST /v1/shutdown returns HTTP 409 while a VM runs. The force flag
    # terminates guests, which can leave the disk dirty. Shut down the VMs
    # gracefully before stopping the daemon. See shutdown_daemon() in
    # headless-api/asb.py.
    $hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
    $running = @()
    $endpoint = 'http://127.0.0.1:8787'
    if (Test-Path $hostJson) {
        try {
            $h = Get-Content $hostJson -Raw | ConvertFrom-Json
            $endpoint = $h.endpoint
            $hdr = @{ Authorization = "Bearer $($h.token)" }
            $running = @((Invoke-RestMethod -Uri "$endpoint/v1/vms" -Headers $hdr -TimeoutSec 10).vms |
                         Where-Object { $_.running } | ForEach-Object { $_.name })
        } catch { }
    }

    # The stop command can call the API without elevation. A later start
    # of AppSandbox with --headless requires it. See lib/forge/daemon.ps1.
    Note 'To stop the headless daemon, run the command below.'
    Write-Host ''
    Note '  dr-forge daemon stop'
    Write-Host ''
    if ($running.Count) {
        Note ("Running VMs: {0}" -f ($running -join ', '))
        Note 'The command waits for each VM to shut down before stopping the daemon.'
    } else {
        Note 'The command checks for running VMs before it stops the daemon.'
    }
    Write-Host ''

    # Use the running executable's path. If access to the process
    # hides its path, try the default installation.
    $exe = $p[0].Path
    if (-not $exe -or -not (Test-Path $exe)) {
        $exe = @('C:\AppSandbox\AppSandbox.exe') |
               Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    # Report the restart instructions before the user stops the daemon.
    if ($exe) {
        Note 'When you finish, restart the daemon with the command below.'
        Note '  dr-forge daemon start'
        Note "  Windows asks for administrator permission to run $exe --headless."
    } else {
        Warn 'Draugr could not find AppSandbox.exe. Give its path when you restart the daemon.'
    }
    exit 3
}

# ------------------------------------------------------------------------------ elevation
function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}
# THE CODE TESTS THE DAEMON BEFORE IT ASKS FOR ELEVATION. That is a change from
# the original script. Get-Process needs no elevation, but the restart below
# shows a UAC question. In the original order, you accepted a question, and then
# heard that AppSandbox ran and nothing happened. A refusal after a question
# teaches people to click through questions. --dry-run writes nothing, so it
# does not need a stopped daemon. Its main value is a rehearsal of a layer while
# the forge still runs.
if ($Mode -ne 'list' -and -not $WhatIfOnly) { Assert-AppSandboxClosed }

# Without elevation, New-VHD, Get-VHD, and Resize-VHD all answer "You do not
# have the required permission" (a test showed this). The message names the
# computer, not the cmdlet. Thus it looks like a policy problem, not like a
# missing UAC question.
if ($Mode -ne 'list' -and -not (Test-Elevated) -and -not $NoElevate) {
    Note 'the VHD cmdlets need elevation. Asking for it once (accept the UAC question).'
    # -Root goes through the GENERAL loop below. It is not forced in here. If
    # the code always gives it, the elevated child thinks that the user gave it.
    # The child prints what the user reads, so it reports a default as a choice.
    # The own default of the child is the same literal in this file. Thus,
    # without a value from the user, its omission is exact.
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
           '-Mode', $Mode, '-NoElevate')
    foreach ($p in @('Root', 'Name', 'Parent', 'From')) {
        if ($PSBoundParameters.ContainsKey($p)) { $a += @("-$p", "`"$($PSBoundParameters[$p])`"") }
    }
    foreach ($p in @('DiskGb', 'SshPort', 'Ram', 'Cores')) {
        if ($PSBoundParameters.ContainsKey($p)) { $a += @("-$p", $PSBoundParameters[$p]) }
    }
    foreach ($p in @('Unregister', 'KeepRegistered', 'KeepVmFolder', 'WhatIfOnly')) {
        if ($PSBoundParameters.ContainsKey($p)) { $a += "-$p" }
    }
    # A TEST SHOWED THIS. Without the three steps below, a refusal of the
    # elevated child is not visible here, and the caller runs the next command
    # as if this one worked. See the transcript note near the top of the file.
    $log = Join-Path $env:TEMP "dr-layer-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').log"
    $a += @('-TranscriptTo', "`"$log`"")
    try {
        $proc = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList ($a -join ' ')
    } catch {
        # A refusal of the UAC question throws, and returns no code. The plain
        # exception looks like a script fault, not like the decision of a
        # person.
        Fail 'elevation was refused, so nothing happened.'
        exit 24
    }

    if (Test-Path $log) {
        # The header, footer, and prompt echoes of the transcript are noise. The
        # lines between are what the child said. Filtered by pattern, not by
        # line number, because a header with a new field must not hide the first
        # line of real output.
        #
        # THE PROMPT ECHOES NEED STATE. That is why this is a foreach, and not
        # one more clause in a Where-Object. A transcript records each command
        # as a "PS>" line. At the record of the success state of the pipeline,
        # the host writes `PS>$global:?` and its result. Thus a clean run
        # printed this into the console of the caller (a test showed this):
        #
        #     start AppSandbox and 'layer-2-ue41' will be in the list.
        #   PS>$global:?
        #   True
        #
        # The code removes the True/False ONLY directly after that line. A
        # script can print a bare "True". A filter that removes each one hides
        # real output, only to clean an artifact.
        $skipNextBool = $false
        foreach ($line in (Get-Content $log)) {
            if ($line -match '^\*{5,}$' -or
                $line -match '^(Windows PowerShell transcript|Start time:|End time:|Username:|RunAs User:|Configuration Name:|Machine:|Host Application:|Process ID:|PSVersion:|PSEdition:|PSCompatibleVersions:|BuildVersion:|CLRVersion:|WSManStackVersion:|PSRemotingProtocolVersion:|SerializationVersion:|Transcript started)') {
                continue
            }
            if ($line -match '^PS>') {
                # The boolean result follows `PS>$global:?`. Each other PS> line
                # is only the echo of a command.
                $skipNextBool = ($line -match '^PS>\$global:\?\s*$')
                continue
            }
            if ($skipNextBool) {
                $skipNextBool = $false
                if ($line -match '^(True|False)\s*$') { continue }
            }
            Write-Host $line
        }
        Remove-Item $log -Force -ErrorAction SilentlyContinue
    } else {
        Warn "the elevated run left no transcript at $log. Its output is lost."
    }

    # Passed on, not hidden. `return` here reports success for a child that
    # refused. That is the other half of how one unseen failure became four.
    if ($proc.ExitCode -ne 0) { Fail "the elevated run exited $($proc.ExitCode)." }
    exit $proc.ExitCode
}

function Resolve-LayerDisk([string]$nameOrPath) {
    if ($nameOrPath -match '\.vhdx$') { return $nameOrPath }
    Join-Path (Join-Path $Root $nameOrPath) 'disk.vhdx'
}

# THE SAME QUESTION, ASKED OF EVERY STORE THIS CAN SEE.
#
# -Root is recorded nowhere. A layer created with --root D:\ForgeLayers was
# therefore invisible to every later verb unless the flag was repeated, and what
# it printed was "no disk at C:\ForgeLayers\<name>\disk.vhdx" -- a path the
# user never named, about a disk that Draugr could already see.
# Get-LayerCandidates enumerates -Root, every fixed drive's ForgeLayers and each
# VhdxPath in vms.cfg. The resolver did not use it. Now --root is a
# disambiguator rather than something to remember.
#
# AMBIGUITY IS A REFUSAL, never a choice. Two stores can hold a layer of the
# same name, and picking one of them would write to a disk on another drive.
# That is the failure this exists to prevent, not a case to resolve cleverly.
#
# `drop` DOES NOT USE THIS, on purpose: it removes a directory, and it builds
# its own path from -Root. Widening what a bare name can reach is right for
# reading, for freeze, thaw and set, and wrong for the one verb that deletes.
#
# It needs $vmBlocks, so it cannot be called before vms.cfg is read. Every verb
# runs after that.
function Resolve-LayerDiskWide([string]$nameOrPath) {
    $joined = Resolve-LayerDisk $nameOrPath
    if ($nameOrPath -match '\.vhdx$') { return $joined }
    if (Test-Path $joined) { return $joined }

    $cand = Get-LayerCandidates
    $hits = @(Select-LayerDiskByName $nameOrPath $cand.Disks)
    if (@($hits).Count -eq 1) {
        Note "'$nameOrPath' is not under $Root, so this uses the one elsewhere:"
        Note "    $($hits[0])"
        Note '  Nothing records where a layer lives. Give --root to say which store you mean.'
        return $hits[0]
    }
    if (@($hits).Count -gt 1) {
        Fail "'$nameOrPath' names a layer in more than one store:"
        foreach ($h in $hits) { Fail "    $h" }
        Fail '  Nothing records which one you mean, so this changes neither. Give'
        Fail '  --root <store>, or the full path to the disk.'
        exit 20
    }
    # NOT FOUND AND CANNOT TELL ARE DIFFERENT ANSWERS. A store that could not be
    # listed contributes no candidates, and "no layer of that name anywhere"
    # would then be a claim this code cannot make.
    Fail "no disk at $joined"
    if (@($cand.Errors).Count) {
        Fail '  and whether one exists elsewhere could NOT be established:'
        foreach ($e in $cand.Errors) { Fail "    $e" }
    } else {
        Fail "  and no layer called '$nameOrPath' in any store this can see."
    }
    exit 21
}

# Test-LayerName and Test-UnderRoot are in layerpath.ps1, dot-sourced at the
# top of this file, because dot-sourcing THIS file runs it. That is how
# tests/forge-ps.bats can execute them.

# ------------------------------------------------------------------ what a layer remembers
# WHY A SIDECAR FILE. `new` copies RamMB, CpuCores, GpuMode, GpuName, and
# NetworkMode from a VM BLOCK. But the purpose of a frozen layer is that no VM
# block points to it. Thus the configuration that a child must inherit
# disappears at exactly the time that the base becomes a base. -From exists to
# hide that. If you forget it, it fails SILENTLY. The fallback is "the first
# VM block in vms.cfg", an unrelated VM, and its GPU and network values go into
# the layer without a message. A record next to the disk makes the chain
# describe itself, and -From becomes an override, not a thing to remember.
#
# A layer that differs from its parent in GpuMode or NetworkMode behaves
# differently from its base. That kind of difference shows three steps away.
function Get-LayerInfoPath([string]$diskPath) {
    Join-Path (Split-Path $diskPath -Parent) 'layer.json'
}
function Save-LayerInfo([string]$diskPath, $src, [string]$why) {
    $o = [ordered]@{}
    foreach ($k in $script:carried) { $o[$k] = Get-Val $src $k }
    $o['source'] = Get-Val $src 'Name'
    $o['when']   = (Get-Date).ToString('s')
    $o['why']    = $why
    $f = Get-LayerInfoPath $diskPath
    if ($WhatIfOnly) { Note "would record the inherited configuration in $f"; return }
    # BEFORE AN ELEVATED WRITE. This process asked for elevation to reach the
    # VHD cmdlets, and WriteAllText follows a link, so a link at this name sends
    # an administrator's write wherever it points. Get-MetadataFileProblem in
    # layerpath.ps1 says what it checks and what it does not.
    $bad = Get-MetadataFileProblem $f
    if ($bad) {
        Fail "$f is a $bad, so this will not write there."
        Fail '  A link would send this write, which runs elevated, somewhere'
        Fail '  else. Nothing in Draugr ever creates one at that name.'
        Fail '  Remove it, or use --root <store> to work in a place you control.'
        exit 22
    }
    [IO.File]::WriteAllText($f, ($o | ConvertTo-Json))
    Note "configuration recorded in $(Split-Path $f -Leaf)"
}
function Read-LayerInfo([string]$diskPath) {
    $f = Get-LayerInfoPath $diskPath
    if (-not (Test-Path $f)) { return $null }
    # The same question for the read, because this file decides which GpuMode
    # and NetworkMode a new layer inherits. $null is the ordinary "no record"
    # answer and every caller already handles it, so a redirected file leaves
    # the layer described by its parent rather than by whatever that link found.
    $bad = Get-MetadataFileProblem $f
    if ($bad) {
        Note "ignoring $f: it is a $bad, so it does not describe this layer."
        return $null
    }
    try { return (Get-Content $f -Raw | ConvertFrom-Json) } catch { return $null }
}
# ------------------------------------------------------ is -Root the place you meant?
# A DEFAULT DECIDES WHERE A LAYER GOES, not the command. Without a value, -Root
# is C:\ForgeLayers. Thus `adopt -Name layer-0` names no destination. That is
# good until it is wrong. New-Item -Force builds a whole missing chain without a
# message. Thus a -Root with a typo is created as easily as the correct one.
# `adopt` then moves the ONLY copy of a base into it.
#
# The depth is the signal. A missing layer store is normal at the first use. If
# its PARENT is also missing, it is probably not the path that you meant. The
# same reason as -DiskDir in forge-provision.ps1, where a user asked first. The
# user read the command, and wanted to know how it found the place. That is the
# correct question.
function Show-Root([switch]$Creating) {
    if ($script:rootGiven) {
        Note "root    $Root  (as given)"
    } else {
        Note "root    $Root  (the default: nothing set DRAUGR_FORGE_LAYERS)"
        Note '        --root <path> puts layers in another place for one command,'
        Note '        and DRAUGR_FORGE_LAYERS sets it permanently. It must be outside'
        Note '        the own tree of AppSandbox, and on your fastest volume, not'
        Note '        your largest.'
    }
    if (Test-Path $Root) { return }
    Note ("        it does not exist yet{0}" -f $(if ($Creating) { '. The code creates it' } else { '' }))
    $up = Split-Path $Root -Parent
    if ($up -and -not (Test-Path $up)) {
        Warn "        and its parent, $up, does not exist either. Look at the spelling."
        Warn '        The code creates a -Root with a typo as easily as a correct one, and'
        Warn '        the layer then lives in a place that you did not want.'
    }
}

# ----------------------------------------------------------------- who differences from this
# EACH disk, in any place, that has $disk as its parent. `thaw` and `drop` both
# need this guard, and it must look WIDER THAN -Root.
#
# A TEST on this host: C:\ForgeLayers\layer-1 is the parent of
# D:\ForgeLayers\layer-2-ue411. The previous version of this test (inside
# `drop`) scanned only -Root. Thus `drop -Name layer-1`, with the default -Root
# C:\ForgeLayers, found no children, and removed the parent of each engine layer
# on D:. The guard existed, but looked in one place. One layer store for each
# drive is the normal layout here. The engine layers are the large ones, so they
# go on the large disk.
#
# The code searches three places, because a disk can be in each of them:
#   - -Root, whatever it is in this run.
#   - <drive>\ForgeLayers on each FIXED drive, the convention of this script. Thus it
#     also finds a store on a drive that nobody named.
#   - each VhdxPath in vms.cfg, because a registered disk does not have to be in a layer
#     store. forge-provision.ps1 builds layer-0 in the own directory of AppSandbox, on purpose.
# The code skips removable drives, on purpose. A spin-up of an absent USB disk
# to ask about a parent that nobody put there is a slow way to learn nothing.
#
# AND THREE PLACES IS STILL NOT THE GUARD. It is wide, and it is the layout that
# people have, but a child outside all three was invisible and the verb then
# reported "children none". `new --root <somewhere else> --keep-registered`
# leaves exactly that (U05 of the security review). What closes it is a RECORD
# of each edge, written where the edge is made. parents.ps1 holds that record,
# and merges the two halves into one answer.
#
# Get-FullPath is in layerpath.ps1, with the other path comparisons, so that
# parents.ps1 and the tests can use the one copy.
#
# EVERY DISK THIS SCAN CAN REACH. The three sources are the subject of the
# comment above. The enumeration is here, because it reads the real drives of
# this machine and the vms.cfg of this run. The matching is in parents.ps1,
# where a test can execute it.
#
# A FAILED LISTING IS NOT AN EMPTY ONE. It used to be -ErrorAction
# SilentlyContinue alone, so a store that could not be read contributed no
# candidates and the verb reported "children none", the same bug `adopt` had
# with its stray-disk listing. The errors travel with the list and the guard
# turns them into "cannot tell".
function Get-LayerCandidates {
    $stores = @($Root)
    foreach ($d in [IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -eq 'Fixed') { $stores += (Join-Path $d.Name 'ForgeLayers') }
    }
    $disks = @()
    $errs = @()
    foreach ($r in ($stores | Select-Object -Unique)) {
        if (-not (Test-Path $r)) { continue }
        $listErr = @()
        $dirs = @(Get-ChildItem $r -Directory -ErrorAction SilentlyContinue -ErrorVariable listErr)
        if (@($listErr).Count) { $errs += "$r ($($listErr[0].Exception.Message.Split([char]10)[0]))" }
        foreach ($d in $dirs) { $disks += (Join-Path $d.FullName 'disk.vhdx') }
    }
    # A registered disk does not have to be in a layer store at all:
    # forge-provision.ps1 builds layer-0 in the own directory of AppSandbox.
    foreach ($b in $vmBlocks) { $v = Get-Val $b 'VhdxPath'; if ($v) { $disks += $v } }
    [pscustomobject]@{ Disks = $disks; Errors = $errs }
}

# The one question `thaw` and `drop` ask. The answer merges the scan with the
# recorded parent references, so that a child outside every scanned place still
# refuses the operation.
function Get-LayerGuard([string]$disk) {
    $cand = Get-LayerCandidates
    Get-ChildGuard -Disk $disk -Candidates $cand.Disks -ScanErrors $cand.Errors -Index $script:parentIndex
}

# ONE PRINTER FOR BOTH VERBS, because they said almost the same thing in two
# places and only one of them had learned to mention the index. It prints and
# answers nothing: each verb decides for itself what a refusal costs.
function Show-ChildGuard($g, [string]$consequence) {
    if (@($g.Children).Count) {
        Fail "$(@($g.Children).Count) layer(s) difference from this one:"
        foreach ($c in $g.Children) { Fail "    $($c.Path)" }
        foreach ($c in $g.Children) { Note "      $($c.Verdict) [$($c.Source)]: $($c.Why)" }
        Fail "  $consequence"
    }
    # A reference that cannot be checked is the state this guard exists for, so
    # it says what to do about it rather than only that it happened.
    if ($g.CannotTell) {
        Fail '"nothing differences from this disk" could NOT be established:'
        foreach ($w in $g.Why) { Fail "    $w" }
        Fail "  The parent index is $($g.IndexPath). It only ever ADDS a refusal, so you"
        Fail '  can delete it and the scan still runs. You then lose the record of any child'
        Fail '  that lives outside the places the scan looks.'
    }
    # An alarm is about ANOTHER chain, so it never blocks this disk. It is still
    # printed every time, because nothing else in the stack reports it at all.
    foreach ($a in $g.Alarms) {
        Warn "$($a.Path)"
        Warn "  $($a.Verdict): $($a.Why)"
    }
    # The index is partial until something records every child. Saying so is
    # what keeps "children none" from sounding like a proof.
    if (@($g.Unrecorded).Count -and $g.IndexState -ne 'unreadable') {
        foreach ($u in $g.Unrecorded) { Note "not in the parent index (found by the scan): $u" }
    }
}

function Get-Chain([string]$disk) {
    $chain = @()
    $p = $disk
    while ($p -and (Test-Path $p)) {
        $v = Get-VHD -Path $p
        $chain += [pscustomobject]@{
            Path = $p; Type = $v.VhdType
            SizeGb = [math]::Round($v.Size / 1GB)
            OnDiskGb = [math]::Round($v.FileSize / 1GB, 2)
            ReadOnly = (Get-Item $p -Force).IsReadOnly
        }
        $p = $v.ParentPath
    }
    $chain
}

# =========================================================================== list
if ($Mode -eq 'list') {
    Say 'registered VMs'
    foreach ($b in (Read-Cfg | Where-Object { $_.Header -eq 'VM' })) {
        $n = Get-Val $b 'Name'; $d = Get-Val $b 'VhdxPath'
        Note ("{0,-16} ssh:{1,-6} {2} GB  {3}" -f $n, (Get-Val $b 'SshPort'), (Get-Val $b 'HddGB'), $d)
        if ((Test-Elevated) -and (Test-Path $d)) {
            foreach ($c in (Get-Chain $d)) {
                Note ("      {0,-12} {1,4} GB cap, {2,7} GB used{3}  {4}" -f $c.Type, $c.SizeGb,
                      $c.OnDiskGb, $(if ($c.ReadOnly) { ', frozen' } else { '' }), (Split-Path $c.Path -Parent))
            }
        }
    }
    Say 'layers'
    Show-Root
    if (-not (Test-Path $Root)) { Note '(none yet)'; return }
    foreach ($d in (Get-ChildItem $Root -Directory | Sort-Object Name)) {
        $disk = Join-Path $d.FullName 'disk.vhdx'
        if (-not (Test-Path $disk)) { Note "$($d.Name)  (no disk.vhdx)"; continue }
        $i = Get-Item $disk -Force
        Note ("{0,-20} {1,7} GB on disk{2}" -f $d.Name, [math]::Round($i.Length / 1GB, 2),
              $(if ($i.IsReadOnly) { '  frozen' } else { '  WRITABLE' }))
    }
    # THE RECORDED PARENT REFERENCES, which is the only part of this command
    # that is NOT about one root. Reported here and nowhere else, because a
    # corrupt index refuses `thaw` and `drop` and this is the one verb that can
    # show it without elevation. Test-Path only: Get-VHD needs elevation, and
    # the full re-check belongs in the guard that acts on it.
    Say 'recorded parent references'
    $idx = Read-ParentIndex -Index $script:parentIndex
    Note "index   $($script:parentIndex)"
    if ($idx.State -eq 'unreadable') {
        # Single quotes: a backtick in a double-quoted PowerShell string is the
        # escape character, so "`thaw`" prints a tab and "haw".
        Fail 'it cannot be read, so thaw and drop will refuse until this is dealt with:'
        foreach ($b in $idx.Bad) { Fail "    $b" }
        Fail '  The index only ever ADDS a refusal, so deleting it is safe: the scan still'
        Fail '  runs, and what is lost is the record of children outside the places it looks.'
    } elseif ($idx.State -eq 'absent') {
        Note 'none yet. `new` records one for each child it creates'
    } else {
        Note "$(@($idx.Entries).Count) recorded"
        foreach ($e in $idx.Entries) {
            # A missing file on either side is a dead record, not an alarm: the
            # guard prunes a child that is gone, and `adopt` moving a base
            # leaves a parent path that nothing will match again.
            $gone = @()
            if (-not (Test-Path -LiteralPath $e.child)) { $gone += 'the child is gone' }
            if (-not (Test-Path -LiteralPath $e.parent)) { $gone += 'the parent is gone' }
            Note ("  {0}`n      parent {1}{2}" -f $e.child, $e.parent,
                  $(if (@($gone).Count) { "   [$($gone -join ', ')]" } else { '' }))
        }
        foreach ($b in $idx.Bad) { Warn "unusable $b" }
    }

    # ONE ROOT IS NOT EACH ROOT, and nothing above says so. When layers are on
    # two volumes (the usual case: a base on the fast disk, and the engine
    # layers on the large one), no single run of this command shows all. The
    # list looks complete in both cases. Said after the layers, not next to the
    # root, because it is about what is MISSING from the list above.
    Note 'this is one root. This list does not show layers under another root:'
    Note '        dr-layer list --root <path>'
    if (-not (Test-Elevated)) { Warn 'run elevated, to see each chain and its parents.' }
    return
}

if (-not $Name) { Fail "-Name is required for '$Mode'."; exit 2 }
# One chokepoint for every verb that takes a name, before any of them joins it
# to -Root. `freeze` and `show` also accept a path to a .vhdx, which is a
# documented second form and reaches no deletion. Everything else must be one
# layer name. See Test-LayerName for what `drop` did without this.
if ($Name -notmatch '\.vhdx$' -and -not (Test-LayerName $Name)) {
    Fail "'$Name' is not a layer name."
    Fail '  A layer name is ONE name under the layer root: letters, digits, dot,'
    Fail '  underscore and hyphen, starting with a letter or a digit. It is not a'
    Fail '  path, and it cannot contain \ / or :'
    exit 2
}
# Tested again, and not without a reason. The first test was before the UAC
# question, and somebody can start a daemon while that question is on the
# screen. The edit depends on this test.
if (-not $WhatIfOnly) { Assert-AppSandboxClosed }
# @() IS NECESSARY. When a function returns an array with one element,
# PowerShell unrolls it. Thus, for a vms.cfg with one block, `$cfg = Read-Cfg`
# gives a bare PSCustomObject. `adopt` leaves exactly that after it removes the
# registration of the last VM. `$cfg += <block>` in `new` then failed with "does
# not contain a method named 'op_Addition'", after the code already wrote the
# child disk and its layer.json. A TEST SHOWED THIS, at the build of layer-1 on
# a newly adopted layer-0.
$cfg = @(Read-Cfg)
$vmBlocks = @($cfg | Where-Object { $_.Header -eq 'VM' })

# ========================================================================= adopt
# Make the disk of a finished VM into a frozen layer, in the order that keeps it
# safe all the time. A manual version of this step needs facts that
# nobody must have to know. The configuration must be captured BEFORE the
# rewrite of vms.cfg. The move must come before the freeze. A removal of the
# registration is not the same as a delete.
if ($Mode -eq 'adopt') {
    if (-not $Name) { Fail '-Name is required: the VM to adopt. It becomes the layer.'; exit 2 }
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $Name })
    if (-not $owner) {
        Fail "no VM called '$Name' in vms.cfg."
        Fail "  registered: $(($vmBlocks | ForEach-Object { Get-Val $_ 'Name' }) -join ', ')"
        exit 21
    }
    $src  = $owner[0]
    $from = Get-Val $src 'VhdxPath'
    if (-not $from)             { Fail "'$Name' has no VhdxPath in vms.cfg."; exit 21 }
    if (-not (Test-Path $from)) { Fail "'$Name' points to $from, which is not there."; exit 21 }

    $dir   = Join-Path $Root $Name
    $disk  = Join-Path $dir 'disk.vhdx'
    $inPlace = ($disk -eq $from)
    if (-not $inPlace -and (Test-Path $disk)) {
        Fail "$disk already exists. Refusing to overwrite it."; exit 20
    }

    Say "adopt '$Name' as a layer"
    Show-Root -Creating
    $gb = [math]::Round((Get-Item $from -Force).Length / 1GB, 1)
    Note "disk    $from  ($gb GB on disk)"
    if ($inPlace) {
        # A base built with -DiskDir in the layer store. The docs now advise
        # against that, but some disks already have that layout. For them,
        # there is nothing to move. The freeze and the removal of the
        # registration are the whole job.
        Note 'already under -Root, so there is nothing to move'
    } else {
        $sameVol = (Split-Path $from -Qualifier) -eq (Split-Path $disk -Qualifier)
        Note "move to $disk"
        if ($sameVol) {
            Note '        same volume, so this is a rename. No bytes are copied'
        } else {
            Warn '        ACROSS VOLUMES, so each byte is copied. Allowed, but not fast.'
        }
    }

    if (-not $inPlace -and -not $WhatIfOnly) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    # The configuration is recorded FIRST, while the VM block is still there to
    # read. After the rewrite, the code must read it from a file that no longer
    # has it.
    Save-LayerInfo $disk $src "adopted from VM '$Name'"

    if ($inPlace) {
        Note 'disk stays where it is'
    } elseif ($WhatIfOnly) {
        Note "would move the disk to $disk"
    } else {
        Move-Item -LiteralPath $from -Destination $disk
        Note 'disk moved'
        # Proof that it survived, before a permanent change of vms.cfg. A move
        # that gives an unreadable file, and a VM without its registration,
        # leaves nothing to go back to.
        try { [void](Get-VHD -Path $disk -ErrorAction Stop); Note 'Get-VHD reads it. The move is good' }
        catch {
            Fail "the code cannot read the moved disk: $($_.Exception.Message)"
            Fail "  It is at $disk, and vms.cfg did NOT change. '$Name' still points to"
            Fail '  the old path. Move it back there before you do anything else.'
            exit 20
        }
    }

    # Frozen before the removal of the registration, not after. While a VM block
    # still names it, only the read-only attribute protects the chain from a
    # careless start.
    if ($WhatIfOnly) {
        Note "would set read-only on $disk"
    } else {
        $i = Get-Item $disk -Force
        if ($i.IsReadOnly) { Note 'already frozen' }
        else { Set-ItemProperty -Path $disk -Name IsReadOnly -Value $true; Note 'read-only set' }
    }

    # Remove the registration: the VM block goes, and each file stays. This ends
    # the exposure. It is not the same as a delete of the VM, which removes the
    # folder too.
    $cfg = @($cfg | Where-Object { $_ -notin $owner })
    Write-Cfg $cfg
    # IN THE SAME MOOD AS THE LINES AROUND IT. Write-Cfg obeys -WhatIfOnly, and
    # says "would back up ... and rewrite". Before, a dry run then told the
    # removal of the registration in the past tense. It reported an act that it
    # did not do, between two lines that both said "would". The first real dry
    # run of adopt found it.
    if ($WhatIfOnly) {
        Note "would remove the registration of '$Name': AppSandbox would no longer know that this disk exists"
    } else {
        Note "'$Name' has no registration now: AppSandbox no longer knows that this disk exists"
        # The VM is gone, so its host key has no use. The disk lives on as a
        # layer, but a child boots with its OWN name, and connects to its own
        # alias. Thus nothing here needs it.
        $hk = Clear-ForgeHostKey $Name
        if ($hk) { Note $hk }
    }

    # The folder of the VM stays, with no disk in it. Its removal is part of the
    # purpose, so the code does it here, and does not leave it as a seventh
    # step. But never while a .vhdx is still in it, for each reason.
    if (-not $inPlace) {
        $old = Split-Path $from -Parent
        # Under -WhatIfOnly, the disk is still in there, because nothing moved.
        # Thus the code counts it as extra, and the dry run reports a refusal
        # that the real run does not make. Do not count exactly that one file,
        # and nothing else.
        # -Force, and the errors kept. Without -Force a HIDDEN .vhdx is not
        # listed, and -ErrorAction SilentlyContinue alone turned a directory
        # that could not be read into the answer "no disks in here", which is
        # the answer that leads to the recursive delete below. An enumeration
        # that failed is not an enumeration that found nothing.
        #
        # .avhdx TOO, and not by -Filter. A checkpoint disk is a disk: it holds
        # the writes that a snapshot kept, and `-Filter *.vhdx` does not match
        # it. (-Filter is also the Win32 matcher, which answers for 8.3 aliases
        # as well, so an exact extension test is the honest form.)
        $strayErr = @()
        $stray = @(Get-ChildItem $old -Recurse -Force `
                       -ErrorAction SilentlyContinue -ErrorVariable strayErr |
                   Where-Object { $_.Extension -in '.vhdx', '.avhdx' } |
                   Where-Object { -not ($WhatIfOnly -and $_.FullName -eq $from) })

        # WHAT MAY BE DELETED, BY NAME. The folder of the VM is removed because
        # tidying up is part of what adopt is for, but "the disk is gone" is
        # not "nothing here matters". The old code removed the folder whole as
        # long as no .vhdx was left, so a note, a script or a build output that
        # somebody had put beside the VM went with it, unnamed.
        #
        # These four names are what AppSandbox leaves next to a VM. Measured on
        # the layer store of this machine: layer-1 and layer-3-unreal hold
        # exactly snapshots\, vm.vmgs, vm.vmrs and vm_state.json beside their
        # disk. Anything else means the folder stays, and the extra entries are
        # named, because only you can say whether they matter.
        $ownArtifacts = @('vm.vmgs', 'vm.vmrs', 'vm_state.json', 'snapshots')
        $foreignErr = @()
        $foreign = @(Get-ChildItem $old -Force `
                         -ErrorAction SilentlyContinue -ErrorVariable foreignErr |
                     Where-Object { $_.Name -notin $ownArtifacts } |
                     Where-Object { -not ($WhatIfOnly -and $_.FullName -eq $from) })

        # NEVER THE ROOT. The header of this file warns not to build a VM
        # inside the layer store, because its folder is one delete from taking
        # every layer with it. This is that delete, so it asks.
        $oldFull  = (Get-FullPath $old).TrimEnd('\')
        $rootFull = (Get-FullPath $Root).TrimEnd('\')
        $isRootish = ($oldFull -ieq $rootFull) -or
                     $rootFull.StartsWith($oldFull + '\', [StringComparison]::OrdinalIgnoreCase) -or
                     ([IO.Path]::GetPathRoot($oldFull).TrimEnd('\') -ieq $oldFull)

        if ($KeepVmFolder) {
            Note "kept     $old (-KeepVmFolder). It holds no disk now"
        } elseif ($isRootish) {
            Warn "NOT removing $old. It is the layer root, holds it, or is a drive root."
            Warn '  The VM was built inside the layer store. Move what you want to keep,'
            Warn '  and remove that folder yourself.'
        } elseif ($strayErr.Count -or $foreignErr.Count) {
            Warn "NOT removing $old. Its contents could not be listed:"
            foreach ($e in @($strayErr) + @($foreignErr)) { Warn "  $($e.Exception.Message)" }
            Warn '  A folder that cannot be read is not a folder that is known to be empty.'
        } elseif ($stray.Count) {
            # A disk first, and by its full path: it is the one leftover whose
            # loss cannot be undone, and it can be nested inside snapshots\.
            Warn "NOT removing $old. It still holds $($stray.Count) disk file(s):"
            foreach ($f in $stray) { Warn "  $($f.FullName)" }
            Warn '  Something else is there. Look before you delete it yourself.'
        } elseif ($foreign.Count) {
            Warn "NOT removing $old. It holds $($foreign.Count) entry(s) that the forge did not put there:"
            foreach ($f in $foreign) { Warn "  $($f.Name)" }
            Warn '  Only snapshots, vm.vmgs, vm.vmrs and vm_state.json are removed with the'
            Warn '  folder. Move what you want to keep, then remove it yourself.'
        } elseif ($WhatIfOnly) {
            Note "would remove $old (now with no disk)"
        } else {
            Remove-Item $old -Recurse -Force
            Note "removed  $old (what the VM left. The disk is in another place now)"
        }
    }

    Write-Host ''
    Note "'$Name' is now a frozen layer at $disk"
    Note "next:  dr-layer new layer-1 --parent $Name"
    Note '       --from is no longer necessary. The configuration is in layer.json next to the disk.'
    return
}

# =========================================================================== new
if ($Mode -eq 'new') {
    if (-not $Parent) { Fail '-Parent is required: a layer name, or a path to a .vhdx.'; exit 2 }
    # A Windows guest name has 15 characters at most (NetBIOS), with letters,
    # digits, and hyphens. The DISK path has no such limit. Only the name of the
    # VM has it.
    if ($Name.Length -gt 15 -or $Name -notmatch '^[A-Za-z0-9-]+$' -or
        $Name -match '^-' -or $Name -match '-$' -or $Name -match '^[0-9]+$') {
        Fail "'$Name' is not a valid Windows guest name (<=15 characters, letters/digits/hyphens,"
        Fail '  not all digits, no hyphen at the start or the end).'
        exit 2
    }
    if ($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $Name }) {
        Fail "a VM called '$Name' is already in vms.cfg."; exit 20
    }
    $parentDisk = Resolve-LayerDiskWide $Parent
    if (-not (Test-Path $parentDisk)) { Fail "no parent disk at $parentDisk"; exit 21 }
    $dir = Join-Path $Root $Name
    $disk = Join-Path $dir 'disk.vhdx'
    if (Test-Path $disk) { Fail "$disk already exists."; exit 20 }

    $pv = Get-VHD -Path $parentDisk
    $parentGb = [math]::Round($pv.Size / 1GB)
    if ($DiskGb -and $DiskGb -lt $parentGb) {
        Fail "-DiskGb $DiskGb is smaller than the $parentGb GB of the parent."
        Fail '  A differencing child can grow, but never shrink. Nothing was created.'
        exit 20
    }

    Say "new layer '$Name' on $Parent"
    Show-Root -Creating
    Note "parent  $parentDisk ($parentGb GB)"
    Note "child   $disk"
    Note "size    $(if ($DiskGb -and $DiskGb -gt $parentGb) { "$DiskGb GB (grown)" } else { "$parentGb GB (inherited)" })"

    # Freeze the parent BEFORE it gets a child. A write to the parent of a
    # differencing child damages the child, silently, and nothing in the stack
    # warns about it.
    if (-not (Get-Item $parentDisk -Force).IsReadOnly) {
        Warn "the parent is still WRITABLE. Freeze it first:  dr-layer freeze $Parent"
        Warn '  A write to a parent after a child exists damages the child, without a message.'
        if (-not $WhatIfOnly) { Fail 'refusing to build on a writable parent.'; exit 20 }
    }

    if ($WhatIfOnly) { Note 'nothing was created (-WhatIfOnly)'; return }

    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    New-VHD -Path $disk -ParentPath $parentDisk -Differencing | Out-Null
    Note 'differencing disk created'
    if ($DiskGb -and $DiskGb -gt $parentGb) {
        Resize-VHD -Path $disk -SizeBytes ([int64]$DiskGb * 1GB)
        Note "grown to $DiskGb GB (the parent did not change: still $parentGb GB)"
    }
    # InstallComplete is next to the disk. Without it, AppSandbox offers to
    # install Windows on top of a disk that already has it.
    [IO.File]::WriteAllText((Join-Path $dir 'vm_state.json'), '{"installComplete":1}')

    # THE PARENT REFERENCE IS RECORDED HERE, where the only process that knows
    # about this edge is running. A later scan can find this child only if it
    # lands in a place the scan looks, and -KeepRegistered with a -Root of its
    # own leaves exactly a child that it will not. See parents.ps1.
    #
    # The disk already exists at this point, so a failure to record is a WARNING
    # and not a refusal: the honest outcome is to say that this child is known
    # to the scan alone. Read with Get-VHD after the resize, because the record
    # must hold what the file says now.
    $kid = Get-VhdFacts -Path $disk
    $recFailed = ''
    if (-not $kid.Ok) {
        $recFailed = "the new disk could not be read back: $($kid.Why)"
    } else {
        $rec = Add-ParentRecord -Child $disk -Parent $parentDisk -Id $kid.Id -Index $script:parentIndex
        if ($rec.Ok) { Note "parent reference recorded ($($kid.Id))" } else { $recFailed = $rec.Why }
    }
    # One message for both ways it can fail, and it says what is lost rather
    # than only that something went wrong.
    if ($recFailed) {
        Warn "the parent reference was NOT recorded: $recFailed"
        Warn '  `thaw` and `drop` of the parent then depend on the scan alone, which sees'
        Warn "  only $Root, every <drive>\ForgeLayers and the disks in vms.cfg."
    }

    if ($KeepRegistered) { Note 'no VM block added (-KeepRegistered)'; return }

    # Copy the values that must match. If the VM of the parent is still
    # registered, take them from it. Otherwise take them from -From, or from the
    # only VM that exists. Most of all GpuMode, GpuName, and NetworkMode: a
    # layer that differs from its parent in those behaves differently from its
    # base.
    if ($From) {
        # Named explicitly, so a miss is an error. A fallback to "some other VM"
        # here copies the wrong GpuMode or NetworkMode into a layer, and says
        # nothing.
        $src = @($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $From })
        if (-not $src) { Fail "no VM called '$From' in vms.cfg."; exit 21 }
        $src = $src[0]
    } else {
        $src = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -eq $parentDisk }) |
               Select-Object -First 1
        if (-not $src) {
            # The own record of the parent, written by `adopt` or by a previous
            # `new`. It is better than a VM block that only happens to exist,
            # because it describes THIS chain.
            $info = Read-LayerInfo $parentDisk
            if ($info) { $src = ConvertTo-CfgBlock $info "$Parent/layer.json" }
        }
        if (-not $src) {
            # The last choice, with a clear warning. Before, this path copied
            # the GpuMode and NetworkMode of an unrelated VM into a layer, and
            # said nothing.
            $src = $vmBlocks | Select-Object -First 1
            if ($src) {
                Warn "nothing points to the parent, and it has no layer.json. Thus the values"
                Warn "  come from '$(Get-Val $src 'Name')', which possibly has nothing to do"
                Warn '  with this chain. Give -From to select on purpose.'
            }
        }
        if (-not $src) { Fail 'no existing VM block to copy values from. Give -From.'; exit 20 }
    }
    Note "values copied from '$(Get-Val $src 'Name')'"

    # THE OVERRIDE GOES INTO $src, so that it reaches BOTH writers below.
    # Save-LayerInfo and New-VmBlock are written from this one block, and `thaw`
    # rebuilds the block from the layer.json that the first of them wrote. A
    # value that reached only the VM block would be reverted by the next thaw:
    # a number that is right until an unrelated command runs.
    $sz = Test-VmSizing -Ram $Ram -Cores $Cores -HostRamMb (Get-HostRamMb) -HostCores $env:NUMBER_OF_PROCESSORS
    foreach ($n in $sz.Notes) { Note $n }
    foreach ($w in $sz.Warn) { Warn $w }
    if ($sz.Refuse) { Fail $sz.Refuse; exit 2 }
    if ($sz.Ram)   { $src = Set-CfgVal $src 'RamMB' $sz.Ram;    Note "RAM set to $($sz.Ram) MB" }
    if ($sz.Cores) { $src = Set-CfgVal $src 'CpuCores' $sz.Cores; Note "cores set to $($sz.Cores)" }

    $SshPort = Resolve-SshPort $SshPort $vmBlocks
    if ($SshPort -lt 0) { Fail 'that ssh port is already in use. Give --ssh-port.'; exit 20 }
    Note "ssh port $SshPort"

    $hdd = if ($DiskGb) { $DiskGb } else { $parentGb }
    # The child also records what it inherited. Thus the chain still works after
    # the freeze of this layer and the removal of its registration. Without it,
    # each freeze opens the same hole again.
    Save-LayerInfo $disk $src "inherited from '$Parent' when '$Name' was created"

    $cfg += New-VmBlock $Name $src $disk $hdd $SshPort
    Write-Cfg $cfg
    Note "start AppSandbox, and '$Name' is in the list."
    return
}

# =========================================================================== freeze
if ($Mode -eq 'freeze') {
    # Resolve-LayerDiskWide refuses by itself when there is nothing to use, so
    # the Test-Path that used to be here would only repeat its message.
    $disk = Resolve-LayerDiskWide $Name
    Say "freeze '$Name'"
    $i = Get-Item $disk -Force
    if ($i.IsReadOnly) {
        Note 'already frozen'
    } elseif ($WhatIfOnly) {
        Note "would set read-only on $disk"
    } else {
        # The read-only ATTRIBUTE is the guard that really works. AppSandbox
        # boots a VM that points to a parent, and that write silently breaks
        # each child below it. A failed open is much better than a damaged
        # chain.
        Set-ItemProperty -Path $disk -Name IsReadOnly -Value $true
        Note "read-only set on $disk"
    }
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -eq $disk })
    if ($owner -and $Unregister) {
        # Recorded before the removal of the block, for the same reason as in
        # adopt. After the rewrite, there is no place to read these from.
        Save-LayerInfo $disk $owner[0] "recorded when '$(Get-Val $owner[0] 'Name')' lost its registration"
        $cfg = @($cfg | Where-Object { $_ -notin $owner })
        Write-Cfg $cfg
        Note "removed the VM block(s): $(($owner | ForEach-Object { Get-Val $_ 'Name' }) -join ', ')"
    } elseif ($owner) {
        Warn "'$(Get-Val $owner[0] 'Name')' still points to this disk."
        Warn '  Read-only stops a write, but -Unregister removes the risk completely.'
    }
    return
}

# =========================================================================== thaw
# The opposite of `freeze`, and the reason why `freeze` is safe to automate. A
# permanent step that runs without a request needs an undo with one command.
# Otherwise the first wrong guess costs an afternoon of `attrib -r`, and a
# vms.cfg block built again from memory.
#
# WHAT IT UNDOES. `freeze -Unregister` does two things, so this undoes both. It
# clears the read-only attribute, and builds the VM block again from the
# layer.json that freeze recorded. -NoRegister clears only the attribute.
#
# WHAT IT CANNOT UNDO. Know this before you depend on it: bytes that already
# left. A layer that was copied, archived, or shipped exists somewhere else, and
# a thaw of this file changes none of those copies. Thaw is for a layer with a
# mistake that you found before something was built on it. It is not a way to
# edit history.
#
# WHY IT REFUSES FOR A LAYER WITH CHILDREN. A write to the parent of a
# differencing child damages the child, silently, and nothing in the stack
# reports it. `new` refuses to create exactly that layout, from the other side,
# and it is the only purpose of the read-only attribute. -Force exists because
# it is your disk. Its warning is not decoration.
if ($Mode -eq 'thaw') {
    $disk = Get-FullPath (Resolve-LayerDiskWide $Name)
    # -Name can be a path. Then the VM name is the name of the layer DIRECTORY,
    # the name that `new` uses. A name from the file gives each VM the name
    # 'disk'.
    $vmName = if ($Name -match '\.vhdx$') { Split-Path (Split-Path $Name -Parent) -Leaf } else { $Name }
    Say "thaw '$vmName'"
    Show-Root

    $guard = Get-LayerGuard $disk
    Show-ChildGuard $guard ('A write to the parent of a differencing child damages the child, and' +
        ' nothing in the stack says so. Drop them first.')
    if ($guard.Blocks) {
        if (-not $Force) { exit 20 }
        Warn '-Force given: thaw anyway. Each layer in the list above is now suspect. The'
        Warn '  damage gives no message. It shows as a guest that boots wrong.'
    } else {
        Note "children none. Nothing differences from this disk ($($guard.Recorded) parent reference(s) recorded)"
    }
    # The records this guard PROVED stale: the child file is gone, or it belongs
    # to another chain and says so consistently. Only after the decision above,
    # and never under -WhatIfOnly, which writes nothing anywhere.
    if (@($guard.Prunable).Count -and -not $WhatIfOnly) {
        $pruned = Remove-ParentRecords -Children $guard.Prunable -Index $script:parentIndex
        if ($pruned) { Note "$pruned stale parent reference(s) removed from the index" }
    }

    $i = Get-Item $disk -Force
    if (-not $i.IsReadOnly) {
        Note 'read-only already clear (this layer was not frozen)'
    } elseif ($WhatIfOnly) {
        Note "would clear read-only on $disk"
    } else {
        Set-ItemProperty -Path $disk -Name IsReadOnly -Value $false
        Note "read-only cleared on $disk"
    }

    # WITHOUT THIS, APPSANDBOX OFFERS TO INSTALL WINDOWS on a disk that already
    # has it. On a layer with a provisioned guest and an engine, that is an
    # expensive error. `new` writes it (see the comment there). A layer that
    # somebody moved by hand can easily lose it, and now it matters again.
    $stateFile = Join-Path (Split-Path $disk -Parent) 'vm_state.json'
    if (Test-Path $stateFile) {
        Note 'vm_state.json present'
    } elseif ($WhatIfOnly) {
        Note "would write $stateFile"
    } else {
        [IO.File]::WriteAllText($stateFile, '{"installComplete":1}')
        Note 'vm_state.json written (without it, AppSandbox offers to install Windows again)'
    }

    if ($NoRegister) {
        Note 'no VM block added (-NoRegister). The disk is writable, but nothing can boot it'
        return
    }

    if ($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $vmName }) {
        Note "'$vmName' is already in vms.cfg. Not changed"
        return
    }
    $other = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -ieq $disk })
    if ($other) {
        Fail "'$(Get-Val $other[0] 'Name')' already points to this disk, with a different name."
        Fail '  With two VM blocks on one disk, two machines write a layer at the same time.'
        Fail '  Nothing was added. Use that VM, or remove its block first.'
        exit 20
    }

    # The values that freeze recorded at its end. That is the reason for
    # layer.json. When a layer becomes a base, the code deletes exactly the VM
    # block that knew its RAM, cores, GPU mode, and network mode.
    $info = Read-LayerInfo $disk
    if (-not $info) {
        Fail 'no layer.json next to the disk, so nothing can build a VM block again.'
        Fail '  The disk IS thawed. Only the registration is missing. Add the block by hand,'
        Fail '  or copy one from a sibling layer, and change Name, VhdxPath, and SshPort.'
        exit 20
    }
    $src = ConvertTo-CfgBlock $info "$vmName/layer.json"

    $SshPort = Resolve-SshPort $SshPort $vmBlocks
    if ($SshPort -lt 0) { Fail 'that ssh port is already in use. Give --ssh-port.'; exit 20 }
    # HddGB from the DISK, not from layer.json. The capacity is the real size of
    # this file. A layer that grew with -DiskGb no longer matches the record of
    # its parent.
    $gb = [math]::Round((Get-VHD -Path $disk).Size / 1GB)

    Note "values restored from layer.json (recorded $($info.when))"
    Note "ssh port $SshPort"
    if ($WhatIfOnly) { Note "would add the VM block '$vmName'"; return }

    $cfg += New-VmBlock $vmName $src $disk $gb $SshPort
    Write-Cfg $cfg
    Note "'$vmName' registered again. Start AppSandbox, and it is in the list"
    Write-Host ''
    Warn 'This layer is WRITABLE and REGISTERED again. Do not build something new on it until'
    Warn '  it is frozen again:'
    Warn "  dr-layer freeze $vmName$(if ($script:rootGiven) { " --root $Root" }) --unregister"
    return
}

# =========================================================================== drop
if ($Mode -eq 'drop') {
    # THIS VERB DELETES A DIRECTORY RECURSIVELY, so it asks three questions
    # that the rest of the script does not need. Each one is a different way
    # for $dir to be somewhere other than a layer of this store:
    #
    #   the name       one component, checked at the chokepoint above, so
    #                  `..\..\x` and `.` never get this far
    #   the place      canonical, strictly under -Root, no reparse point on
    #                  the way. A junction has an innocent name.
    #   the contents   a layer has a disk and the layer.json beside it. An
    #                  existing directory is not a layer, and the old code
    #                  removed one with neither.
    if (-not (Test-LayerName $Name)) { Fail "'$Name' is not a layer name."; exit 2 }
    $dir = Join-Path $Root $Name
    $disk = Join-Path $dir 'disk.vhdx'
    if (-not (Test-Path $dir)) {
        Fail "no layer directory at $dir"
        # `drop` does not resolve across stores, because it deletes. But it can
        # say where the layer is, so that the answer is one flag and not a
        # search. Before, this message named a path the user never typed.
        $elsewhere = @(Select-LayerDiskByName $Name (Get-LayerCandidates).Disks)
        if (@($elsewhere).Count) {
            Fail '  A layer of that name is here, and drop never resolves one for you:'
            foreach ($e in $elsewhere) { Fail "    $e" }
            Fail '  Name its store with --root, or give the full path. This verb deletes a'
            Fail '  directory, so it never guesses which one you mean.'
        }
        exit 21
    }
    if (-not (Test-UnderRoot $dir $Root)) {
        Fail "$dir is not inside the layer root $Root"
        Fail '  A link or a junction on the way does that, and a delete follows it.'
        Fail '  Nothing was removed.'
        exit 21
    }
    $marker = Join-Path $dir 'layer.json'
    if (-not (Test-Path $disk) -or -not (Test-Path $marker)) {
        Fail "$dir does not look like a layer: it needs disk.vhdx and layer.json."
        Fail '  dr-layer drop removes a whole directory, so it removes only the'
        Fail '  directories that this tool made. Remove anything else yourself.'
        exit 21
    }
    Say "drop '$Name'"

    # Refuse to remove a layer that another layer differences from. The test is
    # cheap, and it prevents a failure where no descendant can boot. See
    # Get-LayerCandidates for why this looks wider than -Root, and parents.ps1
    # for the children that no scan of any width can reach.
    $guard = Get-LayerGuard $disk
    Show-ChildGuard $guard 'After a drop of it, none of them can boot. Drop them first.'
    # NO -Force HERE, and that is deliberate: `drop` deletes a directory
    # recursively, so "I could not tell" has to cost the command rather than the
    # disk. The message that Show-ChildGuard printed names the index and says it
    # can be deleted, which is the way out that does not involve this verb.
    if ($guard.Blocks) { exit 20 }
    if (@($guard.Prunable).Count -and -not $WhatIfOnly) {
        $pruned = Remove-ParentRecords -Children $guard.Prunable -Index $script:parentIndex
        if ($pruned) { Note "$pruned stale parent reference(s) removed from the index" }
    }
    if ((Get-Item $disk -Force -ErrorAction SilentlyContinue).IsReadOnly) {
        Warn 'this layer is frozen. That usually means that something was built on it.'
        Warn '  Nothing under -Root claims it as a parent, but a disk in another place can.'
    }
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -eq $disk })
    if ($WhatIfOnly) {
        Note "would remove $dir"
        if ($owner) { Note "would remove the VM block '$(Get-Val $owner[0] 'Name')'" }
        return
    }
    if ($owner) {
        $cfg = @($cfg | Where-Object { $_ -notin $owner })
        Write-Cfg $cfg
        Note "VM block removed: $(($owner | ForEach-Object { Get-Val $_ 'Name' }) -join ', ')"
    }
    Set-ItemProperty -Path $disk -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
    Remove-Item $dir -Recurse -Force
    Note "removed $dir"
    # Its own record as a CHILD goes with it. A record of a disk that no longer
    # exists is reported as stale by every later guard, and a path that
    # something re-creates later is a different layer with the same name.
    $own = Remove-ParentRecords -Children @($disk) -Index $script:parentIndex
    if ($own) { Note 'its parent reference was removed from the index' }
    # ALWAYS, not only after the code found a VM block. A layer comes to `drop`
    # long after its VM block went (`adopt` removes that). With $owner as the
    # condition, the code misses the usual case, exactly the one in the test:
    # the adopt left draugr-forge-0, not a delete.
    $hk = Clear-ForgeHostKey $Name
    if ($hk) { Note $hk }
    return
}

# ============================================================================ set
# Change the RAM or the core count of a layer that already exists.
#
# WHY THE VERB EXISTS. Two routes existed before, and both were bad. An elevated
# hand edit of vms.cfg loses the backup that Write-Cfg makes and risks the byte
# format, which that function records as measured: UTF-8 WITH a BOM and CRLF,
# because "plain UTF-8 or LF endings can work for a time, and then fail". Or the
# `edit` call of the AppSandbox API on a stopped VM, which is a long way round
# for a number that lives in a file Draugr writes itself. The freeze, edit
# layer.json, thaw round trip works and is three steps, and it has an ordering
# trap: `freeze -Unregister` rewrites layer.json from the block BEFORE removing
# it, so an edit made first is overwritten.
#
# IT WRITES BOTH RECORDS, for the reason in `new` above: the VM block is what
# AppSandbox reads now, and layer.json is what `thaw` builds the next block
# from. One without the other is a value that an unrelated command reverts.
#
# A FROZEN, UNREGISTERED LAYER HAS ONLY layer.json, and that is a normal state,
# not an error: that is what a base IS. Then the one record is written, and the
# value arrives when something thaws or inherits from it.
#
# WHAT IT REFUSES. HddGB, for three reasons that are all still true on
# AppSandbox 0.1.14, where the API's `edit` did learn to accept hddGb:
#
#   - it can only ever GROW, so a wrong number cannot be taken back;
#   - `thaw` reads the capacity from the real disk and not from the record, so
#     the record is not where that number lives;
#   - a layer is a DIFFERENCING disk, and its size is bounded by its parent.
#     Growing one means growing every disk below it, and nothing here has
#     measured what the API does when asked to grow a differencing child. The
#     API grows vhdx_path in place and refuses a VM with snapshots or base
#     branches; a layer chain is neither of those to AppSandbox, so it would
#     probably try.
#
# Growing a layer is therefore a feature of its own, with a measurement in front
# of it. GpuMode, GpuName and NetworkMode are
# not here either, and the comment above Save-LayerInfo says why: a layer that
# differs from its parent in those behaves differently from its base, and that
# shows three steps away. If it is wanted, it carries its own confirmation
# rather than riding along with a sizing flag.
if ($Mode -eq 'set') {
    if (-not $Name) { Fail '-Name is required: the layer to change.'; exit 2 }
    if (-not $Ram -and -not $Cores) {
        Fail 'nothing to set. Give --ram, --cores, or both.'
        exit 2
    }
    $disk = Get-FullPath (Resolve-LayerDiskWide $Name)
    Say "set '$Name'"
    Show-Root

    $sz = Test-VmSizing -Ram $Ram -Cores $Cores -HostRamMb (Get-HostRamMb) -HostCores $env:NUMBER_OF_PROCESSORS
    foreach ($n in $sz.Notes) { Note $n }
    foreach ($w in $sz.Warn) { Warn $w }
    if ($sz.Refuse) { Fail $sz.Refuse; exit 2 }

    # The VM block for this disk, if one points at it. -ieq, as `thaw` compares
    # it: the two spellings of a path differ in case.
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -ieq $disk })
    $info = Read-LayerInfo $disk
    if (-not $owner -and -not $info) {
        Fail "nothing records the configuration of this layer: no VM block points at"
        Fail "  $disk"
        Fail '  and there is no layer.json beside it. Nothing was changed. A layer that'
        Fail '  `adopt` or `new` made has one; a disk that arrived another way does not.'
        exit 20
    }

    # WHAT IT IS NOW, printed before the change. A number you cannot see is a
    # number you cannot check afterwards.
    $was = @()
    foreach ($k in @('RamMB', 'CpuCores')) {
        $v = if ($owner) { Get-Val $owner[0] $k } elseif ($info) { $info.$k } else { $null }
        if ($v) { $was += "$k=$v" }
    }
    if ($was.Count) { Note "now: $($was -join '  ')" }

    if ($WhatIfOnly) {
        if ($sz.Ram) { Note "would set RamMB=$($sz.Ram)" }
        if ($sz.Cores) { Note "would set CpuCores=$($sz.Cores)" }
        if ($owner) { Note "in the VM block '$(Get-Val $owner[0] 'Name')' and in layer.json" }
        else { Note 'in layer.json. No VM block points at this disk' }
        return
    }

    # layer.json first. It is the record that survives a freeze, and a failure
    # here must not leave a VM block that no later thaw can reproduce.
    if ($info) {
        $src = ConvertTo-CfgBlock $info "$Name/layer.json"
        if ($sz.Ram)   { $src = Set-CfgVal $src 'RamMB' $sz.Ram }
        if ($sz.Cores) { $src = Set-CfgVal $src 'CpuCores' $sz.Cores }
        # Through the same writer that `new` and `freeze` use, so the file keeps
        # one shape. The `why` says which command wrote it, as the others do.
        Save-LayerInfo $disk $src "set by dr-layer set on '$Name'"
    } else {
        Warn 'no layer.json beside this disk, so only the VM block changed. A freeze'
        Warn '  -Unregister will record the new values from that block.'
    }

    if ($owner) {
        $new = $owner[0]
        if ($sz.Ram)   { $new = Set-CfgVal $new 'RamMB' $sz.Ram }
        if ($sz.Cores) { $new = Set-CfgVal $new 'CpuCores' $sz.Cores }
        # The block is REPLACED in place, so the order of vms.cfg does not
        # change. A rewrite that moves blocks around makes every later diff of
        # this file unreadable.
        $cfg = @($cfg | ForEach-Object { if ($_ -eq $owner[0]) { $new } else { $_ } })
        Write-Cfg $cfg
        Note "the VM block '$(Get-Val $owner[0] 'Name')' now has $(($(if ($sz.Ram) { "RamMB=$($sz.Ram)" }), $(if ($sz.Cores) { "CpuCores=$($sz.Cores)" }) | Where-Object { $_ }) -join '  ')"
    } else {
        Note 'no VM block points at this disk, so only layer.json changed. That is the'
        Note '  normal state of a frozen base: the value arrives when something thaws it'
        Note '  or inherits from it.'
    }
    Write-Host ''
    Note 'AppSandbox reads vms.cfg at startup. Start it again for this to take effect.'
    return
}
