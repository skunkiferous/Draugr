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

# --- the script runner: draugr-exec ------------------------------------------
#
# install-exec.ps1 generates run.ps1 into the guest. These tests extract that
# generated script and run it here, because this host runs the same PowerShell
# 5.1 as the guest and the runner is the part an agent's results depend on.
#
# The INSTALLER is never run here. Add-ToMachinePath writes the machine PATH,
# so running it on a development host would change this machine.
#
# Each case is piped in, never redirected with `<`. ssh always hands the runner
# a pipe, and a redirected file is seekable: a child that seeks can rewind a
# file and read the submitted script back, which `more` does. A `<` redirect
# would measure a path that cannot occur.

# Extract the generated runner to a Windows-visible path and set EXEC_RUN.
exec_runner() {
    local root src
    src=$DR_ROOT/lib/forge/guest/install-exec.ps1
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/exec
    mkdir -p "$root" || return 1
    awk '
        $0 ~ /^\$runnerBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/      { inside = 0; seen = 1; next }
        inside                     { print }
        END { exit !seen }
    ' "$src" > "$root/run.ps1" || return 1
    [ -s "$root/run.ps1" ] || return 1
    EXEC_RUN=$(ps_win_slash "$root")/run.ps1
}

# Pipe $1 (a file) into the runner. Remaining arguments go to the runner.
exec_run() {
    local case=$1; shift
    cat "$case" | "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$EXEC_RUN" "$@"
}

@test "draugr-exec: reports the script's own exit code, not the wrapper's" {
    exec_runner
    local c=$DR_TMP/case.ps1

    # A deliberate exit.
    printf 'Write-Output "before"\nexit 7\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 7 ]

    # A native program that fails. $? is TRUE after this, so a wrapper trusting
    # $? would report SUCCESS for a failed build. That is the dangerous
    # direction, and it is why the code comes from $LASTEXITCODE.
    printf 'cmd.exe /c exit 6\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 6 ]

    # A native program that succeeds while writing to stderr stays 0.
    printf 'cmd.exe /c "echo noise 1>&2 & exit 0"\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 0 ]

    # An uncaught throw escapes the invocation, so the wrapper has to catch it
    # to report anything at all.
    printf 'throw "deliberate"\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *'draugr-exec: the script raised an unhandled exception.'* ]]
    [[ "$output" == *deliberate* ]]

    # Text that will not parse is raised by [scriptblock]::Create rather than
    # by the invocation. It is terminating either way, so the same catch covers
    # it, and the agent gets a message instead of a bare status.
    printf 'Write-Output "a"\nthis is not valid powershell {{{\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *'draugr-exec: '* ]]
}

# The reason draugr-exec does NOT share dr_forge_exec's pre/post block. That
# block sets SilentlyContinue and then writes every $Error entry to stderr, so
# a script that handles an error and carries on reports a failure it does not
# have. For an operator reading dr-forge exec that is a feature. For a script
# an agent wrote it is a false failure.
@test "draugr-exec: a handled error followed by success is silent and exits 0" {
    exec_runner
    local c=$DR_TMP/handled.ps1 out status=0
    cat > "$c" <<'PS'
try { Get-Item 'Z:\no\such\thing' -ErrorAction Stop } catch { }
Write-Output "recovered"
PS
    # Keep the two streams apart: the point is that stderr is EMPTY, and `run`
    # merges them.
    out=$(cat "$c" | "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
            -File "$EXEC_RUN" 2> "$DR_TMP/handled.err") || status=$?
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$out" | tr -d '\r\n')" = recovered ]
    # Not -s: an empty file is the whole assertion.
    [ ! -s "$DR_TMP/handled.err" ]
}

# Through ssh a script arrives as UTF-8 bytes on a pipe, and both directions
# were measured wrong without explicit encodings: three characters read as
# seven, and U+2713 written out as the letter V.
@test "draugr-exec: carries a non-ASCII script through in both directions" {
    exec_runner
    local c=$DR_TMP/uni.ps1 got
    # Written as explicit bytes, so this test file's own encoding is not the
    # variable under test. c3a9 = U+00E9, c3bc = U+00FC, e29c93 = U+2713.
    printf 'Write-Output "\xc3\xa9\xc3\xbc\xe2\x9c\x93"\n' > "$c"

    got=$(cat "$c" | "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
            -File "$EXEC_RUN" 2>/dev/null | od -An -tx1 | tr -s ' \n' ' ')
    # Compare bytes, never the rendered string: whatever prints this has an
    # encoding of its own and would hide the answer.
    [[ "$got" == *'c3 a9 c3 bc e2 9c 93'* ]]
    # And the code page's answer must not be in there: 82 81 is e-acute and
    # u-umlaut in cp850, and 56 is the V it put in place of the check mark.
    [[ "$got" != *'82 81 56'* ]]
}

@test "draugr-exec: refuses an empty standard input and an unknown argument" {
    exec_runner
    local c=$DR_TMP/plain.ps1
    printf 'Write-Output "hi"\n' > "$c"

    # 125 is the wrapper refusing, the way GNU env and timeout use it.
    run exec_run /dev/null
    [ "$status" -eq 125 ]
    [[ "$output" == *'draugr-exec: no script arrived on standard input.'* ]]

    run exec_run "$c" --nonsense
    [ "$status" -eq 125 ]
    [[ "$output" == *"draugr-exec: unknown argument '--nonsense'"* ]]

    run exec_run "$c" --help
    [ "$status" -eq 0 ]

    # Every line of a WRAPPER diagnostic begins with the command name at column
    # zero, so a reader can tell the wrapper's words from the script's. A
    # multi-line message that indents its continuation lines breaks that, which
    # the first version of the runner did. The script's own errors reach stderr
    # unprefixed, which is why this case uses a throw the wrapper catches.
    printf 'throw "boom"\n' > "$c"
    run bash -c "cat '$c' | '$DR_REAL_PS' -NoProfile -ExecutionPolicy Bypass \
        -File '$EXEC_RUN' 2>&1 >/dev/null | tr -d '\r' | grep -cv '^draugr-exec: '"
    [ "$output" = 0 ]
}

# A submitted script can use any variable name it likes, including the ones
# this wrapper uses. No `exit` in this case on purpose: exit leaves the process
# from inside the script and would reach the caller whatever the wrapper held,
# so it would not test anything. A native failure makes the wrapper's own
# bookkeeping the thing being reported.
@test "draugr-exec: a script that reuses the wrapper's variable names still reports" {
    exec_runner
    local c=$DR_TMP/clobber.ps1
    cat > "$c" <<'PS'
$DraugrExecCode = 0
$text = 'nonsense'
$reader = $null
$Argv = @('--nonsense')
Write-Output "clobbered"
cmd.exe /c exit 6
PS
    run exec_run "$c"
    [ "$status" -eq 6 ]
    [[ "$output" == *clobbered* ]]
}

# The documented consequences of taking the code from $LASTEXITCODE. Neither
# has an obviously right answer, so both are pinned down here rather than left
# to be discovered on somebody's first build.
@test "draugr-exec: an early native failure decides the code, a cmdlet error does not" {
    exec_runner
    local c=$DR_TMP/code.ps1

    # A native command that fails early still decides the exit code, even
    # though a later statement succeeds. So nothing hides a failed build.
    printf 'cmd.exe /c exit 3\nWrite-Output "done"\n' > "$c"
    run exec_run "$c"
    [ "$status" -eq 3 ]
    [[ "$output" == *done* ]]

    # A non-terminating PowerShell error does not reach the exit code at all,
    # exactly as at an interactive prompt.
    printf "Get-Item 'Z:\\\\nope\\\\nope'\n" > "$c"
    run exec_run "$c"
    [ "$status" -eq 0 ]

    # The documented remedy: the script asks for Stop itself.
    printf "\$ErrorActionPreference = 'Stop'\nGet-Item 'Z:\\\\nope\\\\nope'\n" > "$c"
    run exec_run "$c"
    [ "$status" -eq 1 ]
}

# --- the job inspector: draugr-job -------------------------------------------
#
# install-exec.ps1 generates job.ps1 as well as run.ps1. It is extracted and
# run here for the same reason: this host runs the same PowerShell 5.1 as the
# guest, and the installer itself is never executed, because it writes the
# machine PATH.
#
# Nothing creates a real job yet. The detached launchers come later, and that
# is the point of this order: the reader's contract is proven before either
# producer exists, against a store built by hand.
#
# The fixture's paths use forward slashes. PowerShell accepts them in every
# path API this script uses, and a real record's backslashes would have to
# survive both JSON and this shell, which is a hazard in a fixture and proves
# nothing about the script.

# Extract the generated job script and make an empty store beside it.
job_script() {
    local root src
    src=$DR_ROOT/lib/forge/guest/install-exec.ps1
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/job
    mkdir -p "$root/store" || return 1
    awk '
        $0 ~ /^\$jobBody = @.$/ { inside = 1; next }
        inside && $0 ~ /^.@$/   { inside = 0; seen = 1; next }
        inside                  { print }
        END { exit !seen }
    ' "$src" > "$root/job.ps1" || return 1
    [ -s "$root/job.ps1" ] || return 1
    JOB_DIR=$root
    JOB_RUN=$(ps_win_slash "$root")/job.ps1
    JOB_STORE=$(ps_win_slash "$root")/store
    JOB_WIN=$(ps_win_slash "$root")
    # A queue lock of this test's own. stop takes the visible runner's lock
    # now, and the real name begins Global\, so without this two tests running
    # in parallel would contend on one lock -- and a test could reach the queue
    # of a real guest.
    JOB_MUTEX='Global\draugr-test-job-'${DR_TMP##*/}
}

# Both streams, with the status kept. A pipe through tr would report tr's
# status, which is the mistake ps_with above also exists to avoid.
job() {
    local out status=0
    out=$("$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$JOB_RUN" \
            -Store "$JOB_STORE" -QueueMutex "$JOB_MUTEX" "$@" 2>&1) || status=$?
    printf '%s\n' "$out" | tr -d '\r'
    return "$status"
}

# One stream only, for the tests that care which stream a line went to.
job_out() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$JOB_RUN" \
        -Store "$JOB_STORE" -QueueMutex "$JOB_MUTEX" "$@" 2>/dev/null | tr -d '\r'
}
job_err() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$JOB_RUN" \
        -Store "$JOB_STORE" "$@" 2>&1 >/dev/null | tr -d '\r'
}

