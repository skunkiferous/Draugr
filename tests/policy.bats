#!/usr/bin/env bats
# Tests for blocked requests, manual allow rules, and saving rules to a kit.
# The mock returns fixed JSON. The tests check how Draugr reads the rules
# and edits the kit YAML.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root
    dr_load_common
    DR_REPO=$REPO
    DRAUGR_SANDBOX=$DR_MOCK_NAME

    # These tests call helpers directly and set their configuration here.
    # dr-kit and dr-policy normally load it through dr_context.
    DRAUGR_KIT=.draugr/kit
}

teardown() { dr_test_teardown; }

# A kit whose allow list holds the names that the caller gives.
make_kit_with() {
    mkdir -p "$REPO/.draugr/kit"
    {
        printf 'schemaVersion: "2"\nkind: mixin\nname: k\ncaps:\n  network:\n'
        if [ $# -eq 0 ]; then
            printf '    allow: []\n'
        else
            printf '    allow:\n'
            printf '      - %s\n' "$@"
        fi
        printf '    deny:\n      - telemetry.bad.example\npublishedPorts:\n  - container: 5173\n'
    } > "$REPO/.draugr/kit/spec.yaml"
}

# Make a kit with network: and deny: but no allow:. dr-kit adopt must
# create the allow list when it first writes a rule.
make_kit_deny_only() {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\ncaps:\n  network:\n    deny:\n      - telemetry.bad.example\npublishedPorts:\n  - container: 5173\n' \
        > "$REPO/.draugr/kit/spec.yaml"
}

# --- reading a kit's allow list ------------------------------------------------

@test "dr_kit_allow_list: reads the hosts a kit declares" {
    make_kit_with one.example.com two.example.com
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"one.example.com"* ]]
    [[ "$output" == *"two.example.com"* ]]
}

@test "dr_kit_allow_list: reads only the allow block" {
    # Read only the allow: block. deny: and publishedPorts also have list items.
    make_kit_with one.example.com
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" != *"telemetry.bad.example"* ]]
    [[ "$output" != *"5173"* ]]
}

@test "dr_kit_allow_list: returns no entries for an empty list" {
    make_kit_with
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ -z "$output" ]
}

@test "dr_kit_allow_list: succeeds if the spec is absent" {
    mkdir -p "$REPO/.draugr/kit"
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_kit_allow_list: a later capability is not an allowed host" {
    # A capability header is also a YAML list item, and the list-item branch
    # is checked before the indent. Without the reset, the allow block stayed
    # open to the end of the file and this printed a host named
    # "type: com.docker.sandbox/lifecycle@1". Both starter kits now have a
    # lifecycle capability after the network one, so every new project has
    # this shape, and dr-policy and the dr-kit adopt report both read it.
    mkdir -p "$REPO/.draugr/kit"
    cat > "$REPO/.draugr/kit/spec.yaml" <<'SPEC'
schemaVersion: "3"
kind: mixin
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        allow:
          - one.example.com
  - type: com.docker.sandbox/lifecycle@1
    config:
      install:
        - command: [sh, -c, "true"]
          description: Something after the network rules
SPEC
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$output" = "one.example.com" ] || { printf 'got: %s\n' "$output"; return 1; }

    # The same, with the capability's type on the NEXT line. YAML allows a
    # plain scalar to start there, and the rule has to close the allow block
    # on the "- type:" line, which has nothing after the colon at all.
    cat > "$REPO/.draugr/kit/spec.yaml" <<'SPEC'
schemaVersion: "3"
kind: mixin
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        allow:
          - one.example.com
  - type:
      com.docker.sandbox/lifecycle@1
    config:
      install:
        - command: [sh, -c, "true"]
          description: Something after the network rules
SPEC
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$output" = "one.example.com" ] || { printf 'got: %s\n' "$output"; return 1; }
}

@test "dr_kit_allow_list: an allowed host:port called type is still a host" {
    # The line above this one closes an open allow block when it sees a
    # capability header. Draugr documents host:port allow entries, so an entry
    # for a host called "type" is "- type:8080" -- which matched while the
    # pattern allowed no space after the colon. Measured then: this list
    # reported only the first entry, and the two below the odd one vanished
    # from dr-policy and from the dr-kit adopt report. Under-reporting an
    # allowed host is the worse direction, because the report is what an
    # operator reads to see what a mound may reach.
    mkdir -p "$REPO/.draugr/kit"
    cat > "$REPO/.draugr/kit/spec.yaml" <<'SPEC'
schemaVersion: "3"
kind: mixin
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        allow:
          - first.example.com
          - type:8080
          - after.example.com
SPEC
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 3 ] || {
        printf 'got: %s\n' "$output"
        return 1
    }
    [[ "$output" == *"first.example.com"* ]]
    [[ "$output" == *"type:8080"* ]]
    [[ "$output" == *"after.example.com"* ]]
}

