#!/usr/bin/env bats
# Tests for DRAUGR_KIT lists and the shared store of named kits.
#
# In a test on sbx 0.37.1, two kits contributed their install
# commands and network allow rules to the same sandbox.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")" DR_MOCK_STATE=running
    dr_fake_sbx_root
    dr_load_common

    # Give each test a separate kit store on the Linux filesystem.
    # This also tests the UNC path that sbx needs for paths outside /mnt/<drive>.
    export DRAUGR_KIT_STORE="$DR_TMP/kitstore"
    export WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-Ubuntu}"
    DR_REPO=$REPO
}

teardown() { dr_test_teardown; }

calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# Make a kit directory with a small spec.yaml fixture.
make_kit() {
    mkdir -p "$1"
    printf 'schemaVersion: "2"\nkind: mixin\nname: %s\ndisplayName: %s kit\n' \
        "$(basename "$1")" "$(basename "$1")" > "$1/spec.yaml"
}

# v3 kits have no name field. The recorded name must stay empty.
make_kit_v3() {
    mkdir -p "$1"
    printf 'schemaVersion: "3"\nkind: mixin\ndisplayName: %s kit\n' \
        "$(basename "$1")" > "$1/spec.yaml"
}

# --- Resolve one kit ---------------------------------------------------------

@test "dr_kit_resolve: uses the absolute path as given" {
    make_kit "$DR_TMP/elsewhere"
    run dr_kit_resolve "$DR_TMP/elsewhere"
    [ "$status" -eq 0 ]
    [ "$output" = "$DR_TMP/elsewhere" ]
}

@test "dr_kit_resolve: a repo-relative directory resolves inside the repo" {
    make_kit "$REPO/.draugr/kit"
    run dr_kit_resolve ".draugr/kit"
    [ "$status" -eq 0 ]
    [ "$output" = "$REPO/.draugr/kit" ]
}

@test "dr_kit_resolve: a bare name resolves in the kit store" {
    make_kit "$DRAUGR_KIT_STORE/lua"
    run dr_kit_resolve "lua"
    [ "$status" -eq 0 ]
    [ "$output" = "$DRAUGR_KIT_STORE/lua" ]
}

@test "dr_kit_resolve: uses the local kit when the store has the same name" {
    # Use the project directory if both locations contain the same name.
    make_kit "$REPO/lua"
    make_kit "$DRAUGR_KIT_STORE/lua"
    run dr_kit_resolve "lua"
    [ "$output" = "$REPO/lua" ]
}

@test "dr_kit_resolve: an OCI reference passes through untouched" {
    run dr_kit_resolve "ghcr.io/org/kit:v1"
    [ "$status" -eq 0 ]
    [ "$output" = "ghcr.io/org/kit:v1" ]
}

@test "dr_kit_resolve: a git reference passes through untouched" {
    run dr_kit_resolve "git+https://host/org/repo.git"
    [ "$status" -eq 0 ]
    [ "$output" = "git+https://host/org/repo.git" ]
}

@test "dr_kit_resolve: fails for a name missing from both locations" {
    # A name without ":" or "@" must resolve locally before reaching sbx.
    run dr_kit_resolve "nosuchkit"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

# --- Resolve a kit list -----------------------------------------------------

@test "dr_kit_refs: resolves every entry, in order" {
    # sbx applies the entries in order. A later kit can override an earlier one.
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua"
    run dr_kit_refs
    [ "${lines[0]}" = "$REPO/.draugr/kit" ]
    [ "${lines[1]}" = "$DRAUGR_KIT_STORE/lua" ]
}

@test "dr_kit_refs: skips what it cannot resolve but keeps the rest" {
    make_kit "$REPO/.draugr/kit"
    DRAUGR_KIT=".draugr/kit typo"
    run dr_kit_refs
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [ "${lines[0]}" = "$REPO/.draugr/kit" ]
}

@test "dr_kit_refs: fails when no entry resolves" {
    DRAUGR_KIT="typo alsotypo"
    run dr_kit_refs
    [ "$status" -ne 0 ]
}

# --- the Node kit, and why it comes first ------------------------------------
#
# No agent image carries node, so a plugin hook written in JavaScript fails.
# Draugr adds share/node-kit by itself for the agents that run such hooks.
#
# Every test here sets DRAUGR_NODE_AUTO. _dr_defaults runs inside
# dr_load_config, and these tests call the functions directly, so the
# built-in default never reaches them. tests/config.bats covers the default
# itself. Without this the "off" cases would pass for the wrong reason.

@test "dr_node_kit_ref: the agents that run JavaScript hooks get the kit" {
    local a
    export DRAUGR_NODE_AUTO=true
    for a in claude codex antigravity; do
        DRAUGR_AGENT=$a dr_agent_load
        run dr_node_kit_ref
        [ "$status" -eq 0 ] || { echo "$a got no node kit" >&2; return 1; }
        [ -f "$output/spec.yaml" ]
    done
}

@test "dr_node_kit_ref: the other agents get nothing" {
    # The control. A function that returned the path for everything would
    # pass the test above.
    local a
    export DRAUGR_NODE_AUTO=true
    for a in hermes-local shell devin; do
        DRAUGR_AGENT=$a dr_agent_load
        run dr_node_kit_ref
        [ "$status" -ne 0 ] || { echo "$a got a node kit" >&2; return 1; }
        [ -z "$output" ]
    done
}

@test "dr_node_kit_ref: DRAUGR_NODE_AUTO=false turns it off" {
    DRAUGR_AGENT=claude dr_agent_load
    # Prove the agent would otherwise get it, so that "off" means something.
    DRAUGR_NODE_AUTO=true run dr_node_kit_ref
    [ "$status" -eq 0 ]

    DRAUGR_NODE_AUTO=false run dr_node_kit_ref
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "dr_node_kit_ref: DR_NODE_KIT moves the kit, and a missing one is no kit" {
    # sbx.exe needs a path it can read. The agent kits take the same kind of
    # override for a checkout outside /mnt/<drive>.
    DRAUGR_AGENT=claude dr_agent_load
    export DRAUGR_NODE_AUTO=true
    local alt="$DR_TMP/alt-node-kit"
    mkdir -p "$alt"
    DR_NODE_KIT="$alt" run dr_node_kit_ref
    [ "$output" = "$alt" ]

    DR_NODE_KIT="$DR_TMP/not-there" run dr_node_kit_ref
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "dr_kit_refs: leaves out the Node kit when sbx.exe cannot read its path" {
    # The CI runner's checkout is outside /mnt/<drive> and sets no
    # WSL_DISTRO_NAME, so dr_path_win_kit cannot write the kit path for
    # sbx.exe. The kit is then unusable to every command, so it leaves the
    # list here rather than at each caller. The suite's setup exports
    # WSL_DISTRO_NAME, so unset it for this test.
    unset WSL_DISTRO_NAME
    DRAUGR_AGENT=claude dr_agent_load
    export DRAUGR_NODE_AUTO=true DRAUGR_KIT=
    local alt="$DR_TMP/outside-node-kit"
    mkdir -p "$alt"

    DR_NODE_KIT="$alt" run dr_node_kit_ref
    [ "$status" -ne 0 ]
    [ -z "$output" ]

    # With a readable path it is still in the list, or the test above would
    # pass for any reason at all.
    DR_NODE_KIT="$alt" WSL_DISTRO_NAME=Test run dr_node_kit_ref
    [ "$status" -eq 0 ]
    [ "$output" = "$alt" ]
}

@test "dr-up: builds the mound without the Node kit and says what it lacks" {
    unset WSL_DISTRO_NAME
    export DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=true DRAUGR_KIT=
    local alt="$DR_TMP/outside-node-kit"
    mkdir -p "$alt"
    DR_NODE_KIT="$alt" DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"Node kit is not being applied"* ]]
    [[ "$output" == *"JavaScript will not run"* ]]
    # The mound is still created, and without that kit on the command line.
    [[ "$(calls create)" == *"--name"* ]]
    [[ "$(calls create)" != *"$alt"* ]]
}

@test "dr-kit: still works when sbx.exe cannot read the Node kit path" {
    # dr-kit converts the kit paths in a loop of its own. While the kit
    # stayed in the list, every dr-kit action died on it: validate, drift
    # and adopt, nineteen tests in the CI fixture.
    unset WSL_DISTRO_NAME
    export DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=true
    local alt="$DR_TMP/outside-node-kit"
    mkdir -p "$alt"
    make_kit "$REPO/.draugr/kit"
    DR_NODE_KIT="$alt" DRAUGR_KIT=".draugr/kit" run dr-kit validate
    [ "$status" -eq 0 ]
    [[ "$output" != *"cannot write"* ]]
}

@test "dr-up: still refuses a kit the project asked for that sbx.exe cannot read" {
    # The control for the test above. A DRAUGR_KIT entry is the user's own
    # choice, so skipping it quietly would hide what they asked for.
    unset WSL_DISTRO_NAME
    export DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=false
    local alt="$DR_TMP/outside-project-kit"
    make_kit "$alt"
    DRAUGR_KIT="$alt" DR_MOCK_STATE=absent run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot convert $alt"* ]]
}

@test "dr-kit validate: the Node kit does not hide a missing project kit" {
    # dr-kit used to decide this by counting the resolved kits, which worked
    # only while every kit came from DRAUGR_KIT. With the Node kit applied
    # there is always one, so a project naming a kit it does not have was
    # told its kits were valid.
    export DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=true
    DRAUGR_KIT=".draugr/kit" run dr-kit validate
    [ "$status" -ne 0 ]
    [[ "$output" == *"no entry of DRAUGR_KIT resolves to a kit"* ]]
}

@test "dr_kit_refs: the Node kit comes before the project kits" {
    # Not cosmetic. dr-kit apply requires the kits a mound was built with to
    # stay at the START of the list and can only append. With the Node kit
    # last, adding a project kit would insert before it, and dr-kit apply
    # would refuse and demand dr-up --recreate instead.
    DRAUGR_AGENT=claude dr_agent_load
    export DRAUGR_NODE_AUTO=true
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua" run dr_kit_refs
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$DRAUGR_SHARE/node-kit" ]
    [ "${lines[1]}" = "$REPO/.draugr/kit" ]
    [ "${lines[2]}" = "$DRAUGR_KIT_STORE/lua" ]
}

@test "dr-kit apply: a project kit still appends with the Node kit present" {
    # The behaviour the order above exists to protect. This is the test that
    # would have caught putting the kit last.
    export DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=true
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    # The mound must really have been built with it, or this proves nothing.
    grep -qF "$DRAUGR_SHARE/node-kit" "$REPO/.draugr/kit.applied"
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *"no longer starts with the kits of"* ]]
    [[ "$(calls kit)" == *lua* ]]
}

