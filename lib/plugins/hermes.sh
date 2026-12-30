# shellcheck shell=bash
# shellcheck disable=SC2016
# Keep "$1" in single quotes in scripts that run inside the mound.
#
# Build each Hermes plugin at the commit in the image catalog. A separate
# mound clones the repository. The host receives only the exported files.
#
# The published image lacks the plugin manager runtime. The installation
# record uses distribution "docker" and payload "bootstrap". It has no
# pmRuntime entry. System Python cannot replace this runtime. See the Hermes
# 1.1.0 Docker image issue described in docs/AGENT-SUPPORT.md.
#
# In tests, hermes plugins install cloned the repository and then failed to
# publish it. It returned 0 despite the error "pm-runtime: packaged PM
# runtime is missing - reinstall this application". The same error blocked
# hermes plugins enable in plugins_admission.admit_plugin_set_change.
#
# Hermes loaded a directory without .git or an installation record. hermes
# plugins doctor reported successful discovery, import and registration. The
# adapter copies the directory and uses hermes config set plugins.enabled.
# This skips the consent prompt, so reject plugins that declare
# capabilities. The manager also cannot install Python dependencies.
#
# When the image includes a working plugin manager, use its install and
# enable commands and its consent prompt.

# The image provides one YAML file per plugin with a 40-character commit ID.
# Allow an override if the catalog moves.
DR_HERMES_CATALOG=${DR_HERMES_CATALOG:-/opt/hermes-agent/app/plugin-catalog}

# Keep the cleanup state outside the function. If dr_die exits inside the
# function, the EXIT trap can still read local variables. On a normal
# return, the trap runs after the local variables disappear. That once left
# the lock in place.
_DR_HP_MOUND=''
_DR_HP_LOCK=''
_DR_HP_SCRATCH=''

# Remove only the mound that this command created.
_dr_hp_stop_mound() {
    [ -n "$_DR_HP_MOUND" ] || return 0
    local m=$_DR_HP_MOUND
    _DR_HP_MOUND=''
    dr_sbx rm --force "$m" >/dev/null 2>&1 || dr_warn "could not remove $m"
}

_dr_hp_cleanup() {
    _dr_hp_stop_mound
    # Search takes no lock. Remove only its private workspace.
    if [ -n "$_DR_HP_SCRATCH" ]; then rm -rf "${_DR_HP_SCRATCH:?}"; _DR_HP_SCRATCH=''; fi
    if [ -n "$_DR_HP_LOCK" ]; then rmdir "$_DR_HP_LOCK" 2>/dev/null || true; _DR_HP_LOCK=''; fi
}

# Start with a copy of the current library to preserve other plugins. The
# build mound can write to _hp_build. Only the host can write to _hp_stage.
_dr_hp_begin() {
    local d
    mkdir -p "$_hp_root"
    mkdir "$_hp_root/.lock" || dr_die "another Hermes plugin transaction holds $_hp_root/.lock"
    _DR_HP_LOCK="$_hp_root/.lock"
    trap _dr_hp_cleanup EXIT
    for d in "$_hp_build" "$_hp_stage"; do
        if [ -e "$d" ]; then
            [ -n "${force:-}" ] || dr_die "a previous build remains at $d" "Retry with --force after checking it."
            rm -rf "$d"
        fi
    done
    mkdir -p "$_hp_build" "$_hp_stage/seed"
    if [ -d "$_hp_seed" ]; then
        cp -a "$_hp_seed/." "$_hp_stage/seed/"
        # cp -a preserves links, so check the copy before writing into it.
        dr_incoming_validate_tree "$_hp_stage/seed" || dr_die \
            "the Hermes library contains a link or an unsupported file" \
            "Draugr will not write into a tree whose names point elsewhere." \
            "It is copied as it was, in $_hp_stage/seed. Your library is unchanged."
    fi
    _hp_json="$_hp_stage/seed/library.json"
    if [ ! -f "$_hp_json" ]; then printf '{"format":1,"plugins":[]}\n' > "$_hp_json"; fi
}

