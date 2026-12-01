# lib/forge/layerpath.ps1: is this a layer name, and is that path really there?
#
# ==> YOU DO NOT TYPE THIS. lib/forge/layer.ps1 dot-sources it. <==
#
# WHY THESE TWO LIVE IN A FILE OF THEIR OWN. `dr-layer drop` removes a
# directory recursively, elevated, and it built the path of that directory out of a
# bare [string]$Name with no check at all:
#
#     $dir = Join-Path $Root $Name
#     Remove-Item $dir -Recurse -Force
#
# Thus `..\..\something` left the layer store, and `.` selected the ROOT, which
# is every layer in one call. A security review reproduced the first of those
# against a fixture root. `new` has always checked ITS name, but that check is
# about the 15-character limit of a Windows guest name, and it lives in the
# verb that creates rather than the verb that deletes.
#
# They are here, and not inside layer.ps1, so that a test can run them. layer.ps1
# has a param block and top-level code: dot-sourcing it RUNS it. vmstate.ps1 and
# sshauth.ps1 were split out for the same reason, and tests/forge-ps.bats
# executes all of them under the real powershell.exe.

# A layer name becomes ONE directory under -Root. Wider than what `new`
# allows, because an existing layer can carry a dot or an underscore, and
# still one name rather than a path.
function Test-LayerName([string]$n) {
    if (-not $n) { return $false }
    # A separator, a drive letter or a stream makes it more than one name.
    if ($n -match '[\\/:]') { return $false }
    # Letters and digits first, so no name is read as an option by whatever
    # runs next, and none begins with a dot. That first character is also what
    # refuses `.` and `..`, so there is no separate test for those: a mutation
    # run showed the explicit one can be deleted without a single test
    # noticing, which is the definition of a guard that guards nothing.
    if ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { return $false }
    # Win32 strips a trailing dot or space before it looks a name up, so such
    # a name is an alias for a different one.
    if ($n -match '[. ]$') { return $false }
    return $true
}

