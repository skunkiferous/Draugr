#!/usr/bin/env bats
# Test how Draugr opens a terminal in the mound.
#
# sbx run and sbx exec go through sbx.exe, a Windows program that WSL
# runs. Ctrl-Z suspends that relay. The session stops responding and
# ends with "inspect exec: context deadline exceeded".
# SSH gives the mound its own terminal and job control. Ctrl-Z then
# suspends the agent and shows the mound shell. Tests with sbx 0.37.1
# showed both results.
#
# tests/mocks/ssh records the command it receives without connecting.
# Read that command to make sure that the mound gets the expected text.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX"

    # Disable automatic sync for attach tests. Git can also fetch over
    # ssh:// and would send extra commands to the mock's log.
    export DRAUGR_AUTO_SYNC=false DRAUGR_MEM_SYNC=off
}

teardown() { dr_test_teardown; }

calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# Decode the Bash startup file from the command that SSH received.
# Read the first connection because attach runs before later commands.
decode_rc() {
    calls ssh | head -1 | sed 's/.*printf %s //; s/ | base64.*//' | base64 -d
}

# Run dr-go with a pseudo-terminal because it needs a terminal to attach.
go_pty() {
    DR_MOCK_STATE=running dr_pty "dr-go $*" >/dev/null 2>&1 || true
}

# --- the pieces --------------------------------------------------------------

@test "dr_ssh_host: matches the host pattern from dr-setup" {
    dr_load_common
    DRAUGR_SANDBOX=draugr-thing
    [ "$(dr_ssh_host)" = "draugr-thing.sbx" ]
}

@test "dr_shquote: keeps spaces inside one argument" {
    dr_load_common
    # Bash quotes the argument on the host and reads it in the mound.
    out=$(dr_shquote claude --model "two words")
    [ "$(bash -c "printf '[%s]' $out")" = "[claude][--model][two words]" ]
}

@test "dr_attach_rc: starts the agent at the first prompt" {
    dr_load_common
    out=$(dr_attach_rc claude)
    # Bash finishes its startup files before it enables job control.
    # Start the agent at the prompt so Ctrl-Z can suspend it and give
    # control back to Bash.
    [[ "$out" == *"PROMPT_COMMAND="* ]]
    [[ "$out" != *$'\nclaude'* ]]
}

@test "dr_attach_rc: keeps the shell open after status 148" {
    dr_load_common
    out=$(dr_attach_rc claude)
    # 148 is 128 plus SIGTSTP. When Ctrl-Z suspends the agent,
    # the startup command list must skip exit so the shell stays open.
    [[ "$out" == *"-eq 148"* ]]
    [[ "$out" == *"|| exit"* ]]
}

@test "dr_attach_rc: the mound's own bashrc still runs" {
    dr_load_common
    [[ "$(dr_attach_rc claude)" == *". ~/.bashrc"* ]]
}

@test "dr_attach_rc: restores the user’s PROMPT_COMMAND" {
    dr_load_common
    # Run the custom prompt command once when Bash shows the prompt.
    [[ "$(dr_attach_rc claude)" == *'PROMPT_COMMAND=$_dr_pc'* ]]
}

@test "dr_attach_remote: opens an interactive shell if there is no command" {
    dr_load_common
    out=$(dr_attach_remote /c/Code/thing)
    [ "$out" = "cd /c/Code/thing && exec bash -i" ]
}

@test "dr_attach_remote: encodes the Bash startup file for a remote command" {
    dr_load_common
    out=$(dr_attach_remote /c/Code/thing claude)
    # Encode the startup file as base64 so it can pass through SSH
    # and the remote shell without another layer of quotes.
    [[ "$out" == *"base64 -d"* ]]
    [[ "$out" == *"--rcfile"* ]]
    [[ "$out" == *"cd /c/Code/thing"* ]]
}

@test "dr_attach_remote: quotes a directory path that contains a space" {
    dr_load_common
    [[ "$(dr_attach_remote "/c/My Code/thing")" == *"/c/My\\ Code/thing"* ]]
}

