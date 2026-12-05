#!/usr/bin/env bats
# Tests for the gateway generator. It writes files and converts paths
# without wslpath, PowerShell, or a daemon. See the gateway section of
# docs/FORGE.md.
#
# Earlier versions overwrote edits, printed "overwrittenyes", and wrote
# gateway files into the Draugr repository. These tests run the generator
# and inspect the files and output.

load helper

setup() {
    dr_test_setup
    export DRAUGR_FORGE=mock-vm
    # Start outside repositories so only the test configuration applies.
    # helper.bash sets HOME under DR_TMP to isolate the trust records.
    cd "$DR_TMP" || return 1
    GW="$DR_TMP/gw"
    VAULT='D:\VaultHolder'
    SCRATCH='D:\ForgeScratch'
}

teardown() { dr_test_teardown; }

trusted() { cat "$DR_TMP/config/trusted" 2>/dev/null; }

# Use a scratch Samba file. Simulate the kernel mount list and the
# running daemon with findmnt and smbcontrol fixtures.
gateway_smb_fixture() {
    export SMB_FIXTURE="$DR_TMP/smb"
    mkdir -p "$SMB_FIXTURE/bin" "$SMB_FIXTURE/VaultHolder" "$SMB_FIXTURE/TabuLua" "$SMB_FIXTURE/UnrealEngine-Angelscript"
    export PATH="$SMB_FIXTURE/bin:$PATH"
    cat > "$SMB_FIXTURE/smb.conf" <<EOF
[vault]
   path = $SMB_FIXTURE/VaultHolder
[scratch]
   path = $SMB_FIXTURE/writable
   read only = no
[manual]
   path = $SMB_FIXTURE/manual
EOF
    cat > "$SMB_FIXTURE/bin/testparm" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *'--section-name=vault --parameter-name=path'* ]]; then
    printf '%s/VaultHolder\n' "$SMB_FIXTURE"
else
    cat "${@: -1}"
fi
EOF
    cat > "$SMB_FIXTURE/bin/findmnt" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-rn -o OPTIONS --mountpoint ${@: -1}" ] || exit 2
printf '%s\n' "${SMB_MOUNT_OPTIONS:-ro,nosuid,nodev}"
EOF
    cat > "$SMB_FIXTURE/bin/smbcontrol" <<'EOF'
#!/usr/bin/env bash
[ "$2" != reload-config ] || [ -z "${SMB_RELOAD_FAILS:-}" ] || exit 1
printf '%s\n' "$*" >> "$SMB_FIXTURE/reloads"
EOF
    # Simulate a running smbd so the test reaches the reload step.
    cat > "$SMB_FIXTURE/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
[ -z "${SMB_NO_DAEMON:-}" ] || exit 1
printf '%s\n' 4242
EOF
    chmod +x "$SMB_FIXTURE/bin/"*
}

@test "gateway SMB shares: export read-only mounts and remove obsolete shares" {
    gateway_smb_fixture
    local script="$DR_ROOT/lib/forge/gateway-shares.sh" conf="$SMB_FIXTURE/smb.conf"
    run bash "$script" "$conf" "$SMB_FIXTURE/VaultHolder" "$SMB_FIXTURE/UnrealEngine-Angelscript" "$SMB_FIXTURE/TabuLua"
    [ "$status" -eq 0 ]
    grep -Fx '[mount-unrealengine-angelscript]' "$conf"
    grep -Fx '[mount-tabulua]' "$conf"
    grep -Fx '[manual]' "$conf"
    grep -Fx '[vault]' "$conf"
    grep -Fx '[scratch]' "$conf"
    [ "$(grep -c '^   read only = yes$' "$conf")" -eq 2 ]
    [ "$(grep -c '^   follow symlinks = no$' "$conf")" -eq 2 ]
    [ "$(grep -c '^   valid users = agent$' "$conf")" -eq 2 ]
    [ "$(grep -c '^   guest ok = no$' "$conf")" -eq 2 ]
    ! grep -Fx '[mount-vaultholder]' "$conf" || return 1
    grep -Fx 'smbd reload-config' "$SMB_FIXTURE/reloads"

    cp "$conf" "$SMB_FIXTURE/original"
    run bash "$script" "$conf" "$SMB_FIXTURE/TabuLua" "$SMB_FIXTURE/UnrealEngine-Angelscript"
    [ "$status" -eq 0 ]
    cmp "$conf" "$SMB_FIXTURE/original"

    run bash "$script" "$conf" "$SMB_FIXTURE/VaultHolder"
    [ "$status" -eq 0 ]
    grep -Fx '[manual]' "$conf"
    ! grep -F '[mount-' "$conf"
}

