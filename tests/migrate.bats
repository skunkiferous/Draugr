#!/usr/bin/env bats
# dr-migrate: renaming the retired keys in configuration files that already exist.
#
# The refusal in dr_config_require_resolved handles one reader with one project.
# This command exists for a machine that already has twenty, and the thing it
# must never do is more than it was asked: it renames a key on the line that
# assigns it, and it leaves everything else -- values, comments, spacing, the
# file's mode, the commit -- exactly as it was.

load helper

setup() {
    dr_test_setup
    dr_load_common
    cd "$DR_TMP" || return 1
}
teardown() { dr_test_teardown; }

# A repo with a config, outside the trust record unless a test adds it.
mig_repo() {
    local name=$1 body=$2 r
    r=$(dr_make_win_repo "$name") || return 1
    printf '%s' "$body" > "$r/.draugr.conf"
    printf '%s' "$r"
}

# --- finding the files ------------------------------------------------------

@test "dr-migrate --scan: finds a retired key in the repository you stand in" {
    local r
    r=$(mig_repo scanhere 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_HOST_PORTS=\"11435\""* ]]
    [[ "$output" == *DRAUGR_WSL_REACH* ]]
    # --scan writes nothing.
    grep -qF 'DRAUGR_HOST_PORTS="11435"' "$r/.draugr.conf"
}

@test "dr-migrate --scan: finds a file through the trust record, from elsewhere" {
    # The claim that makes this command useful on a real machine: the trust
    # record holds the path of every config file ever accepted, so a project you
    # are not standing in is still found. Without this the command would only
    # ever fix the directory you remembered to run it in.
    local r
    r=$(mig_repo trusted1 'DRAUGR_PORTS="8000:8000"
') || return 1
    dr_trust_add "$r/.draugr.conf"
    cd "$DR_TMP" || return 1          # NOT in that repo

    run dr-migrate --scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"$r/.draugr.conf"* ]]
    [[ "$output" == *"DRAUGR_PORTS=\"8000:8000\""* ]]
}

@test "dr-migrate --scan: finds a repo through an export marker's repo line" {
    # The memory store's directory name cannot be reversed into a path: / \ and
    # : all become -, and a real hyphen is spelled the same way. The marker
    # inside records the path, so the command reads it instead of guessing.
    local r
    r=$(mig_repo marked 'DRAUGR_HOST_PORTS="11434"
') || return 1
    # dr_test_setup redirects the config home, not the memory store.
    export DRAUGR_MEM_STORE="$DR_TMP/memstore"
    mkdir -p "$DRAUGR_MEM_STORE/c--some-key/claude/memory"
    printf 'repo:    %s\n' "$r" > "$DRAUGR_MEM_STORE/c--some-key/claude/memory/.draugr-export"
    cd "$DR_TMP" || return 1

    run dr-migrate --scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"$r/.draugr.conf"* ]]
}

@test "dr-migrate --scan: a relative path in the trust record is not resolved here" {
    # A trust record can hold a relative path, written by a command that ran in
    # some other directory. Resolving it against THIS directory would report, or
    # worse edit, a different file that happens to sit at the same relative spot.
    mkdir -p "$DR_TMP/sub"
    printf 'DRAUGR_HOST_PORTS="11435"\n' > "$DR_TMP/sub/.draugr.conf"
    printf 'deadbeef  sub/.draugr.conf\n' >> "$DRAUGR_CONFIG_HOME/trusted"
    cd "$DR_TMP" || return 1

    run dr-migrate --scan
    [ "$status" -eq 0 ]
    [[ "$output" != *"sub/.draugr.conf"* ]]
}

@test "dr-migrate --scan: says the list is what Draugr can see, not what exists" {
    # Draugr keeps no registry of projects. A command that implies it found them
    # all teaches the reader to stop looking.
    cd "$DR_TMP" || return 1
    run dr-migrate --scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"not every project you have"* ]]
}

# --- what it changes --------------------------------------------------------

