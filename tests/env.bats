#!/usr/bin/env bats
# Test DRAUGR_ENV parsing, validation, and export into an agent session.
# Test that an invalid entry prevents Draugr from exporting a partial set.

load helper

setup() {
    dr_test_setup
    dr_load_common
    DRAUGR_AGENT=claude
    dr_agent_load
    DRAUGR_ENV=
    DRAUGR_MODEL=
    DRAUGR_MODEL_URL=11435
    DRAUGR_MODEL_FAST=
}

teardown() { dr_test_teardown; }

# --- parsing ------------------------------------------------------------------

@test "dr_env_pairs: an empty setting returns success without output" {
    DRAUGR_ENV=
    run dr_env_pairs
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_env_pairs: one pair" {
    DRAUGR_ENV="FOO=bar"
    run dr_env_pairs
    [ "$status" -eq 0 ]
    [ "$output" = "FOO=bar" ]
}

@test "dr_env_pairs: several, in the order written" {
    # The order is important on the far side. If two entries name one variable,
    # the last wins, as in the rest of the configuration cascade.
    DRAUGR_ENV="A=1 B=2 C=3"
    run dr_env_pairs
    [ "${lines[0]}" = "A=1" ]
    [ "${lines[1]}" = "B=2" ]
    [ "${lines[2]}" = "C=3" ]
}

@test "dr_env_pairs: accepts an empty value and a value containing =" {
    DRAUGR_ENV="URL=http://x/?a=b EMPTY="
    run dr_env_pairs
    [ "${lines[0]}" = "URL=http://x/?a=b" ]
    [ "${lines[1]}" = "EMPTY=" ]
}

@test "dr_env_pairs: a glob in a value is not expanded" {
    # read -ra, not an unquoted expansion. See the trap documented at
    # dr_kit_refs, where * becomes a list of the current directory.
    DRAUGR_ENV="PATTERN=*"
    run dr_env_pairs
    [ "$output" = "PATTERN=*" ]
}

# --- what is refused ----------------------------------------------------------

@test "dr_env_pairs: an entry with no = is refused" {
    DRAUGR_ENV="NOEQUALS"
    run dr_env_pairs
    [ "$status" -ne 0 ]
    [[ "$output" == *"is not NAME=value"* ]]
}

@test "dr_env_pairs: a name that is not an identifier is refused" {
    # It cannot be exported. The rcfile then fails to source, and takes the full
    # session with it, not only this variable.
    DRAUGR_ENV="9BAD=x"
    run dr_env_pairs
    [ "$status" -ne 0 ]
    [[ "$output" == *"is not a variable name"* ]]

    DRAUGR_ENV="has-hyphen=x"
    run dr_env_pairs
    [ "$status" -ne 0 ]
}

@test "dr_env_pairs: PATH and HOME are refused" {
    # PATH REPLACES, and does not extend. Thus an absolute one drops the
    # directory of the agent binary, and the next dr-go ends in "command not
    # found".
    DRAUGR_ENV="PATH=/usr/bin"
    run dr_env_pairs
    [ "$status" -ne 0 ]
    [[ "$output" == *"must not set PATH"* ]]

    DRAUGR_ENV="HOME=/tmp"
    run dr_env_pairs
    [ "$status" -ne 0 ]
}

@test "dr_env_pairs: an invalid entry rejects the whole set" {
    # A half-applied environment is worse than none. The session starts with a
    # part of your request, and nothing tells you which part.
    DRAUGR_ENV="GOOD=1 NOEQUALS GOOD2=2"
    run dr_env_pairs
    [ "$status" -ne 0 ]
}

# --- reaching the agent -------------------------------------------------------

@test "dr_attach_rc: exports what DRAUGR_ENV asks for" {
    DRAUGR_ENV="CLAUDE_CODE_DISABLE_1M_CONTEXT=1"
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"export CLAUDE_CODE_DISABLE_1M_CONTEXT=1"* ]]
}

@test "dr_attach_rc: says nothing when DRAUGR_ENV is empty" {
    DRAUGR_ENV=
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" != *"export "* ]]
}

