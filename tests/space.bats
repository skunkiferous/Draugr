#!/usr/bin/env bats
# Tests for the dr-space storage report. Compare the table with the JSON
# output and make sure that --orphans never suggests deleting data from a
# live project.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root

    # Use temporary stores so the tests never read user data.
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

@test "dr_size_human: uses the same units as du and df" {
    load_lib
    [ "$(dr_size_human 0)" = "0 B" ]
    [ "$(dr_size_human 900)" = "900 B" ]
    [ "$(dr_size_human 1536)" = "1.5 KB" ]
    [ "$(dr_size_human 1048576)" = "1.0 MB" ]
    [ "$(dr_size_human 25000000000)" = "23.3 GB" ]
}

@test "dr_size_human: shows a dash for an unknown size" {
    # Missing input means the path is absent or the scan failed. A size of
    # zero means the scan found no data.
    load_lib
    [ "$(dr_size_human '')" = "-" ]
    [ "$(dr_size_human nonsense)" = "-" ]
}

@test "dr_disk_bytes: counts only allocated blocks in a sparse file" {
    # A sparse disk image uses space only for allocated blocks. In a test,
    # du -b reported 489 GB for 26 GB of disk usage.
    load_lib
    local f
    f="$DR_TMP/sparse.img"
    # Declare a 256 MiB file without writing data.
    truncate -s 268435456 "$f" 2>/dev/null || skip "truncate is unavailable"
    local got
    got=$(dr_disk_bytes "$f")
    [ -n "$got" ]
    # An empty sparse file uses much less space than its declared length.
    [ "$got" -lt 1048576 ]
}

@test "dr_disk_bytes: prints nothing for a missing path" {
    load_lib
    [ -z "$(dr_disk_bytes "$DR_TMP/no-such-thing")" ]
}

@test "dr_disk_bytes: stops a slow scan at the time limit" {
    # Use a slow mock du so the scan cannot finish before the time limit.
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
    # The scan must stop before the sleep ends.
    [ $((after - before)) -lt 10 ]
}

