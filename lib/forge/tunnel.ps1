# Keep the Forge SSH tunnel open. lib/forge/vm.ps1 -Mode tunnel starts
# this script on Windows.
#
# dr-forge up starts the gateway, VM, and tunnel. The tunnel script
# lives here so it can run with a gateway project in any location.
# Start the AppSandbox daemon with elevation before the VM needs it.
#
# SSH forwards these ports. Each host port comes from lib/forge/ports.conf,
# the one definition; the guest ports belong to the guest's own services.
#
#   -R guest 3128 -> host proxy   The guest's proxy uses the gateway mound's
#                                 published port for outbound connections.
#   -R guest 445  -> host vault   The read-only vault. Windows SMB connects
#                                 on port 445. LanmanServer is off in the guest.
#   -L host uia   -> guest 8765   The guest's UIA MCP server.
#   -L host ue    -> guest 8000   The Unreal Editor MCP plugin.
#   -L host ssh   -> guest 22     The guest's SSH server for Git and data.
#
# -L opens the target connection when a client connects to the host port.
#
# Read the relay port from the AppSandbox sshInfo API at each reconnect.
# vms.cfg can report a stale port. A test found 57351 in the file while
# the guest used 54501. In another test the API moved from 57351 to 57589.
# The separate pinned SSH port lets callers use one localhost rule.
# See the channel section in docs/FORGE.md.
#
# The logon task can start before AppSandbox or the VM. Wait for them and
# write to the log so the task needs no console window.
param(
    [string]$Vm       = '',
    [string]$User     = 'forge',
    [string]$Key      = "$env:USERPROFILE\.ssh\draugr_tunnel_ed25519",
    [string]$LogFile  = "$env:LOCALAPPDATA\Draugr\forge-tunnel.log",
    [int]   $MaxLogKb = 512
)

# Leave off [Parameter()] so that $PSScriptRoot is available when PowerShell
# reads defaults. Test -Vm here. A mandatory parameter can wait for input
# that a logon task cannot supply.
if (-not $Vm) { [Console]::Error.WriteLine('forge-tunnel: -Vm is required'); exit 2 }

# Read the pinned ports from lib/forge/ports.conf, the one definition. Load
# it here rather than in the param block: PowerShell can leave $PSScriptRoot
# empty while it evaluates parameter defaults.
#
# This script takes NO port parameter. The optional 'Draugr forge tunnel'
# logon task is written by the operator, not by Draugr, and a task written
# before this change passes only -Vm. A required parameter would break it,
# and an optional one with a default would put a second copy of each number
# back in this file.
. (Join-Path $PSScriptRoot 'ports.ps1')

$dir = Split-Path $LogFile -Parent
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

function Write-Log([string]$msg) {
    # Keep one previous log, and limit the size of the current one. A reconnect
    # loop that runs for weeks must not silently fill the disk of the VM.
    if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt ($MaxLogKb * 1KB))) {
        Move-Item $LogFile "$LogFile.1" -Force
    }
    Add-Content -Path $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg)
}

# Read the current AppSandbox endpoint and token each time.
# AppSandbox can change both when it restarts.
function Get-RelayPort([string]$Name) {
    $hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
    if (-not (Test-Path $hostJson)) { return 0 }
    try {
        $h = Get-Content $hostJson -Raw | ConvertFrom-Json
        $si = Invoke-RestMethod -Uri "$($h.endpoint)/v1/vms/$Name/sshInfo" -TimeoutSec 15 `
                  -Headers @{ Authorization = "Bearer $($h.token)" }
        if ($si.port) { return [int]$si.port }
    } catch { }
    return 0
}

# Make sure that SSH is listening. sshInfo can return a port for a VM that
# is registered but stopped. Testing first keeps the SSH log quiet.
function Test-Listening([int]$Port) {
    $c = New-Object Net.Sockets.TcpClient
    try {
        if (-not $c.ConnectAsync('127.0.0.1', $Port).Wait(1500)) { return $false }
        return $c.Connected
    } catch { return $false } finally { $c.Dispose() }
}

# A mutex is a lock that prevents two supervisors from serving the same VM.
# Two restarts can overlap. A test found that ssh could bind the same listener
# twice with SO_REUSEADDR and that both processes could receive connections.
#
# Handle lock failures explicitly. This script uses the default error action.
# An exception in a .NET call can leave a condition and continue the script.
#
# A default Windows access list (DACL) can grant access only to the logon
# session that creates the mutex. A test could not open the logon task's
# mutex from an interactive session under the same user. The explicit DACL
# below grants the user access from either session.
#
# Each supervisor uses the VM name it received at startup. The next supervisor
# reads the claim file to find that name because it cannot read the command
# line of a session-0 process. Use the same mutex, claim file, and log names
# as the old gateway copy so that it can recognize a supervisor still running.
# lib/forge/probe.ps1 and lib/forge/vm.ps1 also read the claim file.
$ClaimFile = Join-Path $dir 'forge-tunnel.claim'

function Write-Claim {
    # Write the process ID first so that readers can test if it still runs.
    # A supervisor that stops unexpectedly can leave its claim file behind.
    try {
        Set-Content -Path $ClaimFile -Encoding ASCII -Force -ErrorAction Stop `
            -Value @("$PID", $Vm, (Get-Date -Format 's'))
    } catch {
        # Continue and report the failure. The next supervisor uses the claim.
        Write-Log "could not write the claim file ($($_.Exception.GetType().Name)). Another supervisor cannot learn which VM this one serves"
    }
}

