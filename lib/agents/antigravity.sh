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
#   survive dr-up --recreate, which replaces the mound's home, so dr-up
#   carries it across itself. See dr_agent_cred_files below and
#   docs/AGENT-SUPPORT.md.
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
# Skills
# ---------------------------------------------------------------------------

# sbx mounts the shared skills store for its built-in agents only. A mound
# created for Antigravity has no ~/.agents at all, while a Codex mound on the
# same host carries the store at ~/.agents/skills. Draugr cannot add that
# mount itself: sbx refuses a host mount that reaches its own state tree.
# See dr_skills_attach_script, which sends the files instead.
#
# agy reads ~/.agents/skills, the same path sbx uses for Claude and Codex.
# A skill placed there appeared in the list the agent itself prints, beside
# the skills agy ships and those a plugin installs.
dr_agent_skills_attach() { dr_skills_attach_script .agents/skills; }

# ---------------------------------------------------------------------------
# Memory and plugins
# ---------------------------------------------------------------------------
#
# Both stay on the defaults, so dr-mem and dr-plugin refuse instead of
# guessing. What a live signed-in mound showed, for whoever implements them:
#
# MEMORY. ~/.gemini/antigravity-cli holds one SQLite database per
# conversation in conversations/<uuid>.db, mode 0600 and 480 KB each, with
# conversation_summaries.db beside them. No write-ahead logs appeared, so
# there is no -wal or -shm file to copy with them.
#
# conversation_summaries.workspace_uris records the directory the agent ran
# in, as file:///c/Code/<project>, and app_data_dir is a second path column.
# The per-conversation database carries the same URI. So a project that
# moves orphans its conversations, in two files, exactly as Codex's
# threads.cwd does, and an import has to rewrite both.
#
# PLUGINS. agy plugin install <directory> works offline and with no
# sign-in, and stages into ~/.gemini/config/plugins/<name>/. It converts a
# Claude Code package: installing an unchanged plugin from the Codex
# library placed its skill and reported Source: claude-code. agy plugin
# list --json reports installed plugins and whether each is enabled, so
# the state can be read back.
#
# There is no cache or seed variable to point agy at a library.
# ANTIGRAVITY_PLUGIN_CLI_CONFIG_DIR exists in the binary and looks like the
# one, but install and list ignore it and still write to ~/.gemini/config.
# So Antigravity cannot use the Claude Code path in dr-plugin. It needs the
# Hermes shape: a read-only mount of the library and an install at attach.
# Marketplace installs need an active sign-in, and the kit denies GitHub,
# so fetching has to happen on the host, as it does for Codex.
