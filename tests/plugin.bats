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

# ---------------------------------------------------------------------------
# The Hermes library
#
# Hermes cannot be sent to a mounted library: it reads plugins from one fixed
# directory in its home. So Draugr mounts the library read-only and copies
# each enabled plugin in at attach. These tests cover the library helpers and
# the lines that attach emits, by running them against a fixture home.
# ---------------------------------------------------------------------------

# A library with one enabled plugin and one disabled one.
setup_hermes_store() {
    REPO=$(dr_make_win_repo) || return 1
    cd "$REPO" || return 1
    STORE="$(dr_win_root)/draugr-test.${DR_TMP##*/}/store"
    HROOT="$STORE/hermes"
    mkdir -p "$HROOT/seed/alpha" "$HROOT/seed/beta"
    printf 'alpha\n' > "$HROOT/seed/alpha/plugin.yaml"
    printf 'beta\n' > "$HROOT/seed/beta/plugin.yaml"
    # dr-plugin stamps each published package with the commit it was built
    # from, and the mound refuses to place one whose stamp does not match.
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

# Run those lines against a fixture home, with a hermes that records what it
# was asked to set. Running them is the only way to test what they do; a test
# that matched the text would pass for a line that cannot work.
hermes_attach_apply() {
    local home="$DR_TMP/mhome" mount
    mkdir -p "$home" "$DR_TMP/bin"
    cat > "$DR_TMP/bin/hermes" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$HERMES_CALLS"
SH
    chmod +x "$DR_TMP/bin/hermes"
    hermes_attach_lines > "$DR_TMP/attach.sh"

    # The lines name the library where the MOUND sees it, which is the point
    # of them, and that path does not exist out here. Point them back at the
    # fixture so the copying can be tested. The test above this one checks
    # that the path really is the mound one, so this rewrite cannot hide a
    # path that was never converted.
    mount=$(dr_path_mound "$HROOT/seed")
    sed -i "s|$mount|$HROOT/seed|g" "$DR_TMP/attach.sh"
    HOME="$home" HERMES_CALLS="$DR_TMP/calls" PATH="$DR_TMP/bin:$PATH" sh "$DR_TMP/attach.sh"
}

@test "hermes library: the root belongs to its own agent only" {
    setup_hermes_store
    run dr_hermes_library_dir
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT" ]

    # A Claude or Codex project must not pick up this library.
    DRAUGR_AGENT=claude
    run dr_hermes_library_dir
    [ "$status" -ne 0 ]
}

@test "hermes library: nothing enabled means nothing to mount" {
    setup_hermes_store
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    run dr_hermes_library_dir
    [ "$status" -ne 0 ]
    run dr_hermes_auto_mount
    [ "$status" -ne 0 ]
}

@test "hermes library: the rows name only what is enabled" {
    setup_hermes_store
    run dr_hermes_enabled_rows "$HROOT"
    [ "$status" -eq 0 ]
    [[ "$output" == *alpha* ]]
    [[ "$output" != *beta* ]]
}

@test "hermes library: the mount is read-only, and dropped when covered" {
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
    run dr_hermes_mount_conflict
    [ "$status" -ne 0 ]

    # Writable means this mound could change the plugins of every project
    # that shares the library.
    DRAUGR_MOUNTS="$HROOT/seed"
    run dr_hermes_mount_conflict
    [ "$status" -eq 0 ]
    DRAUGR_MOUNTS="$HROOT:rw"
    run dr_hermes_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes plugins: attach names the library where the mound sees it" {
    setup_hermes_store
    run hermes_attach_lines
    [ "$status" -eq 0 ]

    # sbx mounts a Windows drive at /c, not at /mnt/c, so a line carrying the
    # host path would copy from a directory the mound does not have. Nothing
    # in the mound would say why the plugin was missing.
    [[ "$output" == *"$(dr_path_mound "$HROOT/seed")/alpha"* ]]
    [[ "$output" != *"$HROOT/seed/alpha"* ]]
}

@test "hermes plugins: attach places the enabled plugin and nothing else" {
    setup_hermes_store
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/plugin.yaml" ]
    [ ! -e "$DR_TMP/mhome/.hermes/plugins/beta" ]

    # The commit comes with it, so the next attach can skip the copy.
    [ "$(cat "$DR_TMP/mhome/.hermes/plugins/alpha/.draugr-commit")" = "1111111111111111111111111111111111111111" ]

    # And the agent is told which plugins to load.
    run cat "$DR_TMP/calls"
    [[ "$output" == *'config set plugins.enabled ["alpha"]'* ]]
}

@test "hermes plugins: a plugin already at that commit is not copied again" {
    setup_hermes_store
    hermes_attach_apply

    # A file of our own inside the placed directory survives only if the
    # second attach leaves the directory alone.
    touch "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS"
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]

    # A changed commit in the library does replace it. dr-plugin add rewrites
    # the package and its stamp together, so move both: the receipt alone
    # would be the stale-mount case, which the next test covers.
    jq '(.plugins[] | select(.name=="alpha")).sha = "3333333333333333333333333333333333333333"' \
        "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    printf '3333333333333333333333333333333333333333\n' > "$HROOT/seed/alpha/.draugr-sha"
    hermes_attach_apply
    [ ! -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]
}

