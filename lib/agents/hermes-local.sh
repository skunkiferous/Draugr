# shellcheck shell=bash
# shellcheck disable=SC2016
# Keep "$1" in single quotes for scripts that dr_mound_sh runs in the mound.
# See lib/common.sh.
#
# dr_agent_load selects this module for DRAUGR_AGENT=hermes-local. See
# lib/agents/default.sh for the interface.
#
# sbx reserves kit.shortcuts.<name> for built-in agents. For Hermes,
# dr_agent_workload_ref returns the published kit reference.
#
# Tests used Hermes Agent v1.0.4 and Ollama 0.32.14. Both "custom" and
# "ollama" worked. providers.py maps "ollama" to "custom", but hermes doctor
# reports "not a recognised provider" for the alias. Use "custom". It
# accepts ollama_num_ctx. Hermes requires at least 64000 tokens to run
# tools.

# The Docker workload uses schema v3, like the mixins that dr-init writes.
# It allows 16 hosts. If you bind a matching secret, the sbx proxy supplies
# credentials for Anthropic, OpenAI, OpenRouter or Copilot. The mixin blocks
# the cloud model services because deny rules take priority in v3.
DR_HERMES_WORKLOAD=${DR_HERMES_WORKLOAD:-docker.io/sbx/hermes-agent:latest}

dr_agent_workload_ref() { printf '%s' "$DR_HERMES_WORKLOAD"; }

# Draugr calls the local agent hermes-local. The program in the mound is
# hermes.
dr_agent_command() { printf 'hermes'; }

# Every Hermes project uses the same mixin from the Draugr installation.
dr_agent_kit_ref() {
    local dir="$DRAUGR_SHARE/hermes-local"
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# Set the model in config.yaml each time the user attaches. A port alone in
# DRAUGR_MODEL_URL needs the current WSL address. That address can change
# after a restart.
#
# Hermes v1.0.4 ignores CUSTOM_BASE_URL. With only that variable and
# provider "custom", Hermes reported "provider 'custom' resolved without
# credentials". No flag sets the address.
#
# On startup, the workload can write a cloud provider and URL for a bound
# secret. Set the provider and model in the file too. Flags affect only the
# current command.
dr_agent_model_setup() {
    local url=${1%/} model=$2
    [ -n "$url" ] || return 0
    case "$url" in */v1) ;; *) url+=/v1 ;; esac

    # hermes doctor recognizes "custom" but does not expand the "ollama"
    # alias.
    dr_hermes_set provider model.provider custom
    dr_hermes_set endpoint model.base_url "$url"
    [ -z "$model" ] || dr_hermes_set model model.default "$model"

    # Match num_ctx in the Modelfile. Ollama allocates the KV cache when it
    # loads the model. A different value forces a reload.
    [ -z "${DRAUGR_MODEL_CTX:-}" ] ||
        dr_hermes_set "context window" model.ollama_num_ctx "$DRAUGR_MODEL_CTX"
}

# dr_hermes_set <what> <key> <value> prints one startup command. On success,
# suppress the output. If a write fails, exit the interactive shell before
# Hermes can start with an old server address.
dr_hermes_set() {
    printf 'hermes config set %s %s >/dev/null || { printf "%%s\\n" "draugr: could not set the Hermes %s" >&2; exit 1; }\n' \
        "$2" "$(dr_shquote "$3")" "$1"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# Hermes always needs a model server.
dr_agent_model_supported() { return 0; }

# dr_agent_model_setup writes the address to config.yaml.
dr_agent_model_env() { return 0; }

# Select the provider and model for this session. The startup commands set
# the address in config.yaml.
dr_agent_model_args() {
    local model=$2
    if [ -n "${DRAUGR_MODEL_FAST:-}" ] && [ "$DRAUGR_MODEL_FAST" != "$model" ]; then
        dr_warn "Draugr uses $model for the entire Hermes session. It cannot select a separate fast model."
    fi
    printf '%s\n' --provider custom -m "$model"
}

dr_agent_launch_args() { return 0; }

# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

# Both flags need a session that already exists.
dr_agent_session_flags() { printf '%s\n' --resume --continue; }

# Resume the most recent conversation.
dr_agent_continue_args() { printf '%s\n' --continue; }

# Use hermes sessions stats. In a test, ~/.hermes/sessions was empty and
# hermes sessions list reported "No sessions found" despite three sessions
# in state.db. If sbx exec fails, keep the request to resume.
dr_agent_session_present() {
    dr_mound_sh 'n=$(hermes sessions stats 2>/dev/null |
                     sed -n "s/^Total sessions: *\([0-9][0-9]*\).*/\1/p" | head -1)
                 if [ -z "$n" ]; then printf "unknown\n"
                 elif [ "$n" -gt 0 ]; then printf "present\n"
                 else printf "none\n"; fi'
}

