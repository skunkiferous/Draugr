# Prepare a registered Forge VM for Draugr. bin/dr-forge runs this script
# on the Windows host.
#
# Set the guest computer name, check that SSH accepts only keys, and
# install the tunnel and WSL public keys. Install the desktop capture
# task even if the VM uses an older base. A second run checks what is
# already in place.
#
# Use dr-layer to create a VM. Use dr-forge daemon start to start
# AppSandbox from the host. dr-setup --forge writes the Host *.forge
# block for the shared port. See docs/FORGE.md.
#
# Exit codes:
#    0  Setup completed.
#    2  Invalid script arguments.
#   10  AppSandbox is unavailable.
#   11  The VM cannot be found or SSH did not answer in time.
#   13  A required guest phase failed.
param(
    [string]$Vm          = '',
    [string]$AdminKey    = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    [string]$TunnelKey   = "$env:USERPROFILE\.ssh\draugr_tunnel_ed25519",
    [string]$WslPubKey   = '',
    # WMI needs a pagefile minimum and maximum. In ue-427-test, Windows
    # allocated 512 MB and peak use was 71 MB. Keep that minimum and limit
    # the maximum for differencing disks. A maximum of 0 uses the RAM that
    # the daemon reports.
    [int]   $PageFileInitialMb = 512,
    [int]   $PageFileMaxMb     = 0,
    # Read one guest path per line to report the Defender exclusions. Use
    # a file because paths can contain spaces and pass through several parsers.
    [string]$NoScanFile        = '',
    [switch]$NoTune,
    [switch]$Restart,
    [int]   $TimeoutSec  = 300
)

# Validate arguments in the script body. In the tested cmdlet-bound
# form, $PSScriptRoot was empty when PowerShell evaluated the defaults.
if (-not $Vm) { Write-Host 'init.ps1: -Vm is required' -ForegroundColor Red; exit 2 }

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$guestDir = Join-Path $PSScriptRoot 'guest'
# Load the shared guest script wrapper and the SSH authentication check.
. (Join-Path $PSScriptRoot 'guestexec.ps1')
. (Join-Path $PSScriptRoot 'sshauth.ps1')

# The forwarded SSH port is pinned in lib/forge/ports.conf, the one
# definition. It was a -ForwardPort parameter that no caller ever passed,
# so its default was a second copy of the number.
. (Join-Path $PSScriptRoot 'ports.ps1')
$ForwardPort = $DrForgeSshPort

function Phase([string]$n, [string]$s) { Write-Host ("  {0,-22} {1}" -f $n, $s) }

# Collect failures of required phases so the script can return 13.
# The original summary could report success after leaving password
# authentication enabled or failing to install the tunnel key. Disk
# tuning is optional. A phase with no supplied key can be skipped.
$script:failed = @()
function Add-FailedPhase([string]$n) { $script:failed += $n }
function Note([string]$m)  { Write-Host "      $m" -ForegroundColor DarkGray }
function Warn([string]$m)  { Write-Host "      $m" -ForegroundColor Yellow }
function Die([int]$code, [string]$m, [string]$fix) {
    Write-Host "dr-forge init: $m" -ForegroundColor Red
    if ($fix) { Write-Host "  $fix" }
    exit $code
}

Write-Host ''
Write-Host "dr-forge init: $Vm"

