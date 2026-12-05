#!/usr/bin/env bats
# Test DRAUGR_ON_MISSING_REPO in a directory without a repository.
# Use Git to inspect the repository that each create mode makes.

load helper

setup() {
    dr_test_setup
    dr_load_common
    export DRAUGR_MEM_SYNC=off      # keeps dr-up off the memory path entirely
}

teardown() { dr_test_teardown; }

# Set DIR to a directory with files on a Windows drive. Leave it without a repository.
make_plain_dir() {
    local root
    root=$(dr_win_root) || return 1
    DR_WIN_TMP=$(mktemp -d -p "$root" draugr-test.XXXXXX) || return 1
    export DR_WIN_TMP
    DIR="$DR_WIN_TMP/plain"
    mkdir -p "$DIR/notes"
    printf 'the report\n' > "$DIR/report.md"
    printf 'rows\n'       > "$DIR/notes/data.csv"
    cd "$DIR" || return 1
    return 0
}

# --- fail, the default --------------------------------------------------------

@test "on-missing-repo: stops by default and lists the create modes" {
    make_plain_dir || skip "no writable Windows drive path"
    run dr-init
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a git repository"* ]]
    [[ "$output" == *"create-add-all"* ]]
    [[ "$output" == *"create-data-only"* ]]
    [ ! -d "$DIR/.git" ]
}

@test "on-missing-repo: rejects an unknown value before writing files" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-everything run dr-init
    [ "$status" -ne 0 ]
    [[ "$output" == *"Expected one of"* ]]
    # An unknown value must leave the directory without a repository.
    [ ! -d "$DIR/.git" ]
}

# --- create-data-only ---------------------------------------------------------

@test "data-only: commits the setup files and leaves user files untracked" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-data-only run dr-init
    [ "$status" -eq 0 ]
    [ -d "$DIR/.git" ]

    # Commit the Draugr files for a clean working tree. Transfer the
    # user's files through DRAUGR_DATA.
    run git -C "$DIR" ls-files
    [[ "$output" == *".gitignore"* ]]
    [[ "$output" != *"report.md"* ]]
    [[ "$output" != *"notes/data.csv"* ]]
}

@test "data-only: writes a single '*' in .gitignore" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    # The wildcard ignores all user files, including those that the
    # usual rules target.
    grep -qx '\*' "$DIR/.gitignore"
    ! grep -q 'draugr.local.conf' "$DIR/.gitignore"
}

@test "data-only: keeps the working tree clean after file edits" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    # Editing a data file leaves the working tree clean so
    # DRAUGR_REQUIRE_CLEAN allows the next session.
    [ -z "$(git -C "$DIR" status --porcelain)" ]
    printf 'edited\n' > "$DIR/report.md"
    printf 'brand new\n' > "$DIR/notes/fresh.md"
    [ -z "$(git -C "$DIR" status --porcelain)" ]
}

@test "data-only: dr-scan still finds a credential" {
    make_plain_dir || skip "no writable Windows drive path"
    printf 'AWS_SECRET=hunter2\n' > "$DIR/secrets.env"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    # git ls-files --others includes ignored files. dr-scan can therefore
    # find credentials even when .gitignore contains *.
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"secrets.env"* ]]
}

@test "data-only: sets the default DRAUGR_DATA for data transfer" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    grep -q 'DRAUGR_DATA="\*"' "$DIR/.draugr.conf"
    run dr-config
    [[ "$output" == *"DRAUGR_DATA"* ]]
}

