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

@test "agent kit: the hermes-local kit never configures the agent" {
    # It used to write the endpoint into config.yaml from a startup command.
    # That ran with the address the mound was BUILT with, which goes stale
    # when WSL restarts, so the writing moved to the attach file. A kit that
    # writes it again would reintroduce the stale address.
    #
    # The kit does carry a lifecycle now, to install the packages the image
    # leaves out. That is the install phase, which runs once and configures
    # nothing. A startup command is the thing to keep out.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*(hermes config set|^ *startup:)' "$spec"
    [ "$status" -ne 0 ] || {
        printf 'the kit configures the agent again:\n%s\n' "$output" >&2
        return 1
    }
}

@test "agent kit: the hermes-local kit installs python3" {
    # The published image has no python3 and no pip, which both the Claude
    # and the Codex images carry. An agent without them cannot write a
    # throwaway script, so a Hermes mound was not a usable one.
    local spec="$DR_ROOT/share/hermes-local/spec.yaml"
    run grep -nE '^[^#]*apt-get install' "$spec"
    [ "$status" -eq 0 ]

    # The command is a folded YAML scalar, so the package names sit on their
    # own lines. Read the command body, and only that: the lifecycle
    # description says "Install python3" too, and matching that would let a
    # test pass for a kit that installs nothing of the sort.
    run awk '/- command: >-/{c=1; next} /user:/{c=0} c' "$spec"
    [ "$status" -eq 0 ]
    [[ "$output" == *python3* ]]

    # The packages are fetched in the install phase, so the archives have to
    # be reachable then, and only then.
    run awk '/^ *install:/{p=1} /^ *runtime:/{p=0} p && /deb.debian.org/{found=1}
             END{exit !found}' "$spec"
    [ "$status" -eq 0 ]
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

@test "agent kit: the hermes-local kit adds no runtime allow rule" {
    # The model endpoint's allow belongs in DRAUGR_WSL_REACH, next to every
    # other rule the project has, where dr-policy shows it. An allow hidden
    # in the kit would be the one rule dr-policy could not explain.
    #
    # The install phase is different: nothing it reaches is available to the
    # agent, so dr-policy has nothing to explain about it. The check is
    # therefore about the runtime phase only, and an allow moved from the
    # install block into the runtime block still has to fail it.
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
    [[ "$output" == *hermes-local* ]]
    [[ "$output" != *default* ]]

    # dr_kit_reserved_names needs every module, so that list is different
    # and must keep hermes-local in it.
    run dr_agent_known
    [[ "$output" == *hermes-local* ]]
}

# ---------------------------------------------------------------------------
# Hermes Agent memory
#
# The script that runs in the mound is run here directly against a fixture
# home, under the same POSIX sh the mound uses. That tests the rules it
# applies, rather than a stand-in for them.
# ---------------------------------------------------------------------------

# Build a home that looks like a mound's: notes, one shipped skill, one
# learned skill, a lock file, and a session store with a write-ahead log.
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

@test "hermes memory: the packed tree keeps notes, learned skills and the store apart" {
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

@test "hermes memory: the export leaves the shipped skills behind" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # arxiv is named in .bundled_manifest, so the image supplies it in the
    # mound that receives the import. Carrying it would move 3.7 MB of files
    # that are already there.
    [ ! -e "$stage/skills/research/arxiv" ]
    run find "$stage/skills" -mindepth 2 -maxdepth 2 -type d
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
}

@test "hermes memory: without the manifest no skill is carried at all" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    rm -f "$home/.hermes/skills/.bundled_manifest"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Every skill looks learned when nothing says which were shipped. Naming
    # none is the safe answer; naming all of them would move the whole tree.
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

@test "hermes memory: off carries the notes and no conversation" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack off "$home" "$stage"
    [ "$status" -eq 0 ]

    [ -f "$stage/USER.md" ]
    [ ! -e "$stage/conversation" ]
}

