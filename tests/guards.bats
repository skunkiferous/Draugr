#!/usr/bin/env bats
# Test dr-scan with files in a Git repository. The other tests check
# which commands the wrappers send to sbx and when they stop first.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX" DR_MOCK_STATE=running
    dr_fake_sbx_root
    SKILLS=$DR_SKILLS_DIR
}

teardown() { dr_test_teardown; }

calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# --- dr-scan: what the agent can read ----------------------------------------

@test "dr-scan: a clean repo passes" {
    run dr-scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"No untracked file names match the credential patterns"* ]]
}

@test "dr-scan: finds an untracked .env" {
    printf 'SECRET=1\n' > "$REPO/.env"
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *".env"* ]]
}

@test "dr-scan: finds a Git-ignored file with a matching name" {
    printf 'secrets.env\n' > "$REPO/.gitignore"
    printf 'AWS_SECRET=hunter2\n' > "$REPO/secrets.env"
    git add -A && git commit -qm ignore
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"secrets.env"* ]]
    # Name the mount that lets the agent read an ignored file.
    [[ "$output" == *"/run/sandbox/source"* ]]
}

@test "dr-scan: skips a committed .env" {
    printf 'SECRET=1\n' > "$REPO/.env"
    git add -A && git commit -qm "committed env"
    run dr-scan
    [ "$status" -eq 0 ]
}

@test "dr-scan: DRAUGR_SCAN_FAIL=warn reports but does not refuse" {
    printf 'SECRET=1\n' > "$REPO/.env"
    DRAUGR_SCAN_FAIL=warn run dr-scan
    [ "$status" -eq 0 ]
    [[ "$output" == *".env"* ]]
}

@test "dr-scan: honours DRAUGR_SCAN_PATTERNS" {
    printf 'x\n' > "$REPO/nothing-special.txt"
    DRAUGR_SCAN_PATTERNS="nothing-special.txt" run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"nothing-special.txt"* ]]
}

@test "dr-scan: matches on basename, so a nested secret is found" {
    mkdir -p "$REPO/deep/nested"
    printf 'SECRET=1\n' > "$REPO/deep/nested/.env"
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"deep/nested/.env"* ]]
}

# An unquoted expansion used to match files in the current directory
# before the scan could compare the pattern with nested names.
@test "dr-scan: a pattern is not expanded against the directory it runs in" {
    export DRAUGR_SCAN_PATTERNS='*.key'
    printf 'x\n' > "$REPO/visible.key"
    mkdir -p "$REPO/nested"
    printf 'x\n' > "$REPO/nested/hidden.key"
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"nested/hidden.key"* ]]
}

# Track the top-level file so only the nested file can match the scan.
@test "dr-scan: a tracked decoy does not hide an untracked nested match" {
    export DRAUGR_SCAN_PATTERNS='*.key'
    printf 'x\n' > "$REPO/visible.key"
    git add -A && git commit -qm decoy
    mkdir -p "$REPO/nested"
    printf 'x\n' > "$REPO/nested/hidden.key"
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"nested/hidden.key"* ]]
    [[ "$output" != *"visible.key"* ]]
}

# Git used to return an empty list when enumeration failed. The scan
# treated that failure as a clean result.
@test "dr-scan: reports and stops when Git cannot list files" {
    local real
    real=$(command -v git)
    mkdir -p "$DR_TMP/bin"
    # Let Git run all other commands. Otherwise dr_context would stop
    # the test before it reached the scan.
    {
        printf '#!/usr/bin/env bash\n'
        printf 'case " $* " in *" ls-files "*) exit 3 ;; esac\n'
        printf 'exec %s "$@"\n' "$real"
    } > "$DR_TMP/bin/git"
    chmod +x "$DR_TMP/bin/git"
    export PATH="$DR_TMP/bin:$PATH"
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot list the untracked files"* ]]
    [[ "$output" != *"No untracked file names match the credential patterns"* ]]
}

# --- dr-scan: what the agent can leave behind --------------------------------

@test "dr-scan: an empty skills store is reported as empty" {
    run dr-scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"skills store is empty"* ]]
}

@test "dr-scan: lists what is in the shared skills store" {
    mkdir -p "$SKILLS/mystery-skill"
    run dr-scan
    [[ "$output" == *"mystery-skill"* ]]
    [[ "$output" == *"The store stays after sbx rm"* ]]
}

@test "dr-scan: a skill alone does not fail the scan" {
    # The scan lists skills without changing the exit status.
    mkdir -p "$SKILLS/deliberate"
    run dr-scan
    [ "$status" -eq 0 ]
}

@test "dr-scan: --skills checks only the store" {
    printf 'SECRET=1\n' > "$REPO/.env"
    run dr-scan --skills
    [ "$status" -eq 0 ]
    [[ "$output" != *".env"* ]]
}

