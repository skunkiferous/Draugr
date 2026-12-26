#!/usr/bin/env bats
# Test agent sessions that use a model endpoint the operator configures.
# The checks reject unusable endpoints and agent modules that cannot use them.
load helper

setup() {
    dr_test_setup
    dr_load_common
    DRAUGR_AGENT=claude
    dr_agent_load
    DRAUGR_MODEL=
    DRAUGR_MODEL_URL=11435
    DRAUGR_MODEL_FAST=
    DRAUGR_WSL_REACH=
}

teardown() { dr_test_teardown; }

# --- port or URL ------------------------------------------------------------

@test "dr_model_is_port: accepts a port number" {
    run dr_model_is_port 11435
    [ "$status" -eq 0 ]
}

@test "dr_model_is_port: rejects a URL" {
    run dr_model_is_port "https://llm.corp.example"
    [ "$status" -eq 1 ]
}

@test "dr_model_is_port: rejects an empty value" {
    run dr_model_is_port ""
    [ "$status" -eq 1 ]
}

@test "dr_model_is_port: rejects host:port" {
    # localhost refers to the mound inside a session. A bare port instead
    # selects the host address.
    run dr_model_is_port "localhost:11435"
    [ "$status" -eq 1 ]
}

# --- the address the mound actually dials -----------------------------------

@test "dr_model_url: uses the host address for a port number" {
    DRAUGR_MODEL_URL=11435
    run dr_model_url
    [ "$status" -eq 0 ]
    [ "$output" = "http://172.19.192.26:11435" ]
}

@test "dr_model_url: returns a URL as given" {
    DRAUGR_MODEL_URL="https://llm.corp.example/v1"
    run dr_model_url
    [ "$status" -eq 0 ]
    [ "$output" = "https://llm.corp.example/v1" ]
}

@test "dr_model_url: fails if it cannot resolve the host address" {
    # Fail here instead of passing an invalid URL such as "http://:11435".
    export DR_MOCK_HOST_IP=
    DRAUGR_MODEL_URL=11435
    run dr_model_url
    [ "$status" -eq 1 ]
}

# --- what is refused --------------------------------------------------------

@test "dr_model_check: silent when DRAUGR_MODEL is unset" {
    DRAUGR_MODEL=
    run dr_model_check
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_model_check: a bare port in DRAUGR_WSL_REACH is allowed" {
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    DRAUGR_WSL_REACH="11435"
    run dr_model_check
    [ "$status" -eq 0 ]
}

@test "dr_model_check: rejects a port without a reach rule" {
    # Without a rule, the sandbox drops the connection. Report the missing
    # rule before the agent waits for an answer.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    DRAUGR_WSL_REACH=
    run dr_model_check
    [ "$status" -ne 0 ]
    [[ "$output" == *"The mound has no rule to reach DRAUGR_MODEL_URL"* ]]
}

# Allow either reach setting. The shipped Ollama proxy runs in WSL.
# A model server can also run on Windows.
@test "dr_model_check: accepts a port in DRAUGR_WIN_REACH" {
    DRAUGR_MODEL=qwen3:8b
    DRAUGR_MODEL_URL=11435
    DRAUGR_WSL_REACH=
    DRAUGR_WIN_REACH=11435
    run dr_model_check
    [ "$status" -eq 0 ]
}

@test "dr_model_check: the refusal names the line that fixes it" {
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    DRAUGR_WSL_REACH=
    run dr_model_check
    [[ "$output" == *'DRAUGR_WSL_REACH="11435"'* ]]
}

@test "dr_model_check: a rule for another port does not allow this port" {
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    DRAUGR_WSL_REACH="11434 8080"
    run dr_model_check
    [ "$status" -ne 0 ]
    # Read the message because a crash can return the same status.
    [[ "$output" == *"The mound has no rule to reach DRAUGR_MODEL_URL"* ]]
}

@test "dr_model_check: a URL needs no DRAUGR_WSL_REACH at all" {
    # The normal network policy controls access to this endpoint.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL="https://llm.corp.example"
    DRAUGR_WSL_REACH=
    run dr_model_check
    [ "$status" -eq 0 ]
}

