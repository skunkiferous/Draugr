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
    #
    # THIS LINE IS THE ONE DEFINITION of the layer store default. lib/common.sh
    # leaves DRAUGR_FORGE_LAYERS empty rather than repeating the path, and
    # tests/forge.bats refuses the path anywhere under bin/ or in lib/common.sh.
    # Keeping two copies equal by a comment is a remembered rule; this is the
    # mechanism that replaced it.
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
# Check the daemon before asking for administrator permission.
# A dry run does not write vms.cfg, so it can run with the daemon open.
if ($Mode -ne 'list' -and -not $WhatIfOnly) { Assert-AppSandboxClosed }

# The VHD cmdlets can return "You do not have the required permission"
# from a shell without elevation. Ask for administrator permission first.
if ($Mode -ne 'list' -and -not (Test-Elevated) -and -not $NoElevate) {
    Note 'Windows needs administrator permission to manage VHD files. Approve the UAC prompt to continue.'
    # Pass -Root only if the caller supplied it. The child uses the same
    # default and needs to report whether the path came from that default.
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
    # Bring the child's output back through a transcript, including any
    # check that stopped the action.
    $log = Join-Path $env:TEMP "dr-layer-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').log"
    $a += @('-TranscriptTo', "`"$log`"")
    try {
        $proc = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList ($a -join ' ')
    } catch {
        # Start-Process throws if the user declines UAC. Return the code
        # that dr-layer uses for that refusal.
        Fail 'Windows did not grant administrator permission. The operation stopped.'
        exit 24
    }

    if (Test-Path $log) {
        # Filter transcript headings, footers, and command echoes by
        # content so a longer header cannot hide the first output line.
        # The host adds True or False after PS>$global:?. Skip that one
        # result. Keep any boolean the script prints as output.
        $skipNextBool = $false
        foreach ($line in (Get-Content $log)) {
            if ($line -match '^\*{5,}$' -or
                $line -match '^(Windows PowerShell transcript|Start time:|End time:|Username:|RunAs User:|Configuration Name:|Machine:|Host Application:|Process ID:|PSVersion:|PSEdition:|PSCompatibleVersions:|BuildVersion:|CLRVersion:|WSManStackVersion:|PSRemotingProtocolVersion:|SerializationVersion:|Transcript started)') {
                continue
            }
            if ($line -match '^PS>') {
                # Only this prompt echo has a boolean result to skip.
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
        Warn "The administrator process left no transcript at $log. Draugr cannot show its output."
    }

    # Return the child's status so the caller can see a failed action.
    if ($proc.ExitCode -ne 0) { Fail "The administrator process exited with status $($proc.ExitCode)." }
    exit $proc.ExitCode
}

function Resolve-LayerDisk([string]$nameOrPath) {
    if ($nameOrPath -match '\.vhdx$') { return $nameOrPath }
    Join-Path (Join-Path $Root $nameOrPath) 'disk.vhdx'
}

# If a named layer is absent under -Root, search the other layer
# stores and registered disk paths. For example, a layer created
# under D:\ForgeLayers can be outside the default C:\ForgeLayers.
# If the search finds multiple matches, ask the user to select one.
#
# drop selects its deletion target under -Root. It uses the wider
# scan only to report other locations and check for child disks.
# Both scans need the VM blocks from vms.cfg.
function Resolve-LayerDiskWide([string]$nameOrPath) {
    $joined = Resolve-LayerDisk $nameOrPath
    if ($nameOrPath -match '\.vhdx$') { return $joined }
    if (Test-Path $joined) { return $joined }

    $cand = Get-LayerCandidates
    $hits = @(Select-LayerDiskByName $nameOrPath $cand.Disks)
    if (@($hits).Count -eq 1) {
        Note "Using $($hits[0]) for '$nameOrPath'. The layer is outside $Root."
        Note '  Use --root to select a store directly.'
        return $hits[0]
    }
    if (@($hits).Count -gt 1) {
        Fail "'$nameOrPath' names a layer in more than one store:"
        foreach ($h in $hits) { Fail "    $h" }
        Fail '  Select the disk with --root <store> or give the full disk path.'
        exit 20
    }
    # If a store listing failed, report the search as incomplete.
    Fail "no disk at $joined"
    if (@($cand.Errors).Count) {
        Fail '  The search could not check all layer stores.'
        foreach ($e in $cand.Errors) { Fail "    $e" }
    } else {
        Fail "  The search found no layer called '$nameOrPath' in the available stores."
    }
    exit 21
}

# tests/forge-ps.bats loads layerpath.ps1 to run the path checks
# without running an action from this script.

# ------------------------------------------------------------------ what a layer remembers
# Save RamMB, CpuCores, GpuMode, GpuName, and NetworkMode beside the
# disk. A frozen layer can have no registered VM block to read.
# Without its saved values, new may copy an unrelated VM block.
# -From explicitly selects a different source. GPU and network
# choices affect how the guest runs.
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
    # Check the path before WriteAllText follows a link with
    # administrator permissions. See Get-MetadataFileProblem.
    $bad = Get-MetadataFileProblem $f
    if ($bad) {
        Fail "Draugr stopped before writing $f because it is a $bad."
        Fail '  A link could send an administrator write to another location.'
        Fail '  Move the item if you need to keep it. Use --root <store> to select a store you control.'
        exit 22
    }
    [IO.File]::WriteAllText($f, ($o | ConvertTo-Json))
    Note "configuration recorded in $(Split-Path $f -Leaf)"
}
function Read-LayerInfo([string]$diskPath) {
    $f = Get-LayerInfoPath $diskPath
    if (-not (Test-Path $f)) { return $null }
    # Apply the same path check when reading a layer's GPU and network
    # settings. Callers handle an unsafe path as an absent record.
    $bad = Get-MetadataFileProblem $f
    if ($bad) {
        Note "Draugr skipped $f because it is a $bad."
        return $null
    }
    try { return (Get-Content $f -Raw | ConvertFrom-Json) } catch { return $null }
}
# ------------------------------------------------------ is -Root the place you meant?
# The default -Root is C:\ForgeLayers. New-Item -Force can create
# a whole chain of missing directories. Warn when the parent of the
# store is also missing so the user can catch a typo before adopt
# moves the disk.
function Show-Root([switch]$Creating) {
    if ($script:rootGiven) {
        Note "root    $Root  (as given)"
    } else {
        Note "root    $Root  (default)"
        Note '        Use --root <path> to select a store for this run.'
        Note '        Set DRAUGR_FORGE_LAYERS to use a store by default.'
        Note '        Keep layers outside the AppSandbox directory. Use fast storage for the parent disks.'
    }
    if (Test-Path $Root) { return }
    Note ("        The store does not exist yet{0}" -f $(if ($Creating) { '. This action creates it.' } else { '' }))
    $up = Split-Path $Root -Parent
    if ($up -and -not (Test-Path $up)) {
        Warn "        The parent directory $up is also missing. Check the store path for a typo."
    }
}

# ----------------------------------------------------------------- who differences from this
# Find disks that can depend on the target. A child can be on a
# separate drive. A scan of C:\ForgeLayers once missed engine
# layers under D:\ForgeLayers and allowed removal of their parent.
#
# Check -Root, ForgeLayers on each fixed drive, and each VhdxPath
# in vms.cfg. Skip removable drives. A registered disk can live
# outside a store, such as a new base in the AppSandbox directory.
#
# A child can also exist outside the entire scan. parents.ps1
# combines the scan and the parent index to cover those disks.
# Keep listing errors in the result. If a store is unreadable,
# the guard must stop rather than assume it contains no children.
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
    # Registered disks may live outside a store.
    foreach ($b in $vmBlocks) { $v = Get-Val $b 'VhdxPath'; if ($v) { $disks += $v } }
    [pscustomobject]@{ Disks = $disks; Errors = $errs }
}

# Combine the scanned paths and recorded parent references so
# thaw and drop also check disks outside the scanned stores.
function Get-LayerGuard([string]$disk) {
    $cand = Get-LayerCandidates
    Get-ChildGuard -Disk $disk -Candidates $cand.Disks -ScanErrors $cand.Errors -Index $script:parentIndex
}

# Use the same child report for thaw and drop. The caller decides
# whether to continue.
function Show-ChildGuard($g, [string]$consequence) {
    if (@($g.Children).Count) {
        Fail "$(@($g.Children).Count) child disk(s) depend on this layer."
        foreach ($c in $g.Children) { Fail "    $($c.Path)" }
        foreach ($c in $g.Children) { Note "      $($c.Verdict) [$($c.Source)]: $($c.Why)" }
        Fail "  $consequence"
    }
    # Explain why the check could not establish that the disk is safe.
    if ($g.CannotTell) {
        Fail 'Draugr could not tell whether this disk has children.'
        foreach ($w in $g.Why) { Fail "    $w" }
        Fail "  Parent index: $($g.IndexPath)"
        Fail '  If you delete the index, the scan still runs. It can miss children outside its search paths.'
    }
    # Report problems with other chains without blocking this disk.
    foreach ($a in $g.Alarms) {
        Warn "$($a.Path)"
        Warn "  $($a.Verdict): $($a.Why)"
    }
    # Name children that the scan found outside the index.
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
    # The machine-wide index can stop thaw and drop. List it here
    # without reading VHD metadata, which requires elevation.
    Say 'recorded parent references'
    $idx = Read-ParentIndex -Index $script:parentIndex
    Note "index   $($script:parentIndex)"
    if ($idx.State -eq 'unreadable') {
        Fail 'Draugr could not read the parent index. thaw and drop stop when the index is unreadable.'
        foreach ($b in $idx.Bad) { Fail "    $b" }
        Fail '  If you delete the index, the scan still runs. It can miss children outside its search paths.'
    } elseif ($idx.State -eq 'absent') {
        Note 'No index yet. The new action records each child it creates.'
    } else {
        Note "$(@($idx.Entries).Count) recorded"
        foreach ($e in $idx.Entries) {
            # Report missing disk paths. The guard checks whether a record
            # can be removed when it handles an operation.
            $gone = @()
            if (-not (Test-Path -LiteralPath $e.child)) { $gone += 'the child is gone' }
            if (-not (Test-Path -LiteralPath $e.parent)) { $gone += 'the parent is gone' }
            Note ("  {0}`n      parent {1}{2}" -f $e.child, $e.parent,
                  $(if (@($gone).Count) { "   [$($gone -join ', ')]" } else { '' }))
        }
        foreach ($b in $idx.Bad) { Warn "unusable $b" }
    }

    # List covers this layer store. Give the option for another store.
    Note 'The list covers the selected layer store. To list another store, run the command below.'
    Note '        dr-layer list --root <path>'
    if (-not (Test-Elevated)) { Warn 'Run as administrator to see the full chain for each disk.' }
    return
}

