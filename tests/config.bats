#!/usr/bin/env bats
# Tests for configuration order, where each value came from, and trust.

load helper

setup()    { dr_test_setup; dr_load_common; }
teardown() { dr_test_teardown; }

@test "uses defaults when no configuration exists" {
    dr_load_config
    [ "$DRAUGR_AGENT" = claude ]
    [ "$DRAUGR_REMOTE" = draugr ]
    [ "$DRAUGR_CLONE" = true ]
    [ "${DR_ORIGIN[DRAUGR_AGENT]}" = "built-in default" ]
}

@test "the Node kit is on by default" {
    # tests/kits.bats sets DRAUGR_NODE_AUTO for each of its own tests,
    # because _dr_defaults runs here and not when common.sh is sourced.
    # This is the one place the built-in value itself is checked.
    dr_load_config
    [ "$DRAUGR_NODE_AUTO" = true ]
    [ "${DR_ORIGIN[DRAUGR_NODE_AUTO]}" = "built-in default" ]
}

@test "user configuration replaces defaults" {
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT" = codex ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *"/config" ]]
}

@test "project configuration replaces user configuration" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=codex\n'  > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = devin ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *".draugr.conf" ]]
}

@test "local project configuration replaces shared project configuration" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n'   > "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=opencode\n' > "$repo/.draugr.local.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.local.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = opencode ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT]}" == *".draugr.local.conf" ]]
}

@test "environment values replace values from files" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    DRAUGR_AGENT=droid
    dr_load_config "$repo"
    [ "$DRAUGR_AGENT" = droid ]
    [ "${DR_ORIGIN[DRAUGR_AGENT]}" = environment ]
}

@test "a flag replaces an environment value" {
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

@test "uses the checked-out branch by default" {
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

@test "skips an untrusted project configuration" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    # Leave the file untrusted so Draugr skips it.
    dr_load_config "$repo" 2>/dev/null
    [ "$DRAUGR_AGENT" = claude ]
}

@test "loads a project configuration after trust" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -ne 0 ]
    dr_trust_add "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -eq 0 ]
}

@test "editing a trusted config revokes trust" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=devin\nDRAUGR_CLONE=false\n' > "$repo/.draugr.conf"
    run dr_trust_is_trusted "$repo/.draugr.conf"
    [ "$status" -ne 0 ]
}

# --- reporting a layer that was skipped ---------------------------------------
#
# A skipped file can leave the table looking like the default
# configuration. Keep the warning visible below the table.

@test "DR_UNTRUSTED names the layer that was skipped" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_load_config "$repo" 2>/dev/null
    [ "${#DR_UNTRUSTED[@]}" -eq 1 ]
    [ "${DR_UNTRUSTED[0]}" = "$repo/.draugr.conf" ]
}

@test "DR_UNTRUSTED is empty when every layer is trusted" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "${#DR_UNTRUSTED[@]}" -eq 0 ]
}

@test "DR_UNTRUSTED does not accumulate across loads" {
    # Load again in the same process to check that the list resets.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_load_config "$repo" 2>/dev/null
    dr_load_config "$repo" 2>/dev/null
    [ "${#DR_UNTRUSTED[@]}" -eq 1 ]
}

@test "dr-config: reports the skipped file below the table" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config
    [[ "${lines[${#lines[@]}-1]}" == *"dr-trust"* ]]
    [[ "$output" == *"Draugr skipped 1 configuration file"* ]]
    [[ "$output" == *"$repo/.draugr.conf"* ]]
}

@test "dr-config: counts skipped files and exits 0" {
    # Keep the report usable in a pipe with exit status 0.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n'  > "$repo/.draugr.conf"
    printf 'DRAUGR_AGENT=codex\n'   > "$repo/.draugr.local.conf"
    cd "$repo"
    run dr-config
    [ "$status" -eq 0 ]
    [[ "$output" == *"Draugr skipped 2 configuration files"* ]]
}

@test "dr-config: omits the warning when no files were skipped" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    cd "$repo"
    run dr-config
    [[ "$output" != *"Draugr skipped"* ]]
}

