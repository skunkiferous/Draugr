# Manage the Forge VM from Windows. bin/dr-forge calls this script.
#
# Use the AppSandbox API token on the host. probe.ps1 reads state and
# guest.ps1 runs commands over SSH. This script controls VM startup,
# shutdown, and the tunnel. To start the AppSandbox daemon, use the
# separate command that requests elevation.
#
#   -Mode start     Start the VM if needed, then wait for a guest command.
#   -Mode stop      Request shutdown, then force a stop if it takes too long.
#   -Mode keys      Restore the keys that the guest needs.
#   -Mode tunnel    Make sure that the SSH tunnel works.
#   -Mode screen    Open the desktop viewer and wait for its listener.
param(
    [string]$Mode         = '',
    [string]$Vm           = '',
    [string]$AdminKey     = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    # Use the key path shared with provision.ps1. The daemon can remove our
    # public keys when it writes its deploy key at VM startup. The tunnel
    # supervisor is next to this file, regardless of the gateway location.
    [string]$TunnelKey    = "$env:USERPROFILE\.ssh\draugr_tunnel_ed25519",
    [string]$TunnelScript = (Join-Path $PSScriptRoot 'tunnel.ps1'),
    [string]$ScreenScript = (Join-Path $PSScriptRoot 'screen.ps1'),
    [int]   $ScreenPort   = 15900,
    [int]   $TimeoutSec   = 300,
    [int]   $GraceSec     = 120
)

# Check required arguments in the script body. In the tested cmdlet-bound
# form, $PSScriptRoot was empty when PowerShell evaluated the defaults.
# That made the tunnel path relative to the current directory.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# The forwarded SSH port is pinned in lib/forge/ports.conf, the one
# definition. It was a -ForwardPort parameter that no caller ever passed,
# so its default was a second copy of the number. Load ports.ps1 here, not
# in the param block: $PSScriptRoot is empty while defaults are evaluated.
. (Join-Path $PSScriptRoot 'ports.ps1')
$ForwardPort = $DrForgeSshPort

# Exit codes for bin/dr-forge and provision.ps1:
#    2  Invalid script arguments.
#   10  AppSandbox is unavailable.
#   11  The VM is unknown or did not reach the required state.
#   12  The tunnel or viewer did not work.
#   13  The admin key is missing.
#   14  The requested setup cannot start.
#   15  One or more guest keys failed to install.
function Fail([int]$Code, [string]$Msg) {
    [Console]::Error.WriteLine("forge-vm: $Msg")
    exit $Code
}
function Say([string]$Msg) { Write-Host $Msg }

if (-not $Vm)   { Fail 2 '-Vm is required' }
if (-not $Mode) { Fail 2 'Set -Mode to start, stop, keys, tunnel, or screen.' }

# --- AppSandbox connection ----------------------------------------------------
# Read host.json for the endpoint and token. Then probe the endpoint because
# a daemon can stop and leave the file behind.
$hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
if (-not (Test-Path $hostJson)) {
    Fail 10 'The AppSandbox daemon is unavailable. AppSandbox/host.json is missing.'
}
$h = Get-Content $hostJson -Raw | ConvertFrom-Json
function Asb([string]$Method, [string]$Path) {
    $a = @{ Uri = "$($h.endpoint)/v1$Path"; TimeoutSec = 30; Method = $Method
            Headers = @{ Authorization = "Bearer $($h.token)" } }
    if ($Method -eq 'POST') { $a.Body = '{}'; $a.ContentType = 'application/json' }
    Invoke-RestMethod @a
}
try { $null = Asb GET '/version' } catch {
    Fail 10 'The AppSandbox endpoint did not answer. Check the daemon with dr-forge daemon status.'
}

try { $st = Asb GET "/vms/$Vm" } catch {
    $known = ''
    try { $known = (@((Asb GET '/vms').vms | ForEach-Object { $_.name }) -join ', ') } catch { }
    Fail 11 "The daemon could not read VM '$Vm'. Registered VMs: $known"
}

