# shellcheck shell=bash
#
# Agent support for Hermes Agent against a model on this machine.
#
# shellcheck disable=SC2016
# Keep "$1" in single quotes in scripts that run in the mound. See
# dr_mound_sh in lib/common.sh for how it passes arguments to those scripts.
#
# dr_agent_load uses this module when DRAUGR_AGENT is "hermes-local".
# See lib/agents/default.sh for the functions that each agent module defines.
#
# This agent differs from the others in three ways, and each one is the
# reason for a function below.
#
# sbx has a fixed list of built-in agent names and Hermes is not on it, so
# dr_agent_workload_ref names the published kit instead of the agent. A
# custom agent cannot get a bare name: the kit.shortcuts.<name> settings
# exist only for sbx's own agents.
#
# Hermes reads its endpoint from config.yaml, not from the environment.
# A bare `provider: custom` with CUSTOM_BASE_URL in the environment is
# documented upstream but not implemented in 1.0.4: it answers "provider
# 'custom' resolved without credentials". So Draugr passes the values into
# the mound with dr_agent_sandbox_env and the kit writes them to config.
#
# The model is the user's own, so there is no vendor credential at all.
#
# MEASURED against Hermes Agent v1.0.4 and Ollama 0.32.14:
#
#   provider "custom"   works, and `hermes doctor` accepts it
#   provider "ollama"   also works: providers.py maps it to "custom". But
#                       doctor calls it "not a recognised provider", because
#                       its validator does not expand the aliases. Use
#                       "custom" so the agent's own check stays quiet
#   below 64000 tokens  Hermes refuses to run tools and says so
#   ollama_num_ctx      honoured under "custom", not only under "ollama"

# The published workload, schema v3, so it composes with the v3 mixins that
# dr-init writes.
#
# IT IS BUILT FOR THE CLOUD. Measured: it allows sixteen hosts and declares
# credentials for Anthropic, OpenAI, OpenRouter and Copilot, each injected by
# the sbx proxy when a matching secret is bound. The mixin below closes the
# model endpoints among those with deny rules, which win over an allow and
# are the only way to undo one, because a mixin cannot remove the workload's
# own rules.
DR_HERMES_WORKLOAD=${DR_HERMES_WORKLOAD:-docker.io/sbx/hermes-agent:latest}

dr_agent_workload_ref() { printf '%s' "$DR_HERMES_WORKLOAD"; }

# The mixin that configures Hermes for the local endpoint. It ships with
# Draugr rather than being generated, because it never varies by project.
dr_agent_kit_ref() {
    local dir="$DRAUGR_SHARE/hermes-local"
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# Write the endpoint into config.yaml in the mound, at every attach.
#
# IT HAS TO BE AT ATTACH, not at build. Hermes reads the endpoint only from
# ~/.hermes/config.yaml: CUSTOM_BASE_URL in the environment is documented but
# not implemented in v1.0.4, and no flag carries it. A bare DRAUGR_MODEL_URL
# resolves to this machine's current address, and WSL gets a new one when it
# restarts, so a value written when the mound was built is stale from the
# next reboot and nothing would say so. Attach is when Draugr knows the
# address, which is why dr_attach_rc exists at all.
#
# All four values, not only the two that have no flag. MEASURED: the
# workload's own startup command resolves whichever vendor secret is bound
# and pins it in config.yaml on every start, so a mound with an Anthropic
# secret comes up holding provider anthropic and that vendor's base_url.
# The flags in dr_agent_model_args would cover one invocation, but the file
# would still say anthropic, and anything that reads the file rather than
# the flags would follow it. Write the whole answer and leave the mound in
# one state.
#
# Each line reports its own failure. Without that the session runs on
# whatever the file already held, which is the case this exists to stop.
dr_agent_model_setup() {
    local url=${1%/} model=$2
    [ -n "$url" ] || return 0
    case "$url" in */v1) ;; *) url+=/v1 ;; esac

    # "custom", not the "ollama" alias: both resolve to the same provider at
    # runtime, but `hermes doctor` does not expand the aliases.
    dr_hermes_set provider model.provider custom
    dr_hermes_set endpoint model.base_url "$url"
    [ -z "$model" ] || dr_hermes_set model model.default "$model"

    # Ollama allocates the KV cache when it loads the model, so a value that
    # differs from the one the resident model was loaded with costs a full
    # reload. Match the Modelfile.
    [ -z "${DRAUGR_MODEL_CTX:-}" ] ||
        dr_hermes_set "context window" model.ollama_num_ctx "$DRAUGR_MODEL_CTX"
}

