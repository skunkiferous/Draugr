#!/usr/bin/env bats
# Test the shared skills store using a directory on the host. Check that
# dr-skills reports new, changed, and removed skills.

load helper

setup() {
    dr_test_setup
    dr_load_common
    dr_fake_sbx_root          # sets DRAUGR_SBX and DR_SKILLS_DIR
}

teardown() { dr_test_teardown; }

# Create a skill with the requested name and instructions.
make_skill() {
    local name=$1 body=${2:-do the thing}
    mkdir -p "$DR_SKILLS_DIR/$name"
    printf '%s\n' "$body" > "$DR_SKILLS_DIR/$name/SKILL.md"
}

# --- list ---------------------------------------------------------------------

@test "dr-skills list: an empty store says so" {
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"empty"* ]]
}

@test "dr-skills list: names what is in the store" {
    make_skill deploy
    make_skill review
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"deploy"* ]]
    [[ "$output" == *"review"* ]]
}

@test "dr-skills list: includes hidden skill directories" {
    # Claude Code listed a hidden skill in a live test. Codex creates
    # a hidden .system directory on its first run.
    make_skill .system
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *".system"* ]]
    [[ "$output" != *"empty"* ]]
}

@test "dr-skills diff: a hidden skill that appeared is reported as new" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1

    make_skill .system
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"new:"*".system"* ]]
}

@test "dr-skills list: explains which mounds can use the store" {
    run dr-skills list
    # The report covers sharing, write access, and lifetime.
    [[ "$output" == *"All mounds share this store"* ]]
    [[ "$output" == *"sbx 0.53 mounts it read-only in new mounds"* ]]
    [[ "$output" == *"Older mounds can have a read-write mount"* ]]
    [[ "$output" == *"stays after dr-rm"* ]]
}

# --- diff ---------------------------------------------------------------------

@test "dr-skills diff: lists existing skills before the first review" {
    make_skill deploy
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"You have not recorded a review of this store"* ]]
    [[ "$output" == *"deploy"* ]]
}

@test "dr-skills diff: an empty store with no baseline is quiet" {
    run dr-skills diff
    [ "$status" -eq 0 ]
}

@test "dr-skills accept: makes diff quiet" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1
    run dr-skills diff
    [ "$status" -eq 0 ]
    [[ "$output" == *"The store matches your last review"* ]]
}

@test "dr-skills diff: a skill that appeared since is reported as new" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1

    # A skill added by one mound can appear in the next.
    make_skill exfiltrate
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"new:"*"exfiltrate"* ]]
    [[ "$output" != *"new:"*"deploy"* ]]
}

@test "dr-skills diff: an edit inside an accepted skill is a change" {
    make_skill deploy "the original instructions"
    dr-skills accept >/dev/null 2>&1

    # Keep the name and change the content.
    printf 'something else entirely\n' > "$DR_SKILLS_DIR/deploy/SKILL.md"
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"changed:"*"deploy"* ]]
}

@test "dr-skills diff: a new file inside an accepted skill is a change" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1

    printf 'extra\n' > "$DR_SKILLS_DIR/deploy/EXTRA.md"
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"changed:"*"deploy"* ]]
}

@test "dr-skills diff: a skill that disappeared is reported too" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1
    rm -rf "$DR_SKILLS_DIR/deploy"

    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"gone:"*"deploy"* ]]
}

@test "dr-skills accept: records the state, not just the names" {
    make_skill deploy "first"
    dr-skills accept >/dev/null 2>&1
    printf 'second\n' > "$DR_SKILLS_DIR/deploy/SKILL.md"
    dr-skills accept >/dev/null 2>&1

    run dr-skills diff
    [ "$status" -eq 0 ]
}

# --- import -------------------------------------------------------------------

@test "dr-skills import: says what it means before doing it" {
    # No terminal and no --yes, so the confirmation refuses, and does not guess.
    run dr-skills import
    [ "$status" -ne 0 ]
    [[ "$output" == *"instructions"* ]]
    [[ "$output" == *"each mound"* ]]
}

@test "dr-skills import: hands the flags to sbx" {
    run dr-skills import --dry-run -y
    [ "$status" -eq 0 ]
    grep -q "skills import --dry-run" "$DR_MOCK_LOG"
}

