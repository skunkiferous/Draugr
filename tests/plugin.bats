#!/usr/bin/env bats
# Tests for the shared plugin library. The sbx mock records the plugin CLI
# arguments and simulates file moves. Tests run the host-only actions directly.
#
# The repository and the store both use the Windows path fixture from
# dr_make_win_repo. Teardown removes both.

load helper

setup() {
    dr_test_setup
    dr_load_common
}

teardown() { dr_test_teardown; }

# Create a repository and a library with one marketplace and one plugin.
# dr_context needs the repository. The store applies to the whole machine.
#
# dr_make_win_repo runs in a subshell, so its DR_WIN_TMP export cannot reach
# this function. Compute STORE from the scratch path that teardown also uses.
setup_store() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    STORE="$(dr_win_root)/draugr-test.${DR_TMP##*/}/store"

    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/1.0.0" "$STORE/seed/marketplaces/mkt-a"
    printf '{"mkt-a": {"source": {}}}\n' > "$STORE/seed/known_marketplaces.json"
    cat > "$STORE/seed/installed_plugins.json" <<'JSON'
{"version": 2, "plugins": {"plug-a@mkt-a": [
  {"scope": "user", "version": "1.0.0",
   "installPath": "/somewhere/stale/cache/mkt-a/plug-a/1.0.0"}]}}
JSON

    export DRAUGR_PLUGIN_STORE="$STORE"
    export DR_MOCK_STATE=running
    return 0
}

# --- what it refuses ----------------------------------------------------------

@test "dr-plugin: refuses when no library is configured" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO"

    run dr-plugin
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_PLUGIN_STORE"* ]]
    # Check the line that the user can add to enable the library.
    [[ "$output" == *"DRAUGR_PLUGIN_STORE=\"/mnt/c/"* ]]
}

@test "dr-plugin: requires a library on a Windows drive" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO"
    # Use a WSL path that sbx cannot mount as a workspace.
    export DRAUGR_PLUGIN_STORE="$DR_TMP/store"

    run dr-plugin
    [ "$status" -ne 0 ]
    [[ "$output" == *"not on a Windows drive"* ]]
}

@test "dr-plugin: rejects an unsupported agent" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_AGENT=devin

    run dr-plugin
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not support plugins for"* ]]
    # The error names a supported agent.
    [[ "$output" == *"claude"* ]]
}

# --- reading the library ------------------------------------------------------

@test "dr-plugin status: names the marketplaces and the plugins" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"mkt-a"* ]]
    [[ "$output" == *"plug-a@mkt-a"* ]]
    [[ "$output" == *"1.0.0"* ]]
}

@test "dr-plugin status: shows if an installed plugin is disabled" {
    setup_store || skip "no writable Windows drive path"

    # With no settings file, the installed plugin is disabled.
    run dr-plugin status
    [[ "$output" == *"installed, disabled"* ]]

    printf '{"enabledPlugins": {"plug-a@mkt-a": true}}\n' > "$STORE/settings.json"
    run dr-plugin status
    [[ "$output" == *"enabled"* ]]
    [[ "$output" != *"installed, disabled"* ]]
}

@test "dr-plugin status: lists the three settings for a library" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"Missing library settings"* ]]
    [[ "$output" == *"DRAUGR_MOUNTS="* ]]
    [[ "$output" == *"CLAUDE_CODE_PLUGIN_SEED_DIR"* ]]
    # Use the key for Claude Code so other agents do not receive the flag.
    [[ "$output" == *"DRAUGR_AGENT_ARGS_CLAUDE="* ]]
}

@test "dr-plugin status: reports when all three settings point to the library" {
    setup_store || skip "no writable Windows drive path"
    _mound=${STORE#/mnt}
    export DRAUGR_MOUNTS="$STORE:ro"
    export DRAUGR_ENV="CLAUDE_CODE_PLUGIN_SEED_DIR=$_mound/seed"
    export DRAUGR_AGENT_ARGS_CLAUDE="--settings $_mound/settings.json"

    run dr-plugin status
    [ "$status" -eq 0 ]
    [[ "$output" == *"all three settings point to this library"* ]]
}

@test "dr-plugin list: lists one plugin per line with its version and state" {
    setup_store || skip "no writable Windows drive path"
    printf '{"enabledPlugins": {"plug-a@mkt-a": true}}\n' > "$STORE/settings.json"

    run dr-plugin list
    [ "$status" -eq 0 ]
    [ "$output" = "plug-a@mkt-a 1.0.0 enabled" ]
}

# --- the switch ---------------------------------------------------------------

@test "dr-plugin enable/disable: writes the settings file, with no mound" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin enable plug-a@mkt-a
    [ "$status" -eq 0 ]
    [ "$(jq -r '.enabledPlugins["plug-a@mkt-a"]' "$STORE/settings.json")" = true ]

    run dr-plugin disable plug-a@mkt-a
    [ "$status" -eq 0 ]
    [ "$(jq -r '.enabledPlugins["plug-a@mkt-a"]' "$STORE/settings.json")" = false ]

    # Check that both actions stay on the host.
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -q '^create' "$DR_MOCK_LOG"
}

@test "dr-plugin enable: creates a valid JSON settings file" {
    setup_store || skip "no writable Windows drive path"
    [ ! -f "$STORE/settings.json" ]

    run dr-plugin enable plug-a@mkt-a
    [ "$status" -eq 0 ]
    run jq -e . "$STORE/settings.json"
    [ "$status" -eq 0 ]
}

# --- clean --------------------------------------------------------------------

@test "dr-plugin clean: removes an older version and keeps the installed one" {
    setup_store || skip "no writable Windows drive path"
    # The real CLI left older versions on disk after update and prune.
    # list showed only the installed version.
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/0.9.0"

    run dr-plugin clean
    [ "$status" -eq 0 ]
    [ -d "$STORE/seed/cache/mkt-a/plug-a/1.0.0" ]
    [ ! -d "$STORE/seed/cache/mkt-a/plug-a/0.9.0" ]
}

@test "dr-plugin clean: removes empty plugin and marketplace directories" {
    setup_store || skip "no writable Windows drive path"
    # uninstall can leave the plugin directory empty. A directory search
    # would still list its name.
    mkdir -p "$STORE/seed/cache/ghost-mkt/ghost-plug"

    run dr-plugin clean
    [ "$status" -eq 0 ]
    # Once the empty plugin directory is gone, its marketplace is empty too.
    [ ! -d "$STORE/seed/cache/ghost-mkt/ghost-plug" ]
    [ ! -d "$STORE/seed/cache/ghost-mkt" ]
}

# --- Cleanup and cache paths -------------------------------------------------
#
# A build mound writes installed_plugins.json. A security review found that
# cleanup could use an invalid identifier to delete outside the cache.

# Write one registry entry with the identifier and version that the test gives.
plant_registry() {
    cat > "$STORE/seed/installed_plugins.json" <<JSON
{"version": 2, "plugins": {"$1": [
  {"scope": "user", "version": "$2", "installPath": "/somewhere/stale"}]}}
JSON
}

@test "dr-plugin clean: an id that escapes the store deletes nothing" {
    setup_store || skip "no writable Windows drive path"
    local outside
    outside="$(dirname "$STORE")/victim"
    mkdir -p "$outside/1.0.0"

    # This name resolves to a sibling of the fixture.
    plant_registry "plug-a@../../victim" "9.9.9"
    run dr-plugin clean
    [ "$status" -ne 0 ]
    [[ "$output" == *"invalid plugin identifier"* ]]
    # Check that cleanup left the outside directory in place.
    [ -d "$outside/1.0.0" ]
    # The installed version stays in the normal cache too.
    [ -d "$STORE/seed/cache/mkt-a/plug-a/1.0.0" ]
}

@test "dr-plugin clean: stops before deleting a plugin with an invalid version" {
    setup_store || skip "no writable Windows drive path"
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/0.9.0"
    plant_registry "plug-a@mkt-a" "../../../../etc"
    run dr-plugin clean
    [ "$status" -ne 0 ]
    [[ "$output" == *"version"* ]]
    [ -d "$STORE/seed/cache/mkt-a/plug-a/0.9.0" ]
}

@test "dr-plugin clean: rejects a link outside the cache" {
    setup_store || skip "no writable Windows drive path"
    local outside
    outside="$(dirname "$STORE")/linked-away"
    mkdir -p "$outside/keepme"
    # The link has an ordinary name. The destination is outside the cache.
    ln -s "$outside" "$STORE/seed/cache/mkt-a/plug-a/0.9.0" 2>/dev/null \
        || skip "this drive does not take a symlink"

    run dr-plugin clean
    [ "$status" -ne 0 ]
    [[ "$output" == *"directory outside the plugin cache"* ]]
    [ -d "$outside/keepme" ]
}

