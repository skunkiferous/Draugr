#!/usr/bin/env bats
# Tests for dr-forge commands, guest connections, and the optional Forge configuration.
#
# dr-forge calls the Windows side through powershell.exe. The mock
# receives those calls and their arguments, so this suite runs without
# Windows. It also checks the encoding for commands that cross several shells.
#
# Set WSL_DISTRO_NAME to exercise the \\wsl.localhost path for a Linux
# checkout. The mock accepts the same Windows path forms as the real
# bridge. tests/paths.bats checks the conversions directly.

load helper

setup() {
    dr_test_setup
    export WSL_DISTRO_NAME=Test
    export DRAUGR_FORGE=mock-vm
    # Give doctor an SSH alias for checks 9 and 10. Tests for a
    # missing alias unset it.
    export DR_MOCK_SSH_ALIAS=host.docker.internal:18022
    # Start outside Git so no project configuration applies by default.
    cd "$DR_TMP" || return 1
}

teardown() { dr_test_teardown; }

# Copy the probe fixture and change only the facts relevant to a test.
# Remove old facts for overwritten names. dr-forge reads the last
# value in an array, but dr_forge_far_end_running looks for a whole
# line. Leaving both vm_running=yes and vm_running=no can give
# callers different answers.
probe_with() {
    DR_MOCK_PROBE="$DR_TMP/probe.txt"
    export DR_MOCK_PROBE
    local base="$DR_TMP/probe.base" o k
    cat > "$base" <<EOF
vm=mock-vm
daemon=up
daemon_version=AppSandbox 0.1.8
vm_state=online
vm_running=yes
vm_agent=yes
ssh_port=57350
ssh_user=forge
ssh_listening=yes
port_18888=up
port_18445=up
port_18765=up
port_18000=up
port_18022=up
port_18022_far=SSH-2.0-OpenSSH_for_Windows_10.0
tunnel_task=Running
EOF
    cp "$base" "$base.keep"
    for o in "$@"; do
        k=${o%%=*}
        grep -v "^$k=" "$base.keep" > "$base.next" || true
        mv "$base.next" "$base.keep"
    done
    { cat "$base.keep"; printf '%s\n' "$@"; } > "$DR_MOCK_PROBE"
}

# --- the opt-in gate --------------------------------------------------------

@test "dr-forge: returns status 1 without a configured VM" {
    run env -u DRAUGR_FORGE dr-forge
    [ "$status" -eq 1 ]
    [[ "$output" == *"no forge is configured"* ]]
    [[ "$output" == *DRAUGR_FORGE* ]]
}

# Report an untrusted file that sets DRAUGR_FORGE. Treating the
# skipped setting as unset sends the user to the wrong place.
@test "dr-forge: names the untrusted file that sets DRAUGR_FORGE" {
    local repo
    repo=$(dr_make_repo forgerepo)
    printf 'DRAUGR_FORGE=from-the-conf\n' > "$repo/.draugr.conf"
    cd "$repo"
    run env -u DRAUGR_FORGE dr-forge
    [ "$status" -eq 1 ]
    [[ "$output" == *"not trusted"* ]]
    [[ "$output" == *.draugr.conf* ]]
    [[ "$output" == *dr-trust* ]]
}

# --- mound keys ------------------------------------------------------------

@test "dr-forge: the mound SSH block uses the mound's identity and proxy" {
    local block="$DR_ROOT/share/ssh-config-forge-mound.snippet"
    grep -Fx 'Host *.forge' "$block"
    grep -Fx '    HostName host.docker.internal' "$block"
    grep -Fx '    Port 18022' "$block"
    grep -Fx '    User forge' "$block"
    grep -Fx '    IdentityFile ~/.ssh/draugr_forge' "$block"
    grep -Fx '    IdentitiesOnly yes' "$block"
    grep -Fx '    UserKnownHostsFile ~/.ssh/draugr_forge_known_hosts' "$block"
    grep -Fx '    StrictHostKeyChecking accept-new' "$block"
    grep -Fx '    ProxyCommand socat - PROXY:gateway.docker.internal:%h:%p,proxyport=3128' "$block"
}

@test "dr-forge key: routes list and revoke to the selected guest" {
    run dr-forge key list
    [ "$status" -eq 0 ]
    grep -F -- '-Mode key-list -Vm mock-vm' "$DR_MOCK_LOG"
    run dr-forge key rm draugr-testrepo
    [ "$status" -eq 0 ]
    grep -F -- '-Mode key-rm -Vm mock-vm -KeyComment draugr-testrepo' "$DR_MOCK_LOG"
    run dr-forge key typo
    [ "$status" -ne 0 ]
    [[ "$output" == *'dr-forge key add | list | rm'* ]]
}

@test "dr-forge key add: the guest authorizes by replacing the mound comment" {
    grep -F -- '-ReplaceComment draugr-mound:$KeyComment' "$DR_ROOT/lib/forge/guest.ps1"
}

forge_key_mound() {
    local repo
    repo=$(dr_make_repo testrepo)
    cd "$repo" || return 1
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    mkdir -p "$HOME/.ssh"
    printf 'Host unrelated\n    HostName example.test\n' > "$HOME/.ssh/config"
}

@test "dr-forge key add: keeps the private key in the mound and is safe to repeat" {
    forge_key_mound
    run dr-forge key add
    [ "$status" -eq 0 ]
    [[ "$output" == *'ssh mock-vm.forge'* ]]
    [[ "$output" == *'Draugr transferred only the public key.'* ]]
    [[ "$output" != *'OPENSSH PRIVATE KEY'* ]]
    [ -s "$HOME/.ssh/draugr_forge" ]
    [ -s "$HOME/.ssh/draugr_forge.pub" ]
    grep -E -- '-Mode key-add -Vm mock-vm -KeyComment draugr-testrepo -Local .*tmp' "$DR_MOCK_LOG"
    cp "$HOME/.ssh/draugr_forge.pub" "$DR_TMP/key.pub"
    cp "$HOME/.ssh/config" "$DR_TMP/ssh-config"

    run dr-forge key add
    [ "$status" -eq 0 ]
    cmp "$HOME/.ssh/draugr_forge.pub" "$DR_TMP/key.pub"
    cmp "$HOME/.ssh/config" "$DR_TMP/ssh-config"
    grep -Fx '    HostName example.test' "$HOME/.ssh/config"
    grep -Fx '    IdentitiesOnly yes' "$HOME/.ssh/config"
}

@test "dr-forge key add: a failed client config install never authorizes the public key" {
    forge_key_mound
    rm "$HOME/.ssh/config"
    mkdir "$HOME/.ssh/config"
    run dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *'could not install SSH config'* ]]
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG"
}

@test "dr-forge key add: never sends malformed key output to the guest or terminal" {
    forge_key_mound
    printf 'placeholder private key\n' > "$HOME/.ssh/draugr_forge"
    printf '%s\n' '-----BEGIN OPENSSH PRIVATE KEY-----' > "$HOME/.ssh/draugr_forge.pub"
    run dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *'did not return a single Ed25519 public key'* ]]
    [[ "$output" != *'OPENSSH PRIVATE KEY'* ]]
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG"
}

@test "dr-forge key add: refuses a stopped mound or VM and a forward for another VM" {
    forge_key_mound
    run env DR_MOCK_STATE=stopped dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *'Run dr-up in this project first'* ]]

    probe_with vm_running=no
    run dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *'dr-forge up'* ]]

    probe_with fwd_vm=other-vm
    run dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *"18022 serves 'other-vm'"* ]]
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
    [ ! -e "$HOME/.ssh/draugr_forge" ]
}

@test "dr-forge doctor: points a running project mound without a key to key add" {
    forge_key_mound
    run env DRAUGR_WIN_REACH=18022 dr-forge doctor
    [[ "$output" == *'has no Forge SSH key. Run dr-forge key add'* ]]

    run env DR_MOCK_STATE=stopped DRAUGR_WIN_REACH=18022 dr-forge doctor
    [[ "$output" != *'has no Forge SSH key'* ]]
}

@test "dr-forge doctor: reports approved, missing and private gateway mounts and a stale vault credential" {
    forge_key_mound
    cat > .draugr.conf <<'EOF'
DRAUGR_WIN_PUBLISH='18888:8888'
DRAUGR_MOUNTS='/mnt/d/VaultHolder:ro /mnt/c/TabuLua:ro /mnt/c/Missing:ro /mnt/c/Private:ro'
DRAUGR_FORGE_EXPORTS='/mnt/c/TabuLua /mnt/c/Missing'
EOF
    dr-trust --yes .draugr.conf
    mkdir -p "$DR_MOCK_MOUND/etc/samba" "$DR_TMP/smbbin"
    cat > "$DR_MOCK_MOUND/etc/samba/smb.conf" <<'EOF'
[vault]
   path = /d/VaultHolder
# >>> draugr read-only mounts >>>
[mount-tabulua]
   path = /c/TabuLua
# <<< draugr read-only mounts <<<
EOF
    cat > "$DR_TMP/smbbin/testparm" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *--section-name=vault*) printf '/d/VaultHolder\n' ;;
    *) cat "${@: -1}" ;;
esac
EOF
    printf '#!/usr/bin/env bash\n[ "$*" = "-x smbd" ]\n' > "$DR_TMP/smbbin/pgrep"
    chmod +x "$DR_TMP/smbbin/"*
    export PATH="$DR_TMP/smbbin:$PATH"
    export USERPROFILE='C:\Draugr-doctor-test-missing-profile'

    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"'/mnt/d/VaultHolder' is configured as 'vault'"* ]]
    [[ "$output" == *"'/mnt/c/TabuLua' is configured as 'mount-tabulua'"* ]]
    [[ "$output" == *"'/mnt/c/Missing' has no managed share"* ]]
    [[ "$output" == *"'/mnt/c/Private' has no approved export"* ]]
    [[ "$output" == *'runs with a vault share but no password file'* ]]

    run env DR_MOCK_STATE=stopped dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" != *'gateway SMB mount'* && "$output" != *'no password file'* ]]
}

# --- status and doctor ------------------------------------------------------

@test "dr-forge status: reports the chain the probe described" {
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"forge mock-vm"* ]]
    [[ "$output" == *"AppSandbox 0.1.8"* ]]
    [[ "$output" == *"18765=up"* ]]
}

@test "dr-forge doctor: every host-side link healthy exits 0" {
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"each link on the host side is healthy"* ]]
}