@test "hermes plugins: a receipt ahead of the mounted package stops the attach" {
    setup_hermes_store
    hermes_attach_apply
    touch "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS"

    # The stale-mount case. Publishing replaces seed by renaming a directory,
    # so a running mound can still see the previous copy while the host
    # receipt names the new commit. The old code stamped the new commit on
    # the old bytes, and every later session trusted that stamp.
    jq '(.plugins[] | select(.name=="alpha")).sha = "3333333333333333333333333333333333333333"' \
        "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"

    run hermes_attach_apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"older library"* ]]
    # The old copy is still the old copy, and nothing claims otherwise.
    [ -f "$DR_TMP/mhome/.hermes/plugins/alpha/WITNESS" ]
    [ "$(cat "$DR_TMP/mhome/.hermes/plugins/alpha/.draugr-commit")" = \
      1111111111111111111111111111111111111111 ]
}

@test "hermes plugins: disabling one takes it out of the mound" {
    setup_hermes_store
    hermes_attach_apply
    [ -d "$DR_TMP/mhome/.hermes/plugins/alpha" ]

    # With nothing enabled the library stops being mountable, so attach has
    # to read it another way or the mound keeps the plugin for ever.
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    hermes_attach_apply
    [ ! -e "$DR_TMP/mhome/.hermes/plugins/alpha" ]
    run cat "$DR_TMP/calls"
    [[ "$output" == *'config set plugins.enabled []'* ]]
}

@test "hermes plugins: the sweep leaves a plugin placed by hand alone" {
    setup_hermes_store
    hermes_attach_apply

    # Someone can install a plugin inside the mound. It carries no stamp, so
    # the sweep has no business removing it.
    mkdir -p "$DR_TMP/mhome/.hermes/plugins/by-hand"
    touch "$DR_TMP/mhome/.hermes/plugins/by-hand/plugin.yaml"
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    hermes_attach_apply
    [ -f "$DR_TMP/mhome/.hermes/plugins/by-hand/plugin.yaml" ]
}