# --- Wait for a guest command -------------------------------------------------
# Read the relay port again on every attempt. In tests, the port in vms.cfg
# differed from the API port and the API port could change while sshState
# stayed 2. agentOnline can become true before sshd listens.
#
# Save the last SSH output so a key refusal can be distinguished from
# a missing connection. In one test, the guest rejected the key for
# five minutes and the previous command reported a timeout.
$script:lastSshOut = ''
function Invoke-GuestEcho([string]$Key, [int]$Port, [string]$User) {
    $out = & ssh.exe -n -i $Key -p $Port -o IdentitiesOnly=yes `
               -o BatchMode=yes -o StrictHostKeyChecking=accept-new `
               -o HostKeyAlias=draugr-$Vm `
               -o ConnectTimeout=10 "$User@127.0.0.1" 'cmd /c echo DRAUGR_OK' 2>&1
    $script:lastSshOut = (@($out) -join ' ').Trim()
    return $script:lastSshOut
}
# Return the relay port and account if the guest accepts the given key.
function Wait-GuestKey([string]$Key, [int]$Seconds) {
    $t0 = Get-Date
    do {
        try {
            $si = Asb GET "/vms/$Vm/sshInfo"
            if ($si.port -and [int]$si.port -gt 0) {
                if ((Invoke-GuestEcho $Key ([int]$si.port) $si.user) -match 'DRAUGR_OK') {
                    return @{ Port = [int]$si.port; User = $si.user }
                }
            }
        } catch { }
        Start-Sleep -Seconds 5
    } while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
    return $null
}
function Wait-GuestCommand([int]$Seconds) { return [bool](Wait-GuestKey $AdminKey $Seconds) }

# Try the admin key first in each round. If it fails, try the deploy key.
# A VM built from a frozen layer can have no deploy key. A test that
# waited only for that key spent 300 seconds before trying the admin key,
# which was already usable.
function Wait-GuestAnyKey([int]$Seconds) {
    $asbKey = Join-Path $env:ProgramData 'AppSandbox\ssh\id_appsandbox'
    $t0 = Get-Date
    do {
        foreach ($c in @(@{ Which = 'admin'; Key = $AdminKey }, @{ Which = 'deploy'; Key = $asbKey })) {
            if (-not (Test-Path $c.Key)) { continue }
            try {
                $si = Asb GET "/vms/$Vm/sshInfo"
                if ($si.port -and [int]$si.port -gt 0) {
                    if ((Invoke-GuestEcho $c.Key ([int]$si.port) $si.user) -match 'DRAUGR_OK') {
                        return @{ Port = [int]$si.port; User = $si.user; Key = $c.Key; Which = $c.Which }
                    }
                }
            } catch { }
        }
        Start-Sleep -Seconds 5
    } while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
    return $null
}

# Use the last SSH output to distinguish a rejected key from a
# connection failure.
function Get-SshVerdict {
    if ($script:lastSshOut -match 'Permission denied|publickey') {
        return 'refused the key'
    }
    if ($script:lastSshOut -match 'Connection refused|Connection closed|timed out|No route') {
        return 'did not accept a connection'
    }
    if (-not $script:lastSshOut) { return 'returned no output' }
    return 'returned an unexpected response'
}

# Restore the admin and tunnel public keys. In a test, AppSandbox wrote
# only its deploy key to C:\ProgramData\ssh\administrators_authorized_keys
# seven seconds after boot. A key saved in a frozen disk can disappear
# after startup. A guest without a deploy key or admin key needs a first
# key installed by hand. dr-layer provision prints the instructions.
function Install-GuestKeys([int]$Port, [string]$User, [string]$Via) {
    # Use the credential that the caller already tested.
    if (-not $Via -or -not (Test-Path $Via)) {
        Say "  No usable SSH key for '$Vm'."
        Say '  Run dr-layer provision to get instructions for installing the first key.'
        return $false
    }
    $asbKey = $Via
    $ok = $true

    # Create a new guest directory before scp. A failed transfer into
    # C:\Windows\Temp could otherwise leave a previous script or key at
    # the path the caller is about to use.
    $gdir = New-GuestRunDir
    & ssh.exe -n -i $asbKey -p $Port -o IdentitiesOnly=yes -o BatchMode=yes `
        -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
        "$User@127.0.0.1" (Get-GuestMkdirCommand $gdir.Win) 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Say "  could not create $($gdir.Win) in the guest (ssh exit $LASTEXITCODE)"
        Say '  Key installation stopped before the copy.'
        return $false
    }

    foreach ($j in @(
        @{ What = 'admin';  Script = 'authorize-key.ps1';      Pub = "$AdminKey.pub" },
        @{ What = 'tunnel'; Script = 'install-tunnel-key.ps1'; Pub = "$TunnelKey.pub" })) {

        if (-not (Test-Path $j.Pub)) {
            Say "  Missing $($j.Pub). Skipping the $($j.What) key."
            $ok = $false
            continue
        }
        $src  = Join-Path $PSScriptRoot "guest\$($j.Script)"
        $leaf = Split-Path $j.Pub -Leaf
        $files = @($src, $j.Pub)
        if ($j.What -eq 'tunnel') { $files += Join-Path $PSScriptRoot 'guest\authorize-key.ps1' }
        & scp.exe -q -i $asbKey -P $Port -o IdentitiesOnly=yes -o BatchMode=yes `
            -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
            @files "$User@127.0.0.1:$($gdir.Scp)/"
        if ($LASTEXITCODE -ne 0) {
            Say "  could not copy the $($j.What) key installer into the guest (scp $LASTEXITCODE)"
            $ok = $false
            continue
        }
        # Use the guestexec.ps1 wrapper. Tests found that WSL could remove
        # backslashes from quoted paths and PowerShell -File could return 0
        # for a missing file.
        $remote = "$($gdir.Win)\$($j.Script)"
        $pubAt  = "$($gdir.Win)\$leaf"
        $cmd = Get-GuestRunCommand $remote "-PubKeyFile $pubAt"
        $out = & ssh.exe -n -i $asbKey -p $Port -o IdentitiesOnly=yes -o BatchMode=yes `
                   -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
                   "$User@127.0.0.1" $cmd 2>&1
        $rc = $LASTEXITCODE
        @($out) | ForEach-Object { Say "    $_" }
        if ($rc -eq 127) {
            Say "  The $($j.What) key installer did not run. $remote is missing in the guest."
            $ok = $false
        } elseif ($rc -ne 0) {
            Say "  the $($j.What) key installer failed ($rc)"
            $ok = $false
        }
        # Remove this temporary copy after the installer reads it.
        & ssh.exe -n -i $asbKey -p $Port -o IdentitiesOnly=yes -o BatchMode=yes `
            -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
            "$User@127.0.0.1" `
            "del /q $pubAt" 2>&1 | Out-Null
    }

    # Remove the staging directory after both jobs. A cleanup failure
    # does not change whether the keys installed.
    & ssh.exe -n -i $asbKey -p $Port -o IdentitiesOnly=yes -o BatchMode=yes `
        -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
        "$User@127.0.0.1" (Get-GuestRmdirCommand $gdir.Win) 2>&1 | Out-Null
    return $ok
}

# Use the shared VM states. A failed query must not confirm shutdown.
. (Join-Path $PSScriptRoot 'vmstate.ps1')
# Load the shared guest staging and command wrapper.
. (Join-Path $PSScriptRoot 'guestexec.ps1')
# Use the shared message for an SSH tunnel assigned to another VM.
. (Join-Path $PSScriptRoot 'forward.ps1')

# Run a guest command through the tunnel. A listening port can still
# reject channels because sshd keeps the permitopen list that applied
# when the key authenticated. Use the account that the daemon reports.
#
# Each Forge VM uses the same forwarded port. In tests, switching VMs
# returned "REMOTE HOST IDENTIFICATION HAS CHANGED" on that port, and the
# same guest worked on its own relay. Use a host key alias for the VM
# so a second guest can keep a separate known_hosts entry.
function Test-Forward([string]$User = 'forge') {
    $out = & ssh.exe -n -i $AdminKey -p $ForwardPort -o IdentitiesOnly=yes -o BatchMode=yes `
               -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
               -o ConnectTimeout=10 `
               "$User@127.0.0.1" 'cmd /c echo DRAUGR_FWD_OK' 2>&1
    return ((@($out) -join ' ') -match 'DRAUGR_FWD_OK')
}

# Read the claim made by the supervisor even while it has no listening socket.
# A supervisor can wait up to ten seconds between connections. The old
# lookup missed that interval and started a second supervisor, which
# then found the claim and exited.
#
# Return null if the file is absent, unreadable, malformed, or has a PID
# that is gone or belongs to something other than PowerShell. A PID can
# refer to a new process after its original process exits.
function Get-SupervisorClaim {
    try {
        $claim = Join-Path $env:LOCALAPPDATA 'Draugr\forge-tunnel.claim'
        if (-not (Test-Path $claim)) { return $null }
        $l = @(Get-Content $claim -ErrorAction Stop)
        if ($l.Count -lt 2) { return $null }
        $claimPid = 0
        if (-not [int]::TryParse($l[0].Trim(), [ref]$claimPid)) { return $null }
        $p = Get-Process -Id $claimPid -ErrorAction SilentlyContinue
        if (-not $p -or @('powershell', 'pwsh') -notcontains $p.ProcessName) { return $null }
        return @{ SupervisorPid = $claimPid; Vm = $l[1].Trim() }
    } catch { return $null }
}

# Report the listener owner, or the supervisor that claims the port.
# The Bound field tells the caller whether an SSH child holds the port.
function Get-ForwardOwner {
    $c = Get-NetTCPConnection -LocalPort $ForwardPort -State Listen -EA SilentlyContinue |
         Select-Object -First 1
    if (-not $c) {
        # If the port is idle, check whether a supervisor claims it.
        $cl = Get-SupervisorClaim
        if ($cl) { return @{ ChildPid = 0; Vm = $cl.Vm; SupervisorPid = $cl.SupervisorPid; Bound = $false } }
        return $null
    }
    $child = Get-CimInstance Win32_Process -Filter "ProcessId=$($c.OwningProcess)" -EA SilentlyContinue
    if (-not $child) { return $null }
    $sup = Get-CimInstance Win32_Process -Filter "ProcessId=$($child.ParentProcessId)" -EA SilentlyContinue
    $served = ''
    if ($sup -and $sup.CommandLine -match '-Vm\s+"?([^\s"]+)') { $served = $Matches[1] }
    elseif ($sup) {
        # Use the claim only if its PID matches the parent of the SSH listener.
        $cl = Get-SupervisorClaim
        if ($cl -and $cl.SupervisorPid -eq $sup.ProcessId) { $served = $cl.Vm }
    }
    return @{ ChildPid = $child.ProcessId; Vm = $served
              SupervisorPid = $(if ($sup) { $sup.ProcessId } else { 0 }); Bound = $true }
}

switch ($Mode) {

'start' {
    if (-not (Test-Path $AdminKey)) { Fail 13 "The admin key is missing at $AdminKey." }
    # The caller uses the exit status. These messages report progress.
    if ($st.running) {
        Say 'The VM is already running.'
    } else {
        # Start the existing disk state without requesting a snapshot branch.
        $null = Asb POST "/vms/$Vm/start"
        Say 'The daemon started the VM.'
    }
    # Test a working credential before restoring the keys that the daemon
    # can replace at boot.
    $boot = Wait-GuestAnyKey $TimeoutSec
    if ($boot -and $boot.Which -eq 'admin') {
        # The admin key works. The tunnel key can still need installation.
        Say 'The admin key works. Checking the tunnel key.'
        $null = Install-GuestKeys $boot.Port $boot.User $boot.Key
    } elseif ($boot) {
        Say 'Restoring the guest keys after startup.'
        if (-not (Install-GuestKeys $boot.Port $boot.User $boot.Key)) {
            Say '  Some keys did not install. The next check tests the admin key.'
        }
    } else {
        # Report the key setup result and let the next guest command decide.
        Say ("No SSH key worked after {0}s. SSH {1}." -f $TimeoutSec, (Get-SshVerdict))
    }
    if (-not (Wait-GuestCommand $TimeoutSec)) {
        # Report the VM state and the last SSH result.
        Fail 11 ("VM state is $((Asb GET "/vms/$Vm").state). SSH $(Get-SshVerdict) after " +
                 "$TimeoutSec s. Last reply: $script:lastSshOut")
    }
    Say 'The guest ran the SSH test command.'
    exit 0
}

'keys' {
    # Use this mode to repair keys without running the other setup steps.
    if (-not $st.running) { Fail 14 "Start '$Vm' before you install keys." }
    # Try both credentials because a layered VM can lack a deploy key.
    $boot = Wait-GuestAnyKey $TimeoutSec
    if (-not $boot) {
        Fail 14 ("Neither the admin key nor the deploy key reached '$Vm' in $TimeoutSec s. " +
                 "SSH $(Get-SshVerdict). Last reply: $script:lastSshOut")
    }
    Say "The guest accepted the $($boot.Which) key."
    if (Install-GuestKeys $boot.Port $boot.User $boot.Key) { Say 'keys installed'; exit 0 }
    Fail 15 'One or more keys failed to install. See the key results above.'
}

'stop' {
    if (-not $st.running) { Say 'The VM is already stopped.'; exit 0 }

    # Request a graceful ACPI shutdown through the daemon. The call works
    # when sshd is unavailable. Wait for a confirmed stop before returning.
    # Use the forced-stop API if the grace period expires.
    Say 'Requesting a graceful shutdown from AppSandbox.'
    try { $null = Asb POST "/vms/$Vm/shutdown" } catch {
        # If this request fails, the forced stop path can still run.
        Say "the daemon refused the clean shutdown: $($_.Exception.Message)"
    }
    Say "Waiting up to $GraceSec s for the VM to stop."
    $state = Wait-ForgeVmState $Vm @('stopped', 'absent') $GraceSec
    if (Test-ForgeVmDown $state) {
        Say 'clean shutdown complete'
        exit 0
    }
    # If the last state is unknown, the clean shutdown is still unconfirmed.
    Say 'The VM did not confirm shutdown in time. Requesting a forced stop.'
    try { $null = Asb POST "/vms/$Vm/stop" } catch {
        Fail 11 "the daemon refused to stop it: $($_.Exception.Message)"
    }
    $state = Wait-ForgeVmState $Vm @('stopped', 'absent') $TimeoutSec
    if (-not (Test-ForgeVmDown $state)) {
        if ($state -eq 'unknown') {
            Fail 11 ("The daemon stopped answering about '$Vm' during shutdown. " +
                     'Run dr-forge status to check the VM.')
        }
        Fail 11 "The VM is still running $TimeoutSec s after the stop request."
    }
    Say 'AppSandbox confirmed that the VM stopped.'
    exit 0
}

'tunnel' {
    if (-not (Test-Path $AdminKey)) { Fail 13 "The admin key is missing at $AdminKey." }

    # Use the SSH account reported by the daemon for the tunnel probes.
    $user = 'forge'
    try { $user = (Asb GET "/vms/$Vm/sshInfo").user } catch { }

    # Leave a working tunnel alone.
    if (Test-Forward $user) { Say 'already carries'; exit 0 }

    # Refresh the keys before the supervisor (re)connects. In a test, a
    # supervisor retried after boot, got "Permission denied", and backed off
    # before key installation. Skip this step if the tunnel already works.
    # Limit the credential check to 30 seconds for a running VM.
    if ($st.running) {
        $tk = Wait-GuestAnyKey 30
        if ($tk) {
            Say "Restoring guest keys using the $($tk.Which) key."
            if (-not (Install-GuestKeys $tk.Port $tk.User $tk.Key)) {
                Say '  Some keys did not install. The next check tests the tunnel.'
            }
        } else {
            Say "  No SSH key worked. SSH $(Get-SshVerdict). Checking the tunnel next."
        }
    }

    # If another VM claims the port, report it and stop. A second
    # supervisor can otherwise loop on "Address already in use".
    $own = Get-ForwardOwner
    if ($own -and $own.Vm -and ($own.Vm -ne $Vm)) {
        # A supervisor keeps the VM name that it received at startup.
        Fail 12 (Get-ForwardOwnerRefusal $own $Vm $ForwardPort)
    }
    if ($own -and $own.Bound) {
        # Stop the existing SSH child so its supervisor reconnects using the
        # current key permissions. The supervisor retries in ten seconds.
        Say "The tunnel port is open, but the SSH probe failed. Restarting its SSH process (PID $($own.ChildPid))."
        Stop-Process -Id $own.ChildPid -Force -ErrorAction SilentlyContinue
        if (Test-Forward $user) { Say 'The SSH tunnel works again.'; exit 0 }
        $t0 = Get-Date
        while (((Get-Date) - $t0).TotalSeconds -lt 60) {
            Start-Sleep -Seconds 5
            if (Test-Forward $user) { Say 'The SSH tunnel works again.'; exit 0 }
        }
    } elseif ($own) {
        # If a live supervisor is between reconnects, wait for it. It has no
        # SSH child to stop. A second supervisor would see the same claim
        # and exit.
        Say ("The supervisor for '$Vm' (PID $($own.SupervisorPid)) is between reconnects. " +
             'Waiting for it to reopen the SSH tunnel.')
        $t0 = Get-Date
        while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
            Start-Sleep -Seconds 5
            if (Test-Forward $user) { Say 'The SSH tunnel now works.'; exit 0 }
        }
        # Name the waiting supervisor so the reader can find its log.
        Fail 12 ("The supervisor for '$Vm' (PID $($own.SupervisorPid)) did not reopen the tunnel " +
                 "in $TimeoutSec s. It still holds the port assignment. " +
                 'Read %LOCALAPPDATA%\Draugr\forge-tunnel.log for the cause.')
    }

    # The supervisor normally ships beside this script.
    if (-not $TunnelScript) { Fail 14 'Set -TunnelScript to the path of the tunnel supervisor.' }
    if (-not (Test-Path $TunnelScript)) {
        Fail 14 "The tunnel supervisor script is missing at $TunnelScript."
    }

    Say "starting the tunnel supervisor for '$Vm' (user $user)"
    # Start a hidden process that can stay after this script exits. Quote
    # each value because Start-Process joins arguments with spaces.
    Start-Process powershell -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$TunnelScript`"",
        '-Vm', "`"$Vm`"", '-User', "`"$user`"") | Out-Null

    $t0 = Get-Date
    do {
        Start-Sleep -Seconds 5
        if (Test-Forward $user) { Say 'The supervisor is running, and the SSH tunnel works.'; exit 0 }
    } while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec)
    Fail 12 ("The SSH tunnel did not work within the timeout. " +
             'Read %LOCALAPPDATA%\Draugr\forge-tunnel.log for the cause.')
}

