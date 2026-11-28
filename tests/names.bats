#!/usr/bin/env bats
# Named host values: the bindings table, the resolution, and the refusals.
#
# The feature exists because a committed .draugr.conf cannot know a host fact.
# So these tests care most about two things: that a name resolves to what THIS
# host says, and that an unresolved name is never answered with a guess.

load helper

setup() {
    dr_test_setup
    dr_load_common
    # OUT of the checkout. bats runs in the Draugr repo, whose own .draugr.conf
    # is untrusted under the test's redirected HOME, so every command would
    # print a trust warning into the output a test reads - and `dr-name get`,
    # whose whole contract is a bare value, would not have one.
    cd "$DR_TMP" || return 1
}
teardown() { dr_test_teardown; }

# The bindings table of the test's own config home. dr_test_setup points
# DRAUGR_CONFIG_HOME at a throwaway directory, and common.sh builds
# DR_NAMES_FILE from it, so nothing here can touch the real one.
bind() { printf '%s\n' "$@" > "$DRAUGR_CONFIG_HOME/names"; }

# A repo on a Windows drive, with a trusted .draugr.conf, for the tests that
# run a real dr-* command through dr_context.
names_repo() {
    local body=$1
    REPO=$(dr_make_win_repo names) || return 1
    printf '%s' "$body" > "$REPO/.draugr.conf"
    dr_trust_add "$REPO/.draugr.conf"
    cd "$REPO" || return 1
    export DR_MOCK_STATE=running
    return 0
}

# --- reading the table --------------------------------------------------------

@test "names: a binding is read with its type, value and line" {
    bind 'port  db  5432'
    dr_name_read
    [ "${DR_NAME_TYPE[db]}" = port ]
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
    [ "${DR_NAME_LINE[db]}" = 1 ]
    [ "${#DR_NAME_BAD[@]}" -eq 0 ]
}

@test "names: comments, blank lines and indentation are skipped" {
    bind '# a comment' '' '   # an indented comment' '   port  db  5432'
    dr_name_read
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
    [ "${#DR_NAME_BAD[@]}" -eq 0 ]
}

@test "names: a line that arrived with CRLF still binds" {
    # A names file edited on Windows. Without the \r strip, "5432\r" fails its
    # own type check and the reason is invisible on screen.
    printf 'port  db  5432\r\n' > "$DRAUGR_CONFIG_HOME/names"
    dr_name_read
    [ "${#DR_NAME_BAD[@]}" -eq 0 ]
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
}

@test "names: a value with no trailing newline is still a line" {
    printf 'port  db  5432' > "$DRAUGR_CONFIG_HOME/names"
    dr_name_read
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
}

@test "names: a path that holds a space keeps it whole" {
    bind 'path  docs  /mnt/c/two words/here'
    dr_name_read
    [ "${DR_NAME_VALUE[docs]}" = "/mnt/c/two words/here" ]
}

@test "names: a second binding for one name is refused, and the first stands" {
    # A table with two answers for one name is a bug, and picking one of them
    # silently is the exact failure this layer removes.
    bind 'port  db  5432' 'port  db  9999'
    dr_name_read
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
    [ "${#DR_NAME_BAD[@]}" -eq 1 ]
    [[ "${DR_NAME_BAD[0]}" == *"already bound on line 1"* ]]
}

@test "names: port 0, port 70000 and a leading zero are each refused" {
    # The leading zero is not pedantry: bash arithmetic reads 0080 as octal and
    # dies instead of answering, so it has to be refused before the range test.
    bind 'port  a  0' 'port  b  70000' 'port  c  0080' 'port  d  65535'
    dr_name_read
    [ "${#DR_NAME_BAD[@]}" -eq 3 ]
    [ "${DR_NAME_VALUE[d]}" = 65535 ]
    [ -z "${DR_NAME_VALUE[a]+set}" ]
}

