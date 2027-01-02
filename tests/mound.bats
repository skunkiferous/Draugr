#!/usr/bin/env bats
# Tests for dr-up, dr-go, dr-shell, dr-stop, dr-rm, dr-ls, and dr-status.
#
# tests/mocks/sbx records each argument and returns a fixed ls --json result.
# Use that log to check how Draugr turns configuration into sbx arguments.
# These tests need no hypervisor.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1

    # Give the mock the name that dr_sandbox_name derives from the folder.
    # Otherwise the state check reports that the mound is absent.
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX"
}

teardown() { dr_test_teardown; }

# Return the logged arguments for a subcommand, such as calls create.
# calls ssh returns the SSH attachments from the same log.
calls() { grep "^$1 " "$DR_MOCK_LOG" || true; }

# Return true if the command attached by SSH or sbx. Check both so
# a test about a refusal stays valid if the default transport changes.
attached() { [ -n "$(calls run)$(calls ssh)" ]; }

# --- dr-up: the state machine -----------------------------------------------

@test "dr-up: creates a clone when the mound is absent by default" {
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--name $SANDBOX"* ]]
    [[ "$(calls create)" == *"--clone"* ]]
    [[ "$(calls create)" == *"claude"* ]]
}

# sbx cannot rename a mound. A lowercase name lets it add kits later.
@test "dr-up: derives a lowercase mound name from a repository directory" {
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    DR_MOCK_NAME=draugr-myapp DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--name draugr-myapp"* ]]
}

# Draugr 0.9 and older kept uppercase letters. If that mound exists,
# stop before creating another one that could hide the old work.
@test "dr-up: refuses to build a second mound beside one with the older name" {
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    DR_MOCK_NAME=draugr-MyApp DR_MOCK_STATE=stopped run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"older name draugr-MyApp"* ]]
    [[ "$output" == *"dr-rm draugr-MyApp"* ]]
    [ -z "$(calls create)" ]
}

# Treat an explicit mound name as the one that the user chose.
@test "dr-up: honors a mound name set in DRAUGR_SANDBOX" {
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    export DRAUGR_SANDBOX=draugr-chosen
    DR_MOCK_NAMES="draugr-MyApp" DR_MOCK_STATE=stopped run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--name draugr-chosen"* ]]
}

@test "dr-up: starts a stopped mound with 'exec true'" {
    DR_MOCK_STATE=stopped run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"$SANDBOX true"* ]]
    [ -z "$(calls create)" ]
}

@test "dr-up: reuses a running mound" {
    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"already running"* ]]
    [ -z "$(calls create)" ]
    # Reuse the running mound without creating or starting one.
    # Automatic memory sync can still use exec to check its files.
    [[ "$(calls exec)" != *"$SANDBOX true"* ]]
}

@test "dr-up: creates a single mound across two runs" {
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    # Set the mock state for the next run to represent the mound we created.
    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [ "$(calls create | wc -l)" -eq 1 ]
}

@test "dr-up: reconciles approved read-only Forge mounts after the gateway hook" {
    mkdir -p .draugr/hooks
    cat > .draugr.conf <<'EOF'
DRAUGR_FORGE=mock-vm
DRAUGR_WIN_PUBLISH='127.0.0.1:18888:8888 127.0.0.1:18445:445'
DRAUGR_MOUNTS='/mnt/d/VaultHolder:ro /mnt/d/ForgeScratch /mnt/c/UE4/Source/TabuLua:ro /mnt/c/Writable:rw'
DRAUGR_FORGE_EXPORTS='/mnt/c/UE4/Source/TabuLua /mnt/c/Writable'
EOF
    cat > .draugr/hooks/post-up <<'EOF'
#!/usr/bin/env bash
printf 'post-up ran\n' >> "$DR_MOCK_LOG"
EOF
    chmod +x .draugr/hooks/post-up
    dr-trust --yes .draugr.conf
    dr-trust --yes .draugr/hooks/post-up
    dr_mound_answers

    DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    local hook_line share_call snapshot
    hook_line=$(grep -nFx 'post-up ran' "$DR_MOCK_LOG")
    snapshot=$(grep -n -- ' --remember$' "$DR_MOCK_LOG")
    share_call=$(grep -nF 'bash -s -- /etc/samba/smb.conf' "$DR_MOCK_LOG" | grep -v -- ' --remember$')
    [ "${snapshot%%:*}" -lt "${hook_line%%:*}" ]
    [ "${hook_line%%:*}" -lt "${share_call%%:*}" ]
    [[ "$share_call" == *' /c/UE4/Source/TabuLua' ]]
    [[ "$share_call" != *ForgeScratch* && "$share_call" != *Writable* && "$share_call" != *VaultHolder* ]]
    [[ "$output" == *"cannot export '/mnt/c/Writable'"* ]]

    : > "$DR_MOCK_LOG"
    DRAUGR_FORGE_EXPORTS=/mnt/d/VaultHolder DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *'ignoring DRAUGR_FORGE_EXPORTS from environment'* ]]
    share_call=$(grep -F 'bash -s -- /etc/samba/smb.conf' "$DR_MOCK_LOG" | grep -v -- ' --remember$')
    [[ "$share_call" != *VaultHolder* && "$share_call" != *TabuLua* ]]
}

# Use the gateway that dr_forge_publishes_proxy recognizes. Matching one
# literal address used to miss the same host port without an address.
@test "dr-up: exports gateway mounts for every DRAUGR_WIN_PUBLISH form of the proxy port" {
    mkdir -p .draugr/hooks
    cat > .draugr.conf <<'EOF'
DRAUGR_FORGE=mock-vm
DRAUGR_WIN_PUBLISH='18888:8888'
DRAUGR_MOUNTS='/mnt/c/TabuLua:ro'
EOF
    printf '#!/usr/bin/env bash\n:\n' > .draugr/hooks/post-up
    chmod +x .draugr/hooks/post-up
    dr-trust --yes .draugr.conf
    dr-trust --yes .draugr/hooks/post-up
    dr_mound_answers

    DR_MOCK_STATE=running run dr-up --yes
    [ "$status" -eq 0 ]
    # The mound paths are the last arguments of the call, as above.
    local share_call
    share_call=$(grep -F 'bash -s -- /etc/samba/smb.conf' "$DR_MOCK_LOG" | grep -v -- ' --remember$')
    [[ "$share_call" != *TabuLua* ]]

    : > "$DR_MOCK_LOG"
    printf "DRAUGR_FORGE_EXPORTS='/mnt/c/TabuLua'\n" >> .draugr.conf
    dr-trust --yes .draugr.conf
    DR_MOCK_STATE=running run dr-up --yes
    [ "$status" -eq 0 ]
    share_call=$(grep -F 'bash -s -- /etc/samba/smb.conf' "$DR_MOCK_LOG" | grep -v -- ' --remember$')
    [[ "$share_call" == *' /c/TabuLua' ]]

    # A match on the mound port alone does not identify a gateway.
    : > "$DR_MOCK_LOG"
    printf "DRAUGR_WIN_PUBLISH='127.0.0.1:19999:18888'\n" >> .draugr.conf
    dr-trust --yes .draugr.conf
    DR_MOCK_STATE=running run dr-up --yes
    [ "$status" -eq 0 ]
    ! grep -F -- 'bash -s -- /etc/samba/smb.conf' "$DR_MOCK_LOG"
}

# --- dr-up: rsync inside the mound -------------------------------------------
#
# dr-data needs rsync on both sides of SSH. A Claude mound on sbx 0.53
# had no rsync by default. The mock reports rsync installed unless
# DR_MOCK_NO_RSYNC is set.

@test "dr-up: installs rsync in a new mound for dr-data" {
    DR_MOCK_NO_RSYNC=1 DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"install -y rsync"* ]]
    # Run sudo -n as the agent user so an unexpected password prompt
    # fails instead of waiting for input.
    [[ "$(calls exec)" == *"sudo -n apt-get"* ]]
    # Fetch the package index first. Without an index, apt can report
    # "unable to locate package rsync". Assert both commands in order.
    [[ "$(calls exec)" == *update*"install -y rsync"* ]]
    # Wait for the dpkg lock if the kit is installing packages.
    [[ "$(calls exec)" == *"DPkg::Lock::Timeout"* ]]
    # The dpkg option does not cover the lists lock. Check the retry
    # command that handles that message. The mock records the command.
    # A real creation run tested the retry itself.
    [[ "$(calls exec)" == *"Could not get lock"* ]]
    [[ "$output" == *"Installing rsync"* ]]
}

@test "dr-up: skips apt-get when the mound has rsync" {
    # Skip a network package install when the probe finds rsync.
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"command -v rsync"* ]]
    [[ "$(calls exec)" != *"apt-get"* ]]
    [[ "$output" != *"Installing rsync"* ]]
}

