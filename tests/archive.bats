#!/usr/bin/env bats
# dr-archive: one project, one file, another machine.
#
# Host-side only. The command never talks to a mound, so nothing in here needs
# one: export reads host state and import writes host state.
#
# The fixtures use dr_make_win_repo rather than dr_make_repo, because export
# goes through dr_context, and dr_context refuses a repository that is not
# under /mnt/<letter>/. The pure unit tests of the two lib helpers use the
# cheaper fixture, since they are given a file and not a project.
#
# DRAUGR_* values are set in the ENVIRONMENT and not in a .draugr.conf. The
# environment wins over every layer, so a test says what it means without first
# having to trust a file. The one test that is about an untrusted file writes
# one on purpose.

load helper

setup() { dr_test_setup; }
teardown() { dr_test_teardown; }

# A project with data, two agents' context and one named kit, plus the stores
# to put them in.
#
# IT ANSWERS IN VARIABLES AND NOT ON STDOUT, which is not a style choice. Read
# as `repo=$(arc_fixture)` it runs in a subshell, and every variable it sets
# dies there: the test body would then pass an EMPTY DRAUGR_MEM_STORE, the
# export would look in /<key> and find nothing, and the test would report that
# context does not travel. It happened. dr_make_win_repo has the same shape of
# problem with DR_WIN_TMP, which is why the root is derived here instead.
#
# The stores are separate directories, so that an import can be pointed
# somewhere else and the re-keying has to do real work.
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

    # The store directory is named after the WINDOWS path of the repo, which is
    # the whole reason an import has to re-key rather than copy.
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
    [[ "$output" == *"one project, one file, another machine"* ]]
}

@test "dr-archive: an unknown action names the four that exist" {
    run dr-archive frobnicate
    [ "$status" -ne 0 ]
    [[ "$output" == *"export, info, verify, import"* ]]
}

@test "dr-archive: an unknown option is a refusal, not a positional" {
    run dr-archive info --wat
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown option"* ]]
}

@test "dr-archive: two archives named at once is a refusal" {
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
    [[ "$output" == *"exists already"* ]]
}

@test "dr-archive export: --force replaces it" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz" --force
    [ "$status" -eq 0 ]
}

@test "dr-archive export: every member is relative, and none is a link" {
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
    # --owner=root --group=root --numeric-owner, so the account that made it
    # does not travel with it.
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

@test "dr-archive export: context travels for EVERY agent found, not just one" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^context/claude/'"
    [ "$output" != "0" ]
    run bash -c "tar -tzf '$DR_TMP/a.tar.gz' | grep -c '^context/codex/'"
    [ "$output" != "0" ]
}

@test "dr-archive export: a named kit travels, and a kit named by path does not" {
    arc_fixture; local repo=$ARC_REPO
    # A path is either inside the repo, and then it is in the bundle already,
    # or it is elsewhere on this host, and then it is not this project's.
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

@test "dr-archive export: a credential in the data is a refusal" {
    arc_fixture; local repo=$ARC_REPO
    # An archive is the one artifact that bundles untracked files wholesale, so
    # this is the worst place for a credential to ride along unnoticed.
    printf 'AWS_SECRET=hunter2\n' > "$repo/data/secrets.env"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"look like credentials"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: unexported agent context is a refusal that names the cure" {
    arc_fixture; local repo=$ARC_REPO
    # A stub ahead of everything on PATH, because the question is what export
    # does with answer 1 from dr-mem check, and only a mound can really give
    # one. 2 is a warning and 1 is a refusal, and a mutation that read 1 as 2
    # survived until this test existed.
    mkdir -p "$DR_TMP/stub"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$DR_TMP/stub/dr-mem"
    chmod +x "$DR_TMP/stub/dr-mem"
    PATH="$DR_TMP/stub:$PATH"
    run arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-mem export"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: unfetched commits are a refusal that names dr-sync" {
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

@test "dr-archive export: DRAUGR_SCAN_FAIL=warn writes it anyway" {
    arc_fixture; local repo=$ARC_REPO
    printf 'AWS_SECRET=hunter2\n' > "$repo/data/secrets.env"
    ( cd "$repo" && DRAUGR_DATA=data DRAUGR_MEM_STORE="$ARC_MEM" \
        DRAUGR_KIT_STORE="$ARC_KIT" DRAUGR_SCAN_FAIL=warn \
        dr-archive export --output "$DR_TMP/a.tar.gz" )
    [ -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: past DRAUGR_ARCHIVE_MAX it refuses and names both ways out" {
    arc_fixture; local repo=$ARC_REPO
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=1 \
        dr-archive export --output '$DR_TMP/a.tar.gz'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--max-size"* ]]
    [[ "$output" == *"--no-data"* ]]
    [ ! -f "$DR_TMP/a.tar.gz" ]
}

@test "dr-archive export: --max-size raises it for one run" {
    arc_fixture; local repo=$ARC_REPO
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=1 \
        dr-archive export --max-size 8G --output '$DR_TMP/a.tar.gz'"
    [ "$status" -eq 0 ]
}

@test "dr-archive export: a limit that is not a size is a refusal, not no limit" {
    arc_fixture; local repo=$ARC_REPO
    # The defect this whole family of checks is about: a typo reading as
    # "unlimited".
    run bash -c "cd '$repo' && DRAUGR_DATA=data DRAUGR_MEM_STORE='$ARC_MEM' \
        DRAUGR_KIT_STORE='$ARC_KIT' DRAUGR_ARCHIVE_MAX=2Gb \
        dr-archive export --output '$DR_TMP/a.tar.gz'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a size"* ]]
}

# --- the MANIFEST ------------------------------------------------------------

@test "dr-archive export: the MANIFEST records a BINDING, not just the number" {
    arc_fixture; local repo=$ARC_REPO
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    ( cd "$repo" && DRAUGR_MEM_STORE="$ARC_MEM" DRAUGR_KIT_STORE="$ARC_KIT" \
        DRAUGR_HOST_PORTS='@db' dr-archive export --output "$DR_TMP/a.tar.gz" )
    run bash -c "tar -xzOf '$DR_TMP/a.tar.gz' MANIFEST | grep '^name='"
    [ "$status" -eq 0 ]
    # name=<name> <type> <value> <key>: the half of the name layer a reader of
    # the archive needs, which is "@db was port 5432 there".
    [[ "$output" == *"db port 5432 DRAUGR_HOST_PORTS"* ]]
}

@test "dr-archive export: the MANIFEST records the leaf name and never a path" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run bash -c "tar -xzOf '$DR_TMP/a.tar.gz' MANIFEST"
    [[ "$output" == *"leaf=arcsrc"* ]]
    # A path would name this machine, which is the one thing that cannot be
    # true on the other one.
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
    # It exists to answer about an archive nobody has decided to trust yet, so
    # it must not put the bytes of one anywhere.
    run bash -c "ls -A '$DR_TMP/empty' | wc -l"
    [ "$output" = "0" ]
}

@test "dr-archive verify: a sound archive passes and leaves nothing behind" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    run dr-archive verify "$DR_TMP/a.tar.gz"
    [ "$status" -eq 0 ]
    [[ "$output" == *"every hash matched"* ]]
    run bash -c "ls -A '$DRAUGR_STAGE_ROOT' 2>/dev/null | wc -l"
    [ "$output" = "0" ]
}