@test "dr_kit_allow_list: strips a trailing comment from an entry" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'caps:\n  network:\n    allow:\n      - one.example.com   # why we need it\n' \
        > "$REPO/.draugr/kit/spec.yaml"
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$output" = "one.example.com" ]
}

# --- what was refused, and what was opened ------------------------------------

@test "dr_policy_denied: lists hostnames without ports" {
    # The log gives host:443. Kit allow entries and sbx policy allow network
    # take a hostname without a port.
    export DR_MOCK_DENIED="a.example.com b.example.com"
    run dr_policy_denied
    [[ "$output" == *"a.example.com"* ]]
    [[ "$output" != *":443"* ]]
}

@test "dr_policy_denied: returns an empty list if no hosts were blocked" {
    run dr_policy_denied
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_policy_adhoc: reports hosts opened by hand" {
    export DR_MOCK_ADHOC="opened.example.com"
    run dr_policy_adhoc
    [ "$output" = "opened.example.com" ]
}

@test "dr_policy_adhoc: excludes rules from the kit" {
    # The policy list contains both types. Keep kit rules out of the list
    # that dr-kit adopt will write back to the kit.
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_KITHOST="fromkit.example.com"
    run dr_policy_adhoc
    [[ "$output" == *"opened.example.com"* ]]
    [[ "$output" != *"fromkit.example.com"* ]]
}

@test "dr_policy_unadopted: skips a rule already in the kit" {
    make_kit_with opened.example.com
    export DR_MOCK_ADHOC="opened.example.com"
    run dr_policy_unadopted
    [ -z "$output" ]
}

@test "dr_policy_unadopted: lists a rule missing from the kit" {
    make_kit_with something.else.example
    export DR_MOCK_ADHOC="opened.example.com"
    run dr_policy_unadopted
    [ "$output" = "opened.example.com" ]
}

@test "dr_policy_unadopted: skips a rule in a second kit" {
    # dr-kit adopt writes to the project kit. Any kit in the composition can
    # already contain the rule. A test with a three-kit gateway found that
    # reading only the first kit produced an incorrect warning about rule loss.
    make_kit_with something.else.example
    mkdir -p "$REPO/kits/extra"
    printf 'schemaVersion: "2"\nkind: mixin\nname: extra\ncaps:\n  network:\n    allow:\n      - %s\n' \
        opened.example.com > "$REPO/kits/extra/spec.yaml"
    DRAUGR_KIT=".draugr/kit kits/extra"
    export DR_MOCK_ADHOC="opened.example.com"
    run dr_policy_unadopted
    [ -z "$output" ]
}

@test "dr_policy_unadopted: lists all manual rules if no kit exists" {
    # Without a kit, all manual rules need adoption.
    export DR_MOCK_ADHOC="opened.example.com"
    run dr_policy_unadopted
    [ "$output" = "opened.example.com" ]
}

# --- dr-policy --denied --------------------------------------------------------

@test "dr-policy --denied: lists blocked hosts and the command to allow them" {
    export DR_MOCK_DENIED="blocked.example.com"
    run dr-policy --denied
    [ "$status" -eq 0 ]
    [[ "$output" == *"blocked.example.com"* ]]
    [[ "$output" == *"dr-policy --allow blocked.example.com"* ]]
    [[ "$output" == *"dr-kit adopt"* ]]
}

@test "dr-policy --denied: an empty log says the daemon may have restarted" {
    # An empty log can mean that the daemon restarted and lost the record.
    run dr-policy --denied
    [ "$status" -eq 0 ]
    [[ "$output" == *"Restarting the daemon clears the log"* ]]
}

# --- dr-kit adopt --------------------------------------------------------------

