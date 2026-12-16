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
# lib/common.sh holds Draugr's definition. share/ollama-proxy/ollama-proxy
# holds the other, because it is a standalone script that must bind the right
# port without finding a Draugr installation first. A comment on each side
# says so, and this test is the mechanism that keeps the two equal; a comment
# alone is a remembered rule.
@test "the model port: Draugr and the standalone proxy agree" {
    local draugr proxy
    draugr=$(sed -n 's/^[[:space:]]*DRAUGR_MODEL_URL=\([0-9][0-9]*\)$/\1/p' \
        "$DR_ROOT/lib/common.sh")
    proxy=$(sed -n 's/^PORT=${OLLAMA_PROXY_PORT:-\([0-9][0-9]*\)}$/\1/p' \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy")

    # Both must be found. An empty match on either side would make the
    # comparison pass while the defaults disagreed.
    [ -n "$draugr" ]
    [ -n "$proxy" ]
    [ "$draugr" = "$proxy" ]

    # Each side records why the copy exists, so neither is deleted as a
    # duplicate by somebody who finds only one of them.
    grep -qF 'share/ollama-proxy/ollama-proxy holds the ONE other copy' \
        "$DR_ROOT/lib/common.sh"
    grep -qF "must equal Draugr's DRAUGR_MODEL_URL default" \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy"
}

# 11434 is Ollama's own default, not a Draugr constant. It stays a literal
# and is not covered by the check above.
@test "the model port: the upstream stays Ollama's own default" {
    grep -qF 'UPSTREAM=${OLLAMA_PROXY_UPSTREAM:-127.0.0.1:11434}' \
        "$DR_ROOT/share/ollama-proxy/ollama-proxy"
}
