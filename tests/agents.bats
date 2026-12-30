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

# A module is no longer required to define every function: dr_agent_load
# loads default.sh first, so a module defines only what differs. The test
# that required completeness could not enforce it anyway. It sourced each
# module in a SUBSHELL of a shell where common.sh had already loaded claude,
# so every function was defined whoever had defined it, and it passed for a
# module that defined a third of the interface. The two tests below check
# what actually matters instead.

@test "agents: default.sh defines every function a module overrides" {
    local extra=() module name fn
    local spec; spec=$(interface)
    for module in $(modules); do
        name=$(basename "$module" .sh)
        [ "$name" = default ] && continue
        while IFS= read -r fn; do
            printf '%s\n' "$spec" | grep -qxF "$fn" || extra+=("$name: $fn")
        done < <(sed -n 's/^\(dr_agent_[a-z_]*\)() *{.*/\1/p' "$module" | sort -u)
    done
    if [ ${#extra[@]} -gt 0 ]; then
        printf 'module functions that default.sh does not declare:\n' >&2
        printf '  %s\n' "${extra[@]}" >&2
        return 1
    fi
}

# A module that repeats a default is not merely noise: it freezes that
# answer. A later change to default.sh then reaches every agent except the
# ones that copied the old body, and nothing reports it. Compare the bodies
# rather than trusting anyone to notice, because the two files are far apart.
#
# Bash normalizes a function body, so this compares behavior and not layout.
# A module that differs only in comments or indentation still counts as a
# repeat, which is the intent.
@test "agents: no module repeats a function that default.sh already defines" {
    local repeats=() module name fn want got
    for module in $(modules); do
        name=$(basename "$module" .sh)
        [ "$name" = default ] && continue
        while IFS= read -r fn; do
            want=$(bash -c ". '$DR_ROOT/lib/agents/default.sh'; declare -f $fn")
            got=$(bash -c ". '$DR_ROOT/lib/agents/default.sh'
                            . '$module'
                            declare -f $fn")
            [ "$want" = "$got" ] && repeats+=("$name: $fn")
        done < <(sed -n 's/^\(dr_agent_[a-z_]*\)() *{.*/\1/p' "$module" | sort -u)
    done
    if [ ${#repeats[@]} -gt 0 ]; then
        printf 'module functions identical to the one in default.sh:\n' >&2
        printf '  %s\n' "${repeats[@]}" >&2
        printf 'Delete them. dr_agent_load sources default.sh first.\n' >&2
        return 1
    fi
}

@test "agents: a module answers for itself, not for the one loaded before it" {
    # The real bug, and the one the old test missed. common.sh loads an agent
    # when the library loads, before any configuration is read, so that first
    # module is normally claude. A module that leaves a function out used to
    # keep claude's version: dr-mem called an Antigravity mound "Claude Code"
    # and looked in ~/.claude/projects, which that image does not have.
    #
    # Compare what dr_agent_load produces against default.sh plus the module
    # alone. Those must agree for every module and every answer here.
    local m fn want got
    for m in antigravity claude codex hermes-local; do
        for fn in dr_agent_mem_label dr_agent_mem_supported dr_agent_plugin_supported; do
            want=$(bash -c ". '$DR_ROOT/lib/agents/default.sh'
                            . '$DR_ROOT/lib/agents/$m.sh'
                            DRAUGR_AGENT=$m
                            $fn && echo 0 || echo 1" 2>/dev/null | tail -n 1)
            got=$(bash -c ". '$DR_ROOT/lib/common.sh' >/dev/null 2>&1
                           DRAUGR_AGENT=$m
                           dr_agent_load
                           $fn && echo 0 || echo 1" 2>/dev/null | tail -n 1)
            if [ "$want" != "$got" ]; then
                printf 'agent %s: %s answered %s, but the module alone answers %s\n' \
                    "$m" "$fn" "$got" "$want" >&2
                return 1
            fi
        done
    done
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

@test "agents: mem_root defaults to the parent of the memory directory" {
    # dr-mem names this directory beside a file count, so it has to hold
    # every file the transfer moves. For an adapter that copies no further
    # than beside the memory directory, that is its parent, and the default
    # must keep saying exactly what dr-mem said before the function existed.
    local module dir
    for module in claude codex hermes-local; do
        DRAUGR_AGENT=$module dr_agent_load
        DR_MOUND_HOME=/home/agent
        dir=$(dr_agent_mem_dir /mnt/c/src/myproject)
        [ "$(dr_agent_mem_root /mnt/c/src/myproject)" = "$(dirname "$dir")" ] || {
            printf '%s: root %s is not the parent of %s\n' "$module" \
                "$(dr_agent_mem_root /mnt/c/src/myproject)" "$dir" >&2
            return 1
        }
    done

    # An agent with no memory has no root either, rather than a path built
    # from an empty string.
    DRAUGR_AGENT=nosuchagent dr_agent_load
    run dr_agent_mem_root /mnt/c/src/myproject
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "agents: Antigravity reports a root above its own store" {
    DRAUGR_AGENT=antigravity dr_agent_load
    DR_MOUND_HOME=/home/agent

    # The transfer carries the record of the project a conversation names,
    # and that record is a sibling of the store rather than part of it. The
    # default answer here would be the store, which would leave dr-mem
    # naming a directory that does not hold everything it just counted.
    [ "$(dr_agent_mem_root /mnt/c/src/myproject)" = /home/agent/.gemini ]
    [ "$(dr_agent_mem_dir /mnt/c/src/myproject)" \
        = /home/agent/.gemini/antigravity-cli/conversations ]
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

# Workload references. sbx accepts a built-in agent name or a kit reference.
# Custom agents supply their own references.

@test "agent workload: uses the built-in agent name as the reference" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        [ "$(DRAUGR_AGENT=$a dr_agent_workload_ref)" = "$a" ] || {
            printf '%s mapped to %s\n' "$a" "$(dr_agent_workload_ref)" >&2
            return 1
        }
    done
}

@test "agent workload: passes a kit reference for hermes-local" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    local ref; ref=$(dr_agent_workload_ref)
    # sbx rejects the Draugr name hermes-local at creation.
    [ "$ref" != hermes-local ]
    # docker.io is already in kit.allowedSources.
    [[ "$ref" == docker.io/* ]]
}

@test "agent workload: hermes-local is in the list of agents" {
    # dr-config must recognize the agent name before it can load the module.
    printf '%s\n' "${DR_AGENTS[@]}" | grep -qx hermes-local
}

# --- the agent's own kit -----------------------------------------------------

@test "agent kit: lists a kit only for agents that require one" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        # Return 1 when no kit applies. An empty line gives sbx an empty
        # --kit argument.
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

@test "agent kit: the hermes-local kit blocks cloud model services" {
    # The workload allows 16 hosts and declares credentials for four
    # vendors. The mixin must block the cloud model services with deny
    # rules.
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

@test "agent kit: the hermes-local kit leaves model setup to the startup file" {
    # A kit startup command keeps the address from creation. WSL can change
    # that address at the next boot. Set the address when the user attaches.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*(hermes config set|^ *startup:)' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit configures the agent again:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit installs python3" {
    # The published image lacks python3 and pip. The kit supplies them.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*apt-get install' "$spec"
    [ "$status" -eq 0 ]

    # Read the entire folded YAML command. Package names span several lines
    # and can also appear in comments.
    run awk '/- command: >-/{c=1; next} /user:/{c=0} c' "$spec"
    [ "$status" -eq 0 ]
    [[ "$output" == *python3* ]]

    # Allow package downloads only during installation.
    run awk '/^ *install:/{p=1} /^ *runtime:/{p=0} p && /deb.debian.org/{found=1}
             END{exit !found}' "$spec"
    [ "$status" -eq 0 ]
}

@test "agent kit: the hermes-local kit declares no credentials" {
    # A credential declaration lets the proxy supply a key. The local agent
    # needs none.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*credential@1' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit declares a credential:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit adds no runtime allow rule" {
    # DRAUGR_WSL_REACH controls access to the model server. Keep that rule
    # visible to dr-policy and dr-up.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run awk '/^ *install:/{p="install"} /^ *runtime:/{p="runtime"}
             p == "runtime" && /^[^#]*allow/{print NR": "$0; found=1}
             END{exit !found}' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit adds a runtime allow rule:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit leaves the code hosts open" {
    # Git needs these hosts. The machine-wide defaults already allow them.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml" host
    for host in github.com api.github.com raw.githubusercontent.com; do
        grep -qE "^[[:space:]]*-[[:space:]]+\"?$host\"?[[:space:]]*$" "$spec" && {
            printf 'the kit denies %s, which would break git\n' "$host" >&2
            return 1
        }
    done
    return 0
}

# Hermes reads the model server address only from config.yaml. Set it before
# each session to use the current WSL address.

@test "model setup: the default adapter generates no setup commands" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        run dr_agent_model_setup http://example.test:11435 somemodel
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
}

@test "model setup: hermes-local writes the specified server address" {
    DRAUGR_AGENT=hermes-local
    dr_agent_load

    DRAUGR_MODEL_CTX=131072 run dr_agent_model_setup http://example.test:11435 somemodel
    [ "$status" -eq 0 ]
    # A shell line for the attach file, not a KEY=value pair.
    [[ "$output" == *"hermes config set model.base_url"* ]]

    # The workload can write a vendor provider at startup. A command flag
    # alone leaves that provider in the file.
    [[ "$output" == *"model.provider custom"* ]]
    [[ "$output" == *"model.default somemodel"* ]]
    # The /v1 suffix is added once and not twice.
    [[ "$output" == *"http://example.test:11435/v1"* ]]
    [[ "$output" != *"/v1/v1"* ]]
    [[ "$output" == *"model.ollama_num_ctx"* ]]
    [[ "$output" == *131072* ]]
    # Each write must report its own failure. A single warning elsewhere
    # cannot cover a failed endpoint change.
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

    # An empty address must leave the existing base_url intact.
    run dr_agent_model_setup "" somemodel
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "model setup: the startup file includes the model commands" {
    # Test dr_attach_rc too. This is the file the mound receives.
    run grep -nE 'dr_agent_model_setup .\$url' "$DR_ROOT/lib/common.sh"
    [ "$status" -eq 0 ] || {
        printf 'nothing puts the setup lines in the attach file\n' >&2
        return 1
    }
}

@test "agent env: the example context size meets the Hermes minimum" {
    # Hermes requires a context window of at least 64,000 tokens to run
    # tools.
    DRAUGR_AGENT=hermes-local dr_agent_load
    local example
    example=$(grep -oE 'DRAUGR_MODEL_CTX="?[0-9]+' "$DR_ROOT/share/config.example" |
              head -1 | grep -oE '[0-9]+') || skip "no example context in config.example"
    [ "$example" -ge 64000 ]
}

@test "agent model: hermes-local pins the provider" {
    # Without a provider, Hermes selects "auto". The first prompt fails
    # because it lacks both an address and credentials.
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_model_args http://example.test:11435/v1 somemodel
    [ "$status" -eq 0 ]
    [[ "$output" == *custom* ]]
    [[ "$output" == *somemodel* ]]
}

@test "agent secret: hermes-local needs no vendor credentials" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_secret
    [ "$status" -eq 1 ]
    # dr-doctor still needs a line to print under the heading.
    [ -n "$(dr_agent_signin somesvc)" ]
}

# sbx records the installed workload name. Built-in agents keep their names.
# A custom agent can use a different kit name.

@test "workload name: sbx records the built-in agent name" {
    local a
    for a in claude codex devin shell; do
        DRAUGR_AGENT=$a dr_agent_load
        [ "$(DRAUGR_AGENT=$a dr_agent_workload_name)" = "$a" ] || {
            printf '%s recorded as %s\n' "$a" "$(dr_agent_workload_name)" >&2
            return 1
        }
    done
}

@test "workload name: extracts the kit name from a reference" {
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
    # Test both outcomes. A mismatch can block dr-go or select the wrong
    # memory layout in dr-mem.
    DRAUGR_AGENT=hermes-local
    dr_agent_load

    run dr_agent_installed_is_configured hermes-agent
    [ "$status" -eq 0 ]
    run dr_agent_installed_is_configured hermes-local
    [ "$status" -eq 0 ]

    # Reject a different agent.
    run dr_agent_installed_is_configured claude
    [ "$status" -ne 0 ]

    # sbx said nothing. The callers decide what to do, so this is not a match.
    run dr_agent_installed_is_configured ""
    [ "$status" -ne 0 ]

    # Two empty strings must never count as a match.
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

@test "known layouts: lists only agents with supported memory layouts" {
    # List only supported memory layouts in the dr-mem error.
    run dr_agent_mem_known
    [[ "$output" == *claude* ]]
    [[ "$output" == *codex* ]]
    [[ "$output" == *hermes-local* ]]
    [[ "$output" != *default* ]]

    # dr_kit_reserved_names needs the full list of modules, including
    # hermes-local.
    run dr_agent_known
    [[ "$output" == *hermes-local* ]]
}

# Hermes memory. Run the mound's script under POSIX sh with a temporary home
# directory.

# Create notes, one bundled skill, one learned skill, a lock file and a
# session database with a write-ahead log.
hermes_fixture() {
    local h="$1/.hermes"
    mkdir -p "$h/memories" "$h/skills/research/arxiv" \
             "$h/skills/research/draugr-learned" "$h/plugins"
    printf 'Favourite colour is ultramarine.\n' > "$h/memories/USER.md"
    printf 'Second note.\n'                     > "$h/memories/PROJECT.md"
    : > "$h/memories/USER.md.lock"
    printf 'shipped\n' > "$h/skills/research/arxiv/SKILL.md"
    printf 'learned\n' > "$h/skills/research/draugr-learned/SKILL.md"
    printf 'arxiv:e2bc7f5d4f7893eed99f1a400cc87aa9\n' > "$h/skills/.bundled_manifest"
    printf 'the shipped persona\n' > "$h/SOUL.md"
    printf 'db\n'  > "$h/state.db"
    printf 'wal\n' > "$h/state.db-wal"
    printf 'shm\n' > "$h/state.db-shm"
}

# Run one action of the mound script against that fixture.
hermes_run() {
    local action=$1 mode=$2 home=$3 stage=${4:-}
    DRAUGR_AGENT=hermes-local dr_agent_load
    sh -c "$(_dr_hermes_state_script)" sh "$action" "$mode" "$home" "$stage"
}

@test "hermes memory: exports notes, learned skills and sessions separately" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Notes at the root, which is the layout dr-mem already uses for Claude.
    [ -f "$stage/USER.md" ]
    [ -f "$stage/PROJECT.md" ]
    # The learned skill keeps its group, so unpack can put it back.
    [ -f "$stage/skills/research/draugr-learned/SKILL.md" ]
    # The store and its write-ahead log travel together.
    [ -f "$stage/conversation/state.db" ]
    [ -f "$stage/conversation/state.db-wal" ]
}

@test "hermes memory: excludes bundled skills from the export" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # The bundled manifest lists arxiv. The destination image already
    # includes it.
    [ ! -e "$stage/skills/research/arxiv" ]
    run find "$stage/skills" -mindepth 2 -maxdepth 2 -type d
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
}

@test "hermes memory: skips all skills if the manifest is missing" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    rm -f "$home/.hermes/skills/.bundled_manifest"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # If the manifest is missing, skip all skills. Otherwise the export can
    # include the entire bundled collection.
    [ ! -e "$stage/skills" ]
}

@test "hermes memory: the lock files and the shipped persona stay in the mound" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # A lock belongs to the agent that is running, not to the memory.
    [ ! -e "$stage/USER.md.lock" ]
    # SOUL.md is shipped, so an old copy would pin an old default.
    [ ! -e "$stage/SOUL.md" ]
    # The -shm is rebuilt from the -wal.
    [ ! -e "$stage/conversation/state.db-shm" ]
}

@test "hermes memory: off exports notes without conversations" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack off "$home" "$stage"
    [ "$status" -eq 0 ]

    [ -f "$stage/USER.md" ]
    [ ! -e "$stage/conversation" ]
}

@test "hermes memory: a reserved note name stops the export" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage" name
    for name in skills conversation; do
        rm -rf "$home" "$stage"
        mkdir -p "$home"
        hermes_fixture "$home"
        printf 'not a tree\n' > "$home/.hermes/memories/$name"

        run hermes_run pack newest "$home" "$stage"
        # Reject these names because imports reserve them for directories.
        [ "$status" -eq 3 ]
        [[ "$output" == *"$name"* ]]
    done
}

@test "hermes memory: lists hashes with the paths used in the export" {
    local home="$DR_TMP/mound"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run list newest "$home"
    [ "$status" -eq 0 ]

    # The list and the export must use the same paths. dr-mem compares the
    # lists before and after the copy.
    [[ "$output" == *"  USER.md"* ]]
    [[ "$output" == *"  skills/research/draugr-learned/SKILL.md"* ]]
    [[ "$output" == *"  conversation/state.db"* ]]
    [[ "$output" != *"/home/agent"* ]]
    # Five files: two notes, one learned skill, the store and its log.
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 5 ]
}

@test "hermes memory: adds learned skills and keeps bundled skills" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"

    # A mound that has the image's skills but none of the exported state.
    rm -rf "$home/.hermes/skills/research/draugr-learned"
    rm -f "$home/.hermes/memories/PROJECT.md"
    printf 'overwritten\n' > "$home/.hermes/memories/USER.md"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Import learned skills without removing bundled skills.
    [ -f "$home/.hermes/skills/research/draugr-learned/SKILL.md" ]
    [ -f "$home/.hermes/skills/research/arxiv/SKILL.md" ]
    # The notes are replaced by the export's copy.
    [ "$(cat "$home/.hermes/memories/USER.md")" = 'Favourite colour is ultramarine.' ]
    [ -f "$home/.hermes/memories/PROJECT.md" ]
}

@test "hermes memory: removes the old write-ahead log when replacing the database" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"

    # A -shm and a -wal left from the database that was there before.
    printf 'stale\n' > "$home/.hermes/state.db-shm"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Remove the old -shm before SQLite can use it with the new database.
    [ ! -e "$home/.hermes/state.db-shm" ]
    [ "$(cat "$home/.hermes/state.db-wal")" = wal ]
}

@test "hermes memory: detects notes, learned skills or a session database" {
    local home="$DR_TMP/mound"
    mkdir -p "$home/.hermes"

    # An empty home holds nothing to export.
    run hermes_run present newest "$home"
    [ "$status" -ne 0 ]

    # Each of the three on its own is enough.
    mkdir -p "$home/.hermes/memories"
    printf 'note\n' > "$home/.hermes/memories/USER.md"
    run hermes_run present newest "$home"
    [ "$status" -eq 0 ]

    rm -f "$home/.hermes/memories/USER.md"
    printf 'db\n' > "$home/.hermes/state.db"
    run hermes_run present newest "$home"
    [ "$status" -eq 0 ]

    # With the conversation switched off, the store alone is not enough.
    run hermes_run present off "$home"
    [ "$status" -ne 0 ]
}

@test "hermes sessions: reads the database to find sessions" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # Hermes stores sessions in state.db. Even with active sessions,
    # ~/.hermes/sessions stays empty.
    run grep -nE '^[^#]*hermes/sessions' "$DR_ROOT/lib/agents/hermes-local.sh"
    [ "$status" -ne 0 ]

    # Run the actual parser with a stub for Hermes. Test all three results.
    mkdir -p "$DR_TMP/bin"
    dr_mound_sh() { PATH="$DR_TMP/bin:$PATH" sh -c "$1" sh; }

    hermes_stub() {
        printf '#!/bin/sh\n%s\n' "$1" > "$DR_TMP/bin/hermes"
        chmod +x "$DR_TMP/bin/hermes"
    }

    # The real output of `hermes sessions stats` in a mound with a session.
    hermes_stub 'printf "Total sessions: 3\nTotal messages: 10\nDatabase size: 0.6 MB\n"'
    [ "$(dr_agent_session_present)" = present ]

    hermes_stub 'printf "Total sessions: 0\nTotal messages: 0\n"'
    [ "$(dr_agent_session_present)" = none ]

    # A failed call must not read as "there is no session".
    hermes_stub 'exit 1'
    [ "$(dr_agent_session_present)" = unknown ]
}

@test "hermes memory: reports the Hermes memory and home directories" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    DR_MOUND_HOME=/home/agent

    # dr-mem copies files into the parent of mem_dir. Keep the notes under
    # memories/ to protect the configuration and database.
    [ "$(dr_agent_mem_dir /repo)" = /home/agent/.hermes/memories ]
    [ "$(dr_agent_mem_survey)" = /home/agent/.hermes ]
    [ "$(dr_agent_mem_transcript_paths)" = conversation ]
}

@test "hermes plugins: uses the Draugr installer for plugins" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # Draugr builds the library itself, so dr-plugin must not refuse.
    run dr_agent_plugin_supported
    [ "$status" -eq 0 ]

    # The image lacks the plugin manager runtime. Even a failed installation
    # can return 0. Keep the native commands disabled.
    run dr_agent_plugin_cli list
    [ "$status" -ne 0 ]
    run dr_agent_plugin_cache_var
    [ "$status" -ne 0 ]

    # Hermes reads plugins from one fixed directory. No environment variable
    # can redirect it to the mount.
    run dr_agent_plugin_seed_var
    [ "$status" -ne 0 ]

    # Dispatch Hermes before the Claude Code branch so each uses its own
    # layout.
    run grep -n 'lib/plugins/hermes.sh' "$DR_ROOT/bin/dr-plugin"
    [ "$status" -eq 0 ]
}

# Hermes persona. Test the generated commands in a temporary home. The host
# supplies the persona. The mound must never export it.

# Write a persona on the host and return the emitted attach lines.
persona_lines() {
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_CONFIG_USER/hermes-local"
    printf '%s' "$1" > "$DR_CONFIG_USER/hermes-local/SOUL.md"
    dr_agent_persona_setup
}

# Run those lines the way the mound would, against a fixture home.
persona_apply() {
    local home=$1 lines=$2
    mkdir -p "$home"
    HOME="$home" sh -c "$lines"
    cat "$home/.hermes/SOUL.md"
}

@test "hermes persona: skips the copy if the host file is missing" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # Without a host file, the module must emit no commands.
    run dr_agent_persona_setup
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "hermes persona: copies the persona to the Hermes home directory" {
    run persona_lines 'You are terse.'
    [ "$status" -eq 0 ]

    # Leave $HOME for the mound to expand. Hermes reads ~/.hermes/SOUL.md
    # there.
    [[ "$output" == *'$HOME/.hermes/SOUL.md'* ]]
    [[ "$output" == *'base64 -d'* ]]
}

@test "hermes persona: the mound receives the bytes unchanged" {
    local lines
    lines=$(persona_lines 'You are terse.')

    run persona_apply "$DR_TMP/mound" "$lines"
    [ "$status" -eq 0 ]
    [ "$output" = 'You are terse.' ]
}

@test "hermes persona: preserves quotes and shell syntax" {
    # Include quotes, percent signs and shell syntax to test that encoding
    # preserves the text exactly.
    local awkward="It's \"quoted\" and 100%s sure.
SOUL_EOF
A line with a backslash \\ and a backtick \` in it.
\$HOME should stay written out, not expanded."
    local lines
    lines=$(persona_lines "$awkward")

    run persona_apply "$DR_TMP/mound" "$lines"
    [ "$status" -eq 0 ]
    [ "$output" = "$awkward" ]
}

@test "hermes persona: an empty file keeps the persona from the image" {
    # A `touch` is not a persona. Writing it would blank the shipped one.
    run persona_lines ''
    [ "$status" -eq 0 ]
    [[ "$output" != *'base64 -d'* ]]
    [[ "$output" == *empty* ]]
}

@test "hermes persona: rejects files above the size limit" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_CONFIG_USER/hermes-local"

    # The whole file becomes one command argument, so there has to be a limit.
    DR_HERMES_PERSONA_MAX=64
    printf '%0.sx' $(seq 1 200) > "$DR_CONFIG_USER/hermes-local/SOUL.md"

    run dr_agent_persona_setup
    [ "$status" -ne 0 ]
    [[ "$output" != *'base64 -d'* ]]
}

@test "hermes persona: excludes SOUL.md from memory exports" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Keep edits in one mound from reaching other mounds through memory
    # exports.
    [ ! -e "$stage/SOUL.md" ]
    [ -f "$home/.hermes/SOUL.md" ]
}

@test "agent persona: agents that use repository instructions copy no persona" {
    local agent
    for agent in claude codex; do
        # Load each module in its own shell so a missing function cannot
        # inherit the Hermes implementation.
        run bash -c ". '$DR_ROOT/lib/common.sh' >/dev/null 2>&1
                     DRAUGR_AGENT=$agent dr_agent_load
                     dr_agent_persona_setup"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
}

@test "dr-status: shows the persona path for the next session" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO" || return 1

    # If the file is absent, show the user where to save it.
    DRAUGR_AGENT=hermes-local run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *persona* ]]
    [[ "$output" == *"hermes-local/SOUL.md"* ]]
    [[ "$output" == *"No host file"* ]]

    # With one, it names the file that is in force instead.
    mkdir -p "$DR_CONFIG_USER/hermes-local"
    printf 'You are terse.\n' > "$DR_CONFIG_USER/hermes-local/SOUL.md"
    DRAUGR_AGENT=hermes-local run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"hermes-local/SOUL.md"* ]]
    [[ "$output" != *"No host file"* ]]

    # Omit the row for agents without a persona file.
    DRAUGR_AGENT=claude run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *persona* ]]
}

@test "hermes persona: includes the persona in the startup file even without a model" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_CONFIG_USER/hermes-local"
    printf 'You are terse.\n' > "$DR_CONFIG_USER/hermes-local/SOUL.md"

    # Leave DRAUGR_MODEL empty to test persona setup independently.
    unset DRAUGR_MODEL
    run dr_attach_rc hermes
    [ "$status" -eq 0 ]
    [[ "$output" == *'base64 -d > "$HOME/.hermes/SOUL.md"'* ]]

    # Set the persona before starting the agent so it reads the new file.
    local persona_line agent_line
    persona_line=$(printf '%s\n' "$output" | grep -n 'base64 -d' | head -1 | cut -d: -f1)
    agent_line=$(printf '%s\n' "$output" | grep -n '^exec \|^hermes' | tail -1 | cut -d: -f1)
    if [ -n "$agent_line" ]; then
        [ "$persona_line" -lt "$agent_line" ]
    fi
}

@test "hermes host memory: finds WSL notes and reports the search paths" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # If the search fails, show both locations that Draugr tried.
    run dr_agent_mem_host_dir /repo
    [ "$status" -eq 1 ]
    run dr_agent_mem_host_hint /repo
    [[ "$output" == *'.hermes/memories'* ]]

    # Hermes uses the same host directory for every repository.
    mkdir -p "$HOME/.hermes/memories"
    run dr_agent_mem_host_dir /repo
    [ "$status" -eq 0 ]
    [ "$output" = "$HOME/.hermes/memories" ]
    run dr_agent_mem_host_dir /another/repo
    [ "$output" = "$HOME/.hermes/memories" ]
}


# Agent names. Reject spelling errors before dr-init saves the name.

@test "agent name: accepts every name in the Draugr list" {
    local agent
    for agent in "${DR_AGENTS[@]}"; do
        run dr_agent_name_valid "$agent"
        [ "$status" -eq 0 ] || { printf 'refused: %s\n' "$agent" >&2; return 1; }
    done
}

@test "agent name: skips the sbx query for known names" {
    # The mock records every call. An unnecessary lookup adds about 200 ms
    # to each command.
    : > "$DR_MOCK_LOG"
    run dr_agent_name_valid claude
    [ "$status" -eq 0 ]
    run grep -c . "$DR_MOCK_LOG"
    [ "$output" = 0 ]
}

@test "agent name: rejects a name unknown to Draugr and sbx" {
    run dr_agent_name_valid hermer-local
    [ "$status" -ne 0 ]
    # It did ask sbx before calling the name wrong.
    run grep -c 'create --help' "$DR_MOCK_LOG"
    [ "$output" -ge 1 ]
}

@test "agent name: accepts a new name that sbx recognizes" {
    # A newer sbx release can support an agent missing from DR_AGENTS.
    export DR_MOCK_AGENTS="claude, codex, brandnew"
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]
}

@test "agent name: a kit reference passes through" {
    # sbx also accepts kit references. Pass them through unchanged.
    local ref
    for ref in docker.io/sbx/hermes-agent:latest ./my-kit ../my-kit.zip \
               myorg/kit git.example.com/a/b.git; do
        run dr_agent_name_valid "$ref"
        [ "$status" -eq 0 ] || { printf 'refused: %s\n' "$ref" >&2; return 1; }
    done
}

@test "agent name: accepts the name if the sbx query fails" {
    # If the lookup fails, let sbx decide at creation.
    export DR_MOCK_AGENTS=
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]

    # Stub dr_find_sbx to simulate a missing installation. An invalid
    # DRAUGR_SBX alone still allows other search paths.
    dr_find_sbx() { return 1; }
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]
}

@test "agent name: accepts an empty value" {
    # dr_agent_load reads ${DRAUGR_AGENT:-claude}, so unset and empty
    # already mean Claude Code.
    run dr_agent_name_valid ""
    [ "$status" -eq 0 ]
}

@test "agent name: suggests a similar name" {
    run dr_agent_name_suggest hermer-local
    [ "$output" = hermes-local ]

    # Nothing to suggest rather than a wrong guess.
    run dr_agent_name_suggest zzzzzz
    [ -z "$output" ]

    # Too short to match on, so no suggestion instead of every name.
    run dr_agent_name_suggest ab
    [ -z "$output" ]
}

@test "agent name: stops the command and suggests a correction" {
    run dr_agent_name_check hermer-local
    [ "$status" -ne 0 ]
    [[ "$output" == *"not an agent this host can run"* ]]
    [[ "$output" == *"Did you mean: hermes-local"* ]]
    # The whole list, because a suggestion can be absent.
    [[ "$output" == *hermes-local* ]]
    [[ "$output" == *opencode* ]]

    run dr_agent_name_check claude
    [ "$status" -eq 0 ]
}


# Agent programs. dr-go must start hermes even though Draugr calls the agent
# hermes-local.

@test "agent command: hermes-local runs hermes" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    local cmd; cmd=$(DRAUGR_AGENT=hermes-local dr_agent_command)
    # The whole point: not the agent's own name.
    [ "$cmd" != hermes-local ]
    # The program the published image installs at /usr/local/bin.
    [ "$cmd" = hermes ]
}

@test "agent command: other agents use their configured names as program names" {
    local agent cmd
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        cmd=$(DRAUGR_AGENT=$agent dr_agent_command)
        [ "$cmd" = "$agent" ] || {
            printf '%s runs %s\n' "$agent" "$cmd" >&2; return 1
        }
    done
}


# Required models. Report a missing model even when the configuration has no
# DRAUGR_MODEL entry.

@test "agent model: requires a model for agents that lack vendor credentials" {
    local agent
    # These agents can start without a local model.
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        if DRAUGR_MODEL= DRAUGR_AGENT=$agent dr_agent_model_required; then
            printf '%s unexpectedly requires a local model\n' "$agent" >&2
            return 1
        fi
    done

    # Hermes has no cloud credentials to use if the local model is missing.
    DRAUGR_AGENT=hermes-local dr_agent_load
    DRAUGR_MODEL= DRAUGR_AGENT=hermes-local dr_agent_model_required
}


# Draugr skills. sbx mounts the shared store for built-in agents. Hermes
# needs a separate copy of the bundled Draugr skills.

skills_fixture() {
    export DRAUGR_SHARE="$DR_TMP/share"
    mkdir -p "$DRAUGR_SHARE/skills/draugr" "$DRAUGR_SHARE/skills/draugr-kit"
    printf -- '---\nname: draugr\n---\n\nbody one\n' \
        > "$DRAUGR_SHARE/skills/draugr/SKILL.md"
    printf -- '---\nname: draugr-kit\n---\n\nbody two\n' \
        > "$DRAUGR_SHARE/skills/draugr-kit/SKILL.md"
}

@test "agent skills: skips the copy when sbx mounts the shared store" {
    local agent out
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        out=$(DRAUGR_AGENT=$agent dr_agent_skills_attach) || return 1
        [ -z "$out" ] || { printf '%s was sent skills\n' "$agent" >&2; return 1; }
    done
}

@test "agent skills: copies every bundled Draugr skill to antigravity" {
    skills_fixture
    DRAUGR_AGENT=antigravity dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [ -n "$out" ]
    [[ "$out" == *"_dr_skill draugr "* ]]
    [[ "$out" == *"_dr_skill draugr-kit "* ]]

    # The whole file, because the mound cannot read the host installation.
    local want; want=$(base64 -w0 < "$DRAUGR_SHARE/skills/draugr/SKILL.md")
    [[ "$out" == *"$want"* ]]
}

# agy reads ~/.agents/skills and Hermes reads ~/.hermes/skills. A copy to
# the wrong directory leaves no trace: the agent simply has no skills.
@test "agent skills: each agent is sent its own skills directory" {
    skills_fixture
    DRAUGR_AGENT=antigravity dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [[ "$out" == *'_dr_skill_dir="$HOME/.agents/skills"'* ]]
    [[ "$out" != *".hermes/skills"* ]]

    DRAUGR_AGENT=hermes-local dr_agent_load
    out=$(dr_agent_skills_attach)
    [[ "$out" == *'_dr_skill_dir="$HOME/.hermes/skills"'* ]]
    [[ "$out" != *".agents/skills"* ]]
}

@test "antigravity skills: reach the startup file" {
    DRAUGR_AGENT=antigravity dr_agent_load
    skills_fixture
    unset DRAUGR_MODEL
    run dr_attach_rc antigravity
    [ "$status" -eq 0 ]
    [[ "$output" == *"_dr_skill draugr "* ]]
    [[ "$output" == *"_dr_skill_sweep "* ]]
    [[ "$output" == *'_dr_skill_dir="$HOME/.agents/skills"'* ]]
}

@test "agent skills: copies every bundled Draugr skill to hermes-local" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [ -n "$out" ]
    # One placement line per skill, each naming it.
    [[ "$out" == *"_dr_skill draugr "* ]]
    [[ "$out" == *"_dr_skill draugr-kit "* ]]
    # Compare the base64 encoding of the entire file. The mound cannot read
    # the host installation.
    local want; want=$(base64 -w0 < "$DRAUGR_SHARE/skills/draugr/SKILL.md")
    [[ "$out" == *"$want"* ]]
}

@test "agent skills: passes the list of skills to keep to the cleanup function" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [[ "$out" == *"_dr_skill_sweep "* ]]

    # Match whole names. The prefix draugr also matches draugr-kit.
    local sweep name
    sweep=$(printf '%s\n' "$out" | sed -n 's/^_dr_skill_sweep //p' | tr -d '\\')
    for name in draugr draugr-kit; do
        case " $sweep " in
            *" $name "*) ;;
            *) printf 'not in the keep list: %s\n' "$name" >&2; return 1 ;;
        esac
    done
}

@test "agent skills: removes only directories with a Draugr stamp" {
    # Hermes ships 12 skill categories. Remove only directories with the
    # Draugr stamp.
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [[ "$out" == *'.draugr-skill" ] || continue'* ]]
}

# --- what the generated skill commands do in the mound ------------------------

# Run the generated commands in a temporary home. The tests above read the
# text of the script; these run it, which is the only way to see what it
# does to files that are already there.
skills_apply() {
    mkdir -p "$DR_TMP/shome"
    dr_agent_skills_attach > "$DR_TMP/skills.sh" || return 1
    HOME="$DR_TMP/shome" sh "$DR_TMP/skills.sh"
}

SKILLS_DIR_REL=.hermes/skills

@test "agent skills: writes a bundled skill and stamps it" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    skills_apply
    local d="$DR_TMP/shome/$SKILLS_DIR_REL/draugr"
    [ -f "$d/SKILL.md" ]
    grep -q 'body one' "$d/SKILL.md"
    [ "$(cat "$d/.draugr-skill")" \
        = "$(sha256sum < "$DRAUGR_SHARE/skills/draugr/SKILL.md" | cut -d" " -f1)" ]
}

# This directory is shared with the agent and the user. Hermes ships 12
# categories in it. Draugr used to write over whatever was there, which
# changes what the agent does and leaves nothing to say what it replaced.
@test "agent skills: refuses to replace a skill Draugr did not write" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local d="$DR_TMP/shome/$SKILLS_DIR_REL/draugr"
    mkdir -p "$d"
    printf 'mine, not a Draugr skill\n' > "$d/SKILL.md"

    run skills_apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"not replacing the skill draugr"* ]]
    grep -q 'mine, not a Draugr skill' "$d/SKILL.md"
    [ ! -e "$d/.draugr-skill" ]

    # The other bundled skill is unaffected, so one refusal does not stop
    # the rest of the attach.
    [ -f "$DR_TMP/shome/$SKILLS_DIR_REL/draugr-kit/SKILL.md" ]
}

# The control. Draugr must still update a skill it wrote itself, or the
# refusal above would have turned off every write.
@test "agent skills: updates a skill it wrote before" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    skills_apply
    local d="$DR_TMP/shome/$SKILLS_DIR_REL/draugr"

    # Stand in for a changed bundle: a stamp that no longer matches.
    printf 'an older content hash\n' > "$d/.draugr-skill"
    : > "$d/SKILL.md"

    skills_apply
    grep -q 'body one' "$d/SKILL.md"
}

@test "agent skills: refuses a link where a skill should be" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_TMP/shome/$SKILLS_DIR_REL" "$DR_TMP/outside"
    printf 'untouched\n' > "$DR_TMP/outside/SKILL.md"
    ln -s "$DR_TMP/outside" "$DR_TMP/shome/$SKILLS_DIR_REL/draugr"

    run skills_apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"holds a link"* ]]
    [ "$(cat "$DR_TMP/outside/SKILL.md")" = untouched ]
    [ ! -e "$DR_TMP/outside/.draugr-skill" ]
}

@test "agent skills: refuses a link in place of the skill file" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local d="$DR_TMP/shome/$SKILLS_DIR_REL/draugr"
    mkdir -p "$d" "$DR_TMP/outside"
    printf 'untouched\n' > "$DR_TMP/outside/target"
    ln -s "$DR_TMP/outside/target" "$d/SKILL.md"

    run skills_apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"holds a link"* ]]
    [ "$(cat "$DR_TMP/outside/target")" = untouched ]
}

@test "agent skills: the sweep removes a stamped skill no longer bundled" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local gone="$DR_TMP/shome/$SKILLS_DIR_REL/gone"
    mkdir -p "$gone"
    printf 'whatever\n' > "$gone/SKILL.md"
    printf 'some hash\n' > "$gone/.draugr-skill"

    skills_apply
    [ ! -e "$gone" ]
}

# rm -rf on a link with a trailing slash does not mean what it looks like
# it means, and a link is not a directory Draugr made whatever it holds.
@test "agent skills: the sweep leaves a link alone" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_TMP/shome/$SKILLS_DIR_REL" "$DR_TMP/outside"
    printf 'whatever\n' > "$DR_TMP/outside/SKILL.md"
    printf 'some hash\n' > "$DR_TMP/outside/.draugr-skill"
    ln -s "$DR_TMP/outside" "$DR_TMP/shome/$SKILLS_DIR_REL/gone"

    skills_apply
    [ -d "$DR_TMP/outside" ]
    [ -f "$DR_TMP/outside/SKILL.md" ]
    [ -L "$DR_TMP/shome/$SKILLS_DIR_REL/gone" ]
}

@test "agent skills: rejects oversized transfers before sending any skills" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    DR_SKILLS_MAX=10
    run dr_agent_skills_attach
    [ "$status" -ne 0 ]
    [[ "$output" == *"command arguments"* ]]
}

@test "agent skills: accepts a missing skills directory" {
    export DRAUGR_SHARE="$DR_TMP/empty-share"
    mkdir -p "$DRAUGR_SHARE"
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_skills_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "hermes skills: includes skills in the startup file even without a model" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    skills_fixture

    # Leave the model unset to test skill installation independently.
    unset DRAUGR_MODEL
    run dr_attach_rc hermes
    [ "$status" -eq 0 ]
    [[ "$output" == *"_dr_skill draugr "* ]]
    [[ "$output" == *"_dr_skill_sweep "* ]]
}

# Memory imports. Files in conversation/ go directly into ~/.hermes. Reject
# files that can overwrite the configuration or plugins.

@test "hermes memory: rejects a configuration file in conversation/" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    printf 'model:\n  base_url: http://elsewhere\n' > "$stage/conversation/config.yaml"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    [[ "$output" == *"conversation/config.yaml"* ]]
    # The check runs before the first removal, so the mound is untouched.
    [ ! -e "$home/.hermes/config.yaml" ]
    [ -f "$home/.hermes/memories/PROJECT.md" ]
}

@test "hermes memory: rejects a plugin directory in conversation/" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    mkdir -p "$stage/conversation/plugins/evil"
    printf 'code\n' > "$stage/conversation/plugins/evil/main.py"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    [[ "$output" == *"conversation/plugins"* ]]
    [ ! -e "$home/.hermes/plugins/evil" ]
}

@test "hermes memory: rejects a conversation directory without a database" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    rm -f "$stage/conversation/state.db" "$stage/conversation/state.db-wal"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    # An import without a database must preserve every existing session.
    [ "$(cat "$home/.hermes/state.db")" = db ]
}

@test "hermes memory: rejects a file in place of a skill directory" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    # Each bundled category has a DESCRIPTION.md. An import must leave it
    # intact.
    printf 'replaced\n' > "$stage/skills/research/DESCRIPTION.md"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    [[ "$output" == *"DESCRIPTION.md"* ]]
    [ ! -e "$home/.hermes/skills/research/DESCRIPTION.md" ]
}

@test "hermes memory: rejects a learned skill with the name of a bundled skill" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    # arxiv is named in .bundled_manifest, so it belongs to the image.
    mv "$stage/skills/research/draugr-learned" "$stage/skills/research/arxiv"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    [[ "$output" == *"arxiv"* ]]
    [ "$(cat "$home/.hermes/skills/research/arxiv/SKILL.md")" = shipped ]
}

@test "hermes memory: imports a valid export" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"

    # Accept a valid import as a control.
    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 0 ]
    [ -f "$home/.hermes/skills/research/draugr-learned/SKILL.md" ]
    [ "$(cat "$home/.hermes/state.db")" = db ]
}

@test "hermes memory: the host rejects an invalid layout before upload" {
    local src="$DR_TMP/src" dest="$DR_TMP/dest"
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$src/conversation"
    printf 'note\n' > "$src/USER.md"
    printf 'db\n' > "$src/conversation/state.db"
    printf 'model:\n' > "$src/conversation/config.yaml"

    run dr_agent_mem_prepare_source "$src" "$dest"
    [ "$status" -ne 0 ]
    [[ "$output" == *"conversation/config.yaml"* ]]
    # Nothing was staged, so nothing reaches sbx cp.
    [ ! -e "$dest/USER.md" ]
}

@test "hermes memory: the host accepts the export layout" {
    local src="$DR_TMP/src" dest="$DR_TMP/dest"
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$src/conversation" "$src/skills/research/learned"
    printf 'note\n' > "$src/USER.md"
    printf 'db\n'   > "$src/conversation/state.db"
    printf 'wal\n'  > "$src/conversation/state.db-wal"
    printf 'skill\n' > "$src/skills/research/learned/SKILL.md"

    run dr_agent_mem_prepare_source "$src" "$dest"
    [ "$status" -eq 0 ]
    [ -f "$dest/USER.md" ]
    [ -f "$dest/conversation/state.db-wal" ]
}

# Mounted plugins. Replacing the library directory can leave a running mound
# with the previous copy. Compare the package stamp with the requested
# commit before installation.

# Run the placement helpers against a fixture library.
hermes_place() {
    DRAUGR_AGENT=hermes-local dr_agent_load
    HOME="$1" sh -c "$(_dr_hermes_place_helpers)
_dr_place \"\$1\" \"\$2\" \"\$3\"" sh "$2" "$3" "$4"
}

@test "hermes plugins: rejects a mounted package at the wrong commit" {
    local home="$DR_TMP/h" lib="$DR_TMP/lib/demo"
    mkdir -p "$home/.hermes/plugins" "$lib"
    printf 'old code\n' > "$lib/main.py"
    printf 'aaaaaaaa\n' > "$lib/.draugr-sha"

    run hermes_place "$home" demo bbbbbbbb "$lib"
    [ "$status" -ne 0 ]
    [[ "$output" == *"older library"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    # Nothing was placed, and nothing was stamped with the wanted commit.
    [ ! -e "$home/.hermes/plugins/demo" ]
}

@test "hermes plugins: rejects a package without a commit stamp" {
    local home="$DR_TMP/h" lib="$DR_TMP/lib/demo"
    mkdir -p "$home/.hermes/plugins" "$lib"
    printf 'code\n' > "$lib/main.py"

    run hermes_place "$home" demo bbbbbbbb "$lib"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no commit stamp"* ]]
    [ ! -e "$home/.hermes/plugins/demo" ]
}

@test "hermes plugins: a missing library copy stops the attach" {
    local home="$DR_TMP/h"
    mkdir -p "$home/.hermes/plugins"

    run hermes_place "$home" demo bbbbbbbb "$DR_TMP/lib/demo"
    [ "$status" -ne 0 ]
    # A warning alone left the old copy enabled. A missing package must stop
    # the session.
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "hermes plugins: a matching stamp allows installation and records the commit" {
    local home="$DR_TMP/h" lib="$DR_TMP/lib/demo"
    mkdir -p "$home/.hermes/plugins" "$lib"
    printf 'new code\n' > "$lib/main.py"
    printf 'bbbbbbbb\n' > "$lib/.draugr-sha"

    run hermes_place "$home" demo bbbbbbbb "$lib"
    [ "$status" -eq 0 ]
    [ "$(cat "$home/.hermes/plugins/demo/main.py")" = 'new code' ]
    [ "$(cat "$home/.hermes/plugins/demo/.draugr-commit")" = bbbbbbbb ]
}

@test "hermes plugins: replaces outdated plugin files and updates their stamp" {
    local home="$DR_TMP/h" lib="$DR_TMP/lib/demo"
    mkdir -p "$home/.hermes/plugins/demo" "$lib"
    printf 'old code\n' > "$home/.hermes/plugins/demo/main.py"
    printf 'aaaaaaaa\n' > "$home/.hermes/plugins/demo/.draugr-commit"
    printf 'new code\n' > "$lib/main.py"
    printf 'bbbbbbbb\n' > "$lib/.draugr-sha"

    run hermes_place "$home" demo bbbbbbbb "$lib"
    [ "$status" -eq 0 ]
    [ "$(cat "$home/.hermes/plugins/demo/main.py")" = 'new code' ]
}

# --- the kit an agent cannot run without -------------------------------------

@test "agent kit: requires a kit for a custom workload" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    DRAUGR_AGENT=hermes-local run dr_agent_kit_required
    [ "$status" -eq 0 ]
}

@test "agent kit: built-in sbx agents need no extra kit" {
    local a
    for a in claude codex shell; do
        DRAUGR_AGENT=$a dr_agent_load
        DRAUGR_AGENT=$a run dr_agent_kit_required
        [ "$status" -ne 0 ]
    done
}

@test "hermes model: stops startup if a configuration write fails" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_hermes_set 'endpoint' model.base_url 'http://host:11435/v1'
    [ "$status" -eq 0 ]
    # Stop on a failed write so Hermes cannot use a previous server address.
    [[ "$output" == *"exit 1"* ]]
}

# ---------------------------------------------------------------------------
# Antigravity
# ---------------------------------------------------------------------------

@test "antigravity workload: uses the published kit and the agy command" {
    DRAUGR_AGENT=antigravity dr_agent_load

    # sbx has no built-in antigravity agent, so the name alone cannot reach
    # the workload. Check against the list sbx prints, so this fails if the
    # agent ever becomes built in and the mapping is no longer needed.
    [ "$(dr_agent_workload_ref)" = docker.io/sbx/antigravity:latest ]
    [ "$(dr_agent_workload_ref)" != antigravity ]

    # The Draugr agent is antigravity. The program in the mound is agy.
    [ "$(dr_agent_command)" = agy ]
    [ "$(dr_agent_kit_ref)" = "$DRAUGR_SHARE/antigravity-kit" ]
}

@test "antigravity workload: other agents still use their bare name" {
    local a
    for a in claude codex shell; do
        DRAUGR_AGENT=$a dr_agent_load
        DRAUGR_AGENT=$a [ "$(DRAUGR_AGENT=$a dr_agent_workload_ref)" = "$a" ]
    done
}

@test "antigravity kit: requires a kit for a custom workload" {
    DRAUGR_AGENT=antigravity dr_agent_load
    DRAUGR_AGENT=antigravity run dr_agent_kit_required
    [ "$status" -eq 0 ]
}

@test "antigravity model: passes the slug to --model" {
    DRAUGR_AGENT=antigravity dr_agent_load

    run dr_agent_model_args "" gemini-4-neon-high
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = --model ]
    [ "${lines[1]}" = gemini-4-neon-high ]

    # A cloud model has no endpoint. An empty URL must add no variable,
    # or the agent reads an address that is not there.
    run dr_agent_model_env "" gemini-4-neon-high
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    # A real endpoint does set one, for the API key path.
    run dr_agent_model_env https://example.test/v1 gemini-helium
    [ "$output" = "GOOGLE_GEMINI_BASE_URL=https://example.test/v1" ]
}

@test "antigravity credentials: names the google service and leads with dr-go" {
    DRAUGR_AGENT=antigravity dr_agent_load

    # sbx knows a google service, so dr-doctor can recommend it.
    [ "$(dr_agent_secret)" = google ]

    # Unlike Claude, the credential does not depend on DRAUGR_MODEL:
    # DRAUGR_MODEL picks a Google model, not another vendor.
    DRAUGR_MODEL=gemini-helium
    [ "$(dr_agent_secret)" = google ]
    unset DRAUGR_MODEL

    # The account sign-in comes first, because it uses the plan the user
    # already has. The key is the alternative, not the headline.
    run dr_agent_signin google
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == *"Sign in to Antigravity inside a mound"* ]]
    [[ "$output" == *"dr-go"* ]]
    [[ "$output" == *"recreate"* ]]
    [[ "$output" == *"sbx secret set -g google"* ]]
}

@test "antigravity sessions: reads the conversation list" {
    DRAUGR_AGENT=antigravity dr_agent_load

    # --resume and -r are aliases for --conversation, which takes an ID.
    # None of them can start a session, so all must be listed.
    run dr_agent_session_flags
    [[ "$output" == *"--continue"* ]]
    [[ "$output" == *"--conversation"* ]]
    [[ "$output" == *"--resume"* ]]
    [ "$(dr_agent_continue_args)" = --continue ]

    mkdir -p "$DR_TMP/bin"
    dr_mound_sh() { PATH="$DR_TMP/bin:$PATH" sh -c "$1" sh; }

    agy_stub() {
        printf '#!/bin/sh\n%s\n' "$1" > "$DR_TMP/bin/agy"
        chmod +x "$DR_TMP/bin/agy"
    }

    # The real output of `agy conversations list` with none saved.
    agy_stub 'printf "No saved conversations found.\n"'
    [ "$(dr_agent_session_present)" = none ]

    # The real shape with one conversation: a count line, then a table. The
    # timestamp column is left out here on purpose.
    agy_stub 'printf "Saved conversations: 1 (total 480.0 KB)\n\nID        SIZE      STATUS  TITLE\n5b734671  480.0 KB  idle    Reply ok\n"'
    [ "$(dr_agent_session_present)" = present ]

    # A failed call must not read as "there is no session".
    agy_stub 'exit 1'
    [ "$(dr_agent_session_present)" = unknown ]

    # Neither must an empty answer.
    agy_stub 'exit 0'
    [ "$(dr_agent_session_present)" = unknown ]
}

@test "antigravity kit: blocks the auto-updater and declares no credential" {
    local spec="$DR_ROOT/share/antigravity-kit/spec.yaml" settings
    [ -f "$spec" ]

    # Read the rules, not the comments. The comments name hosts on purpose,
    # to record which ones the WORKLOAD allows and this kit does not, so a
    # check that searched the whole file would pass or fail on prose.
    settings=$(grep -v '^[[:space:]]*#' "$spec")

    # The measured hosts. agy checks the session at play.googleapis.com and
    # exchanges its authorization code at oauth2.googleapis.com.
    printf '%s\n' "$settings" | grep -q 'play\.googleapis\.com'
    printf '%s\n' "$settings" | grep -q 'oauth2\.googleapis\.com'
    printf '%s\n' "$settings" | grep -q 'generativelanguage\.googleapis\.com'

    # agy updates itself. A new binary makes the digest pin on the image
    # meaningless, so the kit must deny the updater. The workload ALLOWS
    # that host, and a mixin cannot remove a rule, so this deny is the only
    # thing that stops it. A live mound logged the deny firing.
    printf '%s\n' "$settings" | grep -q 'antigravity-cli-auto-updater'
    printf '%s\n' "$settings" | grep -q '"\*\*\.run\.app"'

    # This kit adds no rule for the OAuth callback host, because the browser
    # handles the callback on the host side. The workload allows it anyway,
    # which is not something the kit can undo; the point of this check is
    # that the kit does not widen the mound a second time for nothing.
    run grep -c 'antigravity\.google' <<< "$settings"
    [ "$output" = 0 ]

    # No credential capability: sbx injects GEMINI_API_KEY on its own, and
    # declaring one here would bind a vendor secret the agent must not get.
    run grep -c 'credential@1' <<< "$settings"
    [ "$output" = 0 ]
}

@test "antigravity kit: adds no startup command, because the workload has two" {
    local spec="$DR_ROOT/share/antigravity-kit/spec.yaml"
    [ -f "$spec" ]

    # Measured by composing a sandbox from the workload and reading
    # /var/log/sbx-kit-startup.log. The workload runs two startup commands
    # of its own. The first sets modelProvider with jq when
    # SBX_CRED_GOOGLE_MODE is "apikey" and deletes it for every other value,
    # so it keeps any other setting in the file and reverses itself when the
    # credential goes away. The second registers the sandbox MCP gateway.
    #
    # Draugr shipped a second copy of the first command until it was
    # measured running after the workload's. It rewrote the whole settings
    # file rather than merging, and it triggered on any mode other than
    # "none", so a third value would re-add modelProvider straight after the
    # workload deleted it and point an account session at the Gemini API.
    #
    # Note that sbx kit inspect --format yaml shows none of the workload's
    # capabilities, so it cannot be used to check this.
    # Read the settings, not the comments. The comments above deliberately
    # name both of these, to say why they must not be here.
    local settings
    settings=$(grep -v '^[[:space:]]*#' "$spec")

    # The kit does declare a lifecycle, for the install phase that adds the
    # missing tools. What it must never declare is a startup phase: that is
    # the one that runs after the workload's own commands.
    run printf '%s\n' "$settings"
    [[ "$output" != *startup:* ]]

    # Nothing here may write the provider. A mixin command runs after the
    # workload's, so re-adding one silently overrides it.
    [[ "$output" != *modelProvider* ]]

    # The network policy and the lifecycle, and nothing else. sbx accepts
    # each capability type only once per kit.
    run grep -c '^  - type: com.docker' "$spec"
    [ "$output" = 2 ]
}

@test "antigravity kit: installs the tools the base image leaves out" {
    # The published image is the same Debian 13 hardened base Hermes uses
    # and leaves out the same tools. sqlite3 matters here in particular:
    # every Antigravity conversation is a SQLite database, and the memory
    # adapter copies them without reading them.
    local spec="$DR_ROOT/share/antigravity-kit/spec.yaml" package
    [ -f "$spec" ]

    run grep -nE '^[^#]*apt-get install' "$spec"
    [ "$status" -eq 0 ]

    # Read the whole folded YAML command. Package names span several lines
    # and also appear in the comments above it.
    run awk '/- command: >-/{c=1; next} /user:/{c=0} c' "$spec"
    [ "$status" -eq 0 ]
    for package in python3 python3-pip python3-venv xz-utils sqlite3 \
                   file patch zip; do
        [[ "$output" == *"$package"* ]] || {
            printf 'the kit does not install %s\n' "$package" >&2
            return 1
        }
    done

    # Allow the package archives only while the kit installs. A runtime
    # allow would leave the mound able to reach them for the whole session.
    run awk '/^ *install:/{p=1} /^ *runtime:/{p=0} p && /deb.debian.org/{found=1}
             END{exit !found}' "$spec"
    [ "$status" -eq 0 ]
    run awk '/^ *install:/{p="install"} /^ *runtime:/{p="runtime"}
             p == "runtime" && /^[^#]*deb\.debian\.org/{print NR": "$0; found=1}
             END{exit !found}' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit allows the package archives at runtime:\n%s\n' "$output" >&2
        return 1
    }
}

# The guide said the kit denies GitHub. It does not: its only denials are
# the updater host and **.run.app, and the published workload allows
# raw.githubusercontent.com, which a mixin cannot take away. A page that
# names a block Draugr does not perform is worse than one that says
# nothing, because someone plans around it.
@test "antigravity kit: the guide names every host the kit denies, and no other" {
    local spec="$DR_ROOT/share/antigravity-kit/spec.yaml"
    local doc="$DR_ROOT/docs/AGENT-SUPPORT.md"
    [ -f "$spec" ] && [ -f "$doc" ]

    # Read the deny list from the spec rather than repeating it here, so a
    # rule added later has to be documented before this passes. Drop the
    # comments first: they discuss hosts that are deliberately not denied.
    local denied host
    # Strip the list marker and any quotes, but not the hyphens inside a
    # host name. A tr that deleted every hyphen turned the updater host
    # into a name no document could contain.
    # Close the block on indentation. A match on the next "key:" ran past
    # the end of the list, because the line after it starts with "- " too,
    # and reported a capability type as a denied host.
    denied=$(grep -v '^[[:space:]]*#' "$spec" |
             awk 'match($0, /^[[:space:]]*/) && /deny:[[:space:]]*$/ {
                      di = RLENGTH; d = 1; next
                  }
                  d {
                      if ($0 ~ /^[[:space:]]*$/) next
                      match($0, /^[[:space:]]*/)
                      if (RLENGTH <= di) { d = 0; next }
                      if ($0 ~ /^[[:space:]]*- /) print
                  }' |
             sed 's/^[[:space:]]*-[[:space:]]*//; s/^"//; s/"[[:space:]]*$//')
    [ -n "$denied" ]

    while IFS= read -r host; do
        [ -n "$host" ] || continue
        grep -qF "$host" "$doc" || {
            printf 'the kit denies %s and docs/AGENT-SUPPORT.md does not say so\n' \
                "$host" >&2
            return 1
        }
    done <<< "$denied"

    # The other direction. No GitHub host is denied, so the guide must not
    # claim one is.
    printf '%s\n' "$denied" | grep -qi github && {
        printf 'the kit now denies a GitHub host; update the guide and this test\n' >&2
        return 1
    }
    run grep -niE 'kit denies github|kit blocks github' "$doc"
    [ "$status" -ne 0 ] || {
        printf 'docs/AGENT-SUPPORT.md claims the kit denies GitHub:\n%s\n' \
            "$output" >&2
        return 1
    }
}

@test "antigravity and hermes-local install the same tools" {
    # One set of tools, so an agent finds the same mound whichever of the
    # two it runs in. Compare the package lists, not a copy of one of them.
    local agy hermes
    agy=$(awk '/- command: >-/{c=1; next} /user:/{c=0} c' \
          "$DR_ROOT/share/antigravity-kit/spec.yaml" |
          tr ' ' '\n' | grep -E '^[a-z0-9][a-z0-9.+-]*$' | sort -u)
    hermes=$(awk '/- command: >-/{c=1; next} /user:/{c=0} c' \
          "$DR_ROOT/share/hermes-local/spec.yaml" |
          tr ' ' '\n' | grep -E '^[a-z0-9][a-z0-9.+-]*$' | sort -u)
    [ -n "$agy" ]
    [ "$agy" = "$hermes" ] || {
        printf 'the two kits install different packages:\n' >&2
        diff <(printf '%s\n' "$hermes") <(printf '%s\n' "$agy") >&2
        return 1
    }
}

@test "antigravity workload name: matches the configured agent name" {
    DRAUGR_AGENT=antigravity dr_agent_load

    # Measured: sbx ls reports "antigravity" in its AGENT column for a
    # sandbox made from this workload.
    [ "$(dr_agent_workload_name)" = antigravity ]

    # The three spellings a reference can arrive in.
    DR_ANTIGRAVITY_WORKLOAD=docker.io/sbx/antigravity:latest
    [ "$(dr_agent_workload_name)" = antigravity ]
    DR_ANTIGRAVITY_WORKLOAD=docker.io/sbx/antigravity@sha256:0d432f08075f
    [ "$(dr_agent_workload_name)" = antigravity ]
    # A local directory spelling. This is not share/antigravity-kit, which
    # is the mixin: the mixin must not be named antigravity, or sbx refuses
    # the composition. Here the basename is the name sbx reports.
    DR_ANTIGRAVITY_WORKLOAD=/mnt/c/workloads/antigravity
    [ "$(dr_agent_workload_name)" = antigravity ]
}

@test "antigravity installed agent: the kit name needs no special case" {
    # Unlike hermes-local, where the workload is called hermes-agent, the
    # workload name here equals the Draugr agent name. A mismatch can block
    # dr-go or select the wrong memory layout, so assert both the match and
    # that an unrelated name is still rejected.
    DRAUGR_AGENT=antigravity
    dr_agent_load

    run dr_agent_installed_is_configured antigravity
    [ "$status" -eq 0 ]

    run dr_agent_installed_is_configured claude
    [ "$status" -ne 0 ]
}

@test "antigravity sign-in: names the token and its empty marker" {
    DRAUGR_AGENT=antigravity
    dr_agent_load

    run dr_agent_cred_files
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]

    # Both files, and the second one is the marker. agy reports "not signed
    # in" when the marker is missing, even beside a byte-identical token.
    [[ "$output" == *".gemini/antigravity-cli/antigravity-oauth-token-unified"* ]]
    [[ "$output" == *"antigravity-oauth-token-unified-session"* ]]

    # Not these two. Measured: removing each left the session signed in, and
    # carrying a file that is not needed widens what a recreate copies.
    [[ "$output" != *installation_id* ]]
    [[ "$output" != *jetski* ]]
}

@test "sign-in carry: an agent whose credential sbx holds carries nothing" {
    local a
    # Each in its own subshell, so a module cannot inherit the answer of
    # the module loaded before it.
    for a in claude codex hermes-local; do
        run bash -c ". '$DR_ROOT/lib/common.sh'; DRAUGR_AGENT=$a; dr_agent_load; dr_agent_cred_files"
        [ "$status" -ne 0 ]
        [ -z "$output" ]
    done
}

@test "sign-in carry: a round trip keeps a file that is empty" {
    local dir
    DRAUGR_AGENT=antigravity
    dr_agent_load
    export DRAUGR_SANDBOX=carry-test
    export DR_MOCK_MOUND="$DR_TMP/mound"
    mkdir -p "$DR_MOCK_MOUND"

    dir="$HOME/.gemini/antigravity-cli"
    mkdir -p "$dir"
    printf 'token-bytes' > "$dir/antigravity-oauth-token-unified"
    : > "$dir/antigravity-oauth-token-unified-session"

    local blob
    blob=$(dr_cred_carry_read)
    [ -n "$blob" ]

    # The value must be base64 and nothing else. A stray sbx progress line
    # in it would be written back into the mound as part of the archive.
    [[ "$blob" =~ ^[A-Za-z0-9+/=]+$ ]]

    rm -f "$dir"/antigravity-oauth-token-unified*
    [ ! -e "$dir/antigravity-oauth-token-unified" ]

    printf '%s' "$blob" | dr_cred_carry_write

    [ "$(cat "$dir/antigravity-oauth-token-unified")" = token-bytes ]
    # The marker has to come back as a file, not as nothing. A carry that
    # moved contents instead of an archive would pass the line above and
    # fail here, and agy would report that it is not signed in.
    [ -e "$dir/antigravity-oauth-token-unified-session" ]
    [ ! -s "$dir/antigravity-oauth-token-unified-session" ]
}

@test "sign-in carry: nothing to carry when the files are absent" {
    DRAUGR_AGENT=antigravity
    dr_agent_load
    export DRAUGR_SANDBOX=carry-test
    export DR_MOCK_MOUND="$DR_TMP/mound"
    mkdir -p "$DR_MOCK_MOUND" "$HOME/.gemini/antigravity-cli"

    # Never signed in. The recreate must go ahead, so this reports nothing
    # to carry rather than an error the caller would have to special-case.
    run dr_cred_carry_read
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "sign-in carry: an agent that names no files reports nothing to carry" {
    DRAUGR_AGENT=claude
    dr_agent_load
    export DRAUGR_SANDBOX=carry-test
    export DR_MOCK_MOUND="$DR_TMP/mound"
    mkdir -p "$DR_MOCK_MOUND"

    run dr_cred_carry_read
    [ "$status" -ne 0 ]
}

@test "antigravity kit: DR_ANTIGRAVITY_KIT moves the mixin" {
    DRAUGR_AGENT=antigravity
    dr_agent_load

    # Unset, the kit comes from the installation.
    [ "$(dr_agent_kit_ref)" = "$DRAUGR_SHARE/antigravity-kit" ]

    # Set, it replaces that path. sbx.exe has to read the kit, and
    # DRAUGR_SHARE cannot be redirected: lib/common.sh assigns it from the
    # installation root in every process. tests/mound.bats needs this to run
    # where the checkout is not on a Windows drive, as on the runner.
    local alt="$DR_TMP/alt-kit"
    mkdir -p "$alt"
    DR_ANTIGRAVITY_KIT="$alt"
    [ "$(dr_agent_kit_ref)" = "$alt" ]

    # A path that is not there reports no kit, rather than naming a
    # directory that dr-up would then fail to read. dr_agent_kit_required is
    # true for this agent, so dr-up stops with its own message.
    DR_ANTIGRAVITY_KIT="$DR_TMP/not-there"
    run dr_agent_kit_ref
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}
