# shellcheck shell=bash
# Choose which Claude Code plugins to install in an Antigravity mound.
# agy plugin install converts packages from $DRAUGR_PLUGIN_STORE/seed.
# Antigravity needs no separate download or build mound. Add packages with
# DRAUGR_AGENT=claude dr-plugin add. Then enable them for Antigravity.
# $DRAUGR_PLUGIN_STORE/antigravity/library.json records each choice, version
# and commit. When you attach, lib/agents/antigravity.sh compares the
# mounted packages with these records before installation.

# agy reads the plugin name from the manifest. All five test packages
# matched their IDs, including one with a Gemini manifest. Other names can
# differ. If neither manifest supplies a name, use the plugin part of
# <plugin>@<marketplace>.
_dr_ap_name() {
    local dir=$1 id=$2 name=''
    if [ -f "$dir/.claude-plugin/plugin.json" ]; then
        name=$(jq -r '.name // empty' "$dir/.claude-plugin/plugin.json" 2>/dev/null)
    fi
    if [ -z "$name" ] && [ -f "$dir/gemini-extension.json" ]; then
        name=$(jq -r '.name // empty' "$dir/gemini-extension.json" 2>/dev/null)
    fi
    [ -n "$name" ] || name=${id%@*}
    printf '%s' "$name"
}

# Disable the plugin from the saved choice. _dr_ap_record requires the
# package, so it cannot disable a plugin after someone removes the package
# from the Claude library.
_dr_ap_disable() {
    local id=$1 tmp
    if [ -f "$_ap_json" ] && jq -e --arg i "$id" \
        '[.plugins[]? | select(.id == $i)] | length > 0' "$_ap_json" >/dev/null 2>&1
    then
        tmp="$_ap_json.next"
        jq --arg i "$id" \
            '.plugins = [.plugins[]? | if .id == $i then .enabled = false else . end]' \
            "$_ap_json" > "$tmp" || dr_die "could not record $id"
        mv "$tmp" "$_ap_json"
        return 0
    fi

    # Without a saved choice, record the plugin as disabled only if the
    # library still lists it.
    _dr_ap_row "$id" >/dev/null || dr_die \
        "Draugr has no saved choice for $id. The Claude plugin library has no such plugin." \
        "Run dr-plugin list to see the available plugins."
    _dr_ap_record "$id" false
}

# Print the row of the Claude library for one identity, or return 1.
_dr_ap_row() {
    local id=$1 row
    row=$(dr_claude_library_rows | awk -F'\t' -v id="$id" '$1 == id { print; exit }')
    [ -n "$row" ] || return 1
    printf '%s' "$row"
}

# Read the current version, commit and path from the Claude library each
# time you save a choice.
_dr_ap_record() {
    local id=$1 state=$2 row version sha path name tmp
    row=$(_dr_ap_row "$id") || dr_die "not in the Claude plugin library: $id" \
        "Run dr-plugin list to see the available plugins." \
        "To add the plugin, run this command with its repository name." \
        "  DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>"
    IFS=$'\t' read -r _ version sha path <<< "$row"
    dr_simple_name "${id%@*}" || dr_die "unsafe plugin name in $id"
    dr_simple_name "${id#*@}" || dr_die "unsafe marketplace name in $id"
    name=$(_dr_ap_name "$_ap_seed/$path" "$id")
    dr_simple_name "$name" || dr_die "the manifest for $id specifies an invalid plugin name '$name'"
    [ -d "$_ap_seed/$path" ] || dr_die "the Claude library has no files for $id at $path" \
        "Publish it again:  DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>"

    # Replace the entire entry to keep the version and commit together.
    mkdir -p "$_ap_root"
    [ -f "$_ap_json" ] || printf '{"format":1,"plugins":[]}\n' > "$_ap_json"
    tmp="$_ap_json.next"
    jq --arg i "$id" --arg n "$name" --arg v "$version" --arg s "$sha" \
       --arg p "$path" --argjson e "$state" \
       '.plugins = ([.plugins[]? | select(.id != $i)] +
                    [{id:$i, name:$n, version:$v, sha:$s, path:$p, enabled:$e}])
        | .plugins |= sort_by(.id)' \
        "$_ap_json" > "$tmp" || dr_die "could not record $id"
    mv "$tmp" "$_ap_json"
}

# Show where the packages come from and how this project receives them.
_dr_ap_wiring() {
    local dir mount bad
    dr_heading "library in this project"
    # Report writable mounts before any early return. They block dr-up for
    # every agent, even when automatic installation is off.
    if bad=$(dr_plugin_mount_conflict); then
        printf '  %-14s %s\n' "REFUSED" "$bad can give the mound write access to the plugin store" >&2
        printf '  %s\n' "Add the :ro suffix to the mount before you run dr-up." >&2
        return 0
    fi

    if [ "$DRAUGR_AGENT" != antigravity ]; then
        printf '  %s\n' "This project runs $DRAUGR_AGENT, so these choices do not apply here." >&2
        return 0
    fi
    if ! dr_is_true "${DRAUGR_PLUGIN_AUTO:-}"; then
        printf '  %s\n' "DRAUGR_PLUGIN_AUTO is '$DRAUGR_PLUGIN_AUTO', from ${DR_ORIGIN[DRAUGR_PLUGIN_AUTO]}." >&2
        printf '  %s\n' "Draugr skips plugin installation when you attach." >&2
        return 0
    fi
    if ! dir=$(dr_antigravity_mount_dir); then
        printf '  %s\n' "No plugins are enabled. Draugr skips the plugin mount and installation." >&2
        return 0
    fi
    # Name the mount dr-up adds, or the configured mount that covers it.
    if mount=$(dr_antigravity_auto_mount); then
        printf '  %-14s %s\n' "mount" "dr-up adds $mount" >&2
    else
        printf '  %-14s %s\n' "mount" "already covered by a read-only mount you configured" >&2
    fi
    printf '  %-14s %s\n' "packages" "$(dr_path_mound "$dir") in the mound" >&2
    printf '  %-14s %s\n' "installed by" "agy plugin install, when you attach" >&2
}