@test "dr-plugin clean: a plugin with no recorded version keeps its cache" {
    setup_store || skip "no writable Windows drive path"
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/0.9.0"
    # jq supplies "?" when a version is missing. Cleanup needs the installed
    # version to identify which directories it can remove.
    cat > "$STORE/seed/installed_plugins.json" <<'JSON'
{"version": 2, "plugins": {"plug-a@mkt-a": [{"scope": "user"}]}}
JSON
    run dr-plugin clean
    [ "$status" -eq 0 ]
    [[ "$output" == *"has no recorded version"* ]]
    [ -d "$STORE/seed/cache/mkt-a/plug-a/0.9.0" ]
    [ -d "$STORE/seed/cache/mkt-a/plug-a/1.0.0" ]
}

@test "dr-plugin add: rejects an invalid identifier before publishing" {
    setup_store || skip "no writable Windows drive path"
    # build_begin copies this registry to .build/seed. The mock CLI leaves it
    # there for the publication check in build_commit.
    plant_registry "plug-a@../../escape" "1.0.0"
    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -ne 0 ]
    [[ "$output" == *"invalid plugin identifier or version"* ]]
    # Keep the library in place and save the rejected build for inspection.
    [ -d "$STORE/seed" ]
    [ -d "$STORE/.build/seed" ]
}

@test "dr-plugin clean: cleans an ordinary library" {
    # Use a valid registry to check that cleanup still removes older versions.
    setup_store || skip "no writable Windows drive path"
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/0.9.0"
    run dr-plugin clean
    [ "$status" -eq 0 ]
    [ ! -d "$STORE/seed/cache/mkt-a/plug-a/0.9.0" ]
    [ -d "$STORE/seed/cache/mkt-a/plug-a/1.0.0" ]
}

# --- rollback -----------------------------------------------------------------

@test "dr-plugin rollback: a second swap restores the starting library" {
    setup_store || skip "no writable Windows drive path"
    mkdir -p "$STORE/seed.old"
    printf 'previous\n' > "$STORE/seed.old/marker"
    printf 'current\n'  > "$STORE/seed/marker"

    run dr-plugin rollback -y
    [ "$status" -eq 0 ]
    [ "$(cat "$STORE/seed/marker")" = previous ]

    run dr-plugin rollback -y
    [ "$status" -eq 0 ]
    [ "$(cat "$STORE/seed/marker")" = current ]
}

@test "dr-plugin rollback: requires a previous library" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin rollback -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"no"* ]]
}

# --- the build transaction ----------------------------------------------------

@test "dr-plugin add: mounts the build directory as the workspace" {
    setup_store || skip "no writable Windows drive path"

    # Pass a full identifier because the mock does not clone a marketplace.
    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]

    line=$(grep '^create ' "$DR_MOCK_LOG" | tail -1)
    [[ "$line" == *"--name draugr-plugin-build"* ]]
    # Pass a Windows path to sbx.exe. The workspace must point to .build/
    # so installation cannot edit the published seed there.
    [[ "$line" == *'\store\.build'* ]]
    [[ "$line" != *'\store\seed '* ]]
}

@test "dr-plugin add: sets the writable cache directory for installation" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]

    line=$(grep 'claude plugin install' "$DR_MOCK_LOG" | tail -1)
    # The CLI writes to CACHE_DIR. Sessions read SEED_DIR.
    [[ "$line" == *"CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed"* ]]
    [[ "$line" != *"SEED_DIR"* ]]
    [[ "$line" == *"install plug-b@mkt-b -y"* ]]
}

@test "dr-plugin add: works in the mound filesystem" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    # The mound filesystem lets marketplace add rename the cloned repository.
    grep -q 'cp -a' "$DR_MOCK_LOG"
    [[ "$(grep 'claude plugin' "$DR_MOCK_LOG" | tail -1)" == *"/home/agent/seed"* ]]
}

@test "dr-plugin add: replaces the library and saves the previous copy" {
    setup_store || skip "no writable Windows drive path"
    printf 'current\n' > "$STORE/seed/marker"

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    [ -d "$STORE/seed.old" ]
    [ -f "$STORE/seed.old/marker" ]
    # Remove the build directory once publication succeeds.
    [ ! -d "$STORE/.build" ]
}

@test "dr-plugin add: points installPath to the build path" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    # The fixture has a full installPath under /somewhere/stale. Check that
    # the copy points to the new path before the CLI reads it.
    run jq -r '.plugins["plug-a@mkt-a"][0].installPath' "$STORE/seed/installed_plugins.json"
    [ "$output" = "/home/agent/seed/cache/mkt-a/plug-a/1.0.0" ]
}

@test "dr-plugin add: registers a marketplace before installing" {
    setup_store || skip "no writable Windows drive path"

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    # Check that add registers the marketplace before it calls install.
    add_line=$(grep -n 'marketplace add owner/repo' "$DR_MOCK_LOG" | cut -d: -f1 | head -1)
    inst_line=$(grep -n 'plugin install plug-b@mkt-b' "$DR_MOCK_LOG" | cut -d: -f1 | head -1)
    [ -n "$add_line" ]
    [ -n "$inst_line" ]
    [ "$add_line" -lt "$inst_line" ]
}

@test "dr-plugin add: installs every plugin named after the marketplace" {
    setup_store || skip "no writable Windows drive path"

    # Pass the marketplace source, then the three plugin names.
    run dr-plugin add owner/repo one@mkt-b two@mkt-b three@mkt-b
    [ "$status" -eq 0 ]
    [ "$(grep -c 'plugin install one@mkt-b'   "$DR_MOCK_LOG")" -eq 1 ]
    [ "$(grep -c 'plugin install two@mkt-b'   "$DR_MOCK_LOG")" -eq 1 ]
    [ "$(grep -c 'plugin install three@mkt-b' "$DR_MOCK_LOG")" -eq 1 ]

    # Each installed plugin must also be enabled.
    for id in one two three; do
        [ "$(jq -r ".enabledPlugins[\"$id@mkt-b\"]" "$STORE/settings.json")" = true ]
    done
}

@test "dr-plugin add: rejects a bare plugin name when the marketplace is unknown" {
    setup_store || skip "no writable Windows drive path"

    # The mock registers no new marketplace. The fixture has no .source.repo
    # for owner/repo, so the existing registry cannot supply the name either.
    run dr-plugin add owner/repo plug-b
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot find the marketplace for"* ]]
    [[ "$output" == *"No registered marketplace"* ]]
    [[ "$output" == *"<plugin>@<marketplace>"* ]]
}

# Set .source.repo for cases that need a registered source. setup_store
# leaves it empty by default.
register_source() {
    printf '{"mkt-a": {"source": {"source": "github", "repo": "%s"}}}\n' "$1" \
        > "$STORE/seed/known_marketplaces.json"
}

@test "dr-plugin add: lists installed plugins for a registered source" {
    setup_store || skip "no writable Windows drive path"
    register_source owner/repo

    run dr-plugin add owner/repo
    [ "$status" -ne 0 ]
    [[ "$output" == *"already registered as mkt-a"* ]]

    # The report includes the installed version and whether it is enabled.
    [[ "$output" == *"plug-a@mkt-a 1.0.0 disabled"* ]]
    [[ "$output" == *"dr-plugin update <plugin>@mkt-a"* ]]

    # Check that the hint gives the complete name.
    [[ "$output" != *"Name the plugin instead"* ]]
}

@test "dr-plugin add: asks for a plugin if the registered source has no installs" {
    setup_store || skip "no writable Windows drive path"
    register_source owner/repo
    # This marketplace has no installed plugins.
    printf '{"version": 2, "plugins": {}}\n' > "$STORE/seed/installed_plugins.json"

    run dr-plugin add owner/repo
    [ "$status" -ne 0 ]
    [[ "$output" == *"already registered as mkt-a"* ]]
    [[ "$output" == *"No plugins from it are installed"* ]]
    [[ "$output" == *"dr-plugin add owner/repo <plugin>@mkt-a"* ]]
}

@test "dr-plugin add: completes a bare plugin name from the registry" {
    setup_store || skip "no writable Windows drive path"
    register_source owner/repo

    # The existing registry supplies the name even if discovery finds no new
    # marketplace.
    run dr-plugin add owner/repo plug-b
    [ "$status" -eq 0 ]
    [ "$(grep -c 'plugin install plug-b@mkt-a' "$DR_MOCK_LOG")" -eq 1 ]
    [ "$(jq -r '.enabledPlugins["plug-b@mkt-a"]' "$STORE/settings.json")" = true ]
}

@test "dr-plugin add: reports a missing marketplace registration" {
    setup_store || skip "no writable Windows drive path"
    register_source owner/other

    # The registry knows owner/other. It cannot resolve owner/repo.
    run dr-plugin add owner/repo
    [ "$status" -ne 0 ]
    [[ "$output" == *"registered no new marketplace"* ]]
    [[ "$output" == *"No registered marketplace uses this source"* ]]
    [[ "$output" != *"Name the plugin instead"* ]]
}

@test "dr-plugin: rejects an existing build mound" {
    setup_store || skip "no writable Windows drive path"
    # DR_MOCK_NAMES makes sbx report a build mound that already exists.
    export DR_MOCK_NAMES=draugr-plugin-build

    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -ne 0 ]
    [[ "$output" == *"already exists"* ]]
    [[ "$output" == *"--force"* ]]
}

