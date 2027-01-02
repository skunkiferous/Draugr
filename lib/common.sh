# shellcheck shell=bash
#
# lib/common.sh: the shared code for all dr-* commands.
#
# Commands source this file for shared functions. Keep functions that only
# one command uses in that command. Start internal names with _dr_ to reduce
# collisions with values in project configuration.
# See docs/HACKING.md for the Bash patterns used here.

# If this file is already loaded, return to the caller. An exit would
# stop the caller's script.
[ -n "${_DR_COMMON_LOADED:-}" ] && return 0
_DR_COMMON_LOADED=1

DRAUGR_VERSION="0.20.0"

# --- Find the Draugr installation -------------------------------------------
#
# A command can start through a symlink in ~/.local/bin. Then
# $BASH_SOURCE[0] holds the link path. Follow links to find ../share/.
_dr_self="${BASH_SOURCE[0]}"
while [ -L "$_dr_self" ]; do
    _dr_link=$(readlink "$_dr_self")
    # An absolute target replaces the path. A relative target starts from the
    # directory that holds the link.
    case "$_dr_link" in
        /*) _dr_self=$_dr_link ;;
        *)  _dr_self=$(dirname "$_dr_self")/$_dr_link ;;
    esac
done

# This file is lib/common.sh, so the root of the project is one directory up.
DRAUGR_ROOT=$(cd "$(dirname "$_dr_self")/.." && pwd)
DRAUGR_SHARE="$DRAUGR_ROOT/share"
unset _dr_self _dr_link
# Export these values so host hooks can find share/ and identify
# the Draugr installation that ran them.
export DRAUGR_ROOT DRAUGR_SHARE DRAUGR_VERSION

# ---------------------------------------------------------------------------
# Output
#
# Send diagnostics to stderr so callers can pipe stdout. If stderr
# goes to a file or pipe, or if NO_COLOR is set, omit color codes.
# See https://no-color.org.
# ---------------------------------------------------------------------------

# -t 2 checks whether stderr is a terminal. Bash reads \033 in $'...'
# as an escape character. It keeps all four characters in '\033'.
if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    _DR_RED=$'\033[31m'; _DR_YELLOW=$'\033[33m'; _DR_GREEN=$'\033[32m'
    _DR_BLUE=$'\033[34m'; _DR_DIM=$'\033[2m';    _DR_BOLD=$'\033[1m'
    _DR_OFF=$'\033[0m'
else
    # Empty color strings keep the same printf calls usable without escapes.
    _DR_RED=; _DR_YELLOW=; _DR_GREEN=; _DR_BLUE=; _DR_DIM=; _DR_BOLD=; _DR_OFF=
fi

# Use DR_PROG as the message prefix if the caller set it. Otherwise
# remove the directory path from the script name and use that.
_dr_prog() { printf '%s' "${DR_PROG:-${0##*/}}"; }

# Four levels of message, one format: "<prog>: <message>", in color, on stderr.
dr_info()  { printf '%s%s:%s %s\n'   "$_DR_BLUE"   "$(_dr_prog)" "$_DR_OFF" "$*" >&2; }
dr_ok()    { printf '%s%s:%s %s\n'   "$_DR_GREEN"  "$(_dr_prog)" "$_DR_OFF" "$*" >&2; }
dr_warn()  { printf '%s%s:%s %s\n'   "$_DR_YELLOW" "$(_dr_prog)" "$_DR_OFF" "$*" >&2; }
dr_error() { printf '%s%s:%s %s\n'   "$_DR_RED"    "$(_dr_prog)" "$_DR_OFF" "$*" >&2; }

# If DRAUGR_DEBUG is not set, this prints nothing. Scripts can call it often.
dr_debug() {
    [ -n "${DRAUGR_DEBUG:-}" ] || return 0
    printf '%s%s: %s%s\n' "$_DR_DIM" "$(_dr_prog)" "$*" "$_DR_OFF" >&2
}

# dr_die <message> [remedy...]
# State what failed first. If you know how to fix it, include the command
# or next step.
# dr_die_code <code> <message> [step...]: dr_die with a chosen exit code.
#
# Exit codes are part of what Draugr promises, so a command that has to
# tell two kinds of failure apart says which code it means here, rather
# than printing the message itself and calling exit with its own formatting.
# dr_die is this with code 1.
dr_die_code() {
    local _code=$1
    shift
    dr_error "$1"
    shift
    # Print the remaining arguments below the error as steps to fix it.
    local line
    for line in "$@"; do
        printf '  %s%s%s\n' "$_DR_DIM" "$line" "$_DR_OFF" >&2
    done
    exit "$_code"
}

dr_die() { dr_die_code 1 "$@"; }

dr_heading() { printf '\n%s%s%s\n' "$_DR_BOLD" "$*" "$_DR_OFF" >&2; }

# --- The pinned Forge ports -------------------------------------------------
#
# lib/forge/ports.conf defines each fixed Forge port. PowerShell uses
# lib/forge/ports.ps1 to read the same file. Keep the Bash reader here because
# dr-setup and dr-reach do not load lib/forge/common.sh. tests/forge.bats
# rejects duplicate definitions.
#
# Read the file as data. Never run its contents. If a definition is missing or
# invalid, stop. A fallback can hide conflicting values.
_dr_read_forge_ports() {
    local file=$1 line name value
    [ -f "$file" ] || dr_die "the Forge port definitions are missing at $file." \
        "Restore lib/forge/ports.conf in this Draugr installation."
    while IFS= read -r line || [ -n "$line" ]; do
        # Trim surrounding blanks, then skip blank and comment lines.
        line=${line#"${line%%[![:space:]]*}"}
        line=${line%"${line##*[![:space:]]}"}
        case "$line" in ''|'#'*) continue ;; esac
        name=${line%%=*}
        value=${line#*=}
        # Match the whole line to catch invalid definitions.
        if [ "$name" = "$line" ] || ! [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] ||
           ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ] || [ "$value" -gt 65535 ]; then
            dr_die "$file has a line that is not NAME=<port number>:" "  $line"
        fi
        printf -v "$name" '%s' "$value"
    done < "$file"

    # Fail now rather than paste an empty port into a command line or a rule.
    local want
    for want in _DR_FORGE_SSH_PORT _DR_FORGE_UIA_PORT _DR_FORGE_UE_PORT \
                _DR_FORGE_PROXY_PORT _DR_FORGE_VAULT_PORT; do
        [ -n "${!want:-}" ] || dr_die "$file does not define $want."
    done
}
_dr_read_forge_ports "$DRAUGR_ROOT/lib/forge/ports.conf"

# dr_help [file]: print the first comment block of a script as its help text.
#
# Use the header as the source for --help. A fixed line range can print the
# first command if an edit shortens the header.
#
# Skip the shebang and strip the first "# " from each comment. Stop at
# a ShellCheck directive or a line of code. Store blank comment lines
# until the next line of text so that help ends on text.
dr_help() {
    awk 'NR == 1         { next }
         /^# shellcheck/ { exit }
         /^#/            {
                           sub(/^# ?/, "")
                           if ($0 == "") { pending++; next }
                           while (pending-- > 0) print ""
                           pending = 0
                           print
                           next
                         }
                         { exit }' "${1:-$0}"
}

# ---------------------------------------------------------------------------
# Locating sbx.exe
#
# WSL does not include sbx.exe on PATH by default. Find the Windows
# executable and set DRAUGR_SBX in the current process.
# ---------------------------------------------------------------------------

# Try the four locations in order. On success, print the path and
# return 0. If none contains sbx, return 1.
dr_find_sbx() {
    # 1. This process found sbx before, or the user set DRAUGR_SBX.
    if [ -n "${DRAUGR_SBX:-}" ] && [ -x "$DRAUGR_SBX" ]; then
        printf '%s' "$DRAUGR_SBX"
        return 0
    fi

    # 2. Try PATH. Git Bash can already have an entry for sbx.exe.
    local candidate
    for candidate in sbx.exe sbx; do
        if command -v "$candidate" >/dev/null 2>&1; then
            # Save the path that command -v returns.
            DRAUGR_SBX=$(command -v "$candidate")
            dr_debug "found sbx on PATH: $DRAUGR_SBX"
            printf '%s' "$DRAUGR_SBX"
            return 0
        fi
    done

    # 3. Ask Windows for LOCALAPPDATA and remove its CRLF line ending.
    # An unset variable comes back as the literal text %LOCALAPPDATA%.
    local localappdata
    if command -v cmd.exe >/dev/null 2>&1; then
        localappdata=$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r\n')
        if [ -n "$localappdata" ] && [ "$localappdata" != '%LOCALAPPDATA%' ]; then
            # Change C:\Users\x\AppData\Local into /mnt/c/..., then test it.
            candidate="$(dr_path_from_win "$localappdata")/DockerSandboxes/bin/sbx.exe"
            if [ -x "$candidate" ]; then
                DRAUGR_SBX=$candidate
                dr_debug "found sbx via LOCALAPPDATA: $DRAUGR_SBX"
                printf '%s' "$DRAUGR_SBX"
                return 0
            fi
        fi
    fi

    # 4. Search the standard install paths for each drive and user.
    # Leave $glob unquoted so Bash expands it. If it finds no match,
    # -x rejects the literal pattern.
    local glob
    for glob in \
        /mnt/*/Users/*/AppData/Local/DockerSandboxes/bin/sbx.exe \
        /mnt/*/Users/*/AppData/Local/Microsoft/WinGet/Links/sbx.exe
    do
        for candidate in $glob; do
            if [ -x "$candidate" ]; then
                DRAUGR_SBX=$candidate
                dr_debug "Found sbx in a standard install directory: $DRAUGR_SBX"
                printf '%s' "$DRAUGR_SBX"
                return 0
            fi
        done
    done

    return 1
}

# dr_sbx <args...>: run sbx. If DRAUGR_DEBUG is set, log the full command line.
dr_sbx() {
    local sbx
    sbx=$(dr_find_sbx) || dr_die \
        "cannot find sbx.exe" \
        "WSL does not include sbx.exe on PATH by default." \
        "If sbx is missing, run winget install Docker.sbx in Windows." \
        "If sbx is already installed, set its path with export DRAUGR_SBX=/mnt/c/path/to/sbx.exe"
    dr_debug "sbx $*"
    "$sbx" "$@"
}

# ---------------------------------------------------------------------------
# Use the sandboxd log to explain creation errors
#
# If creation fails, sbx can report only the line below.
# "500 Internal Server Error: failed to run sandbox container"
# A test on sbx 0.37.1 found the missing file in the daemon log.
# The log included the command, exit code, and output.
#
#   commands.install[2] (uv pip install -r requirements.txt): exited 2 after 13ms
#     -- captured output --
#     error: File not found: `requirements.txt`
#
# The log format is undocumented and can change. If Draugr cannot
# find a cause there, the caller still shows its general advice.
# ---------------------------------------------------------------------------

# Find daemon.log from the sbx path, as in dr_skills_dir. Return 1
# if either the executable or the log is missing.
dr_sbx_daemon_log() {
    local sbx_exe log
    sbx_exe=$(dr_find_sbx) || return 1
    log="$(dirname "$(dirname "$sbx_exe")")/sandboxes/state/sandboxd/daemon.log"
    [ -f "$log" ] || return 1
    printf '%s\n' "$log"
}

# Return the current size of daemon.log in bytes. Use this offset
# to read only data that the next operation adds. Always print a number.
dr_sbx_log_mark() {
    local log size
    log=$(dr_sbx_daemon_log) || { printf '0\n'; return 0; }
    size=$(wc -c < "$log" 2>/dev/null) || size=0
    printf '%s\n' "${size//[^0-9]/}"
}