@test "names: a relative path, an unknown type and an unusable name are refused" {
    bind 'path  a  some/where' 'widget  b  1' 'port  BadName  1' 'port  -lead  1'
    dr_name_read
    [ "${#DR_NAME_BAD[@]}" -eq 4 ]
    [[ "${DR_NAME_BAD[0]}" == *"not a path"* ]]
    [[ "${DR_NAME_BAD[1]}" == *"unknown type"* ]]
    [[ "${DR_NAME_BAD[2]}" == *"not a usable name"* ]]
}

@test "names: a value is never expanded as shell" {
    # The table is data. It is READ and never sourced, so a value that looks
    # like a command substitution stays those characters and is refused for
    # being what it is - not a port.
    bind 'port  db  $(echo 5432)'
    dr_name_read
    [ -z "${DR_NAME_VALUE[db]+set}" ]
    [ "${#DR_NAME_BAD[@]}" -eq 1 ]
    [[ "${DR_NAME_BAD[0]}" == *'$(echo 5432)'* ]]
}

@test "names: an @ inside a field is not a reference" {
    # A reference must BEGIN its field. Otherwise a path or an image reference
    # that merely holds an @ becomes a name lookup.
    bind 'path  plugins  /mnt/c/plugins'
    DRAUGR_MOUNTS="/mnt/c/a@b:ro"
    dr_name_resolve_all
    [ "$DRAUGR_MOUNTS" = "/mnt/c/a@b:ro" ]
    [ -z "$(dr_name_problems)" ]
}

@test "names: no bindings file at all is not an error" {
    rm -f "$DRAUGR_CONFIG_HOME/names"
    dr_name_read
    [ "${#DR_NAME_TYPE[@]}" -eq 0 ]
    [ "${#DR_NAME_BAD[@]}" -eq 0 ]
}

# --- resolution, one test for each shape --------------------------------------

@test "names: a bare item resolves, and a literal beside it is untouched" {
    bind 'port  db  5432'
    DRAUGR_HOST_PORTS="@db 9000"
    dr_name_resolve_all
    [ "$DRAUGR_HOST_PORTS" = "5432 9000" ]
}

@test "names: only the host field of a port pair resolves" {
    # DRAUGR_PORTS items are HOST:SANDBOX. The sandbox side is the container's
    # own port and has nothing to do with this host.
    bind 'port  web  8080'
    DRAUGR_PORTS="@web:5173"
    dr_name_resolve_all
    [ "$DRAUGR_PORTS" = "8080:5173" ]
}

@test "names: a mount keeps its :ro suffix across resolution" {
    bind 'path  plugins  /mnt/c/plugins'
    DRAUGR_MOUNTS="@plugins:ro"
    dr_name_resolve_all
    [ "$DRAUGR_MOUNTS" = "/mnt/c/plugins:ro" ]
}

@test "names: a single-valued key resolves" {
    bind 'port  model  11435'
    DRAUGR_MODEL_URL="@model"
    dr_name_resolve_all
    [ "$DRAUGR_MODEL_URL" = 11435 ]
}

@test "names: DRAUGR_ENV is not resolved" {
    # Its values are opaque pairs for the agent. Rewriting one would be a
    # surprise, and the key is deliberately absent from DR_NAME_KEYS.
    #
    # Both halves matter. The pair form shows that an @ inside a field is not a
    # reference. The bare form is the one that proves the KEY is absent: it is
    # the only spelling that would resolve if DRAUGR_ENV were in the table.
    bind 'port  db  5432'
    DRAUGR_ENV="OLLAMA_HOST=@db"
    dr_name_resolve_all
    [ "$DRAUGR_ENV" = "OLLAMA_HOST=@db" ]

    DRAUGR_ENV="@db"
    dr_name_resolve_all
    [ "$DRAUGR_ENV" = "@db" ]
    [ -z "$(dr_name_problems)" ]
}

