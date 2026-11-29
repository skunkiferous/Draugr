#!/usr/bin/env bats
# A read of the sandboxd log. With it, a create failure is no longer a dead end.
#
# sbx reports a failed create only as `500 Internal Server Error: failed to run
# sandbox container`. But its daemon has the failed command, its exit code, and
# its captured output. Draugr reads that log, a file with no documentation and
# an undocumented shape. Thus the tests below are about a FAILED read as much as
# a good one. Each path must fall back to the old advice of dr-up.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX"
    dr_fake_sbx_root
    LOGDIR="$DR_TMP/sbxroot/sandboxes/state/sandboxd"
    LOG="$LOGDIR/daemon.log"
}

teardown() { dr_test_teardown; }

# Append one log entry. sandboxd adds `stage` to a create failure. It tells such
# an entry apart from normal error noise.
entry() {
    local level=$1 err=$2 stage=${3:-}
    mkdir -p "$LOGDIR"
    if [ -n "$stage" ]; then
        jq -cn --arg l "$level" --arg e "$err" --arg s "$stage" \
            '{time:"t",level:$l,stage:$s,error:$e}' >> "$LOG"
    else
        jq -cn --arg l "$level" --arg e "$err" '{time:"t",level:$l,error:$e}' >> "$LOG"
    fi
}

# --- the helpers ------------------------------------------------------------

