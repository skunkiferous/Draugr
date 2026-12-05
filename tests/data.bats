#!/usr/bin/env bats
# Tests for DRAUGR_DATA filters, path matching, and the clean-tree check.
#
# Run rsync between two local directories to test its actual filter rules.

load helper

setup() {
    dr_test_setup
    dr_load_common
}

teardown() { dr_test_teardown; }

# Include data paths at different depths and source files that must stay put.
make_tree() {
    mkdir -p "$DR_TMP/src/tmp/deep" "$DR_TMP/src/scratch/raw" \
             "$DR_TMP/src/scratch/cooked" "$DR_TMP/src/lib" "$DR_TMP/dst"
    touch "$DR_TMP/src/README.md" \
          "$DR_TMP/src/a.parquet" \
          "$DR_TMP/src/lib/b.parquet" \
          "$DR_TMP/src/lib/code.py" \
          "$DR_TMP/src/tmp/x.bin" \
          "$DR_TMP/src/tmp/deep/y.bin" \
          "$DR_TMP/src/scratch/raw/r1" \
          "$DR_TMP/src/scratch/cooked/c1"
}

# Skip these tests when rsync is missing. Without it, an empty file list
# can make an exclusion test pass without testing the filter.
need_rsync() {
    command -v rsync >/dev/null 2>&1 || skip "no rsync - DRAUGR_DATA needs it at both ends"
}

# List the files rsync selects with the DRAUGR_DATA filters.
transferred() {
    local filters
    mapfile -t filters < <(dr_data_filters)
    rsync -a -m --dry-run --out-format='%n' "${filters[@]}" \
        "$DR_TMP/src/" "$DR_TMP/dst/" | grep -v '/$' | sort
}

# --- Files that data transfers exclude ---------------------------------------

@test "data filters: .git never travels, even for DRAUGR_DATA=*" {
    need_rsync
    make_tree
    # Give rsync a .git directory to walk.
    mkdir -p "$DR_TMP/src/.git/hooks" "$DR_TMP/src/.draugr/tmp"
    touch "$DR_TMP/src/.git/config" "$DR_TMP/src/.git/hooks/pre-commit.sample" \
          "$DR_TMP/src/.draugr/tmp/leaked-memory.md"

    DRAUGR_DATA="*"
    run transferred
    # A push must leave the mound's Git metadata and remotes intact.
    [[ "$output" != *".git/"* ]]
    [[ "$output" != *".draugr/"* ]]
    # Make sure that the ordinary data files still move.
    [[ "$output" == *"a.parquet"* ]]
    [[ "$output" == *"tmp/x.bin"* ]]
}

@test "data filters: omits .git when an extension pattern matches" {
    need_rsync
    make_tree
    mkdir -p "$DR_TMP/src/.git/hooks"
    touch "$DR_TMP/src/.git/hooks/pre-commit.sample" "$DR_TMP/src/keep.sample"

    # A pattern without a slash can match at any depth, including .git/hooks.
    DRAUGR_DATA="*.sample"
    run transferred
    [[ "$output" != *".git"* ]]
    [[ "$output" == *"keep.sample"* ]]
}

@test "dr_data_matches: agrees with the filters for internal files" {
    DRAUGR_DATA="*"
    # The clean-tree check and the transfer must agree. An incorrect match
    # would let a dirty file pass the check without transferring it.
    run dr_data_matches ".git/config"
    [ "$status" -ne 0 ]
    run dr_data_matches ".draugr/kit.applied"
    [ "$status" -ne 0 ]
    run dr_data_matches ".gitignore"
    [ "$status" -eq 0 ]
}

@test "data filters: includes .gitignore even with the .git rule" {
    need_rsync
    make_tree
    touch "$DR_TMP/src/.gitignore"

    # rsync matches whole names. The .git rule must allow .gitignore.
    DRAUGR_DATA="*"
    run transferred
    [[ "$output" == *".gitignore"* ]]
}

# --- the filter rules, against real rsync ------------------------------------

@test "data filters: includes only the contents of a matched directory" {
    need_rsync
    make_tree
    DRAUGR_DATA="scratch/raw/"
    run transferred
    [ "$output" = "scratch/raw/r1" ]
}

@test "data filters: includes the whole subtree for a ** pattern" {
    need_rsync
    make_tree
    DRAUGR_DATA="tmp/**"
    run transferred
    [[ "$output" == *"tmp/x.bin"* ]]
    [[ "$output" == *"tmp/deep/y.bin"* ]]
    [[ "$output" != *"README"* ]]
}

