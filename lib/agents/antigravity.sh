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
# Tests used agy 1.6.4 from the published workload. The agent signs in
# inside the mound because sbx stores OAuth tokens only for openai and
# anthropic. The image has no keyring, dbus, secret-tool or /run/dbus.
# agy saves the token in
# ~/.gemini/antigravity-cli/antigravity-oauth-token-unified with permissions
# 0600. A restart preserves it. By default, dr-up --recreate copies it
# before replacing the home directory. See dr_agent_cred_files and
# docs/AGENT-SUPPORT.md.

# The workload uses schema v3. At startup, it sets modelProvider for Gemini
# API keys and registers the sandbox MCP gateway. The mixin in
# share/antigravity-kit adds network rules and installs tools.
# sbx kit inspect --format yaml omits workload capabilities. To see the
# startup commands, read /var/log/sbx-kit-startup.log in a new mound.
DR_ANTIGRAVITY_WORKLOAD=${DR_ANTIGRAVITY_WORKLOAD:-docker.io/sbx/antigravity:latest}

dr_agent_workload_ref() { printf '%s' "$DR_ANTIGRAVITY_WORKLOAD"; }

# Draugr calls the agent antigravity. The program in the mound is agy.
dr_agent_command() { printf 'agy'; }

# Antigravity installs the Claude packages, so it inherits their JavaScript
# hooks. docs/AGENT-SUPPORT.md records superpowers and superlite each
# installing one.
dr_agent_needs_node() { return 0; }

# DR_ANTIGRAVITY_KIT selects a different path for the mixin.
# DR_ANTIGRAVITY_WORKLOAD selects the workload. lib/common.sh sets
# DRAUGR_SHARE from the installation root on every run, so exporting it has
# no effect.
# sbx.exe needs a path on a Windows drive. tests/mound.bats overrides the
# kit path when the checkout is outside /mnt/<drive> in CI.
DR_ANTIGRAVITY_KIT=${DR_ANTIGRAVITY_KIT:-}