@test "dr-up: warns when rsync installation fails and keeps the new mound" {
    # Keep the new mound usable for the agent, Git, and dr-cp if
    # the mirror is down. dr-data reports that rsync is missing.
    DR_MOCK_NO_RSYNC=stuck DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"Could not install rsync"* ]]
    # Give the user the command to install rsync by hand.
    [[ "$output" == *"dr-shell -- sudo -n apt-get install -y rsync"* ]]
    # Include the captured apt output so the user can see the cause.
    # The mock repeats its arguments there. Check a phrase unique to
    # that output so the manual installation hint alone cannot pass.
    [[ "$output" == *"DPkg::Lock::Timeout"* ]]
    [[ "$(calls create)" == *"--name $SANDBOX"* ]]
}

@test "dr-up: skips the rsync probe for an existing mound without data transfers" {
    # Skip the probe if this project does not transfer data.
    DR_MOCK_NO_RSYNC=1 DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" != *"rsync"* ]]
}

@test "dr-up: installs rsync in an existing mound with DRAUGR_DATA set" {
    # Add rsync to an existing mound if the project uses data transfers.
    # Recreating the mound could lose the agent's conversation.
    export DRAUGR_DATA="*.parquet" DRAUGR_DATA_PUSH=manual
    DR_MOCK_NO_RSYNC=1 DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"install -y rsync"* ]]
}

@test "dr-up: installs rsync after --recreate" {
    # Recreating a mound removes its packages. Test that dr-up treats
    # it as new after removal. Give the old mound a working connection
    # so the removal checks can complete before the install.
    dr_mound_answers
    DR_MOCK_NO_RSYNC=1 DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"install -y rsync"* ]]
}

# --- dr-up: the tracking ref after a create ----------------------------------
#
# The host keeps draugr/<branch> after removal. A new clone starts
# at HEAD. If the ref still names the old mound's commit, dr-status
# reports a difference that does not apply to the new clone.

# Model the old tracking ref and add one host commit after it.
stale_tracking_ref() {
    git update-ref "refs/remotes/draugr/$(git rev-parse --abbrev-ref HEAD)" "$(git rev-parse HEAD)"
    printf 'more\n' >> README.md
    git commit -qam "a commit the old mound never saw"
}

@test "dr-up: points the tracking ref at HEAD when the new clone starts there" {
    stale_tracking_ref
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [ "$(git rev-parse refs/remotes/draugr/main)" = "$(git rev-parse HEAD)" ]
}

@test "dr-up: records the reason for moving the tracking ref" {
    # Use update-ref -m to record the reason for the move. A live create
    # once left a blank reflog message for a large jump.
    stale_tracking_ref
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    run git reflog show refs/remotes/draugr/main
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-up: the new mound starts at this commit"* ]]
}

@test "dr-up: dr-status reports no unsent changes after creation" {
    # Check the status message as well as the tracking ref.
    stale_tracking_ref
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"not in draugr/main"* ]]
    [[ "$output" == *"none at your last dr-sync"* ]]
}

@test "dr-up: updates the tracking ref after recreation" {
    dr_mound_answers
    stale_tracking_ref
    DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    [ "$(git rev-parse refs/remotes/draugr/main)" = "$(git rev-parse HEAD)" ]
}

@test "dr-up: keeps a tracking ref with unmerged commits" {
    # The tracking ref can be the only reference to unmerged agent work.
    # Preserve it so Git cannot collect those commits.
    local base agent
    base=$(git rev-parse HEAD)
    printf 'agent\n' > agent.txt
    git add -A
    git commit -qm "work of the agent"
    agent=$(git rev-parse HEAD)
    git reset -q --hard "$base"
    git update-ref refs/remotes/draugr/main "$agent"

    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [ "$(git rev-parse refs/remotes/draugr/main)" = "$agent" ]
    [[ "$output" == *"Kept draugr/main because it has"* ]]
    [[ "$output" == *"dr-diff"* ]]
}

@test "dr-up: leaves an absent tracking ref absent" {
    # If dr-sync never ran, keep the status that reports no sync yet.
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    run git rev-parse --verify --quiet refs/remotes/draugr/main
    [ "$status" -ne 0 ]
}

@test "dr-up: keeps the tracking ref for a different configured branch" {
    # Creation uses HEAD. Keep the tracking ref for another configured
    # branch because the new clone's HEAD does not describe that branch.
    git branch other
    git update-ref refs/remotes/draugr/other "$(git rev-parse HEAD)"
    printf 'more\n' >> README.md
    git commit -qam "one more on main, and none on other"

    DRAUGR_BRANCH=other DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [ "$(git rev-parse refs/remotes/draugr/other)" = "$(git rev-parse other)" ]
    [ "$(git rev-parse refs/remotes/draugr/other)" != "$(git rev-parse HEAD)" ]
}

@test "dr-up: starting an existing mound leaves the tracking ref alone" {
    # Reuse keeps the mound's files and commits. Leave the last fetched ref.
    stale_tracking_ref
    local before
    before=$(git rev-parse refs/remotes/draugr/main)
    DR_MOCK_STATE=stopped run dr-up
    [ "$status" -eq 0 ]
    [ "$(git rev-parse refs/remotes/draugr/main)" = "$before" ]
}

# --- dr-up: the stamps it writes into your repo ------------------------------
#
# Older projects can lack the ignore rules that dr-init adds today.
# With DRAUGR_REQUIRE_CLEAN=true, an untracked stamp can then block dr-go.
# Report the missing rule when dr-up writes the stamp.

@test "dr-up: reports how to ignore an untracked stamp" {
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *"local stamps as untracked"* ]]
    [[ "$output" == *".draugr/create.applied"* ]]
    [[ "$output" == *"dr-init"* ]]
    # dr-init owns .gitignore. dr-up only reports the missing rule.
    [ ! -e "$REPO/.gitignore" ]
}

@test "dr-up: an ignored stamp is not mentioned" {
    printf '%s\n' '.draugr/create.applied' '.draugr/kit.applied' > "$REPO/.gitignore"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "ignore the stamps of this checkout"
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" != *"local stamps as untracked"* ]]
}

@test "dr-up: omits the warning for a tracked stamp" {
    # Only ?? in Git status marks the untracked stamp that needs a rule.
    # A user can choose to track the stamp.
    mkdir -p "$REPO/.draugr"
    printf 'stale=1\n' > "$REPO/.draugr/create.applied"
    git -C "$REPO" add -f .draugr/create.applied
    git -C "$REPO" commit -qm "a stamp in git, on purpose"
    # Turn the Node kit off so create.applied is the only stamp. With a kit
    # applied, dr-up also writes .draugr/kit.applied, which this fixture has
    # no ignore rule for, and the warning would then be correct and about a
    # different file. dr-init adds the rule for a real project.
    DRAUGR_NODE_AUTO=false DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" != *"local stamps as untracked"* ]]
}

# --- dr-up: build the command from configuration -----------------------------

# --- Automatic Codex plugin installation ---
#
# A project can define its own mounts and kits. The automatic library mount
# and generated kit must still reach sbx.

# Build a library with one enabled plugin inside the test repository so the
# path has a Windows drive.
codex_lib() {
    local seed enabled=${1:-true}
    # The generated kit can use a WSL path outside a Windows drive. Supply a
    # distribution name for UNC path conversion.
    export WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-Ubuntu}"
    export DRAUGR_AGENT=codex
    export DRAUGR_PLUGIN_STORE="$REPO/plugins"
    LIB_ROOT="$DRAUGR_PLUGIN_STORE/codex"
    seed="$DRAUGR_PLUGIN_STORE/codex/seed"
    mkdir -p "$seed/marketplaces/mkt-a/packages/plug-a/1.0.0"
    printf '{"format":1,"marketplaces":{"mkt-a":"x"},"plugins":[{"id":"plug-a@mkt-a","name":"plug-a","marketplace":"mkt-a","version":"1.0.0","enabled":%s}]}\n' \
        "$enabled" > "$seed/library.json"
}

@test "dr-up: mounts the Codex library and installs enabled plugins by default" {
    codex_lib
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    # Look for the Windows path that dr-up --print passes to sbx. Account for
    # shell quoting.
    [[ "$output" == *"seed:ro"* ]]
    # The generated kit, as one more --kit argument.
    [[ "$output" == *"--kit"* ]]
    [[ "$output" == *"codex-plugins"* ]]
}

# Only mount seed. Its parent also contains the build workspace, staged files
# and the previous publication.
@test "dr-up: the mount leaves the build, staging and previous trees out" {
    codex_lib
    mkdir -p "$LIB_ROOT/.build/x" "$LIB_ROOT/.stage/seed" "$LIB_ROOT/seed.old/marketplaces"
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" == *"codex"*"seed:ro"* ]]
    # The layout root itself is never an argument.
    [[ "$output" != *"plugins\\\\codex "* ]]
    [[ "$output" != *"codex:ro"* ]]
}

@test "dr-up: the generated kit installs each enabled plugin" {
    codex_lib
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    mapfile -t _specs < <(compgen -G "$DRAUGR_CONFIG_HOME/generated-kits/codex-plugins-*/spec.yaml" || true)
    [ "${#_specs[@]}" -eq 1 ]
    spec=${_specs[0]}
    # The name carries a digest of the library path, so two libraries
    # cannot share one kit.
    [[ "$spec" == *"/codex-plugins-"* ]]
    grep -q 'codex plugin marketplace add' "$spec"
    grep -q 'codex plugin add .*plug-a@mkt-a' "$spec"
    # The install command runs in the mound and needs the mound path.
    grep -q 'command:.*/c/' "$spec"
    ! grep -q 'command:.*/mnt/c/' "$spec"
}

