#!/usr/bin/env bats
# Tests for dr-sync, dr-log, dr-diff, dr-merge, and the dr-rm checks.
#
# dr_fake_mound uses Git's url.<base>.insteadOf to send
# ssh://<name>.sbx/<path> to a local clone. Git still fetches the refs and
# counts the commits as it does with a running mound.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    SANDBOX="draugr-$(basename "$REPO")"
    export DR_MOCK_NAME="$SANDBOX" DR_MOCK_STATE=running
    MOUND=$(dr_fake_mound "$REPO" "$SANDBOX")
}

teardown() { dr_test_teardown; }

# --- dr-sync -----------------------------------------------------------------

@test "dr-sync: creates the draugr remote pointing at ssh://" {
    run dr-sync
    [ "$status" -eq 0 ]
    # git remote get-url rewrites the URL to the local clone. Read
    # the configuration to see the URL Draugr stored.
    run git config remote.draugr.url
    [[ "$output" == "ssh://$SANDBOX.sbx/"* ]]
}

@test "dr-sync: reports when there are no new commits" {
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing new in the mound"* ]]
}

@test "dr-sync: names the tracked branch when the agent has work on another branch" {
    # The count applies to the tracked branch. A different branch can
    # hold new commits even when that count is zero.
    git -C "$MOUND" checkout -q -b feature
    dr_mound_commit "$MOUND" "agent work on its own branch"
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing new on draugr/main"* ]]
    [[ "$output" != *"nothing new in the mound"* ]]
    # Make sure that the report also lists the other branch.
    [[ "$output" == *"outside the tracked branch"* ]]
}

@test "dr-sync: fetches the agent's commits and counts them" {
    dr_mound_commit "$MOUND" "first agent commit"
    dr_mound_commit "$MOUND" "second agent commit"
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"2 new commit(s)"* ]]
    [[ "$output" == *"second agent commit"* ]]
}

@test "dr-sync: leaves the host branch in place" {
    before=$(git rev-parse HEAD)
    dr_mound_commit "$MOUND"
    run dr-sync
    [ "$status" -eq 0 ]
    [ "$(git rev-parse HEAD)" = "$before" ]
}

@test "dr-sync: notices commits the mound does not have" {
    printf 'host work\n' > host.txt
    git add -A && git commit -qm "host commit"
    run dr-sync
    [[ "$output" == *"dr-send"* ]]
}

@test "dr-sync: --no-fetch reports without contacting anything" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1          # get a tracking ref in place
    dr_mound_commit "$MOUND" "later, unfetched"
    run dr-sync --no-fetch
    [ "$status" -eq 0 ]
    # The local refs record the first commit. A second commit needs a fetch.
    [[ "$output" != *"later, unfetched"* ]]
}

@test "dr-sync: reports a missing mound before calling Git" {
    DR_MOCK_STATE=absent run dr-sync
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not exist"* ]]
    [[ "$output" == *"dr-up"* ]]
}

@test "dr-sync: --check-only is 0 when the mound has nothing new" {
    run dr-sync --check-only
    [ "$status" -eq 0 ]
}

@test "dr-sync: --check-only is 1 when there are unfetched commits" {
    dr_mound_commit "$MOUND"
    run dr-sync --check-only
    [ "$status" -eq 1 ]
}

@test "dr-sync: --check-only is 0 again once they are fetched" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    run dr-sync --check-only
    [ "$status" -eq 0 ]
}

@test "dr-sync: --check-only is 2 when the mound cannot be reached" {
    # Point the URL rewrite at a missing repository to make the fetch fail.
    git config --unset-all "url.$MOUND.insteadOf"
    git config "url.$DR_TMP/does-not-exist.insteadOf" "ssh://$SANDBOX.sbx${REPO#/mnt}"
    run dr-sync --check-only
    [ "$status" -eq 2 ]
}

# --- dr-log and dr-diff ------------------------------------------------------

@test "dr-log: shows only what the agent added" {
    dr_mound_commit "$MOUND" "agent did a thing"
    dr-sync >/dev/null 2>&1
    run dr-log --oneline
    [ "$status" -eq 0 ]
    [[ "$output" == *"agent did a thing"* ]]
    [[ "$output" != *"first"* ]]
}

@test "dr-diff: shows the agent's changes" {
    dr_mound_commit "$MOUND" "agent edit"
    dr-sync >/dev/null 2>&1
    run dr-diff
    [ "$status" -eq 0 ]
    [[ "$output" == *"agent.txt"* ]]
    [[ "$output" == *"+agent edit"* ]]
}