# Test-UnderRoot <path> <root>: a STRICT descendant, with no reparse point on
# the way.
#
# GetFullPath resolves `..`, which is the first half. The second half is that a
# junction or a symlink is a name whose destination is somewhere else, and
# Windows follows it for a recursive delete like any other directory. Neither
# GetFullPath nor Test-Path says so, so every level is asked for its
# ReparsePoint attribute.
#
# Strict: a path equal to the root answers false. Nothing in this tool should
# ever delete or replace the root it is confined to. That falls out of the one
# comparison below (the root does not start with itself PLUS a separator)
# and an extra test for it was deleted after a mutation run found that no test
# was able to tell whether it was there. The separator is also what keeps
# `C:\ForgeLayersEvil` from counting as a child of `C:\ForgeLayers`.
function Test-UnderRoot([string]$path, [string]$root) {
    if (-not $path -or -not $root) { return $false }
    $p = try { [IO.Path]::GetFullPath($path) } catch { return $false }
    $r = try { [IO.Path]::GetFullPath($root) } catch { return $false }
    $rTrim = $r.TrimEnd('\')
    $pTrim = $p.TrimEnd('\')
    if (-not $pTrim.StartsWith($rTrim + '\', [StringComparison]::OrdinalIgnoreCase)) { return $false }

    # From the path up to the root, every level that exists. A missing level is
    # not a failure: `drop` tests that the directory is there separately, and
    # the levels that DO exist are the ones that can carry a reparse point.
    $walk = $pTrim
    while ($walk -and $walk.Length -gt $rTrim.Length) {
        if (Test-ReparsePoint $walk) { return $false }
        $walk = Split-Path $walk -Parent
    }
    if (Test-ReparsePoint $rTrim) { return $false }
    return $true
}

# A path in its canonical spelling, and the path itself when it has none.
#
# IT LIVES HERE, AND NOT IN layer.ps1, because parents.ps1 compares paths too
# and a second copy of a comparison is a second answer. GetFullPath resolves
# `.`, `..` and a relative path, and nothing else: it does not resolve a
# junction and it does not need to. Hyper-V stores the real target of one when
# it writes a parent locator, which tmp/u05-measure.log measured.
function Get-FullPath([string]$p) {
    try { return [IO.Path]::GetFullPath($p) } catch { return $p }
}

# Which of these candidate disks is the layer called <name>?
#
# A candidate matches when its parent directory IS that name: a store holds
# <store>\<name>\disk.vhdx, so the name is one directory level and never a
# path. Test-LayerName above refuses anything else before this is reached.
#
# IT RETURNS THE WHOLE LIST, and the caller decides. One match resolves, several
# is a refusal that names them, and none leaves the caller to print its own
# message. A function that picked one of two would pick a disk on another drive
# and write to it, which is the failure this is meant to prevent.
#
# The comparison is case-insensitive, like the rest of Windows, and the result is
# de-duplicated by canonical path: Get-LayerCandidates lists -Root as well as
# every fixed drive's ForgeLayers, so the same disk arrives twice whenever -Root
# is one of those.
function Select-LayerDiskByName([string]$Name, $Candidates) {
    $seen = @{}
    $out = @()
    foreach ($c in @($Candidates)) {
        if (-not $c) { continue }
        $leaf = Split-Path $c -Leaf
        if ($leaf -ne 'disk.vhdx') { continue }
        $dir = Split-Path (Split-Path $c -Parent) -Leaf
        if ($dir -ne $Name) { continue }
        $full = Get-FullPath $c
        $k = $full.ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        $out += $full
    }
    # @() at the call site too: one element unrolls to a scalar on the way out,
    # and `.Count` on a string is the length of the string.
    $out
}

function Test-ReparsePoint([string]$p) {
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

# Get-MetadataFileProblem <path>: '' when this metadata file may be read or
# written, and otherwise a noun saying what is at that name instead.
#
# WHY IT IS ASKED AT ALL. layer.json sits beside a layer's disk, and layer.ps1
# re-launches itself ELEVATED to reach the VHD cmdlets, so that write happens as
# an administrator. [IO.File]::WriteAllText follows a symbolic link like any
# other path, so a link left at that name sends an administrator's write
# wherever it points. The read matters for the same reason turned round: this
# file says which GpuMode and NetworkMode a new layer inherits, so whatever is
# in it decides what the layer becomes.
#
# A LINK IS THE WHOLE QUESTION, and the directories above it are not. The disk
# is in that same directory, so a junction there is a directory Hyper-V is
# already using, and refusing it would break a store that works. Test-UnderRoot
# walks a whole chain for `drop`, where the operation is a recursive delete and
# the answer has to be stricter. A redirected FILE has no legitimate use:
# nothing in Draugr ever makes one.
#
# A NOUN, NOT A BOOLEAN, and the reason is a mutation run. A junction is BOTH a
# reparse point and a container, and it is the only kind of reparse point an
# unelevated test can create -- a file symbolic link needs an administrator, and
# this machine refused one. With a boolean, deleting the reparse-point check
# still refused a junction through the container check below it, so the sweep
# reported the check as covered while no test could reach it. A reason lets the
# test say WHICH refusal fired, and the message to the reader improves too.
#
# WHAT THIS DOES NOT CLOSE, said plainly because the next reader will ask.
# Between this answer and the write, a process that can write the directory can
# put a link back. Closing that needs the file opened with
# FILE_FLAG_OPEN_REPARSE_POINT, which PowerShell cannot ask for without
# P/Invoke. The review that found this could not establish which accounts can
# write a layer store on a real host, so that is the question to answer first:
# if no unprivileged account can write there, the window is not reachable.
function Get-MetadataFileProblem([string]$p) {
    if (-not $p) { return 'name that cannot be read' }
    # Nothing there yet is safe to create, and is the normal case.
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    if (Test-ReparsePoint $p) { return 'link' }
    # A directory at that name is not a metadata file. A write to it fails with
    # a message that reads as a permission problem, which sends the reader off
    # to look at ACLs.
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return 'name that cannot be read' }
    if ($item.PSIsContainer) { return 'directory' }
    return ''
}
