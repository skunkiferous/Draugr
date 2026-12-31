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
port_proxy=up
port_vault=up
port_uia=up
port_ue=up
port_ssh=up
port_ssh_far=SSH-2.0-OpenSSH_for_Windows_10.0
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

# --- Fixed Forge ports ---
#
# Bash and PowerShell read lib/forge/ports.conf. The five numbers once
# appeared in sixteen files. Only the test for the expected values needs the
# numbers here.

@test "lib/forge/ports.conf: defines the expected values for all five fixed ports" {
    [ "$(dr_pinned_port _DR_FORGE_SSH_PORT)"   = 18022 ]
    [ "$(dr_pinned_port _DR_FORGE_UIA_PORT)"   = 18765 ]
    [ "$(dr_pinned_port _DR_FORGE_UE_PORT)"    = 18000 ]
    [ "$(dr_pinned_port _DR_FORGE_PROXY_PORT)" = 18888 ]
    [ "$(dr_pinned_port _DR_FORGE_VAULT_PORT)" = 18445 ]
}

# Documentation can show port numbers. Reject extra copies in bin/ and lib/ so
# all callers read the same definitions.
@test "bin/ and lib/ contain no extra copies of fixed Forge ports" {
    local f hit bad=0 def="$DR_ROOT/lib/forge/ports.conf"
    local -a pinned=()
    local n
    for n in _DR_FORGE_SSH_PORT _DR_FORGE_UIA_PORT _DR_FORGE_UE_PORT \
             _DR_FORGE_PROXY_PORT _DR_FORGE_VAULT_PORT; do
        pinned+=("$(dr_pinned_port "$n")")
    done

    while IFS= read -r f; do
        [ "$f" != "$def" ] || continue
        while IFS= read -r hit; do
            [ -n "$hit" ] || continue
            for n in "${pinned[@]}"; do
                if [ "$hit" = "$n" ]; then
                    printf '%s spells %s. Read it from lib/forge/ports.conf instead.\n' \
                        "${f#"$DR_ROOT"/}" "$hit"
                    bad=1
                fi
            done
        done < <(grep -oE '[0-9]{5}' "$f" || true)
    done < <(find "$DR_ROOT/bin" "$DR_ROOT/lib" -type f)
    [ "$bad" -eq 0 ]
}

# Both readers must use the same file. A fallback can hide a missing
# definition.
@test "lib/forge/ports.ps1: reads the definition and has no fallback value" {
    local p="$DR_ROOT/lib/forge/ports.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF "Read-DrForgePorts (Join-Path \$PSScriptRoot 'ports.conf')"
    # One variable per port, each from the file.
    printf '%s\n' "$code" | grep -qF "\$DrForgeSshPort   = Get-DrForgePort \$DrForgePorts '_DR_FORGE_SSH_PORT'"
    printf '%s\n' "$code" | grep -qF "\$DrForgeProxyPort = Get-DrForgePort \$DrForgePorts '_DR_FORGE_PROXY_PORT'"
    # A missing name throws rather than returning something usable.
    printf '%s\n' "$code" | grep -qF 'throw "forge-ports: ports.conf does not define $Name"'
}

# Read ports.conf as data. Running the file can execute commands from it.
@test "lib/common.sh: parses ports.conf rather than sourcing it" {
    local c="$DR_ROOT/lib/common.sh" code
    code=$(grep -vE '^[[:space:]]*#' "$c")
    printf '%s\n' "$code" | grep -qF '_dr_read_forge_ports "$DRAUGR_ROOT/lib/forge/ports.conf"'
    ! printf '%s\n' "$code" | grep -qE '^[[:space:]]*\.[[:space:]].*ports\.conf' || return 1
    ! printf '%s\n' "$code" | grep -qE 'source[[:space:]].*ports\.conf' || return 1
}

# A malformed definition must stop the command, not be skipped. A skipped line
# leaves the variable unset and pastes an empty port into a rule.
@test "lib/common.sh: refuses a ports.conf line that is not NAME=<port>" {
    local c="$DR_ROOT/lib/common.sh" code
    code=$(grep -vE '^[[:space:]]*#' "$c")
    printf '%s\n' "$code" | grep -qF 'has a line that is not NAME=<port number>'
    # The range check, so 0 and 70000 are refused as well as a word.
    printf '%s\n' "$code" | grep -qF '[ "$value" -lt 1 ] || [ "$value" -gt 65535 ]'
    # Every name the code later reads is required to be present.
    printf '%s\n' "$code" | grep -qF 'does not define $want'
}

# The generated files must carry the placeholder, and every writer must fill
# it. An unfilled Port line would silently make each Forge alias use port 22.
@test "the ssh snippets and gateway templates carry a port placeholder" {
    grep -Fx '    Port @SSH_PORT@' "$DR_ROOT/share/ssh-config-forge.snippet"
    grep -Fx '    Port @SSH_PORT@' "$DR_ROOT/share/ssh-config-forge-mound.snippet"
    grep -qF 'localhost:@SSH_PORT@' "$DR_ROOT/share/gateway.example/kit/spec.yaml"

    # dr-setup fills the WSL block and refuses a leftover placeholder.
    grep -qF 's|@SSH_PORT@|$_DR_FORGE_SSH_PORT|' "$DR_ROOT/bin/dr-setup"
    grep -qF 'ssh-config-forge.snippet has an unfilled placeholder' "$DR_ROOT/bin/dr-setup"

    # dr_forge_mound_key_add fills the mound block and refuses the same.
    grep -qF 's|@SSH_PORT@|$_DR_FORGE_SSH_PORT|' "$DR_ROOT/lib/forge/common.sh"
    grep -qF 'ssh-config-forge-mound.snippet has an unfilled placeholder' "$DR_ROOT/lib/forge/common.sh"

    # The gateway renderer fills all three, and its existing guard already
    # dies on any @UPPER@ left in the output.
    grep -qF 'text=${text//@SSH_PORT@/$_DR_FORGE_SSH_PORT}' "$DR_ROOT/lib/forge/common.sh"
    grep -qF 'text=${text//@PROXY_PORT@/$_DR_FORGE_PROXY_PORT}' "$DR_ROOT/lib/forge/common.sh"
    grep -qF 'text=${text//@VAULT_PORT@/$_DR_FORGE_VAULT_PORT}' "$DR_ROOT/lib/forge/common.sh"
}

# The template holds a placeholder. dr-setup must write the port number to
# ~/.ssh/config.
@test "dr-setup --forge: the written block carries the pinned port" {
    local cfg="$DR_TMP/ssh_config"
    run dr-setup --forge --forge-gateway draugr-gw --print
    [ "$status" -eq 0 ]
    [[ "$output" == *"    Port $(dr_pinned_port _DR_FORGE_SSH_PORT)"* ]]
    [[ "$output" != *@SSH_PORT@* ]]
}

# The probe and dr-forge share field names. Keep port numbers out of those
# names.
@test "probe and dr-forge agree on every port fact name" {
    local p="$DR_ROOT/lib/forge/probe.ps1" f="$DR_ROOT/bin/dr-forge" key
    for key in proxy vault uia ue ssh; do
        grep -qF "Key = '$key'" "$p"
        grep -qF "dr_forge_fact port_$key" "$f"
    done
    grep -qF "Emit 'port_ssh_far'" "$p"
    grep -qF 'dr_forge_fact port_ssh_far' "$f"

    # No fact name may carry a number again.
    ! grep -qE "port_[0-9]" "$p" || return 1
    ! grep -qE "port_[0-9]" "$f" || return 1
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
    # dr_forge_mound_key_add fills the template with the SSH port from
    # lib/forge/ports.conf.
    grep -Fx '    Port @SSH_PORT@' "$block"
    grep -Fx '    User forge' "$block"
    grep -Fx '    IdentityFile ~/.ssh/draugr_forge' "$block"
    grep -Fx '    IdentitiesOnly yes' "$block"
    grep -Fx '    UserKnownHostsFile ~/.ssh/draugr_forge_known_hosts' "$block"
    grep -Fx '    StrictHostKeyChecking accept-new' "$block"
    grep -Fx '    ProxyCommand socat - PROXY:gateway.docker.internal:%h:%p,proxyport=3128' "$block"

    # Connection multiplexing. ControlMaster and ControlPath are exact: the
    # first turns reuse on, and the second decides WHICH guest a reused
    # connection reaches. ControlPersist is matched as a duration rather than a
    # value, because tuning it breaks nothing.
    grep -Fx '    ControlMaster auto' "$block"
    grep -Fx '    ControlPath ~/.ssh/cm-%n' "$block"
    grep -Eqx '    ControlPersist [0-9]+[smh]?' "$block"

    # %C hashes %l%h%p%r%j, and all of those are pinned here, so it would give
    # one socket for every Forge VM. Anchor on a line that STARTS with the
    # keyword: the comments above the directive discuss %C by name, and a
    # looser pattern matches the explanation instead of the setting.
    ! grep -Eq '^[[:space:]]*ControlPath[[:space:]].*%C' "$block"
}