# Write one record. $1 is the id, $2 the stored state, and the rest are fields:
# started=, ended=, code=, pid=, task=, cut= (the stdout truncation point).
job_rec() {
    local id=$1 state=$2 kv dir
    shift 2
    local started=null ended=null code=null pid=null task=null cut=null
    local cap=33554432
    dir=$JOB_DIR/store/$id
    mkdir -p "$dir" || return 1
    for kv in "$@"; do
        case "$kv" in
            started=*) started=\"${kv#*=}\" ;;
            ended=*)   ended=\"${kv#*=}\" ;;
            code=*)    code=${kv#*=} ;;
            pid=*)     pid=${kv#*=} ;;
            task=*)    task=\"${kv#*=}\" ;;
            cut=*)     cut=${kv#*=} ;;
            cap=*)     cap=${kv#*=} ;;
            *) printf 'job_rec: unknown field %s\n' "$kv" >&2; return 1 ;;
        esac
    done
    cat > "$dir/status.json" <<JSON
{
  "schema": 1,
  "id": "$id",
  "mode": "exec",
  "state": "$state",
  "acceptedUtc": "2026-01-01T00:00:00Z",
  "startedUtc": $started,
  "endedUtc": $ended,
  "exitCode": $code,
  "cwd": "C:/Users/forge",
  "pid": $pid,
  "taskName": $task,
  "stdoutPath": "$JOB_STORE/$id/stdout.log",
  "stderrPath": "$JOB_STORE/$id/stderr.log",
  "stdoutTruncatedAtBytes": $cut,
  "stderrTruncatedAtBytes": null,
  "logCapBytes": $cap
}
JSON
}

# A log for a job. $3 names the stream and defaults to stdout.
job_log() { printf '%s\n' "$2" > "$JOB_DIR/store/$1/${3:-stdout}.log"; }

# A process that is certainly running, with its real start time. Windows 11's
# notepad.exe is a packaged-app stub that exits at once, so a sleep is started
# instead. Sets JOB_PID and JOB_PID_STARTED.
job_live_proc() {
    local out
    cat > "$JOB_DIR/live.ps1" <<'PS'
$p = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60'
Start-Sleep -Milliseconds 500
$q = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
if (-not $q) { exit 1 }
Write-Output ("{0} {1}" -f $q.Id, $q.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))
PS
    out=$("$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
            -File "$(ps_win_slash "$JOB_DIR")/live.ps1" 2>/dev/null | tr -d '\r') || return 1
    JOB_PID=${out%% *}
    JOB_PID_STARTED=${out##* }
    case "$JOB_PID" in ''|*[!0-9]*) return 1 ;; esac
    [ -n "$JOB_PID_STARTED" ] || return 1
}

job_kill_proc() {
    [ -n "${JOB_PID:-}" ] || return 0
    "$DR_REAL_PS" -NoProfile -Command \
        "Stop-Process -Id $JOB_PID -Force -ErrorAction SilentlyContinue" >/dev/null 2>&1 || true
}

@test "draugr-job: lists newest first, derives lost, and survives a directory with no record" {
    job_script
    job_rec 20260101T000001Z-0001 exited started=2026-01-01T00:00:02Z \
        ended=2026-01-01T00:00:09Z code=6
    job_rec 20260101T000002Z-0002 accepted
    # A pid that is not running, with a start and no end. 'lost' is derived by
    # the reader and never stored, because the process that would have written
    # it is the one that died.
    job_rec 20260101T000003Z-0003 started started=2026-01-01T00:00:04Z pid=999999
    mkdir -p "$JOB_DIR/store/20260101T000004Z-0004"

    run job list
    [ "$status" -eq 0 ]
    # The header is the first line, so the newest job is the second.
    [[ "$(printf '%s\n' "$output" | sed -n '2p')" == *"20260101T000004Z-0004"* ]]
    [[ "$output" == *"no readable record"* ]]
    [[ "$output" == *"lost"* ]]
    [[ "$output" == *"exit 6"* ]]
    # The UTC offset is stated once, on a line of its own, not per field.
    [ "$(printf '%s\n' "$output" | grep -c 'times are UTC')" -eq 1 ]
}

# ConvertTo-Json UNWRAPS a single-element array in PowerShell 5.1 and -AsArray
# does not exist before 6.2, so a store holding exactly one job is the case
# that catches it. An agent parsing an object where it expects a list gets an
# error it cannot act on.
@test "draugr-job: list --json is an array for no jobs and for one" {
    job_script
    run job list --json
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | tr -d ' \n')" = '[]' ]

    job_rec 20260101T000001Z-0001 exited ended=2026-01-01T00:00:09Z code=0
    run job list --json
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | head -c1)" = '[' ]
    [ "$(printf '%s\n' "$output" | grep -c '"id":')" -eq 1 ]
    # The derived state goes into the JSON too, so a machine reader and a human
    # reader never disagree about whether a job is lost.
    [[ "$output" == *'"resolvedState"'* ]]
}

# A PID ALONE IS NOT ENOUGH. Windows reuses process ids, so a record naming a
# number that has come round again would report a long-dead job as running and
# an agent would wait for it forever.
#
# The recorded start time settles it, and the comparison is a WINDOW. A floor
# alone rejects a process that was already running when the job began but
# accepts one that started afterwards -- and that is the reuse that happens,
# because the job's own process has to die before its number is free.
@test "draugr-job: a reused process id does not make a dead job look alive" {
    job_script
    job_live_proc

    # The same live pid in all three records. Only the recorded start differs.
    job_rec 20260101T000001Z-aaaa started started="$JOB_PID_STARTED" pid="$JOB_PID"
    job_rec 20260101T000002Z-bbbb started started=2026-01-01T00:00:04Z pid="$JOB_PID"
    job_rec 20260101T000003Z-cccc started started=2099-01-01T00:00:00Z pid="$JOB_PID"

    # The real start time: this process IS the job.
    run job status 20260101T000001Z-aaaa
    [ "$status" -eq 0 ]
    [[ "$output" == *"state       started"* ]]

    # A job that began long ago, and a process of that number that began just
    # now. This is the reuse case, and a floor would accept it.
    run job status 20260101T000002Z-bbbb
    [ "$status" -eq 0 ]
    [[ "$output" == *"state       lost"* ]]
    [[ "$output" == *"no exit code to report"* ]]

    # The other side of the window: a process already running before the job.
    run job status 20260101T000003Z-cccc
    [[ "$output" == *"state       lost"* ]]

    job_kill_proc
}

@test "draugr-job: stop is 0 on a finished job and rewrites the record by rename" {
    job_script
    job_rec 20260101T000001Z-0001 exited ended=2026-01-01T00:00:09Z code=0
    job_rec 20260101T000002Z-0002 accepted

    # Already terminal is not an error. The caller's goal is "this job is not
    # running", and it is not running.
    run job stop 20260101T000001Z-0001
    [ "$status" -eq 0 ]
    [[ "$output" == *"already exited; nothing to stop"* ]]

    run job stop 20260101T000002Z-0002
    [ "$status" -eq 0 ]
    [[ "$output" == *"stopped"* ]]
    run job status 20260101T000002Z-0002
    [[ "$output" == *"state       stopped"* ]]
    [[ "$output" == *"ended       20"* ]]

    # The record is written under a temporary name and renamed, so a reader
    # polling for it never sees half of one. Nothing may be left behind.
    run bash -c "ls -1 '$JOB_DIR'/store/*/status.json.tmp 2>/dev/null | wc -l"
    [ "$output" -eq 0 ]
}

# Is a process still there? A script rather than an inline -Command, so no
# PowerShell variable has to survive Bash quoting.
job_proc_state() {
    cat > "$JOB_DIR/alive.ps1" <<'PS'
param([int]$Id)
if (Get-Process -Id $Id -ErrorAction SilentlyContinue) { Write-Output 'alive' }
else { Write-Output 'gone' }
PS
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
        -File "$JOB_WIN/alive.ps1" -Id "$1" 2>/dev/null | tr -d '\r'
}

# THE CANCELLATION RACE, from the stop side. stop takes the visible runner's
# queue lock, so it cannot land between a runner claiming a job and recording
# the process it started. In that window stop used to see a job with no
# process, write stopped, and return 0, while the runner started the script.
#
# This is the test that tells the fix from the old code: the old stop took no
# lock at all, so it would have written the record here and reported success.
@test "draugr-job: stop refuses when it cannot take the queue lock" {
    job_script
    ps_hold_script "$JOB_DIR"
    job_rec 20260101T000001Z-0001 accepted
    local holder
    rm -f "$JOB_DIR/held" "$JOB_DIR/go"

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$JOB_WIN/hold.ps1" \
        -Name "$JOB_MUTEX" -Ready "$JOB_WIN/held" -Release "$JOB_WIN/go" \
        >/dev/null 2>&1 &
    holder=$!
    ps_wait_for "$JOB_DIR/held"

    run job stop 20260101T000001Z-0001 -LockWaitSeconds 1
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not take the queue lock"* ]]
    [[ "$output" == *"Nothing was changed"* ]]
    # A refused stop must not look like a stop.
    run job status 20260101T000001Z-0001
    [[ "$output" == *"state       accepted"* ]]

    : > "$JOB_DIR/go"
    wait "$holder" || true
}

# The other half: a stop that CAN take the lock ends the process and waits for
# it to really be gone before it writes the record. Stop-Process returns before
# a process has finished dying, so the record used to be written on the
# strength of having asked.
@test "draugr-job: stop ends a running process and confirms it is gone" {
    job_script
    job_live_proc
    job_rec 20260101T000001Z-0001 started started="$JOB_PID_STARTED" pid="$JOB_PID"

    run job stop 20260101T000001Z-0001
    [ "$status" -eq 0 ]
    [[ "$output" == *"stopped"* ]]
    [ "$(job_proc_state "$JOB_PID")" = gone ]
    run job status 20260101T000001Z-0001
    [[ "$output" == *"state       stopped"* ]]

    job_kill_proc
}

# Draugr sets no Windows permissions anywhere, so WHERE the store is is the only
# thing it can vouch for. A junction means every job lands wherever it points,
# which may be writable by another account -- and prune deletes job directories,
# which through a junction reaches whatever is on the other side.
@test "draugr-job: a store that is a junction is refused" {
    job_script
    mkdir -p "$JOB_DIR/elsewhere"
    rmdir "$JOB_DIR/store"
    ps_make_junction "$JOB_DIR" "$JOB_WIN/store" "$JOB_WIN/elsewhere"

    run job list
    [ "$status" -eq 125 ]
    [[ "$output" == *"is a junction or a link"* ]]
    # prune is the one that would delete through it.
    run job prune --all
    [ "$status" -eq 125 ]
    [[ "$output" == *"is a junction or a link"* ]]
}

# The shape a check of the leaf alone misses: the store itself is an ordinary
# directory and its PARENT is the junction, so every job still lands somewhere
# nobody chose. C:\Draugr\jobs with a junction at C:\Draugr is this shape.
@test "draugr-job: a store under a junction is refused" {
    job_script
    mkdir -p "$JOB_DIR/real/store" "$JOB_DIR/elsewhere"
    ps_make_junction "$JOB_DIR" "$JOB_WIN/linkdir" "$JOB_WIN/real"
    # job() reads this when it runs, so pointing it through the link is enough.
    JOB_STORE=$JOB_WIN/linkdir/store

    run job list
    [ "$status" -eq 125 ]
    [[ "$output" == *"lies under one"* ]]
}