@test "dr-config --changed: reports skipped files" {
    # A skipped file can leave --changed empty. Keep the warning in that view.
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config --changed
    [[ "$output" == *"Draugr skipped 1 configuration file"* ]]
}

@test "dr-config --files: an untrusted file is marked as not sourced" {
    repo=$(dr_make_repo)
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    cd "$repo"
    run dr-config --files
    [[ "$output" == *"No. Read the file, then run dr-trust."* ]]
}

@test "the user's own config needs no trust" {
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    run dr_trust_check "$DRAUGR_CONFIG_HOME/config"
    [ "$status" -eq 0 ]
}

@test "replaces the hash when the user trusts a new version of the file" {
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
# Choose the per-agent arguments after all configuration layers. A
# conditional in the user configuration cannot see the agent set by the project
# because Draugr reads the project file later.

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
    # Keep the general value and its origin before replacing them. This
    # lets dr-doctor explain why a per-agent plugin setting dropped the
    # project --continue flag.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS=--continue\nDRAUGR_AGENT_ARGS_CLAUDE="--settings x"\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--settings x" ]
    [ "$DR_AGENT_ARGS_REPLACED" = "--continue" ]
    [ "$DR_AGENT_ARGS_REPLACED_BY" = DRAUGR_AGENT_ARGS_CLAUDE ]
    [ -n "$DR_AGENT_ARGS_REPLACED_FROM" ]
}

@test "agent args: with no replacement, nothing is recorded as dropped" {
    # The usual case has no override for dr-doctor to report.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS=--continue\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--continue" ]
    [ -z "$DR_AGENT_ARGS_REPLACED_FROM" ]
    [ -z "$DR_AGENT_ARGS_REPLACED_BY" ]
}

@test "agent args: records no replacement when the general key is unset" {
    # A per-agent value can exist without replacing any arguments.
    printf 'DRAUGR_AGENT=claude\nDRAUGR_AGENT_ARGS_CLAUDE="--settings x"\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = "--settings x" ]
    [ -z "$DR_AGENT_ARGS_REPLACED" ]
}

@test "agent args: an unset key uses the general value and an empty key clears it" {
    # Use the general value if the per-agent key is unset.
    printf 'DRAUGR_AGENT=codex\nDRAUGR_AGENT_ARGS=generic\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ "$DRAUGR_AGENT_ARGS" = generic ]

    # A set but empty key gives Codex no configured arguments.
    # ${!k+set} distinguishes it from an unset key.
    printf 'DRAUGR_AGENT=codex\nDRAUGR_AGENT_ARGS=generic\nDRAUGR_AGENT_ARGS_CODEX=\n' \
        > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config
    [ -z "$DRAUGR_AGENT_ARGS" ]
    [[ "${DR_ORIGIN[DRAUGR_AGENT_ARGS]}" == *"via DRAUGR_AGENT_ARGS_CODEX"* ]]
}

@test "agent args: the project agent selects the key" {
    # Select the per-agent key after the project sets DRAUGR_AGENT.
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
    # DR_KEYS controls the listing and the environment override. A missing
    # entry would make the key work only from a configuration file.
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
# When Draugr skips a project file, it retains values from earlier
# layers. In a test, that left a different mount and kit active and
# used the default exclusive=false. Check that the warning names the
# values that would apply.

# Create an untrusted repository file with keys that control access.
h6_repo() {
    local body=$1
    REPO=$(dr_make_win_repo h6) || return 1
    printf '%s' "$body" > "$REPO/.draugr.conf"
    cd "$REPO" || return 1
    export DR_MOCK_STATE=running
    return 0
}

@test "untrusted config: the keys that move code and conversations are guarded" {
    # DRAUGR_AUTO_MERGE and DRAUGR_AUTO_SEND can put an agent's commits in
    # your tree, DRAUGR_SEND_MERGE can merge yours inside the mound, and the
    # two memory keys decide whether whole conversations leave it. A project
    # that turns any of them off must not be overruled by a file Draugr
    # skipped: that is how a skipped file moves a host branch, or copies
    # conversations the project had asked to keep in the mound.
    h6_repo 'DRAUGR_AUTO_MERGE=off
DRAUGR_AUTO_SEND=false
DRAUGR_SEND_MERGE=false
DRAUGR_MEM_SYNC=manual
DRAUGR_MEM_TRANSCRIPTS=none
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_AUTO_MERGE"* ]]
    [[ "$output" == *"DRAUGR_AUTO_SEND"* ]]
    [[ "$output" == *"DRAUGR_SEND_MERGE"* ]]
    [[ "$output" == *"DRAUGR_MEM_SYNC"* ]]
    [[ "$output" == *"DRAUGR_MEM_TRANSCRIPTS"* ]]
}

@test "untrusted config: stops an action and names the guarded keys" {
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
DRAUGR_EXCLUSIVE=true
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act on a configuration Draugr could not read"* ]]
    # Show each key with the effective value and its source.
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"DRAUGR_EXCLUSIVE"* ]]
    [[ "$output" == *"in force"* ]]
    [[ "$output" == *"built-in default"* ]]
    [[ "$output" == *"dr-trust"* ]]
}