@test "dr-migrate: renames the key and nothing else on the line" {
    local r
    r=$(mig_repo keeprest '# the dev server
DRAUGR_PORTS="5173:5173 8080:8080"   # two of them
DRAUGR_AGENT=claude
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    # The value, the spacing before the trailing comment, and the comment.
    grep -qF 'DRAUGR_WIN_PUBLISH="5173:5173 8080:8080"   # two of them' "$r/.draugr.conf"
    # Every other line survives.
    grep -qxF '# the dev server' "$r/.draugr.conf"
    grep -qxF 'DRAUGR_AGENT=claude' "$r/.draugr.conf"
    ! grep -q DRAUGR_PORTS "$r/.draugr.conf"
}

@test "dr-migrate: the old key did WSL, so that is what it becomes" {
    local r
    r=$(mig_repo splitkey 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    grep -qF 'DRAUGR_WSL_REACH="11435"' "$r/.draugr.conf"
    # And the one thing it cannot decide is said out loud, because anyone who
    # has been fighting the forge wanted Windows and never had it.
    [[ "$output" == *DRAUGR_WIN_REACH* ]]
}

@test "dr-migrate: renames a commented example too" {
    # Nothing refuses for a commented key and nothing reports one either, so the
    # shipped template keeps teaching a key that is read by nothing.
    local r
    r=$(mig_repo commented '#DRAUGR_HOST_PORTS="11434"
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    grep -qxF '#DRAUGR_WSL_REACH="11434"' "$r/.draugr.conf"
}

@test "dr-migrate: a file that USES the key as a value is reported, never edited" {
    local r before
    r=$(mig_repo selfref 'DRAUGR_HOST_PORTS="11435"
DRAUGR_MODEL_URL="$DRAUGR_HOST_PORTS"
') || return 1
    before=$(cat "$r/.draugr.conf")
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"as a VALUE"* ]]
    [ "$(cat "$r/.draugr.conf")" = "$before" ]
}

@test "dr-migrate: a mention on a line of code leaves the file alone" {
    # Not an assignment and not a comment. Renaming the assignment above it
    # would leave this line reading a key that nothing sets.
    local r before
    r=$(mig_repo codemention 'DRAUGR_HOST_PORTS="11435"
[ -n "$DR_X" ] || unset DRAUGR_HOST_PORTS
') || return 1
    before=$(cat "$r/.draugr.conf")
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"as a VALUE"* ]]
    [ "$(cat "$r/.draugr.conf")" = "$before" ]
}

@test "dr-migrate: an English mention in a comment is listed, not rewritten" {
    # Nearly every real configuration has one of these, from the shipped
    # template, so refusing the file over it would refuse the whole machine. And
    # a sentence is not a key: rewriting one that records the old name on
    # purpose would make it false.
    local r
    r=$(mig_repo prose 'DRAUGR_HOST_PORTS="11435"
# a bare port must also be in DRAUGR_HOST_PORTS above
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    grep -qF 'DRAUGR_WSL_REACH="11435"' "$r/.draugr.conf"
    grep -qxF '# a bare port must also be in DRAUGR_HOST_PORTS above' "$r/.draugr.conf"
    [[ "$output" == *"English comment"* ]]
}

@test "dr-migrate: a file with no retired key is left alone and says so" {
    local r
    r=$(mig_repo clean 'DRAUGR_WSL_REACH="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"no configuration file names a retired key"* ]]
}

@test "dr-migrate: a second run finds nothing to do" {
    local r
    r=$(mig_repo twice 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    run dr-migrate --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"no configuration file names a retired key"* ]]
}

@test "dr-migrate --dry-run: shows the removed line and writes nothing" {
    # This project verifies a scripted edit by the lines it REMOVED, not by the
    # block it inserted, so that is what the preview shows.
    local r
    r=$(mig_repo dry 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *'- DRAUGR_HOST_PORTS="11435"'* ]]
    [[ "$output" == *'+ DRAUGR_WSL_REACH="11435"'* ]]
    [[ "$output" == *"nothing was written"* ]]
    grep -qF 'DRAUGR_HOST_PORTS="11435"' "$r/.draugr.conf"
}

# --- trust ------------------------------------------------------------------

@test "dr-migrate: a file that was trusted is trusted again" {
    # Editing a .draugr.conf drops its trust, and the next dr-up then refuses --
    # a migration that leaves every project refusing has moved the problem. The
    # only change made is a key name, so there is nothing new to review. That is
    # the same reason dr-init trusts what Draugr itself wrote.
    local r
    r=$(mig_repo wastrusted 'DRAUGR_HOST_PORTS="11435"
') || return 1
    dr_trust_add "$r/.draugr.conf"
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    dr_trust_is_trusted "$r/.draugr.conf"
}

@test "dr-migrate: a file that was NOT trusted does not become trusted" {
    local r
    r=$(mig_repo untrusted 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    ! dr_trust_is_trusted "$r/.draugr.conf"
}

# --- the things it must not do ----------------------------------------------

@test "dr-migrate: with no terminal and no --yes it writes nothing" {
    local r
    r=$(mig_repo noyes 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    run dr-migrate < /dev/null
    [ "$status" -ne 0 ]
    grep -qF 'DRAUGR_HOST_PORTS="11435"' "$r/.draugr.conf"
}

@test "dr-migrate: it does not commit" {
    local r head
    r=$(mig_repo nocommit 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1
    git -C "$r" add -A && git -C "$r" -c user.email=t@t -c user.name=t commit -qm base
    head=$(git -C "$r" rev-parse HEAD)

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    [ "$(git -C "$r" rev-parse HEAD)" = "$head" ]
    # The edit is there, uncommitted, and the reader is told to commit it.
    [ -n "$(git -C "$r" status --porcelain)" ]
    [[ "$output" == *"commit these yourself"* ]]
}

@test "dr-migrate: the file keeps its own mode" {
    # NOT under dr_make_win_repo. That builds the repo on /mnt/c, where a chmod
    # does not take, so the test would compare a mode nobody ever set. DR_TMP is
    # a real Linux filesystem. The file is found through the trust record, which
    # is how a project you are not standing in is reached anyway.
    local d="$DR_TMP/modeproj"
    mkdir -p "$d"
    printf 'DRAUGR_HOST_PORTS="11435"\n' > "$d/.draugr.conf"
    chmod 600 "$d/.draugr.conf"
    [ "$(dr_file_mode "$d/.draugr.conf")" = 600 ] || skip 'this filesystem does not keep a mode'
    dr_trust_add "$d/.draugr.conf"
    cd "$DR_TMP" || return 1

    run dr-migrate --yes
    [ "$status" -eq 0 ]
    grep -qF 'DRAUGR_WSL_REACH="11435"' "$d/.draugr.conf"
    [ "$(dr_file_mode "$d/.draugr.conf")" = 600 ]
}

@test "dr-migrate: runs in a configuration that other commands refuse" {
    # The refusal is what sends a reader here, so this command must not inherit
    # it. dr_load_config records a retired key; dr_config_require_resolved is
    # what refuses, and dr-migrate never calls it.
    local r
    r=$(mig_repo refused 'DRAUGR_HOST_PORTS="11435"
') || return 1
    cd "$r" || return 1

    # Proof the configuration really does refuse another command.
    run dr-up --dry-run
    [ "$status" -ne 0 ]

    run dr-migrate --scan
    [ "$status" -eq 0 ]
}
