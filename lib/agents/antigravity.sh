# shellcheck shell=bash
# shellcheck disable=SC2016
# Keep "$1" in single quotes for scripts that dr_mound_sh runs in the mound.
# See lib/common.sh.
#
# dr_agent_load selects this module for DRAUGR_AGENT=antigravity. See
# lib/agents/default.sh for the interface.
#
# sbx reserves kit.shortcuts.<name> for built-in agents. Antigravity is not
# one of them, so dr_agent_workload_ref returns the published reference.
#
# Tests used agy 1.6.4 from the published workload. Two facts shape this
# module:
#
#   The agent signs in INSIDE the mound. sbx holds OAuth tokens only for
#   openai and anthropic, so it cannot carry a Google account session. agy
#   writes its token to ~/.gemini/antigravity-cli/antigravity-oauth-token-unified
#   with mode 0600. That file survives a stop and a restart. It does NOT
#   survive dr-up --recreate, which replaces the mound's home. A recreate
#   therefore costs one sign-in. See docs/AGENT-SUPPORT.md.
#
#   The image has no keyring. There is no dbus, no secret-tool and no
#   /run/dbus, so the file above is the only place a session can live.

# The Docker workload uses schema v3, like the mixins that dr-init writes.
# It declares a lifecycle capability of its own, which sets modelProvider
# for the Gemini API key path and registers the sandbox MCP gateway. The
# mixin in share/antigravity-kit adds the network policy and nothing else.
#
# sbx kit inspect --format yaml does not show a workload's capabilities, so
# it cannot be used to check that. Compose a sandbox and read
# /var/log/sbx-kit-startup.log instead.
DR_ANTIGRAVITY_WORKLOAD=${DR_ANTIGRAVITY_WORKLOAD:-docker.io/sbx/antigravity:latest}

dr_agent_workload_ref() { printf '%s' "$DR_ANTIGRAVITY_WORKLOAD"; }

# Draugr calls the agent antigravity. The program in the mound is agy.
dr_agent_command() { printf 'agy'; }

# Every Antigravity project uses the same mixin from the Draugr
# installation.
#
# DR_ANTIGRAVITY_KIT moves it, as DR_ANTIGRAVITY_WORKLOAD moves the
# workload. DRAUGR_SHARE cannot do that job: lib/common.sh assigns it from
# the installation root unconditionally, so every dr-* process recomputes
# it and an exported value is ignored. sbx.exe has to be able to read the
# kit path, so a checkout outside /mnt/<drive> needs somewhere else to put
# it. tests/mound.bats relies on this to run where CI runs.
DR_ANTIGRAVITY_KIT=${DR_ANTIGRAVITY_KIT:-}

dr_agent_kit_ref() {
    local dir=${DR_ANTIGRAVITY_KIT:-$DRAUGR_SHARE/antigravity-kit}
    [ -d "$dir" ] || return 1
    printf '%s' "$dir"
}

# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------

# DRAUGR_MODEL names a model slug, which --model selects for the session.
# agy also reads GOOGLE_GEMINI_BASE_URL for a different endpoint.
dr_agent_model_supported() { return 0; }

# Send a custom endpoint through the environment. agy reads this variable
# only on the API key path: an account session always talks to Google.
dr_agent_model_env() {
    local url=${1%/}
    [ -n "$url" ] || return 0
    printf 'GOOGLE_GEMINI_BASE_URL=%s\n' "$url"
}

# Select the model for this session. An unknown slug makes agy exit non-zero
# with an ERROR status instead of falling back, so a typo is loud.
#
# agy takes a thinking level as a suffix on the slug, such as
# gemini-helium-xhigh. Run "agy models" in the mound for the list this
# account can use: a plan or a key decides which models appear.
dr_agent_model_args() {
    local model=$2
    if [ -n "${DRAUGR_MODEL_FAST:-}" ] && [ "$DRAUGR_MODEL_FAST" != "$model" ]; then
        dr_warn "Draugr uses $model for the entire Antigravity session. It cannot select a separate fast model."
    fi
    printf '%s\n' --model "$model"
}

