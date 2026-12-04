#!/usr/bin/env bats
# Configuration layers, the source of each value, and trust on first use.

load helper

setup()    { dr_test_setup; dr_load_common; }
teardown() { dr_test_teardown; }

@test "defaults apply when nothing else exists" {
    dr_load_config
    [ "$DRAUGR_AGENT" = claude ]
    [ "$DRAUGR_REMOTE" = draugr ]
    [ "$DRAUGR_CLONE" = true ]
    [ "${DR_ORIGIN[DRAUGR_AGENT]}" = "built-in default" ]
}

@test "user config beats defaults" {
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT" = codex ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *"/config" ]]
}

@test "project config beats user config" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=codex\n'  > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = gemini ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *".draugr.conf" ]]
}

@test "project-local beats project config" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n'   > "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=opencode\n' > "$repo/.draugr.local.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.local.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = opencode ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *".draugr.local.conf" ]]
}

@test "environment beats every config file" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    DRAUGR_AGENT=droid
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = droid ]
    [ "${DR_ORIGIN[DRAUGR_AGENT]}" = environment ]
}

@test "a flag beats the environment" {
    DRAUGR_AGENT=droid
    dr_load_config
    dr_config_set_flag DRAUGR_AGENT kiro
    [ "$DRAUGR_AGENT" = kiro ]
    [ "${DR_ORIGIN[DRAUGR_AGENT]}" = "command-line flag" ]
}

@test "untouched keys keep their default origin when another key is set" {
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "${DR_ORIGIN[DRAUGR_REMOTE]}" = "built-in default" ]
}

@test "branch defaults to the checked-out branch, not literally main" {
    repo=$(dr_make_repo)
    git -C "$repo" checkout -qb feature/x
    dr_load_config "$repo"
    [ "$DRAUGR_BRANCH" = feature/x ]
    [[ "${DR_ORIGIN[DRAUGR_BRANCH]}" == detected* ]]
}

@test "sandbox name is derived when unset" {
    repo=$(dr_make_repo myproject)
    dr_load_config "$repo"
    [ "$DRAUGR_SANDBOX" = draugr-myproject ]
}

@test "an untrusted project config is NOT sourced" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    # not trusted, on purpose
    dr_load_config "$repo" 2>/dev/null
    [ "$DRAUGR_AGENT" = claude ]
}

@test "trusting a config makes it take effect" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -ne 0 ]
    dr_trust_add "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -eq 0 ]
}

@test "editing a trusted config revokes trust" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=gemini\nDRAUGR_CLONE=false\n' > "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -ne 0 ]
}

# --- reporting a layer that was skipped ---------------------------------------
#
# A refused configuration is the one failure that looks like nothing happened.
# The table shows built-in defaults, the same as for an empty file. A person who
# runs dr-config wants to know why something does not work. Thus the refusal
# must stay visible until the end of the output.

@test "DR_UNTRUSTED names the layer that was skipped" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_load_config "$repo" 2>/dev/null
    [ "${#DR_UNTRUSTED[@]}" -eq 1 ]
    [ "${DR_UNTRUSTED[0]}" = "$repo/.draugr.conf" ]
}

@test "DR_UNTRUSTED is empty when every layer is trusted" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "${#DR_UNTRUSTED[@]}" -eq 0 ]
}

@test "DR_UNTRUSTED does not accumulate across loads" {
    # Each load resets it, and does not append to it. Thus a second
    # dr_load_config in the same process cannot report the same file twice.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_load_config "$repo" 2>/dev/null
    dr_load_config "$repo" 2>/dev/null
    [ "${#DR_UNTRUSTED[@]}" -eq 1 ]
}

@test "dr-config: the refusal is the LAST thing printed" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config
    [[ "${lines[${#lines[@]}-1]}" == *"dr-trust"* ]]
    [[ "$output" == *"Draugr skipped 1 configuration file"* ]]
    [[ "$output" == *"$repo/.draugr.conf"* ]]
}