@test "dr-diff: leaves host-only changes out of the three-dot diff" {
    dr_mound_commit "$MOUND" "agent edit"
    printf 'mine\n' > host-only.txt
    git add -A && git commit -qm "host commit"
    dr-sync >/dev/null 2>&1
    run dr-diff
    # The diff shows the agent's file and leaves out the host-only file.
    [[ "$output" == *"agent.txt"* ]]
    [[ "$output" != *"host-only.txt"* ]]
}

@test "dr-log: says what to do when nothing has been fetched yet" {
    run dr-log
    [ "$status" -ne 0 ]
    [[ "$output" == *"dr-sync"* ]]
}

# --- dr-merge ----------------------------------------------------------------

@test "dr-merge: accepts the agent's work onto your branch" {
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
    [ -f "$REPO/agent.txt" ]
}

@test "dr-merge: reports why a dirty tree blocks the merge" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    printf 'wip\n' > wip.txt
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"uncommitted changes"* ]]
}

@test "dr-merge: succeeds when there is nothing to merge" {
    dr-sync >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to merge"* ]]
}

@test "dr-merge: --pick takes one commit" {
    # --grep matches substrings. Use words that do not match both subjects.
    dr_mound_commit "$MOUND" "keepthis"
    dr_mound_commit "$MOUND" "discardthis"
    dr-sync >/dev/null 2>&1
    sha=$(git log --format=%H --grep=keepthis draugr/main | head -1)
    run dr-merge --pick "$sha"
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"keepthis"* ]]
    run git log --oneline
    [[ "$output" != *"discardthis"* ]]
}

# GIT_MERGE_AUTOEDIT=1 asks Git to open an editor even in Bats, which
# runs without a terminal. In Git 2.43.0, a plain merge returned 0 and
# a merge with that setting and GIT_EDITOR=false returned 1.
#
# Add a separate commit to each branch. The resulting merge writes a
# commit with a message, so Git can ask an editor to change it.
@test "dr-merge: writes a merge commit without opening an editor" {
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    printf 'mine\n' > mine.txt
    git add -A && git commit -qm "host commit"
    export GIT_MERGE_AUTOEDIT=1 GIT_EDITOR=false
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"merged"* ]]
    # HEAD^2 resolves only when the merge commit has a second parent.
    run git rev-parse --verify HEAD^2
    [ "$status" -eq 0 ]
}

@test "dr-merge: opens an editor with --edit" {
    # Use an editor that fails. The merge must fail if Git calls it.
    # A later --no-edit would override --edit and let the merge succeed.
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    printf 'mine\n' > mine.txt
    git add -A && git commit -qm "host commit"
    export GIT_MERGE_AUTOEDIT=1 GIT_EDITOR=false
    run dr-merge --edit
    [ "$status" -ne 0 ]
    [[ "$output" == *"merge failed"* ]]
}

# --- dr-merge's automatic fetch ----------------------------------------------

@test "dr-merge: fetches the mound's commits without a manual dr-sync" {
    # No tracking ref exists yet. The fetch has to run before dr-merge
    # looks for one, or the merge stops on a missing ref.
    dr_mound_commit "$MOUND" "agent work"
    run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
}

@test "dr-merge: --no-sync merges only what the host has already fetched" {
    dr_mound_commit "$MOUND" "first agent commit"
    dr-sync >/dev/null 2>&1
    dr_mound_commit "$MOUND" "later, unfetched"
    run dr-merge --no-sync
    [ "$status" -eq 0 ]
    run git log --oneline
    [[ "$output" == *"first agent commit"* ]]
    [[ "$output" != *"later, unfetched"* ]]
}

@test "dr-merge: DRAUGR_AUTO_SYNC=false leaves the fetch to you" {
    dr_mound_commit "$MOUND" "first agent commit"
    dr-sync >/dev/null 2>&1
    dr_mound_commit "$MOUND" "later, unfetched"
    DRAUGR_AUTO_SYNC=false run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline
    [[ "$output" == *"first agent commit"* ]]
    [[ "$output" != *"later, unfetched"* ]]
}

@test "dr-merge: merges fetched commits after the mound is removed" {
    # The automatic fetch needs a mound. Without one dr-merge skips the
    # fetch, and the commits already on the host still merge.
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    DR_MOCK_STATE=absent run dr-merge
    [ "$status" -eq 0 ]
    # Skipped, not attempted and failed: a fetch that ran would warn.
    [[ "$output" != *"Retry with dr-sync"* ]]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
}

@test "dr-merge: a failed fetch does not stop the merge" {
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    # Point the URL rewrite at a missing repository to make the fetch fail.
    git config --unset-all "url.$MOUND.insteadOf"
    git config "url.$DR_TMP/does-not-exist.insteadOf" "ssh://$SANDBOX.sbx${REPO#/mnt}"
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"Retry with dr-sync"* ]]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
}