if (-not $Name) { Fail "-Name is required for '$Mode'."; exit 2 }
# A layer name identifies one directory. The disk resolver also
# accepts a VHDX path. drop separately requires a simple layer name.
if ($Name -notmatch '\.vhdx$' -and -not (Test-LayerName $Name)) {
    Fail "'$Name' is not a layer name."
    Fail '  Start the layer name with a letter or digit. Use only letters, digits, dots, underscores, and hyphens.'
    Fail '  Leave off a trailing dot. Supply the layer name without its directory path.'
    exit 2
}
# The daemon could start while the user responds to the UAC prompt.
# Check again before editing the configuration.
if (-not $WhatIfOnly) { Assert-AppSandboxClosed }
# Wrap the result in @(). PowerShell unwraps a single block, so
# without the array, new can fail with "does not contain a method
# named 'op_Addition'" after it creates the child disk.
$cfg = @(Read-Cfg)
$vmBlocks = @($cfg | Where-Object { $_.Header -eq 'VM' })

# ========================================================================= adopt
# Save the VM block before rewriting vms.cfg. Move and check the
# disk before setting it read-only and removing the registration.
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
        # An older setup can already have its disk in the layer store.
        # Freeze the disk and remove the VM registration in place.
        Note 'The disk is already under -Root.'
    } else {
        $sameVol = (Split-Path $from -Qualifier) -eq (Split-Path $disk -Qualifier)
        Note "move to $disk"
        if ($sameVol) {
            Note '        Both paths are on one volume. The move renames the disk file.'
        } else {
            Warn '        The move copies the entire disk because the paths are on different volumes.'
        }
    }

    if (-not $inPlace -and -not $WhatIfOnly) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    # Save the configuration while the VM block still exists.
    Save-LayerInfo $disk $src "adopted from VM '$Name'"

    if ($inPlace) {
        Note 'disk stays where it is'
    } elseif ($WhatIfOnly) {
        Note "would move the disk to $disk"
    } else {
        Move-Item -LiteralPath $from -Destination $disk
        Note 'disk moved'
        # Confirm that the moved disk is readable before changing vms.cfg.
        try { [void](Get-VHD -Path $disk -ErrorAction Stop); Note 'Get-VHD reads it. The move is good' }
        catch {
            Fail "Draugr could not read the disk at $disk. $($_.Exception.Message)"
            Fail "  vms.cfg still points '$Name' to $from. Move the disk back before you continue."
            exit 20
        }
    }

    # Set read-only before removing the VM block. Until that block
    # is gone, it can still tell AppSandbox to start the disk.
    if ($WhatIfOnly) {
        Note "would set read-only on $disk"
    } else {
        $i = Get-Item $disk -Force
        if ($i.IsReadOnly) { Note 'already frozen' }
        else { Set-ItemProperty -Path $disk -Name IsReadOnly -Value $true; Note 'read-only set' }
    }

    # Remove the VM block without deleting the VM folder or disk.
    $cfg = @($cfg | Where-Object { $_ -notin $owner })
    Write-Cfg $cfg
    # Use future wording in a dry run, as Write-Cfg does.
    if ($WhatIfOnly) {
        Note "Would remove the registration of '$Name' from vms.cfg."
    } else {
        Note "Removed the registration of '$Name' from vms.cfg."
        # A child VM will use its own host key alias. Forget the old one.
        $hk = Clear-ForgeHostKey $Name
        if ($hk) { Note $hk }
    }

    # Before cleaning up the old VM folder, check for disks and
    # other files the user might still need.
    if (-not $inPlace) {
        $old = Split-Path $from -Parent
        # In a dry run, ignore the one disk that adopt would move.
        # List hidden files and keep errors so an unreadable folder
        # cannot look empty. Check both .vhdx and .avhdx. A Win32
        # -Filter can also match short aliases.
        $strayErr = @()
        $stray = @(Get-ChildItem $old -Recurse -Force `
                       -ErrorAction SilentlyContinue -ErrorVariable strayErr |
                   Where-Object { $_.Extension -in '.vhdx', '.avhdx' } |
                   Where-Object { -not ($WhatIfOnly -and $_.FullName -eq $from) })

        # In tests, AppSandbox left snapshots\, vm.vmgs, vm.vmrs,
        # and vm_state.json beside the disk. If the folder holds
        # any other item, keep the folder and report the item.
        $ownArtifacts = @('vm.vmgs', 'vm.vmrs', 'vm_state.json', 'snapshots')
        $foreignErr = @()
        $foreign = @(Get-ChildItem $old -Force `
                         -ErrorAction SilentlyContinue -ErrorVariable foreignErr |
                     Where-Object { $_.Name -notin $ownArtifacts } |
                     Where-Object { -not ($WhatIfOnly -and $_.FullName -eq $from) })

        # Keep the layer store, its ancestors, and every drive root.
        $oldFull  = (Get-FullPath $old).TrimEnd('\')
        $rootFull = (Get-FullPath $Root).TrimEnd('\')
        $isRootish = ($oldFull -ieq $rootFull) -or
                     $rootFull.StartsWith($oldFull + '\', [StringComparison]::OrdinalIgnoreCase) -or
                     ([IO.Path]::GetPathRoot($oldFull).TrimEnd('\') -ieq $oldFull)

        if ($KeepVmFolder) {
            Note "kept     $old (-KeepVmFolder). It holds no disk now"
        } elseif ($isRootish) {
            Warn "Keeping $old because it is a drive root, the layer store, or a parent of the layer store."
            Warn '  Review this directory before you move or remove any files in it.'
        } elseif ($strayErr.Count -or $foreignErr.Count) {
            Warn "Keeping $old because Draugr could not list its contents."
            foreach ($e in @($strayErr) + @($foreignErr)) { Warn "  $($e.Exception.Message)" }
            Warn '  Review the folder before removing it yourself.'
        } elseif ($stray.Count) {
            # Print full disk paths, including disks nested under snapshots\.
            Warn "Keeping $old because it still holds $($stray.Count) disk file(s)."
            foreach ($f in $stray) { Warn "  $($f.FullName)" }
            Warn '  Review the listed disk files before removing the folder yourself.'
        } elseif ($foreign.Count) {
            Warn "Keeping $old because it contains $($foreign.Count) item(s) outside the AppSandbox file list."
            foreach ($f in $foreign) { Warn "  $($f.Name)" }
            Warn '  Draugr only removes snapshots, vm.vmgs, vm.vmrs, and vm_state.json during this cleanup.'
            Warn '  Move any files you need before removing the folder yourself.'
        } elseif ($WhatIfOnly) {
            Note "would remove $old (now with no disk)"
        } else {
            Remove-Item $old -Recurse -Force
            Note "Removed the old VM folder $old. The disk is at $disk."
        }
    }

    Write-Host ''
    Note "Layer disk: $disk"
    Note "next:  dr-layer new layer-1 --parent $Name"
    Note '       The new action can read the settings from layer.json beside the disk.'
    return
}

# =========================================================================== new
if ($Mode -eq 'new') {
    if (-not $Parent) { Fail '-Parent is required: a layer name, or a path to a .vhdx.'; exit 2 }
    # Apply the Windows guest naming rules to the new VM name.
    # The 15-character limit does not apply to the disk path.
    if ($Name.Length -gt 15 -or $Name -notmatch '^[A-Za-z0-9-]+$' -or
        $Name -match '^-' -or $Name -match '-$' -or $Name -match '^[0-9]+$') {
        Fail "'$Name' is not a valid Windows guest name."
        Fail '  Use up to 15 letters, digits, or hyphens. Include a letter or hyphen.'
        Fail '  Start and end the name with a letter or digit.'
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
        Fail '  Choose a capacity at least as large as the parent''s capacity.'
        exit 20
    }

    Say "new layer '$Name' on $Parent"
    Show-Root -Creating
    Note "parent  $parentDisk ($parentGb GB)"
    Note "child   $disk"
    Note "size    $(if ($DiskGb -and $DiskGb -gt $parentGb) { "$DiskGb GB (grown)" } else { "$parentGb GB (inherited)" })"

    # Freeze the parent before creating a child. Writes to its disk
    # can damage the child without an error message.
    if (-not (Get-Item $parentDisk -Force).IsReadOnly) {
        Warn "The parent is writable. Freeze it with dr-layer freeze $Parent"
        Warn '  Writing to the parent after creating a child can damage the child without an error message.'
        if (-not $WhatIfOnly) { Fail 'refusing to build on a writable parent.'; exit 20 }
    }

    if ($WhatIfOnly) { Note 'nothing was created (-WhatIfOnly)'; return }

    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    New-VHD -Path $disk -ParentPath $parentDisk -Differencing | Out-Null
    Note 'differencing disk created'
    if ($DiskGb -and $DiskGb -gt $parentGb) {
        Resize-VHD -Path $disk -SizeBytes ([int64]$DiskGb * 1GB)
        Note "Child capacity is now $DiskGb GB. The parent still has a capacity of $parentGb GB."
    }
    # Mark Windows as installed so AppSandbox does not offer setup.
    [IO.File]::WriteAllText((Join-Path $dir 'vm_state.json'), '{"installComplete":1}')

    # Record the child's parent after resizing the disk. If the
    # index write fails, warn that the child already exists and
    # only a scan of its location can still find it.
    $kid = Get-VhdFacts -Path $disk
    $recFailed = ''
    if (-not $kid.Ok) {
        $recFailed = "the new disk could not be read back: $($kid.Why)"
    } else {
        $rec = Add-ParentRecord -Child $disk -Parent $parentDisk -Id $kid.Id -Index $script:parentIndex
        if ($rec.Ok) { Note "parent reference recorded ($($kid.Id))" } else { $recFailed = $rec.Why }
    }
    # Report both metadata-read and index-write failures here.
    if ($recFailed) {
        Warn "Draugr could not record the parent reference. $recFailed"
        Warn '  thaw and drop must rely on the scan to find this child.'
        Warn "  The scan checks $Root, each <drive>\ForgeLayers, and the disks in vms.cfg."
    }

    if ($KeepRegistered) { Note 'no VM block added (-KeepRegistered)'; return }

    # Use -From if given. Otherwise find the parent's VM block
    # or layer.json before falling back to an existing VM block.
    # The source supplies settings such as GPU and network mode.
    if ($From) {
        # A missing explicit source is an error. Another VM can
        # use different GPU or network settings.
        $src = @($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $From })
        if (-not $src) { Fail "no VM called '$From' in vms.cfg."; exit 21 }
        $src = $src[0]
    } else {
        $src = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -eq $parentDisk }) |
               Select-Object -First 1
        if (-not $src) {
            # The parent's own record describes this chain.
            $info = Read-LayerInfo $parentDisk
            if ($info) { $src = ConvertTo-CfgBlock $info "$Parent/layer.json" }
        }
        if (-not $src) {
            # Report any fallback to a VM that is unrelated to the parent.
            $src = $vmBlocks | Select-Object -First 1
            if ($src) {
                Warn 'The parent has no VM block or layer.json to supply settings.'
                Warn "  Draugr is using the settings of '$(Get-Val $src 'Name')'."
                Warn '  Use -From to select a source explicitly.'
            }
        }
        if (-not $src) { Fail 'no existing VM block to copy values from. Give -From.'; exit 20 }
    }
    Note "values copied from '$(Get-Val $src 'Name')'"

    # Apply sizing changes before saving either copy. Otherwise a
    # later thaw could restore the old settings from layer.json.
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
    # Save the child's settings so a later freeze can remove its VM block.
    Save-LayerInfo $disk $src "inherited from '$Parent' when '$Name' was created"

    $cfg += New-VmBlock $Name $src $disk $hdd $SshPort
    Write-Cfg $cfg
    Note "start AppSandbox, and '$Name' is in the list."
    return
}

# =========================================================================== freeze
if ($Mode -eq 'freeze') {
    # The resolver reports an unavailable disk and stops the operation.
    $disk = Resolve-LayerDiskWide $Name
    Say "freeze '$Name'"
    $i = Get-Item $disk -Force
    if ($i.IsReadOnly) {
        Note 'already frozen'
    } elseif ($WhatIfOnly) {
        Note "would set read-only on $disk"
    } else {
        # Read-only prevents an accidental VM start from writing to the
        # parent and damaging a child.
        Set-ItemProperty -Path $disk -Name IsReadOnly -Value $true
        Note "read-only set on $disk"
    }
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -eq $disk })
    if ($owner -and $Unregister) {
        # Save the settings before removing the VM block.
        Save-LayerInfo $disk $owner[0] "recorded when '$(Get-Val $owner[0] 'Name')' lost its registration"
        $cfg = @($cfg | Where-Object { $_ -notin $owner })
        Write-Cfg $cfg
        Note "removed the VM block(s): $(($owner | ForEach-Object { Get-Val $_ 'Name' }) -join ', ')"
    } elseif ($owner) {
        Warn "'$(Get-Val $owner[0] 'Name')' still points to this disk."
        Warn '  Use -Unregister to remove the VM block for this disk.'
    }
    return
}