@test "dr-config: it counts them, and still exits 0" {
    # An ignored configuration is not a failure. Nothing gave an error, and
    # people often pipe dr-config to grep. Thus it must not return non-zero. It
    # is loud, not fatal.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n'  > "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=codex\n'   > "$repo/.draugr.local.conf"
    cd "$repo"
    run dr-config
    [ "$status" -eq 0 ]
    [[ "$output" == *"Draugr skipped 2 configuration files"* ]]
}

@test "dr-config: nothing is said when there is nothing to say" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    cd "$repo"
    run dr-config
    [[ "$output" != *"Draugr skipped"* ]]
}

@test "dr-config --changed: the refusal survives there too" {
    # This is most important with --changed. A refused file makes the view
    # empty. That reads as "you configured nothing", not as "it was ignored".
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config --changed
    [[ "$output" == *"Draugr skipped 1 configuration file"* ]]
}

@test "dr-config --files: an untrusted file is marked as not sourced" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config --files
    [[ "$output" == *"No. Read the file, then run dr-trust."* ]]
}

@test "the user's own config needs no trust" {
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr_trust_check "$DRAUGR_CONFIG_HOME/config"
    [ "$status" -eq 0 ]
}

@test "re-trusting replaces the old hash rather than accumulating" {
    repo=$(dr_make_repo)
    printf 'A=1\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    printf 'A=2\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    [ "$(grep -c "$repo/.draugr.conf" "$DRAUGR_CONFIG_HOME/trusted")" -eq 1 ]
}

@test "a config can compute values, which is why it is shell" {
    printf 'DRAUGR_WIN_PUBLISH="$(echo 5173:5173)"\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_WIN_PUBLISH" = 5173:5173 ]
}

@test "dr_is_true accepts the usual spellings" {
    for v in true True TRUE yes y 1 on; do
        run dr_is_true "$v"; [ "$status" -eq 0 ]
    done
    for v in false no 0 off ""; do
        run dr_is_true "$v"; [ "$status" -ne 0 ]
    done
}

@test "sandbox state is read from sbx ls --json" {
    DR_MOCK_STATE=running DR_MOCK_NAME=draugr-x run dr_sandbox_state draugr-x
    [ "$output" = running ]
}

@test "an unknown sandbox reports absent" {
    DR_MOCK_STATE=running DR_MOCK_NAME=draugr-x run dr_sandbox_state draugr-other
    [ "$output" = absent ]
}

# --- per-agent agent arguments -----------------------------------------------
#
# DRAUGR_AGENT_ARGS holds the own flags of the AGENT. Thus one machine-wide
# value is wrong as soon as a second agent is used. These tests pin the key that
# fixes that. Most of all, they pin why it must be a key, not advice. A shell
# conditional in the user configuration cannot see DRAUGR_AGENT, because that
# layer is sourced before the project sets it.

@test "agent args: the per-agent key beats the generic one" {
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS=generic\nDRAUGR_AGENT_ARGS_CLAUDE=--continue\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--continue" ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT_ARGS]}" == *"via DRAUGR_AGENT_ARGS_CLAUDE"* ]]
}

@test "agent args: another agent's key is ignored" {
    printf 'DRAUGR_AGENT=codex\nDRAUGR_AGENT_ARGS=generic\nDRAUGR_AGENT_ARGS_CLAUDE=--continue\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = generic ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT_ARGS]}" != *"via"* ]]
}

@test "agent args: a replaced generic value and its origin are kept" {
    # The replacement overwrites the value AND its origin. Without this record,
    # no later code can tell a deliberate value for one agent from one that
    # threw a project value away. A user found this: a DRAUGR_AGENT_ARGS_CLAUDE
    # for the plugin seed turned off --continue in each repo on the machine,
    # and no command said so.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS=--continue\nDRAUGR_AGENT_ARGS_CLAUDE="--settings x"\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--settings x" ]
    [ "$DR_AGENT_ARGS_REPLACED" = "--continue" ]
    [ "$DR_AGENT_ARGS_REPLACED_BY" = DRAUGR_AGENT_ARGS_CLAUDE ]
    [ -n "$DR_AGENT_ARGS_REPLACED_FROM" ]
}

