# shellcheck shell=bash
#
# Adapt the Codex CLI to the Draugr agent interface.
# shellcheck disable=SC2016
# Keep "$1" inside single quotes in scripts that run in the mound.
# The host passes the text to the mound shell. See dr_mound_sh.
#
# The file layout comes from tests with codex-cli 0.167.2 in the
# image that sbx create codex uses.
#
# Codex keeps context in its home directory. A mound normally has one
# repository, while a Codex home on the host can span projects.
# An export holds generated memories and session data. Older images
# use JSONL transcripts. This image also uses databases and indexes.
# An import preserves the mound's configuration and memory setting.

# --- the module interface ---------------------------------------------------

dr_agent_mem_supported() { return 0; }
dr_agent_mem_label()     { printf 'Codex'; }

# All paths are relative to CODEX_HOME in the mound. dr-mem creates
# the parent of dr_agent_mem_dir. With memories/ here, the transfer
# uses .codex/ as its base directory.
_dr_codex_home() { printf '%s' "${DR_CODEX_HOME:-$DR_MOUND_HOME/.codex}"; }

dr_agent_mem_dir()    { printf '%s/memories' "$(_dr_codex_home)"; }
dr_agent_mem_survey() { _dr_codex_home; }

# Read the Codex home in use. Apply the CODEX_HOME override from attach
# so dr-mem finds the same context outside that session.
#
# Return 0 for a known layout, 1 for an unsupported layout, or 2 if a
# probe fails. See "Pattern: a reporter with three answers" in
# docs/HACKING.md. An older probe hid the sbx startup error and made
# a failed request look like an unsupported layout.
dr_agent_mem_init() {
    local home entry sql pairs layout
    local entries=()
    home=$(dr_mound_sh 'printf "%s" "${CODEX_HOME:-/home/agent/.codex}"') || return 2
    pairs=$(dr_env_pairs) || return 1
    if [ -n "$pairs" ]; then mapfile -t entries <<< "$pairs"; fi
    for entry in "${entries[@]}"; do
        case "$entry" in CODEX_HOME=*) home=${entry#*=} ;; esac
    done
    case "$home" in /*) ;; *) dr_error "Codex home is not an absolute path"; return 1 ;; esac
    DR_CODEX_HOME=$home
    # Reject a separate database location. The export can otherwise
    # report success while copying from an empty default directory.
    sql=$(dr_mound_sh 'printf "%s" "${CODEX_SQLITE_HOME:-}"') || return 2
    for entry in "${entries[@]}"; do
        case "$entry" in CODEX_SQLITE_HOME=*) sql=${entry#*=} ;; esac
    done
    if [ -n "$sql" ] && [ "$sql" != "$home" ]; then
        dr_error "Draugr cannot transfer context with a separate CODEX_SQLITE_HOME"
        return 1
    fi
    # Reject any reference to sqlite_home, including quoted keys and
    # profiles. This check searches for the name without parsing TOML.
    case "${DRAUGR_AGENT_ARGS:-}" in
        *sqlite_home*) dr_error "Draugr cannot transfer context with sqlite_home in Codex arguments"; return 1 ;;
    esac
    #
    # Read the layout from stdout. A failed sbx exec and the old
    # script for a missing config.toml both returned 1. That made a
    # failed request look like the default layout. Only the script
    # prints the layout words.
    layout=$(dr_mound_sh '[ -e "$1/config.toml" ] || { printf default; exit 0; }
        grep -q sqlite_home "$1/config.toml"
        case $? in 0) printf custom ;; 1) printf default ;; *) printf unknown ;; esac' \
        "$home") || layout=
    case "$layout" in
        custom)  dr_error "Draugr cannot transfer context with a custom sqlite_home setting"; return 1 ;;
        default) return 0 ;;
        *)       dr_error "could not inspect Codex configuration for its database location"; return 2 ;;
    esac
}

# dr_agent_mem_quiesce reports whether Codex is running.
#
# Keep the SQLite database and its write-ahead log (WAL) consistent
# with the transcripts. Stop Codex before copying. The caller also
# compares hashes around the copy. Do not attach during the transfer
# because the probe cannot prevent another launcher from starting.
#
# Return 0 when Codex is idle, 1 when it is running, or 2 when the
# probe cannot tell. A missing pgrep gives 2.
dr_agent_mem_quiesce() {
    # pgrep returns 1 for no match and 2 or 3 for errors. Treat
    # only 1 as an idle agent.
    dr_mound_sh 'command -v pgrep >/dev/null 2>&1 || exit 2
                 pgrep -x codex >/dev/null 2>&1
                 case $? in
                     0) exit 1 ;;
                     1) exit 0 ;;
                     *) exit 2 ;;
                 esac'
}

# Resolve DRAUGR_MEM_TRANSCRIPTS for this adapter and reject a value it
# cannot read, as the Claude Code module does. Print off or all.
#
# newest is accepted and does what all does. Codex keeps every session in
# one index and one thread-history database, so there is no single newest
# file to pick out of them. Exporting all of them gives more than was
# asked for, not less, and newest is the default.
#
# off was ignored until this existed, so a mound exported its whole
# session history to the host however the key was set.
_dr_codex_mode() {
    case "${DRAUGR_MEM_TRANSCRIPTS:-newest}" in
        off)        printf 'off' ;;
        newest|all) printf 'all' ;;
        *) dr_error "DRAUGR_MEM_TRANSCRIPTS is \"$DRAUGR_MEM_TRANSCRIPTS\". Use off, newest, or all."
           return 1 ;;
    esac
}

# dr_agent_mem_present <repo> reports whether there is context to export.
# A mound can hold session history even if Codex generated no memory.
#
# Ask for the full list whatever the transcript setting says. This is the
# probe behind the warning about unexported work, and off must not make a
# mound full of sessions look empty to dr-rm.
dr_agent_mem_present() {
    dr_mound_sh "$(_dr_codex_state_script)" present all "$(_dr_codex_home)"
}

# dr_agent_mem_list <repo> prints the names and hashes of the files that
# pack copies. Return an error if the probe fails so the caller can
# distinguish a failure from an empty mound.
dr_agent_mem_list() {
    local mode
    mode=$(_dr_codex_mode) || return 1
    dr_mound_sh "$(_dr_codex_state_script)" list "$mode" "$(_dr_codex_home)"
}

# Use the same file selection in both directions. Reject links before
# copying. Leave out credentials and databases outside the list.
_dr_codex_state_script() {
    cat <<'SH'
set -eu
action=$1; mode=$2; src=$3; dest=${4:-}
if [ ! -d "$src" ]; then
    [ "$action" = list ] && exit 0
    exit 1
fi
[ ! -L "$src" ] || exit 1
cd "$src"

# Select these paths for a one-repository mound. A full host home can
# also hold credentials and context for other projects.
items() {
    for dir in memories memories_v2 sessions archived_sessions; do
        [ ! -e "$dir" ] && [ ! -L "$dir" ] || printf '%s\n' "$dir"
    done
    for db in state_*.sqlite thread_history_*.sqlite memories_*.sqlite goals_*.sqlite queue_*.sqlite; do
        [ ! -e "$db" ] && [ ! -L "$db" ] && continue
        # Make sure the root name is safe before word splitting.
        case "$db" in *[!A-Za-z0-9_.-]*) exit 1 ;; esac
        printf '%s\n' "$db"
        [ ! -e "$db-wal" ] && [ ! -L "$db-wal" ] || printf '%s\n' "$db-wal"
    done
    for file in session_index.jsonl history.jsonl; do
        [ ! -e "$file" ] && [ ! -L "$file" ] || printf '%s\n' "$file"
    done
    return 0
}

# Report whether a selected root holds conversations rather than memory.
# These are the names dr_agent_mem_transcript_paths reports, so the two
# lists cannot drift: what dr-mem calls a transcript is what off leaves
# behind.
is_transcript() {
    case "$1" in
        sessions|archived_sessions) return 0 ;;
        session_index.jsonl|history.jsonl) return 0 ;;
        thread_history_*.sqlite|thread_history_*.sqlite-wal) return 0 ;;
    esac
    return 1
}

# Accept only simple names for the selected roots. Allow spaces in
# child paths, but reject line breaks and names that sha256sum escapes.
paths=$(items)
for path in $paths; do
    case "$path" in *[!A-Za-z0-9_.-]*) exit 1 ;; esac
    [ ! -L "$path" ] || exit 1
    bad=$(find "$path" \( -type l -o ! -type f -a ! -type d \) -print -quit)
    [ -z "$bad" ] || exit 1
    bad=$(find "$path" -name '*[[:cntrl:]\\]*' -print -quit)
    [ -z "$bad" ] || exit 1
done

# What this transfer moves. DRAUGR_MEM_TRANSCRIPTS=off keeps the
# conversation files out of it and still moves the memory, which Codex
# holds in separate directories and databases.
#
# present deliberately reads the full list instead. It is the probe behind
# the warning about unexported work, and a privacy setting must not make a
# mound full of sessions look empty to dr-rm.
selected=$paths
if [ "$mode" = off ]; then
    selected=$(for path in $paths; do
        is_transcript "$path" || printf '%s\n' "$path"
    done)
fi

case "$action" in
    present) [ -n "$paths" ] ;;
    list)
        # Keep NUL separators until sha256sum reads the list.
        # The shell only splits the fixed root names above.
        { for path in $selected; do find "$path" -type f -print0; done; } |
            sort -z | xargs -0 -r sha256sum
        ;;
    pack)
        mkdir -p "$dest"
        for path in $selected; do cp -a "$path" "$dest/"; done
        printf 'format=2\n' > "$dest/.draugr-codex-state"
        ;;
    unpack)
        # Remove the WAL and shared-memory index for the old database.
        [ ! -L "$dest" ] || exit 1
        mkdir -p "$dest"
        for path in $selected; do
            case "$path" in
                *.sqlite) rm -f "$dest/$path-wal" "$dest/$path-shm" ;;
                memories|memories_v2|sessions|archived_sessions) rm -rf "$dest/$path" ;;
            esac
            # Remove the old file or link before copying. A link can
            # point into another mounted directory.
            case "$path" in
                memories|memories_v2|sessions|archived_sessions) ;;
                *) rm -f "$dest/$path" ;;
            esac
            cp -a "$path" "$dest/"
        done
        ;;
    *) exit 2 ;;
esac
SH
}

# dr_agent_mem_pack <repo> <stage> collects context in <stage>.
#
# Publish all files from one recovery point. If packing fails, keep
# the last complete store, including the saved conversation.
#
# Return 0 after packing, 1 if it is unsafe to pack, or 2 if a probe
# fails. Print the cause so the caller can report the status.
# See "Pattern: a reporter with three answers" in docs/HACKING.md.
dr_agent_mem_pack() {
    # Keep the shared adapter signature. Codex stores context by
    # home directory, so it only needs the second argument here.
    local stage=$2 home before after packed mode rc=0
    home=$(_dr_codex_home)

    # Read the transcript setting before anything is staged, so a value
    # this adapter cannot read never leaves a partial export behind.
    mode=$(_dr_codex_mode) || return 1

    # Wait briefly for the agent to exit before copying its context. Closing
    # a window can leave the process running for a short time.
    dr_agent_mem_quiesce_wait || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_warn "Codex context was not exported. The previous store is unchanged"
        if [ "$rc" -eq 1 ]; then
            # Codex can keep running after its window closes. One test
            # found a process after 40 idle minutes in a session that
            # started two sub-agents. The prior session had no sub-agents
            # and exported on exit. The test did not establish the cause.
            #
            # Stopping the mound ended the process. Two exports after a
            # stop were complete, with WAL files present in one of them.
            # DRAUGR_STOP_ON_EXIT handles this case in dr-go.
            printf '  %sCodex is running in %s. It can keep running after you detach.%s\n' \
                "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" >&2
            printf '  %sDraugr stopped the export to avoid copying databases in use.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sTo stop the mound and retry the export, run dr-stop && dr-mem export%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        else
            printf '  %sDraugr could not tell whether Codex is running.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sIt stopped the export because the database copy could be incomplete.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        # Keep the probe status so the caller can tell an active agent
        # from an unknown state.
        return "$rc"
    fi

    # Copy the WAL with the database to include recent writes.
    # SQLite rebuilds the shared-memory index, so leave it behind.
    # Return 2 if a command cannot list the files or pack them.
    before=$(dr_agent_mem_list) || return 2
    dr_mound_run 'rm -rf "$1"; mkdir -p "$1"' "$stage" || return 2
    dr_mound_run "$(_dr_codex_state_script)" pack "$mode" "$home" "$stage" || return 2
    # Probe again in case Codex started during the copy. If it did,
    # keep the staged files out of the store.
    dr_agent_mem_quiesce || return $?
    after=$(dr_agent_mem_list) || return 2
    # Read the stage with the same mode, so the three lists are comparable.
    packed=$(dr_mound_sh "$(_dr_codex_state_script)" list "$mode" "$stage") || return 2
    # The hashes can show changes from a process that started and
    # stopped between probes. Return 1 if the three lists differ.
    if [ "$before" != "$after" ] || [ "$before" != "$packed" ]; then
        dr_error "Codex context changed during export. The store is unchanged"
        return 1
    fi
}

# dr_agent_mem_unpack <repo> <stage> restores the packed files.
# Apply the same selection in the mound and preserve its provider,
# permissions, login, and feature choices.
dr_agent_mem_unpack() {
    # Keep $1 for the shared signature. This adapter uses the home path.
    local stage=$2 home
    home=$(_dr_codex_home)

    # Make sure that Codex is idle before replacing its files.
    # Preserve the probe status if the check fails.
    #
    # Restore everything the stage holds. DRAUGR_MEM_TRANSCRIPTS governs
    # what leaves a mound, and an export made before it was set to off
    # should still come back whole.
    dr_agent_mem_import_ready || return $?
    dr_mound_run "$(_dr_codex_state_script)" unpack all "$stage" "$home"
}

# A full host CODEX_HOME can hold multiple projects and sign-in files.
# Require a source directory that contains context for this project.
dr_agent_mem_prepare_source() {
    local source=$1 dest=$2 mode=${3:-source}
    if [ "$mode" = host ] || [ -e "$source/auth.json" ] || [ -e "$source/config.toml" ]; then
        dr_error "Draugr cannot import an entire Codex home"
        dr_warn "Run dr-mem import --source with a directory that contains context for this project."
        return 1
    fi
    if [ -e "$source/.draugr-codex-state" ] || [ -L "$source/.draugr-codex-state" ]; then
        [ ! -L "$source/.draugr-codex-state" ] || return 1
        grep -qx 'format=2' "$source/.draugr-codex-state" || return 1
    else
        dr_warn "Draugr cannot tell whether this source contains the full conversation."
    fi
    # Use the export file list to check and stage the source before
    # uploading it to the mound. Stage all of it, for the reason given in
    # dr_agent_mem_unpack. Note that $mode here is the import kind, source
    # or host, and not the transcript setting.
    sh -c "$(_dr_codex_state_script)" sh pack all "$source" "$dest"
}

# Wait for Codex to stop before restoring Markdown and database files.
# A background memory process can change both.
dr_agent_mem_import_ready() { dr_agent_mem_quiesce; }

# List the files that hold conversations and their indexes.
# dr-mem expands patterns against the store.
dr_agent_mem_transcript_paths() {
    printf '%s\n' sessions archived_sessions session_index.jsonl \
        history.jsonl 'thread_history_*.sqlite' 'thread_history_*.sqlite-wal'
}

# dr_agent_mem_status_extra <repo> shows whether Codex generates memory.
# Ask the CLI only while the mound is running.
dr_agent_mem_status_extra() {
    local state
    [ "$(dr_sandbox_state "$DRAUGR_SANDBOX")" = running ] || return 0

    # codex features list prints "<name> <stage> <effective>".
    # Read the last field for the current value, including any default
    # that is absent from config.toml.
    printf '\n%sgeneration%s\n' "$_DR_BOLD" "$_DR_OFF"
    state=$(dr_mound_sh 'codex features list 2>/dev/null | awk "\$1 == \"memories\" {print \$NF}"')
    case "$state" in
        true)  printf '  %-6s %son%s: Codex writes memories in this mound\n' \
                   memories "$_DR_GREEN" "$_DR_OFF" ;;
        false) printf '  %-6s %soff%s: Codex does not generate memories. Import keeps this setting.\n' \
                   memories "$_DR_YELLOW" "$_DR_OFF" ;;
        *)     printf '  %-6s %sunknown%s: Codex did not report the state of memory generation.\n' \
                   memories "$_DR_DIM" "$_DR_OFF" ;;
    esac
}

# --- the host side ----------------------------------------------------------

# dr_agent_mem_host_dir stays on the default, which finds nothing: never
# scan or hash a global host home just to report project memory status.

# A host database can hold several projects. Draugr cannot select
# one project's context from that database.
dr_agent_mem_host_hint() {
    printf 'The Codex home can hold context for several projects. Run dr-mem import --source with a directory for this project.'
}

# dr_agent_secret names the credential that sbx keeps on the host.
# ChatGPT OAuth uses the plan. An API key uses separate billing.
dr_agent_secret() {
    [ -z "${DRAUGR_MODEL:-}" ] || return 1
    printf 'openai'
}

# dr_agent_signin prints the host command for Codex. The sbx help
# uses sbx secret set -g openai --oauth as its example. For Anthropic,
# sbx instead says "sign in from inside the Claude sandbox".
# Each adapter prints its own instructions.
dr_agent_signin() {
    printf 'Sign in with a ChatGPT plan:  sbx secret set -g %s --oauth\n' "$1"
    printf 'For separate API billing, use an API key:  echo "$KEY" | sbx secret set -g %s\n' "$1"
}

# ---------------------------------------------------------------------------
# Codex reads plugins from local marketplaces. The Claude Code
# cache and seed variables apply only to its own adapter, so
# dr_agent_plugin_cache_var, dr_agent_plugin_seed_var and
# dr_agent_plugin_cli stay on the defaults and report nothing.
#
# dr_agent_cred_files stays on the default, which carries nothing: sbx holds
# the openai credential, including its OAuth session, and injects it at
# creation, so a recreate costs no sign-in.
# ---------------------------------------------------------------------------

dr_agent_plugin_supported() { return 0; }

# ---------------------------------------------------------------------------
# Pass the local model provider as arguments for this invocation.
# ---------------------------------------------------------------------------
dr_agent_model_supported() {
    local version major minor
    version=$(dr_sbx --version 2>/dev/null) || return 1
    if [[ "$version" =~ ([0-9]+)\.([0-9]+)\.[0-9]+ ]]; then
        major=${BASH_REMATCH[1]}; minor=${BASH_REMATCH[2]}
        if [ "$major" -gt 0 ] || [ "$minor" -ge 53 ]; then return 0; fi
    fi
    # Older sbx can substitute the cloud provider when --model is selected.
    dr_error "Codex local providers require sbx 0.53 or later. Run sbx --version to see your version."
    return 1
}
dr_agent_model_env()       { return 0; }

# Use the local provider for this invocation. These arguments preserve
# the other sbx configuration and leave host credentials untouched.
dr_agent_model_args() {
    local url=${1%/} model=$2
    dr_agent_model_supported || return 1
    if [ -n "${DRAUGR_MODEL_FAST:-}" ] && [ "$DRAUGR_MODEL_FAST" != "$model" ]; then
        dr_warn "Draugr uses $model for the entire Codex session. It cannot select a separate fast model."
    fi
    case "$url" in */v1) ;; *) url+=/v1 ;; esac
    printf '%s\n' -c 'model_provider="draugr-local"' \
        -c "model=$(jq -Rn --arg v "$model" '$v')" \
        -c 'model_providers.draugr-local.name="Draugr local model"' \
        -c "model_providers.draugr-local.base_url=$(jq -Rn --arg v "$url" '$v')" \
        -c 'model_providers.draugr-local.wire_api="responses"' \
        -c 'model_providers.draugr-local.requires_openai_auth=false'
}

