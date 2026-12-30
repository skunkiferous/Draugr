# shellcheck shell=bash
# shellcheck disable=SC2016
# Keep "$1" in single quotes for scripts that dr_mound_sh runs in the mound.
# See lib/common.sh.
#
# dr_agent_load selects this module for DRAUGR_AGENT=antigravity. See
# lib/agents/default.sh for the interface.
#
# sbx reserves kit.shortcuts.<name> for built-in agents. Antigravity is not
# one of them, so dr_agent_workload_ref returns the published reference.
#
# Tests used agy 1.6.4 from the published workload. Two facts shape this
# module:
#
#   The agent signs in INSIDE the mound. sbx holds OAuth tokens only for
#   openai and anthropic, so it cannot carry a Google account session. agy
#   writes its token to ~/.gemini/antigravity-cli/antigravity-oauth-token-unified
#   with mode 0600. That file survives a stop and a restart. It does NOT
#   survive dr-up --recreate, which replaces the mound's home, so dr-up
#   carries it across itself. See dr_agent_cred_files below and
#   docs/AGENT-SUPPORT.md.
#
#   The image has no keyring. There is no dbus, no secret-tool and no
#   /run/dbus, so the file above is the only place a session can live.

# The Docker workload uses schema v3, like the mixins that dr-init writes.
# It declares a lifecycle capability of its own, which sets modelProvider
# for the Gemini API key path and registers the sandbox MCP gateway. The
# mixin in share/antigravity-kit adds the network policy and nothing else.
#
# sbx kit inspect --format yaml does not show a workload's capabilities, so
# it cannot be used to check that. Compose a sandbox and read
# /var/log/sbx-kit-startup.log instead.
DR_ANTIGRAVITY_WORKLOAD=${DR_ANTIGRAVITY_WORKLOAD:-docker.io/sbx/antigravity:latest}

dr_agent_workload_ref() { printf '%s' "$DR_ANTIGRAVITY_WORKLOAD"; }

# Draugr calls the agent antigravity. The program in the mound is agy.
dr_agent_command() { printf 'agy'; }

# Every Antigravity project uses the same mixin from the Draugr
# installation.
#
# DR_ANTIGRAVITY_KIT moves it, as DR_ANTIGRAVITY_WORKLOAD moves the
# workload. DRAUGR_SHARE cannot do that job: lib/common.sh assigns it from
# the installation root unconditionally, so every dr-* process recomputes
# it and an exported value is ignored. sbx.exe has to be able to read the
# kit path, so a checkout outside /mnt/<drive> needs somewhere else to put
# it. tests/mound.bats relies on this to run where CI runs.
DR_ANTIGRAVITY_KIT=${DR_ANTIGRAVITY_KIT:-}