# shellcheck disable=SC2034  # dr-go reads the prepared array and explanation.
dr_agent_session_prepare() {
    shift
    DR_AGENT_SESSION_ARGS=("$@")
    DR_AGENT_SESSION_DROPPED=
}

dr_agent_session_env() { return 0; }

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------

# The local model needs no vendor credentials. Return 1 so dr-doctor skips
# sign-in advice.
dr_agent_secret() { return 1; }

# dr-doctor expects at least one line under the agent heading.
dr_agent_signin() {
    printf 'This agent needs no sign-in. The model runs on this machine.\n'
    printf 'Set DRAUGR_MODEL to the Ollama model and DRAUGR_MODEL_URL to the proxy port.\n'
    printf 'The hermes-local kit blocks cloud model services.\n'
    printf 'You need no cloud API key for this model.\n'
}

# Memory, skills and conversations
#
# Hermes stores all sessions and notes under ~/.hermes. Each mound has its
# own home. On the host, dr-mem stores exports by repository, so the user
# can import one project's memory into another.
#
# Use the same layout as the Claude Code export.
#
#   <packed>/*.md                     Notes such as memories/USER.md
#   <packed>/skills/<group>/<skill>/  Learned skills only
#   <packed>/conversation/state.db    All sessions and the optional -wal
#
# Reserve skills and conversation at the root. The bundled manifest lists
# <skill>:<hash> for each skill in the image. Skip those 3.7 MB of skills,
# SOUL.md, plugins, runtime files, locks, caches and .disk_reserve.

dr_agent_mem_supported() { return 0; }
dr_agent_mem_label() { printf '%s' 'Hermes Agent'; }

# dr-mem creates the parent of this path. Keep config.yaml and state.db
# outside the notes directory that the import replaces.
dr_agent_mem_dir() { printf '%s/.hermes/memories' "$DR_MOUND_HOME"; }

# List ~/.hermes when memories/ is missing, so a wrong path is visible.
dr_agent_mem_survey() { printf '%s/.hermes' "$DR_MOUND_HOME"; }

# These operations share one script that runs in the mound under POSIX sh.
_dr_hermes_state_script() {
    cat <<'SH'
set -eu
action=$1; mode=$2; home=$3; stage=${4:-}
H="$home/.hermes"
mem="$H/memories"
man="$H/skills/.bundled_manifest"

# List each learned skill as <group>/<skill>. Without the manifest, omit all
# skills because we cannot identify the bundled ones. Skip names outside the
# allowed character set.
learned() {
    if [ ! -d "$H/skills" ] || [ ! -f "$man" ]; then return 0; fi
    for g in "$H"/skills/*/; do
        if [ ! -d "$g" ]; then continue; fi
        gn=${g%/}; gn=${gn##*/}
        case "$gn" in .*|*[!A-Za-z0-9_.-]*) continue ;; esac
        for s in "$g"*/; do
            if [ ! -d "$s" ]; then continue; fi
            sn=${s%/}; sn=${sn##*/}
            case "$sn" in .*|*[!A-Za-z0-9_.-]*) continue ;; esac
            if cut -d: -f1 "$man" | grep -qx "$sn"; then continue; fi
            printf '%s/%s\n' "$gn" "$sn"
        done
    done
}