@test "dr_kit_missing: reports each missing entry as written" {
    # Report the original name because Draugr looked in two locations.
    make_kit "$REPO/.draugr/kit"
    DRAUGR_KIT=".draugr/kit lua"
    run dr_kit_missing
    [ "$output" = "lua" ]
}

@test "dr_kit_repo_dir: finds the project kit in a mixed list" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT="lua .draugr/kit"
    run dr_kit_repo_dir
    [ "$output" = "$REPO/.draugr/kit" ]
}

# --- Detect changes in the kit list -----------------------------------------

@test "dr_kit_hash_all: changes when a library kit changes" {
    # A kit in the store can change even if the project kit stays the same.
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua"
    before=$(dr_kit_hash_all)
    printf 'description: edited elsewhere\n' >> "$DRAUGR_KIT_STORE/lua/spec.yaml"
    [ "$(dr_kit_hash_all)" != "$before" ]
}

@test "dr_kit_hash_all: changes when the project kit changes" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua"
    before=$(dr_kit_hash_all)
    printf 'description: edited here\n' >> "$REPO/.draugr/kit/spec.yaml"
    [ "$(dr_kit_hash_all)" != "$before" ]
}

@test "dr_kit_hash_all: order is part of the digest" {
    # Swapping two kits can change what sbx builds.
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua"
    one=$(dr_kit_hash_all)
    DRAUGR_KIT="lua .draugr/kit"
    [ "$(dr_kit_hash_all)" != "$one" ]
}

@test "dr_kit_hash_all: a remote reference contributes its name" {
    # dr-up does not fetch the image to recalculate the digest. A new
    # reference still changes the digest.
    DRAUGR_KIT="ghcr.io/org/kit:v1"
    one=$(dr_kit_hash_all)
    DRAUGR_KIT="ghcr.io/org/kit:v2"
    [ "$(dr_kit_hash_all)" != "$one" ]
}

# --- dr-up builds one --kit for each entry -----------------------------------

@test "dr-up: passes every resolved kit as its own --kit" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua" DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    line=$(calls create)
    [[ "$line" == *"--kit"*"--kit"* ]]
}

@test "dr-up: converts a local path for Windows and preserves a remote reference" {
    make_kit "$REPO/.draugr/kit"
    DRAUGR_KIT=".draugr/kit ghcr.io/org/kit:v1" DR_MOCK_STATE=absent run dr-up
    line=$(calls create)
    [[ "$line" == *':\'* ]]
    [[ "$line" == *"ghcr.io/org/kit:v1"* ]]
}

# Omitting a missing kit can skip a project's deny rules while the
# machine's allow rules still apply. Stop before creating the mound.
@test "dr-up: stops before creation if a library kit is missing" {
    make_kit "$REPO/.draugr/kit"
    DRAUGR_KIT=".draugr/kit lua" DR_MOCK_STATE=absent run dr-up
    [ "$status" -ne 0 ]
    # Report the kit name from the configuration.
    [[ "$output" == *"lua"* ]]
    [[ "$output" == *"missing configured kits (1)"* ]]
    # A kit that did resolve cannot make the incomplete configuration valid.
    [ -z "$(calls create)" ]
}

# --- the library commands -----------------------------------------------------

@test "dr-kit save: copies the project's kit into the library" {
    make_kit "$REPO/.draugr/kit"
    run dr-kit save lua
    [ "$status" -eq 0 ]
    [ -f "$DRAUGR_KIT_STORE/lua/spec.yaml" ]
}

@test "dr-kit save: saves an independent copy" {
    # An edit in this repository must leave the saved copy intact.
    make_kit "$REPO/.draugr/kit"
    dr-kit save lua >/dev/null 2>&1
    printf 'description: changed after saving\n' >> "$REPO/.draugr/kit/spec.yaml"
    run grep -c "changed after saving" "$DRAUGR_KIT_STORE/lua/spec.yaml"
    [ "$output" = "0" ]
}

@test "dr-kit save: rejects an invalid directory name" {
    make_kit "$REPO/.draugr/kit"
    run dr-kit save ../escape
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a usable kit name"* ]]
}

@test "dr-kit save: refuses a name with a slash" {
    make_kit "$REPO/.draugr/kit"
    run dr-kit save lang/lua
    [ "$status" -ne 0 ]
}

@test "dr-kit save: needs a name" {
    make_kit "$REPO/.draugr/kit"
    run dr-kit save
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs a name"* ]]
}

@test "dr-kit save: asks before replacing a kit and names who can be affected" {
    make_kit "$REPO/.draugr/kit"
    dr-kit save lua >/dev/null 2>&1
    run dr-kit save lua
    [ "$status" -ne 0 ]
    [[ "$output" == *"already exists"* ]]
    [[ "$output" == *"Each repo that uses it"* ]]
}

@test "dr-kit save: --yes overwrites" {
    make_kit "$REPO/.draugr/kit"
    dr-kit save lua >/dev/null 2>&1
    printf 'description: second version\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-kit save lua --yes
    [ "$status" -eq 0 ]
    grep -q "second version" "$DRAUGR_KIT_STORE/lua/spec.yaml"
}

@test "dr-kit save: refuses when the project has no kit of its own" {
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT="lua" run dr-kit save copy
    [ "$status" -ne 0 ]
    [[ "$output" == *"no local kit"* ]]
}

@test "dr-kit list: an empty library says how to fill it" {
    run dr-kit list
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-kit save"* ]]
}

@test "dr-kit list: shows saved kits with their displayName" {
    make_kit "$REPO/.draugr/kit"
    dr-kit save lua >/dev/null 2>&1
    run dr-kit list
    [ "$status" -eq 0 ]
    [[ "$output" == *"lua"* ]]
    [[ "$output" == *"kit"* ]]
}

@test "dr-kit drift: reports a change to a kit in the library" {
    # A shared kit change can make the mound out of date by itself.
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit lua"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    printf 'description: edited by another project\n' >> "$DRAUGR_KIT_STORE/lua/spec.yaml"
    run dr-kit drift
    [ "$status" -eq 1 ]
    [[ "$output" == *"changed after"* ]]
}

@test "dr-kit drift: reports no change when both kits match" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit lua"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"matches"* ]]
}

@test "dr-kit drift: explains the limit of a clean report with a remote reference" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit ghcr.io/org/kit:v1"
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"Draugr compares its name only"* ]]
}