@test "agent args: with no replacement, nothing is recorded as dropped" {
    # Thus dr-doctor stays quiet in the usual case. A note on each run is
    # noise, and the replacement is the documented rule.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS=--continue\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--continue" ]
    [ -z "$DR_AGENT_ARGS_REPLACED_FROM" ]
    [ -z "$DR_AGENT_ARGS_REPLACED_BY" ]
}

@test "agent args: a per-agent key with no generic one is not a dropped value" {
    # The usual case for the plugin seed on a new machine. There is nothing to
    # warn about, because no value was lost.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS_CLAUDE="--settings x"\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--settings x" ]
    [ -z "$DR_AGENT_ARGS_REPLACED" ]
}

@test "agent args: unset falls through, empty does not" {
    # Unset means "nothing to say about codex", so the generic value applies.
    printf 'DRAUGR_AGENT=codex\nDRAUGR_AGENT_ARGS=generic\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = generic ]

    # Empty means "nothing FOR codex". That is a decision, and it must win.
    # ${!k+set} exists for this difference. It is also why these keys have no
    # built-in default. With a default, nobody can tell the two apart.
    printf 'DRAUGR_AGENT=codex\nDRAUGR_AGENT_ARGS=generic\nDRAUGR_AGENT_ARGS_CODEX=\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ -z "$DRAUGR_AGENT_ARGS" ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT_ARGS]}" == *"via DRAUGR_AGENT_ARGS_CODEX"* ]]
}

@test "agent args: the agent set by the PROJECT chooses the key" {
    # The purpose of the full feature. The user configuration cannot know which
    # agent is used, because it is sourced first. Thus the choice must happen
    # after all layers. A conditional in that file picks claude here.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT_ARGS_CLAUDE=--continue\nDRAUGR_AGENT_ARGS_CODEX=resume\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_AGENT=codex\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT_ARGS" = resume ]
}

@test "agent args: an agent whose name has a hyphen gets a legal key name" {
    [ "$(dr_agent_args_key docker-agent)" = DRAUGR_AGENT_ARGS_DOCKER_AGENT ]
    [ "$(dr_agent_args_key claude)" = DRAUGR_AGENT_ARGS_CLAUDE ]

    printf 'DRAUGR_AGENT=docker-agent\nDRAUGR_AGENT_ARGS=generic\nDRAUGR_AGENT_ARGS_DOCKER_AGENT=x\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = x ]
}

@test "agent args: every agent Draugr knows has a registered key" {
    # dr-config lists DR_KEYS, and the environment override in dr_load_config
    # walks it. If an agent is missing from it, its key silently works only from
    # a configuration file.
    local a k
    for a in "${DR_AGENTS[@]}"; do
        k=$(dr_agent_args_key "$a")
        case " ${DR_KEYS[*]} " in
            *" $k "*) ;;
            *) printf 'not in DR_KEYS: %s\n' "$k" >&2; return 1 ;;
        esac
    done
}

@test "agent args: the environment beats a config file, as for any key" {
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS_CLAUDE=--from-file\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    DRAUGR_AGENT_ARGS_CLAUDE=--from-env dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--from-env" ]
}

# --- a configuration Draugr could not read ----------------------------------
#
# dr_trust_check has always said that a file was not sourced. What it did not
# say is what that MEANS for the settings in it: the run carries on with the
# values of the layers BELOW, which are not "the safe values". They are
# the values of somebody else. Measured with a throwaway repo whose .draugr.conf asked for
# one mount, its own kit and DRAUGR_EXCLUSIVE=true, none of it trusted: what
# was in force was a different mount and a different kit from
# ~/.config/draugr/config, and exclusive=false from the built-in default. A
# different kit is a different set of network rules, and `dr-up` was going to
# build that mound.

# A repo whose .draugr.conf names boundary keys and is NOT trusted.
h6_repo() {
    local body=$1
    REPO=$(dr_make_win_repo h6) || return 1
    printf '%s' "$body" > "$REPO/.draugr.conf"
    cd "$REPO" || return 1
    export DR_MOCK_STATE=running
    return 0
}

