# Build a Forge base image from a new Windows 11 guest.
# To start this script, run bin/dr-layer provision on the host.
#
# The host starts the AppSandbox daemon, gateway mound, and SSH
# tunnel. The guest has no network adapter. Once the tunnel is
# ready, the host runs the guest setup over SSH.
#
# Each phase checks the existing state before making a change.
# You can repeat a phase after a failure or a reboot. To run the
# checks without installing or configuring software, pass -VerifyOnly.
#
# If you pass -IsoPath, phase 0 creates a VM and installs Windows
# unattended. It sets the network to None and installs an SSH key.
# If you omit -IsoPath, the command uses an existing VM.
#
# Before the first run, install AppSandbox, enable the Windows
# VirtualMachinePlatform feature, and obtain a Windows 11 ISO.
# Windows requires a reboot after you enable the feature. Set the
# network of an existing VM to None while the VM is stopped. The
# script checks that value before it builds the image.
#
# Set up Epic Games accounts, Unreal Engine, and Visual Studio
# in a separate layer. See docs/FORGE.md, "What is a layer, not the base".
# To install .NET Framework 3.5, pass -NetFxSource with the payload
# from a Windows ISO that matches the guest build.
#
# Exit codes
#   0  finished, possibly with warnings
#   1  a phase failed. See the summary
#   2  a requirement is missing or an argument is invalid
#   4  the guest base is incomplete
#   5  the guest cannot reach the network it needs for installation
#
# Invoke-GuestScript throws if the guest cannot find the copied script.