@test "gateway SMB shares: close connections to removed or moved shares" {
    gateway_smb_fixture
    local script="$DR_ROOT/lib/forge/gateway-shares.sh" conf="$SMB_FIXTURE/smb.conf"
    local keep="$SMB_FIXTURE/UnrealEngine-Angelscript" moved="$SMB_FIXTURE/new/TabuLua"
    mkdir -p "$moved" "$SMB_FIXTURE/Obsolete" "$SMB_FIXTURE/Interim"
    cp "$conf" "$SMB_FIXTURE/base"
    run bash "$script" "$conf" "$keep" "$SMB_FIXTURE/TabuLua" "$SMB_FIXTURE/Obsolete"
    [ "$status" -eq 0 ]

    run bash "$script" "$conf" --remember
    [ "$status" -eq 0 ]
    cp "$SMB_FIXTURE/base" "$conf" # The old hook rewrites the config.
    : > "$SMB_FIXTURE/reloads"
    run env SMB_RELOAD_FAILS=1 bash "$script" "$conf" "$keep" "$moved" "$SMB_FIXTURE/Interim"
    [ "$status" -ne 0 ]
    [ ! -s "$SMB_FIXTURE/reloads" ]
    # A reload can fail after Samba reads the proposed file.
    run bash "$script" "$conf" --remember
    [ "$status" -eq 0 ]
    cp "$SMB_FIXTURE/base" "$conf"
    run bash "$script" "$conf" "$keep" "$moved"
    [ "$status" -eq 0 ]
    [ "$(head -n 1 "$SMB_FIXTURE/reloads")" = 'smbd reload-config' ]
    grep -Fx 'smbd close-share mount-obsolete' "$SMB_FIXTURE/reloads"
    grep -Fx 'smbd close-share mount-tabulua' "$SMB_FIXTURE/reloads"
    grep -Fx 'smbd close-share mount-interim' "$SMB_FIXTURE/reloads"
    [ "$(wc -l < "$SMB_FIXTURE/reloads")" -eq 4 ]
    grep -Fx "   path = $moved" "$conf"
}

@test "gateway SMB shares: refuses a writable kernel mount before updating Samba" {
    gateway_smb_fixture
    cp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    run env SMB_MOUNT_OPTIONS=rw,nosuid bash "$DR_ROOT/lib/forge/gateway-shares.sh" \
        "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/TabuLua"
    [ "$status" -ne 0 ]
    [[ "$output" == *'is not mounted read-only'* ]]
    cmp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    [ ! -e "$SMB_FIXTURE/reloads" ]
}

@test "gateway SMB shares: keeps a share that the user configured" {
    gateway_smb_fixture
    printf '\n[Mount-TabuLua]\n   path = /d/other\n' >> "$SMB_FIXTURE/smb.conf"
    cp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    run bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/TabuLua"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'mount-tabulua'"*'is already in use'* ]]
    cmp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    [ ! -e "$SMB_FIXTURE/reloads" ]
}

# The script writes each path into smb.conf as text. Samba substitutes
# "%U", and ";" and "#" start comments. Reject a path that would change
# meaning when Samba reads it.
@test "gateway SMB shares: rejects paths with special characters in smb.conf" {
    gateway_smb_fixture
    cp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    local bad
    for bad in '%U' 'a;b' 'a#b'; do
        mkdir -p "$SMB_FIXTURE/$bad"
        run bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/$bad"
        [ "$status" -ne 0 ] || { echo "accepted path: [$bad]"; return 1; }
        [[ "$output" == *'Samba cannot use this export path as written'* ]] || return 1
    done
    cmp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    [ ! -e "$SMB_FIXTURE/reloads" ]
}

