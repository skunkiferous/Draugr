#!/usr/bin/env bats
# Test path translation, flags, and copy verification in both directions.
#
# sbx.exe needs Windows paths for absolute host paths. The mock accepts
# both spellings because it also acts as a mound, so check the arguments
# Draugr sends. WSL resolves relative host paths against the Windows
# working directory. Leave them as typed.

load helper

setup() {
    dr_test_setup
    dr_load_common
}

teardown() { dr_test_teardown; }

# Use a repository on a Windows drive and a running mock mound.
# Leave DR_MOCK_MOUND unset when checking arguments. Setting it lets
# the mock copy real files in the test directories.
setup_mound() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    export DR_MOCK_STATE=running
    return 0
}

# Read the last logged copy command.
cp_line() { grep '^cp ' "$DR_MOCK_LOG" | tail -1; }

# --- the host side, translated -----------------------------------------------

@test "dr-cp: an absolute host destination is spelled the Windows way" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw /home/agent/seed "$REPO"
    [ "$status" -eq 0 ]

    want=$(dr_path_win "$REPO")
    [[ "$(cp_line)" == *"$want"* ]]
    # Check that the absolute path uses the Windows spelling.
    [[ "$(cp_line)" != *"$REPO"* ]]
}

@test "dr-cp: --to spells the host SOURCE the Windows way too" {
    setup_mound || skip "no writable Windows drive path"
    printf 'notes\n' > "$REPO/notes.md"

    run dr-cp --to "$REPO/notes.md" docs/
    [ "$status" -eq 0 ]

    want=$(dr_path_win "$REPO/notes.md")
    [[ "$(cp_line)" == *"$want"* ]]
    [[ "$(cp_line)" != *"$REPO/notes.md"* ]]
}

@test "dr-cp: a relative destination is passed through untouched" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw /home/agent/seed .
    [ "$status" -eq 0 ]

    # The documented relative destination is a bare dot.
    [[ "$(cp_line)" == *" ." ]]
    [[ "$(cp_line)" != *':\'* ]]
}

@test "dr-cp: a host path off the Windows drives is refused, by name" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw /home/agent/seed /home/nobody/out
    [ "$status" -ne 0 ]
    [[ "$output" == *"not on a Windows drive"* ]]
    # Keep the typed path in the error.
    [[ "$output" == *"/home/nobody/out"* ]]
    # A refused copy must stop before sbx receives it.
    [ -z "$(cp_line)" ]
}

@test "dr-cp: a missing host source is still reported as typed, not translated" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --to "$REPO/absent.md" docs/
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot find"* ]]
    [[ "$output" == *"$REPO/absent.md"* ]]
}

# --- -L, which sbx has and dr-cp did not -------------------------------------

@test "dr-cp: -L reaches sbx" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp -L --raw /home/agent/seed .
    [ "$status" -eq 0 ]
    [[ "$(cp_line)" == "cp -L "* ]]
}

@test "dr-cp: -L is absent unless asked for" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw /home/agent/seed .
    [ "$status" -eq 0 ]
    # Following symlinks requires an explicit option.
    [[ "$(cp_line)" != *" -L "* ]]
}

@test "dr-cp: --follow-link is the same flag" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --follow-link --raw /home/agent/seed .
    [ "$status" -eq 0 ]
    [[ "$(cp_line)" == "cp -L "* ]]
}

# --- the mound side, which was already correct, and must stay so ------------

@test "dr-cp: a bare mound path resolves against the clone" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp out.log .
    [ "$status" -eq 0 ]
    [[ "$(cp_line)" == *"$(dr_path_mound "$REPO")/out.log"* ]]
}

@test "dr-cp: --raw takes the mound path literally" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw out.log .
    [ "$status" -eq 0 ]
    [[ "$(cp_line)" == *":out.log "* ]]
    [[ "$(cp_line)" != *"$(dr_path_mound "$REPO")"* ]]
}

# --- what the failure says ---------------------------------------------------

