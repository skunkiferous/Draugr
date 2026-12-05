#!/usr/bin/env bats
# Test when a dependency claim counts, who can claim an exclusive
# resource, and when a dependency stops.
#
# Most tests set DR_DEP_GRACE to 0 so a recent claim cannot hide a
# failed check of the claimant's mound.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo app) || skip "no writable path under /mnt/<drive> on this machine"
    GW=$(dr_make_win_repo gw) || skip "no writable path under /mnt/<drive> on this machine"

    # Give the dependency its own configuration and approve it below.
    printf 'DRAUGR_SANDBOX=gwmound\nDRAUGR_AGENT=shell\n' > "$GW/.draugr.conf"
    printf 'DRAUGR_REQUIRES=%s\n' "$GW" > "$REPO/.draugr.conf"
    git -C "$GW" add -A && git -C "$GW" commit -qm conf
    git -C "$REPO" add -A && git -C "$REPO" commit -qm conf

    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-app" DR_MOCK_NAMES="draugr-app gwmound"
    export DR_MOCK_STATE=running
    export DR_DEP_GRACE=0
    dr_fake_sbx_root
    dr_load_common

    # Approve both files so the tests can reach the dependency code.
    dr_trust_add "$REPO/.draugr.conf"
    dr_trust_add "$GW/.draugr.conf"
}

