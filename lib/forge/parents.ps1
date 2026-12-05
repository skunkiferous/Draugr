# Record which Forge disks depend on other disks. layer.ps1 loads this file.
#
# thaw and drop must stop if a disk still has a child. The scan covers
# -Root, ForgeLayers on each fixed drive, and each VhdxPath in vms.cfg.
# The index records children that can sit outside those locations.
# This addresses finding U05 from the security review.
#
# Tests used temporary 64 MB disks. Get-VHD reports the parent of a child
# but has no list of children. A child remains readable and reports its
# old ParentPath if its parent moves or disappears.
# Hyper-V stores the target when -ParentPath contains a junction.
#
# DiskIdentifier identifies a chain. A parent, child, and grandchild can
# share it. Set-VHD -ParentPath -IgnoreIdMismatch can change the parent
# without changing that identifier.
#
# Record the child path, parent path, and identifier. Check whether the
# child still points to this parent. Compare its identifier with both the
# recorded value and the disk at ParentPath.
#
# The index can block a layer operation. drop still chooses its target
# from -Name and -Root through Test-LayerName and Test-UnderRoot.
# A missing entry leaves the scan as the remaining check.
#
# Keep the index in %ProgramData%. With elevation under another account,
# %LOCALAPPDATA% points to that account's profile. %ProgramData% gives
# both accounts the same index. Tests found that all local users could
# read the file. See docs/SECURITY.md for the host protection model.

# Load the shared path helpers. layer.ps1 also loads the same definitions.
. (Join-Path $PSScriptRoot 'layerpath.ps1')

# If the index uses an unknown version, report it as unreadable and
# stop the layer operation. Keep it separate from an index with no entries.
$script:ParentIndexVersion = 1

# Record only the fields used for the disk checks. The index writer
# can discard fields that this version does not read.
function Get-ParentIndexPath {
    $base = $env:ProgramData
    # Require %ProgramData% so the index path stays independent
    # of the current directory.
    if (-not $base) { return '' }
    Join-Path $base 'Draugr\forge-parents.json'
}

# ------------------------------------------------------------------ reading a disk
# Use the same reader for each disk. Get-VHD can fail for a locked
# disk, a file in a different format, or a call without elevation.
# In each case Draugr cannot determine the disk's parent.
function Get-VhdFacts {
    param([string]$Path)
    $full = Get-FullPath $Path
    # A missing child makes the record stale. An existing child that
    # Draugr cannot read needs a separate result.
    if (-not $full -or -not (Test-Path -LiteralPath $full)) {
        return [pscustomobject]@{
            Ok = $false; Absent = $true; Path = $full
            ParentPath = ''; Id = ''; Why = 'the disk file is missing'
        }
    }
    try { $v = Get-VHD -Path $full -ErrorAction Stop }
    catch {
        # Keep the first line of the Hyper-V error, before the general advice.
        return [pscustomobject]@{
            Ok = $false; Absent = $false; Path = $full
            ParentPath = ''; Id = ''; Why = $_.Exception.Message.Split([char]10)[0]
        }
    }
    # An empty ParentPath identifies a disk with no parent.
    $pp = if ($v.ParentPath) { Get-FullPath $v.ParentPath } else { '' }
    [pscustomobject]@{
        Ok = $true; Absent = $false; Path = $full
        ParentPath = $pp; Id = [string]$v.DiskIdentifier; Why = ''
    }
}