# Set the default only if Draugr writes the project configuration.
# A generated Forge gateway already supplies a file without DRAUGR_DATA.
# The old code set DRAUGR_DATA='*' in memory and called dr-data. That
# command loaded the file again, saw no data paths, and failed.
#
# Read the effective value in the shell that calls dr_repo_create.
# The first test used dr-init followed by dr-config. Since dr-config
# reloads the file, it passed even with the incorrect value in memory.
@test "data-only: sets the default only when it writes a configuration file" {
    make_plain_dir || skip "no writable Windows drive path"
    dr_load_common

    # Without a configuration file, Draugr writes one. The value in
    # memory and the value in the file must agree.
    DRAUGR_DATA=
    DRAUGR_ON_MISSING_REPO=create-data-only
    dr_repo_create "$DIR" >/dev/null 2>&1
    grep -q 'DRAUGR_DATA="\*"' "$DIR/.draugr.conf"
    [ "$DRAUGR_DATA" = '*' ]

    # An existing file without DRAUGR_DATA also leaves the value empty
    # in memory. This matches the generated gateway configuration.
    local two="$DIR/two"
    mkdir -p "$two"
    printf '%s\n' 'DRAUGR_ON_MISSING_REPO=create-data-only' 'DRAUGR_AGENT=shell' \
        > "$two/.draugr.conf"
    DRAUGR_DATA=
    dr_repo_create "$two" >/dev/null 2>&1
    [ -z "$DRAUGR_DATA" ] || {
        printf 'dr_repo_create invented DRAUGR_DATA=%s for a config that names none\n' \
            "$DRAUGR_DATA" >&2
        return 1
    }
    # The project file must keep its original contents.
    ! grep -q 'DRAUGR_DATA' "$two/.draugr.conf" || return 1
}

@test "data-only: offers project files for data transfer" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    DRAUGR_DATA="*"
    run dr_data_matches "report.md"
    [ "$status" -eq 0 ]
    run dr_data_matches "notes/data.csv"
    [ "$status" -eq 0 ]
    # Keep internal files out of the transfer even with the wildcard.
    run dr_data_matches ".git/config"
    [ "$status" -ne 0 ]
}

@test "data-only: preserves an existing .draugr.conf" {
    make_plain_dir || skip "no writable Windows drive path"
    printf 'DRAUGR_DATA="only/this/"\n' > "$DIR/.draugr.conf"
    # Trust the file so that dr-init can use DRAUGR_DATA.
    # The next test covers a file without a trust record.
    dr_load_common
    dr_trust_add "$DIR/.draugr.conf"
    DRAUGR_ON_MISSING_REPO=create-data-only dr-init >/dev/null 2>&1

    grep -q 'only/this/' "$DIR/.draugr.conf"
    ! grep -q 'DRAUGR_DATA="\*"' "$DIR/.draugr.conf"
}

@test "data-only: stops dr-init before creation if .draugr.conf is untrusted" {
    # The file sets which data can leave the host. If Draugr cannot load
    # it, dr-init must stop before calling dr_repo_create.
    make_plain_dir || skip "no writable Windows drive path"
    printf 'DRAUGR_DATA="only/this/"\n' > "$DIR/.draugr.conf"

    DRAUGR_ON_MISSING_REPO=create-data-only run dr-init
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to act"* ]]
    [[ "$output" == *"DRAUGR_DATA"* ]]
    [ ! -d "$DIR/.git" ]
    grep -q 'only/this/' "$DIR/.draugr.conf"
}

# --- create-add-all -----------------------------------------------------------

@test "add-all: commits the existing files" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-add-all run dr-init
    [ "$status" -eq 0 ]

    run git -C "$DIR" ls-files
    [[ "$output" == *"report.md"* ]]
    [[ "$output" == *"notes/data.csv"* ]]
    [ -z "$(git -C "$DIR" status --porcelain)" ]
}

@test "add-all: ignores a file with a credential name" {
    make_plain_dir || skip "no writable Windows drive path"
    printf 'AWS_SECRET=hunter2\n' > "$DIR/secrets.env"
    printf 'KEY\n' > "$DIR/id_rsa"
    DRAUGR_ON_MISSING_REPO=create-add-all dr-init >/dev/null 2>&1

    # A committed credential would reach the agent's clone and stay
    # in Git history. dr-scan only lists untracked files.
    run git -C "$DIR" ls-files
    [[ "$output" != *"secrets.env"* ]]
    [[ "$output" != *"id_rsa"* ]]
    [[ "$output" == *"report.md"* ]]

    # Make sure that dr-scan can still find the untracked files.
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"secrets.env"* ]]
}