@test "untrusted config: a command that acts refuses, and names the keys" {
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
DRAUGR_EXCLUSIVE=true
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act on a configuration Draugr could not read"* ]]
    # Each key, with the value in force and where that value came from. The
    # pair is the point: "not read" sounds like "no values".
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"DRAUGR_EXCLUSIVE"* ]]
    [[ "$output" == *"in force"* ]]
    [[ "$output" == *"built-in default"* ]]
    [[ "$output" == *"dr-trust"* ]]
}

@test "untrusted config: the create path refuses too" {
    # dr_context_create is dr-up and dr-init. D4's case exactly: a mound built
    # from a configuration Draugr could not read.
    h6_repo 'DRAUGR_KIT=.draugr/project-kit
' || skip "no writable Windows drive path"
    dr_load_common
    DR_PROG=dr-up
    run dr_context_create
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

@test "untrusted config: a command that only reports carries on, with the detail" {
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"

    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to act"* ]]
    # It still says everything. A command you run to see the state has to work
    # in the state you are looking at, and it has to describe it.
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"carries on"* ]]
}

@test "untrusted config: removing a mound is never blocked by it" {
    # D4, and the same reasoning as F09's "or destroying": a refusal here
    # leaves no way out but trusting a file you possibly do not want to trust.
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"

    run dr-rm --yes
    [[ "$output" != *"refusing to act"* ]]
    run dr-stop
    [[ "$output" != *"refusing to act"* ]]
}

