#!/usr/bin/env bats
# Test what dr-doctor reports and which results count as problems.
# A change in the shared skills store needs review and produces a warning.
# A missing optional skill produces a note. --quiet hides the note.

load helper

setup() {
    dr_test_setup
    REPO=$(dr_make_win_repo) || skip "no writable path under /mnt/<drive> on this machine"
    cd "$REPO" || return 1
    export DR_MOCK_NAME="draugr-$(basename "$REPO")"
    dr_fake_sbx_root          # sets DRAUGR_SBX and DR_SKILLS_DIR, both throwaway
}

teardown() { dr_test_teardown; }

# One skill in the store that Draugr did not ship, as `sbx skills import` or
# another agent leaves it.
foreign_skill() {
    mkdir -p "$DR_SKILLS_DIR/somebody-else"
    printf -- '---\nname: somebody-else\ndescription: not from Draugr\n---\n\nbody\n' \
        > "$DR_SKILLS_DIR/somebody-else/SKILL.md"
}

@test "dr-doctor: an empty store has nothing to review, and says so" {
    run dr-doctor
    [[ "$output" == *"skills store"* ]]
    [[ "$output" == *"empty"* ]]
    [[ "$output" != *"a change is not reviewed"* ]]
}

@test "dr-doctor: an unreviewed skills change warns and names both review commands" {
    foreign_skill
    run dr-doctor
    [[ "$output" == *"a change is not reviewed"* ]]
    [[ "$output" == *"dr-skills diff"* ]]
    [[ "$output" == *"dr-skills accept"* ]]
    # The level: a warning, because every mound reads the store.
    [[ "$output" == *"! skills store"* ]]
}

@test "dr-doctor: an accepted skills store reports success" {
    foreign_skill
    dr-skills accept -y >/dev/null 2>&1
    run dr-doctor
    [[ "$output" == *"skills store"* ]]
    [[ "$output" == *"reviewed"* ]]
    [[ "$output" != *"a change is not reviewed"* ]]
}

@test "dr-doctor: a missing shipped skill produces a note" {
    run dr-doctor
    [[ "$output" == *"draugr skills"* ]]
    [[ "$output" == *"0 of"* ]]
    [[ "$output" == *"dr-skills install"* ]]
    # This is the whole reason for the third level. A warning here does not
    # go away for somebody who does not want the skills.
    [[ "$output" == *"· draugr skills"* ]]
    [[ "$output" != *"! draugr skills"* ]]
}

@test "dr-doctor --quiet: a note is not a problem, so it is hidden" {
    run dr-doctor --quiet
    [[ "$output" != *"draugr skills"* ]]
}

@test "dr-doctor: with every shipped skill installed, it stops advising" {
    dr-skills install -y >/dev/null 2>&1
    run dr-doctor
    [[ "$output" == *"draugr skills"* ]]
    [[ "$output" != *"dr-skills install"* ]]
    # install re-baselines the store, so that half is quiet too.
    [[ "$output" != *"a change is not reviewed"* ]]
}

