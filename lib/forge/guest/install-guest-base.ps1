# Set up Windows before installing the Forge toolchain.
#
# Run in the guest as administrator. SSH already gives an elevated session.
# Use -VerifyOnly to report the current state without changing the guest.
# See the base image section of docs/FORGE.md.
#
#  1. Set the WinINet, WinHTTP, and environment proxy values.
#  2. Turn off automatic Windows Updates to prevent a reboot during a build.
#  3. Disable LanmanServer so the vault tunnel can listen on guest port 445.
#  4. Add a loopback adapter so CryptoAPI can try certificate revocation checks.
#  5. Set SSH to key-only if the caller passes -HardenSshd.
#  6. Put both TEMP directories at a path that you can find before freezing.
#  7. Show hidden files, system files, and extensions in Explorer.
#  8. Remove desktop animations, toasts, and the screen saver.
#  9. Enable long paths and make mapped drives visible on the desktop.
# 10. Hide crash dialogs and turn off indexing.
# 11. Enable UTF-8 if the caller passes -Utf8.
#
# Desktop changes help an agent and its reviewer read a screenshot. A toast
# can cover the next button, and a crash dialog can stop an unattended run.
# Hidden extensions can make setup.txt look like setup.exe.
#
# The default guest had hidden files and extensions, an active screen saver,
# a 400 ms menu delay, long paths off, indexing on, and code page 1252.
# The same user runs SSH and the desktop, so both read that user's HKCU.
# Explorer can keep its previous settings until the next sign-in.
#
#   powershell -ExecutionPolicy Bypass -File .\install-guest-base.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-guest-base.ps1 -VerifyOnly
#   powershell -ExecutionPolicy Bypass -File .\install-guest-base.ps1 -HardenSshd -Utf8
param(
    [string]$Proxy = '127.0.0.1:3128',
    [string]$TempDir = 'C:\temp',      # Use '' to keep the current TEMP path.
    [int]$CursorSize = 48,             # Use 0 to keep the current size. Windows defaults to 32.
    # The hypervisor keeps guest UTC aligned with the host. A fresh guest
    # matched UTC to the second even with w32time stopped. Windows defaulted
    # to Pacific Standard Time, so local logs and build times differed.
    # provision.ps1 passes the host time zone. Use '' to keep the current
    # zone or UTC to use the same display in each layer.
    [string]$TimeZone = '',
    # Use the same values as guest/write-manifest.ps1 and
    # guest/install-windows-online.ps1 to identify the local NCSI route.
    [string]$NcsiGateway = '192.168.63.1',
    [string]$NcsiGatewayMac = '02-00-00-00-63-01',
    [switch]$SkipProxy,
    [switch]$SkipWindowsUpdate,
    [switch]$SkipLanmanServer,
    [switch]$SkipLoopback,
    [switch]$SkipExplorer,
    [switch]$SkipQuietDesktop,
    [switch]$SkipLongPaths,
    # Use this to keep drives mapped by an elevated process out of the
    # linked desktop session. See section 9b.
    [switch]$SkipLinkedConnections,
    [switch]$SkipIndexing,
    [switch]$HardenSshd,
    [switch]$Utf8,                     # Microsoft labels this option beta.
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script as administrator in the guest. The guest SSH session is already elevated.'
}

$changed = @()

# Use the same registry path to change and report linked drives.
$linkedPolicy = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'

function Set-RegValue($path, $name, $value, $type) {
    if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    $cur = (Get-ItemProperty -Path $path -Name $name -EA SilentlyContinue).$name
    if ($cur -eq $value) { return $false }
    New-ItemProperty -Path $path -Name $name -Value $value -PropertyType $type -Force | Out-Null
    return $true
}