# The logon task can name an old VM. Check which VM the live
# supervisor serves so a stale task alone cannot fail doctor.
@test "dr-forge doctor: reports a stale logon task without failing" {
    probe_with 'tunnel_vm=layer-2-ue426' 'fwd_vm=mock-vm' 'tunnel_mutex=visible'
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"logon task is registered for 'layer-2-ue426'"* ]]
    [[ "$output" != *"guest proxy is unavailable"* ]]
}

@test "dr-forge doctor: fails when the forwards belong to a different VM" {
    probe_with 'tunnel_vm=mock-vm' 'fwd_vm=other-vm'
    run dr-forge doctor
    [ "$status" -ne 0 ]
    [[ "$output" == *"serving other-vm"* ]]
    [[ "$output" == *"connection check(s) failed"* ]]
}

# forward.ps1 builds the refusal for the wrong VM. It names
# the supervisor and whether it holds the port. The PowerShell
# tests run the helper directly. This checks that vm.ps1 calls it.
@test "vm.ps1: uses forward.ps1 for the refusal when the forward serves another VM" {
    local p="$DR_ROOT/lib/forge/vm.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF "Join-Path \$PSScriptRoot 'forward.ps1'"
    printf '%s\n' "$code" | grep -qF 'Fail 12 (Get-ForwardOwnerRefusal $own $Vm $ForwardPort)'
    # Check that the old inline messages are gone.
    ! printf '%s\n' "$code" | grep -qF 'End it first' || return 1
    ! printf '%s\n' "$code" | grep -qF 'Its ssh child' || return 1
    ! printf '%s\n' "$code" | grep -qF "holds 127.0.0.1:\$ForwardPort" || return 1
}

# A session 0 process can hide its command line. probe.ps1 then
# reads the supervisor claim file. If that file is missing too,
# doctor still checks whether the forwards work.
@test "dr-forge doctor: an unreadable supervisor pin does not fail link 7" {
    probe_with 'fwd_vm=unreadable' 'tunnel_vm=mock-vm'
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"serving unreadable"* ]]
}

@test "dr-forge status: reports missing guest access when no supervisor holds the forwards" {
    probe_with 'port_18765=down' 'port_18000=down'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing holds the tunnel forwards"* ]]
    [[ "$output" == *"guest proxy is unavailable"* ]]
}

# --- Report the SSH forward on port 18022 ----------------------------------
#
# Git and data transfers use port 18022. Test how status shows
# the guest's reply. Separate PowerShell tests cover the probe.

@test "dr-forge status: the tunnel ports row names 18022 and its far end" {
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"18022=up"* ]]
    [[ "$output" == *"guest sshd answered"* ]]
}

# The supervisor can hold a local port when the guest is silent.
# Report that state so an open port alone does not look healthy.
@test "dr-forge status: reports silence from the guest on an open forward" {
    probe_with 'port_18022_far=silent'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"guest SSH did not answer"* ]]
}

# Report a different banner separately from no response.
@test "dr-forge status: reports a non-SSH reply on port 18022" {
    probe_with 'port_18022_far=other: HTTP/1.1 400 Bad Request'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"unexpected response from the guest"* ]]
    [[ "$output" == *"400 Bad Request"* ]]
}

# Use source checks for the Windows probe. Strip comments so a
# comment naming the port cannot pass by itself.
@test "probe: includes the data forward on port 18022" {
    local p="$DR_ROOT/lib/forge/probe.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qE 'foreach \(\$p in .*18022'
}

# Limit the total banner read, not only individual socket reads.
# ReceiveTimeout alone can let a slow stream hold the probe open.
# Check for the total deadline and byte limit. forge-ps.bats
# runs Read-BannerLine against a stream.
@test "probe: limits the total time and size of the banner read" {
    local p="$DR_ROOT/lib/forge/probe.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF 'AsyncWaitHandle.WaitOne(2000)'
    printf '%s\n' "$code" | grep -qF 'ReceiveTimeout = 2000'
    # Check both the deadline and the byte limit.
    printf '%s\n' "$code" | grep -qF 'Read-BannerLine $cli.GetStream() 2000 255'
    # Make sure no call can read a line without those limits.
    ! printf '%s\n' "$code" | grep -qF 'ReadLine()' || return 1

    # An incomplete prefix such as "SSH-" does not identify a live guest.
    printf '%s\n' "$code" | grep -qF "did not receive a complete line"

    # Emit filters the banner before it reaches the terminal.
    printf '%s\n' "$code" | grep -qF 'Format-ProbeField $v'
}

# The probe and status must agree on all three values. This
# suite substitutes a mock for the live probe.
@test "probe and status agree on the three answers from 18022" {
    local p="$DR_ROOT/lib/forge/probe.ps1" f="$DR_ROOT/bin/dr-forge" pc fc
    pc=$(grep -vE '^[[:space:]]*#' "$p")
    fc=$(grep -vE '^[[:space:]]*#' "$f")
    printf '%s\n' "$pc" | grep -qF "Emit 'port_18022_far' 'silent'"
    printf '%s\n' "$pc" | grep -qF 'other: $banner'
    printf '%s\n' "$pc" | grep -qF "match '^SSH-'"
    printf '%s\n' "$fc" | grep -qF 'silent)'
    printf '%s\n' "$fc" | grep -qF 'other:*)'
}

# Use the banner to show a silent far end even without --deep.
@test "dr-forge doctor: reports a silent guest on port 18022 without --deep" {
    probe_with 'port_18022_far=silent'
    run dr-forge doctor
    [[ "$output" == *"the guest SSH server did not answer"* ]]
}

# --- Report the optional logon task ----------------------------------------
#
# dr-forge up starts the supervisor directly. A Windows logon
# task can be absent while the Forge runs normally.

@test "dr-forge status: accepts a missing task when the supervisor holds the forwards" {
    probe_with 'tunnel_task=absent' 'fwd_vm=mock-vm'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"no logon task"* ]]
    [[ "$output" == *"live supervisor serves 'mock-vm'"* ]]
}

# Report the missing port holder when the supervisor is absent.
@test "dr-forge status: reports that no process holds the forwards" {
    probe_with 'tunnel_task=absent' 'port_18765=down' 'port_18000=down' 'port_18022=down'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"No supervisor holds the tunnel"* ]]
    [[ "$output" == *"no logon task"* ]]
}

# A claim can exist while the supervisor waits to reconnect.
@test "dr-forge status: reports a supervisor that has a claim without a task" {
    probe_with 'tunnel_task=absent' 'sup_vm=mock-vm' 'sup_pid=4242'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"no logon task"* ]]
    [[ "$output" == *"4242"* ]]
}

@test "dr-forge doctor: an absent task is called optional, with the chain green" {
    probe_with 'tunnel_task=absent' 'fwd_vm=mock-vm'
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"logon task is optional"* ]]
}

@test "dr-forge status: a second supervisor in another session is reported" {
    probe_with 'fwd_vm=mock-vm' 'tunnel_vm=mock-vm' 'tunnel_mutex=other-session'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"second tunnel supervisor"* ]]
}

# Git and data transfers need an SSH alias. Check it before
# the user reaches a "could not resolve hostname" error.
@test "dr-forge doctor: a missing ssh alias is a failing link" {
    unset DR_MOCK_SSH_ALIAS
    run dr-forge doctor
    [ "$status" -ne 0 ]
    [[ "$output" == *"SSH has no route for mock-vm.forge"* ]]
}

# Point the user to the command that writes the shared Host *.forge
# block. There is no separate block to maintain for every VM.
@test "dr-forge doctor: gives the setup command when an alias is missing" {
    unset DR_MOCK_SSH_ALIAS
    run dr-forge doctor
    [[ "$output" == *"dr-setup --forge"* ]]
    # Check that the message no longer prints the old Host block.
    [[ "$output" != *"HostName host.docker.internal"* ]]
    [[ "$output" != *"IdentitiesOnly"* ]]
    [[ "$output" != *"socat"* ]]
}

@test "dr-forge doctor: with the alias defined, link 9 passes" {
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *"host.docker.internal:18022 via the mound"* ]]
    [[ "$output" != *"Host mock-vm"* ]]
}

@test "dr-forge doctor --deep: connects using the configured alias" {
    run dr-forge doctor --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *"10 WSL reaches the VM"* ]]
    [[ "$output" == *"a command ran over the alias"* ]]
}

# A bound port can answer but reject channels under older
# permitopen options from SSH authentication. The supervisor
# log can explain that failure.
@test "dr-forge doctor --deep: points to the supervisor log for a forward that rejects traffic" {
    export DR_MOCK_SSH_CHAIN=no
    run dr-forge doctor --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *"10 WSL reaches the VM"* ]]
    [[ "$output" == *"administratively prohibited"* ]]
    [[ "$output" == *"forge-tunnel.log"* ]]
    [[ "$output" != *"Check the gateway port and tunnel supervisor in steps 6 and 7"* ]]
}

# Every Forge alias can resolve to the pinned port on Windows.
# One test for the stopped ue-427-test ran a command in test.
# Require the expected VM and forward before testing SSH.
@test "dr-forge doctor --deep: fails the guest connection check for a stopped VM" {
    probe_with 'vm_running=no' 'vm_state=stopped'
    run dr-forge doctor --deep
    [[ "$output" == *"10 WSL reaches the VM"* ]]
    [[ "$output" == *"is stopped. Port 18022 can lead to another VM"* ]]
    # Make sure the report never claims it reached this VM.
    [[ "$output" != *"ok   10"* ]]
}

@test "dr-forge doctor --deep: fails the guest connection check when the forward serves another VM" {
    probe_with 'fwd_vm=some-other-vm'
    run dr-forge doctor --deep
    [[ "$output" == *"The 18022 forward serves 'some-other-vm'"* ]]
    [[ "$output" != *"ok   10"* ]]
}

# Git and data transfers would use that same alias. Warn that
# the forward currently points to the other guest.
@test "dr-forge doctor: a forward serving another VM warns that git and data point at it" {
    probe_with 'fwd_vm=some-other-vm'
    run dr-forge doctor --deep
    [[ "$output" == *"now serves 'some-other-vm'"* ]]
    [[ "$output" == *"Wait to use dr-sync, dr-send, dr-merge, or dr-data"* ]]
    [[ "$output" == *dr-data* ]]
}

# If an earlier link fails, keep the general recovery advice.
@test "dr-forge doctor --deep: with the supervisor down, link 10 keeps the general advice" {
    export DR_MOCK_SSH_CHAIN=no
    probe_with 'port_18765=down'
    run dr-forge doctor --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *"Check the gateway port and tunnel supervisor in steps 6 and 7"* ]]
    [[ "$output" != *"administratively prohibited"* ]]
}