@test "names: the loader resolves, not only the resolver" {
    # Every test above calls dr_name_resolve_all itself. This one proves that
    # dr_load_config calls it, which is the only way a real command gets a
    # resolved value. A mutation that removed the call from the loader survived
    # the whole file before this test existed.
    bind 'port  db  5432'
    repo=$(dr_make_repo)
    printf 'DRAUGR_HOST_PORTS="@db"\n' > "$repo/.draugr.conf"
    dr_trust_add "$repo/.draugr.conf"
    dr_load_config "$repo"
    [ "$DRAUGR_HOST_PORTS" = 5432 ]
}

@test "names: an OCI digest in DRAUGR_KIT is not a reference" {
    bind 'port  db  5432'
    DRAUGR_KIT="ghcr.io/org/kit@sha256:deadbeef"
    dr_name_resolve_all
    [ "$DRAUGR_KIT" = "ghcr.io/org/kit@sha256:deadbeef" ]
}

@test "names: a reference given in the environment resolves too" {
    # Resolution runs AFTER the environment goes back on top, so
    # DRAUGR_HOST_PORTS=@db dr-up works like a value in a file.
    bind 'port  db  5432'
    repo=$(dr_make_repo)
    # export, not a VAR=x prefix: bash restores a prefix assignment when the
    # function returns, which would test the shell and not the loader.
    export DRAUGR_HOST_PORTS=@db
    dr_load_config "$repo"
    [ "$DRAUGR_HOST_PORTS" = 5432 ]
    [ "${DR_ORIGIN[DRAUGR_HOST_PORTS]}" = environment ]
}

# --- what an unresolved reference does, and does not, become -------------------

@test "names: an unbound name stays as written and is recorded, never guessed" {
    bind 'port  db  5432'
    DRAUGR_HOST_PORTS="@db @nope"
    dr_name_resolve_all
    # The reference survives. Dropping the item would leave a shorter list that
    # looks deliberate; substituting anything would be the guess.
    [ "$DRAUGR_HOST_PORTS" = "5432 @nope" ]
    [[ "$(dr_name_problems)" == *"DRAUGR_HOST_PORTS @nope unbound"* ]]
}

@test "names: a port used where a path belongs is a different answer" {
    bind 'port  db  5432'
    DRAUGR_MOUNTS="@db:rw"
    dr_name_resolve_all
    [ "$DRAUGR_MOUNTS" = "@db:rw" ]
    [[ "$(dr_name_problems)" == *"wrong-type:port:path"* ]]
    [[ "$(dr_name_explain wrong-type:port:path)" == *"bound as port, needed as path"* ]]
}

@test "names: a path with a space is refused for a list key, kept for a single one" {
    # DRAUGR_MOUNTS is whitespace-separated, so one mount would silently become
    # two bogus ones. DRAUGR_MEM_STORE is one field, and takes it.
    bind 'path  docs  /mnt/c/two words'
    DRAUGR_MOUNTS="@docs"
    DRAUGR_MEM_STORE="@docs"
    dr_name_resolve_all
    [ "$DRAUGR_MOUNTS" = "@docs" ]
    [ "$DRAUGR_MEM_STORE" = "/mnt/c/two words" ]
    [[ "$(dr_name_problems)" == *"DRAUGR_MOUNTS @docs has-space"* ]]
}

@test "names: a resolved reference is not reported as a problem" {
    bind 'port  db  5432'
    DRAUGR_HOST_PORTS="@db"
    dr_name_resolve_all
    [ -z "$(dr_name_problems)" ]
    [[ "${DR_NAME_USED[0]}" == "DRAUGR_HOST_PORTS @db bound" ]]
}

# --- the gate -----------------------------------------------------------------

@test "names: a command that acts refuses while a name is unbound" {
    names_repo 'DRAUGR_HOST_PORTS="@db"
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not resolve"* ]]
    [[ "$output" == *"DRAUGR_HOST_PORTS"* ]]
    [[ "$output" == *"@db"* ]]
    [[ "$output" == *"no binding on this host"* ]]
    [[ "$output" == *"dr-name set"* ]]
}