param(
    [string]$Vm = 'UE5-Test',
    # Set -IsoPath to enable VM creation in phase 0.
    [string]$IsoPath,
    # After you stop the VM, you can change ramMb, cpuCores, gpuMode,
    # and networkMode with edit.
    [int]$Ram = 8192,               # RAM for the build. A working Forge can use about 48 GB.
    [int]$Cores = 8,
    # Choose the disk capacity before you create the VM. edit does
    # not accept hddGb. A larger base capacity requires a new disk.
    #
    # Each child inherits at least this capacity. create-from-template can
    # grow the child with ResizeVirtualDisk and leaves the parent alone.
    # vhdx_grow rejects a smaller size with E_INVALIDARG. AppSandbox
    # snapshots and branches keep the capacity they inherit.
    #
    # The VHDX grows as the guest writes data (CREATE_VIRTUAL_DISK_FLAG_NONE).
    # At 512 GB, it can hold UE5 (100+ GB), a project, a populated DDC
    # (Derived Data Cache), and changes in the child layers.
    [int]$DiskGb = 512,
    # AppSandbox accepts ASB_GPU_NONE (0) or ASB_GPU_DEFAULT (1).
    # Default GPU gives the Forge paravirtual graphics acceleration.
    # Other values produce "gpuMode must be 0 (None) or 1 (Default GPU)."
    [int]$GpuMode = 1,
    # If empty, use the daemon default, usually %ProgramData%\AppSandbox.
    # The disk path is <DiskDir>\<Vm>\disk.vhdx. Use a fast volume for
    # disks that the VM reads up the layer chain.
    #
    # Keep the VM folder outside the store of read-only layers.
    # Deleting the VM deletes its whole folder. Build the base under
    # the default path and move the completed disk out before you
    # delete the VM. A move on the same volume avoids copying 20 GB.
    # See the sequence at the start of layer.ps1.
    [string]$DiskDir = '',
    # The default uses the host time zone. Use 'UTC' or another Windows
    # time zone ID to choose a different one. Pass '' to keep the current
    # guest time zone. The unattended Windows default is Pacific.
    # A guest can change its time zone in the top layer later.
    [string]$TimeZone = (Get-TimeZone).Id,
    [string]$AdminUser = 'forge',
    # Prompt for both passwords with generated defaults. Keep the saved
    # values beside the SSH keys, outside the repository. Pass a password
    # to supply it up front, or use -Yes to accept a generated value.
    [string]$AdminPass = '',
    [string]$AdminPassFile = "$env:USERPROFILE\.ssh\draugr_forge.pass",
    [int]$TimeoutMin = 90,          # Allow time for Windows to install from the ISO.
    [switch]$Yes,                   # Skip the prompt before VM creation.
    [string]$AdminKey = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    [string]$TunnelKey = "$env:USERPROFILE\.ssh\draugr_tunnel_ed25519",
    [string]$Proxy = '127.0.0.1:3128',
    # The VNC protocol uses eight characters for its authentication key.
    # Use a separate password from the Windows sign-in. The screen phase
    # prompts for the VNC password when it needs it.
    [string]$VncPass = '',
    [string]$VncPassFile = "$env:USERPROFILE\.ssh\draugr_vnc.pass",
    # Pass a local MSI to use a different server, such as UltraVNC.
    # The default is the pinned TightVNC installer. See
    # lib/forge/screen-access.ps1 for the comparison and test.
    [string]$VncMsi,
    # Pass -InstallViewer to install a host viewer. Its installer
    # requires elevation, which can interrupt an unattended run.
    # lib/forge/screen.ps1 can leave the forward running for a viewer
    # you already have. See docs/FORGE.md, "2b's own five decisions".
    [switch]$InstallViewer,
    # lib/forge/tunnel.ps1 forwards the pinned host UIA port to guest 8765.
    # Keep the server on this guest port. The automation phase and the
    # manifest use the same value. dr-layer does not expose a flag for it.
    [int]$McpPort = 8765,
    # Set the console window state on the automatic sign-in desktop.
    # The window can appear in the agent's window list and screenshots.
    # See Set-McpWindow in install-automation.ps1 for the choices.
    [ValidateSet('Normal', 'Minimized', 'Hidden')]
    [string]$McpWindow = 'Minimized',
    [switch]$SkipGuestBase,
    [switch]$SkipOnline,
    [switch]$SkipTunnelKey,
    [switch]$SkipGateway,
    [switch]$SkipTunnel,
    [switch]$SkipMsys2,
    [switch]$SkipTools,
    [switch]$SkipAutomation,
    [switch]$SkipShot,
    [switch]$SkipExec,
    [switch]$SkipVisible,
    [switch]$SkipScreen,
    [switch]$SkipVault,
    [switch]$SkipVsCode,
    # If you need .NET Framework 3.5, set -NetFxSource to the CAB file
    # from \sources\sxs on a Windows ISO. Use the same Windows build as
    # the guest. If the builds differ, DISM can return 0x800f081f.
    #
    # This is a path on the host. The script checks it before any phase
    # runs and copies it over SSH. This works without a vault share.
    # install-netfx3.ps1 can also use the vault when you run it directly.
    # The guest cannot fetch the payload from Windows Update.
    [string]$NetFxSource = '',
    [switch]$SkipCleanup,
    [switch]$SkipManifest,
    [switch]$HardenSshd,
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Use the same guest command wrapper as init.ps1 so both callers
# check the copied file before running it.
. (Join-Path $PSScriptRoot 'guestexec.ps1')
# Share the RAM and core limits with dr-layer new and dr-layer set.
# For example, the AppSandbox API refuses an odd number of megabytes.
. (Join-Path $PSScriptRoot 'sizing.ps1')
# Read the fixed Windows ports from lib/forge/ports.conf.
. (Join-Path $PSScriptRoot 'ports.ps1')

$script:done = [ordered]@{}
function Phase($name, $state) { $script:done[$name] = $state }
function Say($msg)   { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Note($msg)  { Write-Host "  $msg" }
function Warn($msg)  { Write-Host "  $msg" -ForegroundColor Yellow }
function Fail($msg)  { Write-Host "  $msg" -ForegroundColor Red }

# ---------------------------------------------------------------------------- guest ssh
# Copy scripts and run them with -File. powershell -Command - reads
# stdin as typed lines. In a test, it dropped parts of multi-line
# scripts and returned 0 without output.
#
# By default, use the directory for this run. The caller sets
# $script:gdir as soon as it knows the SSH port.
function Copy-ToGuest([string[]]$Paths, [string]$Dest = "$($script:gdir.Scp)/") {
    Invoke-Native { & scp.exe -q -i $AdminKey -P $script:sshPort -o IdentitiesOnly=yes `
        -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm @Paths `
        "$($script:guestUser)@127.0.0.1:$Dest" 2>&1 } | ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) {
        throw ("scp could not copy files to $Dest in the guest (exit code $LASTEXITCODE). " +
               'Read the scp output above for the cause.')
    }
}
# PowerShell reserves $Args. Use $ScriptArgs so parameters such as
# -VerifyOnly reach the guest.
function Invoke-GuestScript([string]$Name, [string[]]$ScriptArgs = @()) {
    $remote = "$($script:gdir.Win)\$Name"
    # If WSL starts PowerShell, plain quotes can drop the backslashes
    # in -File "C:\Windows\Temp\x.ps1". The guest received C:WindowsTempx.ps1.
    # In a test from Windows PowerShell, all three forms below worked.
    # From WSL, only the escaped and unquoted forms kept the backslashes.
    #   -File "$remote"
    #   -File \"$remote\"
    #   -File $remote
    #
    # powershell -File <missing> can return 0 even after printing
    # "The argument '...' to the -File parameter does not exist".
    # Exit codes from scripts that actually run still reach the caller.
    # The wrapper in guestexec.ps1 checks the file and returns 127 if
    # it is missing. Both init.ps1 and this script call it.
    $cmd = Get-GuestRunCommand $remote ($ScriptArgs -join ' ')
    # Send guest output to the console. Otherwise the caller receives
    # text lines and the exit code together instead of a numeric result.
    Invoke-Native { & ssh.exe -n -i $AdminKey -p $script:sshPort -o IdentitiesOnly=yes `
        -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
        "$($script:guestUser)@127.0.0.1" $cmd 2>&1 } | ForEach-Object { Write-Host "  $_" }
    $rc = $LASTEXITCODE
    # If scp reported success but the wrapper cannot find the script,
    # stop the run. A phase exit code would imply that the script ran.
    if ($rc -eq 127) {
        throw ("The copy reported success, but the guest could not find $remote. " +
               "$Name did not run. Provisioning stopped here.")
    }
    return $rc
}
# Use escaped quotes for an argument with spaces. The command passes
# through the caller shell, PowerShell, SSH, and cmd.exe in the guest.
# Tested with these forms.
#
#   -TimeZone "W. Europe Standard Time"     arrived as -TimeZone W.   + 3 loose words
#   -TimeZone 'W. Europe Standard Time'     the same
#   -TimeZone \"W. Europe Standard Time\"   arrived intact
#   -TimeZone ""W. Europe Standard Time""   arrived intact
#
# With plain quotes, the remaining words went to later parameters.
# For example, the guest tried to assign "Standard" to [int]$CursorSize.
# Test quoting across the full path, even if an argument has no spaces.
function Format-GuestArg([string]$Name, [string]$Value) {
    if ($Value -match '\s') { "$Name \`"$Value\`"" } else { "$Name $Value" }
}
# Pass an inline script as one base64 string with -EncodedCommand.
# This keeps nested quotes intact across SSH and the guest shell.
function Invoke-GuestPs([string]$Ps) {
    $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Ps))
    Invoke-Native { & ssh.exe -n -i $AdminKey -p $script:sshPort -o IdentitiesOnly=yes -o BatchMode=yes `
        -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
        "$($script:guestUser)@127.0.0.1" `
        "powershell -NoProfile -EncodedCommand $b64" 2>&1 }
}
# After a reboot, wait until SSH can run a command. The port
# can accept connections before the guest can run a script.
#
# install-vault-access.ps1 reboots the guest so srv2/srvnet release
# port 445. In a test, cleanup and the manifest started during
# shutdown. The manifest reported "Connection closed by remote host".
function Wait-GuestBack([int]$TimeoutSec = 300) {
    # Give the guest time to begin its shutdown before probing it.
    Start-Sleep 20
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        # Look for a token that SSH errors cannot contain.
        if ((Invoke-GuestPs 'Write-Output "GUEST-IS-BACK"') -match 'GUEST-IS-BACK') {
            Note ("The guest answered over SSH after {0:n0}s." -f $sw.Elapsed.TotalSeconds)
            return $true
        }
        Start-Sleep 5
    }
    Warn ("The guest did not answer over SSH within {0}s after the reboot." -f $TimeoutSec)
    Warn '  Later phases that need SSH can fail until the guest is ready.'
    return $false
}
function Invoke-Native([scriptblock]$Block) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Block } finally { $ErrorActionPreference = $old }
}

# Return $true if this shell can reach sandboxd, $false if it
# cannot, or $null if sbx.exe is missing from PATH.
#
# sbx daemon status exits 0 in both cases. When reachable, it
# prints "Status: running" and "(connected)". An unelevated shell
# can see "Status: stopped" and "(not connected)" even with a
# live daemon. In a test, this probe started no sbx.exe process.
function Test-SandboxdReachable {
    if (-not (Get-Command sbx.exe -ErrorAction SilentlyContinue)) { return $null }
    # 2>&1 on a native command needs the EAP guard. Under 'Stop', a line of
    # native stderr arrives as a terminating ErrorRecord, and stops the script.
    $out = Invoke-Native { & sbx.exe daemon status 2>&1 }
    return [bool](($out -join "`n") -match '(?m)^\s*Status:\s*running')
}

# ================================================================= preconditions
Say 'Host requirements'

$asbDir = Join-Path $env:ProgramData 'AppSandbox'
$hostJson = Join-Path $asbDir 'host.json'
if (-not (Test-Path $asbDir)) {
    Fail "AppSandbox is not installed on this host ($asbDir is missing)."
    Fail 'Install AppSandbox and enable the Windows feature VirtualMachinePlatform.'
    Fail 'Restart Windows. Start the AppSandbox daemon as administrator, then run again with -IsoPath.'
    exit 2
}
if (-not (Test-Path $hostJson)) {
    Fail "Draugr could not find $hostJson for the AppSandbox daemon."
    Fail 'Run this command to start AppSandbox as administrator without a window.'
    Fail '    Start-Process AppSandbox.exe -ArgumentList ''--headless'' -Verb RunAs'
    exit 2
}
$hj = Get-Content $hostJson -Raw | ConvertFrom-Json
$api = "$($hj.endpoint)/v1"
$hdr = @{ Authorization = "Bearer $($hj.token)" }
Note "AppSandbox $($hj.version), API $api"

# bin/dr-layer starts the gateway through dr-dep from an ordinary shell
# before it runs this script. An administrator can connect to sandboxd
# started by an ordinary shell. An ordinary shell cannot connect to
# sandboxd started by an administrator. The gateway's post-up process
# keeps that daemon alive while the mound runs.
#
# In a test, sandboxd still returned HTTP 200 on /daemon/health. In an
# ordinary terminal, dr-up reported "Status: stopped" and then
# "previous sandboxd (PID 3700) did not exit within 10s".
#
# Use the token in host.json to connect to AppSandbox over HTTP. That
# request needs no elevation. Probe sandboxd separately for the gateway.
if (-not $SkipGateway -and -not $VerifyOnly) {
    $sbxUp = Test-SandboxdReachable
    if ($null -eq $sbxUp) {
        Note 'sbx.exe is missing from PATH. Draugr could not test the connection to sandboxd.'
    } elseif ($sbxUp) {
        Note 'Draugr can reach sandboxd for the gateway mound.'
    } else {
        Warn 'Draugr could not reach sandboxd. The gateway needs it to give the guest network access.'
        Warn '  Open an ordinary WSL terminal in the project that names this Forge. Run the command below.'
        Warn '    dr-forge up        # the gateway, the VM, and the tunnel, in order'
        Warn '  If sbx says "running" only in an elevated shell, the daemon is running with elevation.'
        Warn '  Stop the mound with dr-stop. Start it again from an ordinary terminal.'
    }
}

# Resolve the .NET 3.5 package on the host before starting Windows setup.
if ($NetFxSource) {
    if (-not (Test-Path $NetFxSource)) {
        Fail "-NetFxSource does not exist: $NetFxSource"
        Fail '  Give the path to the NetFx3 CAB file or its folder on this host.'
        exit 2
    }
    $NetFxSource = (Resolve-Path $NetFxSource).Path
    # Use the same pattern for a file and a folder. The build and locale
    # can change the name. If the guest finds no match, it reports a missing
    # package even when the host copied a different file successfully.
    $netFxCab = if (Test-Path $NetFxSource -PathType Leaf) {
                    $f = Get-Item $NetFxSource
                    if ($f.Name -like '*netfx3*.cab') { $f } else { $null }
                } else {
                    @(Get-ChildItem $NetFxSource -Filter '*netfx3*.cab' -EA SilentlyContinue |
                      Sort-Object Length -Descending)[0]
                }
    if (-not $netFxCab) {
        if (Test-Path $NetFxSource -PathType Leaf) {
            Fail "The file name does not match *netfx3*.cab: $NetFxSource"
        } else {
            Fail "Draugr found no *netfx3*.cab in $NetFxSource."
        }
        Fail '  Use the Windows ISO that matches the guest build. A different build can give error 0x800f081f.'
        if ($IsoPath) {
            Fail "    Mount $IsoPath read-only and copy the file below."
        } else {
            Fail '    Mount the ISO read-only and copy the file below.'
        }
        Fail '    <iso>:\sources\sxs\microsoft-windows-netfx3-ondemand-package~*~amd64~~.cab'
        exit 2
    }
    Note ("NetFx3 payload $($netFxCab.Name) ({0} MB)" -f [math]::Round($netFxCab.Length / 1MB, 1))
}

# ------------------------------------------------------------------- secrets on the host
# Omit l, I, 1, O, and 0 so the user can read a password from the screen.
function New-Secret([int]$Length) {
    $alphabet = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $bytes = New-Object byte[] $Length
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    -join (0..($Length - 1) | ForEach-Object { $alphabet[$bytes[$_] % $alphabet.Length] })
}
# Use the password from the command line or the saved file, in that order.
# If neither supplies a password, generate one and offer it in the prompt.
function Get-Secret([string]$Given, [string]$File, [int]$Length, [string]$What,
                    [string]$Hint = '', [int]$MaxLength = 0) {
    $fromFile = $false
    if ($Given) {
        $pw = $Given
    } elseif (Test-Path $File) {
        $pw = (Get-Content $File -Raw).Trim()
        $fromFile = $true
        Note "Using the $What saved in $File."
    } else {
        $pw = New-Secret $Length
        if (-not $Yes) {
            $typed = Read-Host "  $What$Hint [$pw]"
            if ($typed) { $pw = $typed }
        }
    }
    # TightVNC silently uses the first eight bytes of a longer password.
    # Report the limit and save the value that the installer receives.
    if ($MaxLength -and $pw.Length -gt $MaxLength) {
        Warn "VNC accepts at most $MaxLength characters. The $What is longer."
        $pw = $pw.Substring(0, $MaxLength)
        Warn "  Draugr shortened it to '$pw' and will save that value."
        $fromFile = $false
    }
    if ($fromFile) { return $pw }
    $dir = Split-Path $File -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($File, $pw)
    # Keep the password file private like the SSH key. Remove inherited
    # permissions and grant access to this account.
    icacls $File /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null
    Note "$What saved to $File"
    return $pw
}

# bin/dr-layer starts the gateway through dr-dep before it calls this
# script. Phase 4 only checks the gateway, so it has no WSL command to find.

# ================================================================= credentials, up front
# Ask for credentials before Windows setup so the install can run unattended.
# The passwords let the user connect to the desktop and sign in if it locks.
# The agent signs in with an SSH key. ssh_info() gives it the user name.
# In a test, its SSH session could write to System32, read HKLM, and control
# services without a prompt. The VM creation request below uses adminPass.
#
# Keep the Windows and VNC passwords separate. TightVNC uses eight bytes
# for its password and silently shortens a longer one. It stores the result
# under HKLM\SOFTWARE\TightVNC\Server with a published DES key.
# Administrators and SYSTEM could read those bytes in a test. Reusing the
# password would expose the Windows sign-in through the VNC value too.
#
# AppSandbox automatic sign-in also writes the Windows password as plain
# text in Winlogon\DefaultPassword. Keep both saved host files so the user
# can recover the session without remembering the passwords.
$existingVm = $null
try {
    $existingVm = (Invoke-RestMethod -Uri "$api/vms" -Headers $hdr -TimeoutSec 15).vms |
                  Where-Object { $_.name -eq $Vm }
} catch { }

$willCreate = ($IsoPath -and -not $existingVm -and -not $VerifyOnly)
# Ask for the VNC password only if this run sets up the screen and has
# no saved password to reuse.
$willScreen = (-not $SkipScreen -and -not $VerifyOnly -and -not (Test-Path $VncPassFile))

if ($willCreate -or $willScreen) {
    Say 'Desktop passwords'
    Note 'Use these passwords to connect to the desktop and sign in if it locks.'
    Note 'The agent signs in with its SSH key.'
    Note ''
    Note 'Use a separate VNC password. TightVNC uses only the first eight characters.'
    Note ''
    Note 'To use a generated password, press Enter. To use your own, type it at the prompt.'
}
if ($willCreate) {
    if (-not $Yes) {
        $typedUser = Read-Host "  Windows account name [$AdminUser]"
        if ($typedUser) { $AdminUser = $typedUser }
    }
    # Generate a 20-character password for automatic Windows sign-in.
    $AdminPass = Get-Secret $AdminPass $AdminPassFile 20 'Windows password'
}
if ($willScreen) {
    $VncPass = Get-Secret $VncPass $VncPassFile 8 'VNC password' ' (8 characters max)' 8
}

# ========================================================= 0. create the VM, if asked to
# Run creation only with -IsoPath and reuse an existing VM. Ask
# once before starting a new install that can take most of an hour
# and use tens of gigabytes.
#
# AppSandbox makes a copy of the ISO with autounattend.xml and its
# guest agent. Windows setup hides the out-of-box screens through
# HideOnlineAccountScreens and BypassNRO and skips the TPM check.
#
# With sshDeployKey, AppSandbox creates an Ed25519 key pair under
# %ProgramData%\AppSandbox\ssh\. Its guest agent writes the public
# key and permissions to administrators_authorized_keys. Phase 1
# can then use that key to install the Draugr keys.
#
# networkMode=0 gives the guest no adapter for direct access.
# Keep testMode off so the base does not load test-signed drivers.
# The unattend file already makes setup unattended.
if ($IsoPath) {
    if ($existingVm) {
        Note "'$Vm' already exists. Using the existing VM."
        Phase 'create' 'already there'
    } elseif ($VerifyOnly) {
        Fail "'$Vm' does not exist. To create it, run without -VerifyOnly."
        exit 2
    } else {
        Say "Create '$Vm' and install Windows"

        if (-not (Test-Path $IsoPath)) { Fail "No ISO at $IsoPath"; exit 2 }
        $IsoPath = (Resolve-Path $IsoPath).Path

        # Apply the Windows guest naming rules before sending the request.
        if ($Vm.Length -gt 15 -or $Vm -notmatch '^[A-Za-z0-9-]+$' -or
            $Vm -match '^-' -or $Vm -match '-$' -or $Vm -match '^[0-9]+$') {
            Fail "'$Vm' is not a valid Windows guest name."
            Fail '  Use up to 15 letters, digits, or hyphens. Include a letter or hyphen.'
            Fail '  Start and end the name with a letter or digit.'
            exit 2
        }
        if ($AdminUser.Length -gt 20) { Fail '-AdminUser must have 20 characters or fewer.'; exit 2 }
        # Read host sizing from Windows, as dr-layer set does when
        # the AppSandbox daemon is stopped.
        $sz = Test-VmSizing -Ram $Ram -Cores $Cores `
                            -HostRamMb (Get-HostRamMb) -HostCores $env:NUMBER_OF_PROCESSORS
        foreach ($n in $sz.Notes) { Note $n }
        foreach ($w in $sz.Warn) { Warn $w }
        if ($sz.Refuse) { Fail $sz.Refuse; exit 2 }
        $Ram = $sz.Ram
        $Cores = $sz.Cores
        if ($DiskGb -lt 1) { Fail '-DiskGb must be at least 1.'; exit 2 }

        # Read the daemon's defaultDiskDirectory and the sizing of
        # its existing VMs.
        $hostInfo = $null
        try { $hostInfo = Invoke-RestMethod -Uri "$api/host" -Headers $hdr -TimeoutSec 15 } catch { }

        # Display the full disk path before asking to create it.
        # AppSandbox uses <diskDirectory>\<name>\disk.vhdx.
        $diskRoot = if ($DiskDir) { $DiskDir }
                    elseif ($hostInfo -and $hostInfo.defaultDiskDirectory) { $hostInfo.defaultDiskDirectory }
                    else { "$env:ProgramData\AppSandbox" }
        $vmDir  = Join-Path $diskRoot $Vm
        $vmDisk = Join-Path $vmDir 'disk.vhdx'

        # Check free space on the chosen volume. host().freeGb
        # measures the daemon's default volume.
        $free = $null
        $qualifier = try { Split-Path $diskRoot -Qualifier } catch { $null }
        if ($qualifier) {
            $drv = Get-PSDrive ($qualifier -replace ':', '') -ErrorAction SilentlyContinue
            if ($drv) { $free = [int]($drv.Free / 1GB) }
        }
        if ($null -eq $free -and $hostInfo) { $free = [int]$hostInfo.freeGb }

        Note "ISO        $IsoPath"
        Note "guest      $Vm, user '$AdminUser', password in $AdminPassFile"
        Note "sizing     $Ram MB RAM, $Cores cores, $DiskGb GB disk, gpuMode=$GpuMode"
        Note 'network    None (0). AppSandbox will install an SSH key.'
        Write-Host ''
        Note "Disk location"
        Note "  $vmDisk"
        Note ("  capacity {0} GB. The file grows as the guest writes data{1}" -f `
              $DiskGb, $(if ($free) { ", and $qualifier has $free GB free now" } else { '' }))
        if (-not $DiskDir) { Note '  This is the AppSandbox default. Set -DiskDir to use a different directory.' }
        Warn "  If you delete this VM in AppSandbox, it removes $vmDir and all its contents."
        Warn '  Keep files you need outside that folder.'
        # VM deletion follows the registered disk path. A different
        # disk directory does not protect the VM folder.
        Note '  This applies to <DiskDir>\<name> on every volume while the VM points to its disk.'
        Note '  For a frozen base, dr-layer freeze --unregister removes the VM block and keeps the disk.'
        # AppSandbox requires the directory to exist. Show its state
        # before asking to create the VM.
        if ($DiskDir -and -not (Test-Path $DiskDir)) {
            Note "  $DiskDir does not exist yet. This run creates it."
            # The create prompt also covers making this directory.
            # Warn if the parent is missing because New-Item can
            # create the full path even if the spelling is wrong.
            $parentDir = Split-Path $DiskDir -Parent
            if ($parentDir -and -not (Test-Path $parentDir)) {
                Warn "  The parent directory $parentDir is also missing. Check the disk path for a typo."
            }
        }
        Write-Host ''
        if ($hostInfo) {
            Note ("host       {0} cores, {1} GB RAM" -f `
                  $hostInfo.hostCores, [math]::Round($hostInfo.hostRamMb / 1024))
            if ($hostInfo.vmHddGb) {
                Note ("already    existing VMs declare {0} GB of disk and {1} MB of RAM" -f `
                      $hostInfo.vmHddGb, $hostInfo.vmRamMb)
            }
        }
        if ($DiskGb -gt $free) {
            Warn "The host has $free GB free. The disk can grow to $DiskGb GB."
            Warn '  The host can run out of space as the guest writes data.'
        }
        Warn 'Choose the disk capacity now. Each child layer inherits at least this capacity.'
        Warn 'You can change RAM, cores, GPU, and network settings later on a stopped VM.'

        # Report gateway availability before the Windows install.
        # The guest uses the gateway proxy through the tunnel. This
        # host check only sees a listener on the proxy port. Phase 6
        # tests access from inside the guest after the VM exists.
        $moundUp = [bool](Get-NetTCPConnection -LocalPort $DrForgeProxyPort -State Listen -EA SilentlyContinue)
        Write-Host ''
        Warn 'The guest downloads through the gateway proxy and SSH tunnel.'
        Warn '  Both must work by phase 6. If the check fails, provisioning stops after Windows setup.'
        if ($moundUp) {
            Note "  Gateway port 127.0.0.1:$DrForgeProxyPort is listening."
        } elseif ($SkipGateway) {
            Fail "  Gateway port 127.0.0.1:$DrForgeProxyPort is closed and the gateway phase is skipped."
            Fail '  Start the gateway before continuing if this guest needs downloads.'
        } else {
            Note "  Gateway port 127.0.0.1:$DrForgeProxyPort is closed. Phase 4 checks this port again."
            Note '  If needed, start the gateway with dr-up in its project.'
        }
        Warn '  Draugr checks the tunnel after the VM exists. Phase 5 starts it unless you skip it.'
        Warn '  If phase 6 fails, read %LOCALAPPDATA%\Draugr\forge-tunnel.log.'

        if (-not $Yes) {
            Write-Host ''
            $answer = Read-Host '  Create this VM and install Windows? It takes 20-60 minutes. [y/N]'
            if ($answer -notmatch '^[Yy]') { Fail 'Nothing was created.'; exit 0 }
        }

        # Create a requested directory only after confirmation.
        # A missing directory makes the daemon return 400 invalid_arg
        # "Disk storage location must be an existing accessible folder."
        # An empty -DiskDir uses the daemon's default.
        if ($DiskDir -and -not (Test-Path $DiskDir)) {
            try {
                New-Item -ItemType Directory -Force -Path $DiskDir -ErrorAction Stop | Out-Null
                Note "created $DiskDir"
            } catch {
                Fail "could not create $DiskDir"
                Fail "  $($_.Exception.Message)"
                Fail '  AppSandbox requires an existing disk directory.'
                Fail '  Use a writable -DiskDir or omit it to use the default.'
                exit 2
            }
        }

        $body = @{
            name         = $Vm
            osType       = 'Windows'
            imagePath    = $IsoPath
            ramMb        = $Ram
            hddGb        = $DiskGb
            cpuCores     = $Cores
            gpuMode      = $GpuMode
            networkMode  = 0
            adminUser    = $AdminUser
            testMode     = $false
            sshEnabled   = $true
            sshDeployKey = $true
        }
        if ($AdminPass) { $body.adminPass = $AdminPass }
        # Omit diskDirectory to use the daemon's default.
        if ($DiskDir) { $body.diskDirectory = $DiskDir }

        try {
            Invoke-RestMethod -Method Post -Uri "$api/vms" -Headers $hdr `
                -Body ($body | ConvertTo-Json) -ContentType 'application/json' `
                -TimeoutSec 60 | Out-Null
        } catch {
            # Read error details from the response stream if
            # PowerShell did not populate ErrorDetails. In a test,
            # some 400 responses carried no body.
            $detail = $_.ErrorDetails.Message
            if (-not $detail -and $_.Exception.Response) {
                try {
                    $rs = $_.Exception.Response.GetResponseStream()
                    $detail = (New-Object IO.StreamReader($rs)).ReadToEnd()
                } catch { }
            }
            Fail "AppSandbox refused to create the VM. $($_.Exception.Message)"
            if ($detail) { Fail "  $detail" } else { Fail '  AppSandbox sent no error details.' }
            exit 2
        }

        # Creation starts the VM asynchronously. Read its current
        # state in a loop so a lost event cannot hide a change.
        Note 'AppSandbox started creation. Waiting for the VM to reach online.'
        $t0 = Get-Date
        $deadline = $t0.AddMinutes($TimeoutMin)
        $last = ''
        $state = ''
        while ((Get-Date) -lt $deadline) {
            Start-Sleep 5
            $st = $null
            try {
                $st = (Invoke-RestMethod -Uri "$api/vms" -Headers $hdr -TimeoutSec 15).vms |
                      Where-Object { $_.name -eq $Vm }
            } catch { continue }
            if (-not $st) { continue }
            $state = $st.state
            $line = $state
            if ($st.progress) { $line = "$state ($($st.progress)%)" }
            if ($line -ne $last) {
                Note ("{0,6:n0}s  {1}" -f ((Get-Date) - $t0).TotalSeconds, $line)
                $last = $line
            }
            if ($state -eq 'online') { break }
        }
        if ($state -ne 'online') {
            Fail "'$Vm' did not reach 'online' within $TimeoutMin minutes (state=$state)."
            Fail '  Windows can still be installing. To continue from this VM, run again without --iso.'
            Fail "  Read $asbDir\headless.log for the current state. Use -TimeoutMin to allow more time."
            exit 2
        }
        Note ("online after {0:n0} minutes" -f ((Get-Date) - $t0).TotalMinutes)
        Phase 'create' 'ok'
    }
}