dr_agent_kit_ref() {
    local dir=${DR_ANTIGRAVITY_KIT:-$DRAUGR_SHARE/antigravity-kit}
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# Draugr passes the model name in DRAUGR_MODEL to agy with --model.
# agy also reads GOOGLE_GEMINI_BASE_URL for a different endpoint.
dr_agent_model_supported() { return 0; }

# agy reads GOOGLE_GEMINI_BASE_URL only with an API key. An account session
# always connects to Google.
dr_agent_model_env() {
    local url=${1%/}
    [ -n "$url" ] || return 0
    printf 'GOOGLE_GEMINI_BASE_URL=%s\n' "$url"
}

# An unknown model name makes agy exit with a nonzero status and report
# ERROR. A name can include a thinking level, as in gemini-helium-xhigh. Run
# "agy models" in the mound to list the models for this plan or key.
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

# These flags require an existing conversation. --resume and -r are aliases
# for --conversation, which takes an ID.
dr_agent_session_flags() {
    printf '%s\n' --continue -c --conversation -r --resume
}

# Continue the most recent conversation.
dr_agent_continue_args() { printf '%s\n' --continue; }

# With no conversations, agy prints only "No saved conversations found." If
# the query fails, return unknown so the caller keeps the request to
# continue.
dr_agent_session_present() {
    dr_mound_sh 'out=$(agy conversations list --limit 1 2>/dev/null) || { printf "unknown\n"; exit 0; }
                 if [ -z "$out" ]; then printf "unknown\n"
                 elif printf "%s" "$out" | grep -q "No saved conversations found"; then printf "none\n"
                 else printf "present\n"; fi'
}

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------

# The google service in sbx stores a Gemini API key. A key uses a separate
# billing account with fewer models on the free tier. Every DRAUGR_MODEL
# choice here uses Google, so changing models does not change the service.
dr_agent_secret() { printf 'google'; }

# Show the account sign-in first. It uses the existing plan without a key.
# dr-go connects the terminal directly to agy so the URL stays clickable.
dr_agent_signin() {
    printf 'Sign in to Antigravity inside a mound.\n'
    printf '  Run dr-go. In a browser, open the URL that agy prints.\n'
    printf '  Sign in to Google. Paste the code into the terminal.\n'
    printf 'By default, dr-up --recreate copies your sign-in. To skip the copy, set DRAUGR_CRED_CARRY=off.\n'
    printf 'To use a Gemini API key, run sbx secret set -g %s on the host.\n' "$1"
    printf 'With a key, Google bills your Gemini API account.\n'
}

# Tests copied these files into a second mound and ran agy login --status
# with agy 1.6.4. Without the empty marker, agy reported "not signed in"
# even with the same token. dr_cred_carry_read uses an archive to preserve
# empty files.
# Removing installation_id and jetski_state.pbtxt separately left the
# session active.
dr_agent_cred_files() {
    printf '%s\n' \
        .gemini/antigravity-cli/antigravity-oauth-token-unified \
        .gemini/antigravity-cli/antigravity-oauth-token-unified-session
}

# ---------------------------------------------------------------------------
# Skills
# ---------------------------------------------------------------------------

# sbx mounts the shared skills store for built-in agents only. A new
# Antigravity mound has no ~/.agents directory. sbx rejects manual mounts of
# its state directory. dr_skills_attach_script copies the files into
# ~/.agents/skills. In tests, agy listed them alongside its own skills and
# those from plugins.
dr_agent_skills_attach() { dr_skills_attach_script .agents/skills; }

# ---------------------------------------------------------------------------
# Memory
# ---------------------------------------------------------------------------
#
# Antigravity stores conversations and has no separate memory feature.
# dr_agent_mem_transcript_paths lists the conversation data so dr-mem can
# report what it exported and how to delete it.
#
# In tests, each SQLite database in
# ~/.gemini/antigravity-cli/conversations/<uuid>.db used 480 KB and
# permissions 0600. conversation_summaries.db indexes the conversations.
#
# Start at ~/.gemini to include config/projects/<id>.json alongside
# antigravity-cli. Without the project record, agy still answered a resumed
# prompt but printed this warning.
# warning: project "default-cli-project" associated with conversation "<id>"
# is no longer valid
#
# agy did not recreate the file. Restoring it removed the warning.
#
# Use an interactive session to identify the files. In tests, agy -p omitted
# cache/conversation_metadata.json and cache/agent_view_working_set.json.
# The first file includes a preview of each conversation.
#
# Keep the default dr_agent_mem_init. Tests pointed GEMINI_HOME,
# ANTIGRAVITY_APP_DATA_DIR, ANTIGRAVITY_GEMINI_DIR and
# ANTIGRAVITY_MEDIA_CAS_DIR at empty directories. agy still used its default
# home.
#
# Moving the project breaks the link to its conversations, as with
# threads.cwd in Codex. The index stores file:///c/Code/<project> in
# conversation_summaries.workspace_uris and another path in app_data_dir.
# Each conversation database contains the same URI.
# cache/last_conversations.json maps a directory to a conversation ID. The
# kit includes sqlite3, but Draugr copies the databases without editing
# these paths.
dr_agent_mem_supported() { return 0; }
dr_agent_mem_label()     { printf 'Antigravity'; }

# Pack and unpack start at the base directory. The store is one level below
# it.
_dr_agy_base()  { printf '%s/.gemini' "$DR_MOUND_HOME"; }
_dr_agy_store() { printf '%s/.gemini/antigravity-cli' "$DR_MOUND_HOME"; }

# Locate the conversation databases inside the store.
dr_agent_mem_dir()    { printf '%s/conversations' "$(_dr_agy_store)"; }
dr_agent_mem_survey() { _dr_agy_store; }

# Report the base directory beside the file count. It includes both
# antigravity-cli and config/projects.
dr_agent_mem_root() { _dr_agy_base; }

# Return 0 when agy is idle, 1 while it runs or 2 if the query fails. A
# missing pgrep returns 2.
# Byte 18 in both database headers is 2. SQLite uses a write-ahead log, so a
# copy can miss recent changes while the connection stays open. Keep each
# log with its database.
# The shared server for --server, --hub and Remote Control runs as "agy
# server run". In tests, pgrep -x agy found both interactive sessions and
# the server process.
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

# Reject invalid DRAUGR_MEM_TRANSCRIPTS values before staging files. Each
# caller can run independently, so list, pack, unpack and prepare_source all
# call this function. Tests cover the function but cannot detect a missing
# call in isolation.
#
# Reject off. Antigravity stores only conversations. An empty export can
# make dr-mem check report success and let dr-rm delete conversations
# without warning. DRAUGR_MEM_SYNC=manual keeps the warning.
# DRAUGR_MEM_SYNC=off disables transfers and the warning.
#
# Like Hermes, Antigravity shares an index across conversations. Both newest
# (the default) and all export every conversation.
_dr_agy_mode() {
    case "${DRAUGR_MEM_TRANSCRIPTS:-newest}" in
        newest|all) return 0 ;;
        off)
            dr_error "Antigravity does not support DRAUGR_MEM_TRANSCRIPTS=off"
            dr_warn "Antigravity stores only conversations. Both newest and all export every conversation."
            dr_warn "An empty export can let dr-rm delete conversations without warning."
            dr_warn "Set DRAUGR_MEM_SYNC=manual to stop automatic transfers. DRAUGR_MEM_SYNC=off also disables warnings about unexported work."
            return 1 ;;
        *)
            dr_error "DRAUGR_MEM_TRANSCRIPTS is \"$DRAUGR_MEM_TRANSCRIPTS\". For Antigravity, use newest or all."
            return 1 ;;
    esac
}

