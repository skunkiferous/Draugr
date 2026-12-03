# shellcheck shell=bash
#
# lib/common.sh: the shared code for all dr-* commands.
#
# Commands source this file. Nothing runs it directly. Code that only one
# command needs stays in that command. This file holds only the code that
# repeats. The names of internal helpers start with _dr_. A project
# configuration that is sourced is then unlikely to overwrite them.
#
# This is the most complex file in the project. The difficult code is here on
# purpose, so that the command scripts can stay simple. If you do not know a
# bash construct in this file, read docs/HACKING.md. It lists the constructs
# that the project uses.

# Include guard. A script can source this file twice, for example directly and
# again through a helper. The second time, do nothing. Use `return`, not
# `exit`, because this file is sourced. `exit` stops the caller.
[ -n "${_DR_COMMON_LOADED:-}" ] && return 0
_DR_COMMON_LOADED=1

DRAUGR_VERSION="0.14.0"

# --- find the directory where Draugr is installed ---------------------------
#
# A user can start a dr-* command through a symlink in ~/.local/bin. Then
# $BASH_SOURCE[0] is that symlink and not the real file. The code needs the
# real file to find ../share/. This loop follows the chain of links to its end:
#
#   -L         "is a symlink"
#   readlink   prints the next step of the link (that step can be a link too)
#   /*)        an absolute target replaces the full path
#   *)         a relative target starts from the directory of the link
#
# The loop stops, because each step moves toward a real file. A symlink loop
# is a broken installation in all cases.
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
# Hooks run as separate processes on the host. These variables are exported, so
# that a hook can find the share/ directory and report which Draugr started it.
export DRAUGR_ROOT DRAUGR_SHARE DRAUGR_VERSION

# ---------------------------------------------------------------------------
# Output
#
# Diagnostic messages go to stderr. The real output of a command then stays
# usable in a pipe. If stderr is not a terminal, or if NO_COLOR is set
# (https://no-color.org), the messages have no color.
# ---------------------------------------------------------------------------

# -t 2 asks "is stderr a terminal?". $'...' is the ANSI-C quoting of bash. It
# changes \033 into a real escape character. Plain '\033' stays four characters.
if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    _DR_RED=$'\033[31m'; _DR_YELLOW=$'\033[33m'; _DR_GREEN=$'\033[32m'
    _DR_BLUE=$'\033[34m'; _DR_DIM=$'\033[2m';    _DR_BOLD=$'\033[1m'
    _DR_OFF=$'\033[0m'
else
    # The output goes to a pipe or a file. Each color is an empty string. The
    # same printf calls work, and a log file gets no escape codes.
    _DR_RED=; _DR_YELLOW=; _DR_GREEN=; _DR_BLUE=; _DR_DIM=; _DR_BOLD=; _DR_OFF=
fi

# The name that messages show. If the script set DR_PROG, the name is DR_PROG.
# If not, it is the file name of the script (${0##*/} is basename $0).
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
# Each fatal error names the fix. With only "not a git repository", the reader
# must search for the fix. "run git init, or cd into your project" gives it.
dr_die() {
    dr_error "$1"
    shift
    # The other arguments tell how to fix the problem. Print them indented and
    # dim under the error. The reader then sees the problem first, then the fix.
    local line
    for line in "$@"; do
        printf '  %s%s%s\n' "$_DR_DIM" "$line" "$_DR_OFF" >&2
    done
    exit 1
}

dr_heading() { printf '\n%s%s%s\n' "$_DR_BOLD" "$*" "$_DR_OFF" >&2; }

# dr_help [file]: print the first comment block of a script as its help text.
#
# The --help text of each command is its header comment. Only then can the two
# not drift apart. Before, each script used `sed -n '2,Np' "$0"`, and N had to
# be the number of the last comment line. In 17 of 27 commands, N was one too
# large, so --help ended with a stray `set -euo pipefail`. The cause was not a
# bad count. When someone changes a header, the range becomes wrong. It is
# better to delete that kind of upkeep than to do it correctly.
#
# The function starts at line 2, to skip the shebang. It stops at the first line
# that is not a comment. It removes one leading "# " from each line. It also
# stops at a linter directive. That last rule is necessary. A "disable=" pragma
# for the full file must come before the first command. Thus in dr-mem, it is
# in the header block. It is data for a machine, not text for a reader of --help.
#
# (The text above uses careful words. If a comment line STARTS with the name of
# the linter, the linter reads it as a bad directive and fails the full file. A
# comment here once did that.)
# The function holds back blank lines. When a real line follows, it prints
# them. Thus --help does not end with blank lines. This matters for a header
# that ends with a "#" separator. The header of dr-mem does that, above the
# directive for the linter.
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
# sbx is a Windows binary. By default, it is NOT on the PATH of WSL. Thus each
# call goes through this code. The result is cached in DRAUGR_SBX for the
# process.
# ---------------------------------------------------------------------------

# Four methods. The fastest and most explicit method comes first. If a method
# finds sbx, it prints the path and returns 0. If no method finds sbx, the
# function returns 1, which means "not installed".
dr_find_sbx() {
    # 1. This process found sbx before, or the user set DRAUGR_SBX.
    if [ -n "${DRAUGR_SBX:-}" ] && [ -x "$DRAUGR_SBX" ]; then
        printf '%s' "$DRAUGR_SBX"
        return 0
    fi

    # 2. On the PATH. This is rare in WSL, but the test costs nothing. On Git
    #    Bash, it is true.
    local candidate
    for candidate in sbx.exe sbx; do
        if command -v "$candidate" >/dev/null 2>&1; then
            # command -v prints the full path. The code caches that path.
            DRAUGR_SBX=$(command -v "$candidate")
            dr_debug "found sbx on PATH: $DRAUGR_SBX"
            printf '%s' "$DRAUGR_SBX"
            return 0
        fi
    done

    # 3. Ask Windows for LOCALAPPDATA. Do not guess the user name. cmd.exe
    #    writes CRLF line ends, and tr removes them. If the variable does not
    #    exist, cmd prints the text "%LOCALAPPDATA%" unchanged.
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

    # 4. The last method: the two usual install locations of sbx, on all
    #    drives and for all users. In the inner loop, $glob has no quotes on
    #    purpose, so that the shell expands the wildcards. A glob that matches
    #    nothing gives the pattern itself. The -x test then fails, with no harm.
    local glob
    for glob in \
        /mnt/*/Users/*/AppData/Local/DockerSandboxes/bin/sbx.exe \
        /mnt/*/Users/*/AppData/Local/Microsoft/WinGet/Links/sbx.exe
    do
        for candidate in $glob; do
            if [ -x "$candidate" ]; then
                DRAUGR_SBX=$candidate
                dr_debug "found sbx by glob: $DRAUGR_SBX"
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
        "sbx is a Windows binary. By default, it is not on the PATH of WSL." \
        "Install it with:  winget install Docker.sbx" \
        "Or point Draugr at it:  export DRAUGR_SBX=/mnt/c/path/to/sbx.exe"
    dr_debug "sbx $*"
    "$sbx" "$@"
}

# ---------------------------------------------------------------------------
# The log of sandboxd, and why Draugr reads it
#
# If a create fails, sbx reports one line and stops: `500 Internal Server
# Error: failed to run sandbox container`. The daemon of sbx knows much more.
# A test on 0.37.1 showed this. A kit install command did not find a file.
# The user saw only that 500 line. The log held the failed command, its exit
# code, and its output:
#
#   commands.install[2] (uv pip install -r requirements.txt): exited 2 after 13ms
#     -- captured output --
#     error: File not found: `requirements.txt`
#
# With the log, the user can find the cause. Without it, the user cannot. Thus
# Draugr reads the log. The file and its format have no documentation. If they
# change, that is a risk that Draugr accepted. Each step below can fail with no
# message. Each caller still prints the advice that it printed before this code.
# ---------------------------------------------------------------------------

# dr_sbx_daemon_log: the location of that log. It comes from the location of
# sbx, as in dr_skills_dir. If sbx or the log is missing, it returns 1.
dr_sbx_daemon_log() {
    local sbx_exe log
    sbx_exe=$(dr_find_sbx) || return 1
    log="$(dirname "$(dirname "$sbx_exe")")/sandboxes/state/sandboxd/daemon.log"
    [ -f "$log" ] || return 1
    printf '%s\n' "$log"
}

# dr_sbx_log_mark: the size of the log now. A later read can then look only at
# the lines that an operation added. The mark is a byte offset, not a time. It
# needs no clock and no date parsing. It cannot show a failure from last week as
# the current failure. It always prints a number, so the caller does not test it.
dr_sbx_log_mark() {
    local log size
    log=$(dr_sbx_daemon_log) || { printf '0\n'; return 0; }
    size=$(wc -c < "$log" 2>/dev/null) || size=0
    printf '%s\n' "${size//[^0-9]/}"
}

