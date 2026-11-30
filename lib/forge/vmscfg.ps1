# lib/forge/vmscfg.ps1: all code that knows the shape of the vms.cfg of
# AppSandbox.
#
# ==> DO NOT TYPE IT. lib/forge/layer.ps1 dot-sources it. <==
#
# THIS FILE IS THE WORKAROUND, alone on purpose (docs/FORGE.md, "The layer
# mechanism as a command"). Layers come from edits of this file, because
# AppSandbox gives no other way. It has no call to promote a VM to a template,
# and the snapshot bug blocks the other way. The format has no documentation,
# and a test showed one field was old. If PR #199 is merged, the fix is to
# delete this file. Nobody must untangle it from the orchestration.
#
# THE DAEMON MUST BE DOWN before a write here. It rewrites vms.cfg at each
# change, so it loses an edit made under it. layer.ps1 has that precondition.
# This file does not test it.

$cfgPath = Join-Path $env:ProgramData 'AppSandbox\vms.cfg'

# The configuration that a child must inherit. These are the only keys that go
# from a layer to its children. GpuMode, GpuName, and NetworkMode most of all. A
# layer that is different from its parent in those works differently from its
# base.
$script:carried = @('OsType', 'ImagePath', 'RamMB', 'CpuCores', 'GpuMode', 'GpuName',
                    'NetworkMode', 'AdminUser')