@test "dr-up: a disabled plugin is not installed and mounts nothing" {
    codex_lib false >/dev/null
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" != *"seed:ro"* ]]
    [ -z "$(compgen -G "$DRAUGR_CONFIG_HOME/generated-kits/codex-plugins-*/spec.yaml" || true)" ]
}

@test "dr-up: DRAUGR_PLUGIN_AUTO=false leaves the library out" {
    codex_lib
    DRAUGR_PLUGIN_AUTO=false DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" != *"seed:ro"* ]]
    [[ "$output" != *"codex-plugins"* ]]
}

@test "dr-up: a Claude project gets no Codex library" {
    codex_lib
    DRAUGR_AGENT=claude DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" != *"seed:ro"* ]]
    [[ "$output" != *"codex-plugins"* ]]
}

# One writable mount can let a project change packages for other projects.
# Require read-only access.
@test "dr-up: refuses a writable mount of the library" {
    codex_lib
    DRAUGR_MOUNTS="$LIB_ROOT:rw" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"write access to the shared plugin store"* ]]
    [[ "$output" == *":ro suffix"* ]]
    # The advice used to name DRAUGR_PLUGIN_AUTO=false. That setting silences
    # this check and leaves the writable mount in place, so it is not a fix.
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO"* ]]
}

@test "dr-up: refuses a writable mount above the library" {
    codex_lib
    DRAUGR_MOUNTS="${LIB_ROOT%/codex}:rw" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"write access to the shared plugin store"* ]]
}

# A writable mount of a directory INSIDE the library reaches staging, which
# dr-plugin publishes.
@test "dr-up: refuses a writable mount inside the library" {
    codex_lib
    DRAUGR_MOUNTS="$LIB_ROOT/seed:rw" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"write access to the shared plugin store"* ]]
}

# No suffix leaves the mode to sbx, which is not a promise of read-only.
@test "dr-up: refuses a mount of the library with no access suffix" {
    codex_lib
    DRAUGR_MOUNTS="$LIB_ROOT" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"write access to the shared plugin store"* ]]
}

# The control: read-only is the promise, so it is accepted.
@test "dr-up: accepts a read-only mount of the library" {
    codex_lib
    DRAUGR_MOUNTS="$LIB_ROOT:ro" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" != *"write access"* ]]
}

# One writable item among several read-only ones is still writable. Draugr
# used to stop looking at the first mount that covered the library.
@test "dr-up: refuses a writable overlap listed after a read-only one" {
    codex_lib
    DRAUGR_MOUNTS="$LIB_ROOT:ro $LIB_ROOT/seed:rw" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"write access to the shared plugin store"* ]]
}

# If the host already mounts a parent directory read-only, avoid a second
# mount.
@test "dr-up: a configured mount above the library replaces Draugr's own" {
    codex_lib
    DRAUGR_MOUNTS="${LIB_ROOT%/codex}:ro" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" == *'plugins:ro'* ]]
    # Draugr's own mount is of the seed directory, so that is what a second
    # mount would look like.
    [[ "$output" != *'seed:ro'* ]]
    # The kit still applies: the mount is there either way.
    [[ "$output" == *"codex-plugins"* ]]
}

@test "dr-up: a configured mount of the library itself replaces Draugr's own" {
    codex_lib
    # The very directory Draugr would mount. Containment excludes an exact
    # match, so only the equality check can notice this one.
    DRAUGR_MOUNTS="$LIB_ROOT/seed:ro" DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    # Count occurrences, not lines: dr-up --print writes one line, so two
    # identical mounts on it would pass a line count.
    [ "$(printf '%s' "$output" | grep -o 'seed:ro' | wc -l)" -eq 1 ]
}

# The generated kit lives outside both the kit store and the project. Its
# error message must identify the right path.
@test "dr-up: explains how to give the generated kit a Windows path" {
    codex_lib
    DR_MOCK_STATE=absent run env -u WSL_DISTRO_NAME dr-up --print
    [ "$status" -ne 0 ]
    [[ "$output" == *"Codex plugin kit"* ]]
    [[ "$output" == *"DRAUGR_PLUGIN_AUTO=false"* ]]
    [[ "$output" != *"DRAUGR_KIT_STORE"* ]]
}

# Clear the built-in kit value so only the generated kit can trigger the loop.
@test "dr-up: an empty DRAUGR_KIT still gets the generated kit" {
    codex_lib
    DRAUGR_KIT= DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" == *"--kit"* ]]
    [[ "$output" == *"codex-plugins"* ]]
}

# Record the automatic mount separately so changes appear even when
# DRAUGR_MOUNTS stays the same.
@test "dr-up: the library is recorded as a creation fact" {
    codex_lib
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    grep -q '^codex-plugin-library=.*seed:ro$' "$REPO/.draugr/create.applied"

    # Turning the feature off is a change to what sbx was given.
    DRAUGR_PLUGIN_AUTO=false DR_MOCK_STATE=running run dr-up
    [[ "$output" == *"codex-plugin-library"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-up: an unchanged library reports no drift" {
    codex_lib
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" != *"codex-plugin-library"* ]]
    [[ "$output" != *"changed after"* ]]
}


@test "dr-up: DRAUGR_CLONE=false drops --clone" {
    DRAUGR_CLONE=false DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" != *"--clone"* ]]
}

@test "dr-up: memory, cpus and template are passed only when set" {
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [[ "$output" != *"-m "* ]]
    [[ "$output" != *"--cpus"* ]]

    DRAUGR_MEMORY=8g DRAUGR_CPUS=4 DRAUGR_TEMPLATE=my/img \
        DR_MOCK_STATE=absent run dr-up --print
    [[ "$output" == *"-m 8g"* ]]
    [[ "$output" == *"--cpus 4"* ]]
    [[ "$output" == *"my/img"* ]]
}

@test "dr-up: each port becomes its own -p" {
    DRAUGR_WIN_PUBLISH="5173:5173 8080:8080" DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"-p 5173:5173"* ]]
    [[ "$(calls create)" == *"-p 8080:8080"* ]]
}

@test "dr-up: the repo is passed as a Windows path" {
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    # Pass a drive letter and backslashes on each Windows drive.
    [[ "$(calls create)" == *':\'* ]]
    [[ "$(calls create)" != *"/mnt/"* ]]
}

@test "dr-up: an extra mount is translated and keeps its :ro" {
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *'C:\Docs:ro'* ]]
}

@test "dr-up: refuses an extra mount that is not on a Windows drive" {
    DRAUGR_MOUNTS="/home/someone/data" DR_MOCK_STATE=absent run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *"not on a Windows drive"* ]]
    [ -z "$(calls create)" ]
}

@test "dr-up: a kit directory that exists is passed as a Windows path" {
    mkdir -p "$REPO/.draugr/kit"
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$(calls create)" == *"--kit "*':\'* ]]
}

@test "dr-up: skips an absent default kit and stops for an absent requested kit" {
    # A repository can omit the kit at the default path.
    DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" != *"missing configured kits"* ]]

    # Stop if a requested kit is missing. It can carry the project's
    # deny rules. Report the name the user wrote because the lookup
    # can check both the repository and the store.
    #
    # Clear the log so we can detect a create in this run alone.
    : > "$DR_MOCK_LOG"
    DRAUGR_KIT=.draugr/nope DR_MOCK_STATE=absent run dr-up
    [ "$status" -ne 0 ]
    [[ "$output" == *".draugr/nope"* ]]
    [[ "$output" == *"missing configured kits"* ]]
    # Stop before it calls sbx create.
    [ -z "$(calls create)" ]
}

@test "dr-up: prints the plan without running it" {
    DR_MOCK_STATE=absent run dr-up --print
    [ "$status" -eq 0 ]
    [ -z "$(calls create)" ]
}

# --- creation-time settings drift --------------------------------------------
#
# Some values are fixed when sbx creates a mound. When dr-up reuses the
# mound, a change to those values needs a report. Otherwise, a new mount
# can look as if it was applied even when the path is absent.

@test "dr-up: records what it built with" {
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=absent run dr-up
    [ "$status" -eq 0 ]
    grep -q "^DRAUGR_MOUNTS=/mnt/c/Docs:ro$" "$REPO/.draugr/create.applied"
}

@test "dr-up: reports a change to the mount list" {
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=absent run dr-up
    DRAUGR_MOUNTS="/mnt/c/Docs:ro /mnt/c/More:ro" DR_MOCK_STATE=running run dr-up
    [[ "$output" == *"changed after"* ]]
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-up: omits the notice when the configuration matches" {
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=absent run dr-up
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=running run dr-up
    [[ "$output" != *"changed since"* ]]
}