# The kit registers packages. Apply the recorded enable choices to
# this launch while preserving the provider, permissions, and sign-in.
dr_agent_launch_args() {
    local file="${DRAUGR_PLUGIN_STORE:-}/codex/seed/library.json"
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] && [ -f "$file" ] || return 0
    jq -r '(.plugins[] | "-c", ("plugins."+(.id|tojson)+".enabled="+(.enabled|tostring))),
        ((.removed // [])[] | "-c", ("plugins."+(.|tojson)+".enabled=false"))' "$file"
}

# dr_agent_session_env prints variables for each Codex session.
#
# sbx provides a Wayland clipboard bridge but leaves clipboard.textCopy
# off by default. Codex can report that it copied text even when the
# bridge sends nothing to the host clipboard. Set WAYLAND_DISPLAY=none
# so Codex uses OSC 52, a terminal command that copies text on the host.
# Tests used sbx 0.53.0, Codex 0.171.0, and Windows Terminal.
#
# This also disables image paste through sbx. If you enable
# clipboard.textCopy and clipboard.imagePaste, you can restore the
# Wayland display in DRAUGR_ENV, which takes precedence.
dr_agent_session_env() { printf 'WAYLAND_DISPLAY=none\n'; }

# dr-go puts resume --last before the other Codex arguments because
# resume is a subcommand. dr_agent_session_prepare can remove that
# pair when it finds no saved session. It keeps the other arguments.
dr_agent_continue_args() { printf '%s\n' resume --last; }

# These stay on the defaults:
#
#   dr_agent_workload_ref, dr_agent_command, dr_agent_kit_ref
#       sbx recognizes codex directly, and the program in the mound has the
#       same name. dr_kit_refs adds the generated plugin kit separately.
#   dr_agent_skills_attach
#       sbx mounts the shared store at ~/.agents/skills.
#   dr_agent_model_setup
#       dr_agent_model_args passes the endpoint to Codex with -c for this
#       session, so the startup file needs no command.
#   dr_agent_persona_path, dr_agent_persona_setup
#       Codex reads its instructions from the mounted repository.
#   dr_agent_plugin_attach
#       the generated kit installs Codex plugins when sbx creates the mound.
#   dr_agent_session_flags
#       let Codex choose the session when Draugr cannot tell which
#       conversation applies to the current directory.

# Look for a session file first. A state database can hold sessions for
# several directories, so say unknown rather than guess, and let the caller
# keep the resume argument.
dr_agent_session_present() {
    dr_mound_sh 'command -v find >/dev/null 2>&1 || { printf "unknown\n"; exit 0; }
        for dir in sessions archived_sessions threads; do
            if [ -d "$1/$dir" ]; then
                found=$(find "$1/$dir" -type f -print -quit) || exit 1
                if [ -n "$found" ]; then printf "present\n"; exit 0; fi
            fi
        done
        for db in "$1"/state_*.sqlite; do
            if [ -f "$db" ]; then printf "unknown\n"; exit 0; fi
        done
        printf "none\n"' "$(_dr_codex_home)"
}

# Drop resume --last only when it has no explicit session ID, prompt,
# scope change, or unknown option.
# shellcheck disable=SC2034  # dr-go reads the prepared array and explanation.
dr_agent_session_prepare() {
    local repo=$1 state arg takes_value=
    shift
    DR_AGENT_SESSION_ARGS=("$@")
    DR_AGENT_SESSION_DROPPED=
    [ "${1:-}" = resume ] && [ "${2:-}" = --last ] || return 0
    shift 2
    for arg in "$@"; do
        if [ -n "$takes_value" ]; then takes_value=; continue; fi
        case "$arg" in
            -m|--model|-c|--config|-p|--profile|-s|--sandbox|-a|--ask-for-approval|--enable|--disable) takes_value=1 ;;
            --model=*|--config=*|--profile=*|--sandbox=*|--ask-for-approval=*) ;;
            --search|--no-alt-screen|--no-daemon|--oss|--dangerously-bypass-approvals-and-sandbox) ;;
            *) return 0 ;;
        esac
    done
    [ -z "$takes_value" ] || return 0
    dr_agent_mem_init || return 0
    state=$(dr_agent_session_present "$repo") || return 0
    if [ "$state" = none ]; then
        DR_AGENT_SESSION_ARGS=("$@")
        DR_AGENT_SESSION_DROPPED='resume --last'
    fi
}