# --- the skills a plugin ships, and the kit that installs it ------------------

# Use different names for the directory and the name: field in SKILL.md.
make_plugin_skill() {
    local dir="$STORE/seed/cache/mkt-a/plug-a/1.0.0/skills/$1"
    mkdir -p "$dir"
    printf -- '---\nname: %s\ndescription: whatever\n---\n' "${2:-$1}" > "$dir/SKILL.md"
}

@test "dr-plugin skills: names the skills an installed plugin ships" {
    setup_store || skip "no writable Windows drive path"
    make_plugin_skill alpha alpha-skill

    run dr-plugin skills
    [ "$status" -eq 0 ]
    [[ "$output" == *"alpha-skill"* ]]
    # List the plugin that provides the skill.
    [[ "$output" == *"plug-a@mkt-a"* ]]
}

@test "dr-plugin skills: reads the skill name from front matter" {
    setup_store || skip "no writable Windows drive path"
    make_plugin_skill alpha alpha-skill

    # Compare the first field exactly. "alpha-skill" also contains "alpha".
    run dr-plugin skills
    [ "$(printf '%s\n' "$output" | awk 'NR == 1 {print $1}')" = alpha-skill ]
}

@test "dr-plugin skills: skips a directory without SKILL.md" {
    setup_store || skip "no writable Windows drive path"
    make_plugin_skill alpha
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/1.0.0/skills/notaskill"

    # The agent skips directories without SKILL.md.
    run dr-plugin skills
    [ "$status" -eq 0 ]
    [[ "$output" == *"alpha"* ]]
    [[ "$output" != *"notaskill"* ]]
}

@test "dr-plugin skills: skips skills from uninstalled versions" {
    setup_store || skip "no writable Windows drive path"
    # The registry names 1.0.0. A skill from another version stays in the
    # cache but the mound does not load it.
    mkdir -p "$STORE/seed/cache/mkt-a/plug-a/2.0.0/skills/ghost"
    printf -- '---\nname: ghost\n---\n' \
        > "$STORE/seed/cache/mkt-a/plug-a/2.0.0/skills/ghost/SKILL.md"

    run dr-plugin skills
    [ "$status" -eq 0 ]
    [[ "$output" != *"ghost"* ]]
}

@test "dr-plugin skills: reports when no installed plugin provides skills" {
    setup_store || skip "no writable Windows drive path"
    # A plugin can provide only commands or hooks. The command still succeeds.
    run dr-plugin skills
    [ "$status" -eq 0 ]
    [[ "$output" == *"no installed plugins provide skills"* ]]
}

@test "dr-plugin kit: writes an install mixin without a version pin" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits"

    run dr-plugin kit -y
    [ "$status" -eq 0 ]
    spec="$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
    [ -f "$spec" ]
    grep -q '^kind: mixin' "$spec"
    grep -q 'claude plugin install plug-a@mkt-a -y' "$spec"

    # Check the seed path inside the mound.
    grep -q 'CLAUDE_CODE_PLUGIN_SEED_DIR=/c/' "$spec"

    # A version pin needs a kit edit after each plugin update. An edited kit
    # needs a mound rebuild.
    ! grep -q '1\.0\.0' "$spec"
}

# The mock reports no version by default. Set DR_MOCK_VERSION to run the
# v3 generator. dr_sbx_v3 selects it at 0.51 or later.

@test "dr-plugin kit: writes a v3 mixin for sbx 0.53" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits" DR_MOCK_VERSION=0.53.0

    run dr-plugin kit -y
    [ "$status" -eq 0 ]
    spec="$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
    [ -f "$spec" ]
    grep -qx '# syntax=docker/sandbox-kit:3' "$spec"
    grep -qx 'schemaVersion: "3"' "$spec"
    grep -q 'com.docker.sandbox/lifecycle@1' "$spec"
    grep -q 'claude plugin install plug-a@mkt-a -y' "$spec"
    grep -q 'CLAUDE_CODE_PLUGIN_SEED_DIR=/c/' "$spec"
    # v3 omits the name field and leaves the plugin version open.
    # Use || return 1 so each failed negative assertion fails the test.
    ! grep -q '^name:' "$spec" || return 1
    ! grep -q '1\.0\.0' "$spec" || return 1
}

@test "dr-plugin kit: adds a display name and description to a v3 kit" {
    # The display name and description identify the generated kit in dr-kit.
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits" DR_MOCK_VERSION=0.53.0

    run dr-plugin kit -y
    [ "$status" -eq 0 ]
    spec="$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
    # Check the v3 format first because the v2 file carries the same fields.
    grep -qx 'schemaVersion: "3"' "$spec"
    grep -qx 'displayName: Install plug-a@mkt-a into the mound' "$spec"
    grep -qx 'description: >-' "$spec"
    grep -q 'dr-plugin kit generated this file' "$spec"
}

@test "dr-plugin kit: both formats name the plugin and the generator" {
    # Compare the information that the v2 and v3 generators both write.
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits"

    run dr-plugin kit -y
    [ "$status" -eq 0 ]
    v2="$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
    grep -qx 'displayName: Install plug-a@mkt-a into the mound' "$v2"
    grep -q 'dr-plugin kit generated this file' "$v2"

    DR_MOCK_VERSION=0.53.0 run dr-plugin kit -y --force
    [ "$status" -eq 0 ]
    grep -qx 'schemaVersion: "3"' "$v2"
    grep -qx 'displayName: Install plug-a@mkt-a into the mound' "$v2"
    grep -q 'dr-plugin kit generated this file' "$v2"
}

@test "dr-plugin kit: refuses a plugin that is not installed" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits"

    # Do not generate a kit if the plugin is missing from the seed.
    run dr-plugin kit nope@mkt-a
    [ "$status" -ne 0 ]
    [[ "$output" == *"not installed"* ]]
    [ ! -e "$DRAUGR_KIT_STORE/plugin-nope" ]
}

@test "dr-plugin kit: asks before replacing an existing kit" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits"
    run dr-plugin kit -y
    [ "$status" -eq 0 ]

    # A user can edit the generated kit. Without a terminal, the confirmation
    # leaves the existing file in place.
    printf 'sentinel\n' >> "$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
    run dr-plugin kit
    [ "$status" -ne 0 ]
    [[ "$output" == *"already in the kit library"* ]]
    grep -q sentinel "$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml"
}

@test "dr-plugin remove: warns when a kit still installs the removed plugin" {
    setup_store || skip "no writable Windows drive path"
    export DRAUGR_KIT_STORE="$DR_TMP/kits"
    run dr-plugin kit -y
    [ "$status" -eq 0 ]

    # Keep the generated kit and warn that it still names the removed plugin.
    run dr-plugin remove plug-a@mkt-a
    [[ "$output" == *"still installs plug-a@mkt-a"* ]]
    [ -f "$DRAUGR_KIT_STORE/plugin-plug-a/spec.yaml" ]
}

# --- the build mound's own environment ----------------------------------------

@test "dr-plugin add: uses HTTPS for GitHub clones" {
    setup_store || skip "no writable Windows drive path"

    # Test the rule that sends GitHub clones through HTTPS. Without it,
    # iha2/superlite registered its marketplace but its install failed with
    # "Connection closed by
    # 140.82.121.4 port 22".
    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    grep -qF 'GIT_CONFIG_COUNT=2' "$DR_MOCK_LOG"
    grep -qF 'GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf' "$DR_MOCK_LOG"
    grep -qF 'GIT_CONFIG_VALUE_0=git@github.com:' "$DR_MOCK_LOG"

    # The rule covers both SSH forms that the plugin CLI can use.
    grep -qF 'GIT_CONFIG_VALUE_1=ssh://git@github.com/' "$DR_MOCK_LOG"
}

@test "dr-plugin add: reports the build and copy steps" {
    setup_store || skip "no writable Windows drive path"

    # Report the host copy, mound creation, and copy into its filesystem.
    run dr-plugin add owner/repo plug-b@mkt-b
    [ "$status" -eq 0 ]
    [[ "$output" == *"copying the library"* ]]
    [[ "$output" == *"creating the build mound"* ]]
    [[ "$output" == *"copying the library into the mound filesystem"* ]]
}