function Read-Claim {
    # Return $null if the claim is missing, unreadable, or invalid.
    # Make sure that the process is still a PowerShell process. Windows
    # can reuse a process ID after the supervisor exits.
    try {
        if (-not (Test-Path $ClaimFile)) { return $null }
        $l = @(Get-Content $ClaimFile -ErrorAction Stop)
        if ($l.Count -lt 2) { return $null }
        $claimPid = 0
        if (-not [int]::TryParse($l[0].Trim(), [ref]$claimPid)) { return $null }
        $p = Get-Process -Id $claimPid -ErrorAction SilentlyContinue
        if (-not $p -or @('powershell', 'pwsh') -notcontains $p.ProcessName) { return $null }
        return [pscustomobject]@{ ClaimPid = $claimPid; Vm = $l[1].Trim() }
    } catch { return $null }
}

$mutex = $null
$held  = $false
try {
    # The four-argument constructor applies the access list to a new mutex.
    # An existing mutex keeps its original access list.
    $sec = New-Object Security.AccessControl.MutexSecurity
    $sec.AddAccessRule((New-Object Security.AccessControl.MutexAccessRule(
        [Security.Principal.WindowsIdentity]::GetCurrent().User,
        [Security.AccessControl.MutexRights]::FullControl,
        [Security.AccessControl.AccessControlType]::Allow)))
    $createdNew = $false
    $mutex = New-Object Threading.Mutex($false, 'Global\Draugr.forge.tunnel', [ref]$createdNew, $sec)
    $held  = $mutex.WaitOne(0)
} catch [Threading.AbandonedMutexException] {
    # WaitOne assigned the mutex to this process before it threw.
    $held = $true
    Write-Log 'The previous supervisor stopped without releasing the lock. Taking over the forwards.'
} catch {
    # A .NET call can wrap the underlying exception. Read it before testing
    # for an access error.
    $e = $_.Exception
    if ($e.InnerException) { $e = $e.InnerException }
    if ($e -is [UnauthorizedAccessException]) {
        # Another process still has a handle to this mutex.
        # Read the claim to find the VM that the other supervisor serves.
        Write-Log 'This session cannot open the tunnel lock. An older or elevated supervisor can create a lock with different permissions.'
    } else {
        Write-Log "WARNING This supervisor could not use the tunnel lock ($($e.GetType().Name)). It will continue without the lock."
    }
}

# If a supervisor already serves this VM, exit. A different VM still
# needs a supervisor.
if (-not $held) {
    $claim = Read-Claim
    if ($claim -and $claim.Vm -eq $Vm) {
        Write-Log "Another supervisor (PID $($claim.ClaimPid)) already serves VM '$Vm'. This supervisor will exit."
        return
    }
    if ($claim) {
        Write-Log "The lock holder (PID $($claim.ClaimPid)) serves VM '$($claim.Vm)'. This supervisor will continue for VM '$Vm'."
        Write-Log "  Both supervisors can try to open the same port. To free it for this VM, stop PID $($claim.ClaimPid)."
    } else {
        Write-Log "The other supervisor's claim is missing or invalid. This supervisor will continue for VM '$Vm'."
    }
}

# Record which VM this loop serves, including when it runs without
# ownership of the mutex.
Write-Claim

Write-Log "supervisor started (pid $PID, vm '$Vm', user '$User')"
$waiting = ''
while ($true) {
    $port = Get-RelayPort $Vm
    if ($port -and (Test-Listening $port)) {
        $waiting = ''
        Write-Log "connecting to 127.0.0.1:$port"
        # Save SSH output in the log so that the logon task can report
        # details such as "administratively prohibited".
        & ssh.exe -N -i $Key -p $port -o IdentitiesOnly=yes -o BatchMode=yes `
            -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
            -o ExitOnForwardFailure=yes `
            -o ServerAliveInterval=15 -o ServerAliveCountMax=3 `
            -R "127.0.0.1:3128:127.0.0.1:$DrForgeProxyPort" `
            -R "127.0.0.1:445:127.0.0.1:$DrForgeVaultPort" `
            -L "127.0.0.1:${DrForgeUiaPort}:127.0.0.1:8765" `
            -L "127.0.0.1:${DrForgeUePort}:127.0.0.1:8000" `
            -L "127.0.0.1:${DrForgeSshPort}:127.0.0.1:22" "$User@127.0.0.1" 2>&1 |
            ForEach-Object { Write-Log "  ssh: $_" }
        Write-Log "ssh exited ($LASTEXITCODE)"
    } else {
        # Report each wait reason once until it changes. A stopped VM can
        # stay idle all night, so avoid logging every retry.
        $why = if ($port) { 'vm' } else { 'daemon' }
        if ($waiting -ne $why) {
            if ($port) { Write-Log 'waiting for the VM (nothing listening on its ssh port)' }
            else { Write-Log 'Waiting for the AppSandbox daemon. host.json is missing or the daemon did not return a port.' }
            $waiting = $why
        }
    }
    Start-Sleep -Seconds 10
}
