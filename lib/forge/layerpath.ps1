# Check layer names and paths for layer.ps1, including before removal.
#
# dr-layer drop removes a directory recursively as administrator.
# Validate its name and check the full path so the remove stays inside
# the layer store. The check for a new VM name has separate Windows limits.

# A layer name identifies one directory under -Root. Existing layers
# can use a dot or underscore where new VM names cannot.
function Test-LayerName([string]$n) {
    if (-not $n) { return $false }
    # Reject path separators, drive letters, and stream syntax.
    if ($n -match '[\\/:]') { return $false }
    # Require a leading letter or digit to reject options, the dot entry, and the parent entry.
    if ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { return $false }
    # Win32 strips trailing dots and spaces during path lookup.
    if ($n -match '[. ]$') { return $false }
    return $true
}

# Require a path below the root, with no junction or symbolic link
# on the way. GetFullPath resolves dot segments. The separator also
# prevents C:\ForgeLayersExtra from matching C:\ForgeLayers.
function Test-UnderRoot([string]$path, [string]$root) {
    if (-not $path -or -not $root) { return $false }
    $p = try { [IO.Path]::GetFullPath($path) } catch { return $false }
    $r = try { [IO.Path]::GetFullPath($root) } catch { return $false }
    $rTrim = $r.TrimEnd('\')
    $pTrim = $p.TrimEnd('\')
    if (-not $pTrim.StartsWith($rTrim + '\', [StringComparison]::OrdinalIgnoreCase)) { return $false }

    # Check every existing level through the root. The caller checks
    # separately whether the requested layer exists.
    $walk = $pTrim
    while ($walk -and $walk.Length -gt $rTrim.Length) {
        if (Test-ReparsePoint $walk) { return $false }
        $walk = Split-Path $walk -Parent
    }
    if (Test-ReparsePoint $rTrim) { return $false }
    return $true
}

# Normalize relative paths and dot segments for comparison. Hyper-V
# resolves junctions when it saves a parent locator.
function Get-FullPath([string]$p) {
    try { return [IO.Path]::GetFullPath($p) } catch { return $p }
}

# Return every disk at <store>\<name>\disk.vhdx, ignoring case.
# The caller handles no matches or conflicting matches.
# Remove duplicate paths because candidate roots can overlap.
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
    # The caller uses @() so PowerShell keeps a single match in an array.
    $out
}

function Test-ReparsePoint([string]$p) {
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

# Return a reason when the metadata path is unusable, or an empty
# string when it can be used. The file is read to inherit VM settings
# and written as administrator. Reject a link at the file itself so
# those operations cannot follow it to a different file.
#
# This check allows a junction at the layer directory because Hyper-V
# already uses the disk there. Recursive removal uses Test-UnderRoot
# and checks every directory. A process with write access to the store
# could change the file between this check and the write. Keep the
# store writable only by trusted accounts.
function Get-MetadataFileProblem([string]$p) {
    if (-not $p) { return 'name that cannot be read' }
    # A missing file can be created.
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    if (Test-ReparsePoint $p) { return 'link' }
    # Tell the caller if a directory is using the metadata file name.
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $item) { return 'name that cannot be read' }
    if ($item.PSIsContainer) { return 'directory' }
    return ''
}