@test "untrusted config: stops mound creation" {
    # Check the path that both dr-up and dr-init use to create a mound.
    h6_repo 'DRAUGR_KIT=.draugr/project-kit
' || skip "no writable Windows drive path"
    dr_load_common
    DR_PROG=dr-up
    run dr_context_create
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

@test "untrusted config: reports the skipped file and continues" {
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"

    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to act"* ]]
    # Keep the warning in a report that can run with a skipped file.
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"can continue without these settings"* ]]
}

@test "untrusted config: allows removal" {
    # Allow removal without asking the user to trust that file.
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"

    run dr-rm --yes
    [[ "$output" != *"refusing to act"* ]]
    run dr-stop
    [[ "$output" != *"refusing to act"* ]]
}

@test "untrusted config: allows the query action" {
    h6_repo 'DRAUGR_EXCLUSIVE=true
' || skip "no writable Windows drive path"

    run dr-dep status
    [[ "$output" != *"refusing to act"* ]]
    run dr-dep claim
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

@test "untrusted config: a key outside the guarded list allows the command to run" {
    # Use a key that does not control access. DRAUGR_AGENT now selects the
    # plugin library.
    h6_repo 'DRAUGR_MEMORY=8g
' || skip "no writable Windows drive path"

    run dr-scan
    [[ "$output" != *"refusing to act"* ]]
    # Check that the general skipped-file warning still appears.
    [[ "$output" == *"not trusted"* ]]
}

# These keys control the library mount and plugin installation. Skipping a
# file can restore the default of automatic installation.
@test "untrusted config: dr-scan stops if Draugr skips DRAUGR_PLUGIN_AUTO" {
    h6_repo 'DRAUGR_PLUGIN_AUTO=false
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
    [[ "$output" == *"DRAUGR_PLUGIN_AUTO"* ]]
}

@test "untrusted config: dr-scan stops if Draugr skips DRAUGR_PLUGIN_STORE" {
    h6_repo 'DRAUGR_PLUGIN_STORE=/mnt/c/elsewhere
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

@test "untrusted config: dr-scan stops if Draugr skips DRAUGR_AGENT" {
    h6_repo 'DRAUGR_AGENT=codex
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
}

# If Draugr skips a file that sets DRAUGR_CRED_CARRY=off, the default can
# restore an unwanted session. This key must stop commands that act on the
# configuration.
@test "untrusted config: dr-scan stops if Draugr skips DRAUGR_CRED_CARRY" {
    h6_repo 'DRAUGR_CRED_CARRY=off
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
    [[ "$output" == *"DRAUGR_CRED_CARRY"* ]]
}

@test "untrusted config: an untrusted continue key stops a command that acts" {
    # This key can resume an agent session with earlier instructions, so
    # Draugr guards commands that act on it when its source is untrusted.
    h6_repo 'DRAUGR_AGENT_CONTINUE=true
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
    [[ "$output" == *"DRAUGR_AGENT_CONTINUE"* ]]
}

@test "untrusted config: matches the whole key name" {
    # Match the equals sign so DRAUGR_DATA_CHMOD does not count as
    # DRAUGR_DATA. Match DRAUGR_KIT_STORE under its own name.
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

@test "trusted config: loads and runs without a warning" {
    # A trusted file should load and let the command proceed.
    h6_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"
    dr_load_common
    dr_trust_add "$REPO/.draugr.conf"

    run dr-scan
    [[ "$output" != *"refusing to act"* ]]
    [[ "$output" != *"not trusted"* ]]
    [[ "$output" != *"in force"* ]]
}

# --- Private files on Windows and WSL -----------------------------------------
#
# Hardening 5 documents the limit of Linux modes on Windows paths.
# The test machine mounted Windows files through 9p without metadata.
# A file still reported mode 777 after chmod 600, and C:\Temp gave
# Authenticated Users:(M) to a new file. See tmp/h5-measure.log and
# tmp/h5-acl.log.
#
# A writable trust record can approve shell code from .draugr.conf.
# Use the path tests on CI without a Windows drive.

@test "dr_private_why: a 600 file on a Linux file system is private" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 600 "$DR_TMP/trusted"
    run dr_private_why "$DR_TMP/trusted"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# Include the mode so the reader can identify why the file is unsafe.
@test "dr_private_why: reports permissions that are too broad" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 644 "$DR_TMP/trusted"
    run dr_private_why "$DR_TMP/trusted"
    [ "$status" -eq 1 ]
    [[ "$output" == *"644"* ]]
    [[ "$output" == *"Draugr requires mode 600"* ]]
}

# WSL can report mode 600 with the metadata option. Windows programs
# still use NTFS permissions, so check the resolved location too.
@test "dr_private_why: a path on a Windows drive is refused whatever the mode says" {
    run dr_private_why /mnt/c/Users/somebody/.config/draugr/trusted
    [ "$status" -eq 1 ]
    [[ "$output" == *"Windows drive"* ]]
    # On a Linux filesystem, judge the actual mode.
    run dr_private_why "$DR_TMP/does-not-exist"
    [ "$status" -eq 1 ]
    [[ "$output" != *"Windows drive"* ]]
}

# Resolve links in the full path, including any home link. readlink -m
# works when the target is missing, so the test needs no Windows drive.
@test "dr_private_why: a link onto a Windows drive is refused too" {
    ln -s /mnt/d/elsewhere/trusted "$DR_TMP/linked"
    run dr_private_why "$DR_TMP/linked"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Windows drive"* ]]
}

# Report an unreadable mode separately from a mode that allows access.
@test "dr_private_why: reports an unreadable mode" {
    run dr_private_why "$DR_TMP/no-such-file"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not be read"* ]]
}

@test "dr_private_file: sets private permissions and succeeds quietly" {
    printf 'x\n' > "$DR_TMP/trusted"
    chmod 644 "$DR_TMP/trusted"
    run dr_private_file "$DR_TMP/trusted" 'the fixture'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(stat -c %a "$DR_TMP/trusted")" = 600 ]
}

# Check the updated mode and name the file if the repair failed.
@test "dr_private_file: reports the file and returns 1 when it cannot make it private" {
    run dr_private_file /mnt/c/nowhere/trusted 'the trust file'
    [ "$status" -eq 1 ]
    [[ "$output" == *"the trust file is not private"* ]]
    [[ "$output" == *"/mnt/c/nowhere/trusted"* ]]
    [[ "$output" == *"Windows drive"* ]]
    # Make sure that the hint explains how to fix the path.
    [[ "$output" == *"DRAUGR_CONFIG_HOME"* ]]
}

# Exercise the failure in the caller. Replace dr_private_why here
# because CI lacks the filesystem that would fail the check.
@test "dr_trust_add: keeps the trust file private and reports a failure" {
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
    # Report that other writers can approve a configuration.
    [[ "$output" == *"Anyone who can edit the trust file can approve configurations"* ]]
}

# --- Retired configuration keys ----------------------------------------------
#
# An older version accepted DRAUGR_AGENT_CONTINUE=true without using it.
# Report retired keys so an old configuration cannot silently lose a
# value such as its published port. Use a fixture entry to exercise the
# lookup without depending on a particular retired key.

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
    [[ "$output" == *"renamed setting(s) in this configuration"* ]]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
    # Check the label that identifies the retired key.
    [[ "$output" == *"the configuration uses renamed settings"* ]]
    [[ "$output" == *".draugr.conf"* ]]
    # Check the replacement key and the reason.
    [[ "$output" == *"use DRAUGR_AGENT"* ]]
    [[ "$output" == *"same thing"* ]]
}

# An empty assignment still names a retired key.
@test "retired key: an empty value is refused too" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ -n "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]
}

