# shellcheck shell=bash
# shellcheck disable=SC2016
# Keep "$1" in single quotes in scripts that run inside the mound.
#
# A Hermes library holds plugin directories, each cloned at the commit the
# catalog pins. A separate build mound does the fetching, so third-party
# code is never cloned or unpacked on the host.
#
# WHY THIS DOES NOT USE THE AGENT'S OWN INSTALLER
#
# Hermes has a complete plugin CLI, and in the published image most of it is
# dead. Its plugin manager resolves a packaged Python runtime recorded in
# /opt/hermes-agent/app/install-stamp.json under the key pmRuntime. That
# image is built with distribution "docker" and payload "bootstrap", and it
# carries no pmRuntime key and no runtime to point one at. So every command
# that publishes or admits a plugin ends in:
#
#   pm-runtime: packaged PM runtime is missing - reinstall this application
#
# That is an upstream fault, reported against a Docker image of Hermes 1.1.0
# and not fixed in the image Draugr uses. It is not something Draugr can
# repair: the payload is absent, not merely unreferenced, and building one
# needs the runtime that is missing.
#
# MEASURED, AND WHAT THIS CODE RELIES ON
#
#   hermes plugins install   clones, then fails to publish. Unusable.
#                            It also EXITS 0 while printing that error.
#   hermes plugins enable    refused by the same check, through
#                            plugins_admission.admit_plugin_set_change.
#   a plugin directory       loads with no install record and no .git at
#     placed by hand         all. hermes plugins doctor reports runtime
#                            discovery, import and registration passing.
#   hermes config set        writes plugins.enabled without consulting the
#     plugins.enabled        plugin manager, and the plugin then loads.
#
# So Draugr does the two steps the agent cannot: it places the directory and
# it writes the enabled list. Both are reversible and neither patches the
# image.
#
# WHAT IS GIVEN UP WHILE THE PLUGIN MANAGER IS BROKEN
#
# Writing plugins.enabled skips the agent's own admission step, which is
# where it asks about declared capabilities. Draugr therefore refuses a
# plugin that declares any, rather than granting one silently. A plugin that
# needs a third-party Python package also cannot work, because installing
# one is exactly what the missing runtime did.
#
# When upstream ships an image with a working runtime, the install and
# enable verbs here should become calls to the agent's own CLI, and the
# capability refusal should become its consent prompt.

# The catalog that the workload carries: one YAML file per plugin, each
# pinning a 40-character commit. Overridable because the path belongs to the
# image, not to Draugr.
DR_HERMES_CATALOG=${DR_HERMES_CATALOG:-/opt/hermes-agent/app/plugin-catalog}

# WHAT THE EXIT TRAP CAN SEE
#
# These four are deliberately not local. An EXIT trap set inside a function
# runs with that function's locals in scope only while the function is still
# on the stack, which is the case when dr_die exits but NOT when the command
# succeeds and returns first. A trap reading a local therefore cleans up
# after a failure and silently does nothing after a success, which here
# meant leaving the lock behind and refusing the next command.
#
# So the trap reads these, which every path can see, and the cleanup needs
# no second copy at the end of each successful branch.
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
    # search needs a workspace for its mound but publishes nothing, so it
    # takes no lock and has to take its own workspace away again. Leaving it
    # would make the next add report a build in progress that is not.
    if [ -n "$_DR_HP_SCRATCH" ]; then rm -rf "${_DR_HP_SCRATCH:?}"; _DR_HP_SCRATCH=''; fi
    if [ -n "$_DR_HP_LOCK" ]; then rmdir "$_DR_HP_LOCK" 2>/dev/null || true; _DR_HP_LOCK=''; fi
}

# Copy the published bytes so adding one plugin does not disturb the others.
# The build mound can write to _hp_build. It cannot reach _hp_stage, where
# the host assembles and checks the next library.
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

