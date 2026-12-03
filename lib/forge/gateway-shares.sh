#!/usr/bin/env bash
# Reconcile the read-only mount shares inside a Forge gateway. The host passes
# only explicitly approved paths that are also declared :ro.
set -euo pipefail

config=$1
shift
fail() { printf 'gateway SMB shares: %s\n' "$1" >&2; exit 1; }

begin='# >>> draugr read-only mounts >>>'
end='# <<< draugr read-only mounts <<<'
previous="$config.draugr-previous"

managed_shares() {
    awk -v begin="$begin" -v end="$end" '
        $0 == begin { managed = 1; next }
        $0 == end { managed = 0; next }
        managed && /^\[mount-[a-z0-9-]+\]$/ { name = substr($0, 2, length($0) - 2) }
        managed && name && /^   path = / { printf "%s\t%s\n", name, substr($0, 11); name = "" }
    ' "$1"
}

# Existing hooks can replace the whole config. Keep the prior definitions
# across the hook and across retries of a failed reload.
remember_shares() {
    local old
    [ -f "$config" ] || return 0
    old=$(managed_shares "$config")
    [ -n "$old" ] || return 0
    # A previous attempt may have updated the file before its reload failed.
    if [ -f "$previous" ]; then
        old=$(LC_ALL=C sort -u "$previous" - <<< "$old")
    fi
    tmp=$(mktemp "$config.draugr.XXXXXX")
    printf '%s\n' "$old" > "$tmp"
    mv -fT -- "$tmp" "$previous"
}

tmp=
trap 'if [ -n "$tmp" ]; then rm -f -- "$tmp"; fi' EXIT
if [ "${1:-}" = --remember ]; then
    remember_shares
    exit 0
fi

# Doctor observes the config of a running Samba daemon. The share list on
# disk does not test an authenticated SMB connection from the Forge.
if [ "${1:-}" = --status ]; then
    pgrep -x smbd >/dev/null || exit 0
    current=$(testparm -s "$config" 2>/dev/null) || fail 'cannot read the running gateway configuration'
    if grep -Fxiq '[vault]' <<< "$current"; then
        vault=$(testparm -s --section-name=vault --parameter-name=path "$config" 2>/dev/null)
        printf 'vault\t%s\n' "$vault"
    fi
    managed_shares "$config"
    exit 0
fi

remember_shares
declare -A shares=()
vault=
if [ -f "$config" ]; then
    current=$(testparm -s "$config" 2>/dev/null) || fail 'the existing Samba configuration is invalid'
    if grep -Fxiq '[vault]' <<< "$current"; then
        vault=$(testparm -s --section-name=vault --parameter-name=path "$config" 2>/dev/null) || fail 'cannot read the vault path'
        [ -n "$vault" ] || fail 'the vault share has no path'
    fi
fi

apply_shares() {
    local effective path options slug share
    tmp=$(mktemp "$config.draugr.XXXXXX")
    # Retain the operator's share definitions and replace our previous block.
    awk -v begin="$begin" -v end="$end" '
        $0 == begin { skip = 1; next }
        $0 == end { skip = 0; next }
        !skip { print }
    ' "$config" > "$tmp"
    effective=$(testparm -s "$tmp" 2>/dev/null) || fail 'the existing Samba configuration is invalid'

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
            printf '\n[%s]\n   path = %s\n   read only = yes\n   follow symlinks = no\n   browseable = yes\n   valid users = agent\n   guest ok = no\n' \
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
}

# Publish only when the hook enabled a vault. Still clear any previous
# managed shares if the hook removed the vault or the config entirely.
if [ -z "$vault" ]; then set --; fi
if [ -n "$vault" ] || [ -e "$previous" ]; then
    if [ -f "$config" ]; then apply_shares "$@"; fi
else
    exit 0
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
    rm -f -- "$previous"
    printf 'gateway SMB shares: smbd does not run. The share list applies when it starts.\n' >&2
    exit 0
fi
smbcontrol smbd reload-config || fail 'smbd runs but refused to reload the new share list'
if [ -f "$previous" ]; then
    declare -A closed=()
    while IFS=$'\t' read -r share path; do
        [ "${shares[$share]:-}" = "$path" ] && continue
        [ -n "${closed[$share]:-}" ] && continue
        # A successful reply alone does not confirm that a client disconnected.
        smbcontrol smbd close-share "$share" || :
        closed["$share"]=1
    done < "$previous"
    rm -f -- "$previous"
fi