@test "names: a command that only reports carries on, and still says it" {
    names_repo 'DRAUGR_HOST_PORTS="@db"
' || skip "no writable Windows drive path"

    run dr-status
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to act"* ]]
    [[ "$output" == *"@db"* ]]
    [[ "$output" == *"carries on"* ]]
}

@test "names: an unusable line in the table stops a command that acts" {
    # A typo on line 1 is not a missing binding, and it must not read as one.
    bind 'port  db  nonsense'
    names_repo 'DRAUGR_AGENT=claude
' || skip "no writable Windows drive path"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot be used"* ]]
    [[ "$output" == *"not a port: nonsense"* ]]
}

@test "names: an untrusted layer is reported with the trust wording, not the name wording" {
    # Both halves of one gate. The more fundamental problem keeps the headline.
    names_repo 'DRAUGR_MOUNTS="/mnt/c/secret:ro"
' || skip "no writable Windows drive path"
    # Trust is for the CONTENT, so rewriting the file after names_repo trusted
    # it is what makes this layer untrusted again.
    printf 'DRAUGR_MOUNTS="/mnt/c/other:ro"\n' > "$REPO/.draugr.conf"

    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not read"* ]]
    [[ "$output" == *"dr-trust"* ]]
}

@test "names: dr-name itself is never blocked by an unbound name" {
    # A gate in front of its own cure locks you out. dr-name calls
    # dr_load_config directly and never dr_context, as dr-config does.
    names_repo 'DRAUGR_HOST_PORTS="@db"
' || skip "no writable Windows drive path"

    run dr-name list
    [ "$status" -eq 0 ]
    [[ "$output" == *"@db"* ]]

    run dr-name set port db 5432
    [ "$status" -eq 0 ]
}

# --- the verb -----------------------------------------------------------------

@test "dr-name: set, get and unset round-trip, and the table is 600" {
    run dr-name set port db 5432
    [ "$status" -eq 0 ]

    run dr-name get db
    [ "$status" -eq 0 ]
    [ "$output" = 5432 ]

    # 600 like the trust file: this table decides which port is opened into
    # the machine, so it is a record of a decision, not a document to share.
    [ "$(stat -c '%a' "$DRAUGR_CONFIG_HOME/names")" = 600 ]

    run dr-name unset db
    [ "$status" -eq 0 ]
    run dr-name get db
    [ "$status" -ne 0 ]
}

@test "dr-name: set keeps the other bindings and the comments" {
    bind '# mine' 'port  web  8080'
    run dr-name set port db 5432
    [ "$status" -eq 0 ]
    grep -q '^# mine$' "$DRAUGR_CONFIG_HOME/names" || return 1
    grep -qE '^port[[:space:]]+web[[:space:]]+8080$' "$DRAUGR_CONFIG_HOME/names" || return 1
    dr_name_read
    [ "${DR_NAME_VALUE[db]}" = 5432 ]
    [ "${DR_NAME_VALUE[web]}" = 8080 ]
}

@test "dr-name: set over an existing name replaces it and names the old value" {
    bind 'port  db  5432'
    run dr-name set port db 5433
    [ "$status" -eq 0 ]
    [[ "$output" == *"was 5432"* ]]
    # Exactly one line for db afterwards, or the table stops loading.
    [ "$(grep -c '[[:space:]]db[[:space:]]' "$DRAUGR_CONFIG_HOME/names")" -eq 1 ]
    dr_name_read
    [ "${#DR_NAME_BAD[@]}" -eq 0 ]
    [ "${DR_NAME_VALUE[db]}" = 5433 ]
}

@test "dr-name: set refuses a bad value, a bad type and a bad name" {
    run dr-name set port db 0
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a port"* ]]

    run dr-name set widget db 1
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown type"* ]]

    run dr-name set port BadName 1
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a usable name"* ]]

    # Nothing of that reached the disk.
    [ ! -f "$DRAUGR_CONFIG_HOME/names" ]
}