# Create the build mound from the same workload and kit a session uses, so
# the catalog it reads is the one the agent would read, and the kit's deny
# rules apply while third-party code is cloned.
# Pass nokit to leave the mixin out. Searching only reads files that are
# already in the image, so it makes no outbound request and gains nothing
# from the deny rules, while the mixin's package install costs about twenty
# seconds. Fetching third-party code is the opposite case, and keeps them.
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
    # RECORD THE NAME ONLY ONCE THE MOUND EXISTS. The cleanup trap removes
    # what this variable names, and it used to be set before the create, so
    # a failed create still asked sbx to force-remove that name. Between the
    # existence check above and the create, another command can take it.
    dr_sbx create --name "$_hp_mound" --memory "${DRAUGR_MEMORY:-4g}" \
        ${create[0]+"${create[@]}"} "$workload" "$(dr_path_win "$_hp_build")" \
        || dr_die "could not create the Hermes plugin build mound" \
            "Draugr removed nothing, because it does not know whether $_hp_mound is its own." \
            "Look for that name with dr-ls, and remove it only if it is a leftover build mound."
    _DR_HP_MOUND=$_hp_mound
    dr_sbx exec "$_hp_mound" -- test -d "$DR_HERMES_CATALOG" || dr_die \
        "this Hermes image carries no plugin catalog at $DR_HERMES_CATALOG" \
        "Set DR_HERMES_CATALOG if the image moved it."
}

# Print the fields of one catalog entry as key and value, separated by a tab.
# The fields wanted are all single-line scalars; the multi-line description
# is a folded block whose continuation lines are indented, so an anchored
# match cannot pick them up.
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

# Refuse a plugin that declares capabilities in its own manifest. The agent
# calls those "a consent and audit layer over host API surfaces", and it
# grants them in the admission step that the broken plugin manager makes
# unreachable. Enabling such a plugin by writing the configuration file
# would grant it in silence, and nothing here can put that question
# honestly, so the answer is to refuse.
#
# IT IS THE PLUGIN'S plugin.yaml, NOT THE CATALOG ENTRY. The catalog has a
# capabilities: block too, and 3307 of the 3333 entries carry one, but that
# block lists the tools and hooks a plugin provides. It is a description,
# not a grant. No plugin shipped in the image declares the other kind, so
# this check is expected to stay quiet and to fire on the rare exception.
#
# It runs on the clone, after the fetch, so a refused plugin is never
# copied out of the build mound.
# THE CHECK FAILS CLOSED. An unanswered question about a capability grant is
# not permission to grant it. The exec result used to be discarded with
# `|| return 0`, so a build mound that had gone away read as "declares
# nothing", which is the one answer this function exists to refuse.
#
# The answer travels on a marked line, so a banner on stdout cannot be read
# as a verdict. list_mound in bin/dr-mem accepts only hash lines for the
# same reason.
#
# The match is deliberately generous: an optional quote either side of the
# key, because YAML allows "capabilities": and 'capabilities': as well. It
# is anchored at column 0, because an indented capabilities: belongs to a
# nested block, and over-matching here only ever refuses a plugin.
# The payload that reads the manifest in the build mound, kept apart from the
# host side so a test can run it against a fixture. lib/agents/hermes-local.sh
# separates _dr_hermes_state_script for the same reason: a test that matched
# the text of a check would pass for a check that cannot work.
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
        dr_die "could not read the manifest of $name in the build mound (sbx exec gave $rc)" \
            "Draugr refuses a plugin whose capabilities it could not check." \
            "See the note at the top of lib/plugins/hermes.sh."
    fi
    # Take the marked line and nothing else. An empty verdict falls to the
    # last arm, because no answer is not a clean answer.
    verdict=$(printf '%s\n' "$out" | sed -n 's/^draugr-capabilities://p' | tail -1)
    case "$verdict" in
        clean) return 0 ;;
        declared)
            dr_die "$name declares capabilities in its manifest, and Draugr cannot grant them" \
                "Hermes grants a capability in the step its plugin manager runs, and that" \
                "manager is broken in the published image, so the question cannot reach you." \
                "Enabling it by writing the configuration would grant it in silence." \
                "See the note at the top of lib/plugins/hermes.sh." ;;
        nomanifest)
            dr_die "$name has no plugin.yaml, so Draugr cannot check what it asks for" \
                "Every Hermes plugin carries a manifest. Draugr cannot admit one without it," \
                "because nothing in the package says which capabilities it wants." ;;
        *)
            dr_die "the capability check for $name gave no usable answer" \
                "Draugr expected clean, declared or nomanifest, and refuses on anything else." \
                "See the note at the top of lib/plugins/hermes.sh." ;;
    esac
}