# dr_sbx_log_error <mark>: read an error after the byte offset.
# Return 1 if there is no error to report.
dr_sbx_log_error() {
    local mark=${1:-0} log out
    command -v jq >/dev/null 2>&1 || return 1
    log=$(dr_sbx_daemon_log) || return 1
    # fromjson? skips incomplete lines while sandboxd writes the log.
    # The -r option prints line breaks from the error field as real newlines.
    #
    # The sailor VM supervisor puts escaped JSON inside the .msg of
    # an outer INFO entry. Read that field to find errors such as this one.
    #
    #   "level":"INFO","msg":"{\"level\":\"error\",\"component\":\"sailor\",
    #     \"msg\":\"failed to create vm\",\"error\":\"...Failed to open block
    #     device ...: ... (os error 32)\"}"
    #
    # Prefer the last outer error with a stage. sbx uses it to report
    # creation failures. Then try the last nested error, then the
    # last outer error. In one failed VM start, nine nested lines named
    # the cause. The only outer error was "endpoint not connected",
    # which was a result of the failure.
    out=$(tail -c "+$((mark + 1))" "$log" 2>/dev/null \
              | jq -srR 'split("\n") | map(fromjson?)
                        | (map(select(.level == "ERROR" and (.error // "") != "")))
                          as $outer
                        | (map(.msg? // "" | fromjson?
                               | select(type == "object")
                               | select((.level // "") | ascii_downcase == "error")
                               | select((.error // "") != "")))
                          as $nested
                        | (($outer | map(select(has("stage"))) | last)
                           // ($nested | last)
                           // ($outer | last))
                        | .error // empty' 2>/dev/null) || return 1
    [ -n "$out" ] || return 1
    printf '%s\n' "$out"
}

# dr_sbx_state_alias <running|stopped>: check the sandboxd state link.
#
# sbx uses a Windows directory junction named sboxd-<hash> as a
# short path to <root>/sandboxes/state/sandboxd. Containerd uses
# that path for the state directory.
#
# Two sbx 0.53.0 failures left the mound disks intact. After
# sbx daemon stop, a plain directory replaced the link. At the
# next start, the daemon printed "socket state alias ... is not a directory junction".
# In the second failure, the link disappeared while the daemon
# was running. Mounds that were already running kept going.
# The next start failed with this error and left a plain directory.
# "failed to find valid erofs layer blob: GetFileAttributesEx ...\sboxd-..."
#
# Read the last path named in daemon.log. sandboxd logs that path
# during startup, for example when it checks fsverity or loads
# the shims. That gives the path used for the current or last run.
# On the tested machine, TEMP, TMP, and C:\Temp led to the same
# place, so the test could not distinguish their roles.
#
# WSL presents a junction as a symlink. Bash -L recognizes it,
# and readlink shows the target without a call to Windows.
#
# Print "<what> <windows path>" on stdout and return one of these codes.
#   0  junction   the link points to the state directory
#      absent     the daemon is stopped and will create it at startup
#   1  plain      the path is occupied by a directory or file
#      elsewhere  the link points to a different directory
#      absent     the daemon is running and mound starts will fail
#   2  no output  no log or no link path in the log
dr_sbx_state_alias() {
    local daemon=${1:-stopped} log state win p target
    log=$(dr_sbx_daemon_log) || return 2
    state=$(dirname "$log")
    # JSON doubles each backslash. A Windows path component can contain
    # a space, but a quote or backslash ends the match for that component.
    win=$(grep -oE '[A-Za-z]:(\\\\[^"\\]+)*\\\\sboxd-[0-9a-f]+' "$log" 2>/dev/null | tail -n 1) || :
    [ -n "$win" ] || return 2
    win=${win//\\\\/\\}
    p=$(dr_path_from_win "$win") || return 2

    # Use -L first so a link with a missing target is still recognized.
    if [ -L "$p" ]; then
        target=$(readlink -f "$p" 2>/dev/null) || target=
        if [ -n "$target" ] && [ "$target" = "$(readlink -f "$state")" ]; then
            printf 'junction %s\n' "$win"
            return 0
        fi
        printf 'elsewhere %s\n' "$win"
        return 1
    fi
    if [ -e "$p" ]; then
        printf 'plain %s\n' "$win"
        return 1
    fi
    printf 'absent %s\n' "$win"
    [ "$daemon" != running ]
}

# dr_sbx_last_start_failed <sandbox>: report a failed start that still applies.
#
# After a hard reset, sandboxd can open the block images of a
# mound with a runtime record and keep those files open. A start
# then returns HTTP 500 even if sbx ls correctly reports the
# mound stopped. The log records the error.
#
# sbx 0.53.0 logs the host API's response in one entry.
#
#   "msg":"http request","uri":"/sandbox/draugr-researcher/start",
#   "route":"/sandbox/:name/start","status":500,
#   "error":"code=500, message=failed to start runtime, internal=..."
#
# In this entry, uri names the mound, status gives the HTTP code,
# and error gives the cause.
#
# A later successful start of the same mound clears the error.
# A later daemon start also clears it. Look for
# "api server started successfully". Use the order of the entries.
# Offset changes at daylight saving time make sorting by timestamp text
# unreliable.
#
# Keep the last 4 MB to limit the cost on every dr-doctor run.
# In a test, a full 24 MB read took 1.9 s. The last 4 MB took
# 0.23 s. If the window contains a failed start, it also contains
# all later entries that can clear it.
#
# Return codes
#   0  no failed start that still applies
#   1  failed start, with the cause on stdout
#   2  no jq, no log, or no start for this mound in the search window
dr_sbx_last_start_failed() {
    local name=${1:-} log out
    [ -n "$name" ] || return 2
    command -v jq >/dev/null 2>&1 || return 2
    log=$(dr_sbx_daemon_log) || return 2
    # fromjson? skips a line cut off by the byte limit or an ongoing write.
    # Use "unknown" for a missing start entry. Empty output means an entry
    # exists and leaves no failure to report.
    #
    # jq's // handles null and false. It keeps an empty error string.
    # Check its length to make sure that a 500 with no cause still reports
    # the status code.
    out=$(tail -c 4000000 "$log" 2>/dev/null \
              | jq -srR --arg uri "/sandbox/$name/start" \
                  'split("\n") | map(fromjson?) | to_entries
                   | (map(select(.value.msg == "http request"
                                 and .value.uri == $uri)) | last) as $start
                   | (map(select(.value.msg
                                 == "api server started successfully"))
                      | last) as $up
                   | if $start == null then "unknown"
                     elif (($start.value.status // 0) < 500) then empty
                     elif ($up != null and $up.key > $start.key) then empty
                     elif (($start.value.error // "") | length) > 0
                     then $start.value.error
                     else "status \($start.value.status)"
                     end' 2>/dev/null) || return 2
    [ "$out" = unknown ] && return 2
    [ -n "$out" ] || return 0
    # Remove control characters so the log cannot move the cursor or add
    # a line to the report. The disk-held error marker uses ASCII, so this
    # keeps that marker readable.
    printf '%s\n' "$(dr_text_printable "$out")"
    return 1
}

# dr_sbx_disk_held <text>: return 0 when a start failed because sandboxd
# still holds the disk images open. dr-up and dr-doctor use the same test.
#
# In a test, the image was still open until sbx daemon stop released it.
# Recommend stopping the daemon only for this signature. The command
# also stops every running mound.
dr_sbx_disk_held() {
    case "${1:-}" in
        *"os error 32"* | *"used by another process"*) return 0 ;;
    esac
    return 1
}

# ---------------------------------------------------------------------------
# Path translation
#
# The same workspace uses a different path in each environment.
#
#   WSL      /mnt/c/src/myproject   the path for cd and Git on the host
#   Windows  C:\src\myproject       the path that sbx.exe accepts
#   Mound    /c/src/myproject       the path where sbx mounts it
#
# These helpers convert strings without calling wslpath. CI can
# test the conversions without WSL.
# ---------------------------------------------------------------------------

# dr_path_win /mnt/c/src/p -> C:\src\p
dr_path_win() {
    # `local` keeps these variables out of the scope of the caller. A name with
    # no value (drive, rest) only declares the variable as local.
    local p=$1 drive rest

    # Accept /mnt/<drive> and paths below it. The drive is one
    # letter. Return 1 for any other path.
    case "$p" in
        /mnt/[A-Za-z]/*|/mnt/[A-Za-z]) : ;;
        *) return 1 ;;
    esac

    # Take the drive letter at offset 5 and the rest of the path after it.
    drive=${p:5:1}
    rest=${p:6}

    # Remove one leading slash and convert the rest to backslashes.
    # tr reads the two backslashes in its argument as one.
    # shellcheck disable=SC1003
    printf '%s:\\%s' "$(printf '%s' "$drive" | tr '[:lower:]' '[:upper:]')" "$(printf '%s' "${rest#/}" | tr '/' '\\')"
}

# dr_path_win_kit <path>: give sbx.exe a path to a local kit.
#
# sbx reads and packs a kit on the host. A WSL network path works
# for that read, but the microVM cannot bind-mount a workspace
# through the Windows network redirector. Use dr_path_win for a workspace.
#
# sbx 0.37.1 accepted a kit under ~/.config on ext4 at
# \\wsl.localhost\<distro>\.... It ran the kit's install command and
# applied its network rule. That allows the default kit store to
# use ~/.config/draugr/kits.
dr_path_win_kit() {
    local p=$1 out

    # Use the drive letter if the path is already on a Windows drive.
    if out=$(dr_path_win "$p"); then
        printf '%s' "$out"
        return 0
    fi

    # Use WSL_DISTRO_NAME for the network path. CI can set it in a fixture.
    [ -n "${WSL_DISTRO_NAME:-}" ] || return 1
    # shellcheck disable=SC1003  # '\\' is one escaped backslash for tr, not bash
    printf '\\\\wsl.localhost\\%s%s' \
        "$WSL_DISTRO_NAME" "$(printf '%s' "$p" | tr '/' '\\')"
}

# dr_path_mound /mnt/c/src/p -> /c/src/p
# Remove /mnt because sbx uses the Windows drive and path in the mound.
dr_path_mound() {
    local p=$1
    case "$p" in
        /mnt/[A-Za-z]/*|/mnt/[A-Za-z]) printf '%s' "${p#/mnt}" ;;
        *) return 1 ;;
    esac
}

# dr_path_from_win 'C:\Users\x' -> /mnt/c/Users/x
dr_path_from_win() {
    local p=$1 drive rest

    # Accept "C:\...", "C:/...", or "C:". Escape the backslash
    # in the Bash pattern so the bracket matches either slash.
    case "$p" in
        [A-Za-z]:[\\/]*|[A-Za-z]:) : ;;
        *) return 1 ;;
    esac

    drive=$(printf '%s' "${p:0:1}" | tr '[:upper:]' '[:lower:]')
    rest=${p:2}                     # all the text after "C:"
    # shellcheck disable=SC1003
    printf '/mnt/%s%s' "$drive" "$(printf '%s' "$rest" | tr '\\' '/')"
}

# dr_simple_name <text>: check one part of a path.
#
# Names from a registry or tool can become paths to files that Draugr
# reads or changes. Check each derived component before joining them.
# A joined path can hide an empty part or a parent directory reference.
#
# Allow letters, digits, and _ . + -. Reject an empty name, a name
# made only of dots, a leading hyphen, and path separators. The
# leading hyphen could make another command treat the name as a flag.
dr_simple_name() {
    case "$1" in
        ''|.|..|-*)          return 1 ;;
        *[!A-Za-z0-9_.+-]*)  return 1 ;;
    esac
    # Nothing but dots, of any length.
    case "$1" in
        *[!.]*) ;;
        *)      return 1 ;;
    esac
    return 0
}

# dr_path_contained <root> <path>: check whether path lies below root.
#
# readlink -f resolves links and parent references before comparison.
# An ordinary-looking name can still point outside the intended root.
# If both paths resolve to the root itself, return 1 to protect it.
dr_path_contained() {
    local root=$1 path=$2 rroot rpath
    rroot=$(readlink -f -- "$root" 2>/dev/null) || return 1
    rpath=$(readlink -f -- "$path" 2>/dev/null) || return 1
    [ -n "$rroot" ] && [ -n "$rpath" ] || return 1
    [ "$rpath" != "$rroot" ] || return 1
    case "$rpath" in
        "$rroot"/*) return 0 ;;
    esac
    return 1
}

# dr_require_win_path <path>: stop if the workspace is off a Windows drive.
dr_require_win_path() {
    dr_path_mound "$1" >/dev/null 2>&1 && return 0
    dr_die \
        "$1 is not on a Windows drive" \
        "sbx.exe needs a workspace on a Windows drive. It cannot mount one from the Linux filesystem in WSL." \
        "Move the project to /mnt/c/ or another Windows drive. Run the command from the new location."
}

# dr_path_canon_case <path>: use the spelling on disk for a Windows path.
#
# On a drive that ignores case, /mnt/c/code and /mnt/c/Code can
# refer to one directory. Git, pwd, and $PWD can still report
# the spelling that the user typed. Bash compares that text by case.
#
# This once caused a trust lookup to miss a previously trusted
# configuration. The hash matched, but grep -xF compared both the
# hash and the path. Draugr blocked the hook and skipped .draugr.conf.
# The defaults for the agent, mound, ports, and mounts then applied.
#
# Only resolve the case of /mnt/<drive>/ paths. On WSL's ext4
# filesystem, two spellings can name different files. List each
# directory in turn to read its actual spelling. A test with -e
# alone cannot tell which spelling a case-insensitive drive uses.
dr_path_canon_case() {
    local p=$1 out rest comp pick lc entry name

    case "$p" in
        /mnt/[A-Za-z]/*) : ;;
        *) printf '%s' "$p"; return 0 ;;
    esac

    out=/mnt/${p:5:1}
    rest=${p:7}

    # Disable pathname expansion while splitting on /. Otherwise a
    # component like [0-9] or * can expand to a different name.
    # Read $- to restore the previous noglob setting.
    local had_f=0
    case $- in *f*) had_f=1 ;; esac
    set -f
    local oldifs=$IFS
    IFS=/
    # shellcheck disable=SC2086  # the split on "/" is the purpose
    set -- $rest
    IFS=$oldifs
    if [ "$had_f" = 0 ]; then set +f; fi

    # Use dotglob to find paths like .draugr. Use nullglob so a
    # missing directory yields no match. Restore both settings for the caller.
    #
    # Test these options in if statements. Each branch can record an
    # option without treating an unset option as a failure.
    local had_dot=0 had_null=0
    if shopt -q dotglob; then had_dot=1; fi
    if shopt -q nullglob; then had_null=1; fi
    shopt -s dotglob nullglob

    for comp in "$@"; do
        [ -n "$comp" ] || continue
        pick=''
        lc=${comp,,}
        for entry in "$out"/*; do
            name=${entry##*/}
            # Prefer an exact name. Otherwise keep the first match
            # that differs only in case. A case-sensitive mount can
            # contain both spellings.
            if [ "$name" = "$comp" ]; then pick=$name; break; fi
            if [ -z "$pick" ] && [ "${name,,}" = "$lc" ]; then pick=$name; fi
        done
        # Keep the requested spelling if the directory has no match.
        out="$out/${pick:-$comp}"
    done

    if [ "$had_dot" = 0 ]; then shopt -u dotglob; fi
    if [ "$had_null" = 0 ]; then shopt -u nullglob; fi
    printf '%s' "$out"
}

# ---------------------------------------------------------------------------
# Repository helpers
# ---------------------------------------------------------------------------

# Print the working tree root. If Git cannot find it, stop with advice.
dr_repo_root() {
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null) || dr_die \
        "$PWD is not a git repository" \
        "Run 'git init' here, or change to a directory in your project's Git repository." \
        "To create a repository through Draugr, set DRAUGR_ON_MISSING_REPO and run dr-init."
    # Use the spelling on disk before callers derive the trust key,
    # kit stamp, and mound name from the repository path.
    dr_path_canon_case "$root"
}

# With no repository or no commits, Git can return 128. Return success
# with no branch name so callers with set -e can continue, such as dr-init
# when it starts in a directory with no repository.
dr_repo_branch() {
    git -C "${1:-$PWD}" rev-parse --abbrev-ref HEAD 2>/dev/null || true
}

dr_repo_is_clean() {
    [ -z "$(git -C "${1:-$PWD}" status --porcelain 2>/dev/null)" ]
}

# dr_last_commit_line: print "<short hash> <subject>" for one revision.
#
# dr-status uses the host's HEAD for this line. Asking the mound
# could start it. The counts for unsent or unmerged work use the
# fetched ref from the last dr-sync.
#
# Use Git's %s format to get the subject without the body. Under
# UTF-8, count characters. Replace characters after the first 79
# with an ellipsis if the subject exceeds 80 characters.
#
# Return 1 with no output if the revision is missing. This also covers
# the empty repository that dr-init can create.
dr_last_commit_line() {
    local rev=${1:-HEAD} dir=${2:-$DR_REPO} short subject
    short=$(git -C "$dir" rev-parse --short --verify --quiet "$rev") || return 1
    subject=$(git -C "$dir" log -1 --format=%s "$rev" 2>/dev/null) || return 1
    [ "${#subject}" -le 80 ] || subject="${subject:0:79}…"
    printf '%s %s' "$short" "$subject"
}

# ---------------------------------------------------------------------------
# Configuration
#
# Later layers replace values from earlier layers. The order is
# built-in defaults, user configuration, project configuration,
# local project configuration, environment, then flags.
#
# Source each file in the current shell so its assignments take
# effect. Compare the values before and after each file to record
# the source that dr-config shows.
# ---------------------------------------------------------------------------

DR_CONFIG_USER="${DRAUGR_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/draugr}"
DR_TRUST_FILE="$DR_CONFIG_USER/trusted"

# The local bindings table lives beside trusted. Both files control
# what the mound can reach.
DR_NAMES_FILE="$DR_CONFIG_USER/names"

# Agents that sbx can run. Claude Code and Codex have their own
# modules under lib/agents/. Other agents use default.sh.
# Add an agent here to include its argument key in DR_KEYS.
# Update built-in names from "sbx create --help" after an upgrade. This list
# uses sbx 0.57.0. Draugr uses the list for agent arguments. For
# hermes-local, dr_agent_workload_ref returns a kit reference. sbx reserves
# kit.shortcuts.<name> for built-in agents.
DR_AGENTS=(antigravity claude codex copilot cursor devin docker-agent droid hermes-local kiro opencode shell)

# dr_agent_args_key <agent>: build the argument key for one agent.
# Uppercase the agent name and replace hyphens with underscores.
# For example, docker-agent needs DRAUGR_AGENT_ARGS_DOCKER_AGENT.
# The last hyphen in tr's first set means a literal hyphen.
#
# Define this function before building DR_KEYS when the file loads.
dr_agent_args_key() {
    printf 'DRAUGR_AGENT_ARGS_%s' "$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
}

# The configuration keys that dr-config lists. dr-doctor uses
# this list when it reports the configuration.
DR_KEYS=(
    DRAUGR_AGENT DRAUGR_AGENT_ARGS DRAUGR_AGENT_CONTINUE DRAUGR_ATTACH DRAUGR_SANDBOX DRAUGR_MEMORY DRAUGR_CPUS DRAUGR_CLONE
    DRAUGR_TEMPLATE DRAUGR_KIT DRAUGR_KIT_STORE DRAUGR_MOUNTS
    DRAUGR_WIN_PUBLISH DRAUGR_WIN_REACH DRAUGR_WSL_REACH
    DRAUGR_MODEL DRAUGR_MODEL_URL DRAUGR_MODEL_FAST DRAUGR_MODEL_CTX
    DRAUGR_ENV
    DRAUGR_DATA DRAUGR_DATA_PUSH DRAUGR_DATA_PULL DRAUGR_DATA_DELETE DRAUGR_DATA_CHMOD
    DRAUGR_DATA_DIFF_MAX
    DRAUGR_BRANCH DRAUGR_REMOTE DRAUGR_REQUIRE_CLEAN DRAUGR_AUTO_SYNC DRAUGR_SEND_MERGE
    DRAUGR_AUTO_SEND DRAUGR_AUTO_MERGE DRAUGR_ON_MISSING_REPO
    DRAUGR_STOP_ON_EXIT DRAUGR_CRED_CARRY
    DRAUGR_MEM_SYNC DRAUGR_MEM_STORE DRAUGR_MEM_TRANSCRIPTS
    DRAUGR_PLUGIN_STORE DRAUGR_PLUGIN_AUTO DRAUGR_NODE_AUTO
    DRAUGR_INCOMING_MAX_FILES DRAUGR_INCOMING_MAX_SIZE
    DRAUGR_ARCHIVE_MAX
    DRAUGR_REQUIRES DRAUGR_EXCLUSIVE DRAUGR_LINGER
    DRAUGR_SCAN DRAUGR_SCAN_PATTERNS DRAUGR_SCAN_FAIL
    DRAUGR_FORGE DRAUGR_FORGE_NOSCAN DRAUGR_FORGE_LAYERS DRAUGR_FORGE_EXPORTS
)

# Add one argument key per agent. Leave these keys unset by default.
# An unset key uses the general arguments. An empty value such as
# DRAUGR_AGENT_ARGS_CODEX="" gives Codex no configured arguments.
for _dr_a in "${DR_AGENTS[@]}"; do
    DR_KEYS+=("$(dr_agent_args_key "$_dr_a")")
done
unset _dr_a

# Keep this array global when a function sources this file. Without -g,
# Bash discards a local declaration at function return and can read a
# later string key as arithmetic on an indexed array.
declare -gA DR_ORIGIN=()

# Record the general arguments, their source, and the per-agent key
# that replaced them. Keep these records empty if no replacement happened.
# dr-doctor uses them to explain an override.
DR_AGENT_ARGS_REPLACED=
DR_AGENT_ARGS_REPLACED_FROM=
DR_AGENT_ARGS_REPLACED_BY=

# Keep the paths of untrusted configuration files that Draugr skipped.
# dr-config uses the list to explain why an expected value did not apply.
declare -ga DR_UNTRUSTED=()

# Record each guarded key named in a skipped file as "<key> <file>".
# Both layers of a repository can name the same key.
declare -ga DR_UNTRUSTED_KEYS=()

# DR_KEYS_RETIRED maps old keys to their replacements.
#
# An older install once accepted DRAUGR_AGENT_CONTINUE=true without
# using or reporting it. A renamed key could fail the same way and
# silently change the mound's port access.
#
# Use "<new key>|<sentence>" for each value. The key must preserve
# the previous setting's behavior. If a key splits into two, name
# the other key and explain its purpose in the sentence.
#
#     [DRAUGR_OLD_NAME]="DRAUGR_NEW_NAME|it did X, so DRAUGR_NEW_NAME is the same thing."
#
# dr_config_require_resolved reports these entries. tests/config.bats
# uses a fixture entry to exercise the mechanism.
declare -gA DR_KEYS_RETIRED=(
    [DRAUGR_PORTS]="DRAUGR_WIN_PUBLISH|This publishes mound ports on Windows."
    [DRAUGR_HOST_PORTS]="DRAUGR_WSL_REACH|This lets the mound reach ports in WSL. For ports on Windows, use DRAUGR_WIN_REACH."
)

# Save the first source that sets each retired key. Scan the environment
# first, so a later file cannot take credit for an exported value.
declare -gA DR_RETIRED_FROM=()

# Guard keys that control what the mound can reach, what leaves the
# host, and what actions Draugr can take.
#
# If Draugr skips an untrusted file, values from earlier layers still
# apply. In a test, a mount and kit came from ~/.config/draugr/config
# instead, and DRAUGR_EXCLUSIVE used its built-in default of false.
# A different kit can give the mound different network access.
#
# Stop commands that act on these settings until the user resolves
# the skipped file. Keep status and removal commands available.
# New commands use the same guard unless they opt into reporting.
#
# Put a key here if an unintended value can weaken an access limit.
# DRAUGR_AGENT is clear when the agent starts. DRAUGR_REQUIRE_CLEAN
# already defaults to refusing a start from a dirty tree.
declare -gra DR_KEYS_BOUNDARY=(
    DRAUGR_KIT DRAUGR_KIT_STORE          # the kit carries the network rules
    DRAUGR_CLONE                         # a clone, or your tree bind-mounted
    DRAUGR_MOUNTS                        # which of your directories it sees
    DRAUGR_FORGE_EXPORTS                 # which read-only mounts Samba offers
    DRAUGR_WIN_PUBLISH                   # what the mound offers to Windows
    DRAUGR_WIN_REACH DRAUGR_WSL_REACH    # what the mound may connect to, and where
    DRAUGR_ENV                           # which variables go in
    DRAUGR_MODEL_URL                     # the inference endpoint it reaches
    DRAUGR_EXCLUSIVE DRAUGR_REQUIRES     # the shared-resource guarantee
    DRAUGR_SCAN DRAUGR_SCAN_PATTERNS DRAUGR_SCAN_FAIL   # the credential guard
    DRAUGR_DATA DRAUGR_DATA_PUSH DRAUGR_DATA_DELETE     # what leaves, what is deleted
    DRAUGR_AGENT_ARGS                    # what the agent is told it may do
    DRAUGR_AGENT_CONTINUE                # resume, rather than start fresh
    DRAUGR_FORGE_NOSCAN                  # a declaration about guest protection
    DRAUGR_AGENT                         # which agent and library to use
    DRAUGR_PLUGIN_STORE DRAUGR_PLUGIN_AUTO   # whether a host library is mounted
    DRAUGR_NODE_AUTO                     # whether a kit with install-phase
                                         # network access is applied
    DRAUGR_CRED_CARRY                    # copy sign-in files during dr-up --recreate
    DRAUGR_AUTO_MERGE DRAUGR_AUTO_SEND   # whether agent commits reach your tree
    DRAUGR_SEND_MERGE                    # whether your commits merge in the mound
    DRAUGR_MEM_SYNC                      # whether conversations leave the mound
    DRAUGR_MEM_TRANSCRIPTS               # and which of them leave
)

# Allow commands that report the configuration or remove a mound.
# They still show the warning. Reports help the user resolve it.
# Removal must work even when the user chooses to leave a file untrusted.
# dr-up --recreate also creates a mound, so the guard applies to it.
#
# dr-config, dr-trust, and dr-name skip dr_context so that they can
# report or fix an unresolved configuration. Commands with both query
# and change modes set DR_CONFIG_REPORT_ONLY after parsing their options.
# Examples include dr-dep status, dr-ports, dr-policy, and dr-mem status.
_dr_config_gate_exempt() {
    case "${DR_PROG:-}" in
        dr-status|dr-log|dr-diff|dr-ls|dr-doctor) return 0 ;;   # only report
        dr-rm|dr-stop)                            return 0 ;;   # only take away
    esac
    [ -n "${DR_CONFIG_REPORT_ONLY:-}" ]
}

# shellcheck disable=SC2034  # these are the configuration keys; each dr-* reads them
_dr_defaults() {
    DRAUGR_AGENT=claude
    # dr-go gives this to the agent after "--". If it is empty, nothing
    # changes. To continue the last session by default, set it to "--continue".
    DRAUGR_AGENT_ARGS=

    # Ask the agent to resume its last session. Each module under
    # lib/agents/ supplies the matching flag. Use DRAUGR_AGENT_ARGS
    # for arguments that the configured agent accepts directly.
    DRAUGR_AGENT_CONTINUE=

    # Select how dr-go and dr-shell open a terminal in the mound.
    # SSH is the default. Over SSH, Ctrl-Z suspends the agent and fg resumes it.
    # sbx.exe runs on Windows through WSL. Ctrl-Z suspends the relay.
    # In a test on sbx 0.37.1, the connection then ended with
    # "inspect exec: context deadline exceeded".
    DRAUGR_ATTACH=ssh

    DRAUGR_SANDBOX=              # empty => draugr-<repo leaf>
    DRAUGR_MEMORY=               # empty => sbx default (50% of host RAM, max 32 GiB)
    DRAUGR_CPUS=                 # empty => sbx default (all)
    DRAUGR_CLONE=true
    DRAUGR_TEMPLATE=
    # Separate kits with spaces. sbx takes one --kit per entry and
    # merges them in order.
    DRAUGR_KIT=.draugr/kit
    DRAUGR_KIT_STORE="$DR_CONFIG_USER/kits"

    # Publish mound ports on Windows loopback. "8080:80" connects
    # Windows 8080 to mound 80. The Windows browser can reach it.
    # WSL has a separate loopback. To change the ports, use
    # dr-up --recreate or use dr-ports while the mound runs.
    DRAUGR_WIN_PUBLISH=

    # Let the mound reach Windows loopback services through its proxy
    # at host.docker.internal. HTTP clients can use the proxy directly.
    # A raw TCP connection needs a different route. The Forge SSH
    # forward uses the pinned Windows SSH port from lib/forge/ports.conf.
    DRAUGR_WIN_REACH=

    # List the ports the mound can reach in WSL. dr-up finds the WSL
    # address again because it can change at boot. Bind the service
    # to 0.0.0.0 so it listens outside WSL loopback.
    DRAUGR_WSL_REACH=
    DRAUGR_MOUNTS=

    # Set a model to use it with the agent's configured endpoint.
    # An empty value keeps the agent's usual model service.
    DRAUGR_MODEL=
    # Give a local port or a full URL. On each attach, Draugr finds
    # the current address for a port. It uses a URL as written.
    # The default uses the query-only proxy under share/ollama-proxy.
    # Ollama port 11434 also accepts DELETE /api/delete.
    #
    # The proxy can run without Draugr. If you change this port, also update
    # OLLAMA_PROXY_PORT in share/ollama-proxy/ollama-proxy. The test in
    # tests/model.bats compares both defaults.
    DRAUGR_MODEL_URL=11435
    # Set the model for background work. If empty, use DRAUGR_MODEL.
    # If two models cannot stay in memory, switching between them can
    # cost more time than using the same model for both.
    DRAUGR_MODEL_FAST=
    # Set the requested context window in tokens. Leave it empty to let the
    # agent choose. Match Ollama's num_ctx to avoid reloading the model.
    DRAUGR_MODEL_CTX=
    # Set environment variables for the agent as space-separated
    # Use NAME=value pairs for values without a Draugr key, such as the
    # threshold for session compaction. Use DRAUGR_MODEL_CTX for the context
    # window.
    DRAUGR_ENV=

    DRAUGR_DATA=
    DRAUGR_DATA_PUSH=auto
    DRAUGR_DATA_PULL=manual
    DRAUGR_DATA_DELETE=false
    DRAUGR_DATA_CHMOD=D755,F644

    # For dr-data diff, report only the name and size if a file
    # exceeds this many bytes. The default is 256 KB.
    DRAUGR_DATA_DIFF_MAX=262144

    # Limit incoming data, memory exports, and Codex plugin builds.
    # Draugr reports the key if a receive exceeds its limit.
    # Use empty or 0 to remove that limit. The size takes K, M, G,
    # or T. A number without a suffix gives bytes.
    # See dr_incoming_within_limits for the checks.
    DRAUGR_INCOMING_MAX_FILES=100000
    DRAUGR_INCOMING_MAX_SIZE=8G

    # The size limit that dr-archive export applies before writing.
    # --max-size changes it for one run. --no-data leaves out project data.
    DRAUGR_ARCHIVE_MAX=2G

    DRAUGR_BRANCH=               # empty => the branch currently checked out
    DRAUGR_REMOTE=draugr
    DRAUGR_REQUIRE_CLEAN=true
    DRAUGR_AUTO_SYNC=true

    # Make a plain dr-send behave as dr-send --merge, so the agent's
    # branch moves to the commits you sent instead of only host/<branch>.
    # The merge is --ff-only and refuses rather than forces, so it can
    # neither conflict nor write a merge commit. --no-merge turns it off
    # for one run, which is what you want while the agent is mid-task.
    DRAUGR_SEND_MERGE=false

    # Send your host commits into the mound when dr-go starts a session,
    # so the agent begins from what you have now and not from whatever it
    # saw the last time you ran dr-send. Off by default: it adds a round
    # trip to every dr-go, and it would change behaviour for every
    # existing project at once. With DRAUGR_SEND_MERGE=true the automatic
    # send fast-forwards the agent's branch as well, because that is what
    # that key already means.
    DRAUGR_AUTO_SEND=false

    # Merge the agent's commits into your branch when you leave the agent.
    # off, ff-only or on. Three values rather than a boolean, because the
    # safe middle is the one most people want: ff-only moves your branch
    # only where Git can do it without a merge commit, so it can never
    # conflict. DRAUGR_AUTO_SYNC fetches; this merges what it fetched.
    # They are separate keys because a fetch writes only remote-tracking
    # refs and cannot lose work, while a merge moves your branch.
    DRAUGR_AUTO_MERGE=off

    # Leave this off to keep mound services running when the session
    # ends. In a test, a running mound used about 1.4 GB. A cold start
    # took 4.2s and a start of an already running mound took 0.36s.
    # For a project with no background services, you can turn it on.
    DRAUGR_STOP_ON_EXIT=false

    # By default, dr-up --recreate copies the sign-in to the new mound. Set
    # this key to off to skip the copy. Accept only on and off so a typo
    # cannot cause an unwanted transfer.
    # Skipping the copy does not revoke the session. If you suspect that
    # someone else has the token, revoke the session with the provider.
    DRAUGR_CRED_CARRY=on

    # Choose what to do if the directory has no Git repository.
    # By default, stop so a mistyped path cannot create a repository.
    #   fail              stop and report the other choices
    #   create-add-all    initialize Git and commit all files
    #   create-data-only  initialize Git with .gitignore set to "*"
    #                     and transfer files through DRAUGR_DATA
    DRAUGR_ON_MISSING_REPO=fail

    DRAUGR_MEM_SYNC=auto
    DRAUGR_MEM_STORE="${XDG_DATA_HOME:-$HOME/.local/share}/draugr/memory"
    # Choose which session records to export with agent memory.
    # In this project, one transcript took 180 MB. Memory took 184 KB.
    # If you recreate a mound without the transcript, the memory
    # alone cannot restore the conversation.
    #   off     memory only
    #   newest  memory, the latest transcript, and its session files
    #   all     memory and all transcripts
    # --continue reads the latest session. Exporting all sessions
    # grows the store. Deleting files can leave the WSL disk large.
    DRAUGR_MEM_TRANSCRIPTS=newest

    # Set a directory on a Windows drive for the plugin library.
    # The mound needs to mount it. An empty value turns the feature
    # off. See docs/CLAUDE_PLUGINS.md.
    DRAUGR_PLUGIN_STORE=

    # By default, mount the Codex library and install enabled plugins in new
    # Codex mounds. Claude Code reads its library at session start.
    DRAUGR_PLUGIN_AUTO=true

    # By default, add the Node kit for the agents that run plugin hooks
    # written in JavaScript. No agent image carries node, so those hooks
    # fail without it. Set false to skip the install during mound creation.
    DRAUGR_NODE_AUTO=true

    # List repositories whose mounds must run before this one.
    # Empty means no dependencies or claims. See docs/DEPENDENCIES.md.
    DRAUGR_REQUIRES=

    # Read this key and DRAUGR_LINGER from the dependency's configuration.
    # The dependency sets how other projects can share it. A gateway
    # for one desktop can require exclusive use. A database with a
    # queue can allow multiple users.
    DRAUGR_EXCLUSIVE=false

    # Keep a dependency running for this interval after its last user
    # leaves. This can avoid a cold start after dr-up --recreate.
    # "off" leaves it running until someone stops it. Draugr leaves
    # mounds that you started yourself running.
    DRAUGR_LINGER=10m

    DRAUGR_SCAN=true
    DRAUGR_SCAN_PATTERNS=".env *.pem *.key id_rsa id_ed25519 credentials.json secrets.*"
    DRAUGR_SCAN_FAIL=block

    # Set the AppSandbox VM name to enable Forge. AppSandbox and the
    # tunnel supervisor both use this name. Leave it empty to disable
    # Forge commands. See docs/FORGE.md.
    DRAUGR_FORGE=
    DRAUGR_FORGE_EXPORTS=

    # List the guest paths where you expect Defender to skip a scan.
    # Separate paths with semicolons so spaces in names still work.
    # dr-forge init reports whether the guest matches the list.
    # Draugr makes no Defender changes. See docs/CONFIG.md.
    DRAUGR_FORGE_NOSCAN=
    # If this key is empty, bin/dr-layer omits -Root. PowerShell uses the
    # default from lib/forge/layer.ps1 and reports its source. Keep the path
    # there. tests/layer.bats rejects a second copy.
    #
    # Use fast storage for parent layers. Reads pass through every layer.
    DRAUGR_FORGE_LAYERS=
}

# --- Record the source of each key ------------------------------------------
#
# Bash indirect expansion reads a variable by name. When $k holds
# DRAUGR_AGENT, the two expressions below read that key.
#
#     ${!k}     reads the value of DRAUGR_AGENT
#     ${!k-}    reads the value or gives an empty string if unset
#     printf -v NAME  stores a value in NAME without printing it
#
# The helpers use these forms to work with every key in DR_KEYS.

# Copy each current key into a second set of variables with a prefix.
# _dr_snapshot_into _DR_PREV_ saves $DRAUGR_AGENT as $_DR_PREV_DRAUGR_AGENT, and
# the same for all keys. That is the "before" state.
_dr_snapshot_into() {
    local prefix=$1 k
    for k in "${DR_KEYS[@]}"; do
        printf -v "${prefix}${k}" '%s' "${!k-}"
    done
}

# _dr_retired_scan <origin>: record which source first set a retired key.
#
# ${!old+set} also detects an empty assignment. An empty key still
# needs to be removed or replaced. Scan the environment first.
# A later file can leave an exported value in place without setting
# it. Keep the first recorded source so the user knows where to fix it.
# If two layers set the key, the next run can report the second one.
_dr_retired_scan() {
    local origin=$1 old
    for old in "${!DR_KEYS_RETIRED[@]}"; do
        [ -n "${!old+set}" ] || continue
        [ -z "${DR_RETIRED_FROM[$old]+set}" ] || continue
        DR_RETIRED_FROM[$old]=$origin
    done
}

# Give each changed key the current layer as its source. dr-config
# uses the resulting map to report where each value came from.
_dr_attribute() {
    local prefix=$1 origin=$2 k ref
    for k in "${DR_KEYS[@]}"; do
        ref="${prefix}${k}"          # for example "_DR_PREV_DRAUGR_AGENT"
        if [ "${!k-}" != "${!ref-}" ]; then
            DR_ORIGIN[$k]=$origin
        fi
    done
}

# ---------------------------------------------------------------------------
# Named host values
#
# The project can set DRAUGR_WSL_REACH="@db @model". Each host assigns
# a value to each name, for example port db 5432 in ~/.config/draugr/names.
#
# Draugr resolves @ references after Bash runs .draugr.conf.
# Keep unresolved references as written. dr_config_require_resolved
# stops commands that need them. The same exemptions apply when Draugr
# skips a configuration file.
# ---------------------------------------------------------------------------

# The bindings of this host, keyed by name, filled by dr_name_read.
declare -gA DR_NAME_TYPE=()
declare -gA DR_NAME_VALUE=()
declare -gA DR_NAME_LINE=()

# The invalid rows, in the form "<file>:<n>: why".
# Report these separately from missing bindings. See DR_ORIGIN for -g.
declare -ga DR_NAME_BAD=()

# The references in the effective configuration, one record per use.
# Each record has "<key> <@name> <state>". The state is bound or a reason
# the name cannot resolve. The diagnostics and the gate share this list.
declare -ga DR_NAME_USED=()

# These keys accept names. Each entry gives the required type and field.
#
#   whole   the whole item is the field        DRAUGR_WSL_REACH="@db"
#   head    the field ends at the first ":"    DRAUGR_WIN_PUBLISH="@web:5173"
#   mount   the item without a :ro/:rw suffix  DRAUGR_MOUNTS="@plugins:ro"
#   single  the value is one field in the key
#
# DRAUGR_KIT uses @ in OCI digests. Draugr passes the DRAUGR_ENV
# entries to the agent as written.
declare -gra DR_NAME_KEYS=(
    DRAUGR_WIN_REACH:port:whole
    DRAUGR_WSL_REACH:port:whole
    DRAUGR_WIN_PUBLISH:port:head
    DRAUGR_MODEL_URL:port:single
    DRAUGR_MOUNTS:path:mount
    DRAUGR_FORGE_EXPORTS:path:whole
    DRAUGR_REQUIRES:path:whole
    DRAUGR_KIT_STORE:path:single
    DRAUGR_MEM_STORE:path:single
    DRAUGR_PLUGIN_STORE:path:single
)

# dr_name_is_name checks the characters allowed in a binding name.
# Start with a lowercase letter or digit. The remaining characters
# can also include underscores and hyphens.
dr_name_is_name() {
    case "${1:-}" in
        ''|*[!a-z0-9_-]*) return 1 ;;
        [!a-z0-9]*)       return 1 ;;
    esac
    return 0
}

# Check that a value fits on one line. A newline would start another
# binding. Tabs, carriage returns, and outer spaces can change the
# value when the loader reads it.
# Both dr-name set and the table loader use this check.
dr_name_value_oneline() {
    case "${1:-}" in
        *[[:cntrl:]]*)            return 1 ;;
        [[:space:]]*|*[[:space:]]) return 1 ;;
    esac
    return 0
}

# dr_name_value_ok <type> <value>: does this value fit the type?
#
# First require that the table can preserve the value.
# A port is 1 to 65535 with no leading zero. Bash arithmetic can
# interpret a leading zero as octal.
#
# A path must be absolute. dr-name set tests whether it exists, but
# the loader accepts a store path before first use creates it.
dr_name_value_ok() {
    dr_name_value_oneline "${2:-}" || return 1
    case "${1:-}" in
        port)
            case "${2:-}" in ''|0*|*[!0-9]*) return 1 ;; esac
            [ "$2" -le 65535 ] || return 1
            ;;
        path)
            case "${2:-}" in /*) ;; *) return 1 ;; esac
            ;;
        *) return 1 ;;
    esac
    return 0
}

# dr_name_read: load the bindings table and record invalid rows.
#
# Read the table as data so that it can be rewritten safely. Sourcing
# the table would run shell code if another process put it there.
dr_name_read() {
    DR_NAME_TYPE=(); DR_NAME_VALUE=(); DR_NAME_LINE=(); DR_NAME_BAD=()
    [ -f "$DR_NAMES_FILE" ] || return 0

    local n=0 line type name value
    # Read the last line even if it ends without a newline.
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        # Strip a carriage return from a Windows line ending.
        line=${line%$'\r'}
        case "$line" in
            ''|'#'*|[[:space:]]*'#'*) continue ;;
        esac

        # read gives the last variable the rest of the line, including
        # spaces inside a path. It trims trailing whitespace.
        read -r type name value <<< "$line"
        [ -n "$type" ] || continue
        if ! dr_name_is_name "${name:-}"; then
            DR_NAME_BAD+=("$DR_NAMES_FILE:$n: not a usable name: ${name:-(none)}")
            continue
        fi

        # Keep the first binding and report a duplicate.
        if [ -n "${DR_NAME_TYPE[$name]+set}" ]; then
            DR_NAME_BAD+=("$DR_NAMES_FILE:$n: $name is already bound on line ${DR_NAME_LINE[$name]}")
            continue
        fi
        case "$type" in
            port|path) ;;
            *) DR_NAME_BAD+=("$DR_NAMES_FILE:$n: unknown type: $type"); continue ;;
        esac

        # Test the type here too because the user can edit the table by hand.
        if ! dr_name_value_ok "$type" "${value:-}"; then
            DR_NAME_BAD+=("$DR_NAMES_FILE:$n: not a $type: ${value:-(none)}")
            continue
        fi
        DR_NAME_TYPE[$name]=$type
        DR_NAME_VALUE[$name]=$value
        DR_NAME_LINE[$name]=$n
    done < "$DR_NAMES_FILE"
    return 0
}

# _dr_name_resolve_one <key> <wanted type> <@name> <shape>: resolve a name.
#
# Set _DR_NAME_OUT and record the use in DR_NAME_USED. Call this function
# directly. Command substitution would discard the changes in a subshell.
_dr_name_resolve_one() {
    local key=$1 want=$2 ref=$3 shape=$4 name=${3#@} have
    _DR_NAME_OUT=
    if ! dr_name_is_name "$name"; then
        DR_NAME_USED+=("$key $ref not-a-name"); return 1
    fi
    if [ -z "${DR_NAME_TYPE[$name]+set}" ]; then
        DR_NAME_USED+=("$key $ref unbound"); return 1
    fi

    # Report a type mismatch separately from a missing binding.
    have=${DR_NAME_TYPE[$name]}
    if [ "$have" != "$want" ]; then
        DR_NAME_USED+=("$key $ref wrong-type:$have:$want"); return 1
    fi

    # A list splits on whitespace. Report a path with spaces before
    # a mount or dependency can treat it as separate entries.
    if [ "$shape" != single ]; then
        case "${DR_NAME_VALUE[$name]}" in
            *[[:space:]]*) DR_NAME_USED+=("$key $ref has-space"); return 1 ;;
        esac
    fi
    DR_NAME_USED+=("$key $ref bound")
    _DR_NAME_OUT=${DR_NAME_VALUE[$name]}
    return 0
}

# _dr_name_resolve_key <key> <type> <shape>: resolve names in one key.
#
# Keep unresolved references for the report. The configuration gate
# stops commands that would act on those values.
_dr_name_resolve_key() {
    local key=$1 want=$2 shape=$3
    # Assign key before reading the variable that it names.
    local raw=${!key:-}
    # Skip parsing when the value contains no reference.
    case "$raw" in *@*) ;; *) return 0 ;; esac

    # Use parts so ShellCheck does not mistake other functions'
    # string named out for an array.
    local -a items=() parts=()
    local item head tail
    if [ "$shape" = single ]; then items=("$raw"); else read -ra items <<< "$raw"; fi

    # Find the field that can hold a name. Resolve it, then join
    # it to the rest of the item.
    for item in "${items[@]+"${items[@]}"}"; do
        head=$item; tail=
        case "$shape" in
            head)  case "$item" in *:*)       head=${item%%:*}; tail=":${item#*:}" ;; esac ;;
            mount) case "$item" in *:ro|*:rw) head=${item%:*};  tail=":${item##*:}" ;; esac ;;
        esac
        case "$head" in
            @*) _dr_name_resolve_one "$key" "$want" "$head" "$shape" && head=$_DR_NAME_OUT ;;
        esac
        parts+=("$head$tail")
    done
    printf -v "$key" '%s' "${parts[*]}"
}

# dr_name_resolve_all: the step dr_load_config runs over the final values.
dr_name_resolve_all() {
    DR_NAME_USED=()
    dr_name_read
    local spec key want shape
    for spec in "${DR_NAME_KEYS[@]}"; do
        key=${spec%%:*}
        want=${spec#*:}; want=${want%%:*}
        shape=${spec##*:}
        _dr_name_resolve_key "$key" "$want" "$shape"
    done
    return 0
}

# dr_name_problems: print the unresolved references, one per line.
#
# The gate, dr-doctor, and dr-name check share this report.
dr_name_problems() {
    local entry
    for entry in "${DR_NAME_USED[@]+"${DR_NAME_USED[@]}"}"; do
        case "$entry" in *' bound') continue ;; esac
        printf '%s\n' "$entry"
    done
}

# dr_name_explain <state>: the state from DR_NAME_USED, as a sentence.
dr_name_explain() {
    case "${1:-}" in
        unbound)      printf 'no binding on this host' ;;
        not-a-name)   printf 'not a usable name' ;;
        has-space)    printf 'the path contains whitespace, which this key uses to separate entries' ;;
        wrong-type:*) printf 'the binding has type %s, but this key requires %s' "$(printf '%s' "${1#wrong-type:}" | cut -d: -f1)" \
                             "$(printf '%s' "${1#wrong-type:}" | cut -d: -f2)" ;;
        *)            printf '%s' "${1:-unknown}" ;;
    esac
}

# dr_load_config [repo-root]
# Set the configuration values and record their sources in DR_ORIGIN.
dr_load_config() {
    local repo=${1:-}

    # Save the environment values before loading any files.
    # An assignment such as DRAUGR_AGENT=codex dr-go takes
    # precedence even if a file sets the same key.
    # Record retired keys now so a later file cannot take credit for them.
    DR_RETIRED_FROM=()
    _dr_retired_scan "the environment"

    # Check whether the variable exists, including an empty value.
    # DRAUGR_WIN_PUBLISH= can explicitly request no published ports.
    local k envk had_env=()
    for k in "${DR_KEYS[@]}"; do
        if [ -n "${!k+set}" ]; then
            envk="_DR_ENV_$k"                # for example "_DR_ENV_DRAUGR_AGENT"
            printf -v "$envk" '%s' "${!k}"
            had_env+=("$k")
        fi
    done

    # Set the built-in defaults and record their source.
    _dr_defaults
    local key
    for key in "${DR_KEYS[@]}"; do DR_ORIGIN[$key]="built-in default"; done
    DR_UNTRUSTED=()

    # Source files from the lowest to highest precedence. Compare
    # values before and after each file to record what changed.
    # Outside a repository, omit the two project files.
    local layer
    for layer in \
        "$DR_CONFIG_USER/config" \
        "${repo:+$repo/.draugr.conf}" \
        "${repo:+$repo/.draugr.local.conf}"
    do
        if [ -z "$layer" ] || [ ! -f "$layer" ]; then
            continue
        fi
        # Record an untrusted file for the report. Continue with the
        # remaining configuration layers.
        dr_trust_check "$layer" || { DR_UNTRUSTED+=("$layer"); continue; }

        _dr_snapshot_into _DR_PREV_
        dr_debug "sourcing $layer"
        # Source in this shell so the assignments stay in effect.
        # shellcheck disable=SC1090  # the path is known only at runtime
        . "$layer" || dr_die "Draugr could not load $layer." "Run bash -n on the file to check its syntax."
        _dr_attribute _DR_PREV_ "$layer"
        _dr_retired_scan "$layer"
    done

    # Read skipped files as text to find guarded assignments.
    # The pattern allows leading space and export. Match the
    # equals sign to distinguish keys with a common prefix.
    # This can miss a dynamic assignment. The skipped-file warning
    # still applies even when this lookup finds no specific key.
    DR_UNTRUSTED_KEYS=()
    if [ ${#DR_UNTRUSTED[@]} -gt 0 ]; then
        local pat found old
        pat=$(printf '%s|' "${DR_KEYS_BOUNDARY[@]}")
        pat=${pat%|}
        for layer in "${DR_UNTRUSTED[@]}"; do
            while IFS= read -r found; do
                [ -n "$found" ] || continue
                DR_UNTRUSTED_KEYS+=("$found $layer")
            done < <(grep -Eo "^[[:space:]]*(export[[:space:]]+)?($pat)=" "$layer" 2>/dev/null \
                     | sed -E 's/^[[:space:]]*(export[[:space:]]+)?//; s/=$//' \
                     | LC_ALL=C sort -u)
        done

        # Scan skipped files for retired assignments too. The variable
        # check sees only assignments that Bash ran, so it misses these.
        # A retired port setting can still express a limit for the
        # project. Without this check, a broader machine value could apply.
        #
        # Ignore commented examples and keep the first recorded source.
        for layer in "${DR_UNTRUSTED[@]}"; do
            for old in "${!DR_KEYS_RETIRED[@]}"; do
                [ -z "${DR_RETIRED_FROM[$old]+set}" ] || continue
                grep -qE "^[[:space:]]*(export[[:space:]]+)?$old=" "$layer" 2>/dev/null ||
                    continue
                DR_RETIRED_FROM[$old]="$layer (which Draugr did not read)"
            done
        done
    fi

    # Restore the environment and record its precedence. On Bash
    # 4.3 and older, set -u can reject expansion of an empty array.
    if [ ${#had_env[@]} -gt 0 ]; then
        for k in "${had_env[@]}"; do
            envk="_DR_ENV_$k"
            printf -v "$k" '%s' "${!envk}"
            DR_ORIGIN[$k]="environment"
        done
    fi

    # Use repository defaults only for values still missing.
    if [ -z "$DRAUGR_BRANCH" ] && [ -n "$repo" ]; then
        DRAUGR_BRANCH=$(dr_repo_branch "$repo")
        DR_ORIGIN[DRAUGR_BRANCH]="detected (current branch)"
    fi
    if [ -z "$DRAUGR_SANDBOX" ] && [ -n "$repo" ]; then
        DRAUGR_SANDBOX=$(dr_sandbox_name "$repo")
        DR_ORIGIN[DRAUGR_SANDBOX]="derived from repo name"
    fi

    # Pick the per-agent arguments after all layers select DRAUGR_AGENT.
    # Claude Code and Codex take different flags. A conditional in the
    # user configuration runs before the project can pick another agent.
    #
    # A per-agent key replaces the general value. An empty value can
    # deliberately give that agent no configured arguments.
    local _ak; _ak=$(dr_agent_args_key "$DRAUGR_AGENT")
    if [ -n "${!_ak+set}" ]; then
        # Keep the general arguments and their origin before replacing
        # them. dr-doctor can then explain why a per-agent machine default
        # replaced arguments that the project supplied.
        # shellcheck disable=SC2034  # bin/dr-doctor reads all three
        DR_AGENT_ARGS_REPLACED=${DRAUGR_AGENT_ARGS:-}
        # shellcheck disable=SC2034
        DR_AGENT_ARGS_REPLACED_FROM=${DR_ORIGIN[DRAUGR_AGENT_ARGS]:-}
        # shellcheck disable=SC2034
        DR_AGENT_ARGS_REPLACED_BY=$_ak
        # shellcheck disable=SC2034  # dr-go reads it, as it reads the other keys
        DRAUGR_AGENT_ARGS=${!_ak}
        DR_ORIGIN[DRAUGR_AGENT_ARGS]="${DR_ORIGIN[$_ak]:-built-in default} (via $_ak)"
    fi

    # Resolve references after applying environment overrides such as
    # DRAUGR_WSL_REACH=@db. Report unresolved values through the
    # shared gate so dr-config can still show them.
    dr_name_resolve_all

    dr_agent_load
}

# ---------------------------------------------------------------------------
# Agent modules
#
# Modules hold knowledge specific to an agent, such as where it stores
# memory. The file layout comes from tests and can change between
# releases. Keep each agent's layout in lib/agents/<agent>.sh.
# lib/agents/default.sh defines the interface and handles other agents.
# ---------------------------------------------------------------------------

# Load the selected agent module or use the default. The first call supports
# commands that read no configuration. dr_load_config reloads the module
# after selecting the final agent.
# Load default.sh before each module. Otherwise missing functions can come
# from the previous module, usually claude. For example, dr-mem once
# reported Claude Code memory in ~/.claude/projects for an agent without
# memory support.
# Earlier tests ran each module in a subshell that already had Claude Code
# functions. They failed to detect missing definitions.
dr_agent_load() {
    local agent=${DRAUGR_AGENT:-claude} file default
    default="$DRAUGR_ROOT/lib/agents/default.sh"
    file="$DRAUGR_ROOT/lib/agents/$agent.sh"
    [ -f "$file" ] || file=$default
    if [ "$file" != "$default" ]; then
        # shellcheck disable=SC1090  # the path is known only at runtime
        . "$default" || dr_die "could not load the agent module $default"
    fi
    dr_debug "agent module: ${file#"$DRAUGR_ROOT"/}"
    # shellcheck disable=SC1090  # the path is known only at runtime
    . "$file" || dr_die "could not load the agent module $file"
}

# Accept recognized true and false values for DRAUGR_AGENT_CONTINUE.
# A value such as "--continue" is a flag. Report it as invalid
# instead of silently turning off resume.
dr_agent_continue_valid() {
    case "${DRAUGR_AGENT_CONTINUE:-}" in
        ''|false|False|FALSE|no|n|0|off) return 0 ;;
    esac
    dr_is_true "${DRAUGR_AGENT_CONTINUE:-}"
}

# Stop commands that act on an invalid resume setting. dr-doctor
# reports the problem and can continue.
dr_agent_continue_check() {
    if dr_agent_continue_valid; then return 0; fi
    dr_die "DRAUGR_AGENT_CONTINUE is '$DRAUGR_AGENT_CONTINUE'" \
        "Set DRAUGR_AGENT_CONTINUE=true to resume or false to start a new session." \
        "Draugr passes --continue to Claude Code or resume --last to Codex when you resume." \
        "Put other agent flags in DRAUGR_AGENT_ARGS." \
        "The value came from ${DR_ORIGIN[DRAUGR_AGENT_CONTINUE]:-an unknown source}."
}

# Read the agent names from lib/agents/. Leave out default.sh,
# which defines the fallback behavior.
dr_agent_known() {
    local file name out=''
    for file in "$DRAUGR_ROOT"/lib/agents/*.sh; do
        [ -f "$file" ] || continue
        name=$(basename "$file" .sh)
        [ "$name" = default ] && continue
        out+=" $name"
    done
    printf '%s' "${out# }"
}

# Accept known agent names immediately. Ask sbx about other names because a
# newer release can add agents. Catch typos before dr-init writes the name
# to .draugr.conf.

# dr_agent_is_kit_ref <value> recognizes path separators, OCI tag separators
# and dots. sbx accepts a kit reference in place of an agent name.
dr_agent_is_kit_ref() {
    case "$1" in
        */*|*:*|*.*) return 0 ;;
    esac
    return 1
}

# dr_agent_names_sbx prints one built-in agent name per line. Use
# dr_find_sbx because dr_sbx exits if sbx.exe is missing. If the query
# fails, return 1 and let sbx decide at creation.
dr_agent_names_sbx() {
    local sbx line
    sbx=$(dr_find_sbx 2>/dev/null) || return 1
    line=$("$sbx" create --help 2>/dev/null |
        sed -n 's/^[[:space:]]*Available agents:[[:space:]]*//p' | head -1)
    [ -n "$line" ] || return 1
    printf '%s' "$line" | tr ',' '\n' |
        sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$'
}

# dr_agent_name_valid <name> accepts an empty name because dr_agent_load
# defaults to Claude Code.
dr_agent_name_valid() {
    local name=$1 known
    [ -n "$name" ] || return 0
    printf '%s\n' "${DR_AGENTS[@]}" | grep -qxF -- "$name" && return 0
    dr_agent_is_kit_ref "$name" && return 0
    known=$(dr_agent_names_sbx) || return 0
    printf '%s\n' "$known" | grep -qxF -- "$name"
}

# dr_agent_name_suggest <name> matches the first three characters. This
# catches typos such as hermer-local for hermes-local.
dr_agent_name_suggest() {
    local name=$1 agent head out=''
    head=${name:0:3}
    for agent in "${DR_AGENTS[@]}"; do
        [ "${agent:0:3}" = "$head" ] && out+=" $agent"
    done
    printf '%s' "${out# }"
}

# dr_agent_model_required returns success for an agent that accepts a model
# server and has no vendor secret. Call it after dr_agent_load. Ask about
# model support first because dr_agent_secret can depend on DRAUGR_MODEL.
dr_agent_model_required() {
    dr_agent_model_supported || return 1
    dr_agent_secret >/dev/null 2>&1 && return 1
    return 0
}

# Require the agent kit if the workload reference differs from the agent
# name. For Hermes the kit blocks cloud model services. Stop if it is
# missing, even if the project requests no other kit.
dr_agent_kit_required() {
    [ "$(dr_agent_workload_ref)" != "${DRAUGR_AGENT:-claude}" ]
}

# dr_agent_name_check [name] rejects an invalid --agent value.
# dr_config_require_resolved handles values from configuration files.
dr_agent_name_check() {
    local name=${1:-${DRAUGR_AGENT:-}} near
    dr_agent_name_valid "$name" && return 0
    near=$(dr_agent_name_suggest "$name")
    dr_die "'$name' is not an agent this host can run" \
        ${near:+"Did you mean: $near"} \
        "Draugr runs: ${DR_AGENTS[*]}" \
        "A kit reference also works here. It holds a /, : or . and is passed to sbx as it is."
}

# Limit the wait in seconds. A probe took about 760 ms in a running mound,
# so the default allows about four attempts.
DR_MEM_QUIESCE_WAIT=${DR_MEM_QUIESCE_WAIT:-5}

# dr_agent_mem_quiesce_wait [repo] gives the agent time to close files after
# SSH disconnects. dr-go starts the export as soon as the connection closes.
#
# Retry only status 1 (busy). Return 0 when idle and 2 when the probe fails.
# Each module must still look for writers immediately after copying. See
# "Pattern: a reporter with three answers" in docs/HACKING.md.
dr_agent_mem_quiesce_wait() {
    local repo=${1:-$DR_REPO} rc said='' waited=0
    while : ; do
        rc=0
        dr_agent_mem_quiesce "$repo" || rc=$?
        if [ "$rc" -ne 1 ]; then return "$rc"; fi
        if [ "$waited" -ge "$DR_MEM_QUIESCE_WAIT" ]; then return 1; fi

        # Explain the wait once. A normal shutdown can take several seconds.
        if [ -z "$said" ]; then
            said=1
            dr_info "waiting up to ${DR_MEM_QUIESCE_WAIT}s for the agent to finish writing"
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# dr_agent_mem_known lists only agents with a supported memory layout.
# dr_agent_known lists all modules for dr_kit_reserved_names. Load each
# module in a separate subshell so it cannot inherit another module's
# functions.
dr_agent_mem_known() {
    local file name out=''
    for file in "$DRAUGR_ROOT"/lib/agents/*.sh; do
        [ -f "$file" ] || continue
        name=$(basename "$file" .sh)
        [ "$name" = default ] && continue
        # shellcheck disable=SC1090  # the path is known only at runtime
        ( . "$file"; dr_agent_mem_supported ) || continue
        out+=" $name"
    done
    printf '%s' "${out# }"
}

# dr_config_set_flag <KEY> <value>: the highest precedence, for command-line flags.
dr_config_set_flag() {
    printf -v "$1" '%s' "$2"
    # shellcheck disable=SC2034  # dr-config reads DR_ORIGIN
    DR_ORIGIN[$1]="command-line flag"
}

# Return success for the accepted true values. Treat everything else as false.
dr_is_true() {
    case "${1:-}" in
        true|True|TRUE|yes|y|1|on) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Trust
#
# Sourcing a project file runs its code. When the user approves
# a file, Draugr records its SHA-256 hash and path. Draugr checks
# the record before loading that file.
# ---------------------------------------------------------------------------

# Print only the SHA-256 hash. Use sha256sum on Linux or
# shasum on macOS, whichever is available.
_dr_hash() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        dr_die "no sha256sum or shasum available" "Install coreutils."
    fi
}

# Approval matches both the content hash and path. If the file
# changes, the user must approve the new contents.
dr_trust_is_trusted() {
    local file=$1
    # Read the spelling on disk, not the one the caller passed. dr_trust_add
    # records the hash of the canonical path, so hashing the path as given
    # opens a different file wherever the filesystem keeps two spellings
    # apart, and the hash can never match. DRAUGR_REQUIRES carries a path
    # somebody typed, so the two spellings do differ in practice.
    file=$(dr_path_canon_case "$file")
    dr_trust_holds "$file" "$(_dr_hash "$file")"
}

# dr_trust_holds <file> <hash>: find approval for contents already read.
# Callers such as dr-migrate can check and record the hash of the
# bytes they handle. Reading the path again could see a different
# version if another process wrote to it in the meantime.
dr_trust_holds() {
    local file=$1 hash=$2
    [ -f "$DR_TRUST_FILE" ] || return 1
    # Use the same on-disk letter case as the saved path, even when
    # a caller passes a file name exactly as the user typed it.
    file=$(dr_path_canon_case "$file")
    grep -qxF "$hash  $file" "$DR_TRUST_FILE" 2>/dev/null
}

# Print the file mode in octal, or nothing if stat cannot read it.
# Tests can replace this function to represent filesystems where
# chmod did not take effect.
dr_file_mode() { stat -c %a -- "$1" 2>/dev/null; }

# dr_private_file sets mode 600 and warns if that cannot make
# the file private. dr_private_why checks the same requirements
# without writing so dr-doctor can report the current state.
#
# Windows files use NTFS permissions for access by Windows processes.
# In a test on WSL 2 without the metadata mount option, chmod
# left files and directories at mode 777. The files inherited
# NTFS permissions. Under C:\Temp those permissions included
# Authenticated Users:(M), which lets authenticated users modify files.
#
# Check the path even when it reports mode 600. WSL can show that
# mode with metadata enabled while Windows still follows NTFS.
# For other filesystems, check that the requested mode took effect.
#
# A line in the trust file allows Draugr to run a configuration.
# If another user can edit the trust file, that user can grant approval.
#
# dr_private_why <file>: return 0 for a private file. Otherwise
# print a reason and return 1.
dr_private_why() {
    local f=$1 real=$1 mode=
    # Resolve links before checking the filesystem. HOME can
    # point to a Windows drive. readlink -m also resolves a target
    # that does not exist. Use the original path if the tool
    # does not support -m.
    if command -v readlink >/dev/null 2>&1; then
        real=$(readlink -m -- "$f" 2>/dev/null) || real=$f
    fi
    if dr_path_win "$real" >/dev/null 2>&1; then
        printf 'it is on a Windows drive, where Linux file permissions cannot restrict Windows processes'
        return 1
    fi
    mode=$(dr_file_mode "$f")
    if [ "$mode" = 600 ]; then return 0; fi
    # Distinguish an unreadable mode from a mode that allows access.
    if [ -n "$mode" ]; then
        printf 'the file has mode %s. Draugr requires mode 600' "$mode"
    else
        printf 'the file mode could not be read'
    fi
    return 1
}

dr_private_file() {
    local f=$1 what=$2 why=
    chmod 600 "$f" 2>/dev/null || :
    # Test the assignment in an if so set -e does not exit when
    # the privacy check returns a reason.
    if why=$(dr_private_why "$f"); then return 0; fi
    dr_warn "$what is not private: $f"
    dr_warn "  $why"
    dr_private_file_cure
    return 1
}

# Give the same steps to every caller that finds an unprotected file.
dr_private_file_cure() {
    dr_warn '  Other users with access to this file can read or change it.'
    dr_warn '  Keep it on a Linux filesystem, such as your WSL home directory.'
    dr_warn '  To change its location, set DRAUGR_CONFIG_HOME. See docs/SECURITY.md.'
}

# dr_replace_private <file>: replace <file> with the input from stdin.
#
# Create a unique temporary file with mktemp. A predictable name can
# already exist as a link. Set mode 600 before writing the contents.
# Rename the complete file into place so an interrupted write leaves
# the old file intact.
#
# Callers use dr_private_file to find out whether the mode protects
# the file on its file system.
dr_replace_private() {
    local file=$1 dir=${1%/*} tmp
    [ "$dir" != "$file" ] || dir=.
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "$dir/.tmp.XXXXXXXX") || return 1
    chmod 600 "$tmp" 2>/dev/null || :
    cat > "$tmp" || { rm -f -- "$tmp"; return 1; }
    # The renamed file keeps the temporary file's mode.
    mv -- "$tmp" "$file" || { rm -f -- "$tmp"; return 1; }
    return 0
}

# dr_text_printable <text>: replace C0 control bytes and DEL with "?".
# Archive fields reach the terminal before the reader trusts them.
# Control characters can move the cursor or add a line to the report.
# Leave UTF-8 bytes above 0x7f alone so that names stay readable.
dr_text_printable() {
    printf '%s' "${1:-}" | tr '\000-\037\177' '?'
}

# dr_trust_add <file> [hash]
#
# Use a supplied hash without reopening the file. A caller that
# just wrote the file can pass the hash of its own bytes.
# If there is no hash, read it from the path.
dr_trust_add() {
    local file=$1 hash=${2:-}
    # Record the canonical path so the lookup uses the same spelling.
    file=$(dr_path_canon_case "$file")
    [ -n "$hash" ] || hash=$(_dr_hash "$file")
    mkdir -p "$DR_CONFIG_USER"
    # Rewrite the private record without the old entries for this path.
    # With pipefail, ignore grep's status 1 when no lines remain.
    if [ -f "$DR_TRUST_FILE" ]; then
        { grep -vF "  $file" "$DR_TRUST_FILE" 2>/dev/null || :; } |
            dr_replace_private "$DR_TRUST_FILE" || \
            dr_die "could not rewrite the trust file $DR_TRUST_FILE"
    fi
    printf '%s  %s\n' "$hash" "$file" >> "$DR_TRUST_FILE"
    # Check that the trust file is private after the write.
    # This file grants permission to run project configuration.
    if ! dr_private_file "$DR_TRUST_FILE" 'the trust file'; then
        dr_warn '  Anyone who can edit the trust file can approve configurations. dr-doctor also reports this.'
    fi
}

# The user's own configuration directory does not require approval.
dr_trust_check() {
    local file=$1
    case "$file" in
        "$DR_CONFIG_USER"/*) return 0 ;;
    esac
    dr_trust_is_trusted "$file" && return 0
    dr_warn "Draugr skipped $file because it is not trusted."
    printf '  %sApproving this file lets Draugr run its shell code.%s\n' "$_DR_DIM" "$_DR_OFF" >&2
    printf '  %sRead the file. If you trust it, run dr-trust %q%s\n' "$_DR_DIM" "$file" "$_DR_OFF" >&2
    return 1
}

# ---------------------------------------------------------------------------
# The shared preamble
# ---------------------------------------------------------------------------

# dr_context: load the repository and mound configuration.
#
# Set DR_REPO to the WSL path and DR_REPO_WIN to the path that
# sbx.exe needs. Load the configuration to set DRAUGR_SANDBOX.
# These variables are available to the calling command.
dr_context() {
    DR_REPO=$(dr_repo_root)
    dr_require_win_path "$DR_REPO"
    # shellcheck disable=SC2034  # the dr-* command that called this reads it
    DR_REPO_WIN=$(dr_path_win "$DR_REPO")
    dr_load_config "$DR_REPO"
    dr_config_require_resolved
}

# dr_config_require_resolved: report configuration errors.
#
# If an untrusted file names a key in DR_KEYS_BOUNDARY, show the
# current value and the file that supplied it. This tells the
# user which values control access while the file is skipped.
# Also report retired keys and missing or invalid bindings.
# Stop before a command uses an unresolved configuration.
# See _dr_config_gate_exempt for commands that can continue.
dr_config_require_resolved() {
    local entry key file shown=() hints=() headline=
    local problems bad near

    # Report renamed keys first because Draugr ignores them.
    if [ ${#DR_RETIRED_FROM[@]} -gt 0 ]; then
        dr_error "Draugr ignores ${#DR_RETIRED_FROM[@]} renamed setting(s) in this configuration:"
        for key in "${!DR_RETIRED_FROM[@]}"; do
            printf '    %-22s from %s\n' "$key" "${DR_RETIRED_FROM[$key]}" >&2
            entry=${DR_KEYS_RETIRED[$key]}
            printf '      %suse %s%s\n' "$_DR_DIM" "${entry%%|*}" "$_DR_OFF" >&2
            [ "$entry" = "${entry%%|*}" ] ||
                printf '      %s%s%s\n' "$_DR_DIM" "${entry#*|}" "$_DR_OFF" >&2
        done
        hints+=("Replace the renamed settings in the files above.")
        headline="Draugr stopped because the configuration uses renamed settings."
    fi

    # Each skipped entry has the form "<key> <file>".
    # Split at the first space. File paths can contain spaces.
    if [ ${#DR_UNTRUSTED_KEYS[@]} -gt 0 ]; then
        dr_error "Draugr skipped ${#DR_UNTRUSTED_KEYS[@]} access setting(s) in untrusted files. These values apply now:"
        for entry in "${DR_UNTRUSTED_KEYS[@]}"; do
            key=${entry%% *}
            file=${entry#* }
            printf '    %-22s in force: %-28s from %s\n' \
                "$key" "$(_dr_show_value "$key")" "${DR_ORIGIN[$key]:-built-in default}" >&2
            shown+=("$file")
        done
        printf '  %sDraugr cannot determine the values in the skipped files without loading them.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        hints+=("Read the configuration first. If you trust it, run dr-trust $(printf '%q' "${shown[0]}")")
        headline="refusing to act on a configuration Draugr could not read"
    fi

    # Use the same stop and exemptions for skipped files and
    # missing host bindings.
    problems=$(dr_name_problems)
    if [ -n "$problems" ]; then
        dr_error "$(printf '%s\n' "$problems" | grep -c .) configuration reference(s) have no binding on this host:"
        while IFS= read -r entry; do
            [ -n "$entry" ] || continue
            key=${entry%% *}; entry=${entry#* }
            printf '    %-22s %-12s %s\n' \
                "$key" "${entry%% *}" "$(dr_name_explain "${entry#* }")" >&2
        done <<< "$problems"
        printf '  %sRun dr-name list to see the bindings on this host.%s\n' "$_DR_DIM" "$_DR_OFF" >&2
        hints+=("Set the missing binding with dr-name set <type> <name> <value>. Then retry.")
        [ -n "$headline" ] || headline="refusing to act on a configuration Draugr could not resolve"
    fi

    # Report invalid rows separately from missing bindings. Both stop
    # commands that need the configuration.
    if [ ${#DR_NAME_BAD[@]} -gt 0 ]; then
        dr_error "${#DR_NAME_BAD[@]} line(s) of $DR_NAMES_FILE cannot be used:"
        for bad in "${DR_NAME_BAD[@]}"; do printf '    %s\n' "$bad" >&2; done
        hints+=("Fix those lines in the file, or replace a binding with dr-name set <type> <name> <value>.")
        [ -n "$headline" ] || headline="refusing to act on a bindings table Draugr could not read"
    fi

    # Include the suggested spelling in the error. Exempt commands omit
    # hints.
    if ! dr_agent_name_valid "${DRAUGR_AGENT:-}"; then
        dr_error "DRAUGR_AGENT is set to a name this host cannot run:"
        printf '    %-22s from %s\n' \
            "$DRAUGR_AGENT" "${DR_ORIGIN[DRAUGR_AGENT]:-built-in default}" >&2
        near=$(dr_agent_name_suggest "$DRAUGR_AGENT")
        [ -z "$near" ] ||
            printf '      %sdid you mean: %s%s\n' "$_DR_DIM" "$near" "$_DR_OFF" >&2
        printf '  %sDraugr runs: %s%s\n' "$_DR_DIM" "${DR_AGENTS[*]}" "$_DR_OFF" >&2
        hints+=("Set DRAUGR_AGENT to a name Draugr runs, then retry.")
        [ -n "$headline" ] || headline="refusing to act on an agent name this host cannot run"
    fi

    # Allow an exempt command to continue after it reports errors.
    [ ${#hints[@]} -gt 0 ] || return 0
    if _dr_config_gate_exempt; then
        printf '  %s%s can continue without these settings.%s\n' \
            "$_DR_DIM" "${DR_PROG:-this command}" "$_DR_OFF" >&2
        return 0
    fi
    dr_die "$headline" "${hints[@]}" \
        "Run dr-config to see which file supplied each setting."
}

# Print the current value or "(empty)" for the report.
_dr_show_value() {
    local v=${!1:-}
    if [ -z "$v" ]; then printf '(empty)'; else printf '%s' "$v"; fi
}

# dr_context_create: load the configuration before creating a repository.
#
# Only dr-up and dr-init can create a repository. Other commands
# use dr_context so that an inspection cannot create one.
#
# Load the configuration once, even if the directory has no
# repository. A second load would treat the first load's values
# as environment variables and give them a higher priority.
dr_context_create() {
    local dir
    dir=$(git rev-parse --show-toplevel 2>/dev/null) || dir=$PWD
    dr_require_win_path "$dir"
    dr_load_config "$dir"

    # Stop before creating anything if Draugr cannot load the
    # configuration. dr_repo_create trusts the file it writes itself.
    dr_config_require_resolved

    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        dr_repo_create "$dir"
    fi

    DR_REPO=$dir
    # shellcheck disable=SC2034  # the dr-* command that called this reads it
    DR_REPO_WIN=$(dr_path_win "$dir")
}

# dr_scan_name_matches <path>: match the name against credential patterns.
#
# Use the same patterns for dr-scan and the first commit.
# The agent gets a copy of committed files and dr-scan checks
# only untracked files.
#
# Use read -ra to split the patterns on spaces before case
# matches them. An unquoted expansion would expand each pattern
# against the current directory first. If *.key expands to
# visible.key, for example, it stops matching hidden.key.
dr_scan_name_matches() {
    local base=${1##*/} pat
    local -a pats=()
    read -ra pats <<< "${DRAUGR_SCAN_PATTERNS:-}"
    for pat in ${pats[@]+"${pats[@]}"}; do
        # shellcheck disable=SC2254  # $pat is deliberately a glob, not a literal
        case "$base" in
            $pat) return 0 ;;
        esac
    done
    return 1
}

# dr_repo_create <dir>: create a repository if DRAUGR_ON_MISSING_REPO permits it.
# Set DR_REPO_CREATED to the mode used for the new repository.
# The caller uses it to commit the setup files it writes afterward.
DR_REPO_CREATED=

dr_repo_create() {
    local dir=$1 mode=${DRAUGR_ON_MISSING_REPO:-fail}

    # Reject an invalid mode before writing any files.
    case "$mode" in
        fail) dr_die \
            "$dir is not a git repository" \
            "Draugr works on one repository at a time. The sandbox gets a clone of it." \
            "Run git init here, or set DRAUGR_ON_MISSING_REPO to one of these values." \
            "  create-add-all     Commit the files in this directory." \
            "  create-data-only  Keep your files out of Git. Use DRAUGR_DATA for transfers." ;;
        create-add-all|create-data-only) : ;;
        *) dr_die "DRAUGR_ON_MISSING_REPO is '$mode'" \
                  "Expected one of: fail, create-add-all, create-data-only." \
                  "It came from ${DR_ORIGIN[DRAUGR_ON_MISSING_REPO]}." ;;
    esac

    git -C "$dir" init -q -b "${DRAUGR_BRANCH:-main}" \
        || dr_die "could not create a git repository in $dir"

    # If Git has no commit identity, set and report one for this repository.
    if ! git -C "$dir" var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
        git -C "$dir" config user.name Draugr
        git -C "$dir" config user.email draugr@localhost
        dr_info "Git had no commit identity. Draugr set one for this repository."
    fi

    case "$mode" in
    create-data-only)
        # The ignore rule covers every file, including .gitignore.
        # Use -f to commit that rule. A clean tree lets
        # DRAUGR_REQUIRE_CLEAN pass.
        printf '%s\n' '# Draugr data-only mode: git tracks nothing here.' '*' \
            > "$dir/.gitignore"
        git -C "$dir" add -f .gitignore
        git -C "$dir" commit -qm "Draugr: data-only repository"

        # Give dr-data a default pattern when creating configuration.
        # Set it in the file and this shell without loading the file again.
        if [ ! -f "$dir/.draugr.conf" ]; then
            printf '%s\n' \
                '# Draugr wrote this file for a directory that had no git repository.' \
                '# git tracks no file here. These patterns decide which files go' \
                '# to and from the mound. See dr-data --help.' \
                'DRAUGR_DATA="*"' \
                'DRAUGR_ON_MISSING_REPO=create-data-only' > "$dir/.draugr.conf"
            dr_trust_add "$dir/.draugr.conf"
            # Set the default in this shell only if we wrote the file.
            # A child command reads that file in its own shell. If the
            # existing file has no data patterns, a default in this shell
            # can start a transfer that the child cannot run.
            # The Forge gateway uses its read-only source mount and
            # intentionally declares no data patterns.
            [ -n "${DRAUGR_DATA:-}" ] || {
                DRAUGR_DATA='*'
                DR_ORIGIN[DRAUGR_DATA]="data-only mode"
            }
        fi
        DR_REPO_CREATED=$mode
        dr_ok "created a data-only repository in $dir"
        ;;

    create-add-all)
        # Append credential and checkout rules before staging the files.
        # A committed credential is visible in the clone and history,
        # and dr-scan only sees untracked files. A review found this
        # could happen when an existing .gitignore skipped the old guard.
        #
        # Keep the user's rules. Append the marked block at the end so
        # that its rules win over any earlier exceptions.
        local pat pats=() marker='# >>> Draugr (managed): credential and checkout patterns'
        if [ ! -f "$dir/.gitignore" ] || ! grep -qxF "$marker" "$dir/.gitignore"; then
            if [ ! -f "$dir/.gitignore" ]; then
                printf '%s\n' '# Draugr wrote this file.' > "$dir/.gitignore"
            else
                dr_info "Adding a marked Draugr block to the end of .gitignore."
                printf '\n' >> "$dir/.gitignore"
            fi
            printf '%s\n%s\n' "$marker" \
                '# Names of credential files. dr-scan reports only UNTRACKED files,' \
                >> "$dir/.gitignore"
            printf '%s\n' '# so a committed credential is invisible to it for ever.' \
                >> "$dir/.gitignore"
            read -ra pats <<< "${DRAUGR_SCAN_PATTERNS:-}"
            [ ${#pats[@]} -eq 0 ] || printf '%s\n' "${pats[@]}" >> "$dir/.gitignore"

            # Ignore files specific to this checkout. Otherwise a later
            # dr-up can write .draugr/kit.applied and make dr-go report
            # uncommitted changes.
            printf '\n%s\n' \
                '# Draugr: these files describe this checkout, not the project.' \
                >> "$dir/.gitignore"
            dr_checkout_ignores >> "$dir/.gitignore"

            # Ignore the files that rsync transfers. Both sides need these rules.
            read -ra pats <<< "${DRAUGR_DATA:-}"
            if [ ${#pats[@]} -gt 0 ]; then
                printf '\n%s\n' '# DRAUGR_DATA goes next to git, not through it:' \
                    >> "$dir/.gitignore"
                for pat in "${pats[@]}"; do printf '%s\n' "$pat" >> "$dir/.gitignore"; done
            fi
            printf '%s\n' '# <<< Draugr (managed)' >> "$dir/.gitignore"
        fi

        # Report what went into the new repository. The usual clean-tree
        # rules apply after this commit.
        git -C "$dir" add -A

        # Use Git's staged file list and the same check as dr-scan.
        # This also catches paths that the ignore rules did not exclude.
        # Remove matching files from the staged list and report them.
        # The files stay on disk and the initial commit can continue.
        #
        # Use -z because Git normally quotes names that contain newlines.
        local _f _staged=() _ls
        _ls=$(mktemp)
        if git -C "$dir" diff --cached --name-only -z > "$_ls" 2>/dev/null; then
            while IFS= read -r -d '' _f; do
                if dr_scan_name_matches "$_f"; then _staged+=("$_f"); fi
            done < "$_ls"
        else
            rm -f "$_ls"
            dr_die "Could not list the staged files in $dir." \
                   "Draugr stopped before the first commit because it could not check for credentials."
        fi
        rm -f "$_ls"

        if [ ${#_staged[@]} -gt 0 ]; then
            dr_warn "Draugr excluded ${#_staged[@]} file(s) from the first commit because they look like credentials:"
            for _f in "${_staged[@]}"; do
                printf '    %s\n' "$_f" >&2
                # Use :(literal) so wildcard characters in a path match themselves.
                # Add a rule for this exact path because it reached the index
                # despite the credential pattern.
                git -C "$dir" rm --cached -q -- ":(literal)$_f" 2>/dev/null || true
                printf '/%s\n' "$_f" >> "$dir/.gitignore"
            done
            printf '  %sThe files stay on disk. Run dr-scan to report untracked credentials.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sIf a file is safe to commit, stage it with git add -f <file>.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            git -C "$dir" add -- .gitignore
        fi

        git -C "$dir" commit -qm "Draugr: initial commit" \
            || dr_die "could not make the initial commit in $dir"
        DR_REPO_CREATED=$mode
        dr_ok "Created a Git repository in $dir and made the first commit."
        printf '  %sReview the first commit before you start a session.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        printf '  %sCommit later changes before each session, or use dr-go --dirty.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        ;;
    esac
}

# dr_repo_commit_setup <dir>: commit the files that dr-init wrote.
#
# If dr_repo_create just made this repository, commit the setup
# so that it stays clean. Leave an existing repository alone.
dr_repo_commit_setup() {
    local dir=$1
    [ -n "$DR_REPO_CREATED" ] || return 0

    case "$DR_REPO_CREATED" in
    create-data-only)
        # Force-add the named setup files through the "*" ignore rule.
        # Keep the user's files untracked in data-only mode.
        local p paths=()
        for p in .gitignore .draugr.conf .draugr/kit; do
            if [ -e "$dir/$p" ]; then paths+=("$p"); fi
        done
        if [ ${#paths[@]} -gt 0 ]; then git -C "$dir" add -f "${paths[@]}"; fi
        ;;
    create-add-all)
        git -C "$dir" add -A
        ;;
    esac

    # If git diff --quiet finds a staged change, commit it.
    # Skip an empty commit when the setup files already match.
    git -C "$dir" diff --cached --quiet \
        || git -C "$dir" commit -qm "Draugr: project setup"
}

# dr_confirm <question>: ask before an action that you cannot undo.
#
# Use --yes if the user supplied it. Otherwise require an
# answer from a terminal. Refuse when no terminal is available.
dr_confirm() {
    local reply
    if [ -n "${DR_ASSUME_YES:-}" ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        dr_die "$1" "There is no terminal, so Draugr does not assume an answer. If you agree, use --yes."
    fi
    printf '%s [y/N] ' "$1" >&2
    read -r reply
    case "$reply" in
        y|Y|yes|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

# dr_require_tty <what>: require an interactive terminal.
#
# Without one, sbx run starts and then fails with
# "inspect exec: context deadline exceeded" in sbx 0.37.1.
dr_require_tty() {
    [ -t 0 ] && [ -t 1 ] && return 0
    dr_die \
        "$1 needs a terminal" \
        "It attaches an interactive session. That cannot work from a pipe or a script." \
        "To run one command with no interaction, use:  dr-shell -- <command>"
}

# ---------------------------------------------------------------------------
# Attach
#
# sbx run and sbx exec connect through the Windows sbx.exe.
# WSL owns the terminal, so Ctrl-Z suspends the local relay.
# The daemon stops receiving data and the session can fail
# with "inspect exec: context deadline exceeded".
#
# SSH gives the Linux shell in the mound a terminal. Ctrl-Z
# suspends the agent and returns to that shell. fg resumes it.
# Tests on sbx 0.37.1 showed both results. See docs/WORKFLOW.md.
#
# Use SSH by default for DRAUGR_ATTACH. Run Draugr from WSL.
# ---------------------------------------------------------------------------

# Use the Host pattern from dr-setup. Git and rsync use the same
# entry in ~/.ssh/config.
dr_ssh_host() { printf '%s.sbx' "$DRAUGR_SANDBOX"; }

# Reject an invalid transport before starting anything.
dr_attach_check() {
    case "$DRAUGR_ATTACH" in
        ssh|sbx) return 0 ;;
        *) dr_die "DRAUGR_ATTACH is '$DRAUGR_ATTACH'" \
                  "Use ssh (job control works) or sbx (job control does not work)." \
                  "The value came from ${DR_ORIGIN[DRAUGR_ATTACH]:-an unknown source}." ;;
    esac
}

# Use Bash's printf %q for each argument. The Bash shell in the
# mound reads the resulting quotes.
dr_shquote() {
    local out='' a
    for a in "$@"; do out+=" $(printf '%q' "$a")"; done
    printf '%s' "${out# }"
}

# ---------------------------------------------------------------------------
# The agent's own model
#
# DRAUGR_MODEL selects a model outside the vendor's cloud.
# These helpers resolve the endpoint and test whether it works.
# ---------------------------------------------------------------------------

# dr_model_is_port <value>: return success for a number in DRAUGR_MODEL_URL.
#
# Use only digits for a host port. Keep a value like
# localhost:11435 as a URL. Inside the mound, localhost
# refers to the mound.
dr_model_is_port() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
}

# dr_model_url: print the endpoint that the mound can open.
#
# For a port, build http://<this machine>:<port> using the current
# address. WSL can get a different address at each boot.
# Print full URLs as given. Return 1 if there is no host address.
dr_model_url() {
    local ip
    if ! dr_model_is_port "${DRAUGR_MODEL_URL:-}"; then
        printf '%s' "${DRAUGR_MODEL_URL:-}"
        return 0
    fi
    ip=$(dr_host_ip) || return 1
    printf 'http://%s:%s' "$ip" "$DRAUGR_MODEL_URL"
}

# dr_model_probe <url>: print one word that describes the response.
#
#   proxy    the query-only proxy can reach the model server
#   stalled  the proxy answers and the model server does not
#   bare     the model server answers without the proxy
#   alive    another service answers
#   dead     no service answers
#   unknown  curl is unavailable
#
# Only dead and stalled prevent a session from using the endpoint.
# A company endpoint can return 404 from /healthz and still work.
# NGINX serves /healthz even when its model server is down.
# Test the upstream separately to detect a stalled proxy.
dr_model_probe() {
    local url=$1 code
    local -a np=()
    command -v curl >/dev/null 2>&1 || { printf 'unknown'; return 0; }

    # A numeric DRAUGR_MODEL_URL points to this host, so bypass the
    # HTTP proxy for that probe. The sbx proxy can return 403 for
    # a host it refuses. A probe that sees this HTTP response can
    # report "alive" when no service listens.
    #
    # Keep the user's proxy for a full URL. It can be necessary
    # to reach a company endpoint. dr_model_check uses the same
    # test to distinguish ports from full URLs.
    if dr_model_is_port "${DRAUGR_MODEL_URL:-}"; then
        np=(--noproxy '*')
    fi

    # Use ${np[@]+...} because older Bash can report an empty
    # array as unset under set -u.
    code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/healthz" 2>/dev/null) || code=000

    # The proxy answered. Now test its connection to the model server.
    if [ "$code" = 200 ]; then
        code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/api/version" 2>/dev/null) || code=000
        [ "$code" = 200 ] && { printf 'proxy'; return 0; }
        printf 'stalled'
        return 0
    fi

    # Curl reports 000 when there is no HTTP response.
    # Any other code means that a service answered.
    [ "$code" = 000 ] && { printf 'dead'; return 0; }

    code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/api/version" 2>/dev/null) || code=000
    [ "$code" = 200 ] && { printf 'bare'; return 0; }
    printf 'alive'
}

# dr_model_hook_advice [repo] suggests a proxy start command only when a
# model is set, no post-up hook exists and the probe reports dead. Otherwise
# return 1 without output. Use the caller's probe result when available to
# avoid a second request.
dr_model_hook_advice() {
    local repo=${1:-$PWD} state=${2:-} url
    [ -n "${DRAUGR_MODEL:-}" ] || return 1
    ! dr_hook_exists post-up "$repo" || return 1
    url=$(dr_model_url) || return 1
    [ -n "$state" ] || state=$(dr_model_probe "$url")
    [ "$state" = dead ] || return 1

    printf 'nothing answers at %s, and no post-up hook starts it\n' "$url"
    printf 'Start it now:        %s/ollama-proxy/ollama-proxy start\n' "$DRAUGR_SHARE"
    printf 'For every dr-up:      dr-init --model-hook\n'
}

# dr_model_check: stop if the agent or the network cannot use the model.
#
# If the adapter does not support a custom endpoint, the agent
# can continue using the vendor's cloud. A host port without
# a reach rule gives a timeout when the agent sends a prompt.
dr_model_check() {
    local p
    [ -n "${DRAUGR_MODEL:-}" ] || return 0

    if ! dr_agent_model_supported; then
        dr_die "DRAUGR_MODEL is set, but Draugr cannot send $DRAUGR_AGENT to a different endpoint" \
            "Draugr has no custom model setup for this agent." \
            "Unset DRAUGR_MODEL, or run this project with DRAUGR_AGENT=claude."
    fi

    # Full URLs use the normal network policy. Use dr-policy for
    # their rules.
    dr_model_is_port "${DRAUGR_MODEL_URL:-}" || return 0

    # Accept either reach key. The shipped Ollama proxy runs in
    # WSL, and a model can also run on Windows.
    for p in ${DRAUGR_WSL_REACH:-} ${DRAUGR_WIN_REACH:-}; do
        [ "$p" = "$DRAUGR_MODEL_URL" ] && return 0
    done

    # Show the rule to add. Setting an address alone gives the
    # mound no access to the host port.
    dr_die "The mound has no rule to reach DRAUGR_MODEL_URL on port $DRAUGR_MODEL_URL." \
        "Add one of the following settings before you start the agent." \
        "On the WSL machine:  DRAUGR_WSL_REACH=\"$DRAUGR_MODEL_URL\"" \
        "On Windows:          DRAUGR_WIN_REACH=\"$DRAUGR_MODEL_URL\""
}

# dr_env_pairs: print one valid NAME=value item per line.
#
# Use DRAUGR_ENV for variables without a Draugr key. The
# variable that limits Claude Code's context was undocumented
# and can change. A pass-through setting lets the user choose.
# Reject invalid items so that a session cannot start with a
# missing value and no explanation.
dr_env_pairs() {
    local entry name
    local -a entries=()
    [ -n "${DRAUGR_ENV:-}" ] || return 0

    # Use read -ra to split on white space without expanding
    # wildcard characters against files in the current directory.
    read -ra entries <<< "$DRAUGR_ENV"

    for entry in "${entries[@]}"; do
        # Require an equals sign in every space-separated item.
        case "$entry" in
            *=*) ;;
            *) dr_die "DRAUGR_ENV: \"$entry\" is not NAME=value" \
                   "Spaces separate the items, so a value cannot contain a space." \
                   'Example:  DRAUGR_ENV="CLAUDE_CODE_DISABLE_1M_CONTEXT=1 FOO=bar"' ;;
        esac

        name=${entry%%=*}

        # Reject invalid shell names before Bash loads the startup file.
        case "$name" in
            ''|[0-9]*|*[!A-Za-z0-9_]*)
                dr_die "DRAUGR_ENV: \"$name\" is not a variable name" \
                    "Use letters, digits, and underscores. Do not start with a digit." \
                    "The item was:  $entry" ;;
        esac

        # Overriding PATH or HOME can prevent the mound from starting
        # the agent. Keep both values from the mound.
        case "$name" in
            PATH|HOME)
                dr_die "DRAUGR_ENV must not set $name" \
                    "The session needs the value from the mound to start." ;;
        esac

        printf '%s\n' "$entry"
    done
}