# =========================================================================== thaw
# thaw clears read-only and restores the VM block from layer.json.
# -NoRegister clears read-only without rebuilding the block.
#
# This changes the local disk. Copies already archived or shared
# keep their own state.
#
# If a layer has children, thaw stops by default. A write to a parent
# can damage its children without an error message. -Force overrides
# that check, so the warning states the risk.
if ($Mode -eq 'thaw') {
    $disk = Get-FullPath (Resolve-LayerDiskWide $Name)
    # If -Name is a path, use the layer directory as the VM name.
    $vmName = if ($Name -match '\.vhdx$') { Split-Path (Split-Path $Name -Parent) -Leaf } else { $Name }
    Say "thaw '$vmName'"
    Show-Root

    $guard = Get-LayerGuard $disk
    Show-ChildGuard $guard ('Writing to this parent can damage its children without an error message. ' +
        'Thaw a layer only after its children no longer depend on it.')
    if ($guard.Blocks) {
        if (-not $Force) { exit 20 }
        Warn '-Force overrides the child check. Writing to this parent can damage the listed children.'
        Warn '  A later boot can fail even if the write reports success.'
    } else {
        Note "Draugr found no dependent disks ($($guard.Recorded) recorded parent reference(s))."
    }
    # Prune only records the guard established were stale. A dry
    # run leaves the index alone.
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

    # Restore the installed marker if a move left it behind.
    # AppSandbox can otherwise offer to install Windows again.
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
        Note '-NoRegister skips adding a VM block.'
        return
    }

    if ($vmBlocks | Where-Object { (Get-Val $_ 'Name') -eq $vmName }) {
        Note "'$vmName' is already in vms.cfg. Not changed"
        return
    }
    $other = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -ieq $disk })
    if ($other) {
        Fail "'$(Get-Val $other[0] 'Name')' already points to this disk, with a different name."
        Fail '  Two VMs can write to the same disk if both are registered.'
        Fail '  Nothing was added. Use that VM, or remove its block first.'
        exit 20
    }

    # Read the settings saved before the layer lost its VM block.
    $info = Read-LayerInfo $disk
    if (-not $info) {
        Fail 'Draugr could not rebuild the VM block without layer.json.'
        Fail '  Add a VM block by hand or copy one from a sibling layer.'
        Fail '  Set Name, VhdxPath, and SshPort for this VM.'
        exit 20
    }
    $src = ConvertTo-CfgBlock $info "$vmName/layer.json"

    $SshPort = Resolve-SshPort $SshPort $vmBlocks
    if ($SshPort -lt 0) { Fail 'that ssh port is already in use. Give --ssh-port.'; exit 20 }
    # Use the capacity of this disk. -DiskGb may have grown it.
    $gb = [math]::Round((Get-VHD -Path $disk).Size / 1GB)

    Note "values restored from layer.json (recorded $($info.when))"
    Note "ssh port $SshPort"
    if ($WhatIfOnly) { Note "would add the VM block '$vmName'"; return }

    $cfg += New-VmBlock $vmName $src $disk $gb $SshPort
    Write-Cfg $cfg
    Note "'$vmName' registered again. Start AppSandbox, and it is in the list"
    Write-Host ''
    Warn 'This layer is writable and registered. Freeze it before creating another child.'
    Warn "  dr-layer freeze $vmName$(if ($script:rootGiven) { " --root $Root" }) --unregister"
    return
}

