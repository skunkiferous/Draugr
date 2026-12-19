# guest.ps1: run commands, copy files, or manage SSH keys in a Forge VM.
# dr-forge runs this script on Windows.
#
# probe.ps1 only reads state. Keep commands that can change the guest here
# so a status probe can run while a layer is under construction.
#
# AppSandbox and its SSH relay listen on Windows loopback. WSL loopback
# refers to WSL, so this script uses SSH from Windows.
#
# bin/dr-forge wraps commands to preserve their exit status and encodes
# them as Base64. The guest decodes them after they pass through Bash,
# WSL, PowerShell, and SSH. The encoding keeps quotes and braces intact.
# In tests, PowerShell 5.1 removed braces from native command arguments.
# Feeding a multiline command to powershell -Command - also lost lines.
#
# Exit codes
#   10  AppSandbox did not answer.
#   11  The VM is missing or stopped.
#   12  The daemon reported no SSH port.
#   13  The admin key is missing.
#   Other codes come from ssh or scp. exec returns the guest command status.
param(
    [string]$Mode = '',
    [string]$Vm = '',
    [string]$Encoded = '',
    [string]$Local = '',
    [string]$Remote = '',
    [string]$AdminKey = "$env:USERPROFILE\.ssh\draugr_admin_ed25519",
    [int]$TimeoutSec = 15,
    [string]$KeyComment = '',
    # Automatic recovery can replace an existing entry only.
    [switch]$ReplaceOnly
)

# Validate arguments below. A [Parameter()] attribute makes the script
# cmdlet-bound. PowerShell then sees an empty $PSScriptRoot while it
# evaluates the default arguments.
if ($Mode -notin 'exec', 'push', 'pull', 'key-add', 'key-list', 'key-mounds', 'key-rm', 'key-rm-wsl') {
    Write-Error "guest.ps1: unknown mode '$Mode'"; exit 2
}
if (-not $Vm) { Write-Error 'guest.ps1: -Vm is required'; exit 2 }
if ($Mode -in 'key-add', 'key-rm' -and $KeyComment -cnotmatch '\A[A-Za-z0-9_.+][A-Za-z0-9_.+\-]*\z') {
    Write-Error 'guest.ps1: a valid -KeyComment is required'; exit 2
}
if ($Mode -in 'key-add', 'key-rm-wsl' -and (-not $Local -or -not (Test-Path -LiteralPath $Local -PathType Leaf))) {
    Write-Error "guest.ps1: $Mode needs a local public key file"; exit 2
}

# 'Continue', NOT 'Stop'. Under 'Stop', the stderr of a native command that
# arrives through the error stream becomes a TERMINATING error. Thus one
# information line from ssh stops the run before the output of the guest prints.
# A test in forge-engine-layer.ps1 showed this.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

function Fail([int]$code, [string]$msg, [string]$fix) {
    Write-Error "dr-forge: $msg"
    if ($fix) { [Console]::Error.WriteLine("  $fix") }
    exit $code
}