@test "hermes memory: a note named like one of the trees stops the export" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage" name
    for name in skills conversation; do
        rm -rf "$home" "$stage"
        mkdir -p "$home"
        hermes_fixture "$home"
        printf 'not a tree\n' > "$home/.hermes/memories/$name"

        run hermes_run pack newest "$home" "$stage"
        # An import reads those two names as trees, so the file would be
        # treated as one. Refuse rather than move it into the wrong place.
        [ "$status" -eq 3 ]
        [[ "$output" == *"$name"* ]]
    done
}

@test "hermes memory: the listed hashes name the packed paths, not the mound paths" {
    local home="$DR_TMP/mound"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run list newest "$home"
    [ "$status" -eq 0 ]

    # dr-mem compares this list before and after the copy, so the names have
    # to match the packed tree for the comparison to mean anything.
    [[ "$output" == *"  USER.md"* ]]
    [[ "$output" == *"  skills/research/draugr-learned/SKILL.md"* ]]
    [[ "$output" == *"  conversation/state.db"* ]]
    [[ "$output" != *"/home/agent"* ]]
    # Five files: two notes, one learned skill, the store and its log.
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 5 ]
}

@test "hermes memory: import merges learned skills into the shipped tree" {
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

    # The learned skill returns and the shipped one survives: the import adds
    # to the skill tree, it does not replace it.
    [ -f "$home/.hermes/skills/research/draugr-learned/SKILL.md" ]
    [ -f "$home/.hermes/skills/research/arxiv/SKILL.md" ]
    # The notes are replaced by the export's copy.
    [ "$(cat "$home/.hermes/memories/USER.md")" = 'Favourite colour is ultramarine.' ]
    [ -f "$home/.hermes/memories/PROJECT.md" ]
}

@test "hermes memory: import drops the write-ahead log of the store it replaces" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"

    # A -shm and a -wal left from the database that was there before.
    printf 'stale\n' > "$home/.hermes/state.db-shm"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # SQLite reads a -shm against the database beside it, so one left from
    # another database would be read against the imported one.
    [ ! -e "$home/.hermes/state.db-shm" ]
    [ "$(cat "$home/.hermes/state.db-wal")" = wal ]
}

@test "hermes memory: present answers for notes, learned skills or a store" {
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

@test "hermes sessions: presence reads the store, not the empty directory" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # ~/.hermes/sessions exists in the image and stays empty: every session
    # is in state.db. A directory test there answers "none" for a mound that
    # holds a conversation, and dr-go would then drop --continue from every
    # session this agent starts.
    run grep -nE '^[^#]*hermes/sessions' "$DR_ROOT/lib/agents/hermes-local.sh"
    [ "$status" -ne 0 ]

    # Run the script the mound would run, against a stand-in for the agent,
    # so the three answers come out of the real parsing and not a stub of it.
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

@test "hermes memory: the directories it names are the ones Hermes uses" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    DR_MOUND_HOME=/home/agent

    # dr-mem creates the PARENT of mem_dir and copies into it, so naming
    # ~/.hermes itself there would replace the config and the store with it.
    [ "$(dr_agent_mem_dir /repo)" = /home/agent/.hermes/memories ]
    [ "$(dr_agent_mem_survey)" = /home/agent/.hermes ]
    [ "$(dr_agent_mem_transcript_paths)" = conversation ]
}

