#!/usr/bin/env bats
# Tests for dr-space, the inventory of everywhere Draugr's data ends up.
#
# The command only reads, so most of these check that it reads correctly: that
# the table and --json describe the same set, that a size is measured the way
# the filesystem means it, and above all that --orphans never calls live data
# an orphan. The last is the only mistake here that costs the user something,
# so it has the most tests.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root

    # Point every store at the test's own tree, so nothing reads or reports
    # the real one.
    export DRAUGR_MEM_STORE="$DR_TMP/mem"
    export DRAUGR_CONFIG_HOME="$DR_TMP/config"
    mkdir -p "$DRAUGR_MEM_STORE" "$DRAUGR_CONFIG_HOME"
}

teardown() { dr_test_teardown; }

# The helpers below call library functions directly. dr-space itself loads its
# configuration through dr_context.
load_lib() {
    dr_load_common
    _dr_defaults
}

# --- the size figures -------------------------------------------------------

@test "dr_size_human: reads in the units du and df use" {
    load_lib
    [ "$(dr_size_human 0)" = "0 B" ]
    [ "$(dr_size_human 900)" = "900 B" ]
    [ "$(dr_size_human 1536)" = "1.5 KB" ]
    [ "$(dr_size_human 1048576)" = "1.0 MB" ]
    [ "$(dr_size_human 25000000000)" = "23.3 GB" ]
}

@test "dr_size_human: a size that was never measured is a dash, not a zero" {
    # An empty input means the walk did not finish or the path was absent.
    # Printing 0 B there would claim the directory is empty, which is a
    # different and wrong statement.
    load_lib
    [ "$(dr_size_human '')" = "-" ]
    [ "$(dr_size_human nonsense)" = "-" ]
}

@test "dr_disk_bytes: counts blocks on disk, not a sparse file's full length" {
    # THE BUG THIS EXISTS FOR. du -b reports apparent size, and every mound
    # disk is a sparse image declared at 10 GiB. Measured on the real sbx
    # tree, -b said 489 GB where the allocated figure was 26 GB. A headline
    # number seventeen times too large is worse than no number.
    load_lib
    local f
    f="$DR_TMP/sparse.img"
    # 256 MiB declared, nothing written.
    truncate -s 268435456 "$f" 2>/dev/null || skip "truncate is unavailable"
    local got
    got=$(dr_disk_bytes "$f")
    [ -n "$got" ]
    # Allocated blocks for an empty sparse file: far below its declared size.
    [ "$got" -lt 1048576 ]
}

@test "dr_disk_bytes: says nothing for a path that is not there" {
    load_lib
    [ -z "$(dr_disk_bytes "$DR_TMP/no-such-thing")" ]
}

@test "dr_disk_bytes: gives up on a budget rather than hanging" {
    # Measured against a du that really is slow, because a short budget on a
    # small directory finishes and proves nothing. The sbx tree is the real
    # case: tens of gigabytes reached through a slow filesystem.
    load_lib
    mkdir -p "$DR_TMP/slowbin"
    printf '#!/bin/sh\nsleep 30\n' > "$DR_TMP/slowbin/du"
    chmod +x "$DR_TMP/slowbin/du"
    local before after
    before=$(date +%s)
    local got
    got=$(PATH="$DR_TMP/slowbin:$PATH" dr_disk_bytes "$DR_TMP" 1)
    after=$(date +%s)
    [ -z "$got" ]
    # It gave up rather than waiting out the sleep.
    [ $((after - before)) -lt 10 ]
}

@test "dr_disk_bytes: a budget of 0 does not turn the guard off" {
    # GNU timeout reads 0 as "no limit". Passed through, the walk of the sbx
    # tree would never be interrupted, which is the thing the budget exists
    # to prevent.
    load_lib
    mkdir -p "$DR_TMP/slowbin"
    printf '#!/bin/sh\nsleep 30\n' > "$DR_TMP/slowbin/du"
    chmod +x "$DR_TMP/slowbin/du"
    local before after got
    before=$(date +%s)
    got=$(PATH="$DR_TMP/slowbin:$PATH" dr_disk_bytes "$DR_TMP" 0)
    after=$(date +%s)
    [ -z "$got" ]
    [ $((after - before)) -lt 10 ]
}

# --- the table and --json agree ----------------------------------------------

@test "dr-space: lists a location, its size and its safety word" {
    run dr-space
    [ "$status" -eq 0 ]
    [[ "$output" == *"ID"* ]]
    [[ "$output" == *"mem-store"* ]]
    [[ "$output" == *"keep"* ]]
}