dr_agent_launch_args() { return 0; }

# ---------------------------------------------------------------------------
# Sessions
# ---------------------------------------------------------------------------

# All of these need a conversation that already exists. --resume and -r are
# aliases for --conversation, which takes an ID, so none of them can start a
# session.
dr_agent_session_flags() {
    printf '%s\n' --continue -c --conversation -r --resume
}

# Continue the most recent conversation.
dr_agent_continue_args() { printf '%s\n' --continue; }

# Use agy conversations list. With no conversations it prints
# "No saved conversations found." and nothing else. If the call into the
# mound fails, say unknown and keep the request to continue: a failed probe
# must never read as "there is no session".
dr_agent_session_present() {
    dr_mound_sh 'out=$(agy conversations list --limit 1 2>/dev/null) || { printf "unknown\n"; exit 0; }
                 if [ -z "$out" ]; then printf "unknown\n"
                 elif printf "%s" "$out" | grep -q "No saved conversations found"; then printf "none\n"
                 else printf "present\n"; fi'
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

# sbx knows a google service, which holds a Gemini API key. The key is the
# second path, not the first: it bills a Gemini API account instead of the
# Antigravity plan, and the free tier carries fewer models.
#
# Unlike Claude, this does not depend on DRAUGR_MODEL. DRAUGR_MODEL selects
# a Google model, not another vendor, so the credential is needed either way.
dr_agent_secret() { printf 'google'; }

# Lead with the account sign-in, because it uses the plan the user already
# has and needs no key. agy is the workload entrypoint, so dr-go starts it
# with the terminal attached and the sign-in happens in that session. The
# printed URL stays clickable because Draugr does not capture the output.
dr_agent_signin() {
    printf 'Sign in to Antigravity inside a mound.\n'
    printf '  Run dr-go. Then follow the sign-in agy prints.\n'
    printf '  Open the URL in a browser and paste the code back.\n'
    printf 'dr-up --recreate carries the sign-in over, unless DRAUGR_CRED_CARRY=off.\n'
    printf 'Or use a Gemini API key instead:  sbx secret set -g %s\n' "$1"
    printf 'A key bills the Gemini API, not the Antigravity plan.\n'
}

# The two files that hold the account sign-in, measured with agy 1.6.4 by
# copying them into a second mound and running agy login --status there.
#
# The second file is EMPTY. agy reports "not signed in" when it is missing,
# even with a byte-identical token beside it, so it is a marker and the
# carry has to preserve that a file exists, not only what is in it. That is
# why dr_cred_carry_read moves an archive rather than file contents.
#
# installation_id and jetski_state.pbtxt sit in the same directory and are
# NOT needed: removing each in turn left the session signed in.
dr_agent_cred_files() {
    printf '%s\n' \
        .gemini/antigravity-cli/antigravity-oauth-token-unified \
        .gemini/antigravity-cli/antigravity-oauth-token-unified-session
}

# ---------------------------------------------------------------------------
# Memory and plugins
# ---------------------------------------------------------------------------
#
# Both stay on the defaults, so dr-mem and dr-plugin refuse instead of
# guessing. agy keeps conversations in ~/.gemini/antigravity-cli, with
# conversations/ for the transcripts and conversation_summaries.db beside
# them. Before dr-mem can claim support, that layout needs measuring in a
# live mound: which files hold a conversation, whether the database can be
# copied while agy runs, and what agy does with a transcript it did not
# write. A guessed directory makes an import look like it worked while the
# agent reads nothing.
#
# agy has a plugin system with a builtin/ tree and ~/.gemini/antigravity-cli
# for the rest. dr-plugin needs a cache variable and a read-only seed
# variable to build a library. Neither is known for agy.
