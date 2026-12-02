#!/usr/bin/env bash
# Reconcile the read-only mount shares inside a Forge gateway. The host passes
# only the resolved paths declared :ro in the gateway's DRAUGR_MOUNTS.
set -euo pipefail

config=$1
shift
fail() { printf 'gateway SMB shares: %s\n' "$1" >&2; exit 1; }

# The trusted gateway hook provisions the vault and Samba credential first.
# Its proxy-only and missing-credential paths leave Samba off.
[ -f "$config" ] || exit 0
current=$(testparm -s "$config" 2>/dev/null) || fail 'the existing Samba configuration is invalid'
grep -Fxiq '[vault]' <<< "$current" || exit 0
vault=$(testparm -s --section-name=vault --parameter-name=path "$config" 2>/dev/null) || fail 'cannot read the vault path'
[ -n "$vault" ] || fail 'the vault share has no path'

tmp=$(mktemp "$config.draugr.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT

# Retain the operator's share definitions and replace our previous block.
begin='# >>> draugr read-only mounts >>>'
end='# <<< draugr read-only mounts <<<'
awk -v begin="$begin" -v end="$end" '
    $0 == begin { skip = 1; next }
    $0 == end { skip = 0; next }
    !skip { print }
' "$config" > "$tmp"
effective=$(testparm -s "$tmp" 2>/dev/null) || fail 'the existing Samba configuration is invalid'

declare -A shares=()
for path in "$@"; do
    path=${path%/}
    [ "$path" != "${vault%/}" ] || continue
    # Paths containing Samba substitutions or line syntax cannot be carried
    # verbatim in smb.conf. Require an actual read-only mount at this exact path.
    case "$path" in
        *'%'*|*\\*|*'#'*|*';'*|*[[:cntrl:]]*) fail "cannot export path literally: $path" ;;
    esac
    if [ "$(realpath -e -- "$path" 2>/dev/null)" != "$path" ]; then
        fail "'$path' is missing or is not a canonical mount path. Run dr-up --recreate."
    fi
    options=$(findmnt -rn -o OPTIONS --mountpoint "$path") || fail \
        "'$path' is not mounted. Run dr-up --recreate."
    if [[ "$options" == *$'\n'* || ",$options," != *,ro,* ]]; then
        fail "'$path' is not mounted read-only. Check DRAUGR_MOUNTS and run dr-up --recreate."
    fi

    # Samba names are case-insensitive. Use a reserved prefix and a slug of
    # the final directory name, with a stable fallback for a non-ASCII name.
    slug=$(printf '%s' "${path##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -cs 'a-z0-9' '-' | sed 's/^-//;s/-$//')
    if [ -z "$slug" ]; then
        slug=$(printf '%s' "$path" | sha256sum)
        slug=${slug:0:12}
    fi
    share="mount-${slug:0:63}"
    [ "${shares[$share]:-}" != "$path" ] || continue
    if [ -n "${shares[$share]:-}" ] || grep -Fxiq -- "[$share]" <<< "$effective"; then
        fail "SMB share name '$share' for '$path' is already in use"
    fi
    shares["$share"]=$path
done

if [ "${#shares[@]}" -gt 0 ]; then
    printf '%s\n' "$begin" >> "$tmp"
    # Sort for a stable config and validate it before replacing the live file.
    while IFS= read -r share; do
        printf '\n[%s]\n   path = %s\n   read only = yes\n   follow symlinks = no\n   browseable = yes\n   valid users = agent\n' \
            "$share" "${shares[$share]}" >> "$tmp"
    done < <(printf '%s\n' "${!shares[@]}" | LC_ALL=C sort)
    printf '%s\n' "$end" >> "$tmp"
fi
testparm -s "$tmp" >/dev/null 2>&1 || fail 'the proposed Samba configuration is invalid'
if ! cmp -s -- "$config" "$tmp"; then
    chown --reference="$config" "$tmp"
    chmod --reference="$config" "$tmp"
    mv -fT -- "$tmp" "$config"
fi

# Reload even when the hook just rewrote an identical config. The daemon can
# still hold the previous share list in memory.
#
# A STOPPED DAEMON IS NOT A FAILURE OF THIS SCRIPT, and the two cases need
# different words. With no smbd, the file on disk is already right and smbd
# reads it when the hook next starts it, so this reports and succeeds. The
# question is the one the hook itself asks: `pgrep -x smbd || smbd -D`.
#
# With a RUNNING smbd, a refused reload is the bug this feature exists to end:
# the share is in the file, the live daemon still serves the old list, and the
# Forge still cannot see the directory. Thus that failure is loud, and
# "it applies at the next start" would be a false comfort for it.
if ! pgrep -x smbd >/dev/null; then
    printf 'gateway SMB shares: smbd does not run. The share list applies when it starts.\n' >&2
    exit 0
fi
smbcontrol smbd reload-config || fail 'smbd runs but refused to reload the new share list'