@test "dr-up: reports that ports can change without a rebuild" {
    DR_MOCK_STATE=absent run dr-up
    DRAUGR_WIN_PUBLISH="8080:8080" DR_MOCK_STATE=running run dr-up
    [[ "$output" == *"DRAUGR_WIN_PUBLISH"* ]]
    [[ "$output" == *"dr-ports"* ]]
}

@test "dr-up: reports a mount change under mounts" {
    DR_MOCK_STATE=absent run dr-up
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=running run dr-up
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" != *"dr-ports"* ]]
}

@test "dr-up: omits a change report when the mound has no stamp" {
    # An older mound with no stamp gives no prior values to compare.
    DR_MOCK_STATE=absent run dr-up
    rm -f "$REPO/.draugr/create.applied"
    DRAUGR_MEMORY=8g DR_MOCK_STATE=running run dr-up
    [[ "$output" != *"changed since"* ]]
}

@test "dr-up: --recreate refreshes the record" {
    dr_mound_answers
    DRAUGR_MOUNTS="/mnt/c/Docs:ro" DR_MOCK_STATE=absent run dr-up
    DRAUGR_MOUNTS="/mnt/c/Other:ro" DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    grep -q "^DRAUGR_MOUNTS=/mnt/c/Other:ro$" "$REPO/.draugr/create.applied"

    # The newly built mound matches the configuration.
    DRAUGR_MOUNTS="/mnt/c/Other:ro" DR_MOCK_STATE=running run dr-up
    [[ "$output" != *"changed since"* ]]
}

@test "dr_create_drift: omits keys absent from the saved stamp" {
    # An older stamp may not have a key that Draugr records today.
    DR_MOCK_STATE=absent run dr-up
    grep -v '^DRAUGR_CPUS=' "$REPO/.draugr/create.applied" > "$REPO/.draugr/tmp.applied"
    mv "$REPO/.draugr/tmp.applied" "$REPO/.draugr/create.applied"
    DRAUGR_CPUS=4 DR_MOCK_STATE=running run dr-up
    [[ "$output" != *"DRAUGR_CPUS"* ]]
}

@test "dr-init: adds an ignore rule for the stamp" {
    # An untracked file can block a session when the clean-tree check is on.
    run dr-init
    [ "$status" -eq 0 ]
    grep -qx '\.draugr/create\.applied' "$REPO/.gitignore"
}

# dr-init can leave .draugr.conf and the kit untracked and .gitignore
# edited. Tell the user about the clean-tree check before the next dr-go.
@test "dr-init: warns that files from setup can block dr-go" {
    run dr-init
    [ "$status" -eq 0 ]
    [[ "$output" == *"Commit these changes before running dr-go"* ]]
}

# --- dr-go -------------------------------------------------------------------

@test "dr-go: explains why a dirty tree blocks the session" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"The agent starts from the committed history."* ]]
    ! attached
}

# The clone uses the committed .gitignore. An uncommitted edit to that
# file still blocks a session even if it would ignore another path.
# Report the local checkout option from docs/HACKING.md.
@test "dr-go: explains why a dirty .gitignore blocks the session" {
    printf 'scratch/\n' >> "$REPO/.gitignore"
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *".gitignore has changes"* ]]
    [[ "$output" == *".git/info/exclude"* ]]
    ! attached
}

# Give .gitignore advice only if that file blocks the session.
@test "dr-go: an ordinary dirty file gets no .gitignore advice" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" != *"info/exclude"* ]]
    [[ "$output" != *".gitignore has changes"* ]]
}

@test "dr-go: --dirty overrides the clean-tree check" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DR_MOCK_STATE=running run dr-go --dirty
    # A later terminal error proves that --dirty passed the clean-tree check.
    [[ "$output" != *"The agent starts from the committed history."* ]]
    [[ "$output" == *"needs a terminal"* ]]
}

@test "dr-go: DRAUGR_REQUIRE_CLEAN=false has the same effect" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DRAUGR_REQUIRE_CLEAN=false DR_MOCK_STATE=running run dr-go
    [[ "$output" != *"The agent starts from the committed history."* ]]
}

@test "dr-go: a dirty DRAUGR_DATA file does not block" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-go
    # Exempt the data change so dr-go reaches the terminal check.
    [[ "$output" != *"The agent starts from the committed history."* ]]
    [[ "$output" == *"needs a terminal"* ]]
}

@test "dr-go: a dirty source file still blocks even with DRAUGR_DATA set" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    printf 'wip\n' > "$REPO/source.py"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"The agent starts from the committed history."* ]]
}

@test "dr-go: lists blockers and counts exempt files" {
    # Show the dirty source file separately from exempt data. One
    # user saw a stray script listed with fifteen changing .tsv files.
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    printf 'wip\n' > "$REPO/source.py"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-go
    [[ "$output" == *"source.py"* ]]
    [[ "$output" != *"big.bin"* ]]
    [[ "$output" == *"1 other changed file(s) match DRAUGR_DATA"* ]]
}

@test "dr-go: omits the data count if DRAUGR_DATA is empty" {
    printf 'wip\n' > "$REPO/source.py"
    DR_MOCK_STATE=running run dr-go
    [[ "$output" == *"source.py"* ]]
    [[ "$output" != *"other changed file(s) match DRAUGR_DATA"* ]]
}

@test "dr-go: refuses to attach without a terminal" {
    DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs a terminal"* ]]
    ! attached
}

@test "dr-go: creates a mound before reporting the missing terminal" {
    DR_MOCK_STATE=absent run dr-go
    [ "$status" -ne 0 ]
    [ -n "$(calls create)" ]
}

# Check the actual mount. Changing DRAUGR_CLONE affects the next build
# and can leave an older mound with write access to the host tree.
# DR_MOCK_TREE gives the state that sandboxd reports.
@test "dr-go: asks before attaching to a bind-mounted working tree" {
    DR_MOCK_TREE=writable DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"read-write"* ]]
    ! attached
}

@test "dr-go: uses the existing clone to decide whether to prompt" {
    # If the existing mound is a clone, a bind-mount setting applies
    # only to the next build. Report that without asking for confirmation.
    DRAUGR_CLONE=false DR_MOCK_TREE=clone DR_MOCK_STATE=running run dr-go
    [[ "$output" != *"read-write"* ]]
    [[ "$output" == *"This mound uses a clone."* ]]
}

@test "dr-go: asks before attaching when the mount type is unknown" {
    # If the probe cannot confirm a clone, ask before attaching.
    DR_MOCK_TREE=fail DR_MOCK_STATE=running run dr-go
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot tell"* ]]
    ! attached
}

# --- dr-go: DRAUGR_AGENT_ARGS ------------------------------------------------
#
# dr-go needs a terminal. Use script to provide a pseudo-terminal so
# the attach reaches the mock. Decode the SSH session's base64 rcfile
# to see the arguments that Bash receives in the mound.
# Read the first SSH call. A later automatic fetch can log another one.
go_rc() {
    DR_MOCK_STATE=running dr_pty "dr-go $*" >/dev/null 2>&1 || true
    calls ssh | head -1 | sed 's/.*printf %s //; s/ | base64.*//' | base64 -d
}

@test "dr-go: no agent args by default" {
    [[ "$(go_rc)" == *"; claude; "* ]]
}

@test "dr-go: passes DRAUGR_AGENT_ARGS by default" {
    export DRAUGR_AGENT_ARGS="--continue"
    [[ "$(go_rc)" == *"; claude --continue; "* ]]
}

@test "dr-go: passes each configured argument" {
    export DRAUGR_AGENT_ARGS="--continue --model opus"
    [[ "$(go_rc)" == *"; claude --continue --model opus; "* ]]
}

@test "dr-go: --bare drops the configured args" {
    export DRAUGR_AGENT_ARGS="--continue"
    [[ "$(go_rc --bare)" != *"--continue"* ]]
}

@test "dr-go: uses arguments after -- in place of configured arguments" {
    export DRAUGR_AGENT_ARGS="--continue"
    out=$(go_rc -- --model opus)
    [[ "$out" == *"; claude --model opus; "* ]]
    [[ "$out" != *"--continue"* ]]
}

@test "dr-go: uses no arguments when -- has nothing after it" {
    export DRAUGR_AGENT_ARGS="--continue"
    [[ "$(go_rc --)" != *"--continue"* ]]
}

@test "dr-go: the same args reach sbx run under DRAUGR_ATTACH=sbx" {
    # Check that the sbx transport passes the same -- <args> form.
    export DRAUGR_ATTACH=sbx DRAUGR_AGENT_ARGS="--continue"
    # Turn off automatic sync so its SSH fetch stays out of this log.
    export DRAUGR_AUTO_SYNC=false DRAUGR_MEM_SYNC=off
    DR_MOCK_STATE=running dr_pty "dr-go" >/dev/null 2>&1 || true
    [[ "$(calls run)" == *"-- --continue"* ]]
    [ -z "$(calls ssh)" ]
}

@test "dr-config: shows DRAUGR_AGENT_ARGS with its source" {
    printf 'DRAUGR_AGENT_ARGS="--continue"\n' > "$REPO/.draugr.conf"
    run dr-trust --yes "$REPO/.draugr.conf"
    [ "$status" -eq 0 ]
    run dr-config DRAUGR_AGENT_ARGS
    [ "$status" -eq 0 ]
    [ "$output" = "--continue" ]
}