@test "untrusted config: a query verb carries on where its command's other verbs do not" {
    h6_repo 'DRAUGR_EXCLUSIVE=true
' || skip "no writable Windows drive path"

    run dr-dep status
    [[ "$output" != *"refusing to act"* ]]
    run dr-dep claim
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

@test "untrusted config: a key that decides nothing about the boundary does not stop anything" {
    # The list is a filter, not "every key". DRAUGR_AGENT is wrong in a way
    # you see the moment the agent starts.
    h6_repo 'DRAUGR_AGENT=gemini
' || skip "no writable Windows drive path"

    run dr-scan
    [[ "$output" != *"refusing to act"* ]]
    # The old warning is still there: this adds detail, it replaces nothing.
    [[ "$output" == *"not trusted"* ]]
}

@test "untrusted config: an untrusted continue key stops a command that acts" {
    # DRAUGR_AGENT_CONTINUE writes an argument for the agent, which is what
    # puts the key beside it on the list. A session that resumes instead of
    # starting fresh also carries the instructions of a conversation that was
    # held under a configuration Draugr cannot see here.
    h6_repo 'DRAUGR_AGENT_CONTINUE=true
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
    [[ "$output" == *"DRAUGR_AGENT_CONTINUE"* ]]
}

@test "untrusted config: a key is matched whole, not as a prefix" {
    # The = is part of the pattern for exactly this. DRAUGR_DATA decides what
    # leaves this host and is on the list. DRAUGR_DATA_CHMOD is not on it, and
    # a `grep` without the = reports a line that assigns the longer key as if
    # it had assigned the shorter one.
    #
    # DRAUGR_KIT_STORE is the other direction: a longer key that IS on the
    # list, which must be reported under its own name.
    h6_repo 'DRAUGR_DATA_CHMOD=D755,F644
DRAUGR_KIT_STORE=/mnt/c/kits
' || skip "no writable Windows drive path"
    dr_load_common
    dr_load_config "$REPO"
    [[ " ${DR_UNTRUSTED_KEYS[*]} " != *" DRAUGR_DATA "* ]]
    [[ " ${DR_UNTRUSTED_KEYS[*]} " == *"DRAUGR_KIT_STORE "* ]]
}

@test "untrusted config: the export form of an assignment is found too" {
    h6_repo 'export DRAUGR_WIN_PUBLISH=9999
   DRAUGR_MOUNTS=/mnt/c/x
' || skip "no writable Windows drive path"
    dr_load_common
    dr_load_config "$REPO"
    [[ " ${DR_UNTRUSTED_KEYS[*]} " == *"DRAUGR_WIN_PUBLISH "* ]]
    [[ " ${DR_UNTRUSTED_KEYS[*]} " == *"DRAUGR_MOUNTS "* ]]
}

@test "untrusted config: both repo layers are read for keys" {
    h6_repo 'DRAUGR_MOUNTS=/mnt/c/x
' || skip "no writable Windows drive path"
    printf 'DRAUGR_WIN_PUBLISH=9999\n' > "$REPO/.draugr.local.conf"
    dr_load_common
    dr_load_config "$REPO"
    [[ " ${DR_UNTRUSTED_KEYS[*]} " == *"DRAUGR_MOUNTS "* ]]
    [[ " ${DR_UNTRUSTED_KEYS[*]} " == *"DRAUGR_WIN_PUBLISH "* ]]
}

@test "trusted config: nothing is reported and nothing is refused" {
    # The other half. A guard that fires on a normal project protects nothing,
    # because nobody keeps it.
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"
    dr_load_common
    dr_trust_add "$REPO/.draugr.conf"

    run dr-scan
    [[ "$output" != *"refusing to act"* ]]
    [[ "$output" != *"not trusted"* ]]
    [[ "$output" != *"in force"* ]]
}

# --- a mode is not always a permission --------------------------------------------------
#
# Hardening 5 of the security review: "Linux mode 600 and executable bits are
# not reliably enforced on every DrvFs configuration. Validate Windows ACLs for
# trusted state and keys, and document supported storage locations."
#
# MEASURED on the machine this was written on (tmp/h5-measure.log,
# tmp/h5-acl.log): under WSL 2 a Windows drive arrives as a 9p mount with no
# `metadata` option, and there chmod is not weakened. It is INERT: a file
# reports 777 before and after `chmod 600`, and a 644 file is still executable
# to the kernel. The file keeps what NTFS hands down instead, and a new file
# under C:\Temp inherits `Authenticated Users:(M)`: every authenticated account
# on the machine, with write.
#
# WHY IT MATTERS HERE and not only in the abstract: a line in the trust file is
# permission for Draugr to SOURCE a .draugr.conf, which is to run shell code
# without asking. Whoever can add a line decides that.
#
# None of these tests needs a Windows drive. dr_path_win is a pure function on
# the path text, so the branch that matters is reachable on the CI runner too.

@test "dr_private_why: a 600 file on a Linux file system is private" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 600 "$DR_TMP/trusted"
    run dr_private_why "$DR_TMP/trusted"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# The reason has to name the mode. "It is not private" sends somebody looking
# at the ACL of a file whose problem is one chmod.
@test "dr_private_why: the reason names the mode when the chmod did not take" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 644 "$DR_TMP/trusted"
    run dr_private_why "$DR_TMP/trusted"
    [ "$status" -eq 1 ]
    [[ "$output" == *"644"* ]]
    [[ "$output" == *"Draugr requires mode 600"* ]]
}

# THE CASE A MODE TEST ALONE MISSES. With `options = "metadata"` in
# /etc/wsl.conf the mode on a Windows drive reports 600 and still keeps nobody
# out, because a Linux mode binds Linux processes and a Windows process reads
# the NTFS permissions instead. So the path decides this, not the mode.
@test "dr_private_why: a path on a Windows drive is refused whatever the mode says" {
    run dr_private_why /mnt/c/Users/somebody/.config/draugr/trusted
    [ "$status" -eq 1 ]
    [[ "$output" == *"Windows drive"* ]]
    # And a path that is not on one is judged on its mode, so the test above is
    # not passing for the wrong reason.
    run dr_private_why "$DR_TMP/does-not-exist"
    [ "$status" -eq 1 ]
    [[ "$output" != *"Windows drive"* ]]
}

# HOME ITSELF CAN BE A LINK onto a Windows drive, and then the path as written
# says nothing about where the bytes are. readlink -m answers for a link whose
# target does not exist, where -f fails, so this needs no Windows drive either.
@test "dr_private_why: a link onto a Windows drive is refused too" {
    ln -s /mnt/d/elsewhere/trusted "$DR_TMP/linked"
    run dr_private_why "$DR_TMP/linked"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Windows drive"* ]]
}