# dr_attach_rc <command...>: write the Bash startup file for the agent.
#
# Bash sets up job control after it reads startup files.
# PROMPT_COMMAND starts the agent at the first prompt so the
# shell can suspend and resume it.
#
# Ctrl-Z returns 148 (128 + SIGTSTP). Keep the shell open in
# that case. When the agent exits, exit with its status.
# An unconditional exit after the agent would also run when
# the user suspends it.
dr_attach_rc() {
    local cmd url k v model_keys='' envpairs native agentenv agent_keys=''
    local native_args=()
    cmd=$(dr_shquote "$@")

    # Apply native plugin settings as overrides to config.toml.
    native=$(dr_agent_launch_args) || return 1
    if [ -n "$native" ]; then
        mapfile -t native_args <<< "$native"
        cmd=$(dr_shquote "$@" "${native_args[@]}")
    fi

    # Collect the pairs before the loop so an error in dr_env_pairs
    # stops startup. A process substitution loses that exit status.
    envpairs=$(dr_env_pairs) || return 1

    # Stop before writing any startup file if the agent module fails.
    agentenv=$(dr_agent_session_env) || return 1

    # Use single quotes so the Bash process in the mound expands these lines.
    # shellcheck disable=SC2016
    printf '%s\n' \
        '# Draugr wrote this file at attach time. The next dr-go overwrites it.' \
        '[ -f ~/.bashrc ] && . ~/.bashrc'

    # Write the agent defaults before model and user variables.
    # The later values can override the defaults.
    while IFS='=' read -r k v; do
        [ -n "$k" ] || continue
        agent_keys+=" $k"
        printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
    done <<< "$agentenv"

    # Copy the persona before startup even if DRAUGR_MODEL is empty.
    dr_agent_persona_setup || return 1

    # Copy plugins for agents that need them in a fixed directory.
    dr_agent_plugin_attach || return 1

    # Copy Draugr skills if sbx does not mount the shared store for this
    # agent.
    dr_agent_skills_attach || return 1

    # Write the model address at startup. The address can change,
    # and the sbx SSH proxy does not support AcceptEnv.
    if [ -n "${DRAUGR_MODEL:-}" ]; then
        # Stop when the address is missing. Otherwise the agent can
        # fall back to the vendor's cloud.
        url=$(dr_model_url) || dr_die \
            "DRAUGR_MODEL is set, but Draugr could not find the address of this machine" \
            "The mound needs the address to connect to port ${DRAUGR_MODEL_URL:-}." \
            "Run dr-doctor to check the network."

        # Providers such as Codex use native CLI configuration. Collect the
        # result before mapfile, so a failed adapter cannot silently disappear.
        native=$(dr_agent_model_args "$url" "$DRAUGR_MODEL") || return 1
        if [ -n "$native" ]; then
            local provider_args=()
            mapfile -t provider_args <<< "$native"
            native_args+=(${provider_args[0]+"${provider_args[@]}"})
        fi
        cmd=$(dr_shquote "$@" ${native_args[0]+"${native_args[@]}"})

        # Set the model address before the agent starts. A WSL restart can
        # change the address since creation. The module prints commands for
        # the startup file.
        dr_agent_model_setup "$url" "$DRAUGR_MODEL" || return 1

        # Use %q for the Bash shell in the mound. Split each pair
        # at the first equals sign so the value can contain more.
        while IFS='=' read -r k v; do
            [ -n "$k" ] || continue
            model_keys+=" $k"
            printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
        done < <(dr_agent_model_env "$url" "$DRAUGR_MODEL" "${DRAUGR_MODEL_FAST:-$DRAUGR_MODEL}")
    fi

    # Apply DRAUGR_ENV last so the user's values take precedence.
    # Report a conflict with model or memory settings.
    while IFS='=' read -r k v; do
        [ -n "$k" ] || continue
        case " $model_keys " in
            *" $k "*) dr_warn "DRAUGR_ENV overrides the $k value from DRAUGR_MODEL." ;;
        esac
        case " $agent_keys " in
            *" $k "*) dr_warn "DRAUGR_ENV overrides the $k value that Draugr sets for $(dr_agent_mem_label)." ;;
        esac
        printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
    done <<< "$envpairs"

    # shellcheck disable=SC2016
    printf '%s\n' \
        '_dr_pc=${PROMPT_COMMAND-}' \
        "PROMPT_COMMAND='PROMPT_COMMAND=\$_dr_pc; $cmd; _dr_s=\$?; [ \$_dr_s -eq 148 ] || exit \$_dr_s'"
}

