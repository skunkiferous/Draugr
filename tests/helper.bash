# shellcheck shell=bash
# Shared setup for the bats suites.

DR_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export DR_ROOT
export PATH="$DR_ROOT/tests/mocks:$DR_ROOT/bin:$PATH"

# Point the sbx search at the mock, and keep each test out of the real
# ~/.config/draugr. Thus a run can never trust something on the machine of the
# developer.
dr_test_setup() {
    # pwd -P resolves the path. mktemp -d answers $TMPDIR, and that can be a
    # symbolic link. /proc/<pid>/exe and /proc/<pid>/fd always report the
    # resolved path, so a test that compares one of them against a path built
    # from $DR_TMP cannot match while $DR_TMP still holds the link. Three tests
    # in tests/mem.bats do exactly that comparison.
    DR_TMP=$(cd "$(mktemp -d)" && pwd -P)
    export DR_TMP
    export DRAUGR_CONFIG_HOME="$DR_TMP/config"
    export DR_MOCK_LOG="$DR_TMP/sbx.log"
    export HOME="$DR_TMP/home"
    mkdir -p "$HOME" "$DRAUGR_CONFIG_HOME"
    : > "$DR_MOCK_LOG"

    # Point sbx at a throwaway root, for every suite and not only the ones
    # that ask. Draugr derives the sbx state directory from the location of
    # sbx.exe, so a mock inside the checkout makes that directory the checkout
    # itself, and a command that creates something under it then writes into
    # the working tree. dr-setup now creates the ssh config directory, which
    # is exactly such a command. Worse, when the derived directory holds no
    # 'sandboxes', dr-setup falls back to the real LOCALAPPDATA, so a test
    # would write into the sbx installation of whoever runs it.
    #
    # Suites that call dr_fake_sbx_root themselves still work: it is
    # idempotent, and it reports the same paths.
    dr_fake_sbx_root
    # A custom fixture root can be inside a checkout. Plain-directory tests
    # must never discover or write the enclosing real repository.
    local fixture_root
    if fixture_root=$(dr_win_root 2>/dev/null); then
        export GIT_CEILING_DIRECTORIES="$fixture_root${GIT_CEILING_DIRECTORIES:+:$GIT_CEILING_DIRECTORIES}"

        # dr_stage stages OUTSIDE the repository now, and its default root is
        # the real %LOCALAPPDATA%\Draugr\stage. A test must not write there.
        # The name is the same throwaway directory that dr_test_teardown
        # removes, by both of its two routes.
        export DRAUGR_STAGE_ROOT="$fixture_root/draugr-test.${DR_TMP##*/}/stage"
    fi
}

dr_test_teardown() {
    [ -n "${DR_TMP:-}" ] && [ -d "$DR_TMP" ] && rm -rf "$DR_TMP"

    # The Windows-drive scratch directory is outside $TMPDIR, so nothing else
    # cleans it. Its name COMES FROM $DR_TMP, and is not kept in a variable,
    # because each caller writes
    #
    #     REPO=$(dr_make_win_repo)
    #
    # A command substitution is a subshell. An `export` in it never reaches
    # this function. That is how 5311 directories collected under C:\Temp
    # before somebody looked: about thirty for each test run, silently.
    if [ -n "${DR_WIN_TMP:-}" ] && [ -d "$DR_WIN_TMP" ]; then
        rm -rf "$DR_WIN_TMP"
    elif [ -n "${DR_TMP:-}" ]; then
        local root
        root=$(dr_win_root 2>/dev/null) && rm -rf "$root/draugr-test.${DR_TMP##*/}"
    fi
    return 0
}

# A throwaway git repo. It is NOT under a real /mnt/<drive>/ path, so it fails
# dr_require_win_path, on purpose. Unit tests test the path translation against
# literal strings. Thus those tests can run on each OS.
dr_make_repo() {
    local name=${1:-testrepo}
    local dir="$DR_TMP/$name"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email test@example.com
    git -C "$dir" config user.name Test
    printf 'hello\n' > "$dir/README.md"
    git -C "$dir" add -A
    git -C "$dir" commit -qm "first"
    printf '%s' "$dir"
}

# Source common.sh in the current shell, for unit-testing its functions.
dr_load_common() {
    # shellcheck source=../lib/common.sh
    . "$DR_ROOT/lib/common.sh"
}

# --- a terminal ---------------------------------------------------------------
#
# dr-go and dr-shell need a terminal for interactive sessions. Use
# tests/pty_run.py because Python runs in the mound, CI, and WSL. The
# earlier `script -qec "$*" /dev/null` needs bsdextrautils, which the
# sbx base image leaves out.
#
# dr_pty returns the child status. Bash exports a prefix such as
# DR_MOCK_STATE=running for the duration of a function call.
dr_pty() {
    python3 "$DR_ROOT/tests/pty_run.py" "$*"
}

