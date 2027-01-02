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

# Temporary deny rules disappear when the mound is removed. Save them in the
# kit so a rebuild cannot restore access to a blocked host.

@test "dr_policy_adhoc_deny: lists an editable deny rule" {
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr_policy_adhoc_deny
    [ "$output" = "ads.example.com" ]
}

@test "dr_policy_adhoc_deny: skips fixed deny rules from a kit" {
    export DR_MOCK_ADHOC_DENY="ads.example.com" DR_MOCK_KITDENY="fromkit.example.com"
    run dr_policy_adhoc_deny
    [[ "$output" == *"ads.example.com"* ]]
    [[ "$output" != *"fromkit.example.com"* ]]
}

@test "dr_policy_adhoc_deny: does not return the allow rules" {
    # The queries differ only by the decision. Mixing them up can turn an
    # allow rule into a deny rule.
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr_policy_adhoc_deny
    [[ "$output" == *"ads.example.com"* ]]
    [[ "$output" != *"opened.example.com"* ]]
}

@test "dr_policy_adhoc: does not return the deny rules" {
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr_policy_adhoc
    [[ "$output" == *"opened.example.com"* ]]
    [[ "$output" != *"ads.example.com"* ]]
}

@test "dr_kit_deny_list: reads only the deny list" {
    make_kit_with allowed.example.com
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"telemetry.bad.example"* ]]
    [[ "$output" != *"allowed.example.com"* ]]
}

@test "dr_policy_unadopted_deny: skips deny rules already in the kit" {
    # make_kit_with always writes deny: telemetry.bad.example.
    make_kit_with
    export DR_MOCK_ADHOC_DENY="telemetry.bad.example"
    run dr_policy_unadopted_deny
    [ -z "$output" ]
}

@test "dr_policy_unadopted_deny: lists deny rules missing from the kit" {
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr_policy_unadopted_deny
    [ "$output" = "ads.example.com" ]
}

@test "dr-kit adopt: writes a denied host into the kit" {
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"ads.example.com"* ]]
}

@test "dr-kit adopt: keeps blocked hosts out of the allow list" {
    # Putting a blocked host in the allow list can restore access to it.
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" != *"ads.example.com"* ]]
}

@test "dr-kit adopt: writes both lists in one run" {
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"opened.example.com"* ]]
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"ads.example.com"* ]]
}

@test "dr-kit adopt: shows the total in one prompt for both lists" {
    # Match the full question because the summary also shows the count.
    # Without a terminal or --yes, dr_confirm prints the question and stops.
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt
    [ "$status" -ne 0 ]
    [[ "$output" == *"Write 2 rule(s) into the kit?"* ]]
}

@test "dr-kit adopt: leaves both lists unchanged if the user declines" {
    # One confirmation covers both lists.
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt
    [ "$status" -ne 0 ]
    # Bats continues after a failed negated command. Return 1 explicitly if
    # the first match succeeds.
    ! grep -q "opened.example.com" "$REPO/.draugr/kit/spec.yaml" || return 1
    ! grep -q "ads.example.com" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: creates deny: when the kit has none" {
    # The fixture lacks a deny key, so adoption must create one.
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\ncaps:\n  network:\n    allow:\n      - a.example\n' \
        > "$REPO/.draugr/kit/spec.yaml"
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"created caps.network.deny"* ]]
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"ads.example.com"* ]]
}

@test "dr-kit adopt: creating deny: keeps the allow list intact" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\ncaps:\n  network:\n    allow:\n      - a.example\n' \
        > "$REPO/.draugr/kit/spec.yaml"
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"a.example"* ]]
}

@test "dr-kit adopt: reports that both lists are up to date" {
    make_kit_with opened.example.com
    export DR_MOCK_ADHOC="opened.example.com" DR_MOCK_ADHOC_DENY="telemetry.bad.example"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to adopt"* ]]
}

@test "dr-kit adopt: avoids duplicate deny rules on the second run" {
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    dr-kit adopt -y >/dev/null 2>&1
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to adopt"* ]]
    [ "$(grep -c 'ads.example.com' "$REPO/.draugr/kit/spec.yaml")" -eq 1 ]
}