# Ask ssh, not the file. A control socket shared between two guests still
# connects and still runs the command, just on the wrong machine, so a test
# that asserts "ssh succeeded" passes while the bug is live. `ssh -G` expands
# ControlPath with no network and no guest.
@test "dr-forge: each Forge VM gets its own control socket" {
    # Render the template first. ssh refuses the whole file over one bad
    # option, so an unfilled @SSH_PORT@ makes every later directive invisible.
    local block="$BATS_TEST_TMPDIR/forge-mound.conf"
    sed "s|@SSH_PORT@|$(dr_pinned_port _DR_FORGE_SSH_PORT)|" \
        "$DR_ROOT/share/ssh-config-forge-mound.snippet" > "$block"

    # tests/mocks holds an ssh stub with no -G, so ask for the real client the
    # way tests/forge-ps.bats asks for the real powershell.exe.
    local clean real a b
    clean=${PATH//"$DR_ROOT/tests/mocks:"/}
    real=$(PATH="$clean" command -v ssh 2>/dev/null) || true
    [ -n "$real" ] || skip "no real ssh client on this machine"
    [ "$real" != "$DR_ROOT/tests/mocks/ssh" ] || skip "only the mock ssh is on PATH"

    a=$("$real" -G -F "$block" vm-a.forge </dev/null | sed -n 's/^controlpath //p')
    b=$("$real" -G -F "$block" vm-b.forge </dev/null | sed -n 's/^controlpath //p')

    # Both must be real paths. Without this, a missing or 'none' ControlPath
    # would satisfy "they differ" by being empty, and the check would pass
    # while multiplexing was off.
    [ -n "$a" ]
    [ -n "$b" ]
    [ "$a" != none ]
    [ "$b" != none ]
    [ "$a" != "$b" ]

    # Each socket is named for the guest it belongs to.
    [[ "$a" == *vm-a.forge ]]
    [[ "$b" == *vm-b.forge ]]

    # And reuse is actually enabled, not merely keyed correctly.
    "$real" -G -F "$block" vm-a.forge </dev/null | grep -qx 'controlmaster auto'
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

# The switch has to survive the hop through guest.ps1, and every other test of
# it calls authorize-key.ps1 directly. Read the command guest.ps1 composes.
@test "dr-forge key add: guest.ps1 forwards -ReplaceOnly to the guest script" {
    local ps="$DR_ROOT/lib/forge/guest.ps1"
    grep -F -- "\$replaceArg = if (\$ReplaceOnly) { ' -ReplaceOnly' }" "$ps"
    grep -F -- '-ReplaceComment draugr-mound:$KeyComment$replaceArg' "$ps"
    # PowerShell ignores case. A variable that differs from a switch only in
    # case refers to that switch.
    "$DR_ROOT/tests/lint-param-case.sh" "$ps"
}

# Start from the mock's own healthy answer and override only the named
# facts. probe_with starts from a sparse base that fails several links on
# purpose, which is wrong for a test about one deep link. Reading the
# mock also means a fact added there reaches these tests with no edit here.
deep_probe_with() {
    local base="$DR_TMP/deep.base" o k
    DR_MOCK_LOG= DR_MOCK_PROBE= "$DR_ROOT/tests/mocks/powershell.exe" \
        -File probe.ps1 mock-vm > "$base" || return 1
    for o in "$@"; do
        k=${o%%=*}
        grep -v "^$k=" "$base" > "$base.next" || true
        mv "$base.next" "$base"
    done
    { cat "$base"; [ $# -eq 0 ] || printf '%s\n' "$@"; } > "$DR_TMP/deep-probe.txt"
    DR_MOCK_PROBE="$DR_TMP/deep-probe.txt"
    export DR_MOCK_PROBE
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
    [[ "$output" == *'dr-up'* ]]
    # The VM is up in this case, so the message must say so rather than leave
    # the reader to guess whether a second step is coming.
    [[ "$output" == *'is up, so this is the only step left'* ]]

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

# The circle this command used to send people round: it checked the mound
# first, said "run dr-up", and on the next run said "run dr-forge up", by
# which time the mound was down again. Both prerequisites are now reported
# together, with a start order that works as one line.
@test "dr-forge key add: with neither end running, one message names both and the order" {
    forge_key_mound
    probe_with vm_running=no
    run env DR_MOCK_STATE=stopped dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *'dr-forge up && dr-up'* ]]
    # Both ends named, so the reader knows nothing else is waiting.
    [[ "$output" == *'mock-vm'* ]]
    [[ "$output" == *'neither runs'* ]]
    # The single-step advice is what made it a circle. It must not appear
    # when one step cannot be enough.
    [[ "$output" != *'is up, so this is the only step left'* ]]
    [ ! -e "$HOME/.ssh/draugr_forge" ]
}

# A tunnel fault has nothing to do with the mound, so when the mound is up
# the helper's own reason must survive rather than be replaced by the
# combined line. This is the case that capturing its output could have eaten.
@test "dr-forge key add: a running mound keeps the tunnel's own reason" {
    forge_key_mound
    probe_with fwd_vm=other-vm
    run dr-forge key add
    [ "$status" -ne 0 ]
    [[ "$output" == *"18022 serves 'other-vm'"* ]]
    [[ "$output" != *'dr-forge up && dr-up'* ]]
}

@test "dr-forge doctor: points a running project mound without a key to key add" {
    forge_key_mound
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" == *'has no Forge key, and the guest authorizes none for it'* ]]
    [[ "$output" == *'dr-forge key add'* ]]

    run env DR_MOCK_STATE=stopped "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" \
        dr-forge doctor
    [[ "$output" != *'has no Forge key'* ]]
}

# A mound authorized before Part 0 still works, which is why nothing
# reported it: every command in it pays a fresh connection and a burst of
# them is slow for no visible reason. Only dr-forge key add rewrites the
# block.
@test "dr-forge doctor: a mound authorized before multiplexing is told to run key add again" {
    forge_key_mound
    : > "$HOME/.ssh/draugr_forge"
    # A real public key line, because the state compares the key body and not
    # only the file. An empty file is a mound whose key cannot be read.
    printf 'ssh-ed25519 AAAATEST mound\n' > "$HOME/.ssh/draugr_forge.pub"
    # The guest authorizes this mound, so the key state is healthy and the only
    # thing left to report is the old managed block.
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" == *'was authorized before SSH multiplexing'* ]]
    [[ "$output" == *'dr-forge key add'* ]]
    [[ "$output" != *'has no Forge key'* ]]

    # The shipped block is the positive control. If its ControlPath line
    # changes, this fails and points at the check in dr-forge rather than
    # leaving the report quietly wrong.
    cat "$DR_ROOT/share/ssh-config-forge-mound.snippet" >> "$HOME/.ssh/config"
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" != *'before SSH multiplexing'* ]]
    [[ "$output" != *'has no Forge key'* ]]
}

# --- link 11: the commands an agent in a mound types ------------------------

@test "dr-forge doctor --deep: reports the agent commands and the console session" {
    deep_probe_with
    run dr-forge doctor --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *'ok   11 agent commands'* ]]
    [[ "$output" == *'4 of 4 installed'* ]]
    [[ "$output" == *'session 1 signed in at the console'* ]]
}

@test "dr-forge doctor --deep: a missing agent command fails the link and names init" {
    deep_probe_with 'guest_cmds=draugr-shot,draugr-exec' \
                    'guest_cmds_path=draugr-shot,draugr-exec'
    run dr-forge doctor --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *'BAD  11 agent commands'* ]]
    [[ "$output" == *'missing: draugr-job draugr-visible'* ]]
    [[ "$output" == *'Run dr-forge init to install them'* ]]
}

# The expected set is the probe's own WANT line. A copy of that list in
# dr-forge would cover only the commands somebody remembered to add to it,
# and would report the old set as complete.
@test "dr-forge doctor --deep: the expected command set comes from the guest, not from dr-forge" {
    deep_probe_with \
        'guest_cmds_want=draugr-shot,draugr-exec,draugr-job,draugr-visible,draugr-later' \
        'guest_cmds=draugr-shot,draugr-exec,draugr-job,draugr-visible'
    run dr-forge doctor --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *'missing: draugr-later'* ]]
}

# none is the probe's measured empty list. It has to read as every command
# missing, and not as a guest that said nothing.
@test "dr-forge doctor --deep: a guest with none of the commands fails the link" {
    deep_probe_with 'guest_cmds=none' 'guest_cmds_path=none'
    run dr-forge doctor --deep
    [ "$status" -ne 0 ]
    [[ "$output" == *'missing: draugr-shot draugr-exec draugr-job draugr-visible'* ]]
}

# A guest that answered the connection check but not this part of the probe
# must not be reported as a guest with nothing installed.
@test "dr-forge doctor --deep: an unanswered command probe is not an empty one" {
    deep_probe_with 'guest_cmds_want=' 'guest_cmds=' 'guest_cmds_path=' 'guest_session='
    run dr-forge doctor --deep
    [[ "$output" == *'11 agent commands'*'did not answer this part of the probe'* ]]
    [[ "$output" != *'BAD  11 agent commands'* ]]
}

# draugr-exec needs no session, so an empty console is a fact to report and
# not a failure.
@test "dr-forge doctor --deep: nobody signed in is reported without failing the link" {
    deep_probe_with 'guest_session=0'
    run dr-forge doctor --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *'ok   11 agent commands'* ]]
    [[ "$output" == *'nobody signed in at the console'* ]]
    [[ "$output" == *'draugr-visible has no window to use'* ]]
    [[ "$output" == *'draugr-exec needs no session'* ]]
}

# A reused connection can have an older PATH even when the launcher exists.
# The advice must name the client and the destination.
@test "dr-forge doctor --deep: explains how to close a master when a launcher is missing from PATH" {
    deep_probe_with 'guest_cmds_path=draugr-shot,draugr-exec,draugr-job'
    run dr-forge doctor --deep
    [ "$status" -eq 0 ]
    [[ "$output" == *'ok   11 agent commands'* ]]
    [[ "$output" == *'This SSH session cannot find these installed launchers on PATH: draugr-visible'* ]]
    [[ "$output" == *'Closing the master ends every SSH channel on that connection.'* ]]
    [[ "$output" == *'If the mound has an open master for this VM, run this in the mound.'* ]]
    [[ "$output" == *'ssh -O exit mock-vm.forge'* ]]
    [[ "$output" != *'Run dr-forge init to install them'* ]]
}

@test "dr-forge doctor: link 11 needs --deep and says so" {
    run dr-forge doctor
    [ "$status" -eq 0 ]
    [[ "$output" == *'11 agent commands'*'not tested. Use --deep'* ]]
}