@test "dr_model_check: rejects an agent without model configuration support" {
    # An agent that ignores DRAUGR_MODEL can keep sending requests to its provider.
    DRAUGR_AGENT=nosuchagent
    dr_agent_load
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL="https://llm.corp.example"
    run dr_model_check
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot send nosuchagent to a different endpoint"* ]]
}

# --- what the agent module contributes --------------------------------------

@test "claude: configures a local model for all three tiers" {
    # Claude Code selects a tier for each call. Without a local mapping, it can
    # send a model name that the endpoint rejects with "model not found".
    run dr_agent_model_env "http://host:11435" "qwen3.8:27b" "qwen3:8b"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ANTHROPIC_DEFAULT_OPUS_MODEL=qwen3.8:27b"* ]]
    [[ "$output" == *"ANTHROPIC_DEFAULT_SONNET_MODEL=qwen3.8:27b"* ]]
    [[ "$output" == *"ANTHROPIC_DEFAULT_HAIKU_MODEL=qwen3:8b"* ]]
}

@test "claude: sets the base URL and a placeholder token" {
    # Without a token, Claude Code sends no request, even to an endpoint that
    # ignores it. A real token must not go to a local port.
    run dr_agent_model_env "http://host:11435" "qwen3.8:27b" ""
    [[ "$output" == *"ANTHROPIC_BASE_URL=http://host:11435"* ]]
    [[ "$output" == *"ANTHROPIC_AUTH_TOKEN="* ]]
}

@test "claude: an empty fast model falls back to the main one" {
    run dr_agent_model_env "http://host:11435" "qwen3.8:27b" ""
    [[ "$output" == *"ANTHROPIC_DEFAULT_HAIKU_MODEL=qwen3.8:27b"* ]]
}

@test "claude: omits the Anthropic secret for a local model" {
    # dr-doctor must ask for credentials only for services the session uses.
    DRAUGR_MODEL="qwen3.8:27b"
    run dr_agent_secret
    [ "$status" -ne 0 ]
}

@test "claude: names the Anthropic secret when no local model is set" {
    DRAUGR_MODEL=
    run dr_agent_secret
    [ "$status" -eq 0 ]
    [ "$output" = "anthropic" ]
}

@test "an agent without local model support reports that limit" {
    DRAUGR_AGENT=nosuchagent
    dr_agent_load
    run dr_agent_model_supported
    [ "$status" -eq 1 ]
    run dr_agent_model_env "http://host:11435" m f
    [ "$status" -eq 1 ]
}

# --- reaching the agent, which is the whole point ---------------------------

@test "dr_attach_rc: exports the model variables when one is configured" {
    # Set the variables in the startup file. The SSH proxy ignores AcceptEnv,
    # and Draugr records the kit before it knows the address.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"export ANTHROPIC_BASE_URL=http://172.19.192.26:11435"* ]]
    [[ "$output" == *"export ANTHROPIC_DEFAULT_SONNET_MODEL="* ]]
}

@test "dr_attach_rc: says nothing about models when none is configured" {
    DRAUGR_MODEL=
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" != *"ANTHROPIC"* ]]
}

@test "dr_attach_rc: still starts the agent from PROMPT_COMMAND" {
    # Keep agent startup in PROMPT_COMMAND so that the shell can suspend
    # and resume the agent.
    DRAUGR_MODEL="qwen3.8:27b"
    DRAUGR_MODEL_URL=11435
    run dr_attach_rc claude
    [[ "$output" == *"PROMPT_COMMAND="* ]]
    [[ "$output" == *"148"* ]]
}

@test "dr_attach_rc: a model name with shell metacharacters is quoted" {
    # Quote variables that a shell will read. A model name can contain shell
    # metacharacters.
    DRAUGR_MODEL='we;ird $name'
    DRAUGR_MODEL_URL=11435
    run dr_attach_rc claude
    [ "$status" -eq 0 ]
    [[ "$output" != *"export ANTHROPIC_DEFAULT_OPUS_MODEL=we;ird"* ]]
}