# dr_attach_remote <dir> [command...]: make the command that SSH runs.
#
# With no command, start an interactive shell for dr-shell.
# With a command, start the agent through its Bash startup file.
# Encode the file as base64 so its contents pass through SSH
# and the remote shell without another layer of quotes.
dr_attach_remote() {
    local dir=$1; shift
    # Use single quotes so the Bash shell in the mound expands $HOME.
    # shellcheck disable=SC2016
    local rc='$HOME/.cache/draugr/attach-rc' b64

    if [ $# -eq 0 ]; then
        printf 'cd %s && exec bash -i' "$(printf '%q' "$dir")"
        return 0
    fi

    b64=$(dr_attach_rc "$@" | base64 | tr -d '\n') || return 1
    # Let the remote shell expand variables in this format string.
    # shellcheck disable=SC2016
    printf 'mkdir -p $HOME/.cache/draugr && printf %%s %s | base64 -d > %s && cd %s && exec bash --rcfile %s -i' \
        "$b64" "$rc" "$(printf '%q' "$dir")" "$rc"
}

# dr_ssh_attach <dir> [command...]: attach over SSH and return its status.
# The startup file makes that status the agent's exit status.
dr_ssh_attach() {
    local dir=$1 remote; shift
    remote=$(dr_attach_remote "$dir" "$@") || return 1
    dr_debug "ssh -t $(dr_ssh_host) $remote"
    # Use -t to give the remote agent a terminal. The caller has
    # already checked for a local terminal with dr_require_tty.
    ssh -t "$(dr_ssh_host)" "$remote"
}

# ---------------------------------------------------------------------------
# Sandbox identity and state
# ---------------------------------------------------------------------------

# dr_sandbox_name [repo-root]: draugr-<leaf>, with only the characters of sbx.
#
# In a name, sbx accepts only letters, numbers, hyphens, periods, and plus
# signs. Thus "my project (old)" must become "my-project-old".
dr_sandbox_name() {
    local repo=${1:-$PWD} leaf

    # Take the last component of the repository path.
    leaf=${repo##*/}

    # Use lowercase and replace unsupported characters with hyphens.
    # sbx can accept some sandbox names that Docker rejects as image
    # names. That prevents kit changes. See dr_sandbox_image_safe.
    #
    # tr -c replaces each character outside the allowed set.
    # sed reduces repeated separators and removes separators from
    # both ends. In a basic regular expression, \{2,\} means
    # two or more repetitions.
    leaf=$(printf '%s' "$leaf" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9.-' '-' |
        sed 's/[.-]\{2,\}/-/g; s/^[.-]*//; s/[.-]*$//')

    # Refuse a folder name that leaves nothing after cleanup.
    [ -n "$leaf" ] || leaf=mound

    printf 'draugr-%s' "$leaf"
}

# dr_sandbox_name_legacy [repo-root]: return the name used through Draugr 0.9.
#
# Older names kept uppercase letters and plus signs. sbx cannot
# rename a mound. dr-up and dr-ls look for existing older names.
dr_sandbox_name_legacy() {
    local repo=${1:-$PWD} leaf
    leaf=${repo##*/}
    leaf=$(printf '%s' "$leaf" | tr -c 'A-Za-z0-9.+-' '-' | sed 's/-\{2,\}/-/g; s/^-//; s/-$//')
    printf 'draugr-%s' "$leaf"
}

# dr_sandbox_image_safe <name>: return 0 if sbx can use the name for an image.
#
# sbx kit add saves the container as sandboxes-swap/<sandbox>.
# Docker allows groups of lowercase letters and digits, separated
# by one period, one or two underscores, or one or more hyphens.
#
# A test on sbx 0.53.0 reported this for an older mound name.
#
#   500 Internal Server Error: swap-image: commit original container:
#   invalid reference format: repository name (sandboxes-swap/draugr-Draugr)
#   must be lowercase
#
# The kit operation can interrupt the agent before reporting the
# error. sbx cannot rename the mound, so dr-kit checks the name
# before offering to change the kit.
dr_sandbox_image_safe() {
    [[ $1 =~ ^[a-z0-9]+(([._]|__|-+)[a-z0-9]+)*$ ]]
}

# dr_sbx_json <text>: read the first JSON value from sbx output.
#
# sbx ls --json can print upgrade notices before or after its
# list. Return a failure if the JSON itself is malformed.
# dr_json_answered <text>: succeed when the text is an answer worth reading.
#
# A command that exits 0 and prints nothing has not told you there is
# nothing. It has told you nothing, and the two need different replies. sbx
# returns the same status for a query it ran and a query it could not run,
# so every caller that reads emptiness as "no rules" will one day read a
# failed query as permission to go ahead. Ask this first, and let an
# unreadable answer be its own case.
#
# jq -e also fails for null and false, which a policy answer never is.
dr_json_answered() {
    [ -n "${1:-}" ] || return 1
    printf '%s\n' "$1" | jq -e . >/dev/null 2>&1
}

dr_sbx_json() {
    local text=$1
    # Older versions wrap the list in an object. sbx 0.53 returns
    # an array. Keep the opening bracket and read only one value.
    text=$(printf '%s\n' "$text" | sed -n '/^[[:space:]]*[{[]/,$p')
    printf '%s' "$text" | jq -cn 'input | if type == "array" then {sandboxes:.} else . end'
}

# Use v3 kits for built-in agents from sbx 0.51 onward.
# That release made built-in names refer to published kits and
# moved the shell agent to a v3 kit. A v3 kit cannot include a
# v2 kit. The 0.51 boundary comes from the release notes.
# The test here used 0.53. Preserve kits that the user owns.
dr_sbx_v3() {
    local version major minor
    version=$(dr_sbx --version 2>/dev/null) || return 1
    if [[ "$version" =~ ([0-9]+)\.([0-9]+)\.[0-9]+ ]]; then
        major=${BASH_REMATCH[1]}; minor=${BASH_REMATCH[2]}
        [ "$major" -gt 0 ] || [ "$minor" -ge 51 ]
    else
        return 1
    fi
}

# dr_sandbox_state <name> -> absent|stopped|running (whatever sbx reports)
dr_sandbox_state() {
    local name=$1 json status _err _errf
    # Report the sbx error when sandboxd cannot answer. Callers
    # assign the result in a command substitution. With set -e,
    # an error there can stop the command with no visible cause.
    # Keep stderr separate so jq gets only the sbx output.
    #
    # A normal shell once reported "Status: stopped" and
    # "previous sandboxd (PID 3700) did not exit within 10s".
    # The daemon was running with elevation and its health check
    # returned 200. The normal client could not open its pipe.
    #
    # An older Forge provision script started dr-up from elevated
    # PowerShell. The gateway keeper kept that daemon alive for
    # nine hours. Match the daemon's elevation if this occurs.
    # Use a normal shell for later launches.
    _errf=$(mktemp)
    json=$(dr_sbx ls --json 2>"$_errf") || {
        _err=$(cat "$_errf" 2>/dev/null); rm -f "$_errf"
        dr_die "Could not read the state of '$name' from sandboxd." \
               "${_err:-sbx ls failed and gave no reason}" \
               "A normal shell cannot connect to sandboxd if an elevated shell started it." \
               "Run sbx daemon status in a normal shell and in an elevated shell." \
               "If only the elevated shell connects, sandboxd is running with elevation." \
               "If both report stopped, sandboxd is down." \
               "To use the elevated daemon, start WSL from an elevated PowerShell." \
               "To return to normal use, run dr-stop from that WSL shell." \
               "Wait for sandboxd to stop, about 30 seconds after its last session." \
               "Then run dr-up from a normal WSL session."
    }
    rm -f "$_errf"
    json=$(dr_sbx_json "$json") || dr_die "sbx returned an invalid sandbox list." "Run sbx ls --json to see its output."

    # Select this name from the array and print its status. Pass
    # the name to jq as data so quotes in it cannot change the
    # program. An empty result means the sandbox is absent.
    #
    # Use the output even if the pipeline reports an error after
    # printing it. An upgrade notice once made jq report an error
    # after it printed a valid result. With pipefail, that added
    # "absent" to the real status.
    status=$(printf '%s' "$json" | jq -r --arg n "$name" \
        '(.sandboxes // [])[] | select(.name == $n) | .status' 2>/dev/null | head -1)
    [ -n "$status" ] || status=absent
    printf '%s' "$status"
}

# dr_sandbox_agent <name>: print the agent installed at mound creation.
#
# DRAUGR_AGENT can name a different agent after the mound exists.
# Return an empty result if sbx is unavailable or does not
# report the installed agent. Some older releases omit it.
dr_sandbox_agent() {
    local name=$1 json agent
    json=$(dr_sbx ls --json 2>/dev/null) || return 0
    json=$(dr_sbx_json "$json") || return 0

    # Use the parsed output as in dr_sandbox_state.
    agent=$(printf '%s' "$json" | jq -r --arg n "$name" \
        '(.sandboxes // [])[] | select(.name == $n) | .agent // empty' 2>/dev/null | head -1)
    printf '%s' "$agent"
    return 0
}

# dr_agent_workload_name returns the name that sbx records. Strip the
# registry, tag or digest. For example, docker.io/sbx/hermes-agent:latest
# and a digest reference both give hermes-agent. Built-in names such as
# claude stay unchanged.
dr_agent_workload_name() {
    local ref
    ref=$(dr_agent_workload_ref) || return 1
    ref=${ref%/}            # a directory reference can end in a slash
    ref=${ref##*/}          # keep the last path component
    ref=${ref%%@*}          # drop a digest
    ref=${ref%:*}           # drop a tag. A name without one is unchanged
    printf '%s' "$ref"
}

# dr_agent_installed_is_configured <installed> accepts the configured agent
# name or the workload name. An empty name means sbx gave no answer. The
# caller decides how to handle that case.
dr_agent_installed_is_configured() {
    local installed=$1
    [ -n "$installed" ] || return 1
    [ "$installed" = "$DRAUGR_AGENT" ] && return 0
    [ "$installed" = "$(dr_agent_workload_name)" ]
}

# dr_forge_available: load the Forge library when needed.
#
# Forge is optional. Only load lib/forge when DRAUGR_FORGE names
# a VM. Core commands can run if the optional library is absent.
dr_forge_available() {
    if declare -f dr_forge_far_end_running >/dev/null 2>&1; then return 0; fi
    local lib="$DRAUGR_ROOT/lib/forge/common.sh"
    if [ ! -r "$lib" ]; then
        dr_warn "DRAUGR_FORGE names '$DRAUGR_FORGE'. Draugr cannot load it because $lib is missing."
        return 1
    fi
    # Resolve the ShellCheck source path from this script's directory.
    # shellcheck source-path=SCRIPTDIR
    # shellcheck source=forge/common.sh
    . "$lib"
}

# dr_sandbox_exists <name>: check the destination for Git and file transfers.
#
# For the matching DRAUGR_FORGE name, check the VM. The gateway
# mound controls its network access. The clone lives in the VM.
#
# If the name does not match a configured Forge, ask sandboxd.
# The Forge tests make sure that this path does not start
# PowerShell. dr_sandbox_state always reports mound state
# because dr-up, dr-stop, and dr-dep use it to manage mounds.
dr_sandbox_exists() {
    local name=$1 state
    if [ -n "${DRAUGR_FORGE:-}" ] && [ "$name" = "$DRAUGR_FORGE" ]; then
        dr_forge_available || return 1
        dr_forge_far_end_running "$name"
        return
    fi
    # Check the substitution's exit status. If dr_sandbox_state
    # exits on an error, a comparison with "absent" can treat its
    # empty output as proof that the mound exists. set -e cannot
    # catch a successful comparison and can be disabled for callers
    # in an && or || list. Stop here because callers expect a
    # definite answer. dr_sandbox_state already reported the cause.
    state=$(dr_sandbox_state "$name") || dr_die \
        "Draugr stopped before making changes because it could not check for '$name'." \
        "See the sbx output above."
    [ -n "$state" ] || dr_die \
        "sbx did not report a state for '$name'." \
        "Run dr-ls to see the sandbox list."
    [ "$state" != "absent" ]
}

# dr_mound_tree_state <sandbox> <repo>: clone | writable | unknown
#
# Ask sandboxd whether the agent can write the host checkout.
# DRAUGR_CLONE configures future mounds. dr-up can reuse a mound
# built with another value. An agent with a writable mount can
# also change .draugr.conf or .draugr/create.applied. Use the
# stamp to report drift in dr_create_drift, not to decide
# whether to ask for permission.
#
# sbx inspect <name> --json reports the host_mounts entries.
# On sbx 0.53 a clone mound mounted the host checkout read-only
# at /run/sandbox/source and listed the same source_repo_dir.
# A writable mount of the checkout means the mound can edit
# it. Report unknown when neither case matches. Only a
# confirmed clone can skip the prompt.
dr_mound_tree_state() {
    local name=$1 repo=$2 win out json state
    win=$(dr_path_win "$repo") || { printf 'unknown\n'; return 0; }
    out=$(dr_sbx inspect "$name" --json 2>/dev/null) || { printf 'unknown\n'; return 0; }
    json=$(dr_sbx_json "$out" 2>/dev/null) || { printf 'unknown\n'; return 0; }
    [ -n "$json" ] || { printf 'unknown\n'; return 0; }

    # Compare Windows paths without regard to letter case.
    state=$(printf '%s' "$json" | jq -r --arg w "$win" '
        [ (.host_mounts // [])[]
          | select((.host_path // "") | ascii_downcase == ($w | ascii_downcase)) ] as $mine
        | if ($mine | length) == 0 then "unknown"
          elif ([ $mine[] | select(.read_only != true) ] | length) > 0 then "writable"
          else "clone"
          end' 2>/dev/null) || { printf 'unknown\n'; return 0; }

    case "$state" in
        clone|writable) printf '%s\n' "$state" ;;
        *)              printf 'unknown\n' ;;
    esac
}

# dr_sandboxes_running: print every running sandbox, one per line.
#
# Include sandboxes created outside Draugr. All of them use
# resources. dr-stop --all lists them and asks before stopping
# them.
dr_sandboxes_running() {
    local json
    json=$(dr_sbx ls --json 2>/dev/null) || return 1
    json=$(dr_sbx_json "$json")
    printf '%s' "$json" | jq -r \
        '(.sandboxes // [])[] | select(.status == "running") | .name' 2>/dev/null
}

# ---------------------------------------------------------------------------
# DRAUGR_DATA: transfer files outside Git
#
# dr-data translates this list to rsync filters. dr-go uses it
# to recognize local changes that can pass the clean-tree check.
#
#   ends in "/"   a directory and all its contents
#   contains "/"  a pattern from the repository root
#   no "/"        a name pattern at any level
# ---------------------------------------------------------------------------

# dr_mound_ensure_rsync <sandbox>: install rsync if needed.
#
# dr-data needs rsync on both sides of the SSH connection.
# The Debian base image of a test mound on sbx 0.53 lacked it.
# The agent can run sudo -n apt-get without a password.
#
# If installation fails, report it and let mound setup continue.
# Git and dr-cp can still work. dr-data reports a missing rsync
# when a transfer needs it.
dr_mound_ensure_rsync() {
    local name=$1 out

    # Skip package installation when rsync is already available.
    if dr_sbx exec "$name" -- sh -c 'command -v rsync >/dev/null 2>&1'; then
        return 0
    fi

    # Tell the user before the install because it can take time.
    dr_info "Installing rsync in $name for dr-data transfers."

    # Fetch the package index before installing rsync. A new
    # agent kit can still be fetching it in the background. An
    # earlier install reported "unable to locate package rsync".
    #
    # DPkg::Lock::Timeout covers the dpkg lock. Retry separately
    # when apt-get reports "Could not get lock" for the list lock.
    # Stop on other failures so a network error reports promptly.
    # Keep the shell argument on one line so the mock can record it.
    local apt_once='sudo -n apt-get -o DPkg::Lock::Timeout=120 update 2>&1 && sudo -n apt-get -o DPkg::Lock::Timeout=120 install -y rsync 2>&1'
    # Let the shell in the mound expand the loop variables and run
    # the command substitution.
    # shellcheck disable=SC2016
    local script='i=1; while :; do out=$('"$apt_once"') && break; case "$out" in *"Could not get lock"*) : ;; *) printf "%s\n" "$out" >&2; exit 1 ;; esac; [ "$i" -ge 20 ] && { printf "%s\n" "$out" >&2; exit 1; }; i=$((i + 1)); sleep 3; done'

    out=$(dr_sbx exec "$name" -- sh -c "$script" 2>&1) \
        && { dr_ok "Installed rsync in $name."; return 0; }

    # Show the last three lines of apt output to explain the failure.
    dr_warn "Could not install rsync in $name. dr-data needs it for transfers."
    printf '%s\n' "$out" | tail -3 | sed 's/^/  /' >&2
    dr_warn "To install it, run dr-shell -- sudo -n apt-get install -y rsync"
    return 1
}

# _dr_data_entries: split DRAUGR_DATA without expanding patterns.
#
# An unquoted expansion could replace "tmp/**" with current
# file names and miss future files. read -ra splits on IFS
# and keeps the patterns for later matching.
_dr_data_entries() {
    read -ra _DR_DATA_ENTRIES <<< "${DRAUGR_DATA:-}"
}

# Names reserved for host metadata
#
# Linux treats .GIT and .git as separate names. Windows can
# resolve them to the same directory. It can also resolve
# short names and strip trailing dots and spaces.
# Protect .git because its configuration can control
# commands that Git runs. Protect .draugr as tool metadata.
#
# A test with rsync 3.2.7 in WSL showed that exact-name filters
# alone missed uppercase names and the drive's short aliases.
# Keep the rsync exclusions. Use dr_data_path_safe on the host
# to stop the transfer if any name is unsafe.
#
# dr_name_reserved_meta <component>: identify a metadata name.
dr_name_reserved_meta() {
    local n=$1

    # Compare letter case the same way as the Windows destination.
    n=${n,,}

    # Strip trailing dots and spaces before checking the name.
    while :; do
        case "$n" in
            *.|*' ') n=${n%?} ;;
            *)       break ;;
        esac
    done

    case "$n" in
        .git|.draugr) return 0 ;;
        # Short aliases (8.3 names) can drop the leading dot and add ~<n>.
        git~[0-9]*|draugr~[0-9]*) return 0 ;;
    esac
    return 1
}

# dr_data_reserved_path <path>: check each component for host metadata.
# A nested checkout can have its own metadata.
dr_data_reserved_path() {
    local comp
    local -a comps=()
    # Split without expanding wildcards. Empty components from // are harmless.
    IFS=/ read -ra comps <<< "$1"
    for comp in "${comps[@]}"; do
        if dr_name_reserved_meta "$comp"; then return 0; fi
    done
    return 1
}

# dr_name_windows_plain <component>: reject names Windows reinterprets.
#
# A refusal stops the whole pull. Check these forms because
# they can refer to a different file than the one in the report.
#
#   . and ..           special directory components
#   all dots           no usable Windows name
#   trailing dot/space Windows drops these characters
#   backslash          Windows treats it as a path separator
#   colon              Windows treats it as a drive or stream marker
dr_name_windows_plain() {
    case "$1" in
        ''|.|..)      return 1 ;;
        *.|*' ')      return 1 ;;
        *\\*|*:*)     return 1 ;;
    esac
    case "$1" in
        *[!.]*) ;;
        *)      return 1 ;;
    esac
    return 0
}

# dr_data_matches <repo-relative-path>: match the path against DRAUGR_DATA.
#
# Bash case uses wildcard patterns. Quotes make their contents
# literal. A quoted "*.parquet" matches that exact name.
# An unquoted pattern matches names with the .parquet extension.
dr_data_matches() {
    local path=$1 entry
    [ -n "${DRAUGR_DATA:-}" ] || return 1

    # Exclude the same internal paths as the rsync filters. A match
    # here can let an uncommitted file pass dr-go, so it must have
    # a transfer route. This check also rejects Windows aliases
    # of the reserved names.
    if dr_data_reserved_path "$path"; then return 1; fi

    local _DR_DATA_ENTRIES=()
    _dr_data_entries
    for entry in "${_DR_DATA_ENTRIES[@]}"; do
        case "$entry" in
            */)
                # Quote the directory name literally and match anything after
                # its slash. A rule for scratch/raw/ includes scratch/raw/r1
                # and leaves scratch/rawdata/r1 out.
                case "$path" in
                    "${entry%/}"/*) return 0 ;;
                esac
                ;;
            */*)
                # Match the path as a wildcard pattern. In Bash case, * can
                # match slashes. Keep ** in the setting because rsync filters
                # distinguish them.
                # shellcheck disable=SC2254  # no quotes on purpose: it IS a pattern
                case "$path" in
                    $entry) return 0 ;;
                esac
                ;;
            *)
                # Match the name after the last slash. A rule for *.parquet can
                # then apply at any directory level.
                # shellcheck disable=SC2254  # no quotes on purpose: it IS a pattern
                case "${path##*/}" in
                    $entry) return 0 ;;
                esac
                ;;
        esac
    done
    return 1
}

# dr_data_filters: print one rsync filter per line.
#
# rsync uses the first rule that matches. Allow directory
# traversal, then include wanted files, then exclude the rest.
# dr-data adds -m to skip empty directories.
dr_data_filters() {
    local entry

    # Exclude internal paths before user patterns. A pattern
    # such as "*" would otherwise copy .git and replace Git
    # metadata in the mound. Exclude both files and directories
    # because worktrees and submodules can have a .git file.
    # .draugr holds kit files and dr-mem's staging copies.
    #
    # Use character classes to cover different letter cases.
    # Include short aliases and names with trailing dots or
    # spaces. dr_data_path_safe is the final check on names
    # before Draugr can write them to the host.
    printf '%s\n' \
        '--exclude=.[Gg][Ii][Tt]' \
        '--exclude=[Gg][Ii][Tt]~[0-9]*' \
        '--exclude=.[Dd][Rr][Aa][Uu][Gg][Rr]' \
        '--exclude=[Dd][Rr][Aa][Uu][Gg][Rr]~[0-9]*'
    printf '%s\n' '--include=*/'

    # Preserve the patterns when splitting the user's list.
    local _DR_DATA_ENTRIES=()
    _dr_data_entries
    for entry in "${_DR_DATA_ENTRIES[@]}"; do
        case "$entry" in
            # A directory needs both rules: the directory itself, and its contents.
            */)  printf -- '--include=/%s\n--include=/%s**\n' "$entry" "$entry" ;;
            # A leading "/" anchors the pattern at the transfer root, that is, the repo.
            */*) printf -- '--include=/%s\n' "$entry" ;;
            # No slash: not anchored, so it matches at each depth.
            *)   printf -- '--include=%s\n' "$entry" ;;
        esac
    done
    printf '%s\n' '--exclude=*'
}

# dr_data_path_safe <path>: check names before writing under the repository.
#
# Reject absolute paths, traversal components, and control
# characters. For example, a newline can break a report with
# one file per line. Reject metadata names and Windows
# aliases because the name in the report can resolve to a
# different file on the destination. A rejection stops the
# whole transfer.
dr_data_path_safe() {
    local path=$1 comp
    case "$path" in
        ''|/*)             return 1 ;;
        ..|../*|*/../*|*/..) return 1 ;;
        *[[:cntrl:]]*)     return 1 ;;
    esac

    # Check each path component, including directories below the root.
    # A backslash can introduce another component on Windows.
    local -a comps=()
    IFS=/ read -ra comps <<< "$path"
    for comp in "${comps[@]}"; do
        # Skip empty components that rsync collapses.
        [ -n "$comp" ] || continue
        dr_name_windows_plain "$comp" || return 1
        if dr_name_reserved_meta "$comp"; then return 1; fi
    done
    return 0
}

# dr_data_exec_shaped <path>: check extensions used for runnable files.
#
# Use names because DrvFs can report mode 0777 after rsync
# requests mode 644. A test on /mnt/c confirmed this.
# Leave out common data extensions such as .bin, .ts, .run,
# and .dat, even though some tools can execute those files.
#
# Compare lowercase extensions because Windows accepts
# different letter cases when it runs a file.
dr_data_exec_shaped() {
    local name=${1##*/}
    name=${name,,}
    case "$name" in
        *.sh|*.bash|*.zsh|*.ksh|*.fish|*.py|*.pl|*.rb|*.lua|*.php)        return 0 ;;
        *.js|*.mjs|*.cjs|*.ps1|*.psm1|*.bat|*.cmd|*.vbs|*.wsf)            return 0 ;;
        *.exe|*.dll|*.so|*.so.*|*.dylib|*.msi|*.scr|*.jar)                return 0 ;;
        *.appimage|*.desktop|*.service)                                   return 0 ;;
        makefile|gnumakefile|*.mk|dockerfile|dockerfile.*)                return 0 ;;
    esac
    return 1
}

# dr_data_is_text <path>: check for a NUL byte in the first 8 KB.
#
# Git and diff use this test for binary content. It works
# without the file command and includes empty files as text
# so a diff can show that a file became empty.
dr_data_is_text() {
    local total stripped
    [ -s "$1" ] || return 0
    total=$(head -c 8192 "$1" | wc -c)
    stripped=$(head -c 8192 "$1" | LC_ALL=C tr -d '\000' | wc -c)
    [ "$total" = "$stripped" ]
}

# dr_mode_note <repo> <path>: print a note for a staged mode change.
#
# Report only when the staged file and HEAD have the same
# content and different modes.
dr_mode_note() {
    local repo=$1 path=$2 idx head imode hmode iblob hblob

    # If Git quotes the path, skip the note instead of guessing
    # which path it refers to.
    idx=$(git -C "$repo" ls-files -s -- "$path" 2>/dev/null) || return 1
    head=$(git -C "$repo" ls-tree HEAD -- "$path" 2>/dev/null) || return 1
    [ -n "$idx" ] && [ -n "$head" ] || return 1

    # ls-files -s  : "<mode> <blob> <stage>\t<path>"
    # ls-tree      : "<mode> blob <blob>\t<path>"
    imode=${idx%% *}
    hmode=${head%% *}
    iblob=$(printf '%s' "$idx"  | awk '{ print $2 }')
    hblob=$(printf '%s' "$head" | awk '{ print $3 }')

    [ "$imode" != "$hmode" ] || return 1
    [ "$iblob" = "$hblob" ] || return 1
    printf 'mode %s => %s, no content change\n' "$hmode" "$imode"
}

# dr_dirty_list <repo>: list changes and flag mode changes without edits.
#
# Git prints "M  run.sh" for both file edits and changes to
# the executable bit. On /mnt/c with core.fileMode=false,
# git add does not set that bit. A checkout, merge, or
# git update-index --chmod can set it.
#
# An incoming mode change once matched a staged mode change
# and blocked dr-merge. The extra note explains the refusal.
dr_dirty_list() {
    local repo=${1:-$PWD} line path note
    while IFS= read -r line; do
        # Leave rename lines alone because they contain two paths.
        path=${line:3}
        case "$line" in
            *" -> "*) printf '%s\n' "$line"; continue ;;
        esac
        if note=$(dr_mode_note "$repo" "$path"); then
            printf '%s   (%s)\n' "$line" "$note"
        else
            printf '%s\n' "$line"
        fi
    done < <(git -C "$repo" status --short 2>/dev/null)
}

# dr_data_dirty_only <repo>: return success if all changes are data files.
#
# DRAUGR_REQUIRE_CLEAN permits these changes because the files
# transfer outside Git. A source change still blocks startup.
dr_data_dirty_only() {
    local repo=${1:-$PWD} line path
    [ -n "${DRAUGR_DATA:-}" ] || return 1

    # The path starts at the fourth character of "XY path".
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        path=${line:3}

        # A rename is "old -> new". Use the new path.
        case "$path" in
            *" -> "*) path=${path##* -> } ;;
        esac

        dr_data_matches "$path" || return 1
    done < <(git -C "$repo" status --porcelain 2>/dev/null)
    return 0
}

# dr_data_dirty_blockers <repo>: list changes that block a clean-tree check.
#
# Omit data changes allowed by dr_data_dirty_only so the user
# can see which files need attention.
dr_data_dirty_blockers() {
    local repo=${1:-$PWD} line path
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        path=${line:3}
        case "$path" in
            *" -> "*) path=${path##* -> } ;;
        esac
        if [ -n "${DRAUGR_DATA:-}" ] && dr_data_matches "$path"; then
            continue
        fi
        printf '%s\n' "$line"
    done < <(git -C "$repo" status --porcelain 2>/dev/null)
    return 0
}

# ---------------------------------------------------------------------------
# Kits
# ---------------------------------------------------------------------------

# DRAUGR_KIT lists kits to combine. In an sbx 0.37.1 test,
# two --kit flags combined both sets of install commands and
# both sets of network allow rules. A shared kit can add tools
# to the project kit.

# dr_kit_reserved_names: print names reserved for the agent's own kit.
#
# Read DRAUGR_AGENT and the names of modules in lib/agents/.
# The configured agent can come from sbx even if it has no
# Draugr module. Reading the configuration avoids a fixed list
# that can go out of date.
dr_kit_reserved_names() {
    { printf '%s\n' "${DRAUGR_AGENT:-claude}"; dr_agent_known | tr ' ' '\n'; } | sort -u
}