# --- 1. Proxy settings ------------------------------------------------------
# In the test, curl read the environment, WinHTTP read netsh settings, and
# .NET and PowerShell read the user's WinINet setting. Set all three.
if (-not $VerifyOnly -and -not $SkipProxy) {
    $inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    if (Set-RegValue $inet 'ProxyServer' $Proxy 'String')     { $changed += 'WinINet server' }
    if (Set-RegValue $inet 'ProxyEnable' 1 'DWord')           { $changed += 'WinINet enable' }
    if (Set-RegValue $inet 'ProxyOverride' '<local>' 'String'){ $changed += 'WinINet bypass' }

    # Join the netsh output before matching it. With an array, -notmatch
    # returns the other lines and would cause an update on each run.
    if (((netsh winhttp show proxy) -join ' ') -notmatch [regex]::Escape($Proxy)) {
        netsh winhttp set proxy proxy-server="$Proxy" bypass-list="<local>" | Out-Null
        $changed += 'WinHTTP'
    }
    foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY') {
        if ([Environment]::GetEnvironmentVariable($v, 'Machine') -ne "http://$Proxy") {
            [Environment]::SetEnvironmentVariable($v, "http://$Proxy", 'Machine')
            $changed += $v
        }
    }
}

# --- 2. Windows Update ------------------------------------------------------
# Keep Windows from scheduling its own restart during a long build.
if (-not $VerifyOnly -and -not $SkipWindowsUpdate) {
    $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    if (Set-RegValue $au 'NoAutoUpdate' 1 'DWord')                  { $changed += 'NoAutoUpdate' }
    if (Set-RegValue $au 'NoAutoRebootWithLoggedOnUsers' 1 'DWord') { $changed += 'NoAutoReboot' }
    $wu = Get-Service wuauserv -EA SilentlyContinue
    if ($wu -and $wu.Status -eq 'Running') { Stop-Service wuauserv -Force; $changed += 'wuauserv stopped' }
}

# --- 3. Guest SMB server -----------------------------------------------------
# The Windows SMB client uses port 445 for the vault. Stop LanmanServer
# to free that guest port for the tunnel.
if (-not $VerifyOnly -and -not $SkipLanmanServer) {
    $srv = Get-Service LanmanServer -EA SilentlyContinue
    if ($srv) {
        if ($srv.Status -ne 'Stopped') { Stop-Service LanmanServer -Force; $changed += 'LanmanServer stopped' }
        if ((Get-Service LanmanServer).StartType -ne 'Disabled') {
            Set-Service LanmanServer -StartupType Disabled
            $changed += 'LanmanServer disabled'
        }
    }
}

# --- 4. Loopback adapter -----------------------------------------------------
# With no adapter, certutil gave ERROR_NOT_CONNECTED for each URL and
# CRYPT_E_REVOCATION_OFFLINE for the chain. The gateway saw no requests.
# A KM-TEST loopback adapter lets CryptoAPI try through the proxy.
# netcfg on Windows 11 cannot install this device. Use the same APIs as devcon.
$loopbackName = 'Microsoft KM-TEST Loopback Adapter'
if (-not $VerifyOnly -and -not $SkipLoopback) {
    $have = Get-NetAdapter -EA SilentlyContinue | Where-Object { $_.InterfaceDescription -eq $loopbackName }
    if (-not $have) {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class DevInst {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVINFO_DATA {
    public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  public static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="SetupDiCreateDeviceInfoW")]
  public static extern bool SetupDiCreateDeviceInfo(IntPtr set, string name, ref Guid cls, string desc,
    IntPtr hwnd, int flags, ref SP_DEVINFO_DATA data);
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="SetupDiSetDeviceRegistryPropertyW")]
  public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr set, ref SP_DEVINFO_DATA data,
    int prop, byte[] buf, int len);
  [DllImport("setupapi.dll", SetLastError=true)]
  public static extern bool SetupDiCallClassInstaller(int fn, IntPtr set, ref SP_DEVINFO_DATA data);
  [DllImport("newdev.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="UpdateDriverForPlugAndPlayDevicesW")]
  public static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr hwnd, string hwid, string inf,
    int flags, out bool reboot);
}
'@
        $cls = [Guid]'4d36e972-e325-11ce-bfc1-08002be10318'   # GUID_DEVCLASS_NET
        $set = [DevInst]::SetupDiCreateDeviceInfoList([ref]$cls, [IntPtr]::Zero)
        $dev = New-Object DevInst+SP_DEVINFO_DATA
        $dev.cbSize = [Runtime.InteropServices.Marshal]::SizeOf([type][DevInst+SP_DEVINFO_DATA])
        [void][DevInst]::SetupDiCreateDeviceInfo($set, 'NET', [ref]$cls, $null, [IntPtr]::Zero, 0x1, [ref]$dev)
        $hwid = [Text.Encoding]::Unicode.GetBytes("*MSLOOP" + [char]0 + [char]0)   # REG_MULTI_SZ
        [void][DevInst]::SetupDiSetDeviceRegistryProperty($set, [ref]$dev, 0x1, $hwid, $hwid.Length)
        [void][DevInst]::SetupDiCallClassInstaller(0x19, $set, [ref]$dev)          # DIF_REGISTERDEVICE
        $reboot = $false
        [void][DevInst]::UpdateDriverForPlugAndPlayDevices([IntPtr]::Zero, '*MSLOOP',
            "$env:windir\inf\netloop.inf", 0x1, [ref]$reboot)
        Start-Sleep -Seconds 3
        $changed += 'loopback adapter'
    }
}

