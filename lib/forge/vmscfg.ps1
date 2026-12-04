# Read and write AppSandbox's vms.cfg for layer.ps1.
#
# Draugr edits vms.cfg to manage layers because AppSandbox has no API
# to promote a VM to a template and the snapshot bug blocks that route.
# Keep the format-specific code here so it can go away when the backend
# supports the workflow. See AppSandbox PR #199 and docs/FORGE.md.
#
# layer.ps1 checks that the daemon is down before writing. AppSandbox
# can overwrite an edit to vms.cfg while the daemon is running.

$cfgPath = Join-Path $env:ProgramData 'AppSandbox\vms.cfg'

# Copy these settings from the parent layer. Keeping the GPU and
# network settings preserves how the guest runs.
$script:carried = @('OsType', 'ImagePath', 'RamMB', 'CpuCores', 'GpuMode', 'GpuName',
                    'NetworkMode', 'AdminUser')

# Keep each block's original setting lines. Rewriting the file keeps
# unknown keys in blocks that the caller did not change.
function Read-Cfg {
    if (-not (Test-Path $cfgPath)) { Fail "Cannot find vms.cfg at $cfgPath."; exit 21 }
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
    # The caller uses @() because PowerShell unwraps a single result.
    $blocks
}
function Get-Val($block, [string]$key) {
    foreach ($l in $block.Lines) { if ($l -match "^$key=(.*)$") { return $Matches[1] } }
    $null
}
function Write-Cfg($blocks) {
    # Accept a single block or an array of blocks.
    $blocks = @($blocks)
    # Match the UTF-8 BOM and CRLF endings that AppSandbox writes.
    $sb = New-Object Text.StringBuilder
    foreach ($b in $blocks) {
        [void]$sb.Append("[$($b.Header)]`r`n")
        foreach ($l in $b.Lines) { [void]$sb.Append("$l`r`n") }
        [void]$sb.Append("`r`n")
    }
    $backup = "$cfgPath.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
    if ($WhatIfOnly) { Note "Would save a backup to $backup and rewrite vms.cfg."; return }
    Copy-Item $cfgPath $backup
    # WriteAllText cannot replace a file with the read-only attribute.
    # Clear the attribute for the write and restore it afterward.
    # This leaves its access control list untouched.
    $ro = $false
    $item = Get-Item $cfgPath -Force -ErrorAction SilentlyContinue
    if ($item -and $item.IsReadOnly) {
        $ro = $true
        Set-ItemProperty -Path $cfgPath -Name IsReadOnly -Value $false
        Note 'Temporarily clearing the read-only attribute on vms.cfg so it can be written.'
    }
    try {
        [IO.File]::WriteAllText($cfgPath, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
    } finally {
        if ($ro) { Set-ItemProperty -Path $cfgPath -Name IsReadOnly -Value $true }
    }
    Note "Wrote vms.cfg and kept the previous file as $(Split-Path $backup -Leaf)."
}

# Convert metadata to the same block structure that Get-Val reads.
function ConvertTo-CfgBlock($info, [string]$label) {
    $lines = @("Name=$label")
    foreach ($k in $script:carried) {
        if ($null -ne $info.$k -and "$($info.$k)" -ne '') { $lines += "$k=$($info.$k)" }
    }
    [pscustomobject]@{ Header = 'VM'; Lines = $lines }
}

# Return a copy with the requested key replaced or appended.
# The caller updates the source block before saving layer.json and the
# VM block. thaw can then rebuild the VM with the same settings.
function Set-CfgVal($block, [string]$key, $value) {
    $lines = @()
    $done = $false
    foreach ($l in $block.Lines) {
        if ($l -match "^$key=") { $lines += "$key=$value"; $done = $true } else { $lines += $l }
    }
    if (-not $done) { $lines += "$key=$value" }
    [pscustomobject]@{ Header = $block.Header; Lines = $lines }
}

# Build the same VM block for new and thaw. Enable SSH for access.
# InstallComplete stops AppSandbox from offering to reinstall Windows.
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

# Use the requested SSH port if it is free. Otherwise, when no port
# was requested, start at 57350 or use one above the highest in use.
function Resolve-SshPort([int]$Want, $VmBlocks) {
    if (-not $Want) {
        $used = @($VmBlocks | ForEach-Object { [int](Get-Val $_ 'SshPort') } | Where-Object { $_ })
        $Want = if ($used) { ($used | Measure-Object -Maximum).Maximum + 1 } else { 57350 }
    }
    if ($VmBlocks | Where-Object { (Get-Val $_ 'SshPort') -eq "$Want" }) { return -1 }
    $Want
}
