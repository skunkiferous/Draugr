#!/usr/bin/env bash
# lint-native-stderr.sh: find native stderr redirects that can stop PowerShell.
#
# PowerShell 5.1 turns native stderr into NativeCommandError when a
# script redirects it with 2>$null or 2>&1. With
# $ErrorActionPreference = 'Stop', that error ends the script.
#
# For example, on a fresh install schtasks /query wrote an error to
# stderr when a scheduled task was absent. The redirect made
# install-shot.ps1 fail before it could create the task.
#
# Use a cmdlet when available, such as Get-ScheduledTask or Get-Service.
# For native commands, set the preference to Continue for the call and
# restore it afterward:
#
#          $eapWas = $ErrorActionPreference
#          $ErrorActionPreference = 'Continue'
#          try { $out = & thing.exe -args 2>&1 } finally { $ErrorActionPreference = $eapWas }
#
# provision.ps1 provides Invoke-Native for this. The linter recognizes it.
#
#   ./tests/lint-native-stderr.sh                  check the same files as CI
#   ./tests/lint-native-stderr.sh lib/forge/x.ps1   check one file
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
        # PowerShell starts on Continue. Report only known Stop settings.
        FNR == 1 { pref = "Continue"; inhere = 0; natdepth = 0 }

        # Skip here-strings until their closing tags. Some contain
        # generated scripts with their own preferences.
        inhere == 1 {
            if ($0 ~ ("^" hereend)) { inhere = 0 }
            next
        }
        /@['"'"'"][[:space:]]*$/ {
            hereend = ($0 ~ /@'"'"'[[:space:]]*$/) ? "'"'"'@" : "\"@"
            inhere = 1; next
        }

        # Skip comments.
        { line = $0; sub(/^[[:space:]]+/, "", line) }
        substr(line, 1, 1) == "#" { next }

        # Follow a variable that saves and restores the preference.
        # A guarded call should not leave the tracker on Continue.
        /\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*\$ErrorActionPreference[[:space:]]*$/ {
            v = $0
            sub(/^[[:space:]]*\$/, "", v); sub(/[[:space:]]*=.*$/, "", v)
            saved[v] = pref
        }
        /\$ErrorActionPreference[[:space:]]*=[[:space:]]*.(Stop|Continue|SilentlyContinue|Inquire|Ignore)./ {
            match($0, /(Stop|Continue|SilentlyContinue|Inquire|Ignore)/)
            pref = substr($0, RSTART, RLENGTH)
        }
        # Track brace depth because Invoke-Native can span several lines.
        {
            depth = 0
            n = split($0, ch, "")
            for (i = 1; i <= n; i++) {
                if (ch[i] == "{") depth++
                else if (ch[i] == "}") depth--
            }
            opens_native = ($0 ~ /Invoke-Native[[:space:]]*\{/)
            inside_native = (natdepth > 0 || opens_native)
            natdepth += (opens_native || natdepth > 0) ? depth : 0
            if (natdepth < 0) natdepth = 0
        }

        # Ignore >nul 2>&1 in generated command prompt text.
        {
            hit = (pref == "Stop" && !inside_native && line ~ /2>\$null|2>&1/ &&
                   line !~ />nul[[:space:]]*2>&1/)
            if (hit) {
                printf "%s:%d: This stderr redirect can stop PowerShell because $ErrorActionPreference is Stop.\n          %s\n",
                       file, FNR, substr(line, 1, 96) > "/dev/stderr"
                bad++
            }
        }

        # Check the line before restoring a saved value. A try/finally
        # can call the command and restore the preference on one line.
        # A literal assignment to Continue takes effect before the check.
        /\$ErrorActionPreference[[:space:]]*=[[:space:]]*\$[A-Za-z_]/ {
            v = $0
            sub(/^.*\$ErrorActionPreference[[:space:]]*=[[:space:]]*\$/, "", v)
            sub(/[^A-Za-z0-9_].*$/, "", v)
            pref = (v in saved) ? saved[v] : "Unknown"
        }
        END { exit (bad > 0) }
    ' "$f" || status=1
done

# Give the fix once after listing the findings.
if [ "$status" -ne 0 ]; then
    printf '\n'
    printf 'PowerShell 5.1 treats redirected native stderr as a terminating error under Stop.\n' >&2
    printf 'Use a cmdlet, or set the preference to Continue for the call.\n' >&2
    printf 'See Invoke-Native in provision.ps1 and the examples in docs/FORGE.md.\n' >&2
fi
exit "$status"