@test "hermes plugins: supported, but never through the agent's own CLI" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # Draugr builds the library itself, so dr-plugin must not refuse.
    run dr_agent_plugin_supported
    [ "$status" -eq 0 ]

    # The verbs stay unimplemented on purpose. Every one of them ends in the
    # missing plugin runtime, and an install that fails partway through is
    # worse than one that never starts. dr-plugin reaches lib/plugins/hermes.sh
    # instead, which places the directory and writes the enabled list.
    run dr_agent_plugin_cli list
    [ "$status" -ne 0 ]
    run dr_agent_plugin_cache_var
    [ "$status" -ne 0 ]

    # Hermes reads its plugins from one fixed directory, so a read-only
    # mount cannot deliver them and there is no seed variable to give.
    run dr_agent_plugin_seed_var
    [ "$status" -ne 0 ]

    # dr-plugin has to reach that implementation before it reaches the
    # Claude layout, or a Hermes project falls through to the wrong one.
    run grep -n 'lib/plugins/hermes.sh' "$DR_ROOT/bin/dr-plugin"
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# The Hermes persona
#
# A persona is pushed, never pulled. These tests run the lines the module
# generates, so they check the bytes that reach the mound and not a
# description of them.
# ---------------------------------------------------------------------------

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

@test "hermes persona: no file on the host writes nothing in the mound" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # The file's existence is the only switch, so someone who keeps none must
    # not get a line in the attach file at all.
    run dr_agent_persona_setup
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "hermes persona: the file is pushed to the agent's own path" {
    run persona_lines 'You are terse.'
    [ "$status" -eq 0 ]

    # ~/.hermes/SOUL.md is where Hermes reads it, and $HOME is left for the
    # mound to expand, because the host does not share the agent's home.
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

@test "hermes persona: prose that would break a quoted line survives" {
    # Every one of these is why the file is encoded rather than quoted: a
    # single quote ends a quoted string, a %s is read by a later printf, and
    # a lone delimiter word would end a heredoc early.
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

@test "hermes persona: an unreasonably large file is refused" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_CONFIG_USER/hermes-local"

    # The whole file becomes one command argument, so there has to be a limit.
    DR_HERMES_PERSONA_MAX=64
    printf '%0.sx' $(seq 1 200) > "$DR_CONFIG_USER/hermes-local/SOUL.md"

    run dr_agent_persona_setup
    [ "$status" -ne 0 ]
    [[ "$output" != *'base64 -d'* ]]
}

@test "hermes persona: the memory export still leaves SOUL.md in the mound" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"

    run hermes_run pack newest "$home" "$stage"
    [ "$status" -eq 0 ]

    # Pushed, never pulled: if the export carried it back, one mound's edit
    # would travel to every other mound on the next import.
    [ ! -e "$stage/SOUL.md" ]
    [ -f "$home/.hermes/SOUL.md" ]
}

@test "agent persona: the agents that read the repository push nothing" {
    local agent
    for agent in claude codex; do
        # Each module in its own shell: a module that omits the function
        # would otherwise inherit the Hermes one and push a Hermes persona.
        run bash -c ". '$DR_ROOT/lib/common.sh' >/dev/null 2>&1
                     DRAUGR_AGENT=$agent dr_agent_load
                     dr_agent_persona_setup"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
    done
}

@test "dr-status: names the persona that will reach the mound" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO" || return 1

    # With no file of your own, the report offers the path to put one at,
    # because an empty answer would look like the feature does not exist.
    DRAUGR_AGENT=hermes-local run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *persona* ]]
    [[ "$output" == *"hermes-local/SOUL.md"* ]]
    [[ "$output" == *"the agent's own"* ]]

    # With one, it names the file that is in force instead.
    mkdir -p "$DR_CONFIG_USER/hermes-local"
    printf 'You are terse.\n' > "$DR_CONFIG_USER/hermes-local/SOUL.md"
    DRAUGR_AGENT=hermes-local run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"hermes-local/SOUL.md"* ]]
    [[ "$output" != *"the agent's own"* ]]

    # An agent that reads the repository has no persona file, so the row
    # must not appear at all rather than appear empty.
    DRAUGR_AGENT=claude run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *persona* ]]
}

