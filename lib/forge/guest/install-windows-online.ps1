# Configure the Windows sign-in stack to work through the guest proxy.
#
# Run in the guest as administrator. SSH already gives an elevated session.
# Use -VerifyOnly to read the state. Use -Remove to undo the setup.
#
# The guest has no external route (NetworkMode=0). Programs such as curl,
# MSYS2, Visual Studio 2017 and 2019, and Epic Games Launcher can make HTTP
# requests through the proxy at 127.0.0.1:3128. Visual Studio 2022 uses the
# Windows sign-in stack, which also needs these conditions:
#
# 1. Windows must report online before the broker tries to sign in (0x800713AB).
# 2. Connectivity probes must use the interface that Windows evaluates.
# 3. That interface needs a default route.
# 4. Windows needs a resolved neighbor for that route.
# 5. The broker AppContainer needs permission to reach loopback (0x80190001).
# 6. Device-wide sign-in must use IPv4 because IPv6 has no route (0x800704cf).
#
# Tests after each step gave 000 for a direct connection to 1.1.1.1.
# The proxy still returned 403 for a host outside the kit allowlist. The
# route lets Windows detect connectivity while traffic remains on the proxy.
# Windows can resume Store, Update, telemetry, and SmartScreen requests when
# its status changes to online. Blocked requests appear in dr-policy --denied.
# A direct connection can take about 21 seconds to fail after the change,
# instead of failing at once.
#
# Apply these changes in layer-0 before you freeze the base. Child disks
# inherit the configuration.
#
#   powershell -ExecutionPolicy Bypass -File .\install-windows-online.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-windows-online.ps1 -VerifyOnly
#   powershell -ExecutionPolicy Bypass -File .\install-windows-online.ps1 -Remove
param(
    [string]$InterfaceAlias = 'Ethernet',   # the KM-TEST loopback adapter of install-guest-base
    # Use a private range outside the AppSandbox NAT ranges 192.168.42.x
    # and 192.168.142.x.
    [string]$Address        = '192.168.63.2',
    [int]   $PrefixLength   = 24,
    [string]$Gateway        = '192.168.63.1',
    # Use a local MAC address so Windows stops looking for the next hop.
    [string]$GatewayMac     = '02-00-00-00-63-01',
    [int]   $Port           = 80,           # NCSI sends the web probe to port 80.
    [string]$Dir            = "$env:ProgramData\draugr-ncsi",
    [string]$TaskName       = 'draugr-ncsi-responder',
    [switch]$KeepIPv6,                      # Keep IPv6 bound. Device-wide sign-in then fails.
    [switch]$VerifyOnly,
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Say($m)  { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
# Exit 0 when Windows reports IPv4=Internet and WinRT InternetAccess.
# Exit 2 if a precondition fails. Exit 4 if the pair does not appear in time.
function Note($m) { Write-Host "  $m" }
function Warn($m) { Write-Host "  $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  $m" -ForegroundColor Red }

$hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
$marker    = '# draugr-ncsi'
$script    = Join-Path $Dir 'ncsi-responder.ps1'

# Windows needs a loopback exemption for each AppContainer that uses the
# local proxy. AccountsControl supplies the dialog. The other entries are
# the broker and sign-in host.
$containers = @(
    'Microsoft.AccountsControl_cw5n1h2txyewy'
    'Microsoft.AAD.BrokerPlugin_cw5n1h2txyewy'
    'Microsoft.Windows.CloudExperienceHost_cw5n1h2txyewy'
)

# Read the active Network Connectivity Status Indicator (NCSI) probes from
# the registry so the responder uses the values for this image.
$ncsiKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'
function Get-Ncsi($name, $default) {
    $v = (Get-ItemProperty $ncsiKey -Name $name -ErrorAction SilentlyContinue).$name
    if ($null -eq $v -or "$v" -eq '') { return $default }
    return "$v"
}
$webHost    = Get-Ncsi ActiveWebProbeHost    'www.msftconnecttest.com'
$webPath    = Get-Ncsi ActiveWebProbePath    'connecttest.txt'
$webContent = Get-Ncsi ActiveWebProbeContent 'Microsoft Connect Test'
$dnsHost    = Get-Ncsi ActiveDnsProbeHost    'dns.msftncsi.com'
$dnsAddr    = Get-Ncsi ActiveDnsProbeContent '131.107.255.255'
$probeUrl   = "http://$webHost/$webPath"

# Read the probe response directly, as NCSI does. In PowerShell 5.1,
# Invoke-WebRequest -Proxy $null still uses the system proxy. The proxy
# can return 500 even when the local listener is running.
function Get-ProbeBody($url) {
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Proxy = $null
        $req.Timeout = 5000
        $resp = $req.GetResponse()
        $txt = (New-Object System.IO.StreamReader($resp.GetResponseStream())).ReadToEnd()
        $resp.Close()
        return $txt
    } catch { return $null }
}

# Run CheckNetIsolation through cmd.exe. PowerShell can change -n=value.
# Calling it directly returned "Error: Invalid Parameters" in the test.
function Get-Exempt {
    # Capture stderr for the report. Windows PowerShell can turn redirected
    # native stderr into a terminating error under Stop. See docs/FORGE.md.
    $eapWas = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & cmd.exe /c 'CheckNetIsolation LoopbackExempt -s' 2>&1 | Out-String }
    finally { $ErrorActionPreference = $eapWas }
    return @([regex]::Matches($out, 'Name:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
}
function Add-Exempt($name) {
    & cmd.exe /c "CheckNetIsolation LoopbackExempt -a -n=$name" | Out-Null
}
function Remove-Exempt($name) {
    & cmd.exe /c "CheckNetIsolation LoopbackExempt -d -n=$name" | Out-Null
}

# ----------------------------------------------------------------------------- -Remove
if ($Remove) {
    Say 'Remove sign-in configuration'
    foreach ($c in $containers) { if ((Get-Exempt) -contains $c) { Remove-Exempt $c; Note "removed loopback exemption for $c" } }
    if (-not $KeepIPv6) {
        Enable-NetAdapterBinding -Name $InterfaceAlias -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
        Note 'enabled IPv6 again'
    }
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Note "removed scheduled task $TaskName"
    }
    Get-NetNeighbor -IPAddress $Gateway -ErrorAction SilentlyContinue |
        Remove-NetNeighbor -Confirm:$false -ErrorAction SilentlyContinue
    Set-DnsClientServerAddress -InterfaceAlias $InterfaceAlias -ResetServerAddress -ErrorAction SilentlyContinue
    Set-NetIPInterface -InterfaceAlias $InterfaceAlias -AddressFamily IPv4 -Dhcp Enabled -ErrorAction SilentlyContinue
    Note 'restored DHCP and cleared the neighbor and DNS settings'
    $kept = @(Get-Content $hostsFile | Where-Object { $_ -notmatch [regex]::Escape($marker) })
    Set-Content -Path $hostsFile -Value $kept -Encoding ASCII
    if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force }
    Note 'removed the hosts entries and responder'
    ipconfig /flushdns | Out-Null
    Restart-Service NlaSvc -Force -ErrorAction SilentlyContinue
    return
}