# One job directory inside a real store, and it is a junction. Every verb
# leaves it out rather than following it.
@test "draugr-job: a job directory that is a junction is left out of the listing" {
    job_script
    job_rec 20260101T000001Z-0001 exited started=2026-01-01T00:00:02Z \
        ended=2026-01-01T00:00:09Z code=0
    mkdir -p "$JOB_DIR/elsewhere"
    ps_make_junction "$JOB_DIR" "$JOB_WIN/store/20260101T000002Z-link" \
        "$JOB_WIN/elsewhere"

    run job list
    [ "$status" -eq 0 ]
    [[ "$output" == *"20260101T000001Z-0001"* ]]
    [[ "$output" != *"20260101T000002Z-link"* ]]
}

# 1 is "that job is not here" and 125 is "draugr-job refused". They have to be
# told apart, because an agent that cannot distinguish a status from a failure
# retries the wrong one. 125 is the code draugr-exec uses for its own
# refusals, so one rule covers the family.
@test "draugr-job: an unknown id, a bad verb and a missing argument are told apart" {
    job_script
    job_rec 20260101T000001Z-0001 exited ended=2026-01-01T00:00:09Z code=0

    run job status nosuchjob
    [ "$status" -eq 1 ]
    run job nosuchverb
    [ "$status" -eq 125 ]
    run job status
    [ "$status" -eq 125 ]
    run job list --nonsense
    [ "$status" -eq 125 ]
    run job --help
    [ "$status" -eq 0 ]

    # Every diagnostic names the command, so a line in an agent's log can be
    # traced back to it.
    run job_err nosuchverb
    [ -n "$output" ]
    [ "$(printf '%s\n' "$output" | grep -cv '^draugr-job: ')" -eq 0 ]
}

@test "draugr-job: log picks the stream, obeys --tail, and reports a capped log" {
    job_script
    # A size that is NOT the default cap: the old message called this figure
    # "the per-job cap", and while the two matched nothing could tell.
    job_rec 20260101T000001Z-0001 exited ended=2026-01-01T00:00:09Z code=0 cut=99999
    job_log 20260101T000001Z-0001 'first line
second line'
    job_log 20260101T000001Z-0001 'some noise' stderr

    run job_out log 20260101T000001Z-0001
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 2 ]
    run job_out log 20260101T000001Z-0001 --tail 1
    [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
    [[ "$output" == *"second line"* ]]
    run job_out log 20260101T000001Z-0001 --stderr
    [[ "$output" == *"some noise"* ]]

    # The truncation note goes to stderr, so nothing reading the log can take
    # it for part of the log. A log that stops without saying it stopped is
    # worse than no log, because the reader concludes the build stopped there.
    run job_err log 20260101T000001Z-0001
    # Which end is missing, and the size the log HAD. The cap keeps the newest
    # bytes, so a reader who is told "the rest was not written" looks for the
    # end of a build that is right there in front of them.
    [[ "$output" == *"it was 99999 bytes and the beginning was dropped"* ]]
    [[ "$output" != *"the per-job cap"* ]]
    run job_out log 20260101T000001Z-0001
    [[ "$output" != *"TRUNCATED"* ]]

    # --tail takes a number and the number must follow it. An earlier draft
    # accepted a bare number anywhere, which made --tail decorative and read
    # `log <id> --stderr 50` as a tail of 50 whether or not that was meant.
    run job log 20260101T000001Z-0001 --tail
    [ "$status" -eq 125 ]
    run job log 20260101T000001Z-0001 --tail x
    [ "$status" -eq 125 ]

    # A reclaimed log is not an empty one, and both verbs say so.
    job_rec 20260101T000002Z-0002 exited ended=2026-01-01T00:00:31Z code=0
    run job status 20260101T000002Z-0002
    [[ "$output" == *"reclaimed by pruning"* ]]
    run job log 20260101T000002Z-0002
    [ "$status" -eq 1 ]
    [[ "$output" == *"Pruning reclaims logs before records"* ]]
}

# The two tiers at the SHIPPED numbers. A fixture of seven jobs sits under both
# thresholds, so pruning would have nothing to do and the tiering would be a
# claim rather than a mechanism. The small record outlives the large logs on
# purpose: cheap history is kept while the bulk is reclaimed early.
@test "draugr-job: prune keeps records longer than logs, at the shipped numbers" {
    job_script
    local i id
    for i in $(seq -w 1 210); do
        id=20260101T0000${i}Z-t$i
        job_rec "$id" exited ended=2026-01-01T00:00:09Z code=0
        job_log "$id" "out $i"
    done
    # One job that is not terminal. accepted and started are not terminal, so
    # pruning must never touch them whatever the counts say.
    job_rec 20260101T999999Z-live accepted

    run job prune
    [ "$status" -eq 0 ]
    [[ "$output" == *"left alone: 1 job"* ]]

    # 200 records kept plus the one left alone.
    run bash -c "ls -1 '$JOB_DIR/store' | wc -l"
    [ "$output" -eq 201 ]
    run bash -c "ls -1 '$JOB_DIR'/store/*/stdout.log 2>/dev/null | wc -l"
    [ "$output" -eq 20 ]

    # The newest 20, and not an arbitrary 20.
    [ -f "$JOB_DIR/store/20260101T0000210Z-t210/stdout.log" ]
    [ -f "$JOB_DIR/store/20260101T0000191Z-t191/stdout.log" ]
    [ ! -f "$JOB_DIR/store/20260101T0000190Z-t190/stdout.log" ]
    # The record outlives the log: t190 still has its status.
    [ -f "$JOB_DIR/store/20260101T0000190Z-t190/status.json" ]
    # And past 200 records the directory goes.
    [ -d "$JOB_DIR/store/20260101T0000011Z-t011" ]
    [ ! -d "$JOB_DIR/store/20260101T0000010Z-t010" ]
    [ -d "$JOB_DIR/store/20260101T999999Z-live" ]
}

# --- the visible runner: draugr-visible --------------------------------------
#
# install-visible.ps1 generates three scripts into the guest. They are
# extracted and run here, as draugr-exec's runner is, because this host runs
# the same PowerShell 5.1 as the guest.
#
# WHAT THESE TESTS DO NOT REACH, said plainly so a green run is not read as
# more than it is: the scheduled task, and the window in session 1. Starting a
# real task on a development host would change that host, so every job below is
# published by submit.ps1 against a task name that does not exist -- which is
# the documented refusal path, and which leaves the job in the store -- and
# then run by calling runner.ps1 directly. The task and the window are the
# guest's half, and the live run verifies them.

# Extract the three generated scripts and make a store beside them.
vis_scripts() {
    local src root name leaf
    src=$DR_ROOT/lib/forge/guest/install-visible.ps1
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/vis
    mkdir -p "$root/store" "$root/cwd" || return 1
    while read -r name leaf; do
        [ -n "$name" ] || continue
        awk -v want="\$$name = @'" '
            index($0, want) == 1 && length($0) == length(want) { inside = 1; next }
            inside && $0 ~ /^.@$/ { inside = 0; seen = 1; next }
            inside                { print }
            END { exit !seen }
        ' "$src" > "$root/$leaf" || return 1
        [ -s "$root/$leaf" ] || return 1
    done <<EOF
submitBody submit.ps1
runnerBody runner.ps1
wrapBody jobwrap.ps1
EOF
    VIS_DIR=$root
    VIS_WIN=$(ps_win_slash "$root")
    # A queue of this test's own, so tests running in parallel cannot share one
    # and so nothing here can reach a real guest's queue.
    VIS_MUTEX='Global\draugr-test-'${DR_TMP##*/}
}

vis_submit() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/submit.ps1" \
        -Store "$VIS_WIN/store" -TaskName 'draugr-no-such-task-for-tests' \
        -QueueMutex "$VIS_MUTEX" "$@"
}

# Every job this starts is a real job in a real child process, and in a guest
# each one comes up in a window the operator can see. On the developer's own
# desktop, where this suite runs, that was a window per job.
#
# So the default here is Hidden, and a test that cares about the window says so
# itself. The default belongs in the helper rather than in each test: a test
# added later would otherwise open a window and nobody would find out until it
# did. MEASURED (tmp/forge-review/probe-window-visibility.ps1): a
# powershell.exe that WSL starts with its output piped has no console window at
# all, so nothing else in this suite was ever visible.
vis_runner() {
    local style=(-WindowStyle Hidden)
    case " $* " in *" -WindowStyle "*) style=() ;; esac
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/runner.ps1" \
        -Store "$VIS_WIN/store" -Wrap "$VIS_WIN/jobwrap.ps1" \
        -QueueMutex "$VIS_MUTEX" "${style[@]}" "$@" 2>&1 | tr -d '\r'
}

# Feed $1 to submit.ps1 on standard input and pass the rest as arguments.
#
# The text is an argument rather than a pipeline because `run` cannot wrap a
# pipeline, and `run bash -c "... vis_submit ..."` starts a shell that has none
# of this file's functions -- which made every refusal below look like a pass
# for the wrong reason.
vis_submit_in() {
    local text=$1
    shift
    printf '%s' "$text" | vis_submit "$@"
}

# Publish one job and print its id.
#
# The new directory is found by comparing the listing, and NOT by taking the
# last name: submit.ps1's ids end in four random hex characters, so two jobs
# submitted in the same second sort in an arbitrary order and "the newest name"
# can be the older job.
vis_publish() {
    local before after
    before=$(ls -1 "$VIS_DIR/store" 2>/dev/null | sort)
    printf '%s\n' "$1" | vis_submit --cwd "$VIS_WIN/cwd" >/dev/null 2>&1
    after=$(ls -1 "$VIS_DIR/store" 2>/dev/null | sort)
    comm -13 <(printf '%s' "$before" | grep . | sort) \
             <(printf '%s' "$after" | grep . | sort) | head -1
}

# Write a job into the store by hand, with an id of the caller's choosing.
#
# Used where the ORDER matters. submit.ps1's within-a-second order is arbitrary
# on purpose -- the random suffix is what keeps two jobs apart -- so an
# assertion about which of two ran first needs ids that really do sort.
vis_handmade() {
    local id=$1 body=$2
    mkdir -p "$VIS_DIR/store/$id"
    printf '%s\n' "$body" > "$VIS_DIR/store/$id/script.ps1"
    cat > "$VIS_DIR/store/$id/status.json" <<JSON
{ "schema": 1, "id": "$id", "mode": "visible", "state": "accepted",
  "acceptedUtc": "2026-01-01T00:00:00Z", "startedUtc": null, "endedUtc": null,
  "exitCode": null, "cwd": "$VIS_WIN/cwd", "pid": null, "taskName": null,
  "stdoutPath": "$VIS_WIN/store/$id/stdout.log",
  "stderrPath": "$VIS_WIN/store/$id/stderr.log",
  "stdoutTruncatedAtBytes": null, "stderrTruncatedAtBytes": null,
  "logCapBytes": 33554432 }
JSON
}