# Every launcher an installer writes has to be in the probe's table, or
# doctor reports the old set as complete and says nothing about the new
# command.
@test "dr-forge doctor: every agent command an installer writes is in the probe's table" {
    local cmd names count
    names=$(grep -oh 'draugr-[a-z]*\.cmd' "$DR_ROOT"/lib/forge/guest/install-*.ps1 | sort -u)
    count=$(printf '%s\n' "$names" | grep -c .)
    # A search that finds nothing would make the loop below vacuous.
    [ "$count" -ge 4 ] || {
        printf 'the search for installed launchers found only: %s\n' "$names" >&2
        return 1
    }
    for cmd in $names; do
        grep -qF -e "$cmd" "$DR_ROOT/lib/forge/probe.ps1" || {
            printf '%s is installed in the guest, but dr-forge doctor never looks for it\n' "$cmd" >&2
            return 1
        }
    done
}

# Two files answer "is anybody signed in at the console": the probe, which
# has to work when draugr-visible is not installed, and draugr-visible
# --check. explorer.exe is the test in both, because it is the interactive
# shell and so runs in the signed-in session and in no other.
@test "dr-forge doctor: the console-session test matches the one draugr-visible --check uses" {
    local p="$DR_ROOT/lib/forge/probe.ps1"
    local v="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    grep -qF -e 'Get-Process -Name explorer' "$p"
    grep -qF -e 'Get-Process -Name explorer' "$v"
    grep -qF -e '$_.SessionId -gt 0' "$p"
    grep -qF -e '$_.SessionId -gt 0' "$v"
}

# The guest half of the deep probe travels as base64 of UTF-16LE on a
# command line, which cmd.exe caps at 8191 characters. That is 8/3 of the
# script's size, so about 3000 characters of script. Over the cap the
# script arrives truncated and comes back as a parse error that says
# nothing about the cause, so the budget is measured here instead.
@test "dr-forge doctor: the guest probe script still fits on a command line" {
    local chars
    chars=$(sed -n "/\$guestPs = @'/,/^'@/p" "$DR_ROOT/lib/forge/probe.ps1" | wc -c)
    [ "$chars" -gt 400 ] || {
        printf 'the here-string extraction found only %s bytes\n' "$chars" >&2
        return 1
    }
    [ "$chars" -le 3000 ] || {
        printf 'the guest probe script is %s characters. Over about 3000 it cannot be sent.\n' "$chars" >&2
        return 1
    }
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
    probe_with 'port_uia=down' 'port_ue=down'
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
    probe_with 'port_ssh_far=silent'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"guest SSH did not answer"* ]]
}

# Report a different banner separately from no response.
@test "dr-forge status: reports a non-SSH reply on port 18022" {
    probe_with 'port_ssh_far=other: HTTP/1.1 400 Bad Request'
    run dr-forge status
    [ "$status" -eq 0 ]
    [[ "$output" == *"unexpected response from the guest"* ]]
    [[ "$output" == *"400 Bad Request"* ]]
}

# Use source checks for the Windows probe. Strip comments so a
# comment naming the port cannot pass by itself.
#
# Make sure that the probe reads the SSH port from the table that uses the
# variables in ports.ps1.
@test "probe: includes the data forward on the pinned SSH port" {
    local p="$DR_ROOT/lib/forge/probe.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF "Key = 'ssh';   Port = \$DrForgeSshPort"
    printf '%s\n' "$code" | grep -qF "Emit \"port_\$(\$f.Key)\""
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
    printf '%s\n' "$pc" | grep -qF "Emit 'port_ssh_far' 'silent'"
    printf '%s\n' "$pc" | grep -qF 'other: $banner'
    printf '%s\n' "$pc" | grep -qF "match '^SSH-'"
    printf '%s\n' "$fc" | grep -qF 'silent)'
    printf '%s\n' "$fc" | grep -qF 'other:*)'
}

# Use the banner to show a silent far end even without --deep.
@test "dr-forge doctor: reports a silent guest on port 18022 without --deep" {
    probe_with 'port_ssh_far=silent'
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
    probe_with 'tunnel_task=absent' 'port_uia=down' 'port_ue=down' 'port_ssh=down'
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
    probe_with 'port_uia=down'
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
    # key-mounds is the reconciliation pass reading what the guest authorizes,
    # per mound and with the key body. It runs after the tunnel probe and asks
    # for nothing else.
    modes=$(grep -oE '\-Mode [a-z-]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    [ "$modes" = "start tunnel key-mounds " ]
    ! grep -q -- '-TunnelScript' "$DR_MOCK_LOG"
}

# Use DRAUGR_REQUIRES for the gateway. Report that key along
# with the missing gateway port.
@test "dr-forge up: explains how to name a gateway when the proxy is unavailable" {
    probe_with 'port_proxy=down'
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
    modes=$(grep -oE '\-Mode [a-z-]+' "$DR_MOCK_LOG" | awk '{print $2}' | tr '\n' ' ')
    # Restore missing keys before opening the optional viewer so the window
    # cannot delay recovery.
    [ "$modes" = "start tunnel key-mounds screen " ]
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

# --- the script runner ------------------------------------------------------
#
# An agent in a mound reaches the guest with `ssh <vm>.forge <command>`, where
# everything after the host name is one string that crosses the agent's shell,
# SSH, cmd.exe and PowerShell, each with its own idea of a quote. draugr-exec
# takes the script on standard input instead, so nothing is quoted anywhere and
# the whole script is one logon.
#
# These tests read the installer's text. tests/forge-ps.bats runs the script it
# generates.
#
# Several of them strip comment lines before searching. A comment that explains
# why something is wrong has to stay free to name it, and a whole-file grep
# then matches the explanation instead of the code. Two checks here were
# written without that and passed against a file with the setting deleted.

@test "lib/forge/guest/install-exec.ps1: names the Draugr installer as the source" {
    [ -f "$DR_ROOT/lib/forge/guest/install-exec.ps1" ]
    # Generated files must point to the installer in this repository.
    run grep -c 'draugr-gateway' "$DR_ROOT/lib/forge/guest/install-exec.ps1"
    [ "$output" = 0 ]
    run grep -c 'Draugr made this with lib/forge/guest/install-exec.ps1' \
        "$DR_ROOT/lib/forge/guest/install-exec.ps1"
    # Both generated files say it: the runner and the trigger.
    [ "$output" -ge 2 ]
}

# init uses DRAUGR_CHANGED to distinguish a new install from one
# that is already present.
@test "lib/forge/guest/install-exec.ps1: reports whether it changed anything" {
    grep -q 'DRAUGR_CHANGED=0' "$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -q 'DRAUGR_CHANGED={0}' "$DR_ROOT/lib/forge/guest/install-exec.ps1"
    # Compare file bodies before writing. Otherwise a rerun claims an install
    # every time and provisioning can never report a quiet run.
    run grep -c 'already current' "$DR_ROOT/lib/forge/guest/install-exec.ps1"
    [ "$output" -ge 2 ]
}

# Through ssh, stdin is a pipe carrying UTF-8 while the console input code page
# is not UTF-8. Measured: [Console]::In turned three characters into seven.
# Outgoing, the console page replaced U+2713 with the single byte 0x56, the
# letter V, which is valid text with the wrong content.
@test "lib/forge/guest/install-exec.ps1: reads and writes UTF-8 explicitly" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -q 'OpenStandardInput' "$f"
    grep -q 'System.IO.StreamReader' "$f"
    grep -q 'UTF8Encoding($false)' "$f"

    # Code only, both ways round.
    run bash -c "grep -nE 'Console\]::In\.' '$f' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
    run bash -c "grep -nE 'Console\]::OutputEncoding =' '$f' \
        | grep -qvE '^[0-9]+:[[:space:]]*#'"
    [ "$status" -eq 0 ]
}

# The submitted text is compiled in memory. The first draft wrote it to a
# temporary .ps1 and dot-sourced that, on the grounds that the two differ on
# exit-code propagation; measured, with try/catch in place they do not. Without
# the file there is nothing to leave behind, no dependency on $env:TEMP, no new
# .ps1 for a virus scanner to open on every call, and no encoding round trip to
# get right -- PowerShell 5.1 reads a BOM-less .ps1 as ANSI, and a non-ASCII
# script written without one fails to parse.
@test "lib/forge/guest/install-exec.ps1: compiles the script without a temporary file" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"

    # The runner's body alone. The claim is about run.ps1, and the installer
    # also carries draugr-job, which writes status.json with WriteAllText on
    # purpose: an atomic rename needs a file to rename. Grepping the whole
    # installer would report that write as a violation of a rule about a
    # different script.
    local body="$DR_TMP/runner-body.ps1"
    awk '
        $0 ~ /^\$runnerBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/       { inside = 0; seen = 1; next }
        inside                      { print }
        END { exit !seen }
    ' "$f" > "$body"
    [ -s "$body" ]

    grep -qF '& ([scriptblock]::Create($text))' "$body"
    grep -q '} catch {' "$body"

    # No file is written, and none of the encoding round trip survives.
    local pat
    for pat in 'WriteAllText' 'env:TEMP' 'UTF8Encoding\($true\)'; do
        run bash -c "grep -nE '$pat' '$body' | grep -vE '^[0-9]+:[[:space:]]*#'"
        [ -z "$output" ]
    done

    # & and not . : a child scope rather than the wrapper's own.
    run grep -nE '^[[:space:]]*\. \(\[scriptblock\]' "$body"
    [ "$status" -ne 0 ]
}