dr_agent_kit_ref() {
    local dir=${DR_ANTIGRAVITY_KIT:-$DRAUGR_SHARE/antigravity-kit}
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# DRAUGR_MODEL names a model slug, which --model selects for the session.
# agy also reads GOOGLE_GEMINI_BASE_URL for a different endpoint.
dr_agent_model_supported() { return 0; }

# Send a custom endpoint through the environment. agy reads this variable
# only on the API key path: an account session always talks to Google.
dr_agent_model_env() {
    local url=${1%/}
    [ -n "$url" ] || return 0
    printf 'GOOGLE_GEMINI_BASE_URL=%s\n' "$url"
}

# Select the model for this session. An unknown slug makes agy exit non-zero
# with an ERROR status instead of falling back, so a typo is loud.
#
# agy takes a thinking level as a suffix on the slug, such as
# gemini-helium-xhigh. Run "agy models" in the mound for the list this
# account can use: a plan or a key decides which models appear.
dr_agent_model_args() {
    local model=$2
    if [ -n "${DRAUGR_MODEL_FAST:-}" ] && [ "$DRAUGR_MODEL_FAST" != "$model" ]; then
        dr_warn "Draugr uses $model for the entire Antigravity session. It cannot select a separate fast model."
    fi
    printf '%s\n' --model "$model"
}

# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

# All of these need a conversation that already exists. --resume and -r are
# aliases for --conversation, which takes an ID, so none of them can start a
# session.
dr_agent_session_flags() {
    printf '%s\n' --continue -c --conversation -r --resume
}

# Continue the most recent conversation.
dr_agent_continue_args() { printf '%s\n' --continue; }

# Use agy conversations list. With no conversations it prints
# "No saved conversations found." and nothing else. If the call into the
# mound fails, say unknown and keep the request to continue: a failed probe
# must never read as "there is no session".
dr_agent_session_present() {
    dr_mound_sh 'out=$(agy conversations list --limit 1 2>/dev/null) || { printf "unknown\n"; exit 0; }
                 if [ -z "$out" ]; then printf "unknown\n"
                 elif printf "%s" "$out" | grep -q "No saved conversations found"; then printf "none\n"
                 else printf "present\n"; fi'
}

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------

# sbx knows a google service, which holds a Gemini API key. The key is the
# second path, not the first: it bills a Gemini API account instead of the
# Antigravity plan, and the free tier carries fewer models.
#
# Unlike Claude, this does not depend on DRAUGR_MODEL. DRAUGR_MODEL selects
# a Google model, not another vendor, so the credential is needed either way.
dr_agent_secret() { printf 'google'; }

# Lead with the account sign-in, because it uses the plan the user already
# has and needs no key. agy is the workload entrypoint, so dr-go starts it
# with the terminal attached and the sign-in happens in that session. The
# printed URL stays clickable because Draugr does not capture the output.
dr_agent_signin() {
    printf 'Sign in to Antigravity inside a mound.\n'
    printf '  Run dr-go. Then follow the sign-in agy prints.\n'
    printf '  Open the URL in a browser and paste the code back.\n'
    printf 'dr-up --recreate carries the sign-in over, unless DRAUGR_CRED_CARRY=off.\n'
    printf 'Or use a Gemini API key instead:  sbx secret set -g %s\n' "$1"
    printf 'A key bills the Gemini API, not the Antigravity plan.\n'
}

# The two files that hold the account sign-in, measured with agy 1.6.4 by
# copying them into a second mound and running agy login --status there.
#
# The second file is EMPTY. agy reports "not signed in" when it is missing,
# even with a byte-identical token beside it, so it is a marker and the
# carry has to preserve that a file exists, not only what is in it. That is
# why dr_cred_carry_read moves an archive rather than file contents.
#
# installation_id and jetski_state.pbtxt sit in the same directory and are
# NOT needed: removing each in turn left the session signed in.
dr_agent_cred_files() {
    printf '%s\n' \
        .gemini/antigravity-cli/antigravity-oauth-token-unified \
        .gemini/antigravity-cli/antigravity-oauth-token-unified-session
}

# ---------------------------------------------------------------------------
# Skills
# ---------------------------------------------------------------------------

# sbx mounts the shared skills store for its built-in agents only. A mound
# created for Antigravity has no ~/.agents at all, while a Codex mound on the
# same host carries the store at ~/.agents/skills. Draugr cannot add that
# mount itself: sbx refuses a host mount that reaches its own state tree.
# See dr_skills_attach_script, which sends the files instead.
#
# agy reads ~/.agents/skills, the same path sbx uses for Claude and Codex.
# A skill placed there appeared in the list the agent itself prints, beside
# the skills agy ships and those a plugin installs.
dr_agent_skills_attach() { dr_skills_attach_script .agents/skills; }

# ---------------------------------------------------------------------------
# Memory
# ---------------------------------------------------------------------------
#
# Antigravity has no memory feature. It keeps conversations and nothing
# else, so every file this adapter moves is conversation content. That is
# why dr_agent_mem_transcript_paths names all of them: dr-mem then reports
# what an export put on the host, and the command that deletes it again.
#
# ~/.gemini/antigravity-cli holds one SQLite database per conversation in
# conversations/<uuid>.db, mode 0600 and 480 KB each, with
# conversation_summaries.db beside them as the index.
#
# The transfer is based at ~/.gemini, one level ABOVE that store, because a
# conversation needs a file that does not live in it. Each conversation
# names a project, and the record of that project is
# config/projects/<id>.json, a sibling of antigravity-cli. agy does NOT
# recreate it: with the record deleted, a resumed conversation answered the
# prompt but printed
#   warning: project "default-cli-project" associated with conversation
#   "<id>" is no longer valid
# and left the directory empty afterwards. With the record in place the same
# command printed no warning. So an import that leaves it behind produces a
# mound whose conversations all report themselves invalid.
#
# The file list came from a real interactive session, not from agy -p. Print
# mode writes fewer files: cache/conversation_metadata.json and
# cache/agent_view_working_set.json never appeared until someone used the
# agent for real, and the first of those holds a preview of every
# conversation, so it is conversation content and travels as such.
#
# The store cannot be moved. The binary carries GEMINI_HOME,
# ANTIGRAVITY_APP_DATA_DIR, ANTIGRAVITY_GEMINI_DIR and
# ANTIGRAVITY_MEDIA_CAS_DIR, and a prompt run with each of them pointing at
# an empty directory still wrote to the default home. So dr_agent_mem_init
# stays on the default: there is no override to honour and none to refuse.
#
# A project that moves orphans its conversations, exactly as Codex's
# threads.cwd does. Three records key them to the directory:
# conversation_summaries.workspace_uris holds it as file:///c/Code/<project>
# with app_data_dir as a second path column, the per-conversation database
# carries the same URI, and cache/last_conversations.json is a map from
# directory to conversation id. This adapter copies and does not rewrite
# them. The kit does install sqlite3, so rewriting is possible rather than
# impossible, but it would mean editing an agent's live databases and no
# command asks for it. Moving a mound is a separate command, still to be
# written.
dr_agent_mem_supported() { return 0; }
dr_agent_mem_label()     { printf 'Antigravity'; }

# The base of the transfer, and the store inside it. Keep them apart: the
# base is what pack and unpack work from, and the store is what a report
# shows someone.
_dr_agy_base()  { printf '%s/.gemini' "$DR_MOUND_HOME"; }
_dr_agy_store() { printf '%s/.gemini/antigravity-cli' "$DR_MOUND_HOME"; }

# Report where the conversations are, because that is what someone reading
# dr-mem status wants to see.
dr_agent_mem_dir()    { printf '%s/conversations' "$(_dr_agy_store)"; }
dr_agent_mem_survey() { _dr_agy_store; }

# The transfer reaches outside the store, so the default answer here, the
# parent of the memory directory, would name antigravity-cli while the
# count beside it included config/projects. Report the base instead.
dr_agent_mem_root() { _dr_agy_base; }

# dr_agent_mem_quiesce reports whether Antigravity is still writing.
#
# Both databases are in write-ahead logging mode: byte 18 of each file
# header, the write version, reads 2. A copy taken while a connection is
# open can therefore miss the newest writes, and the log file belongs with
# the database it came from.
#
# One probe covers every writer. The shared CLI server that --server, --hub
# and Remote Control attach to runs as "agy server run", so pgrep -x agy
# finds it as well as a session. That was measured by starting the server
# and reading the same pid back from pgrep.
#
# Return 0 when Antigravity is idle, 1 while it runs, or 2 when the probe
# cannot tell. A missing pgrep gives 2.
dr_agent_mem_quiesce() {
    # pgrep returns 1 for no match and 2 or 3 for its own errors. Only 1
    # means the agent is idle.
    dr_mound_sh 'command -v pgrep >/dev/null 2>&1 || exit 2
                 pgrep -x agy >/dev/null 2>&1
                 case $? in
                     0) exit 1 ;;
                     1) exit 0 ;;
                     *) exit 2 ;;
                 esac'
}

