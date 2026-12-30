# shellcheck shell=bash
# Choose which plugins of the Claude library an Antigravity mound receives.
#
# Antigravity keeps no packages. agy plugin install converts a Claude Code
# package directory, so the packages are the ones dr-plugin already builds
# for Claude, and this file writes only a list of choices:
#
#   $DRAUGR_PLUGIN_STORE/seed               the packages
#   $DRAUGR_PLUGIN_STORE/antigravity/library.json   the choices
#
# So there is no fetching here, and no build mound. Add a plugin to the
# shared library with DRAUGR_AGENT=claude dr-plugin add, then enable it
# for Antigravity here. lib/agents/antigravity.sh installs the enabled ones
# when you attach.
#
# library.json records the version and commit of each enabled plugin as
# well as its name. A mound compares them with the package it can see, so a
# mount that still points at an older library is reported rather than
# installed silently.

# The name agy registers comes from the package manifest. Read it rather
# than assume it matches the identity: the two agreed for all five plugins
# in a test, including one that ships a Gemini manifest as well, but a
# package can name itself anything. _dr_ap_name prints the name, falling
# back to the plugin part of <plugin>@<marketplace>.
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

# Turn a plugin off, from the saved choice alone. A disable used to go
# through _dr_ap_record, which reads the Claude library and stops when the
# package is gone. That made a choice impossible to withdraw exactly when
# withdrawing it mattered: the plugin stayed enabled, and every mound that
# already had it kept running it. sync even advises disabling it here.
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

    # Nothing is saved for it. Record a disabled entry while the package is
    # there, so an explicit "no" is kept, and explain when it is not.
    _dr_ap_row "$id" >/dev/null || dr_die \
        "nothing is chosen for $id, and the Claude plugin library does not hold it" \
        "List what is there:  dr-plugin list"
    _dr_ap_record "$id" false
}

# Print the row of the Claude library for one identity, or return 1.
_dr_ap_row() {
    local id=$1 row
    row=$(dr_claude_library_rows | awk -F'\t' -v id="$id" '$1 == id { print; exit }')
    [ -n "$row" ] || return 1
    printf '%s' "$row"
}

# Record one plugin in the Antigravity library, enabled or not. Read the
# version, commit and path from the Claude library every time, so a stale
# entry cannot survive an enable.
_dr_ap_record() {
    local id=$1 state=$2 row version sha path name tmp
    row=$(_dr_ap_row "$id") || dr_die "not in the Claude plugin library: $id" \
        "List what is there:  dr-plugin list" \
        "Add it to the shared library first, with the repository that holds it:" \
        "  DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>"
    IFS=$'\t' read -r _ version sha path <<< "$row"
    dr_simple_name "${id%@*}" || dr_die "unsafe plugin name in $id"
    dr_simple_name "${id#*@}" || dr_die "unsafe marketplace name in $id"
    name=$(_dr_ap_name "$_ap_seed/$path" "$id")
    dr_simple_name "$name" || dr_die "the manifest of $id names it '$name', which is not a usable name"
    [ -d "$_ap_seed/$path" ] || dr_die "the Claude library has no files for $id at $path" \
        "Publish it again:  DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>"

    # Write the whole entry each time. Replacing it is what keeps the
    # recorded version and commit in step with the Claude library.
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
    # dr-up refuses while a mount can write to the store, whatever this
    # project runs and whether or not automatic installation is on. Say so
    # before the branches below, which used to return first and hide it.
    if bad=$(dr_plugin_mount_conflict); then
        printf '  %-14s %s\n' "REFUSED" "$bad would make the plugin store writable" >&2
        printf '  %s\n' "dr-up stops while this is set. Give the mount the :ro suffix." >&2
        return 0
    fi

    if [ "$DRAUGR_AGENT" != antigravity ]; then
        printf '  %s\n' "This project runs $DRAUGR_AGENT, so these choices do not apply here." >&2
        return 0
    fi
    if ! dr_is_true "${DRAUGR_PLUGIN_AUTO:-}"; then
        printf '  %s\n' "DRAUGR_PLUGIN_AUTO is '$DRAUGR_PLUGIN_AUTO', from ${DR_ORIGIN[DRAUGR_PLUGIN_AUTO]}." >&2
        printf '  %s\n' "Draugr will install no plugins when you attach." >&2
        return 0
    fi
    if ! dir=$(dr_antigravity_mount_dir); then
        printf '  %s\n' "No plugins are enabled. Draugr installs none and mounts nothing." >&2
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
        # Show every plugin of the Claude library, and the choice made for
        # each. A plugin that is in the library but not chosen is the
        # normal state, so name it rather than leave it out.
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
            dr_heading "what works today"
            printf '  %s\n' "Antigravity keeps no packages of its own. It installs the Claude" >&2
            printf '  %s\n' "Code packages, which agy converts as it installs them." >&2
            printf '  %s\n' "Add and update them with DRAUGR_AGENT=claude dr-plugin." >&2
            printf '  %s\n' "A plugin can carry hooks, which run code in the mound." >&2
        fi
        ;;
    enable|disable)
        [ $# -gt 0 ] || dr_die "$action needs a plugin identity, as <plugin>@<marketplace>" \
            "List what is available:  dr-plugin list"
        for id in "$@"; do
            if [ "$action" = enable ]; then
                _dr_ap_record "$id" true
            else
                _dr_ap_disable "$id"
            fi
        done
        dr_ok "Recorded. Attach again to apply it:  dr-up && dr-go"
        ;;
    sync)
        # Read the Claude library again. An update there changes the
        # version and commit, and this writes them into the choices so the
        # mound installs the new package instead of skipping it.
        [ -f "$_ap_json" ] || dr_die "no plugin is chosen for Antigravity yet" \
            "Choose one:  dr-plugin enable <plugin>@<marketplace>"
        local ids=() gone=()
        mapfile -t ids < <(jq -r '.plugins[]?.id' "$_ap_json" 2>/dev/null)
        [ ${#ids[@]} -gt 0 ] || dr_die "no plugin is chosen for Antigravity yet"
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
            # Keep the choice rather than drop it. The plugin can come back
            # with the next DRAUGR_AGENT=claude dr-plugin install.
            dr_warn "the Claude library no longer holds ${#gone[@]} chosen plugin(s)"
            printf '  %s\n' "${gone[@]}" >&2
            printf '  %s\n' "Draugr kept the choice. A mound refuses to attach while a chosen" >&2
            printf '  %s\n' "plugin is missing. Add it again, or disable it here." >&2
        fi
        dr_ok "Read the Claude library again and recorded the current versions."
        ;;
    add|update|search|remove)
        dr_die "$action does not apply to the Antigravity library" \
            "Antigravity installs the packages of the Claude library, and keeps none of its own." \
            "Change the packages with:  DRAUGR_AGENT=claude dr-plugin $action ..." \
            "Then choose them here with:  dr-plugin enable <plugin>@<marketplace>"
        ;;
    kit|clean|rollback)
        dr_die "$action does not apply to the Antigravity library" \
            "It holds one small file of choices, so there is nothing to build or to roll back." \
            "The packages belong to the Claude library." \
        ;;
    skills)
        dr_die "Draugr sends its own skills to Antigravity at attach, without a plugin" \
            "A plugin can carry skills, and agy installs those with the plugin." \
            "See the Skills section of docs/AGENT-SUPPORT.md."
        ;;
    *)  dr_die "unknown action for Antigravity plugins: $action" ;;
    esac
}