# dr_sbx_log_error <mark>: the last error that sandboxd wrote after <mark>. If
# there is no such error, it returns 1.
dr_sbx_log_error() {
    local mark=${1:-0} log out
    command -v jq >/dev/null 2>&1 || return 1
    log=$(dr_sbx_daemon_log) || return 1
    # Use fromjson?, not plain parsing. The daemon writes the file while the
    # code reads it. Thus the last line can be incomplete. One bad line must
    # not discard the good lines. A failed create logs a `stage`. The code
    # selects that entry before other errors in the same range. Those errors
    # can be normal noise, for example a lookup that found nothing. The error
    # field contains newlines, and -r expands them. The result is the block of
    # lines that sbx captured.
    # The second pass exists because the VM supervisor of sbx (`sailor`) logs
    # JSON INSIDE JSON. Its own level and error are in an escaped string in
    # `.msg`, but the OUTER level of that entry is INFO:
    #
    #   "level":"INFO","msg":"{\"level\":\"error\",\"component\":\"sailor\",
    #     \"msg\":\"failed to create vm\",\"error\":\"...Failed to open block
    #     device ...: ... (os error 32)\"}"
    #
    # A filter that reads only the outer level cannot see those entries. A test
    # on the real log window of a failed start showed the cost. Nine nested
    # lines named the cause. The one outer ERROR in the window said
    # `endpoint not connected`, which is a RESULT of the VM that did not start.
    # To print that is worse than to print nothing, because it looks like an
    # answer.
    #
    # The order of preference, and the reason for it. First, an outer entry
    # with a `stage`. That is a failed create, which sbx reports on purpose, and
    # which always came first here. Then a nested cause. Then any outer error.
    # Thus the create path keeps exactly its old behavior, and the start path
    # gets a real cause.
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

# dr_sbx_state_alias <running|stopped>: is the short path of sbx intact?
#
# sbx keeps its state in <root>/sandboxes/state/sandboxd, and reaches it
# through a short path: a directory junction named sboxd-<hash>. Each path
# that containerd uses goes through it. Two failures were seen on sbx 0.53.0.
# After `sbx daemon stop`, a plain directory stood in its place, and the daemon
# refused to start: "socket state alias ... is not a directory junction". And
# while the daemon ran, the junction went away. Running mounds did not notice,
# and the next start failed with a 500: "failed to find valid erofs layer blob:
# GetFileAttributesEx ...\sboxd-...". That failed start then made the plain
# directory of the first failure. In both, the disks of the mounds were intact.
#
# WHERE IT IS comes from sbx, and not from a guess. sbx does not document it.
# On the one machine measured, TEMP, TMP and C:\Temp were the same directory,
# so one rule was no better than another. But the daemon names the alias in
# ordinary log lines at each start (the fsverity check, the FIFO cleanup, the
# shims it loads). Thus the last mention in daemon.log is the alias of the
# daemon that runs now, or that ran last.
#
# WSL shows a junction as a symlink to its target. Measured: -L is true, and
# readlink gives /mnt/c/.../sandboxes/state/sandboxd. A plain directory is a
# directory. Thus this needs no call to Windows.
#
# THREE ANSWERS (docs/HACKING.md), and "<what> <windows path>" on stdout:
#   0  junction   a junction to this state directory
#      absent     nothing there, and the daemon is stopped. It makes one at start
#   1  plain      something that is not a link stands in its place
#      elsewhere  a link to another directory. sbx refuses that too
#      absent     nothing there, while the daemon runs. Each start fails
#   2  nothing on stdout: no daemon log, or a log that names no alias
dr_sbx_state_alias() {
    local daemon=${1:-stopped} log state win p target
    log=$(dr_sbx_daemon_log) || return 2
    state=$(dirname "$log")
    # JSON doubles each backslash. A component can hold a space, but never a
    # quote or a backslash, so a match cannot run into the next field.
    win=$(grep -oE '[A-Za-z]:(\\\\[^"\\]+)*\\\\sboxd-[0-9a-f]+' "$log" 2>/dev/null | tail -n 1) || :
    [ -n "$win" ] || return 2
    win=${win//\\\\/\\}
    p=$(dr_path_from_win "$win") || return 2

    # -L first: a junction whose target is gone is a link, and -e says no.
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

# dr_sbx_last_start_failed <sandbox>: did the last start of this sandbox fail,
# and is that failure still the last word?
#
# WHAT IT IS FOR. After a hard reset, the startup recovery of sandboxd opens the
# block images of a sandbox that still has a runtime record, and then cannot
# open them again to boot the VM. Every start returns 500. A test found the
# holder: before `sbx daemon stop` the .img file could not be opened
# exclusively, and after it the file was free. The daemon itself holds it.
#
# NO STATE ON THIS MACHINE SHOWS IT. The daemon answers, `sbx ls` is correct,
# and the sandbox really is stopped. Only a start fails. Thus the only evidence
# a report can read is what the daemon wrote down.
#
# WHAT IT READS, measured on a real daemon.log of sbx 0.53.0. The host-side API
# writes one entry for each request it answers:
#
#   "msg":"http request","uri":"/sandbox/draugr-researcher/start",
#   "route":"/sandbox/:name/start","status":500,
#   "error":"code=500, message=failed to start runtime, internal=..."
#
# The name is in `uri`, the outcome in `status`, and the cause in `error` of
# that same entry. dr_sbx_log_error needs a second pass into nested JSON; this
# does not, because this entry carries its own cause.
#
# TWO THINGS SUPERSEDE A FAILURE, and both must, or this cries wolf:
#   - a LATER start of the same sandbox that did not fail. The log on the
#     machine where this was written holds two 500s for one mound and a later
#     200 for it, so the case is real and not hypothetical.
#   - a LATER start of the daemon, "api server started successfully", which is
#     exactly what the cure produces.
#
# BY POSITION IN THE FILE, never by time. The entries carry an RFC3339 time with
# an offset, the offset changes with daylight saving, and then string order is
# not time order. An index needs no clock, which is why dr_sbx_log_mark counts
# bytes as well.
#
# BOUNDED TO THE LAST 4 MB, and the bound is safe in one direction only. The
# whole file cost 1.9 s on a 24 MB log, and the last 4 MB cost 0.23 s; dr-doctor
# runs this on every call. Both superseding events happen AFTER the failure, so
# both are nearer the end of the file than it is. A window that holds the
# failure therefore holds its cure as well. Cutting the window can only hide the
# failure and make this quieter. It cannot produce a false alarm.
#
# THREE ANSWERS (docs/HACKING.md):
#   0  the last start of this sandbox did not fail, or something superseded it
#   1  it failed, and nothing since says otherwise. stdout is what sbx recorded
#   2  could not find out: no jq, no log, or no start of this sandbox in it
dr_sbx_last_start_failed() {
    local name=${1:-} log out
    [ -n "$name" ] || return 2
    command -v jq >/dev/null 2>&1 || return 2
    log=$(dr_sbx_daemon_log) || return 2
    # fromjson? for the reason dr_sbx_log_error gives: the daemon writes this
    # file while this code reads it, so the last line can be half written. The
    # byte bound can also cut the FIRST line, and the same ? drops it.
    #
    # "unknown" rather than an empty answer for "no start of this sandbox in
    # the window". Empty already means "nothing to report", and a 2 must never
    # read as a 0.
    #
    # A LENGTH TEST for the cause, and not `// "status ..."`. jq's // falls
    # through on null and on false, and NOT on an empty string. The real log
    # holds entries at status 500 whose `error` is "", so with // an empty
    # cause printed nothing, [ -n "$out" ] below then answered 0, and a wedge
    # would have been reported as a clean start. Measured with
    # tmp/probe-wedge-jq.sh before this went in.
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
    # Through the printable filter, because this text comes from the log of
    # another process and it goes to a terminal. A control character there can
    # move the cursor or add a line to the report that reads as Draugr's own.
    # An embedded newline becomes "?" as well, and that is right: this answer
    # is ONE line, and a second line inside it is the thing to prevent. The
    # signature that dr_sbx_disk_held looks for is ASCII, so the filter cannot
    # hide it.
    printf '%s\n' "$(dr_text_printable "$out")"
    return 1
}

# dr_sbx_disk_held <text>: 0 when this error text is the one start failure that
# has a remedy of its own, the daemon holding the disk images of a mound open.
#
# ONE place, because two commands read it. dr-up names the remedy at the moment
# of the failure, and dr-doctor warns beforehand about a failure that already
# happened. A copy of the pattern in each is two patterns that drift apart, and
# then the two commands disagree about the same error.
#
# A test found the holder. Before `sbx daemon stop` the .img file was held open,
# and after it the file was free, so the process that holds it is the daemon.
# This text is the only evidence that the disk is the cause. Every other refused
# start gets the general advice, because stopping the daemon stops every running
# mound with it, and that is too much to advise on a guess.
dr_sbx_disk_held() {
    case "${1:-}" in
        *"os error 32"* | *"used by another process"*) return 0 ;;
    esac
    return 1
}

# ---------------------------------------------------------------------------
# Path translation
#
# One repository has three names. A mix-up of these names causes more bugs in
# this tool than any other cause:
#
#   WSL      /mnt/c/src/myproject   where you cd to, and where git runs
#   Windows  C:\src\myproject       the workspace path that sbx.exe accepts
#   Mound    /c/src/myproject       where sbx mounts it in the microVM
#
# The functions do not call wslpath. They are written by hand, so that they are
# pure functions. CI can then test them on a machine with no WSL.
# ---------------------------------------------------------------------------

# dr_path_win /mnt/c/src/p -> C:\src\p
dr_path_win() {
    # `local` keeps these variables out of the scope of the caller. A name with
    # no value (drive, rest) only declares the variable as local.
    local p=$1 drive rest

    # Accept only /mnt/<one letter>/... or exactly /mnt/<one letter>. These are
    # glob patterns, not regexes. [A-Za-z] is one character from that set. `:`
    # is the command that does nothing. Here it means "matched, continue".
    # All other paths return 1. The caller reads 1 as "not a Windows path".
    case "$p" in
        /mnt/[A-Za-z]/*|/mnt/[A-Za-z]) : ;;
        *) return 1 ;;
    esac

    # ${p:5:1} is a substring: 1 character at offset 5. That is the drive letter
    # in "/mnt/c/...". ${p:6} is all the text from offset 6 to the end.
    drive=${p:5:1}
    rest=${p:6}

    # ${rest#/} removes one leading "/" if there is one ("#" removes a prefix).
    # tr changes forward slashes into backslashes. In single quotes, '\\' is
    # two characters. tr reads them as one escaped backslash. This is not an
    # escape for bash. Thus the linter needs the directive below.
    # shellcheck disable=SC1003
    printf '%s:\\%s' "$(printf '%s' "$drive" | tr '[:lower:]' '[:upper:]')" "$(printf '%s' "${rest#/}" | tr '/' '\\')"
}

# dr_path_win_kit <path>: a Windows path that sbx.exe can READ. Use it for kits
# only.
#
# A workspace and a kit are different cases. This is the one place where the
# difference helps. A workspace on the ext4 file system of WSL is not possible.
# The microVM cannot bind-mount a path behind the Windows network redirector.
# Thus dr_require_win_path refuses such a path. sbx never bind-mounts a kit. It
# reads the kit on the host and packs it. Thus the UNC path works for a kit.
#
# A test on sbx 0.37.1 showed this. A kit under ~/.config on ext4 was given as
# \\wsl.localhost\<distro>\.... sbx accepted it. sbx ran its install command in
# the sandbox and applied its network rule. Thus the default location of the kit
# library can be ~/.config/draugr/kits, and not a Windows drive.
#
# Do NOT use this function for a workspace. For that reason, dr_path_win stays
# strict.
dr_path_win_kit() {
    local p=$1 out

    # A path on a Windows drive has a real path with a drive letter. That path
    # is always better: it needs no network redirector and no distro name.
    if out=$(dr_path_win "$p"); then
        printf '%s' "$out"
        return 0
    fi

    # WSL sets $WSL_DISTRO_NAME. Thus this stays a pure function. As with all
    # code here, CI can test it on a machine with no WSL.
    [ -n "${WSL_DISTRO_NAME:-}" ] || return 1
    # shellcheck disable=SC1003  # '\\' is one escaped backslash for tr, not bash
    printf '\\\\wsl.localhost\\%s%s' \
        "$WSL_DISTRO_NAME" "$(printf '%s' "$p" | tr '/' '\\')"
}

# dr_path_mound /mnt/c/src/p -> /c/src/p
# The mound path is the WSL path without "/mnt". The reason is that sbx mounts
# a workspace at the same path that it has on Windows.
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

    # Accept "C:\..." or "C:/..." or only "C:". In a glob, a backslash needs
    # an escape. Thus [\\/] means "a slash of either kind".
    case "$p" in
        [A-Za-z]:[\\/]*|[A-Za-z]:) : ;;
        *) return 1 ;;
    esac

    drive=$(printf '%s' "${p:0:1}" | tr '[:upper:]' '[:lower:]')
    rest=${p:2}                     # all the text after "C:"
    # shellcheck disable=SC1003
    printf '/mnt/%s%s' "$drive" "$(printf '%s' "$rest" | tr '\\' '/')"
}

# dr_simple_name <text>: is this ONE path component, and nothing else?
#
# The question behind it is always the same: a name arrived from somewhere
# that Draugr does not control (a plugin registry that a build mound wrote, a
# marketplace that named itself, a version string from a CLI), and the host is
# about to put it in a path. `_mkt=${_id#*@}` of an id like `x@../../..`
# builds `<store>/cache/../../../x`, and the cleanup then deletes what it
# finds there. A security review reproduced exactly that with a planted
# registry entry.
#
# The allowed set is the one the rest of this file already used in three
# places by hand: letters, digits, and `_ . + -`. What it refuses:
#
#   empty          a component that disappears, so the path means its parent
#   . and ..       traversal
#   only dots      `...` is not a name that a host can keep
#   a leading -    a name that the next command reads as an option
#   a slash        the whole point: one component, not a path
#
# A name is NOT a path. Call this once for each component, never on the joined
# string: `a/../b` fails here, but `a` and `..` and `b` must each be asked, or
# a safe-looking concatenation hides an empty or traversing part.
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

# dr_path_contained <root> <path>: is <path> a STRICT descendant of <root>?
#
# Both sides are canonicalised first, which is the part that matters. A name
# check cannot see a LINK: `<store>/cache/mkt/plug` can be a name made only of
# letters and still be a link to somewhere else entirely, and a deletion
# through it deletes there. readlink -f resolves every link and every `..` in
# both paths, so the comparison is between the two real places.
#
# Strict: a path equal to the root is NOT contained. Nothing here should ever
# delete or replace the root it is confined to.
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

# dr_require_win_path <path>: the limit that the README states first.
dr_require_win_path() {
    dr_path_mound "$1" >/dev/null 2>&1 && return 0
    dr_die \
        "$1 is not on a Windows drive" \
        "sbx.exe is a Windows binary, and its workspaces are Windows paths. A repo" \
        "on the ext4 file system of WSL has no path that sbx can mount." \
        "Move the project to /mnt/c/ (or another Windows drive), and work on it there."
}

# dr_path_canon_case <path>: a path on a Windows drive, with the letter case
# that the disk uses. The function returns all other paths unchanged.
#
# Why this function exists: Windows drives ignore letter case. Thus /mnt/c/code
# and /mnt/c/Code are one directory. But git, pwd, and $PWD all return the
# case that you typed, and bash compares strings with case. Thus each value
# that uses the path as a key can differ, because of how you went to the
# directory with cd.
#
# This is not a cleanup. A real failure occurred. A repo that was trusted as
# /mnt/c/Code/draugr-gateway was UNTRUSTED from /mnt/c/code/draugr-gateway.
# The file and its hash were the same. The record is "<hash>  <path>", and the
# lookup is a grep -xF. Thus the case of one letter was the only difference.
# Draugr refused the hook (fatal) and skipped .draugr.conf (a warning). The
# run then used the DEFAULTS for the agent, the sandbox name, the ports, and
# the mounts. Nothing looked broken. The fault cost an evening, two times.
#
# The function changes ONLY /mnt/<drive>/ paths. The ext4 file system of WSL
# uses case. There, two names that differ in case are two different files. A
# change of case there is the bug, not the fix.
#
# The function does each part of the path in turn, because only the file
# system knows the real case. `[ -e ]` cannot tell you. On a drive that ignores
# case, it says yes to each spelling. That is why this type of bug is hidden.
dr_path_canon_case() {
    local p=$1 out rest comp pick lc entry name

    case "$p" in
        /mnt/[A-Za-z]/*) : ;;
        *) printf '%s' "$p"; return 0 ;;
    esac

    out=/mnt/${p:5:1}
    rest=${p:7}

    # SPLIT FIRST, WITH GLOBBING OFF. The shell applies pathname expansion to
    # `set -- $rest`. A directory with the real name "[0-9]" or "*" then expands
    # to a different value. After nullglob is set below, it expands to nothing.
    # $- holds the letters of the current options. With it, the code can find
    # out if noglob is set, and not change it.
    local had_f=0
    case $- in *f*) had_f=1 ;; esac
    set -f
    local oldifs=$IFS
    IFS=/
    # shellcheck disable=SC2086  # the split on "/" is the purpose
    set -- $rest
    IFS=$oldifs
    if [ "$had_f" = 0 ]; then set +f; fi

    # NOW turn on globbing, for the directory listings. dotglob shows .draugr.
    # The real bug occurred on that part of the path. With nullglob, a missing
    # directory gives nothing, not the pattern itself. The code resets both
    # options before it returns. If they stay on, globbing changes for each
    # caller after this function.
    #
    # Use `if shopt -q`, not `shopt -q x && y=1`. With `set -e`, the second
    # form STOPS THE SHELL when the option is off. The reason is that the full
    # && list then returns non-zero. An `if` asks, and does not fail.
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
            # An exact match wins at once. If there is none, keep the first
            # match that ignores case, and continue to look for an exact
            # match. A drive can be mounted with case. Then both spellings can
            # exist, and the spelling that was asked for is the correct one.
            if [ "$name" = "$comp" ]; then pick=$name; break; fi
            if [ -z "$pick" ] && [ "${name,,}" = "$lc" ]; then pick=$name; fi
        done
        # If no file on the disk has that name, keep the name that was asked
        # for. The function reports a spelling. It does not say that the path
        # exists.
        out="$out/${pick:-$comp}"
    done

    if [ "$had_dot" = 0 ]; then shopt -u dotglob; fi
    if [ "$had_null" = 0 ]; then shopt -u nullglob; fi
    printf '%s' "$out"
}

# ---------------------------------------------------------------------------
# Repository helpers
# ---------------------------------------------------------------------------

# The top of the working tree. If there is none, a fatal error that names the fix.
dr_repo_root() {
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null) || dr_die \
        "$PWD is not a git repository" \
        "Draugr works on one repository at a time. The sandbox gets a clone of it." \
        "Run 'git init' here, or cd into your project." \
        "If you want Draugr to create a repository, set DRAUGR_ON_MISSING_REPO and run dr-init."
    # ONE spelling, for each case that you used with cd. git reports the path as
    # you typed it. DR_REPO is the key for the trust record, the kit stamp, and
    # the sandbox name. Thus the case change occurs here, one time, and not in
    # each of them.
    dr_path_canon_case "$root"
}

# If there is no repository, or no commit yet, the function prints nothing and
# succeeds. In both cases, git exits with 128. Each caller here reads "no
# branch" as an answer, not as a fault. Without the `|| true`, this stops each
# caller that runs with `set -e`, and all callers do. It did exactly that
# before, when dr-init got a directory that was not yet a repository.
dr_repo_branch() {
    git -C "${1:-$PWD}" rev-parse --abbrev-ref HEAD 2>/dev/null || true
}

dr_repo_is_clean() {
    [ -z "$(git -C "${1:-$PWD}" status --porcelain 2>/dev/null)" ]
}

# dr_last_commit_line: "<short hash> <subject>" for one revision, cut to fit.
#
# It exists for the reminder in dr-status. Coming back to a project after a
# month, the question is "where was I", and a branch name does not answer it.
#
# THE HOST REVISION, and that is the whole choice. dr-status must not ask the
# mound: a question starts a stopped one, and a report must not act. What this
# repository knows about the mound is <remote>/<branch>, which is only true as
# of the last dr-sync, and the unmerged and unsent rows already report that
# difference. HEAD is free, always true, and the place where you commit.
#
# 80 COLUMNS OF SUBJECT, and the first line only. `%s` is already the first line
# of the message, so a body cannot reach this however long it is. A longer
# subject is cut to 79 and ends in one ellipsis, so the whole stays 80, it is
# still one line in a terminal, and it says that it was cut. The cut counts
# characters and not bytes under a UTF-8 locale, which every caller has.
#
# A repository with no commit prints nothing and returns 1. dr-init makes such a
# repo in its create modes, and a status screen must not show an error there.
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
# The order of precedence, from lowest to highest:
#   built-in defaults -> user config -> project config -> project-local -> env -> flags
#
# The code records the source of each key. Thus dr-config can answer "why does
# it do that". The current shell sources the layers, because only then do their
# assignments take effect. The code compares the keys before and after each
# source, and that difference tells which layer set each key.
# ---------------------------------------------------------------------------

DR_CONFIG_USER="${DRAUGR_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/draugr}"
DR_TRUST_FILE="$DR_CONFIG_USER/trusted"

# The local bindings table lives beside trusted. Both files control
# what the mound can reach.
DR_NAMES_FILE="$DR_CONFIG_USER/names"

# The agents that sbx can run. Draugr has a module for two of them, in
# lib/agents/. The other eight get default.sh, because Draugr has no specific
# knowledge of them.
#
# The list is data, not text in the docs, because the code BUILDS the argument
# key of each agent from it. To give a new agent its key, add the agent here.
# No other change is necessary.
DR_AGENTS=(claude codex copilot cursor docker-agent droid gemini kiro opencode shell)

# dr_agent_args_key <agent>: the argument key for that agent.
#
# The key is in uppercase, and "-" becomes "_". The reason is that docker-agent
# is a legal agent name, but DRAUGR_AGENT_ARGS_DOCKER-AGENT is not a legal
# variable name. In the first set of tr, a "-" at the end is a literal and not a
# range. Thus the two sets are 'a-z-' and 'A-Z_', and they have the same length.
#
# This function is above DR_KEYS, not next to the similar functions. The reason
# is that the code calls it to build the array below when the file is sourced.
dr_agent_args_key() {
    printf 'DRAUGR_AGENT_ARGS_%s' "$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
}

# All the keys that Draugr knows. dr-config goes through this list, and
# dr-doctor compares the configuration with it. If a configuration file has an
# unknown DRAUGR_* key, Draugr reports it and does not ignore it.
DR_KEYS=(
    DRAUGR_AGENT DRAUGR_AGENT_ARGS DRAUGR_AGENT_CONTINUE DRAUGR_ATTACH DRAUGR_SANDBOX DRAUGR_MEMORY DRAUGR_CPUS DRAUGR_CLONE
    DRAUGR_TEMPLATE DRAUGR_KIT DRAUGR_KIT_STORE DRAUGR_MOUNTS
    DRAUGR_WIN_PUBLISH DRAUGR_WIN_REACH DRAUGR_WSL_REACH
    DRAUGR_MODEL DRAUGR_MODEL_URL DRAUGR_MODEL_FAST
    DRAUGR_ENV
    DRAUGR_DATA DRAUGR_DATA_PUSH DRAUGR_DATA_PULL DRAUGR_DATA_DELETE DRAUGR_DATA_CHMOD
    DRAUGR_DATA_DIFF_MAX
    DRAUGR_BRANCH DRAUGR_REMOTE DRAUGR_REQUIRE_CLEAN DRAUGR_AUTO_SYNC DRAUGR_ON_MISSING_REPO
    DRAUGR_STOP_ON_EXIT
    DRAUGR_MEM_SYNC DRAUGR_MEM_STORE DRAUGR_MEM_TRANSCRIPTS
    DRAUGR_PLUGIN_STORE
    DRAUGR_INCOMING_MAX_FILES DRAUGR_INCOMING_MAX_SIZE
    DRAUGR_ARCHIVE_MAX
    DRAUGR_REQUIRES DRAUGR_EXCLUSIVE DRAUGR_LINGER
    DRAUGR_SCAN DRAUGR_SCAN_PATTERNS DRAUGR_SCAN_FAIL
    DRAUGR_FORGE DRAUGR_FORGE_NOSCAN DRAUGR_FORGE_LAYERS DRAUGR_FORGE_EXPORTS
)

# One DRAUGR_AGENT_ARGS_<AGENT> for each agent. The loop adds them, so that
# nobody types them.
#
# These are the only keys with NO built-in default, on purpose. _dr_defaults
# does not set them. Thus an empty value that is set stays different from a
# value that is not set. A user can want "no arguments for codex, whatever the
# general key says". The user writes that as DRAUGR_AGENT_ARGS_CODEX="".
for _dr_a in "${DR_AGENTS[@]}"; do
    DR_KEYS+=("$(dr_agent_args_key "$_dr_a")")
done
unset _dr_a

# The -g is necessary. A caller can source this file from a function, and
# each bats test does. Then a plain `declare -A` limits the array to that
# function. The array is lost when the function returns. A later
# DR_ORIGIN[DRAUGR_KIT]= is then a subscript of an *indexed* array, that is,
# arithmetic on the string ".draugr/kit".
declare -gA DR_ORIGIN=()

# The value of the general DRAUGR_AGENT_ARGS before a key for one agent
# replaced it, the origin of that value, and the key that replaced it. All three
# are empty if no replacement happened. dr-doctor reports the combination,
# because you cannot see it in another way: the replacement overwrites both the
# value and its origin. See the comment at the swap.
DR_AGENT_ARGS_REPLACED=
DR_AGENT_ARGS_REPLACED_FROM=
DR_AGENT_ARGS_REPLACED_BY=

# Configuration layers that exist on the disk, but that Draugr did NOT source,
# because they are not trusted. Without this list, a skipped layer looks the
# same as a layer that set nothing. dr-config reads the list and says so. You
# then know why the value that you wrote is not in the table. The -g is
# necessary for the same reason as above.
declare -ga DR_UNTRUSTED=()

# The keys that a skipped layer NAMED, out of the list below. One line each,
# "<key> <file>", because a key can be named in both repo layers.
declare -ga DR_UNTRUSTED_KEYS=()

# DR_KEYS_RETIRED: a key that USED to work, and the key that replaces it.
#
# WHY THIS EXISTS. Nothing in Draugr reports an unknown DRAUGR_* key. A test in
# the 0.12.0 cycle showed it: with the installed copy one version behind,
# DRAUGR_AGENT_CONTINUE=true was accepted, did nothing, and exited 0 -- no row
# in dr-config, no warning. The comment above DR_KEYS claims otherwise and is
# wrong. So a renamed key would quietly stop being read, a mound would come up
# with no published port or no reachable port, and nothing would say why.
#
# THE FORMAT is "<new key>|<one sentence>". The part before the pipe is the key
# to use, and the sentence says anything the reader needs beyond the name. A
# key that SPLIT into two names its behaviour-preserving replacement first, and
# the sentence names the other one, because the reader has to choose.
#
#     [DRAUGR_OLD_NAME]="DRAUGR_NEW_NAME|it did X, so DRAUGR_NEW_NAME is the same thing."
#
# IT IS EMPTY, and that is deliberate. The mechanism lands and is tested before
# any key is retired, so that no working tree exists in which a key was renamed
# and this refusal was not there to catch it. dr_config_require_resolved reads
# it; tests/config.bats drives it with a fixture entry.
declare -gA DR_KEYS_RETIRED=(
    [DRAUGR_PORTS]="DRAUGR_WIN_PUBLISH|it published a port of the mound where Windows could reach it, which is what DRAUGR_WIN_PUBLISH does."
    [DRAUGR_HOST_PORTS]="DRAUGR_WSL_REACH|it opened the WSL machine's address, so DRAUGR_WSL_REACH is the same behaviour. For a port on WINDOWS, which it could never reach, use DRAUGR_WIN_REACH."
)

# Each retired key that something set, and where it came from. "<key> <origin>",
# the same shape as DR_UNTRUSTED_KEYS, because a key can be set in more than one
# layer and the LAST one wins, exactly as DR_ORIGIN works for a live key.
declare -gA DR_RETIRED_FROM=()

# DR_KEYS_BOUNDARY: the keys that decide what the mound may reach, what leaves
# your host, and what Draugr refuses.
#
# WHY THIS LIST EXISTS. A configuration layer that Draugr declines to source is
# reported (dr_trust_check says so on every command), and the run continues with
# the values of the layers below it. Those are not "the safe values": they are
# the values of somebody else. Measured with a throwaway repo whose .draugr.conf
# asked for one mount, its own kit and DRAUGR_EXCLUSIVE=true, none of it
# trusted. What was in force was a DIFFERENT mount and a DIFFERENT kit from
# ~/.config/draugr/config, and exclusive=false from the built-in default. A
# different kit is a different set of network rules. `dr-up` would have built
# that mound.
#
# So for these keys, "the file was skipped" is not an answer, and the commands
# that ACT stop until it is resolved. The ones that only report do not: a
# command you run to see the state has to work in the state you are looking at.
# That split follows D4 (fatal on create, never on destroy), and it is the
# DEFAULT here, with the reporting commands named, so that a command written
# later inherits the refusal rather than having to remember it.
#
# A key belongs here when a wrong value weakens a boundary. DRAUGR_AGENT does
# not: the wrong agent is obvious the moment it starts. DRAUGR_REQUIRE_CLEAN
# does not either: its default is the strict value and no lower layer can make
# it looser than "refuse to start on a dirty tree".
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
)

# The commands that this gate does NOT stop. They print everything it has to
# say and carry on. Two reasons, and they are different reasons:
#
#   they only report       A command you run to see the state has to work in
#                          the state you are looking at. Otherwise the way out
#                          of a bad configuration is hidden behind it.
#
#   they only take away    D4, and the same reasoning as F09's "or
#                          destroying": refusing to remove a mound because a
#                          configuration file is not trusted TRAPS you. The
#                          keys below decide what a mound may reach; none of
#                          them decides anything about taking one away.
#                          `dr-up --recreate` is not here, because it builds
#                          one afterwards.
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

    # "Resume the last session", whatever the configured agent calls that.
    #
    # It is a separate key because DRAUGR_AGENT_ARGS holds the flags of the
    # AGENT, written as the agent spells them. A --continue there is the
    # spelling of Claude Code, and a codex mound fails at each attach on it.
    # This key holds the INTENTION, and lib/agents/<agent>.sh holds the
    # spelling. Thus one value in ~/.config/draugr/config works for every
    # agent whose words Draugr knows.
    DRAUGR_AGENT_CONTINUE=

    # ssh | sbx: how dr-go and dr-shell get a terminal in the mound.
    #
    # The default is ssh, because only with ssh does Ctrl-Z work. sbx.exe is a
    # WINDOWS binary that WSL interop runs. If you suspend it, you suspend the
    # relay, not a process in the sandbox. The session then stops and fails
    # after some seconds with "inspect exec: context deadline exceeded". Tests
    # on sbx 0.37.1 showed both results.
    #
    # Over ssh, the remote pty does its own job control. Ctrl-Z stops the agent
    # and gives you a shell in the mound, and fg takes you back. That is the
    # reason that Draugr runs in WSL.
    DRAUGR_ATTACH=ssh

    DRAUGR_SANDBOX=              # empty => draugr-<repo leaf>
    DRAUGR_MEMORY=               # empty => sbx default (50% of host RAM, max 32 GiB)
    DRAUGR_CPUS=                 # empty => sbx default (all)
    DRAUGR_CLONE=true
    DRAUGR_TEMPLATE=
    # A LIST, with spaces between the items. sbx accepts --kit more than one
    # time and merges the results. Thus the items add to each other. They do
    # not replace each other.
    DRAUGR_KIT=.draugr/kit
    DRAUGR_KIT_STORE="$DR_CONFIG_USER/kits"

    # WHICH MACHINE EACH OF THESE THREE MEANS, because "host" meant all of them
    # and cost a whole evening. Draugr runs in WSL, on Windows, and drives
    # sandboxes that are neither.
    #
    # Ports the MOUND listens on, published so that WINDOWS can reach them.
    # "8080:80" is Windows 8080 to mound 80. They are on the Windows loopback,
    # so a browser there reaches them and curl inside WSL does not. sbx fixes
    # these when it CREATES the mound, so a change needs dr-up --recreate, or
    # dr-ports during a session.
    DRAUGR_WIN_PUBLISH=

    # Ports on WINDOWS that the mound may connect to, at Windows 127.0.0.1.
    # A mound reaches those only through its own proxy, as host.docker.internal,
    # so raw TCP never works and an HTTP client finds the proxy by itself. This
    # is the route to the forge, whose ssh forward is pinned on 18022.
    DRAUGR_WIN_REACH=

    # Ports on the WSL machine that the mound may connect to. Only port
    # numbers: each dr-up finds the address again, and Draugr never stores it,
    # because WSL gets a new one at every boot. The service must listen on
    # 0.0.0.0, because this address is not its loopback.
    DRAUGR_WSL_REACH=
    DRAUGR_MOUNTS=

    # The OWN model of the agent, for when it must not be the cloud of its
    # vendor. The default is empty. Then nothing changes in how the agent
    # connects to its service.
    DRAUGR_MODEL=
    # Where that model is served. It is a port number on THIS machine, or a
    # full URL. Each attach finds the address of a port again, because the
    # address changes after a reboot. Draugr uses a URL exactly as written.
    # The default is the query-only proxy in share/ollama-proxy, not port 11434
    # of Ollama. The reason is that the port of Ollama for inference also
    # serves DELETE /api/delete.
    DRAUGR_MODEL_URL=11435
    # The fast, low-cost model for background work. Empty means "the same as
    # DRAUGR_MODEL". Two models are faster only if both stay in memory. If the
    # second model removes the first from memory, the reloads cost more time
    # than the smaller model saves.
    DRAUGR_MODEL_FAST=
    # Any environment variables for the session of the agent, as NAME=value
    # pairs with spaces between them. Use this for each value that has no
    # Draugr key. It was written for the context limit of a local model. The
    # variable for that limit has no documentation, and its name can change.
    DRAUGR_ENV=

    DRAUGR_DATA=
    DRAUGR_DATA_PUSH=auto
    DRAUGR_DATA_PULL=manual
    DRAUGR_DATA_DELETE=false
    DRAUGR_DATA_CHMOD=D755,F644

    # The maximum size of one file for `dr-data diff`, in bytes. Data files are
    # often very large, and a real diff of a 4 GB CSV helps nobody. Thus for a
    # larger file, the command reports the name and the size, not the content.
    # 256 KB is enough for the scripts and configuration files that you read
    # carefully.
    DRAUGR_DATA_DIFF_MAX=262144

    # THE CEILING ON EVERYTHING THAT ARRIVES FROM A MOUND: a data pull, a
    # memory export, a Codex plugin build. One pair of keys, because all three
    # write onto this host and a limit for each channel is three limits to keep
    # in step. The defaults are far above every real data set, memory store and
    # plugin library measured in this project, so reaching one means something
    # surprising arrived, and the refusal names the key. Empty, or 0, is no
    # limit at all, which is a decision you are allowed to make. The size takes
    # K, M, G and T; a bare number is bytes. dr_incoming_within_limits says
    # what this does and does not prevent.
    DRAUGR_INCOMING_MAX_FILES=100000
    DRAUGR_INCOMING_MAX_SIZE=8G

    # The size limit that dr-archive export applies before writing.
    # --max-size changes it for one run. --no-data leaves out project data.
    DRAUGR_ARCHIVE_MAX=2G

    DRAUGR_BRANCH=               # empty => the branch currently checked out
    DRAUGR_REMOTE=draugr
    DRAUGR_REQUIRE_CLEAN=true
    DRAUGR_AUTO_SYNC=true

    # Off by default. Users expect the mound to continue to run. A stop also
    # breaks a workflow that the kit format supports on purpose.
    # publishedPorts and startup commands exist, so that a mound can SERVE
    # something, and a stop ends that service. A test on one machine showed
    # this: a running mound uses about 1.4 GB. A cold start takes 4.2s, and a
    # start of a running mound takes 0.36s. Turn it on for a project that
    # serves nothing. Do not make it the default.
    DRAUGR_STOP_ON_EXIT=false

    # What to do when you give Draugr a directory that is not a repository.
    # The default is "fail". A new git repo in the directory of a user is a
    # real change. Draugr must not make it because of a typing error in a path.
    #   fail              refuse, and tell the other choices
    #   create-add-all    init and commit all files ("I forgot to git init")
    #   create-data-only  init with a .gitignore of "*", so git tracks no file
    #                     and all files go through DRAUGR_DATA
    DRAUGR_ON_MISSING_REPO=fail

    DRAUGR_MEM_SYNC=auto
    DRAUGR_MEM_STORE="${XDG_DATA_HOME:-$HOME/.local/share}/draugr/memory"
    # How much of the CONVERSATION goes with the memory. The two are different
    # things. The memory is what the agent learned, and it is small. The
    # transcript is the conversation itself, and it is large. In this project one
    # transcript measured 180 MB against 184 KB of memory. A recreate without
    # the transcript loses the conversation, and the memory cannot bring it
    # back. Thus the amount is a choice, and not a fixed answer.
    #   off      the memory only. What Draugr did before this key existed
    #   newest   the memory, the newest transcript, and the files of that
    #            session. That is the one that `--continue` reads
    #   all      the memory and every transcript
    # `all` grows the store, and the disk of WSL does not give the space back.
    DRAUGR_MEM_TRANSCRIPTS=newest

    # The plugin library that dr-plugin manages. It is on a Windows drive, so
    # that a mound can mount it. The default is empty, and then the feature is
    # off. The memory store has a good default location, but this directory
    # has none. It must be mountable into a mound, and $HOME in WSL is not.
    # See docs/CLAUDE_PLUGINS.md.
    DRAUGR_PLUGIN_STORE=

    # Run-state dependencies: other repositories whose mounds must be RUNNING
    # before the mound of this repository is useful. If it is empty, the
    # feature is off. Draugr writes no claim and makes no directory, and dr-up
    # does the same as before. See docs/DEPENDENCIES.md.
    DRAUGR_REQUIRES=

    # Draugr reads the next two keys from the configuration of the DEPENDENCY,
    # never from the configuration of the consumer. Both keys tell what type
    # of resource the mound of this repository is. Exclusive use is a property
    # of the resource. A gateway in front of one desktop is exclusive. A
    # database with a queue is not. If each consumer decides, one careless
    # repository can break it.
    DRAUGR_EXCLUSIVE=false

    # How long a mound that runs AS A DEPENDENCY continues to run after its
    # last user leaves. The time is not in seconds. The resource that this was
    # written for takes minutes to boot, and a dr-up --recreate must not cost
    # that time. "off" keeps it running until somebody stops it. Draugr never
    # stops a mound that you started yourself.
    DRAUGR_LINGER=10m

    DRAUGR_SCAN=true
    DRAUGR_SCAN_PATTERNS=".env *.pem *.key id_rsa id_ed25519 credentials.json secrets.*"
    DRAUGR_SCAN_FAIL=block

    # The name of the forge VM, and the ONLY switch of the forge. Empty means
    # that there is no forge, and that is correct for almost all users. The
    # forge is a Windows 11 VM for builds of Windows software, controlled
    # through AppSandbox. About one user in a hundred needs it. While this is
    # empty, dr-forge refuses all actions. Thus nobody turns on the feature
    # by accident.
    #
    # It is the name of a VM, not a path. The VM is the item that exists on
    # both sides of the boundary. AppSandbox knows it by name, and so does the
    # tunnel supervisor. See docs/FORGE.md.
    DRAUGR_FORGE=
    DRAUGR_FORGE_EXPORTS=

    # The Defender state that you declare for the guest, and that dr-forge
    # init CHECKS and reports. SEMICOLONS go between the paths. A Windows path
    # can contain spaces but not semicolons. For the same reason, Windows uses
    # semicolons in PATH. Empty declares nothing, and that is the correct
    # default. init is general. Only the project knows which directories are
    # build output and do not need a scan.
    #
    # DRAUGR NEVER CHANGES DEFENDER, and no file here holds a command that
    # does. lib/forge/guest/reduce-churn.ps1 has the measured reason, and
    # docs/CONFIG.md says how to make the change yourself.
    DRAUGR_FORGE_NOSCAN=
    # Where dr-layer keeps the disk layers of the forge. Empty means
    # C:\ForgeLayers, which is the default of layer.ps1. The two values must
    # stay the same text. If this file sends the value, the output shows it
    # as a choice of a user, not as the default. Use your FASTEST disk, not
    # your largest. Each read goes through the chain. Thus the frozen parents
    # that hold Windows, Visual Studio, and the engine get the most reads. A
    # store on each drive is normal. The engine layers are the large ones.
    DRAUGR_FORGE_LAYERS=
}

# --- how the code finds the source of each key ------------------------------
#
# Both helpers below use the *indirect expansion* of bash. When $k holds the
# string "DRAUGR_AGENT", then:
#
#     ${!k}     is the value of the variable that $k NAMES, that is, $DRAUGR_AGENT
#     ${!k-}    the same, but empty and not an error if it is not set
#     printf -v NAME  writes into the variable NAME, and does not print
#
# With them, the code can loop over DR_KEYS and read or write each key by name.
# It needs no case statement with 23 branches.

# Copy each current key into a second set of variables with a prefix.
# _dr_snapshot_into _DR_PREV_ saves $DRAUGR_AGENT as $_DR_PREV_DRAUGR_AGENT, and
# the same for all keys. That is the "before" state.
_dr_snapshot_into() {
    local prefix=$1 k
    for k in "${DR_KEYS[@]}"; do
        printf -v "${prefix}${k}" '%s' "${!k-}"
    done
}

# _dr_retired_scan <origin>: record each retired key that is set NOW as coming
# from <origin>.
#
# ${!old+set} is set-ness, not emptiness, on purpose. DRAUGR_WSL_REACH= in a
# file is still a reader who believes that line does something, and the refusal
# is about that belief rather than about the value. It is the same distinction
# STEP 1 of dr_load_config draws for the environment.
#
# FIRST WINS, and that is not the rule DR_ORIGIN uses for a live key.
#
# This asks "is it set now", which after the environment sets it is true
# following every layer. With last-wins, a key exported in the shell was
# reported as coming from whichever file was sourced last -- a file that does
# not mention it. Measured by running it, after the unit tests missed it.
#
# So the environment is scanned before any file and keeps its attribution, and a
# layer claims a key only when nothing has claimed it yet. Every origin then
# names somewhere that really does set the key, which is all the message needs.
# A key set in two layers names the broader one first, and the next run names
# the next.
_dr_retired_scan() {
    local origin=$1 old
    for old in "${!DR_KEYS_RETIRED[@]}"; do
        [ -n "${!old+set}" ] || continue
        [ -z "${DR_RETIRED_FROM[$old]+set}" ] || continue
        DR_RETIRED_FROM[$old]=$origin
    done
}

# Compare the current state with the saved "before" state. Each key that
# changed gets the layer that the code sourced last as its source. Thus a
# configuration file that sets three keys is the source of exactly those
# three. With this, `dr-config` can tell where each value came from.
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

# dr_name_is_name <text>: does this name need no quotes?
#
# Allow lowercase letters, digits, "_" and "-". Require a letter or
# digit first. The table and command line use the same name.
dr_name_is_name() {
    case "${1:-}" in
        ''|*[!a-z0-9_-]*) return 1 ;;
        [!a-z0-9]*)       return 1 ;;
    esac
    return 0
}

# dr_name_value_oneline <value>: can the table preserve this value?
#
# A newline starts a second binding. Tabs and carriage returns can
# change a value. The reader also strips whitespace at either end.
# Reject values with these characters before writing the table.
#
# The loader and dr-name set share this test. The command explains
# the value error while the loader also reports the line number.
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
    # `|| [ -n "$line" ]` so that a last line with no newline is still a line.
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        # Strip a carriage return from a Windows line ending.
        line=${line%$'\r'}
        case "$line" in
            ''|'#'*|[[:space:]]*'#'*) continue ;;
        esac

        # `read` puts the rest of the line into the last variable. Thus a path
        # with a space survives whole, and trailing whitespace does not.
        read -r type name value <<< "$line"
        [ -n "$type" ] || continue
        if ! dr_name_is_name "${name:-}"; then
            DR_NAME_BAD+=("$DR_NAMES_FILE:$n: not a usable name: ${name:-(none)}")
            continue
        fi

        # Report duplicate names so that the loader cannot silently choose one.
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
    # A second `local`, because ${!key} in the same one reads $key before that
    # assignment has taken effect.
    local raw=${!key:-}
    # The cheap test first: almost no key holds a reference, and this runs for
    # every key on every command.
    case "$raw" in *@*) ;; *) return 0 ;; esac

    # `parts` and not `out`: dr_agent_known and dr_shquote use a STRING called
    # out, and one array of that name anywhere in this file makes shellcheck
    # read both of those as a misused array.
    local -a items=() parts=()
    local item head tail
    if [ "$shape" = single ]; then items=("$raw"); else read -ra items <<< "$raw"; fi

    # Split one item into the field a name may occupy and the rest, resolve the
    # field, and put the item back together.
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
        has-space)    printf 'the path holds a space, and this key is whitespace-separated' ;;
        wrong-type:*) printf 'bound as %s, needed as %s' "$(printf '%s' "${1#wrong-type:}" | cut -d: -f1)" \
                             "$(printf '%s' "${1#wrong-type:}" | cut -d: -f2)" ;;
        *)            printf '%s' "${1:-unknown}" ;;
    esac
}

# dr_load_config [repo-root]
# Sets each DRAUGR_* variable and DR_ORIGIN. Call it one time in each process.
dr_load_config() {
    local repo=${1:-}

    # STEP 1: save each value that came from the environment.
    #
    # DRAUGR_AGENT=codex dr-go  must win over each configuration file. But the
    # code sources those files next, in this shell, and they overwrite the
    # value. Thus save the values of the environment now, and put them back at
    # the end.
    #
    # A retired key that came from the ENVIRONMENT, recorded before any file is
    # sourced. After sourcing, a value a file set looks exactly like an exported
    # one, and the reader would be sent to the wrong place.
    DR_RETIRED_FROM=()
    _dr_retired_scan "the environment"

    # ${!k+set} is "set" only when the variable that $k NAMES exists, even if
    # it is empty. ${!k:+set} is different: it treats an empty value as
    # missing. DRAUGR_WIN_PUBLISH= in the environment means "no ports" on purpose.
    local k envk had_env=()
    for k in "${DR_KEYS[@]}"; do
        if [ -n "${!k+set}" ]; then
            envk="_DR_ENV_$k"                # for example "_DR_ENV_DRAUGR_AGENT"
            printf -v "$envk" '%s' "${!k}"
            had_env+=("$k")
        fi
    done

    # STEP 2: set the built-in defaults, and record them as the source.
    _dr_defaults
    local key
    for key in "${DR_KEYS[@]}"; do DR_ORIGIN[$key]="built-in default"; done
    DR_UNTRUSTED=()

    # STEP 3: source each configuration file in turn, the lowest precedence
    # first. Save the state before and after each file, to find the keys that
    # it changed.
    #
    # ${repo:+VALUE} expands to VALUE only when $repo is not empty. Outside a
    # repository, those two items become empty strings, and the loop skips
    # them. (It is the opposite of the ${VAR:-default} form.)
    local layer
    for layer in \
        "$DR_CONFIG_USER/config" \
        "${repo:+$repo/.draugr.conf}" \
        "${repo:+$repo/.draugr.local.conf}"
    do
        if [ -z "$layer" ] || [ ! -f "$layer" ]; then
            continue
        fi
        # Do not source a project configuration that the user did not see.
        # This does `continue` and does not stop. The code skips a file that
        # is not trusted, and the run continues with the next layers. Record
        # the skipped files, so that the end of the output can report them.
        # The user reads the end.
        dr_trust_check "$layer" || { DR_UNTRUSTED+=("$layer"); continue; }

        _dr_snapshot_into _DR_PREV_
        dr_debug "sourcing $layer"
        # "." is `source`. It runs the file in THIS shell, so that its values
        # stay. (A subprocess changes only its own copy.)
        # shellcheck disable=SC1090  # the path is known only at runtime
        . "$layer" || dr_die "$layer failed to load" "Check it with: bash -n $layer"
        _dr_attribute _DR_PREV_ "$layer"
        _dr_retired_scan "$layer"
    done

    # STEP 3b: which boundary keys did a skipped layer NAME?
    #
    # Read, never sourced. The whole point of skipping the file is that running
    # it is the thing Draugr will not do, so this reads the text: an assignment
    # at the start of a line, with or without `export`, with or without leading
    # space. The `=` is part of the pattern, so DRAUGR_KIT_STORE= is not read as
    # DRAUGR_KIT=.
    #
    # A grep can be fooled: a value built with eval, a key set inside a case.
    # That costs the DETAIL, not the warning: dr_trust_check already said the
    # file was not read, on every command. What this adds is the sentence that
    # names what is therefore not what you asked for.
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

        # A RETIRED key in a skipped layer, read as text for the same reason.
        #
        # _dr_retired_scan asks whether the VARIABLE is set, which can only
        # answer for a file that was sourced. A skipped file is never sourced,
        # so nothing there has ever set the variable, and that scan is blind to
        # it by construction.
        #
        # Before the rename both of these keys were in DR_KEYS_BOUNDARY, so the
        # loop above named them and the gate stopped. They are now in neither
        # list. Without this, a legacy project file that Draugr declined to read
        # is passed over in silence, and the mound is built from the machine
        # configuration instead -- which is the one thing DR_KEYS_BOUNDARY
        # exists to refuse. The sharp case is a project that narrows a
        # machine-wide allow, DRAUGR_HOST_PORTS="", because what it asked for is
        # LESS than what it then gets.
        #
        # Same anchor as above, so a commented example still sets nothing and
        # still triggers nothing. First-wins, like _dr_retired_scan: a key the
        # environment or a sourced file already claimed keeps that origin,
        # because that is the one the reader has to edit.
        for layer in "${DR_UNTRUSTED[@]}"; do
            for old in "${!DR_KEYS_RETIRED[@]}"; do
                [ -z "${DR_RETIRED_FROM[$old]+set}" ] || continue
                grep -qE "^[[:space:]]*(export[[:space:]]+)?$old=" "$layer" 2>/dev/null ||
                    continue
                DR_RETIRED_FROM[$old]="$layer (which Draugr did not read)"
            done
        done
    fi

    # STEP 4: put the values of the environment back on top, and record the
    # environment as their source. The length test is for bash 4.3 and older.
    # There, with `set -u`, the expansion of an empty array is an error.
    if [ ${#had_env[@]} -gt 0 ]; then
        for k in "${had_env[@]}"; do
            envk="_DR_ENV_$k"
            printf -v "$k" '%s' "${!envk}"
            DR_ORIGIN[$k]="environment"
        done
    fi

    # Defaults that come from the repo. The code sets them only if they are
    # still not set.
    if [ -z "$DRAUGR_BRANCH" ] && [ -n "$repo" ]; then
        DRAUGR_BRANCH=$(dr_repo_branch "$repo")
        DR_ORIGIN[DRAUGR_BRANCH]="detected (current branch)"
    fi
    if [ -z "$DRAUGR_SANDBOX" ] && [ -n "$repo" ]; then
        DRAUGR_SANDBOX=$(dr_sandbox_name "$repo")
        DR_ORIGIN[DRAUGR_SANDBOX]="derived from repo name"
    fi

    # STEP 5: DRAUGR_AGENT now has its final value. Find the values that
    # depend on the agent. This step must be last. The layers decide the
    # agent, and an earlier step uses the wrong layer.

    # DRAUGR_AGENT_ARGS holds the flags of the AGENT. "--continue" is a flag of
    # Claude Code, and "resume --last" is a flag of Codex. Neither has a meaning
    # for the other agent. Thus one value for the full machine is wrong when
    # you use a second agent. You cannot prevent this by hand. A shell
    # condition in ~/.config/draugr/config does not work. That layer is sourced
    # BEFORE the project layer, so $DRAUGR_AGENT still has the default then.
    #
    # Thus there is a key for each agent. It REPLACES the general key, and does
    # not add to it. .draugr/kit.<agent>/ uses the same rule against
    # .draugr/kit/.
    #
    # Use ${!k+set}, not ${!k:+set}. An empty DRAUGR_AGENT_ARGS_CODEX means
    # "nothing for codex" on purpose. It must win over a general value.
    local _ak; _ak=$(dr_agent_args_key "$DRAUGR_AGENT")
    if [ -n "${!_ak+set}" ]; then
        # Keep the value of the general key, and its origin, before the
        # replacement hides both. dr-doctor needs them to tell a deliberate
        # value for one agent from one that threw a project value away in
        # silence.
        #
        # A user found this. The user put DRAUGR_AGENT_ARGS=--continue in the
        # .draugr.conf of a repo, ran dr-go, and did not get the conversation
        # back. The file was trusted, and Draugr read it. But a
        # DRAUGR_AGENT_ARGS_CLAUDE in the machine-wide configuration, written
        # for the plugin seed, replaced it. That happened in each repo on the
        # machine, because this swap comes AFTER Draugr reads all the layers,
        # when it knows DRAUGR_AGENT. Thus a key of the user for one agent
        # replaces a general key of the project, against the usual order of
        # the layers.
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

    # STEP 6: resolve references in the final values.
    # Run after the environment overrides so that DRAUGR_WSL_REACH=@db
    # dr-up works. Leave any refusal to dr_config_require_resolved so
    # that dr-config can still report problems.
    dr_name_resolve_all

    dr_agent_load
}

# ---------------------------------------------------------------------------
# Agent modules
#
# Draugr does the same work for each agent. The exception is the private file
# layout of an agent. Today that means memory, and almost nothing else. That
# knowledge is in lib/agents/<agent>.sh, not in a case statement in each
# command. It is the part that is most likely to be wrong. The agents do not
# document it. It comes from tests, not from a published source, and it changes
# with no notice. With one file for each agent, a wrong guess about one agent
# cannot break another agent.
#
# lib/agents/default.sh holds the interface. An agent that Draugr did not test
# gets it. That is true for eight of the ten agents of sbx.
# ---------------------------------------------------------------------------

# dr_agent_load: source the module for $DRAUGR_AGENT, or the default module.
#
# The code calls it two times. The first call is at the end of this file, so
# that a command that reads no configuration still has the functions. The
# second call is at the end of dr_load_config, after the layers have their
# final values. A second module defines each function again. Thus each module
# must define ALL the functions. An incomplete module leaves the answers of
# one agent in the session of a different agent.
dr_agent_load() {
    local agent=${DRAUGR_AGENT:-claude} file
    file="$DRAUGR_ROOT/lib/agents/$agent.sh"
    [ -f "$file" ] || file="$DRAUGR_ROOT/lib/agents/default.sh"
    dr_debug "agent module: ${file#"$DRAUGR_ROOT"/}"
    # shellcheck disable=SC1090  # the path is known only at runtime
    . "$file" || dr_die "could not load the agent module $file"
}

# dr_agent_continue_valid: 0 when DRAUGR_AGENT_CONTINUE holds a boolean word.
#
# dr_is_true reads every value that it does not know as false, which is right
# for a key that people write by hand. For this one key that silence is the
# wrong answer, because the obvious mistake is
# DRAUGR_AGENT_CONTINUE="--continue": it names the thing that you want, and it
# then does nothing at all. Thus the false words are listed, and a value that
# is in neither list is a mistake and not a "no".
dr_agent_continue_valid() {
    case "${DRAUGR_AGENT_CONTINUE:-}" in
        ''|false|False|FALSE|no|n|0|off) return 0 ;;
    esac
    dr_is_true "${DRAUGR_AGENT_CONTINUE:-}"
}

# The same test, as a refusal, for the commands that act. dr-doctor reports it
# instead, because the command that finds a fault must not die on it.
dr_agent_continue_check() {
    if dr_agent_continue_valid; then return 0; fi
    dr_die "DRAUGR_AGENT_CONTINUE is '$DRAUGR_AGENT_CONTINUE'" \
        "It is a true/false key, and not the argument itself. Draugr writes the" \
        "argument of the configured agent: --continue for claude, resume --last" \
        "for codex. Use DRAUGR_AGENT_CONTINUE=true, and put the own flags of an" \
        "agent in DRAUGR_AGENT_ARGS." \
        "The value came from ${DR_ORIGIN[DRAUGR_AGENT_CONTINUE]:-an unknown source}."
}

# dr_agent_known: the agents that have a Draugr module, with spaces between them.
#
# The list comes from the directory, not from a list that someone must update.
# Thus to add gemini, you add lib/agents/gemini.sh, and nothing else. "default"
# is not an agent, so the answer does not include it.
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

# dr_config_set_flag <KEY> <value>: the highest precedence, for command-line flags.
dr_config_set_flag() {
    printf -v "$1" '%s' "$2"
    # shellcheck disable=SC2034  # dr-config reads DR_ORIGIN
    DR_ORIGIN[$1]="command-line flag"
}

# People write configuration files by hand. Thus accept each usual spelling of
# "yes". All other values are false, also an empty value and a typing error.
dr_is_true() {
    case "${1:-}" in
        true|True|TRUE|yes|y|1|on) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Trust
#
# To source a file from a cloned repository is to run its code. The first time
# that you accept a project configuration, Draugr records its hash. Draugr does
# not source a file that it did not record. direnv does the same, for the same
# reason.
# ---------------------------------------------------------------------------

# The SHA-256 of a file, with no other text. Linux has sha256sum, and macOS has
# shasum. The code uses the one that exists. Both give the same hash format.
_dr_hash() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        dr_die "no sha256sum or shasum available" "Install coreutils."
    fi
}

# Trust is for the CONTENT, not for the path. The record is "<hash>  <path>". A
# change to a trusted file changes its hash. The file is then not trusted, with
# no message, until you accept it again.
dr_trust_is_trusted() {
    local file=$1
    dr_trust_holds "$file" "$(_dr_hash "$file")"
}

# dr_trust_holds <file> <hash>: is THIS content accepted for that path?
#
# Separate from dr_trust_is_trusted so that a caller which already holds the
# bytes can ask about those bytes instead of about whatever is at the path now.
# A command that reads a file, changes it and then accepts the result has two
# moments where another writer can get in: between the test and the read, and
# between the write and the record. Re-reading the path at each step is what
# makes those moments exploitable; asking about a known hash removes them. See
# dr-migrate, which is the one command that edits a file it then re-trusts.
dr_trust_holds() {
    local file=$1 hash=$2
    [ -f "$DR_TRUST_FILE" ] || return 1
    # Both parts of the record must be canonical. If not, the lookup misses a
    # file that it saw before (see dr_path_canon_case). dr_repo_root changes
    # the usual path. But a file from the command line has the case as typed.
    file=$(dr_path_canon_case "$file")
    grep -qxF "$hash  $file" "$DR_TRUST_FILE" 2>/dev/null
}

# dr_file_mode <file>: the octal mode, or nothing when it cannot be read. It is
# one line and its own function so that a test can answer for it: no filesystem
# reachable from CI reports a mode that did not take.
dr_file_mode() { stat -c %a -- "$1" 2>/dev/null; }

# dr_private_file <file> <what it is>: make it readable by this user alone, and
# SAY SO WHEN THAT DID NOT HAPPEN. Returns 1 then, so the caller decides what it
# costs. Nothing here calls chmod and walks away.
#
# WHY A CHMOD IS NOT ALWAYS A PERMISSION. Measured on this machine
# (tmp/h5-measure.log): under WSL 2 a Windows drive arrives as a 9p mount with
# no `metadata` option, and there chmod is not weakened, it is INERT. A new file
# reports 777 before and after `chmod 600`, a directory stays 777 after
# `chmod 700`, and a file chmodded 644 is still executable to the kernel. The
# file keeps whatever NTFS hands down from its parent instead, and a new file
# under `C:\Temp` inherits `Authenticated Users:(M)`, which is every
# authenticated account on the machine, with WRITE (tmp/h5-acl.log).
#
# TWO QUESTIONS, because either one alone misses a real case:
#
#   - Is the path on a Windows drive at all? Then a mode is not a boundary
#     there however it reports, because a Linux mode binds Linux processes and
#     every Windows process reads the NTFS permissions instead. With
#     `options = "metadata"` in /etc/wsl.conf the mode even reports 600 and
#     still keeps nothing out, which is the case the mode test alone misses.
#   - Did the chmod take? That catches every other filesystem, including ones
#     nobody has measured, without naming any of them.
#
# WRITE IS THE HALF THAT MATTERS for the trust file: a line in it is permission
# for Draugr to SOURCE a .draugr.conf, which is to run shell code without
# asking. Anyone who can add a line can have anything sourced.
#
# THE QUESTION AND THE CHMOD ARE SEPARATE FUNCTIONS, because dr-doctor has to
# ask it and must change nothing while it reports: a chmod is a write, and a
# command you run to look at the state may not alter the state it shows you.
#
# dr_private_why <file>: nothing and 0 when the file is private, and one short
# reason and 1 when it is not.
dr_private_why() {
    local f=$1 real=$1 mode=
    # Resolved first, because HOME itself can be a link onto a Windows drive,
    # and then the path as written says nothing about where the bytes are.
    #
    # -m, NOT -f. -f fails on a path whose last components do not exist, and
    # then the fallback below judges the path as written, which is the link,
    # not where it points. A test showed that: a link to /mnt/d/elsewhere/
    # was reported as a mode problem instead of a Windows drive. -m answers for
    # any path. Where readlink has no -m (macOS), it fails and the path as
    # written is used, which is the old behavior and not worse.
    if command -v readlink >/dev/null 2>&1; then
        real=$(readlink -m -- "$f" 2>/dev/null) || real=$f
    fi
    if dr_path_win "$real" >/dev/null 2>&1; then
        printf 'it is on a Windows drive, where a Linux mode keeps nobody out'
        return 1
    fi
    mode=$(dr_file_mode "$f")
    if [ "$mode" = 600 ]; then return 0; fi
    # Reported apart, because "the mode is 777" and "I could not read the mode"
    # send you to look at different things, and neither one is "it is private".
    if [ -n "$mode" ]; then
        printf 'the mode is %s and not 600, so the chmod did not take' "$mode"
    else
        printf 'the mode of the file could not be read at all'
    fi
    return 1
}

dr_private_file() {
    local f=$1 what=$2 why=
    chmod 600 "$f" 2>/dev/null || :
    # An `if`, not `&&`: an assignment from a failing command substitution is a
    # failing command, and under set -e that ends the script instead of the
    # function.
    if why=$(dr_private_why "$f"); then return 0; fi
    dr_warn "$what is not private: $f"
    dr_warn "  $why"
    dr_private_file_cure
    return 1
}

# The cure, in one place, because both branches above and every caller need the
# same sentence and a second copy of it drifts.
dr_private_file_cure() {
    dr_warn '  Whatever can write such a file decides what it means. Keep this state on a'
    dr_warn '  Linux filesystem: the default is inside your WSL home, and DRAUGR_CONFIG_HOME'
    dr_warn '  is what moves it. docs/SECURITY.md names the locations that work.'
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
    # mv keeps the mode of the SOURCE, so the published file is the 600 one.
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
# With a hash, record THAT and do not read the path. A caller that just wrote
# the file knows the bytes it wrote, and re-reading the path would record
# whatever a concurrent writer put there instead. Without one, read the path, so
# that the ordinary `dr-trust <file>` is unchanged.
dr_trust_add() {
    local file=$1 hash=${2:-}
    # Record the canonical path, so that the lookup above finds it. See
    # dr_path_canon_case.
    file=$(dr_path_canon_case "$file")
    [ -n "$hash" ] || hash=$(_dr_hash "$file")
    mkdir -p "$DR_CONFIG_USER"
    # Remove the old entries for this path, then record the current hash.
    #
    # Use dr_replace_private to replace the trust file with a private copy.
    #
    # Keep || : inside the braces. Under pipefail, grep's status 1 for
    # no matching lines would otherwise report failure after a valid rewrite.
    if [ -f "$DR_TRUST_FILE" ]; then
        { grep -vF "  $file" "$DR_TRUST_FILE" 2>/dev/null || :; } |
            dr_replace_private "$DR_TRUST_FILE" || \
            dr_die "could not rewrite the trust file $DR_TRUST_FILE"
    fi
    printf '%s  %s\n' "$hash" "$file" >> "$DR_TRUST_FILE"
    # Not a bare chmod. A line in this file is permission for Draugr to SOURCE
    # a configuration, and where the mode is inert that permission belongs to
    # anything that can write the file. See dr_private_file.
    if ! dr_private_file "$DR_TRUST_FILE" 'the trust file'; then
        dr_warn '  So this record is not a decision only you can make. dr-doctor repeats this.'
    fi
}

# The configuration of the user needs no trust. The user wrote it. A prompt
# for it teaches users to accept each prompt.
dr_trust_check() {
    local file=$1
    case "$file" in
        "$DR_CONFIG_USER"/*) return 0 ;;
    esac
    dr_trust_is_trusted "$file" && return 0
    dr_warn "did not source $file, because it is not trusted"
    printf '  %sThis file is shell code. To source it is to run it.%s\n' "$_DR_DIM" "$_DR_OFF" >&2
    printf '  %sRead it, then run:  dr-trust %s%s\n' "$_DR_DIM" "$file" "$_DR_OFF" >&2
    return 1
}

# ---------------------------------------------------------------------------
# The shared preamble
# ---------------------------------------------------------------------------

# dr_context: the first step of each command that uses a mound.
#
# It sets DR_REPO (the WSL path) and DR_REPO_WIN (the same repo, in the format
# that sbx.exe requires). It also loads the configuration layers, and they set
# DRAUGR_SANDBOX. The variables here have no `local`, so they go into the scope
# of the caller on purpose.
dr_context() {
    DR_REPO=$(dr_repo_root)
    dr_require_win_path "$DR_REPO"
    # shellcheck disable=SC2034  # the dr-* command that called this reads it
    DR_REPO_WIN=$(dr_path_win "$DR_REPO")
    dr_load_config "$DR_REPO"
    dr_config_require_resolved
}

# dr_config_require_resolved: stop if a skipped layer set a boundary key.
#
# dr_trust_check has already said that a file was not read. This says what that
# MEANS for the keys in DR_KEYS_BOUNDARY: for each one the skipped file names,
# the value that is in force and where it came from. The two are rarely the
# same, and the difference is the whole point: "not read" sounds like "no
# values", and what it really means is "the values of somebody else".
#
# It stops, because the wording of the review is to require resolution before
# activating a security-sensitive configuration, and because the cure is one
# command. Some commands are exempt: see _dr_config_gate_exempt.
dr_config_require_resolved() {
    local entry key file shown=() hints=() headline=
    local problems bad

    # --- a key that was renamed, and is therefore not read -------------------
    #
    # It goes first. The blocks below are about values in force; this one says a
    # line of your configuration does nothing, which is the thing to fix before
    # reading any other complaint.
    if [ ${#DR_RETIRED_FROM[@]} -gt 0 ]; then
        dr_error "${#DR_RETIRED_FROM[@]} setting(s) in this configuration were renamed, and are not read:"
        for key in "${!DR_RETIRED_FROM[@]}"; do
            printf '    %-22s from %s\n' "$key" "${DR_RETIRED_FROM[$key]}" >&2
            entry=${DR_KEYS_RETIRED[$key]}
            printf '      %suse %s%s\n' "$_DR_DIM" "${entry%%|*}" "$_DR_OFF" >&2
            [ "$entry" = "${entry%%|*}" ] ||
                printf '      %s%s%s\n' "$_DR_DIM" "${entry#*|}" "$_DR_OFF" >&2
        done
        printf '  %sA renamed key is not read, and nothing else in Draugr reports one.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        hints+=("Edit the file(s) above, or see them all:  dr-config")
        headline="refusing to act on a configuration that names a renamed key"
    fi

    # --- a layer that Draugr did not read -----------------------------------
    #
    # One line for each key, with the value in force and the layer it came
    # from. The entries are "<key> <file>", so the key is the part before the
    # first space and the file is the rest. A path can hold a space, and a key
    # cannot.
    if [ ${#DR_UNTRUSTED_KEYS[@]} -gt 0 ]; then
        dr_error "${#DR_UNTRUSTED_KEYS[@]} setting(s) that decide what the mound may reach are NOT what the project asked for:"
        for entry in "${DR_UNTRUSTED_KEYS[@]}"; do
            key=${entry%% *}
            file=${entry#* }
            printf '    %-22s in force: %-28s from %s\n' \
                "$key" "$(_dr_show_value "$key")" "${DR_ORIGIN[$key]:-built-in default}" >&2
            shown+=("$file")
        done
        printf '  %sThose files set them, and Draugr did not read them, so it cannot tell%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        printf '  %swhat you asked for. The values above are the ones in force.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        hints+=("Read it, then:  dr-trust ${shown[0]}")
        headline="refusing to act on a configuration Draugr could not read"
    fi

    # --- a name that this host does not bind --------------------------------
    #
    # Report unresolved names here so that skipped configuration files
    # and missing bindings share one refusal and one set of exemptions.
    problems=$(dr_name_problems)
    if [ -n "$problems" ]; then
        dr_error "$(printf '%s\n' "$problems" | grep -c .) reference(s) in this configuration name nothing on this host:"
        while IFS= read -r entry; do
            [ -n "$entry" ] || continue
            key=${entry%% *}; entry=${entry#* }
            printf '    %-22s %-12s %s\n' \
                "$key" "${entry%% *}" "$(dr_name_explain "${entry#* }")" >&2
        done <<< "$problems"
        printf '  %sA name says what the project needs. This host says what it means.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        printf '  %sWhat is bound here:  dr-name list%s\n' "$_DR_DIM" "$_DR_OFF" >&2
        hints+=("Bind it here, then retry:  dr-name set <type> <name> <value>")
        [ -n "$headline" ] || headline="refusing to act on a configuration Draugr could not resolve"
    fi

    # Report invalid rows separately from missing bindings. Both stop
    # commands that need the configuration.
    if [ ${#DR_NAME_BAD[@]} -gt 0 ]; then
        dr_error "${#DR_NAME_BAD[@]} line(s) of $DR_NAMES_FILE cannot be used:"
        for bad in "${DR_NAME_BAD[@]}"; do printf '    %s\n' "$bad" >&2; done
        hints+=("Fix those line(s), or rewrite one:  dr-name set <type> <name> <value>")
        [ -n "$headline" ] || headline="refusing to act on a bindings table Draugr could not read"
    fi

    # An exempt command has said everything above and goes on. Everything else
    # stops here, and names the one command that ends it.
    [ ${#hints[@]} -gt 0 ] || return 0
    if _dr_config_gate_exempt; then
        printf '  %s%s carries on: it changes nothing that these keys decide.%s\n' \
            "$_DR_DIM" "${DR_PROG:-this command}" "$_DR_OFF" >&2
        return 0
    fi
    dr_die "$headline" "${hints[@]}" \
        "Every key and where it came from:  dr-config"
}

# The value of a key for the report above, with a word for empty, because an
# empty line in a table reads as "the tool has nothing to say".
_dr_show_value() {
    local v=${!1:-}
    if [ -z "$v" ]; then printf '(empty)'; else printf '%s' "$v"; fi
}

# dr_context_create: dr_context, for the two commands that can create a repo.
#
# Only dr-up and dr-init call this. All other commands use dr_context, which
# refuses. The reason is the same as for dr-status, which does not start a
# stopped mound. A command that you run to see the state must not change the
# state.
#
# The difficult part is the order. The policy is in the configuration. The
# project configuration is in the directory, and the directory is not yet a
# repository. Thus the code must first load the configuration for a plain
# path, and call dr_load_config EXACTLY ONE TIME. A second call sees the
# values from the first call, and thinks that they came from the environment.
# It then gives them precedence over each configuration file. Thus the code
# loads one time, then acts.
dr_context_create() {
    local dir
    dir=$(git rev-parse --show-toplevel 2>/dev/null) || dir=$PWD
    dr_require_win_path "$dir"
    dr_load_config "$dir"

    # BEFORE dr_repo_create, so that nothing is created when Draugr could not
    # read the configuration it was handed. This is D4's case: a mound, or a
    # repository, built from values nobody established. The file that
    # dr_repo_create may write itself is trusted the moment it is written, so
    # this cannot fire on it.
    dr_config_require_resolved

    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        dr_repo_create "$dir"
    fi

    DR_REPO=$dir
    # shellcheck disable=SC2034  # the dr-* command that called this reads it
    DR_REPO_WIN=$(dr_path_win "$dir")
}

# dr_scan_name_matches <path>: does this name look like a credential file?
#
# ONE MECHANISM FOR TWO QUESTIONS THAT MUST AGREE. dr-scan asks it about the
# untracked files of a repository. dr_repo_create asks it about the files that
# a FIRST COMMIT is about to include. A disagreement between those two is the
# shape of a finding: dr-scan reports only UNTRACKED files, so a credential
# that went into the initial commit is invisible to the scan that exists to
# find it, for ever.
#
# THE PATTERNS ARE SPLIT WITH read -ra, and that is not a style choice.
# `for pat in $DRAUGR_SCAN_PATTERNS` does word splitting AND PATHNAME
# EXPANSION, so each pattern was first matched against the directory the
# command happened to run in. With a `visible.key` next to it, the pattern
# `*.key` became the single word `visible.key`, every candidate was then
# compared with that one name, a `nested/hidden.key` matched nothing, and
# DRAUGR_SCAN_FAIL=block exited 0. `read` does no pathname expansion, so the
# patterns arrive at `case` as patterns.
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

# dr_repo_create <dir>: do what DRAUGR_ON_MISSING_REPO says. For "fail", it is
# a fatal error. It sets DR_REPO_CREATED to the mode that it used. The caller
# then knows that the repository is new, and that the caller must commit the
# files that it writes next. If the repo existed before, the value is empty.
DR_REPO_CREATED=

dr_repo_create() {
    local dir=$1 mode=${DRAUGR_ON_MISSING_REPO:-fail}

    # Make sure that the mode is correct before the code writes a file. A
    # typing error in the value then gives a clean refusal, not half a
    # repository.
    case "$mode" in
        fail) dr_die \
            "$dir is not a git repository" \
            "Draugr works on one repository at a time. The sandbox gets a clone of it." \
            "Run 'git init' here, or set DRAUGR_ON_MISSING_REPO so that Draugr does it:" \
            "  create-add-all     commit the files that are here, then use git as usual" \
            "  create-data-only   track no file; the files go through DRAUGR_DATA" ;;
        create-add-all|create-data-only) : ;;
        *) dr_die "DRAUGR_ON_MISSING_REPO is '$mode'" \
                  "Expected one of: fail, create-add-all, create-data-only." \
                  "It came from ${DR_ORIGIN[DRAUGR_ON_MISSING_REPO]}." ;;
    esac

    git -C "$dir" init -q -b "${DRAUGR_BRANCH:-main}" \
        || dr_die "could not create a git repository in $dir"

    # A commit needs an identity. If the machine has no global identity, git
    # prints a message of four lines from inside the Draugr command. Thus set
    # an identity locally, only for this temporary repo, and tell the user.
    if ! git -C "$dir" var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
        git -C "$dir" config user.name Draugr
        git -C "$dir" config user.email draugr@localhost
        dr_info "no git identity is configured; set a local identity for this repo"
    fi

    case "$mode" in
    create-data-only)
        # The dummy repo has one tracked file. That file ignores all files, also
        # itself. Thus `git status` is always empty, and DRAUGR_REQUIRE_CLEAN
        # never finds a change. -f is necessary, because the pattern also
        # matches .gitignore.
        printf '%s\n' '# Draugr data-only mode: git tracks nothing here.' '*' \
            > "$dir/.gitignore"
        git -C "$dir" add -f .gitignore
        git -C "$dir" commit -qm "Draugr: data-only repository"

        # The mode does nothing if dr-data has no files to copy. Thus give it a
        # pattern. Set the value in this shell and on the disk. A second load of
        # the configuration is the load that dr_context_create must not do.
        if [ ! -f "$dir/.draugr.conf" ]; then
            printf '%s\n' \
                '# Draugr wrote this file for a directory that had no git repository.' \
                '# git tracks no file here. These patterns decide which files go' \
                '# to and from the mound. See dr-data --help.' \
                'DRAUGR_DATA="*"' \
                'DRAUGR_ON_MISSING_REPO=create-data-only' > "$dir/.draugr.conf"
            dr_trust_add "$dir/.draugr.conf"
            # SET IT HERE, AND ONLY HERE: in the branch that just WROTE that value
            # to the file. The default must agree with what a child process reads.
            # A child reads the file again. It does not inherit this shell.
            #
            # A real failure occurred on the first dr-up of a new gateway. The
            # code set the value in all cases. Thus dr-up held '*' for a
            # configuration that says nothing about data. dr-up passed its own
            # `-n "$DRAUGR_DATA"` guard and called dr-data. dr-data read the
            # file, found nothing, and stopped. The first message of the new
            # gateway was "auto data push failed", for a push that it did not need.
            #
            # A data-only repo that has a configuration with no data names no
            # data. That is a full answer, and `dr-forge gateway` uses it. A
            # gateway holds a proxy and an allowlist, and the mound already
            # mounts its source read-only.
            [ -n "${DRAUGR_DATA:-}" ] || {
                DRAUGR_DATA='*'
                DR_ORIGIN[DRAUGR_DATA]="data-only mode"
            }
        fi
        DR_REPO_CREATED=$mode
        dr_ok "created a data-only repository in $dir"
        ;;

    create-add-all)
        # This mode commits all files. Thus first ignore each file that must NOT
        # be committed. Two sets are important. The first set is a safety fix.
        # dr-scan reports only UNTRACKED files. A committed credential goes into
        # the clone of the agent and into the history. The scan that exists to
        # find it then says nothing.
        # AN EXISTING .gitignore USED TO MEAN NO PROTECTION AT ALL. The test
        # was `[ ! -f "$dir/.gitignore" ]`, so an ordinary pre-existing ignore
        # file (one `*.log` is enough) skipped every rule below, and the
        # `git add -A` further down then committed the credential beside it.
        # A security review staged a `private.key` that way.
        #
        # So the rules are APPENDED when the file exists, inside a marked
        # block, and nothing that the user wrote is rewritten or reordered. Appended
        # at the END on purpose: gitignore gives the last matching rule, so
        # these win over an earlier `!negation` without touching it.
        local pat pats=() marker='# >>> Draugr (managed): credential and checkout patterns'
        if [ ! -f "$dir/.gitignore" ] || ! grep -qxF "$marker" "$dir/.gitignore"; then
            if [ ! -f "$dir/.gitignore" ]; then
                printf '%s\n' '# Draugr wrote this file.' > "$dir/.gitignore"
            else
                dr_info "appending a marked Draugr block to the .gitignore that is already there"
                printf '\n' >> "$dir/.gitignore"
            fi
            printf '%s\n%s\n' "$marker" \
                '# Names of credential files. dr-scan reports only UNTRACKED files,' \
                >> "$dir/.gitignore"
            printf '%s\n' '# so a committed credential is invisible to it for ever.' \
                >> "$dir/.gitignore"
            read -ra pats <<< "${DRAUGR_SCAN_PATTERNS:-}"
            [ ${#pats[@]} -eq 0 ] || printf '%s\n' "${pats[@]}" >> "$dir/.gitignore"

            # The Draugr files for each checkout. Without these lines, the next
            # dr-up writes .draugr/kit.applied, and the tree has changes. The
            # dr-go after that refuses, in a repo that Draugr created as clean.
            printf '\n%s\n' \
                '# Draugr: these files describe this checkout, not the project.' \
                >> "$dir/.gitignore"
            dr_checkout_ignores >> "$dir/.gitignore"

            # Then the data patterns. rsync copies those files. The README says
            # that both sides must ignore them in git.
            read -ra pats <<< "${DRAUGR_DATA:-}"
            if [ ${#pats[@]} -gt 0 ]; then
                printf '\n%s\n' '# DRAUGR_DATA goes next to git, not through it:' \
                    >> "$dir/.gitignore"
                for pat in "${pats[@]}"; do printf '%s\n' "$pat" >> "$dir/.gitignore"; done
            fi
            printf '%s\n' '# <<< Draugr (managed)' >> "$dir/.gitignore"
        fi

        # Tell what was committed and what changes now. This mode gives back a
        # usual git repo, with the usual test for uncommitted changes. That
        # surprises users who wanted the other mode.
        git -C "$dir" add -A

        # THE STAGED SET, NOT THE RULES. The block above is a rule, and a rule
        # is a claim about what git will do. This asks git what it DID, with
        # the same predicate dr-scan uses, because the one thing that must not
        # happen here is a credential entering history, where no later scan
        # can see it.
        #
        # A hit is unstaged and named in the block, and the commit goes ahead
        # without it. Not a question: the file stays on disk, untouched and
        # untracked, dr-scan reports it from now on, and committing it anyway
        # is one `git add -f` away. A prompt here asks about
        # something Draugr can simply not do.
        #
        # -z, because a file name can hold a newline, and git quotes such a
        # name in its default output.
        local _f _staged=() _ls
        _ls=$(mktemp)
        if git -C "$dir" diff --cached --name-only -z > "$_ls" 2>/dev/null; then
            while IFS= read -r -d '' _f; do
                if dr_scan_name_matches "$_f"; then _staged+=("$_f"); fi
            done < "$_ls"
        else
            rm -f "$_ls"
            dr_die "cannot list what the first commit of $dir will contain" \
                   "Without that list, nothing here can promise that no credential" \
                   "goes into the history of this repository."
        fi
        rm -f "$_ls"

        if [ ${#_staged[@]} -gt 0 ]; then
            dr_warn "${#_staged[@]} file(s) look like credentials and are NOT in the first commit:"
            for _f in "${_staged[@]}"; do
                printf '    %s\n' "$_f" >&2
                # :(literal) so that a name holding a glob character means
                # itself. The path also goes into the block, anchored with a
                # leading slash: it reached the index although a pattern
                # matched its name, so the pattern alone is not holding it.
                git -C "$dir" rm --cached -q -- ":(literal)$_f" 2>/dev/null || true
                printf '/%s\n' "$_f" >> "$dir/.gitignore"
            done
            printf '  %sThey stay on disk, untracked. dr-scan reports them from now on.%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            printf '  %sTo commit one anyway:  git add -f <file>%s\n' \
                "$_DR_DIM" "$_DR_OFF" >&2
            git -C "$dir" add -- .gitignore
        fi

        git -C "$dir" commit -qm "Draugr: initial commit" \
            || dr_die "could not make the initial commit in $dir"
        DR_REPO_CREATED=$mode
        dr_ok "created a git repository in $dir and committed the files that were there"
        printf '  %sIt is now a usual repo. Commit before each session, or%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        printf '  %suse dr-go --dirty. Look at what was committed before you use it.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
        ;;
    esac
}

# dr_repo_commit_setup <dir>: commit the files that dr-init wrote after the repo.
#
# dr-init writes .draugr.conf and the kit *after* the repository exists.
# Without this function, the new repo has changes when dr-init returns. In
# data-only mode, that is a real problem. The purpose of the mode is that the
# tree is always clean. A change after the first command breaks that purpose.
# If dr_repo_create did not just run, the function does nothing.
dr_repo_commit_setup() {
    local dir=$1
    [ -n "$DR_REPO_CREATED" ] || return 0

    case "$DR_REPO_CREATED" in
    create-data-only)
        # Use named paths and -f, because .gitignore says "*" and matches these
        # files too. Do not use `add -A`, on purpose. This mode must not track
        # the files of the user.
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

    # An empty stage is a good result. It means that all files were already
    # in place, and dr-init wrote nothing. --quiet exits with 1 when there IS a
    # staged change. Thus the commit runs when the test fails.
    git -C "$dir" diff --cached --quiet \
        || git -C "$dir" commit -qm "Draugr: project setup"
}

# dr_confirm <question>: ask before an action that you cannot undo.
#
# Three results, as in dr-trust: the user gave --yes, a person answered, or
# there is no terminal. In the last case, the function refuses and does not
# assume yes. A prompt that accepts by itself in a script is not a prompt.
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

# dr_require_tty <what>: fail early and clearly, not deep in sbx.
#
# `sbx run` attaches an interactive session. Without a terminal, it starts and
# then fails with "inspect exec: context deadline exceeded". That message tells
# the reader nothing. A test on sbx 0.37.1 showed this.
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
# There are two transports, and they are NOT the same.
#
# `sbx run` and `sbx exec` connect to the mound through sbx.exe. sbx.exe is a
# Windows binary that WSL runs through interop. The terminal where you type
# belongs to WSL, but the process that reads it does not. Thus Ctrl-Z
# suspends the relay, not a process in the sandbox. The key press never
# arrives, and the daemon stops getting data from its client. Some seconds
# later, the full session fails with "inspect exec: context deadline exceeded".
#
# ssh does not have this problem. The client is a native Linux binary, and the
# other end is a real pty. Thus job control occurs in the sandbox, which is the
# correct place. Ctrl-Z stops the agent and gives you the shell of the mound,
# and fg takes you back. Tests on sbx 0.37.1 showed both results. See
# docs/WORKFLOW.md.
#
# That is why the default of DRAUGR_ATTACH is ssh. It is also the reason that
# Draugr runs in WSL and not in PowerShell.
# ---------------------------------------------------------------------------

# The Host pattern that dr-setup writes into ~/.ssh/config. git and rsync use
# the same pattern. Thus an attach needs no port, no key, and no new setup.
dr_ssh_host() { printf '%s.sbx' "$DRAUGR_SANDBOX"; }

# The code makes sure that the value is correct before it starts anything. A
# typing error then gives a clean refusal. Draugr does not select a transport
# for you with no message.
dr_attach_check() {
    case "$DRAUGR_ATTACH" in
        ssh|sbx) return 0 ;;
        *) dr_die "DRAUGR_ATTACH is '$DRAUGR_ATTACH'" \
                  "Use ssh (job control works) or sbx (job control does not work)." \
                  "The value came from ${DR_ORIGIN[DRAUGR_ATTACH]:-an unknown source}." ;;
    esac
}

# printf %q on each argument. This is the quoting of bash. Bash writes it here,
# and bash reads it on the other side. Only that pair is sure to agree.
dr_shquote() {
    local out='' a
    for a in "$@"; do out+=" $(printf '%q' "$a")"; done
    printf '%s' "${out# }"
}

# ---------------------------------------------------------------------------
# The agent's own model
#
# DRAUGR_MODEL sends the agent to a model that is not the cloud of its vendor.
# The three functions here answer the three questions that this causes. Is the
# value a port or a URL? Which address does the mound connect to? Can the
# combination work?
# ---------------------------------------------------------------------------

# dr_model_is_port <value>: true when DRAUGR_MODEL_URL names a local port.
#
# Only digits. There is no third form, on purpose. In the mound, "localhost"
# means the MOUND. Thus a value such as localhost:11435 is a usual URL. The
# host-port code below must not change it. If it does, the sandbox connects
# to itself and fails, with no useful message.
dr_model_is_port() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
}

# dr_model_url: DRAUGR_MODEL_URL as an address that the mound can open.
#
# A port number becomes http://<this machine>:<port>. The code finds the
# address NOW and does not store it. dr-reach finds it again at each start
# for the same reason. WSL gets a new address at each boot, so a stored address
# becomes wrong. Any other value is the endpoint of a different service, and
# the function prints it unchanged. If the function cannot find the address, it
# returns 1.
dr_model_url() {
    local ip
    if ! dr_model_is_port "${DRAUGR_MODEL_URL:-}"; then
        printf '%s' "${DRAUGR_MODEL_URL:-}"
        return 0
    fi
    ip=$(dr_host_ip) || return 1
    printf 'http://%s:%s' "$ip" "$DRAUGR_MODEL_URL"
}

# dr_model_probe <url>: what answers at that URL. It prints one word:
#
#   proxy    the query-only proxy, with a model server behind it
#   stalled  the proxy answers, but nothing is behind it
#   bare     a model server with no proxy (the agent can also administer it)
#   alive    something answers, but it is neither of those (another service)
#   dead     nothing listens
#   unknown  there is no curl here, so the code cannot ask
#
# Only `dead` and `stalled` mean that the session cannot work. That difference
# is the reason that the function returns a word and not a status. A company
# endpoint that does not know /healthz answers 404, and it is fully usable. If
# "not the proxy" means "broken", the code refuses the case for which
# DRAUGR_MODEL_URL accepts a full URL.
#
# nginx itself serves /healthz, with no upstream. Thus /healthz separates the
# proxy from the server behind it. That is how the code can tell `stalled`
# from `proxy`. From inside the agent, the two fail in the same way.
dr_model_probe() {
    local url=$1 code
    local -a np=()
    command -v curl >/dev/null 2>&1 || { printf 'unknown'; return 0; }

    # A bare port in DRAUGR_MODEL_URL became the address of THIS machine. No
    # route to your own machine goes through an HTTP proxy. The reason: an
    # intercepting proxy ANSWERS for a host that it refuses. A test inside a
    # mound showed the gateway of sbx return
    #
    #   403  Blocked by network policy: domain 172.19.192.26:1
    #        no matching allow rule - blocked by default deny policy
    #
    # 403 is not 000. Thus the probe reported `alive` for `dead`, dr_model_check
    # did not refuse, and the agent attached to nothing. Each mound exports
    # http_proxy, so this is the normal case there, not a rare one.
    #
    # NOT --noproxy for each URL. A full URL is the endpoint of another party,
    # and a company proxy is how you reach it. A bypass there reports `dead`
    # for a working endpoint, and refuses a session that can run.
    # dr_model_is_port is the same test that dr_model_check uses to tell the
    # two apart.
    if dr_model_is_port "${DRAUGR_MODEL_URL:-}"; then
        np=(--noproxy '*')
    fi

    # ${np[@]+...}, not "${np[@]}": on the bash version that this repo still
    # supports, an empty array under `set -u` is an error. dr-status uses the
    # same form.
    code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/healthz" 2>/dev/null) || code=000

    # The proxy answered. Ask the second question, which the proxy cannot answer
    # for itself.
    if [ "$code" = 200 ]; then
        code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/api/version" 2>/dev/null) || code=000
        [ "$code" = 200 ] && { printf 'proxy'; return 0; }
        printf 'stalled'
        return 0
    fi

    # For curl, 000 means "no HTTP response": refused, unreachable, or timed
    # out. Any other code means that something is there, but it has no /healthz.
    [ "$code" = 000 ] && { printf 'dead'; return 0; }

    code=$(curl ${np[@]+"${np[@]}"} -s -o /dev/null -m 4 -w '%{http_code}' "$url/api/version" 2>/dev/null) || code=000
    [ "$code" = 200 ] && { printf 'bare'; return 0; }
    printf 'alive'
}

# dr_model_check: refuse the two combinations that cannot work.
#
# Both are refusals and not warnings, because neither combination can work. If
# the module of an agent cannot send it to another endpoint, the agent ignores
# DRAUGR_MODEL and continues to use its cloud. That is the worst failure of
# this feature. You think that the work stays local, but it does not.
#
# The second combination is a missing host-port rule. Without the rule, the
# interception layer of the sandbox accepts the connection of the mound and
# drops it. The result is a timeout at the first prompt of the agent. The
# timeout names no cause.
dr_model_check() {
    local p
    [ -n "${DRAUGR_MODEL:-}" ] || return 0

    if ! dr_agent_model_supported; then
        dr_die "DRAUGR_MODEL is set, but Draugr cannot send $DRAUGR_AGENT to a different endpoint" \
            "Each agent reads different variables, and nobody tested this agent." \
            "Unset DRAUGR_MODEL, or run this project with DRAUGR_AGENT=claude."
    fi

    # A URL is the address of a different service. The usual network policy
    # controls it. Neither reach key applies to it, but dr-policy does.
    dr_model_is_port "${DRAUGR_MODEL_URL:-}" || return 0

    # EITHER REACH KEY SATISFIES IT. The shipped share/ollama-proxy runs in WSL,
    # and nothing stops a model server on Windows instead. Asking which machine
    # it is on would be a third place to get that wrong; a port the mound may
    # reach is a port the mound may reach.
    for p in ${DRAUGR_WSL_REACH:-} ${DRAUGR_WIN_REACH:-}; do
        [ "$p" = "$DRAUGR_MODEL_URL" ] && return 0
    done

    # Name the one line that fixes it, not only the key. The keys are not
    # duplicates. An address alone is not consent to open your machine, and
    # Draugr does not treat it as consent.
    dr_die "DRAUGR_MODEL_URL is port $DRAUGR_MODEL_URL, which no reach key names" \
        "The mound cannot connect to it, and the agent will fail at its first prompt." \
        "On the WSL machine:  DRAUGR_WSL_REACH=\"$DRAUGR_MODEL_URL\"" \
        "On Windows:          DRAUGR_WIN_REACH=\"$DRAUGR_MODEL_URL\""
}

# dr_env_pairs: DRAUGR_ENV as one correct NAME=value on each line.
#
# Use DRAUGR_ENV for each value that has no Draugr key. It exists because the
# variable that limits the context of Claude Code has no documentation. It
# came in between two point releases. A DRAUGR_MODEL_CONTEXT key fixes a name
# that nobody published, and that name can change. A plain passthrough
# leaves that decision to the user.
#
# The code makes sure that each value is correct, because each failure here is
# otherwise silent. The agent IGNORES an unknown variable, and does not refuse
# it. A name with a typing error gives a session that looks correct, but acts
# as if the value did not exist. That is the failure that this key exists to
# prevent.
dr_env_pairs() {
    local entry name
    local -a entries=()
    [ -n "${DRAUGR_ENV:-}" ] || return 0

    # read -ra splits on white space WITHOUT globbing. dr_kit_refs documents the
    # same trap. An expansion with no quotes changes a value that contains *
    # into a list of the current directory.
    read -ra entries <<< "$DRAUGR_ENV"

    for entry in "${entries[@]}"; do
        # A value with no "=" is not a pair. The usual cause is that the user
        # forgot that a space separates the items.
        case "$entry" in
            *=*) ;;
            *) dr_die "DRAUGR_ENV: \"$entry\" is not NAME=value" \
                   "Spaces separate the items, so a value cannot contain a space." \
                   'Example:  DRAUGR_ENV="CLAUDE_CODE_DISABLE_1M_CONTEXT=1 FOO=bar"' ;;
        esac

        name=${entry%%=*}

        # The shell cannot export a name that is not a shell identifier. Then
        # the rcfile fails to source, and the full session fails, not only
        # this variable.
        case "$name" in
            ''|[0-9]*|*[!A-Za-z0-9_]*)
                dr_die "DRAUGR_ENV: \"$name\" is not a variable name" \
                    "Use letters, digits, and underscores. Do not start with a digit." \
                    "The item was:  $entry" ;;
        esac

        # PATH looks safe, but it is not. It REPLACES the value and does not add
        # to it. An absolute PATH removes the directory of the agent binary. The
        # next dr-go then ends with "command not found" before the agent starts.
        # The kit spec has the same warning about the same risk.
        case "$name" in
            PATH|HOME)
                dr_die "DRAUGR_ENV must not set $name" \
                    "Draugr and the agent both need it in the mound. If you replace" \
                    "it here, the session breaks before it starts." ;;
        esac

        printf '%s\n' "$entry"
    done
}

# dr_attach_rc <command...>: the bash rcfile that starts the agent.
#
# The simple method HANGS: the agent command directly in the rcfile. When bash
# runs its startup files, job control is not yet on. Thus the first Ctrl-Z
# suspends a process that nothing can then resume. PROMPT_COMMAND starts the
# agent at the first prompt. At that time, the shell owns the terminal, and the
# agent is a usual job.
#
# 148 is 128 + SIGTSTP. $? holds it after a foreground job STOPPED and did not
# finish. It keeps the two endings separate:
#
#   Ctrl-Z       -> 148 -> stay, and you have the shell of the mound
#   agent exits  -> its own status -> leave, the same as `sbx run`
#
# It is necessary. A suspended job does not skip the rest of its command list.
# Thus a plain `agent; exit` also ends the session on Ctrl-Z. A test showed
# this, after the code was first written that way.
dr_attach_rc() {
    local cmd url k v model_keys='' envpairs native agentenv agent_keys=''
    local native_args=()
    cmd=$(dr_shquote "$@")

    # Native plugin decisions are overrides, not a replacement config.toml.
    native=$(dr_agent_launch_args) || return 1
    if [ -n "$native" ]; then
        mapfile -t native_args <<< "$native"
        cmd=$(dr_shquote "$@" "${native_args[@]}")
    fi

    # Collect the pairs before the loop, and do not pipe them into it.
    # dr_env_pairs stops on a bad item. A process substitution loses that exit.
    # The result is an rcfile without the variables, and a session that looks
    # correct. When the function returns, the message is already on stderr.
    envpairs=$(dr_env_pairs) || return 1

    # The same rule for what the agent module adds to every session. A failed
    # module writes no rcfile, so no session starts with half of its setup.
    agentenv=$(dr_agent_session_env) || return 1

    # Single quotes everywhere: this code must not expand these lines. They are
    # a file for a bash that has not started yet, on a different machine.
    # shellcheck disable=SC2016
    printf '%s\n' \
        '# Draugr wrote this file at attach time. The next dr-go overwrites it.' \
        '[ -f ~/.bashrc ] && . ~/.bashrc'

    # What this agent needs in each session, with or without DRAUGR_MODEL.
    # These come first. They are the general setup of the agent, so the more
    # specific values below must be able to replace them.
    while IFS='=' read -r k v; do
        [ -n "$k" ] || continue
        agent_keys+=" $k"
        printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
    done <<< "$agentenv"

    # The own model of the agent, when DRAUGR_MODEL asks for one. This is the
    # only possible place. The ssh proxy of sbx accepts no AcceptEnv, so no
    # variable gets through it. A kit is committed, but the address is known
    # only now.
    if [ -n "${DRAUGR_MODEL:-}" ]; then
        # The code must stop here, and not continue. Without an address, the
        # variables stay unset, and the agent uses its cloud while you think
        # that it does not. This feature must not have that failure.
        url=$(dr_model_url) || dr_die \
            "DRAUGR_MODEL is set, but Draugr could not find the address of this machine" \
            "The mound needs the address to connect to port ${DRAUGR_MODEL_URL:-}." \
            "Examine the network with:  dr-doctor"

        # Providers such as Codex use native CLI configuration. Collect the
        # result before mapfile, so a failed adapter cannot silently disappear.
        native=$(dr_agent_model_args "$url" "$DRAUGR_MODEL") || return 1
        if [ -n "$native" ]; then
            local provider_args=()
            mapfile -t provider_args <<< "$native"
            native_args+=(${provider_args[0]+"${provider_args[@]}"})
        fi
        cmd=$(dr_shquote "$@" ${native_args[0]+"${native_args[@]}"})

        # Bash quotes the values with %q here, and bash reads them on the other
        # side. The same pair agrees about the command line above. IFS splits
        # only on the first =, because v is the last field. It takes all the
        # text that is left, = too.
        while IFS='=' read -r k v; do
            [ -n "$k" ] || continue
            model_keys+=" $k"
            printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
        done < <(dr_agent_model_env "$url" "$DRAUGR_MODEL" "${DRAUGR_MODEL_FAST:-$DRAUGR_MODEL}")
    fi

    # DRAUGR_ENV comes last. Thus a value that the user set wins over a value
    # that Draugr made. If the tool can replace a user value with no message,
    # the user value is useless. The code still reports the conflict. Two
    # values and a silent winner can cost an afternoon.
    while IFS='=' read -r k v; do
        [ -n "$k" ] || continue
        case " $model_keys " in
            *" $k "*) dr_warn "DRAUGR_ENV sets $k, and that replaces the value from DRAUGR_MODEL" ;;
        esac
        case " $agent_keys " in
            *" $k "*) dr_warn "DRAUGR_ENV sets $k, and that replaces the value that Draugr sets for $(dr_agent_mem_label)" ;;
        esac
        printf 'export %s=%s\n' "$k" "$(dr_shquote "$v")"
    done <<< "$envpairs"

    # shellcheck disable=SC2016
    printf '%s\n' \
        '_dr_pc=${PROMPT_COMMAND-}' \
        "PROMPT_COMMAND='PROMPT_COMMAND=\$_dr_pc; $cmd; _dr_s=\$?; [ \$_dr_s -eq 148 ] || exit \$_dr_s'"
}

# dr_attach_remote <dir> [command...]: the one string that ssh gets.
#
# With no command, it is a plain interactive shell, for dr-shell. With a
# command, it is the agent, which starts as described above.
#
# The rcfile goes in base64, not as a heredoc. It goes through ssh, which gives
# it to a remote shell. Each layer between them needs its own quotes. base64 has
# no special characters, so it needs no quotes.
dr_attach_remote() {
    local dir=$1; shift
    # $HOME is the home of the MOUND. The shell on the other side of ssh expands
    # it. Thus it stays in single quotes here.
    # shellcheck disable=SC2016
    local rc='$HOME/.cache/draugr/attach-rc' b64

    if [ $# -eq 0 ]; then
        printf 'cd %s && exec bash -i' "$(printf '%q' "$dir")"
        return 0
    fi

    b64=$(dr_attach_rc "$@" | base64 | tr -d '\n') || return 1
    # The same again: each $ in this format string is for the other side.
    # shellcheck disable=SC2016
    printf 'mkdir -p $HOME/.cache/draugr && printf %%s %s | base64 -d > %s && cd %s && exec bash --rcfile %s -i' \
        "$b64" "$rc" "$(printf '%q' "$dir")" "$rc"
}

# dr_ssh_attach <dir> [command...]: give the terminal to ssh, and wait.
#
# It returns the status of the other side. The rcfile makes that the status of
# the agent.
dr_ssh_attach() {
    local dir=$1 remote; shift
    remote=$(dr_attach_remote "$dir" "$@") || return 1
    dr_debug "ssh -t $(dr_ssh_host) $remote"
    # Use -t, because there is a remote command. Without -t, ssh gives no pty,
    # and the agent has no terminal to draw on. The callers already went
    # through dr_require_tty, so there is a terminal to give.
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

    # ${repo##*/} removes the longest prefix that ends in "/". That is basename.
    leaf=${repo##*/}

    # Lower case FIRST, and a plus sign becomes a hyphen. sbx accepts both in a
    # sandbox name and then cannot add a kit to that sandbox, because the image
    # it commits is named after the sandbox and an image name holds neither.
    # See dr_sandbox_image_safe. sbx has no rename, so a mound keeps the name it
    # was born with: the only place to prevent that is here, before it is built.
    #
    # tr -c means "complement". It replaces each character that is NOT in the
    # set with a hyphen. Then sed makes every run of two or more periods and
    # hyphens into ONE hyphen, and removes them from both ends. What is left is
    # groups of lower-case letters and digits with a single period or hyphen
    # between them, which is exactly what an image name may hold. (\{2,\} is BRE
    # for "two or more". It is the portable form of {2,}.)
    leaf=$(printf '%s' "$leaf" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9.-' '-' |
        sed 's/[.-]\{2,\}/-/g; s/^[.-]*//; s/[.-]*$//')

    # A folder named only with punctuation leaves nothing, and "draugr-" alone
    # is not a name sbx can use either.
    [ -n "$leaf" ] || leaf=mound

    printf 'draugr-%s' "$leaf"
}

# dr_sandbox_name_legacy [repo-root]: the name that Draugr 0.9 and older derived
# for this repo.
#
# That one kept the case of the repo folder, and its plus signs. A mound built
# by an older Draugr still carries such a name, and sbx has no rename, so it
# cannot be brought over. dr-up and dr-ls look for it as well, so that a mound
# does not appear to vanish after the upgrade. Nothing CREATES this name.
dr_sandbox_name_legacy() {
    local repo=${1:-$PWD} leaf
    leaf=${repo##*/}
    leaf=$(printf '%s' "$leaf" | tr -c 'A-Za-z0-9.+-' '-' | sed 's/-\{2,\}/-/g; s/^-//; s/-$//')
    printf 'draugr-%s' "$leaf"
}

# dr_sandbox_image_safe <name>: 0 when sbx can name a container image after a
# sandbox called <name>.
#
# `sbx kit add` adds a kit to a mound WITHOUT destroying it. To do that, it
# commits the running container to an image, and it names that image after the
# sandbox: sandboxes-swap/<sandbox>. An image name is not a free string. Docker
# takes groups of lower-case letters and digits, joined by one `.`, one `_`,
# `__`, or a run of `-`, and nothing else. A capital letter is the case that
# happens in practice, because dr_sandbox_name keeps the case of the repo
# folder, and most repo folders have one. On a mound called draugr-Draugr, sbx
# answers (measured on 0.53.0):
#
#   500 Internal Server Error: swap-image: commit original container:
#   invalid reference format: repository name (sandboxes-swap/draugr-Draugr)
#   must be lowercase
#
# It reports that AFTER it has started the mound, which stops the agent, and
# sbx has no rename. So the name decides, once and for all, whether a mound can
# ever take a kit in place. dr-kit tests it before it asks the question. The
# expression below is that grammar, for the one path component of the name.
dr_sandbox_image_safe() {
    [[ $1 =~ ^[a-z0-9]+(([._]|__|-+)[a-z0-9]+)*$ ]]
}

# dr_sbx_json <text>: the JSON from the stdout of sbx, without the other text.
#
# The output of `sbx ls --json` is not only JSON. When a newer sbx exists, sbx
# writes an upgrade banner on stdout, around the document. All text before the
# first JSON value is that banner. Read one value and ignore a trailing
# banner, while still propagating a malformed list as a failed probe.
dr_sbx_json() {
    local text=$1
    # Older versions wrap the list in an object; sbx 0.53 returns an array.
    # Read only the first JSON value, so an old trailing upgrade banner stays
    # outside the parser. Never discard the opening bracket of the array.
    text=$(printf '%s\n' "$text" | sed -n '/^[[:space:]]*[{[]/,$p')
    printf '%s' "$text" | jq -cn 'input | if type == "array" then {sandboxes:.} else . end'
}

# New sbx built-in agents use v3 kits. Keep legacy kit generation usable on
# older installations, without rewriting any kit the user already owns.
#
# 0.51 is the boundary, and it comes from the release notes of sbx: that
# version made the built-in agent names resolve to published kits and moved
# the shell agent to a v3 kit, and it told people to upgrade older mixins
# before composing them with the new built-in kits. A v3 kit cannot compose
# with a v2 one, so writing v3 any earlier generates a kit that the
# built-in agent of that sbx cannot use. Only 0.53 was measured here. The
# boundary itself is from those notes.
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
    # IF sandboxd CANNOT BE REACHED, THE CODE MUST SAY SO. Before, it said nothing:
    #
    #   json=$(dr_sbx ls --json 2>/dev/null) || { printf 'unknown'; return 1; }
    #
    # Each caller writes `state=$(dr_sandbox_state ...)`. With `set -euo pipefail`, a
    # command substitution that exits non-zero STOPS THE FULL SCRIPT, AND PRINTS NOTHING.
    # A real failure showed this. `dr-up --recreate` returned at once, printed no
    # character, and changed nothing. Its user then looked for an error in a correct
    # configuration. The `2>/dev/null` discarded the one message that explained it, from
    # sbx itself: "previous sandboxd (PID 3700) did not exit within 10s".
    #
    # No caller needed the `return 1`. All four callers (dr-up, dr-status, dr-stop,
    # dr-dep) assign the result with no test. Thus each of them stopped in the same
    # silent way. A stop here, with a message, is what they all need. "absent" still
    # returns normally. It is an answer, not a failure.
    #
    # stderr goes to a file. It does not go into stdout with 2>&1. The comment below
    # tells that sbx already writes a banner into stdout. If its error text goes into the
    # same stream, a parser that almost works starts to fail at the worst times.
    #
    # The real failure that caused this code: sandboxd ran ELEVATED and had no fault. Its
    # log answered /daemon/health with 200 all the time. But a client that was not
    # elevated was not able to open its pipe. It reported "Status: stopped". Then it said
    # "previous sandboxd (PID 3700) did not exit within 10s" about a process that it was
    # not able to see. Suspect elevation first, not a daemon that hangs. If you act as if the
    # daemon hangs, you stop a daemon that works.
    #
    # The daemon was elevated for this reason. forge-provision.ps1 runs elevated for
    # AppSandbox, and it ran dr-up through wsl.exe, which passes that token on. The keeper
    # session of post-up then kept the daemon open for nine hours. Thus the elevation of
    # the daemon lasted longer than each shell. The advice below says MATCH the level, and
    # do not escalate. If all users run all commands elevated, the problem becomes permanent.
    _errf=$(mktemp)
    json=$(dr_sbx ls --json 2>"$_errf") || {
        _err=$(cat "$_errf" 2>/dev/null); rm -f "$_errf"
        dr_die "cannot ask sandboxd for the state of '$name'" \
               "${_err:-sbx ls failed and gave no reason}" \
               "The usual cause is ELEVATION, not a broken daemon. sandboxd belongs to the" \
               "shell that started it. A client at a lower level cannot open its pipe." \
               "sbx then reads 'no daemon', starts its own daemon, finds the lock held, and" \
               "reports that the process that it cannot see \"did not exit\"." \
               "To make sure, run 'sbx daemon status' in an elevated shell and in a usual" \
               "shell. If the first says running+connected and the second says stopped, this" \
               "is the cause, and the daemon has no fault. If BOTH say stopped, it is down." \
               "The fix is to MATCH the level, not to escalate. Integrity goes one way: an" \
               "elevated shell can use a usual daemon, but a usual shell cannot use an" \
               "elevated daemon." \
               "  to continue now ....  run dr-* from WSL started in an ELEVATED PowerShell" \
               "  to go back to normal  dr-stop, wait about 30s until sandboxd stops after" \
               "                        its last session, then dr-up from a USUAL WSL" \
               "An elevated daemon here usually came from forge-provision.ps1. It runs" \
               "elevated for AppSandbox, and before, it started a daemon. Now it refuses to."
    }
    rm -f "$_errf"
    json=$(dr_sbx_json "$json") || dr_die "sbx returned an invalid sandbox list" "Inspect: sbx ls --json"

    # The jq program, from left to right:
    #   (.sandboxes // [])   the sandboxes array, or an empty array if it is missing
    #   []                   go through its elements
    #   select(.name == $n)  keep only the sandbox with this name
    #   .status              print that field
    # --arg n "$name" gives the name to jq as a variable. The name does not go into
    # the program text, so a name with quotes cannot break jq.
    #
    # The code uses the output, not the exit status of the pipeline. sbx prints an
    # upgrade banner on stdout next to the JSON. jq then prints the status and
    # *then* fails on the text after it. With `set -o pipefail`, that added
    # "absent" to a correct answer, and dr-up then refused a stopped mound. A
    # test showed this. If no sandbox matches, the result is empty, which means
    # absent.
    status=$(printf '%s' "$json" | jq -r --arg n "$name" \
        '(.sandboxes // [])[] | select(.name == $n) | .status' 2>/dev/null | head -1)
    [ -n "$status" ] || status=absent
    printf '%s' "$status"
}

# dr_sandbox_agent <name>: the agent that sbx installed in that sandbox, or
# nothing when sbx does not say.
#
# sbx fixes the agent when it CREATES a sandbox, and installs that binary then.
# Thus this is the agent that IS in the mound, while DRAUGR_AGENT is the agent
# that you want now. After a change of that key the two differ, and the binary
# of the agent you asked for is not in there.
#
# Nothing, and not a failure, when sbx cannot be reached or leaves the field
# out. An older sbx did not report it. Unknown must not become a refusal. A
# refusal stops a session that was about to work.
dr_sandbox_agent() {
    local name=$1 json agent
    json=$(dr_sbx ls --json 2>/dev/null) || return 0
    json=$(dr_sbx_json "$json") || return 0

    # The same reading as dr_sandbox_state, for the same reason: the code uses
    # the output and never the exit status of the pipeline, because sbx writes
    # an upgrade banner into stdout next to the JSON.
    agent=$(printf '%s' "$json" | jq -r --arg n "$name" \
        '(.sandboxes // [])[] | select(.name == $n) | .agent // empty' 2>/dev/null | head -1)
    printf '%s' "$agent"
    return 0
}

# dr_forge_available: load lib/forge when it is necessary, or tell why it is missing.
#
# This is an OPTIONAL DEPENDENCY, on purpose. A user must be able to delete lib/forge/.
# The forge is a feature for one person. docs/FORGE.md says that without those files,
# the rest of Draugr stays exactly the same. Thus the core never sources it at start.
# It loads it only after DRAUGR_FORGE names a VM. On a machine without the forge, that
# never occurs.
dr_forge_available() {
    if declare -f dr_forge_far_end_running >/dev/null 2>&1; then return 0; fi
    local lib="$DRAUGR_ROOT/lib/forge/common.sh"
    if [ ! -r "$lib" ]; then
        dr_warn "DRAUGR_FORGE names '$DRAUGR_FORGE', but $lib is missing. Draugr treats the forge as absent."
        return 1
    fi
    # Use source-path. With only `source=`, the linter starts from the CWD. It then reports
    # a file that exists as missing. bin/dr-forge documents the same trap.
    # shellcheck source-path=SCRIPTDIR
    # shellcheck source=forge/common.sh
    . "$lib"
}

# dr_sandbox_exists <name>: does the far end with this name exist?
#
# THE FORGE IS ALSO A FAR END. A far end is the other side of the git and file loops. This
# function makes that true for the twelve commands that use it as a gate. The code and the
# data of the forge are in the VM, not in a mound. The gateway mound controls what the VM can
# connect to, and it holds no clone. Thus the git loop and the file loop must be able to use
# the VM. Before, each of them refused here.
#
# NOTHING CHANGES FOR A MACHINE WITHOUT A FORGE. That was the condition for this code. The
# forge branch needs BOTH a configured forge AND a name that matches it. If DRAUGR_FORGE is
# empty (the default, for each user who did not turn it on), this is the same single
# dr_sandbox_state call as before. There is no AppSandbox, no powershell.exe, no extra
# process, and no sourced lib/forge. tests/forge.bats makes sure of that. It fails if that
# path runs powershell.exe.
#
# dr_sandbox_state does NOT get the same change, on purpose. dr-up, dr-stop, and dr-dep read
# it to decide if they create or start a MOUND. If it gives the state of a VM, they act on
# the wrong item. That failure is much worse than the refusal that this code removes.
dr_sandbox_exists() {
    local name=$1 state
    if [ -n "${DRAUGR_FORGE:-}" ] && [ "$name" = "$DRAUGR_FORGE" ]; then
        dr_forge_available || return 1
        dr_forge_far_end_running "$name"
        return
    fi
    # An assignment with an explicit test, not `[ "$(dr_sandbox_state ...)" != absent ]`.
    #
    # dr_sandbox_state DIES when it cannot reach sandboxd, and a death inside
    # $( ) ends only the SUBSHELL. The old form then compared the empty output
    # with "absent", found them different, and answered "the mound exists".
    # Every caller treats this as a fact: dr-kit apply went on to a mound that
    # nobody had confirmed, and dr-rm asked sbx to destroy one.
    #
    # `set -e` does not save it either. The old line is a `[` that SUCCEEDS, so
    # there is no failure for errexit to see, and bash suppresses errexit inside
    # a function that runs in an && or || list, which is how most callers call
    # this one. Thus the test has to be written out.
    #
    # Dying here, rather than returning a third value, is deliberate: no caller
    # has a branch for "I could not tell", and dr_sandbox_state has already
    # printed the long diagnostic on stderr. This only says that the command
    # stopped, and that nothing was changed.
    state=$(dr_sandbox_state "$name") || dr_die \
        "cannot tell whether '$name' exists, so nothing was changed" \
        "The reason is above, from sbx itself."
    [ -n "$state" ] || dr_die \
        "cannot tell whether '$name' exists: sbx named no state for it" \
        "Look at it with:  dr-ls"
    [ "$state" != "absent" ]
}

# dr_mound_tree_state <sandbox> <repo>: clone | writable | unknown
#
# "CAN THE AGENT IN THIS MOUND WRITE MY WORKING TREE?" is asked of the thing
# that knows, which is sandboxd. Three sources can answer, and two of them
# are wrong to ask:
#
#   the configuration   DRAUGR_CLONE is what you want NEXT time. dr-up REUSES
#                       an existing mound, so a mound built with
#                       DRAUGR_CLONE=false stays bind-mounted no matter what
#                       the key says today. A security review attached to
#                       exactly that mound with no question asked.
#
#                       It is also the wrong source for a second reason. The
#                       key lives in .draugr.conf, INSIDE the repository, and
#                       in the case that matters, the agent can write that
#                       file. Editing it breaks the trust hash, dr_load_config
#                       then SKIPS the layer, and the built-in default
#                       (DRAUGR_CLONE=true) applies. So the agent can remove
#                       its own warning by touching one file.
#
#   .draugr/create.applied  better: it records what dr-up really passed. But
#                       it is in the repository too, so a bind-mounted mound
#                       can rewrite it, and a forged `DRAUGR_CLONE=true` buys
#                       silence. It stays useful for naming DRIFT, which
#                       is the job of dr_create_drift, and it is not consulted here.
#
#   sandboxd            outside the repository, and no mound can reach it.
#
# WHAT COUNTS AS PROOF. `sbx inspect <name> --json` lists host_mounts as
# {container_target, host_path, read_only}. Measured on sbx 0.53 for a clone
# mound: `C:\Code\Draugr -> /run/sandbox/source, read_only: true`, plus a
# `source_repo_dir` naming the same host path. `sbx create --help` documents
# --clone as "a private in-container clone of the host Git repository (mounted
# read-only) INSTEAD OF bind-mounting the workspace".
#
# So: this repo mounted read-only is a clone; this repo mounted writable is a
# bind mount; anything else is unknown. Only `clone` suppresses a question, so
# an answer in a shape this code does not recognise costs one prompt and
# cannot cost a silent bind mount.
dr_mound_tree_state() {
    local name=$1 repo=$2 win out json state
    win=$(dr_path_win "$repo") || { printf 'unknown\n'; return 0; }
    out=$(dr_sbx inspect "$name" --json 2>/dev/null) || { printf 'unknown\n'; return 0; }
    json=$(dr_sbx_json "$out" 2>/dev/null) || { printf 'unknown\n'; return 0; }
    [ -n "$json" ] || { printf 'unknown\n'; return 0; }

    # Case-insensitively, because a Windows path has several spellings and the
    # one in .draugr.conf need not match the one sbx recorded.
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

# dr_sandboxes_running: the name of each running sandbox, one on each line.
#
# This includes all sandboxes, not only the ones that Draugr named. Each mound
# keeps a Hyper-V microVM open, whoever created it. The reasons for this list
# are to get memory back, or to clean up before you shut down the machine. For
# those reasons, the tool that made the sandbox does not matter. dr-stop --all
# lists what it found and asks before it acts. It does not touch other
# sandboxes with no message.
dr_sandboxes_running() {
    local json
    json=$(dr_sbx ls --json 2>/dev/null) || return 1
    json=$(dr_sbx_json "$json")
    printf '%s' "$json" | jq -r \
        '(.sandboxes // [])[] | select(.status == "running") | .name' 2>/dev/null
}

# ---------------------------------------------------------------------------
# DRAUGR_DATA: files that go next to git, not through it
#
# One list has two consumers with different syntaxes. They are rsync filter
# rules (dr-data) and shell glob matches (the clean-tree exception in dr-go).
# They must agree. If not, a file is copied but still blocks dr-go. Thus this
# one place defines both meanings of an item.
#
#   ends in "/"       a directory: that prefix and all files under it
#   contains "/"      a path pattern, anchored at the root of the repo
#   neither           a name or an extension, matched ANYWHERE in the tree
# ---------------------------------------------------------------------------

# dr_mound_ensure_rsync <sandbox>: rsync inside the mound, which dr-data needs.
#
# dr-data runs ONE rsync across the ssh, so the far end needs the same tool, and
# the base image of sbx has none: `command -v rsync` in a claude mound on 0.53
# answers nothing. Moving data in and out of a mound is half of what Draugr is
# for, so a mound without rsync is a mound with a channel that cannot carry
# anything. Thus Draugr installs it, instead of discovering the gap at the first
# transfer.
#
# apt-get, because the image is Debian and the agent user answers `sudo -n` with
# no password. It is idempotent: apt-get prints "already the newest version" and
# exits 0, which is why the probe below is about speed, not about correctness.
#
# NOT fatal when it fails. A mound with no rsync is still a mound: the agent
# works, git works, dr-cp works. Only the data channel is lost, and dr-data
# refuses with its own message naming this exact command. A create that dies
# because a Debian mirror is briefly down is worse than the gap it guards.
dr_mound_ensure_rsync() {
    local name=$1 out

    # Already there: no apt, no output. A probe is one exec, and the install is
    # a package manager reaching the network.
    if dr_sbx exec "$name" -- sh -c 'command -v rsync >/dev/null 2>&1'; then
        return 0
    fi

    # The install. It says so first, because apt-get in a microVM takes seconds,
    # and silence in the middle of a create reads as a mound that has hung.
    dr_info "installing rsync in $name, because dr-data needs it at both ends"

    # THE INDEX FIRST, and that is not belt and braces. At create time the kit
    # of the agent is updating the apt cache IN THE BACKGROUND, and until that
    # finishes the mound has no package list, so an install answers "unable to
    # locate package rsync". Measured in a mound that had just been created: the
    # attempt left no entry in /var/log/apt/history.log at all, because it never
    # started a transaction, and the same command minutes later worked. Thus
    # Draugr fetches the list itself instead of racing that job, and the lock
    # timeout is for the moment when the two meet at the dpkg lock.
    # The lock that really bites is the LISTS lock, and DPkg::Lock::Timeout does
    # not cover it. The first live create answered:
    #
    #   E: Could not get lock /var/lib/apt/lists/lock. It is held by process 491
    #
    # which is that background update. Thus Draugr retries, and ONLY for a lock:
    # a mound with no network fails at the first attempt, with its own message,
    # instead of repeating for a minute. The whole thing is one line, because
    # the mock records argv, and an argument with newlines in it becomes several
    # lines in the log that no assertion can read.
    local apt_once='sudo -n apt-get -o DPkg::Lock::Timeout=120 update 2>&1 && sudo -n apt-get -o DPkg::Lock::Timeout=120 install -y rsync 2>&1'
    # The single quotes are the point: $out, $i and the command substitution
    # must expand in the SHELL OF THE MOUND, not here. Expanding them on this
    # side sends an empty loop that installs nothing.
    # shellcheck disable=SC2016
    local script='i=1; while :; do out=$('"$apt_once"') && break; case "$out" in *"Could not get lock"*) : ;; *) printf "%s\n" "$out" >&2; exit 1 ;; esac; [ "$i" -ge 20 ] && { printf "%s\n" "$out" >&2; exit 1; }; i=$((i + 1)); sleep 3; done'

    out=$(dr_sbx exec "$name" -- sh -c "$script" 2>&1) \
        && { dr_ok "rsync is in $name"; return 0; }

    # What apt said, and only the end of it. The first version of this threw the
    # output away, so the warning named no cause, and the cause was the one
    # thing nobody expected.
    dr_warn "could not install rsync in $name, so dr-data cannot transfer yet"
    printf '%s\n' "$out" | tail -3 | sed 's/^/  /' >&2
    dr_warn "try it by hand:  dr-shell -- sudo -n apt-get install -y rsync"
    return 1
}

# _dr_data_entries: split DRAUGR_DATA into an array WITHOUT globbing.
#
# `for entry in $DRAUGR_DATA` looks correct, but it is wrong. An expansion
# with no quotes does word splitting *and pathname expansion*. Thus the shell
# replaces "tmp/**" with the files in tmp/ of the current directory, with no
# message. The pattern becomes a list of the file names of today. It depends
# on the working directory, and it misses files that are created later.
#
# `read -ra` splits on IFS and does no globbing. That is the correct result.
_dr_data_entries() {
    read -ra _DR_DATA_ENTRIES <<< "${DRAUGR_DATA:-}"
}

# --- the names that the host destination must not take ----------------------
#
# ONE NAME ON THE SENDER, ANOTHER FILE ON THE HOST. The sender is a mound, a
# Linux filesystem where `.GIT` and `.git` are two directories. The destination
# is a Windows drive, where they are the SAME directory, and dr_require_win_path
# makes a Windows drive the only destination Draugr supports. So an rsync
# `--exclude=.git` does not exclude the `.git` of the host: it excludes one spelling
# of it. That matters because `.git/config` decides what git RUNS for you
# (core.sshCommand, core.fsmonitor, every alias).
#
# Measured on this drive with real rsync 3.2.7 in WSL, against a destination
# that held `.git/config`, with `--exclude=.git --exclude=.draugr` in force:
#
#   sender ships         host result
#   .GIT/hooks-marker    arrives as .git/hooks-marker
#   GIT~1/config         .git/config OVERWRITTEN
#
# The second one is not a case problem, and lowercasing does not catch
# it. `GIT~1` is the 8.3 short name of `.git`, which this volume still
# generates: `dir /x` lists `GIT~1  .git` for a directory created seconds
# earlier. Win32 resolves the alias, so a write through it is a write to the
# long name. Two more spellings resolve the same way, by Win32 rule rather than
# by measurement here: a trailing dot and a trailing space are stripped, so
# `.git.` and `.git ` are also that directory.
#
# Hence this file does not try to enumerate spellings in the rsync filters and
# call it done. The filters still carry the cheap ones (defence in depth, and
# they keep a push from sending the metadata of the host), but the guarantee is
# the host-side refusal in dr_data_path_safe, which stops the whole transfer.
#
# dr_name_reserved_meta <component>: is this one name host metadata?
dr_name_reserved_meta() {
    local n=$1

    # The destination does not care which case arrived, so neither does this.
    n=${n,,}

    # Strip what Win32 strips before it looks a name up. `.git.` and `.git `
    # are `.git` to the filesystem, and `.git. .` is too.
    while :; do
        case "$n" in
            *.|*' ') n=${n%?} ;;
            *)       break ;;
        esac
    done

    case "$n" in
        .git|.draugr) return 0 ;;
        # The 8.3 alias drops the leading dot and appends ~<n>: .git -> GIT~1,
        # .draugr -> DRAUGR~1. Measured above for .git on this volume.
        git~[0-9]*|draugr~[0-9]*) return 0 ;;
    esac
    return 1
}