@test "hermes plugins: attach writes nothing for an agent with no library" {
    setup_hermes_store
    DRAUGR_AGENT=claude dr_agent_load
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# The EXIT trap runs with the locals of the function that set it only while
# that function is still on the stack. dr_die exits from inside it, so a
# failure cleans up; a success returns first and the trap then reads empty
# names. That left the lock behind and refused the next command, and nothing
# said so. The state the trap reads must therefore not be declared local.
@test "hermes plugins: the cleanup does not read a function local" {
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

@test "dr-plugin: search is refused for an agent with no catalog" {
    # The catalog lives in the Hermes image. Claude and Codex install from a
    # marketplace the caller names, so there is nothing to search.
    run grep -n 'search is for the Hermes plugin catalog' "$DR_ROOT/bin/dr-plugin"
    [ "$status" -eq 0 ]

    # It has to be refused before the Claude layout runs, or a search in a
    # Claude project falls into code that does not know the verb.
    local s c
    s=$(grep -n 'search is for the Hermes plugin catalog' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    c=$(grep -n 'This implementation uses the Claude Code layout' "$DR_ROOT/bin/dr-plugin" | cut -d: -f1)
    [ "$s" -lt "$c" ]
}

# The catalog is read out of an image, so every value that becomes a path, a
# URL or a Git revision is checked before it is used. These run _dr_hp_install
# with the catalog read and the build mound stubbed out, which is the only way
# to reach the checks without creating a mound.
hermes_install_guard() {
    # Not named entry: _dr_hp_install declares a local of that name, which
    # would shadow this one by the time the stub below runs.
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

@test "hermes plugins: a catalog entry that pins no full commit is refused" {
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\tabc123\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *commit* ]]
}

@test "hermes plugins: a catalog entry without an https repository is refused" {
    run hermes_install_guard "$(printf 'repo\tgit@github.com:x/g\nsha\t%040d\ntier\tofficial\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *https* ]]
}

@test "hermes plugins: a subdirectory that is not a plain name is refused" {
    # A traversing subdir would make the fetch move a directory from outside
    # the clone into the library.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t%040d\nsubdir\t../../etc\ntier\tofficial\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *subdirectory* ]]
}

@test "hermes plugins: an unknown tier is refused" {
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t%040d\ntier\twhatever\n' 1)"
    [ "$status" -ne 0 ]
    [[ "$output" == *tier* ]]
}

@test "hermes plugins: the consent check reads the plugin, not the catalog" {
    # The catalog has a capabilities: block of its own, and 3307 of its 3333
    # entries carry one, because it lists the tools a plugin provides. Reading
    # that instead of the plugin's manifest would refuse almost everything.
    local body
    . "$DR_ROOT/lib/plugins/hermes.sh"
    body=$(_dr_hp_consent_script)
    [ -n "$body" ]
    [[ "$body" == *plugin.yaml* ]]
    run grep -F 'DR_HERMES_CATALOG' <<< "$body"
    [ "$status" -ne 0 ]
}


@test "hermes plugins: attach writes nothing when automatic install is off" {
    setup_hermes_store
    DRAUGR_PLUGIN_AUTO=false
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    # And with it on, the same library does produce lines, so the test above
    # cannot pass because the fixture is empty.
    DRAUGR_PLUGIN_AUTO=true
    run dr_agent_plugin_attach
    [ "$status" -eq 0 ]
    [ -n "$output" ]
}

@test "hermes plugins: a commit that is the right length but not hex is refused" {
    # The length check alone would accept forty characters of anything, and
    # the value goes to git checkout.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\tzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *commit* ]]
}

@test "hermes plugins: a hex commit shorter than forty characters is refused" {
    # The catalog's own rule is a full commit. A short one resolves to
    # whatever the repository has now, which is the pinning gone.
    run hermes_install_guard "$(printf 'repo\thttps://github.com/x/g\nsha\t1234567890abcdef1234\ntier\tofficial\n')"
    [ "$status" -ne 0 ]
    [[ "$output" == *short* ]]
}

@test "hermes plugins: dr-status and dr-doctor report the library" {
    # Parity with Codex. A Hermes project that has a library should say so in
    # the same two places, or the only way to see it is dr-plugin itself.
    run grep -n 'dr_hermes_library_dir' "$DR_ROOT/bin/dr-status"
    [ "$status" -eq 0 ]
    run grep -n 'dr_hermes_mount_conflict' "$DR_ROOT/bin/dr-status"
    [ "$status" -eq 0 ]
    run grep -n 'hermes plugins' "$DR_ROOT/bin/dr-doctor"
    [ "$status" -eq 0 ]
    run grep -n 'dr_hermes_mount_conflict' "$DR_ROOT/bin/dr-doctor"
    [ "$status" -eq 0 ]
}

# --- the capability check, which has to fail closed --------------------------
#
# Draugr writes the enabled list itself, because the published image's plugin
# manager cannot ask for consent. An unanswered question about a capability
# grant is not permission to grant it, and the check used to discard the exec
# result with `|| return 0`.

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

@test "hermes consent: a plain declaration is found" {
    run hermes_consent_payload 'capabilities:
  - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]
}

@test "hermes consent: a quoted declaration is found too" {
    # YAML allows either quote around a key. The check matched only the plain
    # spelling, so this one read as a plugin that asks for nothing.
    run hermes_consent_payload '"capabilities":
  - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]

    run hermes_consent_payload "'capabilities':
  - fs"
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:declared' ]
}

@test "hermes consent: a manifest that declares nothing is clean" {
    # The control. A match that fired on everything would pass the two tests
    # above and refuse every plugin in the catalog.
    run hermes_consent_payload 'name: demo
description: does a thing'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:clean' ]
}

@test "hermes consent: an indented capabilities block is not a declaration" {
    # The catalog entry and the plugin manifest both have a capabilities
    # block. A nested one lists what the plugin provides, not what it asks
    # for, and reading it would refuse almost every entry.
    run hermes_consent_payload 'tools:
  capabilities:
    - fs'
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:clean' ]
}

@test "hermes consent: a missing manifest says so rather than nothing" {
    run hermes_consent_payload ''
    [ "$status" -eq 0 ]
    [ "$output" = 'draugr-capabilities:nomanifest' ]
}

@test "hermes consent: a failed inspection refuses the plugin" {
    # This is the one that mattered. The exec status used to be discarded,
    # so a build mound that had gone away read as "declares nothing".
    run hermes_consent_host '' 1
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not read the manifest"* ]]
}