# Record the environment before sourcing files so the report gives
# the right origin.
@test "retired key: keeps an environment value attributed to the environment" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    # Include a configuration file. A broken scan could blame it for a
    # variable that the environment set first.
    printf 'DRAUGR_AGENT=codex\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_AGENT=devin\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"

    DRAUGR_OLD_TEST=5173
    dr_load_config "$repo"
    [ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" = "the environment" ]
    # Make sure that the loader read the fixture configuration.
    [ "$DRAUGR_AGENT" = devin ]
}

# Name the first source that sets the retired key. After the user
# fixes it, a later run can report the next source.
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

# Scan skipped files as text for retired keys. A variable scan alone
# misses them because Bash never sources those files.
@test "retired key: stops for an assignment in a skipped file" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    # Leave the project file untrusted for this test.
    dr_load_config "$repo"

    [ -n "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"$repo/.draugr.conf"* ]]
    # Make sure that the warning explains why Draugr skipped the file.
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"did not read"* ]]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -ne 0 ]
    [[ "$output" == *"the configuration uses renamed settings"* ]]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
}

# Ignore commented examples because they assign no value.
@test "retired key: ignores a comment in a skipped file" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf '#DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ -z "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]+set}" ]

    DR_PROG=dr-up
    run dr_config_require_resolved
    [[ "$output" != *"renamed"* ]]
}