@test "dr-kit adopt: warns that deny rules also apply during installation" {
    # A deny rule in a kit applies during installation too. Blocking a
    # package source can stop the build.
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-kit adopt -y
    [[ "$output" == *"install phase"* ]]
}

@test "dr-kit adopt: skips the installation warning for allow rules alone" {
    # Omit the warning for changes to the allow list alone.
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    run dr-kit adopt -y
    [[ "$output" != *"install phase"* ]]
}

@test "dr-kit adopt: stops before editing the kit if the deny query fails" {
    # Let the first policy query succeed so the test reaches the deny query.
    # A failed deny query must stop the edit before Draugr saves either
    # list.
    make_kit_with
    export DR_MOCK_ADHOC="opened.example.com"
    export DR_MOCK_FAIL_AT="policy ls" DR_MOCK_FAIL_AFTER=1
    run dr-kit adopt -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"Draugr cannot list the hosts that $DR_MOCK_NAME blocks."* ]]
    # The allow list must also stay unchanged.
    ! grep -q "opened.example.com" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: rejects a backslash in a denied host name" {
    # An unescaped quote breaks the mock JSON before the host name test
    # runs. Use bad\\.example to supply one backslash through JSON. The YAML
    # writer must reject both characters.
    make_kit_with
    export DR_MOCK_ADHOC_DENY='bad\\.example'
    run dr-kit adopt -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot use this host name"* ]]
}

# --- the recreate guards read the deny list too --------------------------------

@test "dr-up --recreate: stops before discarding an unsaved deny rule" {
    # Let the mound answer the Git query so dr-up reaches the policy test.
    dr_mound_answers
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-up --recreate
    [ "$status" -ne 0 ]
    [[ "$output" == *"ads.example.com"* ]]
    [[ "$output" == *"can restore access to these hosts"* ]]
}

@test "dr-up --recreate --force: discards an unsaved deny rule" {
    dr_mound_answers
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-up --recreate --force
    [[ "$output" != *"can restore access to these hosts"* ]]
}

@test "dr-rm: stops before discarding an unsaved deny rule" {
    dr_mound_answers
    make_kit_with
    export DR_MOCK_ADHOC_DENY="ads.example.com"
    run dr-rm -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"ads.example.com"* ]]
    [[ "$output" == *"can restore access to these hosts"* ]]
}

@test "dr-rm: allows removal after the kit saves the deny rule" {
    # Let dr-rm finish the test for unfetched commits before testing the
    # saved rule.
    dr_mound_answers
    make_kit_with
    export DR_MOCK_ADHOC_DENY="telemetry.bad.example"
    run dr-rm -y
    [ "$status" -eq 0 ]
    [[ "$output" != *"can restore access to these hosts"* ]]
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
    [[ "$output" == *"Draugr cannot list the hosts"* ]]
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
# sbx records blocked requests in the proxy log and pending requests in the
# approval queue. In a test on sbx 0.53, --denied reported no blocked hosts
# while ten requests needed approval.
#
# Use one entry per port, as in the test. A host with two ports has two
# request IDs.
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

# sbx returns 1 for both a denial and a failed policy query. Only stdout
# distinguishes them.

# Match the real exit status in the mock. Returning 0 for a denial can hide
# an error in the caller.
@test "the sbx mock returns 1 for a denial, as sbx 0.57 does" {
    export DR_MOCK_ALLOWED="b.example.com:443"
    run dr_sbx policy check network a.example.com:443 --sandbox "$DR_MOCK_NAME"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Denied:"* ]]
    run dr_sbx policy check network b.example.com:443 --sandbox "$DR_MOCK_NAME"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Allowed:"* ]]
}

# A failed log append once stopped the mock under set -e. The empty output
# made an allowed host look blocked.
@test "the sbx mock responds even if it cannot write the log" {
    export DR_MOCK_ALLOWED="a.example.com:443"
    export DR_MOCK_LOG=/nonexistent-directory-for-this-test/calls.log
    run dr_sbx policy check network a.example.com:443 --sandbox "$DR_MOCK_NAME"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Allowed:"* ]]
}

@test "dr_policy_allows: an allowed host returns 0" {
    export DR_MOCK_ALLOWED="a.example.com:443"
    run dr_policy_allows a.example.com:443
    [ "$status" -eq 0 ]
}

@test "dr_policy_allows: a denied host returns 1" {
    export DR_MOCK_ALLOWED=
    run dr_policy_allows a.example.com:443
    [ "$status" -eq 1 ]
}

# A failed query also returns 1. Its explanation goes to stderr, which the
# helper discards.
@test "dr_policy_allows: returns 2 if the query fails" {
    export DR_MOCK_FAIL_AT="policy check"
    run dr_policy_allows a.example.com:443
    [ "$status" -eq 2 ]
}

# --- dr-policy --check -------------------------------------------------------

# A denial answers the question. Fail only when sbx returns no decision.
@test "dr-policy --check: a denial is still a successful report" {
    export DR_MOCK_ALLOWED=
    run dr-policy --check a.example.com
    [ "$status" -eq 0 ]
    [[ "$output" == *"Denied:"* ]]
}

@test "dr-policy --check: fails when sbx returns no decision" {
    export DR_MOCK_FAIL_AT="policy check"
    run dr-policy --check a.example.com
    [ "$status" -ne 0 ]
    [[ "$output" == *"did not answer"* ]]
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
    # Show both ports so the operator knows what approval grants.
    [[ "$output" == *'443'* ]]
    [[ "$output" == *'80'* ]]
}

# List the ports from the requests about to receive approval. Other requests
# can arrive after the operator runs --pending.
@test "dr-policy --approve: names each port it is about to open" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    run dr-policy --approve a.example.com -y
    [[ "$output" == *'allows a.example.com:443'* ]]
    [[ "$output" == *'allows a.example.com:80'* ]]
}