# dr_data_reserved_path <path>: does ANY component name host metadata?
#
# Every component, not just the first: `data/.GIT/config` is the
# `data/.git/config` of the host, and a repo can hold a nested checkout.
dr_data_reserved_path() {
    local comp
    local -a comps=()
    # read -ra splits and does NOT glob (see _dr_data_entries). An empty
    # component from a `//` is harmless, and the loop skips nothing for it.
    IFS=/ read -ra comps <<< "$1"
    for comp in "${comps[@]}"; do
        if dr_name_reserved_meta "$comp"; then return 0; fi
    done
    return 1
}

# dr_name_windows_plain <component>: does the host store this name AS GIVEN?
#
# A name that Win32 rewrites on the way in is a name that writes to a file
# other than the one the review printed. `report.` is `report`. Only the
# forms that ALIAS are refused here, not every name Windows dislikes: a
# refusal stops the whole pull, so it is reserved for a boundary question.
#
#   . and ..          traversal, also caught by the caller
#   all dots          `...` is not a name the host can keep
#   trailing . or     stripped by Win32, so the name is an alias
#   backslash         a path SEPARATOR on the destination, not a character
#   colon             a drive prefix, or an alternate data stream (`x:hidden`)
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

# dr_data_matches <repo-relative-path>: does DRAUGR_DATA include this path?
#
# All the code below depends on one rule. A `case` pattern is a GLOB, and the
# QUOTES decide which parts of it are wildcards. Text in quotes is literal.
# Text without quotes is a pattern. One pattern can contain both. Thus these
# are two very different tests:
#
#     case "$path" in "$entry")  …   # matches a file with the name *.parquet
#     case "$path" in  $entry )  …   # matches each .parquet file
#
# The code below uses both forms on purpose.
dr_data_matches() {
    local path=$1 entry
    [ -n "${DRAUGR_DATA:-}" ] || return 1

    # Exclude the same internal paths that dr_data_filters excludes. The two
    # functions must give the same answer. If a path matches here but is not
    # copied, the clean-tree test skips it, and nobody sends it. The
    # two functions are a pair to prevent that bug, where one says yes and the
    # other says no.
    #
    # This side is the stricter of the two, on purpose: it also refuses the
    # spellings above (`.GIT`, `GIT~1`, `.git.`). Those cannot exist next to
    # the real `.git` on a Windows drive, so "not data" is the only answer
    # that can be right for them, and being stricter here never hides a file
    # that a transfer carries.
    if dr_data_reserved_path "$path"; then return 1; fi

    local _DR_DATA_ENTRIES=()
    _dr_data_entries
    for entry in "${_DR_DATA_ENTRIES[@]}"; do
        case "$entry" in
            */)
                # A directory, for example "scratch/raw/". The pattern has
                # three parts:
                #
                #   "${entry%/}"   IN QUOTES, so literal. "%" removes from the
                #                  end. It removes the last slash: -> scratch/raw
                #   /              a literal slash
                #   *              WITHOUT QUOTES, so a wildcard: any text
                #
                # The slash makes the match exact. scratch/raw/r1 matches, but
                # scratch/rawdata/r1 does not. The quotes also keep a [ or a *
                # in a directory name as the characters that the user typed.
                case "$path" in
                    "${entry%/}"/*) return 0 ;;
                esac
                ;;
            */*)
                # A path pattern, for example "tmp/**". It has no quotes, so
                # it globs.
                #
                # Note: in `case`, "*" also matches slashes, because no file
                # system is used. Filename globbing is different. Thus tmp/*
                # already matches tmp/deep/y.bin, and here "**" is the same as
                # "*". The "**" form stays for rsync (dr_data_filters). In
                # rsync, the two are different.
                # shellcheck disable=SC2254  # no quotes on purpose: it IS a pattern
                case "$path" in
                    $entry) return 0 ;;
                esac
                ;;
            *)
                # A name or an extension, for example "*.parquet".
                #
                # ${path##*/} is basename. "##" removes the LONGEST prefix
                # that matches */. Thus src/lib/b.parquet -> b.parquet. The
                # match on the basename lets one extension rule apply at each
                # depth.
                # shellcheck disable=SC2254  # no quotes on purpose: it IS a pattern
                case "${path##*/}" in
                    $entry) return 0 ;;
                esac
                ;;
        esac
    done
    return 1
}