# The host resolves each path before passing it to the gateway. A
# symbolic link can point an export at a different directory.
@test "gateway SMB shares: requires the resolved mount path" {
    gateway_smb_fixture
    cp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    ln -s TabuLua "$SMB_FIXTURE/link-to-tabulua"
    run bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/link-to-tabulua"
    [ "$status" -ne 0 ]
    [[ "$output" == *'is missing or does not match the mounted path'* ]]

    run bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/absent"
    [ "$status" -ne 0 ]
    [[ "$output" == *'is missing or does not match the mounted path'* ]]
    cmp "$SMB_FIXTURE/smb.conf" "$SMB_FIXTURE/original"
    [ ! -e "$SMB_FIXTURE/reloads" ]
}

# If smbd is stopped, the hook reads the file at the next start. If
# a running smbd refuses a reload, the script restores the old file
# and reports the failure.
@test "gateway SMB shares: saves changes for a stopped daemon and restores them on a failed reload" {
    gateway_smb_fixture
    local conf="$SMB_FIXTURE/smb.conf"
    run env SMB_NO_DAEMON=1 bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$conf" "$SMB_FIXTURE/TabuLua"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Samba is stopped.'* ]]
    grep -Fx '[mount-tabulua]' "$conf"
    [ ! -e "$SMB_FIXTURE/reloads" ]

    gateway_smb_fixture
    conf="$SMB_FIXTURE/smb.conf"
    run env SMB_RELOAD_FAILS=1 bash "$DR_ROOT/lib/forge/gateway-shares.sh" "$conf" "$SMB_FIXTURE/TabuLua"
    [ "$status" -ne 0 ]
    [[ "$output" == *'failed to reload the share list'* ]]
    [[ "$output" != *'will read the share list when it starts'* ]]
}

# --- generating -----------------------------------------------------------------------------

@test "gateway: writes the six files into a new directory" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    [ -f "$GW/.draugr.conf" ]
    [ -f "$GW/README.md" ]
    [ -f "$GW/.draugr/kit/spec.yaml" ]
    [ -f "$GW/.draugr/hooks/post-up" ]
    [ -f "$GW/kits/base/spec.yaml" ]
    [ -f "$GW/kits/unreal/spec.yaml" ]
}

# dr_hook runs only executable files. Without the execute bit, the
# gateway skips startup and sbx can stop the idle mound after 30 seconds.
# The templates use mode 100644, so the generator sets the bit.
#
# Use the WSL filesystem to test the mode. DrvFs can report 777 for all
# files on a Windows drive, so it can hide a missing chmod.
@test "gateway: writes an executable hook" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    [ -x "$GW/.draugr/hooks/post-up" ]
}

# dr-forge uses port 18888 to identify the gateway even when it is stopped.
@test "gateway: the generated config publishes 18888 and is data-only" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    grep -q '127.0.0.1:18888:8888' "$GW/.draugr.conf"
    grep -q 'DRAUGR_ON_MISSING_REPO=create-data-only' "$GW/.draugr.conf"
    grep -q "DRAUGR_FORGE=mock-vm" "$GW/.draugr.conf"
    # The first dr-up writes .gitignore in create-data-only mode.
    [ ! -f "$GW/.gitignore" ]
}

# The gateway must run while the VM runs. dr-dep counts mound claims
# and the host VM does not hold one. In a UE 4.10 download test, the
# gateway stopped and the download lost its proxy after 16 minutes.
# Record the idle setting in the template because Git ignores the
# generated directory.
@test "gateway: keeps the gateway running when idle" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    grep -q '^DRAUGR_LINGER=off$' "$GW/.draugr.conf"
}