# --- Probe the endpoint -----------------------------------------------------
# The probe catches a missing server before the agent attaches. Without it,
# a prompt can fail with `500 dial tcp ...: connectex: No connection could be
# made`.
# Run the probe in this shell so that `command -v` finds the curl function.
fake_curl() {
    eval "curl() {
        case \"\$*\" in
            *healthz*)     printf '%s' '$1' ;;
            *api/version*) printf '%s' '$2' ;;
            *)             printf '000' ;;
        esac
    }"
}

@test "dr_model_probe: the proxy, with a model server behind it" {
    fake_curl 200 200
    [ "$(dr_model_probe http://x)" = proxy ]
}

@test "dr_model_probe: the proxy answers while the model server is down" {
    # Distinguish a missing proxy from a missing model server.
    fake_curl 200 000
    [ "$(dr_model_probe http://x)" = stalled ]
}

@test "dr_model_probe: a model server with no proxy in front" {
    fake_curl 404 200
    [ "$(dr_model_probe http://x)" = bare ]
}

@test "dr_model_probe: accepts a company endpoint that answers" {
    # A company endpoint can work without /healthz or /api/version.
    fake_curl 404 404
    [ "$(dr_model_probe http://x)" = alive ]
}

@test "dr_model_probe: nothing listening at all" {
    fake_curl 000 000
    [ "$(dr_model_probe http://x)" = dead ]
}

@test "dr_model_probe: reports when curl is missing" {
    # Use a subshell without PATH to hide curl. A missing tool leaves the
    # server status unknown.
    out=$( PATH=""; dr_model_probe http://x )
    [ "$out" = unknown ]
}

# --- Requests through a proxy -----------------------------------------------
# Pass --noproxy when the user gives a bare port. These tests read the curl
# arguments to tell a direct request from a request through a proxy.
@test "dr_model_probe: the refusal of a proxy is not a live endpoint" {
    # In a mound test, the sbx gateway returned
    #   403 Blocked by network policy: domain <host>:<port>
    # for an address with no listener. An HTTP response from the proxy
    # cannot prove that the server is running.
    DRAUGR_MODEL_URL=11435
    curl() {
        case "$*" in
            *--noproxy*) printf '000' ;;   # direct: nothing is on that port
            *)           printf '403' ;;   # proxied: the deny page of the gateway
        esac
    }
    [ "$(dr_model_probe http://x)" = dead ]
}

@test "dr_model_probe: a bare port does not ask the proxy" {
    # A bare port selects the host. Connect to it directly.
    DRAUGR_MODEL_URL=11435
    curl() { printf '%s\n' "$*" >> "$DR_TMP/curlargv"; printf '000'; }
    : > "$DR_TMP/curlargv"
    dr_model_probe http://x > /dev/null
    grep -q -- '--noproxy' "$DR_TMP/curlargv"
}

@test "dr_model_probe: a full URL still goes through the proxy" {
    # A company endpoint can require the proxy. Use the normal route for a URL.
    DRAUGR_MODEL_URL="https://llm.corp.example"
    curl() { printf '%s\n' "$*" >> "$DR_TMP/curlargv"; printf '000'; }
    : > "$DR_TMP/curlargv"
    dr_model_probe https://llm.corp.example > /dev/null
    # Use `run` to capture the status. `set -e` ignores a failed command after
    # `!` in the middle of a test. See tests/lint-inverted.sh.
    run grep -q -- '--noproxy' "$DR_TMP/curlargv"
    [ "$status" -ne 0 ]
}

# --- Reject a session when the server is down ------------------------------------------------

@test "dr-go: refuses to attach when nothing is answering" {
    # Use port 1 for a real connection that fails.
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root
    export DRAUGR_MODEL="qwen3.8:27b" DRAUGR_MODEL_URL=1 DRAUGR_WSL_REACH=1

    run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"nothing answers"* ]]
    # Report the endpoint failure before the terminal check.
    [[ "$output" != *"needs a terminal"* ]]
}