# Include the write-ahead log (-wal). It can contain a whole session that
# SQLite still needs to write to state.db. One test found a 544 KB database
# and a 1.2 MB log. SQLite rebuilds -shm from the log.
#
# Hermes stores all sessions together. Its import command accepts only
# Claude Code and Codex exports. Draugr cannot restore one session from
# JSONL, so "newest" exports the same files as "all".
dbs() {
    if [ "$mode" = off ]; then return 0; fi
    for f in state.db state.db-wal; do
        if [ -f "$H/$f" ]; then printf '%s\n' "$f"; fi
    done
}

# List paths relative to memories/. Skip the running agent's empty lock
# files.
notes() {
    if [ ! -d "$mem" ]; then return 0; fi
    (cd "$mem" && find . -type f ! -name '*.lock' -printf '%P\n' | sort)
}

case "$action" in
quiesce)
    # The gateway keeps state.db open. Look for open notes and database
    # files in the same scan.
    if [ ! -d /proc/self/fd ]; then exit 2; fi
    found=0
    for d in /proc/[0-9]*/fd; do
        for f in "$d"/*; do
            if [ ! -e "$f" ]; then continue; fi
            t=$(readlink "$f" 2>/dev/null) || continue
            case "$t" in
                "$H"/state.db*) found=1 ;;
                "$mem"/*)       found=1 ;;
            esac
        done
    done
    if [ "$found" = 0 ]; then exit 0; fi
    exit 1
    ;;
present)
    if [ -n "$(notes)" ]; then exit 0; fi
    if [ -n "$(learned)" ]; then exit 0; fi
    if [ -n "$(dbs)" ]; then exit 0; fi
    exit 1
    ;;
list)
    notes | while IFS= read -r n; do
        if [ -z "$n" ]; then continue; fi
        printf '%s  %s\n' "$(sha256sum < "$mem/$n" | cut -d' ' -f1)" "$n"
    done
    learned | while IFS= read -r n; do
        if [ -z "$n" ]; then continue; fi
        (cd "$H/skills/$n" && find . -type f -printf '%P\n' | sort) |
        while IFS= read -r p; do
            printf '%s  skills/%s/%s\n' \
                "$(sha256sum < "$H/skills/$n/$p" | cut -d' ' -f1)" "$n" "$p"
        done
    done
    dbs | while IFS= read -r f; do
        if [ -z "$f" ]; then continue; fi
        printf '%s  conversation/%s\n' \
            "$(sha256sum < "$H/$f" | cut -d' ' -f1)" "$f"
    done
    ;;
pack)
    rm -rf "$stage"; mkdir -p "$stage"

    # Refuse symbolic links before copying. In tests with sbx 0.53.0, a link
    # stopped extraction with "a required privilege is not held by the
    # client" and status 1, after copying a varying number of files.
    if [ -d "$mem" ] && [ -n "$(find "$mem" -type l 2>/dev/null | head -1)" ]; then
        printf 'Memory contains a symbolic link. Copying stops at the link.\n' >&2
        exit 4
    fi
    for n in skills conversation; do
        if [ -e "$mem/$n" ]; then
            printf 'Memory contains an entry named %s. The export reserves this name for a directory.\n' \
                "$n" >&2
            exit 3
        fi
    done

    notes | while IFS= read -r n; do
        if [ -z "$n" ]; then continue; fi
        mkdir -p "$stage/$(dirname "$n")"
        cp -a "$mem/$n" "$stage/$n"
    done
    learned | while IFS= read -r n; do
        if [ -z "$n" ]; then continue; fi
        if [ -n "$(find "$H/skills/$n" -type l 2>/dev/null | head -1)" ]; then
            printf 'A learned skill contains a symbolic link. Copying stops at the link.\n' >&2
            exit 4
        fi
        mkdir -p "$stage/skills/${n%/*}"
        cp -a "$H/skills/$n" "$stage/skills/${n%/*}/"
    done
    dbs | while IFS= read -r f; do
        if [ -z "$f" ]; then continue; fi
        mkdir -p "$stage/conversation"
        cp -a "$H/$f" "$stage/conversation/$f"
    done
    ;;
unpack)
    mkdir -p "$H"

    # Validate the entire layout before removing or copying files. The root
    # holds notes. Each learned skill belongs in skills/<group>/<skill>/.
    # Only state.db and its optional state.db-wal belong in conversation/.
    #
    # The import copies conversation/ directly into ~/.hermes. An unexpected
    # entry here can replace config.yaml, change the model server or
    # overwrite plugins.
    if [ -d "$stage/conversation" ]; then
        bad=$(cd "$stage/conversation" && find . -mindepth 1 \
            ! -path './state.db' ! -path './state.db-wal' -printf '%P\n' |
            head -1)
        if [ -n "$bad" ]; then
            printf 'Unexpected entry at conversation/%s. Only state.db and state.db-wal are allowed.\n' \
                "$bad" >&2
            exit 5
        fi
        if [ ! -f "$stage/conversation/state.db" ]; then
            printf 'The import lacks conversation/state.db.\n' >&2
            exit 5
        fi
    fi
    if [ -d "$stage/skills" ]; then
        # Require directories for groups and skills. A file at either level
        # can overwrite a bundled file such as DESCRIPTION.md.
        bad=$(cd "$stage/skills" && find . -mindepth 1 -maxdepth 2 \
            ! -type d -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            printf 'The import contains skills/%s outside a skill directory.\n' "$bad" >&2
            exit 5
        fi
        if [ -f "$man" ]; then
            for g in "$stage"/skills/*/; do
                if [ ! -d "$g" ]; then continue; fi
                for s in "$g"*/; do
                    if [ ! -d "$s" ]; then continue; fi
                    sn=${s%/}; sn=${sn##*/}
                    if cut -d: -f1 "$man" | grep -qx "$sn"; then
                        printf 'The imported skill %s has the same name as a bundled skill.\n' \
                            "$sn" >&2
                        exit 5
                    fi
                done
            done
        fi
    fi

    # Replace all notes, even if the import contains none.
    rm -rf "$mem"; mkdir -p "$mem"
    (cd "$stage" && find . -maxdepth 1 -mindepth 1 \
        ! -name skills ! -name conversation -exec cp -a {} "$mem/" \;)

    # Merge learned skills into the existing tree to keep the bundled
    # skills.
    if [ -d "$stage/skills" ]; then
        (cd "$stage/skills" && find . -maxdepth 1 -mindepth 1 -type d |
         while IFS= read -r g; do
            mkdir -p "$H/skills/${g#./}"
            (cd "$g" && find . -maxdepth 1 -mindepth 1 \
                -exec cp -a {} "$H/skills/${g#./}/" \;)
         done)
    fi

    # An incoming state.db replaces all sessions. Remove the old -wal and
    # -shm first because they belong to the previous database. If the export
    # omitted sessions, keep the existing database and its files.
    if [ -f "$stage/conversation/state.db" ]; then
        rm -f "$H/state.db" "$H/state.db-wal" "$H/state.db-shm"
        (cd "$stage/conversation" && find . -maxdepth 1 -mindepth 1 \
            -exec cp -a {} "$H/" \;)
    fi
    ;;
*) exit 64 ;;
esac
SH
}