@test "add-all: ignores files that match DRAUGR_DATA" {
    make_plain_dir || skip "no writable Windows drive path"
    printf 'binary\n' > "$DIR/big.parquet"
    DRAUGR_DATA="*.parquet" DRAUGR_ON_MISSING_REPO=create-add-all \
        dr-init >/dev/null 2>&1

    # Transfer these paths with rsync through DRAUGR_DATA.
    run git -C "$DIR" ls-files
    [[ "$output" != *"big.parquet"* ]]
    [[ "$output" == *"report.md"* ]]
}

@test "add-all: keeps rules in an existing .gitignore" {
    make_plain_dir || skip "no writable Windows drive path"
    printf 'notes/\n' > "$DIR/.gitignore"
    DRAUGR_ON_MISSING_REPO=create-add-all dr-init >/dev/null 2>&1

    run git -C "$DIR" ls-files
    [[ "$output" != *"notes/data.csv"* ]]
    [[ "$output" == *"report.md"* ]]
}

# An earlier version added the credential rules only when .gitignore
# was absent. Adding a private.key beside an existing ignore file
# could put it into the first commit and hide it from dr-scan.
@test "add-all: adds credential rules to an existing .gitignore" {
    make_plain_dir || skip "no writable Windows drive path"
    printf '*.log\n' > "$DIR/.gitignore"
    printf 'PRIVATE KEY\n' > "$DIR/private.key"
    printf 'AWS_SECRET=hunter2\n' > "$DIR/secrets.env"
    DRAUGR_ON_MISSING_REPO=create-add-all dr-init >/dev/null 2>&1

    run git -C "$DIR" ls-files
    [[ "$output" != *"private.key"* ]]
    [[ "$output" != *"secrets.env"* ]]
    [[ "$output" == *"report.md"* ]]

    # Make sure that dr-scan can still find the untracked files.
    run dr-scan
    [ "$status" -ne 0 ]
    [[ "$output" == *"private.key"* ]]

    # A credential that appears later must also stay out of git add -A.
    # The staged-file check protects the first commit even without the
    # ignore block. This step catches a missing block.
    printf 'KEY\n' > "$DIR/later.pem"
    run git -C "$DIR" status --porcelain
    [[ "$output" != *"later.pem"* ]]
}

@test "add-all: appends rules after the user's rules" {
    make_plain_dir || skip "no writable Windows drive path"
    # Use a negation that Git can apply. The pair notes/ and
    # !notes/keep.md would leave the parent excluded, so Git would
    # ignore the negation even without Draugr's block.
    printf '# my own header\n*.csv\n!notes/data.csv\n' > "$DIR/.gitignore"
    printf 'rows\n' > "$DIR/other.csv"
    DRAUGR_ON_MISSING_REPO=create-add-all dr-init >/dev/null 2>&1

    # Keep the user's lines in order. Append the Draugr block because
    # Git uses the last matching rule for an ignored path.
    run head -3 "$DIR/.gitignore"
    [ "${lines[0]}" = '# my own header' ]
    [ "${lines[1]}" = '*.csv' ]
    [ "${lines[2]}" = '!notes/data.csv' ]
    grep -q '>>> Draugr (managed)' "$DIR/.gitignore"
    grep -q '<<< Draugr (managed)' "$DIR/.gitignore"

    # Make sure that both original rules still work.
    run git -C "$DIR" ls-files
    [[ "$output" == *"notes/data.csv"* ]]
    [[ "$output" != *"other.csv"* ]]
}

@test "add-all: unstages a credential before committing" {
    make_plain_dir || skip "no writable Windows drive path"
    # Set up a .gitignore with the Draugr marker and without its rules.
    # The key can enter the index, so the staged-file check must remove it.
    printf '# >>> Draugr (managed): credential and checkout patterns\n# <<< Draugr (managed)\n' \
        > "$DIR/.gitignore"
    printf 'PRIVATE KEY\n' > "$DIR/private.key"
    run env DRAUGR_ON_MISSING_REPO=create-add-all dr-init
    [ "$status" -eq 0 ]
    [[ "$output" == *"look like credentials"* ]]
    [[ "$output" == *"private.key"* ]]

    # Commit the other files and leave out the credential.
    run git -C "$DIR" ls-files
    [[ "$output" != *"private.key"* ]]
    [[ "$output" == *"report.md"* ]]
    # Keep the path ignored after the commit so the working tree is clean.
    grep -qxF '/private.key' "$DIR/.gitignore"
    [ -z "$(git -C "$DIR" status --porcelain)" ]
    # The credential file stays on disk.
    grep -q 'PRIVATE KEY' "$DIR/private.key"
}

