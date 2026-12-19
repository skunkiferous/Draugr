#!/usr/bin/env bash
# lint-param-case.sh: find assignments that collide with a parameter switch.
#
# PowerShell matches variable names without case. A script that declares
# [switch]$ReplaceOnly and then writes
#
#     $replaceOnly = if ($ReplaceOnly) { ' -ReplaceOnly' } else { '' }
#
# assigns to the parameter, not to a new variable. The parameter carries the
# SwitchParameter type for the rest of the script, so the string does not
# convert and PowerShell reports
#
#     Cannot convert value "System.String" to type
#     "System.Management.Automation.SwitchParameter".
#
# With $ErrorActionPreference = 'Continue' the script then runs on with the
# switch still in the variable, and the value lands in a command line as
# "True" or "False". guest.ps1 sent a mound key comment with "False" on the
# end, and dr-forge key add reported success.
#
# Give the variable a name that differs in more than its case.
#
# The check covers parameter switches only. A string parameter takes a
# string, so a collision there changes no type, and a local variable of
# that name inside a function is a separate variable in any case.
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