# The generator needs both the host path for the mount and the
# corresponding path inside the mound.
@test "gateway: a Windows path becomes the host mount and the mound path" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    grep -q 'DRAUGR_MOUNTS="/mnt/d/VaultHolder:ro /mnt/d/ForgeScratch"' "$GW/.draugr.conf"
    grep -q '^vault_path=/d/VaultHolder$' "$GW/.draugr/hooks/post-up"
    grep -q '^scratch_path=/d/ForgeScratch$' "$GW/.draugr/hooks/post-up"
}

# Protect the vault from guest writes. Keep scratch writable.
@test "gateway: mounts the vault read-only and scratch read-write" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    grep -q 'VaultHolder:ro' "$GW/.draugr.conf"
    ! grep -q 'ForgeScratch:ro' "$GW/.draugr.conf"
}

@test "gateway: generates without a vault share" {
    run dr-forge gateway "$GW"
    [ "$status" -eq 0 ]
    grep -q 'DRAUGR_MOUNTS=""' "$GW/.draugr.conf"
    grep -q '^vault_path=$' "$GW/.draugr/hooks/post-up"
}

# A published port can listen even if no service answers behind it.
# dr-layer provision uses 18445 to decide whether to configure vault
# credentials and restart the guest. Publish the SMB port only for
# a gateway that serves shares.
@test "gateway: omits the SMB port without a vault" {
    run dr-forge gateway "$GW"
    [ "$status" -eq 0 ]
    grep -q 'DRAUGR_WIN_PUBLISH="127.0.0.1:18888:8888"' "$GW/.draugr.conf"
    # Match the configuration assignment because comments can mention 18445.
    # Port 18888 identifies the gateway even when the mound is stopped.
    ! grep '^DRAUGR_WIN_PUBLISH=' "$GW/.draugr.conf" | grep -q 18445 || return 1
    # 18888 is always there. It is the declared fact that identifies the
    # gateway, and dr-forge must answer that question while all is down.
    grep -q '127.0.0.1:18888:8888' "$GW/.draugr.conf"
}

@test "gateway: publishes both ports when a vault is present" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    grep -q 'DRAUGR_WIN_PUBLISH="127.0.0.1:18888:8888 127.0.0.1:18445:445"' "$GW/.draugr.conf"
}

# The hook starts SMB only if the gateway has a vault. A gateway with
# only scratch must also omit the SMB port.
@test "gateway: omits the SMB port if only scratch is mounted" {
    run dr-forge gateway "$GW" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    # Match the configuration assignment because comments can mention 18445.
    # Port 18888 identifies the gateway even when the mound is stopped.
    ! grep '^DRAUGR_WIN_PUBLISH=' "$GW/.draugr.conf" | grep -q 18445 || return 1
    grep -q '^vault_path=$' "$GW/.draugr/hooks/post-up"
    # Make sure that the gateway mound can still use the scratch mount.
    grep -q 'DRAUGR_MOUNTS="/mnt/d/ForgeScratch"' "$GW/.draugr.conf"
}

# An unexpanded placeholder can produce a configuration that only
# partly works. Inspect the final byte of each file for a newline.
# A prior diff looked identical even though it marked two changed
# lines. A missing newline also changes how read and wc -l count lines.
@test "gateway: every generated file ends with a newline" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    local f last
    while read -r f; do
        last=$(tail -c1 "$f" | od -An -c | tr -d ' ')
        [ "$last" = '\n' ] || {
            printf '%s ends with %s, not a newline\n' "${f#"$GW"/}" "$last" >&2
            return 1
        }
    done < <(find "$GW" -type f)
}

@test "gateway: fills every template placeholder" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    run grep -rlo '@[A-Z_][A-Z_]*@' "$GW"
    [ -z "$output" ]
}

# --- re-running -----------------------------------------------------------------------------

@test "gateway: reports an unchanged gateway on a second run" {
    dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already current"* ]]
    [[ "$output" != *"written"* || "$output" == *"0 written"* ]]
}

# When a user edits the allowlist, keep that change on regeneration.
# Exit 3 reports files that differ from the template.
@test "gateway: keeps an edited file and reports it with status 3" {
    dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    printf '\n# a hand edit\n' >> "$GW/kits/unreal/spec.yaml"
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 3 ]
    [[ "$output" == *"kept your version"* ]]
    grep -q 'a hand edit' "$GW/kits/unreal/spec.yaml"
}