@test "dr_attach_check: reports an invalid transport and its configuration source" {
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

@test "dr-go: allocates an SSH terminal for the agent" {
    # A remote command needs -t to request a terminal. The agent
    # uses that terminal for its interface.
    go_pty
    [[ "$(calls ssh)" == "ssh -t "* ]]
}

@test "dr-go: opens the shell in the clone" {
    go_pty
    # The initial SSH directory is ~/workspace. Change to the clone
    # at the mirrored project path that dr-sync also uses.
    [[ "$(decode_rc)" != "" ]]
    [[ "$(calls ssh)" == *"cd /c/"* ]]
}

@test "dr-go: shows how to return to the shell" {
    DR_MOCK_STATE=running run dr_pty "dr-go"
    [[ "$output" == *"Ctrl-Z"* ]]
}

@test "dr-go: DRAUGR_AGENT=shell attaches with no rcfile at all" {
    # Skip the agent startup file for a shell session.
    export DRAUGR_AGENT=shell
    go_pty
    [[ "$(calls ssh)" == *"exec bash -i"* ]]
    [[ "$(calls ssh)" != *"base64"* ]]
}

@test "dr-go: quotes the agent argument before Bash reads it" {
    # Bash reads the startup file as code. Make sure that dr_shquote
    # keeps characters such as a semicolon inside the argument.
    export DRAUGR_AGENT_ARGS='--flag;whoami'
    go_pty
    [[ "$(decode_rc)" == *'--flag\;whoami'* ]]
    [[ "$(decode_rc)" != *'; whoami'* ]]
}

@test "dr-go: returns the remote exit status" {
    # The startup file ends with exit $_dr_s. SSH returns the
    # agent's status, and dr-go returns that same status.
    export DR_MOCK_SSH_RC=7
    rc=0
    DR_MOCK_STATE=running dr_pty "dr-go" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 7 ]
}

@test "dr-go: returns a failure if SSH cannot connect" {
    export DR_MOCK_FAIL=ssh
    rc=0
    DR_MOCK_STATE=running dr_pty "dr-go" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ]
}

@test "dr-go: DRAUGR_ATTACH=sbx uses sbx run" {
    export DRAUGR_ATTACH=sbx
    go_pty
    [[ "$(calls run)" == *"--name $SANDBOX"* ]]
    [ -z "$(calls ssh)" ]
}

@test "dr-go: passes the Codex environment through SSH" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [[ "$(decode_rc)" == *"export WAYLAND_DISPLAY=none"* ]]
}

@test "dr-go: passes the Codex environment through sbx" {
    # sbx run does not read the startup file. Pass the Codex
    # environment separately so clipboard copying still works.
    export DRAUGR_ATTACH=sbx DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [ -z "$(calls run)" ]
    rc=$(calls exec | grep 'base64 -d' | head -1 |
        sed 's/.*printf %s //; s/ | base64.*//' | base64 -d)
    [[ "$rc" == *"export WAYLAND_DISPLAY=none"* ]]
}

@test "dr-go: rejects an unknown transport before creation" {
    export DRAUGR_ATTACH=telnet
    DR_MOCK_STATE=absent run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_ATTACH is 'telnet'"* ]]
    [ -z "$(calls create)" ]
}

# --- Verify the installed agent -----------------------------------------------
#
# sbx installs the agent when it creates a mound. A change to
# DRAUGR_AGENT does not add that agent to an existing mound.
# An older attach could end with `bash: codex: command not found`.
# Read the installed agent from sbx before attempting to attach.

@test "dr-go: suggests recreating a mound built for another agent" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=claude
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    # Report the configured and the installed agent names.
    [[ "$output" == *"has claude in it"* ]]
    [[ "$output" == *"you asked for codex"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    # Make sure that the check stops the attach.
    [ -z "$(calls ssh)" ] || return 1
}

@test "dr-go: shows how to use the installed agent" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=claude
    DR_MOCK_STATE=running run dr-go
    [[ "$output" == *"DRAUGR_AGENT=claude dr-go"* ]]
}

@test "dr-go: attaches to the configured agent if it is installed" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [ -n "$(calls ssh)" ]
    [[ "$(decode_rc)" == *"codex"* ]]
}

@test "dr-go: attaches if sbx omits the installed agent name" {
    # Older sbx versions can omit the installed agent from JSON.
    # Set DR_MOCK_AGENT to an empty value to reproduce that response.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=
    go_pty
    [ -n "$(calls ssh)" ]
}

@test "dr-go: DRAUGR_AGENT=shell needs no agent in the mound" {
    # A shell session starts without an agent binary.
    export DRAUGR_AGENT=shell DR_MOCK_AGENT=claude
    go_pty
    [ -n "$(calls ssh)" ]
}

# --- Check for a session before resuming ------------------------------------
#
# A Claude Code mound without a transcript cannot open --continue.
# The agent prints a message and exits. Remove the flag only if the
# probe confirms that there is no session. A failed call leaves the
# session state unknown.

@test "claude session flags: only the arguments that carry no value" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_session_flags
    [ "$status" -eq 0 ]
    [[ "$output" == *"--continue"* ]]
    [[ "$output" == *"-c"* ]]
    # --resume can take a session ID. Removing only the flag could
    # send the ID as a prompt. Keep --resume out of this list.
    [[ "$output" != *"--resume"* ]] || return 1
}

