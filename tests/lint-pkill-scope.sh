#!/usr/bin/env bash
# lint-pkill-scope.sh: find process-matching patterns in tests that can kill
# another test's processes.
#
# THE RULE: in tests/, a `pkill -f` or `pgrep -f` pattern must name this test's
# own temporary tree. `$DR_TMP`, `$DR_MOCK_MOUND` and `$BATS_TEST_TMPDIR` are
# per test. A pattern without one of them matches the processes of EVERY test.
#
# WHY, measured: CI was red on every push from 0.8.0 to 0.10.0, always the same
# two tests in tests/mem.bats, while every local run passed. `stop_fakes` ended
# with
#
#     pkill -f "/.local/share/claude/versions/9.9.9"
#
# which has no tree prefix, while the decoy pattern on the next line was scoped
# to `$DR_TMP`. Exactly two tests start an agent stand-in. CI runs `bats -j 8`,
# so whichever of the two finished first killed the other one's stand-in; the
# probe then found nothing and both tests failed. The decoy test, whose pattern
# was scoped, never failed on any of those four runs. That asymmetry is what
# named the cause after the job log finally arrived.
#
# It cost four red releases, and `tmp/predict-ci.sh` cannot find it: the
# prediction harness reproduces PATH, WSL_DISTRO_NAME and the /mnt spelling,
# but a race between tests needs real contention. Thus a rule, read from the
# source, rather than a run that has to be unlucky.
#
# `$BATS_FILE_TMPDIR` is NOT per test, and is not accepted. This incident is the
# proof: both tests were in one file and still collided, so bats -j runs tests
# of the same file at the same time.
#
# THE FIX is to put the tree in the pattern:
#
#     pkill -f "$DR_MOCK_MOUND/home/agent/.local/share/claude/versions/9.9.9"
#
# When a pattern cannot carry the tree, kill by pid instead. `pkill -P "$pid"`
# and `kill "$pid"` are already scoped, and are not flagged. tests/dep.bats
# says the same thing in a comment: "By pid file, not by a pkill pattern."
#
# `killall` takes a program name and can never be scoped. It is always flagged.
#
# To accept a new per-test variable, add it to SCOPES below, with the reason it
# is unique per test. Do not add one that is merely usually unique.
#
#   ./tests/lint-pkill-scope.sh                  all that CI checks. Use this one
#   ./tests/lint-pkill-scope.sh tests/mem.bats   only these files
set -euo pipefail

# Per-test, each for a stated reason:
#   DR_TMP            tests/helper.bash sets it from mktemp -d in setup()
#   DR_MOCK_MOUND     $DR_TMP/mound-fs, so it inherits that
#   BATS_TEST_TMPDIR  bats makes one per test
#
# Bracket expressions, not backslashes. awk's ERE has no `\$`: it warns, treats
# it as a plain `$`, and a plain `$` is the end-of-line anchor, so the pattern
# then matches nothing and the lint flags every line including the correct
# ones. [$] and [{] say literal with no escaping at all.
SCOPES='[$][{]?(DR_TMP|DR_MOCK_MOUND|BATS_TEST_TMPDIR)[}]?'

status=0

# With no arguments, the files CI checks. The list is here, not in
# .github/workflows/ci.yml, for the reason in lint-comments.sh: one list, so
# that a local run checks exactly what CI checks.
if [ $# -eq 0 ]; then
    root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
    set -- "$root"/tests/*.bats "$root"/tests/helper.bash
fi

for f in "$@"; do
    [ -f "$f" ] || continue
    awk -v file="$f" -v scopes="$SCOPES" '
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            # A comment is documentation, not a call. tests/repo.bats quotes a
            # pgrep in a comment on purpose.
            if (line == "" || substr(line, 1, 1) == "#") next

            # killall names a program and can never name a tree.
            if (line ~ /(^|[^[:alnum:]_])killall([[:space:]]|$)/) {
                printf "%s:%d: killall matches the processes of every test\n          %s\n",
                       file, NR, line > "/dev/stderr"
                bad++
                next
            }

            # pkill/pgrep matter only with a -f style flag: without it they
            # match a program name, which these tests do not use, and with it
            # they match a whole command line.
            if (line !~ /(^|[^[:alnum:]_])(pkill|pgrep)([[:space:]]|$)/) next
            if (line !~ /-[a-zA-Z]*f([[:space:]]|$)/) next
            if (line ~ scopes) next

            # The line itself comes with the finding. The fix is to add the
            # tree to the pattern, so the reader needs to see the pattern.
            printf "%s:%d: this pattern is not scoped to the test, so it matches every test\n          %s\n",
                   file, NR, line > "/dev/stderr"
            bad++
        }
        # Non-zero for a file with a finding, which the loop below turns into
        # the status of the whole run.
        END { exit (bad > 0) }
    ' "$f" || status=1
done

# Once, after the list. The fix is the same for all of them.
if [ "$status" -ne 0 ]; then
    printf '\n'
    printf 'Each pattern above also matches the processes of other tests, and CI\n' >&2
    printf 'runs bats -j 8. Put the test tree in the pattern ($DR_TMP or\n' >&2
    printf '$DR_MOCK_MOUND), or kill by pid. The header of this script has the\n' >&2
    printf 'four red releases this caused. docs/HACKING.md has the rule.\n' >&2
fi
exit "$status"
