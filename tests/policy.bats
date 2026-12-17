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

@test "dr_kit_allow_list: ends the allow list at the next capability" {
    # End the allow block at the next capability header. The old
    # report read that header as a host. dr-policy and dr-kit adopt
    # both use this list.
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

    # Also test a type value on the next line. The header ends the
    # allow block before the value appears.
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

@test "dr_kit_allow_list: keeps type:8080 in the allowed hosts" {
    # Keep a host and port such as "- type:8080" in the allow list.
    # An older pattern read it as a capability header and dropped it
    # and the hosts below it.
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

# --- the approval queue ------------------------------------------------------
#
# sbx refuses a destination in two ways, and they are separate sources. A
# request it blocks outright is written to the proxy LOG, which
# dr-policy --denied reads. A request it holds for an answer goes to the
# approval QUEUE, and never reaches the log.
#
# Measured on sbx 0.53 with real requests waiting: --denied answered "The
# proxy log shows no blocked hosts", which reads as nothing to do, while ten
# requests sat in the queue. That is the same class of defect as a check
# that reports success unconditionally.
#
# The fixture shape comes from the same measurement. One entry per PORT, so
# the same host appears twice with two ids:
#
#   {"id":"network:...","sandbox_name":"draugr-x","title":"a.example.com:443",
#    "options":[{"id":"allow",...},{"id":"dismiss",...}]}

@test "dr_policy_pending: reads host, port and id for every waiting request" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    run dr_policy_pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"$DR_MOCK_NAME"$'\t'"a.example.com"$'\t'"443"$'\t'"network:mock0"* ]]
    [[ "$output" == *"$DR_MOCK_NAME"$'\t'"a.example.com"$'\t'"80"$'\t'"network:mock1"* ]]
}

@test "dr_policy_pending: an empty queue is success with no output" {
    export DR_MOCK_PENDING=
    run dr_policy_pending
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# A failed query and an empty queue are different answers, and only one of
# them means there is nothing to do.
@test "dr_policy_pending: a failed query returns 2, not an empty list" {
    export DR_MOCK_FAIL=policy
    run dr_policy_pending
    [ "$status" -eq 2 ]
}

@test "dr_policy_pending_count: counts only this mound" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 other-mound/b.example.com:443"
    run dr_policy_pending_count
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
}

# --- dr-policy --pending -----------------------------------------------------

@test "dr-policy --pending: lists the hosts waiting for this mound" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/c.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *a.example.com* ]]
    [[ "$output" == *c.example.com* ]]
}

# The same host at two ports is two queue entries. An operator decides per
# host, so the report names it once.
@test "dr-policy --pending: one line per host, not per port" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    # One line, with the host first so a list can still be cut from it.
    [ "$(printf '%s\n' "$output" | grep -c '^  a\.example\.com  *port')" -eq 1 ]
    # Both ports named on it. Without them the operator cannot see what an
    # answer opens, and a port that arrived since they read this is answered
    # with the rest.
    [[ "$output" == *'443'* ]]
    [[ "$output" == *'80'* ]]
}

# The confirmation counted requests and named no port, so the operator could
# not see what they were about to open. The ports come from the list that is
# about to be answered, so a request that arrived since the report is in it.
@test "dr-policy --approve: names each port it is about to open" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    run dr-policy --approve a.example.com -y
    [[ "$output" == *'allows a.example.com:443'* ]]
    [[ "$output" == *'allows a.example.com:80'* ]]
}

# The cross-check. A rule does NOT retract a queued request: measured, after
# `sbx policy allow`, policy check said Allowed and the approval stayed in
# the queue. Without this, the report names hosts that need nothing.
@test "dr-policy --pending: marks a host a rule already covers" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/c.example.com:443"
    export DR_MOCK_ALLOWED="a.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"Already allowed by a rule, and still queued"* ]]
    # The covered host is not in the list of hosts waiting on the operator.
    [[ "$output" == *"1 host(s) waiting"* ]]
    [[ "$output" == *"Retry the operation"* ]]
}

# The cross-check must ask about the PORT that is waiting. `policy check`
# with a bare host checks 443, and an approval-written rule covers one port.
# Measured: with a rule for chipsandcheese.com:443 and a :80 request still
# queued, a bare-host check answered Allowed and the report called the :80
# request covered.
@test "dr-policy --pending: a host allowed on one port is still waiting on another" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    export DR_MOCK_ALLOWED="a.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 host(s) waiting"* ]]
    [[ "$output" == *a.example.com* ]]
    [[ "$output" != *"Nothing is waiting on you"* ]]
}