# ------------------------------------------------------------------ the index file
# Report an absent, unreadable, or readable index. The index is
# normally absent before the first new. If an existing index is
# unreadable, it can hide a child and must block the operation.
function Read-ParentIndex {
    param([string]$Index)
    $out = [pscustomobject]@{ Path = $Index; State = 'absent'; Entries = @(); Bad = @() }
    # Report the failure to locate the index.
    if (-not $Index) {
        $out.State = 'unreadable'
        $out.Bad = @('Draugr cannot locate the index because %ProgramData% is not set')
        return $out
    }
    if (-not (Test-Path -LiteralPath $Index)) { return $out }

    # Read the file as one JSON document.
    $raw = ''
    try { $raw = [IO.File]::ReadAllText($Index) }
    catch {
        $out.State = 'unreadable'
        $out.Bad = @("cannot read ${Index}: $($_.Exception.Message.Split([char]10)[0])")
        return $out
    }
    # An empty file can come from an interrupted write.
    # It cannot establish that the index has no entries.
    if (-not $raw.Trim()) {
        $out.State = 'unreadable'
        $out.Bad = @("$Index is empty")
        return $out
    }
    # Catch JSON errors even if the caller uses a different error
    # preference. A nonterminating error can leave the document empty.
    $doc = $null
    try { $doc = ConvertFrom-Json $raw -ErrorAction Stop }
    catch {
        $out.State = 'unreadable'
        $out.Bad = @("could not read JSON from ${Index}: $($_.Exception.Message.Split([char]10)[0])")
        return $out
    }

    # Compare versions as strings so invalid values do not throw.
    $ver = "$($doc.version)"
    if ($ver -ne "$script:ParentIndexVersion") {
        $out.State = 'unreadable'
        $out.Bad = @("$Index uses format version '$ver'. This version of Draugr reads format $script:ParentIndexVersion.")
        return $out
    }

    # PowerShell 5.1 can unwrap an array with one element.
    # foreach can read the resulting object. Skip an absent entries
    # property because @($null) makes an array with one invalid entry.
    $raws = @()
    if ($null -ne $doc.entries) { $raws = @($doc.entries) }
    $good = @()
    $bad = @()
    $n = 0
    foreach ($e in $raws) {
        $n++
        # Each field is needed for a later disk comparison. Record any
        # missing field so the guard blocks the operation.
        if ($null -eq $e) { $bad += "entry ${n}: empty"; continue }
        $child = "$($e.child)"; $parent = "$($e.parent)"; $id = "$($e.id)"
        if (-not $child -or -not $parent -or -not $id) {
            $bad += "entry ${n}: missing child path, parent path, or chain ID"; continue
        }
        # Require absolute paths so the result does not depend on the current directory.
        if (-not [IO.Path]::IsPathRooted($child) -or -not [IO.Path]::IsPathRooted($parent)) {
            $bad += "entry ${n}: a path is not absolute"; continue
        }
        # Require a GUID so the ID can match the disk's DiskIdentifier.
        $g = [guid]::Empty
        if (-not [guid]::TryParse($id, [ref]$g)) {
            $bad += "entry ${n}: '$id' is not a GUID"; continue
        }
        $good += [pscustomobject]@{
            child = (Get-FullPath $child); parent = (Get-FullPath $parent); id = $id
        }
    }
    # State describes the file and Bad lists unreadable entries.
    # Either failure can stop the operation.
    $out.State = 'ok'
    $out.Entries = $good
    $out.Bad = $bad
    $out
}

# Write the complete index to a temporary file before publishing it.
function Write-ParentIndex {
    param($Entries, [string]$Index)
    if (-not $Index) { throw 'Write-ParentIndex: no index path' }
    $dir = Split-Path $Index -Parent
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    # Use -Depth 5 to leave space for nested fields. The current
    # shape fits the default depth of 2. At the limit, ConvertTo-Json
    # can replace an object with its type name. Keep @() so a single
    # entry remains an array.
    $doc = [pscustomobject]@{ version = $script:ParentIndexVersion; entries = @($Entries) }
    $tmp = "$Index.tmp"
    [IO.File]::WriteAllText($tmp, ($doc | ConvertTo-Json -Depth 5))
    Move-Item -LiteralPath $tmp -Destination $Index -Force
}