# Reject a DRAUGR_MEM_TRANSCRIPTS value this adapter cannot honour, the way
# the Claude Code module does, and before anything is staged.
#
# off is refused rather than approximated. Antigravity keeps no memory
# apart from its conversations, so off would transfer nothing at all,
# dr-mem check would then call the mound fully exported while it still held
# every conversation, and dr-rm would delete them without a warning. A
# setting meant to protect conversations would destroy them.
# DRAUGR_MEM_SYNC is the key that keeps them off the host: manual still
# warns about unexported work, and off turns the transfer off entirely.
#
# newest cannot be honoured either, because every conversation shares one
# summary database and one index and there is no single newest file to
# pick out. It is accepted and does what all does, as it does for
# hermes-local. That is safe because it exports more than asked, not less,
# and it is the default.
#
# Every entry point that transfers asks: list, pack, unpack and
# prepare_source. That is deliberate, because each is called from outside
# this module and none can assume another ran first. It also means no test
# can tell one of those four calls from the next: removing any single one
# leaves the others, and a mutation of each was measured to change
# nothing. What the tests do pin is this function, so the mechanism is
# covered even though its four callers are not individually.
_dr_agy_mode() {
    case "${DRAUGR_MEM_TRANSCRIPTS:-newest}" in
        newest|all) return 0 ;;
        off)
            dr_error "DRAUGR_MEM_TRANSCRIPTS=off cannot work for Antigravity"
            dr_warn "Antigravity keeps no memory apart from its conversations, so off would transfer nothing."
            dr_warn "dr-mem check would then report this mound as exported while it still held every conversation."
            dr_warn "To keep conversations off the host, set DRAUGR_MEM_SYNC=manual, which still warns about unexported work, or DRAUGR_MEM_SYNC=off."
            return 1 ;;
        *)
            dr_error "DRAUGR_MEM_TRANSCRIPTS is \"$DRAUGR_MEM_TRANSCRIPTS\". For Antigravity, use newest or all."
            return 1 ;;
    esac
}