# dr_kit_slug <text>: make a name that sbx accepts in spec.yaml.
#
# sbx requires "must be lowercase alphanumeric with
# hyphens, 1-64 chars". Keep the original text for displayName.
# This lets dr-init handle a directory with uppercase letters.
dr_kit_slug() {
    local s a
    # Convert to lowercase. Use tr -c to replace characters outside the set.
    s=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')

    # Collapse repeated hyphens and remove them at both ends.
    while [ "$s" != "${s//--/-}" ]; do s=${s//--/-}; done
    s=${s#-}; s=${s%-}

    # Cut to 64 characters. Remove a hyphen if the cut puts it at the end.
    s=${s:0:64}
    s=${s%-}

    # Keep the name usable with each known agent. sbx includes the
    # chosen agent's kit and refuses two kits with the same name.
    # For example, a project directory named claude needs a
    # different kit name to work with the Claude agent.
    while IFS= read -r a; do
        [ "$s" = "$a" ] || continue
        s="$s-project"
        break
    done < <(dr_kit_reserved_names)

    # Use a placeholder if punctuation leaves the name empty.
    [ -n "$s" ] || s=project
    printf '%s' "$s"
}

# dr_kit_store: the library of named kits, which all repositories share.
dr_kit_store() {
    printf '%s' "${DRAUGR_KIT_STORE%/}"
}

# dr_kit_resolve <entry>: turn one DRAUGR_KIT item into an sbx argument.
#
#   /abs/path            a directory at an absolute path
#   sub/dir              a directory in the project
#   name                 a directory in the project or kit store
#   ghcr.io/org/kit:tag  an OCI or Git reference with ":" or "@"
#
# Search the project before the shared store. Try a directory
# with the .<agent> suffix before the plain name. For example,
# .draugr/kit.codex wins over .draugr/kit for Codex. The suffix
# keeps both kits separate because sbx reads whole directories.
#
# Print the matching directory or the reference. If there is
# no match, print nothing and return 1.
dr_kit_resolve() {
    local entry=$1 cand name
    [ -n "$entry" ] || return 1

    for name in "$entry.${DRAUGR_AGENT:-claude}" "$entry"; do
        case "$name" in
        # Try the agent suffix and the original absolute path.
        /*)
            if [ -d "$name" ]; then printf '%s' "$name"; return 0; fi
            ;;
        # Look in the project before the shared kit store.
        *)
            cand="$DR_REPO/$name"
            if [ -d "$cand" ]; then printf '%s' "$cand"; return 0; fi
            cand="$(dr_kit_store)/$name"
            if [ -d "$cand" ]; then printf '%s' "$cand"; return 0; fi
            ;;
        esac
    done

    # Pass an OCI or Git reference to sbx unchanged. sbx checks its format.
    case "$entry" in
        *[:@]*) printf '%s' "$entry"; return 0 ;;
    esac
    return 1
}

# dr_kit_agent_conflicts: list local kits that require another agent.
# Each line contains the kit path and its required agent.
#
# For a kit with requires.agent set to claude, sbx can report:
#
#   ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
#   kit "x" requires base agent "claude" but was composed with "codex"
#
# sbx kit validate can accept that kit by itself. Read the
# requirement before sbx creates the mound. Leave remote
# references and ZIP kits to sbx.
dr_kit_agent_conflicts() {
    local ref want
    while IFS= read -r ref; do
        [ -d "$ref" ] || continue
        # In this schema, agent: occurs only under requires:.
        # This check reports a conflict without changing the kit.
        want=$(sed -n 's/^[[:space:]]*agent:[[:space:]]*//p' "$ref/spec.yaml" 2>/dev/null | head -1)
        [ -n "$want" ] || continue
        [ "$want" = "${DRAUGR_AGENT:-claude}" ] && continue
        printf '%s %s\n' "$ref" "$want"
    done < <(dr_kit_refs)
    return 0
}

# dr_kit_name_conflicts: list local kits that use a reserved agent name.
# Each line contains the kit path and name.
#
# sbx can accept the kit alone and reject it when combined.
# For example:
#
#   ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
#   duplicate kit name "claude" - each kit in a composition must have a unique name
#
# Use dr_kit_reserved_names for the reserved list. Leave
# remote references and ZIP kits to sbx.
dr_kit_name_conflicts() {
    local ref name a
    while IFS= read -r ref; do
        [ -d "$ref" ] || continue
        # Match name: at the start of the line. An indented name:
        # can belong to publishedPorts.
        name=$(sed -n 's/^name:[[:space:]]*//p' "$ref/spec.yaml" 2>/dev/null | head -1)
        [ -n "$name" ] || continue
        while IFS= read -r a; do
            [ "$name" = "$a" ] && printf '%s %s\n' "$ref" "$name"
        done < <(dr_kit_reserved_names)
    done < <(dr_kit_refs)
    return 0
}

# dr_node_kit_ref: print the Node kit when this agent needs it, else return 1.
#
# No agent image carries node, and a plugin hook written in JavaScript fails
# without it. In a Claude mound the failure is printed; in a Codex mound the
# hook is written to swallow its own error, so it fails silently. Every agent
# image does carry python3, so hooks in Python have always worked.
#
# The agent decides, through dr_agent_needs_node, rather than a list kept
# here. A new agent that converts Claude plugin packages then says so in its
# own module, beside the rest of what it declares.
#
# DRAUGR_NODE_AUTO=false turns it off for a project or for the machine. The
# only thing it saves is one apt-get during mound creation.
dr_node_kit_ref() {
    local dir
    dr_node_kit_wanted || return 1
    dir=$(dr_node_kit_dir)
    # sbx.exe reads a kit on the host. A path that cannot be written for it
    # makes the kit unusable to every command, not to one of them, so leave
    # it out of the list instead of letting each command fail on it.
    #
    # Draugr adds this kit by itself. The user did not ask for it, so it
    # must not stop a command they did ask for. An entry they put in
    # DRAUGR_KIT still stops the command, because that one they chose.
    #
    # Deciding here is what keeps the consumers consistent: dr-up's command
    # line, the build record it writes, the drift report and dr-kit apply
    # all read this same list. dr-kit apply in particular slices its kit
    # arguments and its refs with one index, so a kit dropped from only one
    # of the two would misalign them.
    dr_path_win_kit "$dir" >/dev/null 2>&1 || return 1
    printf '%s' "$dir"
}

# dr_node_kit_dir: print where the Node kit lives, whether it applies or not.
# One definition, so the readers below cannot drift apart from each other.
dr_node_kit_dir() {
    printf '%s' "${DR_NODE_KIT:-$DRAUGR_SHARE/node-kit}"
}

# dr_node_kit_wanted: true when this agent should get the Node kit and the
# kit is on disk. It says nothing about whether sbx.exe can read the path.
dr_node_kit_wanted() {
    dr_is_true "${DRAUGR_NODE_AUTO:-}" || return 1
    dr_agent_needs_node || return 1
    [ -d "$(dr_node_kit_dir)" ]
}

# dr_node_kit_unreadable: true when the Node kit applies to this agent but
# sbx.exe cannot be given its path, so dr_node_kit_ref leaves it out.
#
# dr-up reports this when it creates a mound, which is the one moment the
# loss takes effect. Nothing else needs to ask.
dr_node_kit_unreadable() {
    dr_node_kit_wanted || return 1
    ! dr_path_win_kit "$(dr_node_kit_dir)" >/dev/null 2>&1
}

# dr_kit_refs: print each resolved DRAUGR_KIT item in configuration order.
# sbx applies later items over earlier ones. Return 1 when no item resolves.
dr_kit_refs() {
    local entry resolved auto rc=1
    local -a entries=()

    # The Node kit comes FIRST, before the project's own kits.
    #
    # Two reasons. sbx applies later items over earlier ones, and this kit
    # only installs a runtime, so a project kit should be able to override
    # anything in it. More importantly, dr-kit apply requires the kits a
    # mound was built with to stay at the START of the list, and can only
    # append. A kit at the end would therefore make every later
    # "dr-kit apply" fail: adding a project kit would insert it BEFORE this
    # one, and the only remedy offered is dr-up --recreate.
    if auto=$(dr_node_kit_ref); then
        printf '%s\n' "$auto"
        rc=0
    fi

    if [ -n "${DRAUGR_KIT:-}" ]; then
        # Split without expanding any wildcard characters.
        read -ra entries <<< "$DRAUGR_KIT"
        for entry in "${entries[@]}"; do
            if resolved=$(dr_kit_resolve "$entry"); then
                printf '%s\n' "$resolved"
                rc=0
            fi
        done
    fi

    # Add the required agent kit before the generated kit, even for an empty
    # project list.
    if auto=$(dr_agent_kit_ref); then
        printf '%s\n' "$auto"
        rc=0
    fi

    # Append the generated kit last. The build record, drift report, dr-kit
    # apply and sbx must use the same list.
    if auto=$(dr_codex_kit_ref); then
        printf '%s\n' "$auto"
        rc=0
    fi
    return "$rc"
}

# dr_kit_gone <path>... prints the local kit directories that disappeared.
#
# dr-up saves kit paths before it starts required mounds. Each dependency runs
# dr-up in another project and can change kits. Look for missing directories
# before removing the old mound.
#
# Use the original paths because dr_kit_refs skips missing directories. Ignore
# remote references.
dr_kit_gone() {
    local ref
    for ref in "$@"; do
        case "$ref" in /*) ;; *) continue ;; esac
        [ -d "$ref" ] || printf '%s\n' "$ref"
    done
    return 0
}

# dr_kit_missing: print each kit item that did not resolve.
# Use the requested name because multiple locations can be missing.
dr_kit_missing() {
    local entry
    local -a entries=()
    [ -n "${DRAUGR_KIT:-}" ] || return 0
    read -ra entries <<< "$DRAUGR_KIT"
    for entry in "${entries[@]}"; do
        dr_kit_resolve "$entry" >/dev/null || printf '%s\n' "$entry"
    done
}

# dr_kit_repo_dir: print the first kit that resolves inside the project.
# dr-kit save copies this kit. dr-policy can suggest adding a rule to it.
dr_kit_repo_dir() {
    local ref
    while IFS= read -r ref; do
        case "$ref" in
            "$DR_REPO"/*) printf '%s' "$ref"; return 0 ;;
        esac
    done < <(dr_kit_refs)
    return 1
}

# dr_dir_hash <dir>: hash the names and contents of the directory tree.
# Sort the null-separated entries so find's order cannot change the hash.
dr_dir_hash() {
    find "$1" -type f -print0 2>/dev/null \
        | sort -z \
        | xargs -0 sha256sum 2>/dev/null \
        | sha256sum \
        | cut -d' ' -f1
}

# dr_kit_hash <dir>: hash the full kit, including initFiles and spec.yaml.
dr_kit_hash() { dr_dir_hash "$1"; }

# dr_kit_hash_all: hash all kits in DRAUGR_KIT in application order.
#
# Changing the order can change the mound. For a remote kit,
# hash the reference text. This detects a change to the reference.
# Detecting content changes at the same tag needs a download.
dr_kit_hash_all() {
    local ref
    {
        while IFS= read -r ref; do
            if [ -d "$ref" ]; then dr_dir_hash "$ref"; else printf '%s\n' "$ref"; fi
        done < <(dr_kit_refs)
    } | sha256sum | cut -d' ' -f1
}

# dr-up records the checkout's kit hash here for dr-kit drift.
# dr-init adds the file to .gitignore.
dr_kit_stamp() {
    printf '%s/.draugr/kit.applied' "$DR_REPO"
}

# dr_kit_spec_name <dir>: read the kit name from spec.yaml.
#
# A test on sbx 0.37.1 reported this when adding a kit twice:
# 'duplicate kit name "x" - each kit in a composition must have a unique name'.
dr_kit_spec_name() {
    sed -n 's/^name:[[:space:]]*"\{0,1\}\([^"#[:space:]]*\).*/\1/p' "$1/spec.yaml" 2>/dev/null | head -1
}

# The first line holds the combined hash. Any later lines use:
#
#   kit<TAB><ref><TAB><name><TAB><hash>
#
# Keep the first line compatible with stamps from older Draugr.
# The per-kit lines let dr-kit apply tell an added kit from
# a changed kit. sbx can add a kit in place.
# A v3 or remote kit has an empty name field. Use
# dr_kit_stamp_split to read both tabs around that field.
dr_kit_stamp_write() {
    local ref
    {
        dr_kit_hash_all
        while IFS= read -r ref; do
            if [ -d "$ref" ]; then
                printf 'kit\t%s\t%s\t%s\n' "$ref" "$(dr_kit_spec_name "$ref")" "$(dr_dir_hash "$ref")"
            else
                # Record the remote reference text as in dr_kit_hash_all.
                printf 'kit\t%s\t\t%s\n' "$ref" "$ref"
            fi
        done < <(dr_kit_refs)
    } > "$(dr_kit_stamp)"
}

# The combined hash of the build of the mound. If there is no stamp, nothing.
dr_kit_stamp_hash() {
    head -1 "$(dr_kit_stamp)" 2>/dev/null
}

# Read the per-kit lines as "<ref>\t<name>\t<hash>".
# An older stamp has only the combined hash.
dr_kit_stamp_kits() {
    sed -n 's/^kit\t//p' "$(dr_kit_stamp)" 2>/dev/null
}

# dr_kit_stamp_split <line>: fill DR_KIT_REF, DR_KIT_NAME, and DR_KIT_HASH.
# If there are fewer than three fields, return an error.
#
# Bash read with a tab in IFS collapses repeated tabs. That
# puts the hash in the name field for a v3 or remote kit.
# Split at each tab to preserve an empty name. An empty-name
# test covers a past false change report in dr-kit apply.
#
# Read the first three fields and ignore later fields.
# shellcheck disable=SC2034  # bin/dr-kit reads all three, as the only way out of a
# function that must hand back three values
dr_kit_stamp_split() {
    local rest
    DR_KIT_REF=''; DR_KIT_NAME=''; DR_KIT_HASH=''
    case $1 in
        *$'\t'*$'\t'*) ;;
        *) return 1 ;;
    esac
    DR_KIT_REF=${1%%$'\t'*}
    rest=${1#*$'\t'}
    DR_KIT_NAME=${rest%%$'\t'*}
    rest=${rest#*$'\t'}
    DR_KIT_HASH=${rest%%$'\t'*}
}

# ---------------------------------------------------------------------------
# Network policy
#
# sbx applies a kit's rules at mound creation. To change
# those rules, recreate the mound. sbx policy allow --sandbox
# can add a rule while a mound runs. One test reached a host
# after adding the rule and without restarting the mound.
#
# Use sbx policy log to see blocked hosts. Clients can give
# different errors for the same block. In one test curl
# printed nothing, Git named the host, and pip reported
# "Could not find a version that satisfies the requirement".
# The proxy recorded all three attempts.
# ---------------------------------------------------------------------------

# dr_policy_denied: print each blocked host for this mound once.
# The log includes ports. Remove them because kit allow rules
# and sbx policy allow network take host names here.
dr_policy_denied() {
    dr_sbx policy log "$DRAUGR_SANDBOX" --json 2>/dev/null         | jq -r --arg n "$DRAUGR_SANDBOX" '
              (.blocked_hosts // [])[]
              | select(.vm_name == $n)
              | .host | sub(":[0-9]+$"; "")' 2>/dev/null         | sort -u
}

# dr_policy_rules <allow|deny>: print the hosts this mound's editable rules
# name, for one decision.
#
# A rule from a kit has editable=false. dr-policy --allow and
# dr-policy --deny each write an editable rule. Return 2 if the
# query fails. Collect the result before sorting because sort
# accepts empty input. dr-rm and dr-up --recreate need to
# distinguish a failed query from an empty list before they
# remove a mound.
#
# One function for both decisions. The query differs by a single word, and a
# second copy would be a second thing to remember when the shape changes.
dr_policy_rules() {
    local _want=$1 _json _hosts
    _json=$(dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null) || return 2
    # Return 2, not 0, for an answer that cannot be read. A 0 here means
    # "this mound has no rule of that kind", which dr-up --recreate and
    # dr-rm take as permission to throw the mound away. Losing a deny that
    # way reopens a host somebody closed on purpose.
    #
    # Text that is not JSON was already caught below, where jq fails to
    # parse it. This catches the answers that parse to nothing and so reach
    # the caller as "no rules": no output at all, and a bare null.
    dr_json_answered "$_json" || return 2
    _hosts=$(printf '%s\n' "$_json" | jq -r \
            --arg s "sandbox:$DRAUGR_SANDBOX" --arg d "$_want" '
              .. | objects
              | select(.applies_to? == $s and .decision? == $d)
              | select(.resource_type? == "network" and .editable? == true)
              | .resources[]?' 2>/dev/null) || return 2
    [ -n "$_hosts" ] || return 0
    printf '%s\n' "$_hosts" | sort -u
}

# dr_policy_adhoc: the hosts this mound allows through an editable rule.
dr_policy_adhoc() { dr_policy_rules allow; }

# dr_policy_adhoc_deny: the hosts this mound denies through an editable rule.
#
# Not the same thing as dr_policy_denied, which reads the proxy log and says
# what was blocked. This says what the rules state.
dr_policy_adhoc_deny() { dr_policy_rules deny; }

# ---------------------------------------------------------------------------
# Host ports: from a mound, connect to a service that runs on THIS machine
# ---------------------------------------------------------------------------
#
# A host reach rule gives an agent access to a service outside
# the sandbox. DRAUGR_WIN_PUBLISH lets the host reach a service
# in the mound.


# dr_policy_pending: print the sbx approval queue, one line per request.
#
#   <sandbox><TAB><host><TAB><port><TAB><approval id>
#
# Pending requests never appear in the proxy log. In one test, ten requests
# needed approval while dr-policy --denied reported no blocked hosts.
#
# Return 2 if the query fails, so a caller can tell a broken query from an
# empty queue. An empty queue is success with no output.
#
# Measured on sbx 0.53. One entry looks like this:
#
#   { "id": "network:JwDlV...", "sandbox_name": "draugr-x",
#     "title": "www.7-cpu.com:443", "detail": "...", "created_at": "...",
#     "options": [ {"id":"allow","label":"Allow"}, {"id":"dismiss",...} ] }
#
# The title uses <host>:<port>. Ports 80 and 443 on the same host have
# separate IDs. Group reports by host and answer each ID separately.
#
# Keep the host name as supplied. The search entry in resolv.conf
# uses <mound>.docker.internal. All six test approvals kept the
# requested name without a suffix, even for a name that failed to resolve.
dr_policy_pending() {
    local _json
    _json=$(dr_sbx policy approval ls --json 2>/dev/null) || return 2
    # Empty output reads as an empty queue, which is the one case here that
    # is not settled. What sbx prints for a queue with nothing in it has not
    # been measured, and guessing the strict way would make dr-policy
    # --pending fail on a machine with nothing waiting, which is most
    # machines. Settle it by emptying a throwaway mound's queue and running
    # the command, then make this match dr_policy_rules above.
    #
    # An answer that is there and is not JSON needs no check of its own:
    # the jq read below returns 2 for it already.
    [ -n "$_json" ] || return 0
    printf '%s\n' "$_json" | jq -r '
        (. // [])[]
        | select(.sandbox_name != null and .title != null)
        | [ .sandbox_name,
            (.title | sub(":[0-9]+$"; "")),
            (.title | capture(":(?<p>[0-9]+)$") | .p // ""),
            .id ]
        | @tsv' 2>/dev/null || return 2
}

# dr_policy_allows <host[:port]> asks sbx whether this mound can reach the
# destination. Let sbx interpret wildcards, ports and rule scope.
#
# Read stdout for the decision. On sbx 0.57, policy check returns 1 for both
# a denial and a failed query. A failed query prints "error: ..." on stderr
# and leaves stdout empty.
#
#  Allowed:  return 0 for an allow rule
#  Denied:   return 1 for a denial
#  Neither:  return 2 for an unknown result
# An approval can stay in the queue after a rule allows the host. In a test,
# `sbx policy allow network www.7-cpu.com` left the request pending. The
# operator still had to retry the operation.
#
# Include the requested port. Without it, `policy check` tests port 443. A
# rule for chipsandcheese.com:443 once hid a pending request for port 80.
dr_policy_allows() {
    local target=$1 _out
    # Read all output before searching it. With pipefail, grep -q can close
    # the pipe early and cause SIGPIPE in the writer.
    _out=$(dr_sbx policy check network "$target" \
        --sandbox "$DRAUGR_SANDBOX" 2>/dev/null) || :
    # Anchor both patterns. A reason line can name a host called "Denied".
    if printf '%s\n' "$_out" | grep -q '^[[:space:]]*Allowed:'; then
        return 0
    fi
    if printf '%s\n' "$_out" | grep -q '^[[:space:]]*Denied:'; then
        return 1
    fi
    return 2
}

# dr_policy_pending_count counts requests for this mound. dr-doctor and dr-up
# show the count. Only dr-policy --pending queries the policy for each
# destination.
dr_policy_pending_count() {
    local _lines
    _lines=$(dr_policy_pending) || return 2
    [ -n "$_lines" ] || { printf '0\n'; return 0; }
    printf '%s\n' "$_lines" | awk -F'\t' -v s="$DRAUGR_SANDBOX" '$1 == s' | wc -l
}

# dr_host_ip: print the host address a mound can use.
#
# Windows can choose a new WSL NAT subnet and DHCP address at
# boot. Read the current address when adding a reach rule.
# A stale rule can cause a timeout without an error from the
# proxy. WSL 2.6.1 has no natNetwork or natGateway setting.
#
# Use route get to find the source address for outgoing
# traffic. This reads the routing table and sends no packet.
# It works when the interface has a name other than eth0.
dr_host_ip() {
    local ip
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null |
             awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }')
    [ -n "$ip" ] || return 1
    printf '%s\n' "$ip"
}

# ---------------------------------------------------------------------------
# What a 0.0.0.0 bind inside WSL actually reaches
# ---------------------------------------------------------------------------
#
# The Ollama proxy binds all WSL interfaces so the mound can
# reach it. In a WSL 2.6.1 test with NAT and no portproxy rule,
# it stayed off the LAN. Mirrored networking can expose its
# interfaces to the LAN. A netsh portproxy rule can also
# forward a Windows LAN port into WSL.
#
# Use the current host settings for the report. The tests
# below return 0 when the claim holds, 1 when it fails, or
# 2 when the settings do not give a definite answer.
# See docs/HACKING.md.

# _dr_win_home: print the Windows user profile as a WSL path.
#
# In a test, WSL left USERPROFILE unset and cmd.exe printed
# C:\Users\<name>. Like dr_find_sbx, reject the unexpanded
# %VAR% returned for a variable that does not exist.
_dr_win_home() {
    local profile=${USERPROFILE:-}
    if [ -z "$profile" ] && command -v cmd.exe >/dev/null 2>&1; then
        profile=$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r\n')
        # cmd prints the name back unchanged when the variable does not exist.
        case "$profile" in '%USERPROFILE%') profile='' ;; esac
    fi
    [ -n "$profile" ] || return 1
    dr_path_from_win "$profile"
}

# _dr_wslconfig: print the WSL path to %USERPROFILE%\.wslconfig.
# Tests can replace this function to read a fixture.
_dr_wslconfig() {
    local home
    home=$(_dr_win_home) || return 1
    printf '%s/.wslconfig' "$home"
}

# dr_wsl_net_mode: print the mode and report whether it stays off the LAN.
#
#   0  default, nat, none, or an unrecognized mode
#   1  mirrored or bridged
#   2  consomme, a setting outside [wsl2], or a read failure
#
# Microsoft documents NAT for an unknown mode. WSL can fall
# back to consomme if NAT fails. Its earlier name was
# virtioproxy. This check reports unknown for consomme.
# Current WSL uses [wsl2]. WSL 2.0.0 used [experimental],
# so a setting in another section also reports unknown.
dr_wsl_net_mode() {
    local file line section='' key value mode='' outside=''
    file=$(_dr_wslconfig) || { printf 'unknown\n'; return 2; }

    # Use the NAT default for a missing file. Report an unreadable file as unknown.
    if [ ! -f "$file" ]; then printf 'default\n'; return 0; fi
    [ -r "$file" ] || { printf 'unknown\n'; return 2; }

    while IFS= read -r line || [ -n "$line" ]; do
        # Remove the UTF-8 byte order mark that Notepad can add.
        # The white-space trim below also removes a trailing carriage return.
        line=${line#$'\xef\xbb\xbf'}

        # Trim both ends, then drop blank lines and comments.
        line=${line#"${line%%[![:space:]]*}"}
        line=${line%"${line##*[![:space:]]}"}
        case "$line" in ''|'#'*|';'*) continue ;; esac

        case "$line" in
            '['*']')
                # A section header. Only [wsl2] is the documented home.
                section=${line#\[}
                section=${section%\]}
                section=${section,,}
                ;;
            *=*)
                # Trim both halves of key = value.
                key=${line%%=*}
                value=${line#*=}
                key=${key%"${key##*[![:space:]]}"}
                value=${value#"${value%%[![:space:]]*}"}
                value=${value%"${value##*[![:space:]]}"}

                # Match keys without regard to letter case. Use the last value
                # when a key repeats.
                if [ "${key,,}" = networkingmode ]; then
                    if [ "$section" = wsl2 ]; then mode=${value,,}
                    else                           outside=${value,,}
                    fi
                fi
                ;;
        esac
    done < "$file"

    # If the key is only outside [wsl2], print the mode and return 2.
    if [ -z "$mode" ] && [ -n "$outside" ]; then
        printf '%s\n' "$outside"
        return 2
    fi

    # Print the recorded mode so the caller can name it in the report.
    case "${mode:-default}" in
        default|nat|none)     printf '%s\n' "${mode:-default}"; return 0 ;;
        mirrored|bridged)     printf '%s\n' "$mode";            return 1 ;;
        consomme|virtioproxy) printf '%s\n' "$mode";            return 2 ;;
        *)                    printf '%s\n' "$mode";            return 0 ;;
    esac
}

# dr_wsl_portproxy: report Windows port forwarding rules.
#
#   0  no rules
#   1  at least one rule, with the original output
#   2  netsh.exe is unavailable or failed
#
# netsh translates its headings, so check for nonblank output.
# A test with no rules returned 0 and one newline.
dr_wsl_portproxy() {
    local out
    command -v netsh.exe >/dev/null 2>&1 || return 2
    out=$(netsh.exe interface portproxy show all 2>/dev/null) || return 2
    # grep answers 1 when no line holds a non-space character. That is "none".
    out=$(printf '%s\n' "$out" | tr -d '\r' | grep '[^[:space:]]') || return 0
    printf '%s\n' "$out"
    return 1
}

# dr_reach_resource <side> <port>: print the resource for the rule.
#
# On win, the mound reaches Windows loopback at
# host.docker.internal and the rule uses localhost:<port>.
# On wsl, use the current host IP address. Refresh it after
# a reboot and keep it out of the committed kit.
dr_reach_resource() {
    local side=$1 port=$2 ip
    case "$side" in
        win) printf 'localhost:%s' "$port" ;;
        wsl) ip=$(dr_host_ip) || return 1
             printf '%s:%s' "$ip" "$port" ;;
        *)   return 1 ;;
    esac
}