@test "dr-name: set refuses a path that is absent, and --force records it" {
    run dr-name set path gone "$DR_TMP/not-here"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no such path"* ]]
    [[ "$output" == *"--force"* ]]

    run dr-name set path gone "$DR_TMP/not-here" --force
    [ "$status" -eq 0 ]
    dr_name_read
    [ "${DR_NAME_VALUE[gone]}" = "$DR_TMP/not-here" ]
}

@test "dr-name: set warns that a path with a space cannot be used in a list key" {
    mkdir -p "$DR_TMP/two words"
    run dr-name set path docs "$DR_TMP/two words"
    [ "$status" -eq 0 ]
    [[ "$output" == *"holds a space"* ]]
}

@test "dr-name: check answers 0, 1 and 2" {
    # The three answers of dr-sync --check-only, for the same reason: dr-doctor
    # and an archive import both ask this question.
    names_repo 'DRAUGR_HOST_PORTS="@db"
' || skip "no writable Windows drive path"

    run dr-name check
    [ "$status" -eq 1 ]

    run dr-name set port db 5432
    [ "$status" -eq 0 ]
    run dr-name check
    [ "$status" -eq 0 ]

    # Outside a repository there is no project configuration to check, and
    # that is "cannot tell", not "all bound".
    cd "$DR_TMP"
    run dr-name check
    [ "$status" -eq 2 ]
}

@test "dr-name: list names the keys that used each binding" {
    names_repo 'DRAUGR_HOST_PORTS="@db"
DRAUGR_MOUNTS="@plugins:ro"
' || skip "no writable Windows drive path"
    bind 'port  db  5432' "path  plugins  $DR_TMP"

    run dr-name list
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRAUGR_HOST_PORTS"* ]]
    [[ "$output" == *"DRAUGR_MOUNTS"* ]]
    [[ "$output" == *"5432"* ]]
}

@test "dr-name: list marks a bound path that is gone" {
    run dr-name set path gone "$DR_TMP/not-here" --force
    [ "$status" -eq 0 ]
    run dr-name list
    [ "$status" -eq 0 ]
    [[ "$output" == *"absent"* ]]
}

@test "dr-name: an unknown action and an unknown option are refused" {
    run dr-name wobble
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown action"* ]]

    run dr-name list --wobble
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown option"* ]]
}

# --- the post-0.10.0 security review ----------------------------------------
#
# docs/SECURITY-REVIEW-POST-0.10.0.md, the four findings in the names layer.

# F2, Medium: a path argument could write a SECOND binding.
#
# The table is one record per line and `set` wrote the value it was given. A
# newline in it therefore bound a name nobody asked for, or duplicated one and
# stopped every command that needs the table, while the command reported
# success for the single binding that was requested.
# $'...' AND NOT "$(printf ...)". A command substitution strips the trailing
# newline, so `"/tmp$(printf '\n')port db 5432"` is `/tmpport db 5432` and holds
# no newline at all: the test would pass for a different reason and prove
# nothing about the one thing it is for. It did, once, before this comment.
@test "dr-name set: a newline in the value cannot write a second binding" {
    run dr-name set path two $'/tmp\nport db 5432'
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not come back"* ]]
    run dr-name get db
    [ "$status" -ne 0 ]
}

@test "dr-name set: a carriage return in the value is refused" {
    # A path that is not the path it prints as is the shape this layer refuses.
    run dr-name set path cr $'/tmp/x\r'
    [ "$status" -ne 0 ]
}

@test "dr_name_value_ok: a control character is refused for either type" {
    run dr_name_value_ok path $'/tmp/a\nb'
    [ "$status" -ne 0 ]
    run dr_name_value_ok port $'54\t32'
    [ "$status" -ne 0 ]
    run dr_name_value_ok path /tmp/plain
    [ "$status" -eq 0 ]
}