@test "hermes persona: the attach file carries the persona, with no model set" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    mkdir -p "$DR_CONFIG_USER/hermes-local"
    printf 'You are terse.\n' > "$DR_CONFIG_USER/hermes-local/SOUL.md"

    # No DRAUGR_MODEL here on purpose. The persona is not part of the model
    # setup, so it must reach the mound without one, and the whole feature
    # depends on dr_attach_rc making the call at all.
    unset DRAUGR_MODEL
    run dr_attach_rc hermes
    [ "$status" -eq 0 ]
    [[ "$output" == *'base64 -d > "$HOME/.hermes/SOUL.md"'* ]]

    # It has to come before the agent's own command, or the agent reads the
    # persona that was there before.
    local persona_line agent_line
    persona_line=$(printf '%s\n' "$output" | grep -n 'base64 -d' | head -1 | cut -d: -f1)
    agent_line=$(printf '%s\n' "$output" | grep -n '^exec \|^hermes' | tail -1 | cut -d: -f1)
    if [ -n "$agent_line" ]; then
        [ "$persona_line" -lt "$agent_line" ]
    fi
}

@test "hermes host memory: finds a WSL install, and names where it looked" {
    DRAUGR_AGENT=hermes-local dr_agent_load

    # With no install on the host, the hint has to say where it looked.
    # Otherwise the failure reads as "you have nothing", which is a
    # different statement from "nobody looked in the right place".
    run dr_agent_mem_host_dir /repo
    [ "$status" -eq 1 ]
    run dr_agent_mem_host_hint /repo
    [[ "$output" == *'.hermes/memories'* ]]

    # With one, the directory is found. Hermes keeps memory globally, so the
    # repository makes no difference to the answer, and two different
    # repositories must resolve to the same place.
    mkdir -p "$HOME/.hermes/memories"
    run dr_agent_mem_host_dir /repo
    [ "$status" -eq 0 ]
    [ "$output" = "$HOME/.hermes/memories" ]
    run dr_agent_mem_host_dir /another/repo
    [ "$output" = "$HOME/.hermes/memories" ]
}


# --- is this a name that can run? -------------------------------------------
#
# DRAUGR_AGENT reaches sbx verbatim, so a misspelling used to surface only at
# creation, after dr-init had written it into .draugr.conf and the user had
# committed it. The cost matters as much as the answer: the sbx query must
# not run for a name DR_AGENTS already holds.

@test "agent name: every name Draugr lists is accepted" {
    local agent
    for agent in "${DR_AGENTS[@]}"; do
        run dr_agent_name_valid "$agent"
        [ "$status" -eq 0 ] || { printf 'refused: %s\n' "$agent" >&2; return 1; }
    done
}

@test "agent name: a known name costs no sbx query" {
    # The mock logs every call. A lookup for a name already in the list
    # would add 200ms to each command for nothing.
    : > "$DR_MOCK_LOG"
    run dr_agent_name_valid claude
    [ "$status" -eq 0 ]
    run grep -c . "$DR_MOCK_LOG"
    [ "$output" = 0 ]
}

@test "agent name: a bare word nothing knows is refused" {
    run dr_agent_name_valid hermer-local
    [ "$status" -ne 0 ]
    # It did ask sbx before calling the name wrong.
    run grep -c 'create --help' "$DR_MOCK_LOG"
    [ "$output" -ge 1 ]
}

@test "agent name: a name only sbx knows is accepted" {
    # DR_AGENTS is a snapshot of sbx create --help and goes stale between
    # sbx releases. A new agent must work without a Draugr release.
    export DR_MOCK_AGENTS="claude, codex, brandnew"
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]
}

@test "agent name: a kit reference passes through" {
    # sbx accepts a kit reference wherever it accepts an agent name, and
    # hermes-local works that way itself. None of these may be refused.
    local ref
    for ref in docker.io/sbx/hermes-agent:latest ./my-kit ../my-kit.zip \
               myorg/kit git.example.com/a/b.git; do
        run dr_agent_name_valid "$ref"
        [ "$status" -eq 0 ] || { printf 'refused: %s\n' "$ref" >&2; return 1; }
    done
}

