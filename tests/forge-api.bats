#!/usr/bin/env bats
#
# Forge command tests with the real Windows PowerShell scripts and a mock
# AppSandbox HTTP API. The mock records each request so tests can compare
# the order. For example, start creates a branch, and branch deletion needs
# a stopped VM. A source text match cannot check that order.
#
# The suite needs powershell.exe, python3, and a scratch path Windows can
# read. The guest scripts need a real VM to exercise Windows features such
# as scheduled tasks, the registry, Defender, and sshd.

load helper

setup() {
    dr_test_setup
    # Remove the test mocks from PATH before finding powershell.exe. The
    # mock reports success without running the script.
    local clean=${PATH//"$DR_ROOT/tests/mocks:"/}
    DR_REAL_PS=$(PATH="$clean" command -v powershell.exe 2>/dev/null) || true
    [ -n "$DR_REAL_PS" ] || skip "no real powershell.exe - not a Windows host"
    [ "$DR_REAL_PS" != "$DR_ROOT/tests/mocks/powershell.exe" ] || skip "only the mock is on PATH"
    command -v python3 >/dev/null 2>&1 || skip "no python3 to run the mock daemon"
    dr_win_root >/dev/null 2>&1 || skip "no Windows-visible scratch directory"
}

teardown() {
    api_stop
    dr_test_teardown
}

# --- the harness -------------------------------------------------------------------------

# Convert a WSL mount path for PowerShell. For example, /mnt/c/x becomes
# C:\x. Use DR_WIN_TMP because Windows cannot see DR_TMP under /tmp.
api_winpath() {
    local p=$1 drive rest
    p=${p#/mnt/}
    drive=${p%%/*}
    rest=${p#*/}
    printf '%s:\\%s' "$(printf '%s' "$drive" | tr 'a-z' 'A-Z')" "$(printf '%s' "$rest" | tr '/' '\\')"
}

# Compute the Windows-visible fixture directory before making VM state.
# api_start takes a VMs object and passes the remaining flags to the
# mock, which reads state.json once at startup.
api_win_tmp() { printf '%s/draugr-test.%s' "$(dr_win_root)" "${DR_TMP##*/}"; }

api_start() {
    local vms=$1; shift
    DR_WIN_TMP=$(api_win_tmp)
    export DR_WIN_TMP
    mkdir -p "$DR_WIN_TMP/AppSandbox"

    API_TOKEN=mock-token-$$
    API_STATE="$DR_WIN_TMP/state.json"
    API_LOG="$DR_WIN_TMP/calls.log"
    API_MOCK_LOG="$DR_WIN_TMP/mock.log"
    printf '{"token":"%s","vms":%s}\n' "$API_TOKEN" "$vms" > "$API_STATE"

    # Hyper-V can reserve ports on Windows that Linux still lets the mock
    # bind in WSL. In a suite run, snap.ps1 exited 10 ("nothing answers")
    # while the mock answered from WSL. netsh showed about 1260 reserved
    # ports in blocks of a hundred starting at 49684. If Windows cannot
    # reach the selected port, discard it and try a different port.
    local attempt
    for attempt in 1 2 3 4 5 6; do
        : > "$API_LOG"
        : > "$API_MOCK_LOG"
        API_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')

        # api_run sets ProgramData to this directory so the script reads the
        # mock endpoint from host.json.
        printf '{"endpoint":"http://127.0.0.1:%s","token":"%s"}\n' "$API_PORT" "$API_TOKEN" \
            > "$DR_WIN_TMP/AppSandbox/host.json"

        # Save the mock log for a failure report. A script exit of 10 alone
        # cannot show whether the mock crashed or was stopped.
        python3 "$DR_ROOT/tests/appsandbox_mock.py" --port "$API_PORT" --state "$API_STATE" \
            --log "$API_LOG" "$@" > "$API_MOCK_LOG" 2>&1 &
        API_PID=$!

        # Wait for the mock to listen in WSL. Then check that Windows can reach
        # it through the localhost relay.
        if api_wait_wsl && api_wait_win; then
            # Clear the startup probes from the log before testing request order.
            : > "$API_LOG"
            return 0
        fi
        api_stop
    done
    printf 'api_start: no port reachable from Windows after 6 attempts\n' >&2
    return 1
}

# Wait for the mock to answer on the WSL loopback interface.
api_wait_wsl() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        curl -s -m 2 -H "Authorization: Bearer $API_TOKEN" \
            "http://127.0.0.1:$API_PORT/v1/version" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

# Check from Windows because PowerShell connects there. Use curl.exe
# from Windows 10 1803 or later if available. Starting PowerShell for
# each probe takes longer.
#
# Try twice. Across 12 ports, Windows answered within 40 ms of the
# WSL probe and answered first twice. On a reserved port, Windows
# retried its connection and took about 2.1 seconds to report failure.
api_wait_win() {
    local i
    for i in 1 2; do
        if [ -x /mnt/c/Windows/System32/curl.exe ]; then
            /mnt/c/Windows/System32/curl.exe -s -m 2 -H "Authorization: Bearer $API_TOKEN" \
                "http://127.0.0.1:$API_PORT/v1/version" >/dev/null 2>&1 && return 0
        else
            "$DR_REAL_PS" -NoProfile -Command \
                "try { \$null = Invoke-RestMethod -Uri 'http://127.0.0.1:$API_PORT/v1/version' \
                       -Headers @{Authorization='Bearer $API_TOKEN'} -TimeoutSec 3; exit 0 } \
                 catch { exit 1 }" >/dev/null 2>&1 && return 0
        fi
        sleep 0.2
    done
    return 1
}

api_stop() {
    [ -n "${API_PID:-}" ] && kill "$API_PID" 2>/dev/null
    API_PID=
    return 0
}

# Run the script under Windows PowerShell with ProgramData set to
# the fixture. Leave parameter names unquoted. In
# `& script '-Mode' 'stop'`, PowerShell reads "-Mode" as a value.
api_run() {
    local script=$1; shift
    local wrapper="$DR_WIN_TMP/run.ps1" a
    {
        printf "\$env:ProgramData = '%s'\n" "$(api_winpath "$DR_WIN_TMP")"
        printf "& '%s'" "$(api_winpath "$DR_ROOT/lib/forge/$script")"
        for a in "$@"; do
            case "$a" in
                -*) printf ' %s' "$a" ;;
                *)  printf " '%s'" "$a" ;;
            esac
        done
        printf '\nexit $LASTEXITCODE\n'
    } > "$wrapper"
    # Save the PowerShell exit code before removing carriage returns.
    # A pipeline to tr would return the status of tr.
    local out status=0
    out=$("$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
            -File "$(api_winpath "$wrapper")" 2>&1) || status=$?
    printf '%s\n' "$out" | tr -d '\r'
    return "$status"
}