@test "dr-merge: reports the mound again after the merge" {
    # The fetch after the merge is not quiet. Its report is what tells
    # you the host view is current.
    dr_mound_commit "$MOUND" "agent work"
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing new"* ]]
}

@test "dr-merge: --pick reports the mound again after taking the commit" {
    # The cherry-pick puts a commit on the host that the mound does not
    # have. Only a fetch after the pick can see that, so the send line
    # is what distinguishes it from the quiet fetch before the pick.
    dr_mound_commit "$MOUND" "keepthis"
    dr_mound_commit "$MOUND" "discardthis"
    dr-sync >/dev/null 2>&1
    sha=$(git log --format=%H --grep=keepthis draugr/main | head -1)
    run dr-merge --pick "$sha"
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-send"* ]]
}

# --- dr-rm's safety check ----------------------------------------------------

@test "dr-rm: refuses while the mound holds unfetched commits" {
    dr_mound_commit "$MOUND"
    run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"has unfetched commits"* ]]
    [[ "$output" == *"dr-sync"* ]]
}

# Older versions derived draugr-MyApp. New versions use draugr-myapp.
# If the user names the older mound, still look for unfetched work.
@test "dr-rm: checks for unfetched work in an older mound for this repository" {
    local repo mound
    repo=$(dr_make_win_repo MyApp) || skip "no writable path under /mnt/<drive>"
    cd "$repo" || return 1
    export DR_MOCK_NAME=draugr-MyApp DR_MOCK_STATE=running
    mound=$(dr_fake_mound "$repo" draugr-MyApp)
    dr_mound_commit "$mound"
    run dr-rm draugr-MyApp --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"has unfetched commits"* ]]
}

# An unrelated mound has no branch that this checkout can compare.
@test "dr-rm: removes an unrelated mound without checking its commits" {
    export DR_MOCK_NAME=someone-else DR_MOCK_STATE=running
    run dr-rm someone-else --yes
    [ "$status" -eq 0 ]
    # Without a repository to compare, omit the connection check too.
    [[ "$output" != *"Could not connect"* ]]
}

@test "dr-rm: removes the mound despite unfetched commits with --force" {
    dr_mound_commit "$MOUND"
    run dr-rm --force
    [ "$status" -eq 0 ]
}

@test "dr-rm: proceeds once the commits are safely on the host" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    run dr-rm --yes
    [ "$status" -eq 0 ]
}

# --- Removal when the mound cannot answer ------------------------------------
#
# Status 2 from --check-only means the command could not count the work.
# dr-rm and dr-up --recreate stop because that work could be lost.
# --force lets the user proceed without the count.
#
# Point the Git URL rewrite at a path with no repository to cause a
# connection failure through the normal fetch path.
break_mound_url() {
    git config --unset-all "url.$MOUND.insteadOf"
    git config "url.$DR_TMP/does-not-exist.insteadOf" "ssh://$SANDBOX.sbx${REPO#/mnt}"
}

@test "dr-rm: stops removal when the mound cannot answer" {
    break_mound_url
    run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not connect"* ]]
    # The error must explain how to remove the mound if the user accepts the risk.
    [[ "$output" == *"--force"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
}

@test "dr-rm --force: removes a mound that cannot answer" {
    break_mound_url
    run dr-rm --force
    [ "$status" -eq 0 ]
    grep -q '^rm ' "$DR_MOCK_LOG"
}

@test "dr-up --recreate: stops recreation when the mound cannot answer" {
    break_mound_url
    run dr-up --recreate --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not connect"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
    [ -z "$(grep '^create ' "$DR_MOCK_LOG" || true)" ]
}

# --- the whole loop ----------------------------------------------------------

@test "the README's daily loop, end to end" {
    # dr-go needs a terminal. Make the agent's commit in the stand-in
    # mound, then run each remaining command normally.
    dr_mound_commit "$MOUND" "the agent's contribution"

    dr-sync  >/dev/null 2>&1
    dr-log   >/dev/null 2>&1
    dr-diff  >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]

    # Check that the host branch has the original commit hash and author.
    run git log -1 --format='%an %s'
    [[ "$output" == "Agent the agent's contribution" ]]
}

# --- Branches outside the tracked branch -------------------------------------
#
# The +refs/heads/* refspec always fetched all branches. Reports originally
# counted only draugr/$DRAUGR_BRANCH, so they missed work on other branches.
# --check-only also missed those commits before dr-rm removed the mound.

# Give the agent a separate branch to work on.
mound_branch_commit() {
    git -C "$MOUND" checkout -q -b "$1" 2>/dev/null || git -C "$MOUND" checkout -q "$1"
    dr_mound_commit "$MOUND" "${2:-work on $1}"
}

@test "dr-sync: reports the tracked branch once" {
    # Report the tracked branch once in the ahead count.
    dr_mound_commit "$MOUND" "on the tracked branch"
    run dr-sync
    [[ "$output" == *"1 new commit(s)"* ]]
    [[ "$output" != *"not tracking"* ]]
    [[ "$output" != *"NOT tracking"* ]]
}

@test "dr-sync: omits the other-branches note when only the tracked branch has work" {
    # Show the other-branches note only if it has a branch to list.
    dr_mound_commit "$MOUND" "ordinary work"
    run dr-sync
    [[ "$output" != *"tracking"* ]]
}

@test "dr-sync: names a branch you are not tracking" {
    mound_branch_commit sbx-kit-lua-deps
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"sbx-kit-lua-deps"* ]]
    [[ "$output" == *"outside the tracked branch"* ]]
}

