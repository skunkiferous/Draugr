#!/usr/bin/env bats
# Tests for small functions in the Forge PowerShell scripts.
#
# forge.bats checks the script text. forge-api.bats runs full commands
# against a mock daemon. These tests run individual functions to check
# results such as SSH methods, VM state, and guest script paths.
#
# Use Windows PowerShell, which runs the same code in production.
# Skip the suite if powershell.exe is unavailable. Linux pwsh has
# different behavior.
#
# Use C:/x/y paths and single-quoted PowerShell strings. Plain backslashes
# and double quotes can be lost when WSL starts a Windows program.
# powershell -File <missing> can then exit 0. In Bash double quotes, write
# \$ for a PowerShell variable so Bash leaves it for PowerShell.

load helper

setup() {
    dr_test_setup
    # Find the installed powershell.exe. tests/mocks also has a stub
    # that returns success without running the script.
    local clean=${PATH//"$DR_ROOT/tests/mocks:"/}
    DR_REAL_PS=$(PATH="$clean" command -v powershell.exe 2>/dev/null) || true
    [ -n "$DR_REAL_PS" ] || skip "no real powershell.exe - not a Windows host"
    [ "$DR_REAL_PS" != "$DR_ROOT/tests/mocks/powershell.exe" ] || skip "only the mock is on PATH"
    # /mnt/c/Code/Draugr/lib/forge -> C:/Code/Draugr/lib/forge
    PS_FORGE=$(ps_win_slash "$DR_ROOT")/lib/forge
}

teardown() { dr_test_teardown; }

# Convert /mnt/<d>/x to <D>:/x with forward slashes for PowerShell.
ps_win_slash() {
    local p=$1 drive
    case "$p" in /mnt/[A-Za-z]/*|/mnt/[A-Za-z]) : ;; *) return 1 ;; esac
    drive=$(printf '%s' "${p:5:1}" | tr '[:lower:]' '[:upper:]')
    printf '%s:%s' "$drive" "${p:6}"
}

# Dot-source one Forge file and run the test snippet. The snippet sets
# its exit code so the test can assert on status.
#
# Save the PowerShell status before stripping CR from its CRLF output.
# A pipe through tr would report the status of tr. forge-api.bats uses
# the same approach.
ps_with() {
    local leaf=$1 snippet=$2 out status=0
    out=$("$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
            -Command ". '$PS_FORGE/$leaf'; $snippet" 2>&1) || status=$?
    printf '%s\n' "$out" | tr -d '\r'
    return "$status"
}

# --- guest login keys --------------------------------------------------------------------

forge_keys_ps() {
    local root
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/keys
    mkdir -p "$root/ssh" || return 1
    FORGE_KEYS="$root/ssh/administrators_authorized_keys"
    ps_with guestexec.ps1 "\$ErrorActionPreference = 'Stop'; \$env:ProgramData = '$(ps_win_slash "$root")'; $1"
}

@test "authorize-key: replaces the rebuilt mound keys and keeps the remaining keys and ACL" {
    forge_keys_ps ''
    cat > "$FORGE_KEYS" <<'EOF'
# retained note
ssh-ed25519 YWJj draugr-mound:draugr-testrepo
ssh-ed25519 ZGVm draugr-mound:draugr-testrepo
ssh-ed25519 Z2hp draugr-forge-wsl
restrict,command="cmd.exe /c echo tunnel-only" ssh-ed25519 amts draugr-tunnel
EOF
    local add="& '$PS_FORGE/guest/authorize-key.ps1' -PubKey 'ssh-ed25519 bW5v draugr-mound:draugr-testrepo' -ReplaceComment 'draugr-mound:draugr-testrepo'"
    run forge_keys_ps "\$f = Join-Path \$env:ProgramData 'ssh/administrators_authorized_keys'; \
        \$acl = (Get-Acl \$f).Sddl; $add; if ((Get-Acl \$f).Sddl -ne \$acl) { exit 9 }"
    [ "$status" -eq 0 ]
    [[ "$output" == *'replaced 2 authorized key entries'* ]]
    [[ "$output" == *'DRAUGR_CHANGED=1'* ]]
    [ "$(grep -c ' draugr-mound:draugr-testrepo' "$FORGE_KEYS")" -eq 1 ]
    grep -F 'ssh-ed25519 bW5v draugr-mound:draugr-testrepo' "$FORGE_KEYS"
    grep -F 'ssh-ed25519 Z2hp draugr-forge-wsl' "$FORGE_KEYS"
    grep -F 'command="cmd.exe /c echo tunnel-only" ssh-ed25519 amts draugr-tunnel' "$FORGE_KEYS"
    grep -Fx '# retained note' <(tr -d '\r' < "$FORGE_KEYS")

    run forge_keys_ps "$add"
    [ "$status" -eq 0 ]
    [[ "$output" == *'DRAUGR_CHANGED=0'* ]]
}

@test "authorize-key: legacy add deduplicates the key and list labels the WSL key" {
    forge_keys_ps ''
    printf 'ssh-ed25519 YWJj draugr_forge_wsl\nssh-ed25519 ZGVm Draugr mound\n' > "$FORGE_KEYS"
    run forge_keys_ps "& '$PS_FORGE/guest/authorize-key.ps1' -PubKey 'ssh-ed25519 YWJj other comment'"
    [ "$status" -eq 0 ]
    [[ "$output" == *'DRAUGR_CHANGED=0'* ]]
    [ "$(wc -l < "$FORGE_KEYS")" -eq 2 ]

    run forge_keys_ps "& '$PS_FORGE/guest/authorize-key.ps1' -List"
    [ "$status" -eq 0 ]
    [[ "$output" == *'draugr_forge_wsl (WSL key)'* ]]
    [[ "$output" == *'Draugr mound'* ]]
    [[ "$output" != *'YWJj'* ]]
}

@test "revoke-key: matches whole comments and reports the number of keys removed" {
    forge_keys_ps ''
    cat > "$FORGE_KEYS" <<'EOF'
ssh-ed25519 YWJj draugr-mound:appsandbox
restrict,command="cmd.exe /c echo test" ssh-ed25519 ZGVm draugr-mound:appsandbox
ssh-ed25519 Z2hp appsandbox
ssh-ed25519 amts draugr-mound:appsandbox-old
ssh-ed25519 bW5v draugr-mound:APPsandbox
EOF
    local revoke="& '$PS_FORGE/guest/revoke-key.ps1' -Comment 'appsandbox'"
    run forge_keys_ps "$revoke"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Removed 2 authorized key entries'* ]]
    [[ "$output" == *"An unmanaged entry with comment 'appsandbox' remains."* ]]
    # Revocation reports the keys it kept.
    [[ "$output" == *'authorized entries, by comment'* ]]
    [[ "$output" == *'draugr-mound:appsandbox-old'* ]]
    diff -u <(printf '%s\n' 'ssh-ed25519 Z2hp appsandbox' \
        'ssh-ed25519 amts draugr-mound:appsandbox-old' 'ssh-ed25519 bW5v draugr-mound:APPsandbox') \
        <(tr -d '\r' < "$FORGE_KEYS")

    run forge_keys_ps "$revoke"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Removed 0 entries'* ]]
}

@test "revoke-key: the WSL public key selects its identity regardless of its comment" {
    forge_keys_ps ''
    printf 'ssh-ed25519 YWJj wsl-file\n' > "${FORGE_KEYS%/*}/wsl.pub"
    cat > "$FORGE_KEYS" <<'EOF'
ssh-ed25519 YWJj custom WSL label
ssh-ed25519 YWJj old label
ssh-ed25519 ZGVm draugr-forge-wsl
ssh-ed25519 Z2hp appsandbox
EOF
    local revoke="& '$PS_FORGE/guest/revoke-key.ps1' -WslPubKeyFile '$(ps_win_slash "${FORGE_KEYS%/*}/wsl.pub")'"
    run forge_keys_ps "$revoke"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Removed 2 authorized key entries matching the WSL public key'* ]]
    diff -u <(printf '%s\n' 'ssh-ed25519 ZGVm draugr-forge-wsl' 'ssh-ed25519 Z2hp appsandbox') \
        <(tr -d '\r' < "$FORGE_KEYS")

    printf 'ssh-ed25519 Z2hp mislabeled\n' > "${FORGE_KEYS%/*}/wsl.pub"
    run forge_keys_ps "$revoke"
    [ "$status" -ne 0 ]
    [[ "$output" == *'also identifies a Forge infrastructure credential'* ]]
    grep -F 'ssh-ed25519 Z2hp appsandbox' "$FORGE_KEYS"
}

@test "guest key-rm-wsl: refuses the host admin key even with a custom comment" {
    forge_keys_ps ''
    local key_dir="${FORGE_KEYS%/*}" win_dir
    win_dir=$(ps_win_slash "$key_dir")
    printf 'ssh-ed25519 YWJj custom admin comment\n' > "$key_dir/admin.pub"
    printf 'ssh-ed25519 YWJj wsl-file\n' > "$key_dir/wsl.pub"
    run forge_keys_ps "& '$PS_FORGE/guest.ps1' -Mode key-rm-wsl -Vm mock-vm -Local '$win_dir/wsl.pub' -AdminKey '$win_dir/admin'; exit \$LASTEXITCODE"
    [ "$status" -eq 2 ]
    [[ "$output" == *'also a Forge infrastructure credential'* ]]
}

@test "guest key wrappers: a rejected public key returns a failing process status" {
    forge_keys_ps ''
    printf 'invalid\n' > "${FORGE_KEYS%/*}/invalid.pub"
    local pub
    pub=$(ps_win_slash "${FORGE_KEYS%/*}/invalid.pub")
    run forge_keys_ps "& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$PS_FORGE/guest/install-tunnel-key.ps1' -PubKeyFile '$pub'; exit \$LASTEXITCODE"
    [ "$status" -eq 1 ]
    [[ "$output" == *'Expected a public key on one line'* ]]

    run forge_keys_ps "& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$PS_FORGE/guest/revoke-key.ps1' -WslPubKeyFile '$pub'; exit \$LASTEXITCODE"
    [ "$status" -eq 1 ]
    [[ "$output" == *'Expected a public key on one line'* ]]
    [ ! -e "$FORGE_KEYS" ]
}

# Allow one authorized entry per key. A second entry with the same
# key lets access survive a revocation. Report the existing entry
# and how to remove it.
@test "authorize-key: rejects a second comment for a key and reports how to remove the old entry" {
    forge_keys_ps ''
    printf 'ssh-ed25519 YWJj draugr-mound:draugr-other\n' > "$FORGE_KEYS"
    local add="& '$PS_FORGE/guest/authorize-key.ps1' -PubKey 'ssh-ed25519 YWJj draugr-mound:draugr-testrepo'"
    run forge_keys_ps "$add -ReplaceComment 'draugr-mound:draugr-testrepo'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'draugr-mound:draugr-other'"* ]]
    [[ "$output" == *'dr-forge key rm draugr-other'* ]]
    # Check that the file still contains one entry for the key.
    [ "$(grep -c 'ssh-ed25519 YWJj' "$FORGE_KEYS")" -eq 1 ]

    # If Draugr did not write the entry, report the way to remove that
    # entry. The dr-forge revoke command would not match it.
    printf 'ssh-ed25519 YWJj hand written\n' > "$FORGE_KEYS"
    run forge_keys_ps "$add -ReplaceComment 'draugr-mound:draugr-testrepo'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'hand written'"* ]]
    [[ "$output" == *'as an Administrator'* ]]
    [[ "$output" != *'dr-forge key rm'* ]]
}

@test "authorize-key: cleans invalid comments and omits command suggestions for them" {
    forge_keys_ps ''
    printf 'ssh-ed25519 YWJj draugr-mound:other\033 name\177\n' > "$FORGE_KEYS"
    local script="$PS_FORGE/guest/authorize-key.ps1"
    run forge_keys_ps "& '$script' -PubKey 'ssh-ed25519 YWJj draugr-mound:draugr-testrepo' -ReplaceComment 'draugr-mound:draugr-testrepo'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'draugr-mound:other? name?'"* && "$output" == *'as an Administrator'* ]]
    [[ "$output" != *'dr-forge key rm'* && "$output" != *$'\033'* && "$output" != *$'\177'* ]]

    run forge_keys_ps "& '$script' -List"
    [ "$status" -eq 0 ]
    [[ "$output" == *'draugr-mound:other? name? (unmanaged)'* ]]
    [[ "$output" != *$'\033'* && "$output" != *$'\177'* ]]
}

# The comment passes through cmd.exe unquoted. Check its character set
# before copying a key to the guest.
@test "guest.ps1: rejects a key comment that would split into multiple arguments" {
    forge_keys_ps ''
    local c
    # Use -File as bin/dr-forge does. The call operator would inherit
    # the fixture's Stop preference and throw before guest.ps1 exits 2.
    #
    # Plain double quotes cannot reach this guard through the native
    # command line. dr_simple_name rejects them on the host. A test here
    # would see a different string from the one it passed.
    for c in 'a b' 'a&b' 'a|b' 'a>b' '-Foo' 'a;b'; do
        run forge_keys_ps "& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$PS_FORGE/guest.ps1' -Mode key-rm -Vm mock-vm -KeyComment '$c'; exit \$LASTEXITCODE"
        [ "$status" -eq 2 ] || { echo "accepted comment: [$c]"; return 1; }
        [[ "$output" == *'valid -KeyComment is required'* ]] || return 1
    done
    # Leave out -KeyComment to test its default. PowerShell loses an
    # empty argument before the guard can read it.
    run forge_keys_ps "& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$PS_FORGE/guest.ps1' -Mode key-rm -Vm mock-vm; exit \$LASTEXITCODE"
    [ "$status" -eq 2 ]
    [[ "$output" == *'valid -KeyComment is required'* ]]

    # A valid comment reaches the daemon lookup. tests/forge.bats
    # covers that path with a mock AppSandbox.
}

@test "install-tunnel-key: waits for revocation and preserves the resulting key file" {
    forge_keys_ps ''
    printf 'ssh-ed25519 YWJj draugr-mound:draugr-testrepo\nssh-ed25519 ZGVm appsandbox\n' > "$FORGE_KEYS"
    local snippet
    snippet=$(cat <<'EOF'
$ready = Join-Path $env:ProgramData 'ready'
$go = Join-Path $env:ProgramData 'go'
$job = Start-Job -ArgumentList $guest, $env:ProgramData, $ready, $go -ScriptBlock {
    param($guest, $root, $ready, $go)
    $ErrorActionPreference = 'Stop'
    $env:ProgramData = $root
    function icacls.exe { $global:LASTEXITCODE = 0 }
    Set-Content -LiteralPath $ready 'ready'
    while (-not (Test-Path -LiteralPath $go)) { Start-Sleep -Milliseconds 50 }
    & (Join-Path $guest 'install-tunnel-key.ps1') -PubKey 'ssh-ed25519 Z2hp tunnel'
}
$mutex = New-Object Threading.Mutex($false, 'Global\DraugrForgeAuthorizedKeys')
$locked = $false
try {
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path -LiteralPath $ready)) {
        if ((Get-Date) -gt $deadline) { throw 'the tunnel installer job never started' }
        Start-Sleep -Milliseconds 50
    }
    $locked = $mutex.WaitOne(15000)
    if (-not $locked) { throw 'could not lock the fixture' }
    Set-Content -LiteralPath $go 'start'
    if (Wait-Job $job -Timeout 3) { throw 'the tunnel installer completed while the lock was held' }
    & (Join-Path $guest 'revoke-key.ps1') -Comment 'draugr-testrepo'
    $mutex.ReleaseMutex()
    $locked = $false
    if (-not (Wait-Job $job -Timeout 20)) { throw 'the tunnel installer did not finish after revocation' }
    Receive-Job $job
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    Remove-Job $job -Force
}
EOF
)
    run forge_keys_ps "\$guest = '$PS_FORGE/guest'; $snippet"
    [ "$status" -eq 0 ]
    [[ "$output" == *'Removed 1 authorized key entries'* ]]
    [[ "$output" == *'DRAUGR_CHANGED=1'* ]]
    grep -F 'ssh-ed25519 ZGVm appsandbox' "$FORGE_KEYS"
    grep -E 'restrict,port-forwarding,.* ssh-ed25519 Z2hp draugr-tunnel' "$FORGE_KEYS"
    ! grep -F 'draugr-mound:draugr-testrepo' "$FORGE_KEYS" || return 1

    run forge_keys_ps "function icacls.exe { \$global:LASTEXITCODE = 0 }; & '$PS_FORGE/guest/install-tunnel-key.ps1' -PubKey 'ssh-ed25519 Z2hp tunnel'"
    [ "$status" -eq 0 ]
    [[ "$output" == *'DRAUGR_CHANGED=0'* ]]
}

@test "dr-forge key rm: protecting the WSL key requires an explicit override" {
    local name
    mkdir -p "$HOME/.ssh"
    for name in draugr_forge_wsl draugr-forge-wsl; do
        run env WSL_DISTRO_NAME=Test DRAUGR_FORGE=mock-vm dr-forge key rm "$name"
        [ "$status" -ne 0 ]
        [[ "$output" == *'would break dr-sync, dr-send, dr-merge and dr-data'* ]]
        [[ "$output" == *"$name --force"* ]]
        ! grep -F -- "-KeyComment $name" "$DR_MOCK_LOG" || return 1

        run env WSL_DISTRO_NAME=Test DRAUGR_FORGE=mock-vm dr-forge key rm "$name" --force
        [ "$status" -ne 0 ]
        [[ "$output" == *'Its identity is required for revocation'* ]]
        printf 'ssh-ed25519 YWJj example\n' > "$HOME/.ssh/draugr_forge_ed25519.pub"

        run env WSL_DISTRO_NAME=Test DRAUGR_FORGE=mock-vm dr-forge key rm "$name" --force
        [ "$status" -eq 0 ]
        grep -E -- '-Mode key-rm-wsl -Vm mock-vm -Local .*draugr_forge_ed25519.pub' "$DR_MOCK_LOG"
        rm "$HOME/.ssh/draugr_forge_ed25519.pub"
    done
}

# --- sshauth.ps1: check the offered SSH methods -----------------------------

@test "Test-KeysOnlyList: publickey alone is keys-only" {
    run ps_with sshauth.ps1 "if (Test-KeysOnlyList 'publickey') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Test-KeysOnlyList: rejects the password method" {
    run ps_with sshauth.ps1 "if (Test-KeysOnlyList 'publickey,password') { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# Windows sshd can ask for a password through keyboard-interactive.
# A check that only looks for the password method misses it.
@test "Test-KeysOnlyList: rejects keyboard-interactive" {
    run ps_with sshauth.ps1 "if (Test-KeysOnlyList 'publickey,keyboard-interactive') { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# A restart can leave sshd unavailable. An empty list cannot prove
# that the server requires keys.
@test "Test-KeysOnlyList: rejects an empty list" {
    run ps_with sshauth.ps1 "if (Test-KeysOnlyList '') { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Test-KeysOnlyList: rejects an unknown method" {
    run ps_with sshauth.ps1 "if (Test-KeysOnlyList 'publickey,gssapi-with-mic') { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# --- guestexec.ps1: check that the copied script exists ---------------------

# powershell -File <missing> can return 0 after writing an error to
# stderr. The cmd.exe wrapper returns 127 if it cannot find the file.
@test "Get-GuestRunCommand: cmd.exe returns 127 when the copied file is missing" {
    run ps_with guestexec.ps1 "Write-Output (Get-GuestRunCommand 'C:/Windows/Temp/x.ps1')"
    [ "$status" -eq 0 ]
    [[ "$output" == "if exist C:/Windows/Temp/x.ps1 "* ]]
    [[ "$output" == *"else (exit /b 127)"* ]]
}

# In a live test, plain quotes dropped the backslashes in
# -File "C:\Windows\Temp\x". PowerShell received C:WindowsTempx, so
# fourteen phases reported success without running.
@test "Get-GuestRunCommand: the path is not quoted" {
    run ps_with guestexec.ps1 "Write-Output (Get-GuestRunCommand 'C:/Windows/Temp/x.ps1' '-A 1')"
    [ "$status" -eq 0 ]
    [[ "$output" == *"-File C:/Windows/Temp/x.ps1 -A 1"* ]]
    [[ "$output" != *"-File \"C:"* ]]
    [[ "$output" != *"-File 'C:"* ]]
}

# --- guestexec.ps1: use a directory per run ---------------------------------

@test "New-GuestRunDir: a new directory every time" {
    run ps_with guestexec.ps1 \
        "\$a = New-GuestRunDir; \$b = New-GuestRunDir; if (\$a.Name -eq \$b.Name) { exit 9 }; if (-not \$a.Name.StartsWith('draugr-')) { exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# cmd.exe, -File, and -PubKeyFile need backslashes. scp uses forward
# slashes in the part after the colon. Use [char]92 and [char]47 because
# a literal backslash can get lost before powershell.exe receives it.
@test "New-GuestRunDir: uses backslashes for cmd.exe and forward slashes for scp" {
    run ps_with guestexec.ps1 \
        "\$d = New-GuestRunDir; if (-not \$d.Win.Contains([char]92)) { exit 9 }; if (\$d.Scp.Contains([char]92)) { exit 8 }; if (\$d.Scp -ne \$d.Win.Replace([char]92, [char]47)) { exit 7 }; if (-not \$d.Win.EndsWith(\$d.Name)) { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# mkdir returns failure if the directory exists. Check for it first.
# Leave the path unquoted for the same reason as the -File path.
@test "Get-GuestMkdirCommand: creates the directory only if absent and uses an unquoted path" {
    run ps_with guestexec.ps1 "Write-Output (Get-GuestMkdirCommand 'C:/Windows/Temp/draugr-x')"
    [ "$status" -eq 0 ]
    [ "$output" = "if not exist C:/Windows/Temp/draugr-x mkdir C:/Windows/Temp/draugr-x" ]
}

# Remove the run directory to cover every copied file, including keys
# that a list of known file names could miss.
@test "Get-GuestRmdirCommand: removes the whole run directory" {
    run ps_with guestexec.ps1 "Write-Output (Get-GuestRmdirCommand 'C:/Windows/Temp/draugr-x')"
    [ "$status" -eq 0 ]
    [[ "$output" == "if exist "* ]]
    [[ "$output" == *"rmdir /s /q C:/Windows/Temp/draugr-x"* ]]
}

# --- vmstate.ps1: distinguish missing and unknown VM state ------------------

@test "Get-ForgeVmState: a running VM" {
    run ps_with vmstate.ps1 \
        "function Asb(\$m,\$p){ @{ running = \$true } }; if ((Get-ForgeVmState 'x') -eq 'running') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Get-ForgeVmState: a stopped VM" {
    run ps_with vmstate.ps1 \
        "function Asb(\$m,\$p){ @{ running = \$false } }; if ((Get-ForgeVmState 'x') -eq 'stopped') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# A stopped daemon, timeout, or refused connection can leave no HTTP status.
@test "Get-ForgeVmState: reports unknown when the call fails" {
    run ps_with vmstate.ps1 \
        "function Asb(\$m,\$p){ throw 'boom' }; if ((Get-ForgeVmState 'x') -eq 'unknown') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# An HTTP 200 without a running field cannot tell us the state of the VM.
@test "Get-ForgeVmState: reports unknown if the running field is missing" {
    run ps_with vmstate.ps1 \
        "function Asb(\$m,\$p){ @{ state = 'something' } }; if ((Get-ForgeVmState 'x') -eq 'unknown') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# On timeout the old wait returned true. That let callers freeze a
# disk or delete a VM before they knew it was stopped.
@test "Wait-ForgeVmState: reports unknown after a timeout with no answer" {
    run ps_with vmstate.ps1 \
        "function Asb(\$m,\$p){ throw 'boom' }; \$s = Wait-ForgeVmState 'x' @('stopped','absent') 1 1; if (\$s -eq 'unknown') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Test-ForgeVmDown: classifies only stopped and absent as down" {
    run ps_with vmstate.ps1 \
        "if ((Test-ForgeVmDown 'stopped') -and (Test-ForgeVmDown 'absent') -and -not (Test-ForgeVmDown 'unknown') -and -not (Test-ForgeVmDown 'running')) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# --- layerpath.ps1: keep layer paths inside the store ------------------------
#
# dr-layer drop removes a directory and its contents with elevation.
# Check the path before allowing it to remove a layer.

@test "Test-LayerName: accepts the names used by real layers" {
    run ps_with layerpath.ps1 \
        "if ((Test-LayerName 'layer-0') -and (Test-LayerName 'layer-3-unreal') -and (Test-LayerName 'base_1.2')) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Test-LayerName: rejects a name with a parent directory reference" {
    run ps_with layerpath.ps1 \
        "if ((Test-LayerName '..') -or (Test-LayerName '.') -or (Test-LayerName '..\\..\\windows')) { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Test-LayerName: rejects a separator, drive prefix, or alternate data stream" {
    run ps_with layerpath.ps1 \
        "if ((Test-LayerName 'a/b') -or (Test-LayerName 'a\\b') -or (Test-LayerName 'C:') -or (Test-LayerName 'x:stream')) { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Test-LayerName: rejects a leading hyphen, empty name, or trailing dot" {
    run ps_with layerpath.ps1 \
        "if ((Test-LayerName '-Recurse') -or (Test-LayerName '') -or (Test-LayerName 'layer-0.') -or (Test-LayerName '.hidden')) { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Test-UnderRoot: a layer directory is under its root" {
    run ps_with layerpath.ps1 \
        "if (Test-UnderRoot 'C:/ForgeLayers/layer-0' 'C:/ForgeLayers') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# Require a child of the store so the command cannot remove the store itself.
@test "Test-UnderRoot: rejects the root itself" {
    run ps_with layerpath.ps1 \
        "if ((Test-UnderRoot 'C:/ForgeLayers' 'C:/ForgeLayers') -or (Test-UnderRoot 'C:/ForgeLayers/' 'C:/ForgeLayers')) { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Test-UnderRoot: rejects a path outside the root" {
    run ps_with layerpath.ps1 \
        "if ((Test-UnderRoot 'C:/ForgeLayers/../Windows' 'C:/ForgeLayers') -or (Test-UnderRoot 'C:/ForgeLayersEvil/x' 'C:/ForgeLayers')) { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# GetFullPath cannot resolve a Windows junction, a link to a directory.
# Check each level before deleting a directory and its contents.
@test "Test-UnderRoot: rejects a path through a junction" {
    # Use a Windows drive because the WSL ext4 fixture has no junctions.
    # dr_test_teardown removes this scratch directory.
    local wroot base root
    wroot=$(dr_win_root) || skip "no writable Windows drive path"
    base="$wroot/draugr-test.${DR_TMP##*/}"
    mkdir -p "$base/fixtureroot/real" "$base/elsewhere" || skip "cannot write to $wroot"
    root=$(ps_win_slash "$base")/fixtureroot

    run ps_with layerpath.ps1 \
        "New-Item -ItemType Junction -Path '$root/away' -Target '$(ps_win_slash "$base")/elsewhere' > \$null; if (Test-UnderRoot '$root/away' '$root') { exit 9 }; exit 0"
    [ "$status" -eq 0 ]
    # The ordinary directory beside the link still passes.
    run ps_with layerpath.ps1 "if (Test-UnderRoot '$root/real' '$root') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# --- layerpath.ps1: find the store for a named layer --------------------------
#
# Draugr does not record -Root. A layer in D:\ForgeLayers could be
# invisible unless the user gave --root again. Get-LayerCandidates lists the
# chosen root, ForgeLayers on fixed drives, and VhdxPath entries in vms.cfg.
# Supply those candidates directly to test how the function selects a disk.

@test "Select-LayerDiskByName: a layer in another store is found" {
    run ps_with layerpath.ps1 \
        "\$h = @(Select-LayerDiskByName 'lay-2' @('C:/F/lay-1/disk.vhdx','D:/F/lay-2/disk.vhdx'));
         if (\$h.Count -eq 1 -and \$h[0] -like '*lay-2*') { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# Return all distinct matches so the caller can stop and list them.
# Choosing one could write to the wrong drive.
@test "Select-LayerDiskByName: the same name in two stores gives two answers" {
    run ps_with layerpath.ps1 \
        "\$h = @(Select-LayerDiskByName 'lay-2' @('C:/F/lay-2/disk.vhdx','D:/F/lay-2/disk.vhdx'));
         if (\$h.Count -eq 2) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# If -Root is a standard layer store, the scan can find the same path
# twice. Count it once.
@test "Select-LayerDiskByName: one disk listed twice is one answer" {
    run ps_with layerpath.ps1 \
        "\$h = @(Select-LayerDiskByName 'lay-2' @('C:/F/lay-2/disk.vhdx','C:/F/lay-2/disk.vhdx','C:/F/./lay-2/disk.vhdx'));
         if (\$h.Count -eq 1) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Select-LayerDiskByName: requires the layer directory and disk file names to match" {
    # Match the immediate directory name and require a disk.vhdx file.
    run ps_with layerpath.ps1 \
        "\$h = @(Select-LayerDiskByName 'lay-2' @('C:/F/lay-20/disk.vhdx','C:/F/lay-2/other.vhdx','C:/lay-2/F/disk.vhdx'));
         if (\$h.Count -eq 0) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# --- sizing.ps1: check RAM and CPU values ------------------------------------
#
# dr-layer new, dr-layer set, and provision.ps1 share sizing rules.
# Test the result directly.

@test "Test-VmSizing: rounds an odd RAM value down" {
    # The API requires ramMb to be a multiple of 2. It returns HTTP 400
    # for an odd value.
    run ps_with sizing.ps1 \
        "\$r = Test-VmSizing -Ram 49153 -Cores 0;
         if (\$r.Ram -eq 49152 -and -not \$r.Refuse -and \$r.Notes.Count -eq 1) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Test-VmSizing: accepts 513 MB and rejects 511 MB" {
    # The rounded values are 512 and 510. Either order of the rounding
    # and minimum checks produces these same outcomes.
    run ps_with sizing.ps1 "\$r = Test-VmSizing -Ram 513 -Cores 0; if (-not \$r.Refuse) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
    run ps_with sizing.ps1 "\$r = Test-VmSizing -Ram 511 -Cores 0; if (\$r.Refuse) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# 0 means the user gave no value. Validate only the flags the user
# passed so the layer can keep the values it inherited.
@test "Test-VmSizing: skips validation of an unspecified size" {
    run ps_with sizing.ps1 \
        "\$r = Test-VmSizing -Ram 0 -Cores 0 -HostRamMb 65536 -HostCores 8;
         if (-not \$r.Refuse -and \$r.Warn.Count -eq 0 -and \$r.Ram -eq 0) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# Warn about high memory use and let the requested operation continue.
@test "Test-VmSizing: more than half the host's RAM warns and is allowed" {
    run ps_with sizing.ps1 \
        "\$r = Test-VmSizing -Ram 40960 -Cores 0 -HostRamMb 65536;
         if (-not \$r.Refuse -and \$r.Warn.Count -eq 1) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# Get-HostRamMb returns 0 if its query fails. Omit the warning when
# the amount of host memory is unknown.
@test "Test-VmSizing: an unknown host size produces no warning at all" {
    run ps_with sizing.ps1 \
        "\$r = Test-VmSizing -Ram 999999 -Cores 999 -HostRamMb 0 -HostCores 0;
         if (\$r.Warn.Count -eq 0 -and -not \$r.Refuse) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

@test "Test-VmSizing: more cores than the host has warns and is allowed" {
    run ps_with sizing.ps1 \
        "\$r = Test-VmSizing -Ram 0 -Cores 64 -HostCores 16;
         if (-not \$r.Refuse -and \$r.Warn.Count -eq 1) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# Read Windows RAM directly. dr-layer set can use it with the
# AppSandbox daemon stopped.
@test "Get-HostRamMb: returns the RAM size without requiring the daemon" {
    run ps_with sizing.ps1 "\$m = Get-HostRamMb; if (\$m -gt 512) { exit 0 }; exit 9"
    [ "$status" -eq 0 ]
}

# --- parents.ps1: check for disks that depend on the target ------------------
#
# U05: A disk outside the scanned stores can still have a parent in
# the store. Read the recorded links as well as the scanned disks to
# protect that parent from writes.
#
# Mock Get-VHD to test the comparisons without elevation or a VHDX.
# tmp/u05-measure.log and tmp/u05-identity.log record the disk tests.
# A parent does not list its children. A child remains readable after
# its parent is deleted. Set-VHD -IgnoreIdMismatch can move a child
# without updating its DiskIdentifier.

PF_IDA='7B02A3FF-C96E-4CB7-85C9-993D6A8384E1'
PF_IDB='BC48A104-2771-4CEB-9273-4FEF6F9A3174'

# Use empty files on a Windows drive so Test-Path can run as usual.
# Get-VHD returns fixture data for each file. dr_test_teardown removes it.
pf_setup() {
    local wroot
    wroot=$(dr_win_root) || return 1
    PF_DIR="$wroot/draugr-test.${DR_TMP##*/}/parents"
    mkdir -p "$PF_DIR" || return 1
    : > "$PF_DIR/parentA.vhdx"
    : > "$PF_DIR/parentB.vhdx"
    : > "$PF_DIR/childA.vhdx"
    : > "$PF_DIR/childB.vhdx"
    : > "$PF_DIR/locked.vhdx"
    PF_WIN=$(ps_win_slash "$PF_DIR")
}

# Give each snippet the fixture paths and a mock with an empty chain.
# Use the disk name as the key and forward slashes in parent paths.
# GetFullPath makes both path spellings comparable.
#
# Count Get-VHD calls in $asked. A path can occur in more than one
# store listing. The result map also deduplicates by path, so check the
# count to make sure that the function reads each disk once.
#
# If powershell.exe is present, require a writable Windows test directory.
pf_run() {
    pf_setup || return 1
    ps_with parents.ps1 "\$b = '$PF_WIN'; \$ix = '$PF_WIN/forge-parents.json'; \
\$idA = '$PF_IDA'; \$idB = '$PF_IDB'; \$fake = @{}; \$asked = @{}; \
function Set-Fake(\$n, \$p, \$i) { \$fake[\$n] = [pscustomobject]@{ ParentPath = \$p; DiskIdentifier = \$i } }; \
function Get-VHD { [CmdletBinding()] param([string]\$Path); \$n = Split-Path \$Path -Leaf; \
\$asked[\$n] = 1 + \$(if (\$asked.ContainsKey(\$n)) { \$asked[\$n] } else { 0 }); \
if (\$fake.ContainsKey(\$n)) { return \$fake[\$n] }; throw 'this disk will not answer' }; \
Set-Fake 'parentA.vhdx' '' \$idA; Set-Fake 'parentB.vhdx' '' \$idB; $1"
}

# Before the first new, the index can be absent. If the file exists
# but Draugr cannot read it, the guard must stop.
@test "Read-ParentIndex: reports an absent index and allows the operation" {
    run pf_run "\$i = Read-ParentIndex -Index \$ix; if (\$i.State -ne 'absent') { exit 9 }; \
if (@(\$i.Entries).Count -ne 0 -or @(\$i.Bad).Count -ne 0) { exit 8 }; \
\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentA.vhdx') -Candidates @() -Index \$ix; \
if (\$g.Blocks -or \$g.CannotTell) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# PowerShell 5.1 can unwrap a one-element array in ConvertFrom-Json.
# The resulting object can have no Count. Cover the one-record case.
@test "the parent index: one record survives the round trip" {
    run pf_run "[void](Add-ParentRecord -Child (Join-Path \$b 'childA.vhdx') -Parent (Join-Path \$b 'parentA.vhdx') -Id \$idA -Index \$ix); \
\$i = Read-ParentIndex -Index \$ix; if (\$i.State -ne 'ok') { exit 9 }; \
if (@(\$i.Entries).Count -ne 1) { exit 8 }; if (\$i.Entries[0].id -ne \$idA) { exit 7 }; \
if (-not \$i.Entries[0].child.EndsWith('childA.vhdx')) { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# Test three unusable files. A truncated index or an unknown version
# must stop the operation.
@test "Read-ParentIndex: rejects empty or malformed data and unknown versions" {
    run pf_run "[IO.File]::WriteAllText(\$ix, ''); \
if ((Read-ParentIndex -Index \$ix).State -ne 'unreadable') { exit 9 }; \
[IO.File]::WriteAllText(\$ix, '{ not json'); \
if ((Read-ParentIndex -Index \$ix).State -ne 'unreadable') { exit 8 }; \
[IO.File]::WriteAllText(\$ix, (ConvertTo-Json ([pscustomobject]@{ version = 2; entries = @() }))); \
if ((Read-ParentIndex -Index \$ix).State -ne 'unreadable') { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# A missing field prevents the disk comparison. Report the bad
# record so the guard can stop the operation.
@test "Read-ParentIndex: an unusable entry is reported, and the guard then refuses" {
    run pf_run "\$p = Join-Path \$b 'parentA.vhdx'; \$e = @( \
[pscustomobject]@{ child = (Join-Path \$b 'x.vhdx'); parent = \$p; id = 'not-a-guid' }, \
[pscustomobject]@{ child = 'sideways/x.vhdx'; parent = \$p; id = \$idA }, \
[pscustomobject]@{ child = (Join-Path \$b 'y.vhdx'); id = \$idA }, \
[pscustomobject]@{ child = (Join-Path \$b 'z.vhdx'); parent = \$p; id = \$idB } ); \
[IO.File]::WriteAllText(\$ix, (ConvertTo-Json ([pscustomobject]@{ version = 1; entries = \$e }) -Depth 5)); \
\$i = Read-ParentIndex -Index \$ix; \
if (\$i.State -ne 'ok') { exit 9 }; if (@(\$i.Entries).Count -ne 1) { exit 8 }; \
if (@(\$i.Bad).Count -ne 3) { exit 7 }; \
\$g = Get-ChildGuard -Disk \$p -Candidates @() -Index \$ix; \
if (-not \$g.Blocks -or -not \$g.CannotTell) { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# If Draugr cannot read the index, preserve it. Replacing it would
# discard records for children outside the scan.
@test "Add-ParentRecord: an unreadable index is never replaced by a fresh one" {
    run pf_run "[IO.File]::WriteAllText(\$ix, '{ not json'); \
\$r = Add-ParentRecord -Child (Join-Path \$b 'childA.vhdx') -Parent (Join-Path \$b 'parentA.vhdx') -Id \$idA -Index \$ix; \
if (\$r.Ok) { exit 9 }; if ([IO.File]::ReadAllText(\$ix) -ne '{ not json') { exit 8 }; \
if ((Remove-ParentRecords -Children @((Join-Path \$b 'childA.vhdx')) -Index \$ix) -ne 0) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# If a child is re-created at the same path, replace its old record.
@test "Add-ParentRecord: one record per child path" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; \$ca = Join-Path \$b 'childA.vhdx'; \
[void](Add-ParentRecord -Child \$ca -Parent \$pa -Id \$idA -Index \$ix); \
[void](Add-ParentRecord -Child (Join-Path \$b 'childB.vhdx') -Parent (Join-Path \$b 'parentB.vhdx') -Id \$idB -Index \$ix); \
[void](Add-ParentRecord -Child \$ca -Parent \$pa -Id \$idB -Index \$ix); \
\$i = Read-ParentIndex -Index \$ix; if (@(\$i.Entries).Count -ne 2) { exit 9 }; \
\$a = @(\$i.Entries | Where-Object { \$_.child.EndsWith('childA.vhdx') }); \
if (@(\$a).Count -ne 1 -or \$a[0].id -ne \$idB) { exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "the child guard: reports confirmed if the child still points to this parent" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; Set-Fake 'childA.vhdx' \$pa \$idA; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childA.vhdx') -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @() -Index \$ix; \
if (@(\$g.Claims).Count -ne 1) { exit 9 }; if (\$g.Claims[0].Verdict -ne 'confirmed') { exit 8 }; \
if (-not \$g.Blocks -or @(\$g.Children).Count -ne 1) { exit 7 }; \
if (\$g.Claims[0].Source -ne 'index') { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# A disk that still names this parent blocks writes even if its chain
# ID changed. The warning also identifies the chain mismatch.
@test "the child guard: reports changed if the child names this parent with a different chain" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; Set-Fake 'childA.vhdx' \$pa \$idB; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childA.vhdx') -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'changed') { exit 9 }; if (-not \$g.Blocks) { exit 8 }; \
if (@(\$g.Alarms).Count -ne 1) { exit 7 }; if (@(\$g.Prunable).Count -ne 0) { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# If a child file is gone, mark its index entry for removal.
@test "the child guard: reports gone and allows removal of the record" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; \
[void](Add-ParentRecord -Child (Join-Path \$b 'vanished.vhdx') -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'gone') { exit 9 }; if (\$g.Blocks) { exit 8 }; \
if ((Remove-ParentRecords -Children \$g.Prunable -Index \$ix) -ne 1) { exit 7 }; \
if (@((Read-ParentIndex -Index \$ix).Entries).Count -ne 0) { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# Get-VHD can throw when a VM holds the disk open or when the shell
# lacks elevation. Stop and keep the record when the child is unreadable.
@test "the child guard: blocks for an unreadable child and keeps the record" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; \
[void](Add-ParentRecord -Child (Join-Path \$b 'locked.vhdx') -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'unreadable') { exit 9 }; if (-not \$g.Blocks) { exit 8 }; \
if (@(\$g.Prunable).Count -ne 0) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# If the child names a different parent and its chain matches that
# parent, writes to the old parent do not affect it.
@test "the child guard: reports released when the new parent and chain agree" {
    run pf_run "Set-Fake 'childB.vhdx' (Join-Path \$b 'parentB.vhdx') \$idB; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childB.vhdx') -Parent (Join-Path \$b 'parentA.vhdx') -Id \$idB -Index \$ix); \
\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentA.vhdx') -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'released') { exit 9 }; if (\$g.Blocks) { exit 8 }; \
if (@(\$g.Prunable).Count -ne 1) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# tmp/u05-identity.log records a child whose chain identifier stayed
# unchanged after Set-VHD -ParentPath -IgnoreIdMismatch. Warn that
# the child's new chain disagrees. The old parent can still be used.
@test "the child guard: warns when the reported new parent and chain disagree" {
    run pf_run "Set-Fake 'childB.vhdx' (Join-Path \$b 'parentA.vhdx') \$idB; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childB.vhdx') -Parent (Join-Path \$b 'parentB.vhdx') -Id \$idB -Index \$ix); \
\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentB.vhdx') -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'mismatch') { exit 9 }; if (\$g.Blocks) { exit 8 }; \
if (@(\$g.Alarms).Count -ne 1) { exit 7 }; if (@(\$g.Prunable).Count -ne 0) { exit 6 }; \
if (-not \$g.Claims[0].Why.Contains('IgnoreIdMismatch')) { exit 5 }; exit 0"
    [ "$status" -eq 0 ]
}

# A child can still report a parent path after the file is gone.
# Keep the record so the user can see the broken chain.
@test "the child guard: reports dangling when the new parent is unreadable" {
    run pf_run "Set-Fake 'childB.vhdx' (Join-Path \$b 'vanished.vhdx') \$idB; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childB.vhdx') -Parent (Join-Path \$b 'parentB.vhdx') -Id \$idB -Index \$ix); \
\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentB.vhdx') -Candidates @() -Index \$ix; \
if (\$g.Claims[0].Verdict -ne 'dangling') { exit 9 }; if (\$g.Blocks) { exit 8 }; \
if (@(\$g.Prunable).Count -ne 0) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# Cover a child that only the index can find. A layer can use a root
# outside the scanned stores and stay outside vms.cfg. The scan in this
# test finds another chain but cannot find that child.
@test "the child guard: finds a recorded child outside the scan" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; Set-Fake 'childA.vhdx' \$pa \$idA; \
Set-Fake 'childB.vhdx' (Join-Path \$b 'parentB.vhdx') \$idB; \
[void](Add-ParentRecord -Child (Join-Path \$b 'childA.vhdx') -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @((Join-Path \$b 'childB.vhdx')) -Index \$ix; \
if (@(\$g.Children).Count -ne 1) { exit 9 }; if (-not \$g.Blocks) { exit 8 }; \
if (-not \$g.Children[0].Path.EndsWith('childA.vhdx')) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# Combine the records and scan results by path. If both find one
# child, use the result from the record because it checks the chain ID.
@test "the child guard: uses one result from the record if both lookups find the child" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; \$ca = Join-Path \$b 'childA.vhdx'; \
Set-Fake 'childA.vhdx' \$pa \$idB; \
[void](Add-ParentRecord -Child \$ca -Parent \$pa -Id \$idA -Index \$ix); \
\$g = Get-ChildGuard -Disk \$pa -Candidates @(\$ca) -Index \$ix; \
if (@(\$g.Claims).Count -ne 1) { exit 9 }; if (\$g.Claims[0].Source -ne 'both') { exit 8 }; \
if (\$g.Claims[0].Verdict -ne 'changed') { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# An unrecorded child can come from an older Draugr or a manual
# operation. Block the write if the scan finds it.
@test "the child guard: reports an unrecorded child from the scan" {
    run pf_run "\$pa = Join-Path \$b 'parentA.vhdx'; Set-Fake 'childA.vhdx' \$pa \$idA; \
\$g = Get-ChildGuard -Disk \$pa -Candidates @((Join-Path \$b 'childA.vhdx')) -Index \$ix; \
if (@(\$g.Children).Count -ne 1) { exit 9 }; if (\$g.Claims[0].Source -ne 'scan') { exit 8 }; \
if (@(\$g.Unrecorded).Count -ne 1) { exit 7 }; if (\$g.IndexState -ne 'absent') { exit 6 }; exit 0"
    [ "$status" -eq 0 ]
}

# If the store listing fails, stop and report the failure.
# SilentlyContinue alone would hide the fact that the scan is incomplete.
@test "the child guard: reports an error when the store listing fails" {
    run pf_run "\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentA.vhdx') -Candidates @() -Index \$ix \
-ScanErrors @('D:/ForgeLayers (access is denied)'); \
if (-not \$g.Blocks) { exit 9 }; if (-not \$g.CannotTell) { exit 8 }; \
if (@(\$g.Why).Count -ne 1) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# -Root, <drive>\ForgeLayers, and vms.cfg can all return the same
# disk path. Lock the target disk in this fixture. Since an unreadable
# child blocks the operation, this catches a check of the target itself.
# Count the calls because the final results already merge repeated paths.
@test "the child guard: skips the target and reads each candidate once" {
    run pf_run "\$me = Join-Path \$b 'locked.vhdx'; \$ca = Join-Path \$b 'childA.vhdx'; \
Set-Fake 'childA.vhdx' \$me \$idA; \
\$g = Get-ChildGuard -Disk \$me -Index \$ix -Candidates @(\$me, \$ca, \$ca); \
if (@(\$g.Claims).Count -ne 1) { exit 9 }; if (\$g.Claims[0].Verdict -ne 'confirmed') { exit 8 }; \
if (-not \$g.Claims[0].Path.EndsWith('childA.vhdx')) { exit 7 }; \
if (\$asked['childA.vhdx'] -ne 1) { exit 6 }; if (\$asked.ContainsKey('locked.vhdx')) { exit 5 }; exit 0"
    [ "$status" -eq 0 ]
}

# Skip a path when no file exists. Stop if the file exists but the
# scan cannot read it.
@test "the child guard: skips a missing candidate and stops for an unreadable one" {
    run pf_run "\$g = Get-ChildGuard -Disk (Join-Path \$b 'parentA.vhdx') -Index \$ix \
-Candidates @((Join-Path \$b 'vanished.vhdx'), (Join-Path \$b 'locked.vhdx')); \
if (@(\$g.Claims).Count -ne 1) { exit 9 }; if (\$g.Claims[0].Verdict -ne 'unreadable') { exit 8 }; \
if (-not \$g.Blocks) { exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# Use %ProgramData% so ordinary and administrator accounts see
# the same index after elevation. If ProgramData is empty, do not
# use a path relative to the current directory.
@test "Get-ParentIndexPath: requires an absolute path under ProgramData" {
    run pf_run "\$p = Get-ParentIndexPath; \
if (-not \$p.StartsWith(\$env:ProgramData)) { exit 9 }; \
if (-not \$p.Contains('Draugr')) { exit 8 }; \
if (-not \$p.EndsWith('forge-parents.json')) { exit 7 }; \
\$env:ProgramData = ''; if ((Get-ParentIndexPath) -ne '') { exit 6 }; \
if ((Read-ParentIndex -Index (Get-ParentIndexPath)).State -ne 'unreadable') { exit 5 }; exit 0"
    [ "$status" -eq 0 ]
}

# --- banner.ps1: limit how long and how much the probe can read --------------
#
# Use a MemoryStream to exercise the size and time limits without a socket.

# Create a stream from the ASCII bytes of $1. Avoid backslashes and
# double quotes that WSL can remove before starting powershell.exe.
bn_stream() {
    printf '%s' "\$ms = New-Object IO.MemoryStream -ArgumentList (,[Text.Encoding]::ASCII.GetBytes($1));"
}

@test "Read-BannerLine: returns one line without the CRLF ending" {
    run ps_with banner.ps1 "$(bn_stream "'SSH-2.0-x' + [char]13 + [char]10 + 'leftover'") \
\$r = Read-BannerLine \$ms 2000 255; \
if (\$r.why -ne 'line') { Write-Output \$r.why; exit 9 }; \
if (\$r.text -ne 'SSH-2.0-x') { Write-Output \$r.text; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Read-BannerLine: returns the partial line when the connection closes" {
    run ps_with banner.ps1 "$(bn_stream "'SSH-2.0-x'") \
\$r = Read-BannerLine \$ms 2000 255; \
if (\$r.why -ne 'eof') { Write-Output \$r.why; exit 9 }; \
if (\$r.text -ne 'SSH-2.0-x') { Write-Output \$r.text; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# Without a size limit, a stream with no newline can grow the string
# for as long as it sends data.
@test "Read-BannerLine: stops at the banner size limit" {
    # Give the reader time to reach the size limit. On the test host,
    # 255 PowerShell iterations could take longer than a short deadline.
    run ps_with banner.ps1 "$(bn_stream "('x' * 5000)") \
\$r = Read-BannerLine \$ms 60000 255; \
if (\$r.why -ne 'toolong') { Write-Output \$r.why; exit 9 }; \
if (\$r.text.Length -ne 255) { Write-Output \$r.text.Length; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# Check the total time before each read. ReceiveTimeout only limits
# one read, so it cannot bound the time to read a complete line.
@test "Read-BannerLine: skips the read when the time limit expires" {
    run ps_with banner.ps1 "$(bn_stream "('x' * 5000)") \
\$r = Read-BannerLine \$ms 0 255; \
if (\$r.why -ne 'timeout') { Write-Output \$r.why; exit 9 }; \
if (\$r.text -ne '') { Write-Output \$r.text; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# dr-forge status prints the banner. Remove control characters so
# the banner cannot move the cursor or overwrite another row.
@test "Format-ProbeField: a control byte cannot reach the terminal" {
    run ps_with banner.ps1 "\$s = Format-ProbeField ('a' + [char]27 + '[2J' + [char]9 + 'b'); \
if (\$s -ne 'a?[2J?b') { Write-Output \$s; exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Format-ProbeField: a newline cannot split one field into two" {
    run ps_with banner.ps1 "\$s = Format-ProbeField ('a' + [char]13 + [char]10 + 'b=c'); \
if (\$s -ne 'a b=c') { Write-Output \$s; exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# --- layerpath.ps1: check the destination of an elevated write ----------------
#
# layer.ps1 runs with elevation for the VHD cmdlets. Before it writes
# layer.json, check the destination because WriteAllText follows links.
# Use a Windows drive because WSL ext4 has no Windows junctions.

# The scratch directory the junction tests use, in the Windows spelling.
mf_store() {
    local wroot base
    wroot=$(dr_win_root) || return 1
    base="$wroot/draugr-test.${DR_TMP##*/}"
    mkdir -p "$base/store" "$base/elsewhere" || return 1
    printf '%s' "$base"
}

@test "Get-MetadataFileProblem: accepts a plain file or an unused path" {
    local base d
    base=$(mf_store) || skip "no writable Windows drive path"
    printf '{}\n' > "$base/store/layer.json"
    d=$(ps_win_slash "$base")/store
    run ps_with layerpath.ps1 "if ((Get-MetadataFileProblem '$d/layer.json') -ne '') { exit 9 }; \
if ((Get-MetadataFileProblem '$d/absent.json') -ne '') { exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# A junction is a type of reparse point that the test can create
# without elevation. A file symlink required elevation on the test host.
# Require the result 'link'. Otherwise a directory check alone would
# pass the test for the wrong reason.
@test "Get-MetadataFileProblem: reports link for a reparse point" {
    local base d
    base=$(mf_store) || skip "no writable Windows drive path"
    d=$(ps_win_slash "$base")/store
    run ps_with layerpath.ps1 \
        "New-Item -ItemType Junction -Path '$d/layer.json' -Target '$(ps_win_slash "$base")/elsewhere' > \$null; \
\$r = Get-MetadataFileProblem '$d/layer.json'; if (\$r -ne 'link') { Write-Output \$r; exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# Report an existing directory before the write produces a permissions error.
@test "Get-MetadataFileProblem: reports directory for an existing directory" {
    local base d
    base=$(mf_store) || skip "no writable Windows drive path"
    mkdir -p "$base/store/layer.json"
    d=$(ps_win_slash "$base")/store
    run ps_with layerpath.ps1 "\$r = Get-MetadataFileProblem '$d/layer.json'; \
if (\$r -ne 'directory') { Write-Output \$r; exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# --- forward.ps1: report the owner of the SSH forward ------------------------
#
# Test the message for each owner state. An earlier check only looked
# for text in vm.ps1 and missed incorrect advice.

# An owner hashtable of the shape Get-ForwardOwner returns.
fw_owner() {
    printf '%s' "\$o = @{ Vm = 'layer-3-unreal'; SupervisorPid = $1; ChildPid = $2; Bound = \$$3 };"
}

# A supervisor between reconnects may have no listener. In a test,
# port 18022 was free even though the old message said it was held.
@test "Get-ForwardOwnerRefusal: explains when a supervisor claims a VM without holding a port" {
    run ps_with forward.ps1 "$(fw_owner 30456 0 false) \
\$m = Get-ForwardOwnerRefusal \$o 'layer-2-uesrc' 18022; \
if (\$m -match 'holds 127') { Write-Output \$m; exit 9 }; \
if (\$m -notmatch 'has reserved the host forwards and is between connections') { Write-Output \$m; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

@test "Get-ForwardOwnerRefusal: names the port when the supervisor holds it" {
    run ps_with forward.ps1 "$(fw_owner 30456 7788 true) \
\$m = Get-ForwardOwnerRefusal \$o 'layer-2-uesrc' 18022; \
if (\$m -notmatch 'holds 127.0.0.1:18022') { Write-Output \$m; exit 9 }; exit 0"
    [ "$status" -eq 0 ]
}

# Ending the SSH child lets the supervisor reconnect and bind the port
# within ten seconds. Give the user the supervisor's PID in that case.
@test "Get-ForwardOwnerRefusal: names the supervisor PID in the stop command" {
    run ps_with forward.ps1 "$(fw_owner 30456 7788 true) \
\$m = Get-ForwardOwnerRefusal \$o 'layer-2-uesrc' 18022; \
if (\$m -notmatch 'taskkill.exe /PID 30456 /F') { Write-Output \$m; exit 9 }; \
if (\$m -match '7788') { Write-Output \$m; exit 8 }; \
if (\$m -match 'ssh child') { Write-Output \$m; exit 7 }; exit 0"
    [ "$status" -eq 0 ]
}

# If the PID is unknown, give the location of the claim file.
@test "Get-ForwardOwnerRefusal: names the claim file when the PID is unreadable" {
    run ps_with forward.ps1 "$(fw_owner 0 0 false) \
\$m = Get-ForwardOwnerRefusal \$o 'layer-2-uesrc' 18022; \
if (\$m -match 'PID 0') { Write-Output \$m; exit 9 }; \
if (\$m -notmatch 'forge-tunnel.claim') { Write-Output \$m; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}

# Give the user the command to run.
@test "Get-ForwardOwnerRefusal: gives the command to stop the supervisor" {
    run ps_with forward.ps1 "$(fw_owner 30456 0 false) \
\$m = Get-ForwardOwnerRefusal \$o 'layer-2-uesrc' 18022; \
if (\$m -match 'End it first') { Write-Output \$m; exit 9 }; \
if (\$m -notmatch 'Stop that supervisor with taskkill.exe /PID 30456 /F') { Write-Output \$m; exit 8 }; exit 0"
    [ "$status" -eq 0 ]
}