# --- 5. Key-only SSH on request ---------------------------------------------
# Restart sshd from a one-time task after the current SSH session ends.
# Restarting it inside the session can interrupt the configuration change.
# The caller tests key access after the restart.
if (-not $VerifyOnly -and $HardenSshd) {
    $cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
    $txt = Get-Content $cfg -Raw
    if ($txt -notmatch '(?m)^\s*PasswordAuthentication\s+no\s*$') {
        Copy-Item $cfg "$cfg.draugr-backup" -Force
        if ($txt -match '(?m)^\s*#?\s*PasswordAuthentication\s+\w+\s*$') {
            $txt = $txt -replace '(?m)^\s*#?\s*PasswordAuthentication\s+\w+\s*$', 'PasswordAuthentication no'
        } else {
            $txt += "`r`nPasswordAuthentication no`r`n"
        }
        [IO.File]::WriteAllText($cfg, $txt, (New-Object Text.UTF8Encoding($false)))
        $when = (Get-Date).AddSeconds(20).ToString('HH:mm')
        schtasks /create /tn 'draugr-sshd-restart' /tr 'powershell -NoProfile -Command "Restart-Service sshd"' `
            /sc once /st $when /ru SYSTEM /rl HIGHEST /f | Out-Null
        $changed += 'sshd key-only (restart scheduled)'
    }
}

# --- 6. Temporary directories ------------------------------------------------
# Windows defaults to %LOCALAPPDATA%\Temp for the user and C:\Windows\TEMP
# for services. Use one visible path so you can clean it before freezing.
if (-not $VerifyOnly -and $TempDir) {
    if (-not (Test-Path $TempDir)) { New-Item -ItemType Directory -Force -Path $TempDir | Out-Null }
    foreach ($scope in 'User', 'Machine') {
        foreach ($v in 'TEMP', 'TMP') {
            if ([Environment]::GetEnvironmentVariable($v, $scope) -ne $TempDir) {
                [Environment]::SetEnvironmentVariable($v, $TempDir, $scope)
                $changed += "$v($scope)"
            }
        }
    }
}

# --- 7. Explorer ------------------------------------------------------------
# Show extensions so a screenshot distinguishes an installer from a text
# file. Hidden=1 shows hidden files. Hidden=2 hides them.
$adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
if (-not $VerifyOnly -and -not $SkipExplorer) {
    if (Set-RegValue $adv 'Hidden' 1 'DWord')          { $changed += 'show hidden' }
    if (Set-RegValue $adv 'ShowSuperHidden' 1 'DWord') { $changed += 'show system files' }
    if (Set-RegValue $adv 'HideFileExt' 0 'DWord')     { $changed += 'show extensions' }
    if ($CursorSize -gt 0) {
        # Make the pointer easier to see over VNC and in screenshots.
        if (Set-RegValue 'HKCU:\Control Panel\Cursors' 'CursorBaseSize' $CursorSize 'DWord') {
            $changed += "cursor $CursorSize"
        }
    }
}

# --- 8. Desktop behavior ----------------------------------------------------
if (-not $VerifyOnly -and -not $SkipQuietDesktop) {
    $desk = 'HKCU:\Control Panel\Desktop'
    # 2 selects "adjust for best performance", which turns off animations.
    if (Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' `
                     'VisualFXSetting' 2 'DWord')                    { $changed += 'visual effects' }
    if (Set-RegValue $desk 'MenuShowDelay' '0' 'String')             { $changed += 'menu delay' }
    if (Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' `
                     'EnableTransparency' 0 'DWord')                 { $changed += 'transparency' }
    # Keep the desktop visible while the agent works.
    if (Set-RegValue $desk 'ScreenSaveActive' '0' 'String')          { $changed += 'screen saver' }
    if (Set-RegValue $desk 'ScreenSaverIsSecure' '0' 'String')       { $changed += 'saver lock' }
    # Toasts can cover a button and take focus.
    if (Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' `
                     'ToastEnabled' 0 'DWord')                       { $changed += 'toasts' }
    # The Snap Assist overlay can catch the next click after a window moves.
    if (Set-RegValue $adv 'SnapAssist' 0 'DWord')                    { $changed += 'snap assist' }
    if (Set-RegValue $adv 'WindowArrangementActive' '0' 'String')    { $changed += 'window arranging' }
    # Setup prompts such as "Let's finish setting up your device" take focus.
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in 'SubscribedContent-310093Enabled', 'SubscribedContent-338389Enabled',
                   'SubscribedContent-338388Enabled', 'SystemPaneSuggestionsEnabled') {
        if (Set-RegValue $cdm $n 0 'DWord') { $changed += $n }
    }
    if (Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' `
                     'NoAutoRebootWithLoggedOnUsers' 1 'DWord') { $changed += 'no auto-reboot' }
}