# =========================================================================== drop
if ($Mode -eq 'drop') {
    # drop removes a directory and its contents. Require a layer
    # name, a path below -Root with no reparse point, and the layer
    # files that identify a directory that Draugr can remove.
    if (-not (Test-LayerName $Name)) { Fail "'$Name' is not a layer name."; exit 2 }
    $dir = Join-Path $Root $Name
    $disk = Join-Path $dir 'disk.vhdx'
    if (-not (Test-Path $dir)) {
        Fail "no layer directory at $dir"
        # Report other matches without selecting a deletion target there.
        $elsewhere = @(Select-LayerDiskByName $Name (Get-LayerCandidates).Disks)
        if (@($elsewhere).Count) {
            Fail '  Draugr found a layer with that name in another store.'
            foreach ($e in $elsewhere) { Fail "    $e" }
            Fail '  Review the path. Use --root <store> to select its store before trying the removal again.'
        }
        exit 21
    }
    if (-not (Test-UnderRoot $dir $Root)) {
        Fail "$dir is not inside the layer root $Root"
        Fail '  Select a layer directory below the store without a link or junction in the path.'
        Fail '  Nothing was removed.'
        exit 21
    }
    $marker = Join-Path $dir 'layer.json'
    if (-not (Test-Path $disk) -or -not (Test-Path $marker)) {
        Fail "$dir does not look like a layer: it needs disk.vhdx and layer.json."
        Fail '  dr-layer drop removes the whole directory and checks for both files first.'
        exit 21
    }
    Say "drop '$Name'"

    # Stop if another disk needs this one as a parent. The scan
    # and index check include children outside -Root.
    $guard = Get-LayerGuard $disk
    Show-ChildGuard $guard 'If you remove this parent, its children cannot boot. Keep the parent while they depend on it.'
    # If the guard cannot establish that removal is safe, stop.
    # drop has no override for an uncertain or confirmed child.
    if ($guard.Blocks) { exit 20 }
    if (@($guard.Prunable).Count -and -not $WhatIfOnly) {
        $pruned = Remove-ParentRecords -Children $guard.Prunable -Index $script:parentIndex
        if ($pruned) { Note "$pruned stale parent reference(s) removed from the index" }
    }
    if ((Get-Item $disk -Force -ErrorAction SilentlyContinue).IsReadOnly) {
        Warn 'This layer is frozen. A disk outside the search paths can still depend on it.'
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
    # Remove this disk's index record so a later disk at the same
    # path cannot inherit the old relationship.
    $own = Remove-ParentRecords -Children @($disk) -Index $script:parentIndex
    if ($own) { Note 'its parent reference was removed from the index' }
    # Forget the host key even if adopt already removed the VM block.
    $hk = Clear-ForgeHostKey $Name
    if ($hk) { Note $hk }
    return
}

# ============================================================================ set
# Change an existing layer's RAM or core count. Use Write-Cfg
# to keep a backup and write a UTF-8 BOM and CRLF line endings.
#
# Update layer.json and the VM block when both exist. AppSandbox
# reads the block at startup. thaw restores settings from
# layer.json. A frozen, unregistered layer has only layer.json.
#
# set leaves disk capacity alone. A disk cannot shrink. thaw
# reads the current capacity from the disk. The AppSandbox
# 0.1.14 API can grow vhdx_path in place but rejects snapshots
# and base branches. Its behavior on a differencing chain still
# needs testing.
#
# GPU and network changes also fall outside this command.
# Those changes affect how a child behaves relative to its parent.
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

    # Find the VM block by disk path without requiring the same case.
    $owner = @($vmBlocks | Where-Object { (Get-Val $_ 'VhdxPath') -ieq $disk })
    $info = Read-LayerInfo $disk
    if (-not $owner -and -not $info) {
        Fail "Draugr found no VM block or layer.json for $disk."
        Fail '  Use a layer that has saved settings. The adopt and new actions write layer.json.'
        exit 20
    }

    # Report the old values before applying the new ones.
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

    # Save layer.json first so a failure cannot leave a VM block
    # whose settings a later thaw cannot reproduce.
    if ($info) {
        $src = ConvertTo-CfgBlock $info "$Name/layer.json"
        if ($sz.Ram)   { $src = Set-CfgVal $src 'RamMB' $sz.Ram }
        if ($sz.Cores) { $src = Set-CfgVal $src 'CpuCores' $sz.Cores }
        # Use the shared writer and record which command set the values.
        Save-LayerInfo $disk $src "set by dr-layer set on '$Name'"
    } else {
        Warn 'Only the VM block has settings for this disk. Use freeze -Unregister to save them in layer.json.'
    }

    if ($owner) {
        $new = $owner[0]
        if ($sz.Ram)   { $new = Set-CfgVal $new 'RamMB' $sz.Ram }
        if ($sz.Cores) { $new = Set-CfgVal $new 'CpuCores' $sz.Cores }
        # Replace the block in place so the rest of the file stays in order.
        $cfg = @($cfg | ForEach-Object { if ($_ -eq $owner[0]) { $new } else { $_ } })
        Write-Cfg $cfg
        Note "the VM block '$(Get-Val $owner[0] 'Name')' now has $(($(if ($sz.Ram) { "RamMB=$($sz.Ram)" }), $(if ($sz.Cores) { "CpuCores=$($sz.Cores)" }) | Where-Object { $_ }) -join '  ')"
    } else {
        Note 'The layer is unregistered. A thaw or a new child can read the updated layer.json.'
    }
    Write-Host ''
    Note 'AppSandbox reads vms.cfg at startup. Start it again for this to take effect.'
    return
}
