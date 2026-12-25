#!/usr/bin/env bats
# Test which agent module Draugr loads and the functions each module provides.
#
# If a module omits a function defined by lib/agents/default.sh, Bash can
# keep the version from the previous module. Then dr-mem can use the Claude
# Code layout for a Codex mound. Test each module in its own shell.

load helper

setup() {
    dr_test_setup
    dr_load_common
}

teardown() { dr_test_teardown; }

# The interface, read from default.sh, not listed here. Thus a new function in
# the spec is automatically required of each module. Matches "name() {" at the
# start of a line, because all of them use that form.
interface() {
    sed -n 's/^\(dr_agent_[a-z_]*\)() *{.*/\1/p' "$DR_ROOT/lib/agents/default.sh" | sort -u
}

modules() {
    find "$DR_ROOT/lib/agents" -name '*.sh' -type f | sort
}

@test "agents: every module defines every function in the interface" {
    local missing=() module name fn
    for module in $(modules); do
        name=$(basename "$module" .sh)
        for fn in $(interface); do
            # One subshell for each module. In one shell, an earlier module can
            # fill the gap of a later one. That is the exact bug.
            if ! ( . "$module"; declare -F "$fn" >/dev/null ); then
                missing+=("$name: $fn")
            fi
        done
    done
    if [ ${#missing[@]} -gt 0 ]; then
        printf 'agent modules missing interface functions:\n' >&2
        printf '  %s\n' "${missing[@]}" >&2
        return 1
    fi
}

@test "agents: the function search finds the module interface" {
    # A sed that silently matches nothing makes each module pass.
    [ "$(interface | wc -l)" -ge 5 ]
}

@test "agents: an agent with no module gets the default" {
    # Exported, not only a prefix on dr_agent_load. The label comes from
    # $DRAUGR_AGENT at CALL time, so the value must stay after the load. That
    # is how a real command works. The configuration cascade sets it, and all
    # later code reads it.
    export DRAUGR_AGENT=devin
    dr_agent_load
    # The answer of the default. It is the honest one for an agent with no
    # tests.
    run dr_agent_mem_supported
    [ "$status" -eq 1 ]
    run dr_agent_mem_label
    [ "$output" = devin ]
}

@test "agents: claude is the default agent, and its layout is known" {
    dr_agent_load
    run dr_agent_mem_supported
    [ "$status" -eq 0 ]
    run dr_agent_mem_label
    [ "$output" = "Claude Code" ]
}

@test "agents: loading a second module uses the second agent layout" {
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_mem_dir /mnt/c/src/myproject
    [ "$output" = "/home/agent/.claude/projects/-c-src-myproject/memory" ]

    # The case that can fail silently: no old Claude path.
    DRAUGR_AGENT=nosuchagent dr_agent_load
    run dr_agent_mem_dir /mnt/c/src/myproject
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "agents: the memory directory's parent is what dr-mem creates" {
    DRAUGR_AGENT=claude dr_agent_load
    # dr-mem gets the parent with dirname, and does not ask for it separately.
    # Thus the two cannot be different. This writes down that assumption.
    local dir
    dir=$(dr_agent_mem_dir /mnt/c/src/myproject)
    [ "$(dirname "$dir")" = "/home/agent/.claude/projects/-c-src-myproject" ]
}

# --- DRAUGR_AGENT_CONTINUE ---------------------------------------------------
#
# The key says "resume the last session". Each agent spells that differently,
# and the spelling lives in the module, not in the key.

@test "agent continue: each module returns the resume arguments for its agent" {
    dr_load_common

    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_continue_args
    [ "${lines[0]}" = --continue ]
    # Only the long form. -c means the same to Claude Code, and nothing to a
    # reader of the attach line.
    [ "${#lines[@]}" -eq 1 ]

    # Two words, and a SUBCOMMAND. bin/dr-go puts them in front for that
    # reason, so the order here is part of the answer.
    DRAUGR_AGENT=codex dr_agent_load
    run dr_agent_continue_args
    [ "${lines[0]}" = resume ]
    [ "${lines[1]}" = --last ]

    # Return no resume arguments for an unsupported agent. A guessed argument
    # can become the first prompt or an invalid flag.
    DRAUGR_AGENT=devin dr_agent_load
    run dr_agent_continue_args
    [ -z "$output" ]
}

@test "agent continue: accepts a boolean and rejects a resume flag" {
    dr_load_common
    DRAUGR_AGENT_CONTINUE=true dr_agent_continue_valid
    DRAUGR_AGENT_CONTINUE=on dr_agent_continue_valid
    DRAUGR_AGENT_CONTINUE= dr_agent_continue_valid
    DRAUGR_AGENT_CONTINUE=false dr_agent_continue_valid

    # The mistake that this check exists for. dr_is_true reads it as "no", so
    # without the check the key names the thing you want and does nothing.
    ! DRAUGR_AGENT_CONTINUE=--continue dr_agent_continue_valid || return 1
}

@test "agents: dr_agent_known lists the modules and leaves out the default" {
    run dr_agent_known
    [[ "$output" == *claude* ]]
    [[ "$output" != *default* ]]
}

@test "agents: a module is loaded before any config is read" {
    # dr-skills and dr-setup never call dr_load_config. Thus the functions must
    # exist as soon as common.sh is sourced. dr_load_common just did that, and
    # nothing else.
    declare -F dr_agent_mem_supported >/dev/null
}

@test "agents: the config cascade decides which module, not the environment alone" {
    local repo
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr-trust --yes "$repo/.draugr.conf" >/dev/null 2>&1

    # dr_load_config sources the project configuration, then loads the module
    # again. Thus the answer must be the configured agent, not the default.
    dr_load_config "$repo"
    run dr_agent_mem_label
    [ "$output" = devin ]
}

# --- what dr-mem does with an agent it does not know -------------------------

# dr-mem goes through dr_context, which requires a repo under /mnt/<drive>.
# Thus these need a real Windows path, not the plain temp dir of dr_make_repo.
@test "dr-mem status: reports an unsupported agent" {
    local repo
    repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    export DRAUGR_AGENT=devin
    run dr-mem status
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not know where devin keeps its memory"* ]]
    # It names the agents that it knows, so that you can act on the message.
    [[ "$output" == *claude* ]]
}

@test "dr-mem check: returns success for an unsupported agent" {
    local repo
    repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    # dr-rm calls this before it destroys a mound. A failure here makes "I do
    # not know this agent" into a permanent refusal to remove its mound.
    export DRAUGR_AGENT=devin
    run dr-mem check
    [ "$status" -eq 0 ]
}

# --- signing in, which is not the same command for every agent ---------------
#
# `sbx secret set -g anthropic --oauth` is the obvious spelling, and sbx refuses
# it: "anthropic OAuth cannot be started from `sbx secret set`; sign in from
# inside the Claude sandbox". The same flag for openai is the documented example
# of sbx. Before, dr-doctor printed one fixed line for both. Thus it was wrong
# for the agent that Draugr was built for.

@test "signin: Claude Code does not recommend the flow sbx refuses" {
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_signin "$(dr_agent_secret)"
    [ "$status" -eq 0 ]
    # The refused command, in the spelling that sbx refuses.
    [[ "$output" != *"set -g anthropic --oauth"* ]]
    # What really works: sign in inside a mound.
    [[ "$output" == *"/login"* ]]
    [[ "$output" == *"dr-go"* ]]
}

@test "signin: Codex keeps the --oauth flow, which works for openai" {
    DRAUGR_AGENT=codex dr_agent_load
    run dr_agent_signin "$(dr_agent_secret)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"-g openai --oauth"* ]]
}

@test "signin: the default advice omits the OAuth flag" {
    # No --oauth for an agent with no tests. sbx supports it for some services,
    # and refuses it for others. Thus a guess brings the bug back.
    DRAUGR_AGENT=devin dr_agent_load
    run dr_agent_signin google
    [ "$status" -eq 0 ]
    [[ "$output" != *"--oauth"* ]]
    [[ "$output" == *"sbx secret set"* ]]
}

@test "signin: each module supplies advice for dr-doctor" {
    # dr-doctor reads each line with mapfile and passes it to soft().
    # Each module must give the report something to print under its heading.
    local a
    for a in claude codex devin; do
        DRAUGR_AGENT=$a dr_agent_load
        [ -n "$(dr_agent_signin somesvc)" ] || { printf 'no hint for %s\n' "$a" >&2; return 1; }
    done
}

# --- the workload reference --------------------------------------------------
#
# sbx accepts one of its own agent names OR a kit reference in the same
# position. Every built-in agent is its own reference, so the mapping is
# invisible for all of them, and that invisibility is what these test.

@test "agent workload: a built-in agent is its own reference" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        [ "$(DRAUGR_AGENT=$a dr_agent_workload_ref)" = "$a" ] || {
            printf '%s mapped to %s\n' "$a" "$(dr_agent_workload_ref)" >&2
            return 1
        }
    done
}

@test "agent workload: hermes-local names a kit, not its own name" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    local ref; ref=$(dr_agent_workload_ref)
    # Not the agent name: sbx does not know it, and passing it through
    # fails at creation with a message about an unknown agent.
    [ "$ref" != hermes-local ]
    # A reference sbx can resolve. docker.io is in kit.allowedSources, so
    # no setting has to change for this to load.
    [[ "$ref" == docker.io/* ]]
}

@test "agent workload: hermes-local is in the list of agents" {
    # Without this, dr-config rejects the name and the agent cannot be
    # selected at all, whatever the module says.
    printf '%s\n' "${DR_AGENTS[@]}" | grep -qx hermes-local
}

# --- the agent's own kit -----------------------------------------------------

@test "agent kit: only an agent that needs one names a kit" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        # Return 1, not an empty line. dr_kit_refs appends what it is given,
        # so an empty line would become an empty --kit argument.
        run dr_agent_kit_ref
        [ "$status" -eq 1 ]
        [ -z "$output" ]
    done

    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_kit_ref
    [ "$status" -eq 0 ]
    [ -d "$output" ]
    [ -f "$output/spec.yaml" ]
}

@test "agent kit: the hermes-local kit closes the cloud model endpoints" {
    # The workload this agent uses allows sixteen hosts and declares
    # credentials for four vendors. A mixin cannot remove those rules, so it
    # denies the model endpoints instead: deny wins over allow in v3, and a
    # key that cannot reach its host cannot be used. An edit that drops one
    # of these fails here.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml" host
    [ -f "$spec" ]
    for host in api.anthropic.com platform.claude.com api.openai.com \
                openrouter.ai api.githubcopilot.com copilot.github.com; do
        grep -qE "^[[:space:]]*-[[:space:]]+\"?$host\"?[[:space:]]*$" "$spec" || {
            printf 'the kit does not deny %s\n' "$host" >&2
            return 1
        }
    done
}

@test "agent kit: the hermes-local kit holds nothing but the deny rules" {
    # It used to write the endpoint into config.yaml from a startup command.
    # That ran with the address the mound was BUILT with, which goes stale
    # when WSL restarts, so the writing moved to the attach file. A kit that
    # writes it again would reintroduce the stale address.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*(lifecycle@1|hermes config set)' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit configures the agent again:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit declares no credential of its own" {
    # Nothing here reaches a vendor, so there is no key to hold. Adding one
    # would give the sbx proxy something to inject.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*credential@1' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit declares a credential:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit adds no allow rule" {
    # The model endpoint's allow belongs in DRAUGR_WSL_REACH, next to every
    # other rule the project has, where dr-policy shows it. An allow hidden
    # in the kit would be the one rule dr-policy could not explain.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*allow' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit adds an allow rule:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit leaves the code hosts open" {
    # They are in the machine-wide sbx defaults, they are not model
    # endpoints, and denying them would break git inside the mound.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml" host
    for host in github.com api.github.com raw.githubusercontent.com; do
        grep -qE "^[[:space:]]*-[[:space:]]+\"?$host\"?[[:space:]]*$" "$spec" && {
            printf 'the kit denies %s, which would break git\n' "$host" >&2
            return 1
        }
    done
    return 0
}

# --- preparing the agent inside the mound ------------------------------------
#
# Hermes reads its endpoint only from a configuration file: no flag carries
# it and the documented environment variable is not implemented. The file has
# to be written at ATTACH, because a bare DRAUGR_MODEL_URL resolves to this
# machine's current address and WSL gets a new one when it restarts.

@test "model setup: no agent prepares anything in the mound by default" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        run dr_agent_model_setup http://example.test:11435 somemodel
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
}

@test "model setup: hermes-local writes the endpoint it is given" {
    DRAUGR_AGENT=hermes-local
    dr_agent_load

    DRAUGR_MODEL_CTX=131072 run dr_agent_model_setup http://example.test:11435 somemodel
    [ "$status" -eq 0 ]
    # A shell line for the attach file, not a KEY=value pair.
    [[ "$output" == *"hermes config set model.base_url"* ]]

    # The provider has to be pinned here and not only passed as a flag. The
    # workload's own startup command writes whichever vendor secret is bound
    # into the same file on every start, so a mound with an Anthropic secret
    # comes up holding provider anthropic. Leaving that in place would make
    # anything that reads the file rather than the flags follow it.
    [[ "$output" == *"model.provider custom"* ]]
    [[ "$output" == *"model.default somemodel"* ]]
    # The /v1 suffix is added once and not twice.
    [[ "$output" == *"http://example.test:11435/v1"* ]]
    [[ "$output" != *"/v1/v1"* ]]
    [[ "$output" == *"model.ollama_num_ctx"* ]]
    [[ "$output" == *131072* ]]
    # EVERY line reports its own failure, checked per line rather than over
    # the whole output: with one report anywhere, a missing one on another
    # line passes. Without it the attach runs against whatever the file
    # already held, which is the stale address this function exists to stop.
    local line
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        [[ "$line" == *">&2"* ]] || {
            printf 'this setup line reports no failure:\n  %s\n' "$line" >&2
            return 1
        }
    done <<< "$output"

    # A URL that already ends in /v1 keeps exactly one.
    run dr_agent_model_setup http://example.test:11435/v1 somemodel
    [[ "$output" == *"http://example.test:11435/v1"* ]]
    [[ "$output" != *"/v1/v1"* ]]

    # No context set: say nothing rather than send a number the model server
    # would have to reload for.
    [[ "$output" != *ollama_num_ctx* ]]

    # No endpoint: nothing at all, rather than a line that writes an empty
    # base_url over a working one.
    run dr_agent_model_setup "" somemodel
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "model setup: the attach file carries the setup lines" {
    # dr_attach_rc is what reaches the mound. A function nothing calls would
    # pass every test above and configure nothing.
    run grep -nE 'dr_agent_model_setup .\$url' "$DR_ROOT/lib/common.sh"
    [ "$status" -eq 0 ] || {
        printf 'nothing puts the setup lines in the attach file\n' >&2
        return 1
    }
}

@test "agent env: hermes-local asks for a context that Hermes accepts" {
    # Hermes refuses to use tools below 64,000 tokens and says so. A default
    # under that limit would look configured and not work.
    DRAUGR_AGENT=hermes-local dr_agent_load
    local example
    example=$(grep -oE 'DRAUGR_MODEL_CTX="?[0-9]+' "$DR_ROOT/share/config.example" |
              head -1 | grep -oE '[0-9]+') || skip "no example context in config.example"
    [ "$example" -ge 64000 ]
}

@test "agent model: hermes-local pins the provider" {
    # With no provider, Hermes resolves "auto", which finds no credential
    # and no endpoint, and the session fails on the first prompt.
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_model_args http://example.test:11435/v1 somemodel
    [ "$status" -eq 0 ]
    [[ "$output" == *custom* ]]
    [[ "$output" == *somemodel* ]]
}

@test "agent secret: hermes-local needs none, because the model is local" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_secret
    [ "$status" -eq 1 ]
    # dr-doctor still needs a line to print under the heading.
    [ -n "$(dr_agent_signin somesvc)" ]
}

# --- the name sbx records -----------------------------------------------------
#
# sbx stores what it installed. For its own agents that is the agent name;
# for a kit reference it is the kit's name. Every command that compares the
# two has to know the difference, or an agent Draugr adds looks like the
# wrong agent in its own mound.

@test "workload name: a built-in agent records its own name" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        [ "$(DRAUGR_AGENT=$a dr_agent_workload_name)" = "$a" ] || {
            printf '%s recorded as %s\n' "$a" "$(dr_agent_workload_name)" >&2
            return 1
        }
    done
}

@test "workload name: a reference is reduced to the kit name" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    # Measured: sbx ls --json reports "hermes-agent" for this workload.
    [ "$(dr_agent_workload_name)" = hermes-agent ]

    # The three spellings a reference can arrive in.
    DR_HERMES_WORKLOAD=docker.io/sbx/hermes-agent:latest
    [ "$(dr_agent_workload_name)" = hermes-agent ]
    DR_HERMES_WORKLOAD=docker.io/sbx/hermes-agent@sha256:531e5c7d6d0f
    [ "$(dr_agent_workload_name)" = hermes-agent ]
    DR_HERMES_WORKLOAD=/mnt/c/Code/Draugr/share/hermes-agent
    [ "$(dr_agent_workload_name)" = hermes-agent ]
}

@test "installed agent: the kit name counts as the configured agent" {
    # dr-go refuses the session and dr-mem loads the wrong layout when this
    # is wrong, so both the yes and the no cases are tested.
    #
    # A plain assignment, not a prefix: the function reads DRAUGR_AGENT at
    # call time, as every caller does, and a prefix would not survive the
    # load.
    DRAUGR_AGENT=hermes-local
    dr_agent_load

    run dr_agent_installed_is_configured hermes-agent
    [ "$status" -eq 0 ]
    run dr_agent_installed_is_configured hermes-local
    [ "$status" -eq 0 ]

    # A genuinely different agent still has to be caught. That check is the
    # reason the comparison exists.
    run dr_agent_installed_is_configured claude
    [ "$status" -ne 0 ]

    # sbx said nothing. The callers decide what to do, so this is not a match.
    run dr_agent_installed_is_configured ""
    [ "$status" -ne 0 ]

    # And still not a match when there is no configured agent to compare it
    # with. Without the guard, two empty strings are equal, the mound reads
    # as holding the right agent, and dr-go attaches to one it knows nothing
    # about. This is the case the guard is for.
    DRAUGR_AGENT=
    run dr_agent_installed_is_configured ""
    [ "$status" -ne 0 ]

    # A built-in agent is unaffected.
    DRAUGR_AGENT=claude
    dr_agent_load
    run dr_agent_installed_is_configured claude
    [ "$status" -eq 0 ]
    run dr_agent_installed_is_configured codex
    [ "$status" -ne 0 ]
}

@test "known layouts: the list names only agents whose memory is measured" {
    # dr-mem prints this list in the message that says a layout is unknown.
    # A module can exist for an agent whose layout is not measured, and
    # naming it there would contradict the sentence above it.
    run dr_agent_mem_known
    [[ "$output" == *claude* ]]
    [[ "$output" == *codex* ]]
    [[ "$output" != *hermes-local* ]]
    [[ "$output" != *default* ]]

    # dr_kit_reserved_names needs every module, so that list is different
    # and must keep hermes-local in it.
    run dr_agent_known
    [[ "$output" == *hermes-local* ]]
}