# Clone at the pinned commit inside the build mound, drop the Git directory,
# and leave the plugin tree alone under out/.
#
# The Git directory goes because it is most of the bytes, because sbx cp
# would carry its links, and because nothing reads it afterwards: Draugr
# records the origin and the commit in library.json, and re-clones to update.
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

    # Check every value that becomes a path, a URL or a Git revision. The
    # catalog is read out of an image, so treat it as input, not as fact.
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

    # Fetch into the mound, check what it declares, then copy the tree out
    # and check what arrived.
    _dr_hp_fetch "$name" "$repo" "$sha" "$subdir" || dr_die "could not fetch $name at $sha"
    _dr_hp_consent_check "$name"
    dest="$_hp_stage/seed/$name"
    dr_path_contained "$_hp_stage" "$dest" || dr_die \
        "the staged directory of $name is not inside $_hp_stage" "Nothing was published."
    rm -rf "${dest:?}"
    dr_sbx cp "$_hp_mound:$_hp_work/out/$name" "$(dr_path_win "$_hp_stage/seed")" \
        || dr_die "could not export $name from the build mound"
    dr_incoming_validate_tree "$dest" || dr_die "the plugin contains links or unsupported files: $name"

    # Stamp the package with the commit it was built from, so a mound can
    # check what arrived rather than trusting what the receipt asked for. A
    # mound keeps the mount it was created with, and _dr_hp_commit publishes
    # by renaming a directory, so an existing mount can still show the
    # previous copy. Without the stamp an update looked applied while the
    # old code stayed in place. The mound refuses to place a package whose
    # stamp does not match. See _dr_place in lib/agents/hermes-local.sh.
    printf '%s\n' "$sha" > "$dest/.draugr-sha" || dr_die \
        "could not stamp the staged copy of $name with its commit"

    # Keep whatever the entry already said about being enabled.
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

# Check the assembled tree, then put it in place through the shared publish
# function, which keeps the previous copy as seed.old.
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

# Report how this project reaches the library, and what to change when it
# does not. The mount is added by dr-up, so the usual answer is that there
# is nothing to do.
_dr_hp_wiring() {
    local dir mount
    dr_heading "library in this project"
    if [ "$DRAUGR_AGENT" != hermes-local ]; then
        printf '  %s\n' "This project runs $DRAUGR_AGENT, so the Hermes library is not used here." >&2
        return 0
    fi
    if ! dr_is_true "${DRAUGR_PLUGIN_AUTO:-}"; then
        printf '  %s\n' "DRAUGR_PLUGIN_AUTO is '$DRAUGR_PLUGIN_AUTO', from ${DR_ORIGIN[DRAUGR_PLUGIN_AUTO]}." >&2
        printf '  %s\n' "Mounds built next will not receive the library." >&2
        return 0
    fi
    if ! dir=$(dr_hermes_library_dir); then
        printf '  %s\n' "No enabled plugins, so nothing is mounted." >&2
        return 0
    fi
    if mount=$(dr_hermes_auto_mount); then
        printf '  %-14s %s\n' "mount" "dr-up adds $mount" >&2
    else
        printf '  %-14s %s\n' "mount" "already covered by a read-only mount you configured" >&2
    fi
    printf '  %-14s %s\n' "in the mound" "$(dr_path_mound "$dir/seed")" >&2
    printf '  %-14s %s\n' "placed at" ".hermes/plugins in the mound home, at every attach" >&2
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
            # Say it here as well as in the source. Someone reaching for a
            # plugin wants to know the shape of the support before they are
            # surprised by it.
            dr_heading "what works today"
            printf '  %s\n' "The agent's own plugin manager is broken in the published image," >&2
            printf '  %s\n' "so Draugr places plugin directories itself and writes the enabled" >&2
            printf '  %s\n' "list. A plugin that declares capabilities, or that needs a Python" >&2
            printf '  %s\n' "package, is refused. See docs/AGENT-SUPPORT.md." >&2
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
        # Re-reading the catalog is the update: the entry can pin a newer
        # commit than the one in the library.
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
            "dr-mem carries the ones it learned. See docs/AGENT-SUPPORT.md."
        ;;
    kit|clean)
        dr_die "$action does not apply to the Hermes library" \
            "Plugins are placed at attach, not installed by a kit, and each name" \
            "holds one commit, so there are no older versions to delete."
        ;;
    *)  dr_die "unknown action for Hermes plugins: $action" ;;
    esac
}

# Search runs on its own because it builds and throws away a mound without
# touching the library, so it must not take the transaction lock.
_dr_hp_start_standalone() {
    local text=$1
    # A PRIVATE WORKSPACE AND A PRIVATE NAME. Search takes no transaction
    # lock, so it can run while an add holds one. It used to reuse the shared
    # .build directory and the shared build mound name, and its exit handler
    # then removed a workspace that the add was still filling. Both names
    # carry the process id, so two searches do not collide either.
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