@test "dr-sync: suggests a working command to review the branch" {
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]

    # Run the suggested command. The DRAUGR_BRANCH assignment overrides
    # the value for that command, so the hint needs no new flag.
    DRAUGR_BRANCH=feature-x run dr-log
    [ "$status" -eq 0 ]
    [[ "$output" == *"work on feature-x"* ]]
}

@test "dr-sync: says the commits are already on your disk" {
    # Tell the user where the fetched commits are.
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"already fetched"* ]]
}

# --- The remote's HEAD ref ---------------------------------------------------
#
# Since Git 2.49, git fetch creates refs/remotes/<remote>/HEAD by default
# (remote.<name>.followRemoteHEAD=create). Git can shorten that ref to
# "draugr", so a filter for "draugr/HEAD" missed it. Create the ref directly
# so the test covers the same case on Git 2.43 and 2.49.

# The remote's HEAD points to the branch that the mound last checked out.
mound_head_ref() {
    git symbolic-ref refs/remotes/draugr/HEAD "refs/remotes/draugr/${1:-main}"
}

@test "dr-sync: skips the remote HEAD in the branch list" {
    dr_mound_commit "$MOUND" "on the tracked branch"
    dr-sync >/dev/null 2>&1
    mound_head_ref
    run dr-sync
    [[ "$output" == *"1 new commit(s)"* ]]
    [[ "$output" != *"tracking"* ]]
}

@test "dr-sync: names the work branch in the hint even if remote HEAD sorts first" {
    # refs/remotes/draugr/HEAD sorts first. The hint must still name the
    # branch with work to review.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    mound_head_ref feature-x
    run dr-sync
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]
}

@test "dr-status: skips the remote HEAD in status" {
    # dr-status uses the same helper and must also skip the symbolic ref.
    dr_mound_commit "$MOUND" "on the tracked branch"
    dr-sync >/dev/null 2>&1
    mound_head_ref
    run dr-status
    [[ "$output" != *"untracked"* ]]
}

@test "dr-sync: warns about another branch when the tracked branch has no new commits" {
    # When the tracked branch has no new commits, show work on other
    # branches as a warning. The warning uses "do NOT track" and the
    # regular note uses "do not track". The first line must name only
    # the branch that it counts.
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"nothing new on draugr/main"* ]]
    [[ "$output" != *"nothing new in the mound"* ]]
    [[ "$output" == *"outside the tracked branch"* ]]
}

# --- Removal checks for work on every branch --------------------------------

@test "dr-sync --check-only: 1 when work exists only on another branch" {
    # Keep both new commits on a different branch to exercise the old gap.
    mound_branch_commit feature-x
    run dr-sync --check-only
    [ "$status" -eq 1 ]
}

@test "dr-sync --check-only: 0 again once that branch is fetched" {
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    run dr-sync --check-only
    [ "$status" -eq 0 ]
}

@test "dr-rm: stops removal if another branch has unfetched commits" {
    mound_branch_commit feature-x
    run dr-rm
    [ "$status" -ne 0 ]
}

@test "dr-rm: proceeds once that branch has been fetched" {
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    run dr-rm --yes
    [ "$status" -eq 0 ]
}

# --- reporting without a mound ------------------------------------------------

@test "dr-sync --no-fetch: works after the mound is gone" {
    # The user can still check fetched work after dr-rm removes the mound.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    DR_MOCK_STATE=absent run dr-sync --no-fetch
    [ "$status" -eq 0 ]
    [[ "$output" == *"feature-x"* ]]
}