# A guest can inherit the base image's computer name. Report that
# difference so the user can identify the guest.
@test "dr-forge status --deep: a guest name that differs from the VM is reported" {
    probe_with 'guest_name=layer-0' 'fwd_vm=mock-vm' 'tunnel_vm=mock-vm' 'ssh_exec=yes' 'guest_egress=yes'
    run dr-forge status --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *"layer-0"* ]]
    [[ "$output" == *"the VM is mock-vm"* ]]
}

# Use commands available in Draugr to rename the guest. The
# earlier hint depended on a different checkout.
@test "dr-forge doctor --deep: prints the Draugr commands to rename the guest" {
    probe_with 'guest_name=layer-0' 'fwd_vm=mock-vm' 'tunnel_vm=mock-vm' 'ssh_exec=yes' 'guest_egress=yes'
    run dr-forge doctor --deep
    [[ "$output" == *"calls itself 'layer-0'"* ]]
    [[ "$output" == *"dr-forge exec Rename-Computer"* ]]
    [[ "$output" == *"dr-forge down"* ]]
    [[ "$output" != *set-computer-name.ps1* ]]
}

# Windows can report COMPUTERNAME in uppercase. Compare the
# names without requiring the same case.
@test "dr-forge status --deep: compares guest and VM names without requiring the same case" {
    probe_with 'guest_name=MOCK-VM' 'fwd_vm=mock-vm' 'tunnel_vm=mock-vm' 'ssh_exec=yes' 'guest_egress=yes'
    run dr-forge status --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *MOCK-VM* ]]
    [[ "$output" != *"the VM is mock-vm"* ]]
    [[ "$output" != *"calls itself"* ]]
}

# --- exec -------------------------------------------------------------------

@test "dr-forge exec: refuses with no command, and says how it is joined" {
    run dr-forge exec
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs a command"* ]]
    [[ "$output" == *"joins the arguments with spaces to form one PowerShell command"* ]]
}

# Decode the guest command to check that it survived encoding.
@test "dr-forge exec: the command crosses as UTF-16LE base64" {
    run dr-forge exec Get-ChildItem 'C:\ForgeAssets'
    [ "$status" -eq 0 ]
    local b64 decoded
    b64=$(sed -n 's/.*-Encoded \([A-Za-z0-9+/=]*\).*/\1/p' "$DR_MOCK_LOG")
    [ -n "$b64" ]
    decoded=$(printf '%s' "$b64" | base64 -d | iconv -f UTF-16LE -t UTF-8)
    [[ "$decoded" == *"Get-ChildItem C:\\ForgeAssets"* ]]
}

# PowerShell -EncodedCommand can exit 0 for a cmdlet error.
# The guest wrapper checks both PowerShell and native exit signals.
@test "dr-forge exec: the wrapper carries the guest's exit code out" {
    run dr-forge exec Get-Date
    [ "$status" -eq 0 ]
    local decoded
    decoded=$(sed -n 's/.*-Encoded \([A-Za-z0-9+/=]*\).*/\1/p' "$DR_MOCK_LOG" |
              base64 -d | iconv -f UTF-16LE -t UTF-8)
    [[ "$decoded" == *'$global:LASTEXITCODE = 0'* ]]
    [[ "$decoded" == *'$ok = $?; $code = $LASTEXITCODE'* ]]
    [[ "$decoded" == *'if ($code) { exit $code }'* ]]
    [[ "$decoded" == *'if (-not $ok) { exit 1 }'* ]]
}

# Keep a failing guest exit status visible to the caller.
@test "dr-forge exec: returns the nonzero exit code from the guest" {
    export DR_MOCK_GUEST_RC=7
    run dr-forge exec 'exit 7'
    [ "$status" -eq 7 ]
}

# guest.ps1 finds the VM and its port in a single Windows call.
@test "dr-forge exec: does not run the probe first" {
    run dr-forge exec Get-Date
    [ "$status" -eq 0 ]
    grep -qF -- 'guest.ps1' "$DR_MOCK_LOG"
    ! grep -qF -- 'probe.ps1' "$DR_MOCK_LOG"
}

# --- push and pull ----------------------------------------------------------

@test "dr-forge push: takes exactly two paths" {
    run dr-forge push only-one-path
    [ "$status" -eq 1 ]
    [[ "$output" == *"takes two paths"* ]]
}

@test "dr-forge push: refuses a local path that is not there" {
    run dr-forge push "$DR_TMP/absent.txt" 'C:\Users\forge\dropped.txt'
    [ "$status" -eq 1 ]
    [[ "$output" == *"because the source is missing"* ]]
}

# Convert the local path for the Windows caller and keep the guest path as given.
@test "dr-forge push: translates only the local path" {
    printf 'payload\n' > "$DR_TMP/push-me.txt"
    run dr-forge push "$DR_TMP/push-me.txt" 'C:\Users\forge\dropped.txt'
    [ "$status" -eq 0 ]
    grep -qF -- '-Mode push' "$DR_MOCK_LOG"
    grep -qF -- '-Remote C:\Users\forge\dropped.txt' "$DR_MOCK_LOG"
    grep -qF -- 'push-me.txt' "$DR_MOCK_LOG"
    # Check the Windows path separators in the generated argument.
    grep -qE -- '-Local [^ ]*\\push-me.txt' "$DR_MOCK_LOG"
}

# A pull may create a file. Translate the existing parent and
# append the name of the new file.
@test "dr-forge pull: a destination file that does not exist yet still translates" {
    run dr-forge pull 'C:\Users\forge\out.txt' "$DR_TMP/fetched.txt"
    [ "$status" -eq 0 ]
    grep -qF -- '-Mode pull' "$DR_MOCK_LOG"
    grep -qF -- '-Remote C:\Users\forge\out.txt' "$DR_MOCK_LOG"
    grep -qE -- '-Local [^ ]*\\fetched.txt' "$DR_MOCK_LOG"
}

# Make a relative local path absolute before translating it.
# The leading slash separates the distribution name from the path.
@test "dr-forge push: a relative local path is made absolute before translation" {
    mkdir -p "$DR_TMP/sub"
    printf 'payload\n' > "$DR_TMP/sub/relative.txt"
    cd "$DR_TMP"
    run dr-forge push sub/relative.txt 'C:\Users\forge\dropped.txt'
    [ "$status" -eq 0 ]
    # Detect the form that joins the distribution name directly to sub.
    ! grep -qE -- '-Local [^ ]*wsl.localhost.[^\\]*sub' "$DR_MOCK_LOG" || return 1
    grep -qE -- '-Local [^ ]*\\sub\\relative.txt' "$DR_MOCK_LOG"
}

@test "dr-forge pull: refuses when the destination directory is missing" {
    run dr-forge pull 'C:\Users\forge\out.txt' "$DR_TMP/nosuchdir/fetched.txt"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a directory"* ]]
}

# --- up and down ------------------------------------------------------------

# Report how to start the daemon as administrator before bringing
# up a Forge. The instruction must work without the gateway checkout.
@test "dr-forge up: reports a stopped daemon and gives the start command" {
    probe_with 'daemon=down'
    run dr-forge up
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs elevation"* ]]
    [[ "$output" == *"AppSandbox.exe --headless"* ]]
}

# Commands for the user must point to scripts that Draugr ships.
@test "dr-forge up: no message sends the reader to a gateway script" {
    probe_with 'daemon=down'
    run dr-forge up
    [[ "$output" != *forge-screen* ]]
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *install-tunnel-autostart* ]]
    [[ "$output" != *vm-tunnel.ps1* ]]
}

# Exercise the advice for both a stale task and a different guest name.
@test "dr-forge doctor: no advisory sends the reader to a gateway script" {
    probe_with 'guest_name=layer-0' 'tunnel_vm=some-other-vm' 'fwd_vm=mock-vm' \
        'ssh_exec=yes' 'guest_egress=yes'
    run dr-forge doctor --deep
    # Check that both advisories printed before inspecting their wording.
    [[ "$output" == *"calls itself 'layer-0'"* ]]
    [[ "$output" == *"registered for 'some-other-vm'"* ]]
    [[ "$output" != *forge-screen* ]]
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *install-tunnel-autostart* ]]
    [[ "$output" != *set-computer-name* ]]
}

@test "dr-forge up: a chain already up changes nothing and exits 0" {
    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *"already published on 18888"* ]]
    [[ "$output" == *"is running. Run dr-forge doctor --deep"* ]]
}

# The tunnel needs the running VM and the gateway's published port.
# vm.ps1 locates the supervisor beside itself. Giving another path
# used to make it look in the gateway checkout.
@test "dr-forge up: starts the VM before the tunnel and uses the installed supervisor" {
    local modes
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    run dr-forge up
    [ "$status" -eq 0 ]
    modes=$(grep -oE '\-Mode [a-z]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$modes" = "start tunnel " ]
    ! grep -q -- '-TunnelScript' "$DR_MOCK_LOG"
}

# Use DRAUGR_REQUIRES for the gateway. Report that key along
# with the missing gateway port.
@test "dr-forge up: explains how to name a gateway when the proxy is unavailable" {
    probe_with 'port_18888=down'
    run dr-forge up
    [ "$status" -ne 0 ]
    [[ "$output" == *DRAUGR_REQUIRES* ]]
    [[ "$output" == *18888* ]]
}

# The other parts can work while the tunnel fails. Keep the
# exit code from vm.ps1 in the report.
@test "dr-forge up: a tunnel that will not carry fails, naming the code" {
    export DR_MOCK_VM_RC_TUNNEL=12
    run dr-forge up
    [ "$status" -ne 0 ]
    [[ "$output" == *"the SSH tunnel probe failed"* ]]
    [[ "$output" == *12* ]]
}

# Identify the gateway from the declared Windows port. This must
# work while the gateway is stopped.
@test "dr_forge_publishes_proxy: uses the Windows port in DRAUGR_WIN_PUBLISH" {
    dr_load_common
    # shellcheck source=../lib/forge/common.sh
    . "$DR_ROOT/lib/forge/common.sh"

    DRAUGR_WIN_PUBLISH="127.0.0.1:18888:8888 127.0.0.1:18445:445"
    dr_forge_publishes_proxy
    DRAUGR_WIN_PUBLISH="18888:8888"
    dr_forge_publishes_proxy

    DRAUGR_WIN_PUBLISH="127.0.0.1:18445:445"
    ! dr_forge_publishes_proxy || return 1
    DRAUGR_WIN_PUBLISH=""
    ! dr_forge_publishes_proxy || return 1
    # This rule publishes host port 19999, not host port 18888.
    DRAUGR_WIN_PUBLISH="127.0.0.1:19999:18888"
    ! dr_forge_publishes_proxy
}

# A working Forge must be reachable outside the gateway checkout.
@test "dr-forge up: outside any repository, a chain already up still succeeds" {
    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *"is running. Run dr-forge doctor --deep"* ]]
}

