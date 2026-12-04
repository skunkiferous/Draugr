#!/usr/bin/env bats
# The daily loop: dr-sync, dr-log, dr-diff, dr-merge, and the safety test of
# dr-rm.
#
# There is no sandbox here. `dr_fake_mound` uses url.<base>.insteadOf of git to
# point ssh://<name>.sbx/<path> at a local clone. Thus the fetch, the ref names
# and the commit count are all real. Only the transport is different.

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
    # `git remote get-url` applies the insteadOf rewrite, and shows the local
    # stand-in. The raw configuration value is what Draugr wrote.
    run git config remote.draugr.url
    [[ "$output" == "ssh://$SANDBOX.sbx/"* ]]
}

@test "dr-sync: nothing new is said plainly" {
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing new in the mound"* ]]
}

@test "dr-sync: with an untracked branch, nothing-new names the branch, not the mound" {
    # "nothing new in the mound" is a statement about the MOUND, but `ahead`
    # counts one branch. If the agent worked on a branch of its own, that line
    # came directly above the list of its work. The two looked like a
    # contradiction, and a user asked which one was true.
    git -C "$MOUND" checkout -q -b feature
    dr_mound_commit "$MOUND" "agent work on its own branch"
    run dr-sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing new on draugr/main"* ]]
    [[ "$output" != *"nothing new in the mound"* ]]
    # It still says what IS there. That half must not break again.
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

@test "dr-sync: leaves your branch exactly where it was" {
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
    # Still reports the first commit, but cannot know the second.
    [[ "$output" != *"later, unfetched"* ]]
}

@test "dr-sync: an absent mound says so instead of failing at git" {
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
    # Break the URL rewrite, so that the fetch has no target. Unreachable must
    # not be reported as "nothing to lose".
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

@test "dr-diff: three-dot means your own commits are not shown as reverts" {
    dr_mound_commit "$MOUND" "agent edit"
    printf 'mine\n' > host-only.txt
    git add -A && git commit -qm "host commit"
    dr-sync >/dev/null 2>&1
    run dr-diff
    # The file of the agent shows. The file only on the host must NOT show as a
    # deletion.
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

@test "dr-merge: refuses on a dirty tree, and says why" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    printf 'wip\n' > wip.txt
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"uncommitted changes"* ]]
}

@test "dr-merge: nothing to merge is success, not an error" {
    dr-sync >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to merge"* ]]
}

@test "dr-merge: --pick takes one commit" {
    # Different words, not "wanted"/"unwanted". --grep is a substring match, and
    # the second matches both.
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

# GIT_MERGE_AUTOEDIT=1 is not a trick to make the test convenient. Without a
# tty, git's default_edit_option() answers "no editor", so the whole editor path
# is dead under bats and a test of it would pass with or without --no-edit.
# Measured with git 2.43.0: bare merge rc=0, GIT_MERGE_AUTOEDIT=1 rc=1 with
# GIT_EDITOR=false. The variable puts back the one condition a terminal
# supplies, which is the condition the user had when nano appeared.
#
# A real merge, not a fast-forward: both sides hold a commit the other does not.
# Only such a merge writes a commit, and only then has git a message to ask
# about.
@test "dr-merge: a real merge writes its commit without opening an editor" {
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    printf 'mine\n' > mine.txt
    git add -A && git commit -qm "host commit"
    export GIT_MERGE_AUTOEDIT=1 GIT_EDITOR=false
    run dr-merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"merged"* ]]
    # HEAD^2 resolves only on a commit with two parents. Thus this states that
    # the merge really wrote a merge commit, and did not fast-forward.
    run git rev-parse --verify HEAD^2
    [ "$status" -eq 0 ]
}