@test "dr-go: without a model configured, nothing is probed" {
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root
    export DRAUGR_MODEL=

    run dr-go
    [[ "$output" != *"nothing is answering"* ]]
    [[ "$output" == *"needs a terminal"* ]]
}

# --- the model port has two copies, on purpose ------------------------------
#
# The proxy can run without Draugr. Compare the two defaults so a change to
# one cannot leave the other behind.
@test "the model port: Draugr and the standalone proxy agree" {
    local draugr proxy
    draugr=$(sed -n 's/^[[:space:]]*DRAUGR_MODEL_URL=\([0-9][0-9]*\)$/\1/p' \
        "$DR_ROOT/lib/common.sh")
    proxy=$(sed -n 's/^PORT=${OLLAMA_PROXY_PORT:-\([0-9][0-9]*\)}$/\1/p' \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy")

    # Two empty matches can pass the equality test.
    [ -n "$draugr" ]
    [ -n "$proxy" ]
    [ "$draugr" = "$proxy" ]

    # Each comment points to the other definition.
    grep -qF 'OLLAMA_PROXY_PORT in share/ollama-proxy/ollama-proxy' \
        "$DR_ROOT/lib/common.sh"
    grep -qF "also update DRAUGR_MODEL_URL in lib/common.sh" \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy"
}

# 11434 is Ollama's own default, not a Draugr constant. It stays a literal
# and is not covered by the check above.
@test "the model port: the upstream stays Ollama's own default" {
    grep -qF 'UPSTREAM=${OLLAMA_PROXY_UPSTREAM:-127.0.0.1:11434}' \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy"
}

# --- advice about the proxy hook ---------------------------------------------
#
# A mound that uses a local model is useless until the proxy runs, and
# nobody should start it by hand after each reboot. These tests are about
# SILENCE as much as about the message: the advice appears on every command
# while it applies, so a case that should be quiet and is not would be worse
# than no advice at all.
#
# Three conditions, each tested alone. One assertion on the positive case
# would pass even if the function ignored two of them.

@test "model advice: it names the fix when the endpoint is down and no hook runs" {
    DRAUGR_MODEL=somemodel
    # A port nothing listens on, so the probe reports dead without waiting
    # for a timeout.
    DRAUGR_MODEL_URL=59997
    run dr_model_hook_advice "$DR_TMP/repo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no post-up hook"* ]]
    # Both ways out: once by hand, and once for good.
    [[ "$output" == *"ollama-proxy start"* ]]
    [[ "$output" == *"dr-init --model-hook"* ]]
}