# A rule can allow the host while the original request remains in the queue.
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

# A failed query cannot tell the operator which requests still need
# approval.
@test "dr-policy --pending: stops the report when sbx returns no decision" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    export DR_MOCK_FAIL_AT="policy check"
    run dr-policy --pending
    [ "$status" -ne 0 ]
    [[ "$output" == *"did not answer"* ]]
    [[ "$output" == *a.example.com* ]]
    # The host must not be reported as waiting on a decision nobody can make.
    [[ "$output" != *"host(s) waiting"* ]]
}

# Without a port, policy check assumes 443. A rule for chipsandcheese.com:443
# once hid a pending request for port 80.
@test "dr-policy --pending: a host allowed on one port is still waiting on another" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/a.example.com:80"
    export DR_MOCK_ALLOWED="a.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 host(s) waiting"* ]]
    [[ "$output" == *a.example.com* ]]
    [[ "$output" != *"All pending requests for"* ]]
}

# Include other mounds. A gateway can account for most of the queue.
@test "dr-policy --pending: names other mounds that have requests waiting" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 other-mound/b.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    # Require the whole section. A name alone can appear elsewhere.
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

# --- Report pending approvals even with an empty proxy log ---

@test "dr-policy --denied: an empty log with a full queue says so" {
    export DR_MOCK_DENIED=
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --denied
    [ "$status" -eq 0 ]
    [[ "$output" == *"waiting for an answer"* ]]
    [[ "$output" == *"--pending"* ]]
}

@test "dr-policy --denied: suggests --pending even when the log and queue are empty" {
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

# Match the full name so a common prefix cannot grant access to another host.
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

# --allow opens every port. --approve opens the requested ports. Both create
# editable rules for this mound. Both last until removal and dr-kit adopt can
# save either rule.
@test "dr-policy --approve: explains the port limits of --approve and --allow" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"only the requested port"* ]]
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

# --- Untrusted project configuration ---
#
# --allow and --approve change policy. If an untrusted file sets an access
# key, stop both commands. Keep reports available so the operator can diagnose
# the problem. setup() leaves .draugr.conf untrusted.

@test "dr-policy --approve: refuses while a project file is untrusted" {
    printf 'DRAUGR_MOUNTS="/mnt/c/secret:ro"\n' > "$REPO/.draugr.conf"
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --approve a.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act on a configuration Draugr could not read"* ]]
    [[ "$output" != *"Approved a.example.com"* ]]
}