# An uncaught throw escapes the invocation, so without the catch the only sign
# of a failed script is its exit code. And the code must come from
# $LASTEXITCODE: measured, $? is True after the invocation whatever the script
# did, because it reports the invocation and not the script.
@test "lib/forge/guest/install-exec.ps1: reports a failure and takes the real code" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    run bash -c "grep -n \"Write-Err 'the script raised\" '$f' \
        | grep -qvE '^[0-9]+:[[:space:]]*#'"
    [ "$status" -eq 0 ]
    run bash -c "grep -nE '\\\$DraugrExecCode = \\\$LASTEXITCODE' '$f' \
        | grep -qvE '^[0-9]+:[[:space:]]*#'"
    [ "$status" -eq 0 ]
}

# --- draugr-job, the text checks ---------------------------------------------

# Code in C:\ProgramData\draugr-<name>, data the agent reads in C:\Draugr. The
# guest already does this eight times each way, and a job record and its log
# are data the agent reads.
@test "lib/forge/guest/install-exec.ps1: the job store is under C:\\Draugr" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -qF "jobStore = 'C:\\Draugr\\jobs'" "$f"
    # The code still goes to ProgramData, and the store must not follow it.
    run bash -c "grep -nE 'jobStore = .C:..ProgramData' '$f'"
    [ "$status" -ne 0 ]
}

# Remove the job store so its build logs stay out of copies of the image.
@test "lib/forge/guest/cleanup.ps1: removes the job store and says why" {
    local f="$DR_ROOT/lib/forge/guest/cleanup.ps1"
    grep -qF "\$jobStore = 'C:\\Draugr\\jobs'" "$f"
    grep -qF 'Remove-Measured ' "$f"
    grep -qF 'Clear the job store before you save the base image.' "$f"
}

# Measure reclaimed space after deletion. If the job store still
# has files, cleanup must fail. forge-ps.bats checks the measurement
# with a locked log.
@test "lib/forge/guest/cleanup.ps1: a job store that survives fails the run" {
    local f="$DR_ROOT/lib/forge/guest/cleanup.ps1"
    # A bare Get-Mb in a Report would count space before deletion.
    # The allowed calls subtract the size that remains.
    run bash -c "grep -nE \"Report [^()]*[(]Get-Mb\" '$f'"
    [ -z "$output" ]
    [ "$(grep -c 'Remove-Quietly' "$f")" -eq 0 ]
    # The remaining file count decides the exit status.
    grep -qF '$jobsLeft = Remove-JobStore' "$f"
    grep -qF 'if (-not $WhatIfOnly -and $jobsLeft -gt 0) {' "$f"
    grep -qF 'Image cleanup FAILED' "$f"
    run bash -c "awk '/jobsLeft -gt 0/,0' '$f' | grep -c 'exit 1'"
    [ "$output" -eq 1 ]
    # Four reasons to fail, and each one has its own exit: a linked store, a
    # runner that is still running, a store that could not be read, and files
    # that remain.
    grep -qF 'if (-not $WhatIfOnly -and $jobStoreLinked) {' "$f"
    grep -qF 'if (-not $WhatIfOnly -and $jobRunnerUp) {' "$f"
    grep -qF 'if (-not $WhatIfOnly -and $jobsLeft -lt 0) {' "$f"
    run bash -c "awk '/WhatIfOnly -and .jobStoreLinked/,0' '$f' | grep -c 'exit 1'"
    [ "$output" -eq 4 ]
    # Failing to read the store is not the same as finding it empty.
    grep -qF 'return -1' "$f"
    grep -qF 'could not be read' "$f"
    # Count again after the other steps, so a job that was still finishing
    # when the first count was taken cannot leave its log in the image.
    grep -qF 'if (-not $WhatIfOnly -and $jobsLeft -eq 0) { $jobsLeft = Get-FileCount @($jobStore) }' "$f"
    # Tell the operator how to stop a job before retrying cleanup.
    grep -qF 'draugr-job stop <id>' "$f"
    # Leave the job store in place during an estimate.
    grep -qF 'not $WhatIfOnly -and' "$f"
}

# Read the actual store from the registered task. If the installer used
# -Store, cleaning the default directory can leave job files in the image.
@test "lib/forge/guest/cleanup.ps1: takes the job store from the registered task" {
    local f="$DR_ROOT/lib/forge/guest/cleanup.ps1" arg task def stop count
    grep -qF '[string]$JobStore = ' "$f"
    grep -qF '[string]$JobTask = ' "$f"
    grep -qF '$jobStore = Get-RegisteredJobStore $JobTask' "$f"
    # Use the argument first, then the task and finally the default.
    arg=$(grep -n '^\$jobStore = \$JobStore$' "$f" | cut -d: -f1)
    task=$(grep -n 'Get-RegisteredJobStore \$JobTask' "$f" | head -1 | cut -d: -f1)
    def=$(grep -nF "jobStore = 'C:\\Draugr\\jobs'" "$f" | head -1 | cut -d: -f1)
    [ -n "$arg" ]
    [ -n "$task" ]
    [ -n "$def" ]
    [ "$arg" -lt "$task" ]
    [ "$task" -lt "$def" ]
    # Say which of the three answered, so an operator can see that cleanup and
    # the runner are talking about the same directory.
    grep -qF 'job store   {0}  (from {1})' "$f"
    grep -qF 'the default, because no task is registered' "$f"
    # Stop the runner before the store is counted and removed. A job that
    # starts during cleanup writes its log into a directory already counted.
    stop=$(grep -n 'Stop-ScheduledTask -TaskName \$JobTask' "$f" | head -1 | cut -d: -f1)
    count=$(grep -n '\$jobsLeft = Remove-JobStore' "$f" | head -1 | cut -d: -f1)
    [ -n "$stop" ]
    [ -n "$count" ]
    [ "$stop" -lt "$count" ]
    grep -qF 'Disable-ScheduledTask -TaskName $JobTask' "$f"
    # A runner that is still running after that is a failure of its own.
    grep -qF 'is still running' "$f"
}

# Report a failed cleanup in provisioning and exit with status 1.
@test "lib/forge/provision.ps1: a failed cleanup is reported and ends the run" {
    local f="$DR_ROOT/lib/forge/provision.ps1"
    # Report FAILED when the cleanup phase returns a nonzero status.
    run bash -c "grep -F \"Phase 'cleanup'\" '$f' | grep -c FAILED"
    [ "$output" -eq 1 ]
    # Exit with status 1 if any phase fails.
    grep -qF "\$failed = @(\$rows | Where-Object { \$_.Value -match 'FAIL' })" "$f"
    grep -qF 'if ($failed.Count) { exit 1 }' "$f"
}

# draugr-job NEVER launches a job. There is exactly one place per mode where a
# job is created, and a second one here would be a second definition of what a
# job is. `wait` is absent for the same reason: waiting is the synchronous
# launchers' job, and a wait here would be a session by another name.
@test "lib/forge/guest/install-exec.ps1: the job inspector starts nothing and does not wait" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    local body="$DR_TMP/job-body.ps1"
    awk '
        $0 ~ /^\$jobBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/   { inside = 0; seen = 1; next }
        inside                  { print }
        END { exit !seen }
    ' "$f" > "$body"
    [ -s "$body" ]

    local pat
    for pat in 'Start-Process' 'Register-ScheduledTask' 'schtasks' 'Start-Job' \
               'Wait-Process' 'Wait-Job' 'Invoke-Expression'; do
        run bash -c "grep -nE '$pat' '$body' | grep -vE '^[0-9]+:[[:space:]]*#'"
        [ -z "$output" ]
    done
    run bash -c "grep -nE \"^'wait' \\{\" '$body'"
    [ "$status" -ne 0 ]
}

# The retention rule has exactly one definition. When a launcher learns
# --detach it prunes by running this script, rather than carrying a second copy
# of the numbers that could drift from these.
@test "lib/forge/guest/install-exec.ps1: the retention numbers are defined once" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    [ "$(grep -c '^\$KeepLogs = 20$' "$f")" -eq 1 ]
    [ "$(grep -c '^\$KeepRecords = 200$' "$f")" -eq 1 ]
    # And nowhere else in the tree, so there is nothing to drift from.
    run bash -c "grep -rnE 'KeepLogs|KeepRecords' '$DR_ROOT/lib' '$DR_ROOT/bin' \
        | grep -v 'install-exec.ps1'"
    [ -z "$output" ]
}

# stop rewrites the record by renaming a complete file over it. A reader
# polling for the record otherwise reads a half-written one, and that race
# almost never gives a damaged read until the one time it matters. capture.ps1
# moves shot.png into place for the same reason.
#
# This is a text check because the behaviour test cannot see the difference: a
# direct write leaves no temporary file behind either, so "nothing was left
# behind" passes just as well without the rename.
@test "lib/forge/guest/install-exec.ps1: stop replaces the record by rename" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -qF '$tmp = "$sp.tmp"' "$f"
    grep -qF 'Move-Item -LiteralPath $tmp -Destination $sp -Force' "$f"
    # And the write goes to the temporary name, never to status.json itself.
    run bash -c "grep -nE 'WriteAllText\(\\\$sp' '$f'"
    [ "$status" -ne 0 ]
}

@test "lib/forge/guest/install-exec.ps1: installs a draugr-job trigger and reports both commands" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -qF 'rem draugr-job: inspect and stop detached Forge jobs.' "$f"
    # ASCII, like the other trigger: cmd.exe reads a .cmd in the console code
    # page and would echo a BOM.
    #
    # -e, because a pattern that starts with a dash is read as options
    # otherwise: grep takes the E of -Encoding for its own -E and refuses.
    grep -qF -e '-Encoding ASCII' "$f"
    grep -qF 'ssh vm.forge draugr-job list' "$f"
    # -VerifyOnly covers all four files. Checking two of them would report a
    # half-installed guest as installed.
    grep -qF 'foreach ($f in @($runner, $trigger, $job, $jobTrigger))' "$f"
}

# --- draugr-visible, the text checks -----------------------------------------

