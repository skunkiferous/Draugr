#!/usr/bin/env bats
# How Draugr gets a terminal inside the mound, and why it is ssh.
#
# In short: `sbx run` and `sbx exec` reach the sandbox through sbx.exe, a
# Windows binary under WSL interop. Ctrl-Z suspends that relay, not something in
# the sandbox. The session then stops responding, and dies with "inspect exec:
# context deadline exceeded". Over ssh, the far end is a real pty with its own
# job control. Thus Ctrl-Z stops the agent, and gives you the shell of the
# mound. Tests on sbx 0.37.1 showed both.
#
# tests/mocks/ssh records the remote command, and does not connect. Thus these
# tests assert the string that reaches the shell of the mound.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX"

    # These tests are about the attach, so nothing else can use the transport.
    # git also fetches over ssh://. With the mock first on PATH, an auto-sync
    # puts its own lines in the same log.
    export DRAUGR_AUTO_SYNC=false DRAUGR_MEM_SYNC=off
}

teardown() { dr_test_teardown; }

calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# The rcfile as the bash of the mound sees it: decoded from the remote command,
# not trusted from the side that wrote it. head -1, because the attach is always
# the first connection of a session.
decode_rc() {
    calls ssh | head -1 | sed 's/.*printf %s //; s/ | base64.*//' | base64 -d
}

# dr-go does not attach without a terminal, so these go through a pty.
go_pty() {
    DR_MOCK_STATE=running dr_pty "dr-go $*" >/dev/null 2>&1 || true
}

# --- the pieces --------------------------------------------------------------

@test "dr_ssh_host: the Host pattern dr-setup already writes" {
    dr_load_common
    DRAUGR_SANDBOX=draugr-thing
    [ "$(dr_ssh_host)" = "draugr-thing.sbx" ]
}

@test "dr_shquote: an argument with spaces survives the crossing" {
    dr_load_common
    # Bash quotes it here, and bash unquotes it there. Each other pair is a
    # guess.
    out=$(dr_shquote claude --model "two words")
    [ "$(bash -c "printf '[%s]' $out")" = "[claude][--model][two words]" ]
}

@test "dr_attach_rc: the agent starts from PROMPT_COMMAND, not from the rcfile" {
    dr_load_common
    out=$(dr_attach_rc claude)
    # Directly from the rcfile, it hangs. While bash still runs its startup
    # files, job control is not on yet. Thus the first Ctrl-Z suspends something
    # that nothing can resume. A painful test showed this.
    [[ "$out" == *"PROMPT_COMMAND="* ]]
    [[ "$out" != *$'\nclaude'* ]]
}

@test "dr_attach_rc: 148 is what keeps suspending apart from exiting" {
    dr_load_common
    out=$(dr_attach_rc claude)
    # 128 + SIGTSTP. Without the guard, a suspended job continues the rest of
    # its command list. Thus the exit at the end also runs on Ctrl-Z, and the
    # session ends at the moment that you ask for a shell.
    [[ "$out" == *"-eq 148"* ]]
    [[ "$out" == *"|| exit"* ]]
}

@test "dr_attach_rc: the mound's own bashrc still runs" {
    dr_load_common
    [[ "$(dr_attach_rc claude)" == *". ~/.bashrc"* ]]
}

@test "dr_attach_rc: a PROMPT_COMMAND of yours is put back, not eaten" {
    dr_load_common
    # It fires once. After that, you have the same shell as without it.
    [[ "$(dr_attach_rc claude)" == *'PROMPT_COMMAND=$_dr_pc'* ]]
}

@test "dr_attach_remote: with no command it is a plain interactive shell" {
    dr_load_common
    out=$(dr_attach_remote /c/Code/thing)
    [ "$out" = "cd /c/Code/thing && exec bash -i" ]
}

@test "dr_attach_remote: with a command it carries an rcfile, base64 encoded" {
    dr_load_common
    out=$(dr_attach_remote /c/Code/thing claude)
    # base64, because the string goes through ssh into a remote shell. Without
    # it, each layer needs its own round of quotes.
    [[ "$out" == *"base64 -d"* ]]
    [[ "$out" == *"--rcfile"* ]]
    [[ "$out" == *"cd /c/Code/thing"* ]]
}

@test "dr_attach_remote: a directory with a space in it is quoted" {
    dr_load_common
    [[ "$(dr_attach_remote "/c/My Code/thing")" == *"/c/My\\ Code/thing"* ]]
}