@test "add-all: reports edits to tracked files as uncommitted" {
    make_plain_dir || skip "no writable Windows drive path"
    DRAUGR_ON_MISSING_REPO=create-add-all dr-init >/dev/null 2>&1

    # An edit to a tracked file leaves an ordinary repository with uncommitted changes.
    printf 'edited\n' > "$DIR/report.md"
    [ -n "$(git -C "$DIR" status --porcelain)" ]
}

# --- which commands can create -----------------------------------------------

@test "reporting commands do not create a repository" {
    make_plain_dir || skip "no writable Windows drive path"

    # Reports must leave repository creation to dr-init and dr-up.
    DRAUGR_ON_MISSING_REPO=create-data-only run dr-status
    [ "$status" -ne 0 ]
    [ ! -d "$DIR/.git" ]

    DRAUGR_ON_MISSING_REPO=create-data-only run dr-scan
    [ "$status" -ne 0 ]
    [ ! -d "$DIR/.git" ]
}

@test "dr-up creates a repository and mound in a fresh directory" {
    make_plain_dir || skip "no writable Windows drive path"
    DR_MOCK_STATE=absent DRAUGR_ON_MISSING_REPO=create-data-only run dr-up
    [ "$status" -eq 0 ]
    [ -d "$DIR/.git" ]
    # Make sure that dr-up continues to mound creation.
    grep -q "create" "$DR_MOCK_LOG"
}

@test "a report names the missing-repository setting when it stops" {
    make_plain_dir || skip "no writable Windows drive path"
    run dr-status
    [ "$status" -ne 0 ]
    [[ "$output" == *"DRAUGR_ON_MISSING_REPO"* ]]
}

# --- Shared ignore rules for checkout files ---------------------------------
#
# bin/dr-init and create-add-all had different lists of stamp files.
# create-add-all missed .draugr/create.applied, which stayed untracked
# and blocked dr-go with DRAUGR_REQUIRE_CLEAN=true.
#
# Compare each writer with dr_checkout_ignores. A comparison between
# the writers alone would miss a rule that both left out.
# Give each writer a separate test. make_plain_dir and dr_make_win_repo
# both set DR_WIN_TMP, so another call could lose the first cleanup path.

# Print the rules in .gitignore that also appear in dr_checkout_ignores,
# in the shared list's order.
listed_ignores() {
    local e
    while read -r e; do
        grep -qxF "$e" "$1" && printf '%s\n' "$e"
    done < <(dr_checkout_ignores)
    return 0
}

# Run dr-up so the test exercises the create-add-all rules alone.
# dr-init also appends its own rules, which can hide a missing rule
# in create-add-all.
@test "add-all: writes every shared checkout rule to .gitignore" {
    make_plain_dir || skip "no writable Windows drive path"
    DR_MOCK_STATE=absent DRAUGR_ON_MISSING_REPO=create-add-all run dr-up
    [ "$status" -eq 0 ]

    run listed_ignores "$DIR/.gitignore"
    [ "$output" = "$(dr_checkout_ignores)" ]
}

@test "dr-init: writes every shared checkout rule to .gitignore" {
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1

    run listed_ignores "$repo/.gitignore"
    [ "$output" = "$(dr_checkout_ignores)" ]
}

@test "dr-init: ignores a copied appsandbox.log by default" {
    # The project copies the AppSandbox log from the host so the
    # agent can read it through the source mount. The shared ignore
    # rule replaces the rule that each Forge project once needed.
    local repo; repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
    cd "$repo"
    dr-init >/dev/null 2>&1
    printf 'host log\n' > "$repo/appsandbox.log"

    # Ask Git whether it ignores the copied log.
    run git -C "$repo" check-ignore appsandbox.log
    [ "$status" -eq 0 ]
}