# --- dr-shell ----------------------------------------------------------------
#
# tests/attach.bats covers SSH. This group covers the sbx transport.

@test "dr-shell: a command after -- runs without a terminal" {
    DRAUGR_ATTACH=sbx DR_MOCK_STATE=running run dr-shell -- ls -la
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"$SANDBOX ls -la"* ]]
}

@test "dr-shell: --root adds -u root" {
    DRAUGR_ATTACH=sbx DR_MOCK_STATE=running run dr-shell --root -- whoami
    [ "$status" -eq 0 ]
    [[ "$(calls exec)" == *"-u root"* ]]
}

@test "dr-shell: reports an absent mound before calling sbx" {
    DR_MOCK_STATE=absent run dr-shell -- ls
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not exist"* ]]
    [[ "$output" == *"dr-up"* ]]
}

# --- dr-stop and dr-rm -------------------------------------------------------

@test "dr-stop: stops a running mound" {
    DR_MOCK_STATE=running run dr-stop
    [ "$status" -eq 0 ]
    [[ "$(calls stop)" == *"$SANDBOX"* ]]
}

@test "dr-stop: succeeds when the mound is already stopped" {
    DR_MOCK_STATE=stopped run dr-stop
    [ "$status" -eq 0 ]
    [[ "$output" == *"already stopped"* ]]
    [ -z "$(calls stop)" ]
}

@test "dr-stop: suggests dr-ls when the mound is absent" {
    DR_MOCK_STATE=absent run dr-stop
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-ls"* ]]
}

@test "dr-rm: requires a terminal or --yes before removal" {
    DR_MOCK_STATE=running run dr-rm
    [ "$status" -ne 0 ]
    [ -z "$(calls rm)" ]
}

# If dr_sandbox_state exits in a subshell, it can leave an empty
# result. The old check treated that as a present mound. Refuse
# removal when the probe cannot tell whether the mound exists.
@test "dr-rm: stops removal if the daemon cannot be reached" {
    export DR_MOCK_FAIL=ls
    run dr-rm --yes
    [ "$status" -ne 0 ]
    # Check the message from dr-rm itself to confirm that the first
    # state check stopped removal.
    [[ "$output" == *"Could not check whether $SANDBOX exists"* ]]
    [ -z "$(calls rm)" ]
}

@test "dr_sandbox_exists: fails the existence check when the daemon cannot answer" {
    dr_load_common
    export DR_MOCK_FAIL=ls
    run dr_sandbox_exists "$SANDBOX"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Draugr stopped before making changes because it could not check for '$SANDBOX'."* ]]
}

@test "dr_sandbox_exists: distinguishes existing and absent mounds when the daemon answers" {
    dr_load_common
    DR_MOCK_STATE=running run dr_sandbox_exists "$SANDBOX"
    [ "$status" -eq 0 ]
    DR_MOCK_STATE=absent run dr_sandbox_exists "$SANDBOX"
    [ "$status" -eq 1 ]
}

@test "dr-rm: removes with --yes after the checks pass" {
    # Give the mound a working connection. --yes answers the prompt
    # after the safety checks have passed.
    dr_mound_answers
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    [[ "$(calls rm)" == *"--force"* ]]
    [[ "$(calls rm)" == *"$SANDBOX"* ]]
}

# --- dr-ls and dr-status -----------------------------------------------------

@test "dr-ls: --names prints bare names" {
    DR_MOCK_STATE=running run dr-ls --names
    [ "$status" -eq 0 ]
    [ "$output" = "$SANDBOX" ]
}

@test "dr-ls: marks the sandbox belonging to the current repo" {
    DR_MOCK_STATE=running run dr-ls
    [ "$status" -eq 0 ]
    [[ "$output" == *"-> $SANDBOX"* ]]
}

# Draugr 0.9 and older kept uppercase letters. Mark that older
# name when it belongs to the current project.
@test "dr-ls: marks an older name for the current project" {
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    DR_MOCK_NAME=draugr-MyApp DR_MOCK_STATE=running run dr-ls
    [ "$status" -eq 0 ]
    [[ "$output" == *"-> draugr-MyApp"* ]]
}

@test "dr-ls: leaves other sandboxes unmarked" {
    DR_MOCK_NAME=unrelated DR_MOCK_STATE=running run dr-ls
    [ "$status" -eq 0 ]
    [[ "$output" != *"->"* ]]
}

@test "dr-ls: prints the Windows path with its original backslashes" {
    # jq @tsv escaped C:\Code as C:\\Code. Keep the original Windows path.
    DR_MOCK_STATE=running run dr-ls
    [[ "$output" == *'C:\Code\testrepo'* ]]
    [[ "$output" != *'C:\\Code'* ]]
}

@test "dr-ls: reports an empty sandbox list" {
    DR_MOCK_STATE=absent run dr-ls
    [ "$status" -eq 0 ]
    [[ "$output" == *"no sandboxes"* ]]
}

@test "dr-ls: works outside a git repository" {
    cd "$DR_TMP" || return 1
    DR_MOCK_STATE=running run dr-ls
    [ "$status" -eq 0 ]
    [[ "$output" == *"$SANDBOX"* ]]
}

@test "dr-status: reports state, branch and a clean tree" {
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"running"* ]]
    [[ "$output" == *"main"* ]]
    [[ "$output" == *"clean"* ]]
}

@test "dr-status: reports the current mound's mount type" {
    # DRAUGR_CLONE applies to a new mound. The row for an existing
    # mound must use the mount state that sandboxd reports.
    DR_MOCK_TREE=writable DRAUGR_CLONE=true DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"bind mount"* ]]
    [[ "$output" == *"--recreate"* ]]

    DR_MOCK_TREE=clone DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"read-only"* ]]

    # If sandboxd cannot report the mount state, show that it is unknown.
    DR_MOCK_TREE=fail DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"cannot tell"* ]]
}

@test "dr-status: reports what happens to uncommitted changes" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"The mound clone does not include these changes"* ]]
}

@test "dr-status: dirty work with no mound describes the future clone" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DR_MOCK_STATE=absent run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 uncommitted change(s). A new clone starts from committed work only."* ]]
    [[ "$output" == *"does not exist. dr-up creates it."* ]]
    [[ "$output" != *"The mound clone does not include these changes"* ]]
    [ -z "$(calls inspect)" ]
}

@test "dr-status: dirty work with a bind mount only reports the count" {
    printf 'wip\n' > "$REPO/scratch.txt"
    DRAUGR_CLONE=true DR_MOCK_TREE=writable DR_MOCK_STATE=stopped run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 uncommitted change(s)."* ]]
    [[ "$output" != *"The mound clone does not include these changes"* ]]
    [[ "$output" == *"bind mount"* ]]

    DRAUGR_CLONE=false DR_MOCK_STATE=absent run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 uncommitted change(s)."* ]]
    [[ "$output" != *"The mound clone does not include these changes"* ]]
    [[ "$output" != *"A new clone starts"* ]]
}

@test "dr-status: headings stay with their rows when stdout is captured" {
    # If headings and rows go to different streams, buffering can
    # place a row before its heading.
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]

    # Verify the order of the headings and rows on stdout alone.
    DR_MOCK_STATE=running dr-status > "$DR_TMP/out" 2>/dev/null
    grep -q '^repository$' "$DR_TMP/out"
    [ "$(grep -n '^repository$' "$DR_TMP/out" | cut -d: -f1)" \
      -lt "$(grep -n '  repo ' "$DR_TMP/out" | cut -d: -f1)" ]
    [ "$(grep -n '^mound$' "$DR_TMP/out" | cut -d: -f1)" \
      -lt "$(grep -n '  name ' "$DR_TMP/out" | cut -d: -f1)" ]
}

@test "dr-status: reports the short hash and subject of the last commit" {
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"last commit"* ]]
    [[ "$output" == *"first"* ]]
    # Report the short hash so the user can pass it to Git.
    [[ "$output" == *"$(git -C "$REPO" rev-parse --short HEAD)"* ]]
}

@test "dr-status: uses only the subject in the last-commit row" {
    printf 'two\n' > "$REPO/two.txt"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "the subject line" -m "the body, which must not appear"
    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"the subject line"* ]]
    [[ "$output" != *"must not appear"* ]]
}

@test "dr-status: adds an ellipsis to a subject over 80 characters" {
    local long
    long=$(printf 'x%.0s' $(seq 1 200))
    printf 'three\n' > "$REPO/three.txt"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "$long"

    DR_MOCK_STATE=running run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"…"* ]]
    # Check the retained prefix and confirm that the subject was shortened.
    [[ "$output" != *"$long"* ]]
    [[ "$output" == *"${long:0:79}…"* ]]
}

