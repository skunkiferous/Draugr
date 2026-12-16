# Report the state of the Forge without changing it.
# bin/dr-forge runs this script on Windows. The AppSandbox API and guest
# SSH relay listen on Windows loopback. WSL loopback is a different address.
#
# dr-forge uses powershell.exe -File to preserve arguments across Bash,
# WSL, and PowerShell. Output uses one key=value line per fact. Omit a
# fact if the probe did not run. Use an empty value if the probe ran
# and found nothing.
#
# Test whether the connection works. A process or listening port can
# exist even when the guest does not respond. -Deep uses SSH to test
# the guest and ask whether it can fetch a page through the proxy.
# Without -Deep, the script runs the host-side checks.
param(
    [Parameter(Position = 0)][string]$Vm = '',
    [switch]$Deep,
    [string]$AdminKey = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    [int]$TimeoutSec = 15
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Load banner.ps1 and ports.ps1 after param. PowerShell can leave
# $PSScriptRoot empty while it evaluates parameters. See lib/forge/init.ps1.
. (Join-Path $PSScriptRoot 'banner.ps1')
. (Join-Path $PSScriptRoot 'ports.ps1')

# Write each field as key=value. Bash splits at the first equals sign.
# Format-ProbeField removes unsafe characters from every value,
# including text from a service listening on the pinned SSH port.
function Emit([string]$k, $v) { Write-Output ("{0}={1}" -f $k, (Format-ProbeField $v)) }

Emit 'vm' $Vm

# --- link 1: the AppSandbox daemon -------------------------------------------------------
# A host.json file can remain after a crash. Ask the daemon whether it responds.
$hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
$daemon = $null
if (Test-Path $hostJson) {
    try {
        $h = Get-Content $hostJson -Raw | ConvertFrom-Json
        $v = Invoke-RestMethod -Uri "$($h.endpoint)/v1/version" -TimeoutSec 5 `
                -Headers @{ Authorization = "Bearer $($h.token)" }
        $daemon = $h
        Emit 'daemon' 'up'
        Emit 'daemon_version' "$($v.product) $($v.version)"
        Emit 'daemon_endpoint' $h.endpoint
    } catch {
        Emit 'daemon' 'stale'   # host.json exists and the request failed
    }
} else {
    Emit 'daemon' 'down'
}

function Asb([string]$Path) {
    Invoke-RestMethod -Uri "$($daemon.endpoint)/v1$Path" -TimeoutSec $TimeoutSec `
        -Headers @{ Authorization = "Bearer $($daemon.token)" }
}

# --- link 2: the VM ----------------------------------------------------------------------
# agentOnline reports whether the AppSandbox guest agent is ready.
# Test the guest SSH server separately.
$st = $null
if ($daemon -and $Vm) {
    # Ask for the VM list first. A successful list can show that a VM name
    # is absent. A failed request tells us nothing about registration.
    $known = $null
    try { $known = @((Asb '/vms').vms | ForEach-Object { $_.name }) } catch { }
    if ($null -ne $known) { Emit 'vms_known' ($known -join ' ') }
    try {
        $st = Asb "/vms/$Vm"
        Emit 'vm_state' $st.state
        Emit 'vm_running' $(if ($st.running) { 'yes' } else { 'no' })
        Emit 'vm_agent' $(if ($st.agentOnline) { 'yes' } else { 'no' })
        Emit 'vm_gpu' $st.gpuMode
        Emit 'vm_network' $st.networkMode
    } catch {
        # adopt and drop can remove a VM registration. Report unregistered
        # only if the VM list succeeded and did not include this name.
        # If the lookup and list both fail, report unknown.
        if (($null -ne $known) -and ($known -notcontains $Vm)) { Emit 'vm_state' 'unregistered' }
        else { Emit 'vm_state' 'unknown' }
    }
}

# --- link 3: ssh into the guest ----------------------------------------------------------
# Read the current port. In tests, vms.cfg listed 57351 while the guest
# used 54501. The API later moved from 57351 to 57589 with sshState=2.
# A guest command tests whether the current relay works.
$sshPort = 0
if ($daemon -and $Vm -and $st -and $st.running) {
    try {
        $si = Asb "/vms/$Vm/sshInfo"
        if ($si.port) { $sshPort = [int]$si.port; Emit 'ssh_port' $sshPort }
        if ($si.user) { Emit 'ssh_user' $si.user }
        $listening = [bool](Get-NetTCPConnection -LocalPort $sshPort -State Listen -EA SilentlyContinue)
        Emit 'ssh_listening' $(if ($listening) { 'yes' } else { 'no' })
    } catch { }
}

# --- Ports on the Windows host --------------------------------------------------------
# The gateway publishes the proxy port. It publishes the vault port only
# when configured to share a vault. dr-forge doctor uses the proxy port
# for its gateway verdict.
#
# The tunnel supervisor binds the UIA, UE and SSH ports with -L.
# dr-sync, dr-send, dr-merge, and dr-data use the SSH port. It is pinned
# so the mound can use one network rule.
# The -R forwards listen inside the guest. The proxy request below
# tests whether one of these forwards works.
#
# The fact NAMES carry no port number. A number in a fact name is a second
# definition that bin/dr-forge would have to repeat to read the answer, and
# the two would then have to be renumbered together.
$portUp = @{}
foreach ($f in @(
        @{ Key = 'proxy'; Port = $DrForgeProxyPort },
        @{ Key = 'vault'; Port = $DrForgeVaultPort },
        @{ Key = 'uia';   Port = $DrForgeUiaPort },
        @{ Key = 'ue';    Port = $DrForgeUePort },
        @{ Key = 'ssh';   Port = $DrForgeSshPort })) {
    $up = [bool](Get-NetTCPConnection -LocalPort $f.Port -State Listen -EA SilentlyContinue)
    $portUp[$f.Key] = $up
    Emit "port_$($f.Key)" $(if ($up) { 'up' } else { 'down' })
}

# Read the banner on the pinned SSH port. The listener on the host can stay
# open after the service at the far end goes away. An SSH server
# sends its version before the client sends data. The probe reads
# that line without signing in and then closes the socket.
#
# Give the loopback connection two seconds and the full read another
# two seconds. ReceiveTimeout limits one read. Read-BannerLine also
# limits the total wait and the bytes read, so a peer that sends one
# byte at a time cannot keep the report open.
#
# Report a complete banner that starts with SSH- as SSH. Use other:
# for a different reply or a message that exceeds a limit.
# If no data arrives, report silent.
if ($portUp['ssh']) {
    $banner = ''
    $why = 'silent'
    $cli = $null
    try {
        $cli = New-Object Net.Sockets.TcpClient
        $iar = $cli.BeginConnect('127.0.0.1', $DrForgeSshPort, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne(2000)) {
            $cli.EndConnect($iar)
            $cli.ReceiveTimeout = 2000
            $r = Read-BannerLine $cli.GetStream() 2000 255
            $banner = $r.text
            $why = $r.why
        }
    } catch { $banner = ''; $why = 'error' }
    if ($cli) { $cli.Close() }
    if ($why -eq 'timeout' -or $why -eq 'toolong') {
        Emit 'port_ssh_far' "other: did not receive a complete line ($why)"
    }
    elseif ($banner -match '^SSH-') { Emit 'port_ssh_far' $banner }
    elseif ($banner) { Emit 'port_ssh_far' "other: $banner" }
    else { Emit 'port_ssh_far' 'silent' }
}

# Report the VM name from the registered task. An old task can
# still point to a prior layer and wait for that VM.
$task = Get-ScheduledTask -TaskName 'Draugr forge tunnel' -EA SilentlyContinue
if ($task) {
    $arg = ($task.Actions | Select-Object -First 1).Arguments
    Emit 'tunnel_task' $task.State
    if ($arg -match '-Vm\s+(\S+)') { Emit 'tunnel_vm' $Matches[1] }
} else {
    Emit 'tunnel_task' 'absent'
}

# Report the registered task, the live forward, and the supervisor
# claim separately. In a test, the task named layer-2-ue426 while the
# supervisor forwarded traffic for ue-427-test and guest egress worked.
#
# The ssh.exe process holds the port. Its parent is the supervisor,
# which names the VM. fwd_vm describes the live forward. sup_vm
# describes the claim, even while the supervisor waits to reconnect
# and holds no ports. See docs/FORGE.md.
$supClaim = Join-Path $env:LOCALAPPDATA 'Draugr\forge-tunnel.claim'
if (Test-Path $supClaim) {
    $scl = @(Get-Content $supClaim -ErrorAction SilentlyContinue)
    if ($scl.Count -ge 2) {
        $scPid = 0
        if ([int]::TryParse($scl[0].Trim(), [ref]$scPid)) {
            # Match a running PowerShell process before reading the claim.
            # Windows can reuse a process ID. tunnel.ps1 uses the same check.
            $scp = Get-Process -Id $scPid -ErrorAction SilentlyContinue
            if ($scp -and @('powershell', 'pwsh') -contains $scp.ProcessName) {
                Emit 'sup_pid' $scPid
                Emit 'sup_vm' $scl[1].Trim()
            }
        }
    }
}

$fwd = Get-NetTCPConnection -LocalPort $DrForgeUiaPort -State Listen -EA SilentlyContinue | Select-Object -First 1
if ($fwd) {
    Emit 'fwd_pid' $fwd.OwningProcess
    $owner = Get-CimInstance Win32_Process -Filter "ProcessId=$($fwd.OwningProcess)" -EA SilentlyContinue
    if ($owner) {
        Emit 'fwd_proc' $owner.Name
        $sup = Get-CimInstance Win32_Process -Filter "ProcessId=$($owner.ParentProcessId)" -EA SilentlyContinue
        # Use the parent's command line if the query can read it.
        # A logon task in session 0 can hide that command line from
        # the interactive user.
        if ($sup -and $sup.CommandLine -match '-Vm\s+"?([^\s"]+)') { Emit 'fwd_vm' $Matches[1] }
        elseif ($sup) {
            # Use the claim file if the command line is unavailable.
            # After one reboot, the command line was empty while the
            # guest probes showed that the tunnel worked.
            #
            # Match the claim's process ID to the parent of the listener.
            # A claim from an old supervisor cannot identify this forward.
            $claim = Join-Path $env:LOCALAPPDATA 'Draugr\forge-tunnel.claim'
            $named = ''
            if (Test-Path $claim) {
                $cl = @(Get-Content $claim -ErrorAction SilentlyContinue)
                if ($cl.Count -ge 2 -and ([int]($cl[0].Trim())) -eq $sup.ProcessId) { $named = $cl[1].Trim() }
            }
            if ($named) { Emit 'fwd_vm' $named; Emit 'fwd_vm_from' 'claim' }
            else { Emit 'fwd_vm' 'unreadable' }
        }
    }
}

# Try to open the existing Global mutex, a lock for the supervisor.
# A test got "Access to the path is denied" for
# 'Global\Draugr.forge.tunnel' from an interactive session while a logon
# task in session 0 held it. The default access list permits the logon
# SID, which identifies that session. The supervisor could interpret the
# denial as an unavailable guard and start. In that case two listeners
# shared forwards through SO_REUSEADDR.
#
# An access denial shows that a supervisor holds the mutex in another
# session. This probe opens the mutex without creating or acquiring it.
try {
    $m = [Threading.Mutex]::OpenExisting('Global\Draugr.forge.tunnel')
    $m.Dispose()
    Emit 'tunnel_mutex' 'visible'
} catch {
    # PowerShell wraps a .NET static method error in
    # MethodInvocationException. Read the inner exception to identify
    # UnauthorizedAccessException.
    $e = $_.Exception
    if ($e.InnerException) { $e = $e.InnerException }
    if ($e -is [UnauthorizedAccessException]) { Emit 'tunnel_mutex' 'other-session' }
    else { Emit 'tunnel_mutex' 'absent' }
}

# --- Checks inside the guest ---------------------------------------------------------
# Run these SSH checks only when the caller asks for -Deep.
if ($Deep -and $sshPort -and (Test-Path $AdminKey)) {
    $user = if ($si -and $si.user) { $si.user } else { 'forge' }
    $sshArgs = @('-n', '-i', $AdminKey, '-p', $sshPort, '-o', 'IdentitiesOnly=yes',
                 '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new',
                 # Store the host key under the VM name so the relay port
                 # can change. See docs/FORGE.md.
                 '-o', "HostKeyAlias=draugr-$Vm",
                 '-o', "ConnectTimeout=$TimeoutSec", "$user@127.0.0.1")

    # PowerShell 5.1 can stop on native stderr redirected with 2>&1
    # under Stop. Use Continue here so an SSH notice cannot end the probe.
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # Run a command because SSH can listen before it can serve a
        # request in the guest.
        $out = & ssh.exe @sshArgs 'cmd /c echo DRAUGR_OK' 2>&1
        Emit 'ssh_exec' $(if (($out -join ' ') -match 'DRAUGR_OK') { 'yes' } else { 'no' })
        if (($out -join ' ') -notmatch 'DRAUGR_OK') { Emit 'ssh_error' (($out | Select-Object -Last 1) -join ' ') }

        # Ask the guest to use the proxy. This tests that requests
        # can reach the proxy through the forward.
        if (($out -join ' ') -match 'DRAUGR_OK') {
            # Use a literal here-string so the guest expands its variables
            # when the script runs there.
            #
            # This script goes to the guest as base64 on a command line, and
            # cmd.exe caps a command line at 8191 characters. UTF-16LE then
            # base64 is about 2.7 times the script's size, so the script has a
            # budget of roughly 3000 characters. A script over it would arrive
            # truncated and come back as a parse error that says nothing about
            # the cause, so the comments explaining it live out here and
            # tests/forge.bats measures the encoded length.
            #
            # What it asks the guest, beyond the proxy:
            #
            # Report which launcher files exist and which names resolve in
            # this SSH session. install-exec.ps1 adds its directory to the
            # machine PATH. A new SSH connection gets the current value.
            # Reused connections can keep the PATH from their first logon.
            # Both results help tell a missing file from a lookup problem.
            #
            # The table in the script is the one place that lists those
            # commands. dr-forge derives the expected set from the WANT line
            # rather than carrying a copy, and tests/forge.bats requires every
            # draugr-*.cmd an installer writes to appear in the table, so a new
            # command cannot leave doctor reporting the old set as complete.
            #
            # The console session, because draugr-visible has nowhere to put a
            # window without one. explorer.exe is the test: it is the
            # interactive shell, so it runs in the session a person is signed in
            # to and in no other. install-visible.ps1 answers --check the same
            # way and tests/forge.bats requires both files to keep using that
            # test, so the two cannot drift into disagreeing.
            $guestPs = @'
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
# Report the computer name in the same request as the proxy result.
# A VM can inherit a name such as layer-0 from the base image while
# vms.cfg lists another name. This matters when comparing VMs.
"DRAUGR_NAME=$env:COMPUTERNAME"
# The agent commands: the FILE, not the PATH. See probe.ps1 beside the
# here-string, which also holds this script's size budget.
$agentCmds = [ordered]@{
    'draugr-shot'    = 'C:\ProgramData\draugr-shot\draugr-shot.cmd'
    'draugr-exec'    = 'C:\ProgramData\draugr-exec\draugr-exec.cmd'
    'draugr-job'     = 'C:\ProgramData\draugr-exec\draugr-job.cmd'
    'draugr-visible' = 'C:\ProgramData\draugr-visible\draugr-visible.cmd'
}
$present = @()
$onPath = @()
foreach ($name in $agentCmds.Keys) {
    if (Test-Path -LiteralPath $agentCmds[$name]) { $present += $name }
    if (Get-Command $name -EA SilentlyContinue) { $onPath += $name }
}
# 'none', because an empty probe field cannot be told from an absent one.
"DRAUGR_CMDS_WANT=$(@($agentCmds.Keys) -join ',')"
"DRAUGR_CMDS=$(if ($present.Count) { $present -join ',' } else { 'none' })"
"DRAUGR_CMDS_PATH=$(if ($onPath.Count) { $onPath -join ',' } else { 'none' })"
# explorer.exe runs in the session a person is signed in to and in no other.
$sid = 0
$shell = @(Get-Process -Name explorer -EA SilentlyContinue |
    Where-Object { $_.SessionId -gt 0 })
if ($shell.Count) { $sid = $shell[0].SessionId }
"DRAUGR_SESSION=$sid"
try {
    $r = Invoke-WebRequest -Uri 'https://www.unrealengine.com/' -Proxy 'http://127.0.0.1:3128' `
             -UseBasicParsing -TimeoutSec 20
    "DRAUGR_CODE=$([int]$r.StatusCode)"
} catch {
    # Read the HTTP status from the exception when the server returns
    # 4xx or 5xx. Return 000 if there is no response.
    $resp = $_.Exception.Response
    if ($resp) { "DRAUGR_CODE=$([int]$resp.StatusCode)" } else { "DRAUGR_CODE=000" }
}
'@
            $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($guestPs))
            $reply = & ssh.exe @sshArgs "powershell -NoProfile -EncodedCommand $b64" 2>&1
            # Read the tags because PowerShell can also emit CLIXML
            # diagnostic text.
            $code = ''
            foreach ($l in @($reply)) {
                if ("$l" -match 'DRAUGR_CODE=(\d+)') { $code = $Matches[1] }
                if ("$l" -match 'DRAUGR_NAME=(\S+)') { Emit 'guest_name' $Matches[1] }
                # Each pattern ends at its own '=', so the DRAUGR_CMDS
                # pattern cannot match the DRAUGR_CMDS_PATH line. The
                # elseif chain stops at the tag a line carries.
                if ("$l" -match 'DRAUGR_CMDS_WANT=(\S+)') { Emit 'guest_cmds_want' $Matches[1] }
                elseif ("$l" -match 'DRAUGR_CMDS_PATH=(\S+)') { Emit 'guest_cmds_path' $Matches[1] }
                elseif ("$l" -match 'DRAUGR_CMDS=(\S+)') { Emit 'guest_cmds' $Matches[1] }
                if ("$l" -match 'DRAUGR_SESSION=(\d+)') { Emit 'guest_session' $Matches[1] }
            }
            Emit 'guest_proxy_code' $(if ($code) { $code } else { '000' })
            # Use 000 if nothing answers. A 500 here means the proxy refused
            # the request. Other statuses, including 403, show that the
            # request reached the site.
            Emit 'guest_egress' $(if ($code -eq '000' -or $code -eq '500' -or -not $code) { 'no' } else { 'yes' })
            # Keep the HTTP status in the report so a 403 remains visible.
        }
    } finally { $ErrorActionPreference = $old }
}