# --- how dr-go uses it ------------------------------------------------------

# Use a Git-ignored file so the dirty-tree check lets dr-go reach the scan.
@test "dr-go: a credential blocks it before the mound is created" {
    dr_add_ignored_secret "$REPO"
    run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"secrets.env"* ]]
    [ -z "$(calls create)" ]
}

@test "dr-go: DRAUGR_SCAN=false skips the check entirely" {
    dr_add_ignored_secret "$REPO"
    DRAUGR_SCAN=false run dr-go
    # Passes the scan, and fails on the terminal test.
    [[ "$output" != *"credential-shaped"* ]]
    [[ "$output" == *"needs a terminal"* ]]
}

# --- dr-kit ------------------------------------------------------------------

@test "dr-kit: says what to do when there is no kit" {
    run dr-kit validate
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-init"* ]]
}

@test "dr-kit: validate passes the kit as a Windows path" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    run dr-kit validate
    [ "$status" -eq 0 ]
    [[ "$(calls kit)" == *"kit validate "*':\'* ]]
}

@test "dr-kit: drift is silent when there is no record yet" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"no record"* ]]
}

@test "dr-kit: drift is clean straight after dr-up creates the mound" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"matches"* ]]
}

@test "dr-kit: editing the spec is detected as drift" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    printf 'displayName: changed\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-kit drift
    [ "$status" -eq 1 ]
    [[ "$output" == *"changed after"* ]]
}

@test "dr-kit: a new file in the kit counts as drift, not just spec.yaml" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    printf 'seed\n' > "$REPO/.draugr/kit/extra-file"
    run dr-kit drift
    [ "$status" -eq 1 ]
}

@test "dr-up: reports drift on an existing mound" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    printf 'displayName: changed\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"kit changed after"* ]]
    # A lower-case mound can take the in-place path, so dr-up names it.
    [[ "$output" == *"dr-kit apply"* ]]
}

# An image name cannot contain uppercase letters. sbx builds one
# from the mound name when it applies a kit.
@test "dr-up: drift on an upper-case mound points at the recreate, not at apply" {
    export DR_MOCK_NAME=draugr-Repo DRAUGR_SANDBOX=draugr-Repo
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\n' > "$REPO/.draugr/kit/spec.yaml"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    printf 'displayName: changed\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"kit changed after"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    [[ "$output" != *"dr-kit apply"* ]]
}

# --- dr-policy and dr-ports --------------------------------------------------

@test "dr-policy: lists, and points at the defaults you did not write" {
    run dr-policy
    [ "$status" -eq 0 ]
    [[ "$(calls policy)" == *"policy ls"* ]]
    [[ "$output" == *"--defaults"* ]]
}

@test "dr-policy: --check scopes the query to this sandbox" {
    run dr-policy --check example.com
    [ "$status" -eq 0 ]
    [[ "$(calls policy)" == *"check network example.com --sandbox $SANDBOX"* ]]
}

@test "dr-policy: --allow will not open a hole without confirmation" {
    run dr-policy --allow evil.example.com
    [ "$status" -ne 0 ]
    [[ "$(calls policy)" != *"allow"* ]]
}

@test "dr-policy: --allow scopes the rule to this sandbox, not machine-wide" {
    run dr-policy --allow example.com --yes
    [ "$status" -eq 0 ]
    [[ "$(calls policy)" == *"allow network example.com --sandbox $SANDBOX"* ]]
}

# sbx 0.54 replaced "sbx ports" with the port subcommands. tests/mocks/sbx
# no longer answers "ports", so a call that still uses it fails with 127.

@test "dr-ports: no arguments only lists" {
    run dr-ports
    [ "$status" -eq 0 ]
    [[ "$(calls port)" == "port ls $SANDBOX" ]]
}

@test "dr-ports: publishes and unpublishes in two calls" {
    # publish and unpublish are separate subcommands now, so one call can
    # no longer carry both. Each takes every spec at once.
    run dr-ports 5173 8080:80 --close 9000 --close 9001
    [ "$status" -eq 0 ]
    [[ "$(calls port | head -1)" == "port publish $SANDBOX 5173 8080:80" ]]
    [[ "$(calls port | tail -1)" == "port unpublish $SANDBOX 9000 9001" ]]
}

@test "dr-ports: publishes before it removes" {
    # A failed publication leaves the ports the caller asked to close still
    # open, which is the state dr-ports reports and they can retry.
    run dr-ports 5173 --close 8080:80
    [ "$status" -eq 0 ]
    [ "$(calls port | wc -l)" -eq 2 ]
    [[ "$(calls port | head -1)" == port\ publish\ * ]]
}

@test "dr-ports: an absent mound says so" {
    DR_MOCK_STATE=absent run dr-ports
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-up"* ]]
}