@test "agent name: a question Draugr cannot ask accepts the name" {
    # An sbx that cannot answer is no reason to block a command. sbx gives
    # its own error moments later, and a Draugr that guessed here would
    # refuse a name that works.
    export DR_MOCK_AGENTS=
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]

    # The same when sbx is not installed at all. Stub the lookup rather than
    # point DRAUGR_SBX at nothing: dr_find_sbx falls back to PATH and then to
    # LOCALAPPDATA, so on this machine a bad DRAUGR_SBX still finds real sbx
    # and the test would pass for the wrong reason.
    dr_find_sbx() { return 1; }
    run dr_agent_name_valid brandnew
    [ "$status" -eq 0 ]
}

@test "agent name: an empty value is not a typo" {
    # dr_agent_load reads ${DRAUGR_AGENT:-claude}, so unset and empty
    # already mean Claude Code.
    run dr_agent_name_valid ""
    [ "$status" -eq 0 ]
}

@test "agent name: the suggestion names the near miss" {
    run dr_agent_name_suggest hermer-local
    [ "$output" = hermes-local ]

    # Nothing to suggest rather than a wrong guess.
    run dr_agent_name_suggest zzzzzz
    [ -z "$output" ]

    # Too short to match on, so no suggestion instead of every name.
    run dr_agent_name_suggest ab
    [ -z "$output" ]
}

@test "agent name: the check stops the command and names the fix" {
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


# --- the program to run in the mound ----------------------------------------
#
# dr-go used to run $DRAUGR_AGENT, which holds only while the Draugr name and
# the program's name are the same word. hermes-local ships a program called
# hermes, and the session ended with "bash: hermes-local: command not found".

@test "agent command: hermes-local runs a program with another name" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    local cmd; cmd=$(DRAUGR_AGENT=hermes-local dr_agent_command)
    # The whole point: not the agent's own name.
    [ "$cmd" != hermes-local ]
    # The program the published image installs at /usr/local/bin.
    [ "$cmd" = hermes ]
}

@test "agent command: every other agent runs its own name" {
    local agent cmd
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        cmd=$(DRAUGR_AGENT=$agent dr_agent_command)
        [ "$cmd" = "$agent" ] || {
            printf '%s runs %s\n' "$agent" "$cmd" >&2; return 1
        }
    done
}


# --- an agent that cannot work without a model ------------------------------
#
# dr-doctor checked the model settings only when DRAUGR_MODEL was set, so an
# agent that needs one and had none was never checked at all. The mound came
# up pointed at the model its image names, with no credential for it, and the
# only sign was the agent's own banner once a session had started.

@test "agent model: only an agent with no vendor requires one" {
    local agent
    # With a vendor behind it, an unset DRAUGR_MODEL is the normal case.
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        if DRAUGR_MODEL= DRAUGR_AGENT=$agent dr_agent_model_required; then
            printf '%s should not require a model\n' "$agent" >&2
            return 1
        fi
    done

    # hermes-local has no sign-in and no key, so without a model there is
    # nothing for it to talk to.
    DRAUGR_AGENT=hermes-local dr_agent_load
    DRAUGR_MODEL= DRAUGR_AGENT=hermes-local dr_agent_model_required
}


# --- Draugr's own skills in the mound ---------------------------------------
#
# sbx mounts the shared store for the agents it installs. Measured in a Hermes
# mound: /home/agent/.claude/skills does not exist, so Draugr's skills never
# arrived at all. Hermes reads ~/.hermes/skills, where a directory holding
# SKILL.md loads as source=local and enabled with nothing to register.

skills_fixture() {
    export DRAUGR_SHARE="$DR_TMP/share"
    mkdir -p "$DRAUGR_SHARE/skills/draugr" "$DRAUGR_SHARE/skills/draugr-kit"
    printf -- '---\nname: draugr\n---\n\nbody one\n' \
        > "$DRAUGR_SHARE/skills/draugr/SKILL.md"
    printf -- '---\nname: draugr-kit\n---\n\nbody two\n' \
        > "$DRAUGR_SHARE/skills/draugr-kit/SKILL.md"
}