@test "dr-cp: a failed copy names both causes, not just the wrong one" {
    setup_mound || skip "no writable Windows drive path"
    export DR_MOCK_FAIL=cp

    run dr-cp --raw /home/agent/seed .
    [ "$status" -ne 0 ]
    # Check the hint for symlinks and the hint for a missing mound path.
    [[ "$output" == *"privilege"* ]]
    [[ "$output" == *"not found in container"* ]]
    # An error out of the mound can leave files at the destination.
    [[ "$output" == *"Check the destination for files that already arrived"* ]]
    # The hint offers -L, which copies each link's target as a file on
    # sbx 0.57.0, and says that it returned HTTP 500 on 0.53.
    [[ "$output" == *"Try -L"* ]]
    [[ "$output" == *"HTTP 500"* ]]
}

# --- and one that really moves a file ----------------------------------------

@test "dr-cp: the argv it builds describes a copy that works" {
    setup_mound || skip "no writable Windows drive path"

    # The mock converts the Windows path back independently and copies
    # the fixture. A translation error would prevent the copy here.
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MOCK_MOUND/home/agent"
    printf 'from the mound\n' > "$DR_MOCK_MOUND/home/agent/out.log"

    run dr-cp --raw /home/agent/out.log "$REPO"
    [ "$status" -eq 0 ]
    [ -f "$REPO/out.log" ]
    [ "$(cat "$REPO/out.log")" = "from the mound" ]
}

# --- a copy IN, and who owns the result -------------------------------------

# Files copied into a mound arrive owned by root. Draugr uses
# sbx exec -u root to give them to the agent. sbx expects exec flags
# before the sandbox name.
@test "dr-cp: --to chowns the result to the agent, as root" {
    setup_mound || skip "no writable Windows drive path"
    printf 'notes\n' > "$REPO/notes.md"

    run dr-cp --to "$REPO/notes.md" /home/agent/notes.md
    [ "$status" -eq 0 ]

    line=$(grep '^exec ' "$DR_MOCK_LOG" | tail -1)
    [[ "$line" == *"chown -R 1000:1000 /home/agent/notes.md"* ]]
    [[ "$line" == "exec -u root "* ]]
}

# A host copy runs as the host user and needs no change of ownership.
@test "dr-cp: a copy OUT of the mound chowns nothing" {
    setup_mound || skip "no writable Windows drive path"

    run dr-cp --raw /home/agent/seed .
    [ "$status" -eq 0 ]
    # A copy out can check for symlinks inside the mound. It still
    # must leave ownership alone.
    ! grep -q 'chown' "$DR_MOCK_LOG" || return 1
    grep -q '^exec .*-type l' "$DR_MOCK_LOG"
}

# An sbx 0.53.0 test showed that copying in can omit a link and return
# success. Copying out can fail after writing some files. Each direction
# needs its own warning.

@test "dr-cp --to: a link in the host tree is named before the copy" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree"
    printf 'real
' > "$REPO/tree/a.txt"
    ln -s a.txt "$REPO/tree/b.txt"

    run dr-cp --to tree/ /tmp/dest
    [ "$status" -eq 0 ]
    [[ "$output" == *"contains a symlink"* ]]
    # Copying in skips links without stopping the rest of the copy.
    [[ "$output" == *"sbx 0.53 skips it"* ]]
    [[ "$output" == *"sbx copies the other entries and can still report success"* ]]
    [[ "$output" == *"even with -L"* ]]
}

@test "dr-cp --to: a tree with no link says nothing about links" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree"
    printf 'real
' > "$REPO/tree/a.txt"

    run dr-cp --to tree/ /tmp/dest
    [ "$status" -eq 0 ]
    [[ "$output" != *"contains a symlink"* ]]
}

# Use real directories in the mock to compare the two trees.
setup_real_mound() {
    setup_mound || return 1
    dr_mound_memory_dir "$REPO"          # sets DR_MOCK_MOUND
    mkdir -p "$DR_MOCK_MOUND/tmp"
    return 0
}

@test "dr-cp --verify: a complete copy into the mound says so" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree/sub"
    printf 'a\n' > "$REPO/tree/a.txt"
    printf 's\n' > "$REPO/tree/sub/s.txt"

    run dr-cp --to --verify tree /tmp/dest
    [ "$status" -eq 0 ]
    [[ "$output" == *"Verified matching entries on both sides (3)"* ]]
}

