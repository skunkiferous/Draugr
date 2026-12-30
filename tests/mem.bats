#!/usr/bin/env bats
# Test project keys and transfers between the host and the mound.
# The key tests use literal paths. Transfer tests create a directory tree
# that represents the mound disk. See dr_mound_memory_dir.

load helper

setup() {
    dr_test_setup
    dr_load_common
    # Never the real store of the developer.
    export DRAUGR_MEM_STORE="$DR_TMP/memstore"
}

teardown() { dr_test_teardown; }

# --- the three keys, the full reason for this command ------------------------

@test "mem key: derives the three keys in the README example" {
    [ "$(dr_mem_key 'C:\src\myproject')" = 'c--src-myproject' ]
    [ "$(dr_mem_key '/mnt/c/src/myproject')" = '-mnt-c-src-myproject' ]
    [ "$(dr_mem_key '/c/src/myproject')" = '-c-src-myproject' ]
}

@test "mem key: matches directories measured on the host and in the mound" {
    # These paths match what Claude Code used for C:\Code\claude on the
    # host and in its mound.
    [ "$(dr_mem_key 'C:\Code\claude')" = 'c--Code-claude' ]
    [ "$(dr_mem_key '/c/Code/claude')" = '-c-Code-claude' ]
}

@test "mem key: lowercases only the drive letter" {
    [ "$(dr_mem_key 'C:\Code\Draugr')" = 'c--Code-Draugr' ]
    [ "$(dr_mem_key 'D:\Code\Draugr')" = 'd--Code-Draugr' ]
}

@test "mem key: derives all three forms from one WSL repository path" {
    local repo=/mnt/c/src/myproject
    [ "$(dr_mem_key_win   "$repo")" = 'c--src-myproject' ]
    [ "$(dr_mem_key_wsl   "$repo")" = '-mnt-c-src-myproject' ]
    [ "$(dr_mem_key_mound "$repo")" = '-c-src-myproject' ]
}

@test "mem key: produces a distinct key for each environment" {
    local repo=/mnt/c/src/myproject a b c
    a=$(dr_mem_key_win "$repo"); b=$(dr_mem_key_wsl "$repo"); c=$(dr_mem_key_mound "$repo")
    [ "$a" != "$b" ]; [ "$b" != "$c" ]; [ "$a" != "$c" ]
}

@test "mem store: uses a host key with no leading dash" {
    DRAUGR_MEM_STORE=/tmp/store
    DRAUGR_AGENT=claude
    run dr_mem_store_dir /mnt/c/src/myproject
    [ "$output" = "/tmp/store/c--src-myproject/claude" ]
    # Each tool reads a leading "-" as an option.
    [[ "$output" != *"/-"* ]]
}

@test "mem store: gives each agent its own directory in the same repository store" {
    DRAUGR_MEM_STORE=/tmp/store
    local a b
    a=$(DRAUGR_AGENT=claude dr_mem_store_dir /mnt/c/src/myproject)
    b=$(DRAUGR_AGENT=codex  dr_mem_store_dir /mnt/c/src/myproject)
    [ "$a" != "$b" ]
    # Repo first, so that all about one project stays in one place.
    [ "$(dirname "$a")" = "$(dirname "$b")" ]
}

@test "mem store: moves a pre-0.2.0 store to the Claude Code directory" {
    export DRAUGR_MEM_STORE="$DR_TMP/oldstore"
    local old
    old="$DRAUGR_MEM_STORE/$(dr_mem_key_win /mnt/c/src/myproject)"
    mkdir -p "$old/memory"
    printf 'from before the split\n' > "$old/memory/a.md"
    printf 'repo:    /mnt/c/src/myproject\n' > "$old/.draugr-export"

    # Even with Codex selected, a migration keeps this context under claude/.
    DRAUGR_AGENT=codex dr_mem_store_migrate /mnt/c/src/myproject

    [ -f "$old/claude/memory/a.md" ]
    [ -f "$old/claude/.draugr-export" ]
    [ ! -e "$old/memory" ]
    [ ! -d "$old/codex" ]
}

@test "mem store: leaves an already migrated store in place" {
    export DRAUGR_MEM_STORE="$DR_TMP/oldstore"
    local old
    old="$DRAUGR_MEM_STORE/$(dr_mem_key_win /mnt/c/src/myproject)"
    mkdir -p "$old/memory"
    printf 'first\n' > "$old/memory/a.md"
    dr_mem_store_migrate /mnt/c/src/myproject

    # A later export writes memory/ under claude/. A second run of the migration
    # must not move it back up one level.
    printf 'second\n' > "$old/claude/memory/b.md"
    dr_mem_store_migrate /mnt/c/src/myproject
    [ -f "$old/claude/memory/b.md" ]
    [ ! -e "$old/memory" ]
}

@test "mem: finds the memory directory under the mound agent home" {
    run dr_mem_mound_dir /mnt/c/src/myproject
    [ "$output" = "/home/agent/.claude/projects/-c-src-myproject" ]
}

# --- the move ------------------------------------------------------------------

# A repo on a Windows drive, with a stand-in mound filesystem behind it. Prints
# the memory directory of the mound. The repo path goes into $REPO.
setup_mound() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    # Sets DR_MEMDIR and DR_MOCK_MOUND. A call in $(…) loses the export.
    dr_mound_memory_dir "$REPO"
    MEMDIR=$DR_MEMDIR
    export DR_MOCK_STATE=running
    mkdir -p "$(dirname "$MEMDIR")"
    return 0
}

@test "dr-mem export: succeeds when the mound has no memory" {
    setup_mound || skip "no writable Windows drive path"
    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing to export"* ]]
}

@test "dr-mem export: memory lands in the store under the host key" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'the build is cmake, not make\n' > "$MEMDIR/build.md"

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/build.md" ]
    grep -q "cmake" "$store/memory/build.md"
    # The marker lets a later import trust this, with no question.
    grep -qxF "repo:    $REPO" "$store/.draugr-export"
}

# The default staging root is %LOCALAPPDATA%\Draugr\stage. It can sit
# under C:\Users\<first last>, so sbx cp must accept spaces in the argument.
@test "dr-mem export: a staging root with a space in it still exports" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'the build is cmake, not make\n' > "$MEMDIR/build.md"
    # dr_make_win_repo exports DR_WIN_TMP from a subshell, so it never arrives
    # here. The parent of the repo is that same directory.
    DRAUGR_STAGE_ROOT="$(dirname "$REPO")/stage root"
    export DRAUGR_STAGE_ROOT

    run dr-mem export
    [ "$status" -eq 0 ]
    store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/build.md" ]
    grep -q "cmake" "$store/memory/build.md"
}

@test "dr-mem export: keeps the previous export" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'first\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    rm -f "$MEMDIR/a.md"
    printf 'second\n' > "$MEMDIR/b.md"
    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/b.md" ]
    [ ! -f "$store/memory/a.md" ]
    # One mv gets it back.
    [ -f "$store/memory.previous/a.md" ]
}

@test "dr-mem import: uses the mound project key" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'remember this\n' > "$store/memory/note.md"

    run dr-mem import --yes
    [ "$status" -eq 0 ]

    # The full purpose: written to -c-…, where the agent looks.
    [ -f "$MEMDIR/note.md" ]
    grep -q "remember this" "$MEMDIR/note.md"
}

@test "dr-mem import: warns that the agent can follow imported instructions" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'x\n' > "$store/memory/note.md"

    run dr-mem import --yes
    [[ "$output" == *"instructions"* ]]
}

@test "dr-mem import: asks before restoring a store without a local export marker" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'do something surprising\n' > "$store/memory/note.md"
    # No .draugr-export marker. This can belong to anybody.

    # With no terminal or --yes, dr_confirm refuses the import.
    run dr-mem import
    [ "$status" -ne 0 ]
    [ ! -f "$MEMDIR/note.md" ]
}

@test "dr-mem import: imports a local export without a prompt" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'mine\n' > "$MEMDIR/note.md"
    dr-mem export >/dev/null 2>&1
    rm -rf "$MEMDIR"

    # A local export marker lets the import proceed without a terminal or --yes.
    run dr-mem import
    [ "$status" -eq 0 ]
    [ -f "$MEMDIR/note.md" ]
}

@test "dr-mem import --if-empty: declines to overwrite what the agent wrote" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory" "$MEMDIR"
    printf 'the old copy\n' > "$store/memory/note.md"
    printf 'what the agent learned since\n' > "$MEMDIR/fresh.md"

    run dr-mem import --if-empty --yes
    [ "$status" -eq 0 ]
    # DRAUGR_MEM_SYNC=auto must preserve the newer file on startup.
    [ -f "$MEMDIR/fresh.md" ]
    [ ! -f "$MEMDIR/note.md" ]
}

# Make the store with dr-mem export. It writes the context and a marker
# that identifies the source. The automatic --if-empty path restores
# only context that this host exported.
@test "dr-mem import --if-empty: fills a mound that has nothing" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'restored\n' > "$MEMDIR/note.md"
    dr-mem export >/dev/null 2>&1
    rm -rf "$MEMDIR"

    run dr-mem import --if-empty --yes
    [ "$status" -eq 0 ]
    [ -f "$MEMDIR/note.md" ]
}