# Keep the earlier origin when the text scan finds a second assignment.
@test "retired key: a skipped file keeps the earlier source" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=1\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_OLD_TEST=2\n' > "$repo/.draugr.conf"
    # Draugr reads this file as text because it is untrusted.
    dr_load_config "$repo"
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" == *"/config" ]]
    [[ "${DR_RETIRED_FROM[DRAUGR_OLD_TEST]}" != *"did not read"* ]]
}

# A report must show the retired key while it loads the other values.
@test "retired key: a report names the key and carries on" {
    local repo; repo=$(dr_make_repo)
    retired_fixture
    printf 'DRAUGR_OLD_TEST=5173\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"

    DR_PROG=dr-status
    run dr_config_require_resolved
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_OLD_TEST"* ]]
    [[ "$output" == *"can continue without these settings"* ]]
}

# A configuration without retired keys continues normally.
@test "retired key: a current configuration continues normally" {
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

# Check each retired key and its replacement. A suggested key must
# exist, and a retired key must not also be active.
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
        # Require the replacement key. Leave its explanation optional.
        [ -n "$new" ] || { printf '%s names no replacement\n' "$old"; bad=1; }
    done
    [ "$bad" -eq 0 ]
}


# Reject unknown names before the user saves a typo and tries to create a
# mound.

@test "agent name: an unknown agent stops commands that make changes" {
    printf 'DRAUGR_AGENT=hermer-local\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -ne 0 ]
    [[ "$output" == *"a name this host cannot run"* ]]
    [[ "$output" == *"did you mean: hermes-local"* ]]
    # The file that supplied it, because the name can come from any layer.
    [[ "$output" == *"/config"* ]]
}

@test "agent name: reporting commands continue after an unknown agent warning" {
    printf 'DRAUGR_AGENT=hermer-local\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config

    DR_PROG=dr-status
    run dr_config_require_resolved
    [ "$status" -eq 0 ]
    # Reporting commands must show the error and the suggested spelling even
    # when they skip other hints.
    [[ "$output" == *"a name this host cannot run"* ]]
    [[ "$output" == *"did you mean: hermes-local"* ]]
}

@test "agent name: accepts a supported agent without a warning" {
    printf 'DRAUGR_AGENT=hermes-local\n' > "$DRAUGR_CONFIG_HOME/config"
    dr_load_config

    DR_PROG=dr-up
    run dr_config_require_resolved
    [ "$status" -eq 0 ]
    [[ "$output" != *"cannot run"* ]]
}