@test "dr-kit adopt: writes an opened host into the kit" {
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    grep -q "^      - opened.example.com$" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: adds list items to an empty 'allow: []' key" {
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    # sbx rejects a key with both an inline empty list and list items.
    ! grep -q 'allow: \[\]' "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: keeps the entries that were already there" {
    make_kit_with existing.example.com
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -q "existing.example.com" "$REPO/.draugr/kit/spec.yaml"
    grep -q "opened.example.com" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: keeps deny and publishedPorts" {
    make_kit_with existing.example.com
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -q "telemetry.bad.example" "$REPO/.draugr/kit/spec.yaml"
    grep -q "container: 5173" "$REPO/.draugr/kit/spec.yaml"
    # Check that the new entry is under allow:.
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"opened.example.com"* ]]
}

@test "dr-kit adopt: creates allow: when the kit has only deny:" {
    make_kit_deny_only
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"created caps.network.allow"* ]]
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"opened.example.com"* ]]
}

@test "dr-kit adopt: keeps deny and publishedPorts when it creates allow:" {
    make_kit_deny_only
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -q "telemetry.bad.example" "$REPO/.draugr/kit/spec.yaml"
    grep -q "container: 5173" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: writes hosts in the order they were reported" {
    # An awk array traversal can change order. Read the file to check the
    # order that adopt wrote because dr_kit_allow_list sorts its output.
    make_kit_with
    export DR_MOCK_ADHOC="b.example.com a.example.com"
    expected=$(dr_policy_unadopted)
    dr-kit adopt -y >/dev/null 2>&1
    # Limit the match to the allow: block. deny: has the same indentation.
    written=$(awk '/^    allow:/ { f = 1; next }
                   f && /^      - / { sub(/^      - /, ""); print; next }
                   f { exit }' "$REPO/.draugr/kit/spec.yaml")
    [ "$expected" = "$written" ]
}

@test "dr-kit adopt: quotes a wildcard so YAML reads it as text" {
    make_kit_with
    export DR_MOCK_ADHOC="**.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -qF '      - "**.example.com"' "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: quotes a wildcard when it creates allow:" {
    make_kit_deny_only
    export DR_MOCK_ADHOC="**.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -qF '      - "**.example.com"' "$REPO/.draugr/kit/spec.yaml"
    # Read the host without its YAML quotes so a second adopt adds no entry.
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$output" = "**.example.com" ]
}

@test "dr-kit adopt: leaves a plain host unquoted" {
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    grep -qF '      - opened.example.com' "$REPO/.draugr/kit/spec.yaml"
    ! grep -qF '"opened.example.com"' "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: running it twice adds nothing the second time" {
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to adopt"* ]]
    [ "$(grep -c 'opened.example.com' "$REPO/.draugr/kit/spec.yaml")" -eq 1 ]
}

@test "dr-kit adopt: stops if the kit has no network block" {
    # If a kit has no network capability, ask the user to edit it. If
    # network: exists, dr-kit adopt can add an allow: key there.
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\n' > "$REPO/.draugr/kit/spec.yaml"
    before=$(cat "$REPO/.draugr/kit/spec.yaml")
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-kit adopt -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not find caps.network"* ]]
    [ "$(cat "$REPO/.draugr/kit/spec.yaml")" = "$before" ]
}

@test "dr-kit adopt: reports where to create a project kit" {
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-kit adopt -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-init"* ]]
}

# --- the guards ----------------------------------------------------------------
#
# In a test with sbx, a sandbox rule gave "policy or rule not found"
# after sbx rm. The removal and rebuild commands stop if the rules
# exist only in the daemon.

@test "dr-rm: stops if an allowed host is missing from the kit" {
    # The fixture must pass the commit and memory checks to reach the policy check.
    dr_mound_answers
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-rm -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"opened.example.com"* ]]
    [[ "$output" == *"dr-kit adopt"* ]]
    # Check that the removal command did not run.
    ! grep -q "^rm " "$DR_MOCK_LOG"
}

@test "dr-rm: --force warns and removes the mound" {
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-rm --force -y
    [ "$status" -eq 0 ]
    grep -q "^rm " "$DR_MOCK_LOG"
}

@test "dr-rm: omits the warning when the kit declares the rules" {
    dr_mound_answers
    make_kit_with opened.example.com
    export DR_MOCK_ADHOC="opened.example.com" DRAUGR_KIT=.draugr/kit
    run dr-rm -y
    [ "$status" -eq 0 ]
    [[ "$output" != *"dr-kit adopt"* ]]
}