@test "dr-sync: stops a fetch when the mound is gone" {
    # A fetch needs a running mound, even when the report can run without it.
    DR_MOCK_STATE=absent run dr-sync
    [ "$status" -ne 0 ]
    [[ "$output" == *"--no-fetch"* ]]
}

@test "dr-status: shows a branch you are not tracking" {
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"untracked"* ]]
    [[ "$output" == *"feature-x"* ]]
}

@test "dr-status: uses just the branch name in the suggested command" {
    # Split the <ref> <count> line so the suggested DRAUGR_BRANCH
    # command contains the branch name alone.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]
}

# --- Sent commits that still need a merge ------------------------------------
#
# dr-send puts host commits at refs/remotes/host/<branch> in the mound.
# The mound's checked-out branch stays where it is. dr-sync copies the
# host/* ref into refs/draugr/sent/* so it can report that the commits
# arrived even if the mound still needs to merge them.

# Reproduce dr-send by updating refs/remotes/host/ in the local clone.
# Leave the mound's own main branch in place.
deliver() { git -C "$MOUND" fetch -q "$REPO" "main:refs/remotes/host/main"; }

host_commit() {
    printf '%s\n' "${1:-host work}" >> "$REPO/README.md"
    git -C "$REPO" commit -aqm "${1:-host commit}"
}

@test "dr-sync: says send when the mound has never seen them" {
    host_commit
    run dr-sync
    [[ "$output" == *"Run dr-send to send them"* ]]
    [[ "$output" != *"not merged"* ]]
}

@test "dr-sync: suggests a merge after delivery" {
    host_commit
    deliver
    run dr-sync
    [[ "$output" == *"not merged"* ]]
    [[ "$output" == *"dr-send --merge"* ]]
    [[ "$output" != *"Run dr-send to send them"* ]]
}

@test "dr-sync: mirrors the mound's host ref so the host can see it" {
    host_commit
    deliver
    run dr-sync
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" = "$(git -C "$REPO" rev-parse HEAD)" ]
}

@test "dr-sync: reports a new commit as unsent after a delivery" {
    # A later commit falls outside the delivery that the marker records.
    host_commit first
    deliver
    host_commit second
    run dr-sync
    [[ "$output" == *"Run dr-send to send them"* ]]
    [[ "$output" != *"not merged"* ]]
}

# --- Delivery records and the checked-out branch ----------------------------
#
# The sbx exec mock maps absolute paths into a test directory and runs
# the Git commands there. Create the agent clone before the host commit
# so there is work to send. Copy the source afterward to represent the
# host view at /run/sandbox/source.
fake_mound_clone() {
    local on=$1 clone
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    clone="$DR_MOCK_MOUND${REPO#/mnt}"
    mkdir -p "$(dirname "$clone")" "$DR_MOCK_MOUND/run/sandbox"
    git clone -q "$REPO" "$clone"
    git -C "$clone" config user.email agent@example.com
    git -C "$clone" config user.name Agent
    if [ "$on" != main ]; then
        git -C "$clone" checkout -q -b "$on"
        printf 'agent work\n' >> "$clone/README.md"
        git -C "$clone" commit -aqm "agent commit on $on"
    fi
    printf '%s' "$clone"
}
fake_mound_source() {
    git clone -q "$REPO" "$DR_MOCK_MOUND/run/sandbox/source"
}

@test "dr-send: records delivery without a later dr-sync" {
    # A sync before a send cannot record that delivery. dr-send must
    # write its own record so dr-status can report it immediately.
    #
    # --no-sync here, and in the delivery tests below, because this file
    # has two unconnected fakes: the git remote is $MOUND, while dr-send
    # does its mound-side work under $DR_MOCK_MOUND. The automatic fetch
    # reads $MOUND, which never receives refs/remotes/host/<branch>, so
    # its prune removes the very record these tests are about. One mound
    # is both halves in production, which the next test covers.
    host_commit
    dr-sync >/dev/null 2>&1
    run dr-send --no-sync
    [ "$status" -eq 0 ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" = "$(git -C "$REPO" rev-parse HEAD)" ]
}

# The automatic fetch mirrors refs/remotes/host/* from the mound onto
# refs/draugr/sent/*. Where the mound holds that ref, the fetch has to
# leave the record dr-send wrote. deliver() puts the ref in $MOUND, which
# is the repository the fetch actually reads.
@test "dr-send: the automatic fetch keeps the delivery record" {
    host_commit
    dr-sync >/dev/null 2>&1
    deliver
    run dr-send
    [ "$status" -eq 0 ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" = "$(git -C "$REPO" rev-parse HEAD)" ]
}

@test "dr-send: lets dr-status report the delivery" {
    host_commit
    dr-sync >/dev/null 2>&1
    dr-send --no-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"Use dr-send."* ]]
}

