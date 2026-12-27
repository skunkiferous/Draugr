#!/usr/bin/env bash
# lint-param-case.sh finds assignments that differ from a [switch] parameter
# only in case. PowerShell treats $replaceOnly and $ReplaceOnly as the same
# variable. This assignment tries to store a string in a switch.
#
#     $replaceOnly = if ($ReplaceOnly) { ' -ReplaceOnly' } else { '' }
#
# PowerShell reports the following error.
#
#     Cannot convert value "System.String" to type
#     "System.Management.Automation.SwitchParameter".
#
# With $ErrorActionPreference = 'Continue', the script keeps running. The
# command line then contains "True" or "False". In guest.ps1, a key comment
# ended in "False" even though dr-forge key add reported success.
#
# Use a distinct variable name. This test covers only switch parameters. A
# string parameter already accepts a string.
#
#   ./tests/lint-param-case.sh                     check the same files as CI
#   ./tests/lint-param-case.sh lib/forge/x.ps1     check one file
set -euo pipefail

status=0

# With no arguments, use the same PowerShell files as CI.
if [ $# -eq 0 ]; then
    root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
    set -- "$root"/lib/forge/*.ps1 "$root"/lib/forge/guest/*.ps1
fi

for f in "$@"; do
    [ -f "$f" ] || continue
    awk -v file="$f" '
        FNR == 1 { inparam = 0; depth = 0; delete sw }

        # A param block starts a line. Read it until its parentheses close.
        !inparam && /^[[:space:]]*param[[:space:]]*\(/ { inparam = 1; depth = 0 }
        inparam {
            line = $0
            opens = gsub(/\(/, "(", line)
            closes = gsub(/\)/, ")", line)
            depth += opens - closes
            if (match($0, /\[switch\][[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*/)) {
                name = substr($0, RSTART, RLENGTH)
                sub(/.*\$/, "", name)
                sw[tolower(name)] = name
            }
            if (depth <= 0) { inparam = 0 }
            next
        }

        # An assignment, and not a comparison such as -eq or ==.
        {
            if (!match($0, /^[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[^=]/)) next
            v = substr($0, RSTART, RLENGTH)
            sub(/^[[:space:]]*\$/, "", v)
            sub(/[[:space:]]*=.*/, "", v)
            key = tolower(v)
            if (!(key in sw) || v == sw[key]) next
            printf "%s:%d: $%s assigns the parameter [switch]$%s, which PowerShell\n", \
                file, FNR, v, sw[key]
            printf "%s:%d:   reads as the same variable. Rename the local variable.\n", file, FNR
            found = 1
        }
        END { if (found) exit 1 }
    ' "$f" || status=1
done

exit "$status"