# --- 8b. Time zone -----------------------------------------------------------
# Set-TimeZone changes the local time display. The hypervisor still sets
# UTC. Apply only outside -VerifyOnly.
if (-not $VerifyOnly -and $TimeZone) {
    $tzNow = (Get-TimeZone).Id
    if ($tzNow -ne $TimeZone) {
        # List valid IDs before applying one. The native error is
        # "The time zone ID was not found".
        if (Get-TimeZone -ListAvailable | Where-Object { $_.Id -eq $TimeZone }) {
            Set-TimeZone -Id $TimeZone
            $changed += "timezone $TimeZone"
        } else {
            # Print the error now. The report below initializes its own list
            # and checks the effective zone again.
            Write-Host "  Unknown time zone ID '$TimeZone'. Run Get-TimeZone -ListAvailable to see valid IDs." -ForegroundColor Yellow
        }
    }
}

# --- 9. Long paths -----------------------------------------------------------
# A deep Unreal tree can hit MAX_PATH and cause a later missing-file error.
if (-not $VerifyOnly -and -not $SkipLongPaths) {
    if (Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' `
                     'LongPathsEnabled' 1 'DWord') { $changed += 'long paths' }
}

# --- 9b. Linked drive mappings -----------------------------------------------
# An administrator has a filtered access token for Explorer and an elevated
# one. EnableLinkedConnections copies mapped drives to the linked token.
#
# The vault password file is readable only by SYSTEM and Administrators.
# mount-vault.ps1 runs elevated. Explorer and Epic Games Launcher need the
# mapping in the filtered token to see V:. A guest reboot made both tokens
# see the drive in a layer-1 test. vault-access.ps1 already reboots the guest
# before the vault is mounted.
#
# This setting lets a non-elevated process use a connection made by an
# elevated one. The vault credential gives read-only access to the vault
# and write access to scratch. If you want mappings to stay separate, pass
# -SkipLinkedConnections.
if (-not $VerifyOnly -and -not $SkipLinkedConnections) {
    if (Set-RegValue $linkedPolicy 'EnableLinkedConnections' 1 'DWord') {
        $changed += 'linked connections'
    }
}