# One store, two launchers, one inspector. The path appears in more than one
# file because each guest script has to run alone through ssh with no imports,
# so what is checked is that every spelling of it is the same spelling, and
# that no other file has quietly grown a store of its own.
@test "lib/forge: every file that names the job store names the same path" {
    local spellings
    # One dot per separator. An earlier version of this test used two, matched
    # nothing, and then failed on the count rather than on the claim.
    run bash -c "grep -rhoE 'C:.Draugr.jobs' '$DR_ROOT/lib/forge' | sort -u"
    [ "$status" -eq 0 ]
    [ -n "$output" ] || { printf 'the job store path was not found at all\n' >&2; return 1; }
    spellings=$(printf '%s\n' "$output" | grep -c .)
    [ "$spellings" -eq 1 ] || {
        printf 'the job store is spelled %s different ways:\n%s\n' "$spellings" "$output" >&2
        return 1
    }
    run bash -c "grep -rlE 'C:.Draugr.jobs' '$DR_ROOT/lib/forge' \
        | xargs -n1 basename | sort | tr '\n' ' '"
    [ "$output" = "cleanup.ps1 install-exec.ps1 install-visible.ps1 " ]
}

# Use the same queue lock for starting and canceling a job.
@test "lib/forge: the job queue lock is spelled the same in both files" {
    local spellings
    # Match the closing quote so grep distinguishes the full mutex name.
    run bash -c "grep -rhoE \"'Global.draugr-visible-queue'\" '$DR_ROOT/lib/forge' | sort -u"
    [ "$status" -eq 0 ]
    [ -n "$output" ] || { printf 'the queue lock name was not found at all\n' >&2; return 1; }
    spellings=$(printf '%s\n' "$output" | grep -c .)
    [ "$spellings" -eq 1 ] || {
        printf 'the queue lock is spelled %s different ways:\n%s\n' "$spellings" "$output" >&2
        return 1
    }
    run bash -c "grep -rlE \"'Global.draugr-visible-queue'\" '$DR_ROOT/lib/forge' \
        | xargs -n1 basename | sort | tr '\n' ' '"
    [ "$output" = "install-exec.ps1 install-visible.ps1 " ]
}

# The scheduled task needs the path that install-exec.ps1 uses
# for draugr-job. Check the path before retention depends on it.
@test "lib/forge: draugr-job's path is spelled the same in both files" {
    local spellings
    # Match the full quoted path.
    run bash -c "grep -rhoE \"'C:.ProgramData.draugr-exec.job.ps1'\" '$DR_ROOT/lib/forge' | sort -u"
    [ "$status" -eq 0 ]
    [ -n "$output" ] || { printf 'draugr-job.ps1 path not found at all\n' >&2; return 1; }
    spellings=$(printf '%s\n' "$output" | grep -c .)
    [ "$spellings" -eq 1 ] || {
        printf "draugr-job's path is spelled %s different ways:\n%s\n" "$spellings" "$output" >&2
        return 1
    }
    # The path appears in the runner default and the task argument.
    run bash -c "grep -rlE \"'C:.ProgramData.draugr-exec.job.ps1'\" '$DR_ROOT/lib/forge' \
        | xargs -n1 basename | sort -u | tr '\n' ' '"
    [ "$output" = "install-visible.ps1 " ]
    # Pass the path to the scheduled task.
    grep -qF -e '-LogCapBytes $LogCapBytes -JobScript `"$jobScript`"' \
        "$DR_ROOT/lib/forge/guest/install-visible.ps1"
}

# Both installers must report access during setup and verification.
# forge-ps.bats runs the access report functions. tests/repo.bats
# makes sure that the installers only read permissions.
@test "lib/forge/guest: both job installers report who can write to the store" {
    local f
    for f in install-exec.ps1 install-visible.ps1; do
        local p=$DR_ROOT/lib/forge/guest/$f
        # Keep one copy of each report function at installer scope.
        [ "$(grep -c '^function Get-StoreWriters' "$p")" -eq 1 ]
        [ "$(grep -c '^function Show-StoreAccess' "$p")" -eq 1 ]
        # Report both directories after creation and during verification.
        [ "$(grep -c '^ *Show-StoreAccess ' "$p")" -eq 4 ]
        # Include rights that let another account replace a script.
        grep -qF '$rights::ChangePermissions' "$p"
        grep -qF '$rights::TakeOwnership' "$p"
        grep -qF '$rights::Delete' "$p"
        grep -qF '$rights::DeleteSubdirectoriesAndFiles' "$p"
        # Use the same wording in both reports.
        grep -qF 'Review these entries for write access or related rights.' "$p"

        # State which other factors affect access.
        grep -qF 'Actual access also depends on group membership and deny entries.' "$p"
    done
    # Both installers must use the same function body.
    local a b
    a=$(sed -n '/^function Get-StoreWriters/,/^}/p' \
        "$DR_ROOT/lib/forge/guest/install-exec.ps1")
    b=$(sed -n '/^function Get-StoreWriters/,/^}/p' \
        "$DR_ROOT/lib/forge/guest/install-visible.ps1")
    [ -n "$a" ]
    [ "$a" = "$b" ]
}

@test "lib/forge/guest/install-visible.ps1: registers a task when its configuration differs" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    # Register the task when its configuration differs.
    grep -qF 'if ($existingDiff.Count) {' "$f"
    run bash -c "grep -c 'if (-not (Get-TaskStatus \$TaskName)) {' '$f'"
    [ "$output" -eq 0 ]
    # Build the expected action and account once.
    [ "$(grep -c '^\$taskArgs = ' "$f")" -eq 1 ]
    [ "$(grep -c '^\$taskExec = ' "$f")" -eq 1 ]
    [ "$(grep -c '^\$taskSid = ' "$f")" -eq 1 ]
    # Compare the task during setup and verification.
    [ "$(grep -c 'Get-TaskMismatch' "$f")" -eq 3 ]
    # Report when the existing task matches.
    grep -qF "already has the expected action, account, and logon type." "$f"
}

# Each standalone guest script checks for links. Use the same
# attribute test in each copy.
@test "lib/forge: every guest script that reaches the job store refuses a reparse point" {
    local e="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    local v="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    # Cleanup checks the path before removing it. An earlier test
    # removed a junction and left its target logs on disk.
    local c="$DR_ROOT/lib/forge/guest/cleanup.ps1"
    # install-exec.ps1: the installer itself and the generated draugr-job.
    [ "$(grep -c 'function Test-ReparsePoint(' "$e")" -eq 2 ]
    # install-visible.ps1: the installer, submit.ps1 and runner.ps1.
    [ "$(grep -c 'function Test-ReparsePoint(' "$v")" -eq 3 ]
    [ "$(grep -c 'function Test-ReparsePoint(' "$c")" -eq 1 ]
    # The guest helpers use the same test as layerpath.ps1 on the host.
    [ "$(grep -c 'function Test-ReparsePoint(' "$DR_ROOT/lib/forge/layerpath.ps1")" -eq 1 ]
    # Compare the attribute test in each copy.
    run bash -c "grep -rhoF 'Attributes -band [IO.FileAttributes]::ReparsePoint' \
        '$DR_ROOT/lib/forge' | sort -u | grep -c ."
    [ "$output" -eq 1 ]
    # Walk every part of the store path, including parent directories.
    [ "$(grep -c 'function Test-PathLinkFree(' "$e")" -eq 2 ]
    [ "$(grep -c 'function Test-PathLinkFree(' "$v")" -eq 3 ]
    [ "$(grep -c 'function Test-PathLinkFree(' "$c")" -eq 1 ]
    run bash -c "grep -rhoE 'Test-PathLinkFree \\\$(jobStore|Store)' '$DR_ROOT/lib/forge' | sort -u | grep -c ."
    [ "$output" -eq 2 ]
    # Check the messages for linked stores and jobs.
    grep -qF 'The job store path contains a junction or symbolic link' "$e"
    grep -qF 'Draugr skipped the job command.' "$e"
    grep -qF 'Draugr skipped submission.' "$v"
    # A link added after installation can redirect the store. Examine the
    # whole store path during each scan.
    grep -qF 'Refusing to run jobs. The store path contains a junction or symbolic link.' "$v"
    grep -qF 'Its directory is a junction or symbolic link.' "$v"
    grep -qF 'Its script.ps1 is a junction or symbolic link.' "$v"
    grep -qF 'Job store path contains a junction or symbolic link' "$c"

    # Check the path before removing it so the link is still visible.
    local guard rm
    guard=$(grep -n 'Test-PathLinkFree \$Path' "$c" | head -1 | cut -d: -f1)
    rm=$(grep -n 'Remove-Measured .job store.' "$c" | head -1 | cut -d: -f1)
    [ -n "$guard" ]
    [ -n "$rm" ]
    [ "$guard" -lt "$rm" ]
    # Keep a single guarded call that removes the store.
    [ "$(grep -c 'Remove-Measured .job store.' "$c")" -eq 1 ]
    [ "$(grep -c 'Remove-JobStore \$jobStore' "$c")" -eq 1 ]
    # Fail cleanup for a linked store.
    grep -qF 'if (-not $WhatIfOnly -and $jobStoreLinked) {' "$c"
}

# Check the code directory before writing the files that the task runs.
@test "lib/forge/guest: both job installers refuse a linked code directory" {
    local f p
    for f in install-exec.ps1 install-visible.ps1; do
        p=$DR_ROOT/lib/forge/guest/$f
        grep -qF "The code directory path contains a junction or symbolic link. \$Dir" "$p"
        # Run the path check before writing.
        local guard mk
        guard=$(grep -n 'Test-PathLinkFree \$Dir' "$p" | tail -1 | cut -d: -f1)
        mk=$(grep -n '^New-Item -ItemType Directory -Force -Path \$Dir' "$p" | cut -d: -f1)
        [ -n "$guard" ]
        [ -n "$mk" ]
        [ "$guard" -lt "$mk" ]
        # Report a failed verification for a linked code directory.
        grep -qF "code dir    path contains a junction or symbolic link" "$p"
        # Report both paths during installation and verification.
        [ "$(grep -c '^ *Show-StoreAccess ' "$p")" -eq 4 ]
        [ "$(grep -c "Show-StoreAccess \\\$Dir 'code dir'" "$p")" -eq 2 ]
    done
    # Check the draugr-job path before the runner starts pruning.
    local v=$DR_ROOT/lib/forge/guest/install-visible.ps1
    grep -qF 'Skipped pruning because the draugr-job path contains a junction or symbolic link.' "$v"
    # Make sure that the linked-path branch can reach the message.
    grep -qF 'elseif (-not (Test-PathLinkFree $JobScript))' "$v"
}