@test "dr-space: --json and the table name exactly the same locations" {
    # One definition feeds both, and this is what proves they cannot drift.
    local from_table from_json
    from_table=$(dr-space 2>/dev/null | awk 'NR > 1 && NF { print $1 }' | sort)
    from_json=$(dr-space --json 2>/dev/null | jq -r '.locations[].id' | sort)
    [ -n "$from_table" ]
    [ "$from_table" = "$from_json" ]
}

@test "dr-space: --json says present false and no size for an absent path" {
    # Absent and empty are different, and a reader deciding what to delete
    # needs to tell them apart.
    run dr-space --json
    [ "$status" -eq 0 ]
    local absent
    absent=$(printf '%s' "$output" | jq -r '
        [.locations[] | select(.present == false)] | length')
    [ "$absent" -ge 0 ]
    # Wherever present is false, bytes must be null rather than 0.
    local lying
    lying=$(printf '%s' "$output" | jq -r '
        [.locations[] | select(.present == false and .bytes != null)] | length')
    [ "$lying" -eq 0 ]
}

@test "dr-space: --json survives a path holding a backslash" {
    # Every Windows path in this report has them. Building the JSON by hand
    # would produce a document no parser accepts.
    run dr-space --json
    [ "$status" -eq 0 ]
    printf '%s' "$output" | jq -e '.locations | length > 0' >/dev/null
}

@test "dr-space: --repo shows only this project's locations" {
    run dr-space --repo
    [ "$status" -eq 0 ]
    [[ "$output" == *"repo-conf"* ]]
    [[ "$output" != *"sbx-home"* ]]
    [[ "$output" != *"kit-store"* ]]
}

@test "dr-space: --detail explains what deleting a location costs" {
    run dr-space --detail mem-store
    [ "$status" -eq 0 ]
    # Not just a label: the reason the label is "keep".
    [[ "$output" == *"only copy"* ]]
}

@test "dr-space: --detail refuses an id that does not exist" {
    run dr-space --detail nosuch
    [ "$status" -ne 0 ]
    [[ "$output" == *"nosuch"* ]]
}

@test "dr-space: --detail needs an id" {
    run dr-space --detail
    [ "$status" -ne 0 ]
}

@test "dr-space: every id in the table has a detail entry" {
    # A row with no explanation is a safety word with nothing behind it.
    local id
    while read -r id; do
        [ -n "$id" ] || continue
        run dr-space --detail "$id"
        [ "$status" -eq 0 ] || {
            printf 'no detail entry for id: %s\n' "$id" >&2
            return 1
        }
    done < <(dr-space 2>/dev/null | awk 'NR > 1 && NF { print $1 }')
}

@test "dr-space: uses only the three safety words" {
    # A fourth word would be a judgement this command cannot make, and the
    # whole point of three is that the reader learns them once.
    local bad
    bad=$(dr-space --json 2>/dev/null | jq -r '
        [.locations[].safety | select(. != "safe" and . != "review" and . != "keep")]
        | join(",")')
    [ -z "$bad" ]
}

@test "dr-space: deletes nothing and offers no flag that would" {
    # The command's promise, checked against its own source rather than its
    # output, so a new branch cannot quietly add one.
    run grep -nE '^\s*(rm|rmdir|mv|sbx prune|dr_sbx prune)\s' "$DR_ROOT/bin/dr-space"
    [ "$status" -ne 0 ]
}

@test "dr-space: never calls sbx prune, even in its advice" {
    # sbx prune deletes stopped sandboxes, and nearly every mound is stopped.
    # The detail text names it as a thing never to run, which is the only way
    # it may appear.
    run grep -n 'sbx prune' "$DR_ROOT/bin/dr-space"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NEVER"* ]]
}

@test "dr-space: never starts AppSandbox" {
    # It needs admin, and elevation drops a redirected ProgramData.
    run grep -ni 'AppSandbox.exe' "$DR_ROOT/bin/dr-space"
    [ "$status" -ne 0 ] || [[ "$output" == *"never"* ]]
}

# --- the store key --------------------------------------------------------
#
# These matter more than the rest. The key is an encoded Windows path whose
# encoding cannot be inverted, and getting it wrong means telling someone to
# delete the only copy of a live project's conversations.

@test "space_key_repo: finds this project behind its own key" {
    # THE BUG THIS EXISTS FOR. An absolute Windows path begins X:\, and both
    # the colon and the backslash encode to a hyphen, so every key begins
    # <letter>-- with an empty token between the hyphens. Reading that empty
    # token as a path component made this repository's own key match nothing,
    # and the command then reported a live project as an orphan.
    load_lib
    local key got
    key=$(dr_mem_key_win "$REPO")
    got=$(cd "$DR_ROOT" && DR_TEST_KEY=$key bash -c '
        . lib/common.sh
        # shellcheck disable=SC1090
        eval "$(sed -n "/^space_key_repo()/,/^}/p" bin/dr-space)"
        space_key_repo "$DR_TEST_KEY"')
    [ -n "$got" ]
    [ "$(dr_mem_key "$got")" = "$key" ]
}

@test "space_key_repo: says nothing for a directory that is gone" {
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_key_repo()/,/^}/p" bin/dr-space)"
        space_key_repo "c--No-Such-Directory-Anywhere"')
    [ -z "$got" ]
}

@test "space_key_repo: cannot tell, rather than guess, past the limit" {
    # Each hyphen doubles the candidates. Past the limit the answer costs more
    # than it is worth, and the caller reports unknown instead.
    load_lib
    run bash -c "cd '$DR_ROOT' && . lib/common.sh && \
        eval \"\$(sed -n '/^space_key_repo()/,/^}/p' bin/dr-space)\" && \
        space_key_repo 'c--a-b-c-d-e-f-g-h-i-j-k-l-m-n-o-p'"
    [ "$status" -eq 1 ]
}

@test "space_key_repo: refuses a key that is not a drive path" {
    load_lib
    run bash -c "cd '$DR_ROOT' && . lib/common.sh && \
        eval \"\$(sed -n '/^space_key_repo()/,/^}/p' bin/dr-space)\" && \
        space_key_repo 'not-a-key'"
    [ "$status" -eq 1 ]
}

# --- orphans ----------------------------------------------------------------

@test "dr-space: --orphans reports nothing when nothing is left behind" {
    # The memory store holds only this project, which exists. No sandbox
    # either, so the only thing under test is the store.
    mkdir -p "$DRAUGR_MEM_STORE/$(cd "$DR_ROOT" && . lib/common.sh && dr_mem_key "$(dr_path_win "$REPO")")"
    DR_MOCK_STATE=absent run dr-space --orphans
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing is left behind"* ]]
}

@test "dr-space: --orphans finds a memory store whose project is gone" {
    mkdir -p "$DRAUGR_MEM_STORE/c--No-Such-Project-Here"
    run dr-space --orphans
    [ "$status" -eq 1 ]
    [[ "$output" == *"c--No-Such-Project-Here"* ]]
    [[ "$output" == *"memory"* ]]
}

@test "dr-space: --orphans does not call THIS project's memory an orphan" {
    # The test that would have caught the key bug. The store holds the live
    # repository's own key, and it must not be listed.
    local key
    key=$(cd "$DR_ROOT" && . lib/common.sh && dr_mem_key "$(dr_path_win "$REPO")")
    mkdir -p "$DRAUGR_MEM_STORE/$key"
    run dr-space --orphans
    [[ "$output" != *"$key"* ]]
}

@test "dr-space: --orphans exits 1 so a check can act on it" {
    mkdir -p "$DRAUGR_MEM_STORE/c--Gone-Entirely"
    run dr-space --orphans
    [ "$status" -eq 1 ]
}

@test "dr-space: --orphans says unknown rather than guessing" {
    # A key with too many hyphens to resolve. Reporting it as an orphan would
    # be a guess about data that cannot be recreated.
    mkdir -p "$DRAUGR_MEM_STORE/c--a-b-c-d-e-f-g-h-i-j-k-l-m-n-o-p"
    DR_MOCK_STATE=absent run dr-space --orphans
    [[ "$output" == *"cannot tell"* ]]
    # No removal command anywhere, because the store holds nothing else and
    # there is no sandbox to report either.
    [[ "$output" != *"remove with"* ]] || {
        printf 'an unresolvable key was given a removal command\n' >&2
        return 1
    }
}

@test "space_mound_orphan: a mound keeps its place if one workspace remains" {
    # THE SECOND BUG THIS EXISTS FOR. A mound usually has several workspaces:
    # the project, and read-only mounts of shared trees. Judging each one
    # separately printed the same mound four times and would have told the
    # user to remove a mound they use daily, because one read-only mount had
    # moved.
    load_lib
    local got
    got=$(cd "$DR_ROOT" && DR_TEST_WS="$(dr_path_win "$REPO")" bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan m "C:\\Gone\\Away" "$DR_TEST_WS"')
    [ -z "$got" ]
}

@test "space_mound_orphan: reports a mound when every workspace is gone" {
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan m "C:\\Gone\\Away" "C:\\Also\\Gone"')
    [ "$got" = orphan ]
}

@test "space_mound_orphan: strips the mount mode sbx appends" {
    # sbx reports a workspace as C:\Code\shared:ro. Left in place, the path
    # never exists and every read-only mount looks missing.
    load_lib
    local got
    got=$(cd "$DR_ROOT" && DR_TEST_WS="$(dr_path_win "$REPO"):ro" bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan m "$DR_TEST_WS"')
    [ -z "$got" ]
}

@test "space_mound_orphan: a mound with no workspace is not Draugr's to judge" {
    # sbx's own kit builder has none.
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan sbx-kit-builder')
    [ -z "$got" ]
}

# --- reporting when the disk is full ------------------------------------------

@test "dr-space: still reports while a project file is untrusted" {
    # The disk filling up is exactly when a report that refuses to speak is
    # useless. This command writes nothing, so it sets DR_CONFIG_REPORT_ONLY.
    printf 'DRAUGR_MOUNTS=/etc\n' > "$REPO/.draugr.conf"
    run dr-space
    [ "$status" -eq 0 ]
    [[ "$output" == *"mem-store"* ]]
}

# --- what the security review through 502285e found ---------------------------
#
# Four separate ways this command could mislead someone about data that
# cannot be recreated. Each test below names the one it holds.

@test "space_key_repo: finds a project whose name ends in a hyphen" {
    # THE THIRD KEY BUG. Bash drops the empty field after a trailing
    # delimiter and keeps leading and interior ones, so a directory whose
    # name ends in a hyphen could never be rebuilt from its key: every
    # candidate was rejected and --orphans called the live project gone.
    #
    # The sibling matters. C:\proj\ and C:\proj- encode to the same key, so
    # without the rule that a real path has no empty component, the search
    # would answer with the sibling that exists and name the wrong directory.
    load_lib
    local base key got
    base=$(dirname "$REPO")
    mkdir -p "$base/spacekey" "$base/spacekey-"
    key=$(cd "$DR_ROOT" && . lib/common.sh && dr_mem_key "$(dr_path_win "$base/spacekey-")")
    got=$(cd "$DR_ROOT" && DR_TEST_KEY=$key bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_key_repo()/,/^}/p" bin/dr-space)"
        space_key_repo "$DR_TEST_KEY"')
    [ -n "$got" ]
    [ "$(cd "$DR_ROOT" && . lib/common.sh && dr_path_from_win "$got")" = "$base/spacekey-" ]
}

@test "space_key_repo: cannot tell when the drive is not mounted" {
    # Every path on an unmounted drive reads as missing. Answering "gone"
    # there would call a whole drive's worth of live projects orphans.
    [ ! -d /mnt/q ] || skip "drive q: is mounted on this machine"
    load_lib
    run bash -c "cd '$DR_ROOT' && . lib/common.sh && \
        eval \"\$(sed -n '/^space_key_repo()/,/^}/p' bin/dr-space)\" && \
        space_key_repo 'q--Nope'"
    [ "$status" -eq 1 ]
}

@test "space_mound_orphan: a workspace on an absent drive is unknown" {
    [ ! -d /mnt/q ] || skip "drive q: is mounted on this machine"
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan m "Q:\\Nope\\Gone"')
    [ "$got" = unknown ]
}

@test "dr-space: run-state is keep, because deleting it leaves a port open" {
    # It was labelled safe. It holds the record of which ports Draugr opened,
    # and dr-up reads that record to know what to close when the configured
    # list shrinks. Deleting the note does not close the port.
    local line
    run dr-space
    [ "$status" -eq 0 ]
    line=$(printf '%s\n' "$output" | awk '$1 == "run-state"')
    [ -n "$line" ]
    [[ "$line" == *keep* ]]
    [[ "$line" != *safe* ]]
}

@test "dr-space: --detail run-state says the port record does not come back" {
    run dr-space --detail run-state
    [ "$status" -eq 0 ]
    [[ "$output" == *port* ]]
    [[ "$output" == *dr-ports* ]]
}

@test "space_shq: a path with a space or a quote survives being pasted" {
    # The report printed paths into shell commands unquoted. A path with a
    # space reads as several arguments, which is how advice acts on the
    # wrong thing.
    load_lib
    local q
    eval "$(sed -n '/^space_shq()/,/^}/p' "$DR_ROOT/bin/dr-space")"
    [ "$(space_shq "/a b/c")" = "'/a b/c'" ]
    q=$(space_shq "/a b/it's")
    [ "$(eval "printf '%s' $q")" = "/a b/it's" ]
}

@test "dr-space: --orphans quotes the path in the command it prints" {
    mkdir -p "$DRAUGR_MEM_STORE/c--No Such-Project"
    DR_MOCK_STATE=absent run dr-space --orphans
    [ "$status" -eq 1 ]
    [[ "$output" == *"rm -rf '"* ]]
}

@test "dr-space: --orphans sends a gone mound to dr-rm, not to sbx rm" {
    # sbx rm takes the mound away behind Draugr's back. dr-rm makes the
    # checks it still can, and is the command the rest of Draugr documents.
    run dr-space --orphans
    [ "$status" -eq 1 ]
    [[ "$output" == *"dr-rm"* ]]
    [[ "$output" != *"sbx rm"* ]]
}