$vms = (Invoke-RestMethod -Uri "$api/vms" -Headers $hdr -TimeoutSec 15).vms
$info = $vms | Where-Object { $_.name -eq $Vm }
if (-not $info) {
    Fail "No VM named '$Vm'. Present: $(($vms.name) -join ', ')"
    Fail '  To create a VM, pass the path to a Windows 11 ISO with -IsoPath.'
    exit 2
}
if (-not $info.installComplete) {
    Fail "'$Vm' has no finished Windows install yet (state=$($info.state))."
    Fail '  If the state is "installing", wait for setup to finish. Then run the command again.'
    exit 2
}
if (-not $info.running) {
    if ($VerifyOnly) { Fail "'$Vm' does not run."; exit 2 }
    Note "starting '$Vm'..."
    Invoke-RestMethod -Method Post -Uri "$api/vms/$Vm/start" -Headers $hdr -Body '{}' `
        -ContentType 'application/json' -TimeoutSec 60 | Out-Null
    for ($i = 0; $i -lt 90; $i++) {
        Start-Sleep 2
        $info = (Invoke-RestMethod -Uri "$api/vms" -Headers $hdr).vms | Where-Object { $_.name -eq $Vm }
        # SSH can go directly from state 0 to state 4, skipping 2.
        if ($info.sshState -ge 2) { break }
    }
}
Note "'$Vm' state=$($info.state) gpuMode=$($info.gpuMode) ram=$($info.ramMb)MB cpus=$($info.cpuCores)"

# networkMode=0 is None. A configured adapter could let the guest
# bypass the gateway, and this disk can become the base for other VMs.
if ($info.networkMode -ne 0) {
    Fail "'$Vm' has networkMode=$($info.networkMode), not None (0)."
    Fail '  Stop the VM and set its network to None in AppSandbox.'
    Fail '  You can also send {"networkMode":0} to POST /v1/vms/<name>/edit while it is stopped.'
    Fail '  Then run provisioning again.'
    exit 2
}
Note 'network    None (0)'

# Wait for SSH separately from VM state. A new VM in state online
# can report port 0 and sshState 0 for a few seconds. This caused
# "Bad port '0'" before the deploy key arrived.
#
# State 2 means SSH is ready. State 4 also reports an installed
# deploy key. Accept either and check that the port can be reached.
# New VMs already run by the time this code reaches the startup check.
function Wait-SshReady([int]$TimeoutSec = 300) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = $null
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        try { $last = Invoke-RestMethod -Uri "$api/vms/$Vm/sshInfo" -Headers $hdr -TimeoutSec 15 }
        catch { $last = $null }
        if ($last -and [int]$last.port -gt 0 -and [int]$last.sshState -ge 2) {
            if ($sw.Elapsed.TotalSeconds -ge 3) {
                Note ("ssh came up {0:n0}s after the VM went online" -f $sw.Elapsed.TotalSeconds)
            }
            return $last
        }
        Start-Sleep 3
    }
    # Return the last observed state so the caller can explain the result.
    return $last
}

$ssh = Wait-SshReady
if (-not $ssh -or [int]$ssh.port -le 0) {
    Fail "SSH did not become ready for '$Vm' (port=$($ssh.port) sshState=$($ssh.sshState))."
    Fail '  Run the command again to continue with the existing VM.'
    Fail "  If SSH stays unavailable, read $asbDir\headless.log."
    exit 2
}
$script:sshPort = $ssh.port
$script:guestUser = $ssh.user
Note "ssh: $($ssh.user)@127.0.0.1:$($ssh.port) (sshState=$($ssh.sshState))"

# ============================================================== 1. keys on the host
Say 'keys'
foreach ($k in @($AdminKey, $TunnelKey)) {
    if (Test-Path $k) { Note "have $(Split-Path $k -Leaf)"; continue }
    if ($VerifyOnly) { Fail "missing $k"; continue }
    $dir = Split-Path $k -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    & ssh-keygen.exe -q -t ed25519 -N '""' -C (Split-Path $k -Leaf) -f $k
    # Restrict the private key to this account so SSH can use it.
    icacls $k /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null
    Note "generated $(Split-Path $k -Leaf)"
}
Phase 'ssh keys' 'ok'

# Test the admin key before relying on it.
$probe = Invoke-GuestPs '$env:COMPUTERNAME'

# If the admin login fails, try the deploy key that AppSandbox installed.
# For a guest without a deploy key, print the manual key setup below.
if ($LASTEXITCODE -ne 0 -or -not $probe) {
    $asbKey = Join-Path $asbDir 'ssh\id_appsandbox'
    if ((Test-Path $asbKey) -and -not $VerifyOnly) {
        Note 'SSH with the Draugr admin key failed. Trying the AppSandbox deploy key.'
        # Use the same key installer as VM startup. AppSandbox can
        # rewrite administrators_authorized_keys to keep only its own
        # key. The shared installer restores the admin and tunnel keys.
        & (Join-Path $PSScriptRoot 'vm.ps1') -Mode keys -Vm $Vm -AdminKey $AdminKey `
            -TunnelKey $TunnelKey | ForEach-Object { Note $_ }
        $probe = Invoke-GuestPs '$env:COMPUTERNAME'
    }
}