@test "dr_attach_check: a typo is refused, and told where it came from" {
    dr_load_common
    dr_load_config
    DRAUGR_ATTACH=shh
    run dr_attach_check
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_ATTACH is 'shh'"* ]]
    [[ "$output" == *"built-in default"* ]]
}

@test "dr_attach_check: both transports are accepted" {
    dr_load_common
    dr_load_config
    for t in ssh sbx; do
        DRAUGR_ATTACH=$t
        run dr_attach_check
        [ "$status" -eq 0 ]
    done
}

# --- dr-go -------------------------------------------------------------------

@test "dr-go: attaches over ssh by default" {
    go_pty
    [[ "$(calls ssh)" == *"$SANDBOX.sbx"* ]]
    [ -z "$(calls run)" ]
}

@test "dr-go: asks ssh for a terminal" {
    # Without -t, there is no remote pty, because a remote command was given. An
    # agent with no terminal has nothing to draw on.
    go_pty
    [[ "$(calls ssh)" == "ssh -t "* ]]
}

@test "dr-go: lands in the clone, not in the mound's home directory" {
    go_pty
    # ssh logs you into ~/workspace, which is empty. The work is at the mirrored
    # path, and the URL of dr-sync points to the same place.
    [[ "$(decode_rc)" != "" ]]
    [[ "$(calls ssh)" == *"cd /c/"* ]]
}

@test "dr-go: says how to get the shell" {
    DR_MOCK_STATE=running run dr_pty "dr-go"
    [[ "$output" == *"Ctrl-Z"* ]]
}

@test "dr-go: DRAUGR_AGENT=shell attaches with no rcfile at all" {
    # There is no agent to start, so PROMPT_COMMAND has nothing to do.
    export DRAUGR_AGENT=shell
    go_pty
    [[ "$(calls ssh)" == *"exec bash -i"* ]]
    [[ "$(calls ssh)" != *"base64"* ]]
}

@test "dr-go: an agent argument is quoted, not pasted into a shell line" {
    # The rcfile is shell. Thus, without a guard, an argument with a
    # metacharacter stops being an argument. dr_shquote is the guard, and this
    # case proves that it is there.
    export DRAUGR_AGENT_ARGS='--flag;whoami'
    go_pty
    [[ "$(decode_rc)" == *'--flag\;whoami'* ]]
    [[ "$(decode_rc)" != *'; whoami'* ]]
}

@test "dr-go: the far side's exit status is dr-go's" {
    # The rcfile ends with `exit $_dr_s`, so ssh returns the status of the
    # agent. dr-go always passed it on, and still does.
    export DR_MOCK_SSH_RC=7
    rc=0
    DR_MOCK_STATE=running dr_pty "dr-go" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 7 ]
}

@test "dr-go: a failed connection is not silently a successful session" {
    export DR_MOCK_FAIL=ssh
    rc=0
    DR_MOCK_STATE=running dr_pty "dr-go" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ]
}

@test "dr-go: DRAUGR_ATTACH=sbx goes back to sbx run" {
    export DRAUGR_ATTACH=sbx
    go_pty
    [[ "$(calls run)" == *"--name $SANDBOX"* ]]
    [ -z "$(calls ssh)" ]
}

@test "dr-go: a codex session carries the variables of its module" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [[ "$(decode_rc)" == *"export WAYLAND_DISPLAY=none"* ]]
}

@test "dr-go: DRAUGR_ATTACH=sbx keeps the variables of the codex module" {
    # Plain sbx run has no rcfile. It would start codex without the variable,
    # and the copy would fail again, with no word on the screen.
    export DRAUGR_ATTACH=sbx DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [ -z "$(calls run)" ]
    rc=$(calls exec | grep 'base64 -d' | head -1 |
        sed 's/.*printf %s //; s/ | base64.*//' | base64 -d)
    [[ "$rc" == *"export WAYLAND_DISPLAY=none"* ]]
}

@test "dr-go: an unknown transport refuses before creating anything" {
    export DRAUGR_ATTACH=telnet
    DR_MOCK_STATE=absent run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_ATTACH is 'telnet'"* ]]
    [ -z "$(calls create)" ]
}

# --- the agent that is really in the mound -----------------------------------
#
# sbx installs the agent when it CREATES a sandbox. Thus a changed DRAUGR_AGENT
# cannot reach a mound that already exists, and the attach used to end in
# `bash: codex: command not found`, the message of the shell of the mound. It
# named neither the cause nor the cure. The answer comes from sbx, which
# reports the agent of each sandbox, and not from a probe of the PATH.

