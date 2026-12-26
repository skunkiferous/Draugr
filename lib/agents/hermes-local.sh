# shellcheck shell=bash
#
# Agent support for Hermes Agent against a model on this machine.
#
# shellcheck disable=SC2016
# Keep "$1" in single quotes in scripts that run in the mound. See
# dr_mound_sh in lib/common.sh for how it passes arguments to those scripts.
#
# dr_agent_load uses this module when DRAUGR_AGENT is "hermes-local".
# See lib/agents/default.sh for the functions that each agent module defines.
#
# This agent differs from the others in three ways, and each one is the
# reason for a function below.
#
# sbx has a fixed list of built-in agent names and Hermes is not on it, so
# dr_agent_workload_ref names the published kit instead of the agent. A
# custom agent cannot get a bare name: the kit.shortcuts.<name> settings
# exist only for sbx's own agents.
#
# Hermes reads its endpoint from config.yaml, not from the environment.
# A bare `provider: custom` with CUSTOM_BASE_URL in the environment is
# documented upstream but not implemented in 1.0.4: it answers "provider
# 'custom' resolved without credentials". So dr_agent_model_setup writes
# them to config at attach, which is the only moment Draugr knows the
# current address of this machine.
#
# The model is the user's own, so there is no vendor credential at all.
#
# MEASURED against Hermes Agent v1.0.4 and Ollama 0.32.14:
#
#   provider "custom"   works, and `hermes doctor` accepts it
#   provider "ollama"   also works: providers.py maps it to "custom". But
#                       doctor calls it "not a recognised provider", because
#                       its validator does not expand the aliases. Use
#                       "custom" so the agent's own check stays quiet
#   below 64000 tokens  Hermes refuses to run tools and says so
#   ollama_num_ctx      honoured under "custom", not only under "ollama"

# The published workload, schema v3, so it composes with the v3 mixins that
# dr-init writes.
#
# IT IS BUILT FOR THE CLOUD. Measured: it allows sixteen hosts and declares
# credentials for Anthropic, OpenAI, OpenRouter and Copilot, each injected by
# the sbx proxy when a matching secret is bound. The mixin below closes the
# model endpoints among those with deny rules, which win over an allow and
# are the only way to undo one, because a mixin cannot remove the workload's
# own rules.
DR_HERMES_WORKLOAD=${DR_HERMES_WORKLOAD:-docker.io/sbx/hermes-agent:latest}

dr_agent_workload_ref() { printf '%s' "$DR_HERMES_WORKLOAD"; }

# The program is hermes. Only the Draugr-side name is hermes-local, which
# separates this setup from a future agent that uses the hosted models.
dr_agent_command() { printf 'hermes'; }

# The mixin that configures Hermes for the local endpoint. It ships with
# Draugr rather than being generated, because it never varies by project.
dr_agent_kit_ref() {
    local dir="$DRAUGR_SHARE/hermes-local"
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# Write the endpoint into config.yaml in the mound, at every attach.
#
# IT HAS TO BE AT ATTACH, not at build. Hermes reads the endpoint only from
# ~/.hermes/config.yaml: CUSTOM_BASE_URL in the environment is documented but
# not implemented in v1.0.4, and no flag carries it. A bare DRAUGR_MODEL_URL
# resolves to this machine's current address, and WSL gets a new one when it
# restarts, so a value written when the mound was built is stale from the
# next reboot and nothing would say so. Attach is when Draugr knows the
# address, which is why dr_attach_rc exists at all.
#
# All four values, not only the two that have no flag. MEASURED: the
# workload's own startup command resolves whichever vendor secret is bound
# and pins it in config.yaml on every start, so a mound with an Anthropic
# secret comes up holding provider anthropic and that vendor's base_url.
# The flags in dr_agent_model_args would cover one invocation, but the file
# would still say anthropic, and anything that reads the file rather than
# the flags would follow it. Write the whole answer and leave the mound in
# one state.
#
# Each line reports its own failure. Without that the session runs on
# whatever the file already held, which is the case this exists to stop.
dr_agent_model_setup() {
    local url=${1%/} model=$2
    [ -n "$url" ] || return 0
    case "$url" in */v1) ;; *) url+=/v1 ;; esac

    # "custom", not the "ollama" alias: both resolve to the same provider at
    # runtime, but `hermes doctor` does not expand the aliases.
    dr_hermes_set provider model.provider custom
    dr_hermes_set endpoint model.base_url "$url"
    [ -z "$model" ] || dr_hermes_set model model.default "$model"

    # Ollama allocates the KV cache when it loads the model, so a value that
    # differs from the one the resident model was loaded with costs a full
    # reload. Match the Modelfile.
    [ -z "${DRAUGR_MODEL_CTX:-}" ] ||
        dr_hermes_set "context window" model.ollama_num_ctx "$DRAUGR_MODEL_CTX"
}