@test "dr-merge: --edit still gets the editor" {
    # The escape hatch, and the guard against adding --no-edit on top of it.
    # With the editor failing on purpose, the merge must fail. If --no-edit were
    # added anyway it would come after --edit, git would take the last one, and
    # the merge would succeed.
    dr_mound_commit "$MOUND" "agent work"
    dr-sync >/dev/null 2>&1
    printf 'mine\n' > mine.txt
    git add -A && git commit -qm "host commit"
    export GIT_MERGE_AUTOEDIT=1 GIT_EDITOR=false
    run dr-merge --edit
    [ "$status" -ne 0 ]
    [[ "$output" == *"merge failed"* ]]
}

# --- dr-rm's safety check ----------------------------------------------------

@test "dr-rm: refuses while the mound holds unfetched commits" {
    dr_mound_commit "$MOUND"
    run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"has unfetched commits"* ]]
    [[ "$output" == *"dr-sync"* ]]
}

# Draugr derived draugr-MyApp before it began lower-casing, and derives
# draugr-myapp now. A name on the command line is then the way to reach the
# mound you have, and it must not quietly skip the test for unfetched work.
@test "dr-rm: a name that is this repo's older mound still tests for unfetched work" {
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

# A name that is no mound of this repo keeps the old behavior. There is
# nothing to compare it with, so the test cannot run at all.
@test "dr-rm: an unrelated name is still removed without that test" {
    export DR_MOCK_NAME=someone-else DR_MOCK_STATE=running
    run dr-rm someone-else --yes
    [ "$status" -eq 0 ]
    # Not even the "could not connect" half of it: with no repo to compare
    # with, the question is never asked. This is what holds the exception above
    # to the one case it is for.
    [[ "$output" != *"Could not connect"* ]]
}

@test "dr-rm: --force destroys them anyway" {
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

# --- unknown is not nothing ---------------------------------------------------
#
# AN UNREACHABLE MOUND IS NOT AN EMPTY MOUND. Status 2 from --check-only used to
# print a warning and then ask the question anyway. The answer to that question
# was worth nothing: you were agreeing to a destruction without the one fact
# that the question exists to give you, and in the one case where nobody can
# get that fact back afterwards. Thus both commands refuse, and --force is how
# you say "destroy it without that fact".
#
# Same break as "--check-only is 2 when the mound cannot be reached": the URL
# rewrite points at a path with no repository in it, so the fetch has no target.
# No test-only variable, and the code under test is unchanged.
break_mound_url() {
    git config --unset-all "url.$MOUND.insteadOf"
    git config "url.$DR_TMP/does-not-exist.insteadOf" "ssh://$SANDBOX.sbx${REPO#/mnt}"
}

@test "dr-rm: a mound that cannot answer is not destroyed" {
    break_mound_url
    run dr-rm --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not connect"* ]]
    # The refusal must name the way past it. A refusal with no way out is a
    # dead end on the command whose job is to destroy.
    [[ "$output" == *"--force"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
}

@test "dr-rm --force: destroys it although nobody could say what was in it" {
    break_mound_url
    run dr-rm --force
    [ "$status" -eq 0 ]
    grep -q '^rm ' "$DR_MOCK_LOG"
}

@test "dr-up --recreate: a mound that cannot answer is not destroyed either" {
    break_mound_url
    run dr-up --recreate --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not connect"* ]]
    [ -z "$(grep '^rm ' "$DR_MOCK_LOG" || true)" ]
    [ -z "$(grep '^create ' "$DR_MOCK_LOG" || true)" ]
}

# --- the whole loop ----------------------------------------------------------

@test "the README's daily loop, end to end" {
    # dr-go is the only step that needs a terminal. Thus the test makes the
    # commit of the agent directly in the stand-in mound. All later steps are
    # real.
    dr_mound_commit "$MOUND" "the agent's contribution"

    dr-sync  >/dev/null 2>&1
    dr-log   >/dev/null 2>&1
    dr-diff  >/dev/null 2>&1
    run dr-merge
    [ "$status" -eq 0 ]

    # The commit of the agent is now on the host branch, by hash, with its
    # author.
    run git log -1 --format='%an %s'
    [[ "$output" == "Agent the agent's contribution" ]]
}

# --- branches the agent invented ----------------------------------------------
#
# The remote refspec is +refs/heads/*, so dr-sync always fetched ALL branches.
# Only the report was narrow. It looked at draugr/$DRAUGR_BRANCH and nothing
# else. Agents often work on a branch of their own. Then the work of a full
# session seemed to disappear. The commits were on the disk of the host, but
# dr-sync, dr-log and dr-status all said that nothing was there.
#
# Worse, --check-only also asked only about that branch, and dr-rm believes it
# before it destroys a mound.

# The agent makes up a branch name, as agents usually do.
mound_branch_commit() {
    git -C "$MOUND" checkout -q -b "$1" 2>/dev/null || git -C "$MOUND" checkout -q "$1"
    dr_mound_commit "$MOUND" "${2:-work on $1}"
}

@test "dr-sync: does not double-report the branch it already tracks" {
    # The tracked branch is reported as "ahead". A second listing under "not
    # tracking" makes the normal case look like the alarming one.
    dr_mound_commit "$MOUND" "on the tracked branch"
    run dr-sync
    [[ "$output" == *"1 new commit(s)"* ]]
    [[ "$output" != *"not tracking"* ]]
    [[ "$output" != *"NOT tracking"* ]]
}

@test "dr-sync: silent about other branches when the agent stayed on one" {
    # People stop reading a report that shows on each session. This report must
    # be believed on the day that it is important.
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

@test "dr-sync: tells you how to review it, and the hint works" {
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]

    # You must be able to paste the suggestion. DRAUGR_BRANCH is a normal
    # configuration key, so the environment overrides it for one command, with
    # no new flag. If this breaks, the report points at nothing.
    DRAUGR_BRANCH=feature-x run dr-log
    [ "$status" -eq 0 ]
    [[ "$output" == *"work on feature-x"* ]]
}

@test "dr-sync: says the commits are already on your disk" {
    # This sentence can save a day: they are fetched, not lost.
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"already fetched"* ]]
}

# --- the remote's own HEAD -----------------------------------------------------
#
# Since git 2.49, `git fetch` creates refs/remotes/<remote>/HEAD by default
# (remote.<name>.followRemoteHEAD=create). That ref shortens to "draugr", not
# "draugr/HEAD". The guard that skips it missed it. Thus each sync on a new git
# reported your current branch as a branch that you do not track. The test makes
# the ref by hand, not by a fetch. Thus the tests give the same result on git
# 2.43 and on 2.49. If not, the test fails only on the machines with the bug.

# git points the ref at the checkout of the mound. That is the branch where the
# agent worked last. Thus the argument is important.
mound_head_ref() {
    git symbolic-ref refs/remotes/draugr/HEAD "refs/remotes/draugr/${1:-main}"
}

@test "dr-sync: the remote's own HEAD is not a branch the agent worked on" {
    dr_mound_commit "$MOUND" "on the tracked branch"
    dr-sync >/dev/null 2>&1
    mound_head_ref
    run dr-sync
    [[ "$output" == *"1 new commit(s)"* ]]
    [[ "$output" != *"tracking"* ]]
}

@test "dr-sync: the remote's HEAD does not take the review hint" {
    # The refs sort by full name. Thus refs/remotes/draugr/HEAD came FIRST, and
    # the hint named it, not the branch with work to review.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    mound_head_ref feature-x
    run dr-sync
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]
}

@test "dr-status: the remote's own HEAD is not listed there either" {
    # The same helper, the second caller. dr-status reported the false branch in
    # its own table, with a DRAUGR_BRANCH=draugr hint that goes nowhere.
    dr_mound_commit "$MOUND" "on the tracked branch"
    dr-sync >/dev/null 2>&1
    mound_head_ref
    run dr-status
    [[ "$output" != *"untracked"* ]]
}

@test "dr-sync: an invented branch is a warning when the tracked one is empty" {
    # A quiet note after a calm first line looks like "all good". If the
    # tracked branch has nothing, the invented branch IS the news. Thus the
    # list warns. "do NOT track" is the loud text, and "do not track" is the
    # quiet text. The second assertion tells them apart.
    #
    # Before, the first line said "nothing new in the mound" here too. That
    # was a statement about the mound, directly above the list of its contents.
    # Now the line names the branch that it counted.
    mound_branch_commit feature-x
    run dr-sync
    [[ "$output" == *"nothing new on draugr/main"* ]]
    [[ "$output" != *"nothing new in the mound"* ]]
    [[ "$output" == *"outside the tracked branch"* ]]
}

# --- the hole dr-rm trusted ---------------------------------------------------

@test "dr-sync --check-only: 1 when work exists only on another branch" {
    # The guard had a hole exactly where agents really work. It asked the mound
    # only about refs/heads/$DRAUGR_BRANCH. Thus it answered "nothing to lose",
    # while two commits were on a branch of the agent.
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

@test "dr-rm: refuses while an invented branch holds unfetched commits" {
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
    # You most need this report after dr-rm, when you ask "what did I keep?".
    # At that time, it refused to answer.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    DR_MOCK_STATE=absent run dr-sync --no-fetch
    [ "$status" -eq 0 ]
    [[ "$output" == *"feature-x"* ]]
}

@test "dr-sync: still refuses to FETCH from a mound that is gone" {
    # Only the report needs no mound now. A fetch really needs a sandbox.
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

@test "dr-status: the command it suggests has no stray count in it" {
    # "DRAUGR_BRANCH=feature-x 2 dr-diff" is not a command. The line is
    # "<ref> <count>", so the code must split the two halves before use.
    mound_branch_commit feature-x
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"DRAUGR_BRANCH=feature-x dr-diff"* ]]
}

# --- delivered, but not merged -----------------------------------------------
#
# dr-send puts your commits at refs/remotes/host/<branch> INSIDE the mound. On
# purpose, it does not move the branch of the agent. Thus draugr/<branch> stays
# behind. Before, dr-sync then always said "send them with dr-send". You sent,
# it still said send, and a second send did nothing. The messages gave no way
# out of the loop.
#
# The host/* refs of the mound are copied into refs/draugr/sent/*, so that the
# host can tell the two states apart. These tests assert on what the commands
# SAY, because that was wrong. The tests reach the internals through them.

# What dr-send does, without the sbx: put the host branch on refs/remotes/host/
# of the mound. On purpose, the own main of the mound does not move.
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

@test "dr-sync: says merge, not send, once they are delivered" {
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

@test "dr-sync: a commit made AFTER the send is unsent again" {
    # Ancestry, not equality. After one delivery, later commits must not also
    # look delivered.
    host_commit first
    deliver
    host_commit second
    run dr-sync
    [[ "$output" == *"Run dr-send to send them"* ]]
    [[ "$output" != *"not merged"* ]]
}

# --- dr-send: the mark it writes, and the branch the clone is really on -------
#
# A stand-in file system for the mound, so that the git commands that dr-send
# sends through `sbx exec` really run. The mock changes each ABSOLUTE argument
# to a path in this tree. Thus the clone of the agent and /run/sandbox/source
# are both in it. The code makes the clone BEFORE the host commits, so that
# there is something to send. It makes the source copy after, because that copy
# stands for a live, read-only view of the host repo.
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

@test "dr-send: writes the sent mark itself, with no dr-sync after it" {
    # Before, only the extra refspec of dr-sync wrote the mark. Thus the mark
    # came only if you synced AFTER you sent. In the usual order, you sync
    # first and send second. Then nothing wrote the mark, and dr-status said
    # "Use dr-send" for ever.
    host_commit
    dr-sync >/dev/null 2>&1
    run dr-send
    [ "$status" -eq 0 ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" = "$(git -C "$REPO" rev-parse HEAD)" ]
}

@test "dr-send: dr-status then says delivered, not send it again" {
    host_commit
    dr-sync >/dev/null 2>&1
    dr-send >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"Use dr-send."* ]]
}

@test "dr-send --merge: says which branch the mound is on, and does not merge" {
    fake_mound_clone simple-english >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"The mound has simple-english checked out. Draugr skipped the fast-forward of main."* ]]
    # Both halves. The message can be correct while the merge still runs. A
    # test on the message alone does not see that.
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



