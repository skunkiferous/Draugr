#!/usr/bin/env bats
# Test the files that Codex needs to restore context.
load helper

setup() {
    dr_test_setup
    dr_load_common
    # Skip if no writable /mnt/<letter>/ path exists. These tests need
    # that path for the repository fixture.
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO" || return 1
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex DR_MOCK_STATE=running
    export DRAUGR_MEM_STORE="$DR_TMP/store"
    dr_agent_load
    dr_mound_codex_dir
    CODEXDIR=$DR_CODEXDIR
    mkdir -p "$CODEXDIR"
}

teardown() { dr_test_teardown; }

# Inspect the upload so the test catches credentials that reach staging.
@test "codex import: keeps credentials out of staging and upload" {
    src="$DR_TMP/source"
    mkdir -p "$src/memories"
    printf 'approved context\n' > "$src/memories/MEMORY.md"
    printf 'host-only-marker\n' > "$src/auth.json"
    printf 'host-only-marker\n' > "$src/config.toml"
    export DR_MOCK_CP_CAPTURE="$DR_TMP/transferred"
    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_MOCK_CP_CAPTURE" ]
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

# Reject a symbolic link to an unrelated host file before upload.
@test "codex import: rejects a linked memory file before upload" {
    src="$DR_TMP/source"
    mkdir -p "$src/memories"
    printf 'ordinary memory\n' > "$src/memories/safe.md"
    printf 'outside\n' > "$DR_TMP/private"
    ln -s "$DR_TMP/private" "$src/memories/MEMORY.md"
    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

# Transcripts are useful even if the agent never generated memory.
@test "codex export: exports transcripts and the newer memory store" {
    mkdir -p "$CODEXDIR/sessions/a" "$CODEXDIR/archived_sessions" "$CODEXDIR/memories_v2"
    printf 'conversation\n' > "$CODEXDIR/sessions/a/rollout.jsonl"
    printf 'archived\n' > "$CODEXDIR/archived_sessions/old.jsonl"
    printf 'new memory\n' > "$CODEXDIR/memories_v2/MEMORY.md"
    run dr-mem export
    [ "$status" -eq 0 ]
    store=$(dr_mem_store_dir "$REPO")
    grep -q conversation "$store/memory/sessions/a/rollout.jsonl"
    grep -q archived "$store/memory/archived_sessions/old.jsonl"
    grep -q 'new memory' "$store/memory/memories_v2/MEMORY.md"
}

# Keep the last complete export if the new copy is incomplete.
@test "codex export: an active writer preserves the previous store" {
    mkdir -p "$CODEXDIR/memories"
    printf 'before\n' > "$CODEXDIR/memories/MEMORY.md"
    printf 'database\n' > "$CODEXDIR/state_5.sqlite"
    dr-mem export
    store=$(dr_mem_store_dir "$REPO")
    export DR_MOCK_AGENT_RUNNING=codex
    printf 'after\n' > "$CODEXDIR/memories/MEMORY.md"
    run dr-mem export
    [ "$status" -ne 0 ]
    grep -q before "$store/memory/memories/MEMORY.md"
    [ -f "$store/memory/state_5.sqlite" ]
}

# Replacing a database that a live agent owns can corrupt the session.
@test "codex import: rejects an active writer before upload" {
    src="$DR_TMP/source"
    mkdir -p "$src"
    printf 'database\n' > "$src/state_5.sqlite"
    export DR_MOCK_AGENT_RUNNING=codex
    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

# Use the installed agent when checking what a removal would lose.
@test "agent switch: checks use the context of the installed agent" {
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    printf 'Claude context\n' > "$DR_MEMDIR/MEMORY.md"
    export DR_MOCK_AGENT=claude
    run dr-mem check
    [ "$status" -eq 1 ]
    run dr-mem export
    [ "$status" -eq 0 ]
    old_store=$(DRAUGR_AGENT=claude dr_mem_store_dir "$REPO")
    grep -q 'Claude context' "$old_store/memory/MEMORY.md"
}

# The current Codex CLI stores the transcript in a separate database.
@test "codex paginated history: transcript database survives a round trip" {
    printf 'native transcript\n' > "$CODEXDIR/thread_history_1.sqlite"
    run dr-mem export
    [ "$status" -eq 0 ]
    store=$(dr_mem_store_dir "$REPO")
    grep -q 'native transcript' "$store/memory/thread_history_1.sqlite"
    rm "$CODEXDIR/thread_history_1.sqlite"
    run dr-mem import
    [ "$status" -eq 0 ]
    grep -q 'native transcript' "$CODEXDIR/thread_history_1.sqlite"
}

# Preserve configuration values when removing resume --last.
@test "codex resume: drops plain resume --last on a new mound" {
    dr_agent_session_prepare "$REPO" resume --last -m test-model -c 'model_reasoning_effort="high"'
    [ "$DR_AGENT_SESSION_DROPPED" = 'resume --last' ]
    [ "${DR_AGENT_SESSION_ARGS[0]}" = -m ]
    [ "${DR_AGENT_SESSION_ARGS[3]}" = 'model_reasoning_effort="high"' ]
}

# Let Codex handle explicit session selection and unknown options.
@test "codex resume: explicit sessions and changed scope are preserved" {
    for selection in thread-id --all --include-non-interactive; do
        dr_agent_session_prepare "$REPO" resume --last "$selection"
        [ "${DR_AGENT_SESSION_ARGS[0]}" = resume ] || return 1
        [ -z "$DR_AGENT_SESSION_DROPPED" ] || return 1
    done
}

# If Draugr finds only the database, it cannot tell whether there is a session.
@test "codex resume: keeps the resume request if the probe cannot find the session state" {
    printf 'metadata\n' > "$CODEXDIR/state_5.sqlite"
    dr_agent_session_prepare "$REPO" resume --last
    [ "${DR_AGENT_SESSION_ARGS[0]}" = resume ]
    export DR_MOCK_FAIL=exec
    dr_agent_session_prepare "$REPO" resume --last
    [ "${DR_AGENT_SESSION_ARGS[0]}" = resume ]
}

# Use SQLite with committed rows in the write-ahead log. A check for
# file names alone can miss lost rows or a stale shared-memory index.
@test "codex sqlite: committed WAL rows survive export and import" {
    python3 - "$CODEXDIR" <<'PY'
import pathlib, shutil, sqlite3, sys
root = pathlib.Path(sys.argv[1])
db = sqlite3.connect(root / 'work.sqlite')
db.execute('PRAGMA journal_mode=WAL')
db.execute('PRAGMA wal_autocheckpoint=0')
db.execute('CREATE TABLE proof(value TEXT)')
db.execute("INSERT INTO proof VALUES ('committed row')")
db.commit()
for suffix in ('', '-wal'):
    shutil.copyfile(str(root / 'work.sqlite') + suffix,
                    str(root / 'state_5.sqlite') + suffix)
db.close()
PY
    dr-mem export
    rm "$CODEXDIR/state_5.sqlite" "$CODEXDIR/state_5.sqlite-wal"
    printf 'stale index\n' > "$CODEXDIR/state_5.sqlite-shm"
    dr-mem import
    python3 - "$CODEXDIR/state_5.sqlite" <<'PY'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    assert db.execute('PRAGMA integrity_check').fetchone() == ('ok',)
    assert db.execute('SELECT value FROM proof').fetchone() == ('committed row',)
PY
}

# Use the selected Codex library for package skills and enable choices.
@test "codex plugins: switches and removal apply without replacing native config" {
    export DRAUGR_PLUGIN_STORE="$REPO/plugins"
    seed="$DRAUGR_PLUGIN_STORE/codex/seed"
    mkdir -p "$seed/marketplaces/parity/packages/marker/1/skills/visible"
    printf '%s\n' '{"format":1,"marketplaces":{"parity":"example/marketplace"},"plugins":[{"id":"marker@parity","name":"marker","marketplace":"parity","version":"1","enabled":true}]}' > "$seed/library.json"
    printf '%s\n' '---' 'name: visible' 'description: A fixture.' '---' > "$seed/marketplaces/parity/packages/marker/1/skills/visible/SKILL.md"
    run dr-plugin skills
    [ "$status" -eq 0 ]
    [[ "$output" == *'visible marker@parity 1'* ]]
    dr-plugin disable marker@parity
    run dr_agent_launch_args
    [ "${lines[0]}" = -c ]
    [[ "$output" == *'plugins."marker@parity".enabled=false'* ]]
    dr-plugin enable marker@parity
    dr-plugin remove marker@parity
    run dr_agent_launch_args
    [ "${lines[0]}" = -c ]
    [[ "$output" == *'plugins."marker@parity".enabled=false'* ]]
    [ ! -d "$DRAUGR_PLUGIN_STORE/codex/.lock" ]
}

# --- Verify host-owned library staging ---------------------------------------
#
# A previous build wrote library.json, library.json.next, and marketplace
# catalogs in the build mound's workspace. A link at library.json.next
# could redirect the host's jq output. Test the write location and whether
# the checks reject a link at that path.

# Create a library with one package. The enable, disable, and remove
# commands can update it without a build mound.
codex_library() {
    export DRAUGR_PLUGIN_STORE="$REPO/plugins"
    seed="$DRAUGR_PLUGIN_STORE/codex/seed"
    mkdir -p "$seed/marketplaces/parity/packages/marker/1"
    printf 'package byte\n' > "$seed/marketplaces/parity/packages/marker/1/file.txt"
    printf '%s\n' '{"format":1,"marketplaces":{"parity":"example/marketplace"},"plugins":[{"id":"marker@parity","name":"marker","marketplace":"parity","version":"1","enabled":true}]}' \
        > "$seed/library.json"
}

@test "codex plugins: rejects a link in the library before a host write" {
    codex_library
    printf 'original\n' > "$DR_TMP/victim"
    # Put a link at the temporary file path. cp -a keeps the link
    # in the staging tree, so the command must stop before it writes.
    ln -s "$DR_TMP/victim" "$seed/library.json.next" 2>/dev/null \
        || skip "this drive does not take a symlink"

    run dr-plugin disable marker@parity
    [ "$status" -ne 0 ]
    [[ "$output" == *"link"* ]]
    [ "$(cat "$DR_TMP/victim")" = original ]
    # Keep the published library as it was.
    [ -f "$seed/library.json" ]
}

@test "codex plugins: builds the library outside the mound workspace" {
    codex_library
    printf 'original\n' > "$DR_TMP/victim"
    build="$DRAUGR_PLUGIN_STORE/codex/.build"
    mkdir -p "$build/seed"
    # Put a link where the host used to write its temporary file.
    # Pass --force because the workspace already exists.
    ln -s "$DR_TMP/victim" "$build/seed/library.json.next" 2>/dev/null \
        || skip "this drive does not take a symlink"

    run dr-plugin disable marker@parity --force
    [ "$status" -eq 0 ]
    [ "$(cat "$DR_TMP/victim")" = original ]
    # Read the enable choice from the published library.
    [ ! -e "$build" ]
    [ -f "$seed/library.json" ]
    run jq -r '.plugins[0].enabled' "$seed/library.json"
    [ "$output" = false ]
}

# The next two tests read the source to check the publish path.
# The final check only rejects a package that changed after export
# if a live build mound supplies it. Other tests run the initial
# library check and the check immediately after each package export.
@test "codex plugins: uses the mound workspace only for the build handoff" {
    local f="$DR_ROOT/lib/plugins/codex.sh"
    # The host can create the workspace, pass it to sbx, and remove it.
    # Flag any other use that could write inside a mound-controlled path.
    run bash -c "grep -vE '^[[:space:]]*#' '$f' | grep '_cp_build' \
        | grep -vE 'mkdir -p|rm -rf|dr_path_win|for d in|local _cp_seed'"
    [ -z "$output" ]
}

@test "codex plugins: stops the build mound before checking the library" {
    local f="$DR_ROOT/lib/plugins/codex.sh" body stop judge
    body=$(sed -n '/^_dr_cp_commit() {/,/^}/p' "$f")
    stop=$(printf '%s\n' "$body" | grep -n '_dr_cp_stop_mound' | head -1 | cut -d: -f1)
    judge=$(printf '%s\n' "$body" | grep -n 'dr_incoming_validate_tree' | head -1 | cut -d: -f1)
    [ -n "$stop" ] && [ -n "$judge" ]
    # Stop the build mound before checking the tree so it cannot change the contents.
    [ "$stop" -lt "$judge" ]
}

# Read the mound state and agent from the current sbx JSON response.
@test "sbx array listing: reads the mound state and agent from the sbx array" {
    export DR_MOCK_JSON='[{"name":"draugr-testrepo","agent":"codex","status":"running","workspaces":["C:\\Code\\testrepo"]}]'
    [ "$(dr_sandbox_state draugr-testrepo)" = running ]
    [ "$(dr_sandbox_agent draugr-testrepo)" = codex ]
    run dr_sbx_json "notice before JSON
$DR_MOCK_JSON
notice after JSON"
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | jq -r '.sandboxes[0].name')" = draugr-testrepo ]
}

# Reject spaces in the database root name before shell word splitting.
@test "codex import: rejects a database name with spaces" {
    src="$DR_TMP/source"
    mkdir -p "$src"
    printf 'private-marker\n' > "$src/private-note"
    printf 'database\n' > "$src/state_5.sqlite"
    printf 'extra\n' > "$src/.sqlite"
    printf 'crafted\n' > "$src/state_5.sqlite private-note .sqlite"
    export DR_MOCK_CP_CAPTURE="$DR_TMP/transferred"
    run dr-mem import --yes --source "$src"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_MOCK_CP_CAPTURE" ]
}

# Run the generated shell command with a stand-in for the agent.
# Read what it receives to catch lost values or changed quoting.
@test "codex provider: the attach shell delivers native arguments literally" {
    dr_sbx() { printf 'sbx version 0.53.0\n'; }
    DRAUGR_MODEL='fixture;$(touch injected)'
    DRAUGR_MODEL_URL=http://127.0.0.1:18761/v1
    DRAUGR_ENV='PARITY_ENV=visible'
    export PROOF="$DR_TMP/argv"
    codex() { printf '%s\n' "$PARITY_ENV" "$@" > "$PROOF"; }
    export -f codex
    dr_attach_rc codex resume --last -c 'model_reasoning_effort="xhigh"' > "$DR_TMP/rc"
    bash -c 'source "$1"; eval "$PROMPT_COMMAND"' bash "$DR_TMP/rc"
    grep -qx 'visible' "$PROOF"
    grep -qx 'model_provider="draugr-local"' "$PROOF"
    grep -qx 'model_providers.draugr-local.base_url="http://127.0.0.1:18761/v1"' "$PROOF"
    grep -qx 'model_providers.draugr-local.requires_openai_auth=false' "$PROOF"
    grep -qxF 'model="fixture;$(touch injected)"' "$PROOF"
    [ ! -e injected ]
}

# Reject sbx versions that can switch to the cloud provider.
@test "codex provider: rejects versions with the cloud fallback bug" {
    dr_sbx() { printf 'sbx version 0.37.1\n'; }
    run dr_agent_model_args http://local model
    [ "$status" -ne 0 ]
    [[ "$output" == *'require sbx 0.53'* ]]
}

# Skip the automatic import if the command cannot inspect its target.
@test "codex import: --if-empty stops if the target probe fails" {
    # Use a link so the context listing fails while home discovery
    # succeeds. The old --if-empty test discarded that failure status.
    mkdir -p "$CODEXDIR/memories" "$DR_TMP/source/memories"
    ln -s "$DR_TMP/private" "$CODEXDIR/memories/unsafe"
    printf 'incoming\n' > "$DR_TMP/source/memories/safe.md"
    run dr-mem import --if-empty --yes --source "$DR_TMP/source"
    [ "$status" -ne 0 ]
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

# Select only project context before uploading files.
@test "codex curated source: uploads only the selected context" {
    src="$DR_TMP/source"
    mkdir -p "$src/memories" "$src/foreign-project"
    printf 'selected\n' > "$src/memories/MEMORY.md"
    printf 'foreign-marker\n' > "$src/foreign-project/notes.md"
    export DR_MOCK_CP_CAPTURE="$DR_TMP/transferred"
    run dr-mem import --yes --source "$src"
    [ "$status" -eq 0 ]
    grep -q selected "$CODEXDIR/memories/MEMORY.md"
    run grep -R foreign-marker "$DR_MOCK_CP_CAPTURE"
    [ "$status" -eq 1 ]
}

# Preserve the Codex provider and memory setting during import.
@test "codex context: preserves the target memory setting and provider" {
    src="$DR_TMP/source"
    mkdir -p "$src/memories"
    printf 'selected\n' > "$src/memories/MEMORY.md"
    printf 'model_provider="sandboxd"\n[features]\nmemories=false\n' > "$CODEXDIR/config.toml"
    cp "$CODEXDIR/config.toml" "$DR_TMP/config-before"
    dr-mem import --yes --source "$src"
    cmp "$DR_TMP/config-before" "$CODEXDIR/config.toml"
}

# Return unknown if the database location prevents a loss check.
@test "codex context: reports unknown if the database home differs" {
    export DRAUGR_ENV=CODEX_SQLITE_HOME=/home/agent/separate
    run dr-mem check
    [ "$status" -eq 2 ]
    [[ "$output" == *'separate CODEX_SQLITE_HOME'* ]]
}

# An idle mound can contain a link to another mounted directory.
@test "codex context: replaces target links and preserves the files they point to" {
    src="$DR_TMP/source"
    mkdir -p "$src"
    printf 'restored\n' > "$src/state_5.sqlite"
    printf 'unrelated\n' > "$DR_TMP/unrelated"
    ln -s "$DR_TMP/unrelated" "$CODEXDIR/state_5.sqlite"
    dr-mem import --yes --source "$src"
    grep -qx unrelated "$DR_TMP/unrelated"
    [ ! -L "$CODEXDIR/state_5.sqlite" ]
    grep -qx restored "$CODEXDIR/state_5.sqlite"
}

# A quoted TOML key can also move the database outside the supported layout.
@test "codex layout: rejects a quoted SQLite setting" {
    for key in sqlite_home '"sqlite_home"' "'sqlite_home'"; do
        printf '%s="/home/agent/custom"\n' "$key" > "$CODEXDIR/config.toml"
        run dr-mem check
        [ "$status" -eq 2 ] || return 1
    done
}

# Apply the database layout check to the configured Codex arguments.
@test "codex layout: rejects SQLite arguments in the configuration" {
    export DRAUGR_AGENT_ARGS_CODEX='-c sqlite_home="/home/agent/custom"'
    run dr-mem check
    [ "$status" -eq 2 ]
    [[ "$output" == *'sqlite_home in Codex arguments'* ]]
}

# Keep a grep failure distinct from an absent override.
@test "codex layout: reports unknown if the configuration probe fails" {
    mkdir "$CODEXDIR/config.toml"
    run dr-mem check
    [ "$status" -eq 2 ]
    [[ "$output" == *'could not inspect Codex configuration'* ]]
}

# Keep context from unrelated projects and credentials out of the scan.
@test "codex host status: leaves the full host home out of the scan and import" {
    mkdir -p "$HOME/.codex/memories"
    printf 'private\n' > "$HOME/.codex/auth.json"
    run dr_agent_mem_host_dir "$REPO"
    [ "$status" -eq 1 ]
    run dr-mem import --from-host --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *'dr-mem import --source'* ]]
    ! grep -q '^cp ' "$DR_MOCK_LOG" || return 1
}

# Test init and adopt with the v3 mixins that current built-in
# agents use. Make sure that install access and runtime access stay separate.
@test "sbx v3 kits: init and adopt preserve runtime network permissions" {
    export DR_MOCK_VERSION=0.53.0 DR_MOCK_NAME=draugr-testrepo
    dr-init --force
    kit="$REPO/.draugr/kit"
    grep -q '^schemaVersion: "3"' "$kit/spec.yaml"
    export DR_MOCK_ADHOC=opened.example.com
    run dr-kit adopt --yes
    [ "$status" -eq 0 ]
    run dr_kit_allow_list "$kit"
    [ "$output" = opened.example.com ] || { printf 'got: %s\n' "$output"; cat "$kit/spec.yaml"; return 1; }
    run dr-kit adopt --yes
    [ "$status" -eq 0 ]
    [ "$(grep -c 'opened.example.com' "$kit/spec.yaml")" = 1 ]
}

# The configured agent can name a replacement for the current agent.
@test "codex loss check: blocks removal if sbx cannot identify the installed agent" {
    export DR_MOCK_AGENT=
    run dr-mem check
    [ "$status" -eq 2 ]
    [[ "$output" == *'did not identify the installed agent'* ]]
}

# Keep install access and runtime grants in their own lists.
@test "sbx v3 policy: adoption keeps runtime grants out of install access" {
    export DR_MOCK_NAME=draugr-testrepo DR_MOCK_ADHOC=opened.example.com
    mkdir -p "$REPO/.draugr/kit"
    cat > "$REPO/.draugr/kit/spec.yaml" <<'YAML'
schemaVersion: "3"
kind: mixin
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        deny: [blocked.example.com]
      install:
        allow:
          - build.example.com
YAML
    dr-kit adopt --yes
    run dr_kit_allow_list "$REPO/.draugr/kit"
    [ "$output" = opened.example.com ]
    grep -q 'build.example.com' "$REPO/.draugr/kit/spec.yaml"
}

# Read the source for the order of the four publish checks.
# An end-to-end plugin build requires a build mound and the native
# Codex plugin CLI. Check the tree before using -type f to count
# its files. Then make sure the destination stays inside the store
# before publishing.
@test "codex plugins: runs the four shared checks in order" {
    local f="$DR_ROOT/lib/plugins/codex.sh" body
    body=$(sed -n '/^_dr_cp_commit() {/,/^}/p' "$f")
    local shape size place publish
    shape=$(printf '%s\n' "$body" | grep -n 'dr_incoming_validate_tree' | head -1 | cut -d: -f1)
    size=$(printf '%s\n' "$body" | grep -n 'dr_incoming_within_limits' | head -1 | cut -d: -f1)
    place=$(printf '%s\n' "$body" | grep -n 'dr_incoming_dest_ok' | head -1 | cut -d: -f1)
    publish=$(printf '%s\n' "$body" | grep -n 'dr_incoming_publish' | head -1 | cut -d: -f1)
    [ -n "$shape" ] && [ -n "$size" ] && [ -n "$place" ] && [ -n "$publish" ]
    [ "$shape" -lt "$size" ]
    [ "$size" -lt "$place" ]
    [ "$place" -lt "$publish" ]
}

# Use the same publish helper as memory export. The helper moves the
# staging tree while keeping the prior library available for recovery.
@test "codex plugins: publishes the library with the shared helper" {
    local f="$DR_ROOT/lib/plugins/codex.sh" body
    body=$(sed -n '/^_dr_cp_commit() {/,/^}/p' "$f")
    ! printf '%s\n' "$body" | grep -qE '^[[:space:]]*mv ' || return 1
    # Remove the build workspace after publishing.
    [ "$(printf '%s\n' "$body" | grep -cE '^[[:space:]]*rm -rf ')" -eq 1 ]
    printf '%s\n' "$body" | grep -q 'dr_incoming_publish'
}

# --- the library reaches a Codex mound without the project naming it ----------
#
# dr-plugin status used to print the two config lines to add by hand. Those
# two keys replace their earlier value rather than adding to it, so a project
# that set either one deleted the machine-wide library. The report now answers
# the question Draugr can answer: is the feature on, and is the kit written.

@test "dr-plugin status: names the mount and the kit Draugr adds" {
    codex_library
    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"library in this project"* ]]
    [[ "$output" == *"added by dr-up"* ]]
    [[ "$output" == *"codex-plugins"* ]]
    # The two hand-written lines are gone from the advice.
    [[ "$output" != *'DRAUGR_MOUNTS="'* ]]
    [[ "$output" != *"add them to DRAUGR_KIT"* ]]
}