# dr_data_filters: the same list as rsync filter rules, one on each line.
#
# The order is the usual method, and it is important, because rsync uses the
# FIRST rule that matches. First go into each directory, then include the
# wanted files, then exclude all other files. dr-data adds -m
# (--prune-empty-dirs), so that the "*/" include leaves no empty directories.
dr_data_filters() {
    local entry

    # The internal paths come first. rsync uses the FIRST rule that matches,
    # and these rules must win over each DRAUGR_DATA item.
    #
    # .git causes the problem. An item with no slash is not anchored, and it
    # matches at each depth. Thus DRAUGR_DATA="*.sample" also takes
    # .git/hooks/*.sample, with no message. DRAUGR_DATA="*" copies the full
    # .git of the host over the .git of the mound clone. That replaces the git
    # metadata of the agent, with its remote. Nobody expects such a pattern to
    # go into the internal files of a repository.
    #
    # .draugr belongs to Draugr. The kit belongs to git, and .draugr/tmp holds
    # the staging copies of dr-mem. Without this rule, those copies go into the
    # tree of the agent. The rule has no slash at the end. Thus it also
    # excludes a `.git` *file*, which a submodule or a worktree leaves, not
    # only a directory.
    #
    # Each name goes in three forms, because one spelling is not one name on a
    # Windows destination (see dr_name_reserved_meta above). An rsync pattern
    # takes a character class, so `.[Gg][Ii][Tt]` is every case of `.git` in
    # one rule instead of eight, and `[Gg][Ii][Tt]~[0-9]*` is the 8.3 alias
    # that `--exclude=.git` let through on a measured run.
    #
    # These rules are cheap and they are not the guarantee. A sender decides
    # the names, and only dr_data_path_safe on the host side can refuse one.
    printf '%s\n' \
        '--exclude=.[Gg][Ii][Tt]' \
        '--exclude=[Gg][Ii][Tt]~[0-9]*' \
        '--exclude=.[Dd][Rr][Aa][Uu][Gg][Rr]' \
        '--exclude=[Dd][Rr][Aa][Uu][Gg][Rr]~[0-9]*'
    printf '%s\n' '--include=*/'

    # Split without globbing (see _dr_data_entries). If globbing occurs here,
    # rsync gets a list of file names, not the patterns.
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

# dr_data_path_safe <path>: can Draugr write this name under the repo?
#
# rsync cleans paths itself. New versions remove a leading "/" and refuse a
# "..". But that is a dependency on the copy tool, not a guarantee. Here, the
# side that sends is always the agent. The test of a name costs little, and
# Draugr writes the files. Thus Draugr tests the names.
#
# The function refuses absolute paths, each ".." part, and control
# characters. A newline in a file name also breaks the parsing of one file on
# each line. Each caller needs that parsing. Without the test, a review can
# be incomplete with no message.
#
# It also refuses the names that are not the name they print as, and that is
# the part that stops a real attack rather than a copy-tool quirk. Draugr
# writes these bytes onto a Windows drive, where `.GIT/config`, `GIT~1/config`
# and `.git./config` are all one file: the file that decides what git runs.
# dr_name_reserved_meta carries the measurements. A refusal here stops the
# WHOLE transfer, which is why it holds only boundary questions and not every
# name Windows finds odd.
dr_data_path_safe() {
    local path=$1 comp
    case "$path" in
        ''|/*)             return 1 ;;
        ..|../*|*/../*|*/..) return 1 ;;
        *[[:cntrl:]]*)     return 1 ;;
    esac

    # One component at a time. A path is safe only if every part of it is: the
    # dangerous name is as likely to be in the middle (`out/.GIT/config`) as at
    # the front, and `a\b` is two components on the destination although it is
    # one here.
    local -a comps=()
    IFS=/ read -ra comps <<< "$path"
    for comp in "${comps[@]}"; do
        # An empty component is a `//` or a trailing slash. rsync collapses
        # those, and they name nothing of their own.
        [ -n "$comp" ] || continue
        dr_name_windows_plain "$comp" || return 1
        if dr_name_reserved_meta "$comp"; then return 1; fi
    done
    return 0
}