# "I could not read the mode" and "the mode is 777" are different things to go
# and look at, and neither one of them is "it is private".
@test "dr_private_why: a mode that cannot be read is not private either" {
    run dr_private_why "$DR_TMP/no-such-file"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not be read"* ]]
}

@test "dr_private_file: it chmods first, and says nothing when that worked" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 644 "$DR_TMP/trusted"
    run dr_private_file "$DR_TMP/trusted" 'the fixture'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(stat -c %a "$DR_TMP/trusted")" = 600 ]
}

# Nothing calls chmod and walks away any more. The message names the file,
# because the caller knows which file it meant and the reader does not.
@test "dr_private_file: it warns, names the file and returns 1 when it did not" {
    run dr_private_file /mnt/c/nowhere/trusted 'the trust file'
    [ "$status" -eq 1 ]
    [[ "$output" == *"the trust file is not private"* ]]
    [[ "$output" == *"/mnt/c/nowhere/trusted"* ]]
    [[ "$output" == *"Windows drive"* ]]
    # The cure, which is the same sentence everywhere it is needed.
    [[ "$output" == *"DRAUGR_CONFIG_HOME"* ]]
}

# The wiring, judged where it is used rather than only where it is defined.
# dr_private_why is redefined here because the failing case needs a file system
# that the CI runner does not have, and the question is the seam.
@test "dr_trust_add: the trust file is left private, and a failure to be is said out loud" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=codex\n' > "$repo/.draugr.conf"
    run dr_trust_add "$repo/.draugr.conf"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(stat -c %a "$DRAUGR_CONFIG_HOME/trusted")" = 600 ]

    dr_private_why() { printf 'it is on a Windows drive, where Linux file permissions cannot restrict Windows processes'; return 1; }
    run dr_trust_add "$repo/.draugr.conf"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the trust file is not private"* ]]
    # And it says what that costs, which is the whole reason the file exists.
    [[ "$output" == *"not a decision only you can make"* ]]
}

# --- a key that was renamed is not read, and Draugr says so ------------------
#
# WHY THIS MECHANISM EXISTS. Nothing in Draugr reports an unknown DRAUGR_* key.
# Measured in the 0.12.0 cycle: with the installed copy one version behind,
# DRAUGR_AGENT_CONTINUE=true was accepted, did nothing, and exited 0 -- no row
# in dr-config, no warning. So renaming a key would silently drop the setting
# from every project on every machine, and a mound would come up with no
# published port and nothing to say why.
#
# DR_KEYS_RETIRED IS EMPTY IN THIS RELEASE, on purpose: the mechanism lands and
# is proven before any key is retired. These tests therefore drive it with a
# fixture entry. What is under test is the mechanism, not a particular key.

retired_fixture() {
    DR_KEYS_RETIRED=(
        [DRAUGR_OLD_TEST]="DRAUGR_AGENT|it did the old thing, so DRAUGR_AGENT is the same thing."
    )
}

@test "retired key: a config that names one is refused, with the file and the new key" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" = "$repo/.draugr.conf" ]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -ne 0 ]
    [[ "$output" == *"were renamed"* ]]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
    # The headline, so that deleting it is a failure and not just a blank line.
    [[ "$output" == *"names a renamed key"* ]]
    [[ "$output" == *".draugr.conf"* ]]
    # The name to use, and the sentence that says which one and why.
    [[ "$output" == *"use DRAUGR_AGENT"* ]]
    [[ "$output" == *"same thing"* ]]
}

# SET-NESS, NOT EMPTINESS. `DRAUGR_OLD_TEST=` in a file is still a reader who
# believes that line does something, and the refusal is about that belief.
@test "retired key: an empty value is refused too" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ -n "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]
}