@test "dr-policy --deny: rejects a rule change with an untrusted project file" {
    # The project configuration selects the mound. Refuse a policy change if
    # Draugr cannot determine which configuration applies.
    printf 'DRAUGR_MOUNTS="/mnt/c/secret:ro"\n' > "$REPO/.draugr.conf"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act on a configuration Draugr could not read"* ]]
    [[ "$output" != *"Denied ads.example.com"* ]]
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -qF 'policy deny' "$DR_MOCK_LOG"
}

@test "dr-policy --pending: reports while a project file is untrusted" {
    printf 'DRAUGR_MOUNTS="/mnt/c/secret:ro"\n' > "$REPO/.draugr.conf"
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443"
    run dr-policy --pending
    [ "$status" -eq 0 ]
    [[ "$output" == *"can continue without these settings"* ]]
    [[ "$output" == *a.example.com* ]]
}


# sbx splits the list for --allow. Draugr must split it for --approve
# because it reads the queue itself.

@test "dr-policy --approve: accepts a comma-separated list like --allow" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/b.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --approve a.example.com,b.example.com -y
    [ "$status" -eq 0 ]
    # One answer for each host, not one lookup for the joined string.
    grep -qF 'approval respond network:mock0 --option allow' "$DR_MOCK_LOG"
    grep -qF 'approval respond network:mock1 --option allow' "$DR_MOCK_LOG"
}

@test "dr-policy --approve: matches only complete host names in a list" {
    # Require exact host names to avoid approving requests for hosts with a
    # common prefix.
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com.evil.test:443"
    run dr-policy --approve a.example.com,b.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"no request for 'a.example.com' is waiting"* ]]
}

@test "dr-policy --approve: skips hosts without requests and processes the rest" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/b.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --approve a.example.com,b.example.com -y
    [ "$status" -eq 0 ]
    # Says so about the one with nothing...
    [[ "$output" == *"no request for 'a.example.com' is waiting"* ]]
    # ...and still answers the one that had something.
    grep -qF 'approval respond network:mock0 --option allow' "$DR_MOCK_LOG"
}

@test "dr-policy --approve: lists only hosts with pending requests" {
    # The prompt must not claim to answer a host with nothing waiting.
    export DR_MOCK_PENDING="$DR_MOCK_NAME/b.example.com:443"
    run dr-policy --approve a.example.com,b.example.com -y
    [[ "$output" == *"waiting request(s) for b.example.com in"* ]]
    [[ "$output" != *"request(s) for a.example.com,b.example.com"* ]]
}

# A deny rule blocks new requests. Draugr must also dismiss matching
# requests already in the queue.

@test "dr-policy --deny: blocks the host only for this mound" {
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    [ "$status" -eq 0 ]
    grep -qF "policy deny network ads.example.com --sandbox $DR_MOCK_NAME" "$DR_MOCK_LOG"
}

@test "dr-policy --deny: clears the requests already waiting for that host" {
    # The rule affects only future requests. Dismiss existing requests
    # separately.
    export DR_MOCK_PENDING="$DR_MOCK_NAME/ads.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    [ "$status" -eq 0 ]
    grep -qF 'approval respond network:mock0 --option dismiss' "$DR_MOCK_LOG"
    [[ "$output" == *"Cleared 1 waiting request"* ]]
}

@test "dr-policy --deny: uses the --option flag to dismiss a request" {
    # With a positional argument, sbx can print a usage error and still exit
    # with code 0. Require the --option flag.
    export DR_MOCK_PENDING="$DR_MOCK_NAME/ads.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    grep -qF -- '--option dismiss' "$DR_MOCK_LOG"
    ! grep -qE 'approval respond [^ ]+ dismiss' "$DR_MOCK_LOG"
}

@test "dr-policy --deny: explains why an existing allow rule can prevent a deny rule" {
    export DR_MOCK_DENY_FAIL=1
    run dr-policy --deny ads.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"If the same scope already allows this host, sbx writes nothing."* ]]
    [[ "$output" == *"sbx policy inspect"* ]]
    # Do not report success after a refusal.
    [[ "$output" != *"Denied ads.example.com"* ]]
}

@test "dr-policy --deny: keeps pending requests if sbx rejects the rule" {
    # A failed rule change must leave pending requests visible.
    export DR_MOCK_DENY_FAIL=1
    export DR_MOCK_PENDING="$DR_MOCK_NAME/ads.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    [ "$status" -ne 0 ]
    ! grep -qF 'approval respond' "$DR_MOCK_LOG"
}