# A Simple English pass once deleted this trap while rewording the comment above
# it, and nothing caught it: build_mound_stop stayed defined, nothing called it,
# and every dr-plugin run left draugr-plugin-build behind, so the next run
# refused until --force. Assert the registration, not only the function, and
# assert it comes first: a trap set after the create cannot remove a mound whose
# create failed.
@test "dr-plugin registers its build mound cleanup before it creates the mound" {
    local t c
    t=$(grep -n 'trap build_mound_stop' "$DR_ROOT/bin/dr-plugin" | head -1 | cut -d: -f1)
    c=$(grep -n 'dr_sbx create --name' "$DR_ROOT/bin/dr-plugin" | head -1 | cut -d: -f1)
    [ -n "$t" ]
    [ -n "$c" ]
    [ "$t" -lt "$c" ]
}

# Hermes reads plugins only from its home directory. Test the commands that
# copy enabled plugins from the read-only mount into a temporary home.

# A library with one enabled plugin and one disabled one.
setup_hermes_store() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    STORE="$(dr_win_root)/draugr-test.${DR_TMP##*/}/store"
    HROOT="$STORE/hermes"
    mkdir -p "$HROOT/seed/alpha" "$HROOT/seed/beta"
    printf 'alpha\n' > "$HROOT/seed/alpha/plugin.yaml"
    printf 'beta\n' > "$HROOT/seed/beta/plugin.yaml"
    # Give each fixture package the commit stamp that dr-plugin writes at
    # publication.
    printf '1111111111111111111111111111111111111111\n' > "$HROOT/seed/alpha/.draugr-sha"
    printf '2222222222222222222222222222222222222222\n' > "$HROOT/seed/beta/.draugr-sha"
    cat > "$HROOT/seed/library.json" <<'JSON'
{"format":1,"plugins":[
 {"name":"alpha","repo":"https://github.com/x/alpha","sha":"1111111111111111111111111111111111111111","subdir":"","tier":"official","version":"1.0.0","enabled":true},
 {"name":"beta","repo":"https://github.com/x/beta","sha":"2222222222222222222222222222222222222222","subdir":"","tier":"community","version":"2.0.0","enabled":false}
]}
JSON
    export DRAUGR_PLUGIN_STORE=$STORE
    export DRAUGR_PLUGIN_AUTO=true
    export DRAUGR_AGENT=hermes-local
    export DRAUGR_MOUNTS=''
    dr_agent_load
}

# Print the shell lines that attach would put in the file.
hermes_attach_lines() {
    dr_agent_plugin_attach
}

# Run the generated commands in a temporary home. The mock records each
# Hermes configuration change.
hermes_attach_apply() {
    local home="$DR_TMP/mhome" mount
    mkdir -p "$home" "$DR_TMP/bin"
    cat > "$DR_TMP/bin/hermes" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$HERMES_CALLS"
SH
    chmod +x "$DR_TMP/bin/hermes"
    hermes_attach_lines > "$DR_TMP/attach.sh"

    # Redirect the mound path to the fixture after testing the original path
    # separately.
    mount=$(dr_path_mound "$HROOT/seed")
    sed -i "s|$mount|$HROOT/seed|g" "$DR_TMP/attach.sh"
    HOME="$home" HERMES_CALLS="$DR_TMP/calls" PATH="$DR_TMP/bin:$PATH" sh "$DR_TMP/attach.sh"
}

@test "hermes library: selects the library only for Hermes projects" {
    setup_hermes_store
    run dr_hermes_library_dir
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT" ]

    # A Claude or Codex project must not pick up this library.
    DRAUGR_AGENT=claude
    run dr_hermes_library_dir
    [ "$status" -ne 0 ]
}

@test "hermes library: skips the mount when all plugins are disabled" {
    setup_hermes_store
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    run dr_hermes_library_dir
    [ "$status" -ne 0 ]
    run dr_hermes_auto_mount
    [ "$status" -ne 0 ]
}

@test "hermes library: lists only enabled plugins" {
    setup_hermes_store
    run dr_hermes_enabled_rows "$HROOT"
    [ "$status" -eq 0 ]
    [[ "$output" == *alpha* ]]
    [[ "$output" != *beta* ]]
}

@test "hermes library: reuses an existing read-only mount" {
    setup_hermes_store
    run dr_hermes_auto_mount
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT/seed:ro" ]

    # A read-only mount the user configured already covers it, so dr-up must
    # not add a second one.
    DRAUGR_MOUNTS="$HROOT/seed:ro"
    run dr_hermes_auto_mount
    [ "$status" -ne 0 ]
    DRAUGR_MOUNTS="${HROOT}:ro"
    run dr_hermes_auto_mount
    [ "$status" -ne 0 ]
}

@test "hermes library: a writable mount is a conflict" {
    setup_hermes_store
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]

    # Write access lets this mound change plugins for every project that
    # shares the library.
    DRAUGR_MOUNTS="$HROOT/seed"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
    DRAUGR_MOUNTS="$HROOT:rw"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes plugins: uses the path inside the mound" {
    setup_hermes_store
    run hermes_attach_lines
    [ "$status" -eq 0 ]

    # The mound sees /c where WSL sees /mnt/c. A host path in the startup
    # file points to the wrong directory.
    [[ "$output" == *"$(dr_path_mound "$HROOT/seed")/alpha"* ]]
    [[ "$output" != *"$HROOT/seed/alpha"* ]]
}

@test "hermes plugins: copies only enabled plugins" {
    setup_hermes_store
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/plugin.yaml" ]
    [ ! -e "$DR_TMP/mhome/.hermes/plugins/beta" ]

    # The commit comes with it, so the next attach can skip the copy.
    [ "$(cat "$DR_TMP/mhome/.hermes/plugins/alpha/.draugr-commit")" = "1111111111111111111111111111111111111111" ]

    # Tell Hermes which plugins to load.
    run cat "$DR_TMP/calls"
    [[ "$output" == *'config set plugins.enabled ["alpha"]'* ]]
}

@test "hermes plugins: skips a plugin at the requested commit" {
    setup_hermes_store
    hermes_attach_apply

    # The marker survives only if the next attach skips the copy.
    touch "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS"
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]

    # Simulate dr-plugin add by updating the package stamp and the receipt
    # together.
    jq '(.plugins[] | select(.name=="alpha")).sha = "3333333333333333333333333333333333333333"' \
        "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    printf '3333333333333333333333333333333333333333\n' > "$HROOT/seed/alpha/.draugr-sha"
    hermes_attach_apply
    [ ! -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]
}

@test "hermes plugins: stops if the mount still shows an older commit" {
    setup_hermes_store
    hermes_attach_apply
    touch "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS"

    # A running mound can still see the previous seed directory after
    # publication. Change only the host receipt to simulate an outdated
    # mount.
    jq '(.plugins[] | select(.name=="alpha")).sha = "3333333333333333333333333333333333333333"' \
        "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"

    run hermes_attach_apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"older library"* ]]
    # The previous package must keep its original stamp.
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]
    [ "$(cat "$DR_TMP/mhome/.hermes/plugins/alpha/.draugr-commit")" = \
      1111111111111111111111111111111111111111 ]
}

@test "hermes plugins: removes disabled plugins from the mound" {
    setup_hermes_store
    hermes_attach_apply
    [ -d "$DR_TMP/mhome/.hermes/plugins/alpha" ]

    # Even with all plugins disabled, the next attach must remove old
    # copies.
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    hermes_attach_apply
    [ ! -e "$DR_TMP/mhome/.hermes/plugins/alpha" ]
    run cat "$DR_TMP/calls"
    [[ "$output" == *'config set plugins.enabled []'* ]]
}

@test "hermes plugins: keeps plugins installed by hand" {
    setup_hermes_store
    hermes_attach_apply

    # A manual installation has no Draugr stamp. Keep it during cleanup.
    mkdir -p "$DR_TMP/mhome/.hermes/plugins/by-hand"
    touch "$DR_TMP/mhome/.hermes/plugins/by-hand/plugin.yaml"
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/by-hand/plugin.yaml" ]
}