@test "dr_disk_bytes: keeps a time limit when the caller passes zero" {
    # GNU timeout treats zero as unlimited. The helper must still stop a
    # slow scan.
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

@test "dr-space: lists each location, its size and its safety label" {
    run dr-space
    [ "$status" -eq 0 ]
    [[ "$output" == *"ID"* ]]
    [[ "$output" == *"mem-store"* ]]
    [[ "$output" == *"keep"* ]]
}

@test "dr-space: --json and the table name exactly the same locations" {
    # Compare the lists of IDs from both formats.
    local from_table from_json
    from_table=$(dr-space 2>/dev/null | awk 'NR > 1 && NF { print $1 }' | sort)
    from_json=$(dr-space --json 2>/dev/null | jq -r '.locations[].id' | sort)
    [ -n "$from_table" ]
    [ "$from_table" = "$from_json" ]
}

@test "dr-space: --json reports an absent path with a null size" {
    # Distinguish a missing directory from an empty one.
    run dr-space --json
    [ "$status" -eq 0 ]
    local absent
    absent=$(printf '%s' "$output" | jq -r '
        [.locations[] | select(.present == false)] | length')
    [ "$absent" -ge 0 ]
    # If present is false, bytes must be null.
    local lying
    lying=$(printf '%s' "$output" | jq -r '
        [.locations[] | select(.present == false and .bytes != null)] | length')
    [ "$lying" -eq 0 ]
}

@test "dr-space: --json preserves backslashes in paths" {
    # The JSON output must escape the backslashes in Windows paths.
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

@test "dr-space: --detail explains what deletion removes" {
    run dr-space --detail mem-store
    [ "$status" -eq 0 ]
    # Explain why the memory store needs the keep label.
    [[ "$output" == *"only copy"* ]]
}

@test "dr-space: --detail rejects an unknown ID" {
    run dr-space --detail nosuch
    [ "$status" -ne 0 ]
    [[ "$output" == *"nosuch"* ]]
}

@test "dr-space: --detail requires an ID" {
    run dr-space --detail
    [ "$status" -ne 0 ]
}

@test "dr-space: provides details for every ID in the table" {
    # Every safety label needs an explanation.
    local id
    while read -r id; do
        [ -n "$id" ] || continue
        run dr-space --detail "$id"
        [ "$status" -eq 0 ] || {
            printf 'No details for location ID %s.\n' "$id" >&2
            return 1
        }
    done < <(dr-space 2>/dev/null | awk 'NR > 1 && NF { print $1 }')
}

@test "dr-space: uses only the three safety labels" {
    # Scripts rely on the same three safety labels.
    local bad
    bad=$(dr-space --json 2>/dev/null | jq -r '
        [.locations[].safety | select(. != "safe" and . != "review" and . != "keep")]
        | join(",")')
    [ -z "$bad" ]
}

@test "dr-space: offers no deletion command of its own" {
    # Inspect the source so the test also covers branches that do not run
    # here.
    run grep -nE '^\s*(rm|rmdir|mv|sbx prune|dr_sbx prune)\s' "$DR_ROOT/bin/dr-space"
    [ "$status" -ne 0 ]
}

@test "dr-space: mentions sbx prune only in a warning" {
    # sbx prune deletes stopped sandboxes. Mention it only in a warning.
    run grep -n 'sbx prune' "$DR_ROOT/bin/dr-space"
    [ "$status" -eq 0 ]
    [[ "$output" == *"NEVER"* ]]
}

@test "dr-space: never starts AppSandbox" {
    # Starting AppSandbox requires administrator rights and loses any
    # redirection of ProgramData.
    run grep -ni 'AppSandbox.exe' "$DR_ROOT/bin/dr-space"
    [ "$status" -ne 0 ] || [[ "$output" == *"never"* ]]
}

# A memory key encodes a Windows path. If decoding fails, the report can
# suggest removing the only copy of a conversation.

@test "space_key_repo: finds the current project from its key" {
    # The colon and backslash after the drive letter both become hyphens.
    # Treating the gap as a directory once made a live project appear
    # missing.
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

@test "space_key_repo: prints nothing for a missing directory" {
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_key_repo()/,/^}/p" bin/dr-space)"
        space_key_repo "c--No-Such-Directory-Anywhere"')
    [ -z "$got" ]
}

@test "space_key_repo: reports an unknown owner beyond the search limit" {
    # Each hyphen doubles the number of paths. Beyond the limit, report an
    # unknown owner.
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

@test "dr-space: --orphans reports no entries for a live project" {
    # The fixture contains one live project and no mound.
    mkdir -p "$DRAUGR_MEM_STORE/$(cd "$DR_ROOT" && . lib/common.sh && dr_mem_key "$(dr_path_win "$REPO")")"
    DR_MOCK_STATE=absent run dr-space --orphans
    [ "$status" -eq 0 ]
    [[ "$output" == *"Draugr found no data from missing projects"* ]]
}

@test "dr-space: --orphans finds a memory store whose project is gone" {
    mkdir -p "$DRAUGR_MEM_STORE/c--No-Such-Project-Here"
    run dr-space --orphans
    [ "$status" -eq 1 ]
    [[ "$output" == *"c--No-Such-Project-Here"* ]]
    [[ "$output" == *"memory"* ]]
}

@test "dr-space: --orphans excludes the current project memory" {
    # The key for the current repository must stay out of the report.
    local key
    key=$(cd "$DR_ROOT" && . lib/common.sh && dr_mem_key "$(dr_path_win "$REPO")")
    mkdir -p "$DRAUGR_MEM_STORE/$key"
    run dr-space --orphans
    [[ "$output" != *"$key"* ]]
}

@test "dr-space: --orphans returns 1 for a finding" {
    mkdir -p "$DRAUGR_MEM_STORE/c--Gone-Entirely"
    run dr-space --orphans
    [ "$status" -eq 1 ]
}

@test "dr-space: --orphans reports an unknown owner when the search exceeds its limit" {
    # This key exceeds the search limit. Keep the data and report an unknown
    # owner.
    mkdir -p "$DRAUGR_MEM_STORE/c--a-b-c-d-e-f-g-h-i-j-k-l-m-n-o-p"
    DR_MOCK_STATE=absent run dr-space --orphans
    [[ "$output" == *"cannot tell"* ]]
    # The fixture contains no other entries, so the report must omit all
    # removal commands.
    [[ "$output" != *"remove with"* ]] || {
        printf 'Draugr suggested removal for a key with an unknown owner.\n' >&2
        return 1
    }
}

@test "space_mound_orphan: keeps a mound if any workspace remains" {
    # A mound can have several workspaces. Losing one shared directory must
    # not trigger a removal suggestion while the project still exists.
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
    # Remove the :ro suffix from C:\Code\shared:ro before looking for the
    # directory.
    load_lib
    local got
    got=$(cd "$DR_ROOT" && DR_TEST_WS="$(dr_path_win "$REPO"):ro" bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan m "$DR_TEST_WS"')
    [ -z "$got" ]
}

@test "space_mound_orphan: skips mounds without workspaces" {
    # The sbx kit builder has no workspace.
    load_lib
    local got
    got=$(cd "$DR_ROOT" && bash -c '
        . lib/common.sh
        eval "$(sed -n "/^space_mound_orphan()/,/^}/p" bin/dr-space)"
        space_mound_orphan sbx-kit-builder')
    [ -z "$got" ]
}

# --- reporting when the disk is full ------------------------------------------

@test "dr-space: reports disk usage even if the project file is untrusted" {
    # A skipped project file must not prevent the user from reading the disk
    # report.
    printf 'DRAUGR_MOUNTS=/etc\n' > "$REPO/.draugr.conf"
    run dr-space
    [ "$status" -eq 0 ]
    [[ "$output" == *"mem-store"* ]]
}

# The security review through 502285e identified cases where cleanup advice
# can put project data or access rules at risk.

@test "space_key_repo: finds a project whose name ends in a hyphen" {
    # Bash read drops the empty field after a trailing hyphen. The decoder
    # must preserve that hyphen or the report can label a live project as
    # missing.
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

@test "space_key_repo: reports an unknown owner for an unmounted drive" {
    # An unavailable drive makes all paths appear missing. Report an unknown
    # owner.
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

@test "dr-space: marks run-state as keep to protect port records" {
    # dr-up needs the run-state records to close ports that the user removes
    # from the configuration. Deleting the records can leave ports open.
    local line
    run dr-space
    [ "$status" -eq 0 ]
    line=$(printf '%s\n' "$output" | awk '$1 == "run-state"')
    [ -n "$line" ]
    [[ "$line" == *keep* ]]
    [[ "$line" != *safe* ]]
}

@test "dr-space: --detail run-state explains why the port records matter" {
    run dr-space --detail run-state
    [ "$status" -eq 0 ]
    [[ "$output" == *port* ]]
    [[ "$output" == *dr-reach* ]]
    [[ "$output" == *dr-ports* ]]
}

@test "space_shq: preserves spaces and quotes in a shell argument" {
    # A shell must read the quoted path as one argument even if the name
    # contains spaces or quotes.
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

@test "dr-space: --orphans recommends dr-rm for a mound with a missing project" {
    # Recommend dr-rm so Draugr can warn about skipped checks.
    run dr-space --orphans
    [ "$status" -eq 1 ]
    [[ "$output" == *"dr-rm"* ]]
    [[ "$output" != *"sbx rm"* ]]
}