# dr_agent_mem_present <repo> reports whether there is anything to export.
#
# This one does not ask _dr_agy_mode. It is the probe behind the warning
# about unexported work, and a rejected setting must not make a mound full
# of conversations look empty to dr-rm.
dr_agent_mem_present() {
    dr_mound_sh "$(_dr_agy_state_script)" present "$(_dr_agy_base)"
}

# dr_agent_mem_list <repo> prints "<sha256>  <name>" for each file that pack
# copies. Preserve a failure so the caller can tell it from an empty mound.
dr_agent_mem_list() {
    _dr_agy_mode || return 1
    dr_mound_sh "$(_dr_agy_state_script)" list "$(_dr_agy_base)"
}

# Select the same files in both directions, so that a list, an export and an
# import can never disagree about what belongs to a conversation.
#
# What is left behind is this mound's own: the sign-in, installation_id,
# jetski_state.pbtxt, settings.json, the plugins and their data, the plugin
# shims, the MCP gateway cache, persistent terminals, logs, crash reports,
# presence locks, the updater and the daemon log. implicit/ stays too. It
# holds one encrypted file per installation, not per conversation: a second
# conversation added none, and its name appears in no database and in no
# log. cache/default_project_id.txt stays as well: it is which project this
# mound opens by default, each conversation already carries its own project
# id, and a working mound was measured without the file present.
_dr_agy_state_script() {
    cat <<'SH'
set -eu
action=$1; src=$2; dest=${3:-}
if [ ! -d "$src" ]; then
    [ "$action" = list ] && exit 0
    exit 1
fi
[ ! -L "$src" ] || exit 1
cd "$src"

# The conversations, their index and its write-ahead log, the media they
# refer to, the file that --continue reads to find the last conversation of
# a directory, the cached summaries and previews, and the set of
# conversations Agent View has open.
#
# Then the project each conversation names. These are listed one file at a
# time, through a glob, and NOT as the config/projects directory. That is
# deliberate: unpack removes what it is about to replace, so naming the
# directory would delete a project this mound created and the export does
# not have. A file at a time leaves such a project alone, and a stale record
# is harmless.
items() {
    for path in antigravity-cli/conversations antigravity-cli/media_cas \
                antigravity-cli/conversation_summaries.db \
                antigravity-cli/conversation_summaries.db-wal \
                antigravity-cli/cache/last_conversations.json \
                antigravity-cli/cache/conversation_metadata.json \
                antigravity-cli/cache/agent_view_working_set.json; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || printf '%s\n' "$path"
    done
    # A glob that matches nothing stays literal, and the test below rejects
    # it for not existing.
    for path in config/projects/*.json; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || printf '%s\n' "$path"
    done
    return 0
}

paths=$(items)

# Split the list on newlines only, and turn globbing off, before any loop
# below reads it. The fixed names above hold neither a space nor a glob
# character, but config/projects/*.json comes from the file system: a
# record named "my project.json" would otherwise split into two paths, and
# a name holding * or ? would be expanded a second time, against whatever
# the working directory holds. Set this after items(), because the glob
# inside it has to expand.
set -f
IFS='
'

# The names inside those directories come from the agent: a conversation is
# named by its id and a media file by its hash. Reject a link, anything that
# is neither a file nor a directory, and a name that sha256sum would escape.
for path in $paths; do
    [ ! -L "$path" ] || exit 1
    bad=$(find "$path" \( -type l -o ! -type f -a ! -type d \) -print -quit)
    [ -z "$bad" ] || exit 1
    bad=$(find "$path" -name '*[[:cntrl:]\\]*' -print -quit)
    [ -z "$bad" ] || exit 1
done

# Reject a link on the way to an entry, not only at the entry itself. The
# loop above tests config/projects/<id>.json but never the two directories
# it sits in, and a link at either would send a copy out of the tree. A
# path that does not exist is not a link, so an absent directory passes.
for path in antigravity-cli antigravity-cli/cache config config/projects; do
    [ ! -L "$path" ] || exit 1
done

case "$action" in
    present) [ -n "$paths" ] ;;
    list)
        # Keep NUL separators until sha256sum reads the list.
        { for path in $paths; do find "$path" -type f -print0; done; } |
            sort -z | xargs -0 -r sha256sum
        ;;
    pack|unpack)
        [ ! -L "$dest" ] || exit 1
        # Test the same intermediate directories on the destination side.
        # mkdir -p and cp follow a link that is already there, and unpack
        # writes into a tree the other side controls.
        for path in antigravity-cli antigravity-cli/cache config config/projects; do
            [ ! -L "$dest/$path" ] || exit 1
        done
        mkdir -p "$dest"
        # Clear the old write-ahead log and shared-memory index before
        # copying anything. SQLite would otherwise replay a log that belongs
        # to the database being replaced. A separate pass keeps this right
        # whatever order the list is in.
        for path in $paths; do
            case "$path" in *.db) rm -f "$dest/$path-wal" "$dest/$path-shm" ;; esac
        done
        for path in $paths; do
            # Recreate the directory a nested file sits in, so the copy
            # keeps the names that list reports on both sides.
            parent=${path%/*}
            [ "$parent" = "$path" ] || mkdir -p "$dest/$parent"
            # Remove the destination first. cp -a would otherwise put a
            # directory inside the directory already there, and a link left
            # in place would send the copy out of the tree.
            rm -rf "$dest/$path"
            cp -a "$path" "$dest/$path"
        done
        ;;
    *) exit 2 ;;
esac
SH
}

# dr_agent_mem_pack <repo> <stage> collects the conversations in <stage>.
#
# Return 0 after packing, 1 when it is unsafe to pack, or 2 when a probe
# fails. Print the cause, and leave the previous store alone. See
# "Pattern: a reporter with three answers" in docs/HACKING.md.
dr_agent_mem_pack() {
    # Keep the shared adapter signature. Antigravity stores conversations by
    # home directory, so only the second argument is used here.
    local stage=$2 base before after packed rc=0
    base=$(_dr_agy_base)

    # Check the transcript setting before anything is staged, so a value
    # this adapter cannot honour never results in a partial export.
    _dr_agy_mode || return 1

    # Wait briefly for the agent to exit. Closing a window can leave the
    # process running for a short time.
    dr_agent_mem_quiesce_wait || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_warn "Antigravity conversations were not exported. The previous store is unchanged"
        if [ "$rc" -eq 1 ]; then
            printf '  %sAntigravity is running in %s.%s\n' \
                "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" >&2
            printf '  %sA shared CLI server counts as running, even with no window open.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sStop it in the mound with agy server stop, or stop the mound:  dr-stop && dr-mem export%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        else
            printf '  %sDraugr could not tell whether Antigravity is running.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sIt stopped the export because the database copy could be incomplete.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        # Keep the probe status, so the caller can tell a running agent from
        # a state it could not read.
        return "$rc"
    fi

    # Copy the write-ahead log with its database to include recent writes.
    # SQLite rebuilds the shared-memory index, so that one stays behind.
    # Return 2 when a command cannot list the files or copy them.
    before=$(dr_agent_mem_list) || return 2
    dr_mound_run 'rm -rf "$1"; mkdir -p "$1"' "$stage" || return 2
    dr_mound_run "$(_dr_agy_state_script)" pack "$base" "$stage" || return 2
    # Probe again in case Antigravity started during the copy. If it did,
    # keep the staged files out of the store.
    dr_agent_mem_quiesce || return $?
    after=$(dr_agent_mem_list) || return 2
    packed=$(dr_mound_sh "$(_dr_agy_state_script)" list "$stage") || return 2
    # A hash can change through a process that started and stopped between
    # the two probes. Return 1 when the three lists differ.
    if [ "$before" != "$after" ] || [ "$before" != "$packed" ]; then
        dr_error "Antigravity conversations changed during export. The store is unchanged"
        return 1
    fi
}

# dr_agent_mem_unpack <repo> <stage> puts the packed conversations back.
# The same selection applies, so the mound keeps its sign-in, its settings
# and its plugins.
dr_agent_mem_unpack() {
    # Keep $1 for the shared signature. This adapter uses the home path.
    local stage=$2 base
    base=$(_dr_agy_base)

    # Refuse the same settings the export refuses. A key that stops one
    # direction and not the other would be harder to explain than a
    # transfer that is off until the key is fixed.
    _dr_agy_mode || return 1

    # Make sure Antigravity is idle before replacing its databases, and
    # preserve the probe status when the check fails.
    dr_agent_mem_import_ready || return $?
    dr_mound_run "$(_dr_agy_state_script)" unpack "$stage" "$base"
}

# A whole Antigravity store also holds the sign-in and this mound's own
# settings. Refuse one, and ask for a directory that holds conversations.
#
# There is no host mode here. dr_agent_mem_host_dir stays on the default,
# which finds nothing, so dr-mem import --from-host stops before it reaches
# this function and prints dr_agent_mem_host_hint instead.
dr_agent_mem_prepare_source() {
    local source=$1 dest=$2 name
    _dr_agy_mode || return 1
    # Check both layouts. A packed export is based at .gemini, so the
    # sign-in would sit under antigravity-cli/; someone pointing --source at
    # a raw store would have it at the top. Refuse either.
    for name in antigravity-oauth-token-unified installation_id \
                jetski_state.pbtxt settings.json \
                antigravity-cli/antigravity-oauth-token-unified \
                antigravity-cli/installation_id \
                antigravity-cli/jetski_state.pbtxt \
                antigravity-cli/settings.json; do
        [ ! -e "$source/$name" ] && [ ! -L "$source/$name" ] && continue
        dr_error "Draugr cannot import an entire Antigravity store"
        dr_warn "Run dr-mem import --source with a directory that holds conversations for this project."
        return 1
    done
    # Use the export selection to check and stage the source before it goes
    # into the mound.
    sh -c "$(_dr_agy_state_script)" sh pack "$source" "$dest"
}

# Wait for Antigravity to stop before replacing the databases.
dr_agent_mem_import_ready() { dr_agent_mem_quiesce; }

# Everything under antigravity-cli that this adapter moves is conversation
# content, so name all of it. cache/conversation_metadata.json belongs here
# in particular: it holds a preview of each conversation, which is the
# conversation itself in miniature.
#
# config/projects is NOT a transcript. A project record is a name and an id,
# with no conversation text in it. tests/mem.bats checks both halves of that
# split, so the two lists cannot drift apart unnoticed.
dr_agent_mem_transcript_paths() {
    printf '%s\n' antigravity-cli/conversations antigravity-cli/media_cas \
        antigravity-cli/conversation_summaries.db \
        antigravity-cli/conversation_summaries.db-wal \
        antigravity-cli/cache/last_conversations.json \
        antigravity-cli/cache/conversation_metadata.json \
        antigravity-cli/cache/agent_view_working_set.json
}

# dr_agent_mem_status_extra <repo> reports what agy itself counts. A file
# count cannot say how many conversations there are, because one
# conversation is one database plus any media it refers to.
dr_agent_mem_status_extra() {
    local line
    [ "$(dr_sandbox_state "$DRAUGR_SANDBOX")" = running ] || return 0
    printf '\n%sconversations%s\n' "$_DR_BOLD" "$_DR_OFF"
    line=$(dr_mound_sh 'agy conversations list --limit 1 2>/dev/null | head -1')
    case "$line" in
        Saved*)      printf '  %s\n' "$line" ;;
        *"No saved"*) printf '  %snone in %s yet%s\n' \
                         "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" ;;
        *)           printf '  %sAntigravity did not report its conversations.%s\n' \
                         "$_DR_DIM" "$_DR_OFF" ;;
    esac
}

# dr_agent_mem_host_dir stays on the default, which finds nothing. A host
# store holds every directory you have used, keyed inside the databases, and
# Draugr cannot select one project's conversations out of it.
dr_agent_mem_host_hint() {
    printf 'The Antigravity store holds conversations for every directory you have opened. Run dr-mem import --source with a directory that holds conversations for this project.'
}

# ---------------------------------------------------------------------------
# Plugins
# ---------------------------------------------------------------------------
#
# Antigravity installs from the Claude library. See the block above
# dr_claude_seed_dir in lib/common.sh for why there is no library of its
# own, and lib/plugins/antigravity.sh for the commands that choose plugins.
#
# agy has no cache or seed variable to point it at a library.
# ANTIGRAVITY_PLUGIN_CLI_CONFIG_DIR exists in the binary and looks like the
# one, but install and list ignore it and still write to ~/.gemini/config.
# So Draugr runs agy plugin install at attach, as it copies for Hermes.
dr_agent_plugin_supported() { return 0; }

# Install the enabled plugins at each attach and remove the ones you
# disabled. Touch only plugins that Draugr installed, so a plugin you
# installed by hand in the mound stays.
#
# Measured costs, for why this skips a plugin that is already current:
# installing again is harmless and reports "replaced existing
# installation", but it takes 0.5 s for a small plugin and 2.7 s for one
# with fourteen skills and a hook. Reading the installed list takes 0.2 s
# once.
dr_agent_plugin_attach() {
    local root rows name version sha path mount
    # Read the library even when nothing is enabled, because disabled
    # plugins still have to be removed from the mound.
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 0
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 0
    root=${DRAUGR_PLUGIN_STORE%/}/antigravity
    [ -f "$root/library.json" ] || return 0
    rows=$(dr_antigravity_enabled_rows "$root")
    if [ -n "$rows" ]; then
        mount=$(dr_claude_seed_dir) || {
            dr_error "the Antigravity library names plugins, but there is no Claude library to install them from"
            return 1
        }
        mount=$(dr_path_mound "$mount") || {
            dr_error "the Claude plugin library is not on a Windows drive"
            return 1
        }
    fi

    # Build the keep list as the script runs, so the sweep at the end
    # knows exactly which plugins this attach wanted.
    _dr_agy_plugin_helpers
    # Name the manifest of the library this mound has mounted, so the
    # install can check the package it is about to install against the
    # commit this attach asked for.
    [ -z "$rows" ] || printf '_dr_agy_manifest=%s\n' \
        "$(dr_shquote "$mount/installed_plugins.json")"
    printf '_dr_keep=""\n'
    while IFS=$'\t' read -r name version sha path; do
        [ -n "$name" ] || continue
        printf '_dr_keep="$_dr_keep %s"\n' "$(dr_shquote "$name")"
        # installed_plugins.json keys a package as <plugin>@<marketplace>.
        # The path is cache/<marketplace>/<plugin>/<version>, so the key
        # comes from the path rather than from the name agy registered,
        # which can differ from the name in the Claude manifest.
        printf '_dr_agy_install %s %s %s %s %s\n' \
            "$(dr_shquote "$name")" "$(dr_shquote "$version $sha")" \
            "$(dr_shquote "$mount/$path")" \
            "$(dr_shquote "$(printf '%s' "$path" |
                awk -F/ 'NF >= 4 { printf "%s@%s", $3, $2 }')")" \
            "$(dr_shquote "$sha")"
    done <<< "$rows"
    printf '_dr_agy_sweep "$_dr_keep"\n'
}

# Define the helpers once in the startup file.
#
# The stamp files sit in ~/.draugr, outside every directory agy manages, so
# that nothing Draugr writes can confuse agy's own records. Each holds the
# version and commit that Draugr installed.
#
# agy plugin uninstall exits 1 for a plugin that is not installed, so read
# the installed list first and remove only what is there.
_dr_agy_plugin_helpers() {
    cat <<'SH'
_dr_agy_dir="$HOME/.draugr/agy-plugins"

# Read the installed plugins, and record whether the query answered at
# all. An empty list is an answer; a failed query is not. The two used to
# look the same, because the status of the pipeline was discarded, so a
# failed query read as "nothing is installed" and the sweep then deleted
# Draugr's record of plugins that were still there.
_dr_agy_refresh() {
    # Clear the list before the query, so a failure cannot leave an earlier
    # answer behind for the next reader to treat as current. _dr_agy_ok is
    # the place that says the state is unknown, and the sweep is its only
    # reader: everything else is safe with an empty list, because an empty
    # list makes it install rather than skip. The clearing is redundant
    # with that guard and no test fails without it. It is here so a reader
    # added later cannot inherit a stale answer.
    _dr_agy_ok=0
    _dr_agy_list=
    _dr_agy_raw=$(agy plugin list --json 2>/dev/null) || return 1
    _dr_agy_list=$(printf '%s' "$_dr_agy_raw" | jq -r '.[]?.name' 2>/dev/null) \
        || return 1
    _dr_agy_ok=1
    return 0
}
_dr_agy_refresh || printf '%s\n' \
    "draugr: could not read the installed Antigravity plugins." >&2
_dr_agy_listed() { printf '%s\n' "$_dr_agy_list" | grep -qxF "$1"; }
_dr_agy_install() {
    _n=$1; _stamp=$2; _src=$3; _key=$4; _sha=$5
    if [ ! -d "$_src" ]; then
        printf '%s\n' "draugr: the mounted library has no package for $_n." >&2
        printf '%s\n' "draugr: the mount can still point to an older library." >&2
        printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
        exit 1
    fi
    # Check the mounted package against the commit this attach asked for.
    # A mount is fixed when the mound is built, so a library republished
    # since then still shows the old package here. Installing that and
    # then recording the new commit would make every later attach skip the
    # update, including one that carries a fix.
    if [ -n "$_key" ] && [ -n "$_sha" ]; then
        _have=$(jq -r --arg k "$_key" '.plugins[$k][0].gitCommitSha // ""' \
                "$_dr_agy_manifest" 2>/dev/null)
        if [ -z "$_have" ]; then
            printf '%s\n' "draugr: the mounted library records no commit for $_n." >&2
            printf '%s\n' "draugr: publish the library again:  dr-plugin sync" >&2
            exit 1
        fi
        if [ "$_have" != "$_sha" ]; then
            printf '%s\n' "draugr: the library copy of $_n is at $_have, not $_sha." >&2
            printf '%s\n' "draugr: this mound sees an older library." >&2
            printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
            exit 1
        fi
    fi
    # Skip the install only when the record matches AND the plugin is
    # there now. The record says Draugr installed it once, which is not the
    # same thing: somebody can remove a plugin by hand. A failed query
    # leaves the list empty, which fails this check and installs again.
    if [ -f "$_dr_agy_dir/$_n" ] \
        && [ "$(cat "$_dr_agy_dir/$_n")" = "$_stamp" ] \
        && _dr_agy_listed "$_n"; then
        return 0
    fi
    if ! agy plugin install "$_src" >/dev/null 2>&1; then
        printf '%s\n' "draugr: could not install the plugin $_n from $_src" >&2
        exit 1
    fi
    # agy names the plugin from its manifest. Report a name that does not
    # match, because the sweep would then never remove this plugin.
    _dr_agy_refresh || printf '%s\n' \
        "draugr: could not read the installed Antigravity plugins." >&2
    if [ "$_dr_agy_ok" = 1 ] && ! _dr_agy_listed "$_n"; then
        printf '%s\n' "draugr: agy installed $_src but lists no plugin named $_n." >&2
        printf '%s\n' "draugr: it lists: $(printf '%s' "$_dr_agy_list" | tr '\n' ' ')" >&2
        printf '%s\n' "draugr: record the right name:  dr-plugin sync" >&2
    fi
    mkdir -p "$_dr_agy_dir" || exit 1
    printf '%s\n' "$_stamp" > "$_dr_agy_dir/$_n"
}
_dr_agy_sweep() {
    # Remove nothing while the installed list is unknown. Deleting the
    # record of a plugin that is still installed loses it for good: the
    # next attach no longer knows Draugr put it there, so it is never
    # removed and never reported.
    if [ "$_dr_agy_ok" != 1 ]; then
        printf '%s\n' "draugr: not removing any plugin, because the installed list did not answer." >&2
        printf '%s\n' "draugr: Draugr keeps its record, so the next attach tries again." >&2
        return 0
    fi
    for _f in "$_dr_agy_dir"/*; do
        [ -f "$_f" ] || continue
        _n=${_f##*/}
        case " $1 " in *" $_n "*) continue ;; esac
        if _dr_agy_listed "$_n"; then
            # Keep the record when the removal fails. It used to go either
            # way, which left the plugin installed with its hooks live and
            # nothing to say Draugr had put it there.
            if ! agy plugin uninstall "$_n" >/dev/null 2>&1; then
                printf '%s\n' "draugr: could not remove the plugin $_n" >&2
                printf '%s\n' "draugr: keeping Draugr's record of it, so the next attach tries again." >&2
                continue
            fi
        fi
        rm -f "$_f"
    done
}
SH
}