@test "claude session probe: returns none when the project has no transcript" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    # Give the project memory files without a transcript.
    mkdir -p "$DR_MEMDIR"
    run dr_agent_session_present "$REPO"
    [ "$output" = none ]
}

@test "claude session probe: finds a transcript beside the memory directory" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    run dr_agent_session_present "$REPO"
    [ "$output" = present ]
}

@test "claude session probe: keeps the session state unknown if the probe fails" {
    dr_load_common
    DRAUGR_AGENT=claude dr_agent_load
    dr_mound_memory_dir "$REPO"
    DRAUGR_SANDBOX=$SANDBOX
    # Use an empty tree so the test catches a failed request that
    # incorrectly returns "none".
    DR_MOCK_FAIL=exec run dr_agent_session_present "$REPO"
    [ "$output" != none ] || return 1
}

@test "dr-go: drops --continue if the mound has no session" {
    export DRAUGR_AGENT_ARGS="--settings /x/s.json --continue"
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    go_pty
    # Keep the rest of the arguments after removing --continue.
    [[ "$(decode_rc)" == *"claude --settings /x/s.json;"* ]]
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: keeps --continue when the mound has a session" {
    export DRAUGR_AGENT_ARGS="--continue"
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"--continue"* ]]
}

@test "default module: has no session flags and reports unknown" {
    # Keep an unknown agent's arguments. If the default adapter says
    # "none", dr-go can remove a valid continuation argument.
    dr_load_common
    DRAUGR_AGENT=devin dr_agent_load
    run dr_agent_session_flags
    [ -z "$output" ]
    run dr_agent_session_present /mnt/c/src/whatever
    [ "$output" = unknown ]
}

@test "dr-go: keeps --continue if the probe fails" {
    # The running mound makes dr-up skip exec, so this failure affects
    # only the session probe. Keep the flag if the probe fails.
    export DRAUGR_AGENT_ARGS="--continue" DR_MOCK_FAIL=exec
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    go_pty
    [[ "$(decode_rc)" == *"--continue"* ]]
}

# --- DRAUGR_AGENT_CONTINUE ---------------------------------------------------
#
# Translate the setting to the agent's own arguments.
# Read the command that the remote shell receives.

@test "dr-go: DRAUGR_AGENT_CONTINUE adds the Claude Code flag" {
    export DRAUGR_AGENT_CONTINUE=true
    dr_mound_memory_dir "$REPO"
    mkdir -p "$DR_MEMDIR"
    : > "${DR_MEMDIR%/memory}/4d1e8f02.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"claude --continue"* ]]
}

@test "dr-go: DRAUGR_AGENT_CONTINUE puts the Codex subcommand first" {
    # Codex rejects `codex --model x resume --last`. Make sure that
    # the resume subcommand comes before other arguments.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/sessions/a"
    : > "$DR_CODEXDIR/sessions/a/rollout.jsonl"
    go_pty
    [[ "$(decode_rc)" == *"codex resume --last --model gpt-5.6-terra"* ]]
}

@test "dr-go: passes resume --last only once" {
    # Codex rejects `codex resume --last resume --last`. Pass the
    # configured subcommand only once when both settings request it.
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="resume --last"
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/sessions/a"
    : > "$DR_CODEXDIR/sessions/a/rollout.jsonl"
    go_pty
    [ "$(decode_rc | grep -o 'resume --last' | wc -l)" -eq 1 ]
}