# dr_reach_rules <side> <port>: print rule IDs that dr-reach can replace.
#
# policy rm uses these IDs. Select editable rules for this
# mound with exactly one matching resource. Leave kit rules,
# domain rules, and rules with several resources in place.
# On the WSL side, this removes stale addresses after a reboot.
dr_reach_rules() {
    local side=$1 port=$2 re
    case "$side" in
        win) re=$(printf '^localhost:%s$' "$port") ;;
        wsl) re=$(printf '^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+:%s$' "$port") ;;
        *)   return 1 ;;
    esac
    # Return 2 if the query fails. An empty result tells the caller that
    # there are no rules to remove.
    local _json
    _json=$(dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null) || return 2
    printf '%s\n' "$_json" |
        jq -r --arg s "sandbox:$DRAUGR_SANDBOX" --arg re "$re" '
              .. | objects
              | select(.applies_to? == $s and .decision? == "allow")
              | select(.resource_type? == "network" and .editable? == true)
              | select(((.resources? // []) | length) == 1)
              | select(.resources[0] | test($re))
              | .id? // empty' 2>/dev/null || return 2
}

# dr_reach_record <side> <sandbox>: print the path to the list of managed ports.
#
# The record identifies which ports Draugr opened from project
# configuration. If the record is missing, --only reports
# other open ports without closing them. Keep one file per
# side so a WSL reconciliation cannot remove a Windows rule.
dr_reach_record() {
    printf '%s/reach-%s/%s' "$DR_RUN_DIR" "$1" "$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')"
}

# dr_reach_record_legacy <sandbox>: print the old dr-hostport record path.
#
# Read this record for WSL ports during an upgrade.
# $DR_RUN_DIR is under $XDG_STATE_HOME, so the file can persist
# across reboots. Without it, Draugr cannot locate old rules
# that it should update. dr-hostport managed only WSL ports.
dr_reach_record_legacy() {
    printf '%s/hostports/%s' "$DR_RUN_DIR" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
}

# dr_reach_recorded <side> <sandbox>: print port numbers from the record.
# Accept only lines that contain a number.
#
# Falls back to the pre-rename record for the WSL side, so the first reconcile
# after an upgrade still knows which ports Draugr opened.
dr_reach_recorded() {
    local f
    f=$(dr_reach_record "$1" "$2")
    if [ ! -f "$f" ] && [ "$1" = wsl ]; then
        f=$(dr_reach_record_legacy "$2")
    fi
    [ -f "$f" ] || return 0
    grep -xE '[0-9]{1,5}' "$f" || true
}

# dr_reach_has_record <side> <sandbox>: test for a record with any ports.
# Use the same legacy fallback as reconciliation before dr-up skips a side.
dr_reach_has_record() {
    [ -n "$(dr_reach_recorded "$1" "$2")" ]
}

# dr_reach_record_set <side> <sandbox> [port...]: replace the record.
# If there are no ports, remove the file.
dr_reach_record_set() {
    local side=$1 sandbox=$2 f legacy
    shift 2
    f=$(dr_reach_record "$side" "$sandbox")
    mkdir -p "${f%/*}" 2>/dev/null || return 1
    if [ $# -eq 0 ]; then
        rm -f -- "$f"
    else
        printf '%s\n' "$@" > "$f"
    fi
    # Remove the old file only after updating the WSL record.
    # An empty new list also ends the migration.
    if [ "$side" = wsl ]; then
        legacy=$(dr_reach_record_legacy "$sandbox")
        [ "$legacy" = "$f" ] || rm -f -- "$legacy"
    fi
}

# dr_reach_open <side> <port>: print the resources allowed for this port.
# Compare with dr_reach_resource. WSL rules name an IP address,
# and Windows loopback rules use localhost:<port>.
dr_reach_open() {
    local side=$1 port=$2 re
    case "$side" in
        win) re=$(printf '^localhost:%s$' "$port") ;;
        wsl) re=$(printf '^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+:%s$' "$port") ;;
        *)   return 1 ;;
    esac
    # Return 2 on failure. Otherwise a failed query can look like a rule
    # that differs from the requested one.
    local _json _res
    _json=$(dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null) || return 2
    _res=$(printf '%s\n' "$_json" |
        jq -r --arg s "sandbox:$DRAUGR_SANDBOX" --arg re "$re" '
              .. | objects
              | select(.applies_to? == $s and .decision? == "allow")
              | select(.resource_type? == "network" and .editable? == true)
              | .resources[]? | select(test($re))' 2>/dev/null) || return 2
    [ -n "$_res" ] || return 0
    printf '%s\n' "$_res" | sort -u
}

# dr_kit_rule_list <kit-dir> <allow|deny>: read the hosts one of the kit's
# network lists names.
#
# Read the indented allow: or deny: list under network:. Stop at the first
# line outside the list, so the other list and rules in other blocks, such as
# publishedPorts:, stay out of the result. A sibling key sits at the same
# indent as the one asked for, so the indent test ends the block at it.
#
# One parser for both keys. The two lists have identical shape, and the
# earlier version hardcoded allow:, which is why a deny rule could be written
# by dr-policy and then never saved by dr-kit adopt.
dr_kit_rule_list() {
    [ -f "$1/spec.yaml" ] || return 0
    awk -v key="${2:-allow}" '
        # An inline list, "allow: [a.example, b.example]". YAML allows both
        # forms for the same list. This parser read only the block form, so
        # an inline list read as empty: every rule in it was reported as
        # unsaved, and dr-kit adopt then wrote a SECOND key of the same name,
        # after which one of the two lists was invisible to any reader.
        # Found by the security review through 502285e.
        $0 ~ ("^[[:space:]]*" key ":[[:space:]]*\\[.*\\][[:space:]]*$") && innet {
            match($0, /^[[:space:]]*/); allow_indent = RLENGTH
            inline = $0
            sub(/^[^[]*\[/, "", inline)
            sub(/\][[:space:]]*$/, "", inline)
            # An empty inline list is the key present and holding nothing,
            # which is what the block-form rule below already treated it as.
            if (inline ~ /^[[:space:]]*$/) { inallow = 1; next }
            inallow = 0
            nitem = split(inline, items, ",")
            for (j = 1; j <= nitem; j++) {
                it = items[j]
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", it)
                gsub(/^["'"'"']|["'"'"']$/, "", it)
                if (it != "") print it
            }
            next
        }
        # Record the indent of the key, to find where its block ends. Built
        # from a variable, so it cannot be written as a /regex/ literal.
        $0 ~ ("^[[:space:]]*" key ":[[:space:]]*(\\[\\])?[[:space:]]*$") && innet {
            match($0, /^[[:space:]]*/); allow_indent = RLENGTH; inallow = 1; next
        }
        # v3 keeps phase rules in a capability. Count runtime rules as
        # adopted permissions. Install rules apply only during setup.
        #
        # Close the allow block at the next capability header. The
        # header is also a list item and can look like an allowed host.
        # Keep apostrophes out of this comment. Bash uses single quotes
        # around the awk program.
        #
        # Require white space or a line end after type:. YAML allows the
        # value on the next line. A host:port entry such as "- type:8080"
        # is a scalar. Treating it as a header hid it and the entries
        # below it from the report.
        /^[[:space:]]*-[[:space:]]*type:([[:space:]]|$)/ {
            incap = ($0 ~ /com\.docker\.sandbox\/network-policy@1/); innet = 0; inallow = 0
        }
        /^[[:space:]]*runtime:[[:space:]]*$/ && incap { innet = 1 }
        /^[[:space:]]*install:[[:space:]]*$/ && incap { innet = 0 }
        /^[[:space:]]*network:[[:space:]]*$/ { innet = 1 }
        inallow {
            # A list item deeper than the key belongs to it. All else ends it.
            if (match($0, /^[[:space:]]*-[[:space:]]+/)) {
                item = $0
                sub(/^[[:space:]]*-[[:space:]]+/, "", item)
                sub(/[[:space:]]*(#.*)?$/, "", item)
                gsub(/^["'"'"']|["'"'"']$/, "", item)
                if (item != "") print item
                next
            }
            if ($0 ~ /^[[:space:]]*(#.*)?$/) next     # comment or blank: still in the block
            match($0, /^[[:space:]]*/)
            if (RLENGTH <= allow_indent) { inallow = 0 }
        }
    ' "$1/spec.yaml" 2>/dev/null | sort -u
}

# dr_kit_allow_list <kit-dir>: the hosts the kit allows.
dr_kit_allow_list() { dr_kit_rule_list "$1" allow; }

# dr_kit_deny_list <kit-dir>: the hosts the kit denies.
dr_kit_deny_list() { dr_kit_rule_list "$1" deny; }

# dr_reach_managed <resource>: test whether a reach setting owns the rule.
#
# Match an IPv4 address on a port from DRAUGR_WSL_REACH or
# localhost:<port> for DRAUGR_WIN_REACH. A domain using those
# ports can belong to another rule. Kit rules are not editable
# and the caller filters them out before this test.
#
# dr-up restores these rules after recreation with the current
# address. Keep them out of committed kits.
dr_reach_managed() {
    local res=$1 port p
    port=${res##*:}
    case "$res" in
        localhost:[0-9]*)
            for p in ${DRAUGR_WIN_REACH:-}; do
                [ "$p" = "$port" ] && return 0
            done
            ;;
        [0-9]*.[0-9]*.[0-9]*.[0-9]*:[0-9]*)
            for p in ${DRAUGR_WSL_REACH:-}; do
                [ "$p" = "$port" ] && return 0
            done
            ;;
    esac
    return 1
}

# dr_policy_unadopted: print editable host rules missing from the kits.
#
# sbx removes these rules with the mound. dr-rm and dr-up use
# the list to warn the user. If the project has no kit, every
# editable host rule can be unadopted. Return 2 if the policy
# query cannot give an answer.
dr_policy_unadopted() { dr_policy_unadopted_for allow; }

# dr_policy_unadopted_deny: the same, for rules that close a host.
#
# Losing a deny is not the mirror of losing an allow: it reopens a host the
# operator decided never to reach, and nothing else in Draugr would say so.
dr_policy_unadopted_deny() { dr_policy_unadopted_for deny; }

# dr_policy_unadopted_for <allow|deny>: the shared body of the two above.
dr_policy_unadopted_for() {
    local want=$1 kit have host adhoc
    # Check every kit. A host in any kit survives recreation.
    # Keep the loop working when no kit resolves. Under set -e,
    # an unchecked assignment could stop before listing any hosts.
    have=
    while IFS= read -r kit; do
        [ -d "$kit" ] || continue
        have="$have
$(dr_kit_rule_list "$kit" "$want")"
    done < <(dr_kit_refs)
    # Capture the rule list before the loop so a failure remains
    # visible. A process substitution would present a failed query
    # as a list with no hosts. If kit lookup fails, still report
    # the editable host rules.
    adhoc=$(dr_policy_rules "$want") || return 2
    while IFS= read -r host; do
        [ -n "$host" ] || continue
        # Skip dr-reach rules because Draugr restores them from
        # configuration. Every reach rule is an allow, so this never applies
        # to a deny, and running it there would be a test that cannot fire.
        if [ "$want" = allow ] && dr_reach_managed "$host"; then continue; fi
        printf '%s
' "$have" | grep -qxF "$host" || printf '%s
' "$host"
    done <<< "$adhoc"
    return 0
}

# ---------------------------------------------------------------------------
# Values that are fixed at creation
#
# sbx sets the image, agent, memory limit, ports, and mounts
# when it creates a sandbox. If dr-up reuses the mound, it
# does not apply changed values. Record the values at creation
# and report later differences so the user can see why a new
# mount or other setting did not take effect.
# ---------------------------------------------------------------------------

# dr_create_facts: print settings fixed at creation, one KEY=value per line.
#
# DRAUGR_SANDBOX selects a different mound. DRAUGR_KIT has
# its own record for kit changes.
#
# Record the automatic Codex mount separately. DRAUGR_MOUNTS lists only
# configured mounts.
dr_create_facts() {
    local k
    for k in DRAUGR_AGENT DRAUGR_CLONE DRAUGR_TEMPLATE DRAUGR_MEMORY DRAUGR_CPUS \
             DRAUGR_WIN_PUBLISH DRAUGR_MOUNTS
    do
        printf '%s=%s\n' "$k" "${!k}"
    done
    printf 'codex-plugin-library=%s\n' "$(dr_codex_auto_mount || true)"
}

# Keep this file beside the kit stamp. Both describe the local
# checkout, so dr-init adds them to .gitignore.
dr_create_stamp() {
    printf '%s/.draugr/create.applied' "$DR_REPO"
}

# dr_checkout_ignores: print the .gitignore rules for this checkout.
#
# Use one list for dr-init and create-add-all so both ignore
# the stamps. Callers match each rule literally with grep -qxF.
# A later dr-init adds rules that older versions missed.
# Changing the spelling of a rule adds a line.
dr_checkout_ignores() {
    printf '%s\n' \
        '.draugr.local.conf' \
        '.draugr/kit.applied' \
        '.draugr/create.applied' \
        '.draugr/tmp/' \
        'appsandbox.log'
}

# dr_stamps_warn_untracked: report stamps that Git lists as untracked.
#
# Older projects can lack ignore rules for .draugr/create.applied
# or .draugr/kit.applied. The untracked file can then block
# dr-go under DRAUGR_REQUIRE_CLEAN. Check for "??" in Git status.
# A tracked stamp is a different case. Leave changes to
# .gitignore to dr-init.
dr_stamps_warn_untracked() {
    local f missing=()
    for f in "$(dr_create_stamp)" "$(dr_kit_stamp)"; do
        [ -f "$f" ] || continue
        case "$(git -C "$DR_REPO" status --porcelain -- "$f" 2>/dev/null)" in
            '??'*) missing+=("${f#"$DR_REPO"/}") ;;
        esac
    done
    [ ${#missing[@]} -gt 0 ] || return 0
    dr_warn "Git lists these local stamps as untracked: ${missing[*]}"
    dr_warn "  Untracked stamps can block dr-go. Run dr-init to add their ignore rules."
}

# dr_create_drift: list settings that differ from the build values.
#
# If the stamp or a key is missing, the previous value is
# unknown. Report only changes that the stamp can establish.
dr_create_drift() {
    local stamp k
    stamp=$(dr_create_stamp)
    [ -f "$stamp" ] || return 0
    # Compare the full line to include values that dr_create_facts computes.
    local v
    while IFS='=' read -r k v; do
        grep -q "^$k=" "$stamp" || continue
        grep -qxF "$k=$v" "$stamp" || printf '%s\n' "$k"
    done < <(dr_create_facts)
    return 0
}

# ---------------------------------------------------------------------------
# The shared skills store
#
# Tests on older sbx versions found a writable shared skills
# mount at /home/agent/.claude/skills. Files there survived
# sbx rm and could give instructions to a later agent.
# ---------------------------------------------------------------------------

# dr_skills_dir: locate the store relative to the sbx installation.
# sbx.exe is at <root>/bin/sbx.exe and the store is under
# <root>/sandboxes/state/. Print the path even before it
# exists. Return 1 if sbx cannot be found.
dr_skills_dir() {
    local sbx_exe
    sbx_exe=$(dr_find_sbx) || return 1
    printf '%s/sandboxes/state/agent-skills' "$(dirname "$(dirname "$sbx_exe")")"
}

# Limit the total size of the skill files before base64 encoding.
# The four Draugr skills took about 24 KB in a test.
DR_SKILLS_MAX=${DR_SKILLS_MAX:-262144}

# dr_skills_attach_script <directory under HOME> prints commands to copy
# bundled skills into the mound. Use it when sbx does not mount the shared
# store. In tests, mounting the same path manually failed with this message.
#   overlaps Sandboxes configuration, data, state or credentials;
#   choose a narrower host source or explicitly enable mounts.allowSensitiveState
# Do not enable mounts.allowSensitiveState. It can expose sbx credentials
# through other mounts.
# Copy only share/skills. Other agents can write to the shared store.
# Copying that store directly bypasses review with dr-scan.
dr_skills_attach_script() {
    local rel=${1#/} dir name total=0 size names='' b64 sum
    dir=$DRAUGR_SHARE/skills
    [ -d "$dir" ] || return 0

    # Measure all skills together because they share one command line.
    for name in "$dir"/*/; do
        [ -f "${name}SKILL.md" ] || continue
        size=$(wc -c < "${name}SKILL.md") || return 1
        total=$((total + size))
    done
    [ "$total" -gt 0 ] || return 0
    if [ "$total" -gt "$DR_SKILLS_MAX" ]; then
        dr_error "the skills in $dir total $total bytes. Draugr sends them as command arguments."
        printf '  %sReduce the total size to %s bytes or less.%s\n' \
            "$_DR_DIM" "$DR_SKILLS_MAX" "$_DR_OFF" >&2
        return 1
    fi

    _dr_skill_helpers "$rel"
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

# Define the helpers once. Remove only directories with the Draugr marker.
# Hermes includes 12 categories of skills in the same directory.
# Leave $HOME for the shell in the mound to expand.
_dr_skill_helpers() {
    # shellcheck disable=SC2016  # $HOME is for the mound to expand, not us
    printf '_dr_skill_dir="$HOME/%s"\n' "$1"
    cat <<'SH'
_dr_skill() {
    _n=$1; _s=$2; _b=$3; _d="$_dr_skill_dir/$_n"
    # Reject links that can redirect writes outside the skills directory.
    if [ -L "$_d" ] || [ -L "$_d/SKILL.md" ] || [ -L "$_d/.draugr-skill" ]; then
        printf '%s\n' "draugr: skipped the skill $_n because $_d is a link or contains one" >&2
        return 0
    fi
    if [ -f "$_d/.draugr-skill" ] && [ "$(cat "$_d/.draugr-skill")" = "$_s" ]; then return 0; fi
    if [ -e "$_d" ] && [ ! -d "$_d" ]; then
        printf '%s\n' "draugr: skipped the skill $_n because $_d is not a directory" >&2
        return 0
    fi
    # Preserve an existing SKILL.md without a Draugr marker. Replacing a
    # skill from the user or agent changes the instructions the agent
    # follows.
    if [ ! -f "$_d/.draugr-skill" ] && [ -e "$_d/SKILL.md" ]; then
        printf '%s\n' "draugr: skipped the skill $_n. Another skill has the same name." >&2
        printf '%s\n' "draugr: the existing skill is in $_d" >&2
        printf '%s\n' "draugr: rename one of the skills and attach again." >&2
        return 0
    fi
    mkdir -p "$_d" || { printf '%s\n' "draugr: could not make $_d" >&2; return 0; }
    if ! printf %s "$_b" | base64 -d > "$_d/SKILL.md"; then
        printf '%s\n' "draugr: could not write the Draugr skill $_n" >&2
        return 0
    fi
    printf '%s\n' "$_s" > "$_d/.draugr-skill"
}
_dr_skill_sweep() {
    for _d in "$_dr_skill_dir"/*/; do
        _p=${_d%/}
        # Strip the trailing slash before testing for a link. Never pass a
        # link to rm -rf.
        [ ! -L "$_p" ] || continue
        [ -f "$_p/.draugr-skill" ] || continue
        [ ! -L "$_p/.draugr-skill" ] || continue
        _n=${_p##*/}
        case " $1 " in *" $_n "*) continue ;; esac
        rm -rf "$_p"
    done
}
SH
}

# dr_plugin_skills <plugin store>: list skills from installed plugins.
#
# Print one "<skill> <plugin>@<marketplace> <version>" line
# per skill. dr-plugin and dr-skills use the same list.
#
# Skills live under skills/<name>/SKILL.md. The plugin
# manifest does not list them. Use the front matter name:
# field first because it can differ from the directory name.
# Read only that scalar. A multiline description needs a
# different parser. Sort the results for stable output.
dr_plugin_skills() {
    # dr-skills reads only the machine configuration, so it requests both
    # agents.
    if [ "${2:-${DRAUGR_AGENT:-claude}}" = codex ]; then dr_codex_plugin_skills "$1"; return; fi
    local seed=$1/seed
    [ -f "$seed/installed_plugins.json" ] || return 0
    {
        local id ver plug mkt dir name
        while read -r id ver; do
            # Require the version before constructing the cache path.
            # Keep the tests separate so an error in the first branch
            # cannot choose the fallback.
            [ -n "$id" ] || continue
            [ -n "$ver" ] || continue
            plug=${id%@*}; mkt=${id#*@}
            for dir in "$seed/cache/$mkt/$plug/$ver"/skills/*/; do
                [ -f "${dir}SKILL.md" ] || continue
                name=$(sed -n 's/^name:[[:space:]]*//p' "${dir}SKILL.md" | head -1)
                # A skill without a name still loads. Use the directory name.
                [ -n "$name" ] || { name=${dir%/}; name=${name##*/}; }
                printf '%s %s %s\n' "$name" "$id" "$ver"
            done
        done < <(jq -r '.plugins // {} | to_entries[] | "\(.key) \(.value[0].version // "")"' \
                     "$seed/installed_plugins.json" 2>/dev/null)
    } | sort
}

# ---------------------------------------------------------------------------
# Path keys, and the memory store
#
# Claude Code uses the absolute project path as a directory
# key. The same repository has a different key on each side.
#
#   Windows   C:\Code\Draugr       c--Code-Draugr
#   WSL       /mnt/c/Code/Draugr   -mnt-c-Code-Draugr
#   Mound     /c/Code/Draugr       -c-Code-Draugr
#
# Draugr uses the Windows key in its store. The Claude Code
# adapter changes the name when a transfer crosses sides.
# ---------------------------------------------------------------------------

# Read the receipt for published Codex packages as data.
# Use its entries to locate Codex skills.
dr_codex_plugin_skills() {
    local seed=$1/codex/seed row id name m ver dir skill
    [ -f "$seed/library.json" ] || return 0
    while IFS= read -r row; do
        read -r id name m ver <<< "$row"
        # Check each path component before joining them. One invalid
        # registry entry must not hide the rest of the list.
        dr_simple_name "$name" || continue
        dr_simple_name "$m" || continue
        dr_simple_name "$ver" || continue
        for dir in "$seed/marketplaces/$m/packages/$name/$ver"/skills/*/; do
            [ -f "${dir}SKILL.md" ] || continue
            skill=$(sed -n 's/^name:[[:space:]]*//p' "${dir}SKILL.md" | head -1)
            [ -n "$skill" ] || { skill=${dir%/}; skill=${skill##*/}; }
            printf '%s %s %s\n' "$skill" "$id" "$ver"
        done
    done < <(jq -r '.plugins[] | [.id,.name,.marketplace,.version] | @tsv' "$seed/library.json")
}

# --- Automatic installation of Codex plugins ---
#
# Claude Code reads its library when a session starts. Codex needs a kit to
# install plugins from a mounted library before launch.
#
# Project values for DRAUGR_MOUNTS and DRAUGR_KIT replace values from earlier
# files. Keep the automatic mount and kit separate so a project can add its
# own mounts and kits without losing the library.
#
# Set DRAUGR_PLUGIN_AUTO=false to skip automatic installation for a project or
# the whole host.

# dr_plugin_library_root <agent> locates a shared library for any project.
# Use this to name a library in a message. dr_plugin_mount_conflict does
# the write protection. dr_codex_library_dir and dr_hermes_library_dir
# decide whether to install plugins.
dr_plugin_library_root() {
    local root
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    root=${DRAUGR_PLUGIN_STORE%/}/$1
    [ -d "$root" ] || return 1
    printf '%s' "$root"
}

# dr_plugin_mount_conflict reports the first mount that can give the mound
# write access to the shared plugin store. Return 1 if none conflict.
# Protect the entire store. Earlier rules for $DRAUGR_PLUGIN_STORE/<agent>
# missed the shared Claude and Antigravity packages in
# $DRAUGR_PLUGIN_STORE/seed. This rule also covers builds, staging
# directories and the previous release.
# A project can write through a mount even when it installs nothing. Ignore
# the current agent and DRAUGR_PLUGIN_AUTO. Include the store before it
# exists because a mount can reach it once dr-plugin creates it.
# Require :ro for the store, its parents and its subdirectories. Without a
# suffix, sbx chooses the mode. Treat unknown modes as writable.
dr_plugin_mount_conflict() {
    local root item path mode
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    root=${DRAUGR_PLUGIN_STORE%/}
    [ -n "$root" ] || return 1
    for item in ${DRAUGR_MOUNTS:-}; do
        mode=
        case "$item" in
            *:ro) mode=ro; path=${item%:ro} ;;
            *:rw) mode=rw; path=${item%:rw} ;;
            *)    path=$item ;;
        esac
        path=${path%/}
        [ -n "$path" ] || continue
        [ "$mode" != ro ] || continue
        # Compare the paths as text first. An exact match works even when
        # dr_path_contained cannot resolve a missing directory.
        if [ "$path" = "$root" ] \
            || dr_path_contained "$path" "$root" \
            || dr_path_contained "$root" "$path"; then
            printf '%s' "$item"
            return 0
        fi
    done
    return 1
}

# dr_codex_library_dir prints the Codex store root. Return 1 unless this
# project uses Codex, automatic installation is on and the receipt lists an
# enabled plugin. Use dr_codex_mount_dir for the published files.
dr_codex_library_dir() {
    local root
    [ "${DRAUGR_AGENT:-claude}" = codex ] || return 1
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 1
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    root=${DRAUGR_PLUGIN_STORE%/}/codex
    [ -f "$root/seed/library.json" ] || return 1
    # An empty or all-disabled library mounts nothing and installs nothing.
    [ -n "$(dr_codex_enabled_rows "$root")" ] || return 1
    printf '%s' "$root"
}

# dr_codex_mount_dir prints the directory for the automatic mount. Exclude the
# build workspace (.build), unverified packages (.stage) and previous
# publication (seed.old).
#
# dr-plugin replaces seed by renaming a directory. The running mound keeps its
# original mount and cached packages. dr-up reports changes to the kit and
# suggests dr-up --recreate.
dr_codex_mount_dir() {
    local root
    root=$(dr_codex_library_dir) || return 1
    printf '%s/seed' "$root"
}

# dr_codex_enabled_rows <library root> prints one row per enabled plugin in
# the order <marketplace> <id> <name> <version>. Sort the rows to keep the
# generated kit stable.
dr_codex_enabled_rows() {
    jq -r '.plugins[] | select(.enabled) | [.marketplace, .id, .name, .version] | @tsv' \
        "$1/seed/library.json" 2>/dev/null | sort
}

# dr_codex_library_digest <library root> identifies the enabled packages. The
# install commands use only the marketplace and plugin ID. An update can leave
# both unchanged. Hash the enabled entries and package contents so dr-up
# detects updates even when the version stays the same.
dr_codex_library_digest() {
    local root=$1 mkt id name ver dir
    {
        dr_codex_enabled_rows "$root"
        while IFS=$'\t' read -r mkt id name ver; do
            if [ -z "$mkt" ] || [ -z "$id" ]; then continue; fi
            # Reject invalid names before building a path.
            dr_simple_name "$mkt" || continue
            dr_simple_name "$name" || continue
            dr_simple_name "$ver" || continue
            dir="$root/seed/marketplaces/$mkt/packages/$name/$ver"
            printf '%s %s\n' "$(dr_dir_hash "$dir")" "$id"
        done < <(dr_codex_enabled_rows "$root")
    } | sha256sum | cut -d' ' -f1
}

# dr_codex_auto_mount prints the read-only mount for published files. If a
# read-only mount already covers that path, return 1 without output.
# dr_plugin_mount_conflict reports writable mounts separately. Changing the
# automatic mount alone cannot remove write access.
dr_codex_auto_mount() {
    local dir item path
    dir=$(dr_codex_mount_dir) || return 1
    for item in ${DRAUGR_MOUNTS:-}; do
        case "$item" in *:ro) path=${item%:ro} ;; *) continue ;; esac
        path=${path%/}
        [ -n "$path" ] || continue
        [ "$path" != "$dir" ] || return 1
        dr_path_contained "$path" "$dir" && return 1
    done
    printf '%s:ro' "$dir"
}

# Hermes plugin library
#
# Hermes reads plugins only from ~/.hermes/plugins. dr_agent_plugin_attach
# copies enabled plugins there from the read-only library mount. The
# published image lacks a working plugin manager, so Draugr generates no
# install kit. See lib/plugins/hermes.sh.

# dr_hermes_library_dir prints the Hermes store root. Return 1 unless this
# project runs hermes-local, automatic installation is on, and the library
# holds at least one enabled plugin.
dr_hermes_library_dir() {
    local root
    [ "${DRAUGR_AGENT:-claude}" = hermes-local ] || return 1
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 1
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    root=${DRAUGR_PLUGIN_STORE%/}/hermes
    [ -f "$root/seed/library.json" ] || return 1
    [ -n "$(dr_hermes_enabled_rows "$root")" ] || return 1
    printf '%s' "$root"
}

# dr_hermes_mount_dir prints the directory for the automatic mount. Exclude
# the build workspace, the staging tree and the previous publication.
dr_hermes_mount_dir() {
    local root
    root=$(dr_hermes_library_dir) || return 1
    printf '%s/seed' "$root"
}

# dr_hermes_enabled_rows <library root> prints sorted <name> <sha> pairs for
# enabled plugins. Sorting keeps the output stable.
dr_hermes_enabled_rows() {
    jq -r '.plugins[] | select(.enabled) | [.name, .sha] | @tsv' \
        "$1/seed/library.json" 2>/dev/null | sort
}

# dr_hermes_auto_mount prints the read-only mount for the published library.
# If a read-only mount already covers it, return 1 without output.
# dr_plugin_mount_conflict reports writable mounts separately.
dr_hermes_auto_mount() {
    local dir item path
    dir=$(dr_hermes_mount_dir) || return 1
    for item in ${DRAUGR_MOUNTS:-}; do
        case "$item" in *:ro) path=${item%:ro} ;; *) continue ;; esac
        path=${path%/}
        [ -n "$path" ] || continue
        [ "$path" != "$dir" ] || return 1
        dr_path_contained "$path" "$dir" && return 1
    done
    printf '%s:ro' "$dir"
}


# ---------------------------------------------------------------------------
# The Antigravity plugin library
#
# agy plugin install converts Claude Code packages in
# $DRAUGR_PLUGIN_STORE/seed. dr_antigravity_mount_dir returns this
# directory. $DRAUGR_PLUGIN_STORE/antigravity/library.json stores only the
# choices for Antigravity. Reusing the packages avoids another download and
# the sign-in that marketplace installs require.
# In tests, agy installed all five packages from a read-only mount. It
# reported source=claude-code for four and source=gemini-cli for the package
# with gemini-extension.json. Each registered name matched the package
# manifest.
# ---------------------------------------------------------------------------

# dr_claude_seed_dir prints the path to the published Claude packages.
# Return 1 if the store lacks a Claude library.
dr_claude_seed_dir() {
    local dir
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    dir=${DRAUGR_PLUGIN_STORE%/}/seed
    [ -f "$dir/installed_plugins.json" ] || return 1
    printf '%s' "$dir"
}

# dr_claude_library_rows prints <id> <version> <commit> <path> for each
# plugin. Build the path relative to the seed directory from the ID and
# version. This works on both the host and the mound. The recorded
# installPath points inside the build mound.
dr_claude_library_rows() {
    local dir
    dir=$(dr_claude_seed_dir) || return 1
    jq -r '.plugins // {} | to_entries[] |
           (.key | split("@")) as $parts |
           (.value[0] // {}) as $entry |
           ($entry.version // "unknown") as $version |
           [.key, $version, ($entry.gitCommitSha // "unknown"),
            ("cache/" + $parts[1] + "/" + $parts[0] + "/" + $version)] | @tsv' \
        "$dir/installed_plugins.json" 2>/dev/null | sort
}

# dr_antigravity_enabled_rows <library root> prints sorted <name> <version>
# <commit> <path> rows for enabled plugins. dr-plugin saves the name for agy
# when you enable the plugin.
dr_antigravity_enabled_rows() {
    jq -r '.plugins[]? | select(.enabled) |
           [.name, .version, .sha, .path] | @tsv' \
        "$1/library.json" 2>/dev/null | sort
}

# dr_antigravity_library_dir prints the Antigravity store root. Return 1
# unless this project runs antigravity, automatic installation is on, and
# the library holds at least one enabled plugin.
dr_antigravity_library_dir() {
    local root
    [ "${DRAUGR_AGENT:-claude}" = antigravity ] || return 1
    dr_is_true "${DRAUGR_PLUGIN_AUTO:-}" || return 1
    [ -n "${DRAUGR_PLUGIN_STORE:-}" ] || return 1
    root=${DRAUGR_PLUGIN_STORE%/}/antigravity
    [ -f "$root/library.json" ] || return 1
    [ -n "$(dr_antigravity_enabled_rows "$root")" ] || return 1
    printf '%s' "$root"
}

# dr_antigravity_mount_dir prints the directory for the automatic mount.
# This is the Claude library, because that is where the packages are.
dr_antigravity_mount_dir() {
    dr_antigravity_library_dir >/dev/null || return 1
    dr_claude_seed_dir
}

# dr_antigravity_auto_mount prints the read-only mount for the packages.
# Return 1 with no output when a read-only mount already covers them.
dr_antigravity_auto_mount() {
    local dir item path
    dir=$(dr_antigravity_mount_dir) || return 1
    for item in ${DRAUGR_MOUNTS:-}; do
        case "$item" in *:ro) path=${item%:ro} ;; *) continue ;; esac
        path=${path%/}
        [ -n "$path" ] || continue
        [ "$path" != "$dir" ] || return 1
        dr_path_contained "$path" "$dir" && return 1
    done
    printf '%s:ro' "$dir"
}

# dr_codex_kit_dir prints the path for the generated kit. Keep it separate
# from the kits that users edit.
#
# Include a digest of the library path so projects with different libraries
# cannot overwrite each other's kits. Previously, even dr-up --print in a
# Claude project deleted the shared kit.
#
# sbx identifies v3 kits by directory. The codex-plugins-* name keeps this kit
# separate from the starter kit in .draugr/kit.
dr_codex_kit_dir() {
    local root key
    root=$(dr_codex_library_dir) || root=${DRAUGR_PLUGIN_STORE%/}/codex
    key=$(printf '%s' "$root" | sha256sum | cut -c1-16)
    printf '%s/generated-kits/codex-plugins-%s' "$DR_CONFIG_USER" "$key"
}

# dr_codex_kit_spec <library root> prints one install command per marketplace.
# Register each marketplace once before adding its plugins.
dr_codex_kit_spec() {
    local root=$1 mkt id name ver last='' cmd='' mount
    printf '# syntax=docker/sandbox-kit:3\nschemaVersion: "3"\nkind: mixin\n'
    printf '# Draugr generates this kit from the Codex plugin library.\n'
    printf '# Edits are lost. Set DRAUGR_PLUGIN_AUTO=false to stop using it.\n'
    # The digest is what makes a plugin update a change to this file.
    printf '# library: %s\n' "$root"
    printf '# library digest: %s\n' "$(dr_codex_library_digest "$root")"
    printf 'capabilities:\n  - type: com.docker.sandbox/lifecycle@1\n    config:\n      install:\n'
    while IFS=$'\t' read -r mkt id name ver; do
        if [ -z "$mkt" ] || [ -z "$id" ]; then continue; fi
        if [ "$mkt" != "$last" ]; then
            if [ -n "$cmd" ]; then
                printf '        - command: %s\n          user: "1000"\n' "$(jq -Rn --arg v "$cmd" '$v')"
                printf '          description: Install the enabled Codex plugins of %s\n' "$last"
            fi
            mount=$(dr_path_mound "$root/seed/marketplaces/$mkt") || return 1
            cmd="env HOME=/home/agent codex plugin marketplace add $(dr_shquote "$mount")"
            last=$mkt
        fi
        cmd+=" && env HOME=/home/agent codex plugin add $(dr_shquote "$id")"
    done < <(dr_codex_enabled_rows "$root")
    [ -n "$cmd" ] || return 1
    printf '        - command: %s\n          user: "1000"\n' "$(jq -Rn --arg v "$cmd" '$v')"
    printf '          description: Install the enabled Codex plugins of %s\n' "$last"
}

# dr_codex_kit_sync writes the kit only if its contents change. This preserves
# the timestamp and hash for unchanged kits. Rename a temporary file in the
# same directory so readers always see a complete file.
#
# Keep unused kits because other projects can still use them. If automatic
# installation is off, dr_codex_kit_ref returns 1.
#
# If the write fails, warn and return 1. The caller decides whether to stop.
dr_codex_kit_sync() {
    local root dir spec tmp
    root=$(dr_codex_library_dir) || return 0
    dir=$(dr_codex_kit_dir)
    spec=$(dr_codex_kit_spec "$root") || {
        dr_warn "could not build the Codex plugin kit from $root/seed/library.json"
        return 1
    }
    if [ -f "$dir/spec.yaml" ] && [ "$spec" = "$(cat "$dir/spec.yaml")" ]; then
        return 0
    fi
    mkdir -p "$dir" || { dr_warn "could not create $dir"; return 1; }
    tmp="$dir/.spec.yaml.next"
    printf '%s\n' "$spec" > "$tmp" || { dr_warn "could not write $tmp"; return 1; }
    mv -f "$tmp" "$dir/spec.yaml" || { dr_warn "could not publish $dir/spec.yaml"; return 1; }
    dr_debug "wrote the generated Codex plugin kit at $dir/spec.yaml"
}

# dr_codex_kit_ref prints the path if the kit exists and applies. dr_kit_refs
# adds it to the shared list.
dr_codex_kit_ref() {
    local dir
    dr_codex_library_dir >/dev/null || return 1
    dir=$(dr_codex_kit_dir)
    [ -f "$dir/spec.yaml" ] || return 1
    printf '%s' "$dir"
}

# dr_codex_recorded_library prints the automatic mount from the build record.
# An empty value means no automatic mount. If the record or field is missing,
# return 1 because the mount is unknown.
dr_codex_recorded_library() {
    local stamp line
    stamp=$(dr_create_stamp)
    [ -f "$stamp" ] || return 1
    # The record can be present and empty, which is its own answer.
    grep -q '^codex-plugin-library=' "$stamp" || return 1
    line=$(sed -n 's/^codex-plugin-library=//p' "$stamp" | head -1)
    printf '%s' "$line"
}

# dr_codex_mound_library_state <sandbox> <mount dir> reports readonly,
# writable, absent or unknown. Only creation adds the automatic mount. Before
# dr-kit apply installs plugins, ask sandboxd which mount the existing mound
# uses.
dr_codex_mound_library_state() {
    local name=$1 dir=$2 win out json state
    win=$(dr_path_win "$dir") || { printf 'unknown\n'; return 0; }
    out=$(dr_sbx inspect "$name" --json 2>/dev/null) || { printf 'unknown\n'; return 0; }
    json=$(dr_sbx_json "$out" 2>/dev/null) || { printf 'unknown\n'; return 0; }
    [ -n "$json" ] || { printf 'unknown\n'; return 0; }

    # Match the directory or a parent. Ignore case in Windows paths. Save
    # .host_path before calling startswith because jq receives a string inside
    # that expression.
    state=$(printf '%s' "$json" | jq -r --arg w "$win" '
        ($w | ascii_downcase) as $want
        | [ (.host_mounts // [])[]
            | select((.host_path // "") != "")
            | . as $m
            | ($m.host_path | ascii_downcase) as $hp
            | select($want == $hp or ($want | startswith($hp + "\\"))) ] as $mine
        | if ($mine | length) == 0 then "absent"
          elif ([ $mine[] | select(.read_only != true) ] | length) > 0 then "writable"
          else "readonly"
          end' 2>/dev/null) || { printf 'unknown\n'; return 0; }

    case "$state" in
        readonly|writable|absent) printf '%s\n' "$state" ;;
        *)                        printf 'unknown\n' ;;
    esac
}

# dr_mem_key <absolute-path>: make the key for a Claude Code project.
#
# Lowercase a Windows drive letter. Replace each "/", "\", and
# ":" with "-". Keep the other letters as given. The behavior
# for spaces and other punctuation is unverified. dr-mem
# checks the result against the mound. Keep the existing
# encoding so the command can find old stores.
dr_mem_key() {
    local p=$1
    # Change only the drive letter to lowercase. "Code" and "Draugr" keep their
    # capitals.
    case "$p" in
        [A-Za-z]:*) p="$(printf '%s' "${p:0:1}" | tr '[:upper:]' '[:lower:]')${p:1}" ;;
    esac
    # tr reads two backslashes in a single-quoted set as one
    # literal backslash.
    # shellcheck disable=SC1003
    printf '%s' "$p" | tr '/\\:' '---'
}

# The same repo, with the key for each side. Each function takes the WSL path,
# because each dr-* command already has that path in DR_REPO.
dr_mem_key_wsl()   { dr_mem_key "$1"; }
dr_mem_key_win()   { dr_mem_key "$(dr_path_win "$1")"; }
dr_mem_key_mound() { dr_mem_key "$(dr_path_mound "$1")"; }

# In the mound, the agent is uid 1000 with the home /home/agent. A test showed
# this: `sbx exec … id` reports uid=1000(agent) and $HOME=/home/agent.
# shellcheck disable=SC2034  # the agent modules read it, and the linter does
# not follow them from here. Each dr_agent_mem_dir uses it.
DR_MOUND_HOME=/home/agent

# Collect each set of memory files under one temporary path
# in the agent's .cache directory. This lets one sbx cp call
# copy the whole transfer. Check the directory after copying.
# shellcheck disable=SC2034  # dr-mem and the agent modules read it
DR_MOUND_STAGE="$DR_MOUND_HOME/.cache/draugr/mem"

# dr_mem_store_dir <repo>: print the part of DRAUGR_MEM_STORE for this project.
#
# Use its Windows key because the host's Claude Code uses the
# same name and the key has no leading hyphen. Keep a separate
# directory for each agent. Claude Code uses Markdown, and
# Codex uses Markdown and SQLite.
dr_mem_store_dir() {
    printf '%s/%s/%s' "${DRAUGR_MEM_STORE%/}" "$(dr_mem_key_win "$1")" \
        "${DRAUGR_AGENT:-claude}"
}

# dr_mem_store_migrate <repo>: move a pre-0.2.0 memory store.
#
# Only Claude Code wrote the old layout. Move it under
# claude/ even if the user now runs another agent. Report the
# move so the user can find the data.
dr_mem_store_migrate() {
    local old new entry
    old="${DRAUGR_MEM_STORE%/}/$(dr_mem_key_win "$1")"
    new="$old/claude"

    # Migrate a top-level memory/ directory if claude/ is absent.
    [ -d "$old/memory" ] || return 0
    [ -d "$new" ] && return 0

    # Move the backup and export marker with the memory.
    # dr-mem import uses that marker to recognize its own export.
    mkdir -p "$new"
    for entry in memory memory.previous .draugr-export; do
        if [ -e "$old/$entry" ]; then mv "$old/$entry" "$new/$entry"; fi
    done
    dr_info "Moved the older memory files in $old into its claude/ directory."
    return 0
}

# ---------------------------------------------------------------------------
# Commands in the mound
#
# sh -c 'script' sh ARG passes ARG as $1. Give paths to the
# script as arguments so the shell cannot read parts of a
# path as code. Agent modules use these helpers to inspect
# the mound and handle memory files.
# ---------------------------------------------------------------------------

# Suppress sbx messages for probes and lists whose caller handles failure.
dr_mound_sh() {
    local script=$1; shift
    dr_sbx exec "$DRAUGR_SANDBOX" -- sh -c "$script" sh "$@" 2>/dev/null
}

# Keep sbx messages for operations that can change files.
dr_mound_run() {
    local script=$1; shift
    dr_sbx exec "$DRAUGR_SANDBOX" -- sh -c "$script" sh "$@"
}

# ---------------------------------------------------------------------------
# Transfer a sign-in when dr-up --recreate replaces the home directory
#
# sbx supplies the credentials it manages each time it creates a mound.
# These functions transfer sign-in files for other agents.
# Read the archive from standard output into one shell variable. Send it
# through standard input to the new mound. Never save it to the host disk,
# log it or pass it as an argument. With DRAUGR_DEBUG set, dr_sbx prints
# every argument through dr_debug.
# Treat the old mound as untrusted. The new mound limits the archive size
# and accepts only regular files with names from the agent module. If the
# archive fails these tests, the user must sign in again.
# A typical sign-in uses a few kilobytes. DR_CRED_CARRY_MAX limits data from
# an untrusted source, so keep it constant.
declare -gr DR_CRED_CARRY_MAX=1048576

# Print a base64 archive of the sign-in files or return 1. If the agent
# lists no files or the user never signed in, continue the rebuild without a
# transfer.
dr_cred_carry_read() {
    local raw out
    local -a files=()
    raw=$(dr_agent_cred_files) || return 1
    [ -n "$raw" ] || return 1
    mapfile -t files <<< "$raw"
    [ ${#files[@]} -gt 0 ] || return 1

    # tar -T reads one path per line, so spaces stay in the name. Include
    # only existing files. If none exist, return 1. An archive preserves the
    # empty marker that Antigravity needs. See dr_agent_cred_files in
    # lib/agents/antigravity.sh.
    # Keep $HOME and $f in single quotes so the shell in the mound expands
    # them. See dr_mound_sh.
    # shellcheck disable=SC2016
    out=$(dr_mound_sh '
        cd "$HOME" || exit 1
        list=
        for f in "$@"; do
            [ -e "$f" ] || continue
            list=$list$f"
"
        done
        [ -n "$list" ] || exit 1
        printf "%s" "$list" | tar -cf - -T - | base64 -w0
    ' "${files[@]}") || return 1

    # sbx can write a line of its own on stdout, such as a note that it
    # started the mound first. Keep the one line that is entirely base64.
    out=$(printf '%s\n' "$out" | tr -d '\r' | grep -xE '[A-Za-z0-9+/=]+' | tail -n 1)
    [ -n "$out" ] || return 1

    # Reject oversized archives before sending them to the new mound. Base64
    # uses four characters per three bytes. The receiver also measures the
    # decoded archive.
    if [ ${#out} -gt $(( DR_CRED_CARRY_MAX * 4 / 3 + 4 )) ]; then
        dr_warn "the $DRAUGR_AGENT sign-in archive exceeds the $DR_CRED_CARRY_MAX byte limit. Sign in again in the new mound."
        return 1
    fi
    printf '%s' "$out"
}

# Read the archive from standard input. Limit the encoded input and reject a
# decoded archive over the limit. Compare every name with the list from the
# agent module.
# Extract only the listed files into a temporary directory. Reject links and
# directories before writing files in the home directory. Use umask 077 for
# new files so the sender cannot grant other users access.
dr_cred_carry_write() {
    local raw
    local -a files=()
    raw=$(dr_agent_cred_files) || return 1
    [ -n "$raw" ] || return 1
    mapfile -t files <<< "$raw"
    [ ${#files[@]} -gt 0 ] || return 1

    # $HOME, $1 and $work belong to the mound shell, not this one.
    # shellcheck disable=SC2016
    dr_mound_run '
        cd "$HOME" || exit 1
        umask 077
        max=$1; shift
        [ "$#" -gt 0 ] || exit 1

        work=$(mktemp -d) || exit 1
        trap "rm -rf \"$work\"" EXIT INT TERM

        # Allow enough input to detect an archive that exceeds the decoded
        # size limit.
        head -c "$(( max * 4 / 3 + 8 ))" | base64 -d > "$work/blob" 2>/dev/null
        size=$(wc -c < "$work/blob") || exit 1
        [ "$size" -gt 0 ] || exit 1
        [ "$size" -le "$max" ] || exit 1

        # Require an exact match for each name. This rejects absolute paths,
        # parent directory references and extra files.
        tar -tf "$work/blob" > "$work/names" 2>/dev/null || exit 1
        [ -s "$work/names" ] || exit 1
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            ok=0
            for want in "$@"; do
                if [ "$name" = "$want" ]; then ok=1; break; fi
            done
            [ "$ok" = 1 ] || exit 1
        done < "$work/names"

        # Extract only the names from the list into an empty directory.
        # Reject links and directories before writing to the home directory.
        # The sender includes only existing files. If we ask tar for an
        # absent file, the entire transfer fails.
        mkdir -p "$work/tree" || exit 1
        tar -xf "$work/blob" -C "$work/tree" -T "$work/names" || exit 1
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            [ ! -L "$work/tree/$name" ] || exit 1
            [ -f "$work/tree/$name" ] || exit 1
        done < "$work/names"

        # Reject links in every parent directory before writing the file.
        for want in "$@"; do
            [ -f "$work/tree/$want" ] || continue
            built=
            rest=$want
            while [ "$rest" != "${rest#*/}" ]; do
                part=${rest%%/*}
                rest=${rest#*/}
                [ -n "$part" ] || exit 1
                built=${built:+$built/}$part
                [ ! -L "$built" ] || exit 1
                mkdir -p "$built" || exit 1
                [ ! -L "$built" ] || exit 1
            done
            [ ! -L "$want" ] || exit 1
            # Copy only the contents. The local umask sets permissions on
            # new files.
            cat "$work/tree/$want" > "$want" || exit 1
        done
    ' "$DR_CRED_CARRY_MAX" "${files[@]}" >/dev/null 2>&1
}

# dr_stage: create a temporary directory that sbx.exe can access.
#
# sbx cp needs a Windows host path. In sbx 0.37.1, WSL paths
# under /home or /mnt/c failed because sbx looked for them
# on the current Windows drive. The memory store can live
# on WSL storage, so transfers first use a Windows drive.
#
# Set DR_STAGE to the WSL path and DR_STAGE_WIN to its
# Windows form. The caller must remove DR_STAGE with a trap.
# A later command removes old staging directories after a
# crash.
#
# Stage outside the repository. A writable mound can edit
# the checkout. An older staging path there used a
# predictable PID and could follow a link. Use a private
# host directory and let mktemp choose and create the path.
#
# dr_stage_root: print the parent of the staging directories.
# Use %LOCALAPPDATA%\Draugr on the host. A shared path such
# as C:\Temp lets another local account create a name there.
dr_stage_root() {
    if [ -n "${DRAUGR_STAGE_ROOT:-}" ]; then
        printf '%s' "${DRAUGR_STAGE_ROOT%/}"
        return 0
    fi

    local lad=''
    # Use LOCALAPPDATA from Git Bash. In WSL, ask Windows directly.
    if [ -n "${LOCALAPPDATA:-}" ]; then
        lad=$(dr_path_from_win "$LOCALAPPDATA") || lad=''
    elif command -v cmd.exe >/dev/null 2>&1; then
        lad=$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r\n')
        case "$lad" in
            ''|'%LOCALAPPDATA%') lad='' ;;
            *) lad=$(dr_path_from_win "$lad") || lad='' ;;
        esac
    fi
    [ -n "$lad" ] || return 1
    printf '%s/Draugr/stage' "$lad"
}

# Remove old staging directories after a crash. Limit cleanup
# to the directory names this helper creates.
_dr_stage_prune() {
    # Find directories older than one day. -type d skips links.
    find "$1" -maxdepth 1 -type d -name 'stage.*' -mmin +1440 \
        -exec rm -rf {} + 2>/dev/null || true
}

dr_stage() {
    # Require a host-owned staging root.
    local root
    root=$(dr_stage_root) || dr_die \
        "Draugr could not find a staging directory for this transfer." \
        "Windows did not report LOCALAPPDATA for the default %LOCALAPPDATA%\\Draugr\\stage." \
        "Set DRAUGR_STAGE_ROOT to a private directory on a Windows drive, outside the repository."
    dr_require_win_path "$root"

    mkdir -p "$root" 2>/dev/null || dr_die "could not create the staging root $root"

    # Check the two components that Draugr creates. If either is
    # a link, the staging path can point outside the intended root.
    local parent=${root%/*}
    if [ -L "$parent" ] || [ -L "$root" ]; then
        dr_die "The staging path goes through a link: $root" \
            "Draugr needs a directory it can use for untrusted files." \
            "Remove the link, or set DRAUGR_STAGE_ROOT to another private directory on a Windows drive."
    fi
    [ -d "$root" ] || dr_die "the staging root is not a directory: $root"

    # Create a fresh, random directory in one step with mktemp -d.
    DR_STAGE=$(mktemp -d "$root/stage.XXXXXXXX") || dr_die \
        "could not create a staging directory in $root"
    # shellcheck disable=SC2034  # the dr-* command that called this reads it
    DR_STAGE_WIN=$(dr_path_win "$DR_STAGE")

    _dr_stage_prune "$root"
}

# ---------------------------------------------------------------------------
# the shared receive path
# ---------------------------------------------------------------------------
#
# Data pulls, memory exports, and Codex plugin builds use
# different copy tools. They share these checks before the
# files reach the repository, memory store, or plugin library.
#
#   dr_stage                    create a temporary host directory
#   dr_incoming_validate_tree   reject links, special files, and unsafe names
#   dr_incoming_within_limits   check the file count and total size
#   dr_incoming_dest_ok         check where the files can go
#   dr_incoming_publish         replace the destination by rename
#
# Check the tree before measuring files or publishing them.
# A link or special file can make later checks describe the
# wrong content. See docs/SECURITY.md and docs/HACKING.md.

# dr_incoming_validate_tree <tree>: check the files in the staged tree.
#
# Check links before copying from a source mount, even if the
# mount is read-only and the directory itself is approved.
dr_incoming_validate_tree() {
    local path=$1 bad
    [ -d "$path" ] && [ ! -L "$path" ] || return 1
    bad=$(find "$path" \( -type l -o ! -type f -a ! -type d \) -print -quit) || return 1
    [ -z "$bad" ] || { dr_error "The incoming files include a link or a special file: $bad"; return 1; }
    # The escaped-name output of sha256sum cannot be compared by the line protocol.
    bad=$(find "$path" -name '*[[:cntrl:]\\]*' -print -quit) || return 1
    [ -z "$bad" ] || { dr_error "The incoming files include an unsafe file name."; return 1; }
}

# dr_size_bytes <value>: convert 4096, 64K, 512M, 8G, or 2T to bytes.
# A bare number is bytes. Refuse an invalid value so a typo
# cannot turn off a limit.
dr_size_bytes() {
    local v=$1 n unit mult=1
    [ -n "$v" ] || return 1
    n=${v%[KkMmGgTt]}
    unit=${v#"$n"}
    case "$n" in ''|*[!0-9]*) return 1 ;; esac
    case "$unit" in
        '')   mult=1 ;;
        [Kk]) mult=1024 ;;
        [Mm]) mult=$((1024 * 1024)) ;;
        [Gg]) mult=$((1024 * 1024 * 1024)) ;;
        [Tt]) mult=$((1024 * 1024 * 1024 * 1024)) ;;
        *)    return 1 ;;
    esac
    printf '%s' "$((n * mult))"
}

# dr_incoming_within_limits <tree>: check publish limits after staging.
#
# Run this after dr_incoming_validate_tree so plain files
# give the complete count and size. The transfer can already
# use space in the staging directory. These limits prevent a
# large tree from reaching its final destination. The caller's
# trap removes the temporary copy. If the check refuses the
# tree, report the setting that controls the limit.
dr_incoming_within_limits() {
    local tree=$1 maxf maxb files bytes
    maxf=${DRAUGR_INCOMING_MAX_FILES:-}
    maxb=''
    if [ -n "${DRAUGR_INCOMING_MAX_SIZE:-}" ]; then
        maxb=$(dr_size_bytes "$DRAUGR_INCOMING_MAX_SIZE") || {
            dr_error "DRAUGR_INCOMING_MAX_SIZE is not a size: $DRAUGR_INCOMING_MAX_SIZE"
            return 1
        }
    fi
    # If both limits are off, skip the file walk. Require a
    # numeric count so an invalid comparison cannot skip a limit.
    case "$maxf" in
        ''|0)      maxf='' ;;
        *[!0-9]*)  dr_error "DRAUGR_INCOMING_MAX_FILES is not a number: $maxf"; return 1 ;;
    esac
    case "$maxb" in ''|0) maxb='' ;; esac
    [ -n "$maxf" ] || [ -n "$maxb" ] || return 0

    # Count the files and sum their sizes in one walk.
    read -r files bytes < <(find "$tree" -type f -printf '%s\n' 2>/dev/null |
        awk '{ n++; b += $1 } END { printf "%d %d\n", n, b }')

    # Show the setting and the number of bytes used in the test.
    if [ -n "$maxf" ] && [ "$files" -gt "$maxf" ]; then
        dr_error "The transfer contains $files files. DRAUGR_INCOMING_MAX_FILES is $maxf."
        return 1
    fi
    if [ -n "$maxb" ] && [ "$bytes" -gt "$maxb" ]; then
        dr_error "The transfer contains $bytes bytes. DRAUGR_INCOMING_MAX_SIZE is $DRAUGR_INCOMING_MAX_SIZE ($maxb bytes)."
        return 1
    fi
    return 0
}

# dr_incoming_dest_ok <root> <dest>: check where a staged tree will go.
#
# dr_path_contained resolves paths and rejects destinations
# outside the allowed root. Require a real parent directory.
# If the destination exists, require a real directory there
# too, so a rename acts on the tree that the caller inspected.
#
# Pass the repository, project memory directory, or plugin
# library as the root for this transfer.
dr_incoming_dest_ok() {
    local root=$1 dest=$2 parent
    [ -n "$root" ] && [ -n "$dest" ] || return 1
    if [ ! -d "$root" ] || [ -L "$root" ]; then
        dr_error "The destination root must be a directory without a link: $root"
        return 1
    fi
    parent=${dest%/*}
    [ "$parent" != "$dest" ] || parent=.
    if [ ! -d "$parent" ] || [ -L "$parent" ]; then
        dr_error "The parent directory is missing or is a link: $parent"
        return 1
    fi
    if [ -e "$dest" ] && { [ -L "$dest" ] || [ ! -d "$dest" ]; }; then
        dr_error "The destination exists. It must be a directory without a link: $dest"
        return 1
    fi
    if ! dr_path_contained "$root" "$dest"; then
        dr_error "the destination is not inside $root: $dest"
        return 1
    fi
    return 0
}

# dr_incoming_dir_under <root> <relative dir>: make a directory under
# the root without following links.
#
# Inspect each component of the destination. mkdir -p and cp can
# follow links, including links created by a Git checkout.
# dr_data_path_safe tests the incoming name. This function protects
# the place where the files go.
#
# Test one component at a time. A resolved whole path shows where the
# chain ends. It does not show whether Draugr created a link on the way.
#
# dr-data pull has its own protection because rsync replaces a linked
# destination directory (measured with rsync 3.2.7; see the note in
# bin/dr-data, "What a destination test would have caught here").
dr_incoming_dir_under() {
    local root=$1 rel=${2:-} dir=$1 comp
    if [ ! -d "$root" ] || [ -L "$root" ]; then
        dr_error "The destination root must be a directory without a link: $root"
        return 1
    fi
    local -a comps=()
    IFS=/ read -ra comps <<< "$rel"
    for comp in "${comps[@]+"${comps[@]}"}"; do
        # An empty component is a `//` or a trailing slash, and names nothing.
        [ -n "$comp" ] || continue
        dir=$dir/$comp
        if [ -L "$dir" ]; then
            dr_error "the destination goes through a link: $dir"
            return 1
        fi
        if [ -e "$dir" ] && [ ! -d "$dir" ]; then
            dr_error "the destination is not a directory: $dir"
            return 1
        fi
        # Use mkdir after inspecting the parent components.
        # mkdir -p could follow a link.
        [ -d "$dir" ] || mkdir "$dir" 2>/dev/null || {
            dr_error "could not create $dir"
            return 1
        }
    done
    return 0
}

# dr_incoming_file_dest_ok <root> <dest>: test where one file will go.
# Require a real parent directory and a path inside <root>. Reject
# a link at the destination. The caller handles an existing file.
dr_incoming_file_dest_ok() {
    local root=$1 dest=$2 parent
    [ -n "$root" ] && [ -n "$dest" ] || return 1
    parent=${dest%/*}
    [ "$parent" != "$dest" ] || parent=.
    if [ ! -d "$parent" ] || [ -L "$parent" ]; then
        dr_error "The parent directory is missing or is a link: $parent"
        return 1
    fi
    if [ -L "$dest" ]; then
        dr_error "The destination is a link: $dest"
        return 1
    fi
    if [ -e "$dest" ] && [ ! -f "$dest" ]; then
        dr_error "The destination exists and is not a plain file: $dest"
        return 1
    fi
    if ! dr_path_contained "$root" "$dest"; then
        dr_error "the destination is not inside $root: $dest"
        return 1
    fi
    return 0
}

# dr_incoming_publish <staged> <dest> [<keep>]: replace a tree by rename.
#
# Check the destination before calling this function. The
# caller decides which directory can receive the files.
#
# If <keep> is set, move the previous tree there. The memory
# store uses memory.previous, and the plugin library uses
# seed.old. If <keep> is empty, the caller chooses to remove the
# previous tree. Within one filesystem, each rename is atomic.
dr_incoming_publish() {
    local staged=$1 dest=$2 keep=${3:-}
    if [ ! -d "$staged" ] || [ -L "$staged" ]; then
        dr_error "There is no staged tree to publish at $staged."
        return 1
    fi
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        if [ -n "$keep" ]; then
            rm -rf -- "$keep" || return 1
            mv -- "$dest" "$keep" || return 1
        else
            rm -rf -- "$dest" || return 1
        fi
    fi
    mv -- "$staged" "$dest" || return 1
    return 0
}

# ---------------------------------------------------------------------------
# reading an archive before trusting it
# ---------------------------------------------------------------------------

# dr_archive_members_ok <file>: report whether tar can extract the archive.
# Return 0 for permitted members, 1 for unsafe members, or 2 if tar
# cannot read the archive.
#
# Accept only regular files and directories with relative names. Read
# types from the first column of tar -tv and names from tar -t. Read
# each listing one line at a time so that it does not fill memory.
#
# A newline can split a name in the listing. After extraction,
# dr_incoming_validate_tree examines the names on the file system.
#
# Let awk read to the end. Closing the pipe early would give tar
# SIGPIPE and turn a refusal into a read failure.
#
# Set DR_ARCHIVE_MEMBERS and DR_ARCHIVE_BYTES from the member headers
# while listing them. dr_archive_within_budget uses those values before
# extraction. dr-archive info can report them without extracting.
DR_ARCHIVE_MEMBERS=0
DR_ARCHIVE_BYTES=0

dr_archive_members_ok() {
    local file=$1 pass bad
    [ -f "$file" ] || { dr_error "no such archive: $file"; return 2; }
    DR_ARCHIVE_MEMBERS=0
    DR_ARCHIVE_BYTES=0

    # Pass one reads types and sizes from the long listing.
    # The first character gives the type. Field 3 gives the size that tar
    # uses to locate the next member header.
    pass=$(
        tar -tvzf "$file" 2>/dev/null | awk '
            { n++; b += $3
              t = substr($0, 1, 1)
              if (bad == "" && t != "-" && t != "d") bad = t }
            END { printf "%d\n%d\n%s\n", n, b, bad }'
        exit "${PIPESTATUS[0]}"
    ) || { dr_error "could not read $file as a gzipped tar"; return 2; }
    DR_ARCHIVE_MEMBERS=$(printf '%s\n' "$pass" | sed -n 1p)
    DR_ARCHIVE_BYTES=$(printf '%s\n' "$pass" | sed -n 2p)
    bad=$(printf '%s\n' "$pass" | sed -n 3p)

    # Return 2 for an invalid measurement. A zero would defeat the limit.
    case "$DR_ARCHIVE_MEMBERS$DR_ARCHIVE_BYTES" in
        ''|*[!0-9]*) dr_error "could not measure the members of $file"; return 2 ;;
    esac
    if [ -n "$bad" ]; then
        dr_error "The archive includes an unsupported member type '$bad'. Use only plain files and directories."
        return 1
    fi
    [ "$DR_ARCHIVE_MEMBERS" -gt 0 ] || { dr_error "The archive is empty."; return 1; }

    # Pass two reads names from the short listing. Reject an absolute
    # name or a full .. component. A name such as ..config is valid.
    bad=$(
        tar -tzf "$file" 2>/dev/null | awk '
            bad == "" && ($0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) { bad = $0 }
            END { print bad }'
        exit "${PIPESTATUS[0]}"
    ) || { dr_error "could not list the members of $file"; return 2; }
    if [ -n "$bad" ]; then
        dr_error "Extracting this archive member would write outside the staging directory: $bad"
        return 1
    fi
    return 0
}

# dr_archive_within_budget <file>: apply the limits before extraction.
# Call after dr_archive_members_ok, which measures the member headers.
# After extraction, dr_incoming_within_limits measures the actual files.
dr_archive_within_budget() {
    local file=$1 maxf maxb
    maxf=${DRAUGR_INCOMING_MAX_FILES:-}
    maxb=''
    if [ -n "${DRAUGR_INCOMING_MAX_SIZE:-}" ]; then
        maxb=$(dr_size_bytes "$DRAUGR_INCOMING_MAX_SIZE") || {
            dr_error "DRAUGR_INCOMING_MAX_SIZE is not a size: $DRAUGR_INCOMING_MAX_SIZE"
            return 1
        }
    fi
    # Reject a value that is not a number before comparing it with the
    # count. A numeric test on an invalid value can skip the limit.
    case "$maxf" in
        ''|0)     maxf='' ;;
        *[!0-9]*) dr_error "DRAUGR_INCOMING_MAX_FILES is not a number: $maxf"; return 1 ;;
    esac
    case "$maxb" in ''|0) maxb='' ;; esac

    if [ -n "$maxf" ] && [ "$DR_ARCHIVE_MEMBERS" -gt "$maxf" ]; then
        dr_error "$file lists $DR_ARCHIVE_MEMBERS members. DRAUGR_INCOMING_MAX_FILES is $maxf."
        return 1
    fi
    if [ -n "$maxb" ] && [ "$DR_ARCHIVE_BYTES" -gt "$maxb" ]; then
        dr_error "Extracting $file would write $DR_ARCHIVE_BYTES bytes. DRAUGR_INCOMING_MAX_SIZE is $DRAUGR_INCOMING_MAX_SIZE ($maxb bytes)."
        return 1
    fi
    return 0
}

# dr_archive_sums_ok <tree> <sums>: read the hash list before sha256sum.
# Require 64 lowercase hexadecimal digits, two spaces, and a relative name.
#
# Require exactly one entry for each staged file except the list itself.
# An extra entry can direct sha256sum outside the staged files. A missing
# entry leaves a staged file that import can publish without a hash test.
dr_archive_sums_ok() {
    local tree=$1 sums=$2 line hash gap name n=0 dup extra missing listed present
    if [ ! -f "$tree/$sums" ]; then
        dr_error "The archive has no $sums file. Draugr cannot verify its contents."
        return 1
    fi
    local -a names=()
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        hash=${line:0:64}
        gap=${line:64:2}
        name=${line:66}
        case "$hash" in
            *[!0-9a-f]*|'') dr_error "$sums:$n is not 64 hex digits and a name"; return 1 ;;
        esac
        [ ${#hash} -eq 64 ] || { dr_error "$sums:$n is not 64 hex digits and a name"; return 1; }
        [ "$gap" = '  ' ] || { dr_error "$sums:$n does not separate the hash from the name with two spaces"; return 1; }
        # The same name rules as the member whitelist, plus the backslash,
        # which is how sha256sum marks a line whose name it had to escape.
        case "$name" in
            ''|/*|..|../*|*/../*|*/..|*[[:cntrl:]\\]*)
                dr_error "$sums:$n names a file that is not inside the archive: $name"
                return 1 ;;
        esac
        names+=("$name")
    done < "$tree/$sums"
    [ "$n" -gt 0 ] || { dr_error "$sums is empty. Draugr cannot verify the archive contents."; return 1; }

    listed=$(printf '%s\n' "${names[@]}" | LC_ALL=C sort)
    dup=$(printf '%s\n' "$listed" | uniq -d | head -1)
    if [ -n "$dup" ]; then
        dr_error "$sums names one file twice: $dup"
        return 1
    fi
    # Keep || : inside the braces because grep returns 1 for an
    # empty list. Under pipefail, the caller must still check
    # whether the archive contains any payload files.
    present=$(cd "$tree" && find . -type f -printf '%P\n' |
        { grep -vxF "$sums" || :; } | LC_ALL=C sort)
    missing=$(comm -23 <(printf '%s\n' "$listed") <(printf '%s\n' "$present"))
    if [ -n "$missing" ]; then
        dr_error "$sums lists files missing from the archive:"
        printf '%s\n' "$missing" | sed 's/^/    /' >&2
        return 1
    fi
    extra=$(comm -13 <(printf '%s\n' "$listed") <(printf '%s\n' "$present"))
    if [ -n "$extra" ]; then
        dr_error "The archive contains files missing from $sums:"
        printf '%s\n' "$extra" | sed 's/^/    /' >&2
        return 1
    fi
    return 0
}

# dr_archive_manifest <file> <key>: read one MANIFEST value without
# writing any archive files. Split at the first = and read the value
# as data. Return 0 for a value, 1 for a missing key, or 2 on a read error.
#
# dr_archive_member <file> <name>: print the bytes of one member.
# Try <name> and ./<name>. Draugr writes the first form. Repacking
# an extracted archive with tar -czf out . writes the second form.
dr_archive_member() {
    local file=$1 name=$2
    tar -xzOf "$file" "$name" 2>/dev/null && return 0
    tar -xzOf "$file" "./$name" 2>/dev/null && return 0
    return 1
}

dr_archive_manifest() {
    local file=$1 key=$2 out line
    out=$(dr_archive_member "$file" MANIFEST) || { dr_error "no MANIFEST in $file"; return 2; }
    # Match the first line with this key's literal prefix.
    line=$(printf '%s\n' "$out" | grep -m1 "^$key=") || return 1
    printf '%s\n' "${line#*=}"
    return 0
}

# ---------------------------------------------------------------------------
# git to and from the mound
# ---------------------------------------------------------------------------

# dr_sandbox_url: make the SSH URL from the current configuration.
#
# Use the SSH block that dr-setup writes. The sbx Git daemon
# listens on Windows loopback and can get a different port
# at each start. WSL cannot reach it across NAT. In a test,
# connecting over SSH also started a stopped mound.
#
# Read DR_REPO and DRAUGR_SANDBOX from dr_context.
dr_sandbox_url() {
    local mound
    mound=$(dr_path_mound "$DR_REPO") || dr_die \
        "$DR_REPO is not on a Windows drive, so it has no path in the mound"

    # Use the same path for a VM. MSYS2 Git 2.56.0 resolved
    # /c/Users as C:\Users in a guest test. Only the SSH host
    # changes.
    printf 'ssh://%s%s' "$(dr_sandbox_ssh_host)" "$mound"
}

# dr_sandbox_ssh_host: print the SSH host for this project's destination.
#
# Use <name>.sbx for a mound and <name>.forge for a VM.
# dr-sync, dr-data, and dr-code use this value for the same
# destination. dr-setup --forge writes one Host *.forge block
# because all VMs use the fixed port. dr-forge doctor checks
# that the alias works.
#
# Keep the Forge suffix in step with lib/forge/common.sh.
# Core commands run without the optional Forge library.
# tests/forge.bats checks the two values.
dr_sandbox_ssh_host() {
    if [ -n "${DRAUGR_FORGE:-}" ] && [ "${DRAUGR_SANDBOX:-}" = "$DRAUGR_FORGE" ]; then
        printf '%s.forge' "$DRAUGR_FORGE"
        return 0
    fi
    printf '%s.sbx' "${DRAUGR_SANDBOX:-}"
}

# dr_remote_is_mound_url <url> identifies mound and Forge destinations. Use
# the URL because a user can rename the remote or call a GitHub remote draugr.
#
# Recognize <name>.sbx and <name>.forge in SSH and scp syntax. Also recognize
# the local Git service that sbx publishes on loopback.
dr_remote_is_mound_url() {
    local url=${1:-} host
    case "$url" in
        git://127.0.0.1:*|git://localhost:*|'git://[::1]:'*) return 0 ;;
        # Since sbx 0.54, Git uses the daemon socket. In 0.57.0 the remote
        # URL is the placeholder /sandbox/<name>.
        /sandbox/?*) return 0 ;;
    esac
    # Remove the scheme and user name. Keep the host up to the first slash or
    # colon.
    host=${url#*://}
    host=${host#*@}
    host=${host%%/*}
    host=${host%%:*}
    case "$host" in
        *.sbx|*.forge) return 0 ;;
    esac
    return 1
}

# dr_remote_is_mound_uploadpack <value> recognizes the sbx upload-pack
# command in remote.<name>.uploadpack. Since sbx 0.54 this command connects
# to the daemon socket. Inspect it even if the remote URL does not identify
# a mound.
dr_remote_is_mound_uploadpack() {
    case "${1:-}" in
        *sbx*upload-pack*|*sbx*upload-archive*) return 0 ;;
    esac
    return 1
}

# dr_remote_ensure: create or update DRAUGR_REMOTE and print its URL.
# A move or rename can change an existing remote's URL.
dr_remote_ensure() {
    local url
    url=$(dr_sandbox_url)

    # Use an exact match to distinguish draugr from draugr-old.
    if git -C "$DR_REPO" remote | grep -qx "$DRAUGR_REMOTE"; then
        git -C "$DR_REPO" remote set-url "$DRAUGR_REMOTE" "$url"
    else
        git -C "$DR_REPO" remote add "$DRAUGR_REMOTE" "$url"
        dr_debug "added remote $DRAUGR_REMOTE -> $url"
    fi

    # Fetch the mound's refs/remotes/host/<branch> in addition
    # to its local branches. That ref shows which commits dr-send
    # delivered. dr_send_state compares it with the mound's
    # branch. Add the refspec only if the remote lacks it.
    if ! git -C "$DR_REPO" config --get-all "remote.$DRAUGR_REMOTE.fetch" \
         | grep -qxF "$DR_SENT_REFSPEC"; then
        git -C "$DR_REPO" config --add "remote.$DRAUGR_REMOTE.fetch" "$DR_SENT_REFSPEC"
    fi
    printf '%s' "$url"
}

# Record the sent ref outside refs/remotes/. It represents
# our own branch and must stay out of the list of fetched
# work to review.
DR_SENT_REFSPEC='+refs/remotes/host/*:refs/draugr/sent/*'

dr_sent_ref() { printf 'refs/draugr/sent/%s' "$DRAUGR_BRANCH"; }

# dr_merged_ref: record which delivery dr-send --merge merged.
#
# The merge occurs inside the mound. This ref lets the host
# report the result while preserving <remote>/<branch> for
# the agent's fetched work. The merged ref points to a commit
# that HEAD also reaches.
dr_merged_ref() { printf 'refs/draugr/merged/%s' "$DRAUGR_BRANCH"; }

# dr-rm leaves the sent and merged refs on the host. A new
# mound usually starts at HEAD, so dr-status has no unsent
# commits to report.
#
# dr_send_state: explain why the mound's branch is behind.
#
#   not-sent  run dr-send to send new commits
#   unmerged  run dr-send --merge to merge a delivery in the mound
#   merged    run dr-sync to fetch the merge to the host
#
# Read both the last delivery and the recorded merge. An
# earlier report kept asking for a send or merge even after
# the user ran it because <remote>/<branch> had not moved.
dr_send_state() {
    local sent merged
    sent=$(dr_sent_ref)
    if ! git -C "$DR_REPO" rev-parse --verify --quiet "$sent" >/dev/null; then
        printf 'not-sent\n'
        return 0
    fi
    # Check whether the sent ref contains HEAD. A newer local
    # commit still needs a send.
    if ! git -C "$DR_REPO" merge-base --is-ancestor HEAD "$sent" 2>/dev/null; then
        printf 'not-sent\n'
        return 0
    fi
    # Check the recorded merge after confirming the latest
    # commit was sent. The merged and sent refs must match.
    # A later send or a rebuild that moves the sent ref back
    # can leave a different delivery to merge.
    merged=$(dr_merged_ref)
    if git -C "$DR_REPO" rev-parse --verify --quiet "$merged" >/dev/null \
       && [ "$(git -C "$DR_REPO" rev-parse "$merged")" \
            = "$(git -C "$DR_REPO" rev-parse "$sent")" ]; then
        printf 'merged\n'
    else
        printf 'unmerged\n'
    fi
}

# dr_send_reflog_missing <branch>: true when the host branch has no reflog.
#
# git reflog show exits 0 and prints nothing when the reflog file is gone, so
# the exit status cannot be used. It exits 128 for a branch that does not
# exist, which also prints nothing and needs the same answer here. Test the
# output, never the status.
dr_send_reflog_missing() {
    [ -z "$(git -C "$DR_REPO" reflog show --format='%H' "$1" 2>/dev/null)" ]
}

# dr_send_classify <branch> <clone>: say where the mound's extra commits
# came from.
#
# A fast-forward fails when the mound's branch holds commits the host's
# branch does not. There are two very different reasons for that, and the
# right advice is the opposite in each case.
#
# Print one line per extra commit:
#     <sha> <class> <subject>
#
#   dropped  the host's branch pointed at this commit and later moved off it.
#            A rebase, an amend or a reset on the host does that.
#   new      the host has never held this object, so it is the agent's own
#            work. A reset in the mound would destroy the only copy.
#   unknown  the host holds the object, but the branch's reflog never shows
#            the branch pointing at it. dr-sync brings the agent's objects to
#            the host without moving the branch, so unmerged agent work looks
#            like this once a sync has run.
#
# The object test has to come first. Without it, agent work the host has
# never seen would fall through to the reflog test, find nothing, and be
# reported as something Draugr cannot classify.
#
# The mound is asked once. An sbx exec round trip costs about 750 ms, so the
# whole list arrives in one call and every test after it is a local Git call
# on the host.
#
# Return 1 and print nothing if the mound cannot be asked.
dr_send_classify() {
    local branch=$1 clone=$2
    local ahead reflog sha subject class

    ahead=$(dr_sbx exec "$DRAUGR_SANDBOX" \
                git -C "$clone" log --format='%H %s' "host/$branch..$branch" 2>/dev/null) \
        || return 1

    reflog=$(git -C "$DR_REPO" reflog show --format='%H' "$branch" 2>/dev/null) || reflog=

    # sbx can end each line with a carriage return. %H comes first, so the
    # sha is never the field that carries it and the reflog match is safe.
    # The subject is the field that carries it, and the subject goes into
    # the message the user reads. Strip it here, once.
    printf '%s\n' "$ahead" | tr -d '\r' | while IFS=' ' read -r sha subject; do
        [ -n "$sha" ] || continue
        if ! git -C "$DR_REPO" cat-file -e "$sha^{commit}" 2>/dev/null; then
            class=new
        elif printf '%s\n' "$reflog" | grep -qxF "$sha"; then
            class=dropped
        else
            class=unknown
        fi
        printf '%s %s %s\n' "$sha" "$class" "$subject"
    done
}

# dr_send_class_list <class> <lines>: format the commits of one class as an
# indented short sha and subject, one per line.
dr_send_class_list() {
    printf '%s\n' "$2" | awk -v want="$1" '
        $2 == want {
            sha = substr($1, 1, 9)
            $1 = ""
            $2 = ""
            sub(/^[[:space:]]+/, "")
            printf "    %s  %s\n", sha, $0
        }'
}

# dr_send_class_count <class> <lines>: how many commits are of one class.
dr_send_class_count() {
    printf '%s\n' "$2" | awk -v want="$1" '$2 == want { n++ } END { print n + 0 }'
}

# dr_send_merge_step <clone> <branch> <mode>: the mound's half of a merge,
# in ONE call.
#
# dr-send used to pay five sbx exec round trips for a --merge: the fetch, a
# clean-tree test, the checked-out branch, the merge itself, and a rev-parse
# of the result. One round trip from WSL costs about 750 ms, so the four
# after the fetch cost about 3 s of waiting on a mound that is already warm.
# They are one script, and this is it.
#
# Print one status line, which is all the caller parses:
#
#   dirty            the clone has uncommitted changes
#   other <branch>   a different branch is checked out
#   checked          mode was not merge, and both tests passed
#   noff             the fast-forward was refused
#   ok <sha>         merged, and HEAD is now <sha>
#
# When the merge is refused, what Git said follows on later lines. The
# caller may show it; nothing reads it.
#
# mode is "merge" to merge, or anything else to stop after the two tests,
# which is what --reset needs before it classifies the commits itself.
#
# An empty result means the mound could not be asked. That is not the same
# as any answer above, and the caller must not read it as one: treating a
# failed call as "dirty" is how this used to report uncommitted changes in
# a mound it had never reached.
# dr_send_reset_step <clone> <branch> <expect_head> <expect_target>: check
# and reset in one call, inside the mound.
#
# Every test here was separated from the reset by at least one round trip
# before, and two of them did not exist at all:
#
#   - The tree test used diff --quiet HEAD, which does not see untracked
#     files. A reset --hard replaces an untracked file that the incoming
#     commit also carries, and nothing anywhere keeps a copy of it: not the
#     reflog, which holds commits, and not the host, which never saw it.
#   - symbolic-ref fails on a detached HEAD and the guard accepted the
#     empty answer, so a reset moved the detached HEAD, left the named
#     branch where it was, and reported that it had reset the branch.
#
# The commit ids are passed in and checked here, so a mound that moved
# between the question and the answer is refused rather than reset. The
# reset names the verified sha rather than the ref, which closes the last
# gap between reading the ref and acting on it.
#
# One word on the first line, so the caller can tell the cases apart. An
# empty answer means the mound was not reached, which is its own case.
dr_send_reset_step() {
    local clone=$1 branch=$2 expect_head=$3 expect_target=$4
    # shellcheck disable=SC2016  # the mound shell expands $1 to $4
    dr_mound_sh '
        : dr_send_reset_step
        clone=$1
        branch=$2
        expect_head=$3
        expect_target=$4
        head=$(git -C "$clone" symbolic-ref --short HEAD 2>/dev/null) || head=
        if [ -z "$head" ]; then
            echo detached
            exit 0
        fi
        if [ "$head" != "$branch" ]; then
            echo "other $head"
            exit 0
        fi
        if [ -n "$(git -C "$clone" status --porcelain 2>/dev/null)" ]; then
            echo dirty
            exit 0
        fi
        now=$(git -C "$clone" rev-parse HEAD 2>/dev/null) || now=
        if [ "$now" != "$expect_head" ]; then
            echo "moved $now"
            exit 0
        fi
        target=$(git -C "$clone" rev-parse "host/$branch" 2>/dev/null) || target=
        if [ "$target" != "$expect_target" ]; then
            echo "target $target"
            exit 0
        fi
        if ! git -C "$clone" reset --hard "$expect_target" >/dev/null 2>&1; then
            echo failed
            exit 0
        fi
        after=$(git -C "$clone" rev-parse HEAD 2>/dev/null) || after=
        echo "ok $after"
    ' "$clone" "$branch" "$expect_head" "$expect_target"
}

dr_send_merge_step() {
    local clone=$1 branch=$2 mode=$3
    # shellcheck disable=SC2016  # the mound shell expands $1, $2 and $3
    dr_mound_sh '
        : dr_send_merge_step
        clone=$1
        branch=$2
        mode=$3
        if ! git -C "$clone" diff --quiet HEAD 2>/dev/null; then
            echo dirty
            exit 0
        fi
        head=$(git -C "$clone" symbolic-ref --short HEAD 2>/dev/null) || head=
        if [ -n "$head" ] && [ "$head" != "$branch" ]; then
            echo "other $head"
            exit 0
        fi
        if [ "$mode" != merge ]; then
            echo checked
            exit 0
        fi
        if ! out=$(git -C "$clone" merge --ff-only "host/$branch" 2>&1); then
            echo noff
            printf "%s\n" "$out"
            exit 0
        fi
        merged=$(git -C "$clone" rev-parse HEAD 2>/dev/null) || merged=
        echo "ok $merged"
    ' "$clone" "$branch" "$mode"
}

# dr_tracking_ref: print <remote>/<branch> for comparison with the local branch.
dr_tracking_ref() {
    printf '%s/%s' "$DRAUGR_REMOTE" "$DRAUGR_BRANCH"
}

# dr_tracking_ref_follow_head: update <remote>/<branch> after mound creation.
#
# The host keeps its ref after a mound is removed. A new
# mound starts at the current commit. An old ref can make
# the new mound look behind even though it has those commits.
#
# Keep the ref if it reaches any commits outside HEAD.
# It can be the only reference to the agent's unmerged
# work. Moving it can leave those commits unreachable.
#
# Update only an existing ref. dr-sync creates the remote
# and ref. Also require the current commit to match the
# tip of DRAUGR_BRANCH. The new mound's start point cannot
# tell us which commits it has on a different branch.
#
# Keep refs/draugr/sent/<branch> as a record of the last
# delivery. If the tracking ref now matches HEAD, there is
# no unsent work to report. A later local commit still
# requires a new send.
dr_tracking_ref_follow_head() {
    local full head tip behind
    full="refs/remotes/$DRAUGR_REMOTE/$DRAUGR_BRANCH"

    # Require an existing ref and the right branch tip.
    git -C "$DR_REPO" rev-parse --verify --quiet "$full" >/dev/null || return 0
    head=$(git -C "$DR_REPO" rev-parse --verify --quiet HEAD) || return 0
    tip=$(git -C "$DR_REPO" rev-parse --verify --quiet "refs/heads/$DRAUGR_BRANCH") || return 0
    [ "$head" = "$tip" ] || return 0

    # Keep the ref if it is the only one that can reach fetched work.
    behind=$(git -C "$DR_REPO" rev-list --count "HEAD..$full") || return 0
    if [ "$behind" -gt 0 ]; then
        dr_warn "Kept $(dr_tracking_ref) because it has $behind commit(s) missing from $DRAUGR_BRANCH."
        dr_warn "  Run dr-diff to review those commits."
        return 0
    fi

    # Record the reason in the reflog with -m. If the update
    # fails, report it and keep the new mound running.
    # dr-sync can refresh the ref.
    git -C "$DR_REPO" update-ref -m "dr-up: the new mound starts at this commit" "$full" "$head" \
        || { dr_warn "Could not update $(dr_tracking_ref) to HEAD. Run dr-sync to refresh it."; return 0; }
    dr_debug "pointed $full at HEAD ($head), the commit that the new mound starts from"
}

# dr_other_branches: list other fetched branches with commits outside HEAD.
#
# Print "<ref> <count>" per line. The caller reports the
# tracked branch separately. Git's fetch refspec brings
# back each branch, including branches that an agent named.
#
# Skip <remote>/HEAD because it points to another ref.
# Use full ref names because %(refname:short) can print
# "draugr" for refs/remotes/draugr/HEAD. Git 2.49 started
# creating this pointer on fetch by default. CI caught
# the extra branch report.
dr_other_branches() {
    local tracked ref count
    tracked=$(dr_tracking_ref)
    while IFS= read -r ref; do
        ref=${ref#refs/remotes/}
        case "$ref" in */HEAD) continue ;; esac
        [ "$ref" = "$tracked" ] && continue
        count=$(git -C "$DR_REPO" rev-list --count "HEAD..refs/remotes/$ref" \
                    2>/dev/null || printf 0)
        if [ "$count" -gt 0 ]; then printf '%s %s\n' "$ref" "$count"; fi
    done < <(git -C "$DR_REPO" for-each-ref --format='%(refname)' \
                 "refs/remotes/$DRAUGR_REMOTE/" 2>/dev/null)
    return 0
}

# dr_require_tracking_ref: ask for dr-sync if the branch ref is missing.
dr_require_tracking_ref() {
    local ref
    ref=$(dr_tracking_ref)
    git -C "$DR_REPO" rev-parse --verify --quiet "$ref" >/dev/null && return 0
    dr_die \
        "Draugr has no fetched branch at $ref." \
        "Run dr-sync to fetch commits from the mound."
}

# Run dr-sync when the user leaves the agent, before and after a merge, and
# after a send. DRAUGR_AUTO_SYNC=false disables automatic fetches. dr-merge
# and dr-send accept --no-sync for one run.
#
# Each command sets _dr_bin before it loads this file. Skip the fetch if the
# mound is gone. Warn if the fetch fails. The user can still merge commits
# that reached the host before removal.
dr_auto_sync_enabled() {
    dr_is_true "$DRAUGR_AUTO_SYNC" || return 1
    [ -x "${_dr_bin:-}/dr-sync" ] || return 1
    dr_sandbox_exists "$DRAUGR_SANDBOX" || return 1
    return 0
}

# Show the full report after a merge. Use the quiet version before a merge.
# Separate functions avoid ShellCheck SC2119. Both return 0 so a failed
# fetch cannot stop a caller that uses set -e.
_dr_auto_sync() {
    dr_auto_sync_enabled || return 0
    "$_dr_bin/dr-sync" "$@" ||
        dr_warn "Automatic fetch failed. Retry with dr-sync."
    return 0
}

dr_auto_sync() { _dr_auto_sync; }

dr_auto_sync_quiet() { _dr_auto_sync --quiet; }

# dr_auto_merge_mode: set DR_AUTO_MERGE_MODE to off, ff-only or on.
#
# true and false are accepted because those are the words a user types next
# to DRAUGR_AUTO_SYNC=true. Anything else is refused rather than read as
# off, so a typo cannot quietly turn the feature off.
#
# It assigns to a variable instead of printing its answer, and that is
# load-bearing. A caller writing mode=$(dr_auto_merge_mode) would run this
# in the subshell a command substitution creates, where dr_die's exit ends
# only that subshell. The refusal below would print its message, the caller
# would carry on with an empty mode, and the typo would take effect anyway.
#
# Do not read this key with dr_is_true. That function already accepts "on",
# so it would call ff-only false and on true. That happens to behave
# correctly, which is what makes it dangerous: the mistake would stay
# hidden until somebody wrote "yes".
dr_auto_merge_mode() {
    case "${DRAUGR_AUTO_MERGE:-off}" in
        off|false) DR_AUTO_MERGE_MODE=off ;;
        ff-only)   DR_AUTO_MERGE_MODE=ff-only ;;
        on|true)   DR_AUTO_MERGE_MODE=on ;;
        *) dr_die "DRAUGR_AUTO_MERGE is '$DRAUGR_AUTO_MERGE'" \
                  "Use off, ff-only or on." \
                  "It came from ${DR_ORIGIN[DRAUGR_AUTO_MERGE]:-the environment}." ;;
    esac
}

# dr_auto_merge: merge the fetched commits into your branch at detach.
#
# Always returns 0. bin/dr-go ends with exit "$rc", the agent's own exit
# code, and an automatic merge must never change it, not even on a
# conflict.
#
# There is one merge implementation and this is not it: the work goes to
# bin/dr-merge, which is the command the user would have typed.
dr_auto_merge() {
    local mode tracking before
    local -a args

    dr_auto_merge_mode
    mode=$DR_AUTO_MERGE_MODE
    if [ "$mode" = off ]; then return 0; fi
    if [ ! -x "${_dr_bin:-}/dr-merge" ]; then return 0; fi

    # Each guard below is a state that is ordinary at detach time and that
    # dr-merge, written for somebody who typed it and is watching, reports
    # as an error. Test them here so a normal detach prints no error block.

    # A dirty tree is the one worth a line. The merge the user asked for
    # did not happen, and only they can clear the way for it.
    if ! dr_repo_is_clean "$DR_REPO"; then
        dr_info "not merging: your working tree has uncommitted changes"
        printf '  %sRun dr-merge once it is clean.%s\n' "$_DR_DIM" "$_DR_OFF" >&2
        return 0
    fi

    tracking=$(dr_tracking_ref)

    # Nothing to merge, which covers two states at once: the ref holds no
    # commit your branch lacks, and the ref does not exist at all because
    # nothing has ever been fetched here. git rev-list fails for the second
    # and the count reads 0, which is the same answer and the same silence.
    # dr_auto_sync has already reported that it fetched nothing, so a line
    # here would only repeat it.
    if [ "$(git -C "$DR_REPO" rev-list --count "HEAD..$tracking" 2>/dev/null \
            || printf 0)" -eq 0 ]; then
        return 0
    fi

    # Where to go back to. git merge --abort cannot undo a merge that
    # succeeded, and this one moves your branch while you are reading
    # something else.
    before=$(git -C "$DR_REPO" rev-parse HEAD 2>/dev/null) || before=

    # --no-sync, deliberately. dr-merge stops when its own fetch moves the
    # tracking ref, so that you can review the new commits first.
    # dr_auto_sync has just fetched, so that guard would fire on every
    # single detach. Turning this key on is the user saying they do not
    # want to review before merging.
    args=(--no-sync)
    if [ "$mode" = ff-only ]; then args+=(--ff-only); fi

    if "$_dr_bin/dr-merge" "${args[@]}"; then
        if [ -n "$before" ]; then
            printf '  %sTo undo the merge: git reset --hard %s%s\n' \
                "$_DR_DIM" "$before" "$_DR_OFF" >&2
        fi
        return 0
    fi

    # A conflict leaves the working tree mid-merge with markers in the
    # files. That is right for somebody who is watching. It is wrong for a
    # detach, where the user may have walked away and would come back to a
    # repository in a state they did not ask for and cannot explain. The
    # agent's commits are in the tracking ref either way, so undo the
    # merge and let them run dr-merge with the full output in front of
    # them.
    #
    # Test MERGE_HEAD first. In ff-only mode Git refuses without starting
    # a merge, so there is nothing to abort and a bare merge --abort would
    # print an error of its own.
    if git -C "$DR_REPO" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
        git -C "$DR_REPO" merge --abort 2>/dev/null || true
        dr_warn "the automatic merge conflicted, and Draugr undid it"
        printf '  %sYour commits are still in %s. Run dr-merge to resolve it.%s\n' \
            "$_DR_DIM" "$tracking" "$_DR_OFF" >&2
    else
        dr_warn "the automatic merge did not happen"
        printf '  %sThe lines above say why. Run dr-merge to see it again.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Run-state dependencies: claims, and what makes a claim valid
#
# A claim records that one project needs another resource to
# stay running. A claim counts while the requesting mound
# runs or while the claim is still within its grace period.
# The grace period covers the time between making the claim
# and creating that mound. Old claims stop counting after a
# crash or manual stop. See docs/DEPENDENCIES.md.
# ---------------------------------------------------------------------------

# Keep local run state outside configuration and backups.
# It only applies on this host. Tests redirect HOME to a
# separate directory.
DR_RUN_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/draugr/run"

# dr_size_human <bytes>: print a size a person can read.
#
# Powers of 1024, one decimal above a kilobyte, because that is what du,
# df and sbx df all report in. An empty or non-numeric input prints a dash,
# so a size that could not be measured reads as absent rather than as zero.
dr_size_human() {
    case "${1:-}" in
        ''|*[!0-9]*) printf -- '-'; return 0 ;;
    esac
    awk -v b="$1" '
        BEGIN {
            split("B KB MB GB TB PB", u, " ")
            i = 1
            while (b >= 1024 && i < 6) { b /= 1024; i++ }
            if (i == 1) printf "%d %s", b, u[i]
            else        printf "%.1f %s", b, u[i]
        }'
}

# dr_disk_bytes <path> [seconds]: print the bytes a path occupies on disk,
# within a time budget. Print nothing when the path is absent or the budget
# runs out.
#
# Use --block-size=1, which counts the blocks actually allocated. Do NOT use
# du -b: that reports apparent size, and a sparse file's apparent size is its
# full declared length whatever it holds. Measured on this project's own sbx
# tree: -b said 489 GB where the allocated figure was 26 GB, because the mound
# disks are sparse images declared at 10 GiB apiece. The wrong flag overstates
# the answer by seventeen times, which is worse than no answer.
#
# The sbx tree is tens of gigabytes and lives on a Windows drive, which WSL
# reaches through a slow filesystem. A walk without a limit hangs, so the
# caller reports the gap instead. An honest gap beats a number that is wrong
# or a command that never returns.
dr_disk_bytes() {
    local path=$1 budget=${2:-8} out
    # GNU timeout reads 0 as "no limit", not as "expire immediately", so a
    # caller passing 0 would silently turn the guard off and hang on the sbx
    # tree. Clamp it. A fraction below 1 is left alone: that is a deliberate
    # very short budget, and timeout accepts it.
    case "$budget" in
        0|0s|'') budget=1 ;;
    esac
    [ -e "$path" ] || return 0
    out=$(timeout "$budget" du -s --block-size=1 "$path" 2>/dev/null) || return 0
    printf '%s' "${out%%[[:space:]]*}"
}

# dr_sbx_home: print the directory sbx keeps its state in, or fail.
#
# Derived from where sbx.exe is, never written down. The real path holds
# the user's Windows account name, and this repository is public.
#
# WinGet can install a shim in Links/ rather than the program itself. Then
# the directory two levels up holds no sandboxes/, and LOCALAPPDATA is
# where to look instead. cmd.exe can answer nothing at all when the current
# directory is in WSL, so an empty reply must not end the caller.
dr_sbx_home() {
    local exe home lad
    exe=$(dr_find_sbx) || return 1
    home=$(dirname "$(dirname "$exe")")
    if [ ! -d "$home/sandboxes" ] && command -v cmd.exe >/dev/null 2>&1; then
        lad=$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r\n') || lad=
        if [ -n "$lad" ]; then
            home="$(dr_path_from_win "$lad")/DockerSandboxes"
        fi
    fi
    printf '%s' "$home"
}

# Allow time to build the consumer after starting its
# dependency. A cold create can take about a minute. Tests
# can set a shorter grace period.
DR_DEP_GRACE=${DR_DEP_GRACE:-300}

# Set the lock wait and the age at which a writer can break
# an abandoned lock. Ask sbx before acquiring the lock so it
# protects only filesystem work. Claims and bindings share
# these settings.
DR_LOCK_WAIT=${DR_LOCK_WAIT:-30}
DR_LOCK_STALE=${DR_LOCK_STALE:-300}

# Hash a string with SHA-256, using the same tools as _dr_hash.
_dr_hash_text() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
    else
        dr_die "no sha256sum or shasum available" "Install coreutils."
    fi
}

# dr_dep_dir <key>: print the claims directory for a resource.
#
# A key can name a sandbox or a VM such as "vm:UE5-Test".
# Replace characters outside the allowed set with "_".
dr_dep_dir() {
    printf '%s/%s' "$DR_RUN_DIR" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
}

# dr_dep_claim_file <key> <repo>: print the project's claim path.
#
# Use a hash of the project path as the file name. The file
# keeps the original path. Another terminal in the same
# project updates the same claim.
dr_dep_claim_file() {
    printf '%s/%s.claim' "$(dr_dep_dir "$1")" "$(_dr_hash_text "$2")"
}

# _dr_dep_field <file> <name>: read one name=value field as data.
# Sourcing a claim would run shell code from that file.
_dr_dep_field() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1
}

# dr_dep_claim_valid <file> <running-list>: test whether a claim counts.
#
# The caller supplies the result of a successful sbx query.
# An empty list means no sandboxes run. Claim checks can
# reuse one list. dr_dep_prune and dr_dep_claims handle a
# failure to get it.
dr_dep_claim_valid() {
    local file=$1 running=${2-} sandbox age now since

    # A recent claim can belong to a project that is still starting.
    since=$(_dr_dep_field "$file" since_epoch)
    now=$(date +%s)
    age=$(( now - ${since:-0} ))
    [ "$age" -lt "$DR_DEP_GRACE" ] && return 0

    # After the grace period, require a recorded mound that still runs.
    sandbox=$(_dr_dep_field "$file" sandbox)
    [ -n "$sandbox" ] || return 1
    printf '%s\n' "$running" | grep -qxF "$sandbox"
}

# dr_dep_claims <key>: print valid claims as "<repo>\t<sandbox>\t<since>".
#
# This function only reads. dr_dep_prune removes stale claims.
# Return 2 with no list if sbx cannot report running mounds.
# If a caller cannot verify that a resource is free, it must
# refuse or ask before it uses or stops the resource.
dr_dep_claims() {
    local dir running
    dir=$(dr_dep_dir "$1")
    [ -d "$dir" ] || return 0
    running=$(dr_sandboxes_running) || return 2
    _dr_dep_claims_with "$dir" "$running"
}

# _dr_dep_claims_with <dir> <running-list>: use a list already read from sbx.
# Use the same list for cleanup and holder checks. This also
# keeps calls to sbx outside the lock.
_dr_dep_claims_with() {
    local dir=$1 running=$2 file
    [ -d "$dir" ] || return 0
    for file in "$dir"/*.claim; do
        [ -f "$file" ] || continue
        dr_dep_claim_valid "$file" "$running" || continue
        printf '%s\t%s\t%s\n' \
            "$(_dr_dep_field "$file" repo)" \
            "$(_dr_dep_field "$file" sandbox)" \
            "$(_dr_dep_field "$file" since)"
    done
}

# dr_dep_prune <key>: remove stale claim files.
#
# If the sbx query fails, return 2 and leave all claims.
# The warden runs this check on each tick without waiting
# for the writer lock. Writers rename complete claims into
# place. The writer lock covers the exclusivity check and
# the write together.
dr_dep_prune() {
    local dir running
    dir=$(dr_dep_dir "$1")
    [ -d "$dir" ] || return 0
    running=$(dr_sandboxes_running) || {
        dr_warn "Could not list running sandboxes. Draugr kept all claims on $1."
        return 2
    }
    _dr_dep_prune_with "$dir" "$running"
}

# _dr_dep_prune_with <dir> <running-list>: the same, from a list already held.
# See _dr_dep_claims_with for why the list is a parameter and not a lookup.
_dr_dep_prune_with() {
    local dir=$1 running=$2 file
    [ -d "$dir" ] || return 0
    for file in "$dir"/*.claim; do
        [ -f "$file" ] || continue
        dr_dep_claim_valid "$file" "$running" || rm -f "$file"
    done
}

# dr_dep_others <key> <repo>: list other projects that claim this resource.
#
# 0 with a possibly empty list, or 2 when the liveness of the claimants is unknown.
dr_dep_others() {
    local key=$1 me=$2 claims
    claims=$(dr_dep_claims "$key") || return 2
    printf '%s' "$claims" | awk -F'\t' -v me="$me" '$1 != me && $1 != "" { print $1 }'
}

# dr_dep_report_others <key> <repo> <what>: report claims by other projects.
#
# Return 0 if another project holds a claim or if the result
# is unknown. Both states require the caller's confirmation.
# Return 1 if nobody else holds a claim. Keep the query's
# status so an empty result from a failed query stays unknown.
dr_dep_report_others() {
    local key=$1 me=$2 what=$3 others
    if others=$(dr_dep_others "$key" "$me"); then
        [ -n "$others" ] || return 1
        dr_warn "Another project uses this $what:"
        printf '%s\n' "$others" | sed 's/^/    /' >&2
    else
        dr_warn "Draugr could not check whether another project uses this $what."
        printf '  %ssbx could not say which sandboxes run, so a live claim can be invisible.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
    fi
    return 0
}

# dr_dep_confirm_others <key> <repo> <what> <question>: report and ask.
# Use this when the caller has no later confirmation prompt.
dr_dep_confirm_others() {
    local key=$1 me=$2 what=$3 question=$4
    dr_dep_report_others "$key" "$me" "$what" || return 0
    dr_confirm "$question" || dr_die "cancelled"
}

# _dr_lock_age <lock>: print seconds since creation, or nothing on failure.
# Keep an unreadable age separate from an age of zero.
_dr_lock_age() {
    local mtime now
    mtime=$(stat -c %Y "$1" 2>/dev/null) || return 1
    case $mtime in ''|*[!0-9]*) return 1 ;; esac
    now=$(date +%s)
    printf '%s' "$(( now - mtime ))"
}

# dr_lock_take <dir>: take the writer lock inside <dir>.
#
# mkdir creates the lock directory for one writer only.
# Claims and bindings both use it while reading and replacing
# their records. Keep it inside the directory it protects
# because a sibling name can be a different resource.
# Claim readers match only *.claim.
dr_lock_take() {
    local dir=$1 lock=$1/.lock waited=0 broke=0 age

    while ! mkdir "$lock" 2>/dev/null; do
        # Break a lock only if its recorded age exceeds the limit.
        # Count attempts so a faulty clock cannot cause an endless loop.
        age=$(_dr_lock_age "$lock") || age=''
        if [ -n "$age" ] && [ "$age" -ge "$DR_LOCK_STALE" ] && [ "$broke" -lt 3 ]; then
            broke=$((broke + 1))
            rm -rf "$lock" && continue
        fi
        [ "$waited" -lt "$DR_LOCK_WAIT" ] || return 1
        waited=$((waited + 1))
        sleep 1
    done

    # Release the lock and report failure if writing the owner fails.
    printf '%s\n' "$$" > "$lock/owner" 2>/dev/null && return 0
    rm -rf "$lock"
    return 1
}

# dr_lock_give <dir>: release the lock if this process still owns it.
# Keep a replacement lock if another writer broke an old one.
dr_lock_give() {
    local lock=$1/.lock owner
    owner=$(cat "$lock/owner" 2>/dev/null) || return 0
    [ "$owner" = "$$" ] || return 0
    rm -rf "$lock"
}

# dr_dep_claim <key> <repo> <sandbox> [exclusive]: record a project claim.
#
# A second run from the same project refreshes its claim.
# Under one writer lock, remove stale claims, check for
# another holder, and write the new claim. This prevents
# two simultaneous runs from both acquiring an exclusive
# resource.
dr_dep_claim() {
    local key=$1 repo=$2 sandbox=$3 exclusive=${4:-false}
    local dir file running other refuse='' rst=0

    dir=$(dr_dep_dir "$key")
    mkdir -p "$dir"

    # Read the running mound list once before taking the lock.
    running=$(dr_sandboxes_running) || rst=$?

    dr_lock_take "$dir" || dr_die \
        "Draugr could not acquire the lock for $key within $DR_LOCK_WAIT seconds." \
        "If no other Draugr command is using this lock, remove $dir/.lock."

    # Keep existing claims if sbx does not report a state.
    if [ "$rst" -eq 0 ]; then
        _dr_dep_prune_with "$dir" "$running"
    else
        dr_warn "Could not list running sandboxes. Draugr kept all claims on $key."
    fi

    # Refuse a new exclusive claim if another project holds
    # the resource or the running list is unknown.
    file=$(dr_dep_claim_file "$key" "$repo")
    other=''
    if dr_is_true "$exclusive" && [ ! -f "$file" ]; then
        if [ "$rst" -ne 0 ]; then
            refuse=unknown
        else
            # Keep the reader's status before selecting the first row.
            other=$(_dr_dep_claims_with "$dir" "$running")
            other=$(printf '%s' "$other" | head -1)
            [ -z "$other" ] || refuse=held
        fi
    fi

    # Write the full file before renaming it into place.
    # Store the original key because the directory name can
    # replace some characters.
    if [ -z "$refuse" ]; then
        printf 'key=%s\nrepo=%s\nsandbox=%s\nsince=%s\nsince_epoch=%s\n' \
            "$key" "$repo" "$sandbox" "$(date '+%Y-%m-%d %H:%M')" "$(date +%s)" > "$file.tmp"
        mv "$file.tmp" "$file"
    fi

    # Release the lock before printing a fatal error.
    dr_lock_give "$dir"

    case $refuse in
        unknown)
            dr_die \
                "$key is exclusive. Draugr could not check whether another project uses it." \
                "See the sbx output above. Run dr-dep status to check the dependency." ;;
        held)
            dr_die \
                "$key is exclusive. $(printf '%s' "$other" | cut -f1) claimed it at $(printf '%s' "$other" | cut -f3)." \
                "DRAUGR_EXCLUSIVE=true allows one project to use it at a time." \
                "Stop the mound of that project, or run dr-dep release from its directory." ;;
    esac
}

# dr_dep_unclaim <key> <repo>: remove the project's claim.
dr_dep_unclaim() {
    rm -f "$(dr_dep_claim_file "$1" "$2")"
}

# dr_dep_requires [<repo>]: print required repositories as absolute paths.
#
# Expand "~" to the user's home. Resolve relative paths
# against the repository that declares the dependency.
dr_dep_requires() {
    local repo=${1:-$DR_REPO} entry path
    local -a list
    read -ra list <<< "${DRAUGR_REQUIRES:-}"
    for entry in "${list[@]+"${list[@]}"}"; do
        # Expand a literal tilde prefix because the configuration can quote it.
        # shellcheck disable=SC2088
        case "$entry" in
            '~/'*) path="$HOME/${entry#'~/'}" ;;
            /*)    path=$entry ;;
            *)     path="$repo/$entry" ;;
        esac
        # Use a canonical path so both spellings name the same claim.
        printf '%s\n' "$(cd "$path" 2>/dev/null && pwd || printf '%s' "$path")"
    done
}

# dr_dep_trusted <repo>: require approval for dependency configuration.
#
# dr-up runs the dependency's configuration and hooks on the
# host. If Draugr skipped an untrusted file, the default
# mound name could select the wrong mound. Refuse before
# reading the dependency or starting it.
dr_dep_trusted() {
    local repo=$1 file
    for file in "$repo/.draugr.conf" "$repo/.draugr.local.conf"; do
        [ -f "$file" ] || continue
        dr_trust_is_trusted "$file" && continue
        dr_die "This project needs $repo. Its configuration file $file is not trusted." \
               "Approving the file lets Draugr run its shell code." \
               "Read the file. If you trust it, run dr-trust $(printf '%q' "$file")"
    done
}

# dr_dep_config <repo> <KEY>: read a setting through dr-config.
# The caller checks trust first. dr-config applies all layers
# of the dependency's configuration.
dr_dep_config() {
    local repo=$1 key=$2 bin
    # Find bin/ relative to this library so the caller needs no path variable.
    bin=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../bin" && pwd)
    ( cd "$repo" && env "${_DR_DEP_CLEAN_ENV[@]}" "$bin/dr-config" "$key" ) 2>/dev/null
}

# Build env -u arguments for each DRAUGR_* setting.
# A hook can export project settings to the current process.
# Clear them for dependency commands so the dependency
# uses its own configuration and mound name.
declare -ga _DR_DEP_CLEAN_ENV=()
for _dr_k in "${DR_KEYS[@]}"; do _DR_DEP_CLEAN_ENV+=(-u "$_dr_k"); done
unset _dr_k

# dr_dep_seconds <duration>: convert seconds, minutes, or hours to seconds.
# For example, "10m" becomes 600. An empty value or off disables
# the delay. Reject invalid durations.
dr_dep_seconds() {
    local v=$1 n=${1%[smh]}
    case "$v" in
        ''|off|never|false) printf '' ; return 0 ;;
    esac
    case "$n" in
        ''|*[!0-9]*) dr_die "Draugr could not read the duration \"$v\"." \
                            "Use a value such as 30s, 10m, 1h, or off." ;;
    esac
    case "$v" in
        *s) printf '%s' "$n" ;;
        *m) printf '%s' "$(( n * 60 ))" ;;
        *h) printf '%s' "$(( n * 3600 ))" ;;
        *)  printf '%s' "$n" ;;
    esac
}

# ---------------------------------------------------------------------------
# Hooks run in WSL as the host user
# ---------------------------------------------------------------------------

# dr_hook_path <name> [repo] prints each executable hook on a separate line.
# Run the user hook before the project hook. A user hook can start a shared
# service such as the local model proxy. dr_hook, dr-up and dr-status use
# the same search order.
dr_hook_path() {
    local name=$1 repo=${2:-$PWD} hook found=1
    for hook in "$DR_CONFIG_USER/hooks/$name" "$repo/.draugr/hooks/$name"; do
        # List only executable hooks.
        [ -x "$hook" ] || continue
        printf '%s\n' "$hook"
        found=0
    done
    return "$found"
}

# dr_hook_exists <name> [repo]: success when at least one hook can run.
dr_hook_exists() { dr_hook_path "$@" >/dev/null; }

dr_hook() {
    local name=$1 repo=${2:-$PWD} hook
    while IFS= read -r hook; do
        [ -n "$hook" ] || continue
        dr_hook_run "$name" "$repo" "$hook"
    done < <(dr_hook_path "$name" "$repo")
}

# dr_hook_run <name> <repo> <hook>: check and run one hook file.
dr_hook_run() {
    local name=$1 repo=$2 hook=$3

    # Skip a missing hook or one without the executable bit.
    [ -x "$hook" ] || return 0

    # Check trust before running a project hook on the host.
    # A hook can arrive in a clone or in commits from the mound.
    # Refuse an untrusted hook so Draugr never runs it before
    # the user reads and approves it.
    dr_trust_check "$hook" || dr_die \
        "Draugr skipped a hook because it is not trusted: $hook" \
        "An approved hook runs with your permissions on the WSL host." \
        "It receives the project configuration as environment variables."

    dr_debug "running hook $name"

    # Export the merged configuration for the hook process.
    local k
    for k in "${DR_KEYS[@]}"; do export "${k?}"; done
    export DRAUGR_REPO="$repo" DRAUGR_HOOK="$name"

    # Stop the command when the hook returns a failure.
    "$hook" || dr_die "The $name hook failed with exit status $?." "Hook file: $hook"
}

# Load an agent module when this library loads. Commands
# such as dr-skills and dr-setup can need it before they
# read project settings. dr_load_config selects the module
# again after it applies the configuration.
dr_agent_load