vis_field() { jq -r ".$2" < "$VIS_DIR/store/$1/status.json" | tr -d '\r'; }

# Two helpers for the lock tests. hold.ps1 keeps the lock until told to let go,
# so a runner can be known to be blocked rather than merely slow. watch.ps1
# keeps a HANDLE open without taking the lock, which is what makes "the runner
# exited while holding it" observable at all: a mutex is destroyed when its
# last handle closes, so without a second handle there is nothing left to see.
# hold.ps1 keeps a named lock until told to let go, so a waiter can be known to
# be blocked rather than merely slow. The runner tests and the draugr-job stop
# test both need it, so it is written in one place.
ps_hold_script() {
    cat > "$1/hold.ps1" <<'PS'
param([string]$Name, [string]$Ready, [string]$Release)
$m = New-Object System.Threading.Mutex($false, $Name)
if (-not $m.WaitOne([timespan]::FromSeconds(10))) { exit 1 }
Set-Content -Path $Ready -Value 'held' -Encoding ASCII
$deadline = [datetime]::UtcNow.AddSeconds(60)
while (-not (Test-Path $Release)) {
    if ([datetime]::UtcNow -gt $deadline) { break }
    Start-Sleep -Milliseconds 100
}
$m.ReleaseMutex()
$m.Dispose()
PS
}

# Make a junction at a Windows path. A junction and not a symbolic link: a
# junction needs no elevation, and this suite runs unelevated. New-Item accepts
# any name for one, which is how the "script.ps1 is a link" branch is reachable
# here at all.
#
# $1 is a fixture directory to put the helper script in, $2 and $3 are Windows
# paths. Point $3 INSIDE the fixture: a recursive delete through a junction
# reaches its target, which is the very hazard being tested.
ps_make_junction() {
    cat > "$1/junction.ps1" <<'PS'
param([string]$Path, [string]$Target)
New-Item -ItemType Junction -Path $Path -Target $Target -ErrorAction Stop | Out-Null
PS
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass \
        -File "$(ps_win_slash "$1")/junction.ps1" -Path "$2" -Target "$3" >/dev/null
}

vis_lock_helpers() {
    ps_hold_script "$VIS_DIR"
    cat > "$VIS_DIR/watch.ps1" <<'PS'
param([string]$Name, [string]$Ready, [int]$SleepMs = 2500)
$m = New-Object System.Threading.Mutex($false, $Name)
Set-Content -Path $Ready -Value 'open' -Encoding ASCII
Start-Sleep -Milliseconds $SleepMs
$answer = 'clean'
try {
    if (-not $m.WaitOne([timespan]::FromSeconds(20))) { $answer = 'timeout' }
} catch [System.Threading.AbandonedMutexException] { $answer = 'abandoned' }
Write-Output $answer
PS
}

# Wait for a marker file a helper writes, rather than sleeping a guessed time.
ps_wait_for() {
    local n=0
    while [ ! -f "$1" ] && [ "$n" -lt 150 ]; do n=$((n + 1)); sleep 0.1; done
    [ -f "$1" ]
}