@test "hermes consent: a missing manifest refuses the plugin" {
    run hermes_consent_host 'draugr-capabilities:nomanifest' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"no plugin.yaml"* ]]
}

@test "hermes consent: an answer Draugr cannot read refuses the plugin" {
    run hermes_consent_host 'sbx: starting sandbox' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"no usable answer"* ]]
}

@test "hermes consent: a banner above the answer does not hide it" {
    # The verdict travels on a marked line, so extra stdout is not a verdict.
    run hermes_consent_host 'sbx: starting sandbox
draugr-capabilities:clean' 0
    [ "$status" -eq 0 ]
}

@test "hermes consent: a declared capability refuses the plugin" {
    run hermes_consent_host 'draugr-capabilities:declared' 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"declares capabilities"* ]]
}

# --- the library another project can write to --------------------------------
#
# A library is shared by every project on the host. The conflict check asked
# whether THIS project installs plugins, so a project running a third agent
# was never checked against either library.

@test "hermes library: a writable mount is a conflict for any agent" {
    setup_hermes_store
    DRAUGR_AGENT=claude
    DRAUGR_MOUNTS="$HROOT:rw"
    run dr_hermes_mount_conflict
    [ "$status" -eq 0 ]
    [ "$output" = "$HROOT:rw" ]
}

@test "hermes library: a writable mount is a conflict with installation off" {
    setup_hermes_store
    DRAUGR_PLUGIN_AUTO=false
    DRAUGR_MOUNTS="$HROOT:rw"
    # Turning installation off stops this project installing. It does not
    # stop it writing, and the advice used to offer it as the fix.
    run dr_hermes_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes library: a writable mount is a conflict with everything disabled" {
    setup_hermes_store
    jq '.plugins |= map(.enabled = false)' "$HROOT/seed/library.json" > "$HROOT/seed/l.next"
    mv "$HROOT/seed/l.next" "$HROOT/seed/library.json"
    DRAUGR_MOUNTS="$HROOT/seed"
    run dr_hermes_mount_conflict
    [ "$status" -eq 0 ]
}

@test "hermes library: a read-only mount of the same path is not a conflict" {
    # The control, for all three above.
    setup_hermes_store
    DRAUGR_AGENT=claude
    DRAUGR_MOUNTS="$HROOT:ro"
    run dr_hermes_mount_conflict
    [ "$status" -ne 0 ]
}

@test "codex library: a writable mount is a conflict for any agent" {
    setup_store
    DRAUGR_AGENT=hermes-local
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:rw"
    mkdir -p "$DRAUGR_PLUGIN_STORE/codex"
    run dr_codex_mount_conflict
    [ "$status" -eq 0 ]
}

@test "plugin library root: names the directory without asking who runs" {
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
    # DRAUGR_PLUGIN_AUTO=false silences the check and leaves the writable
    # mount in place, so offering it as the fix made the message wrong.
    run grep -n 'DRAUGR_PLUGIN_AUTO=false' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *":ro suffix"* ]]
    run sed -n '/write access to the Codex plugin library/,/^fi/p' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO=false"* ]]
    run sed -n '/write access to the Hermes plugin library/,/^fi/p' "$DR_ROOT/bin/dr-up"
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO=false"* ]]
}

# --- search must not disturb a build -----------------------------------------

@test "hermes search: uses its own workspace, not the shared build directory" {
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

@test "hermes search: the cleanup removes only its own workspace" {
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

@test "hermes plugins: a failed creation removes no mound" {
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
    # dr_die exits, so the create has to run in a subshell, and the cleanup
    # has to run in that same subshell to see what the create recorded. That
    # is the real shape: the trap is registered before the create. The record
    # therefore crosses back on disk, because a variable would not.
    ( trap _dr_hp_cleanup EXIT; _dr_hp_start ) >/dev/null 2>&1 || true
    # The name used to be recorded before the create, so cleanup asked sbx to
    # force-remove a mound this command had not made.
    [ ! -f "$removed" ]
}

@test "hermes plugins: publication stamps the package with its commit" {
    # The producer side of the check above. Without the stamp every mound
    # would refuse every plugin, so this and the refusal tests hold each
    # other honest.
    setup_hermes_store
    . "$DR_ROOT/lib/plugins/hermes.sh"
    local _hp_root="$HROOT" _hp_seed="$HROOT/seed" _hp_stage="$DR_TMP/stage"
    local _hp_build="$DR_TMP/build" _hp_json="$DR_TMP/stage/seed/library.json"
    local _hp_work=/home/agent/draugr-plugins _hp_mound=stub
    # Not named sha: _dr_hp_install declares a local of that name, which
    # would shadow this one by the time the stub below runs.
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