# --- dr-kit apply ---------------------------------------------------------------
#
# sbx 0.37.1 rejected an add when the kit name was already in use.
# Adding a new kit kept the old rules, even if the new kit narrowed
# them. dr-kit apply only accepts kits appended to the list.
#
# Check the actual arguments to sbx. A call count alone cannot show
# whether the sandbox and kit appear in the required order.

# Record the kits that the fixture mound was built with.
build_mound() {
    DR_MOCK_STATE=absent dr-up >/dev/null 2>&1
}

@test "dr-kit apply: does nothing when the current kits match the saved kits" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to apply"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: passes a kit added to the end of the list with the sandbox first" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    # Check that just one call adds the new kit, with the sandbox first.
    [ "$(calls kit | grep -c "^kit add ")" -eq 1 ]
    [[ "$(calls kit)" == "kit add $DR_MOCK_NAME "* ]]
    [[ "$(calls kit)" == *lua* ]]
    [[ "$(calls kit)" != *--sandbox* ]]
}

@test "dr-kit apply: records the added kit for a later apply" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    export DRAUGR_KIT=".draugr/kit lua"
    dr-kit apply --yes >/dev/null 2>&1
    run dr-kit apply --yes
    [[ "$output" == *"nothing to apply"* ]]
    run dr-kit drift
    [ "$status" -eq 0 ]
}

@test "dr-kit apply: reports dr-up --recreate for an edited kit" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    printf 'description: narrowed\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"changed after"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: reports when a removed kit requires recreation" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit lua"
    build_mound
    export DRAUGR_KIT=".draugr/kit"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-kit apply: stops for a kit inserted before an existing entry" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    make_kit "$DRAUGR_KIT_STORE/web"
    export DRAUGR_KIT=".draugr/kit web"
    build_mound
    export DRAUGR_KIT=".draugr/kit lua web"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"no longer starts with"* ]]
}

@test "dr-kit apply: rejects a duplicate kit name before invoking sbx" {
    make_kit "$REPO/.draugr/kit"
    mkdir -p "$DRAUGR_KIT_STORE/other"
    # Give a different directory the same kit name as the project kit.
    printf 'schemaVersion: "2"\nkind: mixin\nname: kit\ndisplayName: clash\n' \
        > "$DRAUGR_KIT_STORE/other/spec.yaml"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit other"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *'named "kit"'* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: stops when the stamp lacks per-kit records" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    # Older versions recorded only the combined hash.
    head -1 "$REPO/.draugr/kit.applied" > "$REPO/.draugr/kit.stamp.old"
    mv "$REPO/.draugr/kit.stamp.old" "$REPO/.draugr/kit.applied"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot tell which kits"* ]]
}

@test "dr-kit drift: still reads a one-line stamp an older Draugr wrote" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    head -1 "$REPO/.draugr/kit.applied" > "$REPO/.draugr/kit.stamp.old"
    mv "$REPO/.draugr/kit.stamp.old" "$REPO/.draugr/kit.applied"
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"matches"* ]]
}

# --- Records with no kit name -----------------------------------------------
#
# A v3 kit has no name field. A remote kit reference has no local spec.yaml.
# Both cases put an empty name between two tabs. Bash read with IFS=$'\t'
# treats the tabs as one separator. That moves the hash into the name field.
#
# If dr-kit apply loses the hash, it incorrectly reports a change
# and tells the user to recreate the mound.

@test "dr_kit_stamp_split: reads the hash after an empty name field" {
    dr_kit_stamp_split "$(printf '/a/kit\t\tdeadbeef')"
    [ "$DR_KIT_REF" = /a/kit ]
    [ -z "$DR_KIT_NAME" ]
    [ "$DR_KIT_HASH" = deadbeef ]
}

@test "dr_kit_stamp_split: reads the three fields of a named kit" {
    dr_kit_stamp_split "$(printf '/a/kit\tlua\tdeadbeef')"
    [ "$DR_KIT_REF" = /a/kit ]
    [ "$DR_KIT_NAME" = lua ]
    [ "$DR_KIT_HASH" = deadbeef ]
}

@test "dr_kit_stamp_split: ignores a fourth field from a newer version" {
    dr_kit_stamp_split "$(printf '/a/kit\tlua\tdeadbeef\tsomething-new')"
    [ "$DR_KIT_HASH" = deadbeef ]
}