# Reject a linked directory before reading the record that selects the script.
@test "lib/forge/guest/install-visible.ps1: the runner checks the paths before it reads a record" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1" claim store dir rec
    claim=$(grep -n '^function Find-AndClaim' "$f" | head -1 | cut -d: -f1)
    [ -n "$claim" ]
    store=$(awk -v s="$claim" 'NR > s && /Test-PathLinkFree \$Store/ { print NR; exit }' "$f")
    dir=$(awk -v s="$claim" 'NR > s && /Test-ReparsePoint \$d.FullName/ { print NR; exit }' "$f")
    rec=$(awk -v s="$claim" 'NR > s && /Read-Record \$d.FullName/ { print NR; exit }' "$f")
    [ -n "$store" ]
    [ -n "$dir" ]
    [ -n "$rec" ]
    [ "$store" -lt "$dir" ]
    [ "$dir" -lt "$rec" ]
}

# A missing start time in an older record can leave the job marked as running.
# Refuse to stop an unidentified process. Leave its record unchanged so
# pruning cannot delete a live job.
@test "lib/forge/guest/install-exec.ps1: stop requires a matching process start time" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1" ask refuse write
    # The strict question is its own function, with one caller: the kill.
    [ "$(grep -c 'function Get-VerifiedJobProcess(' "$f")" -eq 1 ]
    [ "$(grep -c 'Get-VerifiedJobProcess \$r' "$f")" -eq 1 ]
    # The creation time is compared at full precision, as an integer.
    grep -qF '[int64]$Rec.startedTicksUtc -ne $began.Ticks' "$f"
    # A record from before that field is compared to the second, not through
    # the window the reader falls back to.
    grep -qF "began.ToString('yyyy-MM-ddTHH:mm:ssZ') -ne" "$f"
    grep -qF 'Draugr cannot identify process' "$f"
    grep -qF 'Windows reused process ID' "$f"
    # The kill goes through the object whose creation time was just read.
    grep -qF '$target = $verified.Process' "$f"
    grep -qF '$target.Kill()' "$f"
    [ "$(grep -c 'Stop-Process ' "$f")" -eq 0 ]
    # The refusal comes before the record is rewritten, and ends the run.
    ask=$(grep -n 'Get-VerifiedJobProcess \$r' "$f" | cut -d: -f1)
    refuse=$(awk -v s="$ask" 'NR > s && /if \(\$verified.Reason\) \{/ { print NR; exit }' "$f")
    write=$(awk -v s="$ask" "NR > s && /NotePropertyValue 'stopped'/ { print NR; exit }" "$f")
    [ -n "$refuse" ]
    [ -n "$write" ]
    [ "$refuse" -lt "$write" ]
    run bash -c "awk -v s=$refuse 'NR >= s && NR < s + 8' '$f' | grep -c 'exit 1'"
    [ "$output" -eq 1 ]
}

# Hold the lock during the claim, start, and PID write. A stop
# can then see either an accepted job or the recorded process.
# Release the lock before waiting for a long job.
@test "lib/forge/guest/install-visible.ps1: the runner releases the queue lock after launch and before waiting" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1" start release wait_at
    start=$(grep -n 'job = Start-OneJob \$next' "$f" | head -1 | cut -d: -f1)
    [ -n "$start" ]
    release=$(awk -v s="$start" 'NR > s && /Exit-Queue \$m/ { print NR; exit }' "$f")
    wait_at=$(awk -v s="$start" 'NR > s && /Wait-OneJob \$job/ { print NR; exit }' "$f")
    [ -n "$release" ] && [ -n "$wait_at" ]
    [ "$start" -lt "$release" ] || {
        printf 'the lock is released at line %s, before the start at %s\n' "$release" "$start" >&2
        return 1
    }
    [ "$release" -lt "$wait_at" ] || {
        printf 'the wait at line %s is inside the lock, released at %s\n' "$wait_at" "$release" >&2
        return 1
    }
    # The runner refuses a job whose record no longer says accepted.
    grep -qF 'Skipped job $id because its state is' "$f"
}

# LogonType Interactive is the mechanism, as in install-shot.ps1. Every other
# setting differs from that file, and each difference has a reason.
@test "lib/forge/guest/install-visible.ps1: the task is interactive, visible, and measured in hours" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    grep -qF 'LogonType Interactive' "$f"
    grep -qF 'MultipleInstances IgnoreNew' "$f"
    # NOT hidden. draugr-shot hides its console so the screenshot does not
    # photograph it; here the window is the entire point.
    run bash -c "grep -nE 'WindowStyle Hidden' '$f' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
    # Hours, from a measurement, not minutes from a guess: a cold Unreal Editor
    # build took 3 h 56 min, so draugr-shot's two minutes and even two hours
    # would kill a build that was going to succeed.
    grep -qF 'New-TimeSpan -Hours $TimeLimitHours' "$f"
    grep -qF '3 h 56 min' "$f"
    # And 0 means no limit, which Task Scheduler spells as a zero timespan.
    grep -qF '[timespan]::Zero' "$f"
}

# A PowerShell function returns everything written to the pipeline, so a
# Write-Output inside a function that also returns a value makes that text part
# of the value. This cost a job while the runner was being built: the "taking
# over" note became half of the claim function's return value, and Join-Path
# then failed on a drive named after the note. Writing to the handle cannot do
# that from anywhere, which is why Write-Err has always worked this way.
@test "lib/forge/guest/install-visible.ps1: the runner writes its notes to the handle" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    local body="$DR_TMP/vis-runner-body.ps1"
    awk '
        $0 ~ /^\$runnerBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/      { inside = 0; seen = 1; next }
        inside                     { print }
        END { exit !seen }
    ' "$f" > "$body"
    [ -s "$body" ]

    grep -qF '[Console]::Out.WriteLine' "$body"
    run bash -c "grep -nE 'Write-Output' '$body' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
}

# The recorded pid and start time are the JOB process's, not the runner's.
# draugr-job checks a recorded pid against the recorded start time, and a
# runner that drains several jobs started long before the later ones, so its
# own pair would make a running job report itself as lost.
@test "lib/forge/guest/install-visible.ps1: the runner records the job process, not itself" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    local body="$DR_TMP/vis-runner-pid.ps1"
    awk '
        $0 ~ /^\$runnerBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/      { inside = 0; seen = 1; next }
        inside                     { print }
        END { exit !seen }
    ' "$f" > "$body"
    [ -s "$body" ]

    grep -qF '$rec | Add-Member -NotePropertyName pid -NotePropertyValue $p.Id -Force' "$body"
    run bash -c "grep -nE 'NotePropertyName pid -NotePropertyValue \\\$PID' '$body'"
    [ "$status" -ne 0 ]
    # MEASURED, and the reason the exit code works at all: with -PassThru the
    # ExitCode is EMPTY after WaitForExit unless the Handle was touched while
    # the process was alive.
    grep -qF '$null = $p.Handle' "$body"
}

# The submitter starts the task with a cmdlet, and this is the cure for a bug
# the project has already paid for once.
@test "lib/forge/guest/install-visible.ps1: the submitter starts the task with a cmdlet" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    local body="$DR_TMP/vis-submit-body.ps1"
    awk '
        $0 ~ /^\$submitBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/      { inside = 0; seen = 1; next }
        inside                     { print }
        END { exit !seen }
    ' "$f" > "$body"
    [ -s "$body" ]

    grep -qF 'Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop' "$body"
    # And NOT schtasks with its stderr redirected. PowerShell 5.1 wraps a
    # redirected native stderr line as a NativeCommandError, and the Stop
    # preference makes it terminating, so a task that is not registered killed
    # the script before it could say anything. tests/lint-native-stderr.sh
    # looks for the pattern; this holds the cure in place.
    run bash -c "grep -nE 'schtasks' '$body' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]

    # MEASURED: PowerShell 5.1 reads a BOM-less file as ANSI, so a job script
    # with a non-ASCII character in it becomes mojibake and fails to parse.
    # draugr-exec compiles its script in memory and needs no BOM; this one has
    # to be a file, because schtasks /run cannot pass an argument and the job
    # therefore travels through the filesystem.
    grep -qF 'UTF8Encoding($true)' "$body"
}

@test "lib/forge/guest/install-visible.ps1: installs four files and verifies all of them" {
    local f="$DR_ROOT/lib/forge/guest/install-visible.ps1"
    # Checking two of them would report a half-installed guest as installed.
    grep -qF 'foreach ($f in @($submit, $runner, $wrap, $trigger))' "$f"
    grep -qF 'rem draugr-visible: run a PowerShell script where the operator can see it.' "$f"
    # The trigger is ASCII: cmd.exe reads a .cmd in the console code page and
    # would echo a BOM.
    grep -qF "Write-IfDifferent \$trigger \$triggerBody 'ASCII'" "$f"
    # It passes every argument and the exit code through, and does nothing else.
    grep -qF '%*' "$f"
    grep -qF 'exit /b %ERRORLEVEL%' "$f"
}

