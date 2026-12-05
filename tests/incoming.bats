#!/usr/bin/env bats
# Test the shared checks for data pulls, memory exports, and Codex plugin
# builds. The checks run on the host after each command stages its files.
# These tests need no mound or network.
load helper

setup()    { dr_test_setup; dr_load_common; }
teardown() { dr_test_teardown; }

# A tree with `n` files of `size` bytes each, at $DR_TMP/<name>.
mktree() {
    local name=$1 n=$2 size=$3 i
    mkdir -p "$DR_TMP/$name/sub"
    for i in $(seq 1 "$n"); do
        head -c "$size" /dev/zero > "$DR_TMP/$name/sub/f$i"
    done
    printf '%s' "$DR_TMP/$name"
}

# --- dr_size_bytes ----------------------------------------------------------

@test "dr_size_bytes: a number without a suffix means bytes" {
    run dr_size_bytes 262144
    [ "$status" -eq 0 ]
    [ "$output" = 262144 ]
}

# Test the four size suffixes together so that each multiplier is visible.
@test "dr_size_bytes: K, M, G and T multiply, in either case" {
    [ "$(dr_size_bytes 1K)" = 1024 ]
    [ "$(dr_size_bytes 1m)" = 1048576 ]
    [ "$(dr_size_bytes 8G)" = 8589934592 ]
    [ "$(dr_size_bytes 2t)" = 2199023255552 ]
}

# Reject malformed sizes. An invalid limit must not disable the limit.
@test "dr_size_bytes: rejects invalid sizes" {
    local bad
    for bad in 8GB eight '' '-1' '8 G' 1.5G 10X; do
        run dr_size_bytes "$bad"
        [ "$status" -ne 0 ] || { echo "accepted: $bad"; return 1; }
    done
}

# --- dr_incoming_validate_tree ----------------------------------------------

@test "dr_incoming_validate_tree: a plain tree of files and directories passes" {
    mktree plain 2 16 > /dev/null
    run dr_incoming_validate_tree "$DR_TMP/plain"
    [ "$status" -eq 0 ]
}

# Name the rejected entry so that the reader can find it.
@test "dr_incoming_validate_tree: rejects a link and prints its name" {
    mktree linked 1 16 > /dev/null
    ln -s /etc/passwd "$DR_TMP/linked/sub/escape"
    run dr_incoming_validate_tree "$DR_TMP/linked"
    [ "$status" -eq 1 ]
    [[ "$output" == *"link or a special file"* ]]
    [[ "$output" == *"escape"* ]]
}

@test "dr_incoming_validate_tree: rejects a named pipe" {
    mktree fifo 1 16 > /dev/null
    mkfifo "$DR_TMP/fifo/sub/pipe"
    run dr_incoming_validate_tree "$DR_TMP/fifo"
    [ "$status" -eq 1 ]
    [[ "$output" == *"link or a special file"* ]]
}

# Windows treats a backslash as a path separator. The hash list cannot
# carry control characters in a name.
@test "dr_incoming_validate_tree: a backslash or a control character in a name is refused" {
    mktree odd 1 16 > /dev/null
    touch "$DR_TMP/odd/sub/we\\ird"
    run dr_incoming_validate_tree "$DR_TMP/odd"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unsafe file name"* ]]
}

@test "dr_incoming_validate_tree: rejects a link at the root" {
    mktree real 1 16 > /dev/null
    ln -s "$DR_TMP/real" "$DR_TMP/pointer"
    run dr_incoming_validate_tree "$DR_TMP/pointer"
    [ "$status" -eq 1 ]
}

# --- dr_incoming_within_limits ----------------------------------------------

@test "dr_incoming_within_limits: a tree under both limits passes" {
    mktree small 3 100 > /dev/null
    DRAUGR_INCOMING_MAX_FILES=10 DRAUGR_INCOMING_MAX_SIZE=1K \
        run dr_incoming_within_limits "$DR_TMP/small"
    [ "$status" -eq 0 ]
}

