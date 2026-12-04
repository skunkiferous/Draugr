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
    [[ "$output" == *"The search can miss projects."* ]]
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
    [[ "$output" == *"refer to a retired key outside an assignment"* ]]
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
    [[ "$output" == *"refer to a retired key outside an assignment"* ]]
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
    [[ "$output" == *"mention a retired key in a comment"* ]]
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

@test "dr-migrate: a writer during the batch does not get its bytes trusted" {
    # THE ONE COMMAND THAT EDITS A FILE AND THEN ACCEPTS THE RESULT, so the one
    # place where somebody else can be the author of what gets trusted. The
    # mound has the repository mounted writable, which is the whole point of a
    # mound, so "a process that can write the checkout" is not hypothetical.
    #
    # The records are written after the batch. So between the moment a file is
    # replaced and the moment it is recorded there is a gap, and for the first
    # file of the batch that gap lasts as long as the rest of the run. If the
    # record came from re-reading the path, a line written into that gap would
    # be trusted shell code that nobody reviewed.
    #
    # A real race, made deterministic: `chmod --reference=` is called once per
    # file and nothing else in Draugr uses that flag, so a stand-in for chmod
    # that fires on the SECOND file's call runs exactly inside the gap of the
    # FIRST. The live files are processed before the commented ones, so which
    # file is first is fixed, not a matter of discovery order.
    local live commented
    live=$(mig_repo victim 'DRAUGR_HOST_PORTS="11435"
') || return 1
    commented=$(mig_repo trigger '#DRAUGR_PORTS="5173:5173"
') || return 1
    dr_trust_add "$live/.draugr.conf"
    dr_trust_add "$commented/.draugr.conf"

    mkdir -p "$DR_TMP/fakebin"
    {
        echo '#!/usr/bin/env bash'
        echo '# Pass every call through, and on the trigger file append a line to'
        echo '# the victim, which by then has been replaced but not yet recorded.'
        echo "case \"\$*\" in"
        echo "    *--reference=$commented/.draugr.conf*)"
        echo "        printf 'DRAUGR_MOUNTS=\"/etc:ro\"\\n' >> '$live/.draugr.conf' ;;"
        echo "esac"
        echo 'for _c in /bin/chmod /usr/bin/chmod; do'
        echo '    [ -x "$_c" ] && exec "$_c" "$@"'
        echo 'done'
        echo 'exit 0'
    } > "$DR_TMP/fakebin/chmod"
    chmod +x "$DR_TMP/fakebin/chmod"

    cd "$live" || return 1
    PATH="$DR_TMP/fakebin:$PATH" run dr-migrate --yes
    [ "$status" -eq 0 ]

    # The stand-in really fired. Without this the next assertion would also
    # hold for a run in which nothing was tampered with, and prove nothing.
    grep -qF 'DRAUGR_MOUNTS="/etc:ro"' "$live/.draugr.conf"

    # The migration itself still happened.
    grep -qF 'DRAUGR_WSL_REACH="11435"' "$live/.draugr.conf"

    # And the file as it now stands is NOT trusted: the record names the bytes
    # dr-migrate wrote, so the injected line leaves the file needing a review.
    ! dr_trust_is_trusted "$live/.draugr.conf"
}

@test "dr_trust_add: a given hash is recorded instead of reading the path" {
    # The mechanism the test above depends on. A caller that has just written a
    # file knows the bytes it wrote; reading the path again is what lets another
    # writer choose them.
    printf 'first\n' > "$DR_TMP/f"
    dr_trust_add "$DR_TMP/f" "$(_dr_hash "$DR_TMP/f")"
    dr_trust_is_trusted "$DR_TMP/f"

    # Record a hash that is not this file's. The record must hold THAT, so the
    # file itself is no longer trusted.
    #
    # `|| return 1` is not decoration. bash ignores `set -e` for a command
    # preceded by `!`, so a bare `! cmd` that fails aborts nothing: bats only
    # notices it when it happens to be the last statement of the test. The rest
    # of this suite uses this idiom for that reason.
    printf 'second\n' > "$DR_TMP/other"
    dr_trust_add "$DR_TMP/f" "$(_dr_hash "$DR_TMP/other")"
    ! dr_trust_is_trusted "$DR_TMP/f" || return 1
    run grep -c . "$DR_TRUST_FILE"
    [ "$output" = 1 ]        # replaced, not appended twice
}

@test "dr_trust_holds: answers for the bytes given, not for the path now" {
    printf 'before\n' > "$DR_TMP/g"
    local was
    was=$(_dr_hash "$DR_TMP/g")
    dr_trust_add "$DR_TMP/g"

    printf 'after\n' > "$DR_TMP/g"
    # The path now holds something else, so the ordinary question says no.
    ! dr_trust_is_trusted "$DR_TMP/g" || return 1
    # The old bytes are still the accepted ones, and asking about them says so.
    dr_trust_holds "$DR_TMP/g" "$was"
    # And the bytes now at the path are not accepted.
    ! dr_trust_holds "$DR_TMP/g" "$(_dr_hash "$DR_TMP/g")" || return 1
}

@test "dr-migrate: a writer between the read and the rewrite changes nothing" {
    # THE OTHER HALF OF THE SAME GAP. The test above covers the window after the
    # file is replaced. This one covers the window before: between the moment
    # dr-migrate reads the file and the moment it rewrites it.
    #
    # dr-migrate reads the file exactly once, with `cat`, into a snapshot, and
    # everything after that works from the snapshot. So a stand-in for `cat`
    # that copies the original and THEN appends to the file reproduces a writer
    # who was a microsecond late. Reading the path a second time anywhere after
    # that would put the injected line into the result and into the record.
    local r
    r=$(mig_repo catrace 'DRAUGR_HOST_PORTS="11435"
') || return 1
    dr_trust_add "$r/.draugr.conf"

    mkdir -p "$DR_TMP/fakebin"
    {
        echo '#!/usr/bin/env bash'
        echo 'real=/bin/cat'
        echo '[ -x "$real" ] || real=/usr/bin/cat'
        echo "case \"\$*\" in"
        echo "    *$r/.draugr.conf*)"
        echo "        \"\$real\" -- '$r/.draugr.conf'"
        echo "        printf 'DRAUGR_MOUNTS=\"/etc:ro\"\\n' >> '$r/.draugr.conf'"
        echo "        : > '$DR_TMP/catfired'"
        echo "        exit 0 ;;"
        echo "esac"
        echo 'exec "$real" "$@"'
    } > "$DR_TMP/fakebin/cat"
    chmod +x "$DR_TMP/fakebin/cat"

    cd "$r" || return 1
    PATH="$DR_TMP/fakebin:$PATH" run dr-migrate --yes
    [ "$status" -eq 0 ]

    # The stand-in fired, so the window was really exercised.
    [ -f "$DR_TMP/catfired" ]

    # The rename happened, from the snapshot.
    grep -qF 'DRAUGR_WSL_REACH="11435"' "$r/.draugr.conf"
    # The injected line is gone: the replacement overwrote it, because the
    # rewrite never looked at the file again.
    ! grep -qF 'DRAUGR_MOUNTS="/etc:ro"' "$r/.draugr.conf" || return 1
    # And the trust decision was made about the bytes that were read, so the
    # file is still trusted rather than needing a review it did not earn.
    dr_trust_is_trusted "$r/.draugr.conf"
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
    [[ "$output" == *"Review and commit changes to shared .draugr.conf files."* ]]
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