# --------------------------------------------------------------------- 1. preconditions
Say 'Check the adapter and port'
if (-not (Get-NetAdapter -Name $InterfaceAlias -ErrorAction SilentlyContinue)) {
    Fail "Adapter '$InterfaceAlias' is missing."
    Fail 'Run install-guest-base.ps1 to add the KM-TEST loopback adapter.'
    exit 2
}
$portAnswers = $false
$owner = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($owner) {
    # HttpListener binds through http.sys. The socket owner can be System
    # (PID 4) without a command line. Test the response to identify the listener.
    if ((Get-ProbeBody $probeUrl) -eq $webContent) { $portAnswers = $true; Note "port $Port already answers correctly" }
    else {
        Fail "Processes $(($owner.OwningProcess | Sort-Object -Unique) -join ', ') use port $Port. The probe failed."
        Fail 'Free the port before you continue. NCSI requires it.'
        exit 2
    }
} else { Note "port $Port is free" }
Note "web probe at $probeUrl expects '$webContent'"
Note "DNS probe for $dnsHost expects $dnsAddr"

# ------------------------------------------------------------------------ 2. addressing
# Without DHCP, Windows assigns a link-local address and no default route.
# NCSI then reports NoTraffic. In tests, adding an address and route still
# left the neighbor Unreachable because no gateway answered ARP. Use a
# permanent neighbor entry for the local route.
Say 'Set the local address'
$have = Get-NetIPAddress -InterfaceAlias $InterfaceAlias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq $Address -and $_.PrefixOrigin -eq 'Manual' }
$route = Get-NetRoute -InterfaceAlias $InterfaceAlias -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
         Where-Object { $_.NextHop -eq $Gateway }
$neigh = Get-NetNeighbor -IPAddress $Gateway -ErrorAction SilentlyContinue |
         Where-Object { $_.State -eq 'Permanent' }