# If the admin login still fails, report how to install the key.
if ($LASTEXITCODE -ne 0 -or -not $probe) {
    Fail 'The guest did not accept the admin key. Provisioning stopped.'
    if (-not (Test-Path "$AdminKey.pub")) {
        Fail "There is also no key at $AdminKey."
        Fail '  To generate a key, run without -VerifyOnly. To use a key the guest already trusts, set -AdminKey.'
        exit 3
    }
    Write-Host ''
    Write-Host '  Run the following commands in PowerShell as administrator inside the guest.' -ForegroundColor Yellow
    Write-Host ''
    $pub = (Get-Content "$AdminKey.pub" -Raw).Trim()
    Write-Host "    `$f = 'C:\ProgramData\ssh\administrators_authorized_keys'"
    Write-Host "    Add-Content -Path `$f -Encoding ascii -Value '$pub'"
    Write-Host "    icacls `$f /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F'"
    Write-Host ''
    Write-Host '  To set up a new guest instead, use -IsoPath with a new VM name.' -ForegroundColor Yellow
    Write-Host '  The AppSandbox guest agent installs its deploy key during setup.' -ForegroundColor Yellow
    exit 3
}
Note "reached the guest: $($probe.Trim())"

# --- the directory this run owns in the guest ---------------------------------------------
# Allocate a staging directory after learning the SSH port and account,
# and AFTER the keys phase above.
#
# THE ORDER IS THE POINT. A guest just installed by -IsoPath trusts only
# the key that the AppSandbox agent deployed, and the keys phase is what
# puts the Draugr admin key beside it. This block ran before that phase
# and exits 2 when it cannot connect, so every -IsoPath run stopped here
# with "Permission denied", above the fallback written to handle exactly
# that case. A measured run reached 17 of 19 phases once the keys were in
# place first.
#
# Use it in every mode so a failed copy cannot pick up another run's
# files. -VerifyOnly still copies scripts for its checks.
# See lib/forge/guestexec.ps1.
$script:gdir = New-GuestRunDir
$script:gmk = Get-GuestMkdirCommand $script:gdir.Win
Invoke-Native { & ssh.exe -n -i $AdminKey -p $script:sshPort -o IdentitiesOnly=yes `
    -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
    "$($script:guestUser)@127.0.0.1" $script:gmk 2>&1 } | ForEach-Object { Write-Host "  $_" }
if ($LASTEXITCODE -ne 0) {
    Fail "could not make $($script:gdir.Win) in the guest (ssh $LASTEXITCODE)."
    Fail '  Nothing was copied in, so nothing below has run.'
    exit 2
}
Note "guest temp: $($script:gdir.Win)"

# ============================================================== 2. the guest's OS settings
if ($SkipGuestBase) { Phase 'guest base' 'skipped' } else {
    Say 'guest base (proxy, Windows Update, LanmanServer, loopback adapter)'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-guest-base.ps1'))
    $a = @((Format-GuestArg '-Proxy' $Proxy))
    if ($TimeZone) { $a += (Format-GuestArg '-TimeZone' $TimeZone) }
    if ($HardenSshd) { $a += '-HardenSshd' }
    if ($VerifyOnly) { $a += '-VerifyOnly' }
    $rc = Invoke-GuestScript 'install-guest-base.ps1' $a
    Phase 'guest base' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
    if ($rc -ne 0 -and -not $VerifyOnly) { Fail 'Guest base setup failed. Provisioning stopped.'; exit 4 }
    if ($HardenSshd -and -not $VerifyOnly) {
        Note 'The guest scheduled an SSH service restart. Waiting for it to answer.'
        Start-Sleep 30
        $probe = Invoke-GuestPs '$env:COMPUTERNAME'
        if (-not $probe) { Fail 'The guest did not answer after restarting the SSH service.'; exit 4 }
        Note 'The SSH key worked after the restart.'
    }
}

# ==================================================== 2b. make Windows believe it is online
# This phase needs the loopback adapter from the guest base. Run
# it before programs that sign in through Windows. Visual Studio
# 2022 reported 0x800713AB before it tried to connect. The fix
# makes Windows recognize the connection while traffic still uses
# the gateway proxy.
if ($SkipOnline) { Phase 'windows online' 'skipped' } else {
    Say 'windows online (NCSI, routing, AppContainer loopback, IPv6)'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-windows-online.ps1'))
    $rc = Invoke-GuestScript 'install-windows-online.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    # Status 4 means the script completed but Windows has not
    # reported internet access. Warn about Microsoft account
    # sign-in and continue with the other phases.
    Phase 'windows online' $(if ($rc -eq 0) { 'ok' }
                             elseif ($rc -eq 4) { 'applied, waiting for Windows to report internet access' }
                             else { "FAILED ($rc)" })
    if ($rc -eq 4) {
        Warn 'Windows has not reported internet access. Epic or Microsoft sign-in can fail.'
        Warn '  Windows checks again automatically. If sign-in still fails, rerun this phase or restart the guest.'
    } elseif ($rc -ne 0) {
        Warn 'Windows reports that it is offline. Microsoft account sign-in can fail.'
    }
}

# ============================================================== 3. the restricted tunnel key
if ($SkipTunnelKey) { Phase 'tunnel key' 'skipped' } elseif ($VerifyOnly) {
    $line = Invoke-GuestPs 'Get-Content (Join-Path $env:ProgramData "ssh\administrators_authorized_keys") | Select-String draugr-tunnel'
    if ($line) { Note 'the tunnel key is installed'; Phase 'tunnel key' 'ok' }
    else { Fail 'no draugr-tunnel line in the guest'; Phase 'tunnel key' 'missing' }
} else {
    Say 'the restricted tunnel key'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-tunnel-key.ps1'),
                   (Join-Path $PSScriptRoot 'guest\authorize-key.ps1'), "$TunnelKey.pub")
    $rc = Invoke-GuestScript 'install-tunnel-key.ps1' @("-PubKeyFile $($script:gdir.Win)\$(Split-Path "$TunnelKey.pub" -Leaf)")
    Phase 'tunnel key' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
    # Remove the uploaded key now so a reboot before cleanup cannot
    # leave it in the guest. Copy-ToGuest stopped on a failed upload.
    Invoke-GuestPs "Remove-Item '$($script:gdir.Win)\$(Split-Path "$TunnelKey.pub" -Leaf)' -Force -EA SilentlyContinue" | Out-Null
}

# ============================================================== 4. the gateway mound
# bin/dr-layer starts the gateway through dr-dep before it calls this
# script. Dependencies provide trust, a claim, cycle checks, and
# the process that keeps an idle mound running.
# This elevated script checks the gateway port. Start sandboxd from
# the ordinary WSL shell so that shell can still use it.
if ($SkipGateway) { Phase 'gateway' 'skipped' } else {
    Say 'the gateway mound'
    $moundUp = [bool](Get-NetTCPConnection -LocalPort $DrForgeProxyPort -State Listen -EA SilentlyContinue)
    if ($moundUp) {
        Note "Gateway port 127.0.0.1:$DrForgeProxyPort is listening."
        Phase 'gateway' 'ok'
    } else {
        Warn "Draugr found no listener on gateway port 127.0.0.1:$DrForgeProxyPort."
        Warn '  Check DRAUGR_REQUIRES and any gateway startup errors.'
        Warn '  Run dr-forge up from the Forge project, or run dr-up from the gateway project.'
        Phase 'gateway' 'DOWN'
    }
}

# ============================================================== 5. the tunnel supervisor
if ($SkipTunnel) { Phase 'tunnel' 'skipped' } else {
    Say 'the tunnel supervisor'
    if (-not $VerifyOnly) {
        # Use the shared tunnel entry point. It checks a working
        # forward before doing anything and leaves another VM's
        # forward in place.
        & (Join-Path $PSScriptRoot 'vm.ps1') -Mode tunnel -Vm $Vm -AdminKey $AdminKey |
            ForEach-Object { Note $_ }
    }
    # Wait up to 30 seconds for SSH to connect and bind the local forward.
    # A single check at five seconds once missed a working connection.
    foreach ($i in 1..30) {
        if (Get-NetTCPConnection -LocalPort $DrForgeUiaPort -State Listen -EA SilentlyContinue) { break }
        Start-Sleep 1
    }
    # The gateway publishes the Windows proxy and vault ports. The SSH
    # supervisor binds the local UIA and UE ports. Test the reverse
    # forwards from inside the guest during the egress phase.
    $ports = @{}
    foreach ($p in $DrForgeProxyPort, $DrForgeVaultPort, $DrForgeUiaPort, $DrForgeUePort) {
        $ports[$p] = [bool](Get-NetTCPConnection -LocalPort $p -State Listen -EA SilentlyContinue)
    }
    Note ("mound ports:   $DrForgeProxyPort=$(if ($ports[$DrForgeProxyPort]) {'up'} else {'down'}) $DrForgeVaultPort=$(if ($ports[$DrForgeVaultPort]) {'up'} else {'down'})")
    Note ("tunnel ports:  $DrForgeUiaPort=$(if ($ports[$DrForgeUiaPort]) {'up'} else {'down'}) $DrForgeUePort=$(if ($ports[$DrForgeUePort]) {'up'} else {'down'})")
    if (-not ($ports[$DrForgeProxyPort])) {
        Warn "Gateway port $DrForgeProxyPort is closed. Run dr-up from the gateway project."
    }
    if (-not ($ports[$DrForgeUiaPort])) {
        Warn "Draugr found no listener on tunnel port $DrForgeUiaPort."
        Warn "  Read $env:LOCALAPPDATA\Draugr\forge-tunnel.log."
        Warn '  Check the VM name in the last "supervisor started" line.'
        Warn '  A supervisor for a different VM can reserve the forwards while it waits for that VM.'
    }
    Phase 'tunnel' $(if ($ports[$DrForgeUiaPort]) { 'ok' } else { 'FAILED' })
}

# ============================================================== 6. egress, or stop
# Test the guest's connection before starting any downloads.
# This is the guest-side check corresponding to the gateway post-up hook.
Say 'egress from the guest'
Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\preflight.ps1'))
$rc = Invoke-GuestScript 'preflight.ps1'
# Exit 3 means the probe could not tell whether the guest can connect.
# Stop before the installs and report the probe failure.
Phase 'egress' $(if ($rc -eq 0) { 'ok' } elseif ($rc -eq 3) { 'UNPROVED' } else { 'FAILED' })
if ($rc -eq 3) {
    Fail 'The guest network check could not run. Provisioning stopped before the downloads.'
    Fail '  Read the preflight.ps1 output above for the cause.'
    exit 5
}
if ($rc -ne 0) {
    Fail 'The guest could not reach the download service. Provisioning stopped before the installs.'
    Fail '  Check the gateway in phase 4 and its tunnel in phase 5.'
    exit 5
}

# ============================================================== 7. MSYS2
# Install MSYS2 before the base packages so pacman is available.
# Its installer script pins the release and hash. It limits mirrors
# to repo.msys2.org, which the kit allows. The automation phase
# gets Python from uv and AutoHotkey from a ZIP file.
if ($SkipMsys2) { Phase 'msys2' 'skipped' } else {
    Say 'MSYS2, pinned to one host'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-msys2.ps1'))
    $rc = Invoke-GuestScript 'install-msys2.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'msys2' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
}

# ============================================================== 8. the package set
if ($SkipTools) { Phase 'base tools' 'skipped' } else {
    Say 'the base package set'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-base-tools.ps1'))
    $rc = Invoke-GuestScript 'install-base-tools.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'base tools' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
}

# ============================================================== 9. GUI automation
if ($SkipAutomation) { Phase 'automation' 'skipped' } else {
    Say 'GUI automation (UIA MCP server, AutoHotkey)'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-automation.ps1'))
    $a = @("-Port $McpPort", "-McpWindow $McpWindow")
    if ($VerifyOnly) { $a += '-VerifyOnly' }
    $rc = Invoke-GuestScript 'install-automation.ps1' $a
    Phase 'automation' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
}

# ============================================================== 9b. the desktop camera
# The MCP server controls the interactive desktop. A shell-only
# agent can still take a screenshot if the server is unavailable.
# install-shot.ps1 uses a scheduled task to capture the desktop
# from the interactive session.
if ($SkipShot) { Phase 'shot' 'skipped' } else {
    Say 'the desktop camera'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-shot.ps1'))
    $rc = Invoke-GuestScript 'install-shot.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'shot' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) } else { "FAILED ($rc)" })
}

# ============================================================== 9c. the script runner
# An agent reaching the guest over SSH has to get a script past four layers of
# quoting, and each separate command is a separate logon. install-exec.ps1
# installs draugr-exec, which takes the script on standard input instead and
# runs the whole of it in one logon.
if ($SkipExec) { Phase 'exec' 'skipped' } else {
    Say 'the script runner'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-exec.ps1'))
    $rc = Invoke-GuestScript 'install-exec.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'exec' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) } else { "FAILED ($rc)" })
}

# ============================================================= 9d. the visible runner
# A script an agent sends over SSH runs in session 0, which has no desktop. So a
# graphical program it starts, and any dialog that stops it, are invisible to the
# operator. install-visible.ps1 installs draugr-visible, which runs a job in
# session 1 in a window, and the scheduled task that gets it there.
if ($SkipVisible) { Phase 'visible' 'skipped' } else {
    Say 'the visible runner'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-visible.ps1'))
    $rc = Invoke-GuestScript 'install-visible.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'visible' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) } else { "FAILED ($rc)" })
}

# ============================================================== 10. the screen
# screen-access.ps1 verifies the vendor MSI on the host and copies it
# over SSH, so the guest does not need a vendor allowlist entry.
# Use -VncMsi for a local installer such as UltraVNC.
# Install the host viewer only with -InstallViewer because it needs UAC.
if ($SkipScreen) { Phase 'screen' 'skipped' } else {
    Say 'the screen (VNC)'
    $running = Invoke-GuestPs '(Get-Service tvnserver -EA SilentlyContinue).Status'
    if ($running -match 'Running') {
        Note 'tvnserver is already running in the guest'
        Phase 'screen' 'ok'
    } elseif ($VerifyOnly) {
        Fail 'no tvnserver in the guest'
        Phase 'screen' 'missing'
    } else {
        # Pass the password file from the credentials phase. Reuse
        # the SSH user and port that this run already checked.
        $a = @{ Vm = $Vm; AdminKey = $AdminKey; PassFile = $VncPassFile
                SshPort = $script:sshPort; GuestUser = $script:guestUser }
        if (-not $InstallViewer) { $a.SkipHostViewer = $true }
        if ($VncMsi) {
            if (-not (Test-Path $VncMsi)) { throw "-VncMsi does not exist: $VncMsi" }
            $a.Msi = $VncMsi
        }
        & (Join-Path $PSScriptRoot 'screen-access.ps1') @a | ForEach-Object { Note $_ }
        # Probe the guest again. LASTEXITCODE still describes
        # the last native command, not the PowerShell script.
        $after = Invoke-GuestPs '(Get-Service tvnserver -EA SilentlyContinue).Status'
        Phase 'screen' $(if ($after -match 'Running') { 'ok' } else { 'FAILED' })
        if (-not $InstallViewer) {
            Note 'The host viewer install was skipped. Run dr-forge screen to use an installed viewer.'
            Note '  If you use another viewer, connect it to 127.0.0.1:15900 after starting the forward.'
        }
    }
}

# ============================================================== 11. the vault (optional)
# The vault supplies a host asset library. Vault setup reboots the
# guest to release port 445. Check that the share is available first.
#
# A gateway with no vault directory leaves the Windows vault port unpublished.
# A gateway with no share password can publish that port without
# starting Samba. Check the listener and password file separately.
# Read the listener here because -SkipTunnel skips the earlier port table.
if ($SkipVault) { Phase 'vault' 'skipped' } else {
    Say 'the vault (optional)'
    $drives = Invoke-GuestPs '(Get-PSDrive -PSProvider FileSystem | ForEach-Object { $_.Name + "=" + $_.DisplayRoot }) -join ";"'
    # Match the UNC path on the host so SSH does not strip its backslashes.
    $mounted = ($drives | Where-Object { $_ -match '127\.0\.0\.1' }) -join ' '
    $smbUp = [bool](Get-NetTCPConnection -LocalPort $DrForgeVaultPort -State Listen -EA SilentlyContinue)
    $smbPass = "$env:USERPROFILE\.ssh\draugr_vault_smb.pass"
    if ($mounted) { Note "mounted: $mounted"; Phase 'vault' 'ok' }
    elseif ($VerifyOnly) { Note 'not mounted (mount-vault.ps1 runs once per session)'; Phase 'vault' 'not mounted' }
    elseif (-not $smbUp) {
        Note "Draugr skipped the vault phase because no service listens on 127.0.0.1:$DrForgeVaultPort."
        Note '  To add a vault, run dr-forge gateway <dir> --vault <path>.'
        Phase 'vault' 'no vault served'
    }
    elseif (-not (Test-Path $smbPass)) {
        # Keep the existing credential across rebuilds so the copy
        # stored in the guest stays valid. The gateway post-up hook
        # reads this file before starting the share.
        Note "Draugr skipped the vault phase because the share password file is missing at $smbPass."
        Note '  To use the vault, create the password file with the commands below.'
        Note '  Then run dr-up from the gateway project to apply the password.'
        Note '    $b = New-Object byte[] 18'
        Note '    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)'
        Note ("    [IO.File]::WriteAllText('{0}', ([Convert]::ToBase64String($b) -replace '[/+=]',''))" -f $smbPass)
        Phase 'vault' 'no share password'
    }
    else {
        Note 'Installing the vault credential and mount script in the guest.'
        # Supply the mandatory -User argument. A live run without it
        # stopped at "Supply values for the following parameters: User:".
        #
        # Catch, because the vault is optional. A failure here must not
        # end a run whose earlier phases succeeded.
        $vaultErr = $null
        try {
            & (Join-Path $PSScriptRoot 'vault-access.ps1') `
                -Vm $Vm -User $script:guestUser -AdminKey $AdminKey -SshPort $script:sshPort |
                ForEach-Object { Note $_ }
        } catch {
            $vaultErr = $_.Exception.Message
            Fail "  $vaultErr"
        }
        # Wait for the reboot because later phases need SSH.
        [void](Wait-GuestBack)

        # ASK THE GUEST WHAT IT HAS. This phase reported 'installed'
        # whatever happened, so a run that copied nothing still claimed a
        # vault, and the VS Code phase below then failed on a share that
        # was never set up. $LASTEXITCODE describes the last native
        # command, not the script above, so the only honest check is to
        # look for the two files. The screen phase has always probed for
        # its service the same way.
        $have = Invoke-GuestPs (
            "(Test-Path 'C:\ProgramData\draugr-vault\smb.pass') -and " +
            "(Test-Path 'C:\ProgramData\draugr-vault\mount-vault.ps1')")
        if ($vaultErr) {
            # A CAUGHT ERROR KEEPS THE PHASE FAILED. The probe below asks
            # only whether the two files are there, and files left by an
            # earlier run answer yes, so a run whose copy failed used to be
            # recorded as installed.
            Fail 'The vault step failed, so this phase is not installed.'
            Fail '  Any files in the guest are from an earlier run, not from this one.'
            Phase 'vault' 'FAILED'
        } elseif ($have -match 'True') {
            Note 'Run mount-vault.ps1 in each guest session that needs the vault.'
            Phase 'vault' 'installed'
        } else {
            Fail 'The vault files are not in the guest. The share is not set up.'
            Fail '  Expect the VS Code phase to fail too, because it reads the installer from the share.'
            Phase 'vault' 'FAILED'
        }
    }
}

