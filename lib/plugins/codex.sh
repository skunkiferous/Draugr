# shellcheck shell=bash
# A Codex library holds published marketplace files. A separate build mound
# fetches and installs third-party code. The host CODEX_HOME stays private.
#
# Use dr_simple_name before using a name in a path or a TOML key.
# Check names from both the user and the marketplace.
_dr_cp_name() {
    dr_simple_name "$1"
}

# Run the native CLI inside the build mound with an empty CODEX_HOME.
_dr_cp_native() {
    dr_sbx exec "$_cp_mound" -- env "CODEX_HOME=$_cp_work/home" codex plugin "$@" --json </dev/null
}

# _cp_build is the workspace that the build mound can write to.
# _cp_stage is the directory where the host prepares the new library.
# The host reads packages from sbx cp and validates the staged tree.
# If the build mound could write to staging, it could change an entry
# after the host checked it or redirect a later host write through a link.
#
# Remove only the mound that this command created.
_dr_cp_stop_mound() {
    [ -n "${_cp_created:-}" ] || return 0
    _cp_created=''
    dr_sbx rm --force "$_cp_mound" >/dev/null 2>&1 || dr_warn "could not remove $_cp_mound"
}

_dr_cp_cleanup() {
    _dr_cp_stop_mound
    if [ -n "${_cp_locked:-}" ]; then rmdir "$_cp_root/.lock" 2>/dev/null || true; fi
}

# Copy existing published bytes so adding one plugin does not update others.
_dr_cp_begin() {
    local d
    mkdir -p "$_cp_root"
    mkdir "$_cp_root/.lock" || dr_die "another Codex plugin transaction holds $_cp_root/.lock"
    _cp_locked=1
    trap _dr_cp_cleanup EXIT
    for d in "$_cp_build" "$_cp_stage"; do
        if [ -e "$d" ]; then
            [ -n "${force:-}" ] || dr_die "a previous build remains at $d" "Retry with --force after checking it."
            rm -rf "$d"
        fi
    done
    # Create an empty workspace for the mound and a private staging tree.
    mkdir -p "$_cp_build" "$_cp_stage/seed"
    if [ -d "$_cp_seed" ]; then
        cp -a "$_cp_seed/." "$_cp_stage/seed/"
        # cp -a preserves links. Older libraries can include links, so check
        # the copy before writing library.json.next or any other file into it.
        dr_incoming_validate_tree "$_cp_stage/seed" || dr_die \
            "the Codex library contains a link or an unsupported file" \
            "Draugr will not write into a tree whose names point elsewhere." \
            "It is copied as it was, in $_cp_stage/seed. Your library is unchanged."
    fi
    _cp_json="$_cp_stage/seed/library.json"
    if [ ! -f "$_cp_json" ]; then printf '{"format":1,"marketplaces":{},"plugins":[]}\n' > "$_cp_json"; fi
}

# Check for the native plugin command inside the build mound.
_dr_cp_start() {
    [ -z "${_cp_created:-}" ] || return 0
    dr_sandbox_exists "$_cp_mound" && dr_die "$_cp_mound already exists" "Inspect and remove that test or build mound first."
    _cp_created=1
    dr_sbx create --name "$_cp_mound" --memory "${DRAUGR_MEMORY:-4g}" codex "$(dr_path_win "$_cp_build")" || dr_die "could not create the Codex plugin build mound"
    dr_sbx exec "$_cp_mound" -- mkdir -p "$_cp_work/home" || dr_die "could not prepare plugin home"
    dr_sbx exec "$_cp_mound" -- codex plugin --help >/dev/null || dr_die "Codex in this mound does not support plugin commands" "Use a template with Codex plugin support."
}