@test "dr_kit_stamp_split: fails silently for a record with fewer than three fields" {
    run dr_kit_stamp_split "$(printf '/a/kit\tlua')"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "dr-kit apply: adds to a mound built from a v3 kit, which records no name" {
    make_kit_v3 "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/vim"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    # Make sure that the saved record has an empty name field. Match this
    # kit's own record rather than counting every empty name: Draugr also
    # supplies the Node kit, whose spec declares no name either.
    grep -qF "$(printf '%s\t\t' "$REPO/.draugr/kit")" "$REPO/.draugr/kit.applied"
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit vim"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *"changed after"* ]]
    [ "$(calls kit | grep -c "^kit add ")" -eq 1 ]
    [[ "$(calls kit)" == *vim* ]]
}

@test "dr-kit apply: stops for an edited v3 kit without a name field" {
    make_kit_v3 "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    printf 'description: narrowed\n' >> "$REPO/.draugr/kit/spec.yaml"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"changed after"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: checks duplicate names after a record with an empty name" {
    # Put an unnamed v3 kit first. The check must still read the name in
    # the second record.
    make_kit_v3 "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    mkdir -p "$DRAUGR_KIT_STORE/other"
    printf 'schemaVersion: "2"\nkind: mixin\nname: lua\ndisplayName: clash\n' \
        > "$DRAUGR_KIT_STORE/other/spec.yaml"
    export DRAUGR_KIT=".draugr/kit lua"
    build_mound
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit lua other"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *'named "lua"'* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: stops and prints the damaged record" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    # Use a record that omits one of the three fields.
    {
        head -1 "$REPO/.draugr/kit.applied"
        printf 'kit\t%s/.draugr/kit\tno-hash-field\n' "$REPO"
    } > "$REPO/.draugr/kit.damaged"
    mv "$REPO/.draugr/kit.damaged" "$REPO/.draugr/kit.applied"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"damaged"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr_kit_spec_name: reads the name sbx composes by, quoted or not" {
    mkdir -p "$DR_TMP/a" "$DR_TMP/b"
    printf 'schemaVersion: "2"\nname: plain\n' > "$DR_TMP/a/spec.yaml"
    printf 'schemaVersion: "2"\nname: "quoted"  # a comment\n' > "$DR_TMP/b/spec.yaml"
    [ "$(dr_kit_spec_name "$DR_TMP/a")" = plain ]
    [ "$(dr_kit_spec_name "$DR_TMP/b")" = quoted ]
}

@test "dr-kit validate: checks every kit in the list" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    DRAUGR_KIT=".draugr/kit lua" run dr-kit validate
    [ "$status" -eq 0 ]
    # Three, not two: the default agent is claude, so dr_kit_refs also
    # supplies the Node kit, and validate must check what Draugr ships as
    # well as what the project configures.
    [ "$(calls kit | grep -c "kit validate")" -eq 3 ]
    [[ "$(calls kit)" == *node-kit* ]]
}

# --- dr-setup creates the library ---------------------------------------------
#
# dr-setup creates the machine-wide kit store along with the SSH bridge.

@test "dr-setup: creates the kit library" {
    [ ! -d "$DRAUGR_KIT_STORE" ]
    run dr-setup
    [ "$status" -eq 0 ]
    [ -d "$DRAUGR_KIT_STORE" ]
    [[ "$output" == *"kit library"* ]]
}

@test "dr-setup: uses the directory in DRAUGR_KIT_STORE" {
    # Make sure that setup uses the configured store path.
    export DRAUGR_KIT_STORE="$DR_TMP/elsewhere/kits"
    run dr-setup
    [ -d "$DR_TMP/elsewhere/kits" ]
}

@test "dr-setup: creates the default library when nothing overrides it" {
    unset DRAUGR_KIT_STORE
    run dr-setup
    [ "$status" -eq 0 ]
    [ -d "$DRAUGR_CONFIG_HOME/kits" ]
}

@test "dr-setup: running it twice is quiet the second time" {
    dr-setup >/dev/null 2>&1
    run dr-setup
    [ "$status" -eq 0 ]
    # A second run has no new directory to report.
    [[ "$output" != *"created the kit library"* ]]
}

@test "dr-setup --print: shows the setup plan without creating the library" {
    run dr-setup --print
    [ "$status" -eq 0 ]
    [ ! -d "$DRAUGR_KIT_STORE" ]
    # The preview shows what a normal run would do.
    [[ "$output" == *"$DRAUGR_KIT_STORE"* ]]
}

@test "dr-setup: still writes the ssh block" {
    # Check that setup still writes the SSH configuration.
    run dr-setup
    [ "$status" -eq 0 ]
    grep -q 'Host \*\.sbx' "$HOME/.ssh/config"
}

# ssh writes the known-hosts file and not the directory that holds it. While
# that directory is missing, every dr-sync and dr-mem prints "Failed to add
# the host to the list of known hosts". The connection still works, so the
# line reads as noise and nothing ever fixed it.
#
# The path is written out here rather than derived from the code under test.
# A path that only agrees with itself is untested, which is why the helper
# spells out its layout too.
@test "dr-setup: creates the directory that holds the known-hosts file" {
    local sshdir="$DR_TMP/sbxroot/sandboxes/config/ssh"
    [ ! -d "$sshdir" ]
    run dr-setup
    [ "$status" -eq 0 ]
    [ -d "$sshdir" ]
    # The directory it made must be the one the block tells ssh to use.
    grep -q "UserKnownHostsFile \"$sshdir/known_hosts\"" "$HOME/.ssh/config"
}

@test "dr-setup --print: makes no known-hosts directory" {
    # A preview shows the configuration and writes nothing, so the check
    # above must not pass by having run at all.
    local sshdir="$DR_TMP/sbxroot/sandboxes/config/ssh"
    run dr-setup --print
    [ "$status" -eq 0 ]
    [ ! -d "$sshdir" ]
    [[ "$output" == *"$sshdir/known_hosts"* ]]
}

# --- the kit name sbx will accept ---------------------------------------------
#
# sbx requires "lowercase alphanumeric with hyphens, 1-64 chars".
# dr-init used to put the repository directory name into the kit unchanged.
# A name such as TabuLua or MyApp then failed at dr-up. The slugs
# below were tested with sbx kit validate.

@test "dr_kit_slug: lowercases" {
    [ "$(dr_kit_slug TabuLua)" = "tabulua" ]
    [ "$(dr_kit_slug UPPER)" = "upper" ]
}

@test "dr_kit_slug: replaces unsupported characters with hyphens" {
    [ "$(dr_kit_slug my_project)" = "my-project" ]
    [ "$(dr_kit_slug "My App")" = "my-app" ]
    [ "$(dr_kit_slug "Foo.Bar-Baz")" = "foo-bar-baz" ]
}

@test "dr_kit_slug: runs of hyphens collapse" {
    # sbx rejects my--app, which could come from "My  App".
    [ "$(dr_kit_slug "My  App")" = "my-app" ]
}

@test "dr_kit_slug: leading and trailing hyphens are trimmed" {
    [ "$(dr_kit_slug ---leading)" = "leading" ]
    [ "$(dr_kit_slug trailing---)" = "trailing" ]
}

@test "dr_kit_slug: leaves an already-valid name alone" {
    [ "$(dr_kit_slug my-project-2)" = "my-project-2" ]
}

@test "dr_kit_slug: caps at 64 characters, without a trailing hyphen" {
    long=$(printf 'a%.0s' $(seq 1 80))
    out=$(dr_kit_slug "$long")
    [ "${#out}" -eq 64 ]
    [ "${out%-}" = "$out" ]
}

@test "dr_kit_slug: uses the default for a name made only of punctuation" {
    # An empty kit name also fails validation.
    [ "$(dr_kit_slug ____)" = "project" ]
    [ -n "$(dr_kit_slug ...)" ]
}

@test "dr-init: writes a valid kit name for a repository with uppercase letters" {
    # Create a repository with uppercase letters beside the fixture.
    # dr_make_win_repo ran in a subshell, so its DR_WIN_TMP export is gone.
    dir="$(dirname "$REPO")/TabuLua"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email t@e.com
    git -C "$dir" config user.name T
    printf 'x\n' > "$dir/README.md"
    git -C "$dir" add -A
    git -C "$dir" commit -qm first
    cd "$dir" || return 1

    dr-init >/dev/null 2>&1
    run grep '^name:' "$dir/.draugr/kit/spec.yaml"
    [ "$output" = "name: tabulua" ]
}

@test "dr-init: displayName keeps the original spelling" {
    # Apply the kit name rules to name, and keep the original spelling
    # in displayName. Find the fixture's parent from the repository path.
    dir="$(dirname "$REPO")/TabuLua"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email t@e.com
    git -C "$dir" config user.name T
    printf 'x\n' > "$dir/README.md"
    git -C "$dir" add -A
    git -C "$dir" commit -qm first
    cd "$dir" || return 1

    dr-init >/dev/null 2>&1
    run grep '^displayName:' "$dir/.draugr/kit/spec.yaml"
    [[ "$output" == *"TabuLua"* ]]
}

@test "dr-init: the kit it writes links /mnt/<drive> to the drive roots" {
    # Run dr-init for each kit format. The template substitution uses
    # a pipe delimiter, which also occurs in the install command.
    dr-init >/dev/null 2>&1
    run grep -cF 'ln -s /$d $m' "$REPO/.draugr/kit/spec.yaml"
    [ "$output" = "1" ]
    grep -qF 'for d in c d e; do' "$REPO/.draugr/kit/spec.yaml"
    grep -qF 'find $m -depth -type d -exec rmdir {} +' "$REPO/.draugr/kit/spec.yaml"
    # The generated kit must keep the link guard.
    grep -qF 'if [ -L /mnt ] || [ ! -d /mnt ]; then' "$REPO/.draugr/kit/spec.yaml"
    grep -qF 'description: Link /mnt/<drive> to the drive roots' \
        "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-init: with a DRAUGR_KIT list, writes only the first entry" {
    # A broken split can create a directory literally named ".draugr/kit lua".
    DRAUGR_KIT=".draugr/kit lua" dr-init >/dev/null 2>&1
    [ -f "$REPO/.draugr/kit/spec.yaml" ]
    [ ! -e "$REPO/.draugr/kit lua" ]
}

# --- one kit, several agents ---------------------------------------------------
#
# sbx 0.37.1 gave this result for a kit with an agent requirement.
#
#   requires: agent: claude  +  sbx create codex
#     -> 400 Bad Request: kit "x" requires base agent "claude" but was composed
#        with "codex"
#
# A kit without requires: can compose with each agent. Draugr omits that
# field in generated kits and prefers an agent-specific directory if it exists.
# If a kit has requires:, Draugr checks it before asking sbx to create a mound.

# Make a kit that sbx accepts only for a named agent.
make_pinned_kit() {
    make_kit "$1"
    printf 'requires:\n  agent: %s\n' "$2" >> "$1/spec.yaml"
}

@test "dr_kit_resolve: prefers the directory for the selected agent" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$REPO/.draugr/kit.codex"

    DRAUGR_AGENT=codex run dr_kit_resolve ".draugr/kit"
    [ "$output" = "$REPO/.draugr/kit.codex" ]
}

@test "dr_kit_resolve: without one, the plain directory is still used" {
    make_kit "$REPO/.draugr/kit"

    DRAUGR_AGENT=codex run dr_kit_resolve ".draugr/kit"
    [ "$output" = "$REPO/.draugr/kit" ]
}

@test "dr_kit_resolve: the suffix applies to library kits too" {
    make_kit "$DRAUGR_KIT_STORE/lua"
    make_kit "$DRAUGR_KIT_STORE/lua.codex"

    DRAUGR_AGENT=codex run dr_kit_resolve "lua"
    [ "$output" = "$DRAUGR_KIT_STORE/lua.codex" ]
    DRAUGR_AGENT=claude run dr_kit_resolve "lua"
    [ "$output" = "$DRAUGR_KIT_STORE/lua" ]
}

@test "dr_kit_resolve: keeps an OCI reference without an agent suffix" {
    # Use the registry reference exactly as the user wrote it.
    DRAUGR_AGENT=codex run dr_kit_resolve "ghcr.io/org/kit:v1"
    [ "$output" = "ghcr.io/org/kit:v1" ]
}

@test "dr-init: the generated kit does not pin an agent" {
    run dr-init --agent codex
    [ "$status" -eq 0 ]
    # A generated pin would require a file edit to use a different agent.
    # Match the field at the start of the line to exclude comments.
    run grep -E '^[[:space:]]*(requires:|agent:)' "$REPO/.draugr/kit/spec.yaml"
    [ "$status" -ne 0 ]

    # Also check that Draugr reports no conflict.
    export DRAUGR_KIT=.draugr/kit
    DRAUGR_AGENT=devin run dr_kit_agent_conflicts
    [ -z "$output" ]
}

@test "kit conflicts: a kit pinned to another agent is named before creation" {
    make_pinned_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex

    run dr_kit_agent_conflicts
    [ "$output" = "$REPO/.draugr/kit claude" ]
}

@test "kit conflicts: accepts a pin to the selected agent" {
    make_pinned_kit "$REPO/.draugr/kit" codex
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex

    run dr_kit_agent_conflicts
    [ -z "$output" ]
}

@test "kit conflicts: accepts a kit without an agent pin" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=.draugr/kit

    DRAUGR_AGENT=codex run dr_kit_agent_conflicts
    [ -z "$output" ]
    DRAUGR_AGENT=devin run dr_kit_agent_conflicts
    [ -z "$output" ]
}