@test "dr-archive verify: one changed byte is caught" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # Repack with one data file altered, leaving SHA256SUMS as it was.
    #
    # The path is FOUND and not spelled out. A data file lives at
    # data/<path relative to the repo>, so a project whose data directory is
    # itself called `data` has it at data/data/one.bin. The first version of
    # this test wrote to data/one.bin, which created a new file instead of
    # changing one, and then passed for the wrong reason.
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

@test "dr-archive verify: a file the hash list does not name is caught" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    # `sha256sum -c` checks the files its list names and says NOTHING about the
    # others, so an added file passes that step without being looked at. The
    # data leg of import publishes by walking the tree rather than the list, so
    # such a file would be published unchecked. A probe found this with a
    # repack that added one file and changed none.
    mkdir -p "$DR_TMP/add"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/add"
    mkdir -p "$DR_TMP/add/data/sneaky"
    printf 'not in the list\n' > "$DR_TMP/add/data/sneaky/extra.bin"
    ( cd "$DR_TMP/add" && tar -czf "$DR_TMP/added.tar.gz" . )
    run dr-archive verify "$DR_TMP/added.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not name"* ]]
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
    [[ "$output" == *"not a plain file or a directory"* ]]
}

@test "dr-archive verify: a newline in a member name is caught by the second gate" {
    # THIS IS WHY THERE ARE TWO GATES. A name holding a newline arrives as two
    # lines through `tar -t` and `tar -tv` alike, and each half can look
    # harmless, so the member whitelist cannot see it. The tree is validated
    # again after extraction, where the name is read from the filesystem.
    mkdir -p "$DR_TMP/nl"
    printf 'x\n' > "$DR_TMP/nl/$(printf 'two\nlines')"
    ( cd "$DR_TMP/nl" && tar -czf "$DR_TMP/nl.tar.gz" . )
    run dr-archive verify "$DR_TMP/nl.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"unsafe file name"* ]]
}

@test "dr_archive_members_ok: a file that is not a tar answers 2, not 1" {
    dr_load_common
    # 2 is "could not find out", and it must never collapse into either of the
    # other two: "not a tar" is not the same claim as "a tar with a bad member".
    printf 'this is not a tar\n' > "$DR_TMP/nope.tar.gz"
    run dr_archive_members_ok "$DR_TMP/nope.tar.gz"
    [ "$status" -eq 2 ]
}