# --- AppSandbox connection ----------------------------------------------------
# Read host.json, then make sure that the endpoint answers. A dead
# daemon can leave host.json behind.
$hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
if (-not (Test-Path $hostJson)) {
    Die 10 'The AppSandbox daemon is unavailable.' 'Start AppSandbox.exe --headless as administrator.'
}
$h = Get-Content $hostJson -Raw | ConvertFrom-Json
function Asb([string]$Method, [string]$Path) {
    $a = @{ Uri = "$($h.endpoint)/v1$Path"; TimeoutSec = 30; Method = $Method
            Headers = @{ Authorization = "Bearer $($h.token)" } }
    if ($Method -eq 'POST') { $a.Body = '{}'; $a.ContentType = 'application/json' }
    Invoke-RestMethod @a
}
try { $null = Asb GET '/version' } catch {
    Die 10 'The AppSandbox endpoint did not answer.' `
        'Restart AppSandbox. Then run dr-forge init again.'
}
Phase 'daemon' 'up'

# --- VM startup ---------------------------------------------------------------
# List the registered VMs if the configured name cannot be read.
try { $st = Asb GET "/vms/$Vm" } catch {
    $known = ''
    try { $known = (@((Asb GET '/vms').vms | ForEach-Object { $_.name }) -join ', ') } catch { }
    Die 11 "The daemon could not read VM '$Vm'." "Registered VMs: $known"
}
if ($st.running) { Phase 'vm' 'already running' }
else {
    $null = Asb POST "/vms/$Vm/start"
    Phase 'vm' 'started'
}

# --- Guest SSH connection -----------------------------------------------------
# Read the relay port at each attempt. In a test, the port in vms.cfg
# differed from the API port. The API also changed its answer while
# sshState stayed at 2. Require the guest to run a command.
$script:port = 0
function Wait-Sshd([int]$Seconds) {
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $Seconds) {
        try {
            $si = Asb GET "/vms/$Vm/sshInfo"
            if ($si.port) {
                $script:port = [int]$si.port
                $out = & ssh.exe -n -i $AdminKey -p $script:port -o IdentitiesOnly=yes `
                           -o BatchMode=yes -o StrictHostKeyChecking=accept-new `
                           -o HostKeyAlias=draugr-$Vm `
                           -o ConnectTimeout=10 "forge@127.0.0.1" 'cmd /c echo DRAUGR_OK' 2>&1
                if (($out -join ' ') -match 'DRAUGR_OK') { return $true }
            }
        } catch { }
        Start-Sleep -Seconds 5
    }
    return $false
}
if (-not (Wait-Sshd $TimeoutSec)) {
    Die 11 "sshd did not answer within $TimeoutSec s." `
        'If the guest is still booting, wait and retry. Make sure that it accepts the admin key.'
}
Phase 'sshd' "answers on port $script:port"

function Get-SshArgs { @('-i', $AdminKey, '-p', $script:port, '-o', 'IdentitiesOnly=yes',
                      '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new',
                      '-o', "HostKeyAlias=draugr-$Vm", '-o', 'ConnectTimeout=20') }

# --- Guest staging directory -------------------------------------------------
# Create one directory for all copies after SSH answers. Stop if mkdir
# fails so the remaining phases do not report the same error repeatedly.
# See guestexec.ps1 for the two path forms.
$script:gdir = New-GuestRunDir
& ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" (Get-GuestMkdirCommand $script:gdir.Win) 2>&1 |
    ForEach-Object { Note $_ }
if ($LASTEXITCODE -ne 0) {
    Die 13 "Could not create $($script:gdir.Win) in the guest (ssh exit $LASTEXITCODE)." `
        'Nothing was copied in, and nothing was changed.'
}
Phase 'guest temp' $script:gdir.Name