# Add the claim after the Forge is usable. If claim recording
# fails, report it so the user knows another project might not
# see this project during dr-forge down.
@test "dr-forge up: warns about a failed claim and returns success after startup" {
    local repo dir
    repo=$(dr_make_win_repo forgeclaim) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$repo" || return 1
    dr_load_common
    dir=$(dr_dep_dir "vm:mock-vm")
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"
    export DR_LOCK_WAIT=0
    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *"is running. Run dr-forge doctor --deep"* ]]
    [[ "$output" == *"could not record a claim"* ]]
}

# Status 14 means the supervisor script is missing from the installation.
@test "dr-forge up: a missing supervisor is reported as a broken install" {
    export DR_MOCK_VM_RC_TUNNEL=14
    run dr-forge up
    [ "$status" -ne 0 ]
    [[ "$output" == *"restore lib/forge/tunnel.ps1"* ]]
    [[ "$output" == *"lib/forge/tunnel.ps1"* ]]
    [[ "$output" != *DRAUGR_REQUIRES* ]]
}

# Open the desktop after the tunnel and other checks succeed.
@test "dr-forge up --screen: the screen comes after the tunnel" {
    local modes
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    run dr-forge up --screen
    [ "$status" -eq 0 ]
    modes=$(grep -oE '\-Mode [a-z]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$modes" = "start tunnel screen " ]
    [[ "$output" == *"screen"* ]]
}

@test "dr-forge up: without --screen nothing opens a screen" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    run dr-forge up
    [ "$status" -eq 0 ]
    ! grep -q -- '-Mode screen' "$DR_MOCK_LOG"
}

# Keep the successful startup result if only the optional viewer fails.
@test "dr-forge up --screen: warns if the viewer fails after startup succeeds" {
    export DR_MOCK_VM_RC_SCREEN=12
    run dr-forge up --screen
    [ "$status" -eq 0 ]
    [[ "$output" == *"the VM is running"* ]]
    [[ "$output" == *"is running. Run dr-forge doctor --deep"* ]]
}

# Viewing the desktop should reuse the running connection.
@test "dr-forge screen: shows the desktop without bringing anything else up" {
    local modes
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    run dr-forge screen
    [ "$status" -eq 0 ]
    modes=$(grep -oE '\-Mode [a-z]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$modes" = "screen " ]
}

# The screen action itself fails if it cannot open the viewer.
@test "dr-forge screen: returns failure if the viewer cannot open" {
    export DR_MOCK_VM_RC_SCREEN=12
    run dr-forge screen
    [ "$status" -ne 0 ]
    [[ "$output" == *"did not open"* ]]
}

@test "dr-forge screen: a stopped VM says to use up --screen instead" {
    probe_with 'vm_running=no' 'vm_state=stopped'
    run dr-forge screen
    [ "$status" -ne 0 ]
    [[ "$output" == *"the VM 'mock-vm' is stopped"* ]]
    [[ "$output" == *"dr-forge up --screen"* ]]
}

@test "dr-forge screen: with the daemon down it says what starts it" {
    probe_with 'daemon=down'
    run dr-forge screen
    [ "$status" -ne 0 ]
    [[ "$output" == *"AppSandbox.exe --headless"* ]]
}

# Accept --screen with up. For a running Forge, use the screen action.
@test "dr-forge screen --screen: rejects the flag and names the viewer action" {
    run dr-forge screen --screen
    [ "$status" -ne 0 ]
    [[ "$output" == *"is an option of dr-forge up"* ]]
    [[ "$output" == *"dr-forge screen"* ]]
}

@test "dr-forge down --screen: rejects the up-only flag" {
    run dr-forge down --screen
    [ "$status" -ne 0 ]
    [[ "$output" == *"is an option of dr-forge up"* ]]
}

@test "dr-forge up: --deep is not one of its flags" {
    run dr-forge up --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *"unexpected argument"* ]]
}

# Treat an already stopped daemon or VM as a successful shutdown.
@test "dr-forge down: succeeds when the daemon is already stopped" {
    probe_with 'daemon=down'
    run dr-forge down
    [ "$status" -eq 0 ]
    [[ "$output" == *"AppSandbox is stopped"* ]]
}

@test "dr-forge down: succeeds when the VM is already stopped" {
    probe_with 'vm_running=no' 'vm_state=stopped'
    run dr-forge down
    [ "$status" -eq 0 ]
    [[ "$output" == *already* ]]
}

# Ask the daemon for a graceful ACPI shutdown. This works even
# if the guest's SSH service does not answer.
@test "dr-forge down: asks the daemon to shut down the guest" {
    local order
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    run dr-forge down
    [ "$status" -eq 0 ]
    order=$(grep -oE '\-Mode [a-z]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$order" = "stop " ]
}

@test "dr-forge down: a VM that will not stop fails, naming the code" {
    export DR_MOCK_VM_RC_STOP=11
    run dr-forge down
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not confirm that the VM stopped"* ]]
    [[ "$output" == *11* ]]
}

# --- base and rollback: the one baseline ------------------------------------
#
# Work around the snapshot bug with one baseline per VM.
# base stops on a second snapshot. Rollback uses the first.
# See docs/FORGE.md, "Backup and rollback".

snap_facts() {
    DR_MOCK_SNAP_FACTS="$DR_TMP/snapfacts.txt"
    export DR_MOCK_SNAP_FACTS
    printf '%s\n' "$@" > "$DR_MOCK_SNAP_FACTS"
}

@test "dr-forge base: no daemon is refused, naming the elevated command" {
    probe_with 'daemon=down'
    run dr-forge base
    [ "$status" -ne 0 ]
    [[ "$output" == *"AppSandbox.exe --headless"* ]]
}

# Explain the snapshot restriction and the choices the user has.
@test "dr-forge base: explains why a second baseline is unavailable" {
    probe_with
    snap_facts 'running=no' 'baseline=yes' 'baseline_index=0' \
        'baseline_name=draugr-base-20261021-2100' 'branches=1' 'snapshots=1' \
        'current_snap=0' 'current_branch=0'
    run dr-forge base
    [ "$status" -ne 0 ]
    [[ "$output" == *"already has a baseline"* ]]
    [[ "$output" == *"draugr-base-20261021-2100"* ]]
    [[ "$output" == *"dr-forge rollback"* ]]
}

# Tell the user before stopping the guest to take the snapshot.
@test "dr-forge base: says it stops the VM, and that up is how it comes back" {
    probe_with 'vm_running=yes'
    run dr-forge base
    [ "$status" -eq 0 ]
    [[ "$output" == *"will shut down before the snapshot"* ]]
    [[ "$output" == *"dr-forge up"* ]]
}

# Status 22 means snap.ps1 stopped before taking a baseline from
# a guest that could not shut down cleanly.
@test "dr-forge base: stops if it cannot shut down the guest cleanly" {
    probe_with 'vm_running=yes'
    export DR_MOCK_SNAP_RC=22
    run dr-forge base
    [ "$status" -ne 0 ]
    [[ "$output" == *"A forced stop can leave the disk in the middle of a write"* ]]
}

@test "dr-forge rollback: no baseline is refused, naming the verb that makes one" {
    probe_with
    snap_facts 'running=no' 'baseline=no' 'snapshots=0' 'current_snap=-1' 'current_branch=-1'
    run dr-forge rollback --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"no baseline"* ]]
    [[ "$output" == *"dr-forge base"* ]]
}

# List the work and cache that rollback can discard before asking.
@test "dr-forge rollback: lists the baseline and files at risk before asking" {
    probe_with
    snap_facts 'running=yes' 'baseline=yes' 'baseline_index=0' \
        'baseline_name=draugr-base-20261021-2100' 'branches=2' 'snapshots=1' \
        'current_snap=0' 'current_branch=1'
    run dr-forge rollback --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"draugr-base-20261021-2100"* ]]
    [[ "$output" == *"including the cache"* ]]
    [[ "$output" == *cache* ]]
}

# Another tool can leave a second snapshot. Report it because
# its label can disagree with the disk state due to the bug.
@test "dr-forge rollback: reports the presence of a second snapshot" {
    probe_with
    snap_facts 'running=no' 'baseline=yes' 'baseline_index=0' 'baseline_name=first' \
        'branches=1' 'snapshots=2' 'current_snap=1' 'current_branch=0' 'extra_snapshots=yes'
    run dr-forge rollback --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"more than one snapshot"* ]]
    [[ "$output" == *"Rollback uses the first snapshot"* ]]
}

# The initial status call can return 501 if the host lacks
# snapshot support, for example on macOS.
@test "dr-forge rollback: 501 is reported as the host lacking snapshots" {
    probe_with
    export DR_MOCK_SNAP_STATUS_RC=24
    run dr-forge rollback --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"returned HTTP 501 for snapshots"* ]]
}

@test "dr-forge base and rollback: no message sends the reader to a gateway script" {
    probe_with
    run dr-forge base
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *draugr-gateway* ]]
    snap_facts 'running=no' 'baseline=yes' 'baseline_index=0' 'baseline_name=b' \
        'branches=1' 'snapshots=1' 'current_snap=0' 'current_branch=0'
    run dr-forge rollback --yes
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *draugr-gateway* ]]
}

# Check the endpoints against the AppSandbox client and examples
# under C:\AppSandbox\headless-api\. An earlier DELETE request
# returned HTTP 405.
@test "lib/forge/snap.ps1: the snapshot endpoints are the documented ones" {
    grep -q 'Asb POST "/vms/\$Vm/snapshots" @{ name = \$Name }' "$DR_ROOT/lib/forge/snap.ps1"
    grep -q 'Asb POST "/vms/\$Vm/start" @{ snapIndex' "$DR_ROOT/lib/forge/snap.ps1"
    grep -q 'branchName = \$branch' "$DR_ROOT/lib/forge/snap.ps1"
    grep -q 'Asb DELETE "/vms/\$Vm/snapshots/\$curSnap/branches/\$curBranch"' \
        "$DR_ROOT/lib/forge/snap.ps1"
}