# --- repos on a Windows drive ------------------------------------------------
#
# Each mound command calls dr_require_win_path. Thus a test of one needs a repo
# whose path starts with /mnt/<letter>/. The test only matches strings, with no
# hypervisor. Thus each writable directory under such a path works:
#
#   in WSL      /mnt/c is the real C: drive
#   in CI       a plain directory that the workflow creates with sudo
#   in a mound  one that the suite makes for itself, see dr_win_root_make
#   elsewhere   nothing, and the tests that need one skip, and do not fail
#
# $DRAUGR_TEST_WINROOT overrides the search, for people whose drives are in
# another place.
#
# The places to look, in order. A list, and not two literals inside the loop, so
# that a test can empty it and reach the fallback. /mnt/c/Temp comes first. On a
# real machine it is a scratch directory, and the drive root is the C:\ of
# somebody, which must not get test files.
DR_WIN_ROOT_CANDIDATES=(/mnt/c/Temp /mnt/c)

# Create a test root when the search finds no writable Windows-drive path.
# Only create it inside a sandbox. The root user creates it, and the agent
# writes the test fixtures there. tests/harness.bats passes a path as $1.
# shellcheck disable=SC2120
dr_win_root_make() {
    local target=${1:-/mnt/c/Temp}
    [ "${IS_SANDBOX:-}" = 1 ] || return 1
    sudo -n mkdir -p "$target" 2>/dev/null || return 1
    # 1777, because root made it and the tests run as the agent.
    sudo -n chmod 1777 "$target" 2>/dev/null || return 1
    [ -d "$target" ] && [ -w "$target" ] || return 1
    printf '%s' "$target"
}

