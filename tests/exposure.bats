#!/usr/bin/env bats
# Test what the agent can read on the host and which settings and hooks
# can affect the host once an agent edits the project.

load helper

setup() {
    dr_test_setup
    dr_load_common
    export DRAUGR_MEM_SYNC=off
}

teardown() { dr_test_teardown; }

# --- stashes ------------------------------------------------------------------

@test "stash: a clone does not carry refs/stash" {
    local repo; repo=$(dr_make_repo)
    printf 'SECRET=hunter2\n' > "$repo/leak.env"
    git -C "$repo" add -A
    git -C "$repo" stash -q

    git clone -q "$repo" "$DR_TMP/clone"
    run git -C "$DR_TMP/clone" stash list
    # A Git clone does not copy the stash ref.
    [ -z "$output" ]
}

@test "stash: the source .git directory still exposes the stash" {
    local repo; repo=$(dr_make_repo)
    printf 'SECRET=hunter2\n' > "$repo/leak.env"
    git -C "$repo" add -A
    git -C "$repo" stash -q

    # The sandbox's read-only mount includes .git.
    run git --git-dir="$repo/.git" stash show -p
    [[ "$output" == *"hunter2"* ]]
}

@test "dr-scan: warns that it skips stash contents" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    printf 'x\n' > file.txt
    git -C "$repo" add -A
    git -C "$repo" stash -q

    run dr-scan
    [[ "$output" == *"stash"* ]]
    [[ "$output" == *"This scan skips their contents"* ]]
}

@test "dr-scan: a stash is a warning, not a refusal" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    printf 'x\n' > file.txt
    git -C "$repo" add -A
    git -C "$repo" stash -q

    # Stashes alone do not change the exit status.
    run dr-scan
    [ "$status" -eq 0 ]
}

@test "dr-scan: says nothing about stashes when there are none" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    run dr-scan
    [[ "$output" != *"stash"* ]]
}

@test "dr-scan: stashing a secret hides it from the pattern scan" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    printf 'AWS_SECRET=hunter2\n' > secrets.env

    run dr-scan
    [[ "$output" == *"secrets.env"* ]]

    git -C "$repo" add -A
    git -C "$repo" stash -q

    # A stash removes the file from the scan's input while its contents
    # remain readable from the mounted .git directory.
    run dr-scan
    [[ "$output" != *"secrets.env"* ]]
    [[ "$output" == *"stash"* ]]
}

# --- can the agent weaken the setup? -------------------------------------------

@test "config: an edited .draugr.conf is not sourced" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1

    # Simulate a change merged from the mound.
    printf '\nDRAUGR_SCAN=false\nDRAUGR_CLONE=false\n' >> "$repo/.draugr.conf"

    run dr-config
    [[ "$output" == *"not trusted"* ]]
}

@test "config: the weakened settings do not take effect" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    printf '\nDRAUGR_SCAN=false\n' >> "$repo/.draugr.conf"

    # Check that the safe default still applies.
    run dr-config
    [[ "$output" == *"DRAUGR_SCAN"*"true"* ]]
}

# dr-go checks how the current mound was created. DRAUGR_CLONE only
# affects the next mound. In a writable mound, an agent can edit
# .draugr.conf. That edit invalidates its trust hash and leaves the
# default DRAUGR_CLONE=true. Ask sandboxd for the actual mount state.
#
# Use a PTY for the prompt. Answer no so the test leaves before attach.
clone_pty() {
    DR_MOCK_STATE=running DR_MOCK_NAME="draugr-$(basename "$PWD")" \
        dr_pty "printf 'n\n' | dr-go" 2>&1 || true
}

@test "clone: a confirmed clone asks nothing" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    export DR_MOCK_TREE=clone DR_MOCK_WS_WIN="$(dr_path_win "$repo")"
    run clone_pty
    [[ "$output" != *"read-write"* ]]
    [[ "$output" != *"cannot tell"* ]]
}

@test "clone: asks before attaching to a writable mound" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    # The project requests a clone. Its current mound has a writable mount.
    export DRAUGR_CLONE=true
    export DR_MOCK_TREE=writable DR_MOCK_WS_WIN="$(dr_path_win "$repo")"
    run clone_pty
    [[ "$output" == *"read-write"* ]]
    # Explain how the current mound got its mount mode.
    [[ "$output" == *"built without a clone"* ]]
    [[ "$output" == *"--recreate"* ]]
}

@test "clone: an answer in an unknown shape asks as well" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    export DRAUGR_CLONE=true
    # sbx listed no mount for this repository.
    export DR_MOCK_TREE=other
    run clone_pty
    [[ "$output" == *"cannot tell"* ]]
}

@test "clone: a daemon that cannot answer asks as well" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    export DRAUGR_CLONE=true
    export DR_MOCK_TREE=fail
    run clone_pty
    [[ "$output" == *"cannot tell"* ]]
}