# Use the session workload so the build sees the same catalog. Keep the
# network deny rules when fetching third-party code. A search reads only the
# local catalog. Use nokit for searches to skip about 20 seconds of package
# installation.
_dr_hp_start() {
    [ -z "$_DR_HP_MOUND" ] || return 0
    dr_sandbox_exists "$_hp_mound" && dr_die "$_hp_mound already exists" \
        "Inspect and remove that test or build mound first."
    local workload kit create=()
    workload=$(dr_agent_workload_ref)
    case "$workload" in
        /*) workload=$(dr_path_win_kit "$workload") || dr_die \
                "cannot convert the $DRAUGR_AGENT workload to a path that sbx.exe can read" ;;
    esac
    if [ "${1:-}" != nokit ] && kit=$(dr_agent_kit_ref); then
        create+=(--kit "$(dr_path_win_kit "$kit")") || dr_die "cannot convert the $DRAUGR_AGENT kit path"
    fi
    # Set the cleanup name only after creation succeeds. A failed create can
    # mean that another command already owns that name.
    dr_sbx create --name "$_hp_mound" --memory "${DRAUGR_MEMORY:-4g}" \
        ${create[0]+"${create[@]}"} "$workload" "$(dr_path_win "$_hp_build")" \
        || dr_die "could not create the Hermes plugin build mound" \
            "Draugr left $_hp_mound in place because another command can own it." \
            "Run dr-ls. Remove the mound only if you know the build ended."
    _DR_HP_MOUND=$_hp_mound
    dr_sbx exec "$_hp_mound" -- test -d "$DR_HERMES_CATALOG" || dr_die \
        "this Hermes image carries no plugin catalog at $DR_HERMES_CATALOG" \
        "Set DR_HERMES_CATALOG if the image moved it."
}

# Print tab-separated keys and values. Match only keys at the start of a
# line so the indented description cannot supply a field.
_dr_hp_catalog() {
    dr_sbx exec "$_hp_mound" -- sh -c '
        c=$1; n=$2; f="$c/$n.yaml"
        if [ ! -f "$f" ]; then exit 3; fi
        for k in repo sha subdir tier category version; do
            v=$(sed -n "s/^$k: *//p" "$f" | head -1 | tr -d "\"\r")
            printf "%s\t%s\n" "$k" "$v"
        done
    ' sh "$DR_HERMES_CATALOG" "$1" </dev/null
}

# Reject plugins that request permissions in plugin.yaml. Writing
# plugins.enabled skips the Hermes prompt for those permissions. Inspect the
# clone before exporting it.
#
# The catalog also uses capabilities to list tools and hooks. In tests, 3307
# of 3333 entries used this field. It grants no permissions. Read the plugin
# manifest instead.
#
# Allow quoted and plain keys at the start of a line. Mark the result so
# unrelated sbx output cannot count as a decision. Keep this script separate
# so tests can run it against a fixture.
_dr_hp_consent_script() {
    cat <<'SH'
f="$1/out/$2/plugin.yaml"
if [ ! -f "$f" ]; then printf 'draugr-capabilities:nomanifest\n'; exit 0; fi
if grep -Eq '^.?capabilities.?[[:space:]]*:' "$f"; then
    printf 'draugr-capabilities:declared\n'
else
    printf 'draugr-capabilities:clean\n'
fi
SH
}

_dr_hp_consent_check() {
    local name=$1 out verdict rc=0
    out=$(dr_sbx exec "$_hp_mound" -- sh -c "$(_dr_hp_consent_script)" \
        sh "$_hp_work" "$name" </dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then
        dr_die "cannot read the manifest for $name in the build mound (sbx exec returned $rc)" \
            "Draugr must identify the permissions a plugin requests before it can enable the plugin." \
            "See the note at the top of lib/plugins/hermes.sh."
    fi
    # Use only the marked result. Reject an empty or unknown answer.
    verdict=$(printf '%s\n' "$out" | sed -n 's/^draugr-capabilities://p' | tail -1)
    case "$verdict" in
        clean) return 0 ;;
        declared)
            dr_die "$name declares capabilities in its manifest, and Draugr cannot grant them" \
                "The plugin manager in this image cannot ask you for permission." \
                "If Draugr enables the plugin directly, Hermes can grant" \
                "those permissions without your consent." \
                "See the note at the top of lib/plugins/hermes.sh." ;;
        nomanifest)
            dr_die "$name has no plugin.yaml" \
                "Draugr needs this file to identify the permissions that the plugin requests." \
                "Draugr stopped before it published the plugin." ;;
        *)
            dr_die "the capability check for $name gave no usable answer" \
                "Draugr accepts only clean, declared or nomanifest. It stopped before publication." \
                "See the note at the top of lib/plugins/hermes.sh." ;;
    esac
}