# Snapshot cleanup removes branches. The base disk belongs to
# the VM and rm handles VM deletion.
@test "lib/forge/snap.ps1: deletes snapshot branches only" {
    local total branches
    # Ignore grep -c status 1 so the assertion can compare a zero count.
    total=$(grep -c 'Asb DELETE' "$DR_ROOT/lib/forge/snap.ps1" || true)
    branches=$(grep -c 'Asb DELETE "/vms/\$Vm/snapshots/\$curSnap/branches/' \
        "$DR_ROOT/lib/forge/snap.ps1" || true)
    [ "$total" -gt 0 ]
    [ "$total" = "$branches" ]
}

# Discard the old branch while the VM is stopped. Booting from
# the snapshot then creates the new branch.
@test "lib/forge/snap.ps1: the old branch is discarded before the new one is started" {
    local discard branch
    discard=$(grep -n "phase=discarding" "$DR_ROOT/lib/forge/snap.ps1" | head -1 | cut -d: -f1)
    branch=$(grep -n "phase=branching" "$DR_ROOT/lib/forge/snap.ps1" | head -1 | cut -d: -f1)
    [ -n "$discard" ]
    [ -n "$branch" ]
    [ "$discard" -lt "$branch" ]
}

# The snapshot actions differ in whether they can force a stop.
@test "lib/forge/snap.ps1: allows a forced stop for rollback only" {
    grep -q 'Stop-Vm \$false' "$DR_ROOT/lib/forge/snap.ps1"
    grep -q 'Stop-Vm \$true' "$DR_ROOT/lib/forge/snap.ps1"
}

# Filter the empty result because PowerShell counts @($null)
# as one. Otherwise base would see a snapshot where there is none.
@test "lib/forge/snap.ps1: counts zero snapshots in an empty list" {
    grep -q 'Where-Object { \$null -ne \$_ }' "$DR_ROOT/lib/forge/snap.ps1"
}

@test "dr-forge: rejects an unknown action" {
    run dr-forge frobnicate
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown action"* ]]
    [[ "$output" == *"exec, push, pull"* ]]
}

# --- Resolve a Forge VM as a remote end --------------------------------------
#
# Check the shared helpers used by commands that contact a mound or VM.

# When Forge is off, Draugr must work without AppSandbox.
@test "dr_sandbox_exists: uses sbx without probing Windows when Forge is off" {
    dr_load_common
    export DRAUGR_FORGE=
    : > "$DR_MOCK_LOG"
    run dr_sandbox_exists some-mound
    ! grep -q '^powershell ' "$DR_MOCK_LOG" || return 1
    # Check the actual sbx call too. The sbx mock omits a command
    # prefix. The SSH and PowerShell mocks label theirs.
    grep -q '^ls --json' "$DR_MOCK_LOG"
}

@test "dr_sandbox_exists: uses sbx for a mound with a different name from the Forge" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    : > "$DR_MOCK_LOG"
    run dr_sandbox_exists a-different-mound
    ! grep -q '^powershell ' "$DR_MOCK_LOG"
}

@test "dr_sandbox_exists: uses the probe for the configured Forge" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    run dr_sandbox_exists mock-vm
    [ "$status" -eq 0 ]
    grep -q 'probe.ps1' "$DR_MOCK_LOG"
}

@test "dr_sandbox_exists: a forge whose VM is not running is absent" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    probe_with 'vm_running=no'
    run dr_sandbox_exists mock-vm
    [ "$status" -ne 0 ]
    # Report the stopped VM before callers suggest dr-up for a missing mound.
    [[ "$output" == *"is not running"* ]]
    [[ "$output" == *"dr-forge up"* ]]
}

# A running VM is reachable only if the pinned forward points
# to it. Otherwise a file transfer can write to a different guest.
@test "dr_sandbox_exists: rejects the Forge if its forward serves another VM" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    probe_with 'fwd_vm=some-other-vm'
    run dr_sandbox_exists mock-vm
    [ "$status" -ne 0 ]
    [[ "$output" == *"serves 'some-other-vm'"* ]]
    [[ "$output" == *"dr-forge up to point the tunnel to 'mock-vm'"* ]]
}

# A file transfer needs a confirmed target. Doctor can continue
# with later checks if it cannot read the supervisor's VM name.
@test "dr_sandbox_exists: rejects a Forge connection when the expected VM cannot be confirmed" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    probe_with 'fwd_vm=unreadable'
    run dr_sandbox_exists mock-vm
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot tell which VM"* ]]
}

@test "dr_sandbox_exists: accepts a matching VM name regardless of case" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    probe_with 'fwd_vm=MOCK-VM'
    run dr_sandbox_exists mock-vm
    [ "$status" -eq 0 ]
}

# The sbx SSH proxy resolves each mound by name, so it needs no
# Forge supervisor match.
@test "dr_sandbox_exists: uses the mound name without a Forge forward check" {
    dr_load_common
    export DRAUGR_FORGE=
    : > "$DR_MOCK_LOG"
    run dr_sandbox_exists some-mound
    grep -q '^ls --json' "$DR_MOCK_LOG"
    ! grep -q 'fwd_vm' "$DR_MOCK_LOG"
}

# Treat Forge as unavailable if its optional library is missing.
@test "dr_sandbox_exists: reports a configured Forge as unavailable without lib/forge" {
    dr_load_common
    export DRAUGR_FORGE=mock-vm
    DRAUGR_ROOT="$DR_TMP/no-forge-here"
    mkdir -p "$DRAUGR_ROOT"
    run dr_sandbox_exists mock-vm
    [ "$status" -ne 0 ]
    [[ "$output" == *"is missing"* ]]
}

@test "dr_sandbox_url: a mound far end is unchanged" {
    dr_load_common
    export DRAUGR_FORGE=
    export DRAUGR_SANDBOX=mymound
    export DR_REPO=/mnt/c/Code/MyGame
    [ "$(dr_sandbox_url)" = 'ssh://mymound.sbx/c/Code/MyGame' ]
}

# Use the VM name plus .forge as the SSH alias. Keep /c/... paths,
# which the guest's Git resolves as C:\... .
@test "dr_sandbox_url: the forge far end keeps the path and changes only the host" {
    dr_load_common
    export DRAUGR_FORGE=ue-427-test
    export DRAUGR_SANDBOX=ue-427-test
    export DR_REPO=/mnt/c/Code/MyGame
    [ "$(dr_sandbox_url)" = 'ssh://ue-427-test.forge/c/Code/MyGame' ]
}

@test "dr_sandbox_url: uses the mound host for requests to the mound" {
    dr_load_common
    export DRAUGR_FORGE=ue-427-test
    export DRAUGR_SANDBOX=mymound
    export DR_REPO=/mnt/c/Code/MyGame
    [ "$(dr_sandbox_url)" = 'ssh://mymound.sbx/c/Code/MyGame' ]
}

# Git, data transfers, and VS Code use the same host helper so
# each reaches the same VM or mound.
@test "dr_sandbox_ssh_host: a mound is <name>.sbx, a forge VM is <name>.forge" {
    dr_load_common
    export DRAUGR_SANDBOX=mymound
    export DRAUGR_FORGE=
    [ "$(dr_sandbox_ssh_host)" = 'mymound.sbx' ]
    export DRAUGR_FORGE=ue-427-test
    export DRAUGR_SANDBOX=ue-427-test
    [ "$(dr_sandbox_ssh_host)" = 'ue-427-test.forge' ]
}

@test "dr-data: its rsync target uses the same host as the git URL" {
    dr_load_common
    export DRAUGR_FORGE=ue-427-test
    export DRAUGR_SANDBOX=ue-427-test
    export DR_REPO=/mnt/c/Code/MyGame
    # Check that the Git and rsync targets name the same host.
    [ "$(dr_sandbox_ssh_host)" = 'ue-427-test.forge' ]
    [ "$(dr_sandbox_url)" = 'ssh://ue-427-test.forge/c/Code/MyGame' ]
}

# --- init ------------------------------------------------------------------

# Stop before initialization if the daemon is unavailable. Use
# the AppSandbox start command for recovery.
@test "dr-forge init: no daemon is refused, naming the elevated command" {
    probe_with 'daemon=down'
    run dr-forge init
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs elevation"* ]]
    [[ "$output" == *"AppSandbox.exe --headless"* ]]
}

# Pass the WSL public key by path. Its contents can have spaces
# that would split an unquoted command argument.
@test "dr-forge init: names the VM and passes the WSL key as a path" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    mkdir -p "$HOME/.ssh"
    printf 'ssh-ed25519 AAAATEST draugr-forge-wsl\n' > "$HOME/.ssh/draugr_forge_ed25519.pub"
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    grep -q 'init.ps1' "$DR_MOCK_LOG"
    grep -q -- '-Vm mock-vm' "$DR_MOCK_LOG"
    grep -q -- '-WslPubKey' "$DR_MOCK_LOG"
}

# Initialization can finish without a WSL key, but that alias
# cannot sign in until the user adds one.
@test "dr-forge init: suggests dr-setup and continues when the WSL key is missing" {
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-setup --forge"* ]]
    [[ "$output" == *"dr-sync and dr-data need it to sign in"* ]]
}

@test "dr-forge init --restart: passed through, and refused on other actions" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    probe_with
    run dr-forge init --restart
    [ "$status" -eq 0 ]
    grep -q -- '-Restart' "$DR_MOCK_LOG"
    run dr-forge up --restart
    [ "$status" -ne 0 ]
    [[ "$output" == *"is an option of dr-forge init"* ]]
}

# Disk tuning is on by default because writes to hibernation and
# page files can grow a differencing disk by tens of GiB. Keep
# --no-tune for a guest that needs its original settings.
@test "dr-forge init: tunes disk churn by default, and --no-tune declines it" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    run grep -c -- '-NoTune' "$DR_MOCK_LOG"
    [ "$output" = 0 ]

    : > "$DR_MOCK_LOG"
    run dr-forge init --no-tune
    [ "$status" -eq 0 ]
    grep -q -- '-NoTune' "$DR_MOCK_LOG"
}

# Write one Windows path per line to preserve paths with spaces
# across the shell and SSH arguments.
@test "dr-forge init: passes declared Defender paths in a file" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    export DRAUGR_FORGE_NOSCAN='C:\UE_4.27;D:\work\My Game'
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    grep -q -- '-NoScanFile' "$DR_MOCK_LOG"
    # The path with a space must stay one item.
    [[ "$output" == *"exclusions to check: 2"* ]]
}

# NOSCAN declares the expected Defender settings. init reports
# whether the guest matches them. tests/repo.bats checks that
# Draugr does not change Defender.
@test "dr-forge init: treats NOSCAN=* as a declaration to check" {
    export DRAUGR_FORGE_NOSCAN='*'
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    [[ "$output" == *"declares that real-time protection is off"* ]]
    [[ "$output" == *"reads the current Defender state"* ]]
    [[ "$output" == *"reports whether it matches"* ]]
    [[ "$output" != *"exclusions to check"* ]]
    # Reject the old message that promised to change Defender.
    [[ "$output" != *"will be DISABLED"* ]]
}