@test "dr-mem import --if-empty: skips a store without a local export marker" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'do something surprising\n' > "$store/memory/note.md"

    # Leave out the marker to model context from an archive. dr-up passes
    # --yes and --if-empty, so the automatic path must skip this context.
    run dr-mem import --if-empty --yes
    [ "$status" -eq 0 ]
    [ ! -f "$MEMDIR/note.md" ]
    [[ "$output" == *"not exported from this host"* ]]
}

@test "dr-mem import: imports another host's store on explicit request" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'read me first\n' > "$store/memory/note.md"

    # The automatic path skips the restore. An explicit import asks the user.
    run dr-mem import --yes
    [ "$status" -eq 0 ]
    [ -f "$MEMDIR/note.md" ]
    [[ "$output" == *"instructions"* ]]
}

@test "dr-mem diff: reports that the mound and store match" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'same\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    run dr-mem diff
    [ "$status" -eq 0 ]
    [[ "$output" == *"same memory"* ]]
}

@test "dr-mem diff: lists missing and changed files on both sides" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'shared\n' > "$MEMDIR/both.md"
    printf 'old\n'    > "$MEMDIR/changes.md"
    dr-mem export >/dev/null 2>&1

    printf 'new\n' > "$MEMDIR/changes.md"
    printf 'fresh\n' > "$MEMDIR/only-mound.md"
    store=$(dr_mem_store_dir "$REPO")
    printf 'stale\n' > "$store/memory/only-store.md"

    run dr-mem diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"only in mound: only-mound.md"* ]]
    [[ "$output" == *"only in store: only-store.md"* ]]
    [[ "$output" == *"changed:"*"changes.md"* ]]
    # Omit files with the same name and contents on both sides.
    [[ "$output" != *"both.md"* ]]
}

# --- the test that dr-rm depends on ------------------------------------------

@test "dr-mem check: accepts a mound with a complete export" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'a\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    run dr-mem check
    [ "$status" -eq 0 ]
}

@test "dr-mem check: reports unexported memory" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'never exported\n' > "$MEMDIR/a.md"

    run dr-mem check
    [ "$status" -eq 1 ]
}

@test "dr-mem check: accepts extra files in the store" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'a\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1
    store=$(dr_mem_store_dir "$REPO")
    printf 'extra\n' > "$store/memory/b.md"

    # Files that exist only in the store survive dr-rm.
    run dr-mem check
    [ "$status" -eq 0 ]
}

@test "dr-mem check: a changed file counts as unexported" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'before\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1
    printf 'after\n' > "$MEMDIR/a.md"

    run dr-mem check
    [ "$status" -eq 1 ]
}

@test "dr-rm: refuses while the mound holds unexported memory" {
    setup_mound || skip "no writable Windows drive path"
    # Make the commit check pass so dr-rm reaches the memory check.
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'unexported\n' > "$MEMDIR/a.md"

    run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"has unexported memory or conversations"* ]]
    [[ "$output" == *"dr-mem export"* ]]
}

@test "dr-rm: proceeds once the memory is in the store" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'exported\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    run dr-rm --yes
    [ "$status" -eq 0 ]
}

# --- DRAUGR_MEM_SYNC modes -------------------------

@test "mem sync manual: no automatic transfer, but dr-rm still refuses" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'unexported\n' > "$MEMDIR/a.md"

    DRAUGR_MEM_SYNC=manual run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"has unexported memory or conversations"* ]]
}

@test "mem sync off: dr-rm proceeds without a memory check" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'unexported\n' > "$MEMDIR/a.md"

    DRAUGR_MEM_SYNC=off run dr-rm --yes
    [ "$status" -eq 0 ]
}

# DR_MOCK_FAIL=exec stops the memory listing. dr-rm must preserve the
# mound because only its disk holds any unexported files.
# Previously, status 2 gave a warning and let removal proceed.
@test "dr-rm: keeps a mound if it cannot list its memory" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'unexported\n' > "$MEMDIR/a.md"

    DR_MOCK_FAIL=exec run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"check for unexported memory or conversations"* ]]
    [[ "$output" == *"--force"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
}

@test "dr-up --recreate: refuses to rebuild if it cannot list the memory" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    mkdir -p "$MEMDIR"
    printf 'unexported\n' > "$MEMDIR/a.md"

    DR_MOCK_FAIL=exec run dr-up --recreate --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"look for memory"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
    [ -z "$(grep '^create ' "$DR_MOCK_LOG" || true)" ]
}

@test "mem sync off: dr-status leaves the memory section out" {
    setup_mound || skip "no writable Windows drive path"
    DRAUGR_MEM_SYNC=off run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"nothing exported yet"* ]]
}

@test "mem sync manual: dr-status still reports it" {
    setup_mound || skip "no writable Windows drive path"
    DRAUGR_MEM_SYNC=manual run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing exported yet"* ]]
}

@test "mem sync auto: dr-up imports into an empty mound" {
    setup_mound || skip "no writable Windows drive path"
    # Make the store with dr-mem export so the automatic restore can use it.
    mkdir -p "$MEMDIR"
    printf 'restored\n' > "$MEMDIR/note.md"
    dr-mem export >/dev/null 2>&1
    rm -rf "$MEMDIR"

    DRAUGR_MEM_SYNC=auto run dr-up
    [ "$status" -eq 0 ]
    [ -f "$MEMDIR/note.md" ]
}

@test "mem sync off: dr-up imports nothing" {
    setup_mound || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'restored\n' > "$store/memory/note.md"

    DRAUGR_MEM_SYNC=off run dr-up
    [ "$status" -eq 0 ]
    [ ! -f "$MEMDIR/note.md" ]
}

# --- The sha256sum file list --------------------------

@test "dr-mem: ignores output without a file hash" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'real\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    # Ignore stdout lines outside the sha256sum format. An extra line
    # could make dr-rm refuse over a file that never existed.
    run dr-mem check
    [ "$status" -eq 0 ]
}

# --- Codex context ---------------------------------------------------------
#
# The store holds Markdown files from memories/ and SQLite session history
# in one tree. Make sure that pack, unpack, and list use the same paths.

setup_codex() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    export DRAUGR_AGENT=codex
    # dr_load_config reloads the adapter in normal command runs. Reload it
    # here after selecting Codex so the test uses its file paths.
    dr_agent_load
    dr_mound_codex_dir
    CODEXDIR=$DR_CODEXDIR
    export DR_MOCK_STATE=running
    mkdir -p "$CODEXDIR"
    return 0
}

# Include the files from a real CODEX_HOME that must stay behind.
seed_codex() {
    mkdir -p "$CODEXDIR/memories/rollout_summaries"
    printf 'the build is cmake\n'        > "$CODEXDIR/memories/MEMORY.md"
    printf 'summary\n'                   > "$CODEXDIR/memories/memory_summary.md"
    printf 'one session\n'               > "$CODEXDIR/memories/rollout_summaries/s1.md"
    printf 'threads\n'                   > "$CODEXDIR/state_5.sqlite"
    printf 'wal\n'                       > "$CODEXDIR/state_5.sqlite-wal"
    printf 'shm\n'                       > "$CODEXDIR/state_5.sqlite-shm"
    printf 'jobs\n'                      > "$CODEXDIR/memories_1.sqlite"
    printf 'noise\n'                     > "$CODEXDIR/logs_2.sqlite"
    printf 'yolo\n'                      > "$CODEXDIR/config.toml"
    printf 'id\n'                        > "$CODEXDIR/installation_id"
}

@test "codex: uses a path without the project key" {
    setup_codex || skip "no writable Windows drive path"
    run dr_agent_mem_dir "$REPO"
    # No key in it. That full mechanism belongs only to Claude Code.
    [ "$output" = "/home/agent/.codex/memories" ]
}

@test "codex export: copies Markdown and databases" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/memories/MEMORY.md" ]
    [ -f "$store/memory/memories/rollout_summaries/s1.md" ]
    [ -f "$store/memory/state_5.sqlite" ]
    [ -f "$store/memory/state_5.sqlite-wal" ]
    [ -f "$store/memory/memories_1.sqlite" ]
}

@test "codex export: logs, config and the shm file stay behind" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")
    # config.toml is the yolo-mode configuration of sbx. If it travels, an
    # import can overwrite it, and silently turn the approval prompts on again.
    [ ! -e "$store/memory/config.toml" ]
    [ ! -e "$store/memory/installation_id" ]
    # Diagnostics, 7 MB of them on a real machine.
    [ ! -e "$store/memory/logs_2.sqlite" ]
    # SQLite builds -shm again. An old one is worse than none.
    [ ! -e "$store/memory/state_5.sqlite-shm" ]
}

@test "codex export: exports session history without memory files" {
    setup_codex || skip "no writable Windows drive path"
    # Codex ran with memory disabled, so the mound has only the threads.
    printf 'threads\n' > "$CODEXDIR/state_5.sqlite"

    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" != *"nothing to export"* ]]
    store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/state_5.sqlite" ]
}

# Add the files dr_agent_mem_transcript_paths names, which seed_codex
# leaves out.
seed_codex_sessions() {
    mkdir -p "$CODEXDIR/sessions/2026" "$CODEXDIR/archived_sessions"
    printf 'a session\n'  > "$CODEXDIR/sessions/2026/s1.jsonl"
    printf 'an old one\n' > "$CODEXDIR/archived_sessions/s0.jsonl"
    printf 'index\n'      > "$CODEXDIR/session_index.jsonl"
    printf 'history\n'    > "$CODEXDIR/history.jsonl"
    printf 'threads\n'    > "$CODEXDIR/thread_history_1.sqlite"
    printf 'wal\n'        > "$CODEXDIR/thread_history_1.sqlite-wal"
}