# Clone the pinned commit inside the build mound. Remove .git before export
# to omit its links and save space. library.json records the origin and
# commit for updates.
_dr_hp_fetch() {
    dr_sbx exec "$_hp_mound" -- sh -c '
        set -e
        w=$1; n=$2; r=$3; s=$4; d=$5
        rm -rf "$w/raw/$n" "$w/out/$n"
        mkdir -p "$w/raw" "$w/out"
        git clone --quiet "$r" "$w/raw/$n"
        git -C "$w/raw/$n" checkout --quiet "$s"
        test "$(git -C "$w/raw/$n" rev-parse HEAD)" = "$s"
        if [ -n "$d" ]; then src="$w/raw/$n/$d"; else src="$w/raw/$n"; fi
        test -d "$src"
        rm -rf "$src/.git"
        mv "$src" "$w/out/$n"
        rm -rf "$w/raw/$n"
    ' sh "$_hp_work" "$1" "$2" "$3" "$4" </dev/null
}

# Resolve one catalog name, fetch it, export it, and record it.
_dr_hp_install() {
    local name=$1 entry k v repo='' sha='' subdir='' tier='' version='' dest tmp
    dr_simple_name "$name" || dr_die "unsafe plugin name: $name"
    _dr_hp_start
    entry=$(_dr_hp_catalog "$name") || dr_die "$name is not in the Hermes plugin catalog" \
        "Search it with: dr-plugin search <text>"
    while IFS=$'\t' read -r k v; do
        case "$k" in
            repo)    repo=$v ;;
            sha)     sha=$v ;;
            subdir)  subdir=$v ;;
            tier)    tier=$v ;;
            version) version=$v ;;
        esac
    done <<< "$entry"

    # Treat the catalog as input. Validate paths, URLs and revisions before
    # use.
    case "$repo" in
        https://*) ;;
        *) dr_die "the catalog entry for $name has no https repository: ${repo:-none}" ;;
    esac
    case "$sha" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
        *) dr_die "the catalog entry for $name does not pin a commit: ${sha:-none}" ;;
    esac
    [ ${#sha} -eq 40 ] || dr_die "the catalog entry for $name pins a short commit: $sha"
    if [ -n "$subdir" ]; then
        dr_simple_name "$subdir" || dr_die "the catalog entry for $name has an unsafe subdirectory: $subdir"
    fi
    case "$tier" in
        official|verified|community) ;;
        *) dr_die "the catalog entry for $name has an unknown tier: ${tier:-none}" ;;
    esac

    # Inspect the manifest in the mound and the exported tree on the host.
    _dr_hp_fetch "$name" "$repo" "$sha" "$subdir" || dr_die "could not fetch $name at $sha"
    _dr_hp_consent_check "$name"
    dest="$_hp_stage/seed/$name"
    dr_path_contained "$_hp_stage" "$dest" || dr_die \
        "the staged directory of $name is not inside $_hp_stage" "Nothing was published."
    rm -rf "${dest:?}"
    dr_sbx cp "$_hp_mound:$_hp_work/out/$name" "$(dr_path_win "$_hp_stage/seed")" \
        || dr_die "could not export $name from the build mound"
    dr_incoming_validate_tree "$dest" || dr_die "the plugin contains links or unsupported files: $name"

    # Record the commit in the package. An existing mount can still show the
    # previous package after the host publishes an update.
    printf '%s\n' "$sha" > "$dest/.draugr-sha" || dr_die \
        "could not stamp the staged copy of $name with its commit"

    # Preserve the enabled state of an existing plugin.
    tmp="$_hp_json.next"
    jq --arg n "$name" --arg r "$repo" --arg s "$sha" --arg d "$subdir" \
       --arg t "$tier" --arg v "$version" \
       '([.plugins[] | select(.name == $n)] | first) as $old |
        .plugins = ([.plugins[] | select(.name != $n)] +
                    [{name:$n, repo:$r, sha:$s, subdir:$d, tier:$t, version:$v,
                      enabled:(if $old == null then true else $old.enabled end)}])' \
        "$_hp_json" > "$tmp" || dr_die "could not record $name"
    mv "$tmp" "$_hp_json"
    dr_info "$name $version [$tier] pinned at ${sha:0:8}"
}