dr_win_root() {
    local candidate

    # An explicit override replaces the search, and does not add to it. Thus you
    # can point it at nothing, to exercise the skip path. The fallback below
    # must not rescue such a run either.
    if [ -n "${DRAUGR_TEST_WINROOT:-}" ]; then
        [ -d "$DRAUGR_TEST_WINROOT" ] && [ -w "$DRAUGR_TEST_WINROOT" ] || return 1
        printf '%s' "$DRAUGR_TEST_WINROOT"
        return 0
    fi

    # The search: the first candidate that is there and takes a write wins. A
    # directory that exists but refuses one is not a root, and must not be
    # reported as one, or every fixture fails later and somewhere else.
    for candidate in "${DR_WIN_ROOT_CANDIDATES[@]}"; do
        if [ -d "$candidate" ] && [ -w "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done

    # Nothing on this machine. Inside a mound, make one. In each other place
    # this answers 1, and the caller skips.
    dr_win_root_make
}

# --- a stand-in for the git repository of the mound -------------------------
#
# dr-sync and related commands use ssh://<name>.sbx/<mound path>.
# Set Git's url.<base>.insteadOf in the test repo to fetch from a local
# clone. The test uses the real fetch operation, ref names, and commit count.
# Print the local clone's path so that the test can make agent commits.
dr_fake_mound() {
    local repo=$1 name=$2 url mound fake

    # The URL that Draugr derives. It must match exactly, so it is built the
    # same way as in dr_sandbox_url. /mnt is removed to give the mound path.
    mound=${repo#/mnt}
    url="ssh://$name.sbx$mound"

    fake="$DR_TMP/mound-$name"
    git clone -q "$repo" "$fake"
    git -C "$fake" config user.email agent@example.com
    git -C "$fake" config user.name Agent

    # Rewrite that exact URL to the local path, for this repo only.
    git -C "$repo" config "url.$fake.insteadOf" "$url"
    printf '%s' "$fake"
}

# Give dr-rm and dr-up --recreate a repository to query for agent commits.
# Those commands also check for unexported memory and hosts opened by hand.
# Tests for those later guards need the commit query to succeed first.
# Use dr_sandbox_name to derive the same name as the commands.
dr_mound_answers() {
    local repo=${1:-$REPO} name
    name=$(. "$DR_ROOT/lib/common.sh" && dr_sandbox_name "$repo") || return 1
    dr_fake_mound "$repo" "$name" >/dev/null
}

# --- a fake sbx installation tree ---------------------------------------------
#
# dr-scan finds the shared skills store with a walk up from sbx.exe:
# <root>/bin/sbx.exe -> <root>/sandboxes/state/agent-skills. If DRAUGR_SBX
# points directly at tests/mocks/sbx, it looks in the repo. Thus this puts a
# copy of the mock in a throwaway tree.
#
# Sets DR_SKILLS_DIR, and does not print it. Else, the caller must write
# $(dr_fake_sbx_root). A command substitution is a subshell, so the `export
# DRAUGR_SBX` is lost when it returns.
dr_fake_sbx_root() {
    local root="$DR_TMP/sbxroot"
    mkdir -p "$root/bin" "$root/sandboxes/state/agent-skills"
    cp "$DR_ROOT/tests/mocks/sbx" "$root/bin/sbx"
    chmod +x "$root/bin/sbx"
    export DRAUGR_SBX="$root/bin/sbx"
    DR_SKILLS_DIR="$root/sandboxes/state/agent-skills"
    export DR_SKILLS_DIR
}

# --- a stand-in for the filesystem of the mound -----------------------------
#
# The partner of dr_fake_mound. That one is a stand-in for the git repo of the
# mound, and this one for its disk. Sets DR_MOCK_MOUND, which makes the mock sbx
# run 'exec' and 'cp' against a real directory tree. Also sets DR_MEMDIR, the
# place of the memory of this repo in it.
#
# Sets, and does not print, for the same reason as dr_fake_sbx_root. With
# $(dr_mound_memory_dir …), it runs in a subshell, and loses the export.
#
# The project key comes from here, independently of dr_mem_key. Remove /mnt, and
# each "/" becomes "-". If the two are ever different, the tests fail. That is
# the full value. A translation that only agrees with itself is untested.
dr_mound_memory_dir() {
    local repo=$1 key
    key=$(printf '%s' "${repo#/mnt}" | tr '/' '-')
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    DR_MEMDIR="$DR_MOCK_MOUND/home/agent/.claude/projects/$key/memory"
    export DR_MEMDIR
}

# The same, for Codex. Codex files nothing under the name of the project. Thus
# there is no key, and the repo is not an argument. DR_CODEXDIR is $CODEX_HOME
# in the stand-in tree. The memories are one level below it, and the databases
# are directly in it. Written here, not derived from the module, for the same
# reason as above. A layout that only agrees with itself is untested.
dr_mound_codex_dir() {
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    DR_CODEXDIR="$DR_MOCK_MOUND/home/agent/.codex"
    export DR_CODEXDIR
}

# Define the expected Antigravity paths independently of the adapter. The
# store always uses ~/.gemini/antigravity-cli, so this helper needs no
# repository argument.
# DR_GEMINIDIR is the base directory for transfers. It contains both the
# store (DR_AGYDIR) and config/projects. Tests need both paths to detect
# missing project records.
dr_mound_agy_dir() {
    export DR_MOCK_MOUND="$DR_TMP/mound-fs"
    DR_GEMINIDIR="$DR_MOCK_MOUND/home/agent/.gemini"
    DR_AGYDIR="$DR_GEMINIDIR/antigravity-cli"
    export DR_GEMINIDIR DR_AGYDIR
}

# A gitignored secret, with the .gitignore committed, so that the working tree
# is CLEAN. That is important. A dirty tree makes dr-go refuse for its own
# reasons. A scan test that fails on the clean-tree test tests nothing.
dr_add_ignored_secret() {
    local repo=$1 name=${2:-secrets.env}
    printf '%s\n' "$name" >> "$repo/.gitignore"
    git -C "$repo" add .gitignore
    git -C "$repo" commit -qm "ignore $name"
    printf 'AWS_SECRET=hunter2\n' > "$repo/$name"
}

# Make a commit in the stand-in, as the agent does.
dr_mound_commit() {
    local fake=$1 msg=${2:-agent work}
    printf '%s\n' "$msg" >> "$fake/agent.txt"
    git -C "$fake" add -A
    git -C "$fake" commit -qm "$msg"
}

# Prints the repo path. Call it as:
#   repo=$(dr_make_win_repo) || skip "no writable Windows drive path"
#
# Name the scratch directory from $DR_TMP so teardown can find it.
# Callers run this function inside command substitution. They receive
# the printed path but cannot receive an exported variable from it.
dr_make_win_repo() {
    local root name=${1:-testrepo} dir
    root=$(dr_win_root) || return 1

    # Under $root, not $TMPDIR. That is the full purpose. The path must start
    # with /mnt/<letter>/ to be accepted.
    DR_WIN_TMP="$root/draugr-test.${DR_TMP##*/}"
    mkdir -p "$DR_WIN_TMP" || return 1
    export DR_WIN_TMP
    dir="$DR_WIN_TMP/$name"

    # One commit, so that the tree is clean and has history. The clean-tree test
    # of dr-go and the clone itself both need one commit or more.
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email test@example.com
    git -C "$dir" config user.name Test
    printf 'hello\n' > "$dir/README.md"
    git -C "$dir" add -A
    git -C "$dir" commit -qm "first"
    printf '%s' "$dir"
}

# Read a fixed Forge port from lib/forge/ports.conf. Only tests for the exact
# port values need to specify the numbers themselves.
dr_pinned_port() {
    local name=$1 value
    value=$(sed -n "s/^${name}=\([0-9][0-9]*\)$/\1/p" "$DR_ROOT/lib/forge/ports.conf")
    [ -n "$value" ] || { echo "ports.conf does not define $name" >&2; return 1; }
    printf '%s' "$value"
}
