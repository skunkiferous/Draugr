# shellcheck shell=bash
#
# Agent support for Claude Code.
#
# shellcheck disable=SC2016
# Keep "$1" in single quotes in scripts that run in the mound. See
# dr_mound_sh in lib/common.sh for how it passes arguments to those scripts.
#
# dr_agent_load uses this module when DRAUGR_AGENT is "claude", the default.
# See lib/agents/default.sh for the functions that each agent module defines.

# ---------------------------------------------------------------------------
# Memory and project keys
#
# Claude Code keeps project memory in
#     <home>/.claude/projects/<PROJECT-KEY>/memory/
# Each project key comes from the full path to the repository. For example:
#
#   Windows   C:\Code\Draugr       c--Code-Draugr
#   WSL       /mnt/c/Code/Draugr   -mnt-c-Code-Draugr
#   Mound     /c/Code/Draugr       -c-Code-Draugr
#
# If you copy memory under the wrong key, Claude Code ignores it without a
# warning. dr-mem uses the path functions in lib/common.sh to name the
# directory on each side.
# ---------------------------------------------------------------------------

# dr_mem_mound_dir <repo>: the project directory in the mound.
dr_mem_mound_dir() {
    printf '%s/.claude/projects/%s' "$DR_MOUND_HOME" "$(dr_mem_key_mound "$1")"
}

# --- the module interface ---------------------------------------------------

dr_agent_mem_supported() { return 0; }
dr_agent_mem_label()     { printf 'Claude Code'; }

# dr_agent_mem_dir <repo> gives dr-mem the destination for a memory import.
dr_agent_mem_dir() {
    printf '%s/memory' "$(dr_mem_mound_dir "$1")"
}

# List this directory if the expected project key is missing.
dr_agent_mem_survey() {
    printf '%s/.claude/projects' "$DR_MOUND_HOME"
}

# dr_agent_mem_present <repo> looks for memory or transcripts to export.
# If the project directory is missing, show the keys that the mound holds.
dr_agent_mem_present() {
    local repo=$1 dir present
    dir=$(dr_agent_mem_dir "$repo")

    # A missing directory can mean a new project or a wrong key.
    if ! dr_mound_sh 'test -d "$1"' "$(dr_mem_mound_dir "$repo")"; then
        present=$(dr_mound_sh 'ls -1 "$1" 2>/dev/null' "$(dr_agent_mem_survey)" | head -20)
        if [ -n "$present" ]; then
            dr_warn "No project directory at $(dirname "$dir"). Project keys in the mound:"
            printf '%s\n' "$present" | sed 's/^/    /' >&2
            printf '  %sIf a listed key belongs to this repository, dr_mem_key did not find it.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sReport the key and the repository path.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        return 1
    fi

    # A transcript can need export even when the memory directory is empty.
    _dr_claude_state present "$repo"
}

# ---------------------------------------------------------------------------
# Memory and transcripts
#
# Claude Code stores both under ~/.claude/projects/<key>/:
#
#   memory/        Markdown notes that Claude Code writes
#   <uuid>.jsonl   One transcript per session
#   <uuid>/        Files for that session
#
# --continue reads the newest transcript. DRAUGR_MEM_TRANSCRIPTS defaults to
# newest so the export includes that transcript. A transcript can be much
# larger than memory. In this repository, memory was 184 KB and one transcript
# was 180 MB. Use off to export only memory, as older Draugr versions did.
#
# The export keeps memory at its root and puts session files in transcripts/:
#
#   <packed>/MEMORY.md, <packed>/*.md
#   <packed>/transcripts/<uuid>.jsonl
#   <packed>/transcripts/<uuid>/…
#
# This layout keeps old exports readable. An old export has no transcripts/
# directory. Packing refuses a memory entry named transcripts because import
# would treat it as session data.
# ---------------------------------------------------------------------------

# These operations share a script that runs in the mound under POSIX sh.
_dr_claude_state_script() {
    cat <<'SH'
set -eu
action=$1; mode=$2; proj=$3; stage=${4:-}
mem="$proj/memory"

# List the selected transcripts from newest to oldest. List each session
# directory after its transcript. Skip names with characters outside the
# allowed set.
names() {
    if [ ! -d "$proj" ] || [ "$mode" = off ]; then return 0; fi
    all=$(cd "$proj" && find . -maxdepth 1 -type f -name '*.jsonl' \
          -printf '%T@\t%P\n' 2>/dev/null | sort -rn | cut -f2) || return 1
    if [ "$mode" != all ]; then all=$(printf '%s\n' "$all" | head -1); fi
    printf '%s\n' "$all" | while IFS= read -r f; do
        if [ -z "$f" ]; then continue; fi
        case "$f" in *[!A-Za-z0-9_.-]*) continue ;; esac
        printf '%s\n' "$f"
        d=${f%.jsonl}
        if [ -d "$proj/$d" ]; then printf '%s\n' "$d"; fi
    done
}