# THE WRAPPER SPLIT, and this test is what keeps the decision honest.
#
# dr_forge_exec sets SilentlyContinue and then writes every $Error entry to
# stderr. For an operator reading `dr-forge exec` that is a feature: it
# surfaces what SilentlyContinue would otherwise hide. For a script an agent
# wrote it is a false failure, because a handled error followed by success
# exits 0 with an error message on stderr.
#
# Both halves are asserted. A test that only checked draugr-exec would pass
# just as well if dr-forge exec had quietly lost its replay, and the two would
# have converged with nothing to show it.
@test "draugr-exec and dr-forge exec keep separate error contracts" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    local c="$DR_ROOT/lib/forge/common.sh"

    # The host side keeps today's behaviour.
    grep -q "ErrorActionPreference = 'SilentlyContinue'" "$c"
    grep -q 'if ($Error.Count)' "$c"

    # The guest runner has neither. Code only: the comments explain the split.
    run bash -c "grep -n \"ErrorActionPreference = 'SilentlyContinue'\" '$f' \
        | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
    # $Error[.[] and not plain $Error: the latter also matches
    # $ErrorActionPreference, which the runner sets on purpose. What must be
    # absent is a USE of the collection: $Error.Count, $Error[0], $Error.Clear.
    run bash -c "grep -nE '\\\$Error[.[]' '$f' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]

    # And it hands the script the preference a typed session would have, so the
    # script's own choice is what decides.
    grep -q "ErrorActionPreference = 'Continue'" "$f"
}

# The trigger exists only so cmd.exe, the sshd default shell, can start
# PowerShell. It must pass its own standard input through and give back the
# exit code it got. Without the last line a failed build looks like a success.
@test "lib/forge/guest/install-exec.ps1: the trigger passes stdin and the code through" {
    local f="$DR_ROOT/lib/forge/guest/install-exec.ps1"
    grep -q 'draugr-exec.cmd' "$f"
    grep -qF 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$runner" %*' "$f"
    grep -qF 'exit /b %ERRORLEVEL%' "$f"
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


# --- Forge keys after a rebuild ---
#
# dr-up --recreate removes ~/.ssh/draugr_forge and the managed SSH block. The
# guest can still authorize the old key. Compare the current files with
# authorized_keys because a separate record can disappear or become stale.

# DR_MOCK_MOUND="$HOME" makes the mound probe read this test's own home, so a
# test creates and removes the mound's key directly.
key_state_mound() {
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    mkdir -p "$HOME/.ssh"
    printf 'Host unrelated\n    HostName example.test\n' > "$HOME/.ssh/config"
}

mound_holds_key() {
    printf 'private\n' > "$HOME/.ssh/draugr_forge"
    printf 'ssh-ed25519 AAAATEST mound\n' > "$HOME/.ssh/draugr_forge.pub"
}

mound_lost_key() {
    rm -f "$HOME/.ssh/draugr_forge" "$HOME/.ssh/draugr_forge.pub"
}

@test "dr_forge_mound_key_state: distinguishes five states when both queries succeed" {
    dr_load_common
    dr_forge_available
    key_state_mound

    # Authorized and holding its key.
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    mound_holds_key
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=healthy* ]]

    # Authorized and holding nothing: the mound was rebuilt.
    mound_lost_key
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=recreated* ]]

    # Holding a key the guest does not authorize.
    export DR_MOCK_GUEST_MOUNDS=
    mound_holds_key
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=revoked* ]]

    # Neither side has anything, so this is not a forge mound.
    mound_lost_key
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=none* ]]
}

# The guest and mound can use different keys under the same name. Comparing
# only the names once reported this state as healthy.
@test "dr_forge_mound_key_state: a key the guest does not authorize is not healthy" {
    dr_load_common
    dr_forge_available
    key_state_mound
    mound_holds_key
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    export DR_MOCK_GUEST_KEYS='draugr-testrepo=AAAADIFFERENT'
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=mismatched* ]]
    [[ "$output" != *state=healthy* ]]

    # The same pair, matching again, is healthy. Without this the test would
    # pass for a function that answered "mismatched" to everything.
    export DR_MOCK_GUEST_KEYS='draugr-testrepo=AAAATEST'
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=healthy* ]]
}

# An empty public key file blocks the comparison and nothing else. It must not
# be read as a verdict in either direction.
@test "dr_forge_mound_key_state: a key whose body cannot be read is not compared" {
    dr_load_common
    dr_forge_available
    key_state_mound
    printf 'private\n' > "$HOME/.ssh/draugr_forge"
    : > "$HOME/.ssh/draugr_forge.pub"
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=unreadable* ]]
    [[ "$output" != *state=healthy* ]]
    [[ "$output" != *state=mismatched* ]]

    # With the guest authorizing nothing, the unreadable body is irrelevant:
    # whatever the mound holds, the guest does not trust it.
    export DR_MOCK_GUEST_MOUNDS=
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=revoked* ]]
}

@test "dr_forge_mound_key_state: a guest entry for another mound is not this one" {
    dr_load_common
    dr_forge_available
    key_state_mound
    mound_lost_key
    # A prefix is not a match. Otherwise "web" would be read as authorized
    # because the guest lists "web-api".
    export DR_MOCK_GUEST_MOUNDS='draugr-testrepo-api draugr-testrep'
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=none* ]]
    [[ "$output" != *state=recreated* ]]
}

@test "dr_forge_mound_key_state: a guest that does not answer is unreadable, not unauthorized" {
    dr_load_common
    dr_forge_available
    key_state_mound
    mound_lost_key
    export DR_MOCK_FAIL=powershell
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    # "I could not ask" and "the guest authorizes nothing" are different
    # answers. Only one of them means there is nothing to repair.
    [[ "$output" == *state=unreadable* ]]
    [[ "$output" != *state=none* ]]
    [[ "$output" != *state=recreated* ]]
}

@test "dr_forge_mound_key_probe: a mound that does not answer is a failure" {
    dr_load_common
    dr_forge_available
    key_state_mound
    export DR_MOCK_FAIL=exec
    run dr_forge_mound_key_probe draugr-testrepo
    [ "$status" -ne 0 ]
}

@test "dr_forge_mound_key_state: a mound that does not answer is unreadable, not keyless" {
    dr_load_common
    dr_forge_available
    key_state_mound
    mound_holds_key
    # The guest authorizes it, so a probe read as "no key" would say recreated
    # and dr-up would re-add a key over a mound it could not even read.
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    export DR_MOCK_FAIL=exec
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *state=unreadable* ]]
    [[ "$output" != *state=recreated* ]]
}

@test "dr_forge_mound_key_probe: an answer without the key fact is a failure" {
    dr_load_common
    dr_forge_available
    # Leave DR_MOCK_MOUND unset. The mock echoes the probe script and both
    # possible answers. Neither is a result.
    export DR_MOCK_STATE=running
    run dr_forge_mound_key_probe draugr-testrepo
    [ "$status" -ne 0 ]
    [[ "$output" != *key=* ]]
}

@test "dr_forge_mound_key_state: reports the managed block beside the key state" {
    dr_load_common
    dr_forge_available
    key_state_mound
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    mound_holds_key

    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *mux=no* ]]

    printf '%s\n' 'ControlPath ~/.ssh/cm-%n' >> "$HOME/.ssh/config"
    run dr_forge_mound_key_state mock-vm draugr-testrepo
    [[ "$output" == *mux=yes* ]]
    [[ "$output" == *state=healthy* ]]
}

@test "dr_forge_guest_mound_keys: reads the managed entries and nothing else" {
    dr_load_common
    dr_forge_available
    export DR_MOCK_GUEST_MOUNDS='draugr-one draugr-two'
    export DR_MOCK_GUEST_KEYS='draugr-two=AAAAOTHER'
    run dr_forge_guest_mound_keys mock-vm
    [ "$status" -eq 0 ]
    # Compare the full lines so extra fields and unexpected entries fail the
    # test.
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "draugr-one"$'\t'"AAAATEST" ]
    [ "${lines[1]}" = "draugr-two"$'\t'"AAAAOTHER" ]
}

# A guest that answers something else must not have its text read as an
# authorization. Only a well-formed "<mound><tab><body>" line counts.
@test "dr_forge_guest_mound_keys: refuses a line that is not a mound and a key" {
    dr_load_common
    dr_forge_available
    # Only one entry is valid. Ignore the heading, a comment without a key, a
    # name with spaces and invalid key data.
    export DR_MOCK_GUEST_KEYS_RAW='--- authorized entries, by comment ---
  draugr-mound:draugr-one
draugr one	AAAATEST
draugr-three	not a key body
draugr-one	AAAATEST'
    run dr_forge_guest_mound_keys mock-vm
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [ "${lines[0]}" = "draugr-one"$'\t'"AAAATEST" ]
}

@test "dr-forge doctor: explains how to replace a lost key after a rebuild" {
    forge_key_mound
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" == *'was rebuilt and lost its Forge key'* ]]
    [[ "$output" == *'dr-forge key add'* ]]
    # One write replaces the key and drops the stale entry, so no revoke step.
    [[ "$output" == *'replace the old key in one write'* ]]
}

@test "dr-forge doctor: a key the guest does not authorize is reported as revoked" {
    forge_key_mound
    : > "$HOME/.ssh/draugr_forge"
    printf 'ssh-ed25519 AAAATEST mound\n' > "$HOME/.ssh/draugr_forge.pub"
    export DR_MOCK_GUEST_MOUNDS=
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" == *'does not authorize'* ]]
    [[ "$output" != *'was rebuilt'* ]]
}

@test "dr-forge doctor: a key that differs from the guest's entry is reported" {
    forge_key_mound
    printf 'private\n' > "$HOME/.ssh/draugr_forge"
    printf 'ssh-ed25519 AAAATEST mound\n' > "$HOME/.ssh/draugr_forge.pub"
    export DR_MOCK_GUEST_MOUNDS=draugr-testrepo
    export DR_MOCK_GUEST_KEYS='draugr-testrepo=AAAADIFFERENT'
    run env "DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)" dr-forge doctor
    [[ "$output" == *'holds a different key from the one the guest authorizes'* ]]
    [[ "$output" == *'dr-forge key add'* ]]
    [[ "$output" == *'dr-forge key rm draugr-testrepo'* ]]
    # The old report. This is the regression the comparison exists to stop.
    [[ "$output" != *"authorized in the guest as draugr-mound:draugr-testrepo"* ]]
}