@test "dr_sbx_daemon_log: no log is a quiet failure, not an error" {
    dr_load_common
    run dr_sbx_daemon_log
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "dr_sbx_daemon_log: found by walking up from sbx itself" {
    entry ERROR "boom" run_container
    dr_load_common
    run dr_sbx_daemon_log
    [ "$status" -eq 0 ]
    [ "$output" = "$LOG" ]
}

@test "dr_sbx_log_mark: with no log at all, zero" {
    dr_load_common
    run dr_sbx_log_mark
    [ "$status" -eq 0 ]
    [ "$output" = "0" ]
}

@test "dr_sbx_log_mark: counts what is already there" {
    entry ERROR "boom" run_container
    dr_load_common
    run dr_sbx_log_mark
    [ "$output" = "$(wc -c < "$LOG" | tr -d ' ')" ]
}

@test "dr_sbx_log_error: nothing appended since the mark" {
    entry ERROR "boom" run_container
    dr_load_common
    mark=$(dr_sbx_log_mark)
    run dr_sbx_log_error "$mark"
    [ "$status" -eq 1 ]
}

@test "dr_sbx_log_error: an older failure is not reported as this one" {
    entry ERROR "yesterday's failure" run_container
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry ERROR "today's failure" run_container
    run dr_sbx_log_error "$mark"
    [ "$status" -eq 0 ]
    [ "$output" = "today's failure" ]
}

@test "dr_sbx_log_error: the captured output comes back multi-line" {
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry ERROR "commands.install[2] (npm ci): exited 1
  -- captured output --
  ENOENT: no such file" run_container
    run dr_sbx_log_error "$mark"
    [ "${lines[0]}" = "commands.install[2] (npm ci): exited 1" ]
    [ "${lines[2]}" = "  ENOENT: no such file" ]
}

@test "dr_sbx_log_error: the entry with a stage wins over ordinary noise" {
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry ERROR "the real cause" run_container
    entry ERROR "record not found"
    run dr_sbx_log_error "$mark"
    [ "$output" = "the real cause" ]
}

@test "dr_sbx_log_error: INFO entries carrying an error field are ignored" {
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry ERROR "the real cause" run_container
    entry INFO "http request"
    run dr_sbx_log_error "$mark"
    [ "$output" = "the real cause" ]
}

# The log gets written while it is read, so the last line is often only half
# there. One torn line must not discard the entries before it.
@test "dr_sbx_log_error: a torn final line does not lose the good ones" {
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry ERROR "the real cause" run_container
    printf '{"time":"t","level":"ERR' >> "$LOG"
    run dr_sbx_log_error "$mark"
    [ "$status" -eq 0 ]
    [ "$output" = "the real cause" ]
}

# --- how dr-up uses it ------------------------------------------------------

@test "dr-up: a failed create reports what sandboxd recorded" {
    export DR_MOCK_STATE=absent DR_MOCK_FAIL=create
    export DR_MOCK_DAEMON_ERR="start container: started hook: exited 2
  -- captured output --
  error: File not found"
    run dr-up
    [ "$status" -eq 1 ]
    [[ "$output" == *"sandboxd recorded:"* ]]
    [[ "$output" == *"error: File not found"* ]]
}

@test "dr-up: a failed install command explains when install commands run" {
    export DR_MOCK_STATE=absent DR_MOCK_FAIL=create
    export DR_MOCK_DAEMON_ERR="commands.install[2] (npm ci): exited 1"
    run dr-up
    [ "$status" -eq 1 ]
    [[ "$output" == *"BEFORE your repository is in"* ]]
    [[ "$output" == *"/run/sandbox/source"* ]]
}

# The install explanation is specific, and misleads in all other places. Thus a
# failure that is not about install commands must not get it.
@test "dr-up: an unrelated failure gets the kit advice, not the install one" {
    mkdir -p "$REPO/.draugr/kit"
    printf 'schemaVersion: "2"\nkind: mixin\nname: k\n' > "$REPO/.draugr/kit/spec.yaml"
    export DR_MOCK_STATE=absent DR_MOCK_FAIL=create
    export DR_MOCK_DAEMON_ERR="compose: kit \"k\" requires base agent \"claude\""
    run dr-up
    [ "$status" -eq 1 ]
    [[ "$output" == *"dr-kit validate"* ]]
    [[ "$output" != *"BEFORE your repository"* ]]
}

# With no log to read, each message must be exactly as before this feature. That
# is the purpose of best effort.
@test "dr-up: with no daemon log, the advice is unchanged" {
    export DR_MOCK_STATE=absent DR_MOCK_FAIL=create
    run dr-up
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not create"* ]]
    [[ "$output" != *"sandboxd recorded"* ]]
    [[ "$output" == *"DRAUGR_DEBUG=1"* ]]
}

# --- the nested entries of the VM supervisor ---------------------------------
#
# `sailor` writes JSON inside JSON. Its level and error are in an escaped string
# in .msg, but the OUTER level of that entry is INFO. Thus a filter on the outer
# level cannot see them.
entry_nested() {
    local err=$1 inner
    mkdir -p "$LOGDIR"
    inner=$(jq -cn --arg e "$err" \
        '{time:"t",level:"error",component:"sailor",msg:"failed to create vm",error:$e}')
    jq -cn --arg m "$inner" '{time:"t",level:"INFO",msg:$m}' >> "$LOG"
}

@test "dr_sbx_log_error: a nested cause beats an outer consequence" {
    # The shape of a refused start. In the real log window, nine nested lines
    # named the cause. The only outer ERROR said `endpoint not connected`,
    # which comes AFTER the VM fails to boot. A report of that line looks like
    # an answer, but it does not help the reader.
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry_nested "Configuration error: Failed to open block device /x/y.img: The process cannot access the file because it is being used by another process. (os error 32)"
    entry ERROR "endpoint not connected"
    run dr_sbx_log_error "$mark"
    [ "$status" -eq 0 ]
    [[ "$output" == *"os error 32"* ]]
    [[ "$output" != *"endpoint not connected"* ]]
}

@test "dr_sbx_log_error: a create failure still beats a nested entry" {
    # The create path must keep exactly its old behavior. With an entry that
    # has a `stage`, sbx reports a failed create on purpose. It stays first.
    dr_load_common
    mark=$(dr_sbx_log_mark)
    entry_nested "failed to open block device /x/y.img (os error 32)"
    entry ERROR "commands.install[1] (npm ci): exited 1" run_container
    run dr_sbx_log_error "$mark"
    [ "$output" = "commands.install[1] (npm ci): exited 1" ]
}

# --- what dr-up says when a START is refused ---------------------------------

@test "dr-up: the recorded log is printed without control characters" {
    # dr-up prints the log of another process. An escape sequence in it can
    # clear the screen, or write a line that reads as Draugr's own report. Both
    # places that print this log use the same filter.
    export DR_MOCK_STATE=stopped DR_MOCK_FAIL=exec
    export DR_MOCK_DAEMON_NESTED_ERR="$(printf 'boom\033[2Jwiped (os error 32)')"
    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"boom?[2Jwiped"* ]]
    # And the remedy still arrives. The filter touches C0 bytes only, so the
    # signature beside them stays readable.
    [[ "$output" == *"disk is held open"* ]]
}