# --- delivered AND merged -----------------------------------------------------
#
# The second half of the same loop. dr-send --merge merges host/<branch> inside
# the mound and wrote nothing in the host, so dr-status went on saying "Use
# dr-send --merge" after a merge that had worked. The user ran the advice, saw
# the same screen, and reported it. refs/draugr/merged/<branch> is what the host
# now has to read instead of guessing.
#
# <remote>/<branch> deliberately does not move. Thus the counts in these tests
# stay as they were, and the command named is dr-sync.

@test "dr-send --merge: records the merge in the host repository" {
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -eq 0 ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" \
      = "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" ]
}

@test "dr-send --merge: names dr-sync as the thing that refreshes the view" {
    fake_mound_clone main >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-sync"* ]]
}

@test "dr-send --merge: a merge that did not happen records nothing" {
    # The mound is on another branch, so dr-send refuses before the merge. A ref
    # written here would make dr-status report a merge that never ran.
    fake_mound_clone simple-english >/dev/null
    host_commit
    fake_mound_source
    run dr-send --merge
    [ "$status" -ne 0 ]
    run git -C "$REPO" rev-parse --verify --quiet refs/draugr/merged/main
    [ "$status" -ne 0 ]
}

@test "dr-status: after --merge it names dr-sync, not dr-send --merge" {
    # The bug as reported. Every line of this test was true of the old output
    # except the one that matters.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered and merged"* ]]
    [[ "$output" == *"dr-sync"* ]]
    [[ "$output" != *"dr-send --merge"* ]] || return 1
}