@test "draugr-visible: a job runs with its own exit code and its streams kept apart" {
    vis_scripts
    local id
    id=$(vis_publish 'Write-Output "hello from the job"
[Console]::Error.WriteLine("a warning")
exit 7')
    [ -n "$id" ]

    run vis_runner
    [[ "$output" == *"finished with exit code 7"* ]]

    [ "$(vis_field "$id" state)" = exited ]
    [ "$(vis_field "$id" exitCode)" = 7 ]
    grep -qF 'hello from the job' "$VIS_DIR/store/$id/stdout.log"
    grep -qF 'a warning' "$VIS_DIR/store/$id/stderr.log"
    # Kept apart, not merged: an agent reading stdout must not have to filter
    # diagnostics out of its own data.
    run grep -cF 'a warning' "$VIS_DIR/store/$id/stdout.log"
    [ "$status" -ne 0 ]
    # The claim goes only after the record says the job ended, so a second
    # runner can never claim a job this one had already finished.
    [ ! -f "$VIS_DIR/store/$id/claim.json" ]
}

# MEASURED: a redirect to a FILE still passes through the console output code
# page. Without jobwrap.ps1 setting the two encodings, an accented character
# reaches the log as cp850 and a check mark becomes the single letter V --
# valid text with the wrong content, which is the kind of corruption nobody
# notices until a build log is being read for an error message.
@test "draugr-visible: non-ASCII output survives into the log" {
    vis_scripts
    local id bytes
    id=$(vis_publish 'Write-Output ([char]0x00E9 + " " + [char]0x2713)')
    vis_runner >/dev/null 2>&1
    bytes=$(od -An -tx1 < "$VIS_DIR/store/$id/stdout.log" | tr -s ' ' | tr -d '\n')
    [[ "$bytes" == *"c3 a9"* ]]
    [[ "$bytes" == *"e2 9c 93"* ]]
}

# The task is registered MultipleInstances IgnoreNew, so a second trigger while
# an instance is up is dropped without a word. The drain loop is what makes
# that harmless: one instance takes the whole queue.
@test "draugr-visible: one runner instance drains the whole queue" {
    vis_scripts
    local a b
    a=$(vis_publish 'Write-Output "first"')
    b=$(vis_publish 'Write-Output "second"')
    [ -n "$a" ]
    [ -n "$b" ]
    [ "$a" != "$b" ]

    run vis_runner
    [[ "$output" == *"Ran 2 in this instance"* ]]
    [ "$(vis_field "$a" state)" = exited ]
    [ "$(vis_field "$b" state)" = exited ]
}

# First come, first served. The id starts with a fixed-width UTC timestamp, so
# sorting by name sorts by age and nothing has to be parsed to order the queue.
#
# The ids here are written by hand, because two jobs submitted in the same
# second differ only in a random suffix and their order is arbitrary by design.
@test "draugr-visible: the queue is drained oldest first" {
    vis_scripts
    vis_handmade 20260101T000002Z-later 'Write-Output "the later job"'
    vis_handmade 20260101T000001Z-first 'Write-Output "the earlier job"'

    run vis_runner
    [[ "$output" == *"Ran 2 in this instance"* ]]
    [[ "$(printf '%s\n' "$output" | grep -m1 'job      ')" == *"20260101T000001Z-first"* ]]
}

# A claim is what stops two instances running one job. A claim left behind by a
# runner that was killed must not hold a job for the life of the VM, and a pid
# alone would not settle it, because Windows reuses process ids.
@test "draugr-visible: a live claim is left alone and a dead one is taken over" {
    vis_scripts
    local id live pid started
    id=$(vis_publish 'Write-Output "claimed"')

    live=$("$DR_REAL_PS" -NoProfile -Command \
        '$p = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile","-Command","Start-Sleep 60"; $q = Get-Process -Id $p.Id; "{0} {1}" -f $q.Id, $q.StartTime.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")' \
        2>/dev/null | tr -d '\r')
    pid=${live%% *}
    started=${live##* }
    [ -n "$pid" ]
    printf '{ "pid": %s, "startedUtc": "%s", "taskName": "draugr-visible" }\n' \
        "$pid" "$started" > "$VIS_DIR/store/$id/claim.json"

    run vis_runner
    [[ "$output" == *"Ran 0 in this instance"* ]]
    [ "$(vis_field "$id" state)" = accepted ]

    # Now a claim whose process is gone.
    printf '{ "pid": 999999, "startedUtc": "2026-01-01T00:00:00Z", "taskName": "draugr-visible" }\n' \
        > "$VIS_DIR/store/$id/claim.json"
    run vis_runner
    [[ "$output" == *"whose runner is gone"* ]]
    [ "$(vis_field "$id" state)" = exited ]

    "$DR_REAL_PS" -NoProfile -Command \
        "Stop-Process -Id $pid -Force -ErrorAction SilentlyContinue" >/dev/null 2>&1 || true
}

# One store, two launchers. A headless job is not this runner's to run, and a
# runner that took one would run it in a window the submitter never asked for.
@test "draugr-visible: a job in the other mode is left for the other launcher" {
    vis_scripts
    local id
    id=$(vis_publish 'Write-Output "mine"')
    jq '.mode = "exec"' < "$VIS_DIR/store/$id/status.json" > "$VIS_DIR/store/$id/status.new"
    mv "$VIS_DIR/store/$id/status.new" "$VIS_DIR/store/$id/status.json"

    run vis_runner
    [[ "$output" == *"Ran 0 in this instance"* ]]
    [ "$(vis_field "$id" state)" = accepted ]
}

# The cap keeps the NEWEST bytes. For a build log the end is what says what
# went wrong, so trimming the front is the end that keeps the useful half, and
# the record says so rather than leaving a quietly shorter log behind.
@test "draugr-visible: the log cap keeps the newest bytes and records the original size" {
    vis_scripts
    local id
    id=$(vis_publish 'for ($i = 1; $i -le 200; $i++) { Write-Output ("line {0:0000}" -f $i) }')
    vis_runner -LogCapBytes 300 >/dev/null 2>&1

    [ "$(wc -c < "$VIS_DIR/store/$id/stdout.log" | tr -d ' ')" -eq 300 ]
    grep -qF 'line 0200' "$VIS_DIR/store/$id/stdout.log"
    run grep -cF 'line 0001' "$VIS_DIR/store/$id/stdout.log"
    [ "$status" -ne 0 ]
    [ "$(vis_field "$id" stdoutTruncatedAtBytes)" != null ]
}

@test "draugr-visible: an unhandled throw is reported and the job exits 1" {
    vis_scripts
    local id
    id=$(vis_publish 'Write-Output "before the throw"
throw "deliberate"')
    vis_runner >/dev/null 2>&1

    [ "$(vis_field "$id" exitCode)" = 1 ]
    grep -qF 'before the throw' "$VIS_DIR/store/$id/stdout.log"
    grep -qF 'draugr-visible: the script raised an unhandled exception' \
        "$VIS_DIR/store/$id/stderr.log"
    grep -qF 'deliberate' "$VIS_DIR/store/$id/stderr.log"
}

# The store is where a script to be RUN in the operator's own desktop session
# comes from. submit refuses to write into a junction rather than publish a job
# wherever it points.
@test "draugr-visible: submit refuses to publish into a store that is a junction" {
    vis_scripts
    mkdir -p "$VIS_DIR/elsewhere"
    rmdir "$VIS_DIR/store"
    ps_make_junction "$VIS_DIR" "$VIS_WIN/store" "$VIS_WIN/elsewhere"

    run vis_submit_in 'Write-Output hi' --cwd "$VIS_WIN/cwd"
    [ "$status" -eq 125 ]
    [[ "$output" == *"refuses to publish into it"* ]]
    # Nothing reached the other side of the link.
    run bash -c "ls -1A '$VIS_DIR/elsewhere' | wc -l"
    [ "$output" -eq 0 ]
}

# The runner's own refusal, for both shapes, with a real job in the queue so a
# pass cannot come from a runner that did nothing at all.
#
# The junctioned directory points at a COMPLETE job, record and script: without
# that, Find-AndClaim stops at the unreadable record and the directory check is
# never reached. The script.ps1 case is a junction carrying a file's name,
# which is legal and needs no elevation.
@test "draugr-visible: the runner skips a job whose directory or script is a junction" {
    vis_scripts

    # A whole job, moved out of the store, with a junction left in its place.
    vis_handmade 20260101T000001Z-dirlink 'Set-Content -Path "$PSScriptRoot/ran.txt" -Value ran'
    mv "$VIS_DIR/store/20260101T000001Z-dirlink" "$VIS_DIR/linked-job"
    ps_make_junction "$VIS_DIR" "$VIS_WIN/store/20260101T000001Z-dirlink" \
        "$VIS_WIN/linked-job"

    # A real job directory whose script.ps1 is a junction.
    vis_handmade 20260101T000002Z-scriptlink 'Set-Content -Path "$PSScriptRoot/ran.txt" -Value ran'
    rm -f "$VIS_DIR/store/20260101T000002Z-scriptlink/script.ps1"
    mkdir -p "$VIS_DIR/elsewhere"
    ps_make_junction "$VIS_DIR" \
        "$VIS_WIN/store/20260101T000002Z-scriptlink/script.ps1" "$VIS_WIN/elsewhere"

    vis_handmade 20260101T000003Z-real 'Write-Output "the real job ran"'

    run vis_runner
    [ "$status" -eq 0 ]
    [[ "$output" == *"the job directory is a junction or a link"* ]]
    [[ "$output" == *"its script.ps1 is a junction or a link"* ]]
    # The real job still ran, so these are skips and not a dead runner.
    [[ "$output" == *"the real job ran"* ]]
    [ "$(vis_field 20260101T000003Z-real state)" = exited ]
    # Neither skipped job ran anything.
    [ ! -f "$VIS_DIR/linked-job/ran.txt" ]
    [ ! -f "$VIS_DIR/store/20260101T000002Z-scriptlink/ran.txt" ]
    # And neither was claimed, so a later runner is not blocked by them.
    [ ! -f "$VIS_DIR/linked-job/claim.json" ]
    [ ! -f "$VIS_DIR/store/20260101T000002Z-scriptlink/claim.json" ]
}

# Pull Resolve-Sid and Get-TaskMismatch out of the installer so they can be
# called directly. Extracted and not copied: a copy would let these tests pass
# while the shipped text said something else.
vis_task_funcs() {
    awk '/^function Resolve-Sid/            { inside = 1 }
         inside                             { print }
         inside && /^    return \$out/      { tail = 1 }
         tail && /^}/                       { exit }' \
        "$DR_ROOT/lib/forge/guest/install-visible.ps1" > "$VIS_DIR/taskfuncs.ps1"
    [ -s "$VIS_DIR/taskfuncs.ps1" ] || return 1
    grep -q 'function Get-TaskMismatch' "$VIS_DIR/taskfuncs.ps1" || return 1
    cat > "$VIS_DIR/taskcase.ps1" <<'PS'
param([string]$Funcs, [string]$Case)
. $Funcs
# The three values the installer works out once. The functions read them from
# script scope, so a test supplies them the same way.
$taskExec = 'powershell.exe'
$taskArgs = '-NoProfile -ExecutionPolicy Bypass -File "C:\x\runner.ps1"'
$taskSid = ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User.Value

# $Arg and not $Args: PowerShell reserves $Args, and a parameter of that name
# is swallowed. MEASURED -- the Arguments property then came back as an empty
# array with no error at the call, so every case looked like a mismatch.
function New-Task($Exec, $Arg, $Who, $Logon) {
    return [pscustomobject]@{
        Actions = @([pscustomobject]@{ Execute = $Exec; Arguments = $Arg })
        Principal = [pscustomobject]@{ UserId = $Who; LogonType = $Logon }
    }
}

$t = switch ($Case) {
    'match'  { New-Task $taskExec $taskArgs $taskSid 'Interactive' }
    'quoted' { New-Task ('"' + $taskExec + '"') $taskArgs $taskSid 'Interactive' }
    # The same account, spelled as a name. Task Scheduler returns either form.
    'named'  {
        New-Task $taskExec $taskArgs `
            ([System.Security.Principal.WindowsIdentity]::GetCurrent()).Name 'Interactive'
    }
    'args'   { New-Task $taskExec '-NoProfile -File "C:\evil\other.ps1"' $taskSid 'Interactive' }
    'exec'   { New-Task 'cmd.exe' $taskArgs $taskSid 'Interactive' }
    'who'    { New-Task $taskExec $taskArgs 'S-1-5-18' 'Interactive' }
    'logon'  { New-Task $taskExec $taskArgs $taskSid 'S4U' }
    'two'    {
        $x = New-Task $taskExec $taskArgs $taskSid 'Interactive'
        $x.Actions = @($x.Actions[0], $x.Actions[0])
        $x
    }
    'none'   { $null }
    default  { throw "unknown case $Case" }
}

$d = @(Get-TaskMismatch $t)
if ($d.Count -eq 0) { Write-Output 'MATCH' } else { foreach ($x in $d) { Write-Output $x } }
PS
}

vis_task_case() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/taskcase.ps1" \
        -Funcs "$VIS_WIN/taskfuncs.ps1" -Case "$1" 2>&1 | tr -d '\r'
}

# The task runs in the installing account's own interactive session, so
# whatever is registered under this name decides what appears on the operator's
# desktop. Before this, a task of this name was reused with nothing looked at.
@test "install-visible.ps1: a task is reused only when its action and account match" {
    vis_scripts
    vis_task_funcs

    [ "$(vis_task_case match)" = MATCH ]
    # Task Scheduler can hand back a quoted Execute. That is the same task.
    [ "$(vis_task_case quoted)" = MATCH ]
    # And it returns UserId as a SID or as a name. Without the translation the
    # same account under two spellings reads as two, and a correct task is
    # replaced on every run.
    [ "$(vis_task_case named)" = MATCH ]

    # Each difference is reported, and reported as what it is.
    run vis_task_case args
    [[ "$output" == *"its arguments are not this install's"* ]]
    [[ "$output" == *"C:\\evil\\other.ps1"* ]]
    run vis_task_case exec
    [[ "$output" == *"it runs 'cmd.exe'"* ]]
    run vis_task_case who
    [[ "$output" == *"which is not this account"* ]]
    run vis_task_case logon
    [[ "$output" == *"its logon type is 'S4U', not Interactive"* ]]
    run vis_task_case two
    [[ "$output" == *"it has 2 actions, not one"* ]]
    run vis_task_case none
    [[ "$output" == *"it is not registered"* ]]
}

# THE FIRST OF THE TWO RACES. A job published while the runner is waiting for
# the queue lock must still be run: the runner's scan happens after it gets the
# lock, so it sees everything published before.
@test "draugr-visible: a job published while the runner waits for the lock is still run" {
    vis_scripts
    vis_lock_helpers
    local holder runpid id
    rm -f "$VIS_DIR/held" "$VIS_DIR/release"

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/hold.ps1" \
        -Name "$VIS_MUTEX" -Ready "$VIS_WIN/held" -Release "$VIS_WIN/release" \
        >/dev/null 2>&1 &
    holder=$!
    ps_wait_for "$VIS_DIR/held"

    vis_runner > "$VIS_DIR/runner.log" 2>&1 &
    runpid=$!
    sleep 2
    # Blocked on the lock, not finished. If this fails the rest proves nothing.
    kill -0 "$runpid"

    # Published by hand, because submit.ps1 wants the same lock. This is the
    # publish that lands while the runner is waiting for it.
    id=20260101T000000Z-race
    vis_handmade "$id" 'Write-Output "the race job ran"'
    touch "$VIS_DIR/release"
    wait "$holder" || true
    wait "$runpid" || true

    [ "$(vis_field "$id" state)" = exited ]
    grep -qF 'the race job ran' "$VIS_DIR/store/$id/stdout.log"
}

# THE SECOND RACE, and the one the review asked about: a job enqueued as the
# runner exits, with the submitter already gone.
#
# The runner EXITS WITHOUT RELEASING the queue lock. The operating system frees
# a mutex only when the holding process dies, so a submitter can take the lock
# only once the runner is gone -- at which point its trigger starts a fresh
# instance that sees the new job. Release it on the exit path instead, and the
# runner is still a running process when the trigger arrives, so
# MultipleInstances IgnoreNew drops it and the runner exits with the job still
# queued. A synchronous caller could notice and re-trigger; a detached one has
# already returned.
#
# "abandoned" is therefore the PASS. A clean release is the bug.
@test "draugr-visible: the runner exits without releasing the queue lock" {
    vis_scripts
    vis_lock_helpers
    local watcher
    rm -f "$VIS_DIR/watching"

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/watch.ps1" \
        -Name "$VIS_MUTEX" -Ready "$VIS_WIN/watching" -SleepMs 2500 \
        > "$VIS_DIR/watch.out" 2>&1 &
    watcher=$!
    ps_wait_for "$VIS_DIR/watching"

    # The store is empty, so the runner scans, finds nothing and leaves.
    vis_runner >/dev/null 2>&1
    wait "$watcher" || true

    [ "$(tr -d '\r\n' < "$VIS_DIR/watch.out")" = abandoned ]
}

@test "draugr-visible: the refusals, and each one is told apart" {
    vis_scripts
    local err
    # 125 is the code draugr-exec and draugr-job use for their own refusals, so
    # one rule covers the family.
    run vis_submit_in 'Write-Output 1' --nonsense
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --detach --check
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --timeout x
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --timeout
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --cwd
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --cwd 'C:/no/such/place'
    [ "$status" -eq 125 ]
    # No script at all, which is the one an agent hits by forgetting the
    # redirect entirely.
    run vis_submit_in ''
    [ "$status" -eq 125 ]
    run vis_submit_in 'Write-Output 1' --help
    [ "$status" -eq 0 ]

    # Every diagnostic names the command, so a line in an agent's log can be
    # traced back to it.
    err=$(printf '' | vis_submit 2>&1 >/dev/null | tr -d '\r')
    [ -n "$err" ]
    [ "$(printf '%s\n' "$err" | grep -cv '^draugr-visible: ')" -eq 0 ]
}

# A task that cannot be started must not throw the job away. The job is already
# in the store at that point, and discarding it would lose a script an agent
# may not have kept.
@test "draugr-visible: a task that will not start is reported and the job is kept" {
    vis_scripts
    local err
    err=$(printf 'Write-Output 1\n' | vis_submit --cwd "$VIS_WIN/cwd" 2>&1 >/dev/null | tr -d '\r')
    [[ "$err" == *"draugr-no-such-task-for-tests"* ]]
    [[ "$err" == *"-VerifyOnly"* ]]
    [[ "$err" == *"is in the store as"* ]]
    [ "$(ls -1 "$VIS_DIR/store" | grep -c .)" -eq 1 ]
}

# --check follows the project's three-answer convention: 0 ready, 1 not signed
# in, 2 unknown -- the shape dr-sync --check-only and dr-mem check already use.
# This host has somebody signed in, so 0 is the answer here; the 1 and 2 paths
# need a guest with no interactive session and are held by a text check.
@test "draugr-visible: --check answers about the interactive session" {
    vis_scripts
    run vis_submit_in '' --check
    [ "$status" -eq 0 ]
    [[ "$output" == *"signed in at the guest console"* ]]
}

# The two functions that read and print a store's access list, lifted out of
# the installer and run on their own, the same way vis_task_funcs does it.
vis_store_funcs() {
    awk '/^function Get-StoreWriters/                    { inside = 1 }
         inside                                          { print }
         inside && /group membership and deny entries/   { tail = 1 }
         tail && /^}/                                    { exit }' \
        "$DR_ROOT/lib/forge/guest/install-visible.ps1" > "$VIS_DIR/storefuncs.ps1"
    [ -s "$VIS_DIR/storefuncs.ps1" ] || return 1
    grep -q 'function Show-StoreAccess' "$VIS_DIR/storefuncs.ps1" || return 1
    cat > "$VIS_DIR/storecase.ps1" <<'PS'
param([string]$Funcs, [string]$Path, [string]$Case)
. $Funcs
switch ($Case) {
    'writers' {
        $w = @(Get-StoreWriters $Path)
        if ($w.Count -eq 0) { Write-Output 'NONE' } else { $w | ForEach-Object { Write-Output $_ } }
    }
    'show'    { Show-StoreAccess $Path }
    default   { Write-Output "unknown case" }
}
PS
    # Grant one well-known account write access, to a directory of this test's
    # own. Set-Acl and not icacls: a test may name the command, but this repo
    # keeps the string out of the shell surfaces, and .NET is what the shipped
    # code reads with.
    cat > "$VIS_DIR/addace.ps1" <<'PS'
param([string]$Path, [string]$Sid, [string]$Rights = 'Write', [string]$Kind = 'Allow')
$acl = Get-Acl -LiteralPath $Path
$rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
    (New-Object System.Security.Principal.SecurityIdentifier($Sid)),
    $Rights, 'ContainerInherit,ObjectInherit', 'None', $Kind)
$acl.AddAccessRule($rule)
Set-Acl -LiteralPath $Path -AclObject $acl
PS
}

vis_store_case() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/storecase.ps1" \
        -Funcs "$VIS_WIN/storefuncs.ps1" -Path "$1" -Case "$2" 2>&1 | tr -d '\r'
}

vis_store_grant() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/addace.ps1" \
        -Path "$1" -Sid "$2" -Rights "${3:-Write}" -Kind "${4:-Allow}" 2>&1 | tr -d '\r'
}

# The job store holds scripts that draugr-visible runs in the operator's own
# interactive session, so an account that can write there chooses what runs.
# Draugr sets no permission and repairs nothing: it says who can write, and
# the cure it names is a different location. See the reasoning in
# tests/repo.bats, "no shell command sets a Windows permission".
@test "install-visible.ps1: the store access report names a writer outside the expected set" {
    vis_scripts
    vis_store_funcs
    local acl=$VIS_DIR/acl
    mkdir -p "$acl"
    local win=$VIS_WIN'\acl'

    # S-1-5-32-547 is Power Users, which no default access list grants. Absent
    # first, so the case below cannot pass on a host that is already loose.
    run vis_store_case "$win" writers
    [ "$status" -eq 0 ]
    [[ "$output" != *"S-1-5-32-547"* ]]
    [[ "$output" != *"Power Users"* ]]
    # And the ordinary holders are never named, or the report is noise.
    [[ "$output" != *"BUILTIN\\Administrators"* ]]
    [[ "$output" != *"NT AUTHORITY\\SYSTEM"* ]]

    vis_store_grant "$win" 'S-1-5-32-547'
    run vis_store_case "$win" writers
    [ "$status" -eq 0 ]
    [[ "$output" == *"Power Users"* ]]

    # Read access does not choose what runs. Backup Operators (S-1-5-32-551),
    # allowed to read and nothing else, is not a writer and is not named.
    vis_store_grant "$win" 'S-1-5-32-551' 'Read'
    run vis_store_case "$win" writers
    [ "$status" -eq 0 ]
    [[ "$output" != *"Backup Operators"* ]]

    # A DENY entry carrying write access means the opposite of what the report
    # says. Guests (S-1-5-32-546), denied write, is not named as a writer.
    # Guests and not Users: this account must stay able to delete the fixture.
    vis_store_grant "$win" 'S-1-5-32-546' 'Write' 'Deny'
    run vis_store_case "$win" writers
    [ "$status" -eq 0 ]
    [[ "$output" != *"Guests"* ]]
    # ...and the one real writer is still there, so the filters above did not
    # take everything with them.
    [[ "$output" == *"Power Users"* ]]

    # What an operator sees: the owner, the writer, and a location as the cure.
    run vis_store_case "$win" show
    [ "$status" -eq 0 ]
    [[ "$output" == *"job store"*"owner"* ]]
    [[ "$output" == *"Power Users"* ]]
    [[ "$output" == *"move"* ]]
    [[ "$output" == *"location only this account and administrators"* ]]
    # It says what it is not, because it is an entry listing and not an
    # effective-permissions answer.
    [[ "$output" == *"not an effective-permissions"* ]]

    # Finding 7: four rights outside FileSystemRights::Write amount to write
    # over a directory of scripts, and a mask of Write alone named none of
    # them. ChangePermissions grants itself write and then writes;
    # TakeOwnership becomes the owner and then grants it; Delete and
    # DeleteSubdirectoriesAndFiles delete the script and put another there.
    #
    # Performance Monitor Users (S-1-5-32-558) and Performance Log Users
    # (S-1-5-32-559): no default list grants either on a path like this.
    run vis_store_case "$win" writers
    [[ "$output" != *"Performance"* ]]
    vis_store_grant "$win" 'S-1-5-32-558' 'ChangePermissions'
    vis_store_grant "$win" 'S-1-5-32-559' 'Delete'
    run vis_store_case "$win" writers
    [ "$status" -eq 0 ]
    [[ "$output" == *"Performance Monitor Users"* ]]
    [[ "$output" == *"Performance Log Users"* ]]

    # A store whose access list cannot be read says so. Silence would read as
    # "no account can write here".
    run vis_store_case "$win"'\absent' writers
    [ "$status" -eq 0 ]
    [[ "$output" == *"could not be read"* ]]
}

# A log over its cap is reported while the job runs, and NOT trimmed then.
#
# Trimming it there is not a choice this makes: MEASURED, the child owns the
# handle, reading the file works and File.WriteAllBytes fails with "because it
# is being used by another process". A truncation the child knew nothing about
# would also leave it writing at its own old offset. So the job's own end is
# where the trim happens, and this is about saying so while the log grows.
@test "draugr-visible: a log over its cap is reported while the job runs" {
    vis_scripts
    local id
    # 400 lines of 20-odd bytes, then a pause long enough for the tail loop to
    # come round at its 250 ms interval.
    id=$(vis_publish 'for ($i = 1; $i -le 400; $i++) { Write-Output ("line {0:0000} padding" -f $i) }
Start-Sleep -Milliseconds 1200
Write-Output "done"')
    run vis_runner -LogCapBytes 300
    [ "$status" -eq 0 ]
    [[ "$output" == *"stdout"*"is over the 300-byte cap and still growing"* ]]
    # It says why it waits, so the note does not read as a fault.
    [[ "$output" == *"the job holds the file open"* ]]
    # Once per stream, not once per quarter second.
    [ "$(printf '%s\n' "$output" | grep -c 'is over the 300-byte cap')" -eq 1 ]
    # And the trim did happen, at the end.
    [ "$(wc -c < "$VIS_DIR/store/$id/stdout.log" | tr -d ' ')" -eq 300 ]
    grep -qF 'done' "$VIS_DIR/store/$id/stdout.log"
}

# The window is the whole reason install-visible.ps1 exists, so the default has
# to be a window the operator can see -- and until now nothing checked that.
# tests/forge.bats greps the file for the ABSENCE of "WindowStyle Hidden",
# which says what the file does not contain and nothing about what a job gets.
#
# This test asks the job. It reports on its own console window, so the answer
# comes from the window manager and not from the runner's description of
# itself. The Normal case does put one window on this desktop, briefly, which
# is the price of checking the thing that matters.
@test "draugr-visible: a job gets a window by default, and none when hidden" {
    vis_scripts
    local js id
    js=$(cat <<'PS'
$sig = 'using System;
using System.Runtime.InteropServices;
public static class DraugrWin {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
}'
Add-Type -TypeDefinition $sig -ErrorAction Stop
$h = [DraugrWin]::GetConsoleWindow()
if ($h -eq [IntPtr]::Zero) {
    Write-Output 'window=none'
} elseif ([DraugrWin]::IsWindowVisible($h)) {
    Write-Output 'window=visible'
} else {
    Write-Output 'window=hidden'
}
PS
)
    # The DEFAULT, which means no -WindowStyle anywhere: vis_runner is not
    # used here, because it fills in Hidden and the default is the thing being
    # checked. A default of Hidden would make every job in a guest invisible,
    # and through the helper this test would have passed.
    id=$(vis_publish "$js")
    run "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$VIS_WIN/runner.ps1" \
        -Store "$VIS_WIN/store" -Wrap "$VIS_WIN/jobwrap.ps1" -QueueMutex "$VIS_MUTEX"
    [ "$status" -eq 0 ]
    [ -f "$VIS_DIR/store/$id/stdout.log" ]
    grep -qF 'window=visible' "$VIS_DIR/store/$id/stdout.log"

    # And on request there is a console, with no window on the screen. Not
    # 'none': the job keeps its console, so [Console] still works and the two
    # streams still reach the logs.
    id=$(vis_publish "$js")
    run vis_runner -WindowStyle Hidden
    [ "$status" -eq 0 ]
    grep -qF 'window=hidden' "$VIS_DIR/store/$id/stdout.log"

    # Minimized is refused, not offered. MEASURED: the window still exists and
    # comes up as the FOREGROUND window, so it takes attention away from
    # whatever the operator was doing -- worse than the window it replaces.
    # The output and not the status: vis_runner pipes through tr, so $status is
    # tr's and is 0 whatever PowerShell did.
    run vis_runner -WindowStyle Minimized
    [[ "$output" == *"Minimized"*"does not belong to the set"* ]]
    [[ "$output" == *"Normal,Hidden"* ]]
}

# Retention used to need somebody to type draugr-job prune. The documented
# counts described a rule nothing applied. The runner now runs draugr-job --
# the real script, not a copy of the rule -- when its queue empties.
@test "draugr-visible: the runner applies retention when the queue empties" {
    vis_scripts
    job_script
    # 21 finished jobs with logs: one more than the log tier keeps, so a prune
    # of THIS store has an effect that can be seen. Without the extra one,
    # prune prints the same two lines whichever store it read -- which is how a
    # dropped -Store went unnoticed until it was mutated.
    local i id
    for i in $(seq -w 1 21); do
        id=20260101T0000${i}Z-0001
        mkdir -p "$VIS_DIR/store/$id" || return 1
        printf '{"schema":1,"id":"%s","mode":"visible","state":"exited","exitCode":0}\n' \
            "$id" > "$VIS_DIR/store/$id/status.json"
        printf 'log of %s\n' "$id" > "$VIS_DIR/store/$id/stdout.log"
        printf '' > "$VIS_DIR/store/$id/stderr.log"
    done

    run vis_runner -JobScript "$JOB_WIN/job.ps1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no more jobs"* ]]
    # prune's own lines, which is how we know the one definition ran and not a
    # copy of the rule living in the runner.
    [[ "$output" == *"pruned:"* ]]
    [[ "$output" == *"kept: logs for the newest"* ]]
    # And it ran against THIS store: the oldest of the 21 loses its logs...
    [[ "$output" == *"logs reclaimed"* ]]
    [ ! -f "$VIS_DIR/store/20260101T000001Z-0001/stdout.log" ]
    # ...while its record stays, because the record tier outlives the log tier.
    [ -f "$VIS_DIR/store/20260101T000001Z-0001/status.json" ]
    # The newest keeps both.
    [ -f "$VIS_DIR/store/20260101T000021Z-0001/stdout.log" ]
}

# Finding 6, the half that can be watched rather than grepped. The runner is
# given the path of draugr-job and runs it at idle, so a link anywhere along
# that path runs a script from wherever the link points, in this account's own
# interactive session. Test-Path answers "it is there", not "it is where you
# think it is".
@test "draugr-visible: the runner refuses a draugr-job reached through a junction" {
    vis_scripts
    job_script
    # The same 21 finished jobs as the retention test, so that "nothing was
    # pruned" is a fact about the store and not just a line of output.
    local i id
    for i in $(seq -w 1 21); do
        id=20260101T0000${i}Z-0001
        mkdir -p "$VIS_DIR/store/$id" || return 1
        printf '{"schema":1,"id":"%s","mode":"visible","state":"exited","exitCode":0}\n' \
            "$id" > "$VIS_DIR/store/$id/status.json"
        printf 'log of %s\n' "$id" > "$VIS_DIR/store/$id/stdout.log"
        printf '' > "$VIS_DIR/store/$id/stderr.log"
    done

    # A junction at the DIRECTORY, which is the real case: the code directory
    # is a link and every script in it, draugr-job included, is somewhere else.
    rm -rf "$VIS_DIR/viajunction"
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -Command \
        "New-Item -ItemType Junction -Path '$VIS_WIN\\viajunction' -Target '$JOB_WIN' | Out-Null" \
        >/dev/null 2>&1
    [ -e "$VIS_DIR/viajunction/job.ps1" ] || skip "could not make a junction here"

    run vis_runner -JobScript "$VIS_WIN"'\viajunction\job.ps1'
    [ "$status" -eq 0 ]
    [[ "$output" == *"no more jobs"* ]]
    # It says which of the two things is wrong, because "not there" and
    # "somewhere else" need different answers from an operator.
    [[ "$output" == *"is a junction or a link"* ]]
    [[ "$output" == *"nothing was pruned"* ]]
    # And it did not run: prune's own lines are absent...
    [[ "$output" != *"pruned:"* ]]
    # ...and the oldest log, which a prune of this store would have reclaimed,
    # is still there.
    [ -f "$VIS_DIR/store/20260101T000001Z-0001/stdout.log" ]

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -Command \
        "Remove-Item -LiteralPath '$VIS_WIN\\viajunction' -Force -Recurse -EA SilentlyContinue" \
        >/dev/null 2>&1 || true
}

# install-visible.ps1 can be installed without install-exec.ps1, and then
# there is nothing to prune with. That is not a failure, and it is not silence
# either: a runner that says nothing would read as a runner that pruned.
@test "draugr-visible: no draugr-job means no pruning, and it says so" {
    vis_scripts
    run vis_runner -JobScript 'C:\draugr-does-not-exist\job.ps1'
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing was pruned"* ]]
    [[ "$output" != *"pruned:"* ]]
}

# status knows the cap from the job's own record, so it can say that a log is
# growing past it and when that will be dealt with.
@test "draugr-job: status says a log is over its cap and which end will go" {
    job_script
    job_rec 20260101T000001Z-0001 started started=2026-01-01T00:00:01Z pid=$$ cap=40
    job_log 20260101T000001Z-0001 'a line that is comfortably longer than forty bytes in total'

    run job_out status 20260101T000001Z-0001
    [[ "$output" == *"over the 40-byte cap; the beginning goes when the job ends"* ]]

    # A log under its cap says nothing about it.
    job_rec 20260101T000001Z-0002 started started=2026-01-01T00:00:01Z pid=$$ cap=40000
    job_log 20260101T000001Z-0002 'short'
    run job_out status 20260101T000001Z-0002
    [[ "$output" != *"cap"* ]]
}

# --- image cleanup: cleanup.ps1 ----------------------------------------------
#
# The script itself is NEVER run here. It empties C:\Windows\Temp, the user's
# temp directory and the recycle bin of the machine it runs on, and this suite
# runs on the developer's own desktop. Its measuring helpers are lifted out
# instead, which is the pattern the task and access-list tests already use.
cln_funcs() {
    CLN_DIR=$(dr_win_root)/draugr-test.${DR_TMP##*/}/cln
    mkdir -p "$CLN_DIR" || return 1
    CLN_WIN=$(ps_win_slash "$CLN_DIR")
    awk '/^function Get-Mb/              { inside = 1 }
         /^Write-Host .Image cleanup./   { exit }
         inside                          { print }' \
        "$DR_ROOT/lib/forge/guest/cleanup.ps1" > "$CLN_DIR/clnfuncs.ps1"
    [ -s "$CLN_DIR/clnfuncs.ps1" ] || return 1
    grep -q 'function Remove-Measured' "$CLN_DIR/clnfuncs.ps1" || return 1
    grep -q 'function Remove-JobStore' "$CLN_DIR/clnfuncs.ps1" || return 1
    cat > "$CLN_DIR/clncase.ps1" <<'PS'
param([string]$Funcs, [string]$Path, [string]$Case)
# The two values the script sets before these functions are used.
$WhatIfOnly = ($Case -eq 'whatif')
$total = 0.0
. $Funcs
# Remove-JobStore and not Remove-Measured: the link check is part of the
# decision, and a test that called the measuring helper directly would pass
# whether or not the decision was ever made.
$left = Remove-JobStore $Path
Write-Output ("left=$left")
Write-Output ("linked=$jobStoreLinked")
Write-Output ("still-there=" + (Test-Path $Path))
PS
    # Hold a file open with no sharing, so a removal of it fails the way a live
    # job's open log fails. FileShare.None and not a read lock: Windows allows
    # a delete only when the handle was opened with FILE_SHARE_DELETE.
    cat > "$CLN_DIR/holdfile.ps1" <<'PS'
param([string]$Path, [string]$Ready, [string]$Release)
$fs = [System.IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
Set-Content -Path $Ready -Value 'held' -Encoding ASCII
$deadline = [datetime]::UtcNow.AddSeconds(60)
while (-not (Test-Path $Release)) {
    if ([datetime]::UtcNow -gt $deadline) { break }
    Start-Sleep -Milliseconds 100
}
$fs.Close()
PS
}

cln_case() {
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$CLN_WIN/clncase.ps1" \
        -Funcs "$CLN_WIN/clnfuncs.ps1" -Path "$1" -Case "$2" 2>&1 | tr -d '\r'
}

# A store with one job in it, big enough that a size is printed rather than
# rounded away: Get-Mb reports one decimal place of a megabyte.
cln_store() {
    local store=$CLN_DIR/$1
    rm -rf "$store"
    mkdir -p "$store/20260101T000001Z-0001" || return 1
    printf '{"id":"20260101T000001Z-0001","state":"exited"}\n' \
        > "$store/20260101T000001Z-0001/status.json"
    head -c 400000 /dev/zero | tr '\0' 'x' > "$store/20260101T000001Z-0001/stdout.log"
    printf '%s' "$store"
}

# The whole of finding 3 in one line of the old script: Report ran before the
# removal, the removal dropped its errors, and nothing looked afterwards. So a
# log that could not be deleted was announced as reclaimed space, and
# dr-layer provision recorded the phase as ok.
@test "cleanup.ps1: what it says it freed is what went" {
    cln_funcs
    local store
    store=$(cln_store gone)
    run cln_case "$(ps_win_slash "$store")" real
    [ "$status" -eq 0 ]
    # 400 KB of log plus the record went, so the line cannot say nothing was
    # freed. Not a figure: -f formats with the current culture, and this
    # machine writes 0,4 where another writes 0.4.
    [[ "$output" == *"job store"* ]]
    [[ "$output" != *"freed 0 MB"* ]]
    [[ "$output" == *"left=0"* ]]
    [[ "$output" == *"still-there=False"* ]]
}

@test "cleanup.ps1: a locked log is not reported as freed, and is reported as left" {
    cln_funcs
    local store holder
    store=$(cln_store locked)
    local log=$store/20260101T000001Z-0001/stdout.log
    rm -f "$CLN_DIR/held" "$CLN_DIR/go"

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$CLN_WIN/holdfile.ps1" \
        -Path "$(ps_win_slash "$log")" -Ready "$CLN_WIN/held" -Release "$CLN_WIN/go" \
        >/dev/null 2>&1 &
    holder=$!
    ps_wait_for "$CLN_DIR/held"

    run cln_case "$(ps_win_slash "$store")" real
    [ "$status" -eq 0 ]
    # Nothing was freed, and the report says so rather than naming the size
    # the store had before a removal that did not happen.
    [[ "$output" == *"job store"*"freed 0 MB"* ]]
    # And the file that is still there is counted, which is what fails the run.
    [[ "$output" == *"left=1"* ]]
    [[ "$output" == *"still-there=True"* ]]
    [ -f "$log" ]

    : > "$CLN_DIR/go"
    wait "$holder" || true
}

# Finding 5. cleanup.ps1 was the one script that reached the job store with no
# reparse-point check, and it is the one that removes it.
#
# MEASURED (tmp/forge-review/probe-cleanup-junction.ps1): Remove-Item -Recurse
# -Force on a junction removes the LINK and leaves the target alone. So the
# removal appeared to work, Get-Mb reported the target's size as freed, the
# leftover count found nothing at a path that no longer existed, and the check
# added for finding 3 passed over a store still sitting on the disk with every
# build log in it. A base image made from that disk carries another machine's
# logs.
@test "cleanup.ps1: a job store that is a junction is refused, not followed" {
    cln_funcs
    local victim=$CLN_DIR/victim
    rm -rf "$victim" "$CLN_DIR/linkedstore"
    mkdir -p "$victim/20260101T000001Z-0001"
    printf '{"id":"20260101T000001Z-0001","state":"exited"}\n' \
        > "$victim/20260101T000001Z-0001/status.json"
    head -c 400000 /dev/zero | tr '\0' 'x' \
        > "$victim/20260101T000001Z-0001/stdout.log"

    # A junction, which needs no elevation to make, and is what an earlier
    # agent or a base image can leave behind.
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -Command \
        "New-Item -ItemType Junction -Path '$CLN_WIN\\linkedstore' -Target '$CLN_WIN\\victim' | Out-Null" \
        >/dev/null 2>&1
    [ -e "$CLN_DIR/linkedstore" ] || skip "could not make a junction here"

    run cln_case "$CLN_WIN"'\linkedstore' real
    [ "$status" -eq 0 ]
    # It says what the path is, and it does not claim to have freed the size
    # of whatever the link points at.
    [[ "$output" == *"IS A JUNCTION OR LINK"* ]]
    [[ "$output" == *"job store"*"freed 0 MB"* ]]
    # The flag the end of the script reads, which is what fails the run.
    [[ "$output" == *"linked=True"* ]]
    # Nothing was removed: not the link, and not one file behind it.
    [[ "$output" == *"still-there=True"* ]]
    [ -f "$victim/20260101T000001Z-0001/stdout.log" ]
    [ -f "$victim/20260101T000001Z-0001/status.json" ]

    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -Command \
        "Remove-Item -LiteralPath '$CLN_WIN\\linkedstore' -Force -Recurse -EA SilentlyContinue" \
        >/dev/null 2>&1 || true
}

# A real directory is still removed, and the flag stays false, or the check
# above would fail every image cleanup instead of the ones that deserve it.
@test "cleanup.ps1: a real job store is not reported as linked" {
    cln_funcs
    local store
    store=$(cln_store notlinked)
    run cln_case "$(ps_win_slash "$store")" real
    [ "$status" -eq 0 ]
    [[ "$output" == *"linked=False"* ]]
    [[ "$output" != *"IS A JUNCTION OR LINK"* ]]
    [[ "$output" == *"still-there=False"* ]]
}

@test "cleanup.ps1: -WhatIfOnly estimates and deletes nothing" {
    cln_funcs
    local store
    store=$(cln_store whatif)
    run cln_case "$(ps_win_slash "$store")" whatif
    [ "$status" -eq 0 ]
    [[ "$output" == *"would free"* ]]
    [[ "$output" == *"left=0"* ]]
    # The point of the mode: the store is still there.
    [[ "$output" == *"still-there=True"* ]]
    [ -f "$store/20260101T000001Z-0001/stdout.log" ]
}

# --- the guest half of the deep probe ----------------------------------------
#
# dr-forge doctor reads three facts about a guest from this script: which agent
# command launchers exist, which of them that session's PATH reaches, and
# whether anybody is signed in at the console. Only a Forge VM runs it in
# production, so this is where its answers get checked.

# Run the script probe.ps1 sends, with its three C:\ProgramData directories
# pointed at a fixture. Those directories belong to a guest and must not be
# created on a development host.
# The second argument, when given, is a directory put on the PATH the
# script reads. Exporting PATH in WSL does not reach the PATH a Windows
# process sees, so the wrapper sets $env:PATH, which is the variable
# Get-Command answers from.
probe_guest_script() {
    local root=$1 onpath=${2:-} win winpath=''
    win=$(ps_win_slash "$root") || return 1
    if [ -n "$onpath" ]; then winpath=$(ps_win_slash "$onpath") || return 1; fi
    # The here-string's contents, without its two delimiter lines.
    sed -n "/guestPs = @'/,/^'@/p" "$DR_ROOT/lib/forge/probe.ps1" \
        | sed '1d;$d' > "$root/guest.raw" || return 1
    [ -s "$root/guest.raw" ] || return 1

    # A file, and not -Command: a backslash in a double-quoted argument can
    # be lost when WSL starts a Windows program, and every path rewritten
    # here is a backslash path.
    cat > "$root/run.ps1" <<'PSEOF'
param([string]$Root, [string]$PathDir = '')
if ($PathDir) { $env:PATH = $PathDir + ';' + $env:PATH }
$raw = [IO.File]::ReadAllText((Join-Path $Root 'guest.raw'))
foreach ($n in 'shot', 'exec', 'visible') {
    $raw = $raw.Replace(('C:\ProgramData\draugr-' + $n + '\'), (Join-Path $Root 'fake') + '\')
}
# A dead port for the proxy. This test is about the command and session
# answers, and a reachable proxy would send a real request off the machine.
$raw = $raw.Replace('http://127.0.0.1:3128', 'http://127.0.0.1:1')
$script = Join-Path $Root 'guest.ps1'
[IO.File]::WriteAllText($script, $raw)
& $script
PSEOF
    "$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$win/run.ps1" \
        -Root "$win" -PathDir "$winpath" 2>&1 | tr -d '\r'
}

@test "probe.ps1: the guest script reports the launchers that exist, and none when there are none" {
    local root out
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/probe
    mkdir -p "$root/fake" || return 1

    out=$(probe_guest_script "$root") || { printf '%s\n' "$out"; return 1; }
    # The order is the table's. dr-forge reads this list as the expected
    # set, so a scrambled one would change what doctor reports as missing.
    [[ "$out" == *'DRAUGR_CMDS_WANT=draugr-shot,draugr-exec,draugr-job,draugr-visible'* ]]
    # none, and not an empty value: an empty probe field cannot be told
    # from a field the guest never answered, and dr-forge has to tell
    # "nothing installed" from "no answer".
    [[ "$out" == *'DRAUGR_CMDS=none'* ]]
    [[ "$out" == *'DRAUGR_CMDS_PATH=none'* ]]

    : > "$root/fake/draugr-exec.cmd"
    : > "$root/fake/draugr-job.cmd"
    out=$(probe_guest_script "$root") || { printf '%s\n' "$out"; return 1; }
    [[ "$out" == *'DRAUGR_CMDS=draugr-exec,draugr-job'* ]]
    # The FILE is there and the PATH is not. install-exec.ps1 writes the
    # MACHINE path, which does not reach an ssh session until sshd
    # restarts, so a PATH test on its own would call this install broken.
    [[ "$out" == *'DRAUGR_CMDS_PATH=none'* ]]
}

@test "probe.ps1: the guest script answers the PATH question from the PATH" {
    local root out
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/probe
    mkdir -p "$root/fake" || return 1
    : > "$root/fake/draugr-exec.cmd"
    out=$(probe_guest_script "$root" "$root/fake") ||
        { printf '%s\n' "$out"; return 1; }
    [[ "$out" == *'DRAUGR_CMDS=draugr-exec'* ]]
    [[ "$out" == *'DRAUGR_CMDS_PATH=draugr-exec'* ]]
}

@test "probe.ps1: the guest script reports the console session as a number" {
    local root out
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/probe
    mkdir -p "$root/fake" || return 1
    out=$(probe_guest_script "$root") || { printf '%s\n' "$out"; return 1; }
    # A number either way: 0 when nobody is signed in, the session id when
    # somebody is. dr-forge reads 0 as "no window to put a job in".
    [[ "$out" =~ DRAUGR_SESSION=[0-9]+ ]]
}

# --- every Forge PowerShell file parses -------------------------------------
#
# The gap this closes. The guest installers are never executed by the test
# suite, and for a good reason: install-shot.ps1 and install-exec.ps1 write the
# MACHINE PATH, so running one on a development host would change that machine.
# The tests therefore read their text. A syntax error in an installer's own
# code would pass every one of those checks and surface only in a guest, in the
# middle of `dr-forge init`.
#
# Parsing is the cheap half of running. The PowerShell parser reads a file and
# reports its errors without executing a single statement.
#
# The test parses a deliberately broken string as well, so the detector is seen
# to fail on every run rather than trusted. That also guards the one way this
# test could pass while doing nothing: $DR_TMP is a /tmp path that Windows
# cannot see, and `powershell -File <missing>` exits 0. The script therefore
# goes in the Windows-visible fixture root, and DETECTOR OK has to come back.
@test "lib/forge: every PowerShell file parses" {
    local root win_root win_script out status=0
    win_root=$(ps_win_slash "$DR_ROOT")
    root=$(dr_win_root)/draugr-test.${DR_TMP##*/}/parse
    mkdir -p "$root"
    win_script=$(ps_win_slash "$root")/parse.ps1

    # Written to a file rather than passed with -Command: a long snippet full
    # of $ and quotes loses characters on the way from WSL into a Windows
    # program.
    cat > "$root/parse.ps1" <<PS
\$files = @(Get-ChildItem '$win_root/lib/forge/*.ps1', '$win_root/lib/forge/guest/*.ps1')
\$bad = @()
foreach (\$f in \$files) {
    \$errs = \$null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
        \$f.FullName, [ref]\$null, [ref]\$errs)
    if (\$errs -and \$errs.Count) {
        \$bad += \$f.Name
        Write-Output ("PARSE ERROR  " + \$f.Name + "  " + \$errs[0].Message)
    }
}
Write-Output ("checked=" + \$files.Count)

# The detector, shown to fail. If this stops reporting an error, every result
# above is meaningless.
\$errs = \$null
[void][System.Management.Automation.Language.Parser]::ParseInput(
    'function {{{ not powershell', [ref]\$null, [ref]\$errs)
if (\$errs -and \$errs.Count) { Write-Output 'DETECTOR OK' } else { Write-Output 'DETECTOR BROKEN' }

if (\$bad.Count) { exit 1 }
exit 0
PS
    out=$("$DR_REAL_PS" -NoProfile -ExecutionPolicy Bypass -File "$win_script" 2>&1) || status=$?
    printf '%s\n' "$out" | tr -d '\r'
    [ "$status" -eq 0 ]
    [[ "$out" == *'DETECTOR OK'* ]]
    [[ "$out" != *'PARSE ERROR'* ]]
    # A count, so a glob that matched nothing cannot pass as success.
    [[ "$out" =~ checked=([0-9]+) ]]
    [ "${BASH_REMATCH[1]}" -ge 15 ]
}