@test "dr-up: reports the agent mismatch before calling sbx create" {
    make_pinned_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex DR_MOCK_STATE=absent

    run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *'requires agent "claude"'* ]]
    [[ "$output" == *codex* ]]
    # Check that sbx never received the create command.
    [ -z "$(calls create)" ]
}

@test "dr-up: an unpinned kit creates the mound for any agent" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex DR_MOCK_STATE=absent

    run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *codex* ]]
}

@test "dr-kit validate: warns about a pin sbx's own validate accepts" {
    make_pinned_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex

    run dr-kit validate
    # The mock accepts the kit. Draugr still reports the agent mismatch.
    [[ "$output" == *'requires agent "claude"'* ]]
}

@test "dr-up --recreate: checks the kit before removing the existing mound" {
    make_pinned_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=codex DR_MOCK_STATE=running

    run dr-up --recreate --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *'requires agent "claude"'* ]]
    # Keep the existing mound when the new kit will fail validation.
    [ -z "$(calls rm)" ]
    [ -z "$(calls create)" ]
}

# --- a kit named after an agent ----------------------------------------------
#
# sbx combines the agent kit and project kit. It rejects duplicate kit
# names. A repository directory named claude once gave a project kit with
# the same name as the agent kit, even though validation passed.
# sbx reported duplicate kit name "claude" at creation.

make_named_kit() {
    mkdir -p "$1"
    printf 'schemaVersion: "2"\nkind: mixin\nname: %s\ndisplayName: %s\n' "$2" "$2" > "$1/spec.yaml"
}

@test "dr_kit_slug: changes a name that matches the selected agent" {
    DRAUGR_AGENT=claude
    [ "$(dr_kit_slug claude)" = "claude-project" ]
    DRAUGR_AGENT=devin
    [ "$(dr_kit_slug devin)" = "devin-project" ]
}

@test "dr_kit_slug: changes a name that matches any agent with a module" {
    # Preserve compatibility if the user later changes DRAUGR_AGENT.
    DRAUGR_AGENT=claude
    [ "$(dr_kit_slug codex)" = "codex-project" ]
}

@test "dr_kit_slug: keeps a name containing an agent name as part of it" {
    DRAUGR_AGENT=claude
    [ "$(dr_kit_slug claude-tools)" = "claude-tools" ]
    [ "$(dr_kit_slug myclaude)" = "myclaude" ]
}

@test "dr_kit_reserved_names: covers the configured agent and the modules" {
    DRAUGR_AGENT=devin run dr_kit_reserved_names
    [[ "$output" == *devin* ]]
    [[ "$output" == *claude* ]]
    [[ "$output" == *codex* ]]
}

@test "kit name conflicts: a kit named after the agent is reported" {
    make_named_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=claude

    run dr_kit_name_conflicts
    [ "$output" = "$REPO/.draugr/kit claude" ]
}

@test "kit name conflicts: accepts an ordinary kit name" {
    make_named_kit "$REPO/.draugr/kit" myproject
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=claude

    run dr_kit_name_conflicts
    [ -z "$output" ]
}

@test "kit name conflicts: ignores a published port name when reading the kit name" {
    # A published port also has a name: field. Read the kit name from the
    # field at the start of a line.
    make_named_kit "$REPO/.draugr/kit" myproject
    printf 'publishedPorts:\n  - container: 5173\n    name: claude\n' >> "$REPO/.draugr/kit/spec.yaml"
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=claude

    run dr_kit_name_conflicts
    [ -z "$output" ]
}

@test "dr-kit validate: reports a duplicate kit name" {
    make_named_kit "$REPO/.draugr/kit" claude
    export DRAUGR_KIT=.draugr/kit DRAUGR_AGENT=claude

    run dr-kit validate
    [[ "$output" == *'is also the name of an agent'* ]]
    # Omit the success message when the name prevents composition.
    [[ "$output" != *"the kits are valid and work with claude"* ]]
}

# --- which kit format dr-init writes -----------------------------------------
#
# sbx 0.51 moved the built-in agent names to published kits and the shell
# agent to v3. A v3 kit cannot compose with a v2 kit. Choose the format
# from the reported sbx version. If sbx reports no version, use v2.

@test "dr-init: an sbx with v3 built-in agents gets the v3 template" {
    DR_MOCK_VERSION=0.51.0 run dr-init
    [ "$status" -eq 0 ]
    grep -qx 'schemaVersion: "3"' "$REPO/.draugr/kit/spec.yaml"
    grep -q 'com.docker.sandbox/network-policy@1' "$REPO/.draugr/kit/spec.yaml"
    # Leave out the v2 name field in a v3 template.
    run grep -E '^name:' "$REPO/.draugr/kit/spec.yaml"
    [ "$status" -ne 0 ]
}