# Read the recorded requests as "METHOD /path" lines.
api_calls() { cat "$API_LOG"; }
api_state() { cat "$API_STATE"; }

# If the script fails an exit-code assertion, show its output, the
# requests that arrived, and the mock status. This report let a
# full-suite run identify the reserved ports.
api_is() {
    local want=$1
    [ "$status" -eq "$want" ] && return 0
    local alive=no
    kill -0 "${API_PID:-0}" 2>/dev/null && alive=yes
    printf 'expected exit %s, got %s\n--- script output ---\n%s\n--- calls ---\n%s\n' \
        "$want" "$status" "$output" "$(api_calls)" >&2
    printf -- '--- mock still running: %s ---\n%s\n' \
        "$alive" "$(cat "${API_MOCK_LOG:-/dev/null}" 2>/dev/null)" >&2
    # Try the Windows connection again. A curl status of 7 means the
    # connection failed. The request log can show a response that reached
    # the script even if the script treated it as an error.
    local wrc=0
    if [ -x /mnt/c/Windows/System32/curl.exe ]; then
        /mnt/c/Windows/System32/curl.exe -s -m 3 -H "Authorization: Bearer $API_TOKEN" \
            "http://127.0.0.1:$API_PORT/v1/version" >/dev/null 2>&1 || wrc=$?
        printf -- '--- windows curl to port %s: rc=%s ---\n' "$API_PORT" "$wrc" >&2
    fi
    return 1
}

ONE_VM='{"test":{"running":false,"diskDirectory":"C:\\ForgeLayers","ramMb":8192,
         "snapshots":[],"current":{"snapIndex":-1,"branchIndex":-1}}}'
RUNNING_VM='{"test":{"running":true,"diskDirectory":"C:\\ForgeLayers","ramMb":8192,
             "snapshots":[],"current":{"snapIndex":-1,"branchIndex":-1}}}'
BASED_VM='{"test":{"running":true,"diskDirectory":"C:\\ForgeLayers","ramMb":8192,
           "snapshots":[{"index":0,"name":"draugr-base-x","branchCount":1,
                         "branches":[{"index":0,"name":"Default Branch"}]}],
           "current":{"snapIndex":0,"branchIndex":0}}}'

# --- vm.ps1: down asks the daemon ---------------------------------------------------------

# Check the shutdown request sent by vm.ps1. forge.bats checks the
# order of the command modes in dr-forge.
@test "vm.ps1 stop: requests a graceful shutdown without a forced stop" {
    api_start "$RUNNING_VM"
    run api_run vm.ps1 -Mode stop -Vm test -GraceSec 20
    api_is 0
    [[ "$(api_calls)" == *"POST /v1/vms/test/shutdown"* ]]
    # A clean shutdown must finish without a forced stop request.
    run grep -c 'POST /v1/vms/test/stop' "$API_LOG"
    [ "$output" = 0 ]
}