@test "hermes plugins: skips the copy if no library exists" {
    setup_hermes_store
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# After a normal return, the EXIT trap loses access to local variables. On a
# failure, dr_die exits while those variables still exist. Keep cleanup
# state outside the function to release the lock in both cases.
@test "hermes plugins: cleanup state survives a function return" {
    local body
    body=$(sed -n '/^_dr_hp_cleanup()/,/^}/p' "$DR_ROOT/lib/plugins/hermes.sh")
    [ -n "$body" ]
    run grep -E '\$\{?_hp_' <<< "$body"
    [ "$status" -ne 0 ] || {
        printf 'the cleanup reads a local of dr_hermes_plugins:\n%s\n' "$output" >&2
        return 1
    }
    run grep -E '_DR_HP_LOCK' <<< "$body"
    [ "$status" -eq 0 ]
}

@test "dr-plugin: rejects search for agents without a catalog" {
    # Only the Hermes image has this catalog. Claude and Codex use a
    # marketplace.
    run grep -n 'search requires the Hermes catalog' "$DR_ROOT/bin/dr-plugin"
    [ "$status" -eq 0 ]

    # Reject search before reaching the Claude Code branch.
    local s c
    s=$(grep -n 'search requires the Hermes catalog' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    c=$(grep -n 'This implementation uses the Claude Code layout' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    [ "$s" -lt "$c" ]
}

# Validate every catalog field that supplies a path, URL or Git revision.
hermes_install_guard() {
    # Avoid the name entry because _dr_hp_install defines a local variable
    # with that name.
    local guard_entry=$1
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_root="$HROOT" _hp_seed="$HROOT/seed" _hp_stage="$DR_TMP/stage"
    local _hp_build="$DR_TMP/build" _hp_json="$DR_TMP/stage/seed/library.json"
    local _hp_work=/home/agent/draugr-plugins _hp_mound=stub
    mkdir -p "$_hp_stage/seed"
    printf '{"format":1,"plugins":[]}\n' > "$_hp_json"
    _dr_hp_start() { return 0; }
    _dr_hp_catalog() { printf '%s\n' "$guard_entry"; }
    _dr_hp_fetch() { return 0; }
    _dr_hp_consent_check() { return 0; }
    _dr_hp_install gamma
}

@test "hermes plugins: rejects a catalog entry without a full commit ID" {
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\tabc123\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *commit* ]]
}

@test "hermes plugins: requires an HTTPS repository" {
    run hermes_install_guard "$(printf 'repo\tgit@github.com:x/g\nsha\t%040d\ntier\tofficial\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *https* ]]
}

@test "hermes plugins: rejects unsafe subdirectory names" {
    # A subdirectory outside the clone can put unrelated files in the
    # library.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t%040d\nsubdir\t../../etc\ntier\tofficial\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *subdirectory* ]]
}

@test "hermes plugins: rejects an unknown tier" {
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t%040d\ntier\twhatever\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *tier* ]]
}

@test "hermes plugins: reads permissions from the plugin manifest" {
    # In the catalog, 3307 of 3333 entries list tools and hooks under
    # capabilities. Only the plugin manifest can request permissions.
    local body
    . "$DR_ROOT/lib/plugins/hermes.sh"
    body=$(_dr_hp_consent_script)
    [ -n "$body" ]
    [[ "$body" == *plugin.yaml* ]]
    run grep -F 'DR_HERMES_CATALOG' <<< "$body"
    [ "$status" -ne 0 ]
}


@test "hermes plugins: skips the copy when automatic installation is off" {
    setup_hermes_store
    DRAUGR_PLUGIN_AUTO=false
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    # Enable installation as a control. The same fixture must now produce
    # commands.
    DRAUGR_PLUGIN_AUTO=true
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -n "$output" ]
}

@test "hermes plugins: rejects a 40-character commit ID with nonhexadecimal characters" {
    # A length of 40 alone cannot establish that the Git revision is
    # hexadecimal.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\tzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *commit* ]]
}

@test "hermes plugins: rejects hexadecimal commit IDs shorter than 40 characters" {
    # The catalog requires a full commit ID. A short ID can become
    # ambiguous.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t1234567890abcdef1234\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *short* ]]
}

@test "hermes plugins: dr-status and dr-doctor report the library" {
    # Report the Hermes library in both dr-status and dr-doctor.
    run grep -n 'dr_hermes_library_dir' "$DR_ROOT/bin/dr-status"
    [ "$status" -eq 0 ]
    run grep -n 'dr_plugin_mount_conflict' "$DR_ROOT/bin/dr-status"
    [ "$status" -eq 0 ]
    run grep -n 'hermes plugins' "$DR_ROOT/bin/dr-doctor"
    [ "$status" -eq 0 ]
    run grep -n 'dr_plugin_mount_conflict' "$DR_ROOT/bin/dr-doctor"
    [ "$status" -eq 0 ]
}

# Every command that can act on a mount has to ask. A check nothing calls
# protects nothing, and dr-up is the one that refuses to build.
@test "plugin store: every command that should ask asks" {
    local _f
    for _f in bin/dr-up bin/dr-status bin/dr-doctor lib/plugins/codex.sh; do
        run grep -n 'dr_plugin_mount_conflict' "$DR_ROOT/$_f"
        [ "$status" -eq 0 ]
    done

    # dr-up stops; the others report. Check that dr-up stops.
    run grep -n -A 1 'if _bad_mount=$(dr_plugin_mount_conflict)' "$DR_ROOT/bin/dr-up"
    [ "$status" -eq 0 ]
    [[ "$output" == *dr_die* ]]
}

# Writing plugins.enabled skips the consent prompt. Reject any plugin whose
# permissions Draugr cannot determine.

# Run the mound-side payload against a fixture manifest.
hermes_consent_payload() {
    . "$DR_ROOT/lib/plugins/hermes.sh"
    mkdir -p "$DR_TMP/w/out/demo"
    if [ -n "${1:-}" ]; then printf '%s\n' "$1" > "$DR_TMP/w/out/demo/plugin.yaml"; fi
    sh -c "$(_dr_hp_consent_script)" sh "$DR_TMP/w" demo
}

# Run the host side with a stubbed sbx that gives a chosen answer and status.
hermes_consent_host() {
    local _out=$1 _rc=$2
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_work=/home/agent/draugr-plugins _hp_mound=stub
    dr_sbx() { [ -z "$_out" ] || printf '%s\n' "$_out"; return "$_rc"; }
    _dr_hp_consent_check demo
}

@test "hermes consent: detects an unquoted capabilities key" {
    run hermes_consent_payload 'capabilities:
  - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]
}

@test "hermes consent: detects a quoted capabilities key" {
    # YAML accepts single and double quotes around keys. Test both.
    run hermes_consent_payload '"capabilities":
  - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]

    run hermes_consent_payload "'capabilities':
  - fs"
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]
}

@test "hermes consent: accepts a manifest without declared capabilities" {
    # Accept a manifest without a declaration as a control.
    run hermes_consent_payload 'name: demo
description: does a thing'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:clean' ]
}

@test "hermes consent: ignores a nested capabilities block" {
    # A nested capabilities block describes tools and hooks. Only the
    # top-level key requests permissions.
    run hermes_consent_payload 'tools:
  capabilities:
    - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:clean' ]
}

@test "hermes consent: reports a missing manifest" {
    run hermes_consent_payload ''
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:nomanifest' ]
}

@test "hermes consent: rejects the plugin if inspection fails" {
    # A failed exec once counted as a clean manifest. Simulate an
    # unavailable build mound.
    run hermes_consent_host '' 1
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot read the manifest"* ]]
}

@test "hermes consent: rejects a plugin without a manifest" {
    run hermes_consent_host 'draugr-capabilities:nomanifest' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"no plugin.yaml"* ]]
}

@test "hermes consent: rejects an unreadable inspection result" {
    run hermes_consent_host 'sbx: starting sandbox' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"no usable answer"* ]]
}

@test "hermes consent: ignores a banner before the inspection result" {
    # Ignore unrelated stdout. Only a marked line contains the result.
    run hermes_consent_host 'sbx: starting sandbox
draugr-capabilities:clean' 0
    [ "$status" -eq 0 ]
}

@test "hermes consent: rejects a plugin that declares a capability" {
    run hermes_consent_host 'draugr-capabilities:declared' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"declares capabilities"* ]]
}

# Protect shared libraries even if the current agent never installs from
# them.

@test "hermes library: detects writable mounts for all agents" {
    setup_hermes_store
    DRAUGR_AGENT=claude
    DRAUGR_MOUNTS="$HROOT:rw"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT:rw" ]
}

@test "hermes library: detects writable mounts when automatic installation is off" {
    setup_hermes_store
    DRAUGR_PLUGIN_AUTO=false
    DRAUGR_MOUNTS="$HROOT:rw"
    # Disabling installation leaves the mount writable.
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes library: detects writable mounts when every plugin is disabled" {
    setup_hermes_store
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    DRAUGR_MOUNTS="$HROOT/seed"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes library: accepts a read-only mount of the same path" {
    # The control, for all three above.
    setup_hermes_store
    DRAUGR_AGENT=claude
    DRAUGR_MOUNTS="$HROOT:ro"
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]
}

@test "codex library: detects writable mounts for all agents" {
    setup_store
    DRAUGR_AGENT=hermes-local
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:rw"
    mkdir -p "$DRAUGR_PLUGIN_STORE/codex"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
}

