#!/usr/bin/env bash
# lint-inverted.sh: find Bats assertions that cannot fail the test.
#
# Keep a bare ! command as the last command in a test. Like set -e,
# Bats continues after an inverted command fails. When it comes last,
# its exit code becomes the result of the test.
#
#   @test "inverted, LAST command" { ! true; }            -> not ok   (fails)
#   @test "inverted, MID test"     { ! true; true; }      -> ok       (PASSES)
#   @test "plain failure, MID test" { false; true; }      -> not ok   (fails)
#
# A previous check found 16 inverted assertions that could not fail.
# Two still passed when a mutation test restored the defect.
#
# Add || return 1 to an inverted assertion that comes before another
# command, for example:
#
#   ! grep -q nope file || return 1
#
# You can use run cmd followed by [ "$status" -ne 0 ]. run replaces
# $status and $output, so finish checking any previous result first.
#
# The line-based check can flag inverted commands in conditions.
# Conditions such as if ! cmd use the result to pick a branch.
#
#   ./tests/lint-inverted.sh                check the same files as CI
#   ./tests/lint-inverted.sh tests/x.bats   check one file
set -euo pipefail

status=0

# Without arguments, use the same list of Bats files as CI.
if [ $# -eq 0 ]; then
    root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
    set -- "$root"/tests/*.bats
fi

for f in "$@"; do
    [ -f "$f" ] || continue
    # Record inverted lines and the last command in each test. Check
    # their positions when the test ends. Skip blank lines and comments.
    awk -v file="$f" '
        # Keep the test name for the report.
        /^@test / { intest = 1
                    name = $0
                    sub(/^@test[[:space:]]+"?/, "", name)
                    sub(/"?[[:space:]]*\{[[:space:]]*$/, "", name)
                    delete inv; ninv = 0; last = 0; next }
        !intest { next }
        /^}[[:space:]]*$/ {
            # Allow an explicit return or fail after an inverted command.
            for (i = 1; i <= ninv; i++)
                if (inv[i] != last)
                    printf "%s:%d: This inverted assertion cannot fail the test because another command follows it.\n          %s\n          in %s\n",
                           file, inv[i], invtext[inv[i]], name > "/dev/stderr"
            for (i = 1; i <= ninv; i++) if (inv[i] != last) bad++
            intest = 0; next
        }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (line == "" || substr(line, 1, 1) == "#") next
            last = NR
            # An inverted line that already has its own `|| return` (or `||
            # fail`) is fine in each place. That is the fix. Its full purpose is
            # that the failure does not depend on set -e now.
            if (line ~ /^![[:space:]]/ && line !~ /\|\|[[:space:]]*(return|fail)([[:space:]]|$)/) {
                inv[++ninv] = NR; invtext[NR] = line
            }
        }
        END { exit (bad > 0) }
    ' "$f" || status=1
done

# Give the fix once after listing the findings.
if [ "$status" -ne 0 ]; then
    printf '\n'
    printf 'Bats can pass after any of these assertions fails.\n' >&2
    printf 'Add || return 1, or use run and check the exit status.\n' >&2
    printf 'See docs/HACKING.md for examples.\n' >&2
fi
exit "$status"