# new calls this after creating a disk. Return a failure so the
# caller can warn that only the scan can find the new child.
function Add-ParentRecord {
    param([string]$Child, [string]$Parent, [string]$Id, [string]$Index)
    $idx = Read-ParentIndex -Index $Index
    # Keep an unreadable index in place. Replacing it would discard
    # records for children that the scan cannot find.
    if ($idx.State -eq 'unreadable') {
        return [pscustomobject]@{ Ok = $false; Why = ($idx.Bad -join '; ') }
    }
    $child = Get-FullPath $Child
    # Replace any existing record for the same child path.
    $keep = @($idx.Entries | Where-Object { $_.child -ine $child })
    $keep += [pscustomobject]@{ child = $child; parent = (Get-FullPath $Parent); id = $Id }
    try { Write-ParentIndex -Entries $keep -Index $Index }
    catch {
        return [pscustomobject]@{ Ok = $false; Why = $_.Exception.Message.Split([char]10)[0] }
    }
    [pscustomobject]@{ Ok = $true; Why = ''; Count = @($keep).Count }
}

# Remove records for children that drop removed or that the
# guard found are no longer attached to this disk.
function Remove-ParentRecords {
    param($Children, [string]$Index)
    $idx = Read-ParentIndex -Index $Index
    # Leave the index alone if it is absent or unreadable.
    if ($idx.State -ne 'ok') { return 0 }
    $drop = @(@($Children) | ForEach-Object { (Get-FullPath $_).ToLowerInvariant() })
    $keep = @($idx.Entries | Where-Object { $drop -notcontains $_.child.ToLowerInvariant() })
    $gone = @($idx.Entries).Count - @($keep).Count
    if ($gone -gt 0) { Write-ParentIndex -Entries $keep -Index $Index }
    $gone
}

# ------------------------------------------------------------------ the verdicts
# Use one result format for the scan and the index.
function New-ParentClaim {
    param([string]$Path, [string]$Verdict, [bool]$Blocks, [string]$Source, [string]$Why)
    [pscustomobject]@{
        Path = (Get-FullPath $Path); Verdict = $Verdict
        Blocks = $Blocks; Source = $Source; Why = $Why
    }
}

# Compare this record with what the child reports now.
# The caller already selected records that name the current disk.
#
# Blocks means that the disk still has a child or the check
# cannot decide. Report faults on a different chain without
# blocking an operation on this disk.
function Test-ParentClaim {
    param($Entry, [string]$Disk)
    $disk = Get-FullPath $Disk
    $f = Get-VhdFacts -Path $Entry.child
    # thaw and drop remove a record when its child file is gone.
    if (-not $f.Ok -and $f.Absent) {
        return New-ParentClaim $Entry.child 'gone' $false 'index' 'the recorded child file is gone'
    }
    # An existing disk that Draugr cannot read blocks the operation.
    if (-not $f.Ok) {
        return New-ParentClaim $Entry.child 'unreadable' $true 'index' "could not read this disk: $($f.Why)"
    }

    # A disk that still names this parent blocks the operation.
    # Use the identifier to report any change in the chain.
    $sameId = ($f.Id -and ($f.Id -ieq "$($Entry.id)"))
    if ($f.ParentPath -and ($f.ParentPath -ieq $disk)) {
        if ($sameId) {
            return New-ParentClaim $f.Path 'confirmed' $true 'index' "depends on this disk (chain $($f.Id))"
        }
        return New-ParentClaim $f.Path 'changed' $true 'index' ("depends on this disk. Its current chain ID is $($f.Id). " +
            "The index records $($Entry.id). The disk at this path or its chain changed.")
    }

    # If the child moved, inspect its current parent. A write to the
    # old parent can no longer reach it. Set-VHD -IgnoreIdMismatch
    # can leave a chain ID that disagrees with the new parent.
    if (-not $f.ParentPath) {
        return New-ParentClaim $f.Path 'released' $false 'index' 'the disk no longer has a parent'
    }
    $now = Get-VhdFacts -Path $f.ParentPath
    if (-not $now.Ok) {
        return New-ParentClaim $f.Path 'dangling' $false 'index' ("now points to $($f.ParentPath). " +
            "Draugr could not read that parent: $($now.Why)")
    }
    # A child and its current parent must report the same chain ID.
    # Compare both disks because the recorded ID alone cannot show this.
    if ($now.Id -ieq $f.Id) {
        return New-ParentClaim $f.Path 'released' $false 'index' "now depends on $($f.ParentPath) and uses the same chain ID"
    }
    New-ParentClaim $f.Path 'mismatch' $false 'index' ("now points to $($f.ParentPath), which has chain ID " +
        "$($now.Id). The child reports $($f.Id). Set-VHD -IgnoreIdMismatch can cause this difference.")
}