# The packages a Claude or Antigravity project installs live in the store's
# seed directory, which is a sibling of codex, hermes and antigravity. When
# there was one conflict check per agent, each guarded only its own
# directory and no check named seed, so every project could mount the
# packages writable and change what other mounds install.
@test "plugin store: a writable mount of the Claude packages is a conflict" {
    setup_store
    DRAUGR_AGENT=claude
    DRAUGR_MOUNTS="$STORE/seed:rw"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
    [ "$output" = "$STORE/seed:rw" ]

    # A mount with no suffix lets sbx choose the mode, so it counts too.
    DRAUGR_MOUNTS="$STORE/seed"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]

    # The control. Read-only access to the same path is what Draugr adds
    # itself, so it must not be reported.
    DRAUGR_MOUNTS="$STORE/seed:ro"
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

# A project of any agent can write through a mount, so the check must not
# read DRAUGR_AGENT or DRAUGR_PLUGIN_AUTO.
@test "plugin store: the Claude packages are guarded for every agent" {
    setup_store
    DRAUGR_MOUNTS="$STORE/seed:rw"
    for _agent in claude codex hermes-local antigravity; do
        DRAUGR_AGENT=$_agent
        DRAUGR_PLUGIN_AUTO=false
        run dr_plugin_mount_conflict
        [ "$status" -eq 0 ]
    done
}

# The per-agent checks each gave up when their own directory was absent.
# On a host whose store held only a Claude library, that left every check
# silent and a writable mount of the whole store unreported.
@test "plugin store: a writable mount is a conflict before any library exists" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO"
    STORE="$(dr_win_root)/draugr-test.${DR_TMP##*/}/empty-store"
    export DRAUGR_PLUGIN_STORE="$STORE"

    # Name the store exactly. Nothing is on disk, so this is the case a
    # check that resolved both paths first would miss.
    DRAUGR_MOUNTS="$STORE:rw"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
    [ "$output" = "$STORE:rw" ]

    # A parent of the store reaches it once dr-plugin creates it. This one
    # needs the parent on disk, which it is.
    mkdir -p "$STORE"
    DRAUGR_MOUNTS="${STORE%/*}:rw"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
}

@test "plugin store: no store setting means nothing to guard" {
    REPO=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$REPO"
    unset DRAUGR_PLUGIN_STORE
    DRAUGR_MOUNTS="$REPO:rw"
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "plugin library root: returns the path regardless of the current agent" {
    setup_hermes_store
    DRAUGR_AGENT=claude
    DRAUGR_PLUGIN_AUTO=false
    run dr_plugin_library_root hermes
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT" ]

    # Still nothing when there is no library of that name at all.
    run dr_plugin_library_root nosuchagent
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "plugin advice: dr-up does not offer to turn the check off" {
    # Never offer DRAUGR_PLUGIN_AUTO=false as a way to remove write access.
    run grep -n 'DRAUGR_PLUGIN_AUTO=false' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *":ro suffix"* ]]
    run sed -n '/write access to the Codex plugin library/,/^fi/p' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO=false"* ]]
    run sed -n '/write access to the Hermes plugin library/,/^fi/p' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO=false"* ]]
}

# --- search must not disturb a build -----------------------------------------

@test "hermes search: uses a private workspace for each search" {
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_root="$HROOT" _hp_build="$HROOT/.build"
    local _hp_mound="$DR_MOCK_NAME-plugin-build-hermes"
    local seen_build='' seen_mound=''
    mkdir -p "$_hp_build"
    printf 'a build in progress\n' > "$_hp_build/marker"

    # Record what the search would build in, then stop before sbx is called.
    _dr_hp_start() { seen_build=$_hp_build; seen_mound=$_hp_mound; return 1; }
    dr_sbx() { return 0; }
    _dr_hp_start_standalone text || true

    [ -n "$seen_build" ]
    [ "$seen_build" != "$HROOT/.build" ]
    [ "$seen_mound" != "$DR_MOCK_NAME-plugin-build-hermes" ]
    # The work of a build that holds the lock is still there.
    [ -f "$HROOT/.build/marker" ]
}

@test "hermes search: removes only the workspace for this search" {
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_root="$HROOT"
    mkdir -p "$HROOT/.build"
    printf 'a build in progress\n' > "$HROOT/.build/marker"

    _dr_hp_start() { return 0; }
    dr_sbx() { return 0; }
    _dr_hp_start_standalone text >/dev/null 2>&1 || true
    _dr_hp_cleanup

    [ -f "$HROOT/.build/marker" ]
}

@test "hermes plugins: keeps existing mounds if creation fails" {
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_build="$DR_TMP/build" _hp_mound=taken-by-someone-else
    local removed="$DR_TMP/removed"
    mkdir -p "$_hp_build"

    dr_sandbox_exists() { return 1; }
    dr_sbx() {
        case "$1" in
            create) return 1 ;;
            rm) printf '%s\n' "$3" >> "$removed" ;;
        esac
        return 0
    }
    # Run creation and cleanup in one subshell because dr_die exits. Record
    # the result in a file so the parent can read it.
    ( trap _dr_hp_cleanup EXIT; _dr_hp_start ) >/dev/null 2>&1 || true
    # A failed create must never cause cleanup to remove someone else's
    # mound.
    [ ! -f "$removed" ]
}

@test "hermes plugins: publication stamps the package with its commit" {
    # Test the command that writes the stamp as well as the one that reads
    # it.
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_root="$HROOT" _hp_seed="$HROOT/seed" _hp_stage="$DR_TMP/stage"
    local _hp_build="$DR_TMP/build" _hp_json="$DR_TMP/stage/seed/library.json"
    local _hp_work=/home/agent/draugr-plugins _hp_mound=stub
    # Avoid the name sha because _dr_hp_install declares a local variable
    # with that name.
    local guard_sha=4444444444444444444444444444444444444444
    mkdir -p "$_hp_stage/seed"
    printf '{"format":1,"plugins":[]}\n' > "$_hp_json"

    _dr_hp_start() { return 0; }
    _dr_hp_catalog() {
        printf 'repo\thttps://github.com/x/gamma\nsha\t%s\ntier\tofficial\nversion\t1.0.0\n' "$guard_sha"
    }
    _dr_hp_fetch() { return 0; }
    _dr_hp_consent_check() { return 0; }
    # Stand in for the export out of the build mound.
    dr_sbx() {
        case "$1" in
            cp) mkdir -p "$_hp_stage/seed/gamma"
                printf 'code\n' > "$_hp_stage/seed/gamma/main.py" ;;
        esac
        return 0
    }
    run _dr_hp_install gamma
    [ "$status" -eq 0 ]
    [ "$(cat "$_hp_stage/seed/gamma/.draugr-sha")" = "$guard_sha" ]
}

# ---------------------------------------------------------------------------
# Antigravity plugins
#
# Antigravity keeps no packages. It installs the ones in the Claude library,
# so the fixture builds a Claude library and a small file of choices beside
# it. See lib/plugins/antigravity.sh.
# ---------------------------------------------------------------------------

setup_agy_store() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    STORE="$(dr_win_root)/draugr-test.${DR_TMP##*/}/store"
    AROOT="$STORE/antigravity"
    mkdir -p "$STORE/seed/cache/mkt1/alpha/1.0.0/.claude-plugin" \
             "$STORE/seed/cache/mkt2/beta/2.0.0/.claude-plugin" \
             "$AROOT"
    printf '{"name":"alpha","version":"1.0.0"}\n' \
        > "$STORE/seed/cache/mkt1/alpha/1.0.0/.claude-plugin/plugin.json"
    printf '{"name":"beta","version":"2.0.0"}\n' \
        > "$STORE/seed/cache/mkt2/beta/2.0.0/.claude-plugin/plugin.json"

    # installPath records the path inside the build mound, which is why
    # dr_claude_library_rows builds its own path instead of reading it.
    cat > "$STORE/seed/installed_plugins.json" <<'JSON'
{"version":2,"plugins":{
 "alpha@mkt1":[{"scope":"user","installPath":"/home/agent/seed/cache/mkt1/alpha/1.0.0",
   "version":"1.0.0","gitCommitSha":"1111111111111111111111111111111111111111"}],
 "beta@mkt2":[{"scope":"user","installPath":"/home/agent/seed/cache/mkt2/beta/2.0.0",
   "version":"2.0.0","gitCommitSha":"2222222222222222222222222222222222222222"}]
}}
JSON
    cat > "$AROOT/library.json" <<'JSON'
{"format":1,"plugins":[
 {"id":"alpha@mkt1","name":"alpha","version":"1.0.0",
  "sha":"1111111111111111111111111111111111111111",
  "path":"cache/mkt1/alpha/1.0.0","enabled":true},
 {"id":"beta@mkt2","name":"beta","version":"2.0.0",
  "sha":"2222222222222222222222222222222222222222",
  "path":"cache/mkt2/beta/2.0.0","enabled":false}
]}
JSON
    export DRAUGR_PLUGIN_STORE=$STORE
    export DRAUGR_PLUGIN_AUTO=true
    export DRAUGR_AGENT=antigravity
    export DRAUGR_MOUNTS=''
    dr_agent_load
}