@test "dr-skills import: a dry run keeps the last review" {
    make_skill deploy
    dr-skills accept >/dev/null 2>&1
    make_skill appeared

    # --dry-run copies nothing, so the new skill must still show as new.
    dr-skills import --dry-run -y >/dev/null 2>&1
    run dr-skills diff
    [ "$status" -eq 1 ]
    [[ "$output" == *"appeared"* ]]
}

# sbx skills import uses fixed directories. Draugr copies the skills
# it ships directly into the store after confirmation.

@test "dr-skills install: says what it is about to put in reach of every mound" {
    run dr-skills install
    [ "$status" -ne 0 ]          # no terminal, no --yes: the confirmation refuses
    [[ "$output" == *"shared store"* ]]
    [[ "$output" == *"draugr-kit"* ]]
}

@test "dr-skills install: copies the shipped skill into the store" {
    run dr-skills install -y
    [ "$status" -eq 0 ]
    [ -f "$DR_SKILLS_DIR/draugr-kit/SKILL.md" ]
}

@test "dr-skills install: records the installed skills as reviewed" {
    dr-skills install -y >/dev/null 2>&1
    run dr-skills diff
    [ "$status" -eq 0 ]
}

@test "dr-skills install: replaces rather than merges" {
    # A later install must remove files that the new skill no longer ships.
    dr-skills install -y >/dev/null 2>&1
    printf 'stale\n' > "$DR_SKILLS_DIR/draugr-kit/LEFTOVER.md"
    dr-skills install -y >/dev/null 2>&1
    [ ! -f "$DR_SKILLS_DIR/draugr-kit/LEFTOVER.md" ]
}

@test "dr-skills install: the shipped skill is loadable by both agents" {
    # Both agents find the same file by its frontmatter.
    run head -4 "$DR_ROOT/share/skills/draugr-kit/SKILL.md"
    [[ "${lines[0]}" = "---" ]]
    [[ "$output" == *"name: draugr-kit"* ]]
    [[ "$output" == *"description:"* ]]
}

# Check all shipped skills, including ones added later.

@test "share/skills: each shipped skill has frontmatter that names its directory" {
    local d name bad=0
    for d in "$DR_ROOT"/share/skills/*/; do
        name=${d%/}; name=${name##*/}
        if [ ! -f "$d/SKILL.md" ]; then
            printf 'no SKILL.md in %s\n' "$name"
            bad=1
            continue
        fi
        # The first line must open the frontmatter, and the name must be the
        # directory: that is how both agents find a skill in the store.
        if [ "$(head -1 "$d/SKILL.md")" != "---" ]; then
            printf '%s does not open with ---\n' "$name"
            bad=1
        fi
        if ! head -6 "$d/SKILL.md" | grep -q "^name: $name\$"; then
            printf '%s has no matching name: line\n' "$name"
            bad=1
        fi
        if ! head -6 "$d/SKILL.md" | grep -q '^description: '; then
            printf '%s has no description\n' "$name"
            bad=1
        fi
    done
    [ "$bad" -eq 0 ]
}

# A session tried a dynamic AppSandbox relay port from a log and timed
# out. Shipped skills must use the fixed ports. Flag any port number
# in the Windows dynamic range, which starts at 49152.

@test "share/skills: no file names a port in the moving relay range" {
    local f hit bad=0
    while IFS= read -r f; do
        # Find five-digit numbers, then check the range in Bash.
        while IFS= read -r hit; do
            [ -n "$hit" ] || continue
            if [ "$hit" -ge 49152 ] && [ "$hit" -le 65535 ]; then
                printf '%s names %s, which is in the dynamic range\n' "${f#"$DR_ROOT"/}" "$hit"
                bad=1
            fi
        done < <(grep -oE '[0-9]{5}' "$f" || true)
    done < <(find "$DR_ROOT/share/skills" -type f)
    [ "$bad" -eq 0 ]
}

# Check that the skill describes both the agent's SSH access and the
# operator's authority over VM administration.
@test "share/skills: the Draugr skill explains Forge SSH and who manages the VM" {
    local s="$DR_ROOT/share/skills/draugr/SKILL.md"
    grep -qF 'Use SSH to work inside the guest.' "$s"
    grep -qF 'Connect from the mound with `ssh <vm>.forge`.' "$s"
    grep -qF '`dr-forge key add` from the project directory' "$s"
    grep -qF 'DRAUGR_WIN_REACH="18022"' "$s"
    grep -qF 'Keep the AppSandbox API and its credentials on the host.' "$s"
    grep -qF 'The operator handles VM creation, removal, snapshots, and configuration.' "$s"
    grep -qF 'Use the fixed port 18022.' "$s"
    grep -qF 'The mound proxy carries SSH' "$s"
    grep -qF 'alone cannot tell you whether the service is running.' "$s"
    ! grep -qF 'not yours to reach' "$s"
}