@test "dr_last_commit_line: 80 characters pass whole, 81 are cut" {
    # Check both sides of the 80-character limit.
    dr_load_common
    local at80 at81 out
    at80=$(printf 'y%.0s' $(seq 1 80))
    at81=$(printf 'y%.0s' $(seq 1 81))
    DR_REPO="$REPO"

    # Compare the entire subject. A suffix match could miss an extra
    # copy of the same character. Strip the short hash first.
    git -C "$REPO" commit -q --allow-empty -m "$at80"
    out=$(dr_last_commit_line HEAD)
    [ "${out#* }" = "$at80" ]
    [[ "$out" != *"…"* ]]

    git -C "$REPO" commit -q --allow-empty -m "$at81"
    out=$(dr_last_commit_line HEAD)
    [ "${out#* }" = "${at81:0:79}…" ]
}

@test "dr_last_commit_line: returns failure with no output in a repository without commits" {
    # dr-init can create an empty repository. Status needs no error row.
    dr_load_common
    local empty
    empty="$DR_TMP/fresh"
    git init -q -b main "$empty"
    run dr_last_commit_line HEAD "$empty"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "dr-status: an absent mound names the command that makes one" {
    DR_MOCK_STATE=absent run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-up creates it"* ]]
}

# --- dr-stop --all ------------------------------------------------------------
#
# List all running sbx sandboxes before asking to stop them.
# This includes those that other tools created, so the user can
# free their memory or prepare for a shutdown.

@test "dr-stop --all: stops every running sandbox in one call" {
    DR_MOCK_NAMES="draugr-one draugr-two other-tool" DR_MOCK_STATE=running \
        run dr-stop --all --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"3 running sandbox(es)"* ]]
    # Check one sbx call for all three sandboxes.
    line=$(grep "^stop " "$DR_MOCK_LOG")
    [[ "$line" == *"draugr-one"* ]]
    [[ "$line" == *"draugr-two"* ]]
    [[ "$line" == *"other-tool"* ]]
}

@test "dr-stop --all: lists sandboxes from other tools before stopping them" {
    # Show the complete list so the user can choose whether to continue.
    DR_MOCK_NAMES="other-tool" DR_MOCK_STATE=running run dr-stop --all --yes
    [[ "$output" == *"other-tool"* ]]
}

@test "dr-stop --all: succeeds if no sandbox is running" {
    DR_MOCK_STATE=stopped run dr-stop --all --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"no sandboxes are running"* ]]
    [ -z "$(grep "^stop " "$DR_MOCK_LOG" || true)" ]
}

@test "dr-stop --all: succeeds with an empty list" {
    DR_MOCK_STATE=absent run dr-stop --all --yes
    [ "$status" -eq 0 ]
}

@test "dr-stop --all: refuses to assume consent without a terminal" {
    DR_MOCK_NAMES="draugr-one draugr-two" DR_MOCK_STATE=running run dr-stop --all
    [ "$status" -ne 0 ]
    [ -z "$(grep "^stop " "$DR_MOCK_LOG" || true)" ]
}

@test "dr-stop --all: explains that dr-sync fetches commits" {
    # Tell the user to fetch commits with dr-sync before relying on them.
    DR_MOCK_NAMES="draugr-one" DR_MOCK_STATE=running run dr-stop --all --yes
    [[ "$output" == *"dr-sync"* ]]
}

@test "dr-stop --all: rejects a sandbox name alongside it" {
    run dr-stop --all draugr-one
    [ "$status" -ne 0 ]
}

@test "dr-stop --all: works outside any repository" {
    # The machine-wide command needs no repository in the current directory.
    cd "$DR_TMP" || return 1
    DR_MOCK_NAMES="draugr-one" DR_MOCK_STATE=running run dr-stop --all --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"stopped 1"* ]]
}

# --- DRAUGR_STOP_ON_EXIT ------------------------------------------------------
#
# dr-sync saves the fetched work. Stopping a mound frees memory and
# ends services from publishedPorts or startup commands. In one test,
# an idle mound held about 1.4 GB. A cold start took 4.2s. Attaching
# to an already running mound took 0.36s.

# Supply a pseudo-terminal and record the text that dr-go prints.
go_output() {
    DR_MOCK_STATE=running dr_pty "dr-go $*" 2>&1 || true
}

@test "dr-go: explains that sandboxd can stop the mound after the session" {
    # sandboxd can stop a mound shortly after the last session.
    # A message that promises it will stay up becomes false.
    run go_output
    [[ "$output" == *"stops itself"* ]]
    [[ "$output" == *"dr-stop"* ]]
    [[ "$output" != *"still runs"* ]]
    [ -z "$(calls stop)" ]
}

@test "dr-go: DRAUGR_STOP_ON_EXIT=true stops it" {
    export DRAUGR_STOP_ON_EXIT=true
    run go_output
    [[ "$(calls stop)" == *"$SANDBOX"* ]]
    [[ "$output" == *"stopped $SANDBOX"* ]]
}

@test "dr-go: stops the mound after the other exit steps" {
    # Run sync, memory export, and data pull before the stop. Those
    # commands can fail or need a cold start if the mound is already stopped.
    export DRAUGR_STOP_ON_EXIT=true
    run go_output
    [[ "$(tail -1 "$DR_MOCK_LOG")" == stop* ]]
}

# Codex can leave a process running after the session. Memory export
# refuses while that process runs. If dr-go stops the mound, retry
# export after the process ends so a later removal cannot lose that copy.
@test "dr-go: retries an export after the agent stops" {
    export DRAUGR_STOP_ON_EXIT=true DRAUGR_AGENT=codex
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/memories"
    printf 'the build is cmake\n' > "$DR_CODEXDIR/memories/MEMORY.md"
    printf 'threads\n' > "$DR_CODEXDIR/state_5.sqlite"
    export DR_MOCK_AGENT_RUNNING=codex DR_MOCK_AGENT_UNTIL_STOP=1

    run go_output
    [[ "$output" == *"Codex is running in"* ]]
    [[ "$output" == *"Retrying the memory export after stopping the agent"* ]]
    # Find the saved file without sourcing lib/common.sh in this test.
    [ -n "$(find "${XDG_DATA_HOME:-$HOME/.local/share}/draugr/memory" \
               -path '*/codex/memory/memories/MEMORY.md' 2>/dev/null)" ]
    # Check that the final stop still happens after the export restarts it.
    [[ "$(tail -1 "$DR_MOCK_LOG")" == stop* ]]
    [ "$(calls stop | wc -l)" -eq 2 ]
}

@test "dr-go: leaves a refused export for the user if the agent stays running" {
    # The agent stays running. A retry in that state would fail again.
    # Use the agent module's advice.
    export DRAUGR_AGENT=codex
    dr_mound_codex_dir
    mkdir -p "$DR_CODEXDIR/memories"
    printf 'the build is cmake\n' > "$DR_CODEXDIR/memories/MEMORY.md"
    export DR_MOCK_AGENT_RUNNING=codex

    run go_output
    [[ "$output" == *"dr-stop && dr-mem export"* ]]
    [[ "$output" != *"Automatic memory export failed"* ]] || return 1
    [[ "$output" != *"Retrying the memory export after stopping the agent"* ]] || return 1
    [ -z "$(calls stop)" ]
}

@test "dr-go: warns if the stop fails and keeps the session status" {
    # After the session, keep the agent's exit code and warn about the stop.
    export DRAUGR_STOP_ON_EXIT=true DR_MOCK_FAIL=stop
    run go_output
    [[ "$output" == *"could not stop"* ]]
    [[ "$output" == *"still runs"* ]]
}

@test "dr-go: enables a stop on exit only when the value is true" {
    # dr_is_true treats other values such as "yes" and "1" as false.
    export DRAUGR_STOP_ON_EXIT=maybe
    run go_output
    [ -z "$(calls stop)" ]
}

# --- Data files and uncommitted source changes -------------------------------
#
# A repository with tracked data can change often. If rsync transfers
# those edits before the agent starts, report them separately from
# source edits that the clone will not receive.

@test "dr-status: data files are counted apart from uncommitted work" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=stopped run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" == *"clean"*"except data"* ]]
    [[ "$output" == *"1 changed"* ]]
    [[ "$output" == *"dr-data push"* ]]
}

@test "dr-status: only the source change is missing from the clone" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    printf 'wip\n' > "$REPO/source.py"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=stopped run dr-status
    [[ "$output" == *"1 uncommitted change(s)"* ]]
    [[ "$output" == *"The mound clone does not include these changes"* ]]
    [[ "$output" == *"1 changed"* ]]
}

@test "dr-status: omits the data row if no data files are dirty" {
    printf 'wip\n' > "$REPO/source.py"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=stopped run dr-status
    [[ "$output" == *"1 uncommitted change(s)"* ]]
    [[ "$output" != *"dr-data push"* ]]
}

@test "dr-status: reports a clean tree and omits the data row" {
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=stopped run dr-status
    [[ "$output" == *"clean"* ]]
    [[ "$output" != *"apart from data"* ]]
}

@test "dr-status: with no DRAUGR_DATA every change is an uncommitted one" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DR_MOCK_STATE=stopped run dr-status
    [[ "$output" == *"1 uncommitted change(s)"* ]]
    [[ "$output" != *"apart from data"* ]]
}