@test "dr_incoming_within_limits: reports the setting when the file count exceeds the limit" {
    mktree many 6 10 > /dev/null
    DRAUGR_INCOMING_MAX_FILES=5 DRAUGR_INCOMING_MAX_SIZE=1G \
        run dr_incoming_within_limits "$DR_TMP/many"
    [ "$status" -eq 1 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_FILES is 5"* ]]
    [[ "$output" == *"6 files"* ]]
}

# Report the original limit and the number of bytes it represents.
@test "dr_incoming_within_limits: reports the setting when the byte count exceeds the limit" {
    mktree big 4 1024 > /dev/null
    DRAUGR_INCOMING_MAX_FILES=100 DRAUGR_INCOMING_MAX_SIZE=2K \
        run dr_incoming_within_limits "$DR_TMP/big"
    [ "$status" -eq 1 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_SIZE is 2K (2048 bytes)"* ]]
    [[ "$output" == *"4096 bytes"* ]]
}

# Allow the user to disable both limits.
@test "dr_incoming_within_limits: empty and 0 mean no limit" {
    mktree nolimit 6 1024 > /dev/null
    DRAUGR_INCOMING_MAX_FILES= DRAUGR_INCOMING_MAX_SIZE= \
        run dr_incoming_within_limits "$DR_TMP/nolimit"
    [ "$status" -eq 0 ]
    DRAUGR_INCOMING_MAX_FILES=0 DRAUGR_INCOMING_MAX_SIZE=0 \
        run dr_incoming_within_limits "$DR_TMP/nolimit"
    [ "$status" -eq 0 ]
}

# An invalid size must not disable the limit.
@test "dr_incoming_within_limits: rejects an invalid size limit" {
    mktree typo 1 10 > /dev/null
    DRAUGR_INCOMING_MAX_SIZE=8GB run dr_incoming_within_limits "$DR_TMP/typo"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a size"* ]]
}

# --- dr_incoming_dest_ok ----------------------------------------------------

@test "dr_incoming_dest_ok: a destination inside the root passes" {
    mkdir -p "$DR_TMP/root/corner"
    run dr_incoming_dest_ok "$DR_TMP/root" "$DR_TMP/root/corner/memory"
    [ "$status" -eq 0 ]
}

@test "dr_incoming_dest_ok: a root that is a link is refused" {
    mkdir -p "$DR_TMP/elsewhere/corner"
    ln -s "$DR_TMP/elsewhere" "$DR_TMP/rootlink"
    run dr_incoming_dest_ok "$DR_TMP/rootlink" "$DR_TMP/rootlink/corner/memory"
    [ "$status" -eq 1 ]
    [[ "$output" == *"root must be a directory without a link"* ]]
}

# Reject a link in the destination path. A rename can follow it and write
# outside the store.
@test "dr_incoming_dest_ok: rejects a link in the destination path" {
    mkdir -p "$DR_TMP/root" "$DR_TMP/outside"
    ln -s "$DR_TMP/outside" "$DR_TMP/root/corner"
    run dr_incoming_dest_ok "$DR_TMP/root" "$DR_TMP/root/corner/memory"
    [ "$status" -eq 1 ]
    [[ "$output" == *"parent directory is missing or is a link"* ]]
}

# Reject a symlink at the final path. Renaming that link would leave its
# target in place.
@test "dr_incoming_dest_ok: a destination that exists as a link is refused" {
    mkdir -p "$DR_TMP/root/corner" "$DR_TMP/outside"
    ln -s "$DR_TMP/outside" "$DR_TMP/root/corner/memory"
    run dr_incoming_dest_ok "$DR_TMP/root" "$DR_TMP/root/corner/memory"
    [ "$status" -eq 1 ]
    [[ "$output" == *"must be a directory without a link"* ]]
}

@test "dr_incoming_dest_ok: a destination outside the root is refused" {
    mkdir -p "$DR_TMP/root" "$DR_TMP/outside"
    run dr_incoming_dest_ok "$DR_TMP/root" "$DR_TMP/outside/memory"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not inside"* ]]
}

# Keep the root directory itself in place.
@test "dr_incoming_dest_ok: the root itself is not a destination" {
    mkdir -p "$DR_TMP/root"
    run dr_incoming_dest_ok "$DR_TMP/root" "$DR_TMP/root"
    [ "$status" -eq 1 ]
}

# --- dr_incoming_publish ----------------------------------------------------

@test "dr_incoming_publish: publishes the staged tree and keeps the previous copy" {
    mkdir -p "$DR_TMP/stage/seed" "$DR_TMP/store/seed"
    printf 'new\n' > "$DR_TMP/stage/seed/f"
    printf 'old\n' > "$DR_TMP/store/seed/f"
    run dr_incoming_publish "$DR_TMP/stage/seed" "$DR_TMP/store/seed" "$DR_TMP/store/seed.old"
    [ "$status" -eq 0 ]
    [ "$(cat "$DR_TMP/store/seed/f")" = new ]
    [ "$(cat "$DR_TMP/store/seed.old/f")" = old ]
    [ ! -e "$DR_TMP/stage/seed" ]
}

# Remove files from older backups when saving the last copy.
@test "dr_incoming_publish: replaces the entire previous backup" {
    mkdir -p "$DR_TMP/stage/seed" "$DR_TMP/store/seed" "$DR_TMP/store/seed.old"
    printf 'new\n' > "$DR_TMP/stage/seed/f"
    printf 'old\n' > "$DR_TMP/store/seed/f"
    printf 'ancient\n' > "$DR_TMP/store/seed.old/gone"
    run dr_incoming_publish "$DR_TMP/stage/seed" "$DR_TMP/store/seed" "$DR_TMP/store/seed.old"
    [ "$status" -eq 0 ]
    [ ! -e "$DR_TMP/store/seed.old/gone" ]
    [ "$(cat "$DR_TMP/store/seed.old/f")" = old ]
}

@test "dr_incoming_publish: removes the old copy if no backup path is set" {
    mkdir -p "$DR_TMP/stage/seed" "$DR_TMP/store/seed"
    printf 'new\n' > "$DR_TMP/stage/seed/f"
    printf 'old\n' > "$DR_TMP/store/seed/f"
    run dr_incoming_publish "$DR_TMP/stage/seed" "$DR_TMP/store/seed"
    [ "$status" -eq 0 ]
    [ "$(cat "$DR_TMP/store/seed/f")" = new ]
    [ ! -e "$DR_TMP/store/seed.old" ]
}

# If a transfer failed and left no staging tree, keep the destination.
@test "dr_incoming_publish: no staged tree leaves the destination alone" {
    mkdir -p "$DR_TMP/store/seed"
    printf 'old\n' > "$DR_TMP/store/seed/f"
    run dr_incoming_publish "$DR_TMP/stage/seed" "$DR_TMP/store/seed" "$DR_TMP/store/seed.old"
    [ "$status" -eq 1 ]
    [ "$(cat "$DR_TMP/store/seed/f")" = old ]
    [ ! -e "$DR_TMP/store/seed.old" ]
    [[ "$output" == *"no staged tree"* ]]
}

@test "dr_incoming_publish: a staged tree that is a link is not published" {
    mkdir -p "$DR_TMP/outside" "$DR_TMP/store"
    ln -s "$DR_TMP/outside" "$DR_TMP/stagelink"
    run dr_incoming_publish "$DR_TMP/stagelink" "$DR_TMP/store/seed"
    [ "$status" -eq 1 ]
    [ ! -e "$DR_TMP/store/seed" ]
}

# Reject nonnumeric counts before comparing them. A failed numeric test
# must not disable the file limit.
@test "dr_incoming_within_limits: rejects a nonnumeric file limit" {
    mktree typo2 1 10 > /dev/null
    DRAUGR_INCOMING_MAX_FILES=lots run dr_incoming_within_limits "$DR_TMP/typo2"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a number"* ]]
}

# --- destination paths ----------------------------------------------------
#
# The incoming name alone cannot show whether the destination contains
# a link. These tests cover the helpers that inspect the destination.

@test "dr_incoming_dir_under: creates the directories under the root" {
    mkdir -p "$DR_TMP/root"
    run dr_incoming_dir_under "$DR_TMP/root" a/b/c
    [ "$status" -eq 0 ]
    [ -d "$DR_TMP/root/a/b/c" ]
}

@test "dr_incoming_dir_under: an empty relative path is the root itself" {
    mkdir -p "$DR_TMP/root"
    run dr_incoming_dir_under "$DR_TMP/root" ""
    [ "$status" -eq 0 ]
}

@test "dr_incoming_dir_under: a link anywhere in the chain is refused" {
    mkdir -p "$DR_TMP/root" "$DR_TMP/outside"
    ln -s "$DR_TMP/outside" "$DR_TMP/root/a"
    run dr_incoming_dir_under "$DR_TMP/root" a/b
    [ "$status" -eq 1 ]
    [[ "$output" == *"through a link"* ]]
    # Make sure that the link target stayed empty.
    [ ! -e "$DR_TMP/outside/b" ]
}

@test "dr_incoming_dir_under: a plain file where a directory belongs is refused" {
    mkdir -p "$DR_TMP/root"
    printf 'x\n' > "$DR_TMP/root/a"
    run dr_incoming_dir_under "$DR_TMP/root" a/b
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a directory"* ]]
}

@test "dr_incoming_dir_under: a root that is itself a link is refused" {
    mkdir -p "$DR_TMP/real"
    ln -s "$DR_TMP/real" "$DR_TMP/rootlink"
    run dr_incoming_dir_under "$DR_TMP/rootlink" a
    [ "$status" -eq 1 ]
    [[ "$output" == *"root must be a directory without a link"* ]]
}

@test "dr_incoming_file_dest_ok: a plain destination inside the root passes" {
    mkdir -p "$DR_TMP/root/sub"
    run dr_incoming_file_dest_ok "$DR_TMP/root" "$DR_TMP/root/sub/f"
    [ "$status" -eq 0 ]
}

@test "dr_incoming_file_dest_ok: a link at the destination is refused" {
    mkdir -p "$DR_TMP/root/sub"
    printf 'theirs\n' > "$DR_TMP/elsewhere"
    ln -s "$DR_TMP/elsewhere" "$DR_TMP/root/sub/f"
    run dr_incoming_file_dest_ok "$DR_TMP/root" "$DR_TMP/root/sub/f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"is a link"* ]]
}

@test "dr_incoming_file_dest_ok: a parent that is a link is refused" {
    mkdir -p "$DR_TMP/root" "$DR_TMP/outside"
    ln -s "$DR_TMP/outside" "$DR_TMP/root/sub"
    run dr_incoming_file_dest_ok "$DR_TMP/root" "$DR_TMP/root/sub/f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"parent directory is missing or is a link"* ]]
}

@test "dr_incoming_file_dest_ok: a destination that resolves out of the root is refused" {
    # Resolve both paths before deciding whether the destination is inside the root.
    mkdir -p "$DR_TMP/root" "$DR_TMP/outside"
    run dr_incoming_file_dest_ok "$DR_TMP/root" "$DR_TMP/outside/f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not inside"* ]]
}