# A value that was exported must not be blamed on a file. After a file is
# sourced the two look identical, which is why the scan runs before sourcing.
@test "retired key: one from the environment is not blamed on a file" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    # THERE MUST BE LAYERS TO SOURCE. Sourcing a file does not unset a variable
    # the environment already set, so a scan that asks only "is it set now"
    # re-attributes it to every layer in turn. With no file present there is
    # nothing to do that, and this test passed while the code was wrong.
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_AGENT=gemini\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"

    DRAUGR_OLD_TEST=5173
    dr_load_config "$repo"
    [ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" = "the environment" ]
    # And the layers really were read, or the test proves nothing again.
    [ "$DRAUGR_AGENT" = gemini ]
}

# FIRST WINS, unlike DR_ORIGIN for a live key. Any place that really sets the
# key is a correct answer, and first-wins is what keeps an exported value from
# being blamed on a file. The broader layer is named first, and the next run
# names the next one.
@test "retired key: the layer named is the first one that set it" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=1\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_OLD_TEST=2\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"/config" ]]
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" != *".draugr.conf" ]]
}

# A SKIPPED LAYER IS THE CASE THE RENAME LOST. Before the rename these keys
# were in DR_KEYS_BOUNDARY, so an untrusted file that named one was reported and
# the gate stopped. They are now in neither list, and the scan that records a
# retired key asks whether the VARIABLE is set -- which a file nobody sourced
# can never make true. So the file was passed over in silence and the machine
# configuration decided what the mound may reach.
@test "retired key: one in a file Draugr did not read is still refused" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    # Deliberately NOT trusted: that is the whole case.
    dr_load_config "$repo"

    [ -n "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"$repo/.draugr.conf"* ]]
    # And it says the file was not read, so the reader is not sent to edit a
    # line that Draugr never looked at without being told why.
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"did not read"* ]]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -ne 0 ]
    [[ "$output" == *"names a renamed key"* ]]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
}

# The same anchor as the boundary scan, for the same reason: a commented
# example sets nothing, so it must stop nothing. A guard that fires on every
# shipped config.example is a guard somebody turns off.
@test "retired key: a commented one in an unread file stops nothing" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf '#DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ -z "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [[ "$output" != *"renamed"* ]]
}

# First-wins has to hold across the two scans as well, or the file that is
# named is the one the reader cannot edit the value in.
@test "retired key: an unread file does not take the origin from a layer that set it" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=1\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_OLD_TEST=2\n' > "$repo/.draugr.conf"
    # The project file is not trusted, so it is scanned as text, not sourced.
    dr_load_config "$repo"
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"/config" ]]
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" != *"did not read"* ]]
}

# The same exemption as every other configuration problem, through the one
# function that owns that list. A command you run to see the state has to work
# in the state you are looking at, and it still has to describe it.
@test "retired key: a command that only reports carries on, and still says it" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"

    DR_PROG=dr-status
    run dr_config_require_resolved
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
    [[ "$output" == *"carries on"* ]]
}

# The other half: a guard that fires on an ordinary project protects nothing,
# because nobody keeps it.
@test "retired key: an ordinary config is not touched by any of this" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_AGENT=codex\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "${#DR_RETIRED_FROM[@]}" -eq 0 ]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -eq 0 ]
    [[ "$output" != *"renamed"* ]]
}

# A STRUCTURAL GUARD ON THE MAP ITSELF, which passes while it is empty and
# starts earning its keep the moment a key is retired. A replacement that is
# not a real key sends the reader to a name that does nothing either, and a
# name that is both live and retired means the refusal fires on a working key.
@test "retired key: every replacement names a live key, and no key is both" {
    local old new bad=0
    for old in "${!DR_KEYS_RETIRED[@]}"; do
        new=${DR_KEYS_RETIRED[$old]%%|*}
        case " ${DR_KEYS[*]} " in
            *" $new "*) ;;
            *) printf '%s points at %s, which is not in DR_KEYS\n' "$old" "$new"; bad=1 ;;
        esac
        case " ${DR_KEYS[*]} " in
            *" $old "*) printf '%s is retired and still live\n' "$old"; bad=1 ;;
        esac
        # The sentence is optional, the key is not.
        [ -n "$new" ] || { printf '%s names no replacement\n' "$old"; bad=1; }
    done
    [ "$bad" -eq 0 ]
}