# Earlier versions exported every Codex session even with
# DRAUGR_MEM_TRANSCRIPTS=off.
@test "codex export: DRAUGR_MEM_TRANSCRIPTS=off leaves the sessions behind" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    seed_codex_sessions

    DRAUGR_MEM_TRANSCRIPTS=off run dr-mem export
    [ "$status" -eq 0 ]
    store=$(dr_mem_store_dir "$REPO")

    # With off, Codex still exports its memory directories and databases.
    [ -f "$store/memory/memories/MEMORY.md" ]
    [ -f "$store/memory/state_5.sqlite" ]
    [ -f "$store/memory/memories_1.sqlite" ]

    # Every name dr_agent_mem_transcript_paths reports stays in the mound.
    [ ! -e "$store/memory/sessions" ]
    [ ! -e "$store/memory/archived_sessions" ]
    [ ! -e "$store/memory/session_index.jsonl" ]
    [ ! -e "$store/memory/history.jsonl" ]
    [ ! -e "$store/memory/thread_history_1.sqlite" ]
    [ ! -e "$store/memory/thread_history_1.sqlite-wal" ]
}

@test "codex export: newest and all export every session" {
    # Both values must export sessions. Otherwise a command that never
    # exports sessions can pass the previous test.
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    seed_codex_sessions
    store=$(dr_mem_store_dir "$REPO")

    for _mode in newest all; do
        rm -rf "$store"
        DRAUGR_MEM_TRANSCRIPTS=$_mode run dr-mem export
        [ "$status" -eq 0 ]
        [ -f "$store/memory/sessions/2026/s1.jsonl" ]
        [ -f "$store/memory/session_index.jsonl" ]
        [ -f "$store/memory/thread_history_1.sqlite" ]
    done
}

@test "codex export: rejects an invalid transcript value" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    DRAUGR_MEM_TRANSCRIPTS=none run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_MEM_TRANSCRIPTS"* ]]
    [[ "$output" == *"off, newest, or all"* ]]

    # Reject invalid values before staging files.
    store=$(dr_mem_store_dir "$REPO")
    [ ! -e "$store/memory/memories/MEMORY.md" ]
}

# Keep the dr-rm warning for sessions even when exports exclude them.
@test "codex: off still reports sessions as work to export" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex_sessions

    DRAUGR_MEM_TRANSCRIPTS=off run dr_agent_mem_present "$REPO"
    [ "$status" -eq 0 ]
}