# Export the package. Keep Codex configuration, sign-in credentials,
# and runtime data in the build mound.
_dr_cp_install() {
    local id=$1 result path ver plug mkt dest tmp
    plug=${id%@*}; mkt=${id#*@}
    if ! _dr_cp_name "$plug" || ! _dr_cp_name "$mkt"; then dr_die "unsafe plugin identity: $id"; fi
    result=$(_dr_cp_native add "$id") || dr_die "Codex could not install $id"
    path=$(printf '%s' "$result" | jq -er .installedPath) || dr_die "Codex did not report an installed path"
    ver=$(printf '%s' "$result" | jq -er .version) || dr_die "Codex did not report a version"
    _dr_cp_name "$ver" || dr_die "unsafe plugin version: $ver"
    case "$path" in "$_cp_work/home/plugins/cache/$mkt/$plug/$ver") ;; *) dr_die "unexpected Codex install path: $path" ;; esac
    dest="$_cp_stage/seed/marketplaces/$mkt/packages/$plug"
    mkdir -p "$dest"
    # Make sure that the resolved destination stays inside staging before
    # removing the old version. A link can point outside staging.
    dr_path_contained "$_cp_stage" "$dest" || dr_die \
        "the staged package directory of $id is not inside $_cp_stage" \
        "Nothing was deleted or published."
    # Copying into a fresh version path avoids merging a removed upstream file
    # back into a new package that happens to use the same version string.
    rm -rf "${dest:?}/${ver:?}"
    dr_sbx cp "$_cp_mound:$path" "$(dr_path_win "$dest")" || dr_die "could not export $id"
    dr_incoming_validate_tree "$dest/$ver" || dr_die "plugin contains links or unsupported files: $id"
    tmp="$_cp_json.next"
    jq --arg id "$id" --arg name "$plug" --arg m "$mkt" --arg v "$ver" \
        '([.plugins[] | select(.id == $id)] | first) as $old |
         .plugins = ([.plugins[] | select(.id != $id)] + [{id:$id,name:$name,marketplace:$m,version:$v,enabled:(if $old == null then true else $old.enabled end)}]) |
         .removed = ((.removed // []) | map(select(. != $id)))' \
        "$_cp_json" > "$tmp" || dr_die "could not record $id"
    mv "$tmp" "$_cp_json"
}

# Keep catalog paths relative to their marketplace root.
# Consumers mount the library read-only and keep their own caches and credentials.
_dr_cp_catalogs() {
    local m dir
    while IFS= read -r m; do
        _dr_cp_name "$m" || dr_die "unsafe marketplace identity"
        dir="$_cp_stage/seed/marketplaces/$m/.agents/plugins"
        mkdir -p "$dir"
        jq --arg m "$m" '{name:$m,plugins:[.plugins[] | select(.marketplace == $m) |
            {name:.name,source:{source:"local",path:("./packages/"+.name+"/"+.version)},
             policy:{installation:"AVAILABLE",authentication:"ON_INSTALL"},category:"Productivity"}]}' \
            "$_cp_json" > "$dir/marketplace.json" || dr_die "could not publish $m"
    done < <(jq -r '.marketplaces | keys[]' "$_cp_json")
}

# Publish only after the native commands and library checks pass.
# Ask sbx to remove the build mound before checking the staged library.
# Check the entire tree, including packages, catalogs, and receipts.
_dr_cp_commit() {
    _dr_cp_catalogs
    _dr_cp_stop_mound
    dr_incoming_validate_tree "$_cp_stage/seed" || dr_die \
        "the built Codex library contains a link or an unsupported file" \
        "Nothing was published. The build is in $_cp_stage/seed. Look at it there."
    # Apply the shared receive limits and the destination check.
    dr_incoming_within_limits "$_cp_stage/seed" || dr_die \
        "the built Codex library is larger than this host accepts" \
        "Nothing was published. The line above names the key that raises the limit." \
        "The build is in $_cp_stage/seed. Look at it there."
    dr_incoming_dest_ok "$_cp_root" "$_cp_seed" || dr_die \
        "the Codex library destination failed the directory check" \
        "Nothing was published. The error above names the path." \
        "The build is in $_cp_stage/seed. Look at it there."
    # Replace the library through the shared publish function. Keep the
    # previous copy as seed.old.
    dr_incoming_publish "$_cp_stage/seed" "$_cp_seed" "$_cp_root/seed.old" || dr_die \
        "the built Codex library could not be put in place" \
        "Your library is as it was. The build is in $_cp_stage/seed."
    rm -rf "$_cp_stage" "$_cp_build"
    dr_ok "Updated the Codex plugin library. The previous copy, if any, is in $_cp_root/seed.old."
}

