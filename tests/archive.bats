#!/usr/bin/env bats
# Tests for moving a project to another machine in one archive.
#
# Export reads host files and import writes to the host. These tests
# can run without a mound.
#
# Export uses dr_context, which requires a repository under /mnt/<letter>/.
# Use dr_make_win_repo for export and dr_make_repo for helpers that take a file.
#
# Set DRAUGR_* in the environment so these values replace file settings.
# The untrusted-configuration test writes its own file.

load helper

setup() { dr_test_setup; }
teardown() { dr_test_teardown; }

# Make a project with data, two agents' context, and one named kit.
#
# Call arc_fixture directly to keep its variables in the test shell.
# A command substitution loses DRAUGR_MEM_STORE. Export then looks in /<key>
# and finds no context. dr_make_win_repo also loses DR_WIN_TMP that way,
# so find the root again from the repository path.
#
# Keep the stores separate so import can use new paths and keys.
arc_fixture() {
    ARC_REPO=$(dr_make_win_repo arcsrc) || return 1
    ARC_ROOT=${ARC_REPO%/*}
    mkdir -p "$ARC_REPO/data"
    printf 'one\n' > "$ARC_REPO/data/one.bin"
    printf 'two\n' > "$ARC_REPO/data/two.bin"

    ARC_MEM="$DR_TMP/mem"
    ARC_KIT="$DR_TMP/kits"
    mkdir -p "$ARC_MEM" "$ARC_KIT/unreal"
    printf 'schemaVersion: "3"\n' > "$ARC_KIT/unreal/spec.yaml"

    # The store key uses the Windows path. Import needs a new key.
    ARC_KEY=$(cd "$ARC_REPO" && bash -c \
        '. "$DR_ROOT/lib/common.sh"; dr_mem_key_win "$PWD"')
    mkdir -p "$ARC_MEM/$ARC_KEY/claude/memory" "$ARC_MEM/$ARC_KEY/codex/memory"
    printf 'claude\n' > "$ARC_MEM/$ARC_KEY/claude/memory/MEMORY.md"
    printf 'codex\n'  > "$ARC_MEM/$ARC_KEY/codex/memory/notes.md"
}

# Export in the fixture, with the stores and the data pattern in force.
arc_export() {
    local repo=$1; shift
    ( cd "$repo" && DRAUGR_DATA=data DRAUGR_MEM_STORE="$ARC_MEM" \
        DRAUGR_KIT_STORE="$ARC_KIT" DRAUGR_KIT=unreal \
        dr-archive export "$@" )
}

# --- the shape of the command ------------------------------------------------

@test "dr-archive: no action prints the help and succeeds" {
    run dr-archive
    [ "$status" -eq 0 ]
    [[ "$output" == *"move a project between hosts in one .tar.gz file"* ]]
}

@test "dr-archive: lists the four actions when it receives an unknown action" {
    run dr-archive frobnicate
    [ "$status" -ne 0 ]
    [[ "$output" == *"export, info, verify, import"* ]]
}

@test "dr-archive: rejects an unknown option" {
    run dr-archive info --wat
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown option"* ]]
}

@test "dr-archive: rejects two archive paths" {
    run dr-archive info a.tar.gz b.tar.gz
    [ "$status" -ne 0 ]
    [[ "$output" == *"more than one archive"* ]]
}

# --- export ------------------------------------------------------------------

@test "dr-archive export: writes an archive named after the project" {
    arc_fixture; local repo=$ARC_REPO
    run arc_export "$repo"
    [ "$status" -eq 0 ]
    [ -f "$repo/arcsrc.draugr.tar.gz" ]
}

@test "dr-archive export: --output names the file" {
    arc_fixture; local repo=$ARC_REPO
    run arc_export "$repo" --output "$DR_TMP/elsewhere.tar.gz"
    [ "$status" -eq 0 ]
    [ -f "$DR_TMP/elsewhere.tar.gz" ]
}

@test "dr-archive export: refuses to overwrite without --force" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"already exists"* ]]
}

@test "dr-archive export: --force replaces it" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz" --force
    [ "$status" -eq 0 ]
}

@test "dr-archive export: uses relative paths and omits links" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # An absolute name or a `..` would be written outside the staging tree.
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -cE '^/|\\.\\.'"
    [ "$output" = "0" ]
    # Only `-` and `d` in the type column: no symlink, device or fifo.
    run bash -c "tar -tvzf '$DR_TMP/a.tar.gz' | cut -c1 | sort -u | tr -d '\\n'"
    [ "$output" = "-d" ]
}

@test "dr-archive export: the archive carries no host identity" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # --owner=root --group=root --numeric-owner removes the exporter identity.
    run bash -c "tar -tvzf '$DR_TMP/a.tar.gz' | awk '{print \$2}' | sort -u | tr -d '\\n'"
    [ "$output" = "0/0" ]
}

@test "dr-archive export: the data files are in it, at repo-relative paths" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^data/'"
    [ "$output" = "2" ]
}

@test "dr-archive export: --no-data leaves them out" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz" --no-data
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^data/' || true"
    [ "$output" = "0" ]
}

@test "dr-archive export: includes context for each agent it finds" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^context/claude/'"
    [ "$output" != "0" ]
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^context/codex/'"
    [ "$output" != "0" ]
}

@test "dr-archive export: includes named kits" {
    arc_fixture; local repo=$ARC_REPO
    # A kit under the repository is already in the bundle. A kit elsewhere
    # on the host falls outside this project.
    ( cd "$repo" && DRAUGR_MEM_STORE="$ARC_MEM" DRAUGR_KIT_STORE="$ARC_KIT" \
        DRAUGR_KIT="unreal ./local/spec.yaml" dr-archive export --output "$DR_TMP/a.tar.gz" )
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^kits/unreal/'"
    [ "$output" != "0" ]
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^kits/local' || true"
    [ "$output" = "0" ]
}

@test "dr-archive export: the plugin library is opt-in" {
    arc_fixture; local repo=$ARC_REPO
    mkdir -p "$DR_TMP/plugins/lib"
    printf 'x\n' > "$DR_TMP/plugins/lib/thing"
    ( cd "$repo" && DRAUGR_DATA=data DRAUGR_MEM_STORE="$ARC_MEM" \
        DRAUGR_KIT_STORE="$ARC_KIT" DRAUGR_PLUGIN_STORE="$DR_TMP/plugins" \
        dr-archive export --output "$DR_TMP/a.tar.gz" )
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^plugins/' || true"
    [ "$output" = "0" ]
}

# --- export refuses -----------------------------------------------------------

@test "dr-archive export: stops when data contains a credential" {
    arc_fixture; local repo=$ARC_REPO
    # Export can include untracked data files that never passed Git review.
    printf 'AWS_SECRET=hunter2\n' > "$repo/data/secrets.env"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"match credential patterns"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: reports how to export pending agent context" {
    arc_fixture; local repo=$ARC_REPO
    # Replace dr-mem on PATH so the test can exercise its result without a
    # mound. Status 1 stops export. Status 2 only prints a warning.
    mkdir -p "$DR_TMP/stub"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$DR_TMP/stub/dr-mem"
    chmod +x "$DR_TMP/stub/dr-mem"
    PATH="$DR_TMP/stub:$PATH"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-mem export"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: reports how to fetch pending commits with dr-sync" {
    arc_fixture; local repo=$ARC_REPO
    mkdir -p "$DR_TMP/stub"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$DR_TMP/stub/dr-sync"
    chmod +x "$DR_TMP/stub/dr-sync"
    PATH="$DR_TMP/stub:$PATH"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-sync"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: exports with a warning for DRAUGR_SCAN_FAIL=warn" {
    arc_fixture; local repo=$ARC_REPO
    printf 'AWS_SECRET=hunter2\n' > "$repo/data/secrets.env"
    ( cd "$repo" && DRAUGR_DATA=data DRAUGR_MEM_STORE="$ARC_MEM" \
        DRAUGR_KIT_STORE="$ARC_KIT" DRAUGR_SCAN_FAIL=warn \
        dr-archive export --output "$DR_TMP/a.tar.gz" )
    [ -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: reports how to raise DRAUGR_ARCHIVE_MAX" {
    arc_fixture; local repo=$ARC_REPO
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=1 \
        dr-archive export --output '$DR_TMP/a.tar.gz'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--max-size"* ]]
    [[ "$output" == *"--no-data"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: uses --max-size for one run" {
    arc_fixture; local repo=$ARC_REPO
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=1 \
        dr-archive export --max-size 8G --output '$DR_TMP/a.tar.gz'"
    [ "$status" -eq 0 ]
}

@test "dr-archive export: rejects an invalid size limit" {
    arc_fixture; local repo=$ARC_REPO
    # A typo in the size limit must stop export.
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=2Gb \
        dr-archive export --output '$DR_TMP/a.tar.gz'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a size"* ]]
}

# --- the MANIFEST ------------------------------------------------------------

@test "dr-archive export: records the full binding in the MANIFEST" {
    arc_fixture; local repo=$ARC_REPO
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    ( cd "$repo" && DRAUGR_MEM_STORE="$ARC_MEM" DRAUGR_KIT_STORE="$ARC_KIT" \
        DRAUGR_WSL_REACH='@db' dr-archive export --output "$DR_TMP/a.tar.gz" )
    run bash -c "tar -xzOf '$DR_TMP/a.tar.gz' MANIFEST | grep '^name='"
    [ "$status" -eq 0 ]
    # The archive reader needs the name and its value on the source host.
    # The format is name=<name> <type> <value> <key>.
    [[ "$output" == *"db port 5432 DRAUGR_WSL_REACH"* ]]
}

@test "dr-archive export: records only the project name in the MANIFEST" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run bash -c "tar -xzOf '$DR_TMP/a.tar.gz' MANIFEST"
    [[ "$output" == *"leaf=arcsrc"* ]]
    # A full path identifies the source machine.
    run bash -c "tar -xzOf '$DR_TMP/a.tar.gz' MANIFEST | grep -c '/mnt/' || true"
    [ "$output" = "0" ]
}

# --- info and verify ---------------------------------------------------------

@test "dr-archive info: reports the project, and writes nothing" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/empty"
    run bash -c "cd '$DR_TMP/empty' && dr-archive info '$DR_TMP/a.tar.gz'"
    [ "$status" -eq 0 ]
    [[ "$output" == *"arcsrc"* ]]
    # The reader can inspect the archive before trusting its contents.
    run bash -c "ls -A '$DR_TMP/empty' | wc -l"
    [ "$output" = "0" ]
}

@test "dr-archive verify: accepts a valid archive without leaving files behind" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run dr-archive verify "$DR_TMP/a.tar.gz"
    [ "$status" -eq 0 ]
    [[ "$output" == *"every hash matched"* ]]
    run bash -c "ls -A '$DRAUGR_STAGE_ROOT' 2>/dev/null | wc -l"
    [ "$output" = "0" ]
}

@test "dr-archive verify: detects a changed byte" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # Change one existing file and keep its old checksum. Find the file in
    # the archive instead of assuming its path. In this fixture, data/one.bin
    # in the repository becomes data/data/one.bin in the archive.
    mkdir -p "$DR_TMP/tamper"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/tamper"
    local victim
    victim=$(cd "$DR_TMP/tamper" && find data -type f -name 'one.bin' | head -1)
    [ -n "$victim" ]
    printf 'tampered\n' > "$DR_TMP/tamper/$victim"
    ( cd "$DR_TMP/tamper" && tar -czf "$DR_TMP/bad.tar.gz" . )
    run dr-archive verify "$DR_TMP/bad.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"do not match"* ]]
}

@test "dr-archive verify: detects a file that has no checksum" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # sha256sum -c only checks the files in the list. Import copies
    # files from the extracted tree, so the two lists must agree.
    mkdir -p "$DR_TMP/add"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/add"
    mkdir -p "$DR_TMP/add/data/sneaky"
    printf 'not in the list\n' > "$DR_TMP/add/data/sneaky/extra.bin"
    ( cd "$DR_TMP/add" && tar -czf "$DR_TMP/added.tar.gz" . )
    run dr-archive verify "$DR_TMP/added.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"files missing from SHA256SUMS"* ]]
    [[ "$output" == *"extra.bin"* ]]
}

# --- the inbound whitelist ---------------------------------------------------

@test "dr_archive_members_ok: an absolute member is refused" {
    dr_load_common
    printf 'x\n' > "$DR_TMP/f"
    tar -czPf "$DR_TMP/abs.tar.gz" "$DR_TMP/f"
    run dr_archive_members_ok "$DR_TMP/abs.tar.gz"
    [ "$status" -eq 1 ]
    [[ "$output" == *"outside the staging directory"* ]]
}

@test "dr_archive_members_ok: a .. component is refused" {
    dr_load_common
    mkdir -p "$DR_TMP/src"
    printf 'x\n' > "$DR_TMP/src/f"
    tar -czf "$DR_TMP/up.tar.gz" -C "$DR_TMP/src" --transform='s|^|../|' f
    run dr_archive_members_ok "$DR_TMP/up.tar.gz"
    [ "$status" -eq 1 ]
    [[ "$output" == *"outside the staging directory"* ]]
}

@test "dr_archive_members_ok: a symlink member is refused by the whitelist" {
    dr_load_common
    mkdir -p "$DR_TMP/src"
    printf 'x\n' > "$DR_TMP/src/real"
    ln -s real "$DR_TMP/src/link"
    tar -czf "$DR_TMP/link.tar.gz" -C "$DR_TMP/src" .
    run dr_archive_members_ok "$DR_TMP/link.tar.gz"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unsupported member type"* ]]
}

@test "dr-archive verify: detects a newline in a name after extraction" {
    # A newline in a member name produces two lines in tar -t and tar -tv.
    # Each part can look safe. Check the names on disk after extraction.
    mkdir -p "$DR_TMP/nl"
    printf 'x\n' > "$DR_TMP/nl/$(printf 'two\nlines')"
    ( cd "$DR_TMP/nl" && tar -czf "$DR_TMP/nl.tar.gz" . )
    run dr-archive verify "$DR_TMP/nl.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"unsafe file name"* ]]
}

@test "dr_archive_members_ok: returns 2 for a file it cannot read as a tar archive" {
    dr_load_common
    # Status 2 means the helper could not read the archive. Status 1 means
    # it read the archive and found an unsafe member.
    printf 'this is not a tar\n' > "$DR_TMP/nope.tar.gz"
    run dr_archive_members_ok "$DR_TMP/nope.tar.gz"
    [ "$status" -eq 2 ]
}

@test "dr_archive_members_ok: returns 2 for a missing file" {
    dr_load_common
    run dr_archive_members_ok "$DR_TMP/not-there.tar.gz"
    [ "$status" -eq 2 ]
}

@test "dr_archive_manifest: 0 when the key is there, 1 when it is not" {
    dr_load_common
    mkdir -p "$DR_TMP/m"
    printf 'leaf=thing\nbranch=main\n' > "$DR_TMP/m/MANIFEST"
    tar -czf "$DR_TMP/m.tar.gz" -C "$DR_TMP/m" MANIFEST
    run dr_archive_manifest "$DR_TMP/m.tar.gz" leaf
    [ "$status" -eq 0 ]
    [ "$output" = "thing" ]
    run dr_archive_manifest "$DR_TMP/m.tar.gz" nosuchkey
    [ "$status" -eq 1 ]
}

@test "dr_archive_manifest: returns 2 for an archive without a MANIFEST" {
    dr_load_common
    mkdir -p "$DR_TMP/n"
    printf 'x\n' > "$DR_TMP/n/other"
    tar -czf "$DR_TMP/n.tar.gz" -C "$DR_TMP/n" other
    run dr_archive_manifest "$DR_TMP/n.tar.gz" leaf
    [ "$status" -eq 2 ]
}

# --- import ------------------------------------------------------------------

# Import into new stores to test that the keys change.
arc_import() {
    export ARC_MEM2="$DR_TMP/mem2" ARC_KIT2="$DR_TMP/kits2"
    DRAUGR_MEM_STORE="$ARC_MEM2" DRAUGR_KIT_STORE="$ARC_KIT2" \
        dr-archive import "$@"
}

@test "dr-archive import: clones the bundle into a fresh path" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    [ -f "$ARC_ROOT/target/README.md" ]
}

@test "dr-archive import: the data lands in the working tree" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ -f "$ARC_ROOT/target/data/one.bin" ]
}

@test "dr-archive import: sets the context key from the destination" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"

    # The new context key must match the target's Windows repository path.
    local tkey
    tkey=$(cd "$ARC_ROOT/target" && bash -c \
        '. "$DR_ROOT/lib/common.sh"; dr_mem_key_win "$PWD"')
    [ "$tkey" != "$ARC_KEY" ]
    [ -f "$ARC_MEM2/$tkey/claude/memory/MEMORY.md" ]
    [ -f "$ARC_MEM2/$tkey/codex/memory/notes.md" ]
    [ ! -d "$ARC_MEM2/$ARC_KEY" ]
}

@test "dr-archive import: holds an imported kit outside the shared store" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]

    # A named kit can set network policy and startup commands for any
    # project that uses the shared kit store.
    [ -f "$ARC_ROOT/target/.draugr/imported/kits/unreal/spec.yaml" ]
    [ ! -e "$ARC_KIT2/unreal" ]
    [[ "$output" == *"The shared kit store is unchanged"* ]]
}

@test "dr-archive import: an incoming kit does not replace the kit of another project" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    # Keep the existing kit and the projects that use it intact.
    mkdir -p "$DR_TMP/kits2/unreal"
    printf 'mine\n' > "$DR_TMP/kits2/unreal/spec.yaml"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"

    run cat "$DR_TMP/kits2/unreal/spec.yaml"
    [ "$output" = "mine" ]
    [ ! -e "$DR_TMP/kits2/unreal.old" ]
}

@test "dr-archive import: gives imported refs their own namespace in an existing repository" {
    arc_fixture; local repo=$ARC_REPO other
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    other=$ARC_ROOT/other
    mkdir -p "$other"
    git -C "$other" init -q -b main
    git -C "$other" config user.email t@e.c
    git -C "$other" config user.name T
    printf 'mine\n' > "$other/own.txt"
    git -C "$other" add -A
    git -C "$other" commit -qm mine

    arc_import "$DR_TMP/a.tar.gz" --into "$other"
    # draugr/<branch> in the destination can belong to a different mound.
    # Store imported refs under their own prefix.
    run git -C "$other" for-each-ref --format='%(refname)' 'refs/draugr/imported/**'
    [ -n "$output" ]
    run git -C "$other" for-each-ref --format='%(refname)' 'refs/heads/draugr/*'
    [ -z "$output" ]
}

@test "dr-archive import: --dry-run publishes nothing" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target" --dry-run
    [ "$status" -eq 0 ]
    [ ! -e "$ARC_ROOT/target" ]
    [ ! -d "$ARC_MEM2" ]
}

@test "dr-archive import: never writes the trust store" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    # A trust record allows the host to run code in a configuration file.
    [ ! -f "$DRAUGR_CONFIG_HOME/trusted" ]
}

@test "dr-archive import: never writes the bindings table" {
    arc_fixture; local repo=$ARC_REPO
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    printf 'port  db  15432\n' > "$DRAUGR_CONFIG_HOME/names"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    # The table selects a port on the destination. The source machine can
    # have a different port.
    run cat "$DRAUGR_CONFIG_HOME/names"
    [[ "$output" == *"15432"* ]]
}

@test "dr-archive import: omits the name check for an untrusted configuration" {
    arc_fixture; local repo=$ARC_REPO
    printf 'DRAUGR_WSL_REACH="@db"\n' > "$repo/.draugr.conf"
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    git -C "$repo" add -A
    git -C "$repo" commit -qm conf
    # Trust the source so export can run. The imported configuration on
    # the target needs its own approval.
    ( cd "$repo" && dr-trust --yes .draugr.conf >/dev/null 2>&1 )
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    # dr-name check would return 0 after skipping the file that contains
    # @db. The checklist tells the user to review that file first.
    [[ "$output" == *"what to run next"* ]]
    [[ "$output" == *"dr-trust"* ]]
    [[ "$output" == *"dr-name check"* ]]
}

@test "dr-archive import: skips the name check in both trust states" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    # Record any call to dr-name. Its check sources trusted project
    # configuration, and import just wrote files for this project.
    mkdir -p "$DR_TMP/stub"
    printf '#!/usr/bin/env bash\ntouch "%s/name-ran"\n' "$DR_TMP" > "$DR_TMP/stub/dr-name"
    chmod +x "$DR_TMP/stub/dr-name"

    PATH="$DR_TMP/stub:$PATH" arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ ! -e "$DR_TMP/name-ran" ]
}

@test "dr-archive import: a data name that targets host git metadata is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/evil"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/evil"
    # On a Windows drive, .GIT and .git refer to the same directory.
    # Import merges into the working tree, so it checks every path component.
    mkdir -p "$DR_TMP/evil/data/.GIT"
    printf 'core.sshCommand = anything\n' > "$DR_TMP/evil/data/.GIT/config"
    # Rebuild the checksum list so import reaches the path check.
    ( cd "$DR_TMP/evil" && rm -f SHA256SUMS \
        && find . -type f -printf '%P\n' | sort | xargs sha256sum > "$DR_TMP/sums" \
        && mv "$DR_TMP/sums" SHA256SUMS )
    ( cd "$DR_TMP/evil" && tar -czf "$DR_TMP/evil.tar.gz" . )
    run arc_import "$DR_TMP/evil.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -ne 0 ]
    [ ! -e "$ARC_ROOT/target/.git/config.evil" ]

    # Check the reason as well as the status. The destination already
    # contains .git, so the conflict check can also stop this import.
    [[ "$output" == *"does not write"* ]]
}

@test "dr-archive import: --force does not get a reserved data name past the check" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/evil"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/evil"
    mkdir -p "$DR_TMP/evil/data/.GIT"
    printf 'core.sshCommand = anything\n' > "$DR_TMP/evil/data/.GIT/config"
    ( cd "$DR_TMP/evil" && rm -f SHA256SUMS \
        && find . -type f -printf '%P\n' | sort | xargs sha256sum > "$DR_TMP/sums" \
        && mv "$DR_TMP/sums" SHA256SUMS )
    ( cd "$DR_TMP/evil" && tar -czf "$DR_TMP/evil.tar.gz" . )

    # --force allows file replacement. It still requires a safe name.
    # Since it skips the conflict check, this test exercises the name check.
    run arc_import "$DR_TMP/evil.tar.gz" --into "$ARC_ROOT/target" --force
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not write"* ]]
    run cat "$ARC_ROOT/target/.git/config"
    [[ "$output" != *"sshCommand"* ]]
}

@test "dr-archive import: a hostile member stops it before anything is published" {
    dr_load_common
    mkdir -p "$DR_TMP/eviltree"
    printf 'x\n' > "$DR_TMP/eviltree/real"
    ln -s /etc/hostname "$DR_TMP/eviltree/link"
    tar -czf "$DR_TMP/evil.tar.gz" -C "$DR_TMP/eviltree" .
    # Import must stop before it creates anything. It needs no destination
    # fixture for this test.
    run arc_import "$DR_TMP/evil.tar.gz" --into "$DR_TMP/target"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_TMP/target" ]
}

@test "dr-archive import: without --into it names what is missing" {
    run dr-archive import "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--into"* ]]
}

# --- tests from the archive security review ---------------------------------

# A safe incoming name can still point through a link in the target.
# Import examines the destination before it copies data.
@test "dr-archive import: a data directory that is a link in the target is refused" {
    arc_fixture; local repo=$ARC_REPO target=$ARC_ROOT/target
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    mkdir -p "$target" "$DR_TMP/outside"
    git -C "$target" init -q -b main
    ln -s "$DR_TMP/outside" "$target/data"

    run arc_import "$DR_TMP/a.tar.gz" --into "$target"
    [ "$status" -ne 0 ]
    [[ "$output" == *"through a link"* ]]
    [ ! -e "$DR_TMP/outside/one.bin" ]
}

@test "dr-archive import: rejects a link at the destination file path" {
    arc_fixture; local repo=$ARC_REPO target=$ARC_ROOT/target
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$target/data" "$DR_TMP/outside"
    git -C "$target" init -q -b main
    printf 'theirs\n' > "$DR_TMP/outside/one.bin"
    ln -s "$DR_TMP/outside/one.bin" "$target/data/one.bin"

    run arc_import "$DR_TMP/a.tar.gz" --into "$target"
    [ "$status" -ne 0 ]
    [[ "$output" == *"is a link"* ]]
    run cat "$DR_TMP/outside/one.bin"
    [ "$output" = "theirs" ]
}

@test "dr-archive import: a data file that is already there is a refusal" {
    arc_fixture; local repo=$ARC_REPO target=$ARC_ROOT/target
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$target/data"
    git -C "$target" init -q -b main
    printf 'the work in it\n' > "$target/data/one.bin"

    run arc_import "$DR_TMP/a.tar.gz" --into "$target"
    [ "$status" -ne 0 ]
    [[ "$output" == *"already in"* ]]
    [[ "$output" == *"No data files were copied"* ]]
    # A conflict stops all data copies, including files that have no conflict.
    run cat "$target/data/one.bin"
    [ "$output" = "the work in it" ]
    [ ! -e "$target/data/two.bin" ]
}

@test "dr-archive import: accepts an existing data file with the same contents" {
    arc_fixture; local repo=$ARC_REPO
    # The bundle and the data section both contain a tracked data file.
    # Import must accept the second copy if its contents match.
    git -C "$repo" add -A
    git -C "$repo" commit -qm "data tracked on purpose"
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already identical"* ]]
    [ -f "$ARC_ROOT/target/data/one.bin" ]
}

@test "dr-archive import: --force replaces a data file that is already there" {
    arc_fixture; local repo=$ARC_REPO target=$ARC_ROOT/target
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$target/data"
    git -C "$target" init -q -b main
    printf 'old\n' > "$target/data/one.bin"

    run arc_import "$DR_TMP/a.tar.gz" --into "$target" --force
    [ "$status" -eq 0 ]
    run cat "$target/data/one.bin"
    [ "$output" = "one" ]
}

@test "dr-archive import: a runnable data file is reported" {
    arc_fixture; local repo=$ARC_REPO
    printf '#!/bin/sh\necho hi\n' > "$repo/data/run.sh"
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    [[ "$output" == *"RUNNABLE"* ]]
    [[ "$output" == *"run.sh"* ]]
}

# F7: dr-mem import uses .draugr-export to identify which project
# exported the context. The source marker must not approve it on the target.
@test "dr-archive import: omits the source export marker" {
    arc_fixture; local repo=$ARC_REPO target=$ARC_ROOT/target tkey

    # Put the destination path in the source marker.
    printf 'repo:    %s\n' "$target" > "$ARC_MEM/$ARC_KEY/claude/.draugr-export"
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$target"

    tkey=$(cd "$target" && bash -c '. "$DR_ROOT/lib/common.sh"; dr_mem_key_win "$PWD"')
    [ ! -e "$ARC_MEM2/$tkey/claude/.draugr-export" ]
    [ -f "$ARC_MEM2/$tkey/claude/.draugr-imported" ]
    run cat "$ARC_MEM2/$tkey/claude/.draugr-imported"
    [[ "$output" == *"arrived in a Draugr archive"* ]]
}

# F8: Check that the names in SHA256SUMS belong to the archive before
# passing them to sha256sum.
#
# arc_relist <src> <out>: repack <src> with the hash list replaced by stdin.
arc_relist() {
    local src=$1 out=$2
    rm -rf "$DR_TMP/relist"
    mkdir -p "$DR_TMP/relist"
    tar -xzf "$src" -C "$DR_TMP/relist"
    cat > "$DR_TMP/relist/SHA256SUMS"
    ( cd "$DR_TMP/relist" && tar -czf "$out" . )
}

@test "dr-archive verify: a hash list naming a host file is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    printf '%064d  /etc/hostname\n' 0 | arc_relist "$DR_TMP/a.tar.gz" "$DR_TMP/out.tar.gz"
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not inside the archive"* ]]
}

@test "dr-archive verify: a hash list naming a parent directory is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    printf '%064d  ../outside\n' 0 | arc_relist "$DR_TMP/a.tar.gz" "$DR_TMP/out.tar.gz"
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not inside the archive"* ]]
}

@test "dr-archive verify: rejects an invalid checksum line" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    printf 'not-a-hash  MANIFEST\n' | arc_relist "$DR_TMP/a.tar.gz" "$DR_TMP/out.tar.gz"
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"64 hex digits"* ]]
}

@test "dr-archive verify: rejects a short checksum made only of hex digits" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # Use hex digits to test the length check. The preceding test stops at
    # the character check.
    printf 'deadbeefaa\n' | arc_relist "$DR_TMP/a.tar.gz" "$DR_TMP/out.tar.gz"
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"64 hex digits"* ]]
}

@test "dr-archive verify: a hash list that names one file twice is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # Each file must have exactly one checksum.
    mkdir -p "$DR_TMP/dup"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/dup"
    # Write through a second file because grep rejects its own input as output.
    grep MANIFEST "$DR_TMP/dup/SHA256SUMS" > "$DR_TMP/one-line"
    cat "$DR_TMP/one-line" >> "$DR_TMP/dup/SHA256SUMS"
    ( cd "$DR_TMP/dup" && tar -czf "$DR_TMP/out.tar.gz" . )
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"twice"* ]]
}

@test "dr-archive verify: a hash list naming a file the archive lacks is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/miss"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/miss"
    printf '%064d  data/ghost.bin\n' 0 >> "$DR_TMP/miss/SHA256SUMS"
    ( cd "$DR_TMP/miss" && tar -czf "$DR_TMP/out.tar.gz" . )
    run dr-archive verify "$DR_TMP/out.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"lists files missing from the archive"* ]]
}

@test "dr-archive import: reads the MANIFEST from the verified copy" {
    arc_fixture; local repo=$ARC_REPO other
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    other=$ARC_ROOT/other
    mkdir -p "$other"
    git -C "$other" init -q -b main
    git -C "$other" config user.email t@e.c
    git -C "$other" config user.name T
    printf 'mine\n' > "$other/own.txt"
    git -C "$other" add -A
    git -C "$other" commit -qm mine

    arc_import "$DR_TMP/a.tar.gz" --into "$other"
    # Use the project name from the verified copy to choose the ref prefix.
    # The original archive path can change during import.
    run git -C "$other" for-each-ref --format='%(refname)' 'refs/draugr/imported/arcsrc/**'
    [ -n "$output" ]
}

@test "dr-archive import: skips a project name with multiple path components" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # A project name from the archive must stay within the imported ref prefix.
    mkdir -p "$DR_TMP/leaf"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/leaf"
    sed -i 's|^leaf=.*|leaf=../../heads|' "$DR_TMP/leaf/MANIFEST"
    ( cd "$DR_TMP/leaf" && grep -v ' MANIFEST$' SHA256SUMS > s && sha256sum MANIFEST >> s && mv s SHA256SUMS )
    ( cd "$DR_TMP/leaf" && tar -czf "$DR_TMP/out.tar.gz" . )

    run arc_import "$DR_TMP/out.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    [[ "$output" == *"not a usable name"* ]]
}

# F9: Export must omit Git metadata and scan files outside the data section.
@test "dr-archive export: omits .git from a nested checkout" {
    arc_fixture; local repo=$ARC_REPO
    mkdir -p "$repo/data/vendor"
    git -C "$repo/data/vendor" init -q -b main
    # A checkout's remote URL can include a credential.
    printf '[remote "origin"]\n\turl = https://t:secret@example.invalid/x\n' \
        >> "$repo/data/vendor/.git/config"

    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -eq 0 ]
    [[ "$output" == *"left out"* ]]
    run tar -tzf "$DR_TMP/a.tar.gz"
    [[ "$output" != *"vendor/.git/config"* ]]
}

@test "dr-archive export: stops for a credential in a kit" {
    arc_fixture; local repo=$ARC_REPO
    printf 'k\n' > "$ARC_KIT/unreal/id_rsa"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"match credential patterns"* ]]
    [[ "$output" == *"kits/unreal/id_rsa"* ]]
    [ ! -e "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: stops for a credential in agent context" {
    arc_fixture; local repo=$ARC_REPO
    printf 'k\n' > "$ARC_MEM/$ARC_KEY/claude/memory/secrets.env"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"context/claude/memory/secrets.env"* ]]
}

# F10: Check inbound limits before extraction writes to disk.
@test "dr-archive verify: stops before extraction above DRAUGR_INCOMING_MAX_SIZE" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # Check for the inventory error to prove that the size limit stops
    # extraction before it can write to disk.
    run env DRAUGR_INCOMING_MAX_SIZE=64 dr-archive verify "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"would write"* ]]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_SIZE"* ]]
}

@test "dr-archive verify: stops above DRAUGR_INCOMING_MAX_FILES" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run env DRAUGR_INCOMING_MAX_FILES=2 dr-archive verify "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"members"* ]]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_FILES"* ]]
}

@test "dr_archive_members_ok: counts members and bytes" {
    dr_load_common
    mkdir -p "$DR_TMP/src"
    printf '0123456789' > "$DR_TMP/src/ten"
    tar -czf "$DR_TMP/m.tar.gz" -C "$DR_TMP/src" ten
    dr_archive_members_ok "$DR_TMP/m.tar.gz"
    [ "$DR_ARCHIVE_MEMBERS" -eq 1 ]
    [ "$DR_ARCHIVE_BYTES" -eq 10 ]
}

@test "dr-archive export: the size estimate counts the named kits" {
    arc_fixture; local repo=$ARC_REPO
    # Make the kit the only item large enough to exceed the limit.
    head -c 200000 /dev/zero > "$ARC_KIT/unreal/big.bin"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz" --max-size 64K
    [ "$status" -ne 0 ]
    [[ "$output" == *"the limit is 64K"* ]]
}

# F11: Write the archive privately and move it into place when complete.
@test "dr-archive export: writes a private archive without leaving a partial file" {
    arc_fixture; local repo=$ARC_REPO
    # $DR_TMP is on a Linux filesystem, where the mode controls access.
    # On a Windows drive Draugr sets the mode without checking the result.
    run arc_export "$repo" --output "$DR_TMP/m.tar.gz"
    [ "$status" -eq 0 ]
    [ "$(stat -c %a "$DR_TMP/m.tar.gz")" = 600 ]
    # Make sure that export left no partial file beside the archive.
    run find "$DR_TMP" -maxdepth 1 -name '.draugr-archive.*'
    [ -z "$output" ]
}

@test "dr-archive export: a link at the output path is refused, even with --force" {
    arc_fixture; local repo=$ARC_REPO
    ln -s "$DR_TMP/elsewhere.bin" "$DR_TMP/link.tar.gz"
    run arc_export "$repo" --output "$DR_TMP/link.tar.gz" --force
    [ "$status" -ne 0 ]
    [[ "$output" == *"is a link"* ]]
    # A dangling link fails -e, so the old existence check missed it.
    [ ! -e "$DR_TMP/elsewhere.bin" ]
}

# F12: Remove terminal control characters from archive information.
@test "dr-archive info: a control character in a MANIFEST value cannot reach the terminal" {
    arc_fixture; local repo=$ARC_REPO esc
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/ctl"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/ctl"
    esc=$(printf '\033')
    printf 'leaf=%s[2J%s[Hmain\nbranch=x\n' "$esc" "$esc" > "$DR_TMP/ctl/MANIFEST"
    ( cd "$DR_TMP/ctl" && tar -czf "$DR_TMP/out.tar.gz" . )

    # Inspecting an untrusted manifest must leave terminal output readable.
    run dr-archive info "$DR_TMP/out.tar.gz"
    [ "$status" -eq 0 ]
    [[ "$output" != *"$esc[2J"* ]]
    [[ "$output" == *"?[2J?[Hmain"* ]]
}

# F9: Export must treat a data name as a path. Use the same checked
# list of paths for scanning, hashing, and packing.

@test "dr-archive export: treats a data directory named like an option as a path" {
    arc_fixture; local repo=$ARC_REPO
    mkdir -p "$repo/-d"
    printf 'mine\n' > "$repo/-d/x.bin"
    # GNU find reads -d as a deprecated form of -depth. Without a path,
    # it searches the current directory and can include the whole repository.
    run bash -c "cd '$repo' && DRAUGR_DATA='-d' DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' dr-archive export --output '$DR_TMP/d.tar.gz'"
    [ "$status" -eq 0 ]
    run tar -tzf "$DR_TMP/d.tar.gz"
    [[ "$output" == *"data/-d/x.bin"* ]]
    [[ "$output" != *"data/README.md"* ]]
}

@test "dr-archive export: packs a data file whose name looks like an option" {
    arc_fixture; local repo=$ARC_REPO
    printf 'mine\n' > "$repo/-C"
    # Before tar 1.31, --files-from reads a line that starts with a dash
    # as an option. Test that export treats the line as a path.
    run bash -c "cd '$repo' && DRAUGR_DATA='-C' DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' dr-archive export --output '$DR_TMP/c.tar.gz'"
    [ "$status" -eq 0 ]
    run tar -tzf "$DR_TMP/c.tar.gz"
    [[ "$output" == *"data/-C"* ]]
}