# Another mound's requests are named, not hidden. A gateway mound fills its
# queue with the guest's Windows telemetry, and an operator who sees only
# this mound cannot tell that the rest of the queue is noise.
@test "dr-policy --pending: names other mounds that have requests waiting" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 other-mound/b.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    # Assert the whole block, not just the name. A mutation that removed the
    # heading still printed the name, and this check passed.
    [[ "$output" == *"Other mounds with requests waiting"* ]]
    [[ "$output" == *other-mound* ]]
    [[ "$output" == *"1 request(s)"* ]]
    [[ "$output" == *"from that project"* ]]
    # The other mound's host belongs to that project's report, not this one.
    [[ "$output" != *b.example.com* ]]
}

@test "dr-policy --pending: an empty queue says so and names the log" {
    export DR_MOCK_PENDING=
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"No requests are waiting"* ]]
    [[ "$output" == *"--denied"* ]]
}

@test "dr-policy --pending: a failed query is an error, not an empty queue" {
    export DR_MOCK_FAIL=policy
    run dr-policy --pending
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not read the approval queue"* ]]
}

# --- dr-policy --denied, with a queue behind it ------------------------------
#
# This is the line that stops the false "nothing to do".

@test "dr-policy --denied: an empty log with a full queue says so" {
    export DR_MOCK_DENIED=
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --denied
    [ "$status" -eq 0 ]
    [[ "$output" == *"waiting for an answer"* ]]
    [[ "$output" == *"--pending"* ]]
}

@test "dr-policy --denied: an empty log and an empty queue still points at --pending" {
    export DR_MOCK_DENIED= DR_MOCK_PENDING=
    run dr-policy --denied
    [ "$status" -eq 0 ]
    [[ "$output" == *"no blocked hosts"* ]]
    [[ "$output" == *"--pending"* ]]
}

# --- dr-policy --approve -----------------------------------------------------

@test "dr-policy --approve: answers every waiting request for the host" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --approve a.example.com -y
    [ "$status" -eq 0 ]
    # Both ids, because a grant covers the port it was asked for.
    grep -qF 'approval respond network:mock0 --option allow' "$DR_MOCK_LOG"
    grep -qF 'approval respond network:mock1 --option allow' "$DR_MOCK_LOG"
}

# An exact match. A prefix match would answer a request for another host
# that happens to start with the same letters.
@test "dr-policy --approve: does not answer a different host with the same prefix" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com.evil.test:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"no request for 'a.example.com' is waiting"* ]]
}

@test "dr-policy --approve: refuses a host that is not waiting, and names --allow" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/other.example.com:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-policy --allow a.example.com"* ]]
}

# Measured: --allow writes a rule whose resource is the bare host, so every
# port; answering an approval writes <host>:<port>. Both are editable rules
# scoped to the mound in the local policy, so both last until the mound is
# removed and both are saved by dr-kit adopt. The difference is the port,
# not the lifetime, and the text must not claim otherwise.
@test "dr-policy --approve: says it opens one port and names the wider verb" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"only the port that was asked for"* ]]
    [[ "$output" == *"dr-policy --allow a.example.com covers every port"* ]]
    [[ "$output" != *"per-request"* ]]
    # Answering grants access; it does not replay the request that failed.
    [[ "$output" == *"Retry the operation"* ]]
}

@test "dr-policy --approve: reports a refusal instead of claiming success" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    export DR_MOCK_RESPOND_FAIL=1
    run dr-policy --approve a.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not answer the request"* ]]
    [[ "$output" != *"Approved a.example.com"* ]]
}

# --- the configuration gate --------------------------------------------------
#
# --allow and --approve both write a rule into the mound's policy, so neither
# may act on a configuration Draugr could not read. The reporting verbs must
# still run: reading is how the operator finds out what is wrong.
#
# The untrusted file names a boundary key, which is what the gate reports.
# setup() leaves .draugr.conf untrusted because nothing adds it to the trust
# record.

@test "dr-policy --approve: refuses while a project file is untrusted" {
    printf 'DRAUGR_MOUNTS="/mnt/c/secret:ro"\n' > "$REPO/.draugr.conf"
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act on a configuration Draugr could not read"* ]]
    [[ "$output" != *"Approved a.example.com"* ]]
}

@test "dr-policy --pending: reports while a project file is untrusted" {
    printf 'DRAUGR_MOUNTS="/mnt/c/secret:ro"\n' > "$REPO/.draugr.conf"
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"can continue without these settings"* ]]
    [[ "$output" == *a.example.com* ]]
}
