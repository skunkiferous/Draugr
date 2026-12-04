# install-netfx3.ps1: enable .NET Framework 3.5 from an offline package.
#
# Run in the Forge guest. Unreal Engine 4.27 prompted for .NET 3.5
# during installation. Put it in the base so each engine layer has it.
# NetFx3 is a Windows Feature on Demand. Windows Update is off by default
# in the guest, and the guest has no network adapter to reach Microsoft.
#
# Use the CAB from \sources\sxs on the guest's Windows install ISO.
# The build must match the guest. A mismatch can return 0x800f081f.
# /LimitAccess tells DISM to skip Windows Update and use the local source.
#
# For a manual run, put the CAB in <vault>\installers\sxs and use the
# default share or set -Share and -SubDir. With dr-layer provision,
# pass the host copy with --netfx. Draugr checks it before starting,
# copies it over SSH, and passes the guest folder with -Source. This
# also works without a vault share.
#
#   powershell -ExecutionPolicy Bypass -File .\install-netfx3.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-netfx3.ps1 -Source C:\temp\sxs
#   powershell -ExecutionPolicy Bypass -File .\install-netfx3.ps1 -VerifyOnly
param(
    [string]$Share    = '\\127.0.0.1\vault',
    [string]$SubDir   = 'installers\sxs',
    [string]$User     = 'agent',
    [string]$PassFile = "$env:ProgramData\draugr-vault\smb.pass",
    [string]$Source   = '',          # guest folder containing the CAB
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-NetFx3State {
    # The cmdlet needs a full token. A test confirmed that the
    # guest's provisioning SSH session already has one.
    try { (Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -EA Stop).State }
    catch { 'Unknown' }
}

$state = Get-NetFx3State

if ($VerifyOnly) {
    Write-Host ''
    Write-Host 'NetFx3 status'
    Write-Host "  NetFx3      $state"
    $ndp = 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5'
    $inst = (Get-ItemProperty $ndp -Name Install -EA SilentlyContinue).Install
    Write-Host ("  NDP\v3.5    {0}" -f $(if ($inst -eq 1) { 'Install=1' } else { 'not registered' }))
    if ($state -ne 'Enabled') { exit 1 }
    exit 0
}

if ($state -eq 'Enabled') {
    Write-Host "NetFx3 is already enabled."
    exit 0
}

# Find the package in the guest folder or vault.
$dir = $Source
if (-not $dir) {
    # Connect to the share in this logon. If net use reports an
    # existing connection on stderr, continue to look for the package.
    if (Test-Path $PassFile) {
        $pw = (Get-Content $PassFile -Raw).Trim()
        $old = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { & net use $Share $pw "/user:$User" 2>&1 | Out-Null } finally { $ErrorActionPreference = $old }
    }
    $dir = Join-Path $Share $SubDir
}

# Match CAB files by feature name because build and locale change the suffix.
$cab = @(Get-ChildItem $dir -Filter '*netfx3*.cab' -EA SilentlyContinue | Sort-Object Length -Descending)
if (-not $cab) {
    Write-Host "No *netfx3*.cab found in $dir." -ForegroundColor Red
    Write-Host ''
    Write-Host 'Use the ISO that installed the guest.'
    Write-Host '  Mount it read-only on the host and copy this file'
    Write-Host '    <iso>:\sources\sxs\microsoft-windows-netfx3-ondemand-package~*~amd64~~.cab'
    Write-Host "  into $dir."
    Write-Host 'Use the same Windows build as the guest to avoid DISM error 0x800f081f.'
    exit 2
}

# Copy to the guest disk first. DISM can fail when /Source is a UNC path.
$local = Join-Path $env:TEMP 'draugr-sxs'
New-Item -ItemType Directory -Force -Path $local | Out-Null
Write-Host "Copying $($cab[0].Name) ($([math]::Round($cab[0].Length/1MB,1)) MB)."
Copy-Item $cab[0].FullName $local -Force

# /All enables the features that NetFx3 needs. /LimitAccess keeps
# DISM from trying Windows Update.
Write-Host 'Enabling NetFx3 from the local CAB.'
& dism.exe /Online /Enable-Feature /FeatureName:NetFx3 /All /LimitAccess "/Source:$local" |
    Select-Object -Last 3 | ForEach-Object { Write-Host "  $_" }
$rc = $LASTEXITCODE
Remove-Item $local -Recurse -Force -EA SilentlyContinue
if ($rc -ne 0) { throw "DISM returned $rc. If it reports 0x800f081f, check that the CAB matches the guest build." }

# Verify the feature state and the registry value.
Write-Host ''
Write-Host 'NetFx3 status'
$state = Get-NetFx3State
Write-Host "  NetFx3      $state"
$ndp = 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5'
$inst = (Get-ItemProperty $ndp -Name Install -EA SilentlyContinue).Install
Write-Host ("  NDP\v3.5    {0}" -f $(if ($inst -eq 1) { 'Install=1' } else { 'not registered' }))
if ($state -ne 'Enabled') { Write-Host 'NetFx3 is still disabled.' -ForegroundColor Red; exit 1 }
Write-Host '.NET Framework 3.5 enabled.' -ForegroundColor Green