@test "dr_mound_tree_state: checks the mount for the current repository" {
    dr_load_common
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    export DR_MOCK_WS_WIN="$(dr_path_win "$repo")"

    # Export each value so the mock child process reads it.
    export DR_MOCK_TREE=clone
    [ "$(dr_mound_tree_state draugr-x "$repo")" = clone ]
    export DR_MOCK_TREE=writable
    [ "$(dr_mound_tree_state draugr-x "$repo")" = writable ]
    export DR_MOCK_TREE=other
    [ "$(dr_mound_tree_state draugr-x "$repo")" = unknown ]
    export DR_MOCK_TREE=fail
    [ "$(dr_mound_tree_state draugr-x "$repo")" = unknown ]
}

@test "dr_mound_tree_state: a mound that holds ANOTHER repo read-only is not this one's clone" {
    dr_load_common
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    # A read-only mount of a different repository does not answer
    # whether the current repository is safe to use.
    export DR_MOCK_TREE=other DR_MOCK_OTHER_WIN='C:\Code\someone-elses-repo'
    [ "$(dr_mound_tree_state draugr-x "$repo")" = unknown ]
}

@test "hook: an untrusted hook is refused, not run" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    mkdir -p "$repo/.draugr/hooks"
    printf '#!/bin/sh\ntouch "%s/HOOK-RAN"\n' "$DR_TMP" > "$repo/.draugr/hooks/pre-up"
    chmod +x "$repo/.draugr/hooks/pre-up"

    DR_MOCK_STATE=running run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"Draugr skipped a hook because it is not trusted"* ]]
    # Check that the hook never ran on the host.
    [ ! -f "$DR_TMP/HOOK-RAN" ]
}

@test "hook: a trusted hook runs" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    mkdir -p "$repo/.draugr/hooks"
    printf '#!/bin/sh\ntouch "%s/HOOK-RAN"\n' "$DR_TMP" > "$repo/.draugr/hooks/pre-up"
    chmod +x "$repo/.draugr/hooks/pre-up"
    dr-trust "$repo/.draugr/hooks/pre-up" --yes >/dev/null 2>&1

    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [ -f "$DR_TMP/HOOK-RAN" ]
}

@test "hook: editing a trusted hook revokes it" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    mkdir -p "$repo/.draugr/hooks"
    printf '#!/bin/sh\nexit 0\n' > "$repo/.draugr/hooks/pre-up"
    chmod +x "$repo/.draugr/hooks/pre-up"
    dr-trust "$repo/.draugr/hooks/pre-up" --yes >/dev/null 2>&1

    # A change in content needs new approval even when the path matches.
    printf '#!/bin/sh\ntouch "%s/HOOK-RAN"\n' "$DR_TMP" > "$repo/.draugr/hooks/pre-up"

    DR_MOCK_STATE=running run dr-up
    [ "$status" -ne 0 ]
    [ ! -f "$DR_TMP/HOOK-RAN" ]
}

@test "hook: a non-executable hook is ignored, not refused" {
    # Use a Linux directory because chmod -x can have no effect on /mnt/c.
    mkdir -p "$DR_TMP/repo/.draugr/hooks"
    printf '#!/bin/sh\ntouch "%s/HOOK-RAN"\n' "$DR_TMP" > "$DR_TMP/repo/.draugr/hooks/pre-up"
    chmod -x "$DR_TMP/repo/.draugr/hooks/pre-up"

    # A hook without the execute bit needs no approval.
    run dr_hook pre-up "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [ ! -f "$DR_TMP/HOOK-RAN" ]
}

@test "hook: an executable, untrusted hook is refused by dr_hook itself" {
    mkdir -p "$DR_TMP/repo/.draugr/hooks"
    printf '#!/bin/sh\ntouch "%s/HOOK-RAN"\n' "$DR_TMP" > "$DR_TMP/repo/.draugr/hooks/pre-up"
    chmod +x "$DR_TMP/repo/.draugr/hooks/pre-up"

    # Call the shared function to check every caller gets this protection.
    run dr_hook pre-up "$DR_TMP/repo"
    [ "$status" -ne 0 ]
    [ ! -f "$DR_TMP/HOOK-RAN" ]
}

@test "dr-trust: with no arguments it offers the hooks too" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    mkdir -p "$repo/.draugr/hooks"
    printf '#!/bin/sh\nexit 0\n' > "$repo/.draugr/hooks/post-up"
    chmod +x "$repo/.draugr/hooks/post-up"

    run dr-trust --yes
    [[ "$output" == *"post-up"* ]]
}

@test "hook: .draugr.local.conf cannot arrive through a merge" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1

    # Git ignores local host settings.
    run git -C "$repo" check-ignore .draugr.local.conf
    [ "$status" -eq 0 ]
}

# --- what leaves the host on the ssh transport --------------------------------

@test "ssh snippet: no wildcard SendEnv" {
    # The wildcard offers every WSL variable. sbx 0.37.1 rejected them
    # in a live test. The snippet limits what the host offers.
    run grep -E "^[[:space:]]*SendEnv" "$BATS_TEST_DIRNAME/../share/ssh-config.snippet"
    [ "$status" -eq 0 ]
    [[ "$output" != *"SendEnv *"* ]]
}