# Reject an unknown value before the transfer, as the Claude Code module does.
_dr_hermes_mode() {
    case "${DRAUGR_MEM_TRANSCRIPTS:-newest}" in
        off|newest|all) printf '%s' "${DRAUGR_MEM_TRANSCRIPTS:-newest}" ;;
        *) dr_error "DRAUGR_MEM_TRANSCRIPTS is \"$DRAUGR_MEM_TRANSCRIPTS\". Use off, newest, or all."
           return 1 ;;
    esac
}

# Pass the action, transcript mode and mound home. Ignore the repository
# argument because Hermes shares memory across the mound.
_dr_hermes_state() {
    local action=$1 mode
    shift 2
    mode=$(_dr_hermes_mode) || return 1
    dr_mound_sh "$(_dr_hermes_state_script)" \
        "$action" "$mode" "$DR_MOUND_HOME" "$@"
}

# Return 0 when no writer is found, 1 when one is found, or 2 when the probe
# cannot answer. See "Pattern: a reporter with three answers" in docs/HACKING.md.
dr_agent_mem_quiesce() { _dr_hermes_state quiesce "$1"; }

dr_agent_mem_present() { _dr_hermes_state present "$1"; }
dr_agent_mem_list()    { _dr_hermes_state list "$1"; }

# Name the directory that dr-mem puts in its host cleanup command.
dr_agent_mem_transcript_paths() { printf 'conversation\n'; }