# Stand in for agy. It keeps the installed list in a file, names a plugin
# from its manifest as agy does, and fails an uninstall of a plugin that is
# not installed, which agy also does.
agy_mock_install() {
    mkdir -p "$DR_TMP/bin"
    cat > "$DR_TMP/bin/agy" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$AGY_CALLS"
: > "$AGY_STATE" 2>/dev/null || true
case "$1 $2" in
"plugin list")
    # AGY_LIST_FAILS makes the query fail the way a broken agy would. An
    # empty list and a failed query are different answers, and Draugr used
    # to read them the same.
    [ -n "${AGY_LIST_FAILS:-}" ] && exit 1
    printf '['
    _first=1
    while IFS= read -r _n; do
        [ -n "$_n" ] || continue
        [ "$_first" = 1 ] || printf ','
        _first=0
        printf '{"name":"%s","enabled":true,"version":"1.0.0"}' "$_n"
    done < "$AGY_INSTALLED"
    printf ']\n'
    ;;
"plugin install")
    _n=$(sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' "$3/.claude-plugin/plugin.json" | head -1)
    [ -n "$_n" ] || exit 1
    grep -qxF "$_n" "$AGY_INSTALLED" || printf '%s\n' "$_n" >> "$AGY_INSTALLED"
    ;;
"plugin uninstall")
    # AGY_UNINSTALL_FAILS leaves the plugin installed and reports failure,
    # so a test can check what Draugr does with its own record then.
    [ -n "${AGY_UNINSTALL_FAILS:-}" ] && exit 1
    grep -qxF "$3" "$AGY_INSTALLED" || exit 1
    grep -vxF "$3" "$AGY_INSTALLED" > "$AGY_INSTALLED.next" || true
    mv "$AGY_INSTALLED.next" "$AGY_INSTALLED"
    ;;
esac
SH
    chmod +x "$DR_TMP/bin/agy"
    : > "$DR_TMP/installed"
    : > "$DR_TMP/calls"
}

# Write the generated commands, pointing them at the fixture instead of the
# mound, and run them in a temporary home.
agy_attach_apply() {
    local mount
    mkdir -p "$DR_TMP/ahome"
    dr_agent_plugin_attach > "$DR_TMP/attach.sh" || return 1
    mount=$(dr_path_mound "$STORE/seed")
    sed -i "s|$mount|$STORE/seed|g" "$DR_TMP/attach.sh"
    HOME="$DR_TMP/ahome" AGY_CALLS="$DR_TMP/calls" \
        AGY_INSTALLED="$DR_TMP/installed" AGY_STATE="$DR_TMP/state" \
        PATH="$DR_TMP/bin:$PATH" sh "$DR_TMP/attach.sh"
}

@test "antigravity library: reads the Claude library and builds its own paths" {
    setup_agy_store
    run dr_claude_library_rows
    [ "$status" -eq 0 ]
    # The path comes from the identity and version, not from installPath.
    [[ "$output" == *"alpha@mkt1"*"1.0.0"*"cache/mkt1/alpha/1.0.0"* ]]
    [[ "$output" == *"beta@mkt2"*"2.0.0"*"cache/mkt2/beta/2.0.0"* ]]
    [[ "$output" != *"/home/agent/"* ]]
}

@test "antigravity library: selects the library only for Antigravity projects" {
    setup_agy_store
    run dr_antigravity_library_dir
    [ "$status" -eq 0 ]
    [ "$output" = "$AROOT" ]

    # Another agent must not pick up these choices.
    DRAUGR_AGENT=claude
    run dr_antigravity_library_dir
    [ "$status" -ne 0 ]
    DRAUGR_AGENT=codex
    run dr_antigravity_library_dir
    [ "$status" -ne 0 ]
}

@test "antigravity library: skips the mount when no plugin is enabled" {
    setup_agy_store
    run dr_antigravity_library_dir
    [ "$status" -eq 0 ]

    # Disable the only enabled plugin.
    jq '(.plugins[] | select(.id=="alpha@mkt1")).enabled=false' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"
    run dr_antigravity_library_dir
    [ "$status" -ne 0 ]
    run dr_antigravity_auto_mount
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "antigravity library: mounts the Claude library, not its own root" {
    setup_agy_store
    run dr_antigravity_mount_dir
    [ "$status" -eq 0 ]
    # The packages live in the Claude library. Mounting the Antigravity
    # root would carry the choices and no package at all.
    [ "$output" = "$STORE/seed" ]
    [ "$output" != "$AROOT" ]
    [ "$output" != "$AROOT/seed" ]
}

@test "antigravity library: lists only enabled plugins" {
    setup_agy_store
    run dr_antigravity_enabled_rows "$AROOT"
    [ "$status" -eq 0 ]
    [[ "$output" == *alpha* ]]
    [[ "$output" != *beta* ]]
}

@test "antigravity library: reuses an existing read-only mount" {
    setup_agy_store
    run dr_antigravity_auto_mount
    [ "$status" -eq 0 ]
    [ "$output" = "$STORE/seed:ro" ]

    # A read-only mount of the store already covers the packages.
    DRAUGR_MOUNTS="$STORE:ro"
    run dr_antigravity_auto_mount
    [ "$status" -ne 0 ]
    [ -z "$output" ]

    # A writable mount does not count as covering it.
    DRAUGR_MOUNTS="$STORE"
    run dr_antigravity_auto_mount
    [ "$status" -eq 0 ]
}

@test "antigravity library: a writable mount of the store is a conflict" {
    setup_agy_store
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]

    DRAUGR_MOUNTS="$STORE:ro"
    run dr_plugin_mount_conflict
    [ "$status" -ne 0 ]

    # The choices live inside the store, so a writable mount of the store
    # reaches them.
    DRAUGR_MOUNTS="$STORE"
    run dr_plugin_mount_conflict
    [ "$status" -eq 0 ]
    [ "$output" = "$STORE" ]
}

@test "antigravity plugins: installs each enabled plugin from the mound path" {
    setup_agy_store
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [[ "$output" == *"_dr_agy_install alpha"* ]]
    [[ "$output" != *"_dr_agy_install beta"* ]]
    # The source must be the path inside the mound, not the host path.
    [[ "$output" == *"$(dr_path_mound "$STORE/seed")/cache/mkt1/alpha/1.0.0"* ]]
    [[ "$output" == *"_dr_agy_sweep"* ]]
}

@test "antigravity plugins: records the version and commit it installed" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    [ "$(cat "$DR_TMP/installed")" = alpha ]
    # The stamp carries both, so a republished package at the same version
    # is still installed again.
    [ "$(cat "$DR_TMP/ahome/.draugr/agy-plugins/alpha")" \
        = "1.0.0 1111111111111111111111111111111111111111" ]
}

@test "antigravity plugins: installs again only when the package changed" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 1 ]

    # Nothing changed, so attaching again must not install.
    agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 1 ]

    # A new commit at the same version must install again. A real
    # republication moves two records: the choice in the Antigravity
    # library, and the manifest of the Claude library this mound mounts.
    # Moving only the first is a stale mount, which the test below covers.
    agy_set_commit 3333333333333333333333333333333333333333 both
    agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 2 ]
}

# Point the recorded commit at a new value. "choice" moves only the
# Antigravity library, "both" moves the mounted Claude manifest with it.
agy_set_commit() {
    local sha=$1 where=$2
    jq --arg s "$sha" '(.plugins[] | select(.id=="alpha@mkt1")).sha=$s' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"
    [ "$where" = both ] || return 0
    jq --arg s "$sha" '.plugins["alpha@mkt1"][0].gitCommitSha=$s' \
        "$STORE/seed/installed_plugins.json" > "$STORE/seed/ip.next"
    mv "$STORE/seed/ip.next" "$STORE/seed/installed_plugins.json"
}

# The package directory is named for the version and not the commit, so an
# older mount holding the same version looks right. Draugr installed it and
# then wrote the requested commit as the stamp, after which every later
# attach skipped the update, a security fix included.
@test "antigravity plugins: refuses a mounted package at an older commit" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    local stamp="$DR_TMP/ahome/.draugr/agy-plugins/alpha"
    [ "$(cat "$stamp")" = "1.0.0 1111111111111111111111111111111111111111" ]

    # Move the choice forward and leave the mounted library where it was,
    # which is what a mound built before the republication sees.
    agy_set_commit 3333333333333333333333333333333333333333 choice

    run agy_attach_apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"the library copy of alpha is at"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]

    # The old package must not be recorded under the new commit.
    [ "$(cat "$stamp")" = "1.0.0 1111111111111111111111111111111111111111" ]
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 1 ]
}