@test "dr-init: an sbx older than those built-ins gets the v2 template" {
    DR_MOCK_VERSION=0.50.0 run dr-init
    [ "$status" -eq 0 ]
    grep -qx 'schemaVersion: "2"' "$REPO/.draugr/kit/spec.yaml"
    grep -qx 'caps:' "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-init: an sbx that reports no version gets the v2 template" {
    run dr-init
    [ "$status" -eq 0 ]
    grep -qx 'schemaVersion: "2"' "$REPO/.draugr/kit/spec.yaml"
}

@test "dr-init: the kit it generates is composable in a directory named claude" {
    # C:\Code\claude once produced name: claude. The name was valid on
    # its own, but sbx rejected it as a duplicate of the agent kit.
    local repo
    repo=$(dr_make_win_repo claude) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    DR_REPO=$repo

    run dr-init --agent claude
    [ "$status" -eq 0 ]
    run grep -x 'name: claude' "$repo/.draugr/kit/spec.yaml"
    [ "$status" -ne 0 ]
    run grep -x 'name: claude-project' "$repo/.draugr/kit/spec.yaml"
    [ "$status" -eq 0 ]
}

# To add a kit in place, sbx creates an image named sandboxes-swap/<sandbox>.
# Image names require lowercase. dr_sandbox_name keeps the repository
# directory's case. Check the name before sbx starts the mound and stops
# the agent for an add that would fail.
@test "dr-kit apply: rejects uppercase mound names before calling sbx" {
    export DR_MOCK_NAME=draugr-Repo DRAUGR_SANDBOX=draugr-Repo
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"because of its name"* ]]
    # Check both recovery options and the lowercase name to use.
    [[ "$output" == *"dr-up --recreate"* ]]
    [[ "$output" == *"DRAUGR_SANDBOX=draugr-repo"* ]]
    [ -z "$(calls kit)" ]
}

# If there is no kit to add, sbx does not need to create an image.
@test "dr-kit apply: a capital in the name still reports nothing to apply" {
    export DR_MOCK_NAME=draugr-Repo DRAUGR_SANDBOX=draugr-Repo
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to apply"* ]]
    [ -z "$(calls kit)" ]
}

# A lowercase name lets sbx add the kit normally.
@test "dr-kit apply: adds the kit to a mound with a lowercase name" {
    export DR_MOCK_NAME=draugr-repo DRAUGR_SANDBOX=draugr-repo
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/lua"
    export DRAUGR_KIT=".draugr/kit"
    build_mound
    : > "$DR_MOCK_LOG"
    export DRAUGR_KIT=".draugr/kit lua"
    run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [ "$(calls kit | grep -c '^kit add ')" -eq 1 ]
}
# Replace the placeholders as dr-init does, then parse each template.
# Raw @NAME@ is invalid YAML. The text checks once passed with invalid
# YAML. CI requires python3-yaml for these tests.
@test "share/kit.example, share/kit-v3.example: both templates parse as YAML" {
    local t
    for t in kit.example kit-v3.example; do
        run python3 -I -c '
import io, sys, yaml
raw = io.open(sys.argv[1], encoding="utf-8").read()
raw = raw.replace("@SLUG@", "tabulua").replace("@NAME@", "TabuLua")
doc = yaml.safe_load(raw)
if not isinstance(doc, dict):
    sys.exit("the document is not a mapping: %r" % type(doc))
print("schemaVersion=%s" % doc.get("schemaVersion"))
' "$DR_ROOT/share/$t/spec.yaml"
        [ "$status" -eq 0 ] || { printf '%s: %s\n' "$t" "$output"; return 1; }
        [[ "$output" == schemaVersion=* ]]
    done
}

# Make sure that parsing the YAML keeps the shell command intact.
@test "share/kit.example, share/kit-v3.example: the /mnt command survives the quoting" {
    local t
    for t in kit.example kit-v3.example; do
        run python3 -I -c '
import io, sys, yaml
raw = io.open(sys.argv[1], encoding="utf-8").read()
raw = raw.replace("@SLUG@", "tabulua").replace("@NAME@", "TabuLua")
found = []
def walk(node):
    if isinstance(node, dict):
        for k, v in node.items():
            if k == "command":
                found.append(v)
            else:
                walk(v)
    elif isinstance(node, list):
        for item in node:
            walk(item)
walk(yaml.safe_load(raw))
mnt = [c for c in found if "mkdir -p /mnt" in str(c)]
if len(mnt) != 1:
    sys.exit("expected one /mnt command, found %d" % len(mnt))
cmd = mnt[0]
if not isinstance(cmd, list) or len(cmd) != 3:
    sys.exit("the command is not a three-item list: %r" % (cmd,))
for want in ("if [ -L /mnt ] || [ ! -d /mnt ]; then",
             "find $m ! -type d -print -quit",
             "for d in c d e; do",
             "ln -s /$d $m"):
    if want not in cmd[2]:
        sys.exit("missing after parsing: %s" % want)
print("ok")
' "$DR_ROOT/share/$t/spec.yaml"
        [ "$status" -eq 0 ] || { printf '%s: %s\n' "$t" "$output"; return 1; }
        [[ "$output" == *ok* ]]
    done
}

# --- Generated Codex kit ---
#
# dr_kit_refs appends the kit from library.json so sbx, the build record, the
# drift report and dr-kit apply use the same list.

codex_lib() {
    local seed enabled=${1:-true}
    export DRAUGR_AGENT=codex
    export DRAUGR_PLUGIN_STORE="$REPO/plugins"
    # These tests call the functions directly, so no command has run
    # _dr_defaults for them. Set the default this feature ships with.
    export DRAUGR_PLUGIN_AUTO=true
    LIB_ROOT="$DRAUGR_PLUGIN_STORE/codex"
    seed="$LIB_ROOT/seed"
    mkdir -p "$seed/marketplaces/mkt-a/packages/plug-a/1.0.0"
    printf '{"format":1,"marketplaces":{"mkt-a":"x"},"plugins":[{"id":"plug-a@mkt-a","name":"plug-a","marketplace":"mkt-a","version":"1.0.0","enabled":%s}]}\n' \
        "$enabled" > "$seed/library.json"
}

@test "dr_kit_refs: appends the generated Codex kit after the project kits" {
    codex_lib
    make_kit "$REPO/.draugr/kit"
    dr_codex_kit_sync
    DRAUGR_KIT=".draugr/kit" run dr_kit_refs
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$REPO/.draugr/kit" ]
    [ "${lines[1]}" = "$(dr_codex_kit_dir)" ]
}

@test "dr_kit_refs: the generated kit alone is a kit list" {
    codex_lib
    dr_codex_kit_sync
    DRAUGR_KIT= run dr_kit_refs
    [ "$status" -eq 0 ]
    [ "$output" = "$(dr_codex_kit_dir)" ]
}