@test "dr-policy --deny: recommends dr-kit adopt to save the rule" {
    # Earlier versions saved only allow rules. Now that dr-kit adopt also
    # saves deny rules, recommend it before a rebuild.
    run dr-policy --deny ads.example.com -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-kit adopt"* ]]
}

@test "dr-policy --deny: explains why HTTP 403 can also mean pending approval" {
    run dr-policy --deny ads.example.com -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"403"* ]]
    [[ "$output" == *"dr-policy --check"* ]]
}

@test "dr-policy --deny: explains that deny rules override allow rules" {
    run dr-policy --deny ads.example.com -y
    [[ "$output" == *"overrides every allow"* ]]
}

@test "dr-policy --deny: accepts a comma-separated list" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/b.example.com:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny a.example.com,b.example.com -y
    [ "$status" -eq 0 ]
    grep -qF 'approval respond network:mock0 --option dismiss' "$DR_MOCK_LOG"
    grep -qF 'approval respond network:mock1 --option dismiss' "$DR_MOCK_LOG"
}

@test "dr-policy --deny: matches only complete host names" {
    # A matching prefix alone must leave the other request in the queue.
    export DR_MOCK_PENDING="$DR_MOCK_NAME/ads.example.com.evil.test:443"
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com -y
    [ "$status" -eq 0 ]
    ! grep -qF 'approval respond' "$DR_MOCK_LOG"
}

@test "dr-policy --deny: needs a host" {
    run dr-policy --deny
    [ "$status" -ne 0 ]
    [[ "$output" == *"--deny needs a host"* ]]
}

@test "dr-policy --deny: stops when the mound does not exist" {
    export DR_MOCK_STATE=absent
    run dr-policy --deny ads.example.com -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not exist"* ]]
}

@test "dr-policy --deny: asks before it writes anything" {
    export DR_MOCK_LOG="$DR_TMP/sbxcalls"
    run dr-policy --deny ads.example.com
    [ "$status" -ne 0 ]
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -qF 'policy deny' "$DR_MOCK_LOG"
}

# The security review through 502285e found that the parser ignored inline
# lists. Adoption then wrote duplicate keys and a YAML reader lost one list.
# Test both the parser and the saved kit.

make_kit_inline() {
    # Pass the allow list as $1 and the deny list as $2. Both use inline
    # YAML syntax.
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\ncaps:\n  network:\n' \
        > "$REPO/.draugr/kit/spec.yaml"
    printf '    allow: %s\n    deny: %s\n' "$1" "$2" \
        >> "$REPO/.draugr/kit/spec.yaml"
    printf 'publishedPorts:\n  - container: 5173\n' \
        >> "$REPO/.draugr/kit/spec.yaml"
}

@test "dr_kit_allow_list: reads a list written inline" {
    make_kit_inline '[a.example, "b.example"]' '[]'
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [[ "$output" == *"a.example"* ]]
    [[ "$output" == *"b.example"* ]]
}

@test "dr_kit_deny_list: reads a list written inline" {
    make_kit_inline '[]' '["bad.example", worse.example]'
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"bad.example"* ]]
    [[ "$output" == *"worse.example"* ]]
}

@test "dr_kit_rule_list: returns no hosts for an empty inline list" {
    make_kit_inline '[]' '[]'
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [ -z "$output" ]
}

@test "dr_policy_unadopted_deny: recognizes a deny rule in an inline list" {
    # The rebuild must recognize a deny rule that the kit lists inline.
    make_kit_inline '[]' '[telemetry.bad.example]'
    export DR_MOCK_ADHOC_DENY="telemetry.bad.example"
    run dr_policy_unadopted_deny
    [ -z "$output" ]
}

@test "dr-kit adopt: converts an inline list to a single block list" {
    make_kit_inline '[]' '[old.example]'
    export DR_MOCK_ADHOC_DENY="new.example"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    [ "$(grep -c '^[[:space:]]*deny:' "$REPO/.draugr/kit/spec.yaml")" -eq 1 ]
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"old.example"* ]]
    [[ "$output" == *"new.example"* ]]
}