@test "dr-plugin status: reports a configured mount instead of adding a second" {
    codex_library
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:ro" run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"already in DRAUGR_MOUNTS"* ]]
    [[ "$output" != *"added by dr-up"* ]]
}

# Turning the feature off changes the NEXT build. It removes neither the
# mount of a mound that exists nor the packages its kit installed, so the
# report has to answer about both and used to answer only about the first.
@test "dr-plugin status: says when the feature is off and plugins are enabled" {
    codex_library
    DRAUGR_PLUGIN_AUTO=false run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_PLUGIN_AUTO is 'false'"* ]]
    [[ "$output" == *"NEXT build"* ]]
    [[ "$output" == *"this mound"* ]]
}

@test "dr-plugin status: names what the existing mound was built with" {
    codex_library
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=%s/codex/seed:ro\n' "$DRAUGR_PLUGIN_STORE" \
        > "$REPO/.draugr/create.applied"
    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"built with"* ]]
    [[ "$output" == *"seed:ro"* ]]
}

# A mound built before the library existed has the record, and it is empty.
# That is a different answer from having no record at all.
@test "dr-plugin status: names a mound built without the library" {
    codex_library
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=\n' > "$REPO/.draugr/create.applied"
    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"built WITHOUT the library"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-plugin status: refuses to describe a writable overlap as a mount" {
    codex_library
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:rw" run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"would make the library writable"* ]]
    [[ "$output" != *"added by dr-up"* ]]
}