# dr_data_exec_shaped <path>: is this a file that a person can RUN?
#
# The test uses only the name, on purpose. The first idea is to ask "did it
# come with the execute bit". Here, that question has no useful answer. A
# Draugr repo must be on a Windows drive. DrvFs reports each file as 0777, and
# ignores --chmod with no message. A test showed this. A file that rsync copied
# onto /mnt/c with --chmod=D755,F644 is -rwxrwxrwx and runs. Thus the mode
# tells you nothing, and only the name is left.
#
# The list is short on purpose. People learn to ignore a warning about usual
# data. Thus the list does not include extensions that are often data and
# often code: .bin, .ts, .run, .dat. Each of them can run, but the list skips
# them.
#
# THE NAME IS LOWERCASED FIRST, and that is not tidying. A `case` pattern is
# case sensitive, so the old list answered "not runnable" for `payload.PS1`,
# `SETUP.CMD` and `tool.EXE`, on a destination that runs all three, because
# Windows resolves an extension without regard to case. The old list had
# `*.appimage|*.AppImage` written out by hand, which is the same bug seen once
# and fixed in one place. One lowercase conversion covers every entry and
# cannot fall out of step with the list.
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

# dr_data_is_text <path>: no NUL byte in the first 8 KB.
#
# git uses the same rule. More important, `diff` uses the same rule. Thus this
# never promises a diff that diff then refuses to print. It also needs no
# `file` binary, which can be missing in a minimal mound. An empty file is
# text. It contains nothing binary. If it is binary, the code hides the one
# important diff: "this file is now empty".
dr_data_is_text() {
    local total stripped
    [ -s "$1" ] || return 0
    total=$(head -c 8192 "$1" | wc -c)
    stripped=$(head -c 8192 "$1" | LC_ALL=C tr -d '\000' | wc -c)
    [ "$total" = "$stripped" ]
}