# The sentences in the skill that carry behaviour, asserted literally.
#
# A prose pass must not be able to delete the one instruction that stops a
# window going where nobody can see it. The precedent is real: a Simple English
# pass once deleted a cleanup trap in bin/dr-plugin while rewording the comment
# above it.
@test "share/skills: the Draugr skill tells an agent about session 0 and the two launchers" {
    local s="$DR_ROOT/share/skills/draugr/SKILL.md"

    # Where a window goes, and the instruction that follows from it.
    grep -qF 'SSH lands you in **session 0**, which has no desktop.' "$s"
    grep -qF 'Do not start a graphical program, or anything you may want help with, from' "$s"

    # Pipe, do not quote. Both launchers, with the two words that name the
    # difference.
    grep -qF 'ssh <vm>.forge draugr-exec    < build.ps1' "$s"
    grep -qF 'ssh <vm>.forge draugr-visible < setup.ps1' "$s"
    grep -qF '`draugr-exec` is **headless**' "$s"
    grep -qF '`draugr-visible` is **visible**' "$s"
    grep -qF 'draugr-visible --check` answers 0' "$s"
    grep -qF '125' "$s"

    # Each call has its own process. Reused connections can share SMB mounts.
    grep -qF 'Each call starts a new PowerShell process.' "$s"
    grep -qF 'For work with several steps, send one script on standard input.' "$s"
    grep -qF 'mount can remain available while commands share the same logon.' "$s"
    # Keep the scope of the command-line limit clear for piped scripts.
    grep -qF 'Standard input has no such limit.' "$s"

    # The jobs, and the rule that is easy to miss.
    grep -qF 'A detached job does its own mounting.' "$s"
    grep -qF 'ssh <vm>.forge draugr-job list' "$s"

    # draugr-shot has printed its path all along, which is what makes it usable
    # by an agent that cannot see a screen.
    grep -qF '**prints the path it wrote**' "$s"

    # The SFTP trap, named rather than left to be rediscovered.
    grep -qF 'Use a home-relative path on the Forge side.' "$s"
}

@test "dr-skills install: names every shipped skill before the question" {
    local d name count=0
    for d in "$DR_ROOT"/share/skills/*/; do count=$((count + 1)); done
    [ "$count" -gt 1 ]            # require more than one shipped skill

    run dr-skills install
    [ "$status" -ne 0 ]           # no terminal and no --yes: it must refuse
    # Each name, so the operator reads the whole list before they accept it.
    for d in "$DR_ROOT"/share/skills/*/; do
        name=${d%/}; name=${name##*/}
        [[ "$output" == *"$name"* ]]
    done
    [[ "$output" == *"$count skill(s)"* ]]
}

# Use an ordinary directory to test a plugin library with one installed
# plugin. dr-skills reads the library without mounting it.

fake_plugin_lib() {
    local dir
    export DRAUGR_PLUGIN_STORE="$DR_TMP/plugins"
    dir="$DRAUGR_PLUGIN_STORE/seed/cache/mkt-a/plug-a/1.0.0/skills/writing-plans"
    mkdir -p "$dir"
    printf -- '---\nname: writing-plans\n---\n' > "$dir/SKILL.md"
    printf '{"version": 2, "plugins": {"plug-a@mkt-a": [{"version": "1.0.0"}]}}\n' \
        > "$DRAUGR_PLUGIN_STORE/seed/installed_plugins.json"
}

# The Codex library is the codex/ subdirectory of the same store, with its
# own receipt and its own package layout.
fake_codex_plugin_lib() {
    local dir
    export DRAUGR_PLUGIN_STORE="$DR_TMP/plugins"
    dir="$DRAUGR_PLUGIN_STORE/codex/seed/marketplaces/mkt-c/packages/plug-c/2.1.2/skills/simple-english"
    mkdir -p "$dir"
    printf -- '---\nname: simple-english\n---\n' > "$dir/SKILL.md"
    printf '{"format":1,"marketplaces":{"mkt-c":"local"},"plugins":[{"id":"plug-c@mkt-c","name":"plug-c","marketplace":"mkt-c","version":"2.1.2","enabled":true}]}\n' \
        > "$DRAUGR_PLUGIN_STORE/codex/seed/library.json"
}

@test "dr-skills list: names the skills your plugins ship, under their own heading" {
    fake_plugin_lib
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skills in your claude plugin library"* ]]
    [[ "$output" == *"writing-plans"* ]]
    # The plugin also, because its install makes the skill available.
    [[ "$output" == *"plug-a@mkt-a"* ]]

    # The heading names the agent. This command reads machine settings, so
    # it cannot know the project's agent, and a heading that does not say
    # which library it read sent one investigation to the wrong library.
    [[ "$output" != *"Skills in your plugin library"* ]]
}

# A Codex library is a different tree with a different receipt. Before the
# heading named the agent, this listing answered with the Claude library in
# a Codex project: 22 skills, none of them installable there.
@test "dr-skills list: lists the Codex library under its own heading" {
    fake_codex_plugin_lib
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skills in your codex plugin library"* ]]
    [[ "$output" == *"simple-english"* ]]
    [[ "$output" != *"Skills in your claude plugin library"* ]]
}

# Both libraries live under one store. The listing must not pick one.
@test "dr-skills list: lists both libraries when both hold skills" {
    fake_plugin_lib
    fake_codex_plugin_lib
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skills in your claude plugin library"* ]]
    [[ "$output" == *"Skills in your codex plugin library"* ]]
    [[ "$output" == *"writing-plans"* ]]
    [[ "$output" == *"simple-english"* ]]
}

@test "dr-skills list: a plugin's skill is not counted as being in the store" {
    fake_plugin_lib
    make_skill deploy
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"deploy"* ]]
    # The shared store section must leave out plugin skills.
    [ "$(printf '%s\n' "$output" | grep -c 'writing-plans')" -eq 1 ]
}