@test "data filters: a bare extension matches at every depth" {
    need_rsync
    make_tree
    DRAUGR_DATA="*.parquet"
    run transferred
    [[ "$output" == *"a.parquet"* ]]
    [[ "$output" == *"lib/b.parquet"* ]]
    [[ "$output" != *"code.py"* ]]
}

@test "data filters: omits source files that do not match" {
    need_rsync
    make_tree
    DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
    run transferred
    [[ "$output" != *"README.md"* ]]
    [[ "$output" != *"code.py"* ]]
    [[ "$output" != *"cooked"* ]]
}

@test "data filters: combines all three kinds of patterns" {
    need_rsync
    make_tree
    DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
    run transferred
    [ "$output" = "a.parquet
lib/b.parquet
scratch/raw/r1
tmp/deep/y.bin
tmp/x.bin" ]
}

# --- the matcher, which must give the same result as the rules above ---------

@test "dr_data_matches: agrees with the filters for each kind of pattern" {
    DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
    dr_data_matches "tmp/x.bin"
    dr_data_matches "tmp/deep/y.bin"
    dr_data_matches "a.parquet"
    dr_data_matches "lib/b.parquet"
    dr_data_matches "scratch/raw/r1"
}

@test "dr_data_matches: rejects what the filters exclude" {
    DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
    ! dr_data_matches "README.md" || return 1
    ! dr_data_matches "lib/code.py" || return 1
    ! dr_data_matches "scratch/cooked/c1"
}

@test "dr_data_matches: matches a full directory name" {
    DRAUGR_DATA="scratch/raw/"
    dr_data_matches "scratch/raw/r1"
    ! dr_data_matches "scratch/rawdata/r1"
}

@test "dr_data_matches: an empty DRAUGR_DATA matches nothing" {
    DRAUGR_DATA=
    ! dr_data_matches "anything.parquet"
}

# --- the clean-tree exemption ------------------------------------------------

@test "dr_data_dirty_only: true when only data files are dirty" {
    repo=$(dr_make_repo)
    cd "$repo" || return 1
    DRAUGR_DATA="tmp/**"
    mkdir -p tmp && printf 'x\n' > tmp/churn.bin
    dr_data_dirty_only "$repo"
}

@test "dr_data_dirty_only: false when a source file is dirty too" {
    repo=$(dr_make_repo)
    cd "$repo" || return 1
    DRAUGR_DATA="tmp/**"
    mkdir -p tmp && printf 'x\n' > tmp/churn.bin
    printf 'edit\n' >> README.md
    ! dr_data_dirty_only "$repo"
}

@test "dr_data_dirty_only: false when DRAUGR_DATA is empty" {
    repo=$(dr_make_repo)
    cd "$repo" || return 1
    DRAUGR_DATA=
    printf 'edit\n' >> README.md
    ! dr_data_dirty_only "$repo"
}

# --- Files that block a transfer --------------------------------------------
#
# A single dirty source file stops the session. Report only the paths that
# block it so the user can find them among the dirty data files.

@test "dr_data_dirty_blockers: omits exempt files" {
    repo=$(dr_make_repo)
    printf 'a\n' > "$repo/data.tsv"
    printf 'b\n' > "$repo/script.sh"
    DRAUGR_DATA="*.tsv" run dr_data_dirty_blockers "$repo"
    [[ "$output" == *"script.sh"* ]]
    [[ "$output" != *"data.tsv"* ]]
}

@test "dr_data_dirty_blockers: reports every file when there is no exemption" {
    repo=$(dr_make_repo)
    printf 'a\n' > "$repo/data.tsv"
    printf 'b\n' > "$repo/script.sh"
    DRAUGR_DATA= run dr_data_dirty_blockers "$repo"
    [[ "$output" == *"data.tsv"* ]]
    [[ "$output" == *"script.sh"* ]]
}

@test "dr_data_dirty_blockers: reports no files when only data is dirty" {
    repo=$(dr_make_repo)
    printf 'a\n' > "$repo/data.tsv"
    DRAUGR_DATA="*.tsv" run dr_data_dirty_blockers "$repo"
    [ -z "$output" ]
}

@test "dr_data_dirty_blockers: classifies a rename by its destination" {
    # The new name decides whether the path is data or source.
    repo=$(dr_make_repo)
    printf 'a\n' > "$repo/data.tsv"
    git -C "$repo" add -A
    git -C "$repo" commit -qm data
    git -C "$repo" mv data.tsv notes.md
    DRAUGR_DATA="*.tsv" run dr_data_dirty_blockers "$repo"
    [[ "$output" == *"notes.md"* ]]
}

# --- Review incoming files ---------------------------------------------------
#
# dr-data pull writes files onto the host without a Git commit to review.
# Test the helpers that recognize unsafe names, runnable files, and text.

@test "dr_data_path_safe: accepts an ordinary path relative to the repository" {
    dr_data_path_safe "tmp/out/report.csv"
}

@test "dr_data_path_safe: an absolute path is refused" {
    ! dr_data_path_safe "/etc/passwd"
}

@test "dr_data_path_safe: a leading .. is refused" {
    ! dr_data_path_safe "../escape"
}

@test "dr_data_path_safe: rejects .. within a path" {
    # Apply the check in Draugr so it works across rsync versions.
    ! dr_data_path_safe "out/../../escape"
}

@test "dr_data_path_safe: a bare .. is refused" {
    ! dr_data_path_safe ".."
}

@test "dr_data_path_safe: an empty name is refused" {
    ! dr_data_path_safe ""
}

@test "dr_data_path_safe: a newline in a name is refused" {
    # The caller expects one name per line. A newline would split a name.
    ! dr_data_path_safe "$(printf "bad\nname")"
}

@test "dr_data_path_safe: terminal escapes in a name are refused" {
    # A filename that redraws the screen can hide the rest of the report.
    ! dr_data_path_safe "$(printf "esc\033[2Jgone")"
}

@test "dr_data_exec_shaped: flags interpreted scripts" {
    dr_data_exec_shaped "build.sh"
    dr_data_exec_shaped "out/train.py"
    dr_data_exec_shaped "deep/nested/tool.rb"
    dr_data_exec_shaped "setup.ps1"
}

@test "dr_data_exec_shaped: flags native binaries and libraries" {
    dr_data_exec_shaped "agent.exe"
    dr_data_exec_shaped "lib/helper.so"
    dr_data_exec_shaped "lib/helper.so.6"
}

@test "dr_data_exec_shaped: flags files that a toolchain can run" {
    dr_data_exec_shaped "Makefile"
    dr_data_exec_shaped "Dockerfile"
    dr_data_exec_shaped "Dockerfile.prod"
}

@test "dr_data_exec_shaped: stays quiet on ordinary data" {
    # An ordinary parquet file must pass without a warning.
    ! dr_data_exec_shaped "model.parquet" || return 1
    ! dr_data_exec_shaped "report.csv" || return 1
    ! dr_data_exec_shaped "notes.txt" || return 1
    ! dr_data_exec_shaped "tmp/x.bin" || return 1
    ! dr_data_exec_shaped "capture.ts"
}

@test "dr_data_exec_shaped: uses the file name without its directory" {
    dr_data_exec_shaped "a/b/c/run.sh"
    ! dr_data_exec_shaped "scripts.sh/data.csv"
}

@test "dr_data_is_text: accepts plain text" {
    printf "hello\nworld\n" > "$DR_TMP/t.txt"
    dr_data_is_text "$DR_TMP/t.txt"
}

@test "dr_data_is_text: a NUL byte means binary" {
    printf "text\000more\n" > "$DR_TMP/t.nul"
    ! dr_data_is_text "$DR_TMP/t.nul"
}

@test "dr_data_is_text: a real binary format is binary" {
    printf "hello world\n" | gzip > "$DR_TMP/t.gz"
    ! dr_data_is_text "$DR_TMP/t.gz"
}

@test "dr_data_is_text: an empty file counts as text" {
    # A diff can show that the agent emptied a file.
    : > "$DR_TMP/t.empty"
    dr_data_is_text "$DR_TMP/t.empty"
}

@test "dr_data_is_text: reads only the first 8 KB" {
    # Limit the read so a large CSV can still get a fast preview.
    head -c 20000 /dev/zero | tr "\000" "a" > "$DR_TMP/t.big"
    printf "\000" >> "$DR_TMP/t.big"
    dr_data_is_text "$DR_TMP/t.big"
}

# --- Names on Linux and Windows ----------------------------------------------
#
# A Windows drive can resolve names differently from the Linux sender.
# With rsync 3.2.7 and --exclude=.git, the test found that .GIT landed
# under .git. This drive also used an 8.3 short name for .git.

@test "data filters: omits .git in other letter cases" {
    need_rsync
    make_tree
    mkdir -p "$DR_TMP/src/.GIT/hooks" "$DR_TMP/src/.Draugr"
    touch "$DR_TMP/src/.GIT/config" "$DR_TMP/src/.Draugr/kit.applied"

    DRAUGR_DATA="*"
    run transferred
    [[ "$output" != *".GIT"* ]]
    [[ "$output" != *".Draugr"* ]]
    # Also require the ordinary data file to reach the destination.
    [[ "$output" == *"a.parquet"* ]]
}

@test "data filters: the 8.3 alias of host metadata never travels" {
    need_rsync
    make_tree
    mkdir -p "$DR_TMP/src/GIT~1" "$DR_TMP/src/DRAUGR~1"
    touch "$DR_TMP/src/GIT~1/config" "$DR_TMP/src/DRAUGR~1/kit.applied"

    DRAUGR_DATA="*"
    run transferred
    [[ "$output" != *"GIT~1"* ]]
    [[ "$output" != *"DRAUGR~1"* ]]
    [[ "$output" == *"a.parquet"* ]]
}

@test "dr_data_matches: excludes internal files in other letter cases" {
    DRAUGR_DATA="*"
    run dr_data_matches ".GIT/config"
    [ "$status" -ne 0 ]
    run dr_data_matches "GIT~1/config"
    [ "$status" -ne 0 ]
    run dr_data_matches "out/.Draugr/tmp/x"
    [ "$status" -ne 0 ]
    # dr_data_path_safe rejects a trailing dot before it calls the reserved
    # name check. Test that dr_data_matches also recognizes the name.
    run dr_data_matches ".git./config"
    [ "$status" -ne 0 ]
    run dr_data_matches ".GIT /hooks/x"
    [ "$status" -ne 0 ]
    # Ordinary data still qualifies at any depth.
    run dr_data_matches "out/report.csv"
    [ "$status" -eq 0 ]
}

@test "dr_data_path_safe: rejects host metadata in other letter cases" {
    ! dr_data_path_safe ".GIT/config" || return 1
    ! dr_data_path_safe ".Git/config" || return 1
    ! dr_data_path_safe ".DRAUGR/tmp" || return 1
    # A nested checkout also has Git metadata.
    ! dr_data_path_safe "out/.GIT/config"
}

@test "dr_data_path_safe: the 8.3 alias of host metadata is refused" {
    # This drive resolves GIT~1 to .git.
    ! dr_data_path_safe "GIT~1/config" || return 1
    ! dr_data_path_safe "git~1/config" || return 1
    ! dr_data_path_safe "DRAUGR~2/tmp"
}

@test "dr_data_path_safe: a trailing dot or space is refused" {
    # Win32 strips both before looking up the file. The path in the report
    # could then point to a different file on Windows.
    ! dr_data_path_safe ".git./config" || return 1
    ! dr_data_path_safe ".git /config" || return 1
    ! dr_data_path_safe "out/report." || return 1
    ! dr_data_path_safe "out/report "
}

@test "dr_data_path_safe: a backslash or a colon is refused" {
    # Windows treats a backslash as a path separator. A colon can indicate
    # a drive prefix or an alternate data stream.
    ! dr_data_path_safe 'out\.git\config' || return 1
    ! dr_data_path_safe "C:/data/x" || return 1
    ! dr_data_path_safe "out/report.csv:hidden"
}

@test "dr_data_path_safe: rejects a name made only of dots" {
    ! dr_data_path_safe ".../x" || return 1
    ! dr_data_path_safe "out/...."
}

@test "dr_data_path_safe: accepts ordinary file and directory names" {
    # Check that the guard still allows .gitignore and my.git.
    dr_data_path_safe ".gitignore"
    dr_data_path_safe ".gitattributes"
    dr_data_path_safe "out/my.git/notes.md"
    dr_data_path_safe "scratch/raw/r1"
    dr_data_path_safe "a.b/c-d_e+f/g.parquet"
    dr_data_path_safe "data/~tilde~/x"
}

@test "dr_data_exec_shaped: recognizes a runnable file with an uppercase extension" {
    # Windows recognizes a script extension in uppercase too.
    dr_data_exec_shaped "payload.PS1"
    dr_data_exec_shaped "SETUP.CMD"
    dr_data_exec_shaped "out/Tool.Exe"
    dr_data_exec_shaped "deep/Dockerfile.PROD"
    dr_data_exec_shaped "MAKEFILE"
    dr_data_exec_shaped "installer.AppImage"
}

# --- Staging outside the repository ----------------------------------------
#
# A mound with a writable bind can change paths in the repository. Stage
# elsewhere so a repository link cannot redirect the operation.

need_win_stage() {
    # Use a Windows drive path so sbx cp can reach it.
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    DR_REPO=$REPO
}

@test "dr_stage: stages files outside the repository" {
    need_win_stage
    dr_stage
    [ -d "$DR_STAGE" ]
    [[ "$DR_STAGE" != "$DR_REPO"/* ]]
    # sbx uses the Windows spelling of the same directory.
    [[ "$DR_STAGE_WIN" == [A-Z]:'\'* ]]
    rm -rf "$DR_STAGE"
}

@test "dr_stage: creates a separate directory for each run" {
    need_win_stage
    dr_stage
    local first=$DR_STAGE
    printf 'x\n' > "$first/keep"
    dr_stage
    local second=$DR_STAGE
    [ "$first" != "$second" ]
    # Keep a marker in the first directory so the test detects its removal.
    [ -f "$first/keep" ]
    [ -d "$second" ]
    rm -rf "$first" "$second"
}

@test "dr_stage: a staging root behind a link is refused" {
    need_win_stage
    # dr_make_win_repo runs in a subshell and loses its DR_WIN_TMP export.
    # Get the same directory from the parent of the repository.
    local wintmp
    wintmp=$(dirname "$REPO")
    mkdir -p "$wintmp/elsewhere"
    ln -s "$wintmp/elsewhere" "$wintmp/stage-link" 2>/dev/null \
        || skip "this drive does not take a symlink"
    DRAUGR_STAGE_ROOT="$wintmp/stage-link"
    run dr_stage
    [ "$status" -ne 0 ]
    [[ "$output" == *"goes through a link"* ]]
    # The target of the link must stay empty.
    [ -z "$(ls -A "$wintmp/elsewhere")" ]
}

# --- Preview and transfer from a mound --------------------------------------
#
# F07: If rsync could not reach the mound, the old pipeline discarded its
# failure status. An empty preview then let the transfer run without review.
#
# Replace rsync only for the remote copy. A path with a colon represents
# the mound in this fixture. Use real rsync for the local copy so the test
# exercises filters, --delete, and --link-dest. Keep the stub out of
# tests/mocks, where it would affect the filter tests.
fake_rsync() {
    mkdir -p "$DR_TMP/fakebin"
    export DR_FAKE_RSYNC_LOG="$DR_TMP/rsync-real.log"
    export DR_FAKE_RSYNC_MODE=$1
    export DR_FAKE_MOUND="$DR_TMP/fakemound"
    # Find real rsync before the stub enters PATH.
    DR_REAL_RSYNC=$(command -v rsync) || return 1
    export DR_REAL_RSYNC
    mkdir -p "$DR_FAKE_MOUND"
    : > "$DR_FAKE_RSYNC_LOG"
    cat > "$DR_TMP/fakebin/rsync" <<'SH'
#!/usr/bin/env bash
# Match the preview output of rsync. For a transfer, copy the files and
# types from $DR_FAKE_MOUND.
#
# Record remote transfers as REAL and local transfers as LOCAL. Skip the
# log for previews. An empty log means that no files moved.
#
# Apply --out-format so the test can tell if the caller asked for a marker.
set -u
fmt='%n'
pos=()
for a in "$@"; do
    case "$a" in
        --out-format=*) fmt=${a#--out-format=} ;;
        -*) ;;
        *)  pos+=("$a") ;;
    esac
done
# The last two positional arguments are the source and destination.
src=''; dst=''
if [ "${#pos[@]}" -ge 2 ]; then
    src=${pos[${#pos[@]}-2]}
    dst=${pos[${#pos[@]}-1]}
fi

case "$src$dst" in
    *:*) ;;
    *)  printf 'LOCAL %s\n' "$*" >> "$DR_FAKE_RSYNC_LOG"
        exec "$DR_REAL_RSYNC" "$@" ;;
esac

case " $* " in
    *" --dry-run "*)
        case "$DR_FAKE_RSYNC_MODE" in
            fail)
                printf 'rsync: connection unexpectedly closed\n' >&2
                exit 12 ;;
            chatter)
                # rsync 3.2.7 printed this message on stdout with the paths.
                printf 'skipping non-regular file "payload"\n'
                exit 0 ;;
            *)
                for n in ${DR_FAKE_FORECAST:-report.csv}; do
                    printf '%s\n' "${fmt//%n/$n}"
                done
                exit 0 ;;
        esac ;;
esac

printf 'REAL %s\n' "$*" >> "$DR_FAKE_RSYNC_LOG"
case "$DR_FAKE_RSYNC_MODE" in
    fail)
        printf 'rsync: connection unexpectedly closed\n' >&2
        exit 12 ;;
esac
# Keep the fixture's file types so a test can stage a symlink.
if [ -n "$(ls -A "$DR_FAKE_MOUND" 2>/dev/null)" ]; then
    cp -a "$DR_FAKE_MOUND/." "$dst" || exit 11
fi
exit 0
SH
    chmod +x "$DR_TMP/fakebin/rsync"
    export PATH="$DR_TMP/fakebin:$PATH"
}

setup_pull() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    export DR_MOCK_STATE=running
    export DRAUGR_DATA="*"
    # Use a temporary staging root. A refused pull keeps the staged files
    # until cleanup, and a test can stop before it reaches cleanup.
    export DRAUGR_STAGE_ROOT="$(dirname "$REPO")/pull-stage"
    return 0
}

@test "dr-data diff: a failed preview stops the review" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync fail
    run dr-data diff
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not preview"* ]]
    # A failed preview must leave the transfer log empty.
    [ ! -s "$DR_FAKE_RSYNC_LOG" ]
}

@test "dr-data diff: stops the review for unexpected preview text" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync chatter
    run dr-data diff
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot list the files that the pull would copy"* ]]
    [ ! -s "$DR_FAKE_RSYNC_LOG" ]
}

@test "dr-data pull: a failed transfer publishes nothing" {
    # The staged transfer supplies the review. A failed transfer must stop it.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync fail
    run dr-data pull -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"rsync failed"* ]]
    grep -q '^REAL' "$DR_FAKE_RSYNC_LOG"
    ! grep -q '^LOCAL' "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data pull: publishes the files it staged" {
    # Test the normal transfer as well as the refusal cases.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    mkdir -p "$DR_FAKE_MOUND/sub"
    printf 'a,b\n1,2\n' > "$DR_FAKE_MOUND/report.csv"
    printf 'notes\n' > "$DR_FAKE_MOUND/sub/notes.txt"
    run dr-data pull -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"pull complete"* ]]
    # Read the file to check that the local copy preserves its contents.
    [ "$(cat "$REPO/report.csv")" = "$(cat "$DR_FAKE_MOUND/report.csv")" ]
    [ -f "$REPO/sub/notes.txt" ]
    # A successful pull removes the staging directory.
    [ -z "$(find "$DRAUGR_STAGE_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)" ]
}

@test "dr-data pull: reviews the staged files" {
    # U01: The preview is clean, but the staged files include a name that
    # Windows can resolve to Git metadata. Check the names on disk.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a,b\n' > "$DR_FAKE_MOUND/report.csv"
    printf '[core]\n' > "$DR_FAKE_MOUND/.git." || skip "no trailing-dot names here"
    run dr-data pull -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to pull"* ]]
    [[ "$output" == *"NOTHING WAS PUBLISHED"* ]]
    [[ "$output" == *".git."* ]]
    # One refused name stops publication of the other files too.
    [ ! -e "$REPO/report.csv" ]
    [ ! -e "$REPO/.git." ]
    ! grep -q '^LOCAL' "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data pull: reports a runnable file found only after staging" {
    # The prompt must name the runnable file in the staged tree.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a,b\n' > "$DR_FAKE_MOUND/report.csv"
    printf 'Write-Host hi\n' > "$DR_FAKE_MOUND/payload.PS1"
    run dr-data pull -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"have names that indicate executable files"* ]]
    [[ "$output" == *"payload.PS1"* ]]
    # --yes approves the transfer. Keep the warning in the output.
    [ -f "$REPO/payload.PS1" ]
}

@test "dr-data pull: rejects a staged entry that is not a regular file" {
    # Inspect the staged entry itself. The test does not depend on rsync's
    # --no-links behavior or a message on stdout.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a,b\n' > "$DR_FAKE_MOUND/report.csv"
    ln -s /etc/hostname "$DR_FAKE_MOUND/link.txt" || skip "no symlinks here"
    run dr-data pull -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"incoming entries are not regular files"* ]]
    [[ "$output" == *"link.txt"* ]]
    [ ! -e "$REPO/report.csv" ]
    ! grep -q '^LOCAL' "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data pull: uses the staged tree to delete only data files" {
    # Apply --delete with the data filters. Without them, the command can
    # delete source files.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    export DRAUGR_DATA="*.csv"
    printf 'new\n' > "$DR_FAKE_MOUND/report.csv"
    printf 'old\n' > "$REPO/gone.csv"
    printf 'int main(void){return 0;}\n' > "$REPO/main.c"
    run dr-data pull -y --delete
    [ "$status" -eq 0 ]
    [ -f "$REPO/report.csv" ]
    [ ! -e "$REPO/gone.csv" ]
    [ -f "$REPO/main.c" ]
    [ -f "$REPO/README.md" ]
}

@test "dr-data pull: an empty staged tree still propagates confirmed deletions" {
    # If the mound deleted all its data, an approved --delete removes the
    # corresponding local files even when the staged tree is empty.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    export DRAUGR_DATA="*.csv"
    printf 'old\n' > "$REPO/gone.csv"
    run dr-data pull -y --delete
    [ "$status" -eq 0 ]
    [ ! -e "$REPO/gone.csv" ]
    [ -f "$REPO/README.md" ]
    grep -q '^LOCAL' "$DR_FAKE_RSYNC_LOG"
}

@test "dr-data pull: an empty staged tree leaves the destination alone without --delete" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    run dr-data pull -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to pull"* ]]
    ! grep -q '^LOCAL' "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data pull: both transfers reuse unchanged files" {
    # --link-dest links files only if their contents and permissions match.
    # In a test from ext4 to /mnt/c, a 128 MB unchanged file took 65 ms
    # with these flags and 5.9 s without them. /mnt/c reports mode 0777
    # even with --chmod.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a,b\n' > "$DR_FAKE_MOUND/report.csv"
    run dr-data pull -y
    [ "$status" -eq 0 ]
    grep -q "^REAL .*--no-perms" "$DR_FAKE_RSYNC_LOG"
    grep -q "^REAL .*--link-dest=$REPO/" "$DR_FAKE_RSYNC_LOG"
    grep -q "^LOCAL .*--no-perms" "$DR_FAKE_RSYNC_LOG"
    grep -q "^LOCAL .*--link-dest=" "$DR_FAKE_RSYNC_LOG"
    # Omit --chmod on pulls so the files can match for --link-dest.
    ! grep -q "^REAL .*--chmod" "$DR_FAKE_RSYNC_LOG" || return 1
    ! grep -q "^LOCAL .*--chmod" "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data push: --chmod still goes to the mound" {
    # The ext4 mound honors --chmod. Without it, the file can keep the
    # mode 0777 reported by /mnt/c.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a,b\n' > "$REPO/report.csv"
    run dr-data push -y
    [ "$status" -eq 0 ]
    grep -q "^REAL .*--chmod=" "$DR_FAKE_RSYNC_LOG"
    ! grep -q "^REAL .*--no-perms" "$DR_FAKE_RSYNC_LOG" || return 1
}

@test "dr-data status: labels the preview as a forecast" {
    # Label the list as a forecast because the mound can change after the dry run.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    run dr-data status
    [ "$status" -eq 0 ]
    [[ "$output" == *"A forecast"* ]]
    [[ "$output" == *"dr-data pull checks the files it receives"* ]]
}

@test "rsync reports a control character as an escape, and Draugr refuses that text" {
    # Compare rsync's text with the names a pull reads from the staged
    # filesystem. This test records the result from rsync 3.2.7.
    dr_load_common
    local d="$DR_TMP/esc" out
    mkdir -p "$d/src" "$d/dst"
    printf 'x\n' > "$d/src/$(printf 'nl\nline.txt')" || skip "no newline names here"
    printf 'y\n' > "$d/src/$(printf 'tab\tgap.txt')" || skip "no tab names here"
    printf 'z\n' > "$d/src/plain.txt"

    # Use the installed rsync for this comparison.
    out=$(rsync -a --dry-run --out-format='>>%n' "$d/src/" "$d/dst/")

    # rsync prints one line per name even when one name contains a newline.
    [ "$(printf '%s\n' "$out" | grep -c '^>>')" -eq 3 ]
    # rsync escapes the newline as four printable characters.
    [[ "$out" == *'nl\#012line.txt'* ]]
    # rsync prints the tab as it appears in the name.
    [[ "$out" == *"$(printf 'tab\tgap.txt')"* ]]

    # The backslash rule handles an escaped newline. The control-character
    # rule handles a tab that rsync leaves in place.
    ! dr_data_path_safe 'nl\#012line.txt' || return 1
    ! dr_data_path_safe "$(printf 'tab\tgap.txt')" || return 1
    dr_data_path_safe 'nl line.txt'
}

@test "dr-data: a symlink cannot cross in either direction" {
    # -a includes -rlptgoD. These flags turn off the copying of links,
    # devices, and special files.
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    run dr-data pull -y
    [ "$status" -eq 0 ]
    grep -q '^REAL .*--no-links' "$DR_FAKE_RSYNC_LOG"
    grep -q '^REAL .*--no-devices' "$DR_FAKE_RSYNC_LOG"
    grep -q '^REAL .*--no-specials' "$DR_FAKE_RSYNC_LOG"

    : > "$DR_FAKE_RSYNC_LOG"
    run dr-data push -y
    [ "$status" -eq 0 ]
    grep -q '^REAL .*--no-links' "$DR_FAKE_RSYNC_LOG"
}

@test "dr_stage: accepts a staging root with a space" {
    # %LOCALAPPDATA%\Draugr\stage can contain spaces. Use a fixture path
    # with a space so the test exercises that case.
    need_win_stage
    local wintmp
    wintmp=$(dirname "$REPO")
    DRAUGR_STAGE_ROOT="$wintmp/stage root"
    dr_stage
    [ -d "$DR_STAGE" ]
    [[ "$DR_STAGE" == *"stage root/stage."* ]]
    # Keep the space in the path that sbx cp receives.
    [[ "$DR_STAGE_WIN" == *'stage root\stage.'* ]]
    printf 'x\n' > "$DR_STAGE/a file.md"
    [ -f "$DR_STAGE/a file.md" ]
    rm -rf "$DR_STAGE"
}

@test "dr_stage: requires a staging root outside the repository" {
    need_win_stage
    # Give Draugr no override, LOCALAPPDATA, or cmd.exe. It must report how
    # to set a staging root without falling back to .draugr/tmp.
    DRAUGR_STAGE_ROOT= LOCALAPPDATA= PATH=/usr/bin:/bin run dr_stage
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_STAGE_ROOT"* ]]
    [ ! -d "$DR_REPO/.draugr/tmp" ]
}

# --- Incoming size and file limits ------------------------------------------
#
# Export the limit so the dr-data child process receives it. An assignment
# before the Bats run function can leave the variable in the test shell.
@test "dr-data pull: more than DRAUGR_INCOMING_MAX_FILES publishes nothing" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'a\n' > "$DR_FAKE_MOUND/one.csv"
    printf 'b\n' > "$DR_FAKE_MOUND/two.csv"
    export DRAUGR_INCOMING_MAX_FILES=1
    run dr-data pull -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_FILES is 1"* ]]
    # The first copy staged the files. The local copy did not run.
    grep -q '^REAL' "$DR_FAKE_RSYNC_LOG"
    [ ! -e "$REPO/one.csv" ]
    [ ! -e "$REPO/two.csv" ]
}

@test "dr-data pull: more than DRAUGR_INCOMING_MAX_SIZE publishes nothing" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    head -c 4096 /dev/zero > "$DR_FAKE_MOUND/big.bin"
    export DRAUGR_INCOMING_MAX_SIZE=1K
    run dr-data pull -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_SIZE is 1K (1024 bytes)"* ]]
    [ ! -e "$REPO/big.bin" ]
}

# Put a runnable file in a tree that exceeds the limit. Without -y,
# a prompt would reach EOF. The command must report the limit first.
@test "dr-data pull: checks the limit before asking for approval" {
    setup_pull || skip "no writable Windows drive path"
    fake_rsync names
    printf 'echo one\n' > "$DR_FAKE_MOUND/one.sh"
    printf 'echo two\n' > "$DR_FAKE_MOUND/two.sh"
    export DRAUGR_INCOMING_MAX_FILES=1
    run dr-data pull < /dev/null
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_FILES is 1"* ]]
    [[ "$output" != *"Pull them anyway"* ]]
}

# In a test with rsync 3.2.7, publication replaced a destination symlink
# and left its target alone. This worked for both directory and file links.
# --keep-dirlinks would make rsync follow a directory link instead.
@test "dr-data: omits --keep-dirlinks" {
    run bash -c "grep -n 'keep-dirlinks' '$DR_ROOT/bin/dr-data' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
    # Make sure that the grep also detects the flag in a fixture.
    printf 'rsync -a --keep-dirlinks src dst\n' > "$DR_TMP/fixture.sh"
    run bash -c "grep -n 'keep-dirlinks' '$DR_TMP/fixture.sh' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ -n "$output" ]
}