@test "dr-go: a mound built for another agent is refused, with the recreate" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=claude
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    # Both names, because "wrong agent" without them is a riddle.
    [[ "$output" == *"has claude in it"* ]]
    [[ "$output" == *"you asked for codex"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    # And it must refuse BEFORE the attach. A message in front of a session
    # that still breaks is worth nothing.
    [ -z "$(calls ssh)" ] || return 1
}

@test "dr-go: it names the way to use the agent that is in there" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=claude
    DR_MOCK_STATE=running run dr-go
    [[ "$output" == *"DRAUGR_AGENT=claude dr-go"* ]]
}

@test "dr-go: the agent that is really in the mound still attaches" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [ -n "$(calls ssh)" ]
    [[ "$(decode_rc)" == *"codex"* ]]
}

@test "dr-go: an sbx that does not report the agent is not a refusal" {
    # Unknown must not stop a session that was about to work. DR_MOCK_AGENT set
    # and empty leaves the field out of the JSON, as an older sbx did.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=
    go_pty
    [ -n "$(calls ssh)" ]
}

@test "dr-go: DRAUGR_AGENT=shell needs no agent in the mound" {
    # shell means "no agent, only put me in there", so there is no binary to
    # miss and nothing to refuse.
    export DRAUGR_AGENT=shell DR_MOCK_AGENT=claude
    go_pty
    [ -n "$(calls ssh)" ]
}

# --- the session that --continue needs ---------------------------------------
#
# With --continue in DRAUGR_AGENT_ARGS, a new mound has no transcript to
# continue. Claude Code then prints one line and stops, and the attach does not
# happen. The fix for that must not lose a session that WAS there. Thus the
# probe answers in words: a failed call into the mound never means "there is no
# session".

@test "claude session flags: only the arguments that carry no value" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_session_flags
    [ "$status" -eq 0 ]
    [[ "$output" == *"--continue"* ]]
    [[ "$output" == *"-c"* ]]
    # --resume takes an optional session id. If dr-go drops only the flag, the
    # id stays behind as a positional argument, and the agent reads it as a
    # prompt. Thus --resume must NOT be in this list.
    [[ "$output" != *"--resume"* ]] || return 1
}

@test "claude session probe: a project directory with no transcript is none" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    # The project directory exists, and holds memory but no session.
    mkdir -p "$DR_MEMDIR"
    run dr_agent_session_present "$REPO"
    [ "$output" = none ]
}

@test "claude session probe: one transcript beside the memory is a session" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    run dr_agent_session_present "$REPO"
    [ "$output" = present ]
}

@test "claude session probe: a call that fails cannot say there is no session" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    # The tree is empty. Thus code that reads a failed call as an answer says
    # "none" here, and dr-go throws the argument away.
    DR_MOCK_FAIL=exec run dr_agent_session_present "$REPO"
    [ "$output" != none ] || return 1
}

@test "dr-go: a --continue that cannot work is dropped, not sent" {
    export DRAUGR_AGENT_ARGS="--settings /x/s.json --continue"
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    go_pty
    # The other arguments still arrive. Only the argument that cannot work is
    # gone.
    [[ "$(decode_rc)" == *"claude --settings /x/s.json;"* ]]
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: --continue survives when the mound has a session" {
    export DRAUGR_AGENT_ARGS="--continue"
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"--continue"* ]]
}

@test "default module: an unmeasured agent declares nothing and answers unknown" {
    # These two answers keep dr-go away from an agent that nobody measured.
    # Each one alone is enough. "unknown" is the important one. If this answer
    # is "none", dr-go throws a correct argument away for each such agent.
    dr_load_common
    DRAUGR_AGENT=gemini dr_agent_load
    run dr_agent_session_flags
    [ -z "$output" ]
    run dr_agent_session_present /mnt/c/src/whatever
    [ "$output" = unknown ]
}

@test "dr-go: a probe that cannot answer leaves --continue alone" {
    # The tree holds no transcript. Thus only the rule "unknown is not none"
    # keeps the argument. dr-up does not exec when the mound already runs.
    # Thus the failure below hits only the probe.
    export DRAUGR_AGENT_ARGS="--continue" DR_MOCK_FAIL=exec
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    go_pty
    [[ "$(decode_rc)" == *"--continue"* ]]
}

# --- DRAUGR_AGENT_CONTINUE ---------------------------------------------------
#
# One key, and the words of the configured agent. These tests assert the string
# that reaches the shell of the mound, because that is the only place where a
# wrong translation is visible.

@test "dr-go: DRAUGR_AGENT_CONTINUE writes the flag of Claude Code" {
    export DRAUGR_AGENT_CONTINUE=true
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"claude --continue"* ]]
}