# When * declares that all paths are excluded, separate paths
# add no detail. Report the extra paths without stopping.
@test "dr-forge init: reports redundant paths alongside NOSCAN=*" {
    export DRAUGR_FORGE_NOSCAN='*;C:\UE4'
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    [[ "$output" == *"declares that real-time protection is off"* ]]
    [[ "$output" == *"takes priority over the paths"* ]]
}

@test "dr-forge init: no exclusion list is passed when the key is empty" {
    export DR_MOCK_LOG="$DR_TMP/calls.log"
    export DRAUGR_FORGE_NOSCAN=
    probe_with
    run dr-forge init
    [ "$status" -eq 0 ]
    run grep -c -- '-NoScanFile' "$DR_MOCK_LOG"
    [ "$output" = 0 ]
}

@test "dr-forge init: --no-tune is refused on other actions" {
    probe_with
    run dr-forge up --no-tune
    [ "$status" -ne 0 ]
    [[ "$output" == *"is an option of dr-forge init"* ]]
}

@test "dr-forge init: explains when the guest does not answer" {
    export DR_MOCK_INIT_RC=11
    probe_with
    run dr-forge init
    [ "$status" -ne 0 ]
    [[ "$output" == *"did not answer over SSH"* ]]
    [[ "$output" == *"dr-forge screen"* ]]
}

# On a live guest, Windows OpenSSH left a quote on the command
# that cmd.exe ran. echo returned that quote with the computer
# name, which looked like a failed rename. hostname ignores the
# extra argument. Commands that check a DRAUGR_* marker substring
# are unaffected.
@test "lib/forge/init.ps1: reads the computer name after reboot with hostname" {
    grep -q 'cmd /c hostname' "$DR_ROOT/lib/forge/init.ps1"
    # Match code before any comment marker so the old example
    # cannot count as a command.
    run grep -c '^[^#]*echo %COMPUTERNAME%' "$DR_ROOT/lib/forge/init.ps1"
    [ "$output" = 0 ]
}

# --- the desktop camera -----------------------------------------------------
#
# An agent with only SSH needs a screenshot to inspect the
# display. Draugr ships the capture installer so the base
# can install it from this checkout.

@test "lib/forge/guest/install-shot.ps1: names the Draugr installer as the source" {
    [ -f "$DR_ROOT/lib/forge/guest/install-shot.ps1" ]
    # Generated files must point to the installer in this repository.
    run grep -c 'draugr-gateway' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    [ "$output" = 0 ]
    grep -q "Draugr made this with lib/forge/guest/install-shot.ps1" "$DR_ROOT/lib/forge/guest/install-shot.ps1"
}

# init uses DRAUGR_CHANGED to distinguish a new install from one
# that is already present.
@test "lib/forge/guest/install-shot.ps1: reports whether it changed anything" {
    grep -q 'DRAUGR_CHANGED=0' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    grep -q 'DRAUGR_CHANGED={0}' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    # Compare script bodies and register the task only if absent.
    # Otherwise reruns can claim an install every time.
    grep -q 'already current' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    grep -q 'already registered' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
}

@test "lib/forge/init.ps1: reports whether it installed desktop capture" {
    grep -q "Invoke-GuestScript 'install-shot.ps1'" "$DR_ROOT/lib/forge/init.ps1"
    grep -q "Phase 'desktop camera'" "$DR_ROOT/lib/forge/init.ps1"
    grep -q 'already installed' "$DR_ROOT/lib/forge/init.ps1"
}

# Use an interactive principal by SID for session 1. In session 0
# over SSH, $env:USERDOMAIN is WORKGROUP. Then
# "$env:USERDOMAIN\$env:USERNAME" can fail with 0x80070534.
@test "lib/forge/guest/install-shot.ps1: the task is interactive and named by SID" {
    grep -q 'LogonType Interactive' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    grep -q 'GetCurrent()).User.Value' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    run grep -c 'UserId "\$env:USERDOMAIN' "$DR_ROOT/lib/forge/guest/install-shot.ps1"
    [ "$output" = 0 ]
}

@test "dr-forge init: no message sends the reader to a gateway script" {
    export DR_MOCK_INIT_RC=13
    probe_with
    run dr-forge init
    [[ "$output" != *forge-vm-setup* ]]
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *forge-screen* ]]
    [[ "$output" != *draugr-gateway* ]]
}

# --- rm --------------------------------------------------------------------

# Supply probe facts for the VM folder that rm inspects.
rm_facts() {
    DR_MOCK_RM_FACTS="$DR_TMP/rmfacts.txt"
    export DR_MOCK_RM_FACTS
    printf '%s\n' "$@" > "$DR_MOCK_RM_FACTS"
}

@test "dr-forge rm: no daemon is refused, naming the elevated command" {
    probe_with 'daemon=down'
    run dr-forge rm
    [ "$status" -ne 0 ]
    [[ "$output" == *"AppSandbox.exe --headless"* ]]
}

# List the directory and its contents before asking to remove it.
@test "dr-forge rm: shows the folder, its size and its contents before asking" {
    probe_with
    rm_facts 'folder=C:\ForgeLayers\mock-vm' 'exists=yes' 'bytes=33279705088' \
        'entry=disk.vhdx' 'entry=snapshots\' 'running=no' 'safe=yes'
    run dr-forge rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"C:\ForgeLayers\mock-vm"* ]]
    [[ "$output" == *"31.0 GiB"* ]]
    [[ "$output" == *"disk.vhdx"* ]]
}

# Stop before asking for confirmation if the VM folder holds a
# frozen layer. --yes must also stop.
@test "dr-forge rm: stops before confirmation if the folder contains a frozen layer" {
    probe_with
    rm_facts 'folder=C:\ForgeLayers' 'exists=yes' 'bytes=99' \
        'unsafe=a frozen layer is inside it: C:\ForgeLayers\layer-2-ue427\disk.vhdx' \
        'running=no' 'safe=no'
    run dr-forge rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"safe to remove"* ]]
    [[ "$output" == *"layer-2-ue427"* ]]
    [[ "$output" == *"and its contents"* ]]
}

# Report that the named VM is absent before calling the removal endpoint.
@test "dr-forge rm: an unknown VM says there is nothing to delete" {
    probe_with
    export DR_MOCK_RM_RC=11
    run dr-forge rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not list a VM named"* ]]
}

# Forget the removed VM's known_hosts alias so a later guest can reuse its name.
@test "dr-forge rm: clears the shared forge host key" {
    probe_with
    mkdir -p "$HOME/.ssh"
    printf '[host.docker.internal]:18022 ssh-ed25519 AAAATEST\n' \
        > "$HOME/.ssh/draugr_forge_known_hosts"
    run dr-forge rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"host key"* ]]
    run grep -c 'AAAATEST' "$HOME/.ssh/draugr_forge_known_hosts"
    [ "$output" = 0 ]
}

# If the project still names the removed VM, report the stale setting.
@test "dr-forge rm: warns that DRAUGR_FORGE still names the deleted VM" {
    probe_with
    run dr-forge rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_FORGE still names"* ]]
}

# Use the removal endpoint from the AppSandbox client. In a
# test, DELETE /vms/<name> returned 405 without an Allow header.
@test "lib/forge/rm.ps1: deletes through POST /delete, the verb that was verified" {
    grep -q 'vms/$Vm/delete" -Method POST' "$DR_ROOT/lib/forge/rm.ps1"
    # Reject the method that returned HTTP 405.
    run grep -c 'Uri "$($h.endpoint)/v1/vms/$Vm" -Method DELETE' "$DR_ROOT/lib/forge/rm.ps1"
    [ "$output" = 0 ]
}

@test "dr-forge rm: no message sends the reader to a gateway script" {
    probe_with
    run dr-forge rm --yes
    [[ "$output" != *forge-destroy* ]]
    [[ "$output" != *forge-layer* ]]
    [[ "$output" != *draugr-gateway* ]]
}

# --- the keys that the daemon removes at each start -------------------------
# AppSandbox can rewrite administrators_authorized_keys at VM startup
# and keep only its deploy key. An early dr-forge up then waited
# 300 seconds for an admin key that was no longer installed.

# Check source order so the script installs the admin key
# before waiting for it.
@test "live 2026-10-31: start installs the keys before it waits on one" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    local install_at wait_at
    install_at=$(grep -nE 'Install-GuestKeys \$boot\.Port' "$vm" |
                 grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    wait_at=$(grep -nE 'Wait-GuestCommand \$TimeoutSec' "$vm" |
              grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$install_at" ]
    [ -n "$wait_at" ]
    [ "$install_at" -lt "$wait_at" ]
}

# Try the admin key first. VMs built from a layer can work with it
# and have no deploy key.
@test "live 2026-10-31: tries the admin SSH key before the deploy key" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    # Match the declaration through the opening parenthesis.
    grep -qE 'function Wait-GuestAnyKey\(' "$vm"
    # Check that the admin key is first in each round.
    grep -qF "@{ Which = 'admin'; Key = \$AdminKey }, @{ Which = 'deploy'" "$vm"
    # Check for callers that still wait on the deploy key alone.
    run bash -c "grep -vE '^[[:space:]]*#' '$vm' | grep -F \"Wait-GuestKey (Join-Path\""
    [ -z "$output" ]
    # Allow key repair without a full provision.
    grep -q "^'keys' {" "$vm"
    grep -q 'start, stop, keys, tunnel, screen' "$vm"
}

# Keep the last SSH output so a rejected key has a specific report.
@test "live 2026-10-31: reports SSH authentication failure separately from a timeout" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    grep -q 'lastSshOut' "$vm"
    grep -q 'refused the key' "$vm"
    grep -q 'did not accept a connection' "$vm"
    grep -q 'returned no output' "$vm"
    # Check that the message calls the helper. Its definition
    # could stay in place even if the message stopped using it.
    run bash -c "grep -n 'Fail 11' '$vm' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | grep -q 'Get-SshVerdict'
    grep -q 'Last reply:' "$vm"
}