# Validate the complete library before publication. Keep the previous copy
# in seed.old.
_dr_hp_commit() {
    _dr_hp_stop_mound
    dr_incoming_validate_tree "$_hp_stage/seed" || dr_die \
        "the built Hermes library contains a link or an unsupported file" \
        "Nothing was published. The build is in $_hp_stage/seed. Look at it there."
    dr_incoming_within_limits "$_hp_stage/seed" || dr_die \
        "the built Hermes library is larger than this host accepts" \
        "Nothing was published. The line above names the key that raises the limit." \
        "The build is in $_hp_stage/seed. Look at it there."
    dr_incoming_dest_ok "$_hp_root" "$_hp_seed" || dr_die \
        "the Hermes library destination failed the directory check" \
        "Nothing was published. The error above names the path."
    dr_incoming_publish "$_hp_stage/seed" "$_hp_seed" "$_hp_root/seed.old" || dr_die \
        "the built Hermes library could not be put in place" \
        "Your library is as it was. The build is in $_hp_stage/seed."
    rm -rf "$_hp_stage" "$_hp_build"
    dr_ok "Updated the Hermes plugin library. The previous copy, if any, is in $_hp_root/seed.old."
}

# Show how this project gets the library and how to enable it.
_dr_hp_wiring() {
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

    if [ "$DRAUGR_AGENT" != hermes-local ]; then
        printf '  %s\n' "This project runs $DRAUGR_AGENT, so the Hermes library is not used here." >&2
        return 0
    fi
    if ! dr_is_true "${DRAUGR_PLUGIN_AUTO:-}"; then
        printf '  %s\n' "DRAUGR_PLUGIN_AUTO is '$DRAUGR_PLUGIN_AUTO', from ${DR_ORIGIN[DRAUGR_PLUGIN_AUTO]}." >&2
        printf '  %s\n' "Draugr will skip the automatic mount when it creates a mound." >&2
        return 0
    fi
    if ! dir=$(dr_hermes_library_dir); then
        printf '  %s\n' "No plugins are enabled. Draugr skips the automatic mount." >&2
        return 0
    fi
    # Name the mount dr-up adds, or the configured mount that covers it.
    if mount=$(dr_hermes_auto_mount); then
        printf '  %-14s %s\n' "mount" "dr-up adds $mount" >&2
    else
        printf '  %-14s %s\n' "mount" "already covered by a read-only mount you configured" >&2
    fi
    printf '  %-14s %s\n' "in the mound" "$(dr_path_mound "$dir/seed")" >&2
    printf '  %-14s %s\n' "placed at" ".hermes/plugins in the mound home directory when you attach" >&2
}