@test "dr-up: a refused start names the daemon that holds the disk" {
    # Before this, the start path said only "Look at: dr-ls". After a hard
    # reset, a start went down it. The log held the cause nine times, and the
    # user saw none of them.
    export DR_MOCK_STATE=stopped DR_MOCK_FAIL=exec
    export DR_MOCK_DAEMON_NESTED_ERR="Configuration error: Failed to open block device /x/y.img: The process cannot access the file because it is being used by another process. (os error 32)"
    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"sandboxd recorded"* ]]
    [[ "$output" == *"os error 32"* ]]
    [[ "$output" == *"disk is held open"* ]]
    [[ "$output" == *"sbx daemon stop"* ]]
    # It must never give this advice. The command runs in the foreground, so a
    # reader who pastes it gets a daemon in the terminal.
    [[ "$output" != *"sbx daemon start"* ]]
}

@test "dr-up: any other refused start still offers the daemon restart" {
    # No log entry at all, which is the usual case for each other failure.
    # The old advice named no fix.
    export DR_MOCK_STATE=stopped DR_MOCK_FAIL=exec
    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not start"* ]]
    [[ "$output" == *"sbx daemon stop"* ]]
    [[ "$output" != *"sbx daemon start"* ]]
}

# --- the last start of a mound ----------------------------------------------
#
# A different shape of entry from the ones above. The HOST-side API of sbx logs
# one line for each request it answers, and that line carries the name of the
# sandbox, the outcome and the cause together. Measured on sbx 0.53.0:
#
#   "msg":"http request","uri":"/sandbox/<name>/start",
#   "route":"/sandbox/:name/start","status":500,"error":"code=500, ..."

http_start() {
    local name=$1 status=$2 err=${3:-}
    mkdir -p "$LOGDIR"
    jq -cn --arg u "/sandbox/$name/start" --argjson s "$status" --arg e "$err" \
        '{time:"t",level:"INFO",msg:"http request",uri:$u,
          route:"/sandbox/:name/start",status:$s,error:$e}' >> "$LOG"
}

# What the cure leaves behind. `sbx daemon stop` plus any sbx command gives a
# new daemon, and the new daemon writes this line.
daemon_up() {
    mkdir -p "$LOGDIR"
    jq -cn '{time:"t",level:"INFO",msg:"api server started successfully"}' >> "$LOG"
}

@test "dr_sbx_disk_held: the one signature that earns a daemon restart" {
    dr_load_common
    dr_sbx_disk_held "failed to start runtime: ... (os error 32)"
    dr_sbx_disk_held "the process cannot access the file: used by another process"

    # Everything else gets the general advice. `sbx daemon stop` stops every
    # running mound on the machine, so a 500 of another kind must not ask for
    # it. dr-up and dr-doctor both decide it here, so they cannot disagree.
    ! dr_sbx_disk_held "status 500" || return 1
    ! dr_sbx_disk_held "no such kit 'vim'" || return 1
    ! dr_sbx_disk_held "" || return 1
}