# dr_hermes_set <what> <key> <value>: one line for the attach file.
#
# Quiet on success, because the agent prints its own banner next and four
# lines of configuration above it would read as a problem.
dr_hermes_set() {
    printf 'hermes config set %s %s >/dev/null || printf "%%s\\n" "draugr: could not set the Hermes %s" >&2\n' \
        "$2" "$(dr_shquote "$3")" "$1"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# A local endpoint is the whole point of this agent, so this is never false.
dr_agent_model_supported() { return 0; }

# The endpoint cannot travel in the environment, so nothing goes in the
# rcfile. dr_agent_sandbox_env carries it instead.
dr_agent_model_env() { return 0; }

# Select the provider and model for this invocation. The endpoint itself is
# already in config.yaml, written by the kit.
dr_agent_model_args() {
    local model=$2
    if [ -n "${DRAUGR_MODEL_FAST:-}" ] && [ "$DRAUGR_MODEL_FAST" != "$model" ]; then
        dr_warn "Draugr uses $model for the entire Hermes session. It cannot select a separate fast model."
    fi
    printf '%s\n' --provider custom -m "$model"
}

dr_agent_launch_args() { return 0; }

# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

# Both flags need a session that already exists.
dr_agent_session_flags() { printf '%s\n' --resume --continue; }

# Resume the most recent conversation.
dr_agent_continue_args() { printf '%s\n' --continue; }

# Print the answer because sbx exec can fail on its own. The caller treats
# an empty result as unknown and keeps the continuation flag.
dr_agent_session_present() {
    dr_mound_sh 'if [ ! -d "$1" ]; then printf "none\n"; exit 0; fi
                 if [ -n "$(ls -A "$1" 2>/dev/null)" ]; then printf "present\n"
                 else printf "none\n"; fi' \
        "${HERMES_LOCAL_HOME:-/home/agent/.hermes}/sessions"
}

# shellcheck disable=SC2034  # dr-go reads the prepared array and explanation.
dr_agent_session_prepare() {
    shift
    DR_AGENT_SESSION_ARGS=("$@")
    DR_AGENT_SESSION_DROPPED=
}

dr_agent_session_env() { return 0; }

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------

# There is no vendor behind this agent, so sbx stores no secret for it.
# Returning 1 stops dr-doctor recommending one that cannot exist.
dr_agent_secret() { return 1; }

# dr-doctor prints these lines under the agent's heading, so there has to be
# at least one even though there is nothing to sign in to.
dr_agent_signin() {
    printf 'This agent needs no sign-in. The model runs on this machine.\n'
    printf 'Set DRAUGR_MODEL to the Ollama model and DRAUGR_MODEL_URL to its port.\n'
    printf 'Hermes Agent can also use a cloud vendor. This agent does not: it is\n'
    printf 'the local one, and it allows no cloud endpoint and holds no key.\n'
}

# ---------------------------------------------------------------------------
# Memory and plugins: not supported yet, on purpose
# ---------------------------------------------------------------------------
#
# Hermes keeps memories, skills, sessions and a SOUL.md under ~/.hermes, so
# dr-mem could carry them. None of those paths has been measured in a live
# mound, and dr-mem copies what this module names: a wrong directory moves
# the wrong files or silently moves nothing. Measure first, then implement.
# The same applies to its plugins and the CLI that manages them.

# Each one is defined here rather than left out. A module is sourced on its
# own, so a missing function would be filled in by whichever module Bash
# sourced before this one, and dr-mem would then use that agent's layout.
dr_agent_mem_supported() { return 1; }
dr_agent_mem_label() { printf '%s' 'Hermes Agent'; }
dr_agent_mem_dir()    { return 1; }

# The survey falls back to the home directory, which is where the files are.
# It costs nothing and gives dr-mem something true to report.
dr_agent_mem_survey() { printf '%s' "$DR_MOUND_HOME"; }
dr_agent_mem_present() { return 1; }
dr_agent_mem_list()    { return 0; }
dr_agent_mem_pack()    { return 1; }
dr_agent_mem_unpack()  { return 1; }
dr_agent_mem_prepare_source() { return 1; }
dr_agent_mem_import_ready() { return 0; }
dr_agent_mem_init() { return 0; }
dr_agent_mem_status_extra() { return 0; }
dr_agent_mem_transcript_paths() { return 0; }
dr_agent_mem_host_dir()  { return 1; }
dr_agent_mem_host_hint() {
    printf 'Draugr does not transfer Hermes memory yet. Its layout under ~/.hermes is not measured.'
}

# Hermes has plugins and a CLI that manages them. Neither has been measured
# here, so Draugr says it does not support them rather than half-support them.
dr_agent_plugin_supported() { return 1; }
dr_agent_plugin_cache_var() { return 1; }
dr_agent_plugin_seed_var()  { return 1; }
dr_agent_plugin_cli()       { return 1; }