@test "dr-plugin status: says when nothing is enabled" {
    codex_library
    dr-plugin disable marker@parity
    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"No enabled plugin"* ]]
}

# dr-status is where a person looks before starting work. A mount that no
# configuration key records is one that nobody would otherwise see.
@test "dr-status: names the plugins Draugr puts in the mound" {
    codex_library
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=%s/codex/seed:ro\n' "$DRAUGR_PLUGIN_STORE" \
        > "$REPO/.draugr/create.applied"
    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 enabled in the Codex library"* ]]
    [[ "$output" == *"this mound was built with it"* ]]
}

# Saying "mounted and installed" for a mound that does not exist answered
# a question nobody asked. Only creation adds the mount.
@test "dr-status: a mound built without the library says so" {
    codex_library
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=\n' > "$REPO/.draugr/create.applied"
    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"built without it"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-status: no build record is its own answer" {
    codex_library
    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"No record of what this mound was built with"* ]]
}

# A stamp written by a Draugr that did not record this has every other
# key and not this one. Reading the missing line as an empty value would
# report the mound as built without the library, which is a claim about
# a build this record cannot describe.
@test "dr-status: a stamp without the line is no record, not an empty one" {
    codex_library
    mkdir -p "$REPO/.draugr"
    printf 'DRAUGR_AGENT=codex\nDRAUGR_MOUNTS=\n' > "$REPO/.draugr/create.applied"
    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"No record of what this mound was built with"* ]]
    [[ "$output" != *"built without it"* ]]
}

@test "dr-status: names a writable overlap" {
    codex_library
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:rw" run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"would make the Codex library writable"* ]]
}

@test "dr-status: says nothing when the library has no enabled plugin" {
    codex_library
    dr-plugin disable marker@parity
    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"from the Codex library"* ]]
}