# Read the candidate list that layer.ps1 builds from -Root,
# ForgeLayers on each fixed drive, and vms.cfg. Tests can pass
# their own list. See Get-LayerCandidates in layer.ps1.
function Get-ScanClaims {
    param([string]$Disk, $Candidates)
    $disk = Get-FullPath $Disk
    $out = @()
    $seen = @{}
    foreach ($c in @($Candidates)) {
        $full = Get-FullPath $c
        # Skip the parent and any path through which the scan has already
        # found the same candidate. The three sources can overlap.
        if (-not $full -or ($full -ieq $disk)) { continue }
        $k = $full.ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true

        $f = Get-VhdFacts -Path $full
        if (-not $f.Ok) {
            # Skip missing files. If an existing disk cannot be read,
            # report that result and block the operation.
            if ($f.Absent) { continue }
            $out += New-ParentClaim $full 'unreadable' $true 'scan' "could not read this disk: $($f.Why)"
            continue
        }
        # Compare paths without regard to case, as Windows does.
        if ($f.ParentPath -and ($f.ParentPath -ieq $disk)) {
            $out += New-ParentClaim $f.Path 'confirmed' $true 'scan' 'depends on this disk'
        }
    }
    $out
}

# Combine the scan with the index. The scan can find a child
# made by hand or by an older Draugr. The index can find a child
# outside the scanned locations, such as one created with
# new --root <somewhere else> --keep-registered.
#
# -ScanErrors lists failures when the caller tries to enumerate
# layer directories. Include those failures in CannotTell.
function Get-ChildGuard {
    param([string]$Disk, $Candidates, [string]$Index, $ScanErrors = @())
    $disk = Get-FullPath $Disk
    $idx = Read-ParentIndex -Index $Index
    $byPath = @{}
    foreach ($c in @(Get-ScanClaims -Disk $disk -Candidates $Candidates)) {
        $byPath[$c.Path.ToLowerInvariant()] = $c
    }

    # Read each recorded child again. If the scan already found
    # it, keep the index result because it also compares chain IDs.
    # Mark that both sources found the child.
    foreach ($e in @($idx.Entries | Where-Object { $_.parent -ieq $disk })) {
        $claim = Test-ParentClaim -Entry $e -Disk $disk
        $k = $claim.Path.ToLowerInvariant()
        if ($byPath.ContainsKey($k)) { $claim.Source = 'both' }
        $byPath[$k] = $claim
    }
    $all = @($byPath.Values | Sort-Object Path)

    # Treat a failed index read or scan as unknown. An absent index is
    # normal before the first new.
    $why = @()
    if ($idx.State -eq 'unreadable') { $why += @($idx.Bad) }
    foreach ($b in @($idx.Bad)) { if ($idx.State -eq 'ok') { $why += "unusable $b" } }
    foreach ($e in @($ScanErrors)) { $why += "could not list the layer store: $e" }
    $cannotTell = (@($why).Count -gt 0)

    # Children lists checks that block the operation. Alarms reports
    # changes or faults in a chain. Prunable lists stale entries.
    # Unrecorded lists children that only the scan found.
    $children = @($all | Where-Object { $_.Blocks })
    $alarmed = @('changed', 'mismatch', 'dangling')
    [pscustomobject]@{
        Disk = $disk
        Claims = $all
        Children = $children
        Blocks = ((@($children).Count -gt 0) -or $cannotTell)
        CannotTell = $cannotTell
        Why = $why
        Alarms = @($all | Where-Object { $alarmed -contains $_.Verdict })
        Prunable = @($all | Where-Object { @('gone', 'released') -contains $_.Verdict } | ForEach-Object { $_.Path })
        Unrecorded = @($all | Where-Object { $_.Source -eq 'scan' } | ForEach-Object { $_.Path })
        IndexState = $idx.State
        IndexPath = $idx.Path
        Recorded = @($idx.Entries).Count
    }
}