if ($have -and $route -and $neigh) { Note "$Address/$PrefixLength already uses $Gateway with a permanent neighbor." }
elseif ($VerifyOnly) {
    Warn ("Missing settings:{0}{1}{2}" -f $(if (-not $have) { ' address' }), $(if (-not $route) { ' route' }), $(if (-not $neigh) { ' neighbor' }))
} else {
    Set-NetIPInterface -InterfaceAlias $InterfaceAlias -AddressFamily IPv4 -Dhcp Disabled
    Get-NetIPAddress -InterfaceAlias $InterfaceAlias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceAlias $InterfaceAlias -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceAlias $InterfaceAlias -IPAddress $Address -PrefixLength $PrefixLength `
        -DefaultGateway $Gateway | Out-Null
    Get-NetNeighbor -IPAddress $Gateway -ErrorAction SilentlyContinue | Remove-NetNeighbor -Confirm:$false -ErrorAction SilentlyContinue
    New-NetNeighbor -InterfaceAlias $InterfaceAlias -IPAddress $Gateway -LinkLayerAddress $GatewayMac -State Permanent | Out-Null
    # Use local DNS so a lookup fails fast. The proxy handles CONNECT by
    # hostname.
    Set-DnsClientServerAddress -InterfaceAlias $InterfaceAlias -ServerAddresses 127.0.0.1
    Note "$Address/$PrefixLength, default via $Gateway, permanent neighbor $GatewayMac, DNS 127.0.0.1"
}

# ------------------------------------------------------------------------------ 3. IPv6
# The sign-in stack prefers IPv6. With only a link-local IPv6 address, it
# fails with ERROR_NETWORK_UNREACHABLE (0x800704cf). In the test, Visual
# Studio 2022 stayed signed in after removing the IPv6 binding.
Say 'IPv6'
$v6 = Get-NetAdapterBinding -Name $InterfaceAlias -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
if ($KeepIPv6) { Warn '-KeepIPv6 leaves IPv6 enabled. Device-wide sign-in fails with 0x800704cf.' }
elseif (-not $v6) { Warn 'could not find the ms_tcpip6 binding' }
elseif (-not $v6.Enabled) { Note 'IPv6 is already unbound' }
elseif ($VerifyOnly) { Warn 'IPv6 is still bound through ms_tcpip6' }
else { Disable-NetAdapterBinding -Name $InterfaceAlias -ComponentID ms_tcpip6; Note 'unbound ms_tcpip6' }

# ------------------------------------------------------------------------- 4. hosts file
# NCSI evaluates each interface. Point the probe hostname to the adapter's
# address. A test with 127.0.0.1 gave the right response but still reported
# NoTraffic on the adapter. The listener binds all local addresses.
Say 'Update the hosts file'
$wanted = @("$Address`t$webHost`t$marker", "$dnsAddr`t$dnsHost`t$marker")
$current = @(Get-Content $hostsFile -ErrorAction SilentlyContinue)
$missing = @($wanted | Where-Object { $current -notcontains $_ })
if ($missing.Count -eq 0) { Note 'already present' }
elseif ($VerifyOnly) { Warn "missing hosts entries: $($missing.Count)" }
else {
    $kept = @($current | Where-Object { $_ -notmatch [regex]::Escape($marker) })
    Set-Content -Path $hostsFile -Value ($kept + $wanted) -Encoding ASCII
    $wanted | ForEach-Object { Note "+ $_" }
}

# --------------------------------------------------------------------------- 5. responder
# Answer every probe path. Windows has used /ncsi.txt and /connecttest.txt.
# A 404 or a timeout makes NCSI report no internet access. A redirect makes
# it report a captive portal and show a network sign-in prompt.
Say 'responder'
$body = @"
`$ErrorActionPreference = 'Stop'
`$listener = New-Object System.Net.HttpListener
`$listener.Prefixes.Add('http://+:$Port/')
`$listener.Start()
`$bytes = [System.Text.Encoding]::ASCII.GetBytes('$webContent')
while (`$listener.IsListening) {
    try {
        `$ctx = `$listener.GetContext()
        `$ctx.Response.StatusCode = 200
        `$ctx.Response.ContentType = 'text/plain'
        `$ctx.Response.ContentLength64 = `$bytes.Length
        `$ctx.Response.Headers.Add('Cache-Control', 'no-cache')
        `$ctx.Response.OutputStream.Write(`$bytes, 0, `$bytes.Length)
        `$ctx.Response.Close()
    } catch { Start-Sleep -Milliseconds 200 }
}
"@
if ($VerifyOnly) { if (Test-Path $script) { Note "$script present" } else { Warn "$script is missing" } }
else {
    if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
    Set-Content -Path $script -Value $body -Encoding UTF8
    Note "wrote $script"
}