@test "dr-status: a commit made after the merge asks for dr-send again" {
    # not-sent is read BEFORE merged. A new local commit is something the mound
    # has not got, whatever it merged before.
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

@test "dr-status: a later delivery is not merged because an earlier one was" {
    # Equality, and not ancestry. The merged ref names WHICH delivery the mound
    # merged. Under an ancestor test the first merge would make every later
    # delivery read as merged too, and the advice would go missing exactly when
    # it is needed.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge >/dev/null 2>&1
    host_commit second
    # /run/sandbox/source is a snapshot taken above, so it does not hold the
    # commit just made. dr-send fetches the host branch through it.
    rm -rf "$DR_MOCK_MOUND/run/sandbox/source"
    fake_mound_source
    dr-send >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"delivered and merged"* ]] || return 1
}

@test "dr-send: the receipt names the commit the mound got, not the host tip" {
    # The race the security review found. The sent mark is written from $branch
    # on the HOST, after the mound has already fetched. So if the host branch
    # moves in between, that mark names a commit the mound never received, and a
    # receipt copied from it reports work as merged that is not in there.
    #
    # /run/sandbox/source is a SNAPSHOT here, which is what makes the window
    # reachable in a test: the mound fetches the snapshot, and the host commit
    # made after it is not in there.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit first
    fake_mound_source
    delivered=$(git -C "$REPO" rev-parse HEAD)
    host_commit second
    dr-send --merge >/dev/null 2>&1

    # The receipt is the delivered commit. Read from the sent mark instead, it
    # would be the host tip.
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" = "$delivered" ]
    [ "$(git -C "$REPO" rev-parse refs/draugr/sent/main)" != "$delivered" ]
}