@test "dr-go: DRAUGR_AGENT_CONTINUE writes the subcommand of Codex, in front" {
    # `codex --model x resume --last` is not accepted. Thus the words go before
    # the other arguments, and this test fails if they go after them.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/sessions/a"
    : > "$DR_CODEXDIR/sessions/a/rollout.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"codex resume --last --model gpt-5.6-terra"* ]]
}

@test "dr-go: a configured resume --last is not written a second time" {
    # `codex resume --last resume --last` is a refusal, and the key and the
    # argument both say the same thing. One of the two has to win.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="resume --last"
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/sessions/a"
    : > "$DR_CODEXDIR/sessions/a/rollout.jsonl"
    go_pty
    [ "$(decode_rc | grep -o 'resume --last' | wc -l)" -eq 1 ]
}

@test "dr-go: the command line wins over DRAUGR_AGENT_CONTINUE" {
    # The same rule as for DRAUGR_AGENT_ARGS. It is also how you say "not
    # today", so there is no second escape hatch to learn.
    export DRAUGR_AGENT_CONTINUE=true
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty -- --settings /x/s.json
    [[ "$(decode_rc)" == *"claude --settings /x/s.json;"* ]]
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: --bare wins over DRAUGR_AGENT_CONTINUE" {
    export DRAUGR_AGENT_CONTINUE=true
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty --bare
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: DRAUGR_AGENT_CONTINUE adds nothing for an unmeasured agent" {
    # Nothing, and not a guess. The attach happens, with the arguments that the
    # configuration asked for and no others.
    export DRAUGR_AGENT=gemini DR_MOCK_AGENT=gemini
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="--flag-of-its-own"
    go_pty
    [[ "$(decode_rc)" == *"gemini --flag-of-its-own"* ]]
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: a DRAUGR_AGENT_CONTINUE that is not a boolean is refused" {
    # Before anything is created, as with DRAUGR_ATTACH. And the message names
    # the mistake, because "--continue" is the value people reach for.
    export DRAUGR_AGENT_CONTINUE=--continue
    DR_MOCK_STATE=absent run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_AGENT_CONTINUE is '--continue'"* ]]
    [[ "$output" == *"true/false key"* ]]
    [ -z "$(calls create)" ]
}

# --- dr-shell ----------------------------------------------------------------

@test "dr-shell: interactive goes over ssh, with a terminal, in the clone" {
    DR_MOCK_STATE=running dr_pty "dr-shell" >/dev/null 2>&1 || true
    [[ "$(calls ssh)" == "ssh -t "* ]]
    [[ "$(calls ssh)" == *"cd /c/"* ]]
    [[ "$(calls ssh)" == *"exec bash -i"* ]]
}

@test "dr-shell: one command asks for no terminal, so it stays pipeable" {
    DR_MOCK_STATE=running run dr-shell -- ls -la
    [[ "$(calls ssh)" != "ssh -t "* ]]
    [[ "$(calls ssh)" == *"ls -la"* ]]
}

@test "dr-shell: a command argument with a space is quoted for the far side" {
    DR_MOCK_STATE=running run dr-shell -- grep "two words" file
    [[ "$(calls ssh)" == *'grep two\ words file'* ]]
}

@test "dr-shell --root: sudo, because ssh authenticates as the agent" {
    # sbx has -u root. ssh does not, and the agent is in the sudo group with no
    # password. Tested on sbx 0.37.1.
    DR_MOCK_STATE=running run dr-shell --root -- id
    [[ "$(calls ssh)" == *"sudo id"* ]]
}

@test "dr-shell --root: interactive keeps the working directory" {
    # sudo -s, not -i. A login shell moves you to /root, and you are root here
    # to fix something in the clone.
    DR_MOCK_STATE=running dr_pty "dr-shell --root" >/dev/null 2>&1 || true
    [[ "$(calls ssh)" == *"exec sudo -s"* ]]
    [[ "$(calls ssh)" != *"sudo -i"* ]]
}

@test "dr-shell: DRAUGR_ATTACH=sbx goes back to sbx exec" {
    export DRAUGR_ATTACH=sbx
    DR_MOCK_STATE=running run dr-shell -- ls
    [[ "$(calls exec)" == *"$SANDBOX ls"* ]]
    [ -z "$(calls ssh)" ]
}

@test "dr-shell: a mound that does not exist is still caught first" {
    DR_MOCK_STATE=absent run dr-shell -- ls
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not exist"* ]]
    [ -z "$(calls ssh)" ]
}