# dr_hermes_plugins <action> [argument...]
dr_hermes_plugins() {
    local action=$1 name state tmp
    shift
    [ -n "$DRAUGR_PLUGIN_STORE" ] || dr_die "DRAUGR_PLUGIN_STORE is not set" \
        "Choose a directory on a Windows drive for the shared plugin library." \
        "Add this line to ~/.config/draugr/config:" \
        '  DRAUGR_PLUGIN_STORE="/mnt/c/Code/claude-plugins"'
    dr_require_win_path "$DRAUGR_PLUGIN_STORE"
    local _hp_root="$DRAUGR_PLUGIN_STORE/hermes" _hp_work=/home/agent/draugr-plugins
    local _hp_mound="$DRAUGR_SANDBOX-plugin-build-hermes"
    local _hp_seed="$_hp_root/seed" _hp_build="$_hp_root/.build" _hp_stage="$_hp_root/.stage"
    local _hp_json="$_hp_root/seed/library.json"
    case "$action" in
    status|list)
        if [ -f "$_hp_json" ]; then
            jq -r '.plugins[] | "\(.name) \(.version) \(.tier) \(.sha[0:8]) \(if .enabled then "enabled" else "disabled" end)"' \
                "$_hp_json"
        fi
        if [ "$action" = status ]; then
            dr_info "Hermes library: $_hp_seed"
            _dr_hp_wiring
            # Explain the limits of the plugin manager in the status report.
            dr_heading "what works today"
            printf '  %s\n' "The Hermes image lacks the runtime for its plugin manager." >&2
            printf '  %s\n' "Draugr copies plugin directories and writes the list of enabled plugins." >&2
            printf '  %s\n' "It rejects plugins that request permissions. It cannot install Python" >&2
            printf '  %s\n' "dependencies for plugins. See docs/AGENT-SUPPORT.md." >&2
        fi
        ;;
    search)
        [ $# -gt 0 ] || dr_die "search needs some text to look for"
        _dr_hp_start_standalone "$@"
        ;;
    add)
        [ $# -gt 0 ] || dr_die "add needs at least one catalog name" \
            "Find one with: dr-plugin search <text>"
        _dr_hp_begin
        for name in "$@"; do _dr_hp_install "$name"; done
        _dr_hp_commit
        ;;
    update)
        [ -f "$_hp_json" ] || dr_die "the Hermes library is empty"
        local names=()
        if [ $# -gt 0 ]; then names=("$@"); else mapfile -t names < <(jq -r '.plugins[].name' "$_hp_json"); fi
        [ ${#names[@]} -gt 0 ] || dr_die "the Hermes library is empty"
        _dr_hp_begin
        # Read the catalog again because the image can specify a newer
        # commit.
        for name in "${names[@]}"; do _dr_hp_install "$name"; done
        _dr_hp_commit
        ;;
    remove|enable|disable)
        if [ $# -eq 0 ] || [ ! -f "$_hp_json" ]; then dr_die "$action needs an installed plugin"; fi
        _dr_hp_begin
        for name in "$@"; do
            jq -e --arg n "$name" '.plugins[] | select(.name==$n)' "$_hp_json" >/dev/null \
                || dr_die "not in the library: $name"
            tmp="$_hp_json.next"
            if [ "$action" = remove ]; then
                jq --arg n "$name" '.plugins |= map(select(.name!=$n))' "$_hp_json" > "$tmp"
                dr_path_contained "$_hp_stage" "$_hp_stage/seed/$name" \
                    || dr_die "the staged directory of $name is not inside $_hp_stage"
                rm -rf "${_hp_stage:?}/seed/${name:?}"
            else
                state=false; [ "$action" != enable ] || state=true
                jq --arg n "$name" --argjson v "$state" '(.plugins[] | select(.name==$n)).enabled=$v' \
                    "$_hp_json" > "$tmp"
            fi
            mv "$tmp" "$_hp_json"
        done
        _dr_hp_commit
        ;;
    rollback)
        [ -d "$_hp_root/seed.old" ] || dr_die "there is no previous Hermes library"
        dr_confirm "Swap the current and previous Hermes plugin libraries?" || dr_die "cancelled"
        mkdir "$_hp_root/.lock" || dr_die "another plugin transaction holds the library"
        _DR_HP_LOCK="$_hp_root/.lock"; trap _dr_hp_cleanup EXIT
        mv "$_hp_seed" "$_hp_root/.swap"
        mv "$_hp_root/seed.old" "$_hp_seed"
        mv "$_hp_root/.swap" "$_hp_root/seed.old"
        ;;
    skills)
        dr_die "Hermes keeps its skills in the mound, not in a plugin library" \
            "Use dr-mem to transfer learned skills. See docs/AGENT-SUPPORT.md."
        ;;
    kit|clean)
        dr_die "$action does not apply to the Hermes library" \
            "Draugr copies plugins when you attach. It needs no plugin kit." \
            "The library keeps one version of each plugin, so there are no old versions to delete."
        ;;
    *)  dr_die "unknown action for Hermes plugins: $action" ;;
    esac
}

# Search reads the image catalog without changing the library or taking its
# lock.
_dr_hp_start_standalone() {
    local text=$1
    # Give each search a private directory and mound name. Sharing .build
    # once let the exit trap delete another command's workspace, even after
    # a failed search.
    local _hp_build="$_hp_root/.search-$$"
    local _hp_mound="$DRAUGR_SANDBOX-plugin-search-hermes-$$"
    _DR_HP_SCRATCH=$_hp_build
    trap _dr_hp_cleanup EXIT
    mkdir -p "$_hp_build"
    _dr_hp_start nokit
    dr_sbx exec "$_hp_mound" -- sh -c '
        c=$1; t=$2
        grep -il -- "$t" "$c"/*.yaml 2>/dev/null | head -40 | while read -r f; do
            n=$(sed -n "s/^name: *//p" "$f" | head -1)
            tr=$(sed -n "s/^tier: *//p" "$f" | head -1 | tr -d "\"")
            ca=$(sed -n "s/^category: *//p" "$f" | head -1 | tr -d "\"")
            ti=$(sed -n "s/^title: *//p" "$f" | head -1 | cut -c1-54)
            printf "%-28s %-10s %-10s %s\n" "$n" "$tr" "$ca" "$ti"
        done
    ' sh "$DR_HERMES_CATALOG" "$text" </dev/null
    _dr_hp_stop_mound
}