# --- 10. Crash dialogs and indexing -----------------------------------------
if (-not $VerifyOnly) {
    # Hide the Windows Error Reporting dialog so it cannot block a run.
    # Windows still writes the report.
    if (Set-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' `
                     'DontShowUI' 1 'DWord') { $changed += 'WER dialog' }
    # The Program Compatibility Assistant can show a dialog after an install.
    if (Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' `
                     'DisablePCA' 1 'DWord') { $changed += 'PCA dialog' }
}
if (-not $VerifyOnly -and -not $SkipIndexing) {
    # Indexing an engine and assets can consume I/O across more than 100 GB.
    # The build uses ripgrep and fd directly.
    $ws = Get-Service WSearch -EA SilentlyContinue
    if ($ws) {
        if ($ws.Status -ne 'Stopped') { Stop-Service WSearch -Force; $changed += 'indexer stopped' }
        if ((Get-Service WSearch).StartType -ne 'Disabled') {
            Set-Service WSearch -StartupType Disabled; $changed += 'indexer disabled'
        }
    }
}

# --- 11. UTF-8 on request ----------------------------------------------------
# UTF-8 avoids UnicodeEncodeError from windows-mcp on a cp1252 console.
# Some older programs do not support it. If you set -Utf8, reboot to apply it.
if (-not $VerifyOnly -and $Utf8) {
    $nls = 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage'
    foreach ($n in 'ACP', 'OEMCP', 'MACCP') {
        if (Set-RegValue $nls $n '65001' 'String') { $changed += "$n=65001" }
    }
    Write-Host '  UTF-8 is set. Restart the guest to apply it.' -ForegroundColor Yellow
}

# --- Report the current settings --------------------------------------------
Write-Host ''
Write-Host '--- guest base ---'
$bad = @()

$inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$p = Get-ItemProperty $inet -EA SilentlyContinue
Write-Host ("  WinINet       {0} (enabled={1}, bypass={2})" -f $p.ProxyServer, $p.ProxyEnable, $p.ProxyOverride)
if ($p.ProxyServer -ne $Proxy -or $p.ProxyEnable -ne 1) { $bad += 'WinINet' }

$wh = (netsh winhttp show proxy) -join ' '
if ($wh -match [regex]::Escape($Proxy)) { Write-Host "  WinHTTP       $Proxy" }
else { Write-Host "  WinHTTP       NOT SET" -ForegroundColor Red; $bad += 'WinHTTP' }

foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY') {
    $val = [Environment]::GetEnvironmentVariable($v, 'Machine')
    if ($val) { Write-Host ("  {0,-13} {1}" -f $v, $val) }
    else { Write-Host ("  {0,-13} NOT SET" -f $v) -ForegroundColor Red; $bad += $v }
}

$au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -EA SilentlyContinue
if ($au.NoAutoUpdate -eq 1) { Write-Host '  Windows Update is off' }
else { Write-Host '  Windows Update is still automatic' -ForegroundColor Yellow }

$srv = Get-Service LanmanServer -EA SilentlyContinue
if ($srv) { Write-Host "  LanmanServer  $($srv.Status)/$((Get-Service LanmanServer).StartType)" }

$ad = Get-NetAdapter -EA SilentlyContinue | Where-Object { $_.InterfaceDescription -eq $loopbackName }
if ($ad) { Write-Host "  loopback      $($ad.Name) ($($ad.Status))" }
else { Write-Host '  loopback      missing. Certificate revocation checks can fail.' -ForegroundColor Red; $bad += 'loopback' }

# The local NCSI route is expected. Recognize it by its next-hop address,
# permanent neighbor state, and configured MAC. An unexpected default
# route can allow traffic outside the gateway. Use the same test as
# write-manifest.ps1 so both reports agree.
$route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -EA SilentlyContinue | Select-Object -First 1
if (-not $route) {
    Write-Host '  no default route'
} else {
    $nb = Get-NetNeighbor -IPAddress $route.NextHop -EA SilentlyContinue | Select-Object -First 1
    # -replace removes the separator, so that 02-00-.. and 02:00:.. are equal.
    # In PowerShell, -eq on strings ignores case, and a MAC needs that.
    $isFiction = ($route.NextHop -eq $NcsiGateway -and $null -ne $nb -and $nb.State -eq 'Permanent' -and
                  ($nb.LinkLayerAddress -replace '[:-]', '') -eq ($NcsiGatewayMac -replace '[:-]', ''))
    if ($isFiction) {
        Write-Host "  default route via $($route.NextHop) matches the local NCSI setup"
    } else {
        Write-Host "  unexpected default route via $($route.NextHop). The guest can have network access outside the gateway." -ForegroundColor Red
        $bad += 'route'
    }
}