# Copy the script and run it in a new PowerShell process. Use
# -ExecutionPolicy Bypass -File because the guest policy refused
# a direct call with "running scripts is disabled on this system".
#
# Save the output and use DRAUGR_CHANGED=0 or =1 to report whether the
# script changed anything. This keeps the final summary from asking
# for a reboot after a phase that only checked the current settings.
$script:guestOut = ''
function Invoke-GuestScript([string]$Name, [string]$ScriptArgs = '') {
    $script:guestOut = ''
    $local = Join-Path $guestDir $Name
    if (-not (Test-Path $local)) { Warn "Guest setup script is missing at $local."; return 1 }
    $remote = "$($script:gdir.Win)\$Name"
    & scp.exe @(Get-SshArgs | ForEach-Object { if ($_ -eq '-p') { '-P' } else { $_ } }) `
        -- $local "forge@127.0.0.1:$($script:gdir.Scp)/$Name" 2>&1 | ForEach-Object { Note $_ }
    # Stop if the copy failed. The old shared path could hold a script
    # from an earlier run even when the new copy did not arrive.
    if ($LASTEXITCODE -ne 0) {
        Warn "the copy of $Name into the guest failed (scp exit $LASTEXITCODE). The script did not run."
        return 1
    }
    $out = & ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" (Get-GuestRunCommand $remote $ScriptArgs) 2>&1
    $rc = $LASTEXITCODE
    $script:guestOut = (@($out) | ForEach-Object { "$_" }) -join "`n"
    # Keep the change marker for the caller and omit it from the report.
    @($out) | Where-Object { "$_" -notmatch 'DRAUGR_CHANGED=' } | ForEach-Object { Note $_ }
    # The guest wrapper returns 127 if the file is absent after scp
    # reported success. Stop because the script did not run.
    if ($rc -eq 127) {
        Die 13 ("$Name never ran: it is not at $remote in the guest, although the copy " +
                'reported success. Nothing after that point was applied.') `
            "Run it again. If it repeats, look in the guest at $($script:gdir.Win):  dr-forge screen"
    }
    return $rc
}

# Require DRAUGR_CHANGED=0 before reporting that a script changed nothing.
function Test-Changed([string]$Text) { -not ($Text -match 'DRAUGR_CHANGED=0') }

# Copy inputs to the run directory and return the scp status. The key
# installers can authorize the copied public keys, so check that each
# copy succeeded before running the installer.
function Copy-ToGuest([string]$Local, [string]$RemoteName) {
    & scp.exe @(Get-SshArgs | ForEach-Object { if ($_ -eq '-p') { '-P' } else { $_ } }) `
        -- $Local "forge@127.0.0.1:$($script:gdir.Scp)/$RemoteName" 2>&1 | ForEach-Object { Note $_ }
    return $LASTEXITCODE
}

# Run ssh -v with public key authentication off and BatchMode on so
# the server prints its list of accepted methods.
function Get-Offered {
    $out = & ssh.exe -v @(Get-SshArgs) -o PubkeyAuthentication=no `
               -o PreferredAuthentications=password "forge@127.0.0.1" exit 2>&1
    $l = @($out | Select-String 'Authentications that can continue' | ForEach-Object { $_.Line })
    if ($l) { (($l -join ' ') -replace '.*continue:\s*', '').Trim() } else { '(none offered)' }
}

# Wait until SSH runs a command and reports only publickey. In a new
# guest, the scheduler accepted the restart task while the old listener
# still offered publickey,password,keyboard-interactive. A connection
# refused during restart gives no authentication list. Require a
# successful query before reporting key-only access.
$script:offered = '(not measured)'
function Confirm-KeysOnly([int]$Seconds) {
    $t0 = Get-Date
    do {
        if (Wait-Sshd 30) {
            $o = Get-Offered
            if ($o -ne '(none offered)') {
                $script:offered = $o
                # Reject every method other than publickey, including keyboard-interactive.
                if (Test-KeysOnlyList $o) { return $true }
            }
        }
        Start-Sleep -Seconds 5
    } while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
    return $false
}

# --- SSH authentication -------------------------------------------------------
# Check SSH authentication from the host because the gateway can reach
# this port. The running listener can still use the old configuration.
Phase 'sshd auth' "before: $(Get-Offered)"
$rc = Invoke-GuestScript 'harden-sshd.ps1'
if ($rc -ne 0) { Note "The SSH session ended with exit $rc. The restart can close this session." }
if (Confirm-KeysOnly 120) {
    Phase 'sshd auth' "now offers: $script:offered"
} elseif (-not (Wait-Sshd 60)) {
    Die 13 'sshd did not answer after restart.' `
        'Open the guest desktop with dr-forge screen. Run Start-Service sshd in the guest.'
} else {
    # Record a failed phase if the guest still offers a password method.
    Warn "After two minutes, sshd still offers $script:offered."
    Warn 'Inspect C:\ProgramData\ssh\sshd_config. Check the restart task in the guest.'
    Warn '  Get-ScheduledTaskInfo -TaskName DraugrSshdRestart'
    Add-FailedPhase 'sshd auth (a password method is still offered)'
}
# Remove the restart task after the wait. Start-ScheduledTask returns
# when the scheduler accepts the request, before the task completes.
& ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" `
    'powershell -NoProfile -Command "Unregister-ScheduledTask -TaskName DraugrSshdRestart -Confirm:$false -ErrorAction SilentlyContinue"' 2>&1 | Out-Null

# --- Tunnel key ---------------------------------------------------------------
# The tunnel forwards the pinned host SSH port to guest port 22 for Git and data.
# The key can open only the forwards listed in permitopen.
$tunnelKeyChanged = $false
if (-not (Test-Path "$TunnelKey.pub")) {
    Warn "Tunnel public key is missing at $TunnelKey.pub. The tunnel on port $ForwardPort cannot use it."
} else {
    # Use the new run directory and check each copy. Previously a failed
    # copy could leave a public key from another run at the old shared path.
    $copySource = Join-Path $guestDir 'authorize-key.ps1'
    $crc = Copy-ToGuest $copySource 'authorize-key.ps1'
    if ($crc -eq 0) {
        $copySource = "$TunnelKey.pub"
        $crc = Copy-ToGuest $copySource 'draugr_tunnel.pub'
    }
    if ($crc -ne 0) {
        Warn "the copy of $copySource into the guest failed ($crc)"
        Warn 'Stopped before authorizing a key.'
        Phase 'tunnel key' "copy failed (scp exit $crc)"
        Add-FailedPhase 'tunnel key'
    } else {
        $rc = Invoke-GuestScript 'install-tunnel-key.ps1' "-PubKeyFile $($script:gdir.Win)\draugr_tunnel.pub"
        $tunnelKeyChanged = ($rc -eq 0) -and (Test-Changed $script:guestOut)
        Phase 'tunnel key' $(if ($rc -ne 0) { "FAILED ($rc)" }
                             elseif ($tunnelKeyChanged) { 'permitopen set' }
                             else { 'permitopen already set' })
        if ($rc -ne 0) { Add-FailedPhase 'tunnel key' }
    }
}

# --- Refresh the SSH tunnel ---------------------------------------------------
# sshd reads permitopen at authentication and keeps it for that session.
# A changed key can leave the port bound but refuse a newly allowed
# channel. The test log showed this:
#
#     ssh: channel 7: open failed: administratively prohibited: open failed
#
# In tests, three sshd restarts kept the existing connection. Stop the
# SSH child of the supervisor to make it reconnect and read the current key.
# It retries within ten seconds.
function Get-ForwardOwner {
    $c = Get-NetTCPConnection -LocalPort $ForwardPort -State Listen -EA SilentlyContinue |
         Select-Object -First 1
    if (-not $c) { return $null }
    $child = Get-CimInstance Win32_Process -Filter "ProcessId=$($c.OwningProcess)" -EA SilentlyContinue
    if (-not $child) { return $null }
    $sup = Get-CimInstance Win32_Process -Filter "ProcessId=$($child.ParentProcessId)" -EA SilentlyContinue
    $served = ''
    if ($sup -and $sup.CommandLine -match '-Vm\s+"?([^\s"]+)') { $served = $Matches[1] }
    elseif ($sup) {
        # A supervisor in session 0 can have an unreadable command line. Use
        # its claim file only if the PID matches the parent of the SSH listener.
        $claim = Join-Path $env:LOCALAPPDATA 'Draugr\forge-tunnel.claim'
        if (Test-Path $claim) {
            $cl = @(Get-Content $claim -ErrorAction SilentlyContinue)
            if ($cl.Count -ge 2 -and ([int]($cl[0].Trim())) -eq $sup.ProcessId) { $served = $cl[1].Trim() }
        }
    }
    return @{ ChildPid = $child.ProcessId; Vm = $served }
}

if ($tunnelKeyChanged) {
    $own = Get-ForwardOwner
    if (-not $own) {
        Phase 'tunnel forward' 'No tunnel is running. The next connection will use the new key options.'
    } elseif ($own.Vm -and ($own.Vm -ne $Vm)) {
        # Leave the tunnel for the other VM running.
        Phase 'tunnel forward' "The tunnel still serves '$($own.Vm)'."
    } elseif (-not $own.Vm) {
        Warn "The key options changed. Draugr cannot tell which VM uses port $ForwardPort."
        Warn 'If Git or data transfers cannot reach the guest, run dr-forge up.'
    } else {
        Stop-Process -Id $own.ChildPid -Force -ErrorAction SilentlyContinue
        Phase 'tunnel forward' 'Restarting the SSH connection so it reads the new key options.'
    }
}

# --- WSL key ------------------------------------------------------------------
# Authorize the separate key that dr-setup --forge creates. SSH can
# refuse a private key on /mnt/c because Windows file modes can make
# it appear readable to other users. A separate key can also be revoked
# without removing the admin key.
if (-not $WslPubKey) {
    Warn 'No WSL public key was supplied. dr-sync and dr-data need it to sign in.'
    Warn 'Run dr-setup --forge to create the key and SSH alias.'
} elseif (-not (Test-Path $WslPubKey)) {
    Warn "The WSL public key is missing at $WslPubKey."
    Warn 'Run dr-setup --forge to create it.'
} else {
    # Require a new copy before authorizing the WSL public key.
    $crc = Copy-ToGuest $WslPubKey 'draugr_forge_wsl.pub'
    if ($crc -ne 0) {
        Warn "the copy of $WslPubKey into the guest failed ($crc)"
        Warn 'Stopped before authorizing a key.'
        Phase 'wsl key' "copy failed (scp exit $crc)"
        Add-FailedPhase 'wsl key'
    } else {
        $rc = Invoke-GuestScript 'authorize-key.ps1' "-PubKeyFile $($script:gdir.Win)\draugr_forge_wsl.pub"
        Phase 'wsl key' $(if ($rc -ne 0) { "FAILED ($rc)" }
                          elseif (Test-Changed $script:guestOut) { 'authorized in the guest' }
                          else { 'already authorized' })
        if ($rc -ne 0) { Add-FailedPhase 'wsl key' }
    }
}

# --- Disk tuning --------------------------------------------------------------
# A differencing child keeps every block that it writes. A 4 KB change
# can use a 2 MB block. One test measured a 31.0 GiB child and a 21.6 GiB
# parent, with 6.63 GiB of newly written files.
#
# Reduce repeated writes from defrag, SysMain, and System Restore. The
# guide in reduce-churn.ps1 also covers the pagefile and hibernation.
# Apply the changes per VM so existing layers can keep their disks.
# The tuning cannot recover space already allocated to child blocks.
$churnReboot = $false
if ($NoTune) {
    Phase 'disk churn' 'skipped (-NoTune)'
} else {
    # Use the guest RAM reported by AppSandbox for the default ceiling.
    $pfMax = $PageFileMaxMb
    if ($pfMax -le 0) {
        $pfMax = 8192
        try { if ($st.ramMb) { $pfMax = [int]$st.ramMb } } catch { }
    }
    if ($pfMax -lt $PageFileInitialMb) { $pfMax = $PageFileInitialMb }
    # Use a file name that needs no quotes when passed to the guest script.
    $churnArgs = "-PageFileInitialMb $PageFileInitialMb -PageFileMaxMb $pfMax"
    if ($NoScanFile) {
        if (Test-Path -LiteralPath $NoScanFile) {
            # Copy the current list so the check cannot report paths from an older run.
            $crc = Copy-ToGuest $NoScanFile 'draugr_noscan.txt'
            if ($crc -ne 0) {
                Warn "the copy of $NoScanFile into the guest failed ($crc)"
                Warn 'Skipped the Defender check because the path list did not arrive.'
            } else {
                $churnArgs += " -NoScanFile $($script:gdir.Win)\draugr_noscan.txt"
            }
        } else {
            Warn "The Defender path list is missing at $NoScanFile. Skipped that check."
        }
    }
    $rc = Invoke-GuestScript 'reduce-churn.ps1' $churnArgs
    $churnReboot = ($rc -eq 0) -and ($script:guestOut -match 'DRAUGR_REBOOT=1')
    # Keep the phase summary short. The guest script prints the detailed changes.
    Phase 'disk churn' $(if ($rc -ne 0) { "FAILED ($rc)" }
                         elseif (Test-Changed $script:guestOut) { 'applied (see the settings above)' }
                         else { 'already tuned' })
}

# --- Desktop capture ----------------------------------------------------------
# Install the interactive capture task in each VM, including VMs based
# on older layers. It captures the autologin desktop for the agent to
# read. See the Forge section of docs/SECURITY.md.
$rc = Invoke-GuestScript 'install-shot.ps1'
Phase 'desktop camera' $(if ($rc -ne 0) { "FAILED ($rc)" }
                         elseif (Test-Changed $script:guestOut) { 'installed. Run draugr-shot in the guest' }
                         else { 'already installed' })
# Treat a missing capture task as incomplete setup.
if ($rc -ne 0) { Add-FailedPhase 'desktop camera' }

# --- The script runner --------------------------------------------------------
# Install draugr-exec in each VM, including VMs based on older layers, the same
# way the capture task is installed above. It lets an agent pipe a PowerShell
# script in over SSH rather than quote one on a command line, and runs the
# whole script in one logon. See docs/FORGE.md, "A script on standard input".
$rc = Invoke-GuestScript 'install-exec.ps1'
Phase 'script runner' $(if ($rc -ne 0) { "FAILED ($rc)" }
                        elseif (Test-Changed $script:guestOut) { 'installed. Pipe a script to draugr-exec' }
                        else { 'already installed' })
# Treat a missing runner as incomplete setup: an agent that cannot submit a
# script falls back to one command per logon, which is the problem it solves.
if ($rc -ne 0) { Add-FailedPhase 'script runner' }

# --- The visible runner -------------------------------------------------------
# Install draugr-visible in each VM, the same way. A script an agent sends over
# SSH runs in session 0, which has no desktop, so the operator cannot see it and
# cannot clear a dialog it stops in front of. This runs a job in session 1
# instead, in a window. See docs/FORGE.md, "A window the operator can see".
$rc = Invoke-GuestScript 'install-visible.ps1'
Phase 'visible runner' $(if ($rc -ne 0) { "FAILED ($rc)" }
                         elseif (Test-Changed $script:guestOut) { 'installed. Pipe a script to draugr-visible' }
                         else { 'already installed' })
# Treat a missing runner as incomplete setup. Without it every graphical job
# runs where nobody can see it, which is the problem this solves.
if ($rc -ne 0) { Add-FailedPhase 'visible runner' }

# --- Guest name ---------------------------------------------------------------
# Rename last so it can share a restart with any pagefile change.
$rc = Invoke-GuestScript 'set-computer-name.ps1' "-Name $Vm"
# Add a restart requirement only if the rename succeeded and changed the name.
$nameChanged = ($rc -eq 0) -and (Test-Changed $script:guestOut)
Phase 'computer name' $(if ($rc -ne 0) { "FAILED ($rc)" }
                        elseif ($nameChanged) { 'set. Restart the guest to apply it.' }
                        else { "already $Vm" })
if ($rc -ne 0) { Add-FailedPhase 'computer name' }

# --- Remove temporary guest files --------------------------------------------
# Remove the directory this run owns, including the copied public keys.
# A failed cleanup does not change the setup result.
& ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" `
    (Get-GuestRmdirCommand $script:gdir.Win) 2>&1 | Out-Null

Write-Host ''
# Restart only if the pagefile or computer name needs it.
$rebootFor = @()
if ($churnReboot) { $rebootFor += 'the pagefile size' }
if ($nameChanged) { $rebootFor += 'the computer name' }
if ($rebootFor.Count -eq 0) {
    Write-Host 'The guest does not need to restart.'
} elseif ($Restart) {
    # Use the verb form that matches the number of changes.
    $takes = if ($rebootFor.Count -eq 1) { 'applies' } else { 'apply' }
    Write-Host "Restarting the guest so that $($rebootFor -join ' and ') $takes."
    & ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" 'shutdown /r /t 0' 2>&1 | Out-Null
    Start-Sleep -Seconds 15
    if (Wait-Sshd $TimeoutSec) {
        # Use hostname to read the computer name. Windows OpenSSH can add a
        # trailing quote that echo would print. In a test, echo returned TEST".
        # The substring probes elsewhere can still match their tokens.
        $name = (& ssh.exe -n @(Get-SshArgs) "forge@127.0.0.1" 'cmd /c hostname' 2>&1) -join ''
        Phase 'after reboot' "computer name is $($name.Trim())"
    } else {
        Warn 'The guest did not answer after restart. Run dr-forge screen to inspect it.'
    }
} else {
    Write-Host "Restart the guest to apply $($rebootFor -join ' and '). Use --restart to do this through dr-forge init."
}

Write-Host ''
# Return status 13 if a required phase failed.
if ($script:failed.Count -gt 0) {
    Write-Host ("Failed setup phases: " + ($script:failed -join ', ')) -ForegroundColor Red
    Write-Host '  Run dr-forge init again after you resolve the failures above.'
    exit 13
}
Write-Host 'Run dr-forge doctor --deep from WSL to check the connection.'
exit 0