# dr_hermes_set <what> <key> <value>: one line for the attach file.
#
# Quiet on success, because the agent prints its own banner next and four
# lines of configuration above it would read as a problem.
#
# A FAILED WRITE ENDS THE ATTACH. Hermes reads the endpoint from its own
# settings file, so a write that fails leaves whatever was there before in
# use, which can be an endpoint from an earlier configuration. It used to
# warn and carry on, and the agent then started against the old address. The
# attach file is the rcfile of an interactive Bash that ends in exec, so
# exiting here stops before the agent runs and the message stays on screen.
dr_hermes_set() {
    printf 'hermes config set %s %s >/dev/null || { printf "%%s\\n" "draugr: could not set the Hermes %s" >&2; exit 1; }\n' \
        "$2" "$(dr_shquote "$3")" "$1"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# A local endpoint is the whole point of this agent, so this is never false.
dr_agent_model_supported() { return 0; }

# The endpoint cannot travel in the environment, so nothing goes in the
# rcfile. dr_agent_sandbox_env carries it instead.
dr_agent_model_env() { return 0; }

# Select the provider and model for this invocation. The endpoint itself is
# already in config.yaml, written by the kit.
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

# Print the answer because sbx exec can fail on its own. The caller treats
# an empty result as unknown and keeps the continuation flag.
#
# Ask the session store, not the ~/.hermes/sessions directory. That
# directory exists in the image and stays empty: Hermes keeps every session
# in the SQLite database ~/.hermes/state.db. A directory test there reports
# "none" for a mound that holds a conversation, which would drop --continue
# from every session this agent ever starts.
#
# `hermes sessions stats` prints "Total sessions: <n>" and counts the whole
# store. `hermes sessions list` is not the check: it answered "No sessions
# found." in a mound whose store held three sessions.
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

# There is no vendor behind this agent, so sbx stores no secret for it.
# Returning 1 stops dr-doctor recommending one that cannot exist.
dr_agent_secret() { return 1; }

# dr-doctor prints these lines under the agent's heading, so there has to be
# at least one even though there is nothing to sign in to.
dr_agent_signin() {
    printf 'This agent needs no sign-in. The model runs on this machine.\n'
    printf 'Set DRAUGR_MODEL to the Ollama model and DRAUGR_MODEL_URL to its port.\n'
    printf 'Hermes Agent can also use a cloud vendor. This agent does not: it is\n'
    printf 'the local one, and it allows no cloud endpoint and holds no key.\n'
}

# ---------------------------------------------------------------------------
# Memory, skills and conversations
#
# Hermes keeps all of its state under ~/.hermes, and it is GLOBAL: there is
# no per-project directory, unlike Claude Code's ~/.claude/projects/<key>.
# Each mound has its own home, so the mound is the project boundary. dr-mem
# still keys its host store by repository, which is what lets one project's
# memory be imported into another.
#
# Three things in that tree are worth moving, and the rest is not:
#
#   memories/        the notes Hermes writes. Measured: a prompt asking it to
#                    remember a fact produced memories/USER.md
#   skills/          a tree of skills. Most are shipped in the image, and
#                    skills/.bundled_manifest names each shipped one as
#                    "<skill>:<hash>". A skill that Hermes learned is one the
#                    manifest does not name, and that is memory in every
#                    sense, so the export carries those and leaves the 3.7 MB
#                    of shipped skills behind
#   state.db         every session, in SQLite, with a -wal beside it
#
# Deliberately NOT moved: SOUL.md, which is the shipped persona, so importing
# an old copy would pin an old default; the shipped skills; plugins/, which
# is dr-plugin's job; and the gateway's runtime files, locks, caches and
# .disk_reserve, none of which mean anything in another mound.
#
# The packed tree follows the same shape as the Claude Code export, so that
# dr-mem treats both the same way:
#
#   <packed>/*.md                      from memories/
#   <packed>/skills/<group>/<skill>/   learned skills only
#   <packed>/conversation/state.db     the session store, with its -wal
#
# Packing refuses a memory file named "skills" or "conversation", because an
# import would read it as one of those trees.
# ---------------------------------------------------------------------------

dr_agent_mem_supported() { return 0; }
dr_agent_mem_label() { printf '%s' 'Hermes Agent'; }

# dr-mem creates the PARENT of this directory and copies into it, so naming
# memories/ here keeps ~/.hermes itself, with its config and its database.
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

# Name each learned skill as "<group>/<skill>", relative to skills/.
#
# Without the manifest every shipped skill would look learned and the export
# would carry the whole tree, so name nothing at all in that case. Skip names
# with characters outside the allowed set, as the Claude Code export does.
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

# Name the session store and the files SQLite keeps beside it. The -wal holds
# writes that are not in the database yet, so copying state.db alone can lose
# a whole conversation: a mound measured 544 KB of database behind 1.2 MB of
# -wal. The -shm is rebuilt from the -wal and is not copied.
#
# Hermes keeps every session in this one file and `hermes sessions import`
# reads only Claude Code and Codex exports, so Draugr cannot move one session
# or put a JSONL export back. "newest" therefore carries the same bytes as
# "all"; dr_agent_mem_pack says so.
dbs() {
    if [ "$mode" = off ]; then return 0; fi
    for f in state.db state.db-wal; do
        if [ -f "$H/$f" ]; then printf '%s\n' "$f"; fi
    done
}

# Name the memory files, relative to memories/. The lock files are empty and
# belong to the running agent, so they are left behind.
notes() {
    if [ ! -d "$mem" ]; then return 0; fi
    (cd "$mem" && find . -type f ! -name '*.lock' -printf '%P\n' | sort)
}

case "$action" in
quiesce)
    # A running gateway holds state.db open, so one scan of the open files
    # answers for the database and the notes together. Measured in a mound
    # with no agent running: nothing held either.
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
            printf 'Memory contains an entry named %s. That name holds another tree in the export.\n' \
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

    # CHECK THE WHOLE LAYOUT FIRST, before anything is removed or copied.
    # An import is memory, and the agent is told not to trust what it reads
    # there, so memory must not be able to become configuration or code.
    # An export produces exactly three shapes:
    #
    #   <file>                  a note, which lands inside memories/
    #   skills/<group>/<skill>  a learned skill directory
    #   conversation/state.db   the session store, with its -wal
    #
    # Every name under conversation/ used to be copied into ~/.hermes
    # itself, so conversation/config.yaml replaced the settings that carry
    # model.provider and model.base_url, and conversation/plugins replaced
    # the plugin tree. The host checks the same shapes before it uploads
    # anything. This check repeats them because only the mound can read the
    # bundled manifest, and because the staged copy is what is about to be
    # installed.
    if [ -d "$stage/conversation" ]; then
        bad=$(cd "$stage/conversation" && find . -mindepth 1 \
            ! -path './state.db' ! -path './state.db-wal' -printf '%P\n' |
            head -1)
        if [ -n "$bad" ]; then
            printf 'The import holds conversation/%s. Only the session store belongs there.\n' \
                "$bad" >&2
            exit 5
        fi
        if [ ! -f "$stage/conversation/state.db" ]; then
            printf 'The import has a conversation directory with no state.db.\n' >&2
            exit 5
        fi
    fi
    if [ -d "$stage/skills" ]; then
        # A group holds skill directories. A file at either level would be
        # copied over the shipped tree, and each shipped category carries a
        # DESCRIPTION.md that an import must not replace.
        bad=$(cd "$stage/skills" && find . -mindepth 1 -maxdepth 2 \
            ! -type d -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            printf 'The import holds skills/%s outside a skill directory.\n' "$bad" >&2
            exit 5
        fi
        if [ -f "$man" ]; then
            for g in "$stage"/skills/*/; do
                if [ ! -d "$g" ]; then continue; fi
                for s in "$g"*/; do
                    if [ ! -d "$s" ]; then continue; fi
                    sn=${s%/}; sn=${sn##*/}
                    if cut -d: -f1 "$man" | grep -qx "$sn"; then
                        printf 'The import holds a learned skill named %s, which the image ships.\n' \
                            "$sn" >&2
                        exit 5
                    fi
                done
            done
        fi
    fi

    # Replace the notes. Anything the export does not carry was written by
    # the agent that is being replaced, so it does not survive the import.
    rm -rf "$mem"; mkdir -p "$mem"
    (cd "$stage" && find . -maxdepth 1 -mindepth 1 \
        ! -name skills ! -name conversation -exec cp -a {} "$mem/" \;)

    # Merge the learned skills into the shipped tree rather than replacing
    # it: the shipped skills belong to the image, not to the export.
    if [ -d "$stage/skills" ]; then
        (cd "$stage/skills" && find . -maxdepth 1 -mindepth 1 -type d |
         while IFS= read -r g; do
            mkdir -p "$H/skills/${g#./}"
            (cd "$g" && find . -maxdepth 1 -mindepth 1 \
                -exec cp -a {} "$H/skills/${g#./}/" \;)
         done)
    fi

    # Replace the session store. Hermes keeps every session in this one file,
    # so an import of a conversation replaces the conversations of the mound
    # it lands in. Drop a stale -wal and -shm: they belong to the database
    # that was there before, and SQLite would read them against the new one.
    #
    # Name the database, not the directory. Removing the mound's sessions for
    # an import that replaces nothing destroys them for no gain, and an export
    # made with DRAUGR_MEM_TRANSCRIPTS=off carries no database at all. The
    # layout check above already refuses a conversation/ without a state.db,
    # so this says what the condition means rather than adding a second one.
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

# Pass the action, the conversation mode and the mound home to the script.
# The repository argument is accepted and not used: this agent's memory is
# global to the mound, and the comment above the section says why.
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
    # Wait for an agent that is merely closing. The check after the
    # copy below stays immediate: it asks a different question.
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

    # Say this once per export, where the size is about to be paid for.
    if [ "$(_dr_hermes_mode)" = newest ]; then
        dr_info "Hermes keeps every session in one database, so the export carries all of them."
    fi

    # Hash the files, copy them, then hash them again. A step that cannot
    # answer returns 2, which the caller tells apart from an unsafe copy.
    before=$(dr_agent_mem_list "$repo") || return 2
    _dr_hermes_state pack "$repo" "$stage" || return 2
    dr_agent_mem_quiesce "$repo" || return $?
    after=$(dr_agent_mem_list "$repo") || return 2
    if [ "$before" != "$after" ]; then
        dr_error "Memory or the session store changed during export. The store keeps the previous copy"
        return 1
    fi
}

# dr_agent_mem_unpack <repo> <stage> imports the prepared files.
dr_agent_mem_unpack() {
    local repo=$1 stage=$2
    dr_agent_mem_import_ready "$repo" || return $?
    _dr_hermes_state unpack "$repo" "$stage"
}

# _dr_hermes_layout_check <tree>: refuse an import that is not shaped like an
# export. See the comment at the top of the unpack branch for the three
# shapes and for what a stray name under conversation/ could replace.
#
# This runs on the host, before anything is uploaded. The mound checks again
# before it installs, because only the mound can read the bundled manifest.
_dr_hermes_layout_check() {
    local tree=$1 bad
    if [ -d "$tree/conversation" ]; then
        bad=$(cd "$tree/conversation" && find . -mindepth 1 \
            ! -path './state.db' ! -path './state.db-wal' -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            dr_error "The import holds conversation/$bad. Only the session store belongs there."
            return 1
        fi
        if [ ! -f "$tree/conversation/state.db" ]; then
            dr_error "The import has a conversation directory with no state.db."
            return 1
        fi
    fi
    if [ -d "$tree/skills" ]; then
        bad=$(cd "$tree/skills" && find . -mindepth 1 -maxdepth 2 \
            ! -type d -printf '%P\n' | head -1)
        if [ -n "$bad" ]; then
            dr_error "The import holds skills/$bad outside a skill directory."
            return 1
        fi
    fi
    return 0
}

# Reject links before copying a host tree into staging, which the mound can
# see through the source mount. Reject an unexpected layout in the same
# place, so a refused import is never uploaded.
dr_agent_mem_prepare_source() {
    dr_incoming_validate_tree "$1" || return 1
    _dr_hermes_layout_check "$1" || return 1
    mkdir -p "$2"
    cp -a "$1/." "$2/"
}

# Stop an import while the agent is writing what the import would replace.
dr_agent_mem_import_ready() { dr_agent_mem_quiesce "${1:-$DR_REPO}"; }
dr_agent_mem_init() { return 0; }

# Find a host install of Hermes. Its memory is global, so the repository
# makes no difference to where it sits, and there is one place to look in
# each of WSL and the Windows profile.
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

# Name both places the search used, so an install somewhere else is visible.
dr_agent_mem_host_hint() {
    printf 'Looked in ~/.hermes/memories in WSL and in the Windows profile.'
}

# Say that this agent's memory is not divided by project, because every other
# agent dr-mem supports divides it that way and the store does too.
dr_agent_mem_status_extra() {
    printf '\n%sscope%s\n' "$_DR_BOLD" "$_DR_OFF"
    printf '  %-12s %s\n' mound "$DR_MOUND_HOME/.hermes"
    printf '  %-12s %s\n' memory 'global to the mound, not per project'
    printf '  %-12s %s\n' sessions 'all in state.db, so an import replaces them'
}

# ---------------------------------------------------------------------------
# The persona
#
# Hermes keeps its persona in ~/.hermes/SOUL.md and the image ships one. It is
# the opposite of memory. A persona is yours, it is meant to be the same in
# every mound, and nothing a mound did to it should come back to the host, so
# the memory export leaves it alone and this pushes your copy in instead.
#
# Keep yours at ~/.config/draugr/hermes-local/SOUL.md. Having the file is the
# only switch. With no file Draugr writes nothing and the image default
# stands, so this is invisible to anyone who does not want it.
# ---------------------------------------------------------------------------

# Where your copy belongs. dr-status prints this path whether or not the file
# is there, so one definition serves the module, the report and the tests.
dr_agent_persona_path() {
    printf '%s/hermes-local/SOUL.md' "$DR_CONFIG_USER"
}

# The whole file becomes one argument of one command, so refuse a size that
# would make an unreasonable command line. A persona is prose.
DR_HERMES_PERSONA_MAX=${DR_HERMES_PERSONA_MAX:-65536}

# Print the shell lines that write the persona in the mound. dr_attach_rc
# runs them before the agent starts.
#
# The file travels base64-encoded. A persona is free prose: it can hold
# quotes, backslashes, a line that reads like a heredoc delimiter, or a %s
# that a later printf would take for a placeholder. Encoding keeps every one
# of those out of the generated line, so no persona can break the attach file.
dr_agent_persona_setup() {
    local src size b64
    src=$(dr_agent_persona_path)
    [ -f "$src" ] || return 0

    size=$(wc -c < "$src") || return 1

    # An empty file is a `touch`, not a persona. Pushing it would blank the
    # one the image ships, so say so and leave the mound alone.
    if [ "$size" -eq 0 ]; then
        dr_warn "$src is empty, so Hermes keeps the persona from its image"
        return 0
    fi
    if [ "$size" -gt "$DR_HERMES_PERSONA_MAX" ]; then
        dr_error "$src is $size bytes, and Draugr sends the persona as one command argument"
        printf '  %sIt stops above %s bytes. Shorten the file.%s\n' \
            "$_DR_DIM" "$DR_HERMES_PERSONA_MAX" "$_DR_OFF" >&2
        return 1
    fi

    b64=$(base64 -w0 < "$src") || { dr_error "could not read $src"; return 1; }

    # $HOME is expanded in the mound, by the agent's own user.
    printf 'mkdir -p "$HOME/.hermes"\n'
    printf 'printf %%s %s | base64 -d > "$HOME/.hermes/SOUL.md" || printf "%%s\\n" "draugr: could not write the Hermes persona" >&2\n' \
        "$(dr_shquote "$b64")"
}

# ---------------------------------------------------------------------------
# Plugins
# ---------------------------------------------------------------------------
#
# Hermes has plugins and a CLI that manages them, and the shapes are measured:
#
#   hermes plugins list --json            machine readable
#   hermes plugins install <identifier>   a catalog name, a Git URL or owner/repo
#   hermes plugins update [name]          one plugin, or every one with an update
#   hermes plugins remove <name>          by directory name
#
# None of them can be used. Every verb that publishes or admits a plugin
# ends in "pm-runtime: packaged PM runtime is missing", because the image
# carries no packaged Python runtime for its plugin manager. The whole
# measurement, and the way around it, is at the top of lib/plugins/hermes.sh.
#
# There IS a catalog: the image carries 3333 entries under
# /opt/hermes-agent/app/plugin-catalog, one YAML file each, every one pinning
# a 40-character commit. That is what dr-plugin search reads and what
# dr-plugin add resolves. It is not a marketplace in the Claude Code sense,
# so there is nothing for market-add to register, which is why
# dr_agent_plugin_cli stays unimplemented and lib/plugins/hermes.sh does the
# work directly.
#
# The cache and seed variables stay unimplemented too. Hermes loads plugins
# from ~/.hermes/plugins and from nowhere else: HERMES_HOME would redirect
# the whole home, taking the memory and the session store with it. So a
# read-only mount cannot deliver a plugin on its own, and dr_agent_plugin_
# attach below copies them in instead.
dr_agent_plugin_supported() { return 0; }
dr_agent_plugin_cache_var() { return 1; }
dr_agent_plugin_seed_var()  { return 1; }
dr_agent_plugin_cli()       { return 1; }

# Put the enabled plugins in the mound, and write the enabled list.
#
# This runs at every attach, which is also what keeps it cheap: each placed
# directory carries the commit it came from, and one that already matches is
# left alone. A plugin dropped from the library is removed from the mound,
# so the mound follows the library in both directions.
#
# Only directories Draugr placed are removed. The stamp file is what marks
# one, so a plugin installed by hand inside the mound survives.
dr_agent_plugin_attach() {
    local root rows name sha mount
    # Read the library directly rather than through dr_hermes_mount_dir,
    # which answers 1 once nothing is enabled. That is right for the mount,
    # and wrong here: a mound still holding the plugin someone has just
    # disabled is exactly the case the sweep below exists for.
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 0
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 0
    root=${DRAUGR_PLUGIN_STORE%/}/hermes
    [ -f "$root/seed/library.json" ] || return 0
    rows=$(dr_hermes_enabled_rows "$root")
    if [ -n "$rows" ]; then
        mount=$(dr_path_mound "$root/seed") \
            || { dr_error "the Hermes plugin library is not on a Windows drive"; return 1; }
    fi

    # The placement itself. It reports its own failure, because a session
    # that silently lost its plugins looks like a broken plugin.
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

# The two shell helpers the lines above call. Kept apart from them so the
# attach file reads as a list of plugins rather than as a program.
_dr_hermes_place_helpers() {
    cat <<'SH'
_dr_place() {
    _n=$1; _s=$2; _src=$3; _d="$HOME/.hermes/plugins/$_n"
    if [ ! -d "$_src" ]; then
        printf '%s\n' "draugr: the plugin library has no $_n, so Draugr cannot place it." >&2
        printf '%s\n' "draugr: this mound's library mount is older than the library." >&2
        printf '%s\n' "draugr: recreate the mound:  dr-up --recreate" >&2
        exit 1
    fi
    # CHECK THE BYTES THAT ARRIVED, not the host's intention. A mound keeps
    # the mount it was created with, and publishing a library replaces the
    # directory by renaming it, so an existing mount can still show the
    # previous copy. The commit used to be stamped on whatever was there, so
    # a security update looked applied while the old code ran.
    if [ ! -f "$_src/.draugr-sha" ]; then
        printf '%s\n' "draugr: $_n in the library carries no commit stamp." >&2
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

# The most the whole skill set may take in the attach file. They travel as
# base64 command arguments, as the persona does, because nothing mounts the
# Draugr install into the mound. Draugr's own four measured about 24 KB.
DR_HERMES_SKILLS_MAX=${DR_HERMES_SKILLS_MAX:-262144}

# dr_agent_skills_attach: place Draugr's own skills in ~/.hermes/skills.
#
# sbx mounts the shared store for the agents it installs. It does not do so
# here, so a Hermes mound never saw Draugr's skills at all. Measured in a
# mound: a directory holding SKILL.md loads as source=local, trust=local and
# enabled, with nothing to register.
#
# Only share/skills is sent. The shared store also holds whatever other
# agents have written into it, and dr-scan exists to make somebody read that
# before it reaches an agent as instructions. Copying it wholesale into
# another agent would route around that review.
dr_agent_skills_attach() {
    local dir name total=0 size names='' b64 sum
    dir=$DRAUGR_SHARE/skills
    [ -d "$dir" ] || return 0

    # Add up the whole set first. A per-file check would let the total grow
    # past what one command line takes, which fails far from this code.
    for name in "$dir"/*/; do
        [ -f "${name}SKILL.md" ] || continue
        size=$(wc -c < "${name}SKILL.md") || return 1
        total=$((total + size))
    done
    [ "$total" -gt 0 ] || return 0
    if [ "$total" -gt "$DR_HERMES_SKILLS_MAX" ]; then
        dr_error "the skills in $dir are $total bytes, and Draugr sends them as command arguments"
        printf '  %sIt stops above %s bytes.%s\n' \
            "$_DR_DIM" "$DR_HERMES_SKILLS_MAX" "$_DR_OFF" >&2
        return 1
    fi

    _dr_hermes_skill_helpers
    for name in "$dir"/*/; do
        [ -f "${name}SKILL.md" ] || continue
        b64=$(base64 -w0 < "${name}SKILL.md") || return 1
        # Stamp with the content, so an edited skill travels and an
        # unchanged one is not rewritten on every attach.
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

# The two shell functions the lines above call, written into the attach file
# once. _dr_skill_sweep reads the stamp and nothing else: the image keeps
# twelve category directories in this same place, and removing one of those
# would take skills out of the agent that Draugr never put there.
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

# Build the JSON array that plugins.enabled takes. The names passed the
# dr_simple_name check before they entered the library, so none of them can
# carry a quote or a backslash.
_dr_hermes_enabled_json() {
    local rows=$1 name sha out=''
    while IFS=$'\t' read -r name sha; do
        [ -n "$name" ] || continue
        out="$out${out:+,}\"$name\""
    done <<< "$rows"
    printf '[%s]' "$out"
}