# Refresh the marketplace for the plugins that this command installs.
_dr_cp_register() {
    local source=$1 native_source=$1 result m tmp key
    _dr_cp_start
    if [ -d "$source" ]; then
        # A local marketplace must be a dedicated package source. Copy it to
        # this build mound. Do not expose any additional host workspace.
        dr_incoming_validate_tree "$source" || dr_die "local marketplace contains links or special files"
        key=$(printf '%s' "$source" | sha256sum | cut -c1-16)
        dr_sbx exec "$_cp_mound" -- mkdir -p "$_cp_work/sources/$key" || dr_die "could not stage marketplace"
        dr_sbx cp "$(dr_path_win "$source")" "$_cp_mound:$_cp_work/sources/$key/" || dr_die "could not copy marketplace"
        native_source="$_cp_work/sources/$key/${source##*/}"
    fi
    result=$(_dr_cp_native marketplace add "$native_source") || dr_die "Codex could not register $source"
    m=$(printf '%s' "$result" | jq -er .marketplaceName) || dr_die "Codex reported no marketplace name"
    _dr_cp_name "$m" || dr_die "unsafe marketplace name: $m"
    tmp="$_cp_json.next"
    jq --arg m "$m" --arg s "$source" '.marketplaces[$m]=$s' "$_cp_json" > "$tmp" || dr_die "could not record marketplace"
    mv "$tmp" "$_cp_json"
    _cp_market=$m
}

# Report how this project reaches the library, and name the one key that
# changes the answer. Draugr adds the mount and the kit itself, so the
# question is no longer "did you write the two lines" but "is the feature
# on, and did the kit get written".
_dr_cp_wiring() {
    local mount kit item path dir was bad covered=''
    dr_heading "library in this project"
    if [ "$DRAUGR_AGENT" != codex ]; then
        printf '  %s\n' "This project runs $DRAUGR_AGENT, so the Codex library is not used here." >&2
        return 0
    fi

    # What the next build does, and what the existing mound was built with,
    # are two answers. Turning the feature off changes the first and neither
    # removes the mount of a mound that exists nor its installed packages.
    _dr_cp_recorded() {
        if was=$(dr_codex_recorded_library); then
            if [ -n "$was" ]; then
                printf '  %-14s %s\n' "this mound" "built with $was" >&2
            else
                printf '  %-14s %s\n' "this mound" "built WITHOUT the library.  dr-up --recreate" >&2
            fi
        else
            printf '  %-14s %s\n' "this mound" "no record of what it was built with" >&2
        fi
    }

    # Two ways the next build gets nothing: the feature is off, or the
    # library has no enabled plugin. Each still reports the existing mound.
    if ! dr_is_true "${DRAUGR_PLUGIN_AUTO:-}"; then
        printf '  %s\n' "DRAUGR_PLUGIN_AUTO is '$DRAUGR_PLUGIN_AUTO', from ${DR_ORIGIN[DRAUGR_PLUGIN_AUTO]}." >&2
        printf '  %s\n' "The NEXT build of this project gets no plugin from the library." >&2
        _dr_cp_recorded
        return 0
    fi
    if ! dr_codex_library_dir >/dev/null; then
        printf '  %s\n' "No enabled plugin, so the next build gets nothing to install." >&2
        _dr_cp_recorded
        return 0
    fi

    # A writable overlap stops dr-up, so say that before anything else.
    if bad=$(dr_codex_mount_conflict); then
        printf '  %-14s %s\n' "REFUSED" "$bad would make the library writable" >&2
        printf '  %s\n' "dr-up stops while this is set. Give the mount the :ro suffix." >&2
        return 0
    fi

    # Name the mount that dr-up adds, or the configured mount that covers it.
    dir=$(dr_codex_mount_dir)
    if mount=$(dr_codex_auto_mount); then
        printf '  %-14s %s\n' "mount" "$mount  (added by dr-up)" >&2
    else
        # dr-up adds nothing because a read-only mount already covers the
        # publication. Find which one, so the reader can check its mode.
        for item in ${DRAUGR_MOUNTS:-}; do
            case "$item" in *:ro) path=${item%:ro} ;; *) continue ;; esac
            path=${path%/}
            if [ "$path" = "$dir" ] || dr_path_contained "$path" "$dir"; then covered=$item; break; fi
        done
        printf '  %-14s %s\n' "mount" "$covered  (already in DRAUGR_MOUNTS)" >&2
    fi

    # The kit is written by dr-up and dr-kit, not by this command.
    kit=$(dr_codex_kit_dir)
    if [ -f "$kit/spec.yaml" ]; then
        printf '  %-14s %s\n' "kit" "$kit  (written by Draugr)" >&2
    else
        printf '  %-14s %s\n' "kit" "$kit  (not written yet; dr-up writes it)" >&2
    fi
    _dr_cp_recorded
    printf '  %s\n' "dr-go applies enable and disable changes at every launch." >&2
    printf '  %s\n' "A plugin update changes the kit digest, which dr-up reports as drift." >&2
}

