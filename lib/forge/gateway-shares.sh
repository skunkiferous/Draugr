#!/usr/bin/env bash
# Update the SMB shares in a Forge gateway. The host passes paths that
# the operator approved and configured as :ro mounts.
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

# A hook can replace the whole Samba configuration. Save the managed shares
# before the hook runs. Keep them if Samba fails to reload the new file.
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

# Report configured shares when Samba runs. An authenticated SMB connection
# from the Forge requires a separate test.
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
        # Reject characters that smb.conf can interpret as configuration syntax.
        # Require a read-only mount at the exact approved path.
        case "$path" in
            *'%'*|*\\*|*'#'*|*';'*|*[[:cntrl:]]*) fail "Samba cannot use this export path as written: $path" ;;
        esac
        if [ "$(realpath -e -- "$path" 2>/dev/null)" != "$path" ]; then
            fail "'$path' is missing or does not match the mounted path. Run dr-up --recreate."
        fi
        options=$(findmnt -rn -o OPTIONS --mountpoint "$path") || fail \
            "'$path' is not mounted. Run dr-up --recreate."
        if [[ "$options" == *$'\n'* || ",$options," != *,ro,* ]]; then
            fail "'$path' is not mounted read-only. Check DRAUGR_MOUNTS and run dr-up --recreate."
        fi

        # Samba ignores case in share names. Use mount- followed by the last
        # path component in lowercase ASCII. If that is empty, use a hash.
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

# A running Samba daemon can still hold an older share list. Reload it
# even if the hook wrote the same file. If reload fails, report that Samba
# can still serve the old shares. A stopped daemon reads the file at startup.
if ! pgrep -x smbd >/dev/null; then
    rm -f -- "$previous"
    printf 'gateway SMB shares: Samba is stopped. It will read the share list when it starts.\n' >&2
    exit 0
fi
smbcontrol smbd reload-config || fail 'the running Samba daemon failed to reload the share list'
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