# dr_mode_note <repo> <path>: "mode X => Y, no content change", or nothing.
#
# It is true only when the STAGED entry and HEAD hold the same blob with
# different modes. Other changes (an edit, an addition, a deletion) are not
# changes of mode only, and they get no note.
dr_mode_note() {
    local repo=$1 path=$2 idx head imode hmode iblob hblob

    # If git quoted a path (spaces, non-ASCII), the typed path does not match.
    # A guess at the unquoted form is worse than no note. The note only helps,
    # and without it, the user loses only that help.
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

# dr_dirty_list <repo>: `git status --short`, and it names a change of mode only.
#
# git prints "M  run.sh" if the file was rewritten, and also if it only became
# executable. On a /mnt/c checkout, the second case is more usual than it
# looks. With core.fileMode=false, a mode can get into the index only through
# `git update-index --chmod`, a checkout, or a merge. It never gets there
# through `git add`. If you read that "M" as "I edited it", you look for an
# edit that does not exist.
#
# A real failure caused this function. A staged `100644 => 100755` on run.sh
# blocked a dr-merge. The incoming commit had THE SAME change of mode. The
# refusal was correct, but nobody was able to understand the message.
dr_dirty_list() {
    local repo=${1:-$PWD} line path note
    while IFS= read -r line; do
        # "XY path". A rename is "XY old -> new". Neither part is the path to
        # ask git about, so the code does not change the line.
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

# dr_data_dirty_only <repo>: true when each uncommitted change is a data file.
#
# This is the exception to DRAUGR_REQUIRE_CLEAN. A changed parquet file must
# not stop you from starting a session, because that file does not go through
# git. One changed *source* file still blocks the session, as intended.
dr_data_dirty_only() {
    local repo=${1:-$PWD} line path
    [ -n "${DRAUGR_DATA:-}" ] || return 1

    # --porcelain gives "XY path". The status letters are always the first two
    # columns. Thus the text from the fourth character is the path.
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

# dr_data_dirty_blockers <repo>: the uncommitted changes that are NOT exceptions.
#
# This is the pair of dr_data_dirty_only, which answers yes or no. This function
# answers "which ones". The caller of the yes-or-no function printed the full
# `git status`. A repo with fifteen changed data files and one stray script
# then reported sixteen problems. The one real problem was hidden, and
# DRAUGR_DATA looked as if Draugr ignored it.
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

# DRAUGR_KIT is a LIST, because sbx kits combine.
#
# A test on sbx 0.37.1 showed this. `--kit` accepts the flag more than one time.
# Two mixins on one sandbox gave BOTH their install commands and BOTH their
# network allow rules, merged into one policy. That is why a shared kit is
# useful. "The Lua toolchain" is a fact about you, not about one repo. A library
# kit ADDS to the kit of the project. It does not replace it.

# dr_kit_reserved_names: the names that a kit must not use, one on each line.
#
# The combination always contains the own kit of the agent. Thus the name of
# the agent is taken. There are two sources, and neither is a list by hand:
#
#   $DRAUGR_AGENT        today, the only name that can break a create
#   lib/agents/*.sh      so that a change to a known agent does not break a
#                        kit that works
#
# sbx has ten agents, and this function names three of them at most, on
# purpose. A fixed list of the other seven becomes wrong over time. When sbx
# adds an agent, the list is wrong, with no message. The names here come from
# data: one from a directory list, one from your configuration. dr-up catches
# an agent that is in neither source, and `dr-kit validate` then names it. The
# reason is that DRAUGR_AGENT is always the agent that you just changed to.
dr_kit_reserved_names() {
    { printf '%s\n' "${DRAUGR_AGENT:-claude}"; dr_agent_known | tr ' ' '\n'; } | sort -u
}

# dr_kit_slug <text>: a string that sbx accepts as the `name:` field of a kit.
#
# The rule of sbx, from its own error: "must be lowercase alphanumeric with
# hyphens, 1-64 chars". Before, dr-init used the directory name of the
# repository with no change. Thus each project with a capital letter (TabuLua,
# MyApp) wrote a kit that was INVALID. It failed at `dr-up` with an sbx error
# that was two steps away from the cause.
#
# Only `name:` has this limit. `displayName:` is free text and keeps the
# capitals. Thus dr-init sets the two fields from different values.
dr_kit_slug() {
    local s a
    # Change to lowercase. Then each character outside the set becomes a
    # hyphen. -c is the complement of tr: "each character NOT in this set".
    s=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')

    # Change each run of hyphens into one hyphen, then remove the hyphens at the
    # ends. If not, "My App" gives "my--app". A hyphen at the start or the end
    # is not alphanumeric.
    while [ "$s" != "${s//--/-}" ]; do s=${s//--/-}; done
    s=${s#-}; s=${s%-}

    # Cut to 64 characters, then remove an end hyphen again. The cut at 64 can
    # put a hyphen from the middle at the end.
    s=${s:0:64}
    s=${s%-}

    # A kit with the name of an agent is legal, but it cannot combine. sbx puts
    # the own kit of the agent in the same combination, and it refuses two
    # kits with the same name. Thus a repository in a directory "claude" or
    # "codex" gives a kit that passes validation. It then fails at dr-up with
    # an sbx message, two steps away from the cause. That is the same problem
    # as the capitals above.
    #
    # The code compares the name with EACH known agent, not only the
    # configured one. The kit does not depend on the agent, on purpose. A name
    # that fails when you change DRAUGR_AGENT is a trap, not a kit.
    while IFS= read -r a; do
        [ "$s" = "$a" ] || continue
        s="$s-project"
        break
    done < <(dr_kit_reserved_names)

    # A name of only punctuation becomes empty. A plain placeholder is better
    # than an empty field, which fails validation for a second reason.
    [ -n "$s" ] || s=project
    printf '%s' "$s"
}

# dr_kit_store: the library of named kits, which all repositories share.
dr_kit_store() {
    printf '%s' "${DRAUGR_KIT_STORE%/}"
}

# dr_kit_resolve <entry>: change one DRAUGR_KIT item into a value that sbx accepts.
#
# Four forms. The most specific form comes first:
#
#   /abs/path            an absolute path, used as it is
#   sub/dir              a directory in the repo (the documented default)
#   name                 a directory in the kit store: a named library kit
#   ghcr.io/org/kit:tag  any value with ":" or "@", that is, an OCI or git ref
#
# The code searches the repo before the store, on purpose. If a project
# contains a directory `lua`, it means its own directory. The more specific
# answer wins. All configuration layers follow the same rule.
#
# The code tries each form two times: first with ".<agent>" added, then plain.
# Thus with DRAUGR_AGENT=codex, ".draugr/kit.codex" wins over ".draugr/kit",
# and a library kit "lua.codex" wins over "lua". Most kits do not need this.
# Network rules and install commands do not depend on the agent. But a kit
# that really differs can use it, and it costs only one loop.
#
# It is a suffix and not a subdirectory, on purpose. ".draugr/kit/codex/" looks
# the same as a kit that contains a directory with that name, and sbx reads
# full directories.
#
# It prints the directory that it found (or the reference, unchanged), and
# returns 0. When the item names nothing that exists, it prints nothing and
# returns 1. The callers treat that as normal, because a kit is optional.
dr_kit_resolve() {
    local entry=$1 cand name
    [ -n "$entry" ] || return 1

    for name in "$entry.${DRAUGR_AGENT:-claude}" "$entry"; do
        case "$name" in
        # An absolute path means exactly itself. There is no search, only the
        # suffix.
        /*)
            if [ -d "$name" ]; then printf '%s' "$name"; return 0; fi
            ;;
        # If not, first the repo, then the library. A local directory with the
        # same name always wins over a shared one.
        *)
            cand="$DR_REPO/$name"
            if [ -d "$cand" ]; then printf '%s' "$cand"; return 0; fi
            cand="$(dr_kit_store)/$name"
            if [ -d "$cand" ]; then printf '%s' "$cand"; return 0; fi
            ;;
        esac
    done

    # Nothing on this disk. A ":" or "@" means a reference format that Draugr
    # does not own. Thus it goes through unchanged, and sbx can reject it with
    # its own words. There is no agent suffix here. Draugr must not add it to
    # the registry tag of a different owner.
    case "$entry" in
        *[:@]*) printf '%s' "$entry"; return 0 ;;
    esac
    return 1
}

# dr_kit_agent_conflicts: the found kits that need a different agent, one on
# each line as "<kit> <agent it wants>".
#
# A kit CAN fix its agent with `requires: agent: claude`. sbx then refuses to
# combine it with a different agent:
#
#   ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
#   kit "x" requires base agent "claude" but was composed with "codex"
#
# The user sees this at `dr-up`, in the words of sbx, two steps away from the
# cause. The kit slug had the same problem. Also, `sbx kit validate` accepts
# such a kit. The conflict exists only when sbx combines the kits. Thus nothing
# else can find it before the create. That is why Draugr reads the field itself.
#
# Only directories. Draugr cannot read a ZIP or an OCI reference here. A guess
# is worse than the answer of sbx.
dr_kit_agent_conflicts() {
    local ref want
    while IFS= read -r ref; do
        [ -d "$ref" ] || continue
        # The field is two levels deep in the YAML. But in this schema, "agent:"
        # occurs only under requires:. Thus one sed is enough. A wrong read here
        # gives a false warning, not a wrong mound.
        want=$(sed -n 's/^[[:space:]]*agent:[[:space:]]*//p' "$ref/spec.yaml" 2>/dev/null | head -1)
        [ -n "$want" ] || continue
        [ "$want" = "${DRAUGR_AGENT:-claude}" ] && continue
        printf '%s %s\n' "$ref" "$want"
    done < <(dr_kit_refs)
    return 0
}

# dr_kit_name_conflicts: the found kits whose `name:` is the name of an agent,
# one on each line as "<kit> <name>".
#
# sbx combines the own kit of the agent with the kit of the project. It refuses
# two kits with the same name:
#
#   ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
#   duplicate kit name "claude" - each kit in a composition must have a unique name
#
# The user sees this at dr-up, in the words of sbx. Nothing in it points to the
# file that caused it. `sbx kit validate` accepts such a kit. The name is legal,
# and the conflict exists only when sbx combines the kits. Thus this is the
# second test that dr-kit must do and sbx does not. The reason is the same as
# for dr_kit_agent_conflicts above.
#
# The names come from dr_kit_reserved_names. They are the agent that you
# configured, and the agents that have a Draugr module. They are not all ten
# agents of sbx. dr_kit_reserved_names tells why.
#
# Only directories, as above. Draugr cannot read a ZIP or an OCI reference here.
dr_kit_name_conflicts() {
    local ref name a
    while IFS= read -r ref; do
        [ -d "$ref" ] || continue
        # Anchored at column 0. `name:` also occurs with an indent under
        # publishedPorts. Only the top-level `name:` is the name of the kit.
        name=$(sed -n 's/^name:[[:space:]]*//p' "$ref/spec.yaml" 2>/dev/null | head -1)
        [ -n "$name" ] || continue
        while IFS= read -r a; do
            [ "$name" = "$a" ] && printf '%s %s\n' "$ref" "$name"
        done < <(dr_kit_reserved_names)
    done < <(dr_kit_refs)
    return 0
}

# dr_kit_refs: each DRAUGR_KIT item that the code found, one on each line, in order.
#
# The order stays the same, because sbx applies the kits in the order that it
# gets them. A later item goes on top of an earlier one. If the code found no
# item, it returns 1. Thus "this project has no kit" stays one fast test.
dr_kit_refs() {
    local entry resolved rc=1
    local -a entries=()
    [ -n "${DRAUGR_KIT:-}" ] || return 1

    # read -ra splits on white space WITHOUT globbing. _dr_data_entries
    # documents the same trap. There, an expansion with no quotes changes a
    # pattern into a list of the files in the current directory.
    read -ra entries <<< "$DRAUGR_KIT"
    for entry in "${entries[@]}"; do
        if resolved=$(dr_kit_resolve "$entry"); then
            printf '%s\n' "$resolved"
            rc=0
        fi
    done
    return "$rc"
}

# dr_kit_missing: the items that the code did not find, one on each line.
#
# The report uses the name, not a path. An item with a typing error HAS no
# path, and that is the problem. "no kit at /repo/lua" hides that the
# code also searched the kit store.
dr_kit_missing() {
    local entry
    local -a entries=()
    [ -n "${DRAUGR_KIT:-}" ] || return 0
    read -ra entries <<< "$DRAUGR_KIT"
    for entry in "${entries[@]}"; do
        dr_kit_resolve "$entry" >/dev/null || printf '%s\n' "$entry"
    done
}

# dr_kit_repo_dir: the first found kit that is in this repo.
#
# `dr-kit save` copies this kit. dr-policy names it when it suggests to move a
# rule into the kit. The list can contain project kits and library kits. An
# instruction for the repo means the kit of the project.
dr_kit_repo_dir() {
    local ref
    while IFS= read -r ref; do
        case "$ref" in
            "$DR_REPO"/*) printf '%s' "$ref"; return 0 ;;
        esac
    done < <(dr_kit_refs)
    return 1
}

# dr_dir_hash <dir>: one digest for a full directory tree.
#
# The code sorts with -z and hashes the names and contents together. Thus the
# result depends on the contents and the names. It does not depend on the
# order in which find found the files.
dr_dir_hash() {
    find "$1" -type f -print0 2>/dev/null \
        | sort -z \
        | xargs -0 sha256sum 2>/dev/null \
        | sha256sum \
        | cut -d' ' -f1
}

# dr_kit_hash <dir>: a digest of the full kit, not only of spec.yaml. initFiles
# and the other files in the directory change what the sandbox gets.
dr_kit_hash() { dr_dir_hash "$1"; }

# dr_kit_hash_all: one digest for all kits in DRAUGR_KIT, in order.
#
# The order is part of the digest, because it is part of the meaning. The same
# two kits in the opposite order can build a different sandbox.
#
# For a remote reference, the digest uses the reference STRING, not the
# contents. No other choice is correct. A hash of the contents needs a
# download of an OCI image at each dr-up, and a tag that can change makes it
# useless. Thus Draugr cannot see a drift when a tag moves. It can see a
# drift when a local directory changes. dr-kit drift says so. It does not
# suggest that it examined all kits.
dr_kit_hash_all() {
    local ref
    {
        while IFS= read -r ref; do
            if [ -d "$ref" ]; then dr_dir_hash "$ref"; else printf '%s\n' "$ref"; fi
        done < <(dr_kit_refs)
    } | sha256sum | cut -d' ' -f1
}

# Where dr-up records the hash of its build. Thus dr-kit drift is a comparison,
# not a guess. The file is in .draugr/, because it describes this checkout,
# not the project. dr-init adds it to .gitignore, with .draugr/tmp/.
dr_kit_stamp() {
    printf '%s/.draugr/kit.applied' "$DR_REPO"
}

# dr_kit_spec_name <dir>: the name of the kit, from its spec.yaml.
#
# sbx combines kits by this name, and refuses the same name two times. A test
# on 0.37.1 showed this. If you add a kit again, and the sandbox already has
# its name, sbx fails with
# 'duplicate kit name "x" - each kit in a composition must have a unique name'.
dr_kit_spec_name() {
    sed -n 's/^name:[[:space:]]*"\{0,1\}\([^"#[:space:]]*\).*/\1/p' "$1/spec.yaml" 2>/dev/null | head -1
}

# The stamp, line by line:
#
#   <combined hash>                     line 1, the same as in all versions
#   kit<TAB><ref><TAB><name><TAB><hash>  one for each kit, in DRAUGR_KIT order
#
# Line 1 stays alone and first. Thus a stamp from an older Draugr (one line,
# nothing else) still gives a correct drift. With the lines for each kit,
# dr-kit apply can tell "a kit was added at the end" from "a kit changed".
# sbx can do the first in place, but not the second.
#
# THE NAME IS EMPTY for a v3 kit, which has no `name:` field, and for a remote
# reference, whose spec.yaml is not here to read. Such a line carries two tabs
# together, and dr_kit_stamp_split below is the only correct way to read one.
dr_kit_stamp_write() {
    local ref
    {
        dr_kit_hash_all
        while IFS= read -r ref; do
            if [ -d "$ref" ]; then
                printf 'kit\t%s\t%s\t%s\n' "$ref" "$(dr_kit_spec_name "$ref")" "$(dr_dir_hash "$ref")"
            else
                # A remote reference. Its string is the only correct value to
                # record, for the reason that dr_kit_hash_all gives.
                printf 'kit\t%s\t\t%s\n' "$ref" "$ref"
            fi
        done < <(dr_kit_refs)
    } > "$(dr_kit_stamp)"
}

# The combined hash of the build of the mound. If there is no stamp, nothing.
dr_kit_stamp_hash() {
    head -1 "$(dr_kit_stamp)" 2>/dev/null
}

# The per-kit lines, as "<ref>\t<name>\t<hash>". For an old stamp, empty. An old
# stamp recorded only the combined hash. "Draugr does not know which kits" is
# an answer that the callers must handle, and must not hide.
dr_kit_stamp_kits() {
    sed -n 's/^kit\t//p' "$(dr_kit_stamp)" 2>/dev/null
}

# dr_kit_stamp_split <line>: the three fields of one such line, into
# DR_KIT_REF, DR_KIT_NAME and DR_KIT_HASH. Nothing, and a failure, for a line
# with fewer than three fields.
#
# NOT `IFS=$'\t' read -r ref name hash`. A tab is IFS WHITESPACE, so bash
# treats a RUN of tabs as one separator, whatever IFS holds. A v3 kit has no
# `name:` field, and a remote reference has no name either, so those lines
# carry two tabs together. read then puts the hash in `name` and leaves `hash`
# empty, and every comparison with it fails. That made `dr-kit apply` report
# "changed after" for an untouched v3 kit, and send you to the one command that
# destroys the clone and the home of the agent. The split below reads the same
# line correctly, and a test covers the empty name.
#
# It reads exactly the first three fields. A fourth, from a later Draugr, is
# left out rather than read as the hash.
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
# Network policy, and the loop that it makes possible
#
# The allow list of a kit is frozen into the sandbox when sbx creates it. To
# change it, you must recreate the sandbox. But `sbx policy allow --sandbox`
# adds a rule to a RUNNING mound, and the rule works at once. A test showed
# this. A host that answered "Blocked by network policy" then answered with
# its own 404, in the same mound, with no restart. Thus you can fix a build in
# small steps, not one recreate at a time. At the end, you write the kit once.
#
# For that loop, Draugr must answer two questions. sbx can answer both, and no
# build tool can:
#
#   what was refused?   `sbx policy log` is the record of the PROXY, so it is
#                       the same for each client. A test with one blocked host
#                       showed this: curl printed nothing, git named the host,
#                       and pip reported "Could not find a version that
#                       satisfies the requirement". Those are three different
#                       messages. One says nothing, and one is wrong. The proxy
#                       logged all of them.
#   what did I open?    so that you do not have to remember it during the loop.
# ---------------------------------------------------------------------------

# dr_policy_denied: the hosts that this mound was refused, one host name on
# each line.
#
# The log records "host:port". The code removes the port, because
# `sbx policy allow network` and the allow list of a kit do not take it. The
# code removes duplicates. A build that retries connects to the same host many
# times, and the count is not useful.
dr_policy_denied() {
    dr_sbx policy log "$DRAUGR_SANDBOX" --json 2>/dev/null         | jq -r --arg n "$DRAUGR_SANDBOX" '
              (.blocked_hosts // [])[]
              | select(.vm_name == $n)
              | .host | sub(":[0-9]+$"; "")' 2>/dev/null         | sort -u
}

# dr_policy_adhoc: the hosts that a person opened for this mound, one on each line.
#
# All rules for this sandbox are in one table, also the rules of the kit. Thus
# the code must separate the two. `editable` is the field with that meaning. A
# rule from the kit artifact is not editable. A rule from `dr-policy --allow`
# is editable. A test showed this. The rule of the kit also has the name
# "kit:<sandbox>", and an ad-hoc rule has only a UUID. Both fields agree.
#
# Status 2 means "cannot tell". The query is captured, not piped straight into
# jq and sort, because the status of a pipeline is the status of its LAST
# command, and sort is content with nothing. A sandbox that sbx cannot reach
# thus gives an empty list, which reads as "nobody opened a host here".
# dr-rm and dr-up --recreate use this list to refuse, so an empty list removes
# their reason to refuse, at the one moment where the rules are destroyed.
dr_policy_adhoc() {
    local _json _hosts
    _json=$(dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null) || return 2
    _hosts=$(printf '%s\n' "$_json" | jq -r --arg s "sandbox:$DRAUGR_SANDBOX" '
              .. | objects
              | select(.applies_to? == $s and .decision? == "allow")
              | select(.resource_type? == "network" and .editable? == true)
              | .resources[]?' 2>/dev/null) || return 2
    [ -n "$_hosts" ] || return 0
    printf '%s\n' "$_hosts" | sort -u
}

# ---------------------------------------------------------------------------
# Host ports: from a mound, connect to a service that runs on THIS machine
# ---------------------------------------------------------------------------
#
# This is the opposite of DRAUGR_WIN_PUBLISH. DRAUGR_WIN_PUBLISH publishes a port where the
# mound listens, so that the host can connect in. This opens a port where the
# HOST listens, so that the mound can connect out. Both are holes, and this
# direction is the more dangerous one. On the other side is a process on your
# machine, outside the sandbox, and the agent can talk to it.

# dr_host_ip: the address that a mound must use for a service on this host.
#
# The address is not a constant. That is the reason for this function. WSL is
# on a Hyper-V network with NAT. Windows selects the subnet when it creates the
# network, at each boot. The address in the subnet comes from DHCP. You cannot
# fix either. WSL 2.6.1 reads networkingMode, dhcpTimeout, and vmIdleTimeout
# from .wslconfig, and it has no natNetwork or natGateway. Thus an address that
# you write down today is wrong after the next reboot. The sandbox policy
# denies by default, so the connection then fails CLOSED and SILENTLY. The
# sandbox accepts the connection and drops it, with no error. That is very
# difficult to debug. Thus the code finds the address when it opens the hole,
# and never stores it.
#
# Use `route get`, not a named interface. The question is "which source
# address does this machine use for outgoing traffic". A mound can send back
# to that address. The answer does not need the interface to be eth0. No packet
# is sent. It is a query of the routing table.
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
# share/ollama-proxy binds 0.0.0.0, and its README said, as a flat fact, that
# nothing off this host can reach it. That holds for a WSL on NAT, and NAT is
# the default. It was measured on the machine this was written on: WSL 2.6.1,
# no .wslconfig, no portproxy rule, eth0 on a 172.19.192.0/20 subnet behind the
# host. It does not hold everywhere, and the two settings that break it both
# belong to the owner of the machine, not to Draugr:
#
#   networkingMode=mirrored   the distro shares the interfaces of the host, so
#                             the same bind is on the LAN
#   a netsh portproxy rule    Windows forwards a port of the LAN into the distro
#
# Draugr can change neither, and must not bind somewhere else instead: a mound
# reaches that proxy from OUTSIDE the distro, so a loopback bind turns the
# feature off. What it can do is stop asserting, and report. The two reporters
# below are the measurement, and dr-doctor is the report.
#
# BOTH FOLLOW THE THREE-ANSWER CONTRACT of docs/HACKING.md: 0 the claim holds,
# 1 it definitely does not, 2 could not find out. A 2 must never collapse into
# a 0 here, because a 0 is a sentence about the network of somebody else.

# _dr_win_home: the Windows user profile of this machine, as WSL sees it.
#
# WSL does not export USERPROFILE into the distro. Measured: unset inside WSL,
# while cmd.exe answers C:\Users\<name>. Thus the second branch is the one that
# runs in practice, and it is the same method, with the same test for an
# unexpanded %VAR%, that dr_find_sbx uses for LOCALAPPDATA.
#
# `dr_agent_mem_host_dir` in lib/agents/claude.sh resolves the same profile with
# its own copy of these four lines. It should call this instead, and that is
# deliberately NOT part of this change: it would change where the memory of an
# agent is looked for, which is not a security fix, and this batch is one.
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

# _dr_wslconfig: the path of %USERPROFILE%\.wslconfig, as WSL sees it. A
# function of its own because it is the seam: a unit test sources common.sh,
# replaces this one, and points it at a fixture.
_dr_wslconfig() {
    local home
    home=$(_dr_win_home) || return 1
    printf '%s/.wslconfig' "$home"
}

# dr_wsl_net_mode: which networkingMode this host sets, and whether a 0.0.0.0
# bind inside the distro stays off the LAN. It PRINTS the mode as it found it.
# The STATUS is the verdict:
#
#   0  default, nat, none, or a value that WSL does not recognise
#   1  mirrored, bridged
#   2  consomme, a networkingMode outside [wsl2], or no file to read
#
# The values and the default are from the wsl-config documentation of Microsoft,
# not from a guess: none, nat, bridged (deprecated), mirrored, and consomme
# (named virtioproxy in the past), the default is NAT, and "if the value is nat
# or an unknown value, NAT network mode is used". That sentence is the reason an
# unrecognised value answers 0 and not 2. consomme answers 2 on purpose: WSL
# falls back to it when NAT fails, so it is probably as confined as NAT is, and
# "probably" is not a thing to print about the LAN of somebody.
#
# [wsl2] is the documented section. The key shipped under [experimental] in WSL
# 2.0.0, and errors in the wild still name experimental.networkingMode, so a
# networkingMode found in another section answers 2 instead of being ignored.
# Ignoring it is the one path that can print a false "not on your LAN".
dr_wsl_net_mode() {
    local file line section='' key value mode='' outside=''
    file=$(_dr_wslconfig) || { printf 'unknown\n'; return 2; }

    # No file is the documented default, and the documented default is NAT. A
    # file that exists and cannot be read is not an answer at all.
    if [ ! -f "$file" ]; then printf 'default\n'; return 0; fi
    [ -r "$file" ] || { printf 'unknown\n'; return 2; }

    while IFS= read -r line || [ -n "$line" ]; do
        # The file is edited on Windows, so it arrives with CRLF line ends and,
        # from Notepad, a UTF-8 BOM. Only the BOM needs its own strip: a
        # carriage return IS in [:space:], so the trim below takes it off, and
        # a second strip for it was dead code that no test was able to tell from its
        # absence. A mutation run established that, and the CRLF test stayed.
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
                # key = value. The documentation itself varies the spacing, so
                # both ends of both halves get trimmed.
                key=${line%%=*}
                value=${line#*=}
                key=${key%"${key##*[![:space:]]}"}
                value=${value#"${value%%[![:space:]]*}"}
                value=${value%"${value##*[![:space:]]}"}

                # The keys are not case-sensitive: that page spells one of its
                # own keys two ways. A repeated key takes the last value, as an
                # INI reader does.
                if [ "${key,,}" = networkingmode ]; then
                    if [ "$section" = wsl2 ]; then mode=${value,,}
                    else                           outside=${value,,}
                    fi
                fi
                ;;
        esac
    done < "$file"

    # The key only outside [wsl2]: name what was found, and vouch for nothing.
    if [ -z "$mode" ] && [ -n "$outside" ]; then
        printf '%s\n' "$outside"
        return 2
    fi

    # The verdict. Every arm prints what was read, so that the report can name
    # the mode instead of translating it.
    case "${mode:-default}" in
        default|nat|none)     printf '%s\n' "${mode:-default}"; return 0 ;;
        mirrored|bridged)     printf '%s\n' "$mode";            return 1 ;;
        consomme|virtioproxy) printf '%s\n' "$mode";            return 2 ;;
        *)                    printf '%s\n' "$mode";            return 0 ;;
    esac
}

# dr_wsl_portproxy: the netsh portproxy rules of this machine, if it has any.
#
#   0  none, so nothing on the Windows side forwards a LAN port into the distro
#   1  at least one. The lines are PRINTED, because which rule it is decides
#      whether it matters, and only a reader can judge that
#   2  no netsh.exe, so not a Windows host, or netsh answered with an error
#
# EMPTINESS IS THE TEST, not a match on the header. The output of netsh is
# localised, so a header in English is not a fact about every machine. Measured
# here with no rules: status 0 and one byte, a newline, thus no non-blank line.
dr_wsl_portproxy() {
    local out
    command -v netsh.exe >/dev/null 2>&1 || return 2
    out=$(netsh.exe interface portproxy show all 2>/dev/null) || return 2
    # grep answers 1 when no line holds a non-space character. That is "none".
    out=$(printf '%s\n' "$out" | tr -d '\r' | grep '[^[:space:]]') || return 0
    printf '%s\n' "$out"
    return 1
}

# dr_reach_resource <side> <port>: what the policy rule has to name.
#
# THIS IS THE WHOLE DIFFERENCE BETWEEN THE TWO SIDES, and everything else about
# them is the same. `win` is Windows 127.0.0.1, which a mound reaches through its
# own proxy as host.docker.internal, and the rule for it names no address, so it
# stays correct across reboots. `wsl` is the address of the machine Draugr runs
# in, which changes at every boot, so the rule has to be written again each time
# and must never be committed anywhere.
dr_reach_resource() {
    local side=$1 port=$2 ip
    case "$side" in
        win) printf 'localhost:%s' "$port" ;;
        wsl) ip=$(dr_host_ip) || return 1
             printf '%s:%s' "$ip" "$port" ;;
        *)   return 1 ;;
    esac
}

# dr_reach_rules <side> <port>: the ids of the rules that dr-reach wrote for it.
#
# The selection is narrow on purpose, because the code gives these ids to
# `policy rm`. A rule came from here only if all of these are true. It is
# editable (thus not from the kit). It is for this mound. It holds EXACTLY ONE
# resource, and that resource is an IPv4 address on <port>. The code does not
# touch a rule that a person wrote for several hosts, or a rule that names a
# domain, even if <port> is in it.
#
# Without this cleanup, each reboot adds one dead rule on the wsl side. Each
# dead rule names an address that does not exist now. The win side has no such
# problem, and the narrow match is still worth having there: it keeps this code
# away from a `localhost:` rule that a kit declared, which it must not remove.
dr_reach_rules() {
    local side=$1 port=$2 re
    case "$side" in
        win) re=$(printf '^localhost:%s$' "$port") ;;
        wsl) re=$(printf '^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+:%s$' "$port") ;;
        *)   return 1 ;;
    esac
    dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null |
        jq -r --arg s "sandbox:$DRAUGR_SANDBOX" --arg re "$re" '
              .. | objects
              | select(.applies_to? == $s and .decision? == "allow")
              | select(.resource_type? == "network" and .editable? == true)
              | select(((.resources? // []) | length) == 1)
              | select(.resources[0] | test($re))
              | .id? // empty' 2>/dev/null
}

# dr_reach_record <side> <sandbox>: the file listing the ports that Draugr
# opened for this mound, on this side, from project configuration.
#
# A rule alone cannot show whether Draugr or a person requested it.
# Keep the list in $DR_RUN_DIR because it only applies to this host and
# mound. If the record is absent, --only reports unrequested ports and
# leaves them open.
# ONE FILE PER SIDE, so that `dr-reach wsl --only` can never close a port that
# the win list asked for. The two sides are independent lists of independent
# rules, and a single record would make each reconcile a danger to the other.
dr_reach_record() {
    printf '%s/reach-%s/%s' "$DR_RUN_DIR" "$1" "$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')"
}

# dr_reach_record_legacy <sandbox>: the record dr-hostport wrote, at the path
# it used before the rename split the two sides.
#
# WHY IT IS STILL READ. $DR_RUN_DIR is under $XDG_STATE_HOME, not under /run, so
# it survives a reboot and a record written months ago is still there. The old
# key only ever opened the WSL machine, so there is no `win` equivalent and
# asking for one is a mistake, not an empty answer.
#
# Without this, an upgrade loses ownership of the rules it already applied: the
# ports stay allowed in the sandbox policy, the new record is empty, and dr-up
# skips the side entirely, so nothing ever reconciles them. Changing a port
# would then leave the old one open with nothing claiming it.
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

# dr_reach_has_record <side> <sandbox>: is there a record with a port in it?
#
# Its own function because dr-up asks the question to decide whether it can skip
# a side, and a `-s` test on dr_reach_record alone cannot see the legacy file.
# One answer, so the skip and the reconcile cannot disagree about what exists.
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
    # The carry-forward is complete once this side has written its own record,
    # so the old file goes. Only then: while it is the only record, it is the
    # only thing that owns those rules. Removed in both branches, because an
    # empty list is a decision too -- "Draugr opens nothing here now" -- and
    # leaving the legacy file would make the next run reconcile all over again.
    if [ "$side" = wsl ]; then
        legacy=$(dr_reach_record_legacy "$sandbox")
        [ "$legacy" = "$f" ] || rm -f -- "$legacy"
    fi
}

# dr_reach_open <side> <port>: what is now allowed on <port> for that side, one
# on each line. For `wsl` those are addresses, and for `win` it is the single
# literal `localhost:<port>`, which is why the caller compares it to the
# resource dr_reach_resource builds rather than to an address.
dr_reach_open() {
    local side=$1 port=$2 re
    case "$side" in
        win) re=$(printf '^localhost:%s$' "$port") ;;
        wsl) re=$(printf '^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+:%s$' "$port") ;;
        *)   return 1 ;;
    esac
    dr_sbx policy ls "$DRAUGR_SANDBOX" --wide --json 2>/dev/null |
        jq -r --arg s "sandbox:$DRAUGR_SANDBOX" --arg re "$re" '
              .. | objects
              | select(.applies_to? == $s and .decision? == "allow")
              | select(.resource_type? == "network" and .editable? == true)
              | .resources[]? | select(test($re))' 2>/dev/null | sort -u
}