@test "agent skills: the agents sbx mounts the store for are sent nothing" {
    local agent out
    for agent in claude codex opencode shell; do
        DRAUGR_AGENT=$agent dr_agent_load
        out=$(DRAUGR_AGENT=$agent dr_agent_skills_attach) || return 1
        [ -z "$out" ] || { printf '%s was sent skills\n' "$agent" >&2; return 1; }
    done
}

@test "agent skills: hermes-local is sent every shipped skill" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [ -n "$out" ]
    # One placement line per skill, each naming it.
    [[ "$out" == *"_dr_skill draugr "* ]]
    [[ "$out" == *"_dr_skill draugr-kit "* ]]
    # The body travels: nothing mounts the Draugr install into the mound.
    # Compare the encoding of the WHOLE file. base64 works in three-byte
    # groups from the start, so the encoding of a fragment is not a
    # substring of the encoding of the file that contains it.
    local want; want=$(base64 -w0 < "$DRAUGR_SHARE/skills/draugr/SKILL.md")
    [[ "$out" == *"$want"* ]]
}

@test "agent skills: the sweep is told which names to keep" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [[ "$out" == *"_dr_skill_sweep "* ]]

    # Match on whole names, as the sweep's own case statement does. "draugr"
    # is a prefix of "draugr-kit", so a substring test would pass for one
    # name while the other was missing.
    local sweep name
    sweep=$(printf '%s\n' "$out" | sed -n 's/^_dr_skill_sweep //p' | tr -d '\\')
    for name in draugr draugr-kit; do
        case " $sweep " in
            *" $name "*) ;;
            *) printf 'not in the keep list: %s\n' "$name" >&2; return 1 ;;
        esac
    done
}

@test "agent skills: the sweep removes only what Draugr stamped" {
    # The image keeps twelve CATEGORY directories in ~/.hermes/skills. A sweep
    # that went by name would take skills out of the agent that Draugr never
    # put there, so it reads the stamp and nothing else.
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    local out; out=$(dr_agent_skills_attach)
    [[ "$out" == *'.draugr-skill" ] || continue'* ]]
}

@test "agent skills: a set too large to send is refused, not truncated" {
    skills_fixture
    DRAUGR_AGENT=hermes-local dr_agent_load
    DR_HERMES_SKILLS_MAX=10
    run dr_agent_skills_attach
    [ "$status" -ne 0 ]
    [[ "$output" == *"command arguments"* ]]
}

@test "agent skills: no skills directory is not a failure" {
    export DRAUGR_SHARE="$DR_TMP/empty-share"
    mkdir -p "$DRAUGR_SHARE"
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_agent_skills_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "hermes skills: the attach file carries them, with no model set" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    skills_fixture

    # No DRAUGR_MODEL on purpose. The skills are not part of the model setup,
    # so they must reach the mound without one, and the whole feature depends
    # on dr_attach_rc making the call at all. A test of the function alone
    # would pass with the call site deleted.
    unset DRAUGR_MODEL
    run dr_attach_rc hermes
    [ "$status" -eq 0 ]
    [[ "$output" == *"_dr_skill draugr "* ]]
    [[ "$output" == *"_dr_skill_sweep "* ]]
}

# --- the import layout, which decides what memory can become ----------------
#
# An import is memory, and the prompt tells the agent not to trust what it
# reads there. Every name under conversation/ used to be copied into
# ~/.hermes itself, so an import could replace the settings that carry the
# model endpoint, or the plugin tree.

