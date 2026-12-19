#!/usr/bin/env bash
# lint-comments.sh: check that long blocks of code have a comment.
#
# A block is a run of nonblank lines. Give any block with more than
# MAX lines of code at least one comment. A comment directly above a
# function counts if no blank line separates them. Skip heredoc bodies,
# which hold data or text for another command.
#
#   ./tests/lint-comments.sh                 check the same files as CI
#   ./tests/lint-comments.sh lib/common.sh   check one file
#   MAX=8 ./tests/lint-comments.sh ...       set a different limit
set -euo pipefail

max=${MAX:-5}
status=0

# Keep the default file list here so CI and local runs use the same list.
if [ $# -eq 0 ]; then
    root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
    set -- "$root"/lib/common.sh "$root"/lib/agents/*.sh "$root"/lib/plugins/*.sh "$root"/lib/forge/*.sh "$root"/install.sh \
           "$root"/bin/* "$root"/tests/mocks/sbx "$root"/tests/helper.bash \
           "$root"/tests/lint-comments.sh "$root"/tests/executable-paths.sh \
           "$root"/tests/lint-inverted.sh "$root"/tests/lint-native-stderr.sh \
           "$root"/tests/lint-pkill-scope.sh "$root"/tests/lint-param-case.sh \
           "$root"/.githooks/* "$root"/share/ollama-proxy/ollama-proxy
fi

for file in "$@"; do
    [ -f "$file" ] || continue

    # Check each block at a blank line or the end of the file.
    result=$(awk -v max="$max" -v file="$file" '
        function flush() {
            # Report a long block when it has no comment.
            if (code > max && comments == 0)
                printf "%s:%d: %d lines of code with no comment\n", file, start, code
            code = 0; comments = 0; start = 0
        }

        # Skip heredoc content until its terminator.
        heredoc != "" {
            line = $0
            sub(/^[[:space:]]+/, "", line)      # <<- allows an indented tag
            if (line == heredoc) heredoc = ""
            next
        }

        # A blank line ends the current block.
        /^[[:space:]]*$/ { flush(); next }

        # Count a comment toward the current block.
        /^[[:space:]]*#/ {
            if (start == 0) start = NR
            comments++
            next
        }

        # Count each line of code.
        {
            if (start == 0) start = NR
            code++

            # Remember the tag. A quoted or indented heredoc also uses
            # the tag alone on its closing line.
            if (match($0, /<<-?[[:space:]]*["'"'"']?[A-Za-z_][A-Za-z0-9_]*["'"'"']?/)) {
                tag = substr($0, RSTART, RLENGTH)
                gsub(/^<<-?[[:space:]]*|["'"'"']/, "", tag)
                heredoc = tag
            }
        }

        END { flush() }
    ' "$file")

    # Check every file before returning failure.
    if [ -n "$result" ]; then
        printf '%s\n' "$result"
        status=1
    fi
done

# Print the advice to stdout so it follows the findings in a pipe.
if [ "$status" -ne 0 ]; then
    printf '\nEach block above needs a one-line comment. See docs/HACKING.md.\n'
fi
exit "$status"