# Use guest/authorize-key.ps1 to install the key and apply its
# permissions. The same script serves provisioning and startup.
@test "live 2026-10-31: provision uses the shared admin key installer" {
    local ak="$DR_ROOT/lib/forge/guest/authorize-key.ps1"
    [ -f "$ak" ]
    grep -q 'administrators_authorized_keys' "$ak"
    grep -q 'S-1-5-32-544' "$ak"
    # Make sure that vm.ps1 uses the shared installer.
    grep -q "Script = 'authorize-key.ps1'" "$DR_ROOT/lib/forge/vm.ps1"
    [ ! -f "$DR_ROOT/lib/forge/guest/install-admin-key.ps1" ]
    # Check that provision uses the shared path instead of appending the key.
    run bash -c "grep -n 'administrators_authorized_keys' '$DR_ROOT/lib/forge/provision.ps1' |
                 grep -vE '^[0-9]+:[[:space:]]*#' | grep -E 'Add-Content|New-Item|icacls'"
    [ -z "$output" ]
    grep -q "vm.ps1') -Mode keys" "$DR_ROOT/lib/forge/provision.ps1"
}

# Check the key format before writing it. sshd ignores malformed keys.
@test "live 2026-10-31: rejects a malformed SSH key before installing it" {
    local ak="$DR_ROOT/lib/forge/guest/authorize-key.ps1"
    grep -Fq 'Expected a public key on one line.' "$ak"
    grep -q 'exit 1' "$ak"
}