@test "dr-send --merge: reports a different checked-out branch and stops before merging" {
    fake_mound_clone simple-english >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"The mound has simple-english checked out. Draugr skipped the fast-forward of main."* ]]
    # Also make sure that the mound's checked-out commit stays in place.
    [[ "$(cat "$DR_MOCK_LOG")" != *"merge --ff-only"* ]]
}

@test "dr-send --merge: merges when the mound is on the branch being sent" {
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"The mound fast-forwarded main to the sent commit"* ]]
    [[ "$(cat "$DR_MOCK_LOG")" == *"merge --ff-only"* ]]
}



# --- Merge receipts ----------------------------------------------------------
#
# After dr-send --merge, refs/draugr/merged/<branch> on the host records
# the merge. The <remote>/<branch> ref still points to the old commit.
# dr-sync updates that ref and refreshes the counts.

@test "dr-send --merge: records the merge in the host repository" {
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge --no-sync
    [ "$status" -eq 0 ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" \
      = "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" ]
}

@test "dr-send --merge: fetches for you, and names dr-sync when it cannot" {
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    # Without a fetch of its own, dr-send still names the command.
    run dr-send --merge --no-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"Run dr-sync to refresh"* ]]

    # With the fetch, that line would name a command that already ran.
    rm -rf "$DR_MOCK_MOUND/run/sandbox/source"
    fake_mound_source
    run dr-send --merge
    [ "$status" -eq 0 ]
    [[ "$output" != *"Run dr-sync to refresh"* ]]
}

@test "dr-send --merge: names dr-sync when DRAUGR_AUTO_SYNC is false" {
    # The flag and the setting are separate conditions in dr-send.
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    DRAUGR_AUTO_SYNC=false run dr-send --merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"Run dr-sync to refresh"* ]]
}

@test "dr-send --merge: omits the receipt when the merge stops" {
    # The checked-out branch differs from the sent branch. dr-send
    # stops before merging, so there is no merge to record.
    fake_mound_clone simple-english >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -ne 0 ]
    run git -C "$REPO" rev-parse --verify --quiet refs/draugr/merged/main
    [ "$status" -ne 0 ]
}

@test "dr-status: suggests dr-sync after --merge" {
    # The branch count still reflects the last fetch. The receipt changes
    # the next command in the report.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge --no-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered and merged"* ]]
    [[ "$output" == *"dr-sync"* ]]
    [[ "$output" != *"dr-send --merge"* ]] || return 1
}

@test "dr-status: a commit made after the merge asks for dr-send again" {
    # Report a new unsent commit before the earlier merge.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge >/dev/null 2>&1
    host_commit second
    run dr-status
    [[ "$output" == *"Use dr-send."* ]]
    [[ "$output" != *"delivered and merged"* ]] || return 1
}

@test "dr-status: asks for a merge when a later delivery has no receipt" {
    # Compare the sent and merged refs for equality. An earlier merge
    # remains an ancestor of later deliveries, which still need a merge.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge --no-sync >/dev/null 2>&1
    host_commit second
    # The source snapshot predates that commit. Refresh it before sending.
    rm -rf "$DR_MOCK_MOUND/run/sandbox/source"
    fake_mound_source
    dr-send --no-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"delivered and merged"* ]] || return 1
}

@test "dr-send: records the delivered commit even if the host branch advances" {
    # A host branch can advance after the mound fetches it. The receipt
    # must describe the commit that the mound merged. Use a fixed source
    # snapshot so the host has a newer commit than the mound can see.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit first
    fake_mound_source
    delivered=$(git -C "$REPO" rev-parse HEAD)
    host_commit second
    dr-send --merge >/dev/null 2>&1

    # Check for the delivered commit even though the host tip is newer.
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" = "$delivered" ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" != "$delivered" ]
}