@test "dr-skills list: reads the library named in your config, not just the environment" {
    fake_plugin_lib
    # Put the path in the machine file. Exporting it would hide a
    # failure to read that file.
    printf 'DRAUGR_PLUGIN_STORE="%s"\n' "$DRAUGR_PLUGIN_STORE" \
        > "$DRAUGR_CONFIG_HOME/config"
    unset DRAUGR_PLUGIN_STORE

    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skills in your claude plugin library"* ]]
    [[ "$output" == *"writing-plans"* ]]
}

@test "dr-skills list: silent about plugins when no library is configured" {
    unset DRAUGR_PLUGIN_STORE
    make_skill deploy
    run dr-skills list
    [ "$status" -eq 0 ]
    [[ "$output" == *"deploy"* ]]

    # Both the missing library and empty list suppress the heading.
    [[ "$output" != *"plugin library"* ]]
}

# The agent must relay a Draugr verb, not sbx's own advice. sbx --no-input
# is documented as "commands that need an answer fail with the command to
# run instead", so an agent that hits the approval queue is handed
# `sbx policy approval ls` and passes it straight to the operator. That
# happened. The skill now names the Draugr verbs for both sources.
@test "share/skills: the Draugr skill maps the approval queue onto dr-policy" {
    local s="$DR_ROOT/share/skills/draugr/SKILL.md"
    grep -qF 'dr-policy --pending' "$s"
    grep -qF 'dr-policy --approve <host>' "$s"
    grep -qF 'Never tell them to run `sbx policy approval`' "$s"

    # The two sources, and why checking one is not enough.
    grep -qF 'the proxy log' "$s"
    grep -qF 'the approval queue' "$s"

    # The measured facts an agent acts on.
    grep -qF 'A rule does not retry the request that failed.' "$s"
    grep -qF 'opens every port' "$s"
}

# The skill must not hand the operator sbx's approval commands. Naming them
# is allowed, and necessary: the agent has to recognise the advice sbx gives
# it in order to not pass it on. So every line that mentions them must also
# carry the refusal, on that same line. A line that only quotes the command
# reads as an instruction to run it.
@test "share/skills: every mention of the sbx approval commands refuses them" {
    local f line bad=0
    while IFS= read -r f; do
        while IFS= read -r line; do
            case "$line" in
                *"Never tell them to run"*|*"Do not relay those"*) continue ;;
            esac
            printf '%s quotes an sbx approval command without refusing it:\n  %s\n' \
                "${f#"$DR_ROOT"/}" "$line"
            bad=1
        done < <(grep -F 'sbx policy approval' "$f" || true)
    done < <(find "$DR_ROOT/share/skills" -type f)
    [ "$bad" -eq 0 ]
}