# dr_agent_mem_pack <repo> <stage> checks for a writer before and after the
# copy, then compares the hashes to catch a write between the two checks.
# Return 0 for a complete copy, 1 when it is unsafe, or 2 when a step cannot
# answer.
dr_agent_mem_pack() {
    local repo=$1 stage=$2 before after rc=0
    # Wait for the agent to exit before copying. After the copy, look for
    # active writers immediately.
    dr_agent_mem_quiesce_wait "$repo" || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_warn "Export stopped. The previous copy stays in the store"
        if [ "$rc" -eq 1 ]; then
            printf '  %sHermes Agent is running in %s, or its gateway has the session store open.%s\n' \
                "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" >&2
            printf '  %sLeave the agent. Then run dr-mem export.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        else
            printf '  %sDraugr could not tell whether a process was writing to the session store.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        return "$rc"
    fi

    # Warn once that the export includes every session.
    if [ "$(_dr_hermes_mode)" = newest ]; then
        dr_info "Hermes stores all sessions in one database. This export includes all sessions."
    fi

    # Compare hashes before and after the copy. Return 2 if a step fails and
    # 1 if the files changed.
    before=$(dr_agent_mem_list "$repo") || return 2
    _dr_hermes_state pack "$repo" "$stage" || return 2
    dr_agent_mem_quiesce "$repo" || return $?
    after=$(dr_agent_mem_list "$repo") || return 2
    if [ "$before" != "$after" ]; then
        dr_error "Memory or sessions changed during export. Draugr kept the previous copy."
        return 1
    fi
}

# dr_agent_mem_unpack <repo> <stage> imports the prepared files.
dr_agent_mem_unpack() {
    local repo=$1 stage=$2
    dr_agent_mem_import_ready "$repo" || return $?
    _dr_hermes_state unpack "$repo" "$stage"
}