@test "hermes memory: an import carrying a settings file is refused" {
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

@test "hermes memory: an import carrying a plugin tree is refused" {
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

@test "hermes memory: a conversation directory with no database is refused" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    rm -f "$stage/conversation/state.db" "$stage/conversation/state.db-wal"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    # The sessions of the mound are still there. Removing them for an import
    # that replaces nothing destroys what it does not carry.
    [ "$(cat "$home/.hermes/state.db")" = db ]
}

@test "hermes memory: a file where a skill directory belongs is refused" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"
    # Each shipped category carries a DESCRIPTION.md, and a file at this
    # depth is copied straight into the shipped group directory.
    printf 'replaced\n' > "$stage/skills/research/DESCRIPTION.md"

    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 5 ]
    [[ "$output" == *"DESCRIPTION.md"* ]]
    [ ! -e "$home/.hermes/skills/research/DESCRIPTION.md" ]
}

@test "hermes memory: a learned skill may not take a shipped skill's name" {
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

@test "hermes memory: the shape an export produces still imports" {
    local home="$DR_TMP/mound" stage="$DR_TMP/stage"
    mkdir -p "$home"
    hermes_fixture "$home"
    hermes_run pack newest "$home" "$stage"

    # The control. A check that refuses everything would pass the five tests
    # above and break the command.
    run hermes_run unpack newest "$home" "$stage"
    [ "$status" -eq 0 ]
    [ -f "$home/.hermes/skills/research/draugr-learned/SKILL.md" ]
    [ "$(cat "$home/.hermes/state.db")" = db ]
}

@test "hermes memory: the host refuses a bad layout before it uploads" {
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

@test "hermes memory: the host accepts the shape an export produces" {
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

# --- the plugin a mound actually received ------------------------------------
#
# A mound keeps the mount it was created with, and publishing a library
# replaces the directory by renaming it, so an existing mount can still show
# the previous copy. The commit used to be stamped on whatever was there.

# Run the placement helpers against a fixture library.
hermes_place() {
    DRAUGR_AGENT=hermes-local dr_agent_load
    HOME="$1" sh -c "$(_dr_hermes_place_helpers)
_dr_place \"\$1\" \"\$2\" \"\$3\"" sh "$2" "$3" "$4"
}

@test "hermes plugins: a library copy at another commit is refused" {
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

@test "hermes plugins: a library copy with no stamp is refused" {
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
    # It used to warn and return success, and the enabled list still named
    # the plugin, so the session ran with whatever copy was already there.
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "hermes plugins: a matching stamp places the package and records it" {
    local home="$DR_TMP/h" lib="$DR_TMP/lib/demo"
    mkdir -p "$home/.hermes/plugins" "$lib"
    printf 'new code\n' > "$lib/main.py"
    printf 'bbbbbbbb\n' > "$lib/.draugr-sha"

    run hermes_place "$home" demo bbbbbbbb "$lib"
    [ "$status" -eq 0 ]
    [ "$(cat "$home/.hermes/plugins/demo/main.py")" = 'new code' ]
    [ "$(cat "$home/.hermes/plugins/demo/.draugr-commit")" = bbbbbbbb ]
}

@test "hermes plugins: a stale installed copy is replaced, not restamped" {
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

@test "agent kit: required for an agent whose workload is not an sbx name" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    DRAUGR_AGENT=hermes-local run dr_agent_kit_required
    [ "$status" -eq 0 ]
}

@test "agent kit: not required for the agents sbx builds itself" {
    local a
    for a in claude codex shell; do
        DRAUGR_AGENT=$a dr_agent_load
        DRAUGR_AGENT=$a run dr_agent_kit_required
        [ "$status" -ne 0 ]
    done
}

@test "hermes model: a failed settings write ends the attach" {
    DRAUGR_AGENT=hermes-local dr_agent_load
    run dr_hermes_set 'endpoint' model.base_url 'http://host:11435/v1'
    [ "$status" -eq 0 ]
    # Hermes reads the endpoint from its settings file, so carrying on after
    # a failed write leaves an earlier address in use.
    [[ "$output" == *"exit 1"* ]]
}