@test "gateway: -y overwrites the edited file" {
    dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    printf '\n# a hand edit\n' >> "$GW/kits/unreal/spec.yaml"
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH" -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"overwritten"* ]]
    # The previous expansion printed "overwrittenyes". Check the complete
    # word that the generator reports.
    [[ "$output" != *"overwrittenyes"* ]]
    ! grep -q 'a hand edit' "$GW/kits/unreal/spec.yaml"
}

# --- refusing -------------------------------------------------------------------------------

# The first guard checked only for .draugr.conf. In a test, it wrote
# gateway files into the Draugr repository.
@test "gateway: leaves an unrelated nonempty directory alone" {
    mkdir -p "$DR_TMP/someproject/bin"
    printf 'x\n' > "$DR_TMP/someproject/bin/thing"
    run dr-forge gateway "$DR_TMP/someproject"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not empty"* ]]
    [ ! -f "$DR_TMP/someproject/.draugr.conf" ]
    [ ! -d "$DR_TMP/someproject/kits" ]
    [ ! -d "$DR_TMP/someproject/.draugr" ]
}

@test "gateway: -y allows generation in a nonempty directory" {
    mkdir -p "$DR_TMP/someproject"
    printf 'x\n' > "$DR_TMP/someproject/thing"
    run dr-forge gateway "$DR_TMP/someproject" -y
    [ "$status" -eq 0 ]
    [ -f "$DR_TMP/someproject/.draugr.conf" ]
    [ -f "$DR_TMP/someproject/thing" ]
}

# The generator can update a directory that already holds a gateway.
@test "gateway: uses port 18888 to recognize an existing gateway" {
    dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    [[ "$output" != *"not empty"* ]]
}

@test "gateway: requires a Windows path for the vault" {
    run dr-forge gateway "$GW" --vault /home/nobody/vault
    [ "$status" -eq 1 ]
    [[ "$output" == *"Windows drive"* ]]
    [ ! -f "$GW/.draugr.conf" ]
}

@test "gateway: requires a value after --vault" {
    run dr-forge gateway "$GW" --vault
    [ "$status" -eq 1 ]
    [[ "$output" == *"--vault needs a path"* ]]
}

@test "gateway: rejects a second destination directory" {
    run dr-forge gateway "$GW" "$DR_TMP/other"
    [ "$status" -eq 1 ]
    [[ "$output" == *"one directory"* ]]
}

@test "gateway: reports a missing destination directory" {
    run dr-forge gateway
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs a directory"* ]]
}

# The generated configuration needs the VM name from DRAUGR_FORGE.
@test "gateway: requires Forge configuration before creating a directory" {
    unset DRAUGR_FORGE
    run dr-forge gateway "$GW"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no forge is configured"* ]]
    [ ! -d "$GW" ]
}

# --- trust ----------------------------------------------------------------------------------

# The host runs the configuration and hook as the user. Generation
# records trust for the files that it writes.
@test "gateway: records trust only for the configuration and hook" {
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 0 ]
    run trusted
    [[ "$output" == *".draugr.conf"* ]]
    [[ "$output" == *"post-up"* ]]
    [[ "$output" != *"spec.yaml"* ]]
}

# If the generator keeps an edited file, it cannot approve the new contents.
@test "gateway: keeps the previous trust hash for an edited hook" {
    dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    printf '\n# edited by hand\n' >> "$GW/.draugr/hooks/post-up"
    local before
    before=$(trusted | grep -c 'post-up')
    run dr-forge gateway "$GW" --vault "$VAULT" --scratch "$SCRATCH"
    [ "$status" -eq 3 ]
    # Check that the edit left the old hash and added no trust entry.
    [ "$(trusted | grep -c 'post-up')" = "$before" ]
    run bash -c "cd '$DR_ROOT' && . lib/common.sh && dr_trust_is_trusted '$GW/.draugr/hooks/post-up'"
    [ "$status" -ne 0 ]
}