@test "codex import: restores earlier exports in full even with off" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    seed_codex_sessions
    dr-mem export >/dev/null 2>&1
    rm -rf "$CODEXDIR/memories" "$CODEXDIR/sessions" "$CODEXDIR"/*.sqlite \
        "$CODEXDIR"/*.jsonl

    # Changing the export mode to off must not remove sessions from an
    # earlier export during import.
    DRAUGR_MEM_TRANSCRIPTS=off run dr-mem import
    [ "$status" -eq 0 ]
    [ -f "$CODEXDIR/memories/MEMORY.md" ]
    [ -f "$CODEXDIR/sessions/2026/s1.jsonl" ]
    [ -f "$CODEXDIR/thread_history_1.sqlite" ]
}

@test "codex export: skips the export from an empty CODEX_HOME" {
    setup_codex || skip "no writable Windows drive path"
    printf 'yolo\n' > "$CODEXDIR/config.toml"

    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing to export"* ]]
}

@test "codex import: everything lands back where Codex reads it" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    dr-mem export >/dev/null 2>&1
    rm -rf "$CODEXDIR/memories" "$CODEXDIR"/*.sqlite "$CODEXDIR"/*.sqlite-wal

    run dr-mem import
    [ "$status" -eq 0 ]
    [ -f "$CODEXDIR/memories/MEMORY.md" ]
    [ -f "$CODEXDIR/state_5.sqlite" ]
    grep -q cmake "$CODEXDIR/memories/MEMORY.md"
}

@test "codex import: a whole agent home is refused before transfer" {
    setup_codex || skip "no writable Windows drive path"
    printf 'yolo\n' > "$CODEXDIR/config.toml"

    # --source points to the full CODEX_HOME of somebody. `dr-mem import
    # --from-host` gives it exactly that.
    src="$DR_TMP/someone-elses-codex"
    mkdir -p "$src/memories"
    printf 'theirs\n'          > "$src/memories/MEMORY.md"
    printf 'approvals on\n'    > "$src/config.toml"

    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    [ ! -f "$CODEXDIR/memories/MEMORY.md" ]
    # Make sure that the import stopped before the upload.
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
    grep -q yolo "$CODEXDIR/config.toml"
}

@test "codex check: reports unexported session history" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    run dr-mem check
    [ "$status" -eq 1 ]

    dr-mem export >/dev/null 2>&1
    run dr-mem check
    [ "$status" -eq 0 ]
}

@test "codex: the store is separate from claude's for the same repo" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    dr-mem export >/dev/null 2>&1

    # None of that touches the part of Claude in the same repo.
    codex_store=$(dr_mem_store_dir "$REPO")
    claude_store=$(DRAUGR_AGENT=claude dr_mem_store_dir "$REPO")
    [ "$codex_store" != "$claude_store" ]
    [ -f "$codex_store/memory/memories/MEMORY.md" ]
    [ ! -e "$claude_store/memory" ]
}

# Exercise the two results that block a copy. Other Codex export tests
# cover the case where the agent is idle.
@test "dr_agent_mem_quiesce: reports a running Codex process" {
    setup_codex || skip "no writable Windows drive path"
    export DR_MOCK_AGENT_RUNNING=codex
    run dr_agent_mem_quiesce
    [ "$status" -eq 1 ]
}

@test "dr_agent_mem_quiesce: reports unknown state if pgrep fails" {
    # pgrep exits 1 if it finds no match and 2 or 3 if it fails.
    # A probe failure must prevent a copy of live SQLite files.
    setup_codex || skip "no writable Windows drive path"
    export DR_MOCK_PGREP_BROKEN=1
    run dr_agent_mem_quiesce
    [ "$status" -eq 2 ]
}


# --- Diagnostics for a blocked transfer -----------------------------------
#
# Both failure results stop a transfer. Make sure that the message names
# the cause that the probe found.
@test "dr-mem export: reports an active agent and how to stop it" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    export DR_MOCK_AGENT_RUNNING=codex

    run dr-mem export
    # Exit code 3 tells dr-go to retry the export after stopping the agent.
    [ "$status" -eq 3 ]
    # The diagnosis of the module itself survives.
    [[ "$output" == *"Codex is running in"* ]]
    # A running Codex process proves that the mound answered. The message
    # must keep the reason from the adapter.
    [[ "$output" != *"Is the mound running?"* ]] || return 1
    # If Codex kept running after detach, the user needs to stop the mound.
    [[ "$output" == *"dr-stop && dr-mem export"* ]]
    [[ "$output" != *"Leave the agent"* ]] || return 1
    # A refusal publishes nothing.
    [ ! -e "$(dr_mem_store_dir "$REPO")/memory" ]
}

# When the silent probe fails, make sure that dr-mem prints the original
# sbx startup error. The prior message blamed the agent's file layout.
@test "dr-mem export: reports the original sbx error when the mound fails to answer" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    export DR_MOCK_FAIL=exec

    run dr-mem export
    [ "$status" -eq 1 ]
    [[ "$output" == *"did not answer"* ]]
    # Keep the original error from sbx.
    [[ "$output" == *"sbx: mock sbx: exec failed"* ]]
    [[ "$output" != *"could not locate the agent's context"* ]] || return 1

    # check returns 2 if it cannot tell whether a removal would lose context.
    run dr-mem check
    [ "$status" -eq 2 ]
}

# Here the mound replies with a layout that Draugr cannot transfer.
# Make sure that the message names the unsupported layout.
@test "dr-mem export: reports an unsupported context layout" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    export DRAUGR_ENV=CODEX_SQLITE_HOME=/home/agent/separate

    run dr-mem export
    [ "$status" -eq 1 ]
    [[ "$output" == *"separate CODEX_SQLITE_HOME"* ]]
    [[ "$output" == *"could not locate the agent's context"* ]]
    [[ "$output" != *"did not answer"* ]] || return 1
}

# Missing config.toml and a failed sbx call once both returned 1. The
# latter could make the adapter use the default layout. Fail only the
# configuration probe after the first two probes succeed.
@test "dr_agent_mem_init: returns 2 if the configuration probe fails" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    export DR_MOCK_FAIL_AT='grep -q sqlite_home'

    run dr_agent_mem_init
    [ "$status" -eq 2 ]
    [[ "$output" == *"could not inspect Codex configuration"* ]]
}

@test "dr-mem export: suggests checking the mound if the probe fails" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex
    export DR_MOCK_PGREP_BROKEN=1

    run dr-mem export
    # Return 1 so dr-go skips the retry when the cause is unknown.
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not tell whether Codex is running"* ]]
    # Here the hint is right: nothing answered, so the mound is what to look at.
    [[ "$output" == *"Is the mound running?"* ]]
    [ ! -e "$(dr_mem_store_dir "$REPO")/memory" ]
}

@test "dr_agent_mem_pack: returns 1 for an active agent and 2 if the probe fails" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    # The stage path is never used: both runs stop at the first probe.
    export DR_MOCK_AGENT_RUNNING=codex
    run dr_agent_mem_pack "$REPO" /tmp/h2-pack-stage
    [ "$status" -eq 1 ]

    unset DR_MOCK_AGENT_RUNNING
    export DR_MOCK_PGREP_BROKEN=1
    run dr_agent_mem_pack "$REPO" /tmp/h2-pack-stage
    [ "$status" -eq 2 ]
}

@test "dr_agent_mem_pack: returns 2 if a copy step fails to answer" {
    setup_codex || skip "no writable Windows drive path"
    seed_codex

    # Keep the agent idle and fail the copy step. The mock matches the
    # full argument list, and every call includes the state script.
    # A broad 'mkdir -p' filter could stop the earlier hash probe and
    # leave the staging call untested.
    export DR_MOCK_FAIL_AT='sha256sum'      # in the script, so the FIRST call
    run dr_agent_mem_pack "$REPO" /tmp/h2-pack-stage
    [ "$status" -eq 2 ]

    export DR_MOCK_FAIL_AT='rm -rf "$1"'    # the staging call, and only it
    run dr_agent_mem_pack "$REPO" /tmp/h2-pack-stage
    [ "$status" -eq 2 ]
}

@test "dr-mem import: a running agent is reported as in use" {
    setup_codex || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'remember this\n' > "$store/memory/note.md"
    export DR_MOCK_AGENT_RUNNING=codex

    run dr-mem import --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"in use"* ]]
}

@test "dr-mem import: reports unknown state if the import probe fails" {
    setup_codex || skip "no writable Windows drive path"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store/memory"
    printf 'remember this\n' > "$store/memory/note.md"
    export DR_MOCK_PGREP_BROKEN=1

    run dr-mem import --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-mem: Draugr could not determine"* ]]
    # The unknown-state message can contain the words "in use".
    # Match the diagnostic from dr_die to distinguish it from a definite
    # finding that the agent is active.
    [[ "$output" != *"dr-mem: the agent's context is in use"* ]] || return 1
}

# The Claude Code adapter returns 2 if /proc is missing. The fixture
# cannot hide /proc, so read both adapters to check status propagation.
@test "the agent adapters preserve the status from a failed probe" {
    cd "$DR_ROOT" || return 1
    run grep -n -E 'dr_agent_mem_(quiesce|import_ready)[^|]*\|\| return 1' \
        lib/agents/claude.sh lib/agents/codex.sh
    # grep says 1 for "no match", and that is the pass.
    [ "$status" -eq 1 ]
    [ -z "$output" ]

    # Make sure that the Claude Code pack function returns the probe's status.
    for _f in lib/agents/claude.sh lib/agents/codex.sh; do
        grep -q 'return "\$rc"' "$_f" || return 1
    done
}
# --- the first dr-up of a project that never had a session ------------------

@test "dr-mem import --if-empty: succeeds when the store is absent" {
    setup_mound || skip "no writable Windows drive path"
    # DRAUGR_MEM_SYNC=auto calls this on the first dr-up. A new project
    # has no prior export and needs no warning.
    run dr-mem import --if-empty --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *"failed"* ]]
    [[ "$output" != *"no memory at"* ]]
}

@test "dr-mem import: reports an absent store on explicit request" {
    setup_mound || skip "no writable Windows drive path"
    run dr-mem import --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"no memory at"* ]]
}

@test "dr-up: starts a new project without a memory warning" {
    setup_mound || skip "no writable Windows drive path"
    DRAUGR_MEM_SYNC=auto run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" != *"automatic memory import failed"* ]]
}

# --- Conversation transcripts ----------------------------------------------
#
# A transcript records what was said. --continue reads the newest one.
# Claude Code keeps transcripts next to the memory directory. In this
# fixture the parent of $MEMDIR represents that project directory.

# Give the transcript a fixed time so the test can identify the newest.
# Each extra file for a session goes in that session's directory.
make_transcript() {
    local uuid=$1 epoch=$2 proj
    proj=$(dirname "$MEMDIR")
    mkdir -p "$proj"
    printf '{"session":"%s"}\n' "$uuid" > "$proj/$uuid.jsonl"
    touch -d "@$epoch" "$proj/$uuid.jsonl"
}

make_sidecar() {
    local uuid=$1 proj
    proj=$(dirname "$MEMDIR")
    mkdir -p "$proj/$uuid/tool-results"
    printf 'a tool result\n' > "$proj/$uuid/tool-results/r1.txt"
}

# Use a separate process to hold the transcript open. If the test
# shell opens it, the probe inherits that handle and finds its own copy.
hold_transcript_open() {
    local uuid=$1 proj
    proj=$(dirname "$MEMDIR")
    rm -f "$DR_TMP/holding"
    # Keep the file open until the test removes the marker. A fixed delay
    # can expire while dr-mem waits and let the export proceed. Limit the
    # loop in case cleanup fails.
    setsid sh -c "exec 9>>\"$proj/$uuid.jsonl\"; : > \"$DR_TMP/holding\"
        i=0
        while [ -f \"$DR_TMP/holding\" ] && [ \$i -lt 300 ]; do
            sleep 1; i=\$((i + 1))
        done" >/dev/null 2>&1 &
    HOLDER=$!
    local i=0
    while [ ! -f "$DR_TMP/holding" ] && [ "$i" -lt 100 ]; do i=$((i + 1)); sleep 0.05; done
    [ -f "$DR_TMP/holding" ]
}

release_transcript() {
    [ -n "${HOLDER:-}" ] || return 0
    # Remove the marker first, so the holder stops even if the kill misses.
    rm -f "$DR_TMP/holding"
    pkill -P "$HOLDER" 2>/dev/null || :
    kill "$HOLDER" 2>/dev/null || :
    HOLDER=
}

@test "dr-mem export: newest exports the latest transcript and its extra files" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'learned\n' > "$MEMDIR/a.md"
    make_transcript old 1700000000
    make_transcript new 1800000000
    make_sidecar new

    DRAUGR_MEM_TRANSCRIPTS=newest run dr-mem export
    [ "$status" -eq 0 ]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/a.md" ]
    [ -f "$store/memory/transcripts/new.jsonl" ]
    [ -f "$store/memory/transcripts/new/tool-results/r1.txt" ]
    # Leave the older transcript behind because --continue reads the latest.
    [ ! -e "$store/memory/transcripts/old.jsonl" ]
}

@test "dr-mem export: off exports memory without transcripts" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'learned\n' > "$MEMDIR/a.md"
    make_transcript new 1800000000

    DRAUGR_MEM_TRANSCRIPTS=off run dr-mem export
    [ "$status" -eq 0 ]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/a.md" ]
    [ ! -e "$store/memory/transcripts" ]
}

@test "dr-mem export: all exports every transcript" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    make_transcript old 1700000000
    make_transcript new 1800000000

    DRAUGR_MEM_TRANSCRIPTS=all run dr-mem export
    [ "$status" -eq 0 ]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/transcripts/old.jsonl" ]
    [ -f "$store/memory/transcripts/new.jsonl" ]
}

@test "dr-mem export: reports the transcript path and the command to delete it" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    make_transcript new 1800000000

    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" == *"Conversation files on this host"* ]]
    [[ "$output" == *"To delete these conversation files, run"* ]]
    [[ "$output" == *"rm -rf"*"transcripts"* ]]
}

@test "dr-mem export: with no transcript it says nothing about deleting one" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'learned\n' > "$MEMDIR/a.md"

    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" != *"To delete these conversation files, run"* ]]
}

@test "dr-mem check: reports an unexported transcript" {
    setup_mound || skip "no writable Windows drive path"
    # The mound holds a transcript only. Recreating it could once discard
    # the conversation because the empty memory directory passed the check.
    make_transcript new 1800000000

    run dr-mem check
    [ "$status" -eq 1 ]
}

@test "dr-up --recreate: refuses while the conversation is not exported" {
    setup_mound || skip "no writable Windows drive path"
    dr_mound_answers
    make_transcript new 1800000000

    run dr-up --recreate --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"did not export"* ]]
}

@test "dr-up --recreate --force: rebuilds with an unexported transcript" {
    setup_mound || skip "no writable Windows drive path"
    make_transcript new 1800000000

    run dr-up --recreate --force --yes
    [ "$status" -eq 0 ]
}

@test "dr-mem import: restores the saved transcript and keeps new sessions" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'learned\n' > "$MEMDIR/a.md"
    make_transcript exported 1800000000
    dr-mem export >/dev/null 2>&1

    # Remove the old context and create a newer session absent from the store.
    rm -rf "$MEMDIR"
    rm -f "$(dirname "$MEMDIR")/exported.jsonl"
    make_transcript mound-only 1810000000

    run dr-mem import --yes
    [ "$status" -eq 0 ]
    [ -f "$MEMDIR/a.md" ]
    [ -f "$(dirname "$MEMDIR")/exported.jsonl" ]
    # Keep the session whose UUID is absent from the store.
    [ -f "$(dirname "$MEMDIR")/mound-only.jsonl" ]
}

@test "dr-mem export: a writer holding the transcript stops the export" {
    setup_mound || skip "no writable Windows drive path"
    command -v setsid >/dev/null 2>&1 || skip "no setsid"
    mkdir -p "$MEMDIR"
    printf 'first\n' > "$MEMDIR/a.md"
    make_transcript live 1800000000
    dr-mem export >/dev/null 2>&1

    # Now the agent writes again, and the export must not copy a growing file.
    printf 'second\n' > "$MEMDIR/a.md"
    hold_transcript_open live || { release_transcript; skip "could not hold the file open"; }
    run dr-mem export
    release_transcript
    [ "$status" -ne 0 ]
    [[ "$output" == *"Export stopped"* ]]
    # A failed export leaves the complete copy in the store.
    local store; store=$(dr_mem_store_dir "$REPO")
    [ "$(cat "$store/memory/a.md")" = first ]
}

@test "dr_agent_mem_quiesce: quiet with nothing holding the conversation" {
    setup_mound || skip "no writable Windows drive path"
    make_transcript new 1800000000
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_mem_quiesce "$REPO"
    [ "$status" -eq 0 ]
}

@test "dr_agent_mem_quiesce: reports an active process with the transcript open" {
    setup_mound || skip "no writable Windows drive path"
    command -v setsid >/dev/null 2>&1 || skip "no setsid"
    make_transcript new 1800000000
    DRAUGR_AGENT=claude dr_agent_load
    hold_transcript_open new || { release_transcript; skip "could not hold the file open"; }
    run dr_agent_mem_quiesce "$REPO"
    release_transcript
    [ "$status" -eq 1 ]
}

@test "dr-mem export: rejects a memory entry named transcripts before packing" {
    setup_mound || skip "no writable Windows drive path"
    # The packed tree puts the memory at the root and the conversation in
    # transcripts/. A memory file of that name makes the tree ambiguous,
    # and unpack reads it as a conversation.
    mkdir -p "$MEMDIR/transcripts"
    printf 'not a conversation\n' > "$MEMDIR/transcripts/x.md"

    run dr-mem export
    [ "$status" -ne 0 ]
}

@test "dr-mem: rejects an unknown DRAUGR_MEM_TRANSCRIPTS value" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'learned\n' > "$MEMDIR/a.md"

    DRAUGR_MEM_TRANSCRIPTS=newst run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_MEM_TRANSCRIPTS"* ]]
}

@test "agents: an agent that moves nothing names no conversation on the host" {
    DRAUGR_AGENT=nosuchagent dr_agent_load
    run dr_agent_mem_transcript_paths
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "agents: codex names its sessions, so the delete line can reach them" {
    DRAUGR_AGENT=codex dr_agent_load
    run dr_agent_mem_transcript_paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"sessions"* ]]
    [[ "$output" == *"session_index.jsonl"* ]]
}

@test "dr_agent_mem_present: finds context if only a transcript exists" {
    setup_mound || skip "no writable Windows drive path"
    # dr-mem diff discards the result. Test the adapter's contract here:
    # a transcript alone supplies context to export.
    make_transcript new 1800000000
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_mem_present "$REPO"
    [ "$status" -eq 0 ]
}

@test "dr_agent_mem_present: an empty project directory is nothing to export" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$(dirname "$MEMDIR")"
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_mem_present "$REPO"
    [ "$status" -eq 1 ]
}

# --- Incomplete or unsafe copies --------------------------------------------
#
# In tests with sbx 0.53, sbx cp could stop copying at a link and exit 0.
# Exercise the checks before copying and before replacing the store.

@test "dr-mem export: a link in the memory is refused before anything moves" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'real\n' > "$MEMDIR/a.md"
    ln -s a.md "$MEMDIR/b.md"

    run dr-mem export
    [ "$status" -ne 0 ]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ ! -e "$store/memory" ]
}

@test "dr-mem export: a link in the conversation is refused too" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'real\n' > "$MEMDIR/a.md"
    make_transcript new 1800000000
    make_sidecar new
    ln -s r1.txt "$(dirname "$MEMDIR")/new/tool-results/r2.txt"

    run dr-mem export
    [ "$status" -ne 0 ]
}

@test "dr-mem export: rejects an unlisted symbolic link after transfer" {
    # The agent can replace find in the mound. The host must inspect the
    # copy that it receives. list_local uses -type f, so hash comparison
    # alone misses a symbolic link.
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'real\n' > "$MEMDIR/a.md"
    printf 'also\n' > "$MEMDIR/b.md"

    DR_MOCK_CP_PLANT=extra.md run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"contains an unsafe entry"* ]]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ ! -e "$store/memory" ]
    [ ! -e "$store/memory.incoming" ]
}

@test "dr-mem export: accepts a complete copy of regular files" {
    # The other half: a guard that refuses a normal export protects nothing.
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'real\n' > "$MEMDIR/a.md"
    mkdir -p "$MEMDIR/sub"
    printf 'deep\n' > "$MEMDIR/sub/c.md"

    run dr-mem export
    [ "$status" -eq 0 ]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ -f "$store/memory/a.md" ]
    [ -f "$store/memory/sub/c.md" ]
}

@test "dr-mem export: an incomplete copy out leaves the store as it was" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'first\n' > "$MEMDIR/a.md"
    printf 'also\n'  > "$MEMDIR/b.md"
    dr-mem export >/dev/null 2>&1

    # The mound now holds more, and the copy out loses one file on the way.
    printf 'second\n' > "$MEMDIR/a.md"
    DR_MOCK_CP_TRUNCATE=b.md run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"is incomplete"* ]]
    local store; store=$(dr_mem_store_dir "$REPO")
    # Keep the complete copy at the active store path.
    [ "$(cat "$store/memory/a.md")" = first ]
    [ -f "$store/memory/b.md" ]
    [ ! -e "$store/memory.incoming" ]
}

# --- Agent processes -------------------------------------------------------
#
# Between turns an agent can have no transcript open. Find a running
# Claude Code process by its executable path, measured in the mound as
# ~/.local/share/claude/versions/<version>. The probe derives that directory
# from the project path so the test cannot match the developer's agent.

# Wait until /proc/<pid>/exe points inside the same directory that the
# probe uses. The old test waited for a marker before exec. The probe
# could then see /bin/sh and miss the agent. In CI, the two detection
# tests failed from 0.8.0 to 0.10.0, while the decoy test passed.
_await_agent_exe() {
    local dir=$1 i=0 d t
    while [ "$i" -lt 200 ]; do
        for d in /proc/[0-9]*; do
            t=$(readlink "$d/exe" 2>/dev/null) || continue
            case "$t" in "$dir"/*) return 0 ;; esac
        done
        i=$((i + 1)); sleep 0.05
    done
    return 1
}

# Report one line about why the stand-in failed to start. CI prints skip
# reasons from TAP. Job logs on this repository require admin rights,
# and the API gives only a status.
_standin_why() {
    local f=$1 out rc=0 n=0 d t
    if [ ! -e "$f" ]; then
        printf 'nothing was created at %s' "$f"
        return 0
    fi
    # Run the stand-in directly. This shows errors such as a missing loader,
    # a noexec mount, or a program that refuses to run under a different name.
    out=$("$f" -c : 2>&1) || rc=$?
    for d in /proc/[0-9]*; do
        t=$(readlink "$d/exe" 2>/dev/null) || continue
        case "$t" in *9.9.9*) n=$((n + 1)) ;; esac
    done
    printf 'exists x=%s rc=%s%s proc=%s' \
        "$(if [ -x "$f" ]; then printf yes; else printf no; fi)" \
        "$rc" \
        "$(if [ -n "$out" ]; then printf ' [%s]' "$out"; fi)" \
        "$n"
}

# Copy the shell to the agent path and make it executable. Recent Ubuntu
# releases use a shared uutils binary for /bin/sleep. It selects the command
# from argv[0] and rejects a different name with this error.
#
# Security violation: Requested utility `9.9` does not match executable name
#
# This caused CI to skip three tests from 0.8.0 onward. Hosts with classic
# coreutils passed. The shell runs under the new name. The final : prevents
# the shell from replacing itself with the command that the test runs.
run_fake_agent() {
    local dir=$DR_MOCK_MOUND/home/agent/.local/share/claude/versions
    mkdir -p "$dir"
    cp /bin/sh "$dir/9.9.9" 2>/dev/null || :
    chmod +x "$dir/9.9.9" 2>/dev/null || :
    : > "$DR_TMP/fakes-running"
    setsid sh -c "exec \"$dir/9.9.9\" -c 'i=0
        while [ -f \"$DR_TMP/fakes-running\" ] && [ \$i -lt 300 ]; do
            sleep 1; i=\$((i + 1))
        done
        :'" >/dev/null 2>&1 &
    FAKE_AGENT=$!
    _await_agent_exe "$dir" || {
        DR_STANDIN_WHY=$(_standin_why "$dir/9.9.9")
        return 1
    }
}

# Put the same binary outside the agent directory as a decoy.
run_decoy() {
    local dir=$DR_TMP/elsewhere
    mkdir -p "$dir"
    cp /bin/sh "$dir/9.9.9" 2>/dev/null || :
    chmod +x "$dir/9.9.9" 2>/dev/null || :
    : > "$DR_TMP/fakes-running"
    setsid sh -c "exec \"$dir/9.9.9\" -c 'i=0
        while [ -f \"$DR_TMP/fakes-running\" ] && [ \$i -lt 300 ]; do
            sleep 1; i=\$((i + 1))
        done
        :'" >/dev/null 2>&1 &
    DECOY=$!
    _await_agent_exe "$dir" || {
        DR_STANDIN_WHY=$(_standin_why "$dir/9.9.9")
        return 1
    }
}

stop_fakes() {
    # Remove the marker first, so a fake stops even if the kill misses it.
    rm -f "$DR_TMP/fakes-running"
    for p in ${FAKE_AGENT:-} ${DECOY:-}; do
        pkill -P "$p" 2>/dev/null || :
        kill "$p" 2>/dev/null || :
    done
    # Match only processes in this test's mound. With bats -j 8, an
    # unscoped pattern let one test kill another's agent before its probe
    # ran. The decoy test already used a scoped match.
    # An empty DR_MOCK_MOUND would match paths outside this test again.
    if [ -n "${DR_MOCK_MOUND:-}" ]; then
        pkill -f "$DR_MOCK_MOUND/home/agent/.local/share/claude/versions/9.9.9" 2>/dev/null || :
    fi
    pkill -f "$DR_TMP/elsewhere/9.9.9" 2>/dev/null || :
    FAKE_AGENT=; DECOY=
}

@test "dr_agent_mem_quiesce: reports a running agent without open transcripts" {
    setup_mound || skip "no writable Windows drive path"
    command -v setsid >/dev/null 2>&1 || skip "no setsid"
    make_transcript new 1800000000
    DRAUGR_AGENT=claude dr_agent_load
    run_fake_agent || { stop_fakes; skip "could not start the stand-in: ${DR_STANDIN_WHY:-no reason recorded}"; }
    run dr_agent_mem_quiesce "$REPO"
    stop_fakes
    [ "$status" -eq 1 ]
}

@test "dr_agent_mem_quiesce: ignores a binary with the same name in another directory" {
    setup_mound || skip "no writable Windows drive path"
    command -v setsid >/dev/null 2>&1 || skip "no setsid"
    make_transcript new 1800000000
    DRAUGR_AGENT=claude dr_agent_load
    run_decoy || { stop_fakes; skip "could not start the stand-in: ${DR_STANDIN_WHY:-no reason recorded}"; }
    run dr_agent_mem_quiesce "$REPO"
    stop_fakes
    [ "$status" -eq 0 ]
}

@test "dr-mem export: refuses while the agent runs, and keeps the old store" {
    setup_mound || skip "no writable Windows drive path"
    command -v setsid >/dev/null 2>&1 || skip "no setsid"
    mkdir -p "$MEMDIR"
    printf 'first\n' > "$MEMDIR/a.md"
    dr-mem export >/dev/null 2>&1

    printf 'second\n' > "$MEMDIR/a.md"
    run_fake_agent || { stop_fakes; skip "could not start the stand-in: ${DR_STANDIN_WHY:-no reason recorded}"; }
    run dr-mem export
    stop_fakes
    [ "$status" -ne 0 ]
    [[ "$output" == *"Export stopped"* ]]
    local store; store=$(dr_mem_store_dir "$REPO")
    [ "$(cat "$store/memory/a.md")" = first ]
}

# --- Host limits and destination paths --------------------------------------
#
# The export uses the shared receive checks. These tests cover the
# file limit and the destination. Export the variables so the command
# that run starts can read them.

@test "dr-mem export: more than DRAUGR_INCOMING_MAX_FILES leaves the store alone" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'one\n' > "$MEMDIR/a.md"
    printf 'two\n' > "$MEMDIR/b.md"
    export DRAUGR_INCOMING_MAX_FILES=1
    run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_INCOMING_MAX_FILES is 1"* ]]
    store=$(dr_mem_store_dir "$REPO")
    [ ! -e "$store/memory" ]
}

# A link in the repository's store directory could send the export
# outside the store while the receipt still names the original path.
@test "dr-mem export: rejects a link in the destination path" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'the build is cmake\n' > "$MEMDIR/build.md"
    store=$(dr_mem_store_dir "$REPO")
    mkdir -p "$store" "$DR_TMP/outside"
    ln -s "$DR_TMP/outside" "$store/memory"

    run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"the memory store path is unsafe"* ]]
    # Preserve the link and leave its target empty.
    [ -z "$(ls -A "$DR_TMP/outside")" ]
    [ -L "$store/memory" ]
}

# A link at the store root can pass a comparison that resolves the root
# and destination together. Test that case with an ordinary child path.
@test "dr-mem export: rejects a link at the store root" {
    setup_mound || skip "no writable Windows drive path"
    mkdir -p "$MEMDIR"
    printf 'the build is cmake\n' > "$MEMDIR/build.md"
    mkdir -p "$DR_TMP/realstore"
    ln -s "$DR_TMP/realstore" "$DR_TMP/storelink"
    export DRAUGR_MEM_STORE="$DR_TMP/storelink"

    run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"the memory store path is unsafe"* ]]
}

@test "mem sync auto: dr-up skips agents with unsupported memory layouts" {
    # Skip automatic imports for unsupported agents so real failures remain
    # visible.
    run grep -nE 'DRAUGR_MEM_SYNC. = auto.*dr_agent_mem_supported' "$DR_ROOT/bin/dr-up"
    [ "$status" -eq 0 ] || {
        printf 'dr-up imports memory without asking whether the agent has a layout\n' >&2
        return 1
    }
}

@test "mem sync: the error lists only supported layouts" {
    # dr-mem must list only the agents whose memory layouts it supports.
    run grep -nE 'Known layouts:.*dr_agent_mem_known' "$DR_ROOT/bin/dr-mem"
    [ "$status" -eq 0 ] || {
        printf 'dr-mem lists every module as a known layout\n' >&2
        return 1
    }
}


# SSH can disconnect before the agent closes its files. Give it time to exit
# before refusing the export.

@test "quiesce wait: returns immediately when the agent is idle" {
    DR_MEM_QUIESCE_WAIT=5
    dr_agent_mem_quiesce() { return 0; }
    local start end
    start=$(date +%s)
    run dr_agent_mem_quiesce_wait /repo
    end=$(date +%s)
    [ "$status" -eq 0 ]
    [ $((end - start)) -lt 2 ]
}

@test "quiesce wait: repeats the probe while a writer is active" {
    # Answer 1 twice, then 0, as a closing agent does.
    DR_MEM_QUIESCE_WAIT=5
    printf '0\n' > "$DR_TMP/calls"
    dr_agent_mem_quiesce() {
        local n; n=$(cat "$DR_TMP/calls"); n=$((n + 1)); printf '%s\n' "$n" > "$DR_TMP/calls"
        [ "$n" -ge 3 ]
    }
    run dr_agent_mem_quiesce_wait /repo
    [ "$status" -eq 0 ]
    [ "$(cat "$DR_TMP/calls")" -ge 3 ]
}

@test "quiesce wait: refuses the transfer if the agent stays busy" {
    # Limit the wait for an agent that stays busy.
    DR_MEM_QUIESCE_WAIT=2
    dr_agent_mem_quiesce() { return 1; }
    run dr_agent_mem_quiesce_wait /repo
    [ "$status" -eq 1 ]
}

@test "quiesce wait: stops immediately if the probe fails" {
    # Status 2 means the probe failed. Return it immediately.
    DR_MEM_QUIESCE_WAIT=5
    printf '0\n' > "$DR_TMP/calls"
    dr_agent_mem_quiesce() {
        local n; n=$(cat "$DR_TMP/calls"); n=$((n + 1)); printf '%s\n' "$n" > "$DR_TMP/calls"
        return 2
    }
    run dr_agent_mem_quiesce_wait /repo
    [ "$status" -eq 2 ]
    [ "$(cat "$DR_TMP/calls")" = 1 ]
}

@test "quiesce wait: all agents wait for writers before export" {
    # Test every adapter with memory support. Each needs to wait for the
    # agent to exit.
    local module
    for module in claude codex hermes-local antigravity; do
        grep -q 'dr_agent_mem_quiesce_wait' "$DR_ROOT/lib/agents/$module.sh" || {
            printf '%s does not wait\n' "$module" >&2
            return 1
        }
    done
}

# --- Antigravity conversations ---------------------------------------------
#
# Antigravity keeps conversations, credentials and local configuration in
# the same store. Only conversation data and project records belong in the
# transfer. Pack, unpack and list must agree.
# Start at ~/.gemini to include project records alongside the store. A
# resumed conversation reports an invalid project without its record.

setup_agy() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    export DRAUGR_AGENT=antigravity
    # dr_load_config reloads the adapter in a normal command run. Reload it
    # here after selecting Antigravity, so the test uses its file paths.
    dr_agent_load
    dr_mound_agy_dir
    GEMDIR=$DR_GEMINIDIR
    AGYDIR=$DR_AGYDIR
    export DR_MOCK_STATE=running
    mkdir -p "$AGYDIR"
    return 0
}

# Reproduce the files from an interactive session, including files that must
# stay in the mound.
seed_agy() {
    mkdir -p "$AGYDIR/conversations" "$AGYDIR/cache" "$AGYDIR/media_cas/cas" \
             "$AGYDIR/implicit" "$AGYDIR/log" "$AGYDIR/presence" \
             "$AGYDIR/plugin_data/simple-english" "$AGYDIR/mcp/mcp-gateway" \
             "$GEMDIR/config/projects" "$GEMDIR/config/plugins/simple-english"
    printf 'first\n'  > "$AGYDIR/conversations/bb204a0a.db"
    printf 'wal\n'    > "$AGYDIR/conversations/bb204a0a.db-wal"
    printf 'second\n' > "$AGYDIR/conversations/b7554acc.db"
    printf 'index\n'  > "$AGYDIR/conversation_summaries.db"
    printf 'iwal\n'   > "$AGYDIR/conversation_summaries.db-wal"
    printf 'ishm\n'   > "$AGYDIR/conversation_summaries.db-shm"
    printf '{"/c/Code/x":"b7554acc"}\n' > "$AGYDIR/cache/last_conversations.json"
    printf '{"conversations":{"bb204a0a":{"Preview":"hello there"}}}\n' \
                      > "$AGYDIR/cache/conversation_metadata.json"
    printf '["bb204a0a","b7554acc"]\n' > "$AGYDIR/cache/agent_view_working_set.json"
    printf 'onboarded\n' > "$AGYDIR/cache/onboarding.json"
    printf 'default-cli-project' > "$AGYDIR/cache/default_project_id.txt"
    printf 'image\n'  > "$AGYDIR/media_cas/cas/abc123"
    printf 'token\n'  > "$AGYDIR/antigravity-oauth-token-unified"
    : > "$AGYDIR/antigravity-oauth-token-unified-session"
    printf 'id\n'     > "$AGYDIR/installation_id"
    printf 'steps\n'  > "$AGYDIR/jetski_state.pbtxt"
    printf '{}\n'     > "$AGYDIR/settings.json"
    printf 'blob\n'   > "$AGYDIR/implicit/aa82ebce.pb"
    printf 'noise\n'  > "$AGYDIR/log/cli.log"
    printf 'state\n'  > "$AGYDIR/plugin_data/simple-english/state.json"
    printf 'tools\n'  > "$AGYDIR/mcp/mcp-gateway/mcp-find.json"
    : > "$AGYDIR/presence/bb204a0a.lock"
    # Project records and plugins sit alongside the store.
    printf '{"id":"default-cli-project","name":"CLI Project"}\n' \
                      > "$GEMDIR/config/projects/default-cli-project.json"
    printf '{"plugins":{"swarm":{"enabled":true}}}\n' > "$GEMDIR/config/config.json"
    printf 'gateway\n' > "$GEMDIR/config/mcp_config.json"
    printf 'skill\n'   > "$GEMDIR/config/plugins/simple-english/SKILL.md"
}

@test "antigravity: the memory path is the conversations directory" {
    setup_agy || skip "no writable Windows drive path"
    run dr_agent_mem_dir "$REPO"
    # All projects share one store. No project key is necessary.
    [ "$output" = "/home/agent/.gemini/antigravity-cli/conversations" ]
}

@test "antigravity export: copies the conversations, the index and the media" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")/memory
    [ -f "$store/antigravity-cli/conversations/bb204a0a.db" ]
    [ -f "$store/antigravity-cli/conversations/bb204a0a.db-wal" ]
    [ -f "$store/antigravity-cli/conversations/b7554acc.db" ]
    [ -f "$store/antigravity-cli/conversation_summaries.db" ]
    [ -f "$store/antigravity-cli/conversation_summaries.db-wal" ]
    [ -f "$store/antigravity-cli/media_cas/cas/abc123" ]
}

@test "antigravity export: copies each project record" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem export
    [ "$status" -eq 0 ]

    # Without this record, agy reports "project ... is no longer valid" when
    # it resumes the conversation. It does not recreate the file.
    store=$(dr_mem_store_dir "$REPO")/memory
    [ -f "$store/config/projects/default-cli-project.json" ]
    grep -q default-cli-project "$store/config/projects/default-cli-project.json"
}

# The file system supplies the project names. Splitting on spaces once
# turned a single record into two paths and stopped the export.
@test "antigravity export: preserves spaces in project file names" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    printf '{"id":"two words"}\n' > "$GEMDIR/config/projects/two words.json"

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")/memory
    [ -f "$store/config/projects/two words.json" ]
    # Require the ordinary record too so an empty selection fails.
    [ -f "$store/config/projects/default-cli-project.json" ]
}

@test "antigravity export: treats pattern characters in file names literally" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    # Use a[xy]b.json because the pattern matches the decoy but cannot match
    # its own literal name. A pattern like a*b.json can still match itself
    # after a second expansion.
    printf '{"id":"bracket"}\n' > "$GEMDIR/config/projects/a[xy]b.json"
    printf '{"id":"decoy"}\n'   > "$GEMDIR/config/projects/axb.json"

    run dr-mem export
    [ "$status" -eq 0 ]

    # Require the literal file name. A second expansion replaces it with the
    # decoy.
    store=$(dr_mem_store_dir "$REPO")/memory
    [ -f "$store/config/projects/a[xy]b.json" ]
    grep -q bracket "$store/config/projects/a[xy]b.json"

    # Require the decoy and ordinary record too so an empty selection fails.
    [ -f "$store/config/projects/axb.json" ]
    [ -f "$store/config/projects/default-cli-project.json" ]
}

# Earlier tests for links covered the record itself but missed its parent
# directories. A link in either directory can redirect the transfer.
@test "antigravity export: rejects a link to the project directory" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    mkdir -p "$DR_TMP/elsewhere"
    printf '{"id":"planted"}\n' > "$DR_TMP/elsewhere/planted.json"
    rm -rf "$GEMDIR/config/projects"
    ln -s "$DR_TMP/elsewhere" "$GEMDIR/config/projects"

    run dr-mem export
    [ "$status" -ne 0 ]

    store=$(dr_mem_store_dir "$REPO")/memory
    [ ! -e "$store/config/projects/planted.json" ]
}

@test "antigravity export: rejects a link at config" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    mkdir -p "$DR_TMP/elsewhere2/projects"
    printf '{"id":"planted"}\n' > "$DR_TMP/elsewhere2/projects/planted.json"
    rm -rf "$GEMDIR/config"
    ln -s "$DR_TMP/elsewhere2" "$GEMDIR/config"

    run dr-mem export
    [ "$status" -ne 0 ]
}

# Test the destination too. mkdir -p and cp can follow existing links.
@test "antigravity import: rejects a link at the destination config directory" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1

    mkdir -p "$DR_TMP/outside"
    rm -rf "$GEMDIR/config"
    ln -s "$DR_TMP/outside" "$GEMDIR/config"

    run dr-mem import --yes
    [ "$status" -ne 0 ]
    [ ! -e "$DR_TMP/outside/projects/default-cli-project.json" ]
}

# An empty export can let dr-mem check report success and dr-rm delete
# conversations without warning. Reject off for Antigravity.
@test "antigravity export: rejects DRAUGR_MEM_TRANSCRIPTS=off" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    DRAUGR_MEM_TRANSCRIPTS=off run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"Antigravity does not support DRAUGR_MEM_TRANSCRIPTS=off"* ]]
    # Tell the user how to stop automatic transfers.
    [[ "$output" == *"DRAUGR_MEM_SYNC=manual"* ]]

    # Make sure that no conversations left the mound. Earlier versions
    # exported every conversation even with off.
    store=$(dr_mem_store_dir "$REPO")/memory
    [ ! -e "$store/antigravity-cli/conversations/bb204a0a.db" ]
}

@test "antigravity import: rejects DRAUGR_MEM_TRANSCRIPTS=off" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1
    rm -rf "$AGYDIR/conversations"

    DRAUGR_MEM_TRANSCRIPTS=off run dr-mem import --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"Antigravity does not support DRAUGR_MEM_TRANSCRIPTS=off"* ]]
    [ ! -e "$AGYDIR/conversations/bb204a0a.db" ]
}

@test "antigravity export: newest and all are both accepted" {
    # Accept both supported values. Rejecting newest breaks the default
    # configuration.
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    store=$(dr_mem_store_dir "$REPO")/memory

    for _mode in newest all; do
        rm -rf "$(dr_mem_store_dir "$REPO")"
        DRAUGR_MEM_TRANSCRIPTS=$_mode run dr-mem export
        [ "$status" -eq 0 ]
        [ -f "$store/antigravity-cli/conversations/bb204a0a.db" ]
        [ -f "$store/config/projects/default-cli-project.json" ]
    done
}

@test "antigravity export: rejects an invalid transcript value" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    DRAUGR_MEM_TRANSCRIPTS=some run dr-mem export
    [ "$status" -ne 0 ]
    [[ "$output" == *"use newest or all"* ]]
}

# An invalid value must not suppress the dr-rm warning for unexported
# conversations.
@test "antigravity: invalid values preserve the warning about unexported work" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    DRAUGR_MEM_TRANSCRIPTS=off run dr_agent_mem_present "$REPO"
    [ "$status" -eq 0 ]
}

@test "antigravity export: carries what --continue and Agent View read" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem export
    [ "$status" -eq 0 ]

    # last_conversations.json maps a directory to the conversation that
    # --continue resumes. conversation_metadata.json holds the cached
    # summaries, previews included, so it is conversation content.
    store=$(dr_mem_store_dir "$REPO")/memory
    [ -f "$store/antigravity-cli/cache/last_conversations.json" ]
    grep -q b7554acc "$store/antigravity-cli/cache/last_conversations.json"
    [ -f "$store/antigravity-cli/cache/conversation_metadata.json" ]
    grep -q "hello there" "$store/antigravity-cli/cache/conversation_metadata.json"
    [ -f "$store/antigravity-cli/cache/agent_view_working_set.json" ]
}

@test "antigravity export: the sign-in and this mound's own files stay behind" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem export
    [ "$status" -eq 0 ]

    store=$(dr_mem_store_dir "$REPO")/memory
    # dr-up transfers sign-in files separately during a rebuild.
    [ ! -e "$store/antigravity-cli/antigravity-oauth-token-unified" ]
    [ ! -e "$store/antigravity-cli/antigravity-oauth-token-unified-session" ]
    # This installation and its own choices.
    [ ! -e "$store/antigravity-cli/installation_id" ]
    [ ! -e "$store/antigravity-cli/jetski_state.pbtxt" ]
    [ ! -e "$store/antigravity-cli/settings.json" ]
    [ ! -e "$store/antigravity-cli/cache/onboarding.json" ]
    # Each conversation stores its project ID. The default project belongs
    # to the mound.
    [ ! -e "$store/antigravity-cli/cache/default_project_id.txt" ]
    # The encrypted file belongs to this installation. A second conversation
    # added no file.
    [ ! -e "$store/antigravity-cli/implicit/aa82ebce.pb" ]
    # Diagnostics, runtime state, and what the plugins and the gateway wrote.
    [ ! -e "$store/antigravity-cli/log/cli.log" ]
    [ ! -e "$store/antigravity-cli/presence/bb204a0a.lock" ]
    [ ! -e "$store/antigravity-cli/plugin_data/simple-english/state.json" ]
    [ ! -e "$store/antigravity-cli/mcp/mcp-gateway/mcp-find.json" ]
    # SQLite rebuilds the -shm file. Do not copy a stale index.
    [ ! -e "$store/antigravity-cli/conversation_summaries.db-shm" ]
}

@test "antigravity export: the plugins and the mound's configuration stay behind" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem export
    [ "$status" -eq 0 ]

    # Only project records travel from config/. An import must preserve the
    # plugins that dr-plugin installs when you attach.
    store=$(dr_mem_store_dir "$REPO")/memory
    [ ! -e "$store/config/plugins/simple-english/SKILL.md" ]
    [ ! -e "$store/config/config.json" ]
    [ ! -e "$store/config/mcp_config.json" ]
}

@test "antigravity export: skips the export from a store with no conversations" {
    setup_agy || skip "no writable Windows drive path"
    # A signed-in mound that has never been used.
    printf 'token\n' > "$AGYDIR/antigravity-oauth-token-unified"
    printf '{}\n'    > "$AGYDIR/settings.json"

    run dr-mem export
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing to export"* ]]
}

@test "antigravity import: restores files to the paths that agy reads" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1
    rm -rf "$AGYDIR/conversations" "$AGYDIR/media_cas" \
           "$AGYDIR/conversation_summaries.db" \
           "$AGYDIR/cache/last_conversations.json" \
           "$GEMDIR/config/projects"

    run dr-mem import
    [ "$status" -eq 0 ]
    [ -f "$AGYDIR/conversations/bb204a0a.db" ]
    [ -f "$AGYDIR/conversation_summaries.db" ]
    [ -f "$AGYDIR/media_cas/cas/abc123" ]
    grep -q b7554acc "$AGYDIR/cache/last_conversations.json"
    # A resumed conversation needs the project record.
    [ -f "$GEMDIR/config/projects/default-cli-project.json" ]
}

@test "antigravity import: preserves a project created after the export" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1

    # Preserve a project that /fork created after the export. Replacing the
    # whole directory can delete it.
    printf '{"id":"forked","name":"Forked"}\n' \
        > "$GEMDIR/config/projects/forked.json"

    run dr-mem import --yes
    [ "$status" -eq 0 ]
    [ -f "$GEMDIR/config/projects/forked.json" ]
    grep -q Forked "$GEMDIR/config/projects/forked.json"
    [ -f "$GEMDIR/config/projects/default-cli-project.json" ]
}

@test "antigravity import: the mound keeps its sign-in and its settings" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1
    printf 'newer\n' > "$AGYDIR/settings.json"

    run dr-mem import
    [ "$status" -eq 0 ]
    grep -q token "$AGYDIR/antigravity-oauth-token-unified"
    grep -q newer "$AGYDIR/settings.json"
    grep -q swarm "$GEMDIR/config/config.json"
}

@test "antigravity import: removes the old write-ahead log" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1

    # Add an old log to the mound that the export lacks. An import must
    # remove it before SQLite opens the restored index.
    store=$(dr_mem_store_dir "$REPO")/memory
    rm -f "$store/antigravity-cli/conversation_summaries.db-wal"
    printf 'stale\n' > "$AGYDIR/conversation_summaries.db-wal"
    printf 'stale\n' > "$AGYDIR/conversation_summaries.db-shm"

    run dr-mem import --yes
    [ "$status" -eq 0 ]
    [ ! -e "$AGYDIR/conversation_summaries.db-wal" ]
    [ ! -e "$AGYDIR/conversation_summaries.db-shm" ]
}

@test "antigravity import: rejects a complete store before transfer" {
    setup_agy || skip "no writable Windows drive path"
    printf '{}\n' > "$AGYDIR/settings.json"

    # Point --source at a complete store that includes credentials.
    src="$DR_TMP/someone-elses-agy"
    mkdir -p "$src/conversations"
    printf 'theirs\n' > "$src/conversations/cc99.db"
    printf 'token\n'  > "$src/antigravity-oauth-token-unified"

    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    # Require the specific error. A raw store lacks the antigravity-cli/
    # prefix. Without the guard, the import still fails with "nothing to
    # import", so the exit code alone proves too little.
    [[ "$output" == *"cannot import an entire Antigravity store"* ]]
    [ ! -e "$AGYDIR/conversations/cc99.db" ]
    # Make sure the import stopped before the upload.
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

@test "antigravity import: rejects an export that includes credentials" {
    setup_agy || skip "no writable Windows drive path"

    # Test the export layout too. In a copy of .gemini, credentials sit one
    # level down in antigravity-cli/.
    src="$DR_TMP/packed-with-signin"
    mkdir -p "$src/antigravity-cli/conversations"
    printf 'theirs\n' > "$src/antigravity-cli/conversations/cc99.db"
    printf 'token\n'  > "$src/antigravity-cli/antigravity-oauth-token-unified"

    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot import an entire Antigravity store"* ]]
    [ ! -e "$AGYDIR/conversations/cc99.db" ]
}

@test "antigravity check: reports unexported conversations" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    run dr-mem check
    [ "$status" -eq 1 ]

    dr-mem export >/dev/null 2>&1
    run dr-mem check
    [ "$status" -eq 0 ]
}

@test "antigravity: the transcript list names every conversation file it copies" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy
    dr-mem export >/dev/null 2>&1
    store=$(dr_mem_store_dir "$REPO")/memory

    # Every exported file under antigravity-cli contains conversation data.
    # Make sure that the transcript patterns cover all of them.
    local file path covered
    while IFS= read -r file; do
        case "$file" in config/*) continue ;; esac
        covered=
        while IFS= read -r path; do
            case "$file" in "$path"|"$path"/*) covered=1 ;; esac
        done < <(dr_agent_mem_transcript_paths)
        [ -n "$covered" ] || {
            printf 'exported but not named as a transcript: %s\n' "$file" >&2
            return 1
        }
    done < <(cd "$store" && find . -type f -printf '%P\n')
}

@test "antigravity: the reports name a directory that holds every file" {
    setup_agy || skip "no writable Windows drive path"
    seed_agy

    # The count includes project records outside the store. Report the
    # directory that contains both.
    run dr-mem status
    [ "$status" -eq 0 ]
    [[ "$output" == *"/home/agent/.gemini"* ]]
    [[ "$output" != *"file(s)  /home/agent/.gemini/antigravity-cli"* ]]

    dr-mem export >/dev/null 2>&1
    run dr-mem import --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"into /home/agent/.gemini"* ]]
    [[ "$output" != *"into /home/agent/.gemini/antigravity-cli"* ]]
}

@test "antigravity: a project record is not called a transcript" {
    setup_agy || skip "no writable Windows drive path"
    # A project record holds a name and ID. Treating it as a transcript can
    # prompt users to delete it and invalidate their conversations.
    run dr_agent_mem_transcript_paths
    [ "$status" -eq 0 ]
    [[ "$output" != *config/projects* ]]
    [[ "$output" == *antigravity-cli/conversations* ]]
}

@test "dr_agent_mem_quiesce: reports a running Antigravity process" {
    setup_agy || skip "no writable Windows drive path"
    # The shared CLI server runs as agy too, so one name covers both.
    export DR_MOCK_AGENT_RUNNING=agy
    run dr_agent_mem_quiesce
    [ "$status" -eq 1 ]
}