@test "antigravity plugins: refuses a mounted library that records no commit" {
    setup_agy_store
    agy_mock_install
    jq 'del(.plugins["alpha@mkt1"][0].gitCommitSha)' \
        "$STORE/seed/installed_plugins.json" > "$STORE/seed/ip.next"
    mv "$STORE/seed/ip.next" "$STORE/seed/installed_plugins.json"

    run agy_attach_apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"records no commit"* ]]
    [ ! -e "$DR_TMP/ahome/.draugr/agy-plugins/alpha" ]
}

# A removal that failed used to delete Draugr's record anyway. The plugin
# stayed installed with its hooks live, and nothing afterwards knew Draugr
# had put it there, so it was never removed and never reported.
@test "antigravity plugins: a failed removal keeps Draugr's record" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    local stamp="$DR_TMP/ahome/.draugr/agy-plugins/alpha"
    [ -f "$stamp" ]

    jq '(.plugins[] | select(.id=="alpha@mkt1")).enabled=false' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"

    AGY_UNINSTALL_FAILS=1 run agy_attach_apply
    [[ "$output" == *"could not remove the plugin alpha"* ]]
    [[ "$output" == *"next attach tries again"* ]]
    # The record stays, and the plugin is still installed.
    [ -f "$stamp" ]
    [ "$(cat "$DR_TMP/installed")" = alpha ]

    # The next attach, with a working agy, finishes the job.
    agy_attach_apply
    [ ! -e "$stamp" ]
    [ -z "$(cat "$DR_TMP/installed")" ]
}

# An empty list and a failed query are different answers. Reading them the
# same made a failed query look like "nothing is installed", and the sweep
# then deleted every record while the plugins stayed.
@test "antigravity plugins: a failed list removes nothing" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    local stamp="$DR_TMP/ahome/.draugr/agy-plugins/alpha"
    [ -f "$stamp" ]

    jq '(.plugins[] | select(.id=="alpha@mkt1")).enabled=false' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"

    AGY_LIST_FAILS=1 run agy_attach_apply
    [[ "$output" == *"could not read the installed Antigravity plugins"* ]]
    [[ "$output" == *"not removing any plugin"* ]]
    [ -f "$stamp" ]
    [ "$(cat "$DR_TMP/installed")" = alpha ]
}

# A record says Draugr installed the plugin once. It does not say the plugin
# is there now, and a query that failed cannot show it either. Trusting the
# record then left a project without a plugin it asks for, and said nothing.
@test "antigravity plugins: a failed list installs again" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 1 ]

    # Nothing changed, so a working agy still does not install again.
    agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 1 ]

    AGY_LIST_FAILS=1 agy_attach_apply
    [ "$(grep -c 'plugin install' "$DR_TMP/calls")" -eq 2 ]
}

# The control for the two above. With a working agy the sweep still
# removes the plugin and its record, so neither test passes because the
# sweep stopped working altogether.
@test "antigravity plugins: a working agy still sweeps" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    jq '(.plugins[] | select(.id=="alpha@mkt1")).enabled=false' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"

    agy_attach_apply
    [ ! -e "$DR_TMP/ahome/.draugr/agy-plugins/alpha" ]
    [ -z "$(cat "$DR_TMP/installed")" ]
}

@test "antigravity plugins: removes a plugin you disabled" {
    setup_agy_store
    agy_mock_install
    agy_attach_apply
    [ "$(cat "$DR_TMP/installed")" = alpha ]

    jq '(.plugins[] | select(.id=="alpha@mkt1")).enabled=false' \
        "$AROOT/library.json" > "$AROOT/library.next"
    mv "$AROOT/library.next" "$AROOT/library.json"
    agy_attach_apply
    [ -z "$(cat "$DR_TMP/installed")" ]
    run grep -c 'plugin uninstall alpha' "$DR_TMP/calls"
    [ "$output" -eq 1 ]
    [ ! -f "$DR_TMP/ahome/.draugr/agy-plugins/alpha" ]
}

@test "antigravity plugins: leaves a plugin you installed by hand" {
    setup_agy_store
    agy_mock_install
    # No Draugr stamp for this one, so the sweep must not touch it.
    printf 'handmade\n' > "$DR_TMP/installed"
    agy_attach_apply
    run grep -qxF handmade "$DR_TMP/installed"
    [ "$status" -eq 0 ]
    run grep 'plugin uninstall handmade' "$DR_TMP/calls"
    [ "$status" -ne 0 ]
}

@test "antigravity plugins: stops when the mount has no package" {
    setup_agy_store
    agy_mock_install
    mkdir -p "$DR_TMP/ahome"
    dr_agent_plugin_attach > "$DR_TMP/attach.sh"
    # Point the script at a package that is not there, as an old mount does.
    sed -i "s|$(dr_path_mound "$STORE/seed")|$STORE/absent|g" "$DR_TMP/attach.sh"
    run env HOME="$DR_TMP/ahome" AGY_CALLS="$DR_TMP/calls" \
        AGY_INSTALLED="$DR_TMP/installed" AGY_STATE="$DR_TMP/state" \
        PATH="$DR_TMP/bin:$PATH" sh "$DR_TMP/attach.sh"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no package for alpha"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "antigravity plugins: sends nothing when automatic installation is off" {
    setup_agy_store
    DRAUGR_PLUGIN_AUTO=false
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# --- withdrawing a choice -----------------------------------------------------

# Run the Antigravity dr-plugin verbs against the fixture store.
agy_plugin() {
    . "$DR_ROOT/lib/plugins/antigravity.sh"
    dr_antigravity_plugins "$@"
}

# Take the package out of the Claude library, which is what an uninstall
# there leaves behind: a choice pointing at nothing.
agy_drop_package() {
    jq 'del(.plugins["alpha@mkt1"])' "$STORE/seed/installed_plugins.json" \
        > "$STORE/seed/ip.next"
    mv "$STORE/seed/ip.next" "$STORE/seed/installed_plugins.json"
    rm -rf "$STORE/seed/cache/mkt1/alpha"
}

# A disable used to read the Claude library, so a package removed there made
# the choice impossible to withdraw. The plugin stayed enabled and every
# mound that already had it kept running it.
@test "dr-plugin disable: turns a plugin off after its package is gone" {
    setup_agy_store
    agy_plugin enable alpha@mkt1
    [ "$(jq -r '.plugins[] | select(.id=="alpha@mkt1").enabled' "$AROOT/library.json")" \
        = true ]

    agy_drop_package
    run agy_plugin disable alpha@mkt1
    [ "$status" -eq 0 ]
    [ "$(jq -r '.plugins[] | select(.id=="alpha@mkt1").enabled' "$AROOT/library.json")" \
        = false ]
    # A disabled plugin is no longer offered to a mound.
    run dr_antigravity_enabled_rows "$AROOT"
    [ -z "$output" ]
}

# The control. An enable needs the files, so it must still refuse, or the
# fix above would have turned off the check for both verbs.
@test "dr-plugin enable: still refuses when the package is gone" {
    setup_agy_store
    agy_plugin enable alpha@mkt1
    agy_drop_package
    run agy_plugin enable alpha@mkt1
    [ "$status" -ne 0 ]
    [[ "$output" == *"not in the Claude plugin library"* ]]
    # The earlier choice is untouched, so nothing is silently withdrawn.
    [ "$(jq -r '.plugins[] | select(.id=="alpha@mkt1").enabled' "$AROOT/library.json")" \
        = true ]
}

@test "dr-plugin disable: refuses an identity nothing has heard of" {
    setup_agy_store
    run agy_plugin disable nosuch@mkt1
    [ "$status" -ne 0 ]
    [[ "$output" == *"nothing is chosen for nosuch@mkt1"* ]]
}

# Disabling one choice must not touch the others.
@test "dr-plugin disable: leaves every other choice alone" {
    setup_agy_store
    agy_plugin enable alpha@mkt1
    agy_plugin enable beta@mkt2
    agy_drop_package
    agy_plugin disable alpha@mkt1
    [ "$(jq -r '.plugins[] | select(.id=="beta@mkt2").enabled' "$AROOT/library.json")" \
        = true ]
    [ "$(jq -r '.plugins | length' "$AROOT/library.json")" -eq 2 ]
    # The recorded version and commit of the untouched choice stay put.
    [ "$(jq -r '.plugins[] | select(.id=="beta@mkt2").sha' "$AROOT/library.json")" \
        = 2222222222222222222222222222222222222222 ]
}

@test "dr-plugin: routes Antigravity before the Claude Code layout" {
    # The Claude Code branch cannot serve Antigravity: agy ignores the cache
    # directory variable, so the library it would build is never read.
    local a c s
    a=$(grep -n 'DRAUGR_AGENT" = antigravity' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    c=$(grep -n 'This implementation uses the Claude Code layout' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    [ -n "$a" ]
    [ "$a" -lt "$c" ]

    # Also before the search refusal, so Antigravity gives its own answer.
    s=$(grep -n 'search requires the Hermes catalog' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    [ "$a" -lt "$s" ]
}