@test "dr_incoming_file_dest_ok: something that is not a plain file is refused" {
    mkdir -p "$DR_TMP/root/sub/f"
    run dr_incoming_file_dest_ok "$DR_TMP/root" "$DR_TMP/root/sub/f"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a plain file"* ]]
}

# --- replace private host files --------------------------------------------
#
# The trust file and the bindings table both control which resources a
# mound can reach. They share the same replacement function.

@test "dr_replace_private: writes the content and the mode, by rename" {
    printf 'new\n' | dr_replace_private "$DR_TMP/f"
    run cat "$DR_TMP/f"
    [ "$output" = new ]
    [ "$(stat -c %a "$DR_TMP/f")" = 600 ]
}

@test "dr_replace_private: creates a new temporary name" {
    # Create the temporary name at write time. A link at a predictable name
    # can redirect the write and the permission change.
    mkdir -p "$DR_TMP/d"
    ln -s "$DR_TMP/victim" "$DR_TMP/d/f.tmp"
    printf 'new\n' | dr_replace_private "$DR_TMP/d/f"
    [ ! -e "$DR_TMP/victim" ]
    run cat "$DR_TMP/d/f"
    [ "$output" = new ]
}

@test "dr_replace_private: it replaces, and leaves nothing beside the file" {
    printf 'old\n' > "$DR_TMP/f"
    printf 'new\n' | dr_replace_private "$DR_TMP/f"
    run cat "$DR_TMP/f"
    [ "$output" = new ]
    run find "$DR_TMP" -maxdepth 1 -name '.tmp.*'
    [ -z "$output" ]
}

# --- Untrusted text for the terminal -----------

@test "dr_text_printable: every C0 control and DEL becomes a question mark" {
    [ "$(dr_text_printable "$(printf 'a\tb')")" = 'a?b' ]
    [ "$(dr_text_printable "$(printf 'a\033[2Jb')")" = 'a?[2Jb' ]
    [ "$(dr_text_printable 'plain text')" = 'plain text' ]
}

@test "dr_text_printable: a byte above 0x7f is left alone" {
    # Preserve UTF-8 bytes so that names in any language stay readable.
    [ "$(dr_text_printable 'Mjölnir')" = 'Mjölnir' ]
}