# _dr_hermes_layout_check <tree> rejects unexpected paths before upload.
# Repeat the inspection in the mound, where the bundled manifest identifies
# skills that an import must leave intact.
_dr_hermes_layout_check() {
    local tree=$1 bad
    if [ -d "$tree/conversation" ]; then
        bad=$(cd "$tree/conversation" && find . -mindepth 1 \
            ! -path './state.db' ! -path './state.db-wal' -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            dr_error "Unexpected entry at conversation/$bad. Only state.db and state.db-wal are allowed."
            return 1
        fi
        if [ ! -f "$tree/conversation/state.db" ]; then
            dr_error "The import lacks conversation/state.db."
            return 1
        fi
    fi
    if [ -d "$tree/skills" ]; then
        bad=$(cd "$tree/skills" && find . -mindepth 1 -maxdepth 2 \
            ! -type d -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            dr_error "The import contains skills/$bad outside a skill directory."
            return 1
        fi
    fi
    return 0
}

# Reject links and unexpected paths before the source reaches staging.
dr_agent_mem_prepare_source() {
    dr_incoming_validate_tree "$1" || return 1
    _dr_hermes_layout_check "$1" || return 1
    mkdir -p "$2"
    cp -a "$1/." "$2/"
}

# Stop if a process has the files open.
dr_agent_mem_import_ready() { dr_agent_mem_quiesce "${1:-$DR_REPO}"; }
dr_agent_mem_init() { return 0; }

# Look for the host's Hermes notes in the Windows profile and in WSL. The
# path is independent of the repository.
dr_agent_mem_host_dir() {
    local userprofile candidate

    # Ask Windows for the profile directory rather than assuming its name.
    if command -v cmd.exe >/dev/null 2>&1; then
        userprofile=$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r\n')
        if [ -n "$userprofile" ] && [ "$userprofile" != '%USERPROFILE%' ]; then
            candidate="$(dr_path_from_win "$userprofile")/.hermes/memories"
            [ -d "$candidate" ] && { printf '%s' "$candidate"; return 0; }
        fi
    fi

    candidate="$HOME/.hermes/memories"
    [ -d "$candidate" ] && { printf '%s' "$candidate"; return 0; }

    return 1
}

# Show both locations so the user can spot a different installation path.
dr_agent_mem_host_hint() {
    printf 'Looked in ~/.hermes/memories in WSL and in the Windows profile.'
}

# Explain that an import with a database replaces every session in this
# mound.
dr_agent_mem_status_extra() {
    printf '\n%sscope%s\n' "$_DR_BOLD" "$_DR_OFF"
    printf '  %-12s %s\n' mound "$DR_MOUND_HOME/.hermes"
    printf '  %-12s %s\n' memory 'shared by all sessions in this mound'
    printf '  %-12s %s\n' sessions 'an import with state.db replaces all sessions'
}

# Persona
#
# Hermes reads ~/.hermes/SOUL.md on startup. If the user supplies
# ~/.config/draugr/hermes-local/SOUL.md, copy it into each mound. Never
# export changes to the host through dr-mem.

# dr-status uses this path even when the file is absent.
dr_agent_persona_path() {
    printf '%s/hermes-local/SOUL.md' "$DR_CONFIG_USER"
}

# Limit the size because the entire persona travels as one argument.
DR_HERMES_PERSONA_MAX=${DR_HERMES_PERSONA_MAX:-65536}

# Print commands for dr_attach_rc to run before Hermes starts. Encode the
# file in base64 to preserve quotes, backslashes, heredoc delimiters and
# percent signs.
dr_agent_persona_setup() {
    local src size b64
    src=$(dr_agent_persona_path)
    [ -f "$src" ] || return 0

    size=$(wc -c < "$src") || return 1

    # Keep the existing persona if the host file is empty.
    if [ "$size" -eq 0 ]; then
        dr_warn "$src is empty. Draugr left the persona in the mound unchanged."
        return 0
    fi
    if [ "$size" -gt "$DR_HERMES_PERSONA_MAX" ]; then
        dr_error "$src is $size bytes. The entire persona must fit in one command argument."
        printf '  %sShorten the file to %s bytes or less.%s\n' \
            "$_DR_DIM" "$DR_HERMES_PERSONA_MAX" "$_DR_OFF" >&2
        return 1
    fi

    b64=$(base64 -w0 < "$src") || { dr_error "could not read $src"; return 1; }

    # Expand $HOME in the mound as the agent user.
    printf 'mkdir -p "$HOME/.hermes"\n'
    printf 'printf %%s %s | base64 -d > "$HOME/.hermes/SOUL.md" || printf "%%s\\n" "draugr: could not write the Hermes persona" >&2\n' \
        "$(dr_shquote "$b64")"
}

# Plugins
#
# Hermes lists plugins with hermes plugins list --json. Its plugin manager
# cannot install, update, enable or remove plugins in this image. It reports
# "pm-runtime: packaged PM runtime is missing". See lib/plugins/hermes.sh
# for the tests and the workaround.
#
# dr-plugin search and add use the 3333 YAML entries in
# /opt/hermes-agent/app/plugin-catalog. Each entry specifies a commit ID.
# There is no marketplace to register.
#
# Hermes reads plugins only from ~/.hermes/plugins. Setting HERMES_HOME also
# moves memory and sessions. Copy the enabled plugins into the mound when
# the user attaches.
# A local model needs no credential at all, so there is nothing to carry.
dr_agent_cred_files() { return 1; }

dr_agent_plugin_supported() { return 0; }
dr_agent_plugin_cache_var() { return 1; }
dr_agent_plugin_seed_var()  { return 1; }
dr_agent_plugin_cli()       { return 1; }

# Copy enabled plugins and set the enabled list at each attach. Keep
# matching copies. Remove only plugins with a Draugr stamp so plugins that
# users installed by hand stay in place.
dr_agent_plugin_attach() {
    local root rows name sha mount
    # Read the receipt even when no plugins are enabled. dr_hermes_mount_dir
    # returns 1 in that case, but we still need to remove disabled plugins.
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 0
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 0
    root=${DRAUGR_PLUGIN_STORE%/}/hermes
    [ -f "$root/seed/library.json" ] || return 0
    rows=$(dr_hermes_enabled_rows "$root")
    if [ -n "$rows" ]; then
        mount=$(dr_path_mound "$root/seed") \
            || { dr_error "the Hermes plugin library is not on a Windows drive"; return 1; }
    fi

    # Report any failure to copy a plugin before the session starts.
    _dr_hermes_place_helpers
    printf 'mkdir -p "$HOME/.hermes/plugins"\n'
    printf '_dr_keep=""\n'
    while IFS=$'\t' read -r name sha; do
        [ -n "$name" ] || continue
        printf '_dr_keep="$_dr_keep %s"\n' "$(dr_shquote "$name")"
        printf '_dr_place %s %s %s\n' \
            "$(dr_shquote "$name")" "$(dr_shquote "$sha")" "$(dr_shquote "$mount/$name")"
    done <<< "$rows"
    printf '_dr_sweep "$_dr_keep"\n'
    printf 'hermes config set plugins.enabled %s >/dev/null || printf "%%s\\n" "draugr: could not enable the Hermes plugins" >&2\n' \
        "$(dr_shquote "$(_dr_hermes_enabled_json "$rows")")"
}

# Define the helpers once in the startup file.
_dr_hermes_place_helpers() {
    cat <<'SH'
_dr_place() {
    _n=$1; _s=$2; _src=$3; _d="$HOME/.hermes/plugins/$_n"
    if [ ! -d "$_src" ]; then
        printf '%s\n' "draugr: the mounted library has no plugin named $_n." >&2
        printf '%s\n' "draugr: the mount can still point to an older library." >&2
        printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
        exit 1
    fi
    # Compare the mounted package stamp with the requested commit.
    # Publication replaces the directory, so an existing mount can still
    # show the old package. Never mark old code as updated.
    if [ ! -f "$_src/.draugr-sha" ]; then
        printf '%s\n' "draugr: $_n has no commit stamp in the library." >&2
        printf '%s\n' "draugr: publish it again:  dr-plugin add $_n" >&2
        exit 1
    fi
    if [ "$(cat "$_src/.draugr-sha")" != "$_s" ]; then
        printf '%s\n' "draugr: the library copy of $_n is at $(cat "$_src/.draugr-sha"), not $_s." >&2
        printf '%s\n' "draugr: this mound sees an older library." >&2
        printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
        exit 1
    fi
    if [ -f "$_d/.draugr-commit" ] && [ "$(cat "$_d/.draugr-commit")" = "$_s" ]; then return 0; fi
    rm -rf "$_d"
    if ! cp -a "$_src" "$_d"; then
        printf '%s\n' "draugr: could not place the Hermes plugin $_n" >&2
        exit 1
    fi
    printf '%s\n' "$_s" > "$_d/.draugr-commit"
}
_dr_sweep() {
    for _d in "$HOME"/.hermes/plugins/*/; do
        [ -f "$_d/.draugr-commit" ] || continue
        _n=${_d%/}; _n=${_n##*/}
        case " $1 " in *" $_n "*) continue ;; esac
        rm -rf "$_d"
    done
}
SH
}