@test "dr-send: a second send inside the mound cannot inflate the receipt" {
    # THE SAME OVER-CLAIM ONE STEP FURTHER IN, which the second security review
    # found. The test above closed the window on the HOST ref. host/<branch>
    # lives inside the MOUND, and another dr-send moves it by fetching. A
    # receipt read from that ref after the merge then names a commit that was
    # fetched and never merged, which is the thing the first fix was about.
    #
    # A post-merge hook stands in for that second send, and makes it
    # deterministic: git runs the hook after the merge and before dr-send asks
    # its question, which is exactly the window. Nothing here sleeps or races.
    # NOT clone=$(fake_mound_clone main): the helper exports DR_MOCK_MOUND, and
    # a command substitution runs in a subshell, so the export would be lost and
    # the next helper would write to the real /run. Hence the same two lines the
    # other tests here use.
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
# Move host/main on to a commit this clone has "fetched" and has NOT merged.
# commit-tree makes one without touching the index or the working tree.
sneaky=$(git commit-tree 'HEAD^{tree}' -p HEAD -m sneaky)
git update-ref refs/remotes/host/main "$sneaky"
HOOK
    chmod +x "$clone/.git/hooks/post-merge"

    dr-send --merge >/dev/null 2>&1

    # The hook really ran, or this proves nothing: host/main has moved past
    # what was merged.
    [ "$(git -C "$clone" rev-parse refs/remotes/host/main)" != "$delivered" ]
    # The clone itself is still at the delivered commit.
    [ "$(git -C "$clone" rev-parse HEAD)" = "$delivered" ]
    # And the receipt names that, not the ref the hook moved.
    [ "$(git -C "$REPO" rev-parse refs/draugr/merged/main)" = "$delivered" ]
}