@test "dr-send: records the merged commit even if a second fetch advances the ref" {
    # A second fetch can advance host/<branch> inside the mound after the
    # first merge. The receipt must still name the commit in that merge.
    #
    # Use a post-merge hook to advance the ref after Git merges, but before
    # dr-send reads the result. Call fake_mound_clone in the current shell
    # to retain its DR_MOCK_MOUND export.
    local clone delivered
    fake_mound_clone main >/dev/null
    clone="$DR_MOCK_MOUND${REPO#/mnt}"
    dr-sync >/dev/null 2>&1
    host_commit first
    fake_mound_source
    delivered=$(git -C "$REPO" rev-parse HEAD)

    mkdir -p "$clone/.git/hooks"
    cat > "$clone/.git/hooks/post-merge" <<'HOOK'
#!/usr/bin/env bash
# Advance host/main without changing the index or the working tree.
sneaky=$(git commit-tree 'HEAD^{tree}' -p HEAD -m sneaky)
git update-ref refs/remotes/host/main "$sneaky"
HOOK
    chmod +x "$clone/.git/hooks/post-merge"

    dr-send --merge >/dev/null 2>&1

    # Check that the hook advanced host/main past the merge.
    [ "$(git -C "$clone" rev-parse refs/remotes/host/main)" != "$delivered" ]
    # The working tree still points to the delivered commit.
    [ "$(git -C "$clone" rev-parse HEAD)" = "$delivered" ]
    # The receipt must record that commit.
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" = "$delivered" ]
}

@test "dr-send: a mound that cannot answer records no receipt" {
    # The merge succeeded, but Draugr could not read back the result.
    # Warn the user and leave out the unverified receipt.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    DR_MOCK_FAIL_AT=rev-parse run dr-send --merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"Could not read the merged commit in the mound"* ]]
    [[ "$output" == *"Git merged the branch"* ]]
    run git -C "$REPO" rev-parse --verify --quiet refs/draugr/merged/main
    [ "$status" -ne 0 ]
}

@test "dr-status: reports a newer delivery as unmerged after an older merge" {
    # dr_send_state compares both refs for equality. An older merge
    # leaves the current delivery unmerged.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit first
    fake_mound_source
    host_commit second
    dr-send --merge --no-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"delivered and merged"* ]] || return 1
}

@test "dr-sync: suggests a sync after the mound merges a delivery" {
    # dr-sync uses the same next-step function as dr-status.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge >/dev/null 2>&1
    # dr-send merges in a different fixture tree from the one dr-sync
    # fetches. Copy the delivered ref into the fetch fixture too. Without
    # that ref, the wildcard fetch prunes refs/draugr/sent/main and
    # dr-sync asks for a new delivery.
    deliver
    run dr-sync
    [[ "$output" == *"merged your 1 commit(s)"* ]]
    [[ "$output" != *"dr-send --merge"* ]] || return 1
    [[ "$output" != *"Run dr-send to send them"* ]] || return 1
}
# --- A ref that the clone cannot read ----------------------------------------
#
# git fetch reads each ref before copying commits. An empty ref file in
# the clone can stop a send when the mound and source mount are reachable.

@test "dr-send: names the file for an unreadable ref" {
    # Call fake_mound_clone in the current shell to keep DR_MOCK_MOUND.
    fake_mound_clone main >/dev/null
    clone="$DR_MOCK_MOUND${REPO#/mnt}"
    host_commit
    fake_mound_source
    # Use an empty ref to represent an interrupted write.
    mkdir -p "$clone/.git/refs/tags"
    : > "$clone/.git/refs/tags/v0.7.0"
    run dr-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"refs/tags/v0.7.0"* ]]
    # Name the path the operator can use inside the mound.
    [[ "$output" == *"rm ${REPO#/mnt}/.git/refs/tags/v0.7.0"* ]]
    # The report can leave out the general connection advice in this case.
    [[ "$output" != *"make sure the clone is at"* ]] || return 1
}

@test "dr-send: lists every unreadable ref" {
    fake_mound_clone main >/dev/null
    clone="$DR_MOCK_MOUND${REPO#/mnt}"
    host_commit
    fake_mound_source
    mkdir -p "$clone/.git/refs/tags"
    : > "$clone/.git/refs/tags/v0.7.0"
    : > "$clone/.git/refs/tags/v0.8.0"
    run dr-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"v0.7.0"* ]]
    [[ "$output" == *"v0.8.0"* ]]
}

@test "dr-send: gives general advice when the fetch fails with readable refs" {
    # All refs are readable. Leave out /run/sandbox/source so the fetch
    # fails for a different reason and needs the general advice.
    fake_mound_clone main >/dev/null
    host_commit
    run dr-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not fetch inside the mound"* ]]
    [[ "$output" != *"cannot read"* ]] || return 1
}

@test "dr-status: suggests --merge after delivery" {
    host_commit
    deliver
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" == *"dr-send --merge"* ]]
}

@test "dr-status: suggests dr-send before delivery" {
    host_commit
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"not in draugr/main. Use dr-send."* ]]
    [[ "$output" != *"delivered"* ]]
}

@test "the mirrored ref is not mistaken for a branch to review" {
    # refs/remotes/ lists branches the agent can work on. The sent ref
    # records the host branch inside the mound, so keep it out of that list.
    host_commit
    deliver
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" != *"sent/main"* ]]

    run dr-sync
    [[ "$output" != *"sent/main"* ]]
}