# With --ignore-shutdown the mock accepts the request and leaves the
# VM running so the forced stop path runs.
@test "vm.ps1 stop: requests a forced stop after the grace period" {
    api_start "$RUNNING_VM" --ignore-shutdown
    run api_run vm.ps1 -Mode stop -Vm test -GraceSec 6
    api_is 0
    local order
    order=$(grep -oE '/v1/vms/test/(shutdown|stop)' "$API_LOG" | sed 's|.*/||' | tr '\n' ' ')
    [[ "$order" == shutdown* ]]
    [[ "$order" == *stop* ]]
}

# --- snap.ps1: the one baseline -----------------------------------------------------------

@test "snap.ps1 base: stops the VM, then snapshots it" {
    api_start "$RUNNING_VM"
    run api_run snap.ps1 -Mode base -Vm test -GraceSec 20
    api_is 0
    [[ "$output" == *phase=based* ]]
    # The daemon returns HTTP 409 for a snapshot of a running VM.
    local order
    order=$(grep -oE 'POST /v1/vms/test/(shutdown|snapshots)' "$API_LOG" | sed 's|.*/||' | tr '\n' ' ')
    [[ "$order" == "shutdown snapshots "* ]]
    [[ "$(api_state)" == *draugr-base-* ]]
}

# The AppSandbox bug affects a second snapshot. Check that the script
# refuses another baseline without changing the VM.
@test "snap.ps1 base: keeps the VM state if a baseline already exists" {
    api_start "$BASED_VM"
    run api_run snap.ps1 -Mode base -Vm test -GraceSec 20
    api_is 20
    run grep -c 'POST /v1/vms/test/snapshots' "$API_LOG"
    [ "$output" = 0 ]
    run grep -c 'POST /v1/vms/test/shutdown' "$API_LOG"
    [ "$output" = 0 ]
}

# Require a clean shutdown so the snapshot contains a consistent disk.
@test "snap.ps1 base: requires a clean shutdown before a baseline" {
    api_start "$RUNNING_VM" --ignore-shutdown
    run api_run snap.ps1 -Mode base -Vm test -GraceSec 6
    api_is 22
    run grep -c 'POST /v1/vms/test/stop' "$API_LOG"
    [ "$output" = 0 ]
    run grep -c 'POST /v1/vms/test/snapshots' "$API_LOG"
    [ "$output" = 0 ]
}

# Deleting a branch requires a stopped VM. Starting the VM creates
# a branch, so rollback needs to remove the old branch first.
@test "snap.ps1 rollback: deletes the old branch before the VM starts" {
    api_start "$BASED_VM"
    run api_run snap.ps1 -Mode rollback -Vm test -GraceSec 20
    api_is 0
    [[ "$output" == *phase=rolled* ]]
    local del start
    del=$(grep -n 'DELETE /v1/vms/test/snapshots/0/branches/0' "$API_LOG" | head -1 | cut -d: -f1)
    start=$(grep -n 'POST /v1/vms/test/start' "$API_LOG" | head -1 | cut -d: -f1)
    [ -n "$del" ]
    [ -n "$start" ]
    [ "$del" -lt "$start" ]
    # Check that the baseline remains after rollback.
    [[ "$(api_state)" == *draugr-base-x* ]]
}

@test "snap.ps1 rollback: keeps the VM state if there is no baseline" {
    api_start "$ONE_VM"
    run api_run snap.ps1 -Mode rollback -Vm test -GraceSec 20
    api_is 21
    run grep -c 'POST /v1/vms/test/start' "$API_LOG"
    [ "$output" = 0 ]
}

# PowerShell unrolls a one-item array returned with `return @($x)`.
# This previously left the branch and snapshot counts blank.
@test "snap.ps1 status: reports one snapshot and one branch" {
    api_start "$BASED_VM"
    run api_run snap.ps1 -Mode status -Vm test
    api_is 0
    [[ "$output" == *"snapshots=1"* ]]
    [[ "$output" == *"branches=1"* ]]
    [[ "$output" == *"baseline=yes"* ]]
    [[ "$output" == *"current_snap=0"* ]]
}

@test "snap.ps1: returns the unknown-VM status for a missing VM" {
    api_start "$ONE_VM"
    run api_run snap.ps1 -Mode status -Vm nosuchvm
    api_is 11
}

# --- rm.ps1: the tested delete verb -------------------------------------------------------