@test "dr-doctor: the count follows what the checkout ships, not a fixed number" {
    # A skill added in a later version must show as missing, and not stay
    # invisible because somebody wrote the number in the code.
    local shipped=0 d
    for d in "$DR_ROOT"/share/skills/*/; do [ -d "$d" ] && shipped=$((shipped + 1)); done
    [ "$shipped" -gt 1 ]
    run dr-doctor
    [[ "$output" == *"0 of $shipped in the store"* ]]
}

# --- the trust file, which decides what Draugr will run ---------------------------------
#
# The trust record says which configuration files Draugr can run.
# Report an unprotected record as a failure. tests/config.bats covers
# the cases where a Windows drive does not enforce the Linux mode.

@test "dr-doctor: a private trust file reports success" {
    printf 'deadbeef  /nowhere/.draugr.conf\n' > "$DRAUGR_CONFIG_HOME/trusted"
    chmod 600 "$DRAUGR_CONFIG_HOME/trusted"
    run dr-doctor
    [[ "$output" == *"Trusted state"* ]]
    [[ "$output" == *"private to you"* ]]
    [[ "$output" == *"1 line(s)"* ]]
}

@test "dr-doctor: a trust file that is not private is a failure" {
    printf 'deadbeef  /nowhere/.draugr.conf\n' > "$DRAUGR_CONFIG_HOME/trusted"
    chmod 644 "$DRAUGR_CONFIG_HOME/trusted"
    run dr-doctor
    [[ "$output" == *"644"* ]]
    [[ "$output" == *"configuration files it can run as shell code"* ]]
    # The red mark, and not the yellow one or the dot.
    [[ "$output" == *"✗ trust file"* ]]
}

# No trust file is the state of a fresh machine. Nothing is trusted, which is
# the safe end of the scale, so it counts nothing.
@test "dr-doctor: a missing trust file produces a note" {
    rm -f "$DRAUGR_CONFIG_HOME/trusted"
    run dr-doctor
    [[ "$output" == *"no trust record at"* ]]
    [[ "$output" != *"✗ trust file"* ]]
}

# dr-doctor REPORTS, and a chmod is a write. A command you run to look at the
# state must not alter the state it is showing you. This is why the question
# and the chmod are two functions.
@test "dr-doctor: reporting on the trust file does not change its mode" {
    printf 'deadbeef  /nowhere/.draugr.conf\n' > "$DRAUGR_CONFIG_HOME/trusted"
    chmod 644 "$DRAUGR_CONFIG_HOME/trusted"
    run dr-doctor
    [ "$(stat -c %a "$DRAUGR_CONFIG_HOME/trusted")" = 644 ]
}

# --- what a 0.0.0.0 bind inside WSL reaches ---------------------------------
#

# --- privacy of the bindings table ------------------------------------------
#
# A process that can write the table can redirect @db to another port.
# dr-doctor reports whether the host protects it, as it does for trusted.

@test "dr-doctor: a private bindings table reports success" {
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    chmod 600 "$DRAUGR_CONFIG_HOME/names"
    run dr-doctor
    [[ "$output" == *"bindings table"* ]]
    [[ "$output" == *"private to you"* ]]
}

@test "dr-doctor: a bindings table that is not private is a failure" {
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    chmod 644 "$DRAUGR_CONFIG_HOME/names"
    run dr-doctor
    [[ "$output" == *"✗ bindings table"* ]]
    [[ "$output" == *"which host port a mound can reach"* ]]
}

@test "dr-doctor: a missing bindings table produces a note" {
    rm -f "$DRAUGR_CONFIG_HOME/names"
    run dr-doctor
    [[ "$output" == *"no bindings table at"* ]]
    [[ "$output" != *"✗ bindings table"* ]]
}

@test "dr-doctor: reporting on the bindings table does not change its mode" {
    printf 'port  db  5432\n' > "$DRAUGR_CONFIG_HOME/names"
    chmod 644 "$DRAUGR_CONFIG_HOME/names"
    run dr-doctor
    [ "$(stat -c %a "$DRAUGR_CONFIG_HOME/names")" = 644 ]
}
# Test the report for the WSL networking mode. If Draugr cannot determine
# the exposure, the report must not say that the bind stays off the LAN.
# tests/reach.bats exercises the helpers directly.

# wsl_profile <text>: that text as the .wslconfig of this machine, reached
# through the USERPROFILE that dr-doctor resolves. It needs a /mnt/<letter>
# path, because dr_path_from_win maps the Windows spelling back to exactly one.
#
# The root comes from $REPO and NOT from $DR_WIN_TMP: setup captures the repo
# with REPO=$(dr_make_win_repo), and a command substitution is a subshell, so
# the export of DR_WIN_TMP inside it never reaches this shell. With the empty
# variable the path was "/profile", every test here skipped, and seven skips
# read as seven passes.
wsl_profile() {
    local dir drive rest
    dir="$(dirname "$REPO")/profile"
    case "$dir" in /mnt/?/*) ;; *) skip "the fixture root is not under /mnt/<letter>" ;; esac
    mkdir -p "$dir"
    printf '%s' "$1" > "$dir/.wslconfig"
    drive=${dir#/mnt/}
    drive=${drive%%/*}
    rest=${dir#/mnt/?}
    export USERPROFILE="${drive^^}:$(printf '%s' "$rest" | tr '/' '\\')"
}

@test "dr-doctor: a host on NAT is told the bind stays off the LAN" {
    wsl_profile '[wsl2]
networkingMode=nat
'
    run dr-doctor
    [[ "$output" == *"✓ 0.0.0.0 inside WSL"* ]]
    [[ "$output" == *"not the LAN"* ]]
    [[ "$output" == *"networkingMode: nat"* ]]
}

@test "dr-doctor: mirrored with nothing opened is a note, not a warning" {
    # Draugr exposes nothing on such a machine. A warning here is the false
    # colour that teaches people to ignore the real one.
    wsl_profile '[wsl2]
networkingMode=mirrored
'
    run dr-doctor
    [[ "$output" == *"· 0.0.0.0 inside WSL"* ]]
    [[ "$output" == *"is also on your LAN"* ]]
    [[ "$output" != *"not the LAN"* ]] || return 1
}

@test "dr-doctor: mirrored with a host port open is a warning" {
    # Now something of yours is meant to listen, and the LAN can reach it.
    export DRAUGR_WSL_REACH=11435
    wsl_profile '[wsl2]
networkingMode=mirrored
'
    run dr-doctor
    [[ "$output" == *"! 0.0.0.0 inside WSL"* ]]
    [[ "$output" == *"is also on your LAN"* ]]
}

@test "dr-doctor: reports when the WSL mode is unknown" {
    # The whole point of the batch: an unestablished answer must not arrive as
    # the reassuring one.
    wsl_profile '[wsl2]
networkingMode=consomme
'
    run dr-doctor
    [[ "$output" == *"· 0.0.0.0 inside WSL"* ]]
    [[ "$output" == *"did not establish what it reaches"* ]]
    [[ "$output" == *"networkingMode: consomme"* ]]
    [[ "$output" != *"not the LAN"* ]] || return 1
}

@test "dr-doctor: an unestablished mode with a host port open is a warning too" {
    # The same level rule as the mirrored line. On a WSL host cmd.exe is there,
    # so this answer means consomme or a key in the wrong section, and both are
    # worth your attention while something of yours is listening.
    export DRAUGR_WSL_REACH=11435
    wsl_profile '[wsl2]
networkingMode=consomme
'
    run dr-doctor
    [[ "$output" == *"! 0.0.0.0 inside WSL"* ]]
    [[ "$output" == *"did not establish what it reaches"* ]]
    [[ "$output" != *"not the LAN"* ]] || return 1
}

@test "dr-doctor: a networkingMode in the wrong section is reported, not ignored" {
    wsl_profile '[experimental]
networkingMode=mirrored
'
    run dr-doctor
    [[ "$output" == *"did not establish what it reaches"* ]]
    [[ "$output" != *"not the LAN"* ]] || return 1
}

@test "dr-doctor: no portproxy rules reports success" {
    wsl_profile '[wsl2]
networkingMode=nat
'
    run dr-doctor
    [[ "$output" == *"✓ netsh portproxy"* ]]
    [[ "$output" == *"no rules"* ]]
}

@test "dr-doctor: a portproxy rule is named, whatever the networking mode says" {
    # The second way the same claim breaks, and it is independent of the mode.
    export DRAUGR_WSL_REACH=11435 DR_MOCK_PORTPROXY=rules
    wsl_profile '[wsl2]
networkingMode=nat
'
    run dr-doctor
    [[ "$output" == *"! netsh portproxy"* ]]
    [[ "$output" == *"line(s) of rules"* ]]
}

# --- the state alias of sbx ---------------------------------------------------
#
# sbx reaches its state through a junction named sboxd-<hash>. When that is
# gone, or a plain directory stands in its place, no mound starts. The real case
# reported "could not locate the context of the agent", and nothing pointed at
# sbx. The daemon names the alias in its own log, so the fixture is that log
# line, plus whatever stands at the alias path. WSL shows a junction as a symlink
# to its target, so a symlink is a faithful stand-in for one.
#
# The alias goes beside the repo, in the Windows-drive scratch directory, which
# teardown removes. rm -rf there does not follow the link into $STATE.
alias_fixture() {
    STATE="$DR_TMP/sbxroot/sandboxes/state/sandboxd"
    mkdir -p "$STATE/containerd"
    ALIAS="$(dirname "$REPO")/alias/sboxd-0a1b2c3d"
    mkdir -p "$(dirname "$ALIAS")"
    ALIAS_WIN=$(. "$DR_ROOT/lib/common.sh" && dr_path_win "$ALIAS") || return 1
    alias_log_line "$ALIAS_WIN"
}

# One ordinary line that names an alias, as the daemon writes at each start.
# jq doubles the backslashes, as the real JSON does.
alias_log_line() {
    jq -cn --arg p "$1\\containerd\\root\\io.containerd.snapshotter.v1.erofs" \
        '{time:"t",level:"WARN",msg:"failed check for fsverity support",path:$p}' \
        >> "$STATE/daemon.log"
}

@test "dr-doctor: a junction to the sbx state directory reports success" {
    alias_fixture || skip "no Windows spelling for the scratch path"
    ln -s "$STATE" "$ALIAS"
    run dr-doctor
    [[ "$output" == *"✓ sbx state alias"* ]]
    [[ "$output" == *"a junction to the daemon state directory"* ]]
}

@test "dr-doctor: a plain directory in place of the alias is a failure, with a safe fix" {
    alias_fixture || skip "no Windows spelling for the scratch path"
    # What the failed start left on the real machine: a stub tree, no link.
    mkdir -p "$ALIAS/containerd/root"
    run dr-doctor
    [ "$status" -eq 1 ]
    [[ "$output" == *"✗ sbx state alias"* ]]
    [[ "$output" == *"is not a junction"* ]]
    # The fix names the path, and deletes with rm, which never follows a link.
    [[ "$output" == *"rm -r $ALIAS"* ]]
    [[ "$output" == *"sbx daemon stop"* ]]
    [[ "$output" == *"sbx cannot find its own files"* ]]
}

@test "dr-doctor: a daemon that a broken alias stops is sent to the alias, not the hypervisor" {
    alias_fixture || skip "no Windows spelling for the scratch path"
    mkdir -p "$ALIAS/containerd/root"
    export DR_MOCK_FAIL=ls
    run dr-doctor
    [[ "$output" == *"✗ sandbox daemon"* ]]
    [[ "$output" == *"The cause is the state alias"* ]]
    [[ "$output" != *"Hypervisor Platform"* ]] || return 1
}

@test "dr-doctor: an alias that is gone while the daemon runs is a failure" {
    # The state of the real case: the running mounds did not notice, and each
    # start after it failed.
    alias_fixture || skip "no Windows spelling for the scratch path"
    run dr-doctor
    [ "$status" -eq 1 ]
    [[ "$output" == *"✗ sbx state alias"* ]]
    [[ "$output" == *"is gone, while the daemon runs"* ]]
    [[ "$output" == *"sbx daemon stop"* ]]
}

@test "dr-doctor: no alias while the daemon is down is normal, and the daemon line keeps its advice" {
    # The daemon makes the junction when it starts. A daemon that does not start
    # for another reason must keep the advice that is about that reason.
    alias_fixture || skip "no Windows spelling for the scratch path"
    export DR_MOCK_FAIL=ls
    run dr-doctor
    [[ "$output" == *"✓ sbx state alias"* ]]
    [[ "$output" == *"the daemon will create the junction when it starts"* ]]
    [[ "$output" == *"Hypervisor Platform"* ]]
}

@test "dr-doctor: an alias that links to another directory is a failure" {
    alias_fixture || skip "no Windows spelling for the scratch path"
    mkdir -p "$DR_TMP/another-state"
    ln -s "$DR_TMP/another-state" "$ALIAS"
    run dr-doctor
    [[ "$output" == *"✗ sbx state alias"* ]]
    [[ "$output" == *"points to another directory"* ]]
    [[ "$output" == *"rm $ALIAS"* ]]
}

@test "dr-doctor: a daemon log without an alias produces a note" {
    # Nothing was measured, so nothing is to look measured. A 2 is not a 0.
    STATE="$DR_TMP/sbxroot/sandboxes/state/sandboxd"
    mkdir -p "$STATE"
    printf '%s\n' '{"time":"t","level":"INFO","msg":"nothing about paths"}' > "$STATE/daemon.log"
    run dr-doctor
    [[ "$output" == *"sbx state alias"* ]]
    [[ "$output" == *"the sbx log does not name a state junction"* ]]
    [[ "$output" != *"✓ sbx state alias"* ]] || return 1
    [[ "$output" != *"✗ sbx state alias"* ]] || return 1
}

@test "dr_sbx_state_alias: checks the last alias named in the log" {
    # A daemon restart can move the alias. The newest line is the daemon that
    # runs now. An older line names a path where nothing stands.
    alias_fixture || skip "no Windows spelling for the scratch path"
    ln -s "$STATE" "$ALIAS"
    : > "$STATE/daemon.log"
    alias_log_line "${ALIAS_WIN%\\*}\\sboxd-11111111"
    alias_log_line "$ALIAS_WIN"
    run env DR_ROOT="$DR_ROOT" bash -c '. "$DR_ROOT/lib/common.sh" && dr_sbx_state_alias running'
    [ "$status" -eq 0 ]
    [ "$output" = "junction $ALIAS_WIN" ]
}

# --- the last start of this mound --------------------------------------------
#
# The wedge: after a hard reset, sandboxd holds the disk of a mound open, and
# every start returns 500 while `sbx ls` stays correct. Nothing in the state
# shows it, so the report reads the last start out of the daemon log. The log
# lives under the throwaway sbx root of dr_fake_sbx_root, so a test can write
# one. See dr_sbx_last_start_failed.

wedge_log() {
    local dir="$DR_TMP/sbxroot/sandboxes/state/sandboxd"
    mkdir -p "$dir"
    jq -cn --arg u "/sandbox/$DR_MOCK_NAME/start" --arg e "$1" \
        '{time:"t",level:"INFO",msg:"http request",uri:$u,
          route:"/sandbox/:name/start",status:500,error:$e}' > "$dir/daemon.log"
}

@test "dr-doctor: warns about a held disk and names the daemon restart command" {
    export DR_MOCK_STATE=stopped
    wedge_log "code=500, message=failed to start runtime, internal=os error 32"
    run dr-doctor
    [[ "$output" == *"mound last start"* ]]
    [[ "$output" == *"os error 32"* ]]
    [[ "$output" == *"sbx daemon stop"* ]]
}

@test "dr-doctor: a mound that runs gets no last-start line" {
    # It has started. Whatever the log holds about an earlier attempt is history.
    export DR_MOCK_STATE=running
    wedge_log "os error 32"
    run dr-doctor
    [[ "$output" != *"mound last start"* ]] || return 1
}

@test "dr-doctor: a mound that does not exist gets no last-start line" {
    # A record of a start belongs to a mound. Once that mound is removed the
    # record describes nothing anybody can fix, so it must not be raised.
    export DR_MOCK_STATE=absent
    wedge_log "os error 32"
    run dr-doctor
    [[ "$output" != *"mound last start"* ]] || return 1
}

@test "dr-doctor: a held disk counts as a warning" {
    # The level is the point. The evidence is a log entry, the mound can be
    # startable again by now, and only an attempted start settles it. A fault
    # would also make dr-doctor exit non-zero, which is what this reads.
    export DR_MOCK_STATE=stopped
    wedge_log "os error 32"
    run dr-doctor
    # The marker carries the level: soft prints ! and bad prints a cross. The
    # exit code cannot carry it here, because this fixture has no *.sbx block in
    # its ssh config, and that is a fault of its own.
    [[ "$output" == *"! mound last start"* ]]
    [[ "$output" != *"✗ mound last start"* ]] || return 1
}

@test "dr-doctor: an unreachable daemon does not stop the report" {
    # dr_sandbox_state dies when `sbx ls --json` fails, and dr-doctor is the
    # command you run when it does. The daemon line says it once, with the
    # elevation advice. The last-start check must add nothing and must not stop
    # the run before the verdict.
    export DR_MOCK_STATE=stopped DR_MOCK_FAIL=ls
    wedge_log "os error 32"
    run dr-doctor
    [[ "$output" == *"sandbox daemon"* ]]
    [[ "$output" != *"mound last start"* ]] || return 1
    # The verdict is the last thing dr-doctor prints, so this says the report
    # ran to its end rather than dying in the middle of it.
    [[ "$output" == *"problem(s) to fix"* ]]
}

@test "dr-doctor: omits the last-start line when the daemon log is missing" {
    # Answer 2 prints nothing. A line on every machine with no log would be
    # noise, and this must not read as a failure either.
    export DR_MOCK_STATE=stopped
    run dr-doctor
    [[ "$output" != *"mound last start"* ]] || return 1
}

# --- DRAUGR_AGENT_CONTINUE ---------------------------------------------------
#
# Three lines, three levels. The translation is a fact (ok), a key that no
# argument can serve is a warning, and a value that dr-go refuses is a fault.

@test "dr-doctor: DRAUGR_AGENT_CONTINUE shows the words it writes" {
    DRAUGR_AGENT_CONTINUE=true run dr-doctor
    [[ "$output" == *"agent continue"* ]]
    [[ "$output" == *"claude --continue"* ]]
}

@test "dr-doctor: a continue key that no argument can serve is a warning" {
    # The key is on, and nothing reaches the agent. No other output says so,
    # and the remedy is the own flag of that agent.
    DRAUGR_AGENT=devin DRAUGR_AGENT_CONTINUE=true run dr-doctor
    [[ "$output" == *"! agent continue"* ]]
    [[ "$output" == *"DRAUGR_AGENT_ARGS_DEVIN"* ]]
}

@test "dr-doctor: shell runs no agent, so the continue key is not a warning" {
    DRAUGR_AGENT=shell DRAUGR_AGENT_CONTINUE=true run dr-doctor
    [[ "$output" != *"agent continue"* ]] || return 1
}

@test "dr-doctor: a DRAUGR_AGENT_CONTINUE that is not a boolean is a fault" {
    # dr-doctor reports it. It must not die on it: this is the command you run
    # to find out what is wrong.
    DRAUGR_AGENT_CONTINUE=--continue run dr-doctor
    [[ "$output" == *"agent continue"* ]]
    [[ "$output" == *"problem(s) to fix"* ]]
}

@test "dr-doctor: a continue key that is off says nothing" {
    # A feature that you did not ask for is not a finding.
    run dr-doctor
    [[ "$output" != *"agent continue"* ]] || return 1
}

@test "dr-doctor: a start that failed for another reason gets no restart advice" {
    # The advice is not free. `sbx daemon stop` stops every running mound on
    # this machine, so for a start that failed for some other reason it costs
    # the work in those mounds. Only the disk signature earns it, and dr-up
    # decides it with the same function.
    export DR_MOCK_STATE=stopped
    wedge_log "failed to start runtime: no such kit 'vim'"
    run dr-doctor
    [[ "$output" == *"mound last start"* ]]
    [[ "$output" == *"no such kit"* ]]
    [[ "$output" == *"Run dr-up to see the full error"* ]]
    [[ "$output" != *"sbx daemon stop"* ]] || return 1
}

@test "dr-doctor: a daemon error with an escape sequence prints no escape" {
    # The report quotes the log of another process. The quote goes through the
    # printable filter in dr_sbx_last_start_failed, so what arrives here is
    # already safe to print.
    export DR_MOCK_STATE=stopped
    wedge_log "$(printf 'boom\033[2Jwiped (os error 32)')"
    run dr-doctor
    [[ "$output" == *"boom?[2Jwiped"* ]]
    # And the remedy is still the right one: the filter must not hide the
    # signature it is printed next to.
    [[ "$output" == *"sbx daemon stop"* ]]
}

# --- Approval queue ---
#
# The proxy log omits pending approvals. Report the queue count even if the
# log is empty. Leave policy queries for each port to dr-policy --pending.

@test "dr-doctor: the approval queue report names the waiting requests" {
    export DR_MOCK_PENDING="$DR_MOCK_NAME/a.example.com:443 $DR_MOCK_NAME/b.example.com:80"
    run dr-doctor
    [[ "$output" == *"2 request(s) are waiting"* ]]
    [[ "$output" == *"These requests appear only in the approval queue."* ]]
    [[ "$output" == *"dr-policy --pending"* ]]
    # A warning, not a note: the mound is waiting on a human.
    [[ "$output" == *"! approval queue"* ]]
}

@test "dr-doctor: accepts an empty approval queue for this mound" {
    export DR_MOCK_PENDING="other-mound/a.example.com:443"
    run dr-doctor
    [[ "$output" == *"approval queue"* ]]
    [[ "$output" == *"nothing waiting"* ]]
    [[ "$output" != *"request(s) are waiting"* ]]
}

@test "dr-doctor: a failed approval query is not an empty queue" {
    export DR_MOCK_FAIL=policy
    run dr-doctor
    [[ "$output" == *"could not read the approval queue"* ]]
    [[ "$output" == *"sbx daemon status"* ]]
    [[ "$output" != *"nothing waiting"* ]]
}


# --- Git remotes that point to the mound ---
#
# A Git client once selected the mound as the upstream in a project without
# origin. Test the warning before that choice and the error after it.

mound_url() { printf 'ssh://draugr-%s.sbx/mnt/c/x\n' "$(basename "$REPO")"; }

@test "dr-doctor: suggests an external remote when all remotes point to the mound" {
    git -C "$REPO" remote add draugr "$(mound_url)"
    run dr-doctor
    [[ "$output" == *"all Git remotes point to the mound"* ]]
    [[ "$output" == *"remote add origin"* ]]
    [[ "$output" == *"! git remotes"* ]]
}

@test "dr-doctor: skips the warning when an external remote exists" {
    git -C "$REPO" remote add draugr "$(mound_url)"
    git -C "$REPO" remote add origin https://github.com/example/x.git
    run dr-doctor
    [[ "$output" != *"all Git remotes point to the mound"* ]]
    [[ "$output" == *"1 into the mound, 1 elsewhere"* ]]
}

@test "dr-doctor: the remote sbx itself adds is recognized as a mound remote" {
    # sbx 0.53 added a loopback Git remote when dr-up created the mound.
    git -C "$REPO" remote add "sandbox-draugr-$(basename "$REPO")" \
        "git://127.0.0.1:60003/$(basename "$REPO")"
    run dr-doctor
    [[ "$output" == *"all Git remotes point to the mound"* ]]
}

# Git uses remote.<name>.pushurl for pushes. A remote can fetch from an
# external server and still push to the mound.
@test "dr-doctor: detects a mound used only for pushes" {
    git -C "$REPO" remote add origin https://github.com/example/x.git
    git -C "$REPO" config --add remote.origin.pushurl "$(mound_url)"
    run dr-doctor
    [[ "$output" == *"point to the mound"* ]]
    [[ "$output" == *"origin"* ]]
}

# A branch can override the upstream with branch.<name>.pushRemote or
# remote.pushDefault.
@test "dr-doctor: reports an error if a branch pushes to the mound" {
    local branch
    branch=$(git -C "$REPO" symbolic-ref --short HEAD)
    git -C "$REPO" remote add origin https://github.com/example/x.git
    git -C "$REPO" remote add draugr "$(mound_url)"
    git -C "$REPO" config "branch.$branch.remote" origin
    git -C "$REPO" config "branch.$branch.merge" "refs/heads/$branch"
    git -C "$REPO" config "branch.$branch.pushRemote" draugr
    run dr-doctor
    [[ "$output" == *"✗ branch upstream"* ]]
    [[ "$output" == *"$branch pushes"* ]]
    # The cure has to undo the override that actually sends the work there.
    [[ "$output" == *"--unset branch.$branch.pushRemote"* ]]
}

@test "dr-doctor: remote.pushDefault into the mound is an error" {
    local branch
    branch=$(git -C "$REPO" symbolic-ref --short HEAD)
    git -C "$REPO" remote add origin https://github.com/example/x.git
    git -C "$REPO" remote add draugr "$(mound_url)"
    git -C "$REPO" config "branch.$branch.remote" origin
    git -C "$REPO" config "branch.$branch.merge" "refs/heads/$branch"
    git -C "$REPO" config remote.pushDefault draugr
    run dr-doctor
    [[ "$output" == *"✗ branch upstream"* ]]
    [[ "$output" == *"$branch pushes"* ]]
}

# The operator can paste these commands into a shell. A valid branch name can
# contain shell syntax.
@test "dr-doctor: the repair commands survive a branch name with shell syntax" {
    git -C "$REPO" checkout -q -b 'release&docs'
    git -C "$REPO" remote add draugr "$(mound_url)"
    git -C "$REPO" config 'branch.release&docs.remote' draugr
    git -C "$REPO" config 'branch.release&docs.merge' 'refs/heads/release&docs'
    run dr-doctor
    [[ "$output" == *"✗ branch upstream"* ]]
    # The ampersand must not reach the shell unquoted. Either a backslash or
    # quotes around the whole argument is fine; a bare & is not.
    [[ "$output" != *"--unset branch.release&docs.remote"* ]]
    [[ "$output" == *'release'*'docs.remote'* ]]

    # Run the printed command to make sure that the shell preserves the branch
    # name.
    local line
    line=$(printf '%s\n' "$output" | grep -m1 -- '--unset.*remote')
    bash -c "$line"
    run git -C "$REPO" config --get 'branch.release&docs.remote'
    [ "$status" -ne 0 ]
}

@test "dr-doctor: a project with no remotes at all is not reported" {
    run dr-doctor
    # Nothing can be misread, so there is nothing to say.
    [[ "$output" != *"point to the mound"* ]]
    [[ "$output" != *"git remotes"* ]]
}

@test "dr-doctor: a branch that tracks the mound is an error with the two unset lines" {
    local branch
    branch=$(git -C "$REPO" symbolic-ref --short HEAD)
    git -C "$REPO" remote add draugr "$(mound_url)"
    git -C "$REPO" config "branch.$branch.remote" draugr
    git -C "$REPO" config "branch.$branch.merge" "refs/heads/$branch"
    run dr-doctor
    # Tracking the mound already affects Git operations. Require an error.
    [[ "$output" == *"✗ branch upstream"* ]]
    [ "$status" -ne 0 ]
    [[ "$output" == *"reach a mound remote"* ]]
    [[ "$output" == *"$branch pulls"* ]]
    [[ "$output" == *"--unset branch.$branch.remote"* ]]
    [[ "$output" == *"--unset branch.$branch.merge"* ]]
    # The defect replaces the advisory: this is no longer a risk.
    [[ "$output" != *"all Git remotes point to the mound"* ]]
}

@test "dr-doctor: identifies an sbx 0.54 clone remote by its transport" {
    # Use an unrelated URL so only uploadpack identifies the mound remote.
    local name="draugr-$(basename "$REPO")"
    git -C "$REPO" remote add "sandbox-$name" "/elsewhere/$name"
    git -C "$REPO" config "remote.sandbox-$name.uploadpack" \
        "env DOCKER_SANDBOXES_API='pipe' 'C:/x/sbx.exe' upload-pack '$name'"
    run dr-doctor
    [[ "$output" == *"point to the mound"* ]]
}

@test "dr-doctor: a remote named draugr that points at GitHub is a normal remote" {
    # Match the URL because a remote named draugr can point to GitHub.
    git -C "$REPO" remote add draugr git@github.com:example/x.git
    run dr-doctor
    [[ "$output" != *"point to the mound"* ]]
    [[ "$output" != *"git remotes"* ]]
}

@test "dr_remote_is_mound_url: knows the shapes Draugr produces, and no others" {
    dr_load_common
    for url in \
        "ssh://draugr-x.sbx/mnt/c/x" \
        "ssh://agent@draugr-x.sbx:22/mnt/c/x" \
        "draugr-x.sbx:/mnt/c/x" \
        "ssh://mock-vm.forge/C:/x" \
        "git://127.0.0.1:9418/x" \
        "git://localhost:9418/x"
    do
        run dr_remote_is_mound_url "$url"
        [ "$status" -eq 0 ] || { echo "not matched: $url"; return 1; }
    done
    for url in \
        "https://github.com/example/x.git" \
        "git@github.com:example/x.git" \
        "ssh://git@gitlab.example.com/x.git" \
        "/mnt/c/Code/other" \
        "git://git.example.com/x" \
        "https://example.com/sbx/x.git"
    do
        run dr_remote_is_mound_url "$url"
        [ "$status" -ne 0 ] || { echo "matched by mistake: $url"; return 1; }
    done
}

@test "dr_remote_is_mound_url: recognizes the sbx 0.54 clone URL" {
    # In sbx 0.57.0 a clone uses /sandbox/<name> as a placeholder URL.
    dr_load_common
    run dr_remote_is_mound_url "/sandbox/draugr-x"
    [ "$status" -eq 0 ]
    # The bare directory is not that URL, and neither is a path below it.
    run dr_remote_is_mound_url "/sandbox"
    [ "$status" -ne 0 ]
    run dr_remote_is_mound_url "/sandbox/"
    [ "$status" -ne 0 ]
}

@test "dr_remote_is_mound_uploadpack: identifies a mound from the uploadpack command" {
    # Since sbx 0.54, uploadpack identifies the actual transport regardless
    # of the URL.
    dr_load_common
    run dr_remote_is_mound_uploadpack \
        "env -u DOCKER_SANDBOXES_APP_NAME DOCKER_SANDBOXES_API='\\\\.\\pipe\\docker_x_sandboxd' 'C:/x/sbx.exe' upload-pack 'draugr-x'"
    [ "$status" -eq 0 ]
    run dr_remote_is_mound_uploadpack "/usr/bin/sbx upload-pack draugr-x"
    [ "$status" -eq 0 ]
    for value in "" "git-upload-pack" "/usr/lib/git-core/git-upload-pack" \
        "ssh host git-upload-pack"
    do
        run dr_remote_is_mound_uploadpack "$value"
        [ "$status" -ne 0 ] || { echo "matched by mistake: $value"; return 1; }
    done
}

# --- Codex plugin library ---
#
# Distinguish enabled plugins on the host from the mount that Draugr recorded
# when it built the mound.

codex_lib() {
    local seed enabled=${1:-true}
    export DRAUGR_AGENT=codex
    export DRAUGR_PLUGIN_STORE="$REPO/plugins"
    seed="$DRAUGR_PLUGIN_STORE/codex/seed"
    mkdir -p "$seed/marketplaces/mkt-a/packages/plug-a/1.0.0"
    printf '{"format":1,"marketplaces":{"mkt-a":"x"},"plugins":[{"id":"plug-a@mkt-a","name":"plug-a","marketplace":"mkt-a","version":"1.0.0","enabled":%s}]}\n' \
        "$enabled" > "$seed/library.json"
}

@test "dr-doctor: reports the Codex library in the build record" {
    codex_lib
    # dr-up writes the kit. Without it, doctor says so instead of ok.
    run dr-doctor
    [[ "$output" == *"codex plugins"* ]]
    [[ "$output" == *"kit not written yet"* ]]

    dr_load_common
    DRAUGR_PLUGIN_AUTO=true dr_codex_kit_sync
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=%s/codex/seed:ro\n' "$DRAUGR_PLUGIN_STORE" \
        > "$REPO/.draugr/create.applied"
    run dr-doctor
    [[ "$output" == *"1 enabled, and this mound was built with the library"* ]]
}

# A generated kit can exist before a mound does.
@test "dr-doctor: no mound yet is a note, not a success" {
    codex_lib
    dr_load_common
    DRAUGR_PLUGIN_AUTO=true dr_codex_kit_sync
    DR_MOCK_STATE=absent run dr-doctor
    [[ "$output" == *"for the next mound"* ]]
    [[ "$output" != *"built with the library"* ]]
}

@test "dr-doctor: a mound built without the library is a warning" {
    codex_lib
    dr_load_common
    DRAUGR_PLUGIN_AUTO=true dr_codex_kit_sync
    mkdir -p "$REPO/.draugr"
    printf 'codex-plugin-library=\n' > "$REPO/.draugr/create.applied"
    run dr-doctor
    [[ "$output" == *"built without the library"* ]]
    [[ "$output" == *"dr-up --recreate"* ]]
}

@test "dr-doctor: a mound with no build record is a warning" {
    codex_lib
    dr_load_common
    DRAUGR_PLUGIN_AUTO=true dr_codex_kit_sync
    run dr-doctor
    [[ "$output" == *"no record of this mound's build"* ]]
}

@test "dr-doctor: a writable mount of the library is an error" {
    codex_lib
    dr_load_common
    DRAUGR_PLUGIN_AUTO=true dr_codex_kit_sync
    DRAUGR_MOUNTS="$DRAUGR_PLUGIN_STORE/codex:rw" run dr-doctor
    [ "$status" -ne 0 ]
    [[ "$output" == *"can give the mound write access to the plugin store"* ]]
}

@test "dr-doctor: an enabled library with the feature off is a warning" {
    codex_lib
    DRAUGR_PLUGIN_AUTO=false run dr-doctor
    [[ "$output" == *"DRAUGR_PLUGIN_AUTO is off"* ]]
    [[ "$output" == *"The next build skips automatic installation. Existing mounds keep their plugins."* ]]
}

@test "dr-doctor: no enabled plugin is a note, not a warning" {
    codex_lib false
    run dr-doctor
    [[ "$output" == *"the library has no enabled plugin"* ]]
    [[ "$output" != *"DRAUGR_PLUGIN_AUTO is off"* ]]
}

@test "dr-doctor: a Claude project says nothing about the Codex library" {
    codex_lib
    DRAUGR_AGENT=claude run dr-doctor
    [[ "$output" != *"codex plugins"* ]]
}

# dr-ports requires sbx 0.54 or later for sbx port ls.

@test "dr-doctor: rejects sbx versions that lack port subcommands" {
    DR_MOCK_VERSION=0.53.0 run dr-doctor
    [ "$status" -ne 0 ]
    [[ "$output" == *"0.53.0 is older than 0.54"* ]]
    [[ "$output" == *"sbx port"* ]]
}

@test "dr-doctor: accepts the minimum sbx version" {
    DR_MOCK_VERSION=0.54.0 run dr-doctor
    [[ "$output" == *"sbx version"* ]]
    [[ "$output" != *"older than"* ]]
}

@test "dr-doctor: the default mock version meets the minimum" {
    # The other tests rely on the default mock version meeting the minimum.
    run dr-doctor
    [[ "$output" != *"older than"* ]]
}

# Agent credentials. A failed query for host secrets cannot tell us whether
# the agent can sign in.

@test "dr-doctor: reports whether sbx has the agent secret" {
    export DR_MOCK_SECRETS=anthropic
    run dr-doctor
    [[ "$output" == *"configured with sbx"* ]]
}

@test "dr-doctor: reports a signed-out agent when the host lacks a secret" {
    export DR_MOCK_SECRETS=
    run dr-doctor
    [[ "$output" == *"secret. The agent starts signed out"* ]]
}

@test "dr-doctor: reports a failed secret query" {
    export DR_MOCK_FAIL_AT="secret ls"
    run dr-doctor
    [[ "$output" == *"sbx did not answer"* ]]
    [[ "$output" != *"starts signed out"* ]]
}


# dr-doctor skips dr_config_require_resolved. It needs to report an unknown
# name itself.

@test "dr-doctor: reports an agent name this host cannot run" {
    printf 'DRAUGR_AGENT=hermer-local\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr-doctor
    [[ "$output" == *"agent name"* ]]
    [[ "$output" == *"not an agent this host can run"* ]]
    [[ "$output" == *"Did you mean: hermes-local"* ]]
}

@test "dr-doctor: skips the name warning for a supported agent" {
    printf 'DRAUGR_AGENT=hermes-local\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr-doctor
    [[ "$output" != *"not an agent this host can run"* ]]
}


@test "dr-doctor: reports a missing required model" {
    printf 'DRAUGR_AGENT=hermes-local\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr-doctor
    [[ "$output" == *"no DRAUGR_MODEL"* ]]
    [[ "$output" == *"requires a local model"* ]]
    # Include the four keys the user needs to set.
    [[ "$output" == *"DRAUGR_MODEL_CTX"* ]]
    [[ "$output" == *"DRAUGR_WSL_REACH"* ]]
}

@test "dr-doctor: skips the model warning for an agent with a cloud provider" {
    # Claude Code normally signs in to Anthropic without DRAUGR_MODEL.
    printf 'DRAUGR_AGENT=claude\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr-doctor
    [[ "$output" != *"requires a local model"* ]]
}

@test "dr-doctor: skips the missing model warning when a model is set" {
    printf 'DRAUGR_AGENT=hermes-local\nDRAUGR_MODEL=somemodel\nDRAUGR_MODEL_URL=59997\nDRAUGR_WSL_REACH=59997\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    run dr-doctor
    # With a model set, the endpoint tests report any connection problems.
    [[ "$output" != *"requires a local model"* ]]
}

# A project can write to a shared library even when it runs a different
# agent. Test both stores.

@test "dr-doctor: reports writable plugin libraries for every agent" {
    local store="$DR_TMP/pstore"
    mkdir -p "$store/hermes/seed"
    export DRAUGR_PLUGIN_STORE="$store"
    export DRAUGR_AGENT=claude
    export DRAUGR_MOUNTS="$store/hermes:rw"

    run dr-doctor
    [[ "$output" == *"can give the mound write access to the plugin store"* ]]
    [[ "$output" == *"$store/hermes:rw"* ]]
}

@test "dr-doctor: accepts a read-only mount of the same library" {
    # The control. A check that fired on any mount would pass the test above.
    local store="$DR_TMP/pstore"
    mkdir -p "$store/hermes/seed"
    export DRAUGR_PLUGIN_STORE="$store"
    export DRAUGR_AGENT=claude
    export DRAUGR_MOUNTS="$store/hermes:ro"

    run dr-doctor
    [[ "$output" != *"can give the mound write access to the plugin store"* ]]
}

@test "dr-doctor: keeps write protection in the suggested fix" {
    # Turning off installation leaves the mount writable. Never suggest it
    # as a fix.
    local store="$DR_TMP/pstore"
    mkdir -p "$store/hermes/seed"
    export DRAUGR_PLUGIN_STORE="$store"
    export DRAUGR_AGENT=claude
    export DRAUGR_MOUNTS="$store/hermes:rw"

    run dr-doctor
    [[ "$output" == *"can give the mound write access to the plugin store"* ]]
    [[ "$output" == *"does not reach the store"* ]]
}

# --- the directory that holds the known-hosts file -------------------------
#
# ssh writes the file and not the directory above it. When that directory is
# missing, every dr-sync and dr-mem prints "Failed to add the host to the list
# of known hosts" while still working, so it reads as noise and nothing fixes
# it. The check reads the path out of the *.sbx block rather than deriving it
# again, so the fixture must carry a real block.
sbx_ssh_block() {
    local kh=$1
    mkdir -p "$HOME/.ssh"
    cat > "$HOME/.ssh/config" <<EOF
Host *.sbx
    User _default_user_
    ProxyCommand "/mnt/c/sbx.exe" ssh proxy %n
    IdentitiesOnly yes
    UserKnownHostsFile "$kh"
    StrictHostKeyChecking accept-new
EOF
}

@test "dr-doctor: a missing known-hosts directory warns and gives the mkdir" {
    sbx_ssh_block "$DR_TMP/nowhere/ssh/known_hosts"
    run dr-doctor
    [[ "$output" == *"known_hosts directory"* ]]
    [[ "$output" == *"$DR_TMP/nowhere/ssh is missing"* ]]
    [[ "$output" == *"mkdir -p"* ]]
    # A warning and not a problem: commits still move through the mound.
    [[ "$output" == *"! known_hosts directory"* ]]
    [[ "$output" == *"noise, not a failure"* ]]
}

@test "dr-doctor: an existing known-hosts directory reports success" {
    # The control. A check that fired on any configured path would pass above.
    mkdir -p "$DR_TMP/sshdir"
    sbx_ssh_block "$DR_TMP/sshdir/known_hosts"
    run dr-doctor
    [[ "$output" == *"✓ known_hosts directory"* ]]
    [[ "$output" != *"is missing"* ]]
}

@test "dr-doctor: a known-hosts path with a space in it is read whole" {
    # The real path holds the Windows user name, which often has a space.
    # Reading field 2 of the line would stop at it and report a directory
    # that is not the one ssh uses.
    sbx_ssh_block "$DR_TMP/Some User/sandboxes/config/ssh/known_hosts"
    run dr-doctor
    [[ "$output" == *"$DR_TMP/Some User/sandboxes/config/ssh is missing"* ]]
}

@test "dr-doctor: the known-hosts path comes from the block, not from a second guess" {
    # Two directories, one real. Deriving the path again instead of reading it
    # could name the one that exists and report a false success.
    mkdir -p "$DR_TMP/decoy"
    sbx_ssh_block "$DR_TMP/absent/known_hosts"
    run dr-doctor
    [[ "$output" == *"$DR_TMP/absent is missing"* ]]
    [[ "$output" != *"decoy"* ]]
}

# --- the global network policy ---------------------------------------------
#
# After 'sbx reset' there is none, and then EVERY 'sbx create' fails with the
# same line, so no mound starts for any project. dr-doctor reported two
# unrelated problems against that state and never named this one.

@test "dr-doctor: no global network policy is a problem with the init command" {
    export DR_MOCK_POLICY_UNINIT=1
    run dr-doctor
    [[ "$output" == *"global network policy"* ]]
    [[ "$output" == *"not initialized"* ]]
    [[ "$output" == *"sbx policy init balanced"* ]]
    # A problem, not a warning: nothing starts until it is fixed.
    [[ "$output" == *"✗ global network policy"* ]]
    [ "$status" -ne 0 ]
}

@test "dr-doctor: a policy that answers reports success" {
    run dr-doctor
    [[ "$output" == *"✓ global network policy"* ]]
    [[ "$output" != *"not initialized"* ]]
}

@test "dr-doctor: a policy query that fails for another reason is told apart" {
    # sbx returns the same non-zero status for a missing policy and for a
    # query that failed on its own, so the status cannot tell them apart.
    # A failure that does not carry the message must not read as "no policy",
    # which would send the user to 'sbx policy init' against a policy that
    # already exists.
    export DR_MOCK_FAIL_AT="policy ls"
    run dr-doctor
    [[ "$output" == *"global network policy"* ]]
    [[ "$output" == *"could not be read"* ]]
    [[ "$output" != *"not initialized"* ]]
    [[ "$output" != *"sbx policy init"* ]]
}

# --- the WSL performance toast ---------------------------------------------
#
# WSL offers to move the project off the Windows drive that Draugr requires,
# and the toast's own "Don't Show Again" button cannot work: wslhost.exe writes
# with RegSetKeyValueW, which opens a subkey and never creates one, and it is
# headless, so the failure is silent. Draugr reports it and never writes the
# registry itself.
#
# Every one of these tests shims reg.exe. Without the shim they would read the
# real registry of whoever runs them, and this machine has the value set.
fake_reg() {
    local value=${1:-}
    mkdir -p "$DR_TMP/winbin"
    # Emit CRLF, as reg.exe does. An absent value and an absent key print the
    # same line and both exit 1, and both mean the toast is active.
    {
        printf '#!/usr/bin/env bash\n'
        printf 'if [ -z "%s" ]; then\n' "$value"
        printf '  printf "ERROR: The system was unable to find the specified registry key or value.\\r\\n"\n'
        printf '  exit 1\n'
        printf 'fi\n'
        printf 'printf "\\r\\n"\n'
        printf 'printf "HKEY_CURRENT_USER\\\\Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Lxss\\\\Notifications\\r\\n"\n'
        printf 'printf "    DrvFsPerfDisabled    REG_DWORD    %s\\r\\n" \n' "$value"
        printf 'exit 0\n'
    } > "$DR_TMP/winbin/reg.exe"
    chmod +x "$DR_TMP/winbin/reg.exe"
    export PATH="$DR_TMP/winbin:$PATH"
    export WSL_DISTRO_NAME=Test
}

@test "dr-doctor: reports free space where sbx keeps its state" {
    run dr-doctor
    [[ "$output" == *"free where sbx keeps its state"* ]]
}

@test "dr-doctor: points at dr-space rather than breaking the usage down itself" {
    # A walk of the sbx tree is tens of gigabytes through a slow filesystem,
    # and dr-doctor runs often enough that it must stay quick. One df call,
    # then the name of the command that does the rest.
    run dr-doctor
    [[ "$output" == *"dr-space"* ]]
    [[ "$output" == *"dr-space --orphans"* ]]
}

@test "dr-doctor: the disk line is a note and not a warning" {
    # Draugr has no business deciding how much free space is enough on
    # someone else's machine. A threshold picked here would fire on a machine
    # that is fine and stay quiet on one that is not.
    run dr-doctor
    [[ "$output" == *"· disk"* ]]
    [[ "$output" != *"! disk"* ]]
    [[ "$output" != *"✗ disk"* ]]
}

@test "dr-doctor: an unsilenced performance toast is reported with the remedy" {
    fake_reg ""
    run dr-doctor
    [[ "$output" == *"WSL performance toast"* ]]
    [[ "$output" == *"contradicts Draugr"* ]]
    [[ "$output" == *"DrvFsPerfDisabled"* ]]
    [[ "$output" == *"wsl.exe --shutdown"* ]]
    # The backslashes must survive into the command the user pastes.
    [[ "$output" == *'HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss\Notifications'* ]]
}

@test "dr-doctor: a silenced performance toast prints no line at all" {
    # Not a success line either. This is not Draugr's setting to own, so a
    # tick for it would appear on every run forever.
    fake_reg 0x1
    run dr-doctor
    [[ "$output" != *"WSL performance toast"* ]]
}

@test "dr-doctor: an explicit zero still counts as active" {
    # The WSL service reads the value and treats 0 as "notifications on". A
    # check that tested only whether the value exists would call this silenced.
    fake_reg 0x0
    run dr-doctor
    [[ "$output" == *"WSL performance toast"* ]]
}

@test "dr-doctor: the performance toast is a note and not a warning" {
    # A warning here would make the verdict worse on every machine that has
    # not silenced a cosmetic toast.
    fake_reg ""
    run dr-doctor
    [[ "$output" == *"· WSL performance toast"* ]]
    [[ "$output" != *"! WSL performance toast"* ]]
}

@test "dr-doctor: no reg.exe means no toast line, and dr-doctor still finishes" {
    # WSL interop can be turned off in wsl.conf, which leaves no reg.exe.
    export WSL_DISTRO_NAME=Test
    PATH="$DR_ROOT/tests/mocks:$DR_ROOT/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    export PATH
    run dr-doctor
    [[ "$output" != *"WSL performance toast"* ]]
    # It must reach a verdict rather than die under set -e.
    [[ "$output" == *"problem(s) to fix."* || "$output" == *"Ready, with"* \
       || "$output" == *"All tests passed."* ]]
}

# There is deliberately NO test that the not-WSL guard suppresses the line.
# The guard reads /proc/version, which a test cannot change, so such a test
# could only skip on this host, and a new skip reason fails the workflow's
# skip guard. It would also prove little: on the one platform it is for, the
# runner, reg.exe is absent, so the command -v guard already keeps the line
# away. See the note beside the guard in bin/dr-doctor.