Say 'startup task'
$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($VerifyOnly) {
    if ($existing) { Note "task $TaskName registered ($($existing.State))" } else { Warn "scheduled task $TaskName is missing" }
} else {
    # Run as SYSTEM to bind the listener. Start at boot so the probe can
    # answer before the first desktop sign-in.
    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
                   -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                   -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Principal $principal -Settings $settings -Force | Out-Null
    Note "registered $TaskName (at startup, SYSTEM)"
    if (-not $portAnswers) { Start-ScheduledTask -TaskName $TaskName; Note 'started the scheduled task' }
}

# ------------------------------------------------------------- 6. AppContainer exemptions
Say 'loopback exemptions'
$have = Get-Exempt
foreach ($c in $containers) {
    if ($have -contains $c) { Note "loopback exemption already exists for $c" }
    elseif ($VerifyOnly)    { Warn "missing loopback exemption for $c" }
    else                    { Add-Exempt $c; Note "added a loopback exemption for $c" }
}

# ---------------------------------------------------------------------------- 7. verdict
Say 'result'
if (-not $VerifyOnly) {
    Start-Sleep -Seconds 2
    ipconfig /flushdns | Out-Null
    # Restart NlaSvc to refresh the cached probe result.
    Restart-Service NlaSvc -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 10
}
$txt = Get-ProbeBody $probeUrl
if ($txt -eq $webContent)  { Note "web probe answers correctly: '$txt'" }
elseif ($null -eq $txt)    { Warn 'the web probe did not answer' }
else                       { Warn "the web probe returned '$txt'. NCSI expects '$webContent'." }
try {
    $r = @(Resolve-DnsName $dnsHost -ErrorAction Stop | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
    if ($r -contains $dnsAddr) { Note "DNS probe resolves to $($r -join ', ') as required" }
    else { Warn "DNS probe resolves to $($r -join ', '). NCSI expects $dnsAddr" }
} catch { Warn "the DNS probe failed: $($_.Exception.Message)" }
# Wait for both reports. In a test, a six-minute-old guest reported
# IPv4=NoTraffic and LocalAccess right after setup. It changed to
# IPv4=Internet and InternetAccess eight minutes later without another edit.
# NLA updates its result on its own schedule. Poll once a second for up to
# 90 seconds and return early when both reports match.
function Get-OnlinePair {
    $p4 = (Get-NetConnectionProfile -EA SilentlyContinue | Select-Object -First 1).IPv4Connectivity
    $lvl = try {
        [Windows.Networking.Connectivity.NetworkInformation, Windows, ContentType=WindowsRuntime]::GetInternetConnectionProfile().GetNetworkConnectivityLevel()
    } catch { $null }
    [pscustomobject]@{ IPv4 = "$p4"; Level = "$lvl" }
}
$pair = $null
$waited = 0
foreach ($i in 1..90) {
    $pair = Get-OnlinePair
    if ($pair.IPv4 -eq 'Internet' -and $pair.Level -eq 'InternetAccess') { break }
    Start-Sleep -Seconds 1
    $waited = $i
}
Get-NetConnectionProfile -ErrorAction SilentlyContinue | ForEach-Object {
    Note ("profile: {0}  IPv4={1}  IPv6={2}" -f $_.Name, $_.IPv4Connectivity, $_.IPv6Connectivity)
}
Note ("WinRT connectivity level: {0}" -f $(if ($pair.Level) { $pair.Level } else { 'unavailable' }))
Note ''
# The sign-in broker needs both reports to show Internet access.
if ($pair.IPv4 -eq 'Internet' -and $pair.Level -eq 'InternetAccess') {
    if ($waited) { Note "Windows reported both states after ${waited}s." }
    Note 'Windows reports IPv4=Internet and WinRT InternetAccess. The guest still uses the proxy.'
} else {
    Fail "Windows still reports limited connectivity after ${waited}s: IPv4=$($pair.IPv4), WinRT=$($pair.Level)."
    Fail '  Expected IPv4=Internet and WinRT InternetAccess.'
    Fail '  Microsoft or Epic sign-in can fail until Windows reports both states.'
    Fail '  Windows can take more time to update its status.'
    Fail '  Run this script again, or restart the guest before you run it again.'
    exit 4
}