@test "dr_archive_members_ok: a missing file answers 2" {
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

@test "dr_archive_manifest: an archive without a MANIFEST answers 2" {
    dr_load_common
    mkdir -p "$DR_TMP/n"
    printf 'x\n' > "$DR_TMP/n/other"
    tar -czf "$DR_TMP/n.tar.gz" -C "$DR_TMP/n" other
    run dr_archive_manifest "$DR_TMP/n.tar.gz" leaf
    [ "$status" -eq 2 ]
}

# --- import ------------------------------------------------------------------

# Import with the stores pointed at NEW directories, so the re-keying is real.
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

@test "dr-archive import: the context is re-keyed to the TARGET, not the source" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"

    # The store directory is named after the Windows path of the repository, so
    # the name the source used is wrong here by construction. This is the whole
    # reason the command exists rather than a tar and a copy.
    local tkey
    tkey=$(cd "$ARC_ROOT/target" && bash -c \
        '. "$DR_ROOT/lib/common.sh"; dr_mem_key_win "$PWD"')
    [ "$tkey" != "$ARC_KEY" ]
    [ -f "$ARC_MEM2/$tkey/claude/memory/MEMORY.md" ]
    [ -f "$ARC_MEM2/$tkey/codex/memory/notes.md" ]
    [ ! -d "$ARC_MEM2/$ARC_KEY" ]
}

@test "dr-archive import: a named kit lands in the kit store of this host" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ -f "$ARC_KIT2/unreal/spec.yaml" ]
}

@test "dr-archive import: into an EXISTING repo the refs get their own namespace" {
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
    # draugr/<branch> on THIS host describes a different mound, so a fetch onto
    # it would overwrite that. The imported refs go somewhere of their own.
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
    # Importing a trust record would pre-approve shell code on this host, which
    # is the one thing dr-trust exists to prevent.
    [ ! -f "$DRAUGR_CONFIG_HOME/trusted" ]
}

@test "dr-archive import: never writes the bindings table" {
    arc_fixture; local repo=$ARC_REPO
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    printf 'port  db  15432\n' > "$DRAUGR_CONFIG_HOME/names"
    arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    # The table decides which port is opened into THIS machine. Carrying the
    # source's answer over would be the mistake the name layer exists to stop.
    run cat "$DRAUGR_CONFIG_HOME/names"
    [[ "$output" == *"15432"* ]]
}

@test "dr-archive import: does not check the names while the config is untrusted" {
    arc_fixture; local repo=$ARC_REPO
    printf 'DRAUGR_HOST_PORTS="@db"\n' > "$repo/.draugr.conf"
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    git -C "$repo" add -A
    git -C "$repo" commit -qm conf
    # Trusted HERE, so that export gets past its own gate. The point of the
    # test is the copy that ARRIVES, which is untrusted on the target however
    # this side was set up.
    ( cd "$repo" && dr-trust --yes .draugr.conf >/dev/null 2>&1 )
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"

    run arc_import "$DR_TMP/a.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -eq 0 ]
    # dr-name check would answer 0 here, because the file holding @db was never
    # read, and reporting that as "all bound" would be a lie at exactly the
    # moment the checklist exists for. So it says what to run, in which order.
    [[ "$output" == *"have NOT been checked yet"* ]]
    [[ "$output" == *"dr-trust"* ]]
    [[ "$output" == *"dr-name check"* ]]
}

@test "dr-archive import: a data name that targets host git metadata is refused" {
    arc_fixture; local repo=$ARC_REPO
    arc_export "$repo" --output "$DR_TMP/a.tar.gz"
    mkdir -p "$DR_TMP/evil"
    tar -xzf "$DR_TMP/a.tar.gz" -C "$DR_TMP/evil"
    # `.GIT` and `.git` are the SAME directory on a Windows drive, and
    # `.git/config` decides what git runs for you. The data leg merges into the
    # working tree rather than replacing a directory, so there is no directory
    # to confine and each component has to be judged instead.
    mkdir -p "$DR_TMP/evil/data/.GIT"
    printf 'core.sshCommand = anything\n' > "$DR_TMP/evil/data/.GIT/config"
    # The hash list is REBUILT, so that this exercises the name check and not
    # the hash check or the unlisted-file check standing in front of it.
    ( cd "$DR_TMP/evil" && rm -f SHA256SUMS \
        && find . -type f -printf '%P\n' | sort | xargs sha256sum > "$DR_TMP/sums" \
        && mv "$DR_TMP/sums" SHA256SUMS )
    ( cd "$DR_TMP/evil" && tar -czf "$DR_TMP/evil.tar.gz" . )
    run arc_import "$DR_TMP/evil.tar.gz" --into "$ARC_ROOT/target"
    [ "$status" -ne 0 ]
    [ ! -e "$ARC_ROOT/target/.git/config.evil" ]
}

@test "dr-archive import: a hostile member stops it before anything is published" {
    dr_load_common
    mkdir -p "$DR_TMP/eviltree"
    printf 'x\n' > "$DR_TMP/eviltree/real"
    ln -s /etc/hostname "$DR_TMP/eviltree/link"
    tar -czf "$DR_TMP/evil.tar.gz" -C "$DR_TMP/eviltree" .
    # No fixture here: the refusal must come before anything is created, so the
    # destination never needs to be a real place.
    run arc_import "$DR_TMP/evil.tar.gz" --into "$DR_TMP/target"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_TMP/target" ]
}

@test "dr-archive import: without --into it names what is missing" {
    run dr-archive import "$DR_TMP/a.tar.gz"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--into"* ]]
}