@test "dr-send: data files are not listed as work it failed to send" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-send
    [[ "$output" != *"The host has uncommitted changes"* ]]
    [[ "$output" == *"can be sent with dr-data push"* ]]
    [[ "$output" == *"dr-data push"* ]]
}

@test "dr-send: names an uncommitted source change" {
    printf 'wip\n' > "$REPO/source.py"
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-send
    [[ "$output" == *"The host has uncommitted changes"* ]]
    [[ "$output" == *"source.py"* ]]
    [[ "$output" != *"big.bin"* ]]
}

# --- Dirty data when automatic push is off ----------------------------------

@test "dr-go: warns about unsent data when automatic push is off" {
    # DRAUGR_DATA exempts dirty data because dr-data normally sends it.
    # With push off, warn that the agent might still see the older copy.
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DRAUGR_DATA_PUSH=manual DR_MOCK_STATE=running run dr-go
    [[ "$output" == *"will not reach the mound automatically"* ]]
    [[ "$output" == *"dr-data push"* ]]
}

@test "dr-go: omits the warning when automatic push is on" {
    mkdir -p "$REPO/tmp"
    printf 'churn\n' > "$REPO/tmp/big.bin"
    DRAUGR_DATA="tmp/**" DR_MOCK_STATE=running run dr-go
    [[ "$output" != *"will not reach the mound automatically"* ]]
}

@test "dr-go: omits the warning when there are no dirty data files" {
    printf 'wip\n' > "$REPO/source.py"
    DRAUGR_DATA="tmp/**" DRAUGR_DATA_PUSH=off DR_MOCK_STATE=running run dr-go
    [[ "$output" != *"will not reach the mound automatically"* ]]
}


# --- Revoke Forge access when removing a mound ---
#
# A new project can reuse a mound name. Remove the guest entry so that the
# next project cannot inherit the old key grant.

# Supply a distribution name so Windows can find lib/forge/guest.ps1 through a
# UNC path.
forge_rm_project() {
    export DRAUGR_FORGE=mock-vm
    export WSL_DISTRO_NAME=Test
    # dr-rm checks the mound for unfetched commits first, so the mound has to
    # answer or the removal stops before any of this.
    dr_mound_answers
}

@test "dr-rm: revokes the Forge key the guest holds for the mound it removed" {
    forge_rm_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"Revoked the Forge key of $SANDBOX"* ]]
    grep -F -- "-Mode key-rm -Vm mock-vm -KeyComment $SANDBOX" "$DR_MOCK_LOG"
}

# Only this mound's entry. Revoking by name is a write to a shared file, and
# the name of another project's mound must never reach it.
@test "dr-rm: leaves the guest alone when it authorizes no key for this mound" {
    forge_rm_project
    export DR_MOCK_GUEST_MOUNDS="draugr-somebody-else"
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *'Revoked the Forge key'* ]]
    ! grep -F -- '-Mode key-rm' "$DR_MOCK_LOG" || return 1
}

# A prefix is not a match: a mound named "web" must not revoke "web-api".
@test "dr-rm: does not revoke a mound whose name merely starts the same" {
    forge_rm_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX-api"
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    ! grep -F -- '-Mode key-rm' "$DR_MOCK_LOG" || return 1
}

# If the Forge is off, warn without starting the VM. The mound is already
# gone.
@test "dr-rm: reports the remaining guest entry when the Forge is off" {
    forge_rm_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    printf 'vm=mock-vm\nvm_running=no\nfwd_vm=mock-vm\n' > "$DR_TMP/probe.txt"
    export DR_MOCK_PROBE="$DR_TMP/probe.txt"
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *'remains authorized'* ]]
    [[ "$output" == *"dr-forge key rm $SANDBOX"* ]]
    ! grep -F -- '-Mode start' "$DR_MOCK_LOG" || return 1
    ! grep -F -- '-Mode key-rm' "$DR_MOCK_LOG" || return 1
}

# A project with no forge pays nothing and says nothing.
@test "dr-rm: skips the Windows query for a project without Forge" {
    dr_mound_answers
    : > "$DR_MOCK_LOG"
    DR_MOCK_STATE=running run dr-rm --yes
    [ "$status" -eq 0 ]
    [[ "$output" != *'Forge key'* ]]
    ! grep -q 'guest.ps1' "$DR_MOCK_LOG" || return 1
}

# --- Restore a Forge key after a rebuild ---
#
# The new home lacks ~/.ssh/draugr_forge. The guest can still list the old
# public key. Set DR_MOCK_MOUND to the test home for the probe.
forge_key_project() {
    export DRAUGR_FORGE=mock-vm DR_MOCK_MOUND="$HOME"
    # Use a UNC path so Windows can find lib/forge/guest.ps1 even when the
    # repository is outside /mnt.
    export WSL_DISTRO_NAME=Test
    DRAUGR_WIN_REACH=$(dr_pinned_port _DR_FORGE_SSH_PORT)
    export DRAUGR_WIN_REACH
    mkdir -p "$HOME/.ssh"
    printf 'Host unrelated\n    HostName example.test\n' > "$HOME/.ssh/config"
}

@test "dr-up: re-adds the Forge key when this mound was rebuilt" {
    forge_key_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *'rebuilt'* ]]
    [ -s "$HOME/.ssh/draugr_forge" ]
    grep -F -- "-Mode key-add -Vm mock-vm -KeyComment $SANDBOX" "$DR_MOCK_LOG"
}

@test "dr-up: never authorizes a mound the guest does not list" {
    forge_key_project
    export DR_MOCK_GUEST_MOUNDS=
    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    [[ "$output" == *'no Forge key'* ]]
    [[ "$output" == *'dr-forge key add'* ]]
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
}

@test "dr-up: reports a stopped Forge and leaves it off" {
    forge_key_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    # dr_forge_far_end_running reads these two facts.
    printf 'vm=mock-vm\nvm_running=no\nfwd_vm=mock-vm\n' > "$DR_TMP/probe.txt"
    export DR_MOCK_PROBE="$DR_TMP/probe.txt"

    DR_MOCK_STATE=running run dr-up
    # A mound start must not boot a 48 GB guest, and it must not fail either.
    [ "$status" -eq 0 ]
    [[ "$output" == *'could not reach the forge'* ]]
    [[ "$output" == *'dr-forge up'* ]]
    ! grep -F -- '-Mode start' "$DR_MOCK_LOG" || return 1
    ! grep -F -- '-Mode key-add' "$DR_MOCK_LOG" || return 1
}

@test "dr-up: skips the Windows query if the mound has its Forge key" {
    forge_key_project
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    printf 'private\n' > "$HOME/.ssh/draugr_forge"
    printf 'ssh-ed25519 AAAATEST mound\n' > "$HOME/.ssh/draugr_forge.pub"
    : > "$DR_MOCK_LOG"

    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    # The healthy path costs one sbx exec and no call to the guest.
    ! grep -q 'guest.ps1' "$DR_MOCK_LOG" || return 1
    [[ "$output" != *'rebuilt'* ]]
}

@test "dr-up: skips the key probe if the project lacks a route to the Forge SSH port" {
    forge_key_project
    export DRAUGR_WIN_REACH=
    export DR_MOCK_GUEST_MOUNDS="$SANDBOX"
    : > "$DR_MOCK_LOG"

    DR_MOCK_STATE=running run dr-up
    [ "$status" -eq 0 ]
    ! grep -q 'guest.ps1' "$DR_MOCK_LOG" || return 1
    [[ "$output" != *'Forge key'* ]]
}

# Sign-in transfers during dr-up --recreate
#
# A rebuild replaces the home directory. DR_MOCK_MOUND lets the mock read
# sign-in files from a test directory and write them back.

# Put an antigravity sign-in in the fixture home and select that agent.
cred_fixture() {
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    mkdir -p "$DR_MOCK_MOUND" "$HOME/.gemini/antigravity-cli"
    printf 'token-bytes' > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token-unified"
    : > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token-unified-session"
    export DRAUGR_AGENT=antigravity

    # dr-up needs a kit under /mnt/<drive> so sbx.exe can read it. CI can
    # use a Linux checkout or a copy under /tmp. Put the kit beside the test
    # repository under /mnt/c/Temp.
    # Use $REPO to find the parent. dr_make_win_repo exports DR_WIN_TMP
    # inside a command substitution, so the test cannot read it. dr-up also
    # resets DRAUGR_SHARE from the installation root.
    local kit; kit="$(dirname "$REPO")/antigravity-kit"
    cp -r "$DR_ROOT/share/antigravity-kit" "$kit"
    export DR_ANTIGRAVITY_KIT="$kit"
}

@test "dr-up: --recreate carries the agent sign-in and says so" {
    cred_fixture
    dr_mound_answers
    DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]

    # Require both messages to catch a failed restore.
    [[ "$output" == *"carrying the antigravity sign-in"* ]]
    [[ "$output" == *"restored the antigravity sign-in"* ]]
}