@test "dr_kit_refs: returns an empty list without a generated kit or DRAUGR_KIT" {
    DRAUGR_KIT= run dr_kit_refs
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "dr_codex_kit_sync: writes nothing a second time when the library is unchanged" {
    codex_lib
    dr_codex_kit_sync
    spec="$(dr_codex_kit_dir)/spec.yaml"
    [ -f "$spec" ]
    before=$(dr_dir_hash "$(dr_codex_kit_dir)")
    # Use the timestamp to detect a rewrite even if the bytes stay the same.
    touch -d '2020-01-01 00:00:00' "$spec"
    stamp=$(stat -c %Y "$spec")
    dr_codex_kit_sync
    [ "$(stat -c %Y "$spec")" -eq "$stamp" ]
    [ "$(dr_dir_hash "$(dr_codex_kit_dir)")" = "$before" ]
}

@test "dr_codex_kit_sync: a changed library changes the kit" {
    codex_lib
    dr_codex_kit_sync
    before=$(dr_dir_hash "$(dr_codex_kit_dir)")
    # Add a second enabled plugin, as dr-plugin add would.
    jq '.plugins += [{"id":"plug-b@mkt-a","name":"plug-b","marketplace":"mkt-a","version":"2","enabled":true}]' \
        "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    dr_codex_kit_sync
    [ "$(dr_dir_hash "$(dr_codex_kit_dir)")" != "$before" ]
    grep -q 'plug-b@mkt-a' "$(dr_codex_kit_dir)/spec.yaml"
}

# Other projects can still use the kit. If this project disables automatic
# installation, leave the file in place and omit it from the list.
@test "dr_codex_kit_sync: disabling automatic installation preserves the unused kit" {
    codex_lib
    dr_codex_kit_sync
    [ -f "$(dr_codex_kit_dir)/spec.yaml" ]
    DRAUGR_PLUGIN_AUTO=false dr_codex_kit_sync
    [ -f "$(dr_codex_kit_dir)/spec.yaml" ]
    DRAUGR_PLUGIN_AUTO=false run dr_codex_kit_ref
    [ "$status" -eq 1 ]
}

@test "dr_codex_kit_sync: a Claude project does not touch the Codex kit" {
    codex_lib
    dr_codex_kit_sync
    before=$(dr_dir_hash "$(dr_codex_kit_dir)")
    DRAUGR_AGENT=claude dr_codex_kit_sync
    [ "$(dr_dir_hash "$(dr_codex_kit_dir)")" = "$before" ]
}

@test "dr_codex_kit_sync: a disabled library stops referencing the kit" {
    codex_lib
    dr_codex_kit_sync
    [ -f "$(dr_codex_kit_dir)/spec.yaml" ]
    codex_lib false
    run dr_codex_kit_ref
    [ "$status" -eq 1 ]
}

# Two libraries under one configuration home are two kits. One used to
# overwrite the other's specification.
@test "dr_codex_kit_dir: two libraries get two directories" {
    codex_lib
    first=$(dr_codex_kit_dir)
    dr_codex_kit_sync
    DRAUGR_PLUGIN_STORE="$REPO/plugins2"
    mkdir -p "$DRAUGR_PLUGIN_STORE/codex/seed/marketplaces/mkt-b/packages/plug-b/1"
    printf '{"format":1,"marketplaces":{"mkt-b":"y"},"plugins":[{"id":"plug-b@mkt-b","name":"plug-b","marketplace":"mkt-b","version":"1","enabled":true}]}\n' \
        > "$DRAUGR_PLUGIN_STORE/codex/seed/library.json"
    second=$(dr_codex_kit_dir)
    [ "$first" != "$second" ]
    dr_codex_kit_sync
    [ -f "$first/spec.yaml" ]
    [ -f "$second/spec.yaml" ]
    grep -q 'plug-a@mkt-a' "$first/spec.yaml"
    grep -q 'plug-b@mkt-b' "$second/spec.yaml"
}

# A reader must always see a complete specification. Rename the temporary file
# after writing it.
@test "dr_codex_kit_sync: leaves no temporary file behind" {
    codex_lib
    dr_codex_kit_sync
    [ "$(ls -A "$(dr_codex_kit_dir)")" = spec.yaml ]
}

# An in-place write to the read-only specification fails. Renaming a temporary
# file replaces the old specification in one step.
@test "dr_codex_kit_sync: replaces a read-only specification" {
    codex_lib
    dr_codex_kit_sync
    spec="$(dr_codex_kit_dir)/spec.yaml"
    chmod a-w "$spec"
    jq '.plugins[0].version="2"' "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" \
        && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    mkdir -p "$LIB_ROOT/seed/marketplaces/mkt-a/packages/plug-a/2"
    run dr_codex_kit_sync
    [ "$status" -eq 0 ]
    grep -q 'library digest' "$spec"
    [ "$(ls -A "$(dr_codex_kit_dir)")" = spec.yaml ]
    # The new specification is in place, so the digest moved with it.
    [ "$(cat "$spec")" = "$(dr_codex_kit_spec "$LIB_ROOT")" ]
}

# An update can leave the marketplace and plugin ID unchanged. The digest must
# still change when the version or package contents change.
@test "dr_codex_kit_spec: a new version of the same plugin changes the kit" {
    codex_lib
    before=$(dr_codex_kit_spec "$LIB_ROOT")
    jq '.plugins[0].version="2"' "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" \
        && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    mkdir -p "$LIB_ROOT/seed/marketplaces/mkt-a/packages/plug-a/2"
    [ "$(dr_codex_kit_spec "$LIB_ROOT")" != "$before" ]
}

@test "dr_codex_kit_spec: changed package bytes under one version change the kit" {
    codex_lib
    printf 'one\n' > "$LIB_ROOT/seed/marketplaces/mkt-a/packages/plug-a/1.0.0/SKILL.md"
    before=$(dr_codex_kit_spec "$LIB_ROOT")
    printf 'two\n' > "$LIB_ROOT/seed/marketplaces/mkt-a/packages/plug-a/1.0.0/SKILL.md"
    [ "$(dr_codex_kit_spec "$LIB_ROOT")" != "$before" ]
}

# A plugin nothing installs must not report drift.
@test "dr_codex_kit_spec: a disabled plugin's bytes do not change the kit" {
    codex_lib
    jq '.plugins += [{"id":"off@mkt-a","name":"off","marketplace":"mkt-a","version":"1","enabled":false}]' \
        "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" \
        && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    mkdir -p "$LIB_ROOT/seed/marketplaces/mkt-a/packages/off/1"
    before=$(dr_codex_kit_spec "$LIB_ROOT")
    printf 'changed\n' > "$LIB_ROOT/seed/marketplaces/mkt-a/packages/off/1/SKILL.md"
    [ "$(dr_codex_kit_spec "$LIB_ROOT")" = "$before" ]
}

# One marketplace is registered once, however many of its plugins are
# enabled. One kit per plugin used to register the same marketplace twice.
@test "dr_codex_kit_spec: one marketplace registration for two plugins" {
    codex_lib
    jq '.plugins += [{"id":"plug-b@mkt-a","name":"plug-b","marketplace":"mkt-a","version":"2","enabled":true}]' \
        "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    run dr_codex_kit_spec "$LIB_ROOT"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c 'marketplace add')" -eq 1 ]
    [ "$(printf '%s\n' "$output" | grep -c 'plugin add')" -eq 1 ]
    [[ "$output" == *'plug-a@mkt-a'* ]]
    [[ "$output" == *'plug-b@mkt-a'* ]]
}

# Sort the entries so receipt order alone cannot change the kit hash.
@test "dr_codex_kit_spec: the same library gives the same bytes" {
    codex_lib
    jq '.plugins += [{"id":"plug-b@mkt-a","name":"plug-b","marketplace":"mkt-a","version":"2","enabled":true}]' \
        "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    first=$(dr_codex_kit_spec "$LIB_ROOT")
    jq '.plugins |= reverse' "$LIB_ROOT/seed/library.json" > "$LIB_ROOT/seed/x" \
        && mv "$LIB_ROOT/seed/x" "$LIB_ROOT/seed/library.json"
    [ "$(dr_codex_kit_spec "$LIB_ROOT")" = "$first" ]
}