# Limit the combined size of the base64 arguments. The four Draugr skills
# took about 24 KB in a test.
DR_HERMES_SKILLS_MAX=${DR_HERMES_SKILLS_MAX:-262144}

# dr_agent_skills_attach copies Draugr skills into ~/.hermes/skills. sbx
# does not mount the shared store for Hermes. In tests, Hermes loaded a
# directory with SKILL.md as source=local, trust=local and enabled.
#
# Copy only share/skills. Other agents can write to the shared store.
# Copying that store directly bypasses review with dr-scan.
dr_agent_skills_attach() {
    local dir name total=0 size names='' b64 sum
    dir=$DRAUGR_SHARE/skills
    [ -d "$dir" ] || return 0

    # Measure all skills together because they share one command line.
    for name in "$dir"/*/; do
        [ -f "${name}SKILL.md" ] || continue
        size=$(wc -c < "${name}SKILL.md") || return 1
        total=$((total + size))
    done
    [ "$total" -gt 0 ] || return 0
    if [ "$total" -gt "$DR_HERMES_SKILLS_MAX" ]; then
        dr_error "the skills in $dir total $total bytes. Draugr sends them as command arguments."
        printf '  %sReduce the total size to %s bytes or less.%s\n' \
            "$_DR_DIM" "$DR_HERMES_SKILLS_MAX" "$_DR_OFF" >&2
        return 1
    fi

    _dr_hermes_skill_helpers
    for name in "$dir"/*/; do
        [ -f "${name}SKILL.md" ] || continue
        b64=$(base64 -w0 < "${name}SKILL.md") || return 1
        # Use a content hash to copy only new or changed skills.
        sum=$(sha256sum < "${name}SKILL.md" | cut -d" " -f1) || return 1
        name=${name%/}; name=${name##*/}
        dr_simple_name "$name" || { dr_warn "skipping the skill $name: unusable name"; continue; }
        names="$names $name"
        printf '_dr_skill %s %s %s\n' \
            "$(dr_shquote "$name")" "$(dr_shquote "$sum")" "$(dr_shquote "$b64")"
    done
    [ -n "$names" ] || return 0
    printf '_dr_skill_sweep %s\n' "$(dr_shquote "${names# }")"
}

# Define the helpers once. Remove only directories with the Draugr stamp.
# Hermes keeps 12 bundled categories in the same location.
_dr_hermes_skill_helpers() {
    cat <<'SH'
_dr_skill() {
    _n=$1; _s=$2; _b=$3; _d="$HOME/.hermes/skills/$_n"
    if [ -f "$_d/.draugr-skill" ] && [ "$(cat "$_d/.draugr-skill")" = "$_s" ]; then return 0; fi
    mkdir -p "$_d" || { printf '%s\n' "draugr: could not make $_d" >&2; return 0; }
    if ! printf %s "$_b" | base64 -d > "$_d/SKILL.md"; then
        printf '%s\n' "draugr: could not write the Draugr skill $_n" >&2
        return 0
    fi
    printf '%s\n' "$_s" > "$_d/.draugr-skill"
}
_dr_skill_sweep() {
    for _d in "$HOME"/.hermes/skills/*/; do
        [ -f "$_d/.draugr-skill" ] || continue
        _n=${_d%/}; _n=${_n##*/}
        case " $1 " in *" $_n "*) continue ;; esac
        rm -rf "$_d"
    done
}
SH
}

# Build the JSON array for plugins.enabled from names that passed
# dr_simple_name.
_dr_hermes_enabled_json() {
    local rows=$1 name sha out=''
    while IFS=$'\t' read -r name sha; do
        [ -n "$name" ] || continue
        out="$out${out:+,}\"$name\""
    done <<< "$rows"
    printf '[%s]' "$out"
}