@test "dr_attach_rc: preserves a value with shell metacharacters" {
    # Quoted with %q here, and read back by a bash there. Without quotes, the
    # semicolon ends the export, and runs the rest as a command.
    DRAUGR_ENV='X=a;rm_-rf_/'
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" != *"export X=a;rm"* ]]
    [[ "$output" == *'export X=a\;rm_-rf_/'* ]]
}

@test "dr_attach_rc: DRAUGR_ENV comes after the model variables" {
    # The explicit user value overrides the model default.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_ENV="ZZZ=1"
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    model_line=$(printf '%s\n' "$output" | grep -n "ANTHROPIC_BASE_URL" | cut -d: -f1)
    env_line=$(printf '%s\n' "$output" | grep -n "export ZZZ=" | cut -d: -f1)
    [ "$env_line" -gt "$model_line" ]
}

@test "dr_attach_rc: a collision with a model variable is reported" {
    # Report the override so the operator can tell which value applies.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_ENV="ANTHROPIC_BASE_URL=http://elsewhere:1234"
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_ENV overrides the ANTHROPIC_BASE_URL value from DRAUGR_MODEL."* ]]
    [[ "$output" == *"export ANTHROPIC_BASE_URL=http://elsewhere:1234"* ]]
}

@test "dr_attach_rc: a malformed DRAUGR_ENV writes no rcfile at all" {
    # Also not the entries before the bad one. A half-applied environment is
    # worse than none, because nothing on the screen says which half arrived.
    DRAUGR_ENV="GOOD=1 NOEQUALS"
    run dr_attach_rc claude
    [ "$status" -ne 0 ]
    [[ "$output" != *"export GOOD=1"* ]]
}

@test "dr_attach_rc: still starts the agent from PROMPT_COMMAND" {
    # The exports must not disturb the job-control setup below them.
    DRAUGR_ENV="FOO=bar"
    run dr_attach_rc claude
    [[ "$output" == *"PROMPT_COMMAND="* ]]
    [[ "$output" == *"148"* ]]
}

# --- what the agent module adds ----------------------------------------------

@test "dr_attach_rc: a codex session does not see the clipboard bridge of sbx" {
    # sbx drops what Codex copies into the bridge, and Codex still reports a
    # copy. With no socket, Codex falls back to OSC 52, which reaches the host.
    DRAUGR_AGENT=codex
    dr_agent_load
    run dr_attach_rc codex
    [ "$status" -eq 0 ]
    [[ "$output" == *"export WAYLAND_DISPLAY=none"* ]]
}

@test "dr_attach_rc: the module variables come first, so the others can replace them" {
    # The general setup of the agent, then the model, then the user. A stand-in
    # module, because no real module and no model share a name today.
    dr_agent_session_env() { printf 'MODULE_VAR=1\n'; }
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_ENV="ZZZ=1"
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    agent_line=$(printf '%s\n' "$output" | grep -n "export MODULE_VAR=" | cut -d: -f1)
    model_line=$(printf '%s\n' "$output" | grep -n "ANTHROPIC_BASE_URL" | cut -d: -f1)
    env_line=$(printf '%s\n' "$output" | grep -n "export ZZZ=" | cut -d: -f1)
    [ "$agent_line" -lt "$model_line" ]
    [ "$model_line" -lt "$env_line" ]
}

@test "dr_attach_rc: DRAUGR_ENV can put the bridge back, and says so" {
    # For a host that turned clipboard.textCopy on. The value of the user wins,
    # but two values and a hidden winner can cost an afternoon.
    DRAUGR_AGENT=codex
    dr_agent_load
    DRAUGR_ENV="WAYLAND_DISPLAY=wayland-0"
    run dr_attach_rc codex
    [ "$status" -eq 0 ]
    [[ "$output" == *"value that Draugr sets for Codex."* ]]
    last=$(printf '%s\n' "$output" | grep "export WAYLAND_DISPLAY=" | tail -1)
    [ "$last" = "export WAYLAND_DISPLAY=wayland-0" ]
}

@test "dr_attach_rc: a module that fails writes no rcfile at all" {
    # An error during setup must stop Draugr from writing a partial startup file.
    dr_agent_session_env() { return 1; }
    run dr_attach_rc claude
    [ "$status" -ne 0 ]
    [[ "$output" != *"bashrc"* ]]
    [[ "$output" != *"PROMPT_COMMAND"* ]]
}