# F3, Low: the table was written through a predictable temporary name.
@test "dr-name set: the temporary file is created, not spelled" {
    # `$DR_NAMES_FILE.tmp` was a name anything able to write this directory
    # could plant in advance, as a link, and the write landed where it pointed
    # with the mode set there instead.
    mkdir -p "$DRAUGR_CONFIG_HOME"
    ln -s "$DR_TMP/elsewhere" "$DRAUGR_CONFIG_HOME/names.tmp"
    run dr-name set port db 5432
    [ "$status" -eq 0 ]
    [ ! -e "$DR_TMP/elsewhere" ]
    run dr-name get db
    [ "$output" = 5432 ]
}

@test "dr-name set: no temporary file is left beside the table" {
    dr-name set port db 5432
    run find "$DRAUGR_CONFIG_HOME" -maxdepth 1 -name '.tmp.*'
    [ -z "$output" ]
}

@test "dr-name set: a held lock stops a second writer rather than losing its edit" {
    # A rename makes each write whole. It does not make two of them ordered:
    # both read the table, both edit a copy, and the second rename puts back a
    # table without the first edit.
    dr-name set port db 5432
    mkdir -p "$DRAUGR_CONFIG_HOME/.lock"
    printf '%s\n' 999999 > "$DRAUGR_CONFIG_HOME/.lock/owner"
    run env DR_LOCK_WAIT=0 dr-name set port web 5173
    [ "$status" -ne 0 ]
    [[ "$output" == *"another dr-name is editing"* ]]
    # And the binding that was there is untouched.
    rm -rf "$DRAUGR_CONFIG_HOME/.lock"
    run dr-name get db
    [ "$output" = 5432 ]
}

# F4, Low: the preflight reported success with a layer skipped.
@test "dr-name check: a configuration layer that was not read answers 2" {
    local repo
    repo=$(dr_make_repo nm) || return 1
    printf 'DRAUGR_HOST_PORTS="@db"\n' > "$repo/.draugr.conf"

    # The references a project declares live in that file. Untrusted, it is not
    # read, so check sees no reference at all - and said "every name this repo
    # uses is bound", with status 0, which is the one case it exists for.
    run bash -c "cd '$repo' && dr-name check"
    [ "$status" -eq 2 ]
    [[ "$output" == *"incomplete"* ]]
    [[ "$output" == *"dr-trust"* ]]
}

@test "dr-name check: 1 wins over 2, because a problem found is a definite answer" {
    local repo
    repo=$(dr_make_repo nm) || return 1
    # One layer read and failing, one layer skipped. 2 is "could not find out",
    # and it must not hide a refusal that was found.
    printf 'DRAUGR_HOST_PORTS="@missing"\n' > "$DRAUGR_CONFIG_HOME/config"
    printf 'DRAUGR_MOUNTS="@other:ro"\n' > "$repo/.draugr.conf"
    run bash -c "cd '$repo' && dr-name check"
    [ "$status" -eq 1 ]
}

@test "dr-name check: with every layer read and every name bound it is still 0" {
    local repo
    repo=$(dr_make_repo nm) || return 1
    printf 'DRAUGR_HOST_PORTS="@db"\n' > "$DRAUGR_CONFIG_HOME/config"
    dr-name set port db 5432
    run bash -c "cd '$repo' && dr-name check"
    [ "$status" -eq 0 ]
}

@test "dr-name set: a trailing space in the value is refused" {
    # It does not come back. `read -r type name value` strips trailing IFS
    # whitespace, so the table would answer with a DIFFERENT path from the one
    # the command reported recording, and a path that is not the path it prints
    # as is the shape this layer refuses.
    run dr-name set path ts "/tmp/x "
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not come back"* ]]
}

@test "dr_name_value_oneline: leading and trailing whitespace are refused" {
    run dr_name_value_oneline "/tmp/x "
    [ "$status" -ne 0 ]
    run dr_name_value_oneline " /tmp/x"
    [ "$status" -ne 0 ]
    run dr_name_value_oneline "/tmp/x y"
    [ "$status" -eq 0 ]
}
