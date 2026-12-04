#!/usr/bin/env bats
# Test the helpers that run commands in a terminal and set up test paths.
#
# Mound command tests need a repository under /mnt/<letter>/. A mound
# exposes the Windows C: drive at /c. Without a fixture under /mnt,
# the tests skip. dr_win_root_make creates the fixture in the mound.
# These tests force that path even on a host where /mnt/c/Temp exists.

load helper

setup() { dr_test_setup; }
teardown() { dr_test_teardown; }

# Replace sudo with a function that runs the command as the test user.
# Command substitution inherits the function in its subshell. Remove -n
# and run mkdir or chmod on the fixture inside $DR_TMP.
fake_sudo() { sudo() { shift; "$@"; }; }

# --- the checkout that supplies the test commands -------------------------
#
# run dr-doctor finds the command through PATH. A file assertion can read
# the development checkout directly. If PATH uses a release checkout, a
# test can miss a fix or pass because that checkout still has a guard
# that development removed. The mutation harnesses also need to run from
# the same checkout that they change.
#
# tests/helper.bash puts "$DR_ROOT/tests/mocks:$DR_ROOT/bin" first on PATH.
# This test makes sure that the helper keeps using this checkout.
@test "harness: PATH points to the checkout under test" {
    local cmd found bad=()
    # Test three commands to catch a PATH that uses both checkouts.
    for cmd in dr-doctor dr-up dr-layer; do
        if ! found=$(command -v "$cmd" 2>/dev/null); then
            bad+=("$cmd is not on PATH at all")
            continue
        fi
        # Allow paths under either bin/ or tests/mocks/ in this checkout.
        case "$found" in
            "$DR_ROOT"/*) ;;
            *) bad+=("$cmd runs $found") ;;
        esac
    done

    if [ ${#bad[@]} -gt 0 ]; then
        printf 'the tree under test is %s\n' "$DR_ROOT" >&2
        printf 'PATH found these commands in another checkout:\n' >&2
        printf '  %s\n' "${bad[@]}" >&2
        printf 'Put the test checkout first on PATH in tests/helper.bash.\n' >&2
        return 1
    fi
}

@test "harness: dr_pty gives the command a terminal on each descriptor" {
    # dr-go and dr-shell test for one and refuse without it. A helper that gives
    # no pty makes every attach test fail on the harness, and name the code.
    run dr_pty 'test -t 0 && test -t 1 && test -t 2 && echo three'
    [ "$status" -eq 0 ]
    [[ "$output" == *three* ]]
}

@test "harness: dr_pty returns the command exit status" {
    # One attach test asserts an exact 7, which is the status that the far side
    # of the ssh gave. A helper that loses it leaves that test unable to fail.
    run dr_pty 'exit 7'
    [ "$status" -eq 7 ]
}

@test "harness: dr_pty keeps both streams of the command" {
    # The tests that read the output of dr-go read its warnings as well as its
    # own lines. `script` put both on the pty, and so does this.
    run dr_pty 'printf "on stdout\n"; printf "on stderr\n" >&2'
    [[ "$output" == *"on stdout"* ]]
    [[ "$output" == *"on stderr"* ]]
}

@test "harness: dr_pty returns 128 plus the signal number" {
    # 128 plus the signal, which is what a caller comparing statuses expects.
    # A signal reported as 0 is a session that died and looks like a success.
    run dr_pty 'kill -TERM $$'
    [ "$status" -eq 143 ]
}

@test "harness: pty_run.py prints usage without a command" {
    run python3 "$DR_ROOT/tests/pty_run.py"
    [ "$status" -eq 2 ]
    [[ "$output" == *usage* ]]
}

@test "harness: dr_win_root_make leaves the path alone outside a sandbox" {
    fake_sudo
    unset IS_SANDBOX
    run dr_win_root_make "$DR_TMP/mnt/c/Temp"
    [ "$status" -ne 0 ]
    # Keep a test on the host from creating an /mnt fixture.
    [ ! -d "$DR_TMP/mnt" ]
}

@test "harness: dr_win_root_make creates and prints a writable sandbox fixture" {
    fake_sudo
    export IS_SANDBOX=1
    run dr_win_root_make "$DR_TMP/mnt/c/Temp"
    [ "$status" -eq 0 ]
    [ "$output" = "$DR_TMP/mnt/c/Temp" ]
    [ -d "$output" ]
    [ -w "$output" ]
}

@test "harness: a failed sudo call returns no root path" {
    # A mound answers `sudo -n` without a password. Any other place can refuse,
    # and a refusal must read as "no root", not as a path that is not there.
    sudo() { return 1; }
    export IS_SANDBOX=1
    run dr_win_root_make "$DR_TMP/mnt/c/Temp"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "harness: a successful sudo call without a directory returns no root path" {
    # A successful sudo call can leave the directory absent. Check the
    # directory itself before returning it to the caller.
    sudo() { return 0; }
    export IS_SANDBOX=1
    run dr_win_root_make "$DR_TMP/mnt/c/Temp"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "harness: dr_win_root_make creates the directory and sets its mode" {
    # Assert on the argv, as the rest of the suite does with the sbx mock. root
    # makes the directory and the tests write in it as the agent, so the mode is
    # half of the job. The host cannot observe it any other way: the fake sudo
    # creates the directory as this user, who can write in it either way.
    export IS_SANDBOX=1
    sudo() { shift; printf '%s\n' "$*" >> "$DR_TMP/sudo.log"; "$@"; }
    run dr_win_root_make "$DR_TMP/mnt/c/Temp"
    [ "$status" -eq 0 ]
    grep -qxF "mkdir -p $DR_TMP/mnt/c/Temp" "$DR_TMP/sudo.log"
    grep -qxF "chmod 1777 $DR_TMP/mnt/c/Temp" "$DR_TMP/sudo.log"
}

@test "harness: dr_win_root asks for a root when the search finds none" {
    # The candidates are a list, and not two literals inside the loop, so that
    # this test can point them at nothing. That is the only way to reach the
    # fallback from a machine that has a real /mnt/c.
    DR_WIN_ROOT_CANDIDATES=("$DR_TMP/nowhere")
    dr_win_root_make() { printf '%s' "$DR_TMP/made"; }
    run dr_win_root
    [ "$status" -eq 0 ]
    [ "$output" = "$DR_TMP/made" ]
}

@test "harness: dr_win_root reuses a writable directory" {
    # The maker is the last resort. A machine that already has a writable root
    # must keep using it, or every run of the suite calls sudo for nothing.
    mkdir -p "$DR_TMP/found"
    DR_WIN_ROOT_CANDIDATES=("$DR_TMP/found")
    dr_win_root_make() { printf '%s' "$DR_TMP/made"; }
    run dr_win_root
    [ "$status" -eq 0 ]
    [ "$output" = "$DR_TMP/found" ]
}

@test "harness: an invalid explicit root disables the fallback" {
    # The documented contract of DRAUGR_TEST_WINROOT. Tests of the skip path
    # point it at a directory that is not there, and the fallback must not
    # quietly rescue them.
    export DRAUGR_TEST_WINROOT="$DR_TMP/not-here"
    dr_win_root_make() { printf '%s' "$DR_TMP/made"; }
    run dr_win_root
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}