# ============================================================== 11b. Visual Studio Code
# Run after vault setup so the guest can reuse the 233 MB installer.
# Without a cached copy, download it through the gateway.
# Install the editor in the base. Keep project-specific extensions
# such as Unreal Angelscript in the layer that needs them.
if ($SkipVsCode) { Phase 'vscode' 'skipped' } else {
    Say 'Visual Studio Code'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-vscode.ps1'))
    $rc = Invoke-GuestScript 'install-vscode.ps1' $(if ($VerifyOnly) { @('-VerifyOnly') } else { @() })
    Phase 'vscode' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) } else { "FAILED ($rc)" })
}

# ============================================================== 11c. .NET Framework 3.5
# Install .NET Framework 3.5 in the base if the user supplies a CAB
# with -NetFxSource. UE 4.27 setup asked for it in a test.
#
# Copy the CAB from the host, so the phase works without a vault.
# If the CAB is missing from the guest, report it in the summary.
# The user can retry after the rest of the base is ready.
if (-not $NetFxSource) {
    # Report when the user omitted the payload.
    Phase 'netfx3' 'not requested'
} else {
    Say '.NET Framework 3.5'
    # Stage under this run's directory so a previous CAB cannot stay
    # at a fixed C:\Windows\Temp\draugr-sxs path.
    $sxs = "$($script:gdir.Scp)/sxs"
    Invoke-GuestPs "New-Item -ItemType Directory -Force -Path '$($sxs -replace '/','\')' | Out-Null" | Out-Null
    # Copy the payload before sending the installer script.
    Copy-ToGuest @($netFxCab.FullName) "$sxs/"
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\install-netfx3.ps1'))
    $a = @("-Source $($sxs -replace '/','\')")
    if ($VerifyOnly) { $a += '-VerifyOnly' }
    $rc = Invoke-GuestScript 'install-netfx3.ps1' $a
    # If the script returns 2, the expected payload was absent.
    # Report that separately from a DISM failure.
    Phase 'netfx3' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) }
                     elseif ($rc -eq 2) { 'CAB file missing in the guest' }
                     else { "FAILED ($rc)" })
    Invoke-GuestPs "Remove-Item '$($sxs -replace '/','\')' -Recurse -Force -EA SilentlyContinue" | Out-Null
}

