# harden-sshd.ps1: turn off password and keyboard-interactive logins.
#
# Run before the gateway mound can reach the guest's SSH server.
# Windows OpenSSH accepts passwords by default.
#
# Put the settings above the first Match block. In a test, appending
# them after Match Group administrators left global password login on.
# sshd -T reports the global settings.
#
# sshd keeps its settings until restart. A restart from SSH can stop
# the service and kill the session before the start runs. A one-shot
# scheduled task runs as SYSTEM and can finish after SSH drops.
#
# A second run keeps the existing settings if they already match.
#
#   powershell -ExecutionPolicy Bypass -File .\harden-sshd.ps1
#   powershell -ExecutionPolicy Bypass -File .\harden-sshd.ps1 -NoRestart   # config only
param([string]$ConfigPath = "$env:ProgramData\ssh\sshd_config", [switch]$NoRestart)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $ConfigPath)) { Write-Error "Cannot find sshd_config at $ConfigPath."; exit 1 }

$lines = @(Get-Content $ConfigPath)

# Check the global settings before the first Match line.
$firstMatch = -1
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\s*Match\s') { $firstMatch = $i; break }
}
$globalEnd = if ($firstMatch -ge 0) { $firstMatch - 1 } else { $lines.Count - 1 }
$global = if ($globalEnd -ge 0) { $lines[0..$globalEnd] } else { @() }

$already = ($global -match '^\s*PasswordAuthentication\s+no') -and
           ($global -match '^\s*KbdInteractiveAuthentication\s+no')

if ($already) {
    Write-Host 'The global settings already disable password and keyboard-interactive logins.'
    Write-Host 'DRAUGR_CHANGED=0'
} else {
    if (-not (Test-Path "$ConfigPath.draugr-bak")) {
        Copy-Item $ConfigPath "$ConfigPath.draugr-bak" -Force
        Write-Host "Saved a backup to $(Split-Path $ConfigPath -Leaf).draugr-bak."
    }

    # sshd uses the first global value for each setting. Remove the
    # old values before adding the new ones. Mark the block so the
    # next update replaces its comments as well.
    $add = @(
        '# >>> Draugr keys-only, managed by harden-sshd.ps1 - edit between the fences >>>',
        '# The gateway mound can reach this SSH server. Require public keys.',
        '# Keep these settings above the first Match block.',
        '# sshd -T shows the global settings.',
        '# See docs/FORGE.md.',
        'PasswordAuthentication no',
        'KbdInteractiveAuthentication no',
        '# <<< Draugr keys-only <<<',
        '')
    # Remove only a block with both markers before Match. A missing
    # closing marker must leave the rest of the file in place.
    $blockFrom = -1
    $blockTo = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if (($firstMatch -ge 0) -and ($i -ge $firstMatch)) { break }
        if ($blockFrom -lt 0) {
            if ($lines[$i] -match '^#\s*>>>\s*Draugr keys-only') { $blockFrom = $i }
        } elseif ($lines[$i] -match '^#\s*<<<\s*Draugr keys-only') { $blockTo = $i; break }
    }
    if ($blockTo -lt 0) { $blockFrom = -1 }
    # Remove the blank line after the old block so reruns do not add lines.
    if (($blockTo -ge 0) -and (($blockTo + 1) -lt $lines.Count) -and ($lines[$blockTo + 1] -match '^\s*$')) {
        $blockTo++
    }
    $keep = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if (($blockFrom -ge 0) -and ($i -ge $blockFrom) -and ($i -le $blockTo)) { continue }
        $inGlobal = ($firstMatch -lt 0) -or ($i -lt $firstMatch)
        if ($inGlobal -and $lines[$i] -match '^\s*(PasswordAuthentication|KbdInteractiveAuthentication)\s') { continue }
        $keep += $lines[$i]
    }
    # Find Match again after removing the old lines.
    $at = -1
    for ($i = 0; $i -lt $keep.Count; $i++) {
        if ($keep[$i] -match '^\s*Match\s') { $at = $i; break }
    }
    if ($at -ge 0) {
        $out = @()
        if ($at -gt 0) { $out += $keep[0..($at - 1)] }
        $out += $add
        $out += $keep[$at..($keep.Count - 1)]
        Write-Host "Added the global settings above the Match block at line $($at + 1)."
    } else {
        $out = $keep + $add
        Write-Host 'Added the global settings at the end of the file.'
    }
    Set-Content -Path $ConfigPath -Value $out -Encoding ASCII
    Write-Host 'DRAUGR_CHANGED=1'
}

Write-Host 'Global SSH settings'
# Capture sshd -T output and errors without ending the script.
# The caller needs to see any error in the new configuration.
$eapWas = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try { $sshdT = @(sshd -T 2>&1) } finally { $ErrorActionPreference = $eapWas }
$sshdT |
    Select-String -Pattern '^(passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication)' |
    ForEach-Object { "  $($_.Line)" }
if ($LASTEXITCODE -ne 0) {
    Write-Host "  sshd -T returned status $LASTEXITCODE while checking this configuration." -ForegroundColor Yellow
    $sshdT | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
}

if ($already -or $NoRestart) {
    if ($NoRestart) { Write-Host 'Restart sshd when ready to apply these settings.' }
    exit 0
}

# Restart as SYSTEM so the task can outlive the SSH session.
# Try Start-Service if Restart-Service throws after stopping sshd.
Write-Host 'Starting a SYSTEM task to restart sshd.'
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument `
    '-NoProfile -Command "try { Restart-Service sshd -Force -ErrorAction Stop } catch { Start-Service sshd }"'
$p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName 'DraugrSshdRestart' -Action $a -Principal $p -Force | Out-Null
Start-ScheduledTask -TaskName 'DraugrSshdRestart'
Write-Host 'Restart requested. This SSH session may end.'
Write-Host 'Check from outside the guest that SSH offers only publickey.'