@test "dr-go: the command line wins over DRAUGR_AGENT_CONTINUE" {
    # A command-line choice takes precedence, as with DRAUGR_AGENT_ARGS.
    # This lets the user skip resuming for one session.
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

@test "dr-go: DRAUGR_AGENT_CONTINUE leaves unsupported agents alone" {
    # Start the agent with the configured arguments only.
    export DRAUGR_AGENT=devin DR_MOCK_AGENT=devin
    export DRAUGR_AGENT_CONTINUE=true DRAUGR_AGENT_ARGS="--flag-of-its-own"
    go_pty
    [[ "$(decode_rc)" == *"devin --flag-of-its-own"* ]]
    [[ "$(decode_rc)" != *"--continue"* ]] || return 1
}

@test "dr-go: rejects a non-boolean DRAUGR_AGENT_CONTINUE" {
    # Stop before creating a mound and report the invalid value.
    # Users can enter --continue by mistake.
    export DRAUGR_AGENT_CONTINUE=--continue
    DR_MOCK_STATE=absent run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_AGENT_CONTINUE is '--continue'"* ]]
    [[ "$output" == *"Set DRAUGR_AGENT_CONTINUE=true to resume or false to start a new session."* ]]
    [ -z "$(calls create)" ]
}

# --- dr-shell ----------------------------------------------------------------

@test "dr-shell: opens an SSH terminal in the clone" {
    DR_MOCK_STATE=running dr_pty "dr-shell" >/dev/null 2>&1 || true
    [[ "$(calls ssh)" == "ssh -t "* ]]
    [[ "$(calls ssh)" == *"cd /c/"* ]]
    [[ "$(calls ssh)" == *"exec bash -i"* ]]
}

@test "dr-shell: runs a single command without a terminal so pipes work" {
    DR_MOCK_STATE=running run dr-shell -- ls -la
    [[ "$(calls ssh)" != "ssh -t "* ]]
    [[ "$(calls ssh)" == *"ls -la"* ]]
}

@test "dr-shell: quotes a remote argument that contains a space" {
    DR_MOCK_STATE=running run dr-shell -- grep "two words" file
    [[ "$(calls ssh)" == *'grep two\ words file'* ]]
}

@test "dr-shell --root: uses sudo after signing in as the agent" {
    # sbx has -u root. SSH signs in as the agent, which can run
    # sudo without a password in sbx 0.37.1.
    DR_MOCK_STATE=running run dr-shell --root -- id
    [[ "$(calls ssh)" == *"sudo id"* ]]
}

@test "dr-shell --root: interactive keeps the working directory" {
    # Use sudo -s to stay in the clone. A login shell would start
    # in /root.
    DR_MOCK_STATE=running dr_pty "dr-shell --root" >/dev/null 2>&1 || true
    [[ "$(calls ssh)" == *"exec sudo -s"* ]]
    [[ "$(calls ssh)" != *"sudo -i"* ]]
}

@test "dr-shell: DRAUGR_ATTACH=sbx uses sbx exec" {
    export DRAUGR_ATTACH=sbx
    DR_MOCK_STATE=running run dr-shell -- ls
    [[ "$(calls exec)" == *"$SANDBOX ls"* ]]
    [ -z "$(calls ssh)" ]
}

@test "dr-shell: stops before attaching to a missing mound" {
    DR_MOCK_STATE=absent run dr-shell -- ls
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not exist"* ]]
    [ -z "$(calls ssh)" ]
}


# --- the program, not the Draugr name ---------------------------------------
#
# The same shape as the codex case above, one level deeper: that one attached
# to a mound holding the wrong agent, this one attaches to the right mound and
# runs a name that is not installed in it. hermes-local is the Draugr name and
# hermes is the program, so a session used to end at once with
# "bash: hermes-local: command not found".

# This agent has no cloud credential, so dr-go refuses to launch it without a
# model. Give these tests one, with a stand-in curl that reports a healthy
# endpoint, rather than a mound that could reach nothing.
# hermes-local is the only agent whose kit is a directory in the repo's own
# share/, so it is the only one in this suite that converts a kit path. The
# CI fixture copies the repo outside /mnt/<drive>, where the conversion can
# only go through \\wsl.localhost, so supply a distribution name the way
# mound.bats and kits.bats do for the generated kit.
hermes_agent_env() {
    export WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-Ubuntu}"
    export DRAUGR_AGENT=hermes-local DR_MOCK_AGENT=hermes-agent
}

hermes_model_env() {
    export DRAUGR_MODEL=qwen3.8:27b
    export DRAUGR_MODEL_URL=http://127.0.0.1:11435/v1
    export DR_MOCK_CURL=200
}

@test "dr-go: starts the agent's program, not its Draugr name" {
    hermes_agent_env
    hermes_model_env
    go_pty
    [ -n "$(calls ssh)" ]
    # Anchor on the line that runs it, not anywhere in the file: the rcfile
    # names hermes-local in other places, such as the persona path.
    [[ "$(decode_rc)" == *'_dr_pc; hermes '* ]]
    [[ "$(decode_rc)" != *'_dr_pc; hermes-local'* ]]
}

# --- an agent that cannot work without a model -------------------------------
#
# dr-doctor was the only place that noticed. The agent then started, read
# whatever endpoint its own settings file still held, and either failed on the
# first prompt or reached an address configured for something else.

@test "dr-go: refuses an agent that needs a model when none is set" {
    hermes_agent_env
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs DRAUGR_MODEL"* ]]
    # Nothing was attached, so no session ran against a stale endpoint.
    [ -z "$(calls ssh)" ]
}

@test "dr-go: an agent with a credential still runs without a model" {
    # The control. Claude reads its own credential, so a missing model is
    # not a reason to stop it.
    export DRAUGR_AGENT=claude DR_MOCK_AGENT=claude
    go_pty
    [ -n "$(calls ssh)" ]
}

@test "dr-go: an agent whose program carries its own name is unchanged" {
    export DRAUGR_AGENT=codex DR_MOCK_AGENT=codex
    go_pty
    [[ "$(decode_rc)" == *'_dr_pc; codex'* ]]
}