# Automatically replacing a different key can undo an operator's revocation.
@test "dr-forge up: never replaces a key that differs from the guest's entry" {
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    export DR_MOCK_NAMES=draugr-other DR_MOCK_NAME=draugr-other
    export DR_MOCK_GUEST_MOUNDS=draugr-other
    export DR_MOCK_GUEST_KEYS='draugr-other=AAAADIFFERENT'
    mkdir -p "$HOME/.ssh"
    printf 'Host unrelated\n    HostName example.test\n' > "$HOME/.ssh/config"
    printf 'private\n' > "$HOME/.ssh/draugr_forge"
    # Use valid key data and the mound name as the comment. Otherwise
    # dr_forge_mound_key_add fails before it reaches the guest.
    printf 'ssh-ed25519 %s draugr-other\n' 'AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' > "$HOME/.ssh/draugr_forge.pub"
    : > "$DR_MOCK_LOG"

    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *'does not authorize'* ]]
    ! grep -q -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
}

@test "dr-forge up: re-adds the key of a mound rebuilt while the forge was off" {
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    export DR_MOCK_NAMES=draugr-other DR_MOCK_NAME=draugr-other
    export DR_MOCK_GUEST_MOUNDS=draugr-other
    mkdir -p "$HOME/.ssh"
    printf 'Host unrelated\n    HostName example.test\n' > "$HOME/.ssh/config"
    : > "$DR_MOCK_LOG"

    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *'was rebuilt'* ]]
    # The pass needs no project configuration, so it repairs a mound that
    # belongs to another project.
    grep -F -- '-Mode key-add -Vm mock-vm -KeyComment draugr-other' "$DR_MOCK_LOG"
    [ -s "$HOME/.ssh/draugr_forge" ]
    # Automatic recovery must pass -ReplaceOnly. A revocation after the first
    # read must remain in effect.
    grep -F -- '-ReplaceOnly' "$DR_MOCK_LOG"
}

# An explicit dr-forge key add can create the first guest entry.
@test "dr-forge key add: authorizes a mound the guest does not list yet" {
    forge_key_mound
    export DR_MOCK_GUEST_MOUNDS=
    : > "$DR_MOCK_LOG"
    run dr-forge key add
    [ "$status" -eq 0 ]
    grep -F -- '-Mode key-add -Vm mock-vm -KeyComment draugr-testrepo' "$DR_MOCK_LOG"
    ! grep -F -- '-ReplaceOnly' "$DR_MOCK_LOG" || return 1
}

@test "dr-forge up: never authorizes a mound the guest does not already list" {
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    export DR_MOCK_NAMES=draugr-other DR_MOCK_NAME=draugr-other
    export DR_MOCK_GUEST_MOUNDS=
    mkdir -p "$HOME/.ssh"
    : > "$DR_MOCK_LOG"

    run dr-forge up
    [ "$status" -eq 0 ]
    # Only the operator can grant first access with dr-forge key add.
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
    [ ! -e "$HOME/.ssh/draugr_forge" ]
}

@test "dr-forge up: reports a failed guest key query" {
    export DR_MOCK_STATE=running DR_MOCK_MOUND="$HOME"
    export DR_MOCK_GUEST_RC=3
    mkdir -p "$HOME/.ssh"
    : > "$DR_MOCK_LOG"

    run dr-forge up
    [ "$status" -eq 0 ]
    [[ "$output" == *'could not read the authorized keys of the guest'* ]]
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
}

# The first dr-layer provision --iso test exposed failures in key setup and
# guest directory creation.

# A new guest trusts only the AppSandbox deployment key. Install the Draugr
# admin key before creating the staging directory.
@test "provision.ps1: creates the guest staging directory after installing keys" {
    local p="$DR_ROOT/lib/forge/provision.ps1" keys gdir
    keys=$(grep -n "^Say 'keys'" "$p" | cut -d: -f1)
    gdir=$(grep -n '^\$script:gdir = New-GuestRunDir' "$p" | cut -d: -f1)
    [ -n "$keys" ]
    [ -n "$gdir" ]
    [ "$gdir" -gt "$keys" ]
}

# Quoting this path stripped backslashes between WSL, powershell.exe and
# ssh.exe. The final exit 0 hid the failed mkdir.
@test "Forge scripts report failures of remote commands" {
    local f code hits=
    # Ignore comments that quote the faulty command.
    for f in "$DR_ROOT"/lib/forge/*.ps1; do
        code=$(grep -vE '^[[:space:]]*#' "$f")
        if printf '%s\n' "$code" | grep -qF '2>nul & exit 0'; then
            hits="$hits $(basename "$f")"
        fi
    done
    [ -z "$hits" ] || { echo "these swallow a remote status:$hits" >&2; return 1; }
}

@test "Forge scripts use unquoted paths for remote mkdir" {
    local f code hits=
    for f in "$DR_ROOT"/lib/forge/*.ps1; do
        code=$(grep -vE '^[[:space:]]*#' "$f")
        if printf '%s\n' "$code" | grep -q 'cmd /c mkdir `"'; then
            hits="$hits $(basename "$f")"
        fi
    done
    [ -z "$hits" ] || { echo "these quote a remote mkdir path:$hits" >&2; return 1; }
}

# Both scripts create directories under %ProgramData%. Use the same helper
# for each.
@test "vault-access and screen-access use the shared mkdir helper" {
    local f code
    for f in vault-access.ps1 screen-access.ps1; do
        code=$(grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/$f")
        printf '%s\n' "$code" | grep -qF 'Get-GuestMkdirCommand $destWin' || {
            echo "$f does not use Get-GuestMkdirCommand" >&2
            return 1
        }
        printf '%s\n' "$code" | grep -qF "guestexec.ps1" || {
            echo "$f does not load the helper it calls" >&2
            return 1
        }
    done
}

# Report each failed scp command to the caller.
@test "vault-access and screen-access check every copy into the guest" {
    local f code n
    for f in vault-access.ps1 screen-access.ps1; do
        code=$(grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/$f")
        # One status check for the mkdir and one for each scp.
        n=$(printf '%s\n' "$code" | grep -c 'LASTEXITCODE -ne 0')
        [ "$n" -ge 4 ] || {
            echo "$f has only $n status checks around its copies" >&2
            return 1
        }
    done
}

# The vault phase once reported success after failed copies. VS Code then
# lacked access to its installer on the share.
@test "provision.ps1: inspects the guest files before reporting vault installation" {
    local p="$DR_ROOT/lib/forge/provision.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF 'draugr-vault\smb.pass'
    printf '%s\n' "$code" | grep -qF 'draugr-vault\mount-vault.ps1'
    printf '%s\n' "$code" | grep -qF "Phase 'vault' 'FAILED'"
}

# A vault failure must leave the other phases running. Catch the error from
# vault-access.ps1.
@test "provision.ps1: a vault failure does not end the run" {
    local p="$DR_ROOT/lib/forge/provision.ps1" code
    code=$(grep -vE '^[[:space:]]*#' "$p")
    printf '%s\n' "$code" | grep -qF "vault-access.ps1'"
    # The call sits in a try, and the catch records the message.
    printf '%s\n' "$code" | grep -qF '$vaultErr = $_.Exception.Message'
}

# Restrict the guest directory before copying the password. A later error
# must never leave the password unprotected.
@test "vault-access.ps1: restricts the directory before copying the password" {
    local code first_icacls first_pass
    code=$(grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/vault-access.ps1")
    first_icacls=$(printf '%s\n' "$code" | grep -n 'icacls' | head -1 | cut -d: -f1)
    # The copy into the guest, not the parameter default that names the file
    # on the host.
    first_pass=$(printf '%s\n' "$code" | grep -n 'scp.exe.*PassFile' | head -1 | cut -d: -f1)
    [ -n "$first_icacls" ]
    [ -n "$first_pass" ]
    [ "$first_icacls" -lt "$first_pass" ]
}

@test "vault-access.ps1: checks and reads back every access change" {
    local code
    code=$(grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/vault-access.ps1")
    # The directory, the file, and the read-back.
    [ "$(printf '%s\n' "$code" | grep -c 'icacls')" -ge 3 ]
    printf '%s\n' "$code" | grep -qF 'Could not restrict access'
    printf '%s\n' "$code" | grep -qF 'read back the access list'
    # The read-back asserts the one thing that matters.
    printf '%s\n' "$code" | grep -qE 'Everyone|Authenticated Users'
}

@test "vault-access.ps1: removes the password if a later step fails" {
    local code
    code=$(grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/vault-access.ps1")
    printf '%s\n' "$code" | grep -qF 'del /f /q'
    # In a catch that rethrows, so the caller still records a failure.
    printf '%s\n' "$code" | grep -qF '} catch {'
}

@test "provision.ps1: records a vault failure even if old files exist" {
    # Files from a previous installation can survive a failed copy. Their
    # presence cannot cancel a failure.
    local p="$DR_ROOT/lib/forge/provision.ps1" code errline haveline
    code=$(grep -vE '^[[:space:]]*#' "$p")
    errline=$(printf '%s\n' "$code" | grep -n 'if ($vaultErr)' | head -1 | cut -d: -f1)
    haveline=$(printf '%s\n' "$code" | grep -n 'have -match' | head -1 | cut -d: -f1)
    [ -n "$errline" ]
    [ -n "$haveline" ]
    # The error decides before the probe is consulted.
    [ "$errline" -lt "$haveline" ]
}