# Stop only the wardens this test started. Their PID files are in the
# test directory. A process name match could affect parallel tests.
teardown() {
    local pidfile pid
    for pidfile in "$DR_RUN_DIR"/*/warden.pid; do
        [ -f "$pidfile" ] || continue
        pid=$(cat "$pidfile" 2>/dev/null) || continue
        [ -n "$pid" ] && kill "$pid" 2>/dev/null
    done
    dr_test_teardown
}

calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# --- what a repo requires ----------------------------------------------------

@test "dr_dep_requires: an absolute path is itself" {
    DR_REPO=$REPO DRAUGR_REQUIRES=$GW run dr_dep_requires "$REPO"
    [ "$status" -eq 0 ]
    [ "$output" = "$GW" ]
}

@test "dr_dep_requires: a relative path is relative to the repo that asked" {
    mkdir -p "$REPO/sub"
    DR_REPO=$REPO DRAUGR_REQUIRES=sub run dr_dep_requires "$REPO"
    [ "$output" = "$REPO/sub" ]
}

@test "dr_dep_requires: a quoted tilde still means home" {
    mkdir -p "$HOME/dep"
    DR_REPO=$REPO DRAUGR_REQUIRES='~/dep' run dr_dep_requires "$REPO"
    [ "$output" = "$HOME/dep" ]
}

@test "dr_dep_requires: empty means nothing, not one empty entry" {
    DR_REPO=$REPO DRAUGR_REQUIRES= run dr_dep_requires "$REPO"
    [ -z "$output" ]
}

# --- what makes a claim valid -------------------------------------------------

@test "a running mound keeps its claim valid" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr_dep_claims gwmound
    [[ "$output" == *"$REPO"* ]]
}

@test "a stopped mound loses its claim after the grace period" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    export DR_MOCK_STATES="draugr-app=stopped"
    run dr_dep_claims gwmound
    [ -z "$output" ]
}

@test "a claim younger than the grace counts even with nothing running" {
    DR_DEP_GRACE=300 dr_dep_claim gwmound "$REPO" draugr-app false
    export DR_MOCK_STATE=absent
    DR_DEP_GRACE=300 run dr_dep_claims gwmound
    [[ "$output" == *"$REPO"* ]]
}

@test "prune deletes the claims that no longer count, and keeps the rest" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    dr_dep_claim gwmound /other/repo dead-mound false
    export DR_MOCK_STATES="draugr-app=running"
    dr_dep_prune gwmound
    run dr_dep_claims gwmound
    [[ "$output" == *"$REPO"* ]]
    [[ "$output" != *"/other/repo"* ]]
    [ ! -f "$(dr_dep_claim_file gwmound /other/repo)" ]
}

# A failed sbx ls used to look like an empty list. Pruning would
# remove valid claims and allow the warden to stop the dependency.
@test "prune keeps every claim when it cannot tell which sandboxes run" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    dr_dep_claim gwmound /other/repo other-mound false
    export DR_MOCK_FAIL=ls
    run dr_dep_prune gwmound
    [ "$status" -eq 2 ]
    [[ "$output" == *"Could not list running sandboxes"* ]]
    [ -f "$(dr_dep_claim_file gwmound "$REPO")" ]
    [ -f "$(dr_dep_claim_file gwmound /other/repo)" ]
}

@test "claims reports an error when sbx cannot list running mounds" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    export DR_MOCK_FAIL=ls
    run dr_dep_claims gwmound
    [ "$status" -eq 2 ]
    [ -z "$output" ]
}

# A pipe through head hid the status of dr_dep_claims. A failed
# query then let another project take an exclusive claim.
@test "an exclusive claim refuses while another holder cannot be ruled out" {
    dr_dep_claim gwmound /other/repo other-mound false
    export DR_MOCK_FAIL=ls
    run dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not check whether another project uses it"* ]]
}

# dr-forge checks for other users before stopping, deleting, or
# rolling back a shared VM. Create a claim so the test reaches the
# liveness check.
@test "dr_dep_report_others: reports when it cannot read the mound state" {
    dr_dep_claim gwmound /other/repo other-mound false
    export DR_MOCK_FAIL=ls
    run dr_dep_report_others gwmound "$REPO" VM
    [ "$status" -eq 0 ]
    [[ "$output" == *"could not check whether another project uses this VM"* ]]
}

# A successful lookup should exclude the current repository's own claim.
@test "dr_dep_report_others: stays quiet when only this repo holds a claim" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr_dep_report_others gwmound "$REPO" VM
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "status reads a claim without deleting the stale ones" {
    dr_dep_claim gwmound /other/repo dead-mound false
    export DR_MOCK_STATES="dead-mound=stopped"
    run dr_dep_claims gwmound
    [ -z "$output" ]
    [ -f "$(dr_dep_claim_file gwmound /other/repo)" ]
}

@test "the claim records the original resource key" {
    dr_dep_claim "vm:UE5-Test" "$REPO" draugr-app false
    run cat "$(dr_dep_claim_file "vm:UE5-Test" "$REPO")"
    [[ "$output" == *"key=vm:UE5-Test"* ]]
    [ -d "$DR_RUN_DIR/vm_UE5-Test" ]
}

# --- the lock -----------------------------------------------------------------

@test "a shared resource takes a second claimant" {
    export DR_MOCK_NAMES="draugr-app other-mound"
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr_dep_claim gwmound /other/repo other-mound false
    [ "$status" -eq 0 ]
    [ "$(dr_dep_claims gwmound | grep -c .)" -eq 2 ]
}

@test "an exclusive resource refuses the second, and names the holder" {
    export DR_MOCK_NAMES="draugr-app other-mound"
    dr_dep_claim gwmound "$REPO" draugr-app true
    run dr_dep_claim gwmound /other/repo other-mound true
    [ "$status" -ne 0 ]
    [[ "$output" == *"$REPO"* ]]
    [[ "$output" == *exclusive* ]]
}

@test "the same repository can renew an exclusive claim" {
    dr_dep_claim gwmound "$REPO" draugr-app true
    run dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$status" -eq 0 ]
}

@test "another project can take an exclusive claim after its holder stops" {
    dr_dep_claim gwmound /other/repo dead-mound true
    export DR_MOCK_STATES="dead-mound=stopped draugr-app=running"
    run dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$status" -eq 0 ]
    [ "$(dr_dep_claims gwmound | grep -c .)" -eq 1 ]
}

# Two concurrent starts used to read an empty claim directory before
# either saved a claim. Use a held lock to test that pruning, reading
# the holder, and writing the claim happen together.

@test "a claimant waits for the lock, and sees the claim that appeared under it" {
    export DR_MOCK_NAMES="draugr-app other-mound"
    local dir
    dir=$(dr_dep_dir gwmound)
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"

    # Record another project's claim before giving up the lock. A
    # caller that skips the lock can claim before this write.
    (
        sleep 1
        printf 'key=gwmound\nrepo=/other/repo\nsandbox=other-mound\nsince=earlier\nsince_epoch=%s\n' \
            "$(date +%s)" > "$(dr_dep_claim_file gwmound /other/repo)"
        rm -rf "$dir/.lock"
    ) &

    DR_LOCK_WAIT=10 run dr_dep_claim gwmound "$REPO" draugr-app true
    wait
    [ "$status" -ne 0 ]
    [[ "$output" == *"/other/repo"* ]]
    [[ "$output" == *exclusive* ]]
    [ ! -f "$(dr_dep_claim_file gwmound "$REPO")" ]
}

# Shared claims also take the lock so they cannot race an exclusive claim.
@test "a lock that is never given back refuses the claim, and names it" {
    local dir
    dir=$(dr_dep_dir gwmound)
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"
    DR_LOCK_WAIT=0 run dr_dep_claim gwmound "$REPO" draugr-app false
    [ "$status" -ne 0 ]
    [[ "$output" == *"$dir/.lock"* ]]
    [ ! -f "$(dr_dep_claim_file gwmound "$REPO")" ]
}

@test "an abandoned lock is broken once it is old enough" {
    local dir
    dir=$(dr_dep_dir gwmound)
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"
    touch -d "@$(( $(date +%s) - 1000 ))" "$dir/.lock"
    DR_LOCK_WAIT=0 DR_LOCK_STALE=60 run dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$status" -eq 0 ]
    [ -f "$(dr_dep_claim_file gwmound "$REPO")" ]
    [ ! -d "$dir/.lock" ]
}

@test "a lock stays in place if its age cannot be read" {
    local dir
    dir=$(dr_dep_dir gwmound)
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"
    touch -d "@$(( $(date +%s) - 1000 ))" "$dir/.lock"
    # Make the age check fail even though the fixture is old enough.
    # An unreadable age must leave the lock in place.
    # shellcheck disable=SC2317  # _dr_lock_age calls this mock
    stat() { return 1; }
    DR_LOCK_WAIT=0 DR_LOCK_STALE=60 run dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$status" -ne 0 ]
    [ -d "$dir/.lock" ]
}

@test "the lock is given back, whether the claim was written or refused" {
    export DR_MOCK_NAMES="draugr-app other-mound"
    local dir
    dir=$(dr_dep_dir gwmound)
    dr_dep_claim gwmound "$REPO" draugr-app true
    [ ! -d "$dir/.lock" ]
    run dr_dep_claim gwmound /other/repo other-mound true
    [ "$status" -ne 0 ]
    [ ! -d "$dir/.lock" ]
}

# Pruning and the holder check use one view of the mound state.
# Query sbx once, before taking the lock.
@test "a claim queries sbx once" {
    : > "$DR_MOCK_LOG"
    dr_dep_claim gwmound "$REPO" draugr-app true
    [ "$(calls ls | grep -c .)" -eq 1 ]
}

@test "a lock that belongs to another process is not removed by this one" {
    local dir
    dir=$(dr_dep_dir gwmound)
    mkdir -p "$dir/.lock"
    printf '999999\n' > "$dir/.lock/owner"
    dr_lock_give "$dir"
    [ -d "$dir/.lock" ]
}

# The sbx mock holds both processes at ls. Release them together to
# test that only one can claim the resource.
@test "two claimants released together: exactly one takes the exclusive resource" {
    export DR_MOCK_NAMES="draugr-app other-mound"
    cat > "$DR_TMP/claimant" <<EOS
#!/usr/bin/env bash
set -euo pipefail
. "$DR_ROOT/lib/common.sh"
dr_dep_claim gwmound "\$1" "\$2" true
EOS
    chmod +x "$DR_TMP/claimant"

    export DR_MOCK_LS_BARRIER="$DR_TMP/barrier"
    : > "$DR_TMP/barrier.arrived"
    local a b i ok=0
    "$DR_TMP/claimant" "$REPO" draugr-app > "$DR_TMP/a.out" 2>&1 &
    a=$!
    "$DR_TMP/claimant" /other/repo other-mound > "$DR_TMP/b.out" 2>&1 &
    b=$!

    i=0
    while [ "$(grep -c . "$DR_TMP/barrier.arrived" || true)" -lt 2 ] && [ "$i" -lt 200 ]; do
        i=$((i + 1))
        sleep 0.05
    done
    [ "$(grep -c . "$DR_TMP/barrier.arrived" || true)" -ge 2 ]
    : > "$DR_TMP/barrier.go"

    if wait "$a"; then ok=$((ok + 1)); fi
    if wait "$b"; then ok=$((ok + 1)); fi
    [ "$ok" -eq 1 ]
    [ "$(dr_dep_claims gwmound | grep -c .)" -eq 1 ]
}

# --- durations ----------------------------------------------------------------

@test "dr_dep_seconds: the three suffixes, and off" {
    [ "$(dr_dep_seconds 30s)" = 30 ]
    [ "$(dr_dep_seconds 10m)" = 600 ]
    [ "$(dr_dep_seconds 1h)" = 3600 ]
    [ -z "$(dr_dep_seconds off)" ]
    [ -z "$(dr_dep_seconds '')" ]
}

@test "dr_dep_seconds: an invalid duration reports an error" {
    run dr_dep_seconds "soon"
    [ "$status" -ne 0 ]
    [[ "$output" == *"30s, 10m, 1h"* ]]
}

# --- dr-dep, the command ------------------------------------------------------

@test "dr-dep status: names the dependency, its mound and its state" {
    run dr-dep
    [ "$status" -eq 0 ]
    [[ "$output" == *gwmound* ]]
    [[ "$output" == *"$GW"* ]]
}

@test "dr-dep status: says so when nothing is required" {
    printf 'DRAUGR_SANDBOX=draugr-app\n' > "$REPO/.draugr.conf"
    dr_trust_add "$REPO/.draugr.conf"
    run dr-dep
    [ "$status" -eq 0 ]
    [[ "$output" == *"has no mound dependencies"* ]]
}

@test "dr-dep up: brings the dependency up and claims it" {
    run dr-dep up
    [ "$status" -eq 0 ]
    [ -n "$(dr_dep_claims gwmound)" ]
}

@test "dr-dep up: refuses a path that is not there, naming the key" {
    printf 'DRAUGR_REQUIRES=%s/nope\n' "$DR_TMP" > "$REPO/.draugr.conf"
    dr_trust_add "$REPO/.draugr.conf"
    run dr-dep up
    [ "$status" -ne 0 ]
    [[ "$output" == *DRAUGR_REQUIRES* ]]
}

@test "dr-dep up: refuses a directory that is not a repository" {
    mkdir -p "$DR_TMP/plain"
    printf 'DRAUGR_REQUIRES=%s/plain\n' "$DR_TMP" > "$REPO/.draugr.conf"
    dr_trust_add "$REPO/.draugr.conf"
    run dr-dep up
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a git repository"* ]]
}

@test "dr-dep up: refuses an untrusted dependency" {
    printf 'DRAUGR_SANDBOX=gwmound\n# changed\n' > "$GW/.draugr.conf"
    run dr-dep up
    [ "$status" -ne 0 ]
    [[ "$output" == *"not trusted"* ]]
    [[ "$output" == *dr-trust* ]]
}

@test "dr-dep release: drops this repo's claims and leaves other repos' alone" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    dr_dep_claim gwmound /other/repo other-mound false
    run dr-dep release
    [ "$status" -eq 0 ]
    [ ! -f "$(dr_dep_claim_file gwmound "$REPO")" ]
    [ -f "$(dr_dep_claim_file gwmound /other/repo)" ]
}

@test "dr-dep claim: accepts a Forge VM key" {
    run dr-dep claim "vm:UE5-Test" --exclusive
    [ "$status" -eq 0 ]
    run dr-dep unclaim "vm:UE5-Test"
    [ "$status" -eq 0 ]
    [ -z "$(dr_dep_claims "vm:UE5-Test")" ]
}

# Give the warden --once so each test runs one poll without sleeping.

@test "warden: holds the mound while somebody is using it" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr-dep warden gwmound --sandbox gwmound --linger 1s --once
    [ "$status" -eq 0 ]
    [ -z "$(calls stop)" ]
}

# If sbx cannot report liveness, the warden cannot assume the resource
# is idle. Earlier versions stopped when this query failed.
@test "warden: stops nothing while it cannot tell who uses the resource" {
    export DR_MOCK_FAIL=ls
    run dr-dep warden gwmound --sandbox gwmound --linger 0s --once
    [[ "$output" == *"Cannot tell who uses"* ]]
    [ -z "$(calls stop)" ]
}

@test "warden: starts the idle timer on the first poll without a claim" {
    run dr-dep warden gwmound --sandbox gwmound --linger 10m --once
    [ "$status" -eq 0 ]
    [ -z "$(calls stop)" ]
}

@test "warden: stops the mound once the linger has passed with no claims" {
    run dr-dep warden gwmound --sandbox gwmound --linger 0s --once
    [ "$status" -eq 0 ]
    [[ "$(calls stop)" == *gwmound* ]]
}

@test "warden: linger off means it never stops anything" {
    run dr-dep warden gwmound --sandbox gwmound --linger off --once
    [ "$status" -eq 0 ]
    [ -z "$(calls stop)" ]
}

@test "warden: a claim cancels a linger that had already started" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr-dep warden gwmound --sandbox gwmound --linger 0s --once
    [ -z "$(calls stop)" ]
}

@test "warden: keeps a session open, or sbx would stop an idle mound in 30 s" {
    run dr-dep warden gwmound --sandbox gwmound --linger off --once
    [[ "$(calls exec)" == *"sleep infinity"* ]]
}

# --- dr-up, dr-stop and dr-rm -------------------------------------------------

@test "dr-up: brings the dependency up before its own mound" {
    run dr-up
    [ "$status" -eq 0 ]
    [ -n "$(dr_dep_claims gwmound)" ]
}

@test "dr-up --skip-deps: starts this mound alone" {
    run dr-up --skip-deps
    [ "$status" -eq 0 ]
    [ -z "$(dr_dep_claims gwmound)" ]
}

@test "dr-up --print: a dry run claims nothing" {
    export DR_MOCK_STATE=absent
    run dr-up --print
    [ "$status" -eq 0 ]
    [ -z "$(dr_dep_claims gwmound)" ]
}

@test "dr-up: refuses when an exclusive dependency is held elsewhere" {
    printf 'DRAUGR_SANDBOX=gwmound\nDRAUGR_EXCLUSIVE=true\n' > "$GW/.draugr.conf"
    dr_trust_add "$GW/.draugr.conf"
    export DR_MOCK_NAMES="draugr-app other-mound gwmound"
    dr_dep_claim gwmound /other/repo other-mound true
    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"/other/repo"* ]]
}

@test "dr-stop: releases this repo's claims" {
    dr_dep_claim gwmound "$REPO" draugr-app false
    run dr-stop
    [ "$status" -eq 0 ]
    [ -z "$(dr_dep_claims gwmound)" ]
}

@test "dr-up: reports a dependency cycle" {
    printf 'DRAUGR_SANDBOX=gwmound\nDRAUGR_AGENT=shell\nDRAUGR_REQUIRES=%s\n' "$REPO" \
        > "$GW/.draugr.conf"
    dr_trust_add "$GW/.draugr.conf"
    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *cycle* ]]
}

# --- the own configuration of the dependency is the authority ---------------

@test "a dependency uses its own name when the current project exports one" {
    # A host hook can leave this project's DRAUGR_* settings exported.
    DRAUGR_SANDBOX=draugr-app run env DRAUGR_SANDBOX=draugr-app dr-dep up
    [ "$status" -eq 0 ]
    [ -n "$(dr_dep_claims gwmound)" ]
    [ -z "$(dr_dep_claims draugr-app)" ]
}

# The suggestion has to survive a paste. DRAUGR_REQUIRES is split with
# `read -ra`, so a dependency path cannot contain a space; parentheses can
# appear and still break a pasted command.
@test "dr-dep status: quotes the path in its dr-trust suggestion" {
    local dep want
    dep=$(dr_make_win_repo 'gw(1)') || skip "no writable path under /mnt/<drive> on this machine"
    printf 'DRAUGR_SANDBOX=gwmound\nDRAUGR_AGENT=shell\n' > "$dep/.draugr.conf"

    # Point the project at the new dependency and approve only the project's
    # own file, so the dependency's file is the untrusted one.
    printf 'DRAUGR_REQUIRES="%s"\n' "$dep" > "$REPO/.draugr.conf"
    dr_trust_add "$REPO/.draugr.conf"

    want=$(printf '%q' "$dep/.draugr.conf")
    [ "$want" != "$dep/.draugr.conf" ] || skip "this path needs no quoting"

    run dr-dep
    [ "$status" -eq 0 ]
    [[ "$output" == *UNTRUSTED* ]]
    [[ "$output" == *"dr-trust $want"* ]]
}

@test "dr-dep status: reports an untrusted dependency" {
    printf 'DRAUGR_SANDBOX=gwmound\n# edited after it was trusted\n' > "$GW/.draugr.conf"
    run dr-dep
    [ "$status" -eq 0 ]
    [[ "$output" == *UNTRUSTED* ]]
    [[ "$output" == *dr-trust* ]]
}