# The old DELETE route returned HTTP 405. Check the POST route against
# the mock API.
@test "rm.ps1 delete: removes the VM through POST /delete" {
    # Create the disk fixture before starting the mock. The mock reads
    # state.json once. A later change previously left rm.ps1 looking at
    # the developer's C:\ForgeLayers directory instead of the fixture.
    local store win vms
    store="$(api_win_tmp)/ForgeLayers"
    # rm.ps1 identifies the folder by looking for a disk file.
    mkdir -p "$store/test"
    printf 'not a real disk\n' > "$store/test/disk.vhdx"
    win=$(api_winpath "$store")
    # Use json.dumps to escape the backslashes in the Windows path.
    vms=$(python3 -c 'import json, sys; print(json.dumps({"test": {"running": False, "diskDirectory": sys.argv[1], "ramMb": 8192, "snapshots": [], "current": {"snapIndex": -1, "branchIndex": -1}}}))' "$win")
    api_start "$vms"
    run api_run rm.ps1 -Mode delete -Vm test
    api_is 0
    [[ "$output" == *phase=gone* ]]
    [[ "$(api_calls)" == *"POST /v1/vms/test/delete"* ]]
    # Check that the script avoids the unsupported DELETE route.
    run grep -cE '^DELETE /v1/vms/test$' "$API_LOG"
    [ "$output" = 0 ]
}

# --- AppSandbox query failures ------------------------------------------------
#
# The scripts used to read a failed state query as a stopped VM. The
# mock returns HTTP 500 after a selected call to test how each script
# handles an unknown state. See lib/forge/vmstate.ps1.
#
# Create the disk fixture before the mock reads state.json.

# The same fixture as the delete test above: a store with a real disk in it,
# written BEFORE the server starts, because the mock reads state.json once.
api_rm_fixture() {
    local store win
    store="$(api_win_tmp)/ForgeLayers"
    mkdir -p "$store/test"
    printf 'not a real disk\n' > "$store/test/disk.vhdx"
    win=$(api_winpath "$store")
    python3 -c 'import json, sys; print(json.dumps({"test": {"running": False, "diskDirectory": sys.argv[1], "ramMb": 8192, "snapshots": [], "current": {"snapIndex": -1, "branchIndex": -1}}}))' "$win"
}

# If confirmation fails after a delete request, keep the pinned host
# key because the VM can still be registered.
@test "rm.ps1 delete: requires confirmation that the VM is gone" {
    local vms
    vms=$(api_rm_fixture)
    # Let the script read the VM at startup. Fail its second read, which
    # checks the result of the delete.
    api_start "$vms" --fail-vm-get-after 2
    run api_run rm.ps1 -Mode delete -Vm test
    api_is 13
    [[ "$output" != *phase=gone* ]]
    [[ "$output" == *"did not say whether"* ]]
    # The pinned host key stays in place.
    [[ "$output" != *hostkey=* ]]
}

@test "vm.ps1 stop: reports a failed state query during shutdown" {
    api_start "$RUNNING_VM" --fail-vm-get-after 2
    # Both waits run. A failed state query ends the grace period, then
    # the forced stop wait fails to confirm the state as well.
    run api_run vm.ps1 -Mode stop -Vm test -GraceSec 6 -TimeoutSec 6
    api_is 11
    [[ "$output" != *"clean shutdown complete"* ]]
    [[ "$output" == *"stopped answering"* ]]
}

@test "snap.ps1 base: skips the snapshot if the VM state is unknown" {
    api_start "$RUNNING_VM" --fail-vm-get-after 2
    run api_run snap.ps1 -Mode base -Vm test -Name probe -GraceSec 6
    api_is 22
    # Stop before taking the snapshot if the guest can still be writing.
    run grep -cE '^POST /v1/vms/test/snapshots$' "$API_LOG"
    [ "$output" = 0 ]
    # The failure comes before the script requests a shutdown.
    run grep -cE '^POST /v1/vms/test/shutdown$' "$API_LOG"
    [ "$output" = 0 ]
}

# A failed GET /v1/vms used to look like an empty list. The stop
# command could then shut down the daemon while a guest still ran.
@test "daemon.ps1 status: reports failure to list VMs" {
    api_start "$RUNNING_VM" --fail-vm-list
    run api_run daemon.ps1 -Mode status
    api_is 4
    [[ "$output" == *"did not list its VMs"* ]]
    [[ "$output" != *"no VM runs"* ]]
}

@test "daemon.ps1 stop: keeps the daemon running if the VM list fails" {
    api_start "$RUNNING_VM" --fail-vm-list
    run api_run daemon.ps1 -Mode stop -TimeoutSec 6
    api_is 20
    [[ "$output" == *"did not list its VMs"* ]]
    # Make sure that the daemon does not receive a shutdown request.
    run grep -cE '^POST /v1/shutdown$' "$API_LOG"
    [ "$output" = 0 ]
}