@test "dr-send: a mound that cannot answer records no receipt" {
    # The three-answer rule, applied to a receipt. A record Draugr could not
    # verify is worse than no record: dr-status would stop asking for the merge
    # on the strength of it. The merge itself worked, so this is a warning and
    # not a failure.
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

@test "dr-status: an older delivery merged does not make the newer one merged" {
    # The other half of the same fix, and the reason it is safe. dr_send_state
    # compares the two refs for EQUALITY, so a mound that merged an older
    # commit answers `unmerged`, and the advice comes back. That answer is true.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit first
    fake_mound_source
    host_commit second
    dr-send --merge >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" != *"delivered and merged"* ]] || return 1
}

@test "dr-sync: after --merge it does not repeat dr-send --merge either" {
    # dr-sync carries the same advice, from the same function, so it carried the
    # same wrong instruction.
    fake_mound_clone main >/dev/null
    dr-sync >/dev/null 2>&1
    host_commit
    fake_mound_source
    dr-send --merge >/dev/null 2>&1
    # The tree dr-send merges in and the tree dr-sync fetches from are two
    # different trees here, and dr-sync's extra refspec is a forced wildcard
    # one. With no refs/remotes/host/main in the fetched tree, that refspec
    # PRUNES refs/draugr/sent/main - the fetch prints
    # "[deleted] (none) -> refs/draugr/sent/main" - the state falls back to
    # not-sent, and the run asks for a dr-send. That pruning is the documented
    # correction for a mark the mound no longer backs, so this line makes the
    # two trees agree instead of working around it.
    deliver
    run dr-sync
    [[ "$output" == *"merged your 1 commit(s)"* ]]
    [[ "$output" != *"dr-send --merge"* ]] || return 1
    [[ "$output" != *"Run dr-send to send them"* ]] || return 1
}
# --- dr-send: a ref the clone cannot read ------------------------------------
#
# From the field: `git fetch` reads every ref before it transfers anything, so
# one unreadable ref in the clone stops dr-send although the commits, the mound
# and the mount are all fine. A ref file left EMPTY is exactly that. The old
# message asked whether the mound was running, which was true and useless.

@test "dr-send: a ref the clone cannot read is named, with the file to remove" {
    # Not clone=$(fake_mound_clone main). The helper EXPORTS DR_MOCK_MOUND, and a
    # command substitution is a subshell, so that export is lost here.
    fake_mound_clone main >/dev/null
    clone="$DR_MOCK_MOUND${REPO#/mnt}"
    host_commit
    fake_mound_source
    # The fault as it arrived: a write that began and never finished.
    mkdir -p "$clone/.git/refs/tags"
    : > "$clone/.git/refs/tags/v0.7.0"
    run dr-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"refs/tags/v0.7.0"* ]]
    # The path of the MOUND, which is what you type, and not the path of
    # the stand-in tree that only the test knows about.
    [[ "$output" == *"rm ${REPO#/mnt}/.git/refs/tags/v0.7.0"* ]]
    # And the old advice is gone, because here it sends the reader nowhere.
    [[ "$output" != *"make sure the clone is at"* ]] || return 1
}