# dr_kit_allow_list <kit-dir>: the hosts that a kit already declares.
#
# This is a small reader written by hand, not a YAML parser. Thus it is narrow
# on purpose. It finds `allow:` under `network:`. Then it takes the `- item`
# lines directly below it, and stops at the first line that is not an item.
# That is enough for the format that dr-init writes, and for the files that a
# person writes by hand. It CANNOT go into `deny:` or `publishedPorts:` lower
# in the file. A plain grep for each "-" line does that.
dr_kit_allow_list() {
    [ -f "$1/spec.yaml" ] || return 0
    awk '
        # Record the indent of the allow: key, to find where its block ends.
        /^[[:space:]]*allow:[[:space:]]*(\[\])?[[:space:]]*$/ && innet {
            match($0, /^[[:space:]]*/); allow_indent = RLENGTH; inallow = 1; next
        }
        # v3 keeps phase rules in a capability. Only runtime rules count as
        # adopted permissions; install access does not grant session egress.
        /^[[:space:]]*-[[:space:]]*type:/ { incap = ($0 ~ /com\.docker\.sandbox\/network-policy@1/); innet = 0 }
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

# dr_reach_managed <resource>: true when a reach key owns this rule.
#
# Nobody must keep such a rule, and that changes the answer to two questions.
# A recreate removes it, but dr-up writes it again some seconds later, with the
# address of the day. A warning about the loss makes you look for a way to keep
# a rule that comes back. Also, `dr-kit adopt` must never take it. The kit is
# COMMITTED, and the address is correct only until the next reboot. This
# feature exists so that nobody writes that address down.
#
# The test is narrow on purpose, and it is narrow in two ways now. An IPv4
# address on a port that DRAUGR_WSL_REACH declared comes from here. So does
# `localhost:<port>` for a port that DRAUGR_WIN_REACH declared. A host name on
# either port belongs to a different owner, and the code still reports it.
#
# A `localhost:` rule that a KIT declared is a different thing again: the kit is
# committed, the rule names no address, and it survives a rebuild. That rule is
# not editable, so it never reaches this test.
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

# dr_policy_unadopted: the ad-hoc hosts that the kits of this repo do not declare.
#
# A recreate LOSES these hosts. dr-rm and dr-up protect them. A test showed
# this. A rule for a sandbox does not last longer than the sandbox. After
# `sbx rm`, a lookup of the rule by id gives "policy or rule not found". Thus
# a recreate discards, with no message, the list that you wanted to write down.
#
# If the repo has no kit, each ad-hoc host is unadopted. There is no file
# where it can be written.
#
# Status 2 means "cannot tell", from dr_policy_adhoc.
dr_policy_unadopted() {
    local kit have host adhoc
    # Use EACH kit, not only the kit of the repo. dr-kit adopt writes into one
    # kit, but a host is adopted in any kit that holds it. If not, a project
    # with several kits gets a warning that it will lose hosts that are already
    # written down. The warning offers --force. With --force, you lose the hosts
    # that really were unadopted.
    #
    # The code is written out, not as have=$(...). With set -e, have=$(...)
    # stops the full function when there is no kit. Then "each host is
    # unadopted" becomes "there is nothing to report", with no message. That is
    # the wrong answer in the one direction that loses data.
    have=
    while IFS= read -r kit; do
        [ -d "$kit" ] || continue
        have="$have
$(dr_kit_allow_list "$kit")"
    done < <(dr_kit_refs)
    # Captured before the loop, and not `done < <(dr_policy_adhoc)`, because a
    # process substitution throws the status away. The loop ends because
    # the input ended, and input that ended because the query failed looks
    # exactly like input with no hosts in it.
    #
    # The kit list above is different, on purpose. If dr_kit_refs fails, every
    # host counts as unadopted, and the caller warns about hosts that are
    # already written down. That is noise. This one loses them.
    adhoc=$(dr_policy_adhoc) || return 2
    while IFS= read -r host; do
        [ -n "$host" ] || continue
        # Draugr restores a rule from dr-reach by itself. Thus a recreate does
        # not lose it, and it must not go into the kit.
        if dr_reach_managed "$host"; then continue; fi
        printf '%s
' "$have" | grep -qxF "$host" || printf '%s
' "$host"
    done <<< "$adhoc"
    return 0
}

# ---------------------------------------------------------------------------
# Values that are fixed at creation
#
# Most values that sbx needs are frozen into the sandbox when sbx builds it:
# the image, the agent, the memory limit, the published ports, and each extra
# mount. If you change one of them and run dr-up again, nothing occurs. For a
# mound that exists, dr-up STARTS it. It does not build it again.
#
# Nothing occurs, and there is no message. That is the worst case. You add a
# mount and run dr-go, and the directory is not there. Nothing on the screen
# tells why. Thus dr-up records the values of the build and compares them, as
# it already does for kits.
# ---------------------------------------------------------------------------

# dr_create_facts: the values that are fixed at creation, one KEY=value on each
# line.
#
# DRAUGR_SANDBOX is not in the list. A change to it does not change a mound. It
# names a different mound. DRAUGR_KIT is also not in the list. It has its own
# stamp and its own fix.
dr_create_facts() {
    local k
    for k in DRAUGR_AGENT DRAUGR_CLONE DRAUGR_TEMPLATE DRAUGR_MEMORY DRAUGR_CPUS \
             DRAUGR_WIN_PUBLISH DRAUGR_MOUNTS
    do
        printf '%s=%s\n' "$k" "${!k}"
    done
}

# The file is next to the kit stamp. dr-init adds it to .gitignore for the
# same reason: it describes the mound of this checkout, not the project.
dr_create_stamp() {
    printf '%s/.draugr/create.applied' "$DR_REPO"
}

# dr_checkout_ignores: the files that belong to THIS CHECKOUT and not to the
# project, one per line, for .gitignore.
#
# ONE list, because there were two and they drifted. bin/dr-init had four
# entries and the create-add-all path in this file had three, missing
# .draugr/create.applied, so a repository that Draugr created with that mode
# got a stamp it then reported as an untracked file. A fifth entry added to one
# of two lists is how that happens, so there is now one list.
#
# The entries are matched one at a time by the callers, with grep -qxF, so a
# repository from an older Draugr gains the entries that did not exist then at
# its next dr-init. That also means the strings are compared literally: changing
# the spelling of an entry adds a second line rather than replacing the first.
dr_checkout_ignores() {
    printf '%s\n' \
        '.draugr.local.conf' \
        '.draugr/kit.applied' \
        '.draugr/create.applied' \
        '.draugr/tmp/' \
        'appsandbox.log'
}

# dr_stamps_warn_untracked: say so when git ignores neither stamp.
#
# dr-up writes .draugr/create.applied, and .draugr/kit.applied for a mound with
# kits, into YOUR repository at each create. Both describe this checkout and not
# the project, so dr-init puts them in .gitignore, but dr-init runs ONCE, at the
# start. A project set up before one of those entries joined that list never got
# it, and the file then shows as an untracked file for ever. That is not merely
# untidy: with DRAUGR_REQUIRE_CLEAN=true it blocks dr-go, and the refusal there
# talks about an uncommitted file rather than about a missing ignore rule. A real
# project hit exactly that, two months after its kit was written.
#
# `??` FROM git status IS THE WHOLE TEST, because it is the symptom itself. An
# ignored stamp prints nothing. A stamp that somebody chose to commit prints
# nothing or " M", which is a different matter and must not be nagged about.
#
# It warns and changes nothing. Writing to .gitignore belongs to dr-init, not to
# the command whose job is to start a mound.
dr_stamps_warn_untracked() {
    local f missing=()
    for f in "$(dr_create_stamp)" "$(dr_kit_stamp)"; do
        [ -f "$f" ] || continue
        case "$(git -C "$DR_REPO" status --porcelain -- "$f" 2>/dev/null)" in
            '??'*) missing+=("${f#"$DR_REPO"/}") ;;
        esac
    done
    [ ${#missing[@]} -gt 0 ] || return 0
    dr_warn "git does not ignore: ${missing[*]}"
    dr_warn "  of this checkout, not of the project. Untracked, it blocks dr-go. Add the rules:  dr-init"
}

# dr_create_drift: names the keys that differ from the values of the build.
#
# If there is no stamp, it says nothing. A mound that is older than this code
# has no drift. Its state is unknown. A guess gives a false warning at
# each dr-up. For the same reason, the code skips a key that is not in the
# stamp. An older Draugr wrote that file and did not record the key.
dr_create_drift() {
    local stamp k
    stamp=$(dr_create_stamp)
    [ -f "$stamp" ] || return 0
    while IFS='=' read -r k _; do
        grep -q "^$k=" "$stamp" || continue
        grep -qxF "$k=${!k}" "$stamp" || printf '%s\n' "$k"
    done < <(dr_create_facts)
    return 0
}

# ---------------------------------------------------------------------------
# The shared skills store
#
# Tests in Phase 2 showed this, and Phase 6 tested it again. sbx mounts this one
# directory READ-WRITE into each mound, at /home/agent/.claude/skills. It stays
# after sbx rm. It is the only path through which a sandbox can leave files for
# a later sandbox. Thus it is the exception to "the sandbox cannot write to the
# host", and it holds instructions for agents.
# ---------------------------------------------------------------------------

# dr_skills_dir: the location of that store. It comes from the location of sbx,
# and is not fixed in the code. sbx.exe is at <root>/bin/sbx.exe, and the store
# is under <root>/sandboxes/state/. The function prints the path, also if it
# does not exist yet. It returns 1 only when it cannot find sbx.
dr_skills_dir() {
    local sbx_exe
    sbx_exe=$(dr_find_sbx) || return 1
    printf '%s/sandboxes/state/agent-skills' "$(dirname "$(dirname "$sbx_exe")")"
}

# dr_plugin_skills <plugin store>: one line "<skill> <plugin>@<marketplace>
# <version>" for each skill of an INSTALLED plugin in that library.
#
# It is here and not in dr-plugin, because dr-skills reports it too. One shared
# function is a better link than a call from one command to the other.
#
# A plugin DECLARES nothing about its skills. plugin.json holds hooks, MCP
# servers, and more, but skills follow the convention skills/<name>/SKILL.md.
# Thus this code walks the directories. It skips a directory without SKILL.md,
# because that is not a skill. The agent skips it too.
#
# The `name:` of the front matter wins over the directory name, because the
# agent matches on it, and the two can differ. sed reads one scalar, with no
# YAML parser. One plugin already has a block scalar for `description:`, so a
# simple read of THAT is wrong. The dependencies of Draugr are git, jq, and
# rsync. dr-kit reads displayName in the same simple way.
#
# The output is sorted, so the order does not depend on the key order in the JSON.
dr_plugin_skills() {
    if [ "${DRAUGR_AGENT:-claude}" = codex ]; then dr_codex_plugin_skills "$1"; return; fi
    local seed=$1/seed
    [ -f "$seed/installed_plugins.json" ] || return 0
    {
        local id ver plug mkt dir name
        while read -r id ver; do
            # Test both, as two tests. A && B || C is not if-then-else. The
            # version is half of the cache path, so Draugr cannot find an entry
            # without one.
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
# An agent that keeps a state for each project names the directory after the
# ABSOLUTE PATH of the project. Thus one repository has a different key on
# each side of the boundary:
#
#   Windows   C:\Code\Draugr       c--Code-Draugr
#   WSL       /mnt/c/Code/Draugr   -mnt-c-Code-Draugr
#   Mound     /c/Code/Draugr       -c-Code-Draugr
#
# The encoding is the one of Claude Code. lib/agents/claude.sh tells what
# occurs to the memory of an agent when a copy crosses the boundary with no
# rename. The encoder is HERE, not there. The store of Draugr uses the Windows
# form to name the part of each repo, for each agent.
# ---------------------------------------------------------------------------

# Published Codex packages have their own receipt. Reading it cannot execute
# plugin code and cannot mistake a Claude registry for a Codex installation.
dr_codex_plugin_skills() {
    local seed=$1/codex/seed row id name m ver dir skill
    [ -f "$seed/library.json" ] || return 0
    while IFS= read -r row; do
        read -r id name m ver <<< "$row"
        # Each component is checked separately. Concatenating them hides
        # an empty component or a traversal name inside otherwise safe text.
        # Here a bad row is skipped rather than fatal: this function only
        # LISTS, and one unreadable entry must not hide the rest.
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

# dr_mem_key <absolute-path>: encode a path as Claude Code names its directory.
#
# Change a Windows drive letter to lowercase. Then change each "/", "\", and ":"
# into "-". Thus a leading separator gives a leading "-". That is why the WSL
# and mound forms start with "-", and why the Windows form has "--" in place
# of "C:\".
#
# Only those three characters are known to change. The rest of the path keeps
# its case, as "c--Code-Draugr" shows. Nobody knows what occurs to a space or
# other punctuation in a repo name. Thus dr-mem compares the answer with the
# mound, and does not trust it. Keep this encoding stable for existing stores.
dr_mem_key() {
    local p=$1
    # Change only the drive letter to lowercase. "Code" and "Draugr" keep their
    # capitals.
    case "$p" in
        [A-Za-z]:*) p="$(printf '%s' "${p:0:1}" | tr '[:upper:]' '[:lower:]')${p:1}" ;;
    esac
    # In single quotes, '\\' is two characters. tr reads them as one escaped
    # backslash. Thus SET1 is the three characters / \ : and SET2 is three
    # hyphens. This is not an escape for bash. Thus the linter needs the
    # directive below.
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

# Where dr-mem collects a transfer in the mound. The transfer can be several
# files in several places. Thus the code packs them into this one directory
# and moves it with one `sbx cp`. That is simpler. After the copy, the code can
# make sure that the directory exists, and does not have to trust it.
#
# It is under .cache/, next to the attach rcfile. The agent owns this temporary
# path. Nothing else reads it, and a mound that was wiped creates it again.
# shellcheck disable=SC2034  # dr-mem and the agent modules read it
DR_MOUND_STAGE="$DR_MOUND_HOME/.cache/draugr/mem"

# dr_mem_store_dir <repo>: the part of $DRAUGR_MEM_STORE for this repo.
#
# Its name uses the WINDOWS key, for two reasons. It has no leading "-", so a
# command cannot read it as an option. Also, a Claude install on the host uses
# the same name for the same repo. Thus you can find your way in the store by
# hand.
#
# Then a directory for each agent. The memories of two agents about the same
# project are two different things. They must not overwrite each other. They
# also do not have the same FORMAT. The memory of Claude Code is a directory
# of markdown. The memory of Codex is markdown and SQLite. The repo comes
# first, not the agent. Thus all data about one project stays in one place.
dr_mem_store_dir() {
    printf '%s/%s/%s' "${DRAUGR_MEM_STORE%/}" "$(dr_mem_key_win "$1")" \
        "${DRAUGR_AGENT:-claude}"
}

# dr_mem_store_migrate <repo>: move a store from before 0.2.0 under its agent.
#
# Before the store had a directory for each agent, the memory of this repo was
# directly in its part. Only Claude Code was able to write it. Thus it goes under
# claude/. It does NOT go under the agent of the current configuration. If it
# does, the first test of Codex puts the memories of Claude under Codex.
#
# The code tells the user, and does not move the data silently. The data of the
# user moves on the disk. One line of text costs less than the confusion when
# the user finds the data in a different place.
dr_mem_store_migrate() {
    local old new entry
    old="${DRAUGR_MEM_STORE%/}/$(dr_mem_key_win "$1")"
    new="$old/claude"

    # The old format is memory/ directly in the part of the repo. If claude/
    # already exists, there is nothing to do. A part that holds neither is a
    # store that this version wrote.
    [ -d "$old/memory" ] || return 0
    [ -d "$new" ] && return 0

    # The export marker and the backup copy (one mv to restore) move with it.
    # If not, the store in its new place forgets that it was exported. The
    # marker is what makes `dr-mem import` trust it with no question.
    mkdir -p "$new"
    for entry in memory memory.previous .draugr-export; do
        if [ -e "$old/$entry" ]; then mv "$old/$entry" "$new/$entry"; fi
    done
    dr_info "moved $old into claude/; the memory store now has one directory for each agent"
    return 0
}

# ---------------------------------------------------------------------------
# Commands in the mound
#
# `sh -c 'script' sh ARG` makes ARG the $1 of the script. The paths go in as
# arguments, not into the script text. Thus no part of a path can become shell
# syntax, and the scripts stay in single quotes and easy to read.
#
# The agent modules use these functions. Thus they are here, and not in dr-mem,
# where they were first. A module must be able to look into the mound, to
# answer questions about what the agent wrote.
# ---------------------------------------------------------------------------

# Quiet: for probes and lists. There, a failure is an answer and not a fault,
# and the message of sbx is only noise.
dr_mound_sh() {
    local script=$1; shift
    dr_sbx exec "$DRAUGR_SANDBOX" -- sh -c "$script" sh "$@" 2>/dev/null
}

# With messages: for the calls that change something. There, the reason of a
# failure is important.
dr_mound_run() {
    local script=$1; shift
    dr_sbx exec "$DRAUGR_SANDBOX" -- sh -c "$script" sh "$@"
}

# dr_stage: a temporary directory that sbx.exe can see.
#
# `sbx cp` is a Windows binary, and its HOST argument must be a WINDOWS path.
# A test on sbx 0.37.1 showed that both of these fail:
#
#   sbx cp <name>:/tmp/x /home/you/dest      ERROR: … GetFileAttributesEx \home\you
#   sbx cp <name>:/tmp/x /mnt/c/Code/dest    ERROR: … GetFileAttributesEx \mnt\c\Code
#
# The reason is that sbx changes the leading "/" into "\", and looks for it on
# the current drive. Only C:\… works. $DRAUGR_MEM_STORE can be anywhere, also on
# the ext4 of WSL, where sbx cannot go. Thus each transfer goes through a
# directory on a Windows drive, and dr_require_win_path below says so for the
# one this function picks.
#
# It sets DR_STAGE (the WSL path) and DR_STAGE_WIN (the same directory, in the
# format for sbx). The caller must remove DR_STAGE with a trap. It holds memory
# files, and those must not stay on the disk after a crash.
#
# AND IT IS NOT IN THE REPOSITORY ANY MORE. It used to be
# `$DR_REPO/.draugr/tmp/$$`, which has three separate problems, all of them
# about a directory that something else can write:
#
#   1. A mound with the repository bind-mounted (DRAUGR_CLONE=false) writes
#      that path. So does a `dr-data pull` that carried a `.DRAUGR` of its own
#      before the check above learned to refuse one.
#   2. `.draugr/tmp` was not validated. If it is a link, every step below
#      acts somewhere else: the `rm -rf` deletes there and the staged files
#      land there. A link is the whole of the attack, and nothing else is needed.
#   3. The name was the pid, which is predictable and reused. The `rm -rf`
#      in front of it was there to clear a stale one, and a deletion of a
#      predictable path is the primitive an attacker wants.
#
# So: a root that only the host user writes, a random name, exclusive
# creation, and nothing deleted on the way in.
#
# dr_stage_root: the host-owned directory that holds the staging directories.
#
# %LOCALAPPDATA%\Draugr, where the forge already keeps its tunnel log. It is
# per-user, it is outside every checkout, and it is on a Windows drive, which
# `sbx cp` requires (see the paragraph above). C:\Temp and the like are not
# usable for this: another local account can pre-create a name there.
dr_stage_root() {
    if [ -n "${DRAUGR_STAGE_ROOT:-}" ]; then
        printf '%s' "${DRAUGR_STAGE_ROOT%/}"
        return 0
    fi

    local lad=''
    # Git Bash has it in the environment. WSL does not, so ask Windows, the
    # same way dr_find_sbx does, and never guess the user name.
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

# Staging holds memory files and the files that a pull lands. The old path
# deleted the directory of the previous run on the way IN, which is how the
# bytes of a crashed run left the disk. A random name cannot do that, so the sweep is
# explicit, and it names only what this function creates.
_dr_stage_prune() {
    # -type d is false for a link, so a planted link is not followed and not
    # deleted. -mmin +1440 is "older than a day": long enough that a running
    # transfer of any size is never in range.
    find "$1" -maxdepth 1 -type d -name 'stage.*' -mmin +1440 \
        -exec rm -rf {} + 2>/dev/null || true
}

dr_stage() {
    # No root is a refusal, never a quiet return to the old repo-local path.
    local root
    root=$(dr_stage_root) || dr_die \
        "Draugr has nowhere to stage this transfer" \
        "It stages outside the repository now, in %LOCALAPPDATA%\\Draugr\\stage." \
        "Windows did not answer with LOCALAPPDATA here. Name a directory on a" \
        "Windows drive instead:  DRAUGR_STAGE_ROOT=/mnt/c/Temp/draugr-stage"
    dr_require_win_path "$root"

    mkdir -p "$root" 2>/dev/null || dr_die "could not create the staging root $root"

    # The two components Draugr creates get the link test. Either one, if it is
    # a link, moves everything below it, which is the hole this root closes.
    # Above them is the LOCALAPPDATA of the user, and what they do there is
    # their business.
    local parent=${root%/*}
    if [ -L "$parent" ] || [ -L "$root" ]; then
        dr_die "the staging root goes through a link: $root" \
            "Draugr stages untrusted files there and will not follow a link into" \
            "a directory it does not own. Remove the link, or name another root:" \
            "DRAUGR_STAGE_ROOT=/mnt/c/Temp/draugr-stage"
    fi
    [ -d "$root" ] || dr_die "the staging root is not a directory: $root"

    # mktemp -d: a random name, created with O_EXCL. Two runs cannot pick the
    # same directory, nothing has to be deleted to make room, and there is no
    # name for anyone else to plant in advance.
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
# THREE CHANNELS CARRY UNTRUSTED BYTES ONTO THIS HOST, and each one used to do
# the same steps in its own order, with its own gaps: the data pull (rsync out
# of the mound), the memory export (sbx cp out of the mound) and the Codex
# plugin build (sbx cp out of a build mound). The security review calls the fix
# hardening 1 and proposes one quarantine that owns the whole transaction.
#
# THIS IS THE OTHER SHAPE, AND IT IS DELIBERATE. The three transfers genuinely
# differ (rsync over ssh, sbx cp, a local copy), so one function that owns the
# transaction needs a callback for the only part that is not shared, and
# three readable flows become one indirect one. What IS the same in all
# three is every question that decides whether the bytes may land, and that is
# what lives here:
#
#   dr_stage                    a host-owned directory outside the repository
#   dr_incoming_validate_tree   what shape the tree may have
#   dr_incoming_within_limits   how much of it there may be
#   dr_incoming_dest_ok         where it may be published
#   dr_incoming_publish         the swap itself, by rename and never in place
#
# A caller that skips a step now skips it visibly, in its own code, where a
# reader and a test can see it. docs/SECURITY.md states the sequence for a
# user; docs/HACKING.md states it for whoever adds a fourth channel.
#
# THE ORDER IS PART OF THE CONTRACT. The shape test comes first, because every
# later step assumes it: `-type f` is a complete account of the bytes only once
# links and special files are refused, and a destination test on a tree that
# still holds a link answers about the wrong place.

# dr_incoming_validate_tree <tree>: may a tree of this SHAPE be published?
#
# This was dr_mem_validate_tree. The name was already wrong, because the Codex plugin
# library and, with this change, the data pull ask the same question. A
# name that says `mem` invites a fourth channel to write its own copy.
#
# Staging can be inside a read-only source mount. A link must be refused before
# a copy can expose its target, including a link inside an approved directory.
dr_incoming_validate_tree() {
    local path=$1 bad
    [ -d "$path" ] && [ ! -L "$path" ] || return 1
    bad=$(find "$path" \( -type l -o ! -type f -a ! -type d \) -print -quit) || return 1
    [ -z "$bad" ] || { dr_error "the incoming tree holds a link or a special file: $bad"; return 1; }
    # The escaped-name output of sha256sum cannot be compared by the line protocol.
    bad=$(find "$path" -name '*[[:cntrl:]\\]*' -print -quit) || return 1
    [ -z "$bad" ] || { dr_error "the incoming tree holds an unsafe file name"; return 1; }
}

# dr_size_bytes <value>: a size written as 4096, 64K, 512M, 8G or 2T, in bytes.
#
# A bare number is bytes, which is what DRAUGR_DATA_DIFF_MAX has always been.
# The suffixes exist because a limit nobody can read is a limit nobody sets,
# and 8589934592 is not a number a person checks. Anything else is a refusal
# rather than a guess: a typo in a limit must not read as "no limit".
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

# dr_incoming_within_limits <tree>: is there a sane amount of it?
#
# WHAT THIS DOES NOT DO, said here because the word of the review is "quota" and a
# quota is not what any of the three channels can have. In all three the bytes
# are already on this disk when this runs: the whole point of the staged pull
# is that the transfer and the review are one observation, and sbx cp has no
# cap of its own either. So this bounds what gets PUBLISHED: into your
# repository, your memory store, your plugin library. The staging copy
# goes when the trap of the caller removes it. A mound that sends an absurd tree
# fills the staging root for the length of one command, and changes nothing
# that outlives it.
#
# Bounded at all is the point. The defaults are far above every real memory
# store, plugin library and data set measured in this project, so a refusal
# here means something surprising arrived, and it names the key, because a
# limit somebody cannot raise is a limit they work around.
#
# It runs AFTER dr_incoming_validate_tree. `-type f` is the whole of the bytes
# only once a link cannot point out of the tree.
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
    # Both off is "no limit", which is a decision the user is allowed to make.
    # A tree nobody set a limit for is not walked at all.
    #
    # THE COUNT IS CHECKED THE SAME WAY THE SIZE IS, and for the same reason: a
    # value that is not a number must not reach `[ "$files" -gt "$maxf" ]`,
    # where the test answers 2 ("integer expression expected"), the `if` does
    # not fire, and the function returns 0. That is a typo reading as "no
    # limit", which is the whole defect this review is about.
    case "$maxf" in
        ''|0)      maxf='' ;;
        *[!0-9]*)  dr_error "DRAUGR_INCOMING_MAX_FILES is not a number: $maxf"; return 1 ;;
    esac
    case "$maxb" in ''|0) maxb='' ;; esac
    [ -n "$maxf" ] || [ -n "$maxb" ] || return 0

    # One walk for both answers. A size printed per file and summed costs what
    # du costs, and needs no second traversal for the count.
    read -r files bytes < <(find "$tree" -type f -printf '%s\n' 2>/dev/null |
        awk '{ n++; b += $1 } END { printf "%d %d\n", n, b }')

    # Each refusal names the key, and the byte one names the value as written
    # as well as in bytes: "8G" is what the user typed and the number is what
    # the comparison used, and a surprise is usually in the difference.
    if [ -n "$maxf" ] && [ "$files" -gt "$maxf" ]; then
        dr_error "the incoming tree holds $files files, and DRAUGR_INCOMING_MAX_FILES is $maxf"
        return 1
    fi
    if [ -n "$maxb" ] && [ "$bytes" -gt "$maxb" ]; then
        dr_error "the incoming tree holds $bytes bytes, and DRAUGR_INCOMING_MAX_SIZE is $DRAUGR_INCOMING_MAX_SIZE ($maxb)"
        return 1
    fi
    return 0
}

# dr_incoming_dest_ok <root> <dest>: may the published tree land at <dest>?
#
# THE NAME OF A PLACE IS NOT THE PLACE. dr_path_contained resolves both sides
# first, so a link anywhere above <dest> that leaves <root> is already caught
# by the containment test, because the resolved path is simply somewhere else. What it
# cannot answer is the two questions that only matter when something is about
# to be REPLACED there, and those are here:
#
#   the parent must exist and be a real directory, because a rename into a
#   link publishes into whatever the link names, with the right path printed
#   in the receipt
#
#   <dest> itself, if it exists, must be a real directory, because the publish
#   below moves the old one aside, and moving a link aside leaves the tree it
#   pointed at exactly where it was
#
# <root> is the directory Draugr owns for this channel: the repository, the
# memory store of this repo, the plugin library. It is NOT the %LOCALAPPDATA%
# or home of the user. What they do above the root is their business, and
# dr_stage says the same thing about the staging root.
dr_incoming_dest_ok() {
    local root=$1 dest=$2 parent
    [ -n "$root" ] && [ -n "$dest" ] || return 1
    if [ ! -d "$root" ] || [ -L "$root" ]; then
        dr_error "the destination root is not a directory of its own: $root"
        return 1
    fi
    parent=${dest%/*}
    [ "$parent" != "$dest" ] || parent=.
    if [ ! -d "$parent" ] || [ -L "$parent" ]; then
        dr_error "the directory that is to hold the published tree is a link, or is absent: $parent"
        return 1
    fi
    if [ -e "$dest" ] && { [ -L "$dest" ] || [ ! -d "$dest" ]; }; then
        dr_error "what is at the destination is a link or not a directory: $dest"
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
        dr_error "the destination root is not a directory of its own: $root"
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
        dr_error "the directory that is to hold the file is a link, or is absent: $parent"
        return 1
    fi
    if [ -L "$dest" ]; then
        dr_error "what is at the destination is a link: $dest"
        return 1
    fi
    if [ -e "$dest" ] && [ ! -f "$dest" ]; then
        dr_error "what is at the destination is not a plain file: $dest"
        return 1
    fi
    if ! dr_path_contained "$root" "$dest"; then
        dr_error "the destination is not inside $root: $dest"
        return 1
    fi
    return 0
}

# dr_incoming_publish <staged> <dest> [<keep>]: the swap, by rename.
#
# Never a write in place: a stopped publication must leave the destination as
# it was, not as a mixture of this tree and the last one. A rename within one
# file system is the only step here that cannot be half done.
#
# <keep> is where the copy being replaced goes, and the CALLER names it. The
# two callers already have names their users know (memory.previous, which one
# mv brings back, and seed.old), and renaming those to one shared spelling
# is churn with no security in it. With no <keep>, the old copy is
# removed instead. Nothing uses that today, and the day something does, a
# reviewer sees that it chose to.
#
# It does NOT call dr_incoming_dest_ok itself. The callers have more to say
# about their own destination than this function has, and a check that is
# also made somewhere else is a check that one of the two copies will outlive.
dr_incoming_publish() {
    local staged=$1 dest=$2 keep=${3:-}
    if [ ! -d "$staged" ] || [ -L "$staged" ]; then
        dr_error "there is no staged tree to publish at $staged"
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
        dr_error "the archive holds a member that is not a plain file or a directory (type '$bad')"
        return 1
    fi
    [ "$DR_ARCHIVE_MEMBERS" -gt 0 ] || { dr_error "the archive holds nothing"; return 1; }

    # Pass two reads names from the short listing. Reject an absolute
    # name or a full .. component. A name such as ..config is valid.
    bad=$(
        tar -tzf "$file" 2>/dev/null | awk '
            bad == "" && ($0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/) { bad = $0 }
            END { print bad }'
        exit "${PIPESTATUS[0]}"
    ) || { dr_error "could not list the members of $file"; return 2; }
    if [ -n "$bad" ]; then
        dr_error "the archive holds a member that would be written outside the staging directory: $bad"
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
        dr_error "$file lists $DR_ARCHIVE_MEMBERS members, and DRAUGR_INCOMING_MAX_FILES is $maxf"
        return 1
    fi
    if [ -n "$maxb" ] && [ "$DR_ARCHIVE_BYTES" -gt "$maxb" ]; then
        dr_error "$file would write $DR_ARCHIVE_BYTES bytes, and DRAUGR_INCOMING_MAX_SIZE is $DRAUGR_INCOMING_MAX_SIZE ($maxb)"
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
        dr_error "the archive has no $sums, so nothing in it can be checked"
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
    [ "$n" -gt 0 ] || { dr_error "$sums is empty, so nothing in the archive can be checked"; return 1; }

    listed=$(printf '%s\n' "${names[@]}" | LC_ALL=C sort)
    dup=$(printf '%s\n' "$listed" | uniq -d | head -1)
    if [ -n "$dup" ]; then
        dr_error "$sums names one file twice: $dup"
        return 1
    fi
    # `|| :` inside the braces: grep answers 1 when it selects no line, which
    # is an archive holding nothing but its own hash list. After the pipe that
    # 1 would become the status of the whole pipeline under pipefail, and the
    # assignment would end the command instead of reporting an empty archive.
    present=$(cd "$tree" && find . -type f -printf '%P\n' |
        { grep -vxF "$sums" || :; } | LC_ALL=C sort)
    missing=$(comm -23 <(printf '%s\n' "$listed") <(printf '%s\n' "$present"))
    if [ -n "$missing" ]; then
        dr_error "$sums names file(s) that the archive does not carry:"
        printf '%s\n' "$missing" | sed 's/^/    /' >&2
        return 1
    fi
    extra=$(comm -13 <(printf '%s\n' "$listed") <(printf '%s\n' "$present"))
    if [ -n "$extra" ]; then
        dr_error "the archive holds file(s) that its $sums does not name:"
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
    # grep -m1 and a literal prefix: the first binding wins, and a key is a
    # simple name so there is nothing in it for a regex to read.
    line=$(printf '%s\n' "$out" | grep -m1 "^$key=") || return 1
    printf '%s\n' "${line#*=}"
    return 0
}

# ---------------------------------------------------------------------------
# git to and from the mound
# ---------------------------------------------------------------------------

# dr_sandbox_url -> ssh://<sandbox>.sbx/<mound path>
#
# Always ssh, never the git:// daemon that sbx publishes. That daemon listens
# on the *Windows* loopback. WSL2 cannot connect to it across its NAT, and its
# port changes at each start. ssh needs no port and no NAT crossing. It
# matches the *.sbx block that dr-setup writes. A test showed that it also
# starts a stopped sandbox when you connect.
#
# It reads DR_REPO and DRAUGR_SANDBOX, and does not take them as arguments.
# Each caller already ran dr_context. Parameters are a second way to give the
# same values, and the two can disagree.
dr_sandbox_url() {
    local mound
    mound=$(dr_path_mound "$DR_REPO") || dr_die \
        "$DR_REPO is not on a Windows drive, so it has no path in the mound"

    # THE SAME PATH WORKS IN THE VM. By good luck, this is one line and not a
    # translation layer. The mound path is the WSL path without /mnt. Thus
    # /mnt/c/Code/MyGame becomes /c/Code/MyGame. A test in the guest showed that
    # git 2.56.0 from MSYS2 changes /c/Users into C:\Users. `git -C /c/Users
    # rev-parse` answered "not a git repository", not "cannot change to". Thus
    # only the ssh HOST is different.
    printf 'ssh://%s%s' "$(dr_sandbox_ssh_host)" "$mound"
}

# dr_sandbox_ssh_host: the ssh host for the far end of this project.
#
# ONE PLACE, because three commands build it, and they must agree. They are dr-sync through
# dr_sandbox_url, the rsync target of dr-data, and the vscode-remote URI of dr-code. Before,
# each wrote "$DRAUGR_SANDBOX.sbx" itself. That was correct while a mound was the only
# possible far end. When that changed, they became different with no message. If dr-sync
# connects to the VM and dr-data connects to the mound, it takes a day to see it.
#
# A mound is <name>.sbx. The ProxyCommand that sbx installs in ~/.ssh/config finds it. A forge
# VM is <name>.forge. The one `Host *.forge` block that `dr-setup --forge` writes finds it.
# There is one block for all VMs, because the host port is fixed. A block for each VM is
# the same text with a different Host line (docs/FORGE.md, "The pinned port has a price").
# Neither is a configuration key. One name for one machine is easier to keep correct than
# two. `dr-forge doctor` makes sure that the alias resolves. Without it, git fails with
# "could not resolve hostname".
#
# The suffix is written here AND in lib/forge/common.sh. Do not remove that duplicate. No
# core script can source the forge library (docs/FORGE.md, "Optional by construction"),
# so the two cannot share a definition. tests/forge.bats makes sure that they agree.
dr_sandbox_ssh_host() {
    if [ -n "${DRAUGR_FORGE:-}" ] && [ "${DRAUGR_SANDBOX:-}" = "$DRAUGR_FORGE" ]; then
        printf '%s.forge' "$DRAUGR_FORGE"
        return 0
    fi
    printf '%s.sbx' "${DRAUGR_SANDBOX:-}"
}

# dr_remote_ensure: set $DRAUGR_REMOTE to the mound. If the remote does not
# exist, create it. It prints the URL. The code always sets the URL. A rename
# of the sandbox or a move of the repo changes it, and an old remote fails in
# a confusing way.
dr_remote_ensure() {
    local url
    url=$(dr_sandbox_url)

    # `git remote` lists one name on each line. -x anchors the match, so that
    # "draugr" does not match a remote with the name "draugr-old".
    if git -C "$DR_REPO" remote | grep -qx "$DRAUGR_REMOTE"; then
        git -C "$DR_REPO" remote set-url "$DRAUGR_REMOTE" "$url"
    else
        git -C "$DR_REPO" remote add "$DRAUGR_REMOTE" "$url"
        dr_debug "added remote $DRAUGR_REMOTE -> $url"
    fi

    # A second refspec, next to the default +refs/heads/* of git. dr-send puts
    # your commits at refs/remotes/host/<branch> IN the mound. refs/heads/* never
    # shows that ref. Only with a copy of it back can the host tell "the mound
    # never got this" from "the mound has it, and the agent did not merge it".
    # See dr_send_state.
    #
    # Use --add with a guard. git remote add already wrote one refspec, and a
    # second call must not add duplicates.
    if ! git -C "$DR_REPO" config --get-all "remote.$DRAUGR_REMOTE.fetch" \
         | grep -qxF "$DR_SENT_REFSPEC"; then
        git -C "$DR_REPO" config --add "remote.$DRAUGR_REMOTE.fetch" "$DR_SENT_REFSPEC"
    fi
    printf '%s' "$url"
}

# Not in refs/remotes/, on purpose. All refs there are "branches in the mound",
# and this is the copy of OUR branch in the mound. Under refs/remotes, it shows
# in git branch -r and in dr_other_branches, as work to review.
DR_SENT_REFSPEC='+refs/remotes/host/*:refs/draugr/sent/*'

dr_sent_ref() { printf 'refs/draugr/sent/%s' "$DRAUGR_BRANCH"; }

# dr_merged_ref: what the mound has MERGED, as against what it was given.
#
# dr-send --merge merges inside the mound. Nothing of that reaches the host, so
# the host could not tell a delivery the agent took from one still waiting, and
# dr-status went on asking for a merge that had already happened.
#
# Separate state, and not a move of <remote>/<branch>. That ref is the only
# thing in the repository that reaches the fetched work of the agent, and
# dr_tracking_ref_follow_head holds the full reason. This ref makes nothing
# unreachable: it names a commit that HEAD also reaches.
dr_merged_ref() { printf 'refs/draugr/merged/%s' "$DRAUGR_BRANCH"; }

# dr-rm removes no refs at all, so a merged ref outlives the mound it describes,
# exactly as the sent ref already does. It cannot reach the screen: a new mound
# starts at HEAD, dr_tracking_ref_follow_head then puts <remote>/<branch> at
# HEAD, `behind` is 0, and dr-status prints no unsent row to be wrong in.

# dr_send_state: why the branch of the mound is behind your branch. With only
# draugr/<branch>, you cannot tell these three cases apart:
#
#   not-sent   the mound never got these commits          -> dr-send
#   unmerged   dr-send gave them, but the branch of the    -> dr-send --merge
#              agent did not merge host/<branch> yet
#   merged     the mound merged them                      -> dr-sync
#
# Without the first difference, dr-sync always said "send them with dr-send".
# You sent, it still said send, and a second send did nothing, because the
# commits were already there. A user went around that loop two times and
# reported it.
#
# Without the second, the same loop came back one step later. dr-send --merge
# merges inside the mound and writes nothing in the host repository, so neither
# the count nor the state changed, and the screen went on saying "Use dr-send
# --merge" after a merge that had worked. The same user reported that loop too.
# dr-send --merge now records the merge, and this function reads it.
dr_send_state() {
    local sent merged
    sent=$(dr_sent_ref)
    if ! git -C "$DR_REPO" rev-parse --verify --quiet "$sent" >/dev/null; then
        printf 'not-sent\n'
        return 0
    fi
    # Test for an ancestor, not for equality. If you send, then commit one more
    # time locally, you really have something new to send.
    if ! git -C "$DR_REPO" merge-base --is-ancestor HEAD "$sent" 2>/dev/null; then
        printf 'not-sent\n'
        return 0
    fi
    # merged is read HERE: after not-sent, and before unmerged. After not-sent,
    # because a commit made since the send is something new to send whatever the
    # mound merged earlier. Before unmerged, because unmerged is the answer this
    # one exists to replace, and an earlier test would win every time.
    #
    # Equality, and not an ancestor test. The ref names WHICH delivery the mound
    # merged. A later dr-send moves the sent ref forward and leaves this one
    # behind, and that newer delivery is not merged. It degrades the right way in
    # the other direction too: the fetch refspec of dr-sync is a forced one, so a
    # dr-up --recreate that threw the clone away moves the sent ref BACK, the two
    # stop matching, and the answer is unmerged again, which is the truth.
    merged=$(dr_merged_ref)
    if git -C "$DR_REPO" rev-parse --verify --quiet "$merged" >/dev/null \
       && [ "$(git -C "$DR_REPO" rev-parse "$merged")" \
            = "$(git -C "$DR_REPO" rev-parse "$sent")" ]; then
        printf 'merged\n'
    else
        printf 'unmerged\n'
    fi
}

# dr_tracking_ref: <remote>/<branch>. dr-log, dr-diff, dr-merge, and dr-status
# all compare with it. It is named one time here, so that they cannot disagree.
dr_tracking_ref() {
    printf '%s/%s' "$DRAUGR_REMOTE" "$DRAUGR_BRANCH"
}

# dr_tracking_ref_follow_head: after a create, point <remote>/<branch> at HEAD.
#
# THE HOST KEEPS THIS REF WHEN THE MOUND GOES. It lives in your repository, not
# in the mound, so a removal takes the mound and leaves the ref at whatever the
# old one had. A create then makes it false: the new mound starts at your
# current commit, as a clone of it or as your working tree itself, while the ref
# still names the commit of a mound that no longer exists. dr-status compares
# the two, reports your own commits as unsent, and prints "Use dr-send" under
# them. dr-send then delivers what the mound already has. A user asked why a
# mound recreated one minute ago was five commits behind, which is how this was
# found.
#
# IT REFUSES TO MOVE A REF THAT HOLDS WHAT HEAD DOES NOT. Those commits are the
# fetched and unmerged work of an agent, and this ref is the ONLY thing in the
# repository that reaches them. Move it, and they are unreachable, and git
# collects them at its next gc. Thus the guard is not politeness. It is the
# difference between a wrong number and lost work.
#
# IT CREATES NOTHING. Only dr-sync makes this remote and this ref. With no ref,
# the mound was never synced, dr-status says exactly that, and there is no wrong
# number to correct. The first test below states that, and does not only rely on
# it: rev-list also fails on a ref that is not there, so the count returns
# as well. A mutation run proved that pair. Removing the test alone changes
# nothing. Removing it AND forgiving the count writes a ref that no sync earned.
#
# IT ALSO NEEDS HEAD TO BE THE TIP OF THE TRACKED BRANCH. HEAD is what the new
# mound starts from, and $DRAUGR_BRANCH is what this ref is about. They are the
# same branch unless a configuration names another one, and in that case this
# code knows nothing about what the mound holds for it. Then it says nothing.
#
# refs/draugr/sent/<branch> stays as it is, on purpose. dr_send_state calls a
# stale one "unmerged" only while it still CONTAINS HEAD, and in that case this
# ref now equals HEAD too, so dr-status prints no unsent row at all and never
# asks. After one more commit on the host, HEAD is no longer in it, and the
# state is not-sent, which is the truth.
dr_tracking_ref_follow_head() {
    local full head tip behind
    full="refs/remotes/$DRAUGR_REMOTE/$DRAUGR_BRANCH"

    # The three conditions of the comment above, in its order: a ref to correct,
    # a commit to correct it to, and one branch rather than two.
    git -C "$DR_REPO" rev-parse --verify --quiet "$full" >/dev/null || return 0
    head=$(git -C "$DR_REPO" rev-parse --verify --quiet HEAD) || return 0
    tip=$(git -C "$DR_REPO" rev-parse --verify --quiet "refs/heads/$DRAUGR_BRANCH") || return 0
    [ "$head" = "$tip" ] || return 0

    # The one case where a wrong number is better than the alternative.
    behind=$(git -C "$DR_REPO" rev-list --count "HEAD..$full") || return 0
    if [ "$behind" -gt 0 ]; then
        dr_warn "left $(dr_tracking_ref) where it was: it holds $behind commit(s) that $DRAUGR_BRANCH does not"
        dr_warn "  read them before anything else:  dr-diff"
        return 0
    fi

    # -m, because the reflog is what gets asked later. Without it, update-ref
    # leaves an EMPTY message, and the one line that explains a jump of several
    # months reads as nothing at all between two `fetch --prune draugr` entries.
    # A live create in another project showed exactly that gap.
    #
    # A failure here warns and does not stop. The mound exists and works. Only
    # one row of one report is wrong, and dr-sync corrects it by itself.
    git -C "$DR_REPO" update-ref -m "dr-up: the new mound starts at this commit" "$full" "$head" \
        || { dr_warn "could not point $(dr_tracking_ref) at HEAD, so dr-status can call your commits unsent"; return 0; }
    dr_debug "pointed $full at HEAD ($head), the commit that the new mound starts from"
}

# dr_other_branches: fetched branches of the mound with commits that your HEAD
# does not have.
#
# The refspec of the remote is +refs/heads/*:refs/remotes/<remote>/*. Thus
# dr-sync always fetched EACH branch. Only the report was narrow. It looked at
# draugr/$DRAUGR_BRANCH and nothing else. Agents often work on their own
# branch, and such work was not visible. The commits were already on this disk,
# but dr-sync, dr-log, and dr-diff all said that there was nothing. That is how
# the work of a session was lost for a day.
#
# It prints "<ref> <count>" on each line. It excludes the tracked branch,
# because its caller reports it separately. It also excludes <remote>/HEAD,
# because that is a symref to one of these branches, not a branch itself.
#
# Use the FULL refname, on purpose. %(refname:short) is not safe for that
# second exclusion. refs/remotes/<name>/HEAD is one of the rev-parse rules of
# git. Thus it becomes "draugr", NOT "draugr/HEAD", and a */HEAD guard on the
# short form never matches. Nothing created that ref until git 2.49. Then
# `git fetch` started to create it by default
# (remote.<name>.followRemoteHEAD=create). After that, each sync reported
# "1 branch(es) you are NOT tracking: draugr". It named your current branch,
# and the hint to review was wrong. CI found it, because its git was newer than
# the git on the machine where this code was written.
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

# dr_require_tracking_ref: give a useful failure when nothing is fetched yet.
# That is the normal state before the first dr-sync. Without this function, it
# looks like a git error.
dr_require_tracking_ref() {
    local ref
    ref=$(dr_tracking_ref)
    git -C "$DR_REPO" rev-parse --verify --quiet "$ref" >/dev/null && return 0
    dr_die \
        "nothing is fetched from the mound yet ($ref does not exist)" \
        "First, fetch the commits of the agent:  dr-sync"
}

# ---------------------------------------------------------------------------
# Run-state dependencies: claims, and what makes a claim valid
#
# A repository that names a different repository in DRAUGR_REQUIRES needs the
# mound of that repository to be RUNNING. It says so with a claim. The design is
# in docs/DEPENDENCIES.md. Here, one rule keeps the design correct:
#
#   A claim is never trusted only because it exists. It counts only while its
#   claimant is real: the mound of that repository runs, or the claim is
#   younger than the grace time below. The grace time covers the minute
#   between the claim and the build.
#
# Thus the mechanism repairs itself, and nobody must clean it up. After a
# reboot of the host, each claim is stale, because nothing runs. A dr-up that
# crashed leaves a claim that becomes too old. A mound that you stop by hand
# releases its claim when it stops, with or without a message.
# ---------------------------------------------------------------------------

# Run state, not configuration. Draugr can delete it at any time, it is never
# backed up, and it has no meaning on a different machine. In ~/.config/draugr,
# it makes that directory unsafe to copy. House rule 7 names this
# directory for that reason. The tests redirect $HOME, so they get their own
# tree with no special case here.
DR_RUN_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/draugr/run"

# How long a claim counts before the mound of the claimant exists. The time is
# necessary. The dependency must run BEFORE Draugr creates the mound of the
# consumer. Thus a consumer claims first and builds second, and a cold create
# takes about a minute. Tests can change the value, so that they do not sleep.
DR_DEP_GRACE=${DR_DEP_GRACE:-300}

# How long a writer waits for a lock, and how old a lock must be before a
# writer treats it as abandoned. Everything under a lock here is filesystem
# work (sbx is asked BEFORE one is taken), so a lock still held after minutes
# belongs to a process that died, not to one that is slow.
#
# The claims and bindings table share these lock settings.
DR_LOCK_WAIT=${DR_LOCK_WAIT:-30}
DR_LOCK_STALE=${DR_LOCK_STALE:-300}

# The SHA-256 of a string, not of a file. It changes a repository path into a
# file name. It uses the same two tools as _dr_hash, for the same reason.
_dr_hash_text() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
    else
        dr_die "no sha256sum or shasum available" "Install coreutils."
    fi
}

# dr_dep_dir <key>: the directory of the claims on one resource.
#
# A key is a sandbox name, or a value such as "vm:UE5-Test" for a resource
# that is not a mound. dr-forge claims the VM through this code too. Thus
# "exclusive" has one meaning on the machine, not two. Each character outside
# the safe set becomes "_", because the key becomes a directory name.
dr_dep_dir() {
    printf '%s/%s' "$DR_RUN_DIR" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
}

# dr_dep_claim_file <key> <repo>: the claim of one claimant on one resource.
#
# Its name is a hash of the path of the claimant. A path contains "/" and can
# contain any other character. The path itself is in the file, so nothing is
# lost. The hash also makes the claim one for each REPOSITORY. A second
# terminal in the same project writes the same file, not a second claim. That
# is what "re-entrant" means here.
dr_dep_claim_file() {
    printf '%s/%s.claim' "$(dr_dep_dir "$1")" "$(_dr_hash_text "$2")"
}

# _dr_dep_field <file> <name>: one field from a claim file.
#
# Claim files are "name=value" lines. The code reads them and does not source
# them. Any process on the machine can write such a file. If this process
# sources it, the file becomes shell code that this process runs. No
# claim is worth that risk.
_dr_dep_field() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1
}

# dr_dep_claim_valid <file> <running-list>: is this claim still real?
#
# The running list is NOT optional, and that is the whole design. One `sbx ls`
# answers for all claims, and more importantly the caller is the only place that
# can tell "no sandbox runs" from "I could not ask". This function therefore
# only ever answers yes or no, and the question of an unreachable daemon belongs
# to dr_dep_prune and dr_dep_claims, which do the asking.
#
# An empty list is a legitimate answer: it means nothing runs, so every claim
# past its grace time is stale.
dr_dep_claim_valid() {
    local file=$1 running=${2-} sandbox age now since

    # Younger than the grace time: valid, whatever sbx says. The claimant is
    # very probably still in the dr-up that wrote it.
    since=$(_dr_dep_field "$file" since_epoch)
    now=$(date +%s)
    age=$(( now - ${since:-0} ))
    [ "$age" -lt "$DR_DEP_GRACE" ] && return 0

    # If not, the mound of the claimant decides. If no sandbox is recorded,
    # the claim came from something that is not a mound. There is nothing to
    # test, so the claim gets only the grace time above.
    sandbox=$(_dr_dep_field "$file" sandbox)
    [ -n "$sandbox" ] || return 1
    printf '%s\n' "$running" | grep -qxF "$sandbox"
}

# dr_dep_claims <key>: each VALID claim, as "<repo>\t<sandbox>\t<since>".
#
# It only reads, on purpose. A status command must not delete anything. Thus
# this function ignores stale files, and dr_dep_prune removes them. The
# functions that write claims call dr_dep_prune.
# It returns 2, and prints nothing, when the liveness of the claimants cannot be
# established. UNKNOWN IS NOT "NOBODY USES IT". Before, this was
# `running=$(dr_sandboxes_running || true)`, so a failed `sbx ls` produced an
# empty running list, every claim past its grace time looked stale, and this
# function reported a resource as unused. Each caller then acted on that: the
# warden stopped a VM that another project was using, the exclusive lock was
# granted over the top of a live one, and dr-forge disturbed a shared VM without
# asking. A caller that cannot handle 2 must refuse or ask, never assume.
dr_dep_claims() {
    local dir running
    dir=$(dr_dep_dir "$1")
    [ -d "$dir" ] || return 0
    running=$(dr_sandboxes_running) || return 2
    _dr_dep_claims_with "$dir" "$running"
}

# _dr_dep_claims_with <dir> <running-list>: the same, from a list already held.
#
# dr_dep_claim asks sbx ONCE and then prunes and tests for a holder with that
# one answer. Two calls never guaranteed one moment: a mound can stop between
# them, so the prune kept a claim that the test then read as stale, or the other
# way round. Taking the answer first is also what keeps the lock below cheap,
# because no part of the locked section waits on a daemon.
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

# dr_dep_prune <key>: remove the claim files that do not count now.
#
# It removes NOTHING and returns 2 when it cannot establish which sandboxes run.
# A claim is the only record that somebody is using a shared resource, and this
# loop is the only thing that deletes one, so a failed query must not be able to
# erase a live claim. See dr_dep_claims for what that cost before.
#
# This one does NOT take the lock that dr_dep_claim holds, and that is a
# decision rather than an omission. Its caller is the warden, which prunes each
# tick, and a lock there puts a 30-second wait inside a 60-second loop. It
# also opens no hole: a claim is written with an atomic rename, so this loop
# never sees half of one, and the claim it can delete in the gap is one the
# rules already call stale. What must not interleave is the exclusivity test
# and the write, and both of those are inside the lock.
dr_dep_prune() {
    local dir running
    dir=$(dr_dep_dir "$1")
    [ -d "$dir" ] || return 0
    running=$(dr_sandboxes_running) || {
        dr_warn "cannot tell which sandboxes run, so no claim on $1 was removed"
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

# dr_dep_others <key> <repo>: the OTHER projects that claim this resource.
#
# 0 with a possibly empty list, or 2 when the liveness of the claimants is unknown.
dr_dep_others() {
    local key=$1 me=$2 claims
    claims=$(dr_dep_claims "$key") || return 2
    printf '%s' "$claims" | awk -F'\t' -v me="$me" '$1 != me && $1 != "" { print $1 }'
}

# dr_dep_report_others <key> <repo> <what>: say who else claims this resource,
# or say that it cannot be told.
#
# It returns 0 when it printed something that deserves a question, and 1 when
# nobody else holds the resource AND that answer was certain. Thus a caller can
# write `dr_dep_report_others ... && dr_confirm ...`, and an unknown liveness
# asks rather than passing in silence.
#
# The point of the function is that else branch. Four commands in dr-forge asked
# this by piping dr_dep_claims into awk, which replaces its exit status with
# the one of awk, so "I could not tell" and "nobody else" produced the same empty list
# and the same silence before a permanent delete.
dr_dep_report_others() {
    local key=$1 me=$2 what=$3 others
    if others=$(dr_dep_others "$key" "$me"); then
        [ -n "$others" ] || return 1
        dr_warn "another project uses this $what:"
        printf '%s\n' "$others" | sed 's/^/    /' >&2
    else
        dr_warn "cannot tell whether another project uses this $what"
        printf '  %ssbx could not say which sandboxes run, so a live claim can be invisible.%s\n' \
            "$_DR_DIM" "$_DR_OFF" >&2
    fi
    return 0
}

# dr_dep_confirm_others <key> <repo> <what> <question>: the same, and then ask.
# For a caller that has no question of its own further down.
dr_dep_confirm_others() {
    local key=$1 me=$2 what=$3 question=$4
    dr_dep_report_others "$key" "$me" "$what" || return 0
    dr_confirm "$question" || dr_die "cancelled"
}

# _dr_lock_age <lock>: how many seconds ago the lock was made, or nothing.
#
# A reading that cannot be had is not a zero. The caller must be able to tell
# "this lock is young" from "I could not read its age", because only the first
# of those two is a reason to leave it alone AND keep waiting.
_dr_lock_age() {
    local mtime now
    mtime=$(stat -c %Y "$1" 2>/dev/null) || return 1
    case $mtime in ''|*[!0-9]*) return 1 ;; esac
    now=$(date +%s)
    printf '%s' "$(( now - mtime ))"
}

# dr_lock_take <dir>: take the one lock on what <dir> holds.
#
# mkdir is the primitive. It creates the directory or it fails, and two
# processes cannot both create the same one, because the kernel decides. A lock
# FILE needs O_EXCL, which a shell cannot ask for portably.
#
# Claims under $DR_RUN_DIR and bindings under $DR_CONFIG_USER
# share this lock. It keeps a second writer from reading a table
# before the first writer finishes replacing it.
#
# Keep the lock inside the directory it protects. A sibling named
# <key>.lock can be the claim directory of another resource. Claim
# readers match only *.claim, so they skip the lock.
dr_lock_take() {
    local dir=$1 lock=$1/.lock waited=0 broke=0 age

    while ! mkdir "$lock" 2>/dev/null; do
        # Break a lock only when its age can be READ and is past the limit. A
        # lock of unknown age is left alone, because breaking it puts two
        # claimants in the section at once, which is the one thing this exists
        # to stop. Breaks are counted, so a clock that reports every directory
        # as ancient cannot spin here.
        age=$(_dr_lock_age "$lock") || age=''
        if [ -n "$age" ] && [ "$age" -ge "$DR_LOCK_STALE" ] && [ "$broke" -lt 3 ]; then
            broke=$((broke + 1))
            rm -rf "$lock" && continue
        fi
        [ "$waited" -lt "$DR_LOCK_WAIT" ] || return 1
        waited=$((waited + 1))
        sleep 1
    done

    # A lock that nobody can be identified from is worse than no lock, because
    # the owner test below has to guess. If the mark cannot be written,
    # give the lock straight back and fail the acquisition.
    printf '%s\n' "$$" > "$lock/owner" 2>/dev/null && return 0
    rm -rf "$lock"
    return 1
}

# dr_lock_give <dir>: give the lock back, if it is still ours.
#
# The owner test is what makes breaking a lock safe. If this process is ever
# slow enough that another claimant declares the lock abandoned and takes it,
# the directory in place belongs to that claimant, and removing it
# hands a third process the same section.
dr_lock_give() {
    local lock=$1/.lock owner
    owner=$(cat "$lock/owner" 2>/dev/null) || return 0
    [ "$owner" = "$$" ] || return 0
    rm -rf "$lock"
}

# dr_dep_claim <key> <repo> <sandbox> [exclusive]: claim a resource.
#
# For the same repository, it is idempotent (safe to run two times). A second
# claim updates the time. Thus a second terminal, and a dr-up each morning,
# cost nothing.
#
# The code compares an exclusive claim with the other VALID claims, after the
# cleanup. Thus if the holder of a lock is gone, the new claim takes the lock.
# It does not wait for somebody to delete a file.
#
# The prune, the test for another holder and the write happen under ONE lock.
# They used to happen under none, and the gap between reading the directory and
# writing into it was the bug: two dr-ups started together, both read before
# either had written, both saw no owner, and both took an exclusive resource.
# The lock makes the loser read the directory after the winner wrote, so it
# gets the refusal that names the winner.
dr_dep_claim() {
    local key=$1 repo=$2 sandbox=$3 exclusive=${4:-false}
    local dir file running other refuse='' rst=0

    dir=$(dr_dep_dir "$key")
    mkdir -p "$dir"

    # One answer from sbx, taken BEFORE the lock, and used by both steps below.
    # Asking can take seconds, and a lock held across it makes every other
    # claimant wait on a daemon that is not theirs.
    running=$(dr_sandboxes_running) || rst=$?

    dr_lock_take "$dir" || dr_die \
        "another Draugr holds the claims on $key" \
        "It did not give them back within $DR_LOCK_WAIT seconds." \
        "If nothing else is running, remove:  $dir/.lock"

    # Unknown liveness deletes nothing, which is the safe outcome, and it has
    # to be said here rather than left to dr_dep_prune, which asks sbx itself.
    # The exclusive test below is the one that must refuse on it, and it does.
    if [ "$rst" -eq 0 ]; then
        _dr_dep_prune_with "$dir" "$running"
    else
        dr_warn "cannot tell which sandboxes run, so no claim on $key was removed"
    fi

    # Refuse before the code writes anything, and name the holder. A lock that
    # says only "in use" does not tell the user what to do next. For an
    # EXCLUSIVE claim, unknown must refuse too: that refusal is the entire
    # purpose of the key, and a live claim is invisible while sbx cannot answer.
    file=$(dr_dep_claim_file "$key" "$repo")
    other=''
    if dr_is_true "$exclusive" && [ ! -f "$file" ]; then
        if [ "$rst" -ne 0 ]; then
            refuse=unknown
        else
            # Capture, then read the first line. Through a pipe the status of
            # the reader becomes the status of `head`.
            other=$(_dr_dep_claims_with "$dir" "$running")
            other=$(printf '%s' "$other" | head -1)
            [ -z "$other" ] || refuse=held
        fi
    fi

    # The code writes the full file, then moves it into place. Thus a reader
    # never sees half a claim. One process writes all fields, and they appear
    # at the same time. The key is recorded as it was given. The directory name
    # went through tr, and "vm_UE5-Test" cannot give back "vm:UE5-Test".
    if [ -z "$refuse" ]; then
        printf 'key=%s\nrepo=%s\nsandbox=%s\nsince=%s\nsince_epoch=%s\n' \
            "$key" "$repo" "$sandbox" "$(date '+%Y-%m-%d %H:%M')" "$(date +%s)" > "$file.tmp"
        mv "$file.tmp" "$file"
    fi

    # The refusals are down here on purpose, after the lock is back. A dr_die
    # inside the section above leaves the lock behind, and the next
    # claimant waits DR_LOCK_WAIT seconds on a process that is gone.
    dr_lock_give "$dir"

    case $refuse in
        unknown)
            dr_die \
                "$key is exclusive, and whether another project holds it cannot be established" \
                "sbx could not say which sandboxes run, so a live claim can be invisible." \
                "Look at it yourself with:  dr-dep status" \
                "The reason sbx gave is above." ;;
        held)
            dr_die \
                "$key is exclusive, and $(printf '%s' "$other" | cut -f1) uses it since $(printf '%s' "$other" | cut -f3)" \
                "Its own configuration says DRAUGR_EXCLUSIVE=true, so only one project at a time can use it." \
                "Stop the mound of that project, or release it there:  dr-dep release" ;;
    esac
}

# dr_dep_unclaim <key> <repo>: give one resource back.
dr_dep_unclaim() {
    rm -f "$(dr_dep_claim_file "$1" "$2")"
}

# dr_dep_requires [<repo>]: the repositories that this one needs, as absolute paths.
#
# The rules are the same as for DRAUGR_KIT. A path in a configuration file
# must have the same meaning everywhere. "~" is the home of the user. A
# relative path starts from the repository that asked. An absolute path is
# itself.
dr_dep_requires() {
    local repo=${1:-$DR_REPO} entry path
    local -a list
    read -ra list <<< "${DRAUGR_REQUIRES:-}"
    for entry in "${list[@]+"${list[@]}"}"; do
        # The shell that sourced the configuration does not expand a tilde in
        # quotes. A list of two paths must have quotes. Thus the first branch
        # expands the literal prefix. If not, the path is wrong, and nobody can
        # see it. The linter reads that pattern as a failed expansion. It is a
        # match of two characters.
        # shellcheck disable=SC2088
        case "$entry" in
            '~/'*) path="$HOME/${entry#'~/'}" ;;
            /*)    path=$entry ;;
            *)     path="$repo/$entry" ;;
        esac
        # Canonical, so that two spellings of one repository are one claimant.
        # The name of the claim file comes from this string.
        printf '%s\n' "$(cd "$path" 2>/dev/null && pwd || printf '%s' "$path")"
    done
}

# dr_dep_trusted <repo>: refuse a dependency on a repository that nobody read.
#
# To require a repository is to run its dr-up. dr-up sources its .draugr.conf
# and runs its hooks, on this machine, as you. dr-trust exists for that risk.
# But dr_trust_check only WARNS and continues. If the configuration is never
# sourced, DRAUGR_SANDBOX keeps its default "draugr-<leaf>". The result is a
# claim on the wrong mound, and a start of it. Thus this function refuses. It
# is the same test that dr-trust records, as a fatal error one step earlier.
dr_dep_trusted() {
    local repo=$1 file
    for file in "$repo/.draugr.conf" "$repo/.draugr.local.conf"; do
        [ -f "$file" ] || continue
        dr_trust_is_trusted "$file" && continue
        dr_die "this repo requires $repo, and the configuration of $repo is not trusted" \
               "It is shell code. To require it is to run it." \
               "Read it, then run:  dr-trust $file"
    done
}

# dr_dep_config <repo> <KEY>: one value, as that repository sees it.
#
# It asks dr-config, and does not parse the file. Only dr-config applies all
# the configuration layers. A partial parse of a shell file with grep is a
# second, worse configuration reader. The trust test above runs first. Thus a
# default value that came from a file that is not trusted cannot get here.
dr_dep_config() {
    local repo=$1 key=$2 bin
    # The bin/ of Draugr, found from this file, not taken from the caller. Each
    # command sets $_dr_bin. But a helper that needs its caller to do so breaks
    # when a new caller uses it.
    bin=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../bin" && pwd)
    ( cd "$repo" && env "${_DR_DEP_CLEAN_ENV[@]}" "$bin/dr-config" "$key" ) 2>/dev/null
}

# Each DRAUGR_* key, as arguments that unset it: "env -u DRAUGR_AGENT …".
#
# The configuration of a dependency decides about that dependency. Thus its
# commands run without OUR values. Our values can be in the environment for a
# reason that has no relation to it. dr_hook exports all of them before it runs
# a hook, and they stay exported for the rest of the process. The environment
# wins over each configuration file. Without this list, one repo with a pre-up
# hook claims and starts the mound of a different repo under its own name,
# with no message.
declare -ga _DR_DEP_CLEAN_ENV=()
for _dr_k in "${DR_KEYS[@]}"; do _DR_DEP_CLEAN_ENV+=(-u "$_dr_k"); done
unset _dr_k

# dr_dep_seconds <duration>: "10m" -> 600. "off" and an empty value -> "".
#
# Three suffixes, because a linger time is in minutes, and nobody must have
# to write 600. A value that the code cannot read is a configuration error.
# The code does not guess.
dr_dep_seconds() {
    local v=$1 n=${1%[smh]}
    case "$v" in
        ''|off|never|false) printf '' ; return 0 ;;
    esac
    case "$n" in
        ''|*[!0-9]*) dr_die "cannot read a duration from \"$v\"" \
                            "Write it as 30s, 10m, 1h, or off." ;;
    esac
    case "$v" in
        *s) printf '%s' "$n" ;;
        *m) printf '%s' "$(( n * 60 ))" ;;
        *h) printf '%s' "$(( n * 3600 ))" ;;
        *)  printf '%s' "$n" ;;
    esac
}

# ---------------------------------------------------------------------------
# Hooks: they run on the HOST (WSL). The commands of a kit cannot do that.
# ---------------------------------------------------------------------------

dr_hook() {
    local name=$1 repo=${2:-$PWD} hook
    hook="$repo/.draugr/hooks/$name"

    # If there is no hook, or it is not executable, return with no message.
    # Hooks are optional.
    [ -x "$hook" ] || return 0

    # First the trust test, for the same reason as for .draugr.conf. A hook is
    # a script that runs on the HOST, as you. It is more dangerous than the
    # configuration file next to it, which has a trust test since Phase 1.
    #
    # It is in the repository. Thus it comes with a clone, and it can come with
    # a `dr-merge` of the commits of the agent. Without this test, an agent can
    # write .draugr/hooks/pre-up and get it merged. The code then runs on your
    # machine at the next dr-up. A test showed this, before this line existed.
    #
    # Refuse, and do not prompt. dr_hook runs in the middle of a command, often
    # after the mound was created. "Your hook did not run" is a safer surprise
    # than "something that you did not read just ran".
    dr_trust_check "$hook" || dr_die \
        "refused to run a hook that is not trusted: $hook" \
        "Hooks run on your machine, as you, with the configuration in their environment." \
        "Read it, then run:  dr-trust $hook"

    dr_debug "running hook $name"

    # A hook is a separate process. Thus the code must export the merged
    # configuration to it. The linter accepts ${k?} for "export by name".
    local k
    for k in "${DR_KEYS[@]}"; do export "${k?}"; done
    export DRAUGR_REPO="$repo" DRAUGR_HOOK="$name"

    # A hook that fails is fatal. A hook exists to stop the command, so the
    # code must not ignore it.
    "$hook" || dr_die "hook $name failed (exit $?)" "Hook: $hook"
}

# One agent module is always loaded, from the time that this file is sourced.
# Some commands (dr-skills, dr-setup) never read a configuration. If a
# dr_agent_* function existed only after dr_load_config, it is a trap for
# the next caller. dr_load_config loads the module again after the
# configuration layers have their final values. That load decides.
dr_agent_load