# ============================================================== 12. cleanup
# Clean the guest before writing its manifest. In verify mode,
# have cleanup report what it would do.
if ($SkipCleanup) { Phase 'cleanup' 'skipped' } else {
    Say 'cleanup'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\cleanup.ps1'))
    $rc = Invoke-GuestScript 'cleanup.ps1' $(if ($VerifyOnly) { @('-WhatIfOnly') } else { @() })
    Phase 'cleanup' $(if ($rc -eq 0) { $(if ($VerifyOnly) { 'reported' } else { 'ok' }) } else { "FAILED ($rc)" })

    # Cleanup empties C:\Windows\Temp, including this run's staging
    # directory. Recreate it before copying the manifest script.
    if (-not $VerifyOnly) {
        Invoke-Native { & ssh.exe -n -i $AdminKey -p $script:sshPort -o IdentitiesOnly=yes `
            -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
            "$($script:guestUser)@127.0.0.1" $script:gmk 2>&1 } | Out-Null
    }
}

# ============================================================== 13. the manifest
# Write and print the manifest after the other phases, including in verify mode.
if ($SkipManifest) { Phase 'manifest' 'skipped' } else {
    Say 'the manifest'
    Copy-ToGuest @((Join-Path $PSScriptRoot 'guest\write-manifest.ps1'))
    # Check the same port that the automation phase configured.
    $rc = Invoke-GuestScript 'write-manifest.ps1' @("-McpPort $McpPort", '-Print')
    Phase 'manifest' $(if ($rc -eq 0) { 'ok' } else { "FAILED ($rc)" })
}

# --- the directory of this run in the guest ----------------------------------------------------
# Remove the run directory after the last copy. An earlier layer-0
# kept the staged manifest script. Failure to clean up here does
# not change the result of the completed phases.
Invoke-Native { & ssh.exe -n -i $AdminKey -p $script:sshPort -o IdentitiesOnly=yes `
    -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o HostKeyAlias=draugr-$Vm `
    "$($script:guestUser)@127.0.0.1" (Get-GuestRmdirCommand $script:gdir.Win) 2>&1 } | Out-Null

# ============================================================== what is left to a human
Say 'summary'
# Use GetEnumerator() because a phase named keys can shadow the
# dictionary's Keys property and hide other rows.
$rows = @($script:done.GetEnumerator())
$w = ($rows | ForEach-Object { $_.Key.Length } | Measure-Object -Maximum).Maximum
foreach ($r in $rows) {
    $c = if ($r.Value -eq 'ok') { 'Green' } elseif ($r.Value -match 'FAIL|missing') { 'Red' } else { 'Yellow' }
    Write-Host ("  {0,-$w}  {1}" -f $r.Key, $r.Value) -ForegroundColor $c
}

Write-Host ''
$secrets = @()
if (Test-Path $AdminPassFile) { $secrets += "  Windows password  $AdminPassFile" }
# Report the saved VNC password path even if this run reused it.
# The guest stores its copy in the registry.
if (Test-Path $VncPassFile)   { $secrets += "  VNC password      $VncPassFile" }
if ($secrets) {
    Write-Host 'Password files for desktop access' -ForegroundColor Cyan
    $secrets | ForEach-Object { Write-Host $_ }
    Write-Host ''
}
# Show how to remove an extra desktop if the screen phase ran.
# Some boots add a second display. The manual fix needs an interactive
# session. An on-demand task that worked in older guests did not start
# in the layer VMs. An automated fix would need a logon task that sets
# the display layout explicitly. See docs/FORGE.md.
if (-not $SkipScreen) {
    Write-Host 'If the guest shows a second desktop, set it to use the larger display.' -ForegroundColor Cyan
    Write-Host '  1. In the guest, open Settings -> System -> Display or run ms-settings:display.'
    Write-Host '  2. Select Identify and read the number on the 1920x1080 display.'
    Write-Host '  3. Beside the display diagram, choose "Show only on N". Use the number you read for N.'
    Write-Host '     Leave the extra 1024x768 display off.'
    Write-Host '  Use Display settings. Win+P had no effect in a test on a guest with no internal panel.'
    Write-Host '  Windows saves this setting under HKLM\SYSTEM\...\GraphicsDrivers\Configuration.'
    Write-Host '  It applies after a restart and is part of layers built from this disk.'
    Write-Host ''
}
Write-Host 'Steps you can run after provisioning' -ForegroundColor Cyan
if (-not $NetFxSource) {
    Write-Host '  - If you need .NET Framework 3.5, find \sources\sxs\*netfx3*.cab in the guest''s Windows ISO.'
    Write-Host '    Run provision again with --netfx <path> to use that CAB.'
}
Write-Host '  - To add a VNC viewer on the host, use -InstallViewer and approve its UAC prompt.'
Write-Host '  - To make a frozen base from this disk, follow the dr-layer adopt steps in docs/FORGE.md.'
Write-Host '  - Use layers above this disk for the Epic account, Unreal Engine versions, and Visual Studio.'
if (-not $HardenSshd) {
    Write-Host '  - To turn off SSH password authentication in the guest, use -HardenSshd.'
}
$failed = @($rows | Where-Object { $_.Value -match 'FAIL' })
if ($failed.Count) { exit 1 }