@test "dr-cp --verify: an entry that did not arrive is named, and fails" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree"
    printf 'a\n' > "$REPO/tree/a.txt"
    printf 'b\n' > "$REPO/tree/b.txt"

    # Drop one file from a mock copy that still reports success.
    DR_MOCK_CP_TRUNCATE=b.txt run dr-cp --to --verify tree /tmp/dest
    [ "$status" -ne 0 ]
    [[ "$output" == *"The copy is incomplete"* ]]
    [[ "$output" == *"missing"* ]]
    [[ "$output" == *"b.txt"* ]]
    # The missing destination directory becomes the copy. A mismatch
    # must leave the file that arrived in it.
    [ -f "$DR_MOCK_MOUND/tmp/dest/a.txt" ]
    [[ "$output" == *"Files that arrived remain at the destination"* ]]
}

@test "dr-cp --verify: an entry nobody asked for is named too" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree"
    printf 'a\n' > "$REPO/tree/a.txt"

    DR_MOCK_CP_PLANT=surprise run dr-cp --to --verify tree /tmp/dest
    [ "$status" -ne 0 ]
    [[ "$output" == *"extra"* ]]
    [[ "$output" == *"surprise"* ]]
}

@test "dr-cp --verify: a copy OUT of the mound is compared the same way" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$DR_MOCK_MOUND/home/agent/out/sub"
    printf 'o\n' > "$DR_MOCK_MOUND/home/agent/out/a.log"
    printf 'd\n' > "$DR_MOCK_MOUND/home/agent/out/sub/b.log"
    mkdir -p "$REPO/landing"

    run dr-cp --raw --verify /home/agent/out "$REPO/landing"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Verified matching entries on both sides (3)"* ]]
    [ -f "$REPO/landing/out/a.log" ]
    [ -f "$REPO/landing/out/sub/b.log" ]
}

@test "dr-cp --verify: an incomplete copy OUT of the mound fails too" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$DR_MOCK_MOUND/home/agent/out"
    printf 'o\n' > "$DR_MOCK_MOUND/home/agent/out/a.log"
    printf 'g\n' > "$DR_MOCK_MOUND/home/agent/out/gone.log"
    mkdir -p "$REPO/landing"

    DR_MOCK_CP_TRUNCATE=gone.log run dr-cp --raw --verify /home/agent/out "$REPO/landing"
    [ "$status" -ne 0 ]
    [[ "$output" == *"The copy is incomplete"* ]]
    [[ "$output" == *"gone.log"* ]]
}

@test "dr-cp: without --verify neither side is listed" {
    # Listing the source and destination adds remote calls. Only
    # --verify should request those listings.
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$REPO/tree"
    printf 'a\n' > "$REPO/tree/a.txt"

    # The mock logs scripts over several lines. Only the listing uses
    # -mindepth, so it identifies that call.
    run dr-cp --to tree /tmp/dest
    [ "$status" -eq 0 ]
    [ "$(grep -c mindepth "$DR_MOCK_LOG" || true)" -eq 0 ]

    : > "$DR_MOCK_LOG"
    run dr-cp --to --verify tree /tmp/dest2
    [ "$status" -eq 0 ]
    [ "$(grep -c mindepth "$DR_MOCK_LOG" || true)" -ge 1 ]
}

# A copy out can fail at a symlink after writing files to the host.
# A remote search must confirm the link before the user sees the warning.
@test "dr-cp: a link in the MOUND tree is named before the copy out" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$DR_MOCK_MOUND/home/agent/seed"
    printf 'real\n' > "$DR_MOCK_MOUND/home/agent/seed/a.txt"
    ln -s a.txt "$DR_MOCK_MOUND/home/agent/seed/b.txt"
    mkdir -p "$REPO/landing"

    run dr-cp --raw /home/agent/seed "$REPO/landing"
    [[ "$output" == *"contains a symlink that Windows may refuse to create"* ]]
    [[ "$output" == *"some files on the host"* ]]
    [[ "$output" == *"500"* ]]
}

@test "dr-cp: a mound tree with no link says nothing about links" {
    setup_real_mound || skip "no writable Windows drive path"
    mkdir -p "$DR_MOCK_MOUND/home/agent/seed"
    printf 'real\n' > "$DR_MOCK_MOUND/home/agent/seed/a.txt"
    mkdir -p "$REPO/landing"

    run dr-cp --raw /home/agent/seed "$REPO/landing"
    [ "$status" -eq 0 ]
    [[ "$output" != *"contains a symlink"* ]]
}