$sshd = Get-Content (Join-Path $env:ProgramData 'ssh\sshd_config') -EA SilentlyContinue
if ($sshd -match '(?m)^\s*PasswordAuthentication\s+no') { Write-Host '  sshd          key-only' }
else { Write-Host '  sshd          password authentication is still allowed. To disable it, use -HardenSshd.' }

# --- Desktop and build settings ---------------------------------------------
# PowerShell reserves R as an alias for Invoke-History. Use Get-Reg and
# return one value even if the setting is absent, so formatting keeps all
# of its arguments.
function Get-Reg([string]$p, [string]$n) {
    $v = (Get-ItemProperty -Path $p -Name $n -EA SilentlyContinue).$n
    if ($null -eq $v -or "$v" -eq '') { return '(not set)' }
    return "$v"
}
function Show([string]$label, [string]$now, [string]$want) {
    if ($now -eq $want) { Write-Host ("  {0,-13} {1}" -f $label, $now) }
    else {
        Write-Host ("  {0,-13} {1}  (expected {2})" -f $label, $now, $want) -ForegroundColor Yellow
        $script:soft += $label
    }
}
$script:soft = @()
$adv  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$desk = 'HKCU:\Control Panel\Desktop'
Show 'TEMP'          "$([Environment]::GetEnvironmentVariable('TEMP','Machine'))" $TempDir
Show 'hidden files'  (Get-Reg $adv 'Hidden') '1'
Show 'extensions'    (Get-Reg $adv 'HideFileExt') '0'
Show 'cursor'        (Get-Reg 'HKCU:\Control Panel\Cursors' 'CursorBaseSize') "$CursorSize"
Show 'animations'    (Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting') '2'
Show 'menu delay'    (Get-Reg $desk 'MenuShowDelay') '0'
Show 'screen saver'  (Get-Reg $desk 'ScreenSaveActive') '0'
Show 'toasts'        (Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' 'ToastEnabled') '0'
Show 'long paths'    (Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled') '1'
Show 'linked drives' (Get-Reg $linkedPolicy 'EnableLinkedConnections') '1'
Show 'WER dialog'    (Get-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' 'DontShowUI') '1'
$ws = Get-Service WSearch -EA SilentlyContinue
Show 'indexer'       $(if ($ws) { "$($ws.Status)/$((Get-Service WSearch).StartType)" } else { 'absent' }) 'Stopped/Disabled'
Show 'codepage'      (Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' 'ACP') $(if ($Utf8) { '65001' } else { (Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' 'ACP') })
# Show UTC and the time zone offset so the reader can compare both with
# the host. A wrong UTC clock can cause TLS failures.
Show 'timezone'      ("{0} (UTC{1})" -f (Get-TimeZone).Id, (Get-TimeZone).BaseUtcOffset) `
                     $(if ($TimeZone) { "$TimeZone (UTC$((Get-TimeZone -Id $TimeZone -EA SilentlyContinue).BaseUtcOffset))" } else { ("{0} (UTC{1})" -f (Get-TimeZone).Id, (Get-TimeZone).BaseUtcOffset) })
Show 'clock (UTC)'   ((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) ((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))

Write-Host ''
if ($changed.Count) { Write-Host "changed: $($changed -join ', ')" } else { Write-Host 'No settings changed.' }
# Some desktop changes wait for the next sign-in. Report these as warnings.
# A missing base requirement makes the command fail.
if ($script:soft.Count) { Write-Host "settings that differ from the expected values: $($script:soft -join ', ')" -ForegroundColor Yellow }
if ($bad.Count) { Write-Host "required base settings are missing: $($bad -join ', ')" -ForegroundColor Red; exit 1 }
Write-Host 'The guest has the required base settings.' -ForegroundColor Green
