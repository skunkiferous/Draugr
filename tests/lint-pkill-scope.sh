#!/usr/bin/env bash
# lint-pkill-scope.sh: find test patterns that can match another test's processes.
#
# Include a path from $DR_TMP, $DR_MOCK_MOUND, or $BATS_TEST_TMPDIR in
# test patterns for pkill -f and pgrep -f. Each identifies one test.
# $BATS_FILE_TMPDIR is shared by tests within a file.
#
# CI runs bats -j 8. Two tests in tests/mem.bats used to stop each
# other's mock agent. The pattern that caused the failure was:
#
#     pkill -f "/.local/share/claude/versions/9.9.9"
#
# Include the path of the test's mock mound:
#
#     pkill -f "$DR_MOCK_MOUND/home/agent/.local/share/claude/versions/9.9.9"
#
# When a pattern cannot include that path, use a PID or parent PID.
# killall only takes a program name, so this check always flags it.
# Add to SCOPES only when a variable is unique to each test.
#
#   ./tests/lint-pkill-scope.sh                  check the same files as CI
#   ./tests/lint-pkill-scope.sh tests/mem.bats   check one file
set -euo pipefail

# DR_TMP comes from mktemp in setup(). DR_MOCK_MOUND is inside it.
# Bats creates a BATS_TEST_TMPDIR for each test.
# Use bracket expressions for literal characters in the awk pattern.
SCOPES='[$][{]?(DR_TMP|DR_MOCK_MOUND|BATS_TEST_TMPDIR)[}]?'

status=0

# Share the default file list between CI and local runs.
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
            # Ignore blank lines and comments.
            if (line == "" || substr(line, 1, 1) == "#") next

            # killall cannot restrict a match by path.
            if (line ~ /(^|[^[:alnum:]_])killall([[:space:]]|$)/) {
                printf "%s:%d: killall can match a process from any test.\n          %s\n",
                       file, NR, line > "/dev/stderr"
                bad++
                next
            }

            # -f matches the full command line. The tests do not use
            # name-only matches for these calls.
            if (line !~ /(^|[^[:alnum:]_])(pkill|pgrep)([[:space:]]|$)/) next
            if (line !~ /-[a-zA-Z]*f([[:space:]]|$)/) next
            if (line ~ scopes) next

            # Print the line so the user can see which pattern to fix.
            printf "%s:%d: This pattern needs a path that belongs to this test.\n          %s\n",
                   file, NR, line > "/dev/stderr"
            bad++
        }
        # Return failure if this file has a finding.
        END { exit (bad > 0) }
    ' "$f" || status=1
done

# Give the fix once after listing the findings.
if [ "$status" -ne 0 ]; then
    printf '\n'
    printf 'CI runs tests in parallel. Each pattern above can match a process from another test.\n' >&2
    printf 'Include a path under $DR_TMP or $DR_MOCK_MOUND, or use a PID.\n' >&2
    printf 'See docs/HACKING.md for examples.\n' >&2
fi
exit "$status"