@test "dr-up --recreate: stops before removing the mound" {
    # Check that the policy guard runs before the first removal call.
    dr_mound_answers
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_STATE=running
    run dr-up --recreate -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"opened.example.com"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
    [ -z "$(grep '^create ' "$DR_MOCK_LOG" || true)" ]
}

@test "dr-up --recreate: proceeds if the kit declares the rules" {
    dr_mound_answers
    make_kit_with opened.example.com
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_STATE=running DRAUGR_KIT=.draugr/kit
    run dr-up --recreate -y
    [ "$status" -eq 0 ]
    grep -q "^create " "$DR_MOCK_LOG"
}

# --- Policy query failures ---------------------------------------------------
#
# The old pipeline returned the status of sort even when sbx failed.
# An empty result then let removal proceed without the policy list.
# Match policy ls specifically. A failure for the entire policy
# subcommand would also make other policy calls fail.

@test "dr_policy_adhoc: returns an error when the query fails" {
    DR_MOCK_FAIL_AT="policy ls" run dr_policy_adhoc
    [ "$status" -eq 2 ]
}

@test "dr_policy_adhoc: returns an error for invalid JSON" {
    # A quote in this mock host produces invalid JSON. The policy call
    # succeeds, but the parser must report an error.
    DR_MOCK_ADHOC='bad"host' run dr_policy_adhoc
    [ "$status" -eq 2 ]
}

@test "dr_policy_unadopted: passes back the policy query error" {
    DR_MOCK_FAIL_AT="policy ls" run dr_policy_unadopted
    [ "$status" -eq 2 ]
}

@test "dr-rm: stops if the policy query fails" {
    dr_mound_answers
    DR_MOCK_FAIL_AT="policy ls" run dr-rm -y
    [ "$status" -ne 0 ]
    # Match the message from the removal guard. dr_sandbox_exists can also
    # report "cannot tell" later in the command.
    [[ "$output" == *"Could not check which hosts are open"* ]]
    ! grep -q "^rm " "$DR_MOCK_LOG"
}

@test "dr-up --recreate: keeps the mound if the policy query fails" {
    dr_mound_answers
    DR_MOCK_FAIL_AT="policy ls" DR_MOCK_STATE=running run dr-up --recreate -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot tell which hosts"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
    [ -z "$(grep '^create ' "$DR_MOCK_LOG" || true)" ]
}

@test "dr-kit adopt: reports a query failure without claiming adoption is complete" {
    make_kit_with
    DR_MOCK_FAIL_AT="policy ls" run dr-kit adopt -y
    [ "$status" -ne 0 ]
    # A failed query used to report that the kit covered all rules. This
    # could lead to a rebuild that lost the rules.
    [[ "$output" != *"nothing to adopt"* ]]
    [[ "$output" == *"cannot tell which hosts"* ]]
}

@test "dr-up can start a mound without the removal check" {
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_STATE=running
    run dr-up
    [ "$status" -eq 0 ]
}

# --- rules DRAUGR_WSL_REACH owns --------------------------------------------
#
# dr-up writes these rules at each start with the address for this boot.
# Treating them as manual rules made dr-up --recreate ask the user to
# save the temporary address in the kit.

@test "dr_policy_unadopted: skips rules written by dr-reach" {
    export DR_MOCK_ADHOC="172.19.192.26:11435"
    DRAUGR_WSL_REACH=11435
    run dr_policy_unadopted
    [ -z "$output" ]
}

@test "dr_policy_unadopted: an address on an undeclared port is still reported" {
    export DR_MOCK_ADHOC="172.19.192.26:5432"
    DRAUGR_WSL_REACH=11435
    run dr_policy_unadopted
    [ "$output" = "172.19.192.26:5432" ]
}

@test "dr_policy_unadopted: reports a hostname on a declared port" {
    # dr-reach wsl writes IP addresses. A hostname on the same port remains
    # a manual allow rule.
    export DR_MOCK_ADHOC="ollama.example.com:11435"
    DRAUGR_WSL_REACH=11435
    run dr_policy_unadopted
    [ "$output" = "ollama.example.com:11435" ]
}

@test "dr_policy_unadopted: with no host ports declared, nothing is exempt" {
    export DR_MOCK_ADHOC="172.19.192.26:11435"
    DRAUGR_WSL_REACH=
    run dr_policy_unadopted
    [ "$output" = "172.19.192.26:11435" ]
}