# The generated kit must not be able to take the starter kit's name. A v3
# kit carries no name of its own, so sbx has only the directory to go by.
@test "dr_codex_kit_dir: does not use the starter kit's directory name" {
    codex_lib
    [ "$(basename "$(dr_codex_kit_dir)")" != kit ]
    case "$(dr_codex_kit_dir)" in "$(dr_kit_store)"/*) false ;; esac
}

# --- Library mounts for dr-kit apply ---
#
# Only creation adds the automatic mount. Require the existing read-only mount
# before installing the generated kit.

# Record only the project kit by disabling automatic installation for the
# stamp. The next apply can then append the generated kit.
apply_fixture() {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    export DR_MOCK_STATE=running
    # These tests are about the library mount, not about the Node kit. The
    # stamp is written here, where _dr_defaults has not run, while dr-kit
    # apply loads the configuration and would see the kit. The two lists
    # would then disagree on their first entry and apply would stop for
    # that reason instead of the one under test. The Node kit has its own
    # tests above, including one for appending to a mound that has it.
    export DRAUGR_NODE_AUTO=false
    codex_lib
    dr_codex_kit_sync
    mkdir -p "$REPO/.draugr"
    DRAUGR_PLUGIN_AUTO=false dr_kit_stamp_write
    LIB_WIN=$(dr_path_win "$(dr_codex_mount_dir)")
}

@test "dr-kit apply: refuses when the mound has no library mount" {
    apply_fixture
    # The test library is inside the repository. Move the mock workspace
    # elsewhere so its read-only mount cannot cover the library.
    export DR_MOCK_WS_WIN='C:\elsewhere\repo'
    run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"no mount of the Codex plugin library"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: refuses when the library mount is writable" {
    apply_fixture
    DR_MOCK_LIB_WIN="$LIB_WIN" DR_MOCK_LIB_RO=false run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"mounted read-write"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: refuses when it cannot tell what the mound has" {
    apply_fixture
    DR_MOCK_TREE=fail run dr-kit apply --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot tell whether"* ]]
    [ -z "$(calls kit)" ]
}

@test "dr-kit apply: adds the kit when the mount is there and read-only" {
    apply_fixture
    DR_MOCK_LIB_WIN="$LIB_WIN" run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$(calls kit)" == *"kit add"* ]]
}

# A mount of a parent of the publication serves it too.
@test "dr-kit apply: accepts a read-only mount above the publication" {
    apply_fixture
    DR_MOCK_LIB_WIN="$(dr_path_win "$LIB_ROOT")" run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$(calls kit)" == *"kit add"* ]]
}

# The check is about the generated kit. A project kit must not be held up
# by a library this project does not use.
@test "dr-kit apply: a project kit alone is not checked against the library" {
    make_kit "$REPO/.draugr/kit"
    make_kit "$DRAUGR_KIT_STORE/extra"
    export DR_MOCK_STATE=running
    # The stamp is written here, where _dr_defaults has not run, while
    # dr-kit apply loads the configuration. Keep the Node kit out of both
    # so the two lists agree and this test fails only for its own reason.
    export DRAUGR_NODE_AUTO=false
    mkdir -p "$REPO/.draugr"
    DRAUGR_KIT=".draugr/kit" dr_kit_stamp_write
    DRAUGR_KIT=".draugr/kit extra" run dr-kit apply --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *"Codex plugin library"* ]]
    [[ "$(calls kit)" == *"kit add"* ]]
}

# --- Kit directories that disappear during dependency startup ---
#
# Use the original directory paths to detect a missing kit before dr-up
# removes the old mound.

@test "dr_kit_gone: names a path that is no longer a directory" {
    make_kit "$REPO/.draugr/kit"
    run dr_kit_gone "$REPO/.draugr/kit"
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    rm -rf "$REPO/.draugr/kit"
    run dr_kit_gone "$REPO/.draugr/kit"
    [ "$status" -eq 0 ]
    [ "$output" = "$REPO/.draugr/kit" ]
}

# After the directory disappears, dr_kit_refs omits it. Compare the original
# paths with the current directories.
@test "dr_kit_gone: reports missing paths that dr_kit_refs skips" {
    make_kit "$REPO/.draugr/kit"
    export DRAUGR_KIT=".draugr/kit"
    mapfile -t _was < <(dr_kit_refs)
    [ "${#_was[@]}" -eq 1 ]
    rm -rf "$REPO/.draugr/kit"
    mapfile -t _now < <(dr_kit_refs)
    [ "${#_now[@]}" -eq 0 ]
    run dr_kit_gone "${_was[@]}"
    [ "$output" = "$REPO/.draugr/kit" ]
}

@test "dr_kit_gone: names the generated kit when its directory has gone" {
    codex_lib
    dr_codex_kit_sync
    kit=$(dr_codex_kit_dir)
    run dr_kit_gone "$kit"
    [ -z "$output" ]
    rm -rf "$kit"
    run dr_kit_gone "$kit"
    [ "$output" = "$kit" ]
}

# A remote reference is not an absolute path and has no directory.
@test "dr_kit_gone: says nothing about a remote reference" {
    run dr_kit_gone "ghcr.io/org/kit:1"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "dr_kit_gone: names each missing path, and keeps the ones that are there" {
    make_kit "$REPO/.draugr/kit"
    run dr_kit_gone "$REPO/.draugr/kit" "$REPO/gone-a" "ghcr.io/org/kit:1" "$REPO/gone-b"
    [ "${lines[0]}" = "$REPO/gone-a" ]
    [ "${lines[1]}" = "$REPO/gone-b" ]
    [ "${#lines[@]}" -eq 2 ]
}

# Read the source to make sure that dr-up examines the paths after starting
# dependencies and before removing the old mound.
@test "dr-up: checks the kit paths between dependency startup and removal" {
    deps=$(grep -n 'dr-dep" up' "$DR_ROOT/bin/dr-up" | head -1 | cut -d: -f1)
    check=$(grep -n '_gone=$(dr_kit_gone' "$DR_ROOT/bin/dr-up" | head -1 | cut -d: -f1)
    remove=$(grep -n 'dr_sbx rm --force' "$DR_ROOT/bin/dr-up" | head -1 | cut -d: -f1)
    [ -n "$deps" ] && [ -n "$check" ] && [ -n "$remove" ]
    [ "$deps" -lt "$check" ]
    [ "$check" -lt "$remove" ]

    # Use the paths already in the sbx arguments. Resolving the list again
    # skips missing directories.
    [ "$(sed -n "${check}p" "$DR_ROOT/bin/dr-up")" = \
      '    _gone=$(dr_kit_gone ${_kit_dirs[0]+"${_kit_dirs[@]}"})' ]
    # The array is filled beside the arguments it describes.
    fill=$(grep -c '_kit_dirs+=("$_ref")' "$DR_ROOT/bin/dr-up")
    [ "$fill" -eq 1 ]
}

# An empty project kit list must still include the required agent kit.
# Compare the actual creation arguments with the build record.

@test "dr-up: keeps the required agent kit when DRAUGR_KIT is empty" {
    DRAUGR_AGENT=hermes-local DRAUGR_KIT= DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    line=$(calls create)
    [[ "$line" == *"--kit"* ]]
    [[ "$line" == *"hermes-local"* ]]
}

@test "dr-up: skips optional kits when DRAUGR_KIT is empty" {
    # Claude needs the Node kit, so turn that off to leave a list that is
    # genuinely empty. The test below covers the default.
    DRAUGR_AGENT=claude DRAUGR_NODE_AUTO=false DRAUGR_KIT= DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    # The control. Removing the condition must not invent a kit argument.
    [[ "$(calls create)" != *"--kit"* ]]
}

@test "dr-up: a Claude mound is created with the Node kit and nothing else" {
    # End to end: the kit has to reach the sbx command line, not merely
    # appear in dr_kit_refs. DRAUGR_KIT is empty, so it is the only one.
    DRAUGR_AGENT=claude DRAUGR_KIT= DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--kit"* ]]
    [[ "$(calls create)" == *node-kit* ]]
    [ "$(calls create | grep -o -- '--kit' | wc -l)" -eq 1 ]
}

@test "dr-up: the command line and the build record name the same kits" {
    export DRAUGR_AGENT=hermes-local DRAUGR_KIT=
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--kit"* ]]
    # A record that names a missing kit can hide the problem from dr-kit
    # drift.
    run dr-kit drift
    [ "$status" -eq 0 ]
    [[ "$output" == *"matches the record"* ]]
}

@test "dr-up: stops if the required agent kit is missing" {
    # Remove the kit from a temporary installation. lib/common.sh derives
    # DRAUGR_SHARE from the installation path.
    local fake="$DR_TMP/install"
    mkdir -p "$fake"
    cp -a "$DRAUGR_ROOT/bin" "$DRAUGR_ROOT/lib" "$DRAUGR_ROOT/share" "$fake/"
    rm -rf "$fake/share/hermes-local"

    DRAUGR_AGENT=hermes-local DRAUGR_KIT= DR_MOCK_STATE=absent run "$fake/bin/dr-up"
    [ "$status" -ne 0 ]
    [[ "$output" == *"kit that configures hermes-local is missing"* ]]
    # Nothing was created, so no mound exists with the workload's own rules.
    [ -z "$(calls create)" ]
}

@test "dr-up: starts built-in agents without an extra kit" {
    local fake="$DR_TMP/install"
    mkdir -p "$fake"
    cp -a "$DRAUGR_ROOT/bin" "$DRAUGR_ROOT/lib" "$DRAUGR_ROOT/share" "$fake/"
    rm -rf "$fake/share/hermes-local"

    # Test a built-in agent as a control. It needs no separate agent kit.
    DRAUGR_AGENT=claude DRAUGR_KIT= DR_MOCK_STATE=absent run "$fake/bin/dr-up"
    [ "$status" -eq 0 ]
}