@test "dr_sbx_last_start_failed: a control character cannot reach the terminal" {
    # This text comes from the log of another process and goes straight into a
    # report. An escape sequence in it can clear the screen, move the cursor, or
    # write a line that reads as Draugr's own.
    http_start draugr-x 500 "$(printf 'boom\033[2Jwiped')"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
    [[ "$output" == *"boom?[2Jwiped"* ]]
}

@test "dr_sbx_last_start_failed: an embedded newline cannot add a line" {
    # The answer is ONE line. A second line inside it is indented by the caller
    # and then reads as another fact in the report.
    http_start draugr-x 500 "$(printf 'first\nsecond')"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" == *"first?second"* ]]
}

@test "dr_sbx_last_start_failed: the filter leaves the signature readable" {
    # The filter replaces C0 bytes only. If it touched the rest, dr_sbx_disk_held
    # would stop matching and the real remedy would go missing.
    http_start draugr-x 500 "failed to start runtime: ... (os error 32)"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
    dr_sbx_disk_held "$output"
}

@test "dr_sbx_last_start_failed: with no log, it cannot find out" {
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 2 ]
}

@test "dr_sbx_last_start_failed: with no name, it cannot find out" {
    http_start draugr-x 200
    dr_load_common
    run dr_sbx_last_start_failed ""
    [ "$status" -eq 2 ]
}

@test "dr_sbx_last_start_failed: a log with no start of this mound is a 2, not a 0" {
    # The difference that matters. A 0 here would read as "this mound started
    # cleanly", about a mound the log says nothing about.
    http_start draugr-other 500 "boom"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 2 ]
}

@test "dr_sbx_last_start_failed: a start that worked is clean, and says nothing" {
    http_start draugr-x 200
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_sbx_last_start_failed: a failed start answers 1 and quotes the cause" {
    http_start draugr-x 500 \
        "code=500, message=failed to start runtime, internal=os error 32"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
    [[ "$output" == *"os error 32"* ]]
}

@test "dr_sbx_last_start_failed: a later start that worked supersedes the failure" {
    http_start draugr-x 500 "boom"
    http_start draugr-x 200
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 0 ]
}

@test "dr_sbx_last_start_failed: a later daemon start supersedes it, being the cure" {
    http_start draugr-x 500 "boom"
    daemon_up
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 0 ]
}

@test "dr_sbx_last_start_failed: an EARLIER daemon start supersedes nothing" {
    # Order is the whole test. Read without it, every wedge looks cured, because
    # a daemon start is in the log of every machine.
    daemon_up
    http_start draugr-x 500 "boom"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
}

@test "dr_sbx_last_start_failed: another mound's failure is not this mound's" {
    http_start draugr-other 500 "boom"
    http_start draugr-x 200
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 0 ]
    run dr_sbx_last_start_failed draugr-other
    [ "$status" -eq 1 ]
}

@test "dr_sbx_last_start_failed: a torn final line does not hide the failure" {
    # The daemon writes this file while Draugr reads it.
    http_start draugr-x 500 "boom"
    printf '{"time":"t","level":"INFO","msg":"htt' >> "$LOG"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
}

@test "dr_sbx_last_start_failed: a 500 with no cause text is still a failure" {
    # jq's // falls through on null and on false, and NOT on an empty string.
    # The real log holds entries at status 500 whose `error` is "", and with //
    # the answer was an empty string, which this function reports as clean. A
    # wedge read as a clean start is the one outcome that must not happen.
    http_start draugr-x 500 ""
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 1 ]
    [[ "$output" == *500* ]]
}

@test "dr_sbx_last_start_failed: a status below 500 is not a failed start" {
    # 499 is a client that went away. It is in the real log 19 times, and it is
    # not a wedge.
    http_start draugr-x 499 "client closed"
    dr_load_common
    run dr_sbx_last_start_failed draugr-x
    [ "$status" -eq 0 ]
}