@test "model advice: it is silent once a hook is installed" {
    DRAUGR_MODEL=somemodel
    DRAUGR_MODEL_URL=59997
    mkdir -p "$DRAUGR_CONFIG_HOME/hooks"
    printf '#!/bin/sh\nexit 0\n' > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    chmod +x "$DRAUGR_CONFIG_HOME/hooks/post-up"

    run dr_model_hook_advice "$DR_TMP/repo"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "model advice: it is silent when the endpoint answers" {
    DRAUGR_MODEL=somemodel
    DRAUGR_MODEL_URL=59997
    # Pass the state, which is what dr-status does rather than probe twice.
    local s
    for s in proxy alive bare stalled unknown; do
        run dr_model_hook_advice "$DR_TMP/repo" "$s"
        [ "$status" -ne 0 ] || { printf 'advised for state %s\n' "$s" >&2; return 1; }
        [ -z "$output" ]
    done
}

@test "model advice: it is silent for a project that uses no local model" {
    DRAUGR_MODEL=
    DRAUGR_MODEL_URL=59997
    run dr_model_hook_advice "$DR_TMP/repo" dead
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "dr-init --model-hook: installs the shipped hook and refuses to clobber" {
    run dr-init --model-hook
    [ "$status" -eq 0 ]
    [ -x "$DRAUGR_CONFIG_HOME/hooks/post-up" ]
    # The shipped file, not something invented here.
    run diff "$DR_ROOT/share/ollama-proxy/post-up.hook" \
        "$DRAUGR_CONFIG_HOME/hooks/post-up"
    [ "$status" -eq 0 ]

    # A second run must not overwrite a hook the user may have edited or
    # written themselves.
    printf '#!/bin/sh\necho mine\n' > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    run dr-init --model-hook
    [ "$status" -ne 0 ]
    [[ "$output" == *"already installed"* ]]
    run cat "$DRAUGR_CONFIG_HOME/hooks/post-up"
    [[ "$output" == *mine* ]]

    # --force is the way through, and it is named in the refusal.
    run dr-init --model-hook --force
    [ "$status" -eq 0 ]
    run cat "$DRAUGR_CONFIG_HOME/hooks/post-up"
    [[ "$output" != *mine* ]]
}

@test "dr-init --model-hook: it touches no project" {
    # It is set-up for this machine, not for a repository, so it must work
    # outside one and write nothing into the working directory.
    mkdir -p "$DR_TMP/notarepo"
    cd "$DR_TMP/notarepo"
    run dr-init --model-hook
    [ "$status" -eq 0 ]
    [ ! -e "$DR_TMP/notarepo/.draugr.conf" ]
    [ ! -e "$DR_TMP/notarepo/.draugr" ]
}


# --- dr-init offers the hook ------------------------------------------------
#
# The offer reads the agent's module, and dr-init applies --agent AFTER the
# module is loaded from the configuration. Without a reload it asks the wrong
# module: claude.sh reports an anthropic secret, which suppresses the offer.
# That shipped once, so the reload has a test of its own.
#
# These need a repository under /mnt/<drive>, which the suite's own setup does
# not build, so each one makes its own and changes into it. The cd has to be
# in the test body: dr_make_win_repo runs in a command substitution, and a cd
# inside that subshell would be lost.

@test "dr-init offer: --agent hermes-local reaches the agent's own module" {
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    run dr-init --agent hermes-local
    [ "$status" -eq 0 ]
    [[ "$output" == *"runs on a model on this machine"* ]]
    [[ "$output" == *"dr-init --model-hook"* ]]
}

@test "dr-init offer: it is silent for an agent with a vendor behind it" {
    # Claude Code signs in to Anthropic, so there is no local proxy to start
    # and the offer would be noise in every project on the machine.
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    run dr-init --agent claude
    [ "$status" -eq 0 ]
    [[ "$output" != *"runs on a model on this machine"* ]]
}

@test "dr-init offer: it is silent once the hook is installed" {
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    mkdir -p "$DRAUGR_CONFIG_HOME/hooks"
    printf '#!/bin/sh\nexit 0\n' > "$DRAUGR_CONFIG_HOME/hooks/post-up"
    chmod +x "$DRAUGR_CONFIG_HOME/hooks/post-up"
    run dr-init --agent hermes-local
    [ "$status" -eq 0 ]
    [[ "$output" != *"dr-init --model-hook"* ]]
}

@test "dr-init: a misspelled --agent is refused before anything is written" {
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    run dr-init --agent hermer-local
    [ "$status" -ne 0 ]
    [[ "$output" == *"Did you mean: hermes-local"* ]]
    # dr_context_create can create a repository, so the check runs first.
    [ ! -e "$REPO/.draugr.conf" ]
    [ ! -e "$REPO/.draugr" ]
}

@test "dr-init: a misspelled --agent creates no repository" {
    # This is the test for WHERE the check sits. dr_context_create turns a
    # plain directory into a git repository when DRAUGR_ON_MISSING_REPO says
    # to, so a name that cannot run has to be refused before that runs. In a
    # directory that is already a repository the position is invisible, which
    # is why this one deliberately starts without one.
    local root dir
    root=$(dr_win_root) || skip "no writable path under /mnt/<drive> on this machine"
    dir="$root/draugr-test.${DR_TMP##*/}/fresh"
    mkdir -p "$dir"
    cd "$dir" || return 1
    printf 'hello\n' > README.md

    DRAUGR_ON_MISSING_REPO=create-add-all run dr-init --agent hermer-local
    [ "$status" -ne 0 ]
    [[ "$output" == *"Did you mean: hermes-local"* ]]
    [ ! -e "$dir/.git" ]
}