# Both probes return 0 when they find no active process and 1 when they find
# one. If /proc is unavailable, the caller returns 2.
#
# Read /proc/<pid>/exe to find the running Claude Code binary. In the mound
# the process takes the version number as its name, so `pgrep -x claude`
# misses it. A mound test found a stand-in under the version directory and
# ignored a copy outside that directory. Skip unreadable links because the
# mound user cannot read the links for root daemons.
#
# Read the home directory from the project path. In tests, that path is
# inside the fixture, so the probe cannot match a local Claude Code install.
agent_running() {
    home=${proj%/.claude/projects/*}
    found=0
    for d in /proc/[0-9]*; do
        t=$(readlink "$d/exe" 2>/dev/null) || continue
        case "$t" in "$home"/.local/share/claude/versions/*) found=1 ;; esac
    done
    if [ "$found" = 0 ]; then return 0; fi
    return 1
}

# Look for an open transcript or memory file, even if another program holds
# it open. In a mound test, a separate exec found the process that held the
# file open. The probe stopped finding it when the process released the file.
# The caller compares hashes across the copy to catch writes between probes.
writer() {
    found=0
    for d in /proc/[0-9]*/fd; do
        for f in "$d"/*; do
            if [ ! -e "$f" ]; then continue; fi
            t=$(readlink "$f" 2>/dev/null) || continue
            case "$t" in
                "$proj"/*.jsonl) found=1 ;;
                "$mem"/*)        found=1 ;;
            esac
        done
    done
    if [ "$found" = 0 ]; then return 0; fi
    return 1
}

case "$action" in
quiesce)
    # If /proc is unavailable, neither probe can answer.
    if [ ! -d /proc/self/fd ]; then exit 2; fi
    rc=0
    agent_running || rc=$?
    if [ "$rc" -ne 0 ]; then exit "$rc"; fi
    writer || rc=$?
    exit "$rc"
    ;;
present)
    if [ -d "$mem" ] && [ -n "$(ls -A "$mem" 2>/dev/null)" ]; then exit 0; fi
    if [ -n "$(names)" ]; then exit 0; fi
    exit 1
    ;;
list)
    if [ -d "$mem" ]; then
        (cd "$mem" && find . -type f -printf '%P\0' | sort -z | xargs -0 -r sha256sum)
    fi
    names | while IFS= read -r n; do
        if [ -d "$proj/$n" ]; then
            (cd "$proj/$n" && find . -type f -printf '%P\n' | sort) |
            while IFS= read -r p; do
                printf '%s  transcripts/%s/%s\n' \
                    "$(sha256sum < "$proj/$n/$p" | cut -d' ' -f1)" "$n" "$p"
            done
        else
            printf '%s  transcripts/%s\n' \
                "$(sha256sum < "$proj/$n" | cut -d' ' -f1)" "$n"
        fi
    done
    ;;
pack)
    rm -rf "$stage"; mkdir -p "$stage"
    # Refuse symbolic links before copying. In tests with sbx 0.53.0, a link
    # stopped extraction with "a required privilege is not
    # held by the client" and status 1. The files copied before the link
    # varied by test. Older sbx versions can leave an incomplete copy.
    # This first scan uses find in the mound. bin/dr-mem checks the received
    # tree on the host again because an agent can replace the mound scan.
    if [ -d "$mem" ] && [ -n "$(find "$mem" -type l 2>/dev/null | head -1)" ]; then
        printf 'Memory contains a symbolic link. Copying stops at the link.\n' >&2
        exit 4
    fi
    if [ -d "$mem" ]; then
        if [ -e "$mem/transcripts" ]; then
            printf 'Memory contains an entry named transcripts. That name is reserved for session files.\n' >&2
            exit 3
        fi
        cp -a "$mem/." "$stage/"
    fi
    names | while IFS= read -r n; do
        if [ -L "$proj/$n" ] || [ -n "$(find "$proj/$n" -type l 2>/dev/null | head -1)" ]; then
            printf 'The conversation contains a symbolic link. Copying stops at the link.\n' >&2
            exit 4
        fi
        mkdir -p "$stage/transcripts"
        cp -a "$proj/$n" "$stage/transcripts/"
    done
    ;;
unpack)
    # Replace memory. Add session files and replace any that use the same
    # name. Keep the sessions that the export does not contain.
    mkdir -p "$proj"
    rm -rf "$mem"; mkdir -p "$mem"
    (cd "$stage" && find . -maxdepth 1 -mindepth 1 ! -name transcripts \
        -exec cp -a {} "$mem/" \;)
    if [ -d "$stage/transcripts" ]; then
        (cd "$stage/transcripts" && find . -maxdepth 1 -mindepth 1 \
            -exec cp -a {} "$proj/" \;)
    fi
    ;;
*) exit 64 ;;
esac
SH
}

# Reject unknown values before the transfer.
_dr_claude_mode() {
    case "${DRAUGR_MEM_TRANSCRIPTS:-newest}" in
        off|newest|all) printf '%s' "${DRAUGR_MEM_TRANSCRIPTS:-newest}" ;;
        *) dr_error "DRAUGR_MEM_TRANSCRIPTS is \"$DRAUGR_MEM_TRANSCRIPTS\". Use off, newest, or all."
           return 1 ;;
    esac
}

# Pass the action, transcript mode, and mound project path to the script.
_dr_claude_state() {
    local action=$1 repo=$2 mode
    shift 2
    mode=$(_dr_claude_mode) || return 1
    dr_mound_sh "$(_dr_claude_state_script)" \
        "$action" "$mode" "$(dr_mem_mound_dir "$repo")" "$@"
}

# Return 0 when no writer is found, 1 when a writer is found, or 2 when
# the probe cannot answer. See lib/agents/codex.sh for the same contract.
dr_agent_mem_quiesce() {
    _dr_claude_state quiesce "$1"
}

# List the hashes and paths that the export will use. find -printf '%P'
# omits the starting directory. xargs -r skips sha256sum for an empty list.
dr_agent_mem_list() {
    _dr_claude_state list "$1"
}

# Name the session directory that dr-mem uses in its host cleanup command.
dr_agent_mem_transcript_paths() { printf 'transcripts\n'; }

# dr_agent_mem_pack <repo> <stage> checks for active writers before and after
# the copy. It compares file hashes to catch writes between the checks.
# Return 0 for a complete copy, 1 if it is unsafe to copy, or 2 if a step
# cannot answer. See "Pattern: a reporter with three answers" in docs/HACKING.md.
dr_agent_mem_pack() {
    local repo=$1 stage=$2 before after rc=0
    # Wait for an agent that is merely closing. The check after the
    # copy below stays immediate: it asks a different question.
    dr_agent_mem_quiesce_wait "$repo" || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_warn "Export stopped. The previous copy stays in the store"
        if [ "$rc" -eq 1 ]; then
            printf '  %sClaude Code is running in %s, or a process has a conversation file open.%s\n' \
                "$_DR_DIM" "$DRAUGR_SANDBOX" "$_DR_OFF" >&2
            printf '  %sLeave the agent. Then run dr-mem export.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        else
            printf '  %sDraugr could not tell whether a process was writing to the conversation.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
        fi
        # The caller uses the status to choose advice for the failure.
        return "$rc"
    fi
    # Return 2 if a step cannot complete.
    before=$(dr_agent_mem_list "$repo") || return 2
    _dr_claude_state pack "$repo" "$stage" || return 2
    dr_agent_mem_quiesce "$repo" || return $?
    after=$(dr_agent_mem_list "$repo") || return 2
    # Different hashes mean that a write occurred during the copy.
    if [ "$before" != "$after" ]; then
        dr_error "Memory or conversation files changed during export. The store keeps the previous copy"
        return 1
    fi
}

# dr_agent_mem_unpack <repo> <stage> imports the prepared files.
dr_agent_mem_unpack() {
    local repo=$1 stage=$2
    # Pass the probe status back to the caller.
    dr_agent_mem_import_ready "$repo" || return $?
    _dr_claude_state unpack "$repo" "$stage"
}

# Reject links before copying the project memory to staging. The mound can
# see staging through the source mount.
dr_agent_mem_prepare_source() {
    dr_incoming_validate_tree "$1" || return 1
    mkdir -p "$2"
    cp -a "$1/." "$2/"
}

# Stop import if the agent is writing a transcript or using the memory that
# import will replace.
dr_agent_mem_import_ready() { dr_agent_mem_quiesce "${1:-$DR_REPO}"; }
dr_agent_mem_init() { return 0; }

# Find the first project memory directory on Windows or WSL. Each
# installation uses the project key for its own path.
dr_agent_mem_host_dir() {
    local repo=$1 userprofile candidate

    # Look in the Windows profile first.
    if command -v cmd.exe >/dev/null 2>&1; then
        userprofile=$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r\n')
        if [ -n "$userprofile" ] && [ "$userprofile" != '%USERPROFILE%' ]; then
            candidate="$(dr_path_from_win "$userprofile")/.claude/projects/$(dr_mem_key_win "$repo")/memory"
            [ -d "$candidate" ] && { printf '%s' "$candidate"; return 0; }
        fi
    fi

    candidate="$HOME/.claude/projects/$(dr_mem_key_wsl "$repo")/memory"
    [ -d "$candidate" ] && { printf '%s' "$candidate"; return 0; }

    return 1
}

# Show all three project keys so you can find a copy under the wrong key.
dr_agent_mem_status_extra() {
    printf '\n%skeys%s\n' "$_DR_BOLD" "$_DR_OFF"
    printf '  %-6s %s\n' host  "$(dr_mem_key_win "$1")"
    printf '  %-6s %s\n' wsl   "$(dr_mem_key_wsl "$1")"
    printf '  %-6s %s\n' mound "$(dr_mem_key_mound "$1")"
}

# If the host search finds no memory, print the keys that it used.
dr_agent_mem_host_hint() {
    printf 'Looked under keys %s and %s in ~/.claude/projects.' \
        "$(dr_mem_key_win "$1")" "$(dr_mem_key_wsl "$1")"
}

# Name the credential that sbx uses at its proxy. The mound does not receive
# the token. If DRAUGR_MODEL is set, the session uses a local model and
# dr-doctor skips the Anthropic sign-in hint.
dr_agent_secret() {
    [ -z "${DRAUGR_MODEL:-}" ] || return 1
    printf 'anthropic'
}

# sbx 0.37.1 refused `sbx secret set -g anthropic --oauth` with this error:
#
#   ERROR: anthropic OAuth cannot be started from `sbx secret set`;
#          sign in from inside the Claude sandbox
#
# Use Claude Code to sign in. The sbx proxy then uses the saved token for
# other mounds. If you already have an API key, set it directly.
dr_agent_signin() {
    printf 'Sign in to Claude Code inside a mound.\n'
    printf '  Run dr-go. Then run /login in Claude Code.\n'
    printf 'sbx saves the token for all mounds. You can use it without rebuilding.\n'
    printf 'If you have an API key, run  echo "$KEY" | sbx secret set -g %s\n' "$1"
}

# ---------------------------------------------------------------------------
# Plugins
#
# Claude Code keeps a plugin library at ~/.claude/plugins. Two environment
# variables select a different directory:
#
#   CLAUDE_CODE_PLUGIN_CACHE_DIR   Read and write the library during a build.
#   CLAUDE_CODE_PLUGIN_SEED_DIR    Read the shared copy at session start.
#
# CLI subcommands do not read the seed. In tests,
# `claude plugin marketplace list` showed no entries in a mound that loaded
# the seed at session start.
# ---------------------------------------------------------------------------

dr_agent_plugin_supported() { return 0; }
dr_agent_plugin_cache_var() { printf 'CLAUDE_CODE_PLUGIN_CACHE_DIR'; }
dr_agent_plugin_seed_var()  { printf 'CLAUDE_CODE_PLUGIN_SEED_DIR'; }

# Write one argument per line. The caller collects them with mapfile and
# passes them to sbx exec without splitting a quoted command string.
#
# Use -y where the CLI accepts it because the build has no terminal. On
# install and update, this can accept a command that the marketplace changed.
# dr-plugin shows the output of the CLI.
dr_agent_plugin_cli() {
    local verb=$1; shift
    local argv=(claude plugin)
    case "$verb" in
        market-add)    argv+=(marketplace add "$1") ;;
        market-remove) argv+=(marketplace remove "$1") ;;
        market-update) argv+=(marketplace update ${1:+"$1"}) ;;
        install)       argv+=(install "$1" -y) ;;
        update)        argv+=(update "$1" -y) ;;
        uninstall)     argv+=(uninstall "$1" -y) ;;
        list)          argv+=(list) ;;
        *) return 1 ;;
    esac
    printf '%s\n' "${argv[@]}"
}

# ---------------------------------------------------------------------------
# Send Claude Code to a different endpoint
#
# ANTHROPIC_BASE_URL selects the endpoint. Claude Code requires a value in
# ANTHROPIC_AUTH_TOKEN to send a request. Use a placeholder to keep live
# credentials off the local port.
#
# Claude Code selects a model tier for each request. It uses a smaller model
# for background work. If a tier has no value, Claude Code uses a cloud model
# name that the local endpoint can reject with "model not found". Set all
# three tier variables even if two of them name the same model.
# ---------------------------------------------------------------------------

dr_agent_model_supported() { return 0; }

# Claude Code selects the local provider through environment variables.
dr_agent_model_args() { return 0; }
dr_agent_launch_args() { return 0; }

# Claude Code needs no extra session variables. Clipboard behavior is untested.
dr_agent_session_env() { return 0; }

# dr-go handles the Claude Code continuation flags.
# shellcheck disable=SC2034  # dr-go reads the prepared array and explanation.
dr_agent_session_prepare() {
    shift
    DR_AGENT_SESSION_ARGS=("$@")
    DR_AGENT_SESSION_DROPPED=
}

# dr_agent_model_env <url> <model> <fast>: one KEY=value on each line, for the rcfile.
dr_agent_model_env() {
    printf 'ANTHROPIC_BASE_URL=%s\n'             "$1"
    printf 'ANTHROPIC_AUTH_TOKEN=%s\n'           'draugr-local'
    printf 'ANTHROPIC_DEFAULT_OPUS_MODEL=%s\n'   "$2"
    printf 'ANTHROPIC_DEFAULT_SONNET_MODEL=%s\n' "$2"
    printf 'ANTHROPIC_DEFAULT_HAIKU_MODEL=%s\n'  "${3:-$2}"
}

# ---------------------------------------------------------------------------
# The session that --continue needs
#
# Claude Code puts <uuid>.jsonl transcripts directly in the project directory.
# --continue reads the newest one. If the directory has no transcript, Claude
# Code prints "No conversation found to continue" and exits.
#
# List only flags that take no value. --resume takes an optional session ID.
# If dr-go drops --resume, Claude Code can read the remaining ID as a prompt.
# ---------------------------------------------------------------------------

dr_agent_session_flags() { printf '%s\n' --continue -c; }

# Show the long flag in the attach command. dr-go drops it if the mound
# has no transcript.
dr_agent_continue_args() { printf '%s\n' --continue; }

# sbx knows "claude" as a built-in, so the name is the reference, and
# Claude Code needs no kit of its own beyond the project's.
dr_agent_workload_ref() { printf '%s' "$DRAUGR_AGENT"; }

# sbx mounts the shared store at ~/.claude/skills, so Draugr sends nothing.
dr_agent_skills_attach() { return 0; }

# The program in the mound is called claude, the same as the agent.
dr_agent_command() { printf '%s' "$DRAUGR_AGENT"; }
dr_agent_kit_ref() { return 1; }

# Claude Code reads its endpoint from ANTHROPIC_BASE_URL, which
# dr_agent_model_env exports into the same attach file. So there is nothing
# to prepare in the mound.
dr_agent_model_setup() { return 0; }

# This agent reads its instructions from the repository, which the mound
# already mounts, so it keeps no persona file in its home to push.
dr_agent_persona_path()  { return 1; }
dr_agent_persona_setup() { return 0; }

# The plugin seed variable sends this agent to the mounted library, so the
# plugins need no copying into the mound.
dr_agent_plugin_attach() { return 0; }

# Print the answer because sbx exec can fail on its own. The caller treats
# an empty result as unknown and keeps the continuation flag.
dr_agent_session_present() {
    dr_mound_sh 'command -v find >/dev/null 2>&1 || { printf "unknown\n"; exit 0; }
                 if [ ! -d "$1" ]; then printf "none\n"; exit 0; fi
                 s=$(find "$1" -maxdepth 1 -type f -name "*.jsonl" 2>/dev/null |
                     head -1)
                 if [ -n "$s" ]; then printf "present\n"; else printf "none\n"; fi' \
        "$(dr_mem_mound_dir "$1")"
}