# ------------------------------------------------------------------------ vms.cfg, safely
# Each block stays as its RAW lines. This script generates again only the blocks
# that it adds or removes. Thus an unknown key goes through a round trip with no
# change.
function Read-Cfg {
    if (-not (Test-Path $cfgPath)) { Fail "no vms.cfg at $cfgPath"; exit 21 }
    $blocks = @()
    $cur = $null
    foreach ($line in [IO.File]::ReadAllLines($cfgPath)) {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            if ($cur) { $blocks += $cur }
            $cur = [pscustomobject]@{ Header = $Matches[1]; Lines = @() }
        } elseif ($cur -and $line.Trim()) {
            $cur.Lines += $line
        }
    }
    if ($cur) { $blocks += $cur }
    # The caller wraps this in @(), and must continue to do so. A single block
    # from here arrives as a scalar, not as an array of one. See the comment at
    # `$cfg = @(...)`.
    $blocks
}
function Get-Val($block, [string]$key) {
    foreach ($l in $block.Lines) { if ($l -match "^$key=(.*)$") { return $Matches[1] } }
    $null
}
function Write-Cfg($blocks) {
    # The same unrolling hazard as Read-Cfg, from the other side. If a caller
    # gives one block, this then iterates its PROPERTIES, not the block. A cheap
    # guard.
    $blocks = @($blocks)
    # UTF-8 WITH a BOM and CRLF endings, because AppSandbox wrote that (a test
    # showed that the file starts with ef bb bf). Plain UTF-8 or LF endings can
    # work for a time, and then fail.
    $sb = New-Object Text.StringBuilder
    foreach ($b in $blocks) {
        [void]$sb.Append("[$($b.Header)]`r`n")
        foreach ($l in $b.Lines) { [void]$sb.Append("$l`r`n") }
        [void]$sb.Append("`r`n")
    }
    $backup = "$cfgPath.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
    if ($WhatIfOnly) { Note "would back up to $backup and rewrite vms.cfg"; return }
    Copy-Item $cfgPath $backup
    # THE FILE CAN CARRY THE READ-ONLY ATTRIBUTE, with the daemon down, and
    # WriteAllText throws on one. Measured on this host. Without this, every
    # verb that writes a block fails at the LAST step, after it has already
    # created a disk and a layer.json, and the message is about a path.
    #
    # The attribute is cleared and then put back, so the file is left as it was
    # found. This is an ATTRIBUTE, not a permission: nothing here reads, sets or
    # relies on a Windows ACL. The same attribute is what freezes a layer disk.
    $ro = $false
    $item = Get-Item $cfgPath -Force -ErrorAction SilentlyContinue
    if ($item -and $item.IsReadOnly) {
        $ro = $true
        Set-ItemProperty -Path $cfgPath -Name IsReadOnly -Value $false
        Note 'vms.cfg was read-only. Clearing that for the write, and setting it again after.'
    }
    try {
        [IO.File]::WriteAllText($cfgPath, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
    } finally {
        if ($ro) { Set-ItemProperty -Path $cfgPath -Name IsReadOnly -Value $true }
    }
    Note "vms.cfg written. The previous one is kept as $(Split-Path $backup -Leaf)"
}

# Shaped as a cfg block, so that Get-Val works on it with no change. Two
# accessors for the same values must stay the same, and one day they do not.
function ConvertTo-CfgBlock($info, [string]$label) {
    $lines = @("Name=$label")
    foreach ($k in $script:carried) {
        if ($null -ne $info.$k -and "$($info.$k)" -ne '') { $lines += "$k=$($info.$k)" }
    }
    [pscustomobject]@{ Header = 'VM'; Lines = $lines }
}

# One value of a block, replaced, as a NEW block. Nothing is edited in place,
# because Read-Cfg keeps every block as its raw lines and a round trip must not
# change a key that this code does not know.
#
# IT IS APPLIED TO THE SOURCE BLOCK, not to the block that is written. $src
# feeds both Save-LayerInfo and New-VmBlock, and `thaw` builds the block again
# from the layer.json that the first of those wrote. A sizing value that reached
# only the VM block would be reverted by the next thaw, which is the worst shape
# of bug this area can have: a number that is right until an unrelated command
# runs.
#
# A key that is not in the block is APPENDED. ConvertTo-CfgBlock leaves out a
# carried key whose value is empty, so a layer.json with no RamMB arrives as a
# block with no RamMB line, and `set` must still be able to give it one.
function Set-CfgVal($block, [string]$key, $value) {
    $lines = @()
    $done = $false
    foreach ($l in $block.Lines) {
        if ($l -match "^$key=") { $lines += "$key=$value"; $done = $true } else { $lines += $l }
    }
    if (-not $done) { $lines += "$key=$value" }
    [pscustomobject]@{ Header = $block.Header; Lines = $lines }
}

# The VM block that `new` and `thaw` both write. It is in one place, because the
# two must stay the same. A diff of vms.cfg between a created layer and a thawed
# one must show only the values that are really different. SshEnabled and
# InstallComplete are constants here. Nothing can reach a layer with neither.
# Without InstallComplete, AppSandbox offers to install Windows on a disk that
# already has it.
function New-VmBlock([string]$Name, $Src, [string]$VhdxPath, [int]$HddGb, [int]$SshPort) {
    $lines = @(
        "Name=$Name"
        "OsType=$(Get-Val $Src 'OsType')"
        "ImagePath=$(Get-Val $Src 'ImagePath')"
        "VhdxPath=$VhdxPath"
        "RamMB=$(Get-Val $Src 'RamMB')"
        "HddGB=$HddGb"
        "CpuCores=$(Get-Val $Src 'CpuCores')"
        "GpuMode=$(Get-Val $Src 'GpuMode')"
        "GpuName=$(Get-Val $Src 'GpuName')"
        "NetworkMode=$(Get-Val $Src 'NetworkMode')"
        "AdminUser=$(Get-Val $Src 'AdminUser')"
        'SshEnabled=1'
        "SshPort=$SshPort"
        'InstallComplete=1'
    )
    [pscustomobject]@{ Header = 'VM'; Lines = $lines }
}

# The next free ssh port. If the requested port is in use, a refusal. AppSandbox
# itself starts at 57350. The daemon picks one above the highest port in use.
function Resolve-SshPort([int]$Want, $VmBlocks) {
    if (-not $Want) {
        $used = @($VmBlocks | ForEach-Object { [int](Get-Val $_ 'SshPort') } | Where-Object { $_ })
        $Want = if ($used) { ($used | Measure-Object -Maximum).Maximum + 1 } else { 57350 }
    }
    if ($VmBlocks | Where-Object { (Get-Val $_ 'SshPort') -eq "$Want" }) { return -1 }
    $Want
}