@test "the extra refspec is added once, not once per sync" {
    dr-sync >/dev/null 2>&1
    dr-sync >/dev/null 2>&1
    dr-sync >/dev/null 2>&1
    [ "$(git -C "$REPO" config --get-all remote.draugr.fetch | grep -c 'draugr/sent')" -eq 1 ]
}

# After removal, the tracking ref can hold the only local copy of the
# agent's commits. It still belongs in the report. With the mound gone,
# the next command needs to work without it.
@test "dr-status: omits the dr-send hint after mound removal" {
    host_commit
    dr-sync >/dev/null 2>&1
    host_commit second
    DR_MOCK_STATE=absent run dr-status
    [[ "$output" != *"- dr-send"* ]]
}

@test "dr-status: with no mound, points at the command that does work" {
    host_commit
    dr-sync >/dev/null 2>&1
    host_commit second
    DR_MOCK_STATE=absent run dr-status
    [[ "$output" == *"dr-up clones them into the new mound"* ]]
}

# With the mound present, keep the dr-send hint.
@test "dr-status: suggests dr-send when the mound is present" {
    host_commit
    dr-sync >/dev/null 2>&1
    host_commit second
    run dr-status
    [[ "$output" == *"not in draugr/main. Use dr-send."* ]]
}

# Git shows "M  file" for a staged mode change, the same as for changed
# contents. With core.fileMode=false on /mnt/c, git add cannot stage the
# mode change itself.
@test "dr-merge: identifies a change to the file mode alone" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" update-index --chmod=+x README.md
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"mode 100644 => 100755, no content change"* ]]
}

@test "dr-merge: explains how to handle a mode-only change" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" update-index --chmod=+x README.md
    run dr-merge
    [[ "$output" == *"git restore --staged"* ]]
}

# Show the mode note only when the contents stayed the same.
@test "dr-merge: omits the mode note when file contents change" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    printf 'wip\n' > wip.txt
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" != *"no content change"* ]]
    [[ "$output" != *"git restore --staged"* ]]
}

@test "dr_mode_note: omits the mode note when both contents and mode change" {
    dr_load_common
    printf 'different\n' >> "$REPO/README.md"
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" add README.md
    git -C "$REPO" update-index --chmod=+x README.md
    run dr_mode_note "$REPO" README.md
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

# --- the review and the merge have to be the same commit ---------------------
#
# The documented workflow is dr-diff to review and dr-merge to accept. The
# fetch inside dr-merge used to sweep in whatever the mound had committed in
# between, and a mound that is still running commits while you read.

@test "dr-merge: a commit made after the review stops the merge" {
    dr_mound_commit "$MOUND" "reviewed work"
    dr-sync >/dev/null 2>&1
    # The operator has now read this with dr-diff. The agent keeps working.
    dr_mound_commit "$MOUND" "written while you were reading"

    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"moved while dr-merge refreshed it"* ]]
    [[ "$output" == *"written while you were reading"* ]]
    # Nothing was merged, not even the commit that was reviewed.
    run git log --oneline
    [[ "$output" != *"reviewed work"* ]]
}

@test "dr-merge: running it again accepts what the refusal listed" {
    dr_mound_commit "$MOUND" "reviewed work"
    dr-sync >/dev/null 2>&1
    dr_mound_commit "$MOUND" "written while you were reading"
    dr-merge >/dev/null 2>&1 || true

    # The refusal printed the new commits, and the second run finds the same
    # branch the first one fetched. The stop is once per change, not a wall.
    run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline
    [[ "$output" == *"written while you were reading"* ]]
}

@test "dr-merge: an unchanged branch merges without a second look" {
    # The control. A guard that fired on every refresh would stop every
    # merge, and the three tests above would pass.
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
}

@test "dr-merge: a first merge with nothing fetched before still works" {
    # There was no review to protect, because there was no fetched branch.
    dr_mound_commit "$MOUND" "agent work"
    run dr-merge
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"agent work"* ]]
}

@test "dr-merge: --pick still takes the named commit after the branch moved" {
    dr_mound_commit "$MOUND" "reviewed work"
    dr-sync >/dev/null 2>&1
    pick=$(git rev-parse draugr/main)
    dr_mound_commit "$MOUND" "written while you were reading"

    # --pick names one commit, so a branch that moved does not change which
    # commit that is. The guard above must not reach this path.
    run dr-merge --pick "$pick"
    [ "$status" -eq 0 ]
    run git log --oneline -1
    [[ "$output" == *"reviewed work"* ]]
}