@test "dr-kit adopt: creates a runtime list even if an installation list exists" {
    # Look for duplicates only in the target section. A deny rule under
    # install must not prevent a new list under runtime. See
    # share/cpp-kit.example for installation rules.
    mkdir -p "$REPO/.draugr/kit"
    cat > "$REPO/.draugr/kit/spec.yaml" <<'SPEC'
schemaVersion: "3"
kind: mixin
name: k
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      install:
        allow:
          - deb.debian.org
        deny:
          - install-only.example
      runtime:
        allow:
          - a.example
SPEC
    export DR_MOCK_ADHOC_DENY="new.example"
    run dr-kit adopt -y
    [ "$status" -eq 0 ]
    run dr_kit_deny_list "$REPO/.draugr/kit"
    [[ "$output" == *"new.example"* ]]
}

@test "dr-kit adopt: preserves the original file for an unsupported layout" {
    # A trailing comment prevents this edit. Refuse the layout before adding
    # a duplicate key.
    make_kit_inline '[]' '[old.example] # keep'
    cp "$REPO/.draugr/kit/spec.yaml" "$DR_TMP/spec.before"
    export DR_MOCK_ADHOC_DENY="new.example"
    run dr-kit adopt -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"layout"* ]]
    cmp -s "$DR_TMP/spec.before" "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-kit adopt: replaces the kit only if the parser can read the saved rule" {
    # After a successful edit, the parser must find the rule. If the edit
    # fails, the file must match the original byte for byte.
    make_kit_with
    cp "$REPO/.draugr/kit/spec.yaml" "$DR_TMP/spec.before"
    export DR_MOCK_ADHOC_DENY="new.example"
    run dr-kit adopt -y
    if [ "$status" -eq 0 ]; then
        run dr_kit_deny_list "$REPO/.draugr/kit"
        [[ "$output" == *"new.example"* ]]
    else
        cmp -s "$DR_TMP/spec.before" "$REPO/.draugr/kit/spec.yaml"
    fi
}

# A policy query can return success without a response. An empty response
# cannot establish that the mound has no temporary rules.

@test "dr_json_answered: rejects missing and unreadable responses" {
    run dr_json_answered '{"a":1}'
    [ "$status" -eq 0 ]
    run dr_json_answered ''
    [ "$status" -ne 0 ]
    run dr_json_answered 'mock sbx: the daemon is not running'
    [ "$status" -ne 0 ]
    run dr_json_answered 'null'
    [ "$status" -ne 0 ]
}

@test "dr_policy_adhoc: rejects a missing policy response" {
    export DR_MOCK_SILENT_AT="policy ls"
    run dr_policy_adhoc
    [ "$status" -eq 2 ]
}

@test "dr_policy_adhoc_deny: rejects a missing policy response" {
    export DR_MOCK_SILENT_AT="policy ls"
    run dr_policy_adhoc_deny
    [ "$status" -eq 2 ]
}

@test "dr_policy_unadopted_deny: stops if the policy query returns no output" {
    make_kit_with
    export DR_MOCK_SILENT_AT="policy ls"
    run dr_policy_unadopted_deny
    [ "$status" -eq 2 ]
}

@test "dr-rm: stops if the policy query returns no output" {
    # Keep the mound until Draugr can determine whether removal loses a
    # temporary rule.
    make_kit_with
    dr_mound_answers
    export DR_MOCK_SILENT_AT="policy ls"
    run dr-rm -y
    [ "$status" -ne 0 ]
}

@test "dr-up --recreate: stops if the policy query returns no output" {
    make_kit_with
    dr_mound_answers
    export DR_MOCK_SILENT_AT="policy ls"
    run dr-up --recreate -y
    [ "$status" -ne 0 ]
}

@test "dr_policy_adhoc: rejects a policy response that contains invalid JSON" {
    # sbx can print a diagnostic and still exit with code 0. Reject the
    # response if jq cannot read it.
    export DR_MOCK_NOISE_AT="policy ls"
    run dr_policy_adhoc
    [ "$status" -eq 2 ]
}

@test "dr_policy_pending: rejects an unreadable response" {
    # dr-policy --deny uses the queue to select requests to dismiss. An
    # unreadable reply must not count as an empty queue.
    export DR_MOCK_NOISE_AT="policy approval ls"
    run dr_policy_pending
    [ "$status" -eq 2 ]
}