@test "ssh snippet: SendEnv is an explicit allowlist" {
    # Forward locale variables only.
    run grep -E "^[[:space:]]*SendEnv[[:space:]]+LANG[[:space:]]+LC_\*[[:space:]]*$" \
        "$BATS_TEST_DIRNAME/../share/ssh-config.snippet"
    [ "$status" -eq 0 ]
}

# --- the user-global hook directory ------------------------------------------
#
# A hook can live next to the user's own configuration as well as in a
# project. One acceptance then covers every project, including those that
# already exist. The project hook still runs, after the global one.

@test "hook: dr_hook_path finds the global hook, the project hook, and both" {
    mkdir -p "$DRAUGR_CONFIG_HOME/hooks" "$DR_TMP/repo/.draugr/hooks"
    printf '#!/bin/sh\nexit 0\n' > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    printf '#!/bin/sh\nexit 0\n' > "$DR_TMP/repo/.draugr/hooks/post-up"
    chmod +x "$DRAUGR_CONFIG_HOME/hooks/post-up" "$DR_TMP/repo/.draugr/hooks/post-up"

    # The global one FIRST. A project adds to the setup, it does not
    # come before it.
    run dr_hook_path post-up "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$DRAUGR_CONFIG_HOME/hooks/post-up" ]
    [ "${lines[1]}" = "$DR_TMP/repo/.draugr/hooks/post-up" ]
    [ "${#lines[@]}" -eq 2 ]

    rm "$DRAUGR_CONFIG_HOME/hooks/post-up"
    run dr_hook_path post-up "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$DR_TMP/repo/.draugr/hooks/post-up" ]
    [ "${#lines[@]}" -eq 1 ]

    rm "$DR_TMP/repo/.draugr/hooks/post-up"
    run dr_hook_path post-up "$DR_TMP/repo"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "hook: dr_hook_exists agrees with dr_hook_path" {
    # Two callers decide whether to run a hook and whether to advise about
    # one. They must not be able to disagree.
    mkdir -p "$DR_TMP/repo/.draugr/hooks"
    run dr_hook_exists post-up "$DR_TMP/repo"
    [ "$status" -ne 0 ]

    printf '#!/bin/sh\nexit 0\n' > "$DR_TMP/repo/.draugr/hooks/post-up"
    chmod +x "$DR_TMP/repo/.draugr/hooks/post-up"
    run dr_hook_exists post-up "$DR_TMP/repo"
    [ "$status" -eq 0 ]

    # Not executable is not a hook, for the search as well as for the run.
    chmod -x "$DR_TMP/repo/.draugr/hooks/post-up"
    run dr_hook_exists post-up "$DR_TMP/repo"
    [ "$status" -ne 0 ]
}

@test "hook: the global hook runs, and before the project hook" {
    mkdir -p "$DRAUGR_CONFIG_HOME/hooks" "$DR_TMP/repo/.draugr/hooks"
    printf '#!/bin/sh\necho global >> "%s/ORDER"\n' "$DR_TMP" \
        > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    printf '#!/bin/sh\necho project >> "%s/ORDER"\n' "$DR_TMP" \
        > "$DR_TMP/repo/.draugr/hooks/post-up"
    chmod +x "$DRAUGR_CONFIG_HOME/hooks/post-up" "$DR_TMP/repo/.draugr/hooks/post-up"
    dr_trust_add "$DR_TMP/repo/.draugr/hooks/post-up" >/dev/null 2>&1 || true

    run dr_hook post-up "$DR_TMP/repo"
    [ -f "$DR_TMP/ORDER" ]
    run cat "$DR_TMP/ORDER"
    [ "${lines[0]}" = global ]
}

@test "hook: the global hook needs no trust entry" {
    # dr_trust_check accepts anything under the user's own configuration
    # directory, so the location is the permission. A global hook that
    # demanded dr-trust would be a second mechanism saying the same thing.
    mkdir -p "$DRAUGR_CONFIG_HOME/hooks"
    printf '#!/bin/sh\ntouch "%s/GLOBAL-RAN"\n' "$DR_TMP" \
        > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    chmod +x "$DRAUGR_CONFIG_HOME/hooks/post-up"

    run dr_hook post-up "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [ -f "$DR_TMP/GLOBAL-RAN" ]
}

@test "hook: the shipped proxy hook exits 0 when there is nothing to start" {
    # It runs in EVERY project once installed, and dr_hook stops the command
    # that called it when a hook fails. A project with no local model, or a
    # machine with no model server, must not lose dr-up.
    local hook="$DR_ROOT/share/ollama-proxy/post-up.hook"
    [ -f "$hook" ]

    DRAUGR_MODEL= run bash "$hook" "$DR_TMP/repo"
    [ "$status" -eq 0 ]

    # A model is set but the proxy script is not where it should be.
    DRAUGR_MODEL=somemodel DRAUGR_SHARE="$DR_TMP/nowhere" \
        run bash "$hook" "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing was started"* ]]
}