# dr_antigravity_plugins <action> [argument...]
dr_antigravity_plugins() {
    local action=$1 id name enabled tmp
    shift
    [ -n "$DRAUGR_PLUGIN_STORE" ] || dr_die "DRAUGR_PLUGIN_STORE is not set" \
        "Choose a directory on a Windows drive for the shared plugin library." \
        "Add this line to ~/.config/draugr/config:" \
        '  DRAUGR_PLUGIN_STORE="/mnt/c/Code/claude-plugins"'
    dr_require_win_path "$DRAUGR_PLUGIN_STORE"
    local _ap_root="$DRAUGR_PLUGIN_STORE/antigravity"
    local _ap_json="$_ap_root/library.json"
    local _ap_seed; _ap_seed=$(dr_claude_seed_dir) || _ap_seed="$DRAUGR_PLUGIN_STORE/seed"

    case "$action" in
    status|list)
        # List every Claude plugin, including those without a saved choice.
        printf '%-36s %-10s %-9s %s\n' IDENTITY VERSION COMMIT ANTIGRAVITY
        while IFS=$'\t' read -r id version sha path; do
            [ -n "$id" ] || continue
            enabled=$(jq -r --arg i "$id" \
                '([.plugins[]? | select(.id == $i)] | first) as $p |
                 if $p == null then "not chosen"
                 elif $p.enabled then "enabled" else "disabled" end' \
                "$_ap_json" 2>/dev/null) || enabled="not chosen"
            printf '%-36s %-10s %-9s %s\n' "$id" "$version" "${sha:0:8}" "${enabled:-not chosen}"
        done < <(dr_claude_library_rows)
        if [ "$action" = status ]; then
            dr_info "Packages: $_ap_seed"
            dr_info "Choices:  $_ap_json"
            _dr_ap_wiring
            dr_heading "how Antigravity uses plugins"
            printf '  %s\n' "Antigravity uses the shared Claude Code packages." >&2
            printf '  %s\n' "agy converts each package during installation." >&2
            printf '  %s\n' "Add and update them with DRAUGR_AGENT=claude dr-plugin." >&2
            printf '  %s\n' "Plugins can include hooks that run code in the mound." >&2
        fi
        ;;
    enable|disable)
        [ $# -gt 0 ] || dr_die "use dr-plugin $action <plugin>@<marketplace>" \
            "Run dr-plugin list to see the available plugins."
        for id in "$@"; do
            if [ "$action" = enable ]; then
                _dr_ap_record "$id" true
            else
                _dr_ap_disable "$id"
            fi
        done
        dr_ok "Draugr saved your choices. Run dr-up && dr-go to apply them."
        ;;
    sync)
        # Refresh versions and commits so the next connection installs
        # updated packages.
        [ -f "$_ap_json" ] || dr_die "Draugr has no saved plugin choices for Antigravity" \
            "Choose one:  dr-plugin enable <plugin>@<marketplace>"
        local ids=() gone=()
        mapfile -t ids < <(jq -r '.plugins[]?.id' "$_ap_json" 2>/dev/null)
        [ ${#ids[@]} -gt 0 ] || dr_die "Draugr has no saved plugin choices for Antigravity"
        for id in "${ids[@]}"; do
            enabled=$(jq -r --arg i "$id" \
                '([.plugins[]? | select(.id == $i)] | first).enabled' "$_ap_json")
            if _dr_ap_row "$id" >/dev/null; then
                _dr_ap_record "$id" "$enabled"
            else
                gone+=("$id")
            fi
        done
        if [ ${#gone[@]} -gt 0 ]; then
            # Keep the choice in case the package returns to the Claude
            # library.
            dr_warn "the Claude library is missing ${#gone[@]} plugin(s) from your saved choices"
            printf '  %s\n' "${gone[@]}" >&2
            printf '  %s\n' "Draugr kept your choices. If a missing plugin is enabled," >&2
            printf '  %s\n' "add it again or disable it before you attach." >&2
        fi
        dr_ok "Draugr saved the current versions of the available plugins."
        ;;
    add|update|search|remove)
        dr_die "$action does not apply to the Antigravity library" \
            "Antigravity installs the Claude packages and keeps none of its own." \
            "Run dr-plugin list to see them. Only Hermes supports search." \
            "To change packages, use DRAUGR_AGENT=claude dr-plugin with add, update or remove." \
            "To enable a plugin for Antigravity, run dr-plugin enable <plugin>@<marketplace>"
        ;;
    kit|clean|rollback)
        dr_die "$action does not apply to the Antigravity library" \
            "Antigravity stores only your plugin choices." \
            "The packages belong to the Claude library." \
        ;;
    skills)
        dr_die "Draugr copies its own skills to Antigravity when you attach" \
            "agy also installs any skills that a plugin includes." \
            "See the Skills section of docs/AGENT-SUPPORT.md."
        ;;
    *)  dr_die "unknown action for Antigravity plugins: $action" ;;
    esac
}