if ($Mode -eq 'key-rm-wsl') {
    function Get-PublicKeyBody([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
        $key = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ($key -and $key.Trim() -cmatch '\A(?:ssh|ecdsa|sk)-\S+[ \t]+([A-Za-z0-9+/]+={0,2})(?:[ \t]+[^\r\n]*)?\z') {
            $Matches[1]
        }
    }
    $wslBody = Get-PublicKeyBody $Local
    if (-not $wslBody) { Fail 2 'the WSL public key file does not contain one public key.' '' }
    $infrastructureFiles = @("$AdminKey.pub", "$env:USERPROFILE\.ssh\draugr_tunnel_ed25519.pub",
                             (Join-Path $env:ProgramData 'AppSandbox\ssh\id_appsandbox.pub'))
    foreach ($path in $infrastructureFiles) {
        if ($wslBody -ceq (Get-PublicKeyBody $path)) {
            Fail 2 'the supplied WSL public key is also a Forge infrastructure credential.' ''
        }
    }
}

# --- the daemon ---------------------------------------------------------------------------
# Call the daemon to test whether it responds. host.json alone can remain
# after a daemon stops unexpectedly.
$hostJson = Join-Path $env:ProgramData 'AppSandbox\host.json'
if (-not (Test-Path $hostJson)) {
    Fail 10 'the AppSandbox daemon does not run (no host.json).' 'start it, or run dr-forge doctor to see the whole chain.'
}
try {
    $h = Get-Content $hostJson -Raw | ConvertFrom-Json
    $null = Invoke-RestMethod -Uri "$($h.endpoint)/v1/version" -TimeoutSec 5 `
                -Headers @{ Authorization = "Bearer $($h.token)" }
} catch {
    Fail 10 'host.json is there, but nothing answers. The last daemon died, and did not exit.' 'start AppSandbox again. dr-forge status reports this as a stale daemon.'
}

function Asb([string]$Path) {
    Invoke-RestMethod -Uri "$($h.endpoint)/v1$Path" -TimeoutSec $TimeoutSec `
        -Headers @{ Authorization = "Bearer $($h.token)" }
}

# --- the VM -------------------------------------------------------------------------------
try { $st = Asb "/vms/$Vm" } catch {
    $known = ''
    try { $known = (@((Asb '/vms').vms | ForEach-Object { $_.name }) -join ' ') } catch { }
    Fail 11 "the daemon knows no VM called '$Vm'." $(if ($known) { "registered: $known" } else { 'no VMs are registered.' })
}
if (-not $st.running) {
    Fail 11 "the VM '$Vm' is registered, but does not run (state=$($st.state))." 'start it:  dr-forge up'
}

# --- the port, read now and never cached --------------------------------------------------
# Read the current port from the daemon. The port in vms.cfg can be stale.
# Tests recorded port changes while sshState stayed at 2.
try { $si = Asb "/vms/$Vm/sshInfo" } catch { $si = $null }
if (-not $si -or -not $si.port) {
    Fail 12 "the daemon reports no ssh port for '$Vm'." 'The guest can still be starting. Run dr-forge status to see the relay.'
}
$port = [int]$si.port
$user = if ($si.user) { $si.user } else { 'forge' }

if (-not (Test-Path $AdminKey)) {
    Fail 13 "the admin ssh key is missing: $AdminKey" 'Give the key path with -AdminKey or run dr-layer provision to create it.'
}

# Shared by all three. StrictHostKeyChecking=accept-new, not `no`. The relay
# port changes, so a pinned key for 127.0.0.1:<port> is more often wrong than
# correct. But a CHANGED key on a port must still fail.
$common = @('-i', $AdminKey, '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes',
            # HostKeyAlias. SSH RECORDS THE HOST KEY FOR THE VM, not for a port.
            # Both ports of Draugr are shared. The SSH port is pinned on purpose, and
            # the daemon can change the relay port. One address for several
            # guests is exactly what known_hosts warns about. accept-new accepts
            # an UNKNOWN host, and correctly refuses a CHANGED one. Thus ssh
            # refuses the second guest, and each test through it blames the far
            # end. A TEST SHOWED THIS, see docs/FORGE.md. $Vm cannot be empty
            # here. The daemon lookup above fails with code 11 before something
            # reaches ssh.
            '-o', 'StrictHostKeyChecking=accept-new', '-o', "HostKeyAlias=draugr-$Vm",
            '-o', "ConnectTimeout=$TimeoutSec")

if ($Mode -eq 'exec') {
    if (-not $Encoded) { Fail 2 'guest.ps1: -Mode exec needs -Encoded' '' }
    # -n, so that ssh does not read the stdin of this process. This code cannot
    # promise a correct pipe of input through five parsers, so it does not offer
    # it. dr-forge documents that exec sends no stdin. You can work with that
    # limit. A pipe that silently damages a byte stream is worse. -OutputFormat
    # Text, and it is not only for looks. A TEST WITH THE LIVE GUEST showed
    # this. PowerShell sees that its stderr is a pipe, not a console, and
    # SERIALIZES it. Thus a command whose stderr is not empty comes back as
    #
    #     #< CLIXML
    #     <Objs Version="1.1.0.1" ...><S S="Error">git : fatal: not a git repository ...
    #
    # The error is in there, as XML with _x000D__x000A_ for each newline. Nobody
    # can read that message. Text makes it a plain stream again. The mock cannot
    # catch this. For a receiver that is not a terminal, the real powershell
    # decides the form of its own output.
    & ssh.exe -n @common -p $port "$user@127.0.0.1" `
        "powershell -NoProfile -OutputFormat Text -EncodedCommand $Encoded"
    exit $LASTEXITCODE
}

if ($Mode -like 'key-*') {
    . "$PSScriptRoot\guestexec.ps1"
    $runDir = New-GuestRunDir
    $guestScripts = Join-Path $PSScriptRoot 'guest'
    $sshTarget = "$user@127.0.0.1"

    function Copy-ToGuest([string]$Source, [string]$Name) {
        & scp.exe @common -P $port -- $Source "${sshTarget}:$($runDir.Scp)/$Name"
        if ($LASTEXITCODE -ne 0) { Fail $LASTEXITCODE "could not copy '$Name' into '$Vm'." '' }
    }

    function Invoke-GuestScript([string]$Name, [string]$ScriptArgs) {
        Copy-ToGuest (Join-Path $guestScripts $Name) $Name
        & ssh.exe -n @common -p $port $sshTarget (Get-GuestRunCommand "$($runDir.Win)\$Name" $ScriptArgs)
    }

    & ssh.exe -n @common -p $port $sshTarget (Get-GuestMkdirCommand $runDir.Win)
    if ($LASTEXITCODE -ne 0) { Fail $LASTEXITCODE "could not create a temporary directory in '$Vm'." '' }
    try {
        switch ($Mode) {
            'key-add' {
                Copy-ToGuest $Local 'mound.pub'
                # The name differs from the parameter in more than its case.
                # PowerShell matches variable names without case, so
                # '$replaceOnly' would be the switch itself, and the string
                # would not convert to its type. tests/lint-param-case.sh
                # checks every parameter switch for that collision.
                $replaceArg = if ($ReplaceOnly) { ' -ReplaceOnly' } else { '' }
                Invoke-GuestScript 'authorize-key.ps1' "-PubKeyFile $($runDir.Win)\mound.pub -ReplaceComment draugr-mound:$KeyComment$replaceArg"
            }
            'key-list' { Invoke-GuestScript 'authorize-key.ps1' '-List' }
            # Return the managed entries and key data for comparison.
            'key-mounds' { Invoke-GuestScript 'authorize-key.ps1' '-ListMoundKeys' }
            'key-rm' {
                Copy-ToGuest (Join-Path $guestScripts 'authorize-key.ps1') 'authorize-key.ps1'
                Invoke-GuestScript 'revoke-key.ps1' "-Comment $KeyComment"
            }
            'key-rm-wsl' {
                Copy-ToGuest $Local 'wsl.pub'
                Copy-ToGuest (Join-Path $guestScripts 'authorize-key.ps1') 'authorize-key.ps1'
                Invoke-GuestScript 'revoke-key.ps1' "-WslPubKeyFile $($runDir.Win)\wsl.pub"
            }
        }
        $code = $LASTEXITCODE
    } finally {
        & ssh.exe -n @common -p $port $sshTarget (Get-GuestRmdirCommand $runDir.Win)
    }
    exit $code
}

# --- push and pull ------------------------------------------------------------------------
# scp, not the vault. The guest mounts the vault READ-ONLY, on purpose. Fab
# assets have executable code, and the host opens the same cache. Thus the vault
# is not a transfer channel, in either direction.
#
# -P, upper case, for scp. ssh above takes -p. They are different flags, on
# purpose. If you swap them, you get "ssh: Could not resolve hostname", with no
# sign of the cause.
#
# The remote path has FORWARD slashes. scp splits a target at the first colon
# after the host, so forge@127.0.0.1:C:/Users/forge/x parses correctly.
# Backslashes in it are lost somewhere between here and the far end.
if (-not $Local)  { Fail 2 "guest.ps1: -Mode $Mode needs -Local" '' }
if (-not $Remote) { Fail 2 "guest.ps1: -Mode $Mode needs -Remote" '' }
$remotePath = $Remote -replace '\\', '/'
$target = "{0}@127.0.0.1:{1}" -f $user, $remotePath

# Always -r, so that a directory works, and the caller does not have to say what
# kind of path it is. scp also accepts it for a plain file.
if ($Mode -eq 'push') {
    if (-not (Test-Path $Local)) { Fail 2 "nothing to push: $Local does not exist" '' }
    & scp.exe -r @common -P $port -- $Local $target
} else {
    & scp.exe -r @common -P $port -- $target $Local
}
exit $LASTEXITCODE