'screen' {
    if (-not (Test-Path $ScreenScript)) { Fail 14 "The desktop viewer script is missing at $ScreenScript." }
    if (-not $st.running) { Fail 11 "Start '$Vm' before opening its desktop." }

    # Reuse an open viewer on the requested port.
    $inUse = $false
    $c = New-Object Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $ScreenPort); $inUse = $true } catch { } finally { $c.Dispose() }
    if ($inUse) { Say "a screen is already open on 127.0.0.1:$ScreenPort"; exit 0 }

    # screen.ps1 keeps the tunnel open until the viewer closes.
    Say 'Opening the desktop viewer.'
    # Quote each argument that can contain spaces. Start-Process joins its
    # ArgumentList as text. In a test with C:\Users\First Last\, part of
    # the key path reached the next parameter and could not convert to Int32.
    Start-Process powershell -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ScreenScript`"",
        '-Vm', "`"$Vm`"", '-AdminKey', "`"$AdminKey`"", '-LocalPort', $ScreenPort) | Out-Null

    # Wait for the local port before reporting that the viewer is ready.
    # The detached process logs startup errors such as a missing VNC server
    # or viewer.
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt 40) {
        Start-Sleep -Milliseconds 500
        $c = New-Object Net.Sockets.TcpClient
        try {
            $c.Connect('127.0.0.1', $ScreenPort)
            Say "The viewer is open on 127.0.0.1:$ScreenPort. Closing it also closes the tunnel."
            exit 0
        } catch { } finally { $c.Dispose() }
    }
    Fail 12 ("The viewer did not open within 40 seconds. Read " +
             "%LOCALAPPDATA%\Draugr\forge-screen.log. Make sure that the guest has a VNC server " +
             'and the host has a viewer.')
}

default { Fail 2 "unknown -Mode '$Mode'. Use one of start, stop, keys, tunnel, screen" }

}