# Report whether the mound holds conversations. Skip _dr_agy_mode here so an
# invalid value cannot hide unexported work from dr-rm.
dr_agent_mem_present() {
    dr_mound_sh "$(_dr_agy_state_script)" present "$(_dr_agy_base)"
}

# dr_agent_mem_list <repo> prints "<sha256>  <name>" for each file that pack
# copies. Preserve a failure so the caller can tell it from an empty mound.
dr_agent_mem_list() {
    _dr_agy_mode || return 1
    dr_mound_sh "$(_dr_agy_state_script)" list "$(_dr_agy_base)"
}

# Use the same selection for lists, exports and imports. Leave the sign-in,
# installation_id, jetski_state.pbtxt and settings.json in the mound. Also
# exclude plugins, their data and shims, the MCP gateway cache, persistent
# terminals, logs, crash reports, presence locks and the updater.
# implicit/ holds one encrypted file per installation. A second conversation
# added no file. Tests found no reference to the name in any database or
# log. Leave cache/default_project_id.txt in the mound too. Each
# conversation has its own project ID and agy works without this file.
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

# Include the databases, index, log, media, cached summaries and previews.
# Also include the last conversation per directory for --continue and the
# conversations open in Agent View.
# List project records individually. Unpack removes each destination before
# copying. Replacing config/projects as a whole can delete projects that the
# mound created after the export.
items() {
    for path in antigravity-cli/conversations antigravity-cli/media_cas \
                antigravity-cli/conversation_summaries.db \
                antigravity-cli/conversation_summaries.db-wal \
                antigravity-cli/cache/last_conversations.json \
                antigravity-cli/cache/conversation_metadata.json \
                antigravity-cli/cache/agent_view_working_set.json; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || printf '%s\n' "$path"
    done
    # If the pattern matches nothing, the file test skips the literal
    # pattern.
    for path in config/projects/*.json; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || printf '%s\n' "$path"
    done
    return 0
}

paths=$(items)

# Let items expand config/projects/*.json once. Then split only at newlines
# and disable further expansion. This preserves spaces in "my project.json"
# and treats * and ? in names literally.
set -f
IFS='
'

# agy names conversations by ID and media by hash. Accept only regular files
# and directories. Reject links and names that sha256sum escapes.
for path in $paths; do
    [ ! -L "$path" ] || exit 1
    bad=$(find "$path" \( -type l -o ! -type f -a ! -type d \) -print -quit)
    [ -z "$bad" ] || exit 1
    bad=$(find "$path" -name '*[[:cntrl:]\\]*' -print -quit)
    [ -z "$bad" ] || exit 1
done

# Reject links at config and config/projects. A link at either directory can
# redirect a copy even if the record itself is a regular file. Missing
# directories are safe here.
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
        # Reject links in the destination directories too. Both mkdir -p and
        # cp can follow existing links.
        for path in antigravity-cli antigravity-cli/cache config config/projects; do
            [ ! -L "$dest/$path" ] || exit 1
        done
        mkdir -p "$dest"
        # Clear old logs and shared-memory indexes before copying any file.
        # Otherwise SQLite can replay a log from the previous database. A
        # separate pass makes the order of the files irrelevant.
        for path in $paths; do
            case "$path" in *.db) rm -f "$dest/$path-wal" "$dest/$path-shm" ;; esac
        done
        for path in $paths; do
            # Recreate the parent directory to preserve the relative path.
            parent=${path%/*}
            [ "$parent" = "$path" ] || mkdir -p "$dest/$parent"
            # Remove the destination first. Otherwise cp -a can nest
            # directories or follow an existing link outside the tree.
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

    # Reject invalid transcript values before copying any files.
    _dr_agy_mode || return 1

    # Wait briefly for the agent to exit. Closing a window can leave the
    # process running for a short time.
    dr_agent_mem_quiesce_wait || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_warn "Antigravity conversations were not exported. The previous store is unchanged"
        if [ "$rc" -eq 1 ]; then
            printf '  %sAntigravity is running in %s.%s\n' \
                "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" >&2
            printf '  %sThe shared CLI server can run even when all windows are closed.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sIn the mound, run agy server stop. Or run dr-stop && dr-mem export on the host.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        else
            printf '  %sDraugr could not tell whether Antigravity is running.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sDraugr stopped the export to avoid an incomplete database copy.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        # Preserve the status so the caller can distinguish a busy agent
        # from a failed query.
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
    # A process can start and stop between queries. Compare all three lists
    # to catch changes to file contents.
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

    # Reject the same transcript values on import and export.
    _dr_agy_mode || return 1

    # Make sure that Antigravity is idle before replacing its databases.
    # Preserve the status if the query fails.
    dr_agent_mem_import_ready || return $?
    dr_mound_run "$(_dr_agy_state_script)" unpack "$stage" "$base"
}

# Reject a complete store because it includes credentials and local
# configuration. The default dr_agent_mem_host_dir returns no directory, so
# dr-mem import --from-host prints dr_agent_mem_host_hint before this
# function runs.
dr_agent_mem_prepare_source() {
    local source=$1 dest=$2 name
    _dr_agy_mode || return 1
    # Look for credentials and local files in both layouts. A raw store
    # keeps them at the top level. An export starts at .gemini, one level
    # above antigravity-cli/.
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

# Report every transferred path under antigravity-cli as conversation data.
# cache/conversation_metadata.json includes previews. Omit config/projects
# because a project record contains a name and ID without conversation text.
# tests/mem.bats covers both cases.
dr_agent_mem_transcript_paths() {
    printf '%s\n' antigravity-cli/conversations antigravity-cli/media_cas \
        antigravity-cli/conversation_summaries.db \
        antigravity-cli/conversation_summaries.db-wal \
        antigravity-cli/cache/last_conversations.json \
        antigravity-cli/cache/conversation_metadata.json \
        antigravity-cli/cache/agent_view_working_set.json
}

# Ask agy for the number of conversations. One conversation can include
# several files, such as a database and images.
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

# Keep the default dr_agent_mem_host_dir. The host databases combine
# projects and Draugr cannot select one project.
dr_agent_mem_host_hint() {
    printf 'The Antigravity store holds conversations for every directory you have opened. Run dr-mem import --source with a directory that holds conversations for this project.'
}

# ---------------------------------------------------------------------------
# Plugins
# ---------------------------------------------------------------------------
#
# Antigravity installs packages from the Claude library. See
# dr_claude_seed_dir in lib/common.sh and the commands in
# lib/plugins/antigravity.sh.
# agy plugin install and list ignore ANTIGRAVITY_PLUGIN_CLI_CONFIG_DIR and
# use ~/.gemini/config. No cache or seed variable selects a library, so
# Draugr runs agy plugin install when you attach.
dr_agent_plugin_supported() { return 0; }

# When you attach, install enabled plugins and remove disabled plugins that
# Draugr installed. Leave manual installations alone during removal.
# Skip current packages. In tests, listing plugins took 0.2 seconds.
# Reinstallation reported "replaced existing installation" and took 0.5
# seconds for a small plugin or 2.7 seconds for 14 skills and a hook.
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
            dr_error "Draugr cannot install the enabled Antigravity plugins. The Claude plugin library is missing."
            return 1
        }
        mount=$(dr_path_mound "$mount") || {
            dr_error "the Claude plugin library is not on a Windows drive"
            return 1
        }
    fi

    # List the plugins to keep so the final pass can remove the others.
    _dr_agy_plugin_helpers
    # Use the mounted manifest to compare each package with the requested
    # commit.
    [ -z "$rows" ] || printf '_dr_agy_manifest=%s\n' \
        "$(dr_shquote "$mount/installed_plugins.json")"
    printf '_dr_keep=""\n'
    while IFS=$'\t' read -r name version sha path; do
        [ -n "$name" ] || continue
        printf '_dr_keep="$_dr_keep %s"\n' "$(dr_shquote "$name")"
        # installed_plugins.json uses <plugin>@<marketplace> as the key.
        # Read it from cache/<marketplace>/<plugin>/<version>. The name agy
        # registers can differ from the Claude manifest.
        printf '_dr_agy_install %s %s %s %s %s\n' \
            "$(dr_shquote "$name")" "$(dr_shquote "$version $sha")" \
            "$(dr_shquote "$mount/$path")" \
            "$(dr_shquote "$(printf '%s' "$path" |
                awk -F/ 'NF >= 4 { printf "%s@%s", $3, $2 }')")" \
            "$(dr_shquote "$sha")"
    done <<< "$rows"
    printf '_dr_agy_sweep "$_dr_keep"\n'
}

# Define the helpers once in the startup file. Store the installed version
# and commit in ~/.draugr, outside the directories that agy manages.
# agy plugin uninstall returns 1 for an absent plugin. List installed
# plugins before removing any.
_dr_agy_plugin_helpers() {
    cat <<'SH'
_dr_agy_dir="$HOME/.draugr/agy-plugins"

# Track the query status separately. An empty list means no plugins are
# installed. Treating a failed query as an empty list once erased records
# for installed plugins.
_dr_agy_refresh() {
    # Clear the previous list before each query. If the query fails,
    # _dr_agy_ok prevents removals and the empty list forces installation.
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
        printf '%s\n' "draugr: the mount can still point to an older version of the library." >&2
        printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
        exit 1
    fi
    # A mount can still show an older package after a library update.
    # Compare commits before installation. Recording the new commit for old
    # files can cause every later installation to skip a fix.
    if [ -n "$_key" ] && [ -n "$_sha" ]; then
        _have=$(jq -r --arg k "$_key" '.plugins[$k][0].gitCommitSha // ""' \
                "$_dr_agy_manifest" 2>/dev/null)
        if [ -z "$_have" ]; then
            printf '%s\n' "draugr: the mounted library records no commit for $_n." >&2
            printf '%s\n' "draugr: make sure the Claude library records the commit. Then run dr-plugin sync on the host." >&2
            exit 1
        fi
        if [ "$_have" != "$_sha" ]; then
            printf '%s\n' "draugr: the mounted copy of $_n uses commit $_have. Draugr expected $_sha." >&2
            printf '%s\n' "draugr: this mound uses a different copy of the library." >&2
            printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
            exit 1
        fi
    fi
    # Skip installation only if the record matches and agy lists the plugin.
    # Someone can remove a plugin manually. A failed query also triggers
    # reinstallation.
    if [ -f "$_dr_agy_dir/$_n" ] \
        && [ "$(cat "$_dr_agy_dir/$_n")" = "$_stamp" ] \
        && _dr_agy_listed "$_n"; then
        return 0
    fi
    if ! agy plugin install "$_src" >/dev/null 2>&1; then
        printf '%s\n' "draugr: could not install the plugin $_n from $_src" >&2
        exit 1
    fi
    # Report a name mismatch. Draugr cannot remove a plugin under the wrong
    # name.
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
    # If the query failed, preserve all records. Without them, Draugr can no
    # longer identify the plugins it installed.
    if [ "$_dr_agy_ok" != 1 ]; then
        printf '%s\n' "draugr: skipped plugin removal because the list of installed plugins is unavailable." >&2
        printf '%s\n' "draugr: kept the records and will try again when you attach." >&2
        return 0
    fi
    for _f in "$_dr_agy_dir"/*; do
        [ -f "$_f" ] || continue
        _n=${_f##*/}
        case " $1 " in *" $_n "*) continue ;; esac
        if _dr_agy_listed "$_n"; then
            # If removal fails, keep the record so Draugr can try again. The
            # plugin and its hooks can still run.
            if ! agy plugin uninstall "$_n" >/dev/null 2>&1; then
                printf '%s\n' "draugr: could not remove the plugin $_n" >&2
                printf '%s\n' "draugr: kept the record and will try again when you attach." >&2
                continue
            fi
        fi
        rm -f "$_f"
    done
}
SH
}