# Use the codex subdirectory of DRAUGR_PLUGIN_STORE. The Claude library
# uses the root of that store.
dr_codex_plugins() {
    local action=$1 id state source m tmp row name ver script slug dir mount
    shift
    [ -n "$DRAUGR_PLUGIN_STORE" ] || dr_die "DRAUGR_PLUGIN_STORE is not set" "Set a plugin store on a Windows drive."
    dr_require_win_path "$DRAUGR_PLUGIN_STORE"
    local _cp_root="$DRAUGR_PLUGIN_STORE/codex" _cp_work=/home/agent/draugr-plugins
    local _cp_mound="$DRAUGR_SANDBOX-plugin-build-codex" _cp_created='' _cp_locked='' _cp_market=''
    local _cp_seed="$_cp_root/seed" _cp_build="$_cp_root/.build" _cp_stage="$_cp_root/.stage"
    local _cp_json="$_cp_root/seed/library.json"
    local ids=()
    case "$action" in
    status|list)
        if [ -f "$_cp_json" ]; then
            jq -r '.plugins[] | "\(.id) \(.version) \(if .enabled then "enabled" else "disabled" end)"' "$_cp_json"
        fi
        if [ "$action" = status ]; then
            dr_info "Codex library: $_cp_seed"
            _dr_cp_wiring
        fi
        ;;
    skills) dr_codex_plugin_skills "$DRAUGR_PLUGIN_STORE" ;;
    add)
        [ $# -gt 0 ] || dr_die "add needs a marketplace source"
        source=$1; shift
        _dr_cp_begin
        _dr_cp_register "$source"
        m=$_cp_market
        if [ $# -gt 0 ]; then
            for id in "$@"; do
                case "$id" in *@*) ids+=("$id") ;; *) ids+=("$id@$m") ;; esac
            done
        else
            row=$(_dr_cp_native list --available) || dr_die "could not list marketplace plugins"
            mapfile -t ids < <(printf '%s' "$row" | jq -r --arg m "$m" '.available[] | select(.marketplaceName == $m) | .pluginId')
        fi
        [ ${#ids[@]} -gt 0 ] || dr_die "no plugins selected from $m" "Name plugins explicitly to add an already installed package."
        for id in "${ids[@]}"; do _dr_cp_install "$id"; done
        _dr_cp_commit
        ;;
    update)
        [ -f "$_cp_json" ] || dr_die "the Codex library is empty"
        if [ $# -gt 0 ]; then ids=("$@"); else mapfile -t ids < <(jq -r '.plugins[].id' "$_cp_json"); fi
        _dr_cp_begin
        for id in "${ids[@]}"; do
            m=${id#*@}
            source=$(jq -er --arg m "$m" '.marketplaces[$m]' "$_cp_json") || dr_die "unknown marketplace: $m"
            _dr_cp_register "$source"
            _dr_cp_install "$id"
        done
        _dr_cp_commit
        ;;
    remove|enable|disable)
        if [ $# -eq 0 ] || [ ! -f "$_cp_json" ]; then dr_die "$action needs an installed plugin"; fi
        _dr_cp_begin
        for id in "$@"; do
            jq -e --arg id "$id" '.plugins[] | select(.id==$id)' "$_cp_json" >/dev/null || dr_die "not installed: $id"
            tmp="$_cp_json.next"
            if [ "$action" = remove ]; then
                jq --arg id "$id" '.plugins |= map(select(.id!=$id)) |
                    .removed = (((.removed // []) + [$id]) | unique)' "$_cp_json" > "$tmp"
                dr_warn "Generated kits can still install $id. Remove those kits from DRAUGR_KIT."
            else
                state=false; [ "$action" != enable ] || state=true
                jq --arg id "$id" --argjson v "$state" '(.plugins[] | select(.id==$id)).enabled=$v' "$_cp_json" > "$tmp"
            fi
            mv "$tmp" "$_cp_json"
        done
        _dr_cp_commit
        ;;
    rollback)
        [ -d "$_cp_root/seed.old" ] || dr_die "there is no previous Codex library"
        dr_confirm "Swap the current and previous Codex plugin libraries?" || dr_die "cancelled"
        mkdir "$_cp_root/.lock" || dr_die "another plugin transaction holds the library"
        _cp_locked=1; trap _dr_cp_cleanup EXIT
        mv "$_cp_seed" "$_cp_root/.swap"
        mv "$_cp_root/seed.old" "$_cp_seed"
        mv "$_cp_root/.swap" "$_cp_root/seed.old"
        ;;
    clean)
        [ -f "$_cp_json" ] || return 0
        _dr_cp_begin
        # Work on a copy, and keep only versions named by its own receipt.
        while IFS= read -r dir; do
            row=${dir#"$_cp_stage/seed/marketplaces/"}
            m=${row%%/*}; row=${row#*/packages/}; name=${row%%/*}; ver=${row#*/}
            if ! jq -e --arg m "$m" --arg n "$name" --arg v "$ver" '.plugins[] | select(.marketplace==$m and .name==$n and .version==$v)' "$_cp_json" >/dev/null; then
                # Make sure that the directory is inside staging before deleting it.
                dr_path_contained "$_cp_stage" "$dir" || dr_die \
                    "a staged package directory is not inside $_cp_stage: $dir" \
                    "Nothing was deleted."
                rm -rf "$dir"
            fi
        done < <(find "$_cp_stage/seed/marketplaces" -mindepth 4 -maxdepth 4 -type d 2>/dev/null)
        _dr_cp_commit
        ;;
    kit)
        [ -f "$_cp_json" ] || dr_die "the Codex library is empty"
        # Draugr writes its own kit for the enabled plugins and mounts the
        # library. These kits are for the cases that one does not cover: a
        # disabled plugin you want in one project, or DRAUGR_PLUGIN_AUTO=false.
        dr_info "Draugr already installs the enabled plugins in each Codex mound."
        dr_info "Use these kits only with DRAUGR_PLUGIN_AUTO=false, or for a disabled plugin."
        if [ $# -gt 0 ]; then ids=("$@"); else mapfile -t ids < <(jq -r '.plugins[].id' "$_cp_json"); fi
        for id in "${ids[@]}"; do
            row=$(jq -er --arg id "$id" '.plugins[] | select(.id==$id) | [.name,.marketplace] | @tsv' "$_cp_json") || dr_die "not installed: $id"
            read -r name m <<< "$row"
            slug=$(dr_kit_slug "codex-$m-$name")
            dir="$(dr_kit_store)/plugin-$slug"
            if [ -e "$dir" ] && [ -z "${force:-}" ]; then dr_confirm "Overwrite $dir?" || continue; fi
            mkdir -p "$dir"
            mount=$(dr_path_mound "$_cp_seed/marketplaces/$m")
            script="env HOME=/home/agent codex plugin marketplace add $(dr_shquote "$mount") && env HOME=/home/agent codex plugin add $(dr_shquote "$id")"
            # A JSON string is a valid YAML scalar, including escaped quotes.
            {
                printf '# syntax=docker/sandbox-kit:3\nschemaVersion: "3"\nkind: mixin\ncapabilities:\n'
                printf '  - type: com.docker.sandbox/lifecycle@1\n    config:\n      install:\n'
                printf '        - command: %s\n          user: "1000"\n' "$(jq -Rn --arg v "$script" '$v')"
                printf '          description: Install %s from the local Codex library\n' "$id"
            } > "$dir/spec.yaml"
            dr_ok "wrote $dir/spec.yaml"
        done
        dr_info "Validate the kits, then add them to DRAUGR_KIT. With DRAUGR_PLUGIN_AUTO=false,"
        dr_info "also mount the publication yourself: DRAUGR_MOUNTS=\"$_cp_seed:ro\""
        ;;
    *) dr_die "unsupported Codex plugin action: $action" ;;
    esac
    # Clean up while the local paths are still in scope.
    # The EXIT trap handles errors that end the shell first.
    _dr_cp_cleanup
    trap - EXIT
}