@test "dr-send: every unreadable ref is listed, not only the first" {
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

@test "dr-send: a fetch that fails for another reason keeps the plain advice" {
    # Every ref of the clone is readable, and there is no /run/sandbox/source
    # in the tree, so the fetch fails for a reason this branch knows nothing
    # about. The broken-ref answer must not fire, because that is a guess.
    fake_mound_clone main >/dev/null
    host_commit
    run dr-send
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not fetch inside the mound"* ]]
    [[ "$output" != *"cannot read"* ]] || return 1
}

@test "dr-status: names --merge rather than repeating dr-send" {
    host_commit
    deliver
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"delivered, not merged"* ]]
    [[ "$output" == *"dr-send --merge"* ]]
}

@test "dr-status: still says dr-send when nothing has been delivered" {
    host_commit
    dr-sync >/dev/null 2>&1
    run dr-status
    [[ "$output" == *"not in draugr/main. Use dr-send."* ]]
    [[ "$output" != *"delivered"* ]]
}

@test "the mirrored ref is not mistaken for a branch to review" {
    # refs/draugr/sent/* is outside refs/remotes/, on purpose. All refs there
    # mean "a branch in the mound", and this is the copy of OUR branch in the
    # mound. Under refs/remotes, it shows as agent work with no review.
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

# You can remove the mound while commits are ahead of the tracking ref. The ref
# stays, on purpose, because it is the only copy of the commits of the agent.
# But it then describes a mound that is gone. Its advice was `dr-send`, which
# refuses without a mound. The screen was the same before and after. Thus you
# learned that it was useless only after two tries.
@test "dr-status: with no mound, does not tell you to dr-send" {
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

# The absent case must not hide the normal one. With a mound, the advice is
# still dr-send.
@test "dr-status: with a mound, dr-send is still the answer" {
    host_commit
    dr-sync >/dev/null 2>&1
    host_commit second
    run dr-status
    [[ "$output" == *"not in draugr/main. Use dr-send."* ]]
}

# In the output of git, a staged mode change reads as "M  file", exactly as a
# rewrite does. On a /mnt/c checkout with core.fileMode=false, `git add` cannot
# make it. Thus the usual reading, "I edited that", is wrong. When you open the
# named file, it looks unchanged.
@test "dr-merge: a mode-only change is named as one, not as an edit" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" update-index --chmod=+x README.md
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" == *"mode 100644 => 100755, no content change"* ]]
}

@test "dr-merge: and says how to get past it" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" update-index --chmod=+x README.md
    run dr-merge
    [[ "$output" == *"git restore --staged"* ]]
}

# The note must not show on a normal edit. If it does, it is worse than no note.
@test "dr-merge: a real edit gets no mode note" {
    dr_mound_commit "$MOUND"
    dr-sync >/dev/null 2>&1
    printf 'wip\n' > wip.txt
    run dr-merge
    [ "$status" -ne 0 ]
    [[ "$output" != *"no content change"* ]]
    [[ "$output" != *"git restore --staged"* ]]
}

@test "dr_mode_note: a changed blob at a changed mode is not mode-only" {
    dr_load_common
    printf 'different\n' >> "$REPO/README.md"
    git -C "$REPO" config core.fileMode false
    git -C "$REPO" add README.md
    git -C "$REPO" update-index --chmod=+x README.md
    run dr_mode_note "$REPO" README.md
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}