@test "dr-up: DRAUGR_CRED_CARRY=off leaves the sign-in behind" {
    cred_fixture
    dr_mound_answers
    DRAUGR_CRED_CARRY=off DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]

    # With off, skip the transfer and its progress messages.
    [[ "$output" != *"carrying the antigravity sign-in"* ]]
    [[ "$output" != *"restored the antigravity sign-in"* ]]
}

# Earlier versions treated no, false and 0 as on and copied the session.
@test "dr-up: --recreate rejects an invalid DRAUGR_CRED_CARRY value" {
    cred_fixture
    dr_mound_answers
    DRAUGR_CRED_CARRY=no DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_CRED_CARRY"* ]]
    [[ "$output" == *"Use on or off"* ]]

    # Reject the value before reading the sign-in.
    [[ "$output" != *"carrying the antigravity sign-in"* ]]
}

@test "dr-up: DRAUGR_CRED_CARRY=on carries the sign-in" {
    # Make sure that dr-up still accepts the default value explicitly.
    cred_fixture
    dr_mound_answers
    DRAUGR_CRED_CARRY=on DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    [[ "$output" == *"carrying the antigravity sign-in"* ]]
}

# Sign-in archives from the old mound
#
# Treat the old mound as untrusted. Send each test archive directly to
# dr_cred_carry_write.

AGY_TOKEN=.gemini/antigravity-cli/antigravity-oauth-token-unified
AGY_MARK=.gemini/antigravity-cli/antigravity-oauth-token-unified-session

# Build a base64 archive from the staging directory. tar -T reads one path
# per line from standard input.
cred_blob() {
    local from=$1; shift
    ( cd "$from" && printf '%s\n' "$@" | tar -cf - -T - | base64 -w0 )
}

# A clean home with the adapter loaded, ready to receive an archive.
cred_receiver() {
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    mkdir -p "$DR_MOCK_MOUND"
    export DRAUGR_AGENT=antigravity
    dr_load_common
    dr_agent_load
    rm -rf "${HOME:?}/.gemini"
    CRED_SRC="$DR_TMP/cred-src"
    rm -rf "$CRED_SRC"
    mkdir -p "$CRED_SRC/.gemini/antigravity-cli"
}

@test "sign-in transfer: restores a valid archive with private permissions" {
    cred_receiver
    printf 'token-bytes' > "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"

    cred_blob "$CRED_SRC" "$AGY_TOKEN" "$AGY_MARK" | dr_cred_carry_write
    [ -f "$HOME/$AGY_TOKEN" ]
    [ -e "$HOME/$AGY_MARK" ]
    [ "$(cat "$HOME/$AGY_TOKEN")" = token-bytes ]
    # Without the empty marker, agy reports "not signed in". Preserve the
    # empty file.
    [ ! -s "$HOME/$AGY_MARK" ]
}

# The sender copies only existing files. Accept a token without its marker
# even though agy needs both for sign-in.
@test "sign-in transfer: accepts a token without the marker" {
    cred_receiver
    printf 'token-bytes' > "$CRED_SRC/$AGY_TOKEN"

    cred_blob "$CRED_SRC" "$AGY_TOKEN" | dr_cred_carry_write
    [ -f "$HOME/$AGY_TOKEN" ]
    [ ! -e "$HOME/$AGY_MARK" ]
}

@test "sign-in transfer: rejects the entire archive if it contains an extra file" {
    cred_receiver
    printf 'token-bytes' > "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"
    printf 'pwned\n' > "$CRED_SRC/.bashrc"

    run dr_cred_carry_write <<< "$(cred_blob "$CRED_SRC" \
        "$AGY_TOKEN" "$AGY_MARK" .bashrc)"
    [ "$status" -ne 0 ]
    # Reject the entire archive. Even the expected files must stay out of
    # the new mound.
    [ ! -e "$HOME/.bashrc" ]
    [ ! -e "$HOME/$AGY_TOKEN" ]
}

@test "sign-in transfer: rejects a path above the home directory" {
    cred_receiver
    printf 'pwned\n' > "$CRED_SRC/.bashrc"

    run dr_cred_carry_write <<< "$( cd "$CRED_SRC" &&
        tar -cf - --transform 's|^\.bashrc|../evil|' .bashrc 2>/dev/null |
        base64 -w0 )"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_TMP/evil" ]
    [ ! -e "$HOME/../evil" ]
}

@test "sign-in transfer: rejects an absolute path" {
    cred_receiver
    printf 'pwned\n' > "$CRED_SRC/.bashrc"

    run dr_cred_carry_write <<< "$( cd "$CRED_SRC" &&
        tar -cf - --transform "s|^\\.bashrc|$DR_TMP/evil|" .bashrc 2>/dev/null |
        base64 -w0 )"
    [ "$status" -ne 0 ]
    [ ! -e "$DR_TMP/evil" ]
}

# Include the other expected file so only the link can cause the rejection.
@test "sign-in transfer: rejects a link with an expected name" {
    cred_receiver
    ln -s /etc/passwd "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"

    run dr_cred_carry_write <<< "$(cred_blob "$CRED_SRC" "$AGY_TOKEN" "$AGY_MARK")"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/$AGY_TOKEN" ]
}

@test "sign-in transfer: rejects a directory with an expected name" {
    cred_receiver
    mkdir -p "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"

    run dr_cred_carry_write <<< "$(cred_blob "$CRED_SRC" "$AGY_TOKEN" "$AGY_MARK")"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/$AGY_TOKEN" ]
}

@test "sign-in transfer: Draugr sets file permissions" {
    cred_receiver
    printf 'token-bytes' > "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"
    chmod 666 "$CRED_SRC/$AGY_TOKEN"

    cred_blob "$CRED_SRC" "$AGY_TOKEN" "$AGY_MARK" | dr_cred_carry_write
    [ -f "$HOME/$AGY_TOKEN" ]
    # The archive specifies 666. Writing a new file under umask 077 must
    # restrict access to its owner.
    [ "$(stat -c %a "$HOME/$AGY_TOKEN")" = 600 ]
}

@test "sign-in transfer: rejects an archive over the size limit" {
    cred_receiver
    head -c 2000000 /dev/zero > "$CRED_SRC/$AGY_TOKEN"
    : > "$CRED_SRC/$AGY_MARK"

    run dr_cred_carry_write <<< "$(cred_blob "$CRED_SRC" "$AGY_TOKEN" "$AGY_MARK")"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/$AGY_TOKEN" ]
}

@test "sign-in transfer: rejects empty or invalid data" {
    cred_receiver

    run dr_cred_carry_write <<< ""
    [ "$status" -ne 0 ]
    run dr_cred_carry_write <<< "not base64 at all!!!"
    [ "$status" -ne 0 ]
    [ ! -e "$HOME/.gemini" ]
}

# Reject an oversized archive before forwarding it to the new mound.
@test "sign-in transfer: the host rejects an oversized archive" {
    cred_receiver
    DR_MOCK_STATE=running

    # Make the mock return more base64 data than the size limit allows. The
    # reader must discard it.
    dr_agent_cred_files() { printf '%s\n' "$AGY_TOKEN"; }
    dr_mound_sh() { head -c 3000000 /dev/zero | base64 -w0; }

    run dr_cred_carry_read
    [ "$status" -ne 0 ]
    [[ "$output" == *"sign-in archive exceeds the"* ]]
}

@test "dr-up: --recreate says nothing about a sign-in it cannot carry" {
    # sbx supplies the Claude Code credential at creation. dr-up must not
    # claim that it copied the sign-in.
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    mkdir -p "$DR_MOCK_MOUND"
    export DRAUGR_AGENT=claude
    dr_mound_answers
    DR_MOCK_STATE=running run dr-up --yes --recreate
    [ "$status" -eq 0 ]
    [[ "$output" != *"sign-in"* ]]
}

# --- removing by name, from the security review through 502285e --------------

@test "dr-rm: a configured mound name still gets the project's checks" {
    # dr-rm compared an explicit name against the two names it DERIVES from
    # the directory. A project that chooses its own name matched neither, so
    # every check that needs the project was skipped for the one project
    # that should have had them. Here an unsaved deny rule must stop the
    # removal; before the fix it went through.
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    export DRAUGR_SANDBOX=draugr-chosen
    dr_fake_mound "$repo" draugr-chosen >/dev/null
    # The mock tags a rule with DR_MOCK_NAME, and the query filters on
    # the sandbox it is asking about, so the two have to agree.
    export DR_MOCK_NAMES="draugr-chosen" DR_MOCK_NAME=draugr-chosen DR_MOCK_STATE=running
    export DR_MOCK_ADHOC_DENY="telemetry.bad.example"
    run dr-rm draugr-chosen -y
    [ "$status" -ne 0 ]
    [[ "$output" == *"telemetry.bad.example"* ]]
    [ -z "$(calls rm)" ]
}

@test "dr-rm: says which checks cannot run for a name from elsewhere" {
    local repo
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    export DR_MOCK_NAMES="draugr-somewhere-else" DR_MOCK_STATE=running
    run dr-rm draugr-somewhere-else -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"three checks cannot run"* ]]
    [[ "$output" == *"has not fetched"* ]]
}