# A reconnect can land between VM startup and key installation.
# Restore keys before starting or resetting the supervisor.
# Leave a working tunnel alone.
@test "live 2026-10-31: the tunnel path ensures the key, after the carrying check" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    local carries_at ensure_at start_at
    carries_at=$(grep -nF "Say 'already carries'" "$vm" |
                 grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    ensure_at=$(grep -nE 'Restoring guest keys using' "$vm" |
                grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    start_at=$(grep -nE 'Start-Supervisor|starting the tunnel supervisor' "$vm" |
               grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$carries_at" ]
    [ -n "$ensure_at" ]
    [ -n "$start_at" ]
    [ "$carries_at" -lt "$ensure_at" ]
    [ "$ensure_at" -lt "$start_at" ]
}

# --- the lifecycle of the daemon as a command ------------------------------
# Have layer.ps1 report the daemon commands. AppSandbox requires
# elevation to launch --headless. Calls to the live API use its token.

@test "live 2026-10-31: the daemon script has the four modes and refuses others" {
    local d="$DR_ROOT/lib/forge/daemon.ps1"
    [ -f "$d" ]
    grep -qF "validModes = @('status', 'stop', 'start', 'restart')" "$d"
    grep -qF 'Fail 2 "unknown -Mode' "$d"
}

# Put daemon actions before the probe so the user can start
# AppSandbox while it is stopped.
@test "live 2026-10-31: dispatches daemon actions before probing AppSandbox" {
    local f="$DR_ROOT/bin/dr-forge"
    local verb_at probe_at
    verb_at=$(grep -nF '[ "$action" = daemon ]' "$f" |
              grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    # Match the probe that takes both arguments. Other calls
    # do not run the Windows precheck for these actions.
    probe_at=$(grep -nF 'dr_forge_probe "$vm" "$deep"' "$f" |
               grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$verb_at" ]
    [ -n "$probe_at" ]
    [ "$verb_at" -lt "$probe_at" ]
}

# gateway writes a directory without using AppSandbox. A checkout
# outside /mnt with no WSL_DISTRO_NAME can have no Windows path
# for probe.ps1. This stopped 24 gateway tests in CI even though
# the same tests passed under WSL. Check where the probe is called.
@test "the probe does not gate gateway, which touches nothing over there" {
    local f="$DR_ROOT/bin/dr-forge"
    local line
    line=$(grep -nF 'dr_forge_probe "$vm" "$deep"' "$f" |
           grep -vE '^[0-9]+:[[:space:]]*#' | head -1)
    [ -n "$line" ]
    [[ "$line" == *'"$action" != gateway'* ]]
}

# List the daemon action in help and the README.
@test "live 2026-10-31: the daemon verb is documented where the others are" {
    grep -qF 'dr-forge daemon <verb>' "$DR_ROOT/bin/dr-forge"
    grep -qF 'dr-forge daemon <verb>' "$DR_ROOT/README.md"
    # Also list it when reporting an unknown action.
    grep -qF 'pull, gateway, daemon' "$DR_ROOT/bin/dr-forge"
}

# A forced daemon stop terminates the guests. The layer commands
# need disks whose guests shut down cleanly.
@test "live 2026-10-31: stops the daemon without forcing guest shutdown" {
    local d="$DR_ROOT/lib/forge/daemon.ps1"
    # Search for the API JSON field outside comments. A note
    # about force or an unrelated PowerShell flag is not an API call.
    run bash -c "grep -vE '^[[:space:]]*#' '$d' | grep -F '\"force\"'"
    [ -z "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$d' | grep -F 'force='"
    [ -z "$output" ]
    # Shut down the VMs and wait before stopping the daemon.
    grep -qF '/shutdown' "$d"
    grep -qF 'still ran after' "$d"
}

# Point the user to the daemon commands from the layer script.
@test "live 2026-10-31: layer.ps1 points to the daemon commands" {
    local l="$DR_ROOT/lib/forge/layer.ps1"
    grep -qF 'dr-forge daemon stop' "$l"
    grep -qF 'dr-forge daemon start' "$l"
    # Check that the layer script does not duplicate the API call.
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -F 'Invoke-RestMethod -Method Post'"
    [ -z "$output" ]
}

# --- Report a supervisor with no open forward -------------------------------
# A supervisor can wait ten seconds between connections. The old
# port lookup missed it and let vm.ps1 start a second supervisor.
# The second supervisor saw the same claim and stopped.

@test "live 2026-10-31: detects a supervisor even when it holds no port" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    # Match the full function name so a suffix cannot pass.
    grep -qE 'function Get-SupervisorClaim[[:space:]]*\{' "$vm"
    # Report separately whether the supervisor owns the forward and carries traffic.
    grep -qF 'Bound = $false' "$vm"
    grep -qF 'Bound = $true' "$vm"
    # A recycled PID must name a PowerShell process to count.
    # Use grep -e because the search starts with a dash.
    grep -qF -e '-notcontains $p.ProcessName' "$vm"
}

# Try to stop the SSH child only if one is bound to the port.
@test "live 2026-10-31: distinguishes a bound forward from an unbound claim" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    grep -qF 'if ($own -and $own.Bound) {' "$vm"
    grep -qF 'between reconnects' "$vm"
}

# Make sure the wait branch finishes before a second supervisor can start.
@test "live 2026-10-31: waits for the existing supervisor without starting another" {
    local vm="$DR_ROOT/lib/forge/vm.ps1"
    local wait_at fail_at start_at
    wait_at=$(grep -nF 'between reconnects' "$vm" |
              grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    fail_at=$(grep -nF 'did not reopen the tunnel' "$vm" |
              grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    start_at=$(grep -nF 'starting the tunnel supervisor' "$vm" |
               grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$wait_at" ]
    [ -n "$fail_at" ]
    [ -n "$start_at" ]
    [ "$wait_at" -lt "$fail_at" ]
    [ "$fail_at" -lt "$start_at" ]
    # Name the incumbent supervisor PID so the user can find it.
    grep -qF 'SupervisorPid)) did not reopen the tunnel' "$vm"
}

# Report the claim before looking up the port holder. This keeps
# the claim visible when no process holds the port.
@test "live 2026-10-31: probe reports the claim without a port holder" {
    local pr="$DR_ROOT/lib/forge/probe.ps1"
    local claim_at gate_at
    claim_at=$(grep -nF "Emit 'sup_pid'" "$pr" |
               grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    gate_at=$(grep -nF '$fwd = Get-NetTCPConnection' "$pr" |
              grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$claim_at" ]
    [ -n "$gate_at" ]
    [ "$claim_at" -lt "$gate_at" ]
    grep -qF "Emit 'sup_vm'" "$pr"
}

# A supervisor waiting to reconnect has a status of its own.
@test "live 2026-10-31: doctor reports when a supervisor is between reconnects" {
    local df="$DR_ROOT/bin/dr-forge" code
    # Search the actual message. Comments also mention the reconnect state.
    code=$(grep -vE '^[[:space:]]*#' "$df")
    printf '%s\n' "$code" | grep -qF 'between reconnects'
    printf '%s\n' "$code" | grep -qF 'sup_vm'
    # Still warn when no supervisor owns the forwards.
    printf '%s\n' "$code" | grep -qF 'nothing holds the tunnel forwards'
}

# --- Save SSH host keys by VM name ------------------------------------------
# In a test, a reused port returned status 255 and
# "REMOTE HOST IDENTIFICATION HAS CHANGED". The intended guest
# was reachable through its relay. The cached key belonged
# to the previous guest on port 18022.

# Use a VM-based alias for all guest connections. Both the pinned
# and the daemon's relay port can serve more than one VM over time.
@test "live 2026-10-31: sets an SSH host key alias in each guest caller" {
    local f bad=''
    for f in "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/common.sh; do
        # Each file that connects must pass the alias in code.
        # Calls can wrap across several lines. Count them separately
        # in the next test.
        local dials aliases
        dials=$(grep -vE '^[[:space:]]*#' "$f" | grep -c 'StrictHostKeyChecking' || true)
        aliases=$(grep -vE '^[[:space:]]*#' "$f" | grep -c 'HostKeyAlias' || true)
        if [ "$dials" -gt 0 ] && [ "$aliases" -eq 0 ]; then
            bad="$bad $(basename "$f")"
        fi
    done
    [ -z "$bad" ] || { echo "no HostKeyAlias in:$bad"; return 1; }
}

# Compare counts to catch a new call with no alias in a file
# that already has another aliased connection.
@test "live 2026-10-31: sets the alias in each guest SSH connection" {
    local strict alias
    strict=$(grep -h 'StrictHostKeyChecking' "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/common.sh |
             grep -vE '^[[:space:]]*#' | grep -c 'StrictHostKeyChecking')
    alias=$(grep -h 'HostKeyAlias' "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/common.sh |
            grep -vE '^[[:space:]]*#' | grep -c 'HostKeyAlias')
    [ "$strict" -gt 0 ]
    [ "$strict" -eq "$alias" ] || {
        echo "StrictHostKeyChecking appears $strict times, HostKeyAlias $alias"
        return 1
    }
}

# Include the VM name so different VMs use different entries.
@test "live 2026-10-31: includes the VM name in the host key alias" {
    # Keep the dollar sign inside a character class. Bash would
    # otherwise expand dollar-bracket as an arithmetic expression.
    local bad
    bad=$(grep -h 'HostKeyAlias' "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/common.sh |
          grep -vE '^[[:space:]]*#' | grep -v 'draugr-[$]' || true)
    [ -z "$bad" ] || { echo "not keyed on the VM:$bad"; return 1; }
}

# --- the Host *.forge block ------------------------------------------------

# Core and Forge code both use the suffix. Check both so the
# host returned by dr-sync matches the installed SSH block.
@test "the .forge suffix is spelled the same in core and in the forge library" {
    dr_load_common
    # shellcheck source=../lib/forge/common.sh
    . "$DR_ROOT/lib/forge/common.sh"
    export DRAUGR_FORGE=somevm
    export DRAUGR_SANDBOX=somevm
    [ "$(dr_sandbox_ssh_host)" = "$(dr_forge_alias_host somevm)" ]
}

# Add Forge SSH configuration only when the user requests it.
@test "dr-setup: writes the Forge SSH block only on request" {
    run dr-setup
    [ "$status" -eq 0 ]
    run grep -c 'draugr forge (managed)' "$HOME/.ssh/config"
    [ "$output" = 0 ]
}

@test "dr-setup --forge: writes the block and mints the key it names" {
    run dr-setup --forge
    [ "$status" -eq 0 ]
    grep -q '^Host \*\.forge$'          "$HOME/.ssh/config"
    grep -q '^Host \*\.sbx$'            "$HOME/.ssh/config"
    grep -q 'Port 18022'                "$HOME/.ssh/config"
    grep -q 'draugr-gateway.sbx socat'  "$HOME/.ssh/config"
    # Check that the key exists before a connection needs it.
    [ -f "$HOME/.ssh/draugr_forge_ed25519" ]
    [ "$(stat -c %a "$HOME/.ssh/draugr_forge_ed25519")" = 600 ]
}

# Ask the installed ssh to resolve the name. The file can
# contain a block that ssh does not select. The mock always
# answers from DR_MOCK_SSH_ALIAS.
@test "dr-setup --forge: ssh itself resolves a VM name onto the pinned port" {
    local real clean
    # Remove the mocks directory wherever it appears. Bats can
    # insert its own bin directory before it.
    clean=${PATH//"$DR_ROOT/tests/mocks:"/}
    real=$(PATH="$clean" command -v ssh)
    [ -n "$real" ]
    [ "$real" != "$DR_ROOT/tests/mocks/ssh" ]
    run dr-setup --forge
    [ "$status" -eq 0 ]
    run "$real" -F "$HOME/.ssh/config" -G anyvm.forge
    [ "$status" -eq 0 ]
    [[ "$output" == *"hostname host.docker.internal"* ]]
    [[ "$output" == *"port 18022"* ]]
    [[ "$output" == *"proxycommand ssh -o BatchMode=yes draugr-gateway.sbx socat"* ]]
}

# A plain rerun must preserve a Forge block from an earlier setup.
@test "dr-setup: keeps the existing Forge SSH block on a plain rerun" {
    run dr-setup --forge
    [ "$status" -eq 0 ]
    run dr-setup
    [ "$status" -eq 0 ]
    run grep -c '^Host \*\.forge$' "$HOME/.ssh/config"
    [ "$output" = 1 ]
}

# Keep the gateway name when the setup rewrites the SSH block.
@test "dr-setup --forge-gateway: the mound name survives a later rewrite" {
    run dr-setup --forge-gateway other-mound
    [ "$status" -eq 0 ]
    grep -q 'other-mound.sbx socat' "$HOME/.ssh/config"
    run dr-setup --force
    [ "$status" -eq 0 ]
    grep -q 'other-mound.sbx socat' "$HOME/.ssh/config"
    run grep -c '^Host \*\.forge$' "$HOME/.ssh/config"
    [ "$output" = 1 ]
}

# Add a Forge block even if the rest of the machine is configured.
@test "dr-setup --forge: adds the block to an already-configured machine" {
    run dr-setup
    [ "$status" -eq 0 ]
    run dr-setup --forge
    [ "$status" -eq 0 ]
    grep -q '^Host \*\.forge$' "$HOME/.ssh/config"
}


# --- Report when changes remove a VM registration ----------------------------
# adopt removes the VM block for a newly frozen disk. Use future
# wording in a dry run. Status reports the absent registration,
# and list explains which store it shows.

@test "live 2026-10-31: adopt reports the planned removal in a dry run" {
    local l="$DR_ROOT/lib/forge/layer.ps1"
    # Match the text the command prints, without comments.
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -cF 'Would remove the registration of'"
    [ "$output" = 1 ]
    # Check the text in each branch. The strings can both be present
    # and still describe the wrong operation if the condition is flipped.
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -A1 -F 'if (\$WhatIfOnly) {' | grep -cF 'Would remove the registration of'"
    [ "$output" = 1 ]
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -B1 -F 'Removed the registration of' | grep -cF '} else {'"
    [ "$output" = 1 ]
}

@test "live 2026-10-31: reports unregistered after checking the daemon list" {
    local p="$DR_ROOT/lib/forge/probe.ps1"
    run bash -c "grep -vE '^[[:space:]]*#' '$p' | grep -cF \"Emit 'vm_state' 'unregistered'\""
    [ "$output" = 1 ]
    # Confirm that the VM is absent from the daemon's list first.
    # A failed API call leaves its state unknown.
    run bash -c "grep -vE '^[[:space:]]*#' '$p' | grep -F 'notcontains \$Vm'"
    [ -n "$output" ]
    # Check that the list lookup runs before the query for one VM.
    local kl sl
    kl=$(grep -n 'known = @((Asb' "$p" | grep -v '^[0-9]*: *#' | head -1 | cut -d: -f1)
    sl=$(grep -n 'st = Asb' "$p" | grep -v '^[0-9]*: *#' | head -1 | cut -d: -f1)
    [ -n "$kl" ]
    [ -n "$sl" ]
    [ "$kl" -lt "$sl" ]
}

@test "live 2026-10-31: status spells out a VM that is not registered" {
    local f="$DR_ROOT/bin/dr-forge"
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F '= unregistered'"
    [ -n "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F 'not registered. AppSandbox has no VM named'"
    [ -n "$output" ]
    # Show the other available VM names.
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F 'known: \$(dr_forge_fact vms_known'"
    [ -n "$output" ]
}

@test "live 2026-10-31: reports when DRAUGR_FORGE names a VM whose registration was removed" {
    local f="$DR_ROOT/bin/dr-layer"
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F 'DRAUGR_FORGE still names'"
    [ -n "$output" ]
    # freeze removes a registration only with --unregister.
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F 'adopt|drop) dereg=yes'"
    [ -n "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F 'freeze)     [ -z \"\$unregister\" ] || dereg=yes'"
    [ -n "$output" ]
    # Omit the message after a dry run.
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep -F '[ -z \"\$dry_run\" ] && [ -n \"\${DRAUGR_FORGE:-}\" ]'"
    [ -n "$output" ]
}

@test "live 2026-10-31: list states that it covers the selected layer store" {
    local l="$DR_ROOT/lib/forge/layer.ps1"
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -F 'The list covers the selected layer store.'"
    [ -n "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -F 'dr-layer list --root <path>'"
    [ -n "$output" ]
}

# --- Forget SSH host keys for removed VMs ------------------------------------
# The host entry uses HostKeyAlias=draugr-<vm>. It must be removed
# when the name is no longer registered. Otherwise accept-new
# rejects a different guest with the same name.

@test "live 2026-10-31: layer and VM removal use the same host key cleanup" {
    local h="$DR_ROOT/lib/forge/hostkey.ps1"
    [ -f "$h" ]
    # Both scripts load the same helper.
    run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/rm.ps1' | grep -F \"PSScriptRoot 'hostkey.ps1'\""
    [ -n "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/layer.ps1' | grep -F \"PSScriptRoot 'hostkey.ps1'\""
    [ -n "$output" ]
    # Match the alias that vm.ps1 uses when it connects.
    run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/vm.ps1' | grep -cF 'HostKeyAlias=draugr-\$Vm'"
    [ "$output" -ge 1 ]
    run bash -c "grep -vE '^[[:space:]]*#' '$h' | grep -F 'draugr-\$Vm'"
    [ -n "$output" ]
}

@test "live 2026-10-31: actions that remove a VM clear its host key" {
    local l="$DR_ROOT/lib/forge/layer.ps1"
    run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/rm.ps1' | grep -cF 'Clear-ForgeHostKey'"
    [ "$output" = 1 ]
    # Both adopt and drop need the helper.
    run bash -c "grep -vE '^[[:space:]]*#' '$l' | grep -cF 'Clear-ForgeHostKey'"
    [ "$output" = 2 ]
    # Run cleanup after removing the directory even if adopt
    # already removed the VM block.
    local rmline clearline
    rmline=$(grep -n 'Remove-Item [$]dir -Recurse -Force' "$l" | head -1 | cut -d: -f1)
    clearline=$(grep -n 'Clear-ForgeHostKey [$]Name' "$l" | tail -1 | cut -d: -f1)
    [ -n "$rmline" ]
    [ -n "$clearline" ]
    [ "$clearline" -gt "$rmline" ]
}

@test "live 2026-10-31: keeps host key cleanup running when ssh-keygen prints to stderr" {
    local h="$DR_ROOT/lib/forge/hostkey.ps1"
    # ssh-keygen can write native stderr even on success. Under
    # Stop this can end layer.ps1. See docs/HACKING.md.
    run bash -c "grep -vE '^[[:space:]]*#' '$h' | grep -F \"ErrorActionPreference = 'Continue'\""
    [ -n "$output" ]
    run bash -c "grep -vE '^[[:space:]]*#' '$h' | grep -F 'finally { \$ErrorActionPreference = \$eapWas }'"
    [ -n "$output" ]
    # Compare the line count. ssh-keygen -R can return 0 when
    # it finds no matching record.
    run bash -c "grep -vE '^[[:space:]]*#' '$h' | grep -F 'if (\$after -lt \$before)'"
    [ -n "$output" ]
}

# tests/config.bats runs the file privacy checks. This test makes
# sure that dr-setup calls them. The fixture uses ext4, where
# chmod works and the setup warning normally stays hidden.
@test "dr-setup: checks that the SSH files are private after writing them" {
    local f="$DR_ROOT/bin/dr-setup"
    grep -qF 'dr_private_file "$forge_key"' "$f"
    grep -qF 'dr_private_file "$config"' "$f"
    # A bare chmod can protect an empty file before writing. Run
    # the privacy check on the finished file before reporting it.
    [ "$(grep -c 'chmod 600' "$f")" -eq 1 ]
}
