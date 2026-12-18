#!/usr/bin/env bats
# Tests for dr-layer, the shell command that manages Forge disks.
# See docs/FORGE.md, "The layer mechanism as a command".
#
# Check the flags, PowerShell arguments, and exit codes through mocks.
# Editing live vms.cfg and manipulating VHDs requires Windows.
# dr-layer can run without DRAUGR_FORGE because it can create the VM
# that the user later names there.

load helper

setup() {
    dr_test_setup
    export WSL_DISTRO_NAME=Test
    # Leave the Forge VM unset unless an individual test needs it.
    unset DRAUGR_FORGE || :
    cd "$DR_TMP" || return 1
}

teardown() { dr_test_teardown; }

# Return the arguments logged by the PowerShell mock.
sent() { grep '^powershell ' "$DR_MOCK_LOG" | tail -1; }

# --- Run without a configured VM -------------------------------------------

@test "dr-layer: works without a configured Forge VM" {
    run dr-layer list
    [ "$status" -eq 0 ]
    [[ "$output" != *"no forge is configured"* ]]
}

@test "dr-layer: list is the default action" {
    run dr-layer
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-Mode list"* ]]
}

# --- the verbs -----------------------------------------------------------------------------

@test "dr-layer: the name is passed as -Name and the verb as -Mode" {
    run dr-layer freeze layer-1
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-Mode freeze"* ]]
    [[ "$(sent)" == *"-Name layer-1"* ]]
}

@test "dr-layer: lists supported actions when an action is unknown" {
    run dr-layer frobnicate
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown action: frobnicate"* ]]
    [[ "$output" == *"list, adopt, new, freeze, thaw, drop"* ]]
}

# The examples in help must reach the dispatcher. Include provision,
# which an earlier version listed before it could run.
@test "dr-layer: dispatches the documented actions, including provision" {
    local v
    for v in list adopt new freeze thaw drop set provision; do
        run dr-layer "$v" x --parent y
        [[ "$output" != *"unknown action"* ]]
    done
}

# Read the verbs from help so a newly documented verb gets tested
# without adding another copy of the list.
@test "dr-layer: every verb the help names is dispatched" {
    local v verbs
    verbs=$(sed -n 's/^#   dr-layer \([a-z][a-z-]*\).*/\1/p' "$DR_ROOT/bin/dr-layer" | sort -u)
    [ -n "$verbs" ]
    # Make sure that the help parser found the whole list.
    [ "$(printf '%s\n' "$verbs" | wc -l)" -ge 7 ]
    for v in $verbs; do
        run dr-layer "$v" x --parent y
        [[ "$output" != *"unknown action"* ]] || { echo "not dispatched: $v"; return 1; }
    done
}

@test "dr-layer: every verb but list needs a name" {
    local v
    for v in adopt new freeze thaw drop; do
        run dr-layer "$v"
        [ "$status" -eq 1 ]
        [[ "$output" == *"needs the name of a layer"* ]] || [[ "$output" == *"--parent"* ]]
    done
}

@test "dr-layer: rejects two layer names" {
    run dr-layer freeze layer-1 layer-2
    [ "$status" -eq 1 ]
    [[ "$output" == *"one layer name"* ]]
}

# --- Require a parent for new -----------------------------------------------

# Report a missing parent before the request reaches PowerShell.
# If the daemon is active, PowerShell would stop for that first.
@test "dr-layer new: checks for --parent before calling PowerShell" {
    run dr-layer new layer-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs --parent"* ]]
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -q 'layer.ps1' "$DR_MOCK_LOG"
}

@test "dr-layer new: parent and size become -Parent and -DiskGb" {
    run dr-layer new layer-3 --parent layer-2 --disk-gb 768
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-Parent layer-2"* ]]
    [[ "$(sent)" == *"-DiskGb 768"* ]]
}

# Invalid capacity must stop the command. Zero means inherit the parent's size.
@test "dr-layer new: rejects a size that is not a number" {
    run dr-layer new layer-3 --parent layer-2 --disk-gb big
    [ "$status" -eq 1 ]
    [[ "$output" == *"number of gigabytes"* ]]
}

# --- the sizing of a layer ---------------------------------------------------
#
# Children inherit RamMB and CpuCores. Before new and set accepted
# sizing flags, the 8192 MB build default could follow every child
# even when a working Forge needed about 48 GB.

@test "dr-layer new: --ram and --cores reach layer.ps1" {
    run dr-layer new layer-3 --parent layer-2 --ram 49152 --cores 16
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"layer.ps1"* ]]
    [[ "$(sent)" == *"-Ram 49152"* ]]
    [[ "$(sent)" == *"-Cores 16"* ]]
}

@test "dr-layer set: the verb and its numbers reach layer.ps1" {
    run dr-layer set layer-2 --ram 49152 --cores 16
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-Mode set"* ]]
    [[ "$(sent)" == *"-Name layer-2"* ]]
    [[ "$(sent)" == *"-Ram 49152"* ]]
    [[ "$(sent)" == *"-Cores 16"* ]]
}

# Stop before calling PowerShell if the user gives set no new value.
@test "dr-layer set: requires a RAM or core value before calling PowerShell" {
    run dr-layer set layer-2
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs --ram, --cores, or both"* ]]
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -q 'layer.ps1' "$DR_MOCK_LOG"
}

# PowerShell declares -Ram for all modes. Refuse it in the shell
# if the selected action cannot apply it.
@test "dr-layer: rejects --ram on actions that cannot apply it" {
    run dr-layer freeze layer-1 --ram 4096
    [ "$status" -eq 1 ]
    [[ "$output" == *"--ram is an option of dr-layer provision or new or set"* ]]
    run dr-layer thaw layer-1 --cores 4
    [ "$status" -eq 1 ]
    [[ "$output" == *"--cores is an option of"* ]]
}

# Report invalid numbers before PowerShell tries to bind them as integers.
@test "dr-layer: rejects non-numeric RAM and core counts" {
    run dr-layer set layer-2 --ram lots
    [ "$status" -eq 1 ]
    [[ "$output" == *"--ram takes a number of megabytes"* ]]
    run dr-layer new layer-3 --parent layer-2 --cores many
    [ "$status" -eq 1 ]
    [[ "$output" == *"--cores takes a number of cores"* ]]
}

# AppSandbox 0.1.8 and 0.1.14 accept ASB_GPU_NONE (0) and
# ASB_GPU_DEFAULT (1). Its API reports "gpuMode must be 0 (None)
# or 1 (Default GPU)." for another value. Older help mentioned 2.
@test "dr-layer: accepts GPU modes 0 and 1" {
    run dr-layer provision base --gpu-mode 2 --skip-gateway
    [ "$status" -eq 1 ]
    [[ "$output" == *"0 (None) or 1 (Default GPU)"* ]]
    [[ "$(sent)" != *"provision.ps1"* ]]

    # Make sure that 0 and 1 still reach PowerShell.
    run dr-layer provision base --gpu-mode 0 --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-GpuMode 0"* ]]
}

# Check the help and the script comment for the old third mode.
@test "dr-layer: omits GPU mode 2 from the help and script" {
    ! grep -q 'gpu-mode needs 0, 1, or 2' "$DR_ROOT/bin/dr-layer" || return 1
    ! grep -q '2 try all' "$DR_ROOT/lib/forge/provision.ps1" || return 1
}

@test "dr-layer: a non-numeric ssh port is refused" {
    run dr-layer thaw layer-1 --ssh-port http
    [ "$status" -eq 1 ]
    [[ "$output" == *"port number"* ]]
}

# --- the flags, each belonging to one verb -------------------------------------------------

# Refuse a flag when the selected action cannot apply it.
# For example, --force does not belong to drop.
@test "dr-layer: rejects flags for the wrong action" {
    run dr-layer drop layer-1 --force
    [ "$status" -eq 1 ]
    [[ "$output" == *"--force is an option of dr-layer thaw"* ]]

    run dr-layer freeze layer-1 --no-register
    [ "$status" -eq 1 ]
    [[ "$output" == *"--no-register is an option of dr-layer thaw"* ]]

    run dr-layer adopt layer-0 --parent layer-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"--parent is an option of dr-layer new"* ]]

    run dr-layer list --dry-run
    [ "$status" -eq 1 ]
    [[ "$output" == *"--dry-run is an option"* ]]
}

@test "dr-layer: each flag becomes its PowerShell switch" {
    run dr-layer freeze layer-1 --unregister
    [[ "$(sent)" == *"-Unregister"* ]]
    run dr-layer thaw layer-1 --no-register --force
    [[ "$(sent)" == *"-NoRegister"* ]]
    [[ "$(sent)" == *"-Force"* ]]
    run dr-layer new layer-2 --parent layer-1 --keep-registered
    [[ "$(sent)" == *"-KeepRegistered"* ]]
    run dr-layer adopt layer-0 --keep-vm-folder
    [[ "$(sent)" == *"-KeepVmFolder"* ]]
    run dr-layer drop layer-3 --dry-run
    [[ "$(sent)" == *"-WhatIfOnly"* ]]
}

# --- where layers live ---------------------------------------------------------------------

# Leave -Root absent if the user chose no store. Passing C:\ForgeLayers
# would make the script and its elevated child report a configured path.
@test "dr-layer: with no root configured, -Root is not passed" {
    run dr-layer list
    [ "$status" -eq 0 ]
    [[ "$(sent)" != *"-Root"* ]]
}

@test "dr-layer: DRAUGR_FORGE_LAYERS becomes -Root" {
    DRAUGR_FORGE_LAYERS='D:\ForgeLayers' run dr-layer list
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-Root D:\ForgeLayers'* ]]
}

@test "dr-layer: --root wins over the key" {
    DRAUGR_FORGE_LAYERS='D:\ForgeLayers' run dr-layer list --root 'E:\Other'
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-Root E:\Other'* ]]
    [[ "$(sent)" != *'D:\ForgeLayers'* ]]
}

@test "dr-layer: --root with no path is refused" {
    run dr-layer list --root
    [ "$status" -eq 1 ]
    [[ "$output" == *"--root needs a path"* ]]
}

# --- the codes layer.ps1 documents ---------------------------------------------------------

# Preserve the reason for the stop. Code 3 means the daemon is
# running. Code 20 means a layer check stopped the command.
@test "dr-layer: reports a running daemon and returns status 3" {
    DR_MOCK_LAYER_RC=3 run dr-layer freeze layer-1
    [ "$status" -eq 3 ]
    [[ "$output" == *"AppSandbox is running"* ]]
}

@test "dr-layer: reports a layer refusal and returns status 20" {
    DR_MOCK_LAYER_RC=20 run dr-layer drop layer-1
    [ "$status" -eq 20 ]
    [[ "$output" == *"The layer check stopped the command"* ]]
    [[ "$output" == *"Nothing changed"* ]]
}

@test "dr-layer: returns status 21 when the layer is missing" {
    DR_MOCK_LAYER_RC=21 run dr-layer freeze nosuchlayer
    [ "$status" -eq 21 ]
    [[ "$output" == *"does not exist"* ]]
}

@test "dr-layer: a declined UAC prompt is relayed as 24" {
    DR_MOCK_LAYER_RC=24 run dr-layer new layer-2 --parent layer-1
    [ "$status" -eq 24 ]
    [[ "$output" == *"did not get administrator rights"* ]]
}

# Keep the detailed PowerShell message even when it returns an error.
@test "dr-layer: shows the PowerShell output when the action stops" {
    DR_MOCK_LAYER_RC=20 run dr-layer drop layer-1
    [[ "$output" == *"mock layer.ps1: drop"* ]]
}

# --- the help, the only documentation at the terminal ------------------------------------

@test "dr-layer --help: names the verbs and the elevation trap" {
    run dr-layer --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"dr-layer new"* ]]
    [[ "$output" == *"Run this command from a shell without administrator rights"* ]]
}

# --- provision, with the vocabulary of a different verb -----------------------------------

# Check which script the command reaches. Exit 0 alone could miss
# a dispatch to the wrong script.
@test "dr-layer provision: runs provision.ps1" {
    run dr-layer provision base --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"provision.ps1"* ]]
    [[ "$(sent)" != *"layer.ps1"* ]]
    [[ "$(sent)" == *"-Vm base"* ]]
}

# provision.ps1 does not declare -Mode. That argument applies to
# layer.ps1.
@test "dr-layer provision: sends no -Mode" {
    run dr-layer provision base --skip-gateway
    [[ "$(sent)" != *"-Mode"* ]]
}

@test "dr-layer provision: the ISO becomes a Windows path" {
    run dr-layer provision base --iso /mnt/d/iso/Win11.iso --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-IsoPath D:\iso\Win11.iso'* ]]
}

@test "dr-layer provision: passes each sizing flag to PowerShell" {
    run dr-layer provision base --ram 16384 --cores 12 --disk-gb 768 --gpu-mode 1 --skip-gateway
    [[ "$(sent)" == *"-Ram 16384"* ]]
    [[ "$(sent)" == *"-Cores 12"* ]]
    [[ "$(sent)" == *"-DiskGb 768"* ]]
    [[ "$(sent)" == *"-GpuMode 1"* ]]
}

@test "dr-layer provision: --verify-only, --harden-sshd and -y map to their switches" {
    run dr-layer provision base --verify-only
    [[ "$(sent)" == *"-VerifyOnly"* ]]
    run dr-layer provision base --harden-sshd -y --skip-gateway
    [[ "$(sent)" == *"-HardenSshd"* ]]
    [[ "$(sent)" == *"-Yes"* ]]
}

# An empty --timezone keeps the guest's current time zone. Forward
# the empty value so the script can distinguish it from an absent flag.
@test "dr-layer provision: an empty --timezone is still forwarded" {
    run dr-layer provision base --timezone '' --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-TimeZone"* ]]
}

# Check all sixteen flags. A missing mapping lets the phase run
# even when the user asked to skip it.
@test "dr-layer provision: passes each skip flag to its PowerShell switch" {
    run dr-layer provision base --skip-guest-base --skip-online --skip-tunnel-key \
        --skip-gateway --skip-tunnel --skip-msys2 --skip-tools --skip-automation \
        --skip-shot --skip-exec --skip-visible --skip-screen --skip-vault --skip-vscode \
        --skip-cleanup --skip-manifest
    [ "$status" -eq 0 ]
    local sentline
    sentline=$(sent)
    [[ "$sentline" == *"-SkipGuestBase"* ]]
    [[ "$sentline" == *"-SkipOnline"* ]]
    [[ "$sentline" == *"-SkipTunnelKey"* ]]
    [[ "$sentline" == *"-SkipGateway"* ]]
    [[ "$sentline" == *"-SkipTunnel"* ]]
    [[ "$sentline" == *"-SkipMsys2"* ]]
    [[ "$sentline" == *"-SkipTools"* ]]
    [[ "$sentline" == *"-SkipAutomation"* ]]
    [[ "$sentline" == *"-SkipShot"* ]]
    [[ "$sentline" == *"-SkipExec"* ]]
    [[ "$sentline" == *"-SkipVisible"* ]]
    [[ "$sentline" == *"-SkipScreen"* ]]
    [[ "$sentline" == *"-SkipVault"* ]]
    [[ "$sentline" == *"-SkipVsCode"* ]]
    [[ "$sentline" == *"-SkipCleanup"* ]]
    [[ "$sentline" == *"-SkipManifest"* ]]
}

# --- Select provision phases with --only ----------------------------------
# Derive skipped phases from the known phase list. Otherwise a new
# phase can run on a finished layer that asked for only two phases.
# See docs/FORGE.md, "Naming the phases you want".

@test "dr-layer provision --only: runs only the named phases" {
    run dr-layer provision base --only cleanup,manifest
    [ "$status" -eq 0 ]
    local sentline sw
    sentline=$(sent)
    # Both requested phases must run.
    [[ "$sentline" != *"-SkipCleanup"* ]]
    [[ "$sentline" != *"-SkipManifest"* ]]
    # Match the entire switch so -SkipTunnelKey cannot count as -SkipTunnel.
    for sw in -SkipGuestBase -SkipOnline -SkipTunnelKey -SkipGateway -SkipTunnel -SkipMsys2               -SkipTools -SkipAutomation -SkipShot -SkipExec -SkipScreen -SkipVault -SkipVsCode; do
        printf '%s' "$sentline" | grep -qw -- "$sw" || { echo "not skipped: $sw"; return 1; }
    done
}

# Count the supported phases from the command's own diagnostic.
# If a new phase appears, --only must skip it unless the user names it.
@test "dr-layer provision --only: derives the skipped phases from the supported list" {
    run dr-layer provision base --only nope
    [ "$status" -ne 0 ]
    [[ "$output" == *"One of: "* ]]
    local list total sentline skipped
    list=${output##*One of: }
    total=$(printf '%s' "$list" | wc -w)
    [ "$total" -gt 2 ]
    run dr-layer provision base --only cleanup,manifest
    [ "$status" -eq 0 ]
    sentline=$(sent)
    skipped=$(printf '%s' "$sentline" | grep -o -- '-Skip[A-Za-z]*' | wc -l)
    [ "$skipped" -eq "$((total - 2))" ] || {
        echo "phases=$total skipped=$skipped (expected $((total - 2)))"; return 1; }
}

# Give each phase one switch for the decision to run it.
@test "dr-layer provision --only: cannot combine with --skip- flags" {
    run dr-layer provision base --only cleanup --skip-vault
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot give --only and --skip- together"* ]]
    [[ "$(sent)" != *"provision.ps1"* ]]
}

@test "dr-layer provision --only: lists supported phases after an unknown name" {
    run dr-layer provision base --only cleanup,nonsense
    [ "$status" -ne 0 ]
    [[ "$output" == *"--only nonsense is not a phase"* ]]
    [[ "$output" == *"cleanup"* ]]
    # --netfx needs a payload path. --only cannot request .NET 3.5 by name.
    run dr-layer provision base --only cleanup,netfx
    [ "$status" -ne 0 ]
    [[ "$output" == *"off until you ask for it"* ]]
    # An empty phase name is invalid.
    run dr-layer provision base --only 'cleanup,,manifest'
    [ "$status" -ne 0 ]
    [[ "$output" == *"empty name"* ]]
}

@test "dr-layer provision --only: belongs to provision alone" {
    run dr-layer new child --parent base --only cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"--only is an option of dr-layer provision"* ]]
}

# Make sure that an accepted phase produces its PowerShell flag.
@test "dr-layer provision: accepts a component skip flag" {
    run dr-layer provision base --skip-msys2 --skip-screen --skip-vault
    [ "$status" -eq 0 ]
    [[ "$output" != *"stage 2b"* ]]
}

# The phase array spans three lines. The error must list its names
# on one line even if membership checking works either way.
@test "dr-layer provision: rejects an unknown skip flag and lists the phases" {
    run dr-layer provision base --skip-nonsense
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a phase"* ]]
    [[ "$output" == *"guest-base"* ]]
    [[ "$output" == *"vscode"* ]]
    # Check that the names appear on one line.
    [[ "$output" == *"tunnel msys2 tools automation shot exec visible screen vault vscode cleanup"* ]]
}

# Verify the mapping for every supported phase.
#
# The list of phases is taken from the command's own refusal message, which
# prints _DR_LAYER_PHASES. This test used to carry a copy of that list, and a
# copy only covers the phases somebody remembered to add to it: when the exec
# phase arrived, this test stayed green while its mapping went unverified.
@test "dr-layer provision: every phase the list accepts also maps to a switch" {
    local phase phases count switches
    run dr-layer provision base --skip-nonsense
    [ "$status" -eq 1 ]
    phases=${output##*One of: }
    # Guard the derivation. If the message is reworded, this loop must fail
    # rather than quietly run zero iterations.
    count=$(printf '%s\n' $phases | grep -c .)
    [ "$count" -ge 15 ] || {
        printf 'read %s phases from the refusal, expected 15 or more: %s\n' \
            "$count" "$phases" >&2
        return 1
    }
    for phase in $phases; do
        run dr-layer provision base "--skip-$phase"
        [ "$status" -eq 0 ] || {
            printf 'phase %s was refused:\n%s\n' "$phase" "$output" >&2
            return 1
        }
        # Exactly one switch. Counting them means a phase with no mapping of
        # its own cannot pass on the strength of another phase's switch.
        # grep -c counts LINES, and the command line is one line, so the
        # matches have to be put on separate lines and counted with wc.
        switches=$(printf '%s\n' "$(sent)" | grep -o -- '-Skip[A-Za-z0-9]*' \
                   | grep -c .)
        [ "$switches" -eq 1 ] || {
            printf 'phase %s sent %s -Skip switches: %s\n' \
                "$phase" "$switches" "$(sent)" >&2
            return 1
        }
    done
}

# --- Viewer installer flags -------------------------------------------------

@test "dr-layer provision: --vnc-msi becomes a Windows path" {
    run dr-layer provision base --vnc-msi /mnt/d/vnc/mine.msi --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-VncMsi D:\vnc\mine.msi'* ]]
}

@test "dr-layer provision: --vnc-msi needs a path" {
    run dr-layer provision base --vnc-msi
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs the path to an MSI"* ]]
}

# Installing the host viewer can prompt for UAC. Keep it optional
# so unattended provisioning can finish.
@test "dr-layer provision: installs the host viewer only by request" {
    run dr-layer provision base --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" != *"-InstallViewer"* ]]
    run dr-layer provision base --install-viewer --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-InstallViewer"* ]]
}

@test "dr-layer: rejects installer flags on layer actions" {
    run dr-layer freeze layer-1 --vnc-msi /x.msi
    [ "$status" -eq 1 ]
    [[ "$output" == *"--vnc-msi is an option of dr-layer provision"* ]]
    run dr-layer drop layer-1 --install-viewer
    [ "$status" -eq 1 ]
    [[ "$output" == *"--install-viewer is an option of dr-layer provision"* ]]
}

@test "dr-layer provision: rejects a layer flag" {
    run dr-layer provision base --parent layer-0
    [ "$status" -eq 1 ]
    [[ "$output" == *"--parent is an option of dr-layer new"* ]]
}

@test "dr-layer: a provision flag is refused on the layer verbs" {
    run dr-layer freeze layer-1 --iso /x.iso
    [ "$status" -eq 1 ]
    [[ "$output" == *"--iso is an option of dr-layer provision"* ]]
}

@test "dr-layer provision: names the missing VM argument" {
    run dr-layer provision
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs the name of a layer"* ]]
}

@test "dr-layer provision: returns the exit code from PowerShell" {
    DR_MOCK_PROVISION_RC=4 run dr-layer provision base --skip-gateway
    [ "$status" -eq 4 ]
}

# --- Check paths in the adopted scripts --------------------------------------
#
# The shell can pass the right arguments while PowerShell still
# points to a file under C:\Code. That worked only on the machine
# where the script came from.

@test "stage 2b: includes the guest and host scripts used by provisioning" {
    local f
    for f in lib/forge/screen-access.ps1 lib/forge/vault-access.ps1 \
             lib/forge/guest/install-msys2.ps1 lib/forge/guest/install-base-tools.ps1 \
             lib/forge/guest/install-automation.ps1 lib/forge/guest/install-screen-server.ps1 \
             lib/forge/guest/install-vscode.ps1 lib/forge/guest/mount-vault.ps1; do
        [ -f "$DR_ROOT/$f" ] || { printf 'missing: %s\n' "$f" >&2; return 1; }
    done
}

# The scripts must use paths that exist in this checkout. Reject old
# references to draugr-gateway\, windows\, ..\guest and C:\Code.
# Comments may cite the original project. Messages should direct the
# user to files and commands in Draugr.
@test "stage 2b: no file points at the gateway checkout or a one-machine path" {
    local f hits
    for f in "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/guest/*.ps1; do
        hits=$(grep -n 'draugr-gateway[/\]\|windows\\\|\.\.\\guest\|C:\\Code' "$f" || :)
        [ -z "$hits" ] || { printf 'PATH in %s:\n%s\n' "$f" "$hits" >&2; return 1; }
    done
}

@test "stage 2b: keeps references to the original gateway checkout in comments" {
    local f hits
    for f in "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/guest/*.ps1; do
        # Strip comments from the single-file grep output. It has a
        # line number and content, without a file-name field.
        hits=$(grep -n 'draugr-gateway' "$f" | grep -v '^[0-9]*: *#' || :)
        [ -z "$hits" ] || { printf 'user-visible in %s:\n%s\n' "$f" "$hits" >&2; return 1; }
    done
}

# The install- prefix belongs to scripts under lib/forge/guest/.
# Keep the host-side scripts named for where they run.
@test "stage 2b: uses the install- prefix for guest scripts" {
    [ ! -f "$DR_ROOT/lib/forge/install-screen-access.ps1" ]
    [ ! -f "$DR_ROOT/lib/forge/install-vault-access.ps1" ]
    local f
    for f in "$DR_ROOT"/lib/forge/*.ps1; do
        case "$(basename "$f")" in
            install-*) printf 'host-side script with a guest-side name: %s\n' "$f" >&2
                       return 1 ;;
        esac
    done
    # State where each script runs in its opening lines.
    grep -Fq 'Run this on the Windows host.' "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q 'Run on the Windows host' "$DR_ROOT/lib/forge/vault-access.ps1"
}

# A .ps1 example meant to run on stock Windows needs the
# execution-policy argument.
@test "stage 2b: includes the execution-policy flag in .ps1 examples" {
    local f bad
    for f in "$DR_ROOT"/lib/forge/screen-access.ps1 "$DR_ROOT"/lib/forge/vault-access.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-msys2.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-base-tools.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-automation.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-vscode.ps1 \
             "$DR_ROOT"/lib/forge/guest/mount-vault.ps1; do
        # Find examples that invoke a script by path and omit -ExecutionPolicy Bypass.
        bad=$(grep -n '^#.*[^y] \.\\.*\.ps1' "$f" | grep -v 'ExecutionPolicy Bypass' || :)
        [ -z "$bad" ] || { printf '%s:\n%s\n' "$f" "$bad" >&2; return 1; }
    done
}

# --- provision reaches all seven ----------------------------------------------------------

@test "stage 2b: provision copies and runs each component script" {
    local f
    for f in msys2 base-tools automation shot vscode; do
        grep -q "guest.install-$f.ps1" "$DR_ROOT/lib/forge/provision.ps1" ||
            { printf 'provision.ps1 never copies install-%s\n' "$f" >&2; return 1; }
        grep -q "Invoke-GuestScript 'install-$f.ps1'" "$DR_ROOT/lib/forge/provision.ps1" ||
            { printf 'provision.ps1 never runs install-%s\n' "$f" >&2; return 1; }
    done
    # Run screen-access and vault-access on the host.
    grep -q "Join-Path \$PSScriptRoot 'screen-access.ps1'" "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Join-Path \$PSScriptRoot 'vault-access.ps1'" "$DR_ROOT/lib/forge/provision.ps1"
    # Those host scripts copy the screen installer and vault mapper.
    grep -q "guest.install-screen-server.ps1" "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q "guest.mount-vault.ps1" "$DR_ROOT/lib/forge/vault-access.ps1"
}

@test "stage 2b: every phase name provision reports is one dr-layer can skip" {
    local phase
    # Read phase names from the calls that build the summary.
    while read -r phase; do
        case "$phase" in
            # These summary rows are outside the skip list.
            # --iso controls creation. Egress checks the gateway.
            # The host SSH key phase creates keys. --netfx needs its payload.
            create|egress|'ssh keys'|netfx3) continue ;;
        esac
        # Map the two summary names that differ from their flag names.
        case "$phase" in
            'guest base') phase=guest-base ;;
            'windows online') phase=online ;;
            'tunnel key') phase=tunnel-key ;;
            'base tools') phase=tools ;;
        esac
        run dr-layer provision base "--skip-$phase"
        [ "$status" -eq 0 ] || {
            printf 'provision reports phase %s, which dr-layer refuses:\n%s\n' \
                "$phase" "$output" >&2
            return 1
        }
    done < <(grep -o "^ *Phase '[a-z0-9 ]*'" "$DR_ROOT/lib/forge/provision.ps1" |
             sed "s/.*Phase '//; s/'$//" | sort -u)
}

# --- Defaults and files for the component phases ----------------------------

# Require the opt-in at both ends. provision passes -SkipHostViewer
# by default, and screen-access respects it.
@test "stage 2b: the host viewer is off unless -InstallViewer" {
    grep -q 'if (-not \$InstallViewer) { \$a.SkipHostViewer = \$true }' \
        "$DR_ROOT/lib/forge/provision.ps1"
    grep -q '\[switch\]\$SkipHostViewer' "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q 'if (-not \$SkipHostViewer)' "$DR_ROOT/lib/forge/screen-access.ps1"
}

# The vault phase can reboot the guest. Check the port and the
# password before it runs. The port can exist without a working share.
@test "stage 2b: the vault phase checks for a port and a share password" {
    # lib/forge/ports.conf is the one definition, so the phase names the
    # port instead of spelling it.
    grep -q -- '-LocalPort $DrForgeVaultPort' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Phase 'vault' 'no vault served'" "$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'draugr_vault_smb.pass' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Phase 'vault' 'no share password'" "$DR_ROOT/lib/forge/provision.ps1"
}

# A published port listens even if Samba serves no vault. Only publish
# the vault port when the gateway has a vault to serve.
#
# The number comes from lib/forge/ports.conf, which is the one definition.
# The template is read before rendering, so it must hold no number at all.
@test "stage 2b: the gateway publishes the vault port only when it serves a vault" {
    local vault
    vault=$(dr_pinned_port _DR_FORGE_VAULT_PORT)
    grep -q 'DRAUGR_WIN_PUBLISH="@PORTS@"' "$DR_ROOT/share/gateway.example/draugr.conf.in"
    # The unrendered template must not publish the port unconditionally.
    ! grep -q "$vault:445" "$DR_ROOT/share/gateway.example/draugr.conf.in" || return 1
    grep -q 'ports="$ports 127.0.0.1:$_DR_FORGE_VAULT_PORT:445"' \
        "$DR_ROOT/lib/forge/common.sh"
}

# Keep the installer cache outside the checkout a mound can read.
@test "stage 2b: the pinned MSI is cached outside the repository" {
    grep -q 'CacheDir = "\$env:LOCALAPPDATA' "$DR_ROOT/lib/forge/screen-access.ps1"
    ! grep -q "CacheDir = (Join-Path" "$DR_ROOT/lib/forge/screen-access.ps1"
}

# Keep the automation token inside the guest. Verify that the
# installer explains this near the token.
@test "stage 2b: the installer tells users to keep the automation token in the guest" {
    grep -q 'Keep the token out of the repository' "$DR_ROOT/lib/forge/guest/install-automation.ps1"
}

# The tunnel reaches guest port 8765. A different server port could
# leave the automation server outside the forward.
@test "stage 2b: the MCP port is not a dr-layer flag" {
    ! grep -q -- '--mcp-port' "$DR_ROOT/bin/dr-layer" || return 1
    grep -q '\[int\]\$McpPort = 8765' "$DR_ROOT/lib/forge/provision.ps1"
    # The automation phase and manifest must use the same port.
    grep -q -- '-Port \$McpPort' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q -- '-McpPort \$McpPort' "$DR_ROOT/lib/forge/provision.ps1"
}

# Each copy of the shared PATH helper points to the other.
@test "stage 2b: both copies of the PATH helper match and reference each other" {
    grep -Fq 'update the copy in install-automation.ps1' \
        "$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
    grep -q 'Keep this helper and install-base-tools.ps1 in sync' \
        "$DR_ROOT/lib/forge/guest/install-automation.ps1"
    # Compare the code without the line that names the other file.
    local a b
    a=$(sed -n '/^function Add-ToMachinePath/,/^}/p' "$DR_ROOT/lib/forge/guest/install-base-tools.ps1")
    b=$(sed -n '/^function Add-ToMachinePath/,/^}/p' "$DR_ROOT/lib/forge/guest/install-automation.ps1")
    [ -n "$a" ]
    [ "$a" = "$b" ]
}

# --- Cover the conditions found in live Forge runs -------------------------
#
# These checks inspect code that needs a live WSL-to-guest SSH hop
# for a full test. An earlier suite passed all 936 tests while
# the guest phases failed and reported success.

# Plain double quotes lost the backslashes in a C:\Windows\Temp
# path when WSL launched PowerShell. Use the common wrapper and
# test for the file before running it. The old init.ps1 wrapper
# could run a stale copy.
@test "live 2026-10-26: the remote path is sent unquoted" {
    local ps="$DR_ROOT/lib/forge/guestexec.ps1"
    grep -q 'if exist \$Remote ' "$ps"
    # Check for the old form that lost the path separators.
    ! grep -q -- '-File `"\$Remote`"' "$ps" || return 1
    ! grep -q -- '-File "\$Remote"' "$ps" || return 1
    local f
    for f in provision.ps1 init.ps1; do
        grep -q 'Get-GuestRunCommand' "$DR_ROOT/lib/forge/$f"
        # Each caller must use the shared command builder.
        ! grep -q 'if exist ' "$DR_ROOT/lib/forge/$f" || return 1
    done
}

# Stop if the copy failed. Running the destination path could
# pick up a file left by an earlier run.
@test "init.ps1 does not run a guest script whose copy failed" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'the copy of \$Name into the guest failed' "$ps"

    # Check staged data files as well as scripts. The command wrapper
    # only checks the script, and two of the data files contain keys
    # that the scripts authorize.
    run bash -c "grep -c 'the copy of .* into the guest failed' '$ps'"
    [ "$output" -ge 4 ]

    # Check the code for copies that discard the returned status.
    run bash -c "grep -vE '^[[:space:]]*#' '$ps' | grep -F 'null = Copy-ToGuest'"
    [ -z "$output" ]
}

# powershell -File <missing> exits 0. The wrapper must give a
# missing file its own status so no skipped script looks successful.
@test "live 2026-10-26: a guest script that never arrived cannot report success" {
    grep -q 'exit /b 127' "$DR_ROOT/lib/forge/guestexec.ps1"
    # An absent script stops provision through an exception.
    grep -Fq 'the guest could not find $remote' "$DR_ROOT/lib/forge/provision.ps1"
    grep -Fq '$Name did not run. Provisioning stopped here.' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'if (\$rc -eq 127)' "$DR_ROOT/lib/forge/provision.ps1"
    # init.ps1 stops with its own Die helper.
    grep -q 'never ran: it is not at' "$DR_ROOT/lib/forge/init.ps1"
    grep -q 'if (\$rc -eq 127)' "$DR_ROOT/lib/forge/init.ps1"
}

# A test against a closed port used to report success. Check that the
# script picks Windows curl by path and validates its status code.
@test "live 2026-10-26: the egress proof names its curl and checks the answer" {
    local pf="$DR_ROOT/lib/forge/guest/preflight.ps1"
    grep -q "Join-Path \$env:SystemRoot 'System32.curl.exe'" "$pf"
    grep -q -- '-notmatch' "$pf"
    grep -q 'The network check failed before it could verify access' "$pf"
    # Exit 3 tells the caller the check failed before it could check access.
    grep -q 'exit 3' "$pf"
    grep -q "Phase 'egress'" "$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'UNPROVED' "$DR_ROOT/lib/forge/provision.ps1"
}

# The PATH setup can shadow Windows curl. Keep that fact in the comment.
@test "live 2026-10-26: the PATH block names curl among what it shadows" {
    grep -Fq 'MSYS2 curl.exe can hide' "$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
}

# Network Location Awareness updates on its own schedule. Six
# minutes into a test, Windows reported NoTraffic and LocalAccess.
# Eight minutes later it reported Internet and InternetAccess with
# no configuration change. Wait and compare the actual values.
@test "live 2026-10-29: waits for Windows to report its network state and checks the result" {
    local ws="$DR_ROOT/lib/forge/guest/install-windows-online.ps1"
    # Wait for the values to settle before reporting the result.
    grep -q 'foreach (\$i in 1..90)' "$ws"
    # Make sure that the script reports whether the values match.
    grep -q 'Windows reports IPv4=Internet and WinRT InternetAccess' "$ws"
    grep -q 'Windows still reports limited connectivity' "$ws"
    grep -q 'exit 4' "$ws"
}

# Exit 4 means setup ran but Windows has not reported the expected
# state. Warn and continue. The identity broker can still fail.
@test "live 2026-10-29: warns and continues if Windows does not report internet access" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -Fq 'applied, waiting for Windows to report internet access' "$ps"
    grep -q 'elseif (\$rc -eq 4)' "$ps"
    # Continue after this report. Failure of the egress check is fatal.
    run grep -c 'exit 5' "$ps"
    [ "$status" -eq 0 ]
}

# --- Check fixes found in the component run ---------------------------------
#
# In a fresh guest, schtasks wrote an error for an absent task.
# With Stop, PowerShell raised NativeCommandError. The cmdlet
# returned an empty result for that case.
@test "live 2026-10-29: checks scheduled tasks with a PowerShell cmdlet" {
    local sh="$DR_ROOT/lib/forge/guest/install-shot.ps1"
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'Get-ScheduledTask -TaskName \$Name' "$sh"
    grep -q "Get-ScheduledTask -TaskName 'windows-mcp-server'" "$au"
    # Search only code. A comment can still name the old command
    # without invoking it.
    run bash -c "grep -h 'schtasks /query' '$sh' '$au' | grep -vE '^[[:space:]]*#'"
    [ -z "$output" ]
}

# Check that the native-stderr lint script runs in CI and covers
# the PowerShell files on its list.
@test "live 2026-10-29: CI runs the native-stderr check" {
    [ -x "$DR_ROOT/tests/lint-native-stderr.sh" ]
    grep -q 'lint-native-stderr.sh' "$DR_ROOT/tests/lint-comments.sh"
    grep -q 'lint-native-stderr.sh' "$DR_ROOT/.github/workflows/ci.yml"
    # Run the check on the current tree.
    run "$DR_ROOT/tests/lint-native-stderr.sh"
    [ "$status" -eq 0 ]
}

# CI exposed races from unscoped pkill calls across parallel tests.
# Check that CI runs the lint script.
@test "the pkill-scope rule is a check, and it is wired in" {
    [ -x "$DR_ROOT/tests/lint-pkill-scope.sh" ]
    grep -q 'lint-pkill-scope.sh' "$DR_ROOT/tests/lint-comments.sh"
    grep -q 'lint-pkill-scope.sh' "$DR_ROOT/.github/workflows/ci.yml"
    # Run the check on the current tree.
    run "$DR_ROOT/tests/lint-pkill-scope.sh"
    [ "$status" -eq 0 ]
}

# uv once selected CPython 3.15.2. PyYAML had no cp315 wheel, and
# the guest lacked a compiler to build it.
@test "live 2026-10-29: CPython is pinned, and the pin reaches both installs" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q "\[string\]\$PythonVersion = '3.14'" "$au"
    # Pin both the interpreter and the version that creates the tool environment.
    grep -q 'uv python install \$PythonVersion --default' "$au"
    grep -q 'uv tool install --quiet --python \$PythonVersion windows-mcp' "$au"
}

# The failed run left a 3.15.2 shim. An existence check would
# accept it on the next run despite the version pin.
@test "live 2026-10-29: checks the shim version" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'if (\$shimVer -eq \$PythonVersion)' "$au"
    # Stop if the installed shim still has the wrong version.
    grep -q "The pinned version is \$PythonVersion" "$au"
}

# A second provision of the same guest failed. uv cannot replace the tool
# environment while the server from the earlier provision is running: it
# stops with "Access is denied. (os error 5)" and leaves the environment
# half replaced. The stop stood 15 lines below the install, for the
# unrelated reason that the task registration needs it too.
@test "install-automation.ps1: stops the running server before uv installs the tool" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    local stop inst after
    stop=$(grep -n 'stopping the running server' "$au" | head -1 | cut -d: -f1)
    inst=$(grep -n 'uv tool install --quiet --python' "$au" | head -1 | cut -d: -f1)
    [ -n "$stop" ]
    [ -n "$inst" ]
    [ "$stop" -lt "$inst" ]
    # A failed install leaves the executable of the previous one in place,
    # so the path check below it reports nothing. Read the exit status.
    after=$(sed -n "$((inst + 1)),$((inst + 4))p" "$au")
    [[ "$after" == *'$LASTEXITCODE -ne 0'* ]]
}

# uv records the version it installed, so a plain install does nothing for
# an environment that an earlier failure left half replaced: the executable
# is there and every import inside it fails. The repair is conditional
# because --reinstall downloads the wheels again.
@test "install-automation.ps1: builds a tool environment again when it does not run" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q '^function Repair-McpTool' "$au"
    grep -q 'uv tool install --quiet --reinstall --python \$PythonVersion windows-mcp' "$au"
    # Decide by running the tool, not by looking for its file.
    grep -q '& \$wmcp --help' "$au"
    # Called, not only defined.
    grep -qE '^[[:space:]]+Repair-McpTool[[:space:]]*$' "$au"
}

# windows-mcp install failed in a half-replaced environment and the script
# carried on. The task registered before the guest was renamed stayed in
# place, and setting its window mode then failed on an account name that
# no longer resolves.
@test "install-automation.ps1: reads the status of the auth and register calls" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'windows-mcp auth exited \$LASTEXITCODE' "$au"
    grep -q 'windows-mcp install exited \$LASTEXITCODE' "$au"
}

# --- Report phase failures as failures --------------------------------------
#
# The 0.9.0 security review found phases with a failure row and exit 0.
# init then reported success even when SSH password login stayed on
# or the restricted tunnel key was missing. forge-ps.bats and
# forge-api.bats run the related functions.
@test "init.ps1: returns a failure if initialization has a failed phase" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'function Add-FailedPhase' "$ps"
    # Search the code so a commented-out call cannot pass the test.
    grep -vE '^[[:space:]]*#' "$ps" | grep -q "Add-FailedPhase 'sshd auth"
    grep -q 'if (\$script:failed.Count -gt 0)' "$ps"
    # bin/dr-forge explains the refusal when it receives status 13.
    grep -q 'exit 13' "$ps"
    grep -q '13) dr_die' "$DR_ROOT/bin/dr-forge"
}

# SSH can accept keyboard-interactive even if it omits password
# from the list. forge-ps.bats runs the helper from sshauth.ps1.
@test "init.ps1: checks every SSH method offered" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'Test-KeysOnlyList \$o' "$ps"
    # Exclude comments that quote the weaker check.
    ! grep -vE '^[[:space:]]*#' "$ps" | grep -qE "notmatch .password." || return 1
}

# A failed copy can leave older scripts or public keys in a fixed
# staging directory. Give each run its own path.
@test "the forge scripts stage into a directory the run owns, not a fixed one" {
    local f
    for f in init.ps1 provision.ps1 vm.ps1; do
        # Look for code that builds a guest path from the fixed temp
        # directory. Skip comments and messages that only mention it.
        run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/$f' | grep -E 'C:.Windows.Temp.\\\$'"
        [ -z "$output" ]
        # Get the path from the shared run-directory helper.
        grep -q 'New-GuestRunDir' "$DR_ROOT/lib/forge/$f"
    done
    # guestexec.ps1 owns the path.
    grep -q 'C:.Windows.Temp' "$DR_ROOT/lib/forge/guestexec.ps1"
    # Each caller removes its whole
    # run directory so the list of staged files needs no upkeep.
    # An early layer-0 image kept the staged write-manifest.ps1.
    for f in init.ps1 provision.ps1 vm.ps1; do
        grep -q 'Get-GuestRmdirCommand' "$DR_ROOT/lib/forge/$f"
    done
}

# Check that the recursive removal calls the layer path guards.
# forge-ps.bats runs those helpers. Running drop itself needs
# Hyper-V and a stopped AppSandbox.
@test "layer.ps1: drop checks the name, location, and marker before removing a directory" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # Load the shared path helpers.
    grep -q "layerpath.ps1" "$ps"
    # Check names centrally and again in drop.
    [ "$(grep -cE '^[[:space:]]*if \(.*Test-LayerName' "$ps")" -ge 2 ]
    # Resolve the path strictly below -Root and exclude reparse points.
    grep -q 'Test-UnderRoot \$dir \$Root' "$ps"
    # Require the layer.json marker next to the disk.
    grep -q "Join-Path \$dir 'layer.json'" "$ps"
}

# Stop folder cleanup if the listing failed. An incomplete list
# cannot show that no disks remain.
@test "layer.ps1: adopt keeps the folder if the listing fails" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'ErrorVariable strayErr' "$ps"
    grep -q 'strayErr.Count' "$ps"
    # Include hidden disks when listing the folder.
    grep -qE 'Get-ChildItem \$old -Recurse -Force' "$ps"
    # Exclude drive and layer-store roots from removal.
    grep -q 'isRootish' "$ps"
}

# The old cleanup kept disk files but could remove notes or build
# outputs beside the VM. Check which names qualify for cleanup.
@test "layer.ps1: adopt cleans up only known AppSandbox files" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # Check the names that AppSandbox left in a live VM folder.
    grep -qF "ownArtifacts = @('vm.vmgs', 'vm.vmrs', 'vm_state.json', 'snapshots')" "$ps"
    # Keep the folder when it contains other items.
    grep -q 'foreign.Count' "$ps"
    # Check both VHDX and checkpoint extensions.
    grep -qF "Extension -in '.vhdx', '.avhdx'" "$ps"
}

@test "the forge scripts share one four-answer VM state, and keep no boolean copy" {
    local f
    for f in vm.ps1 snap.ps1 rm.ps1; do
        grep -q 'vmstate.ps1' "$DR_ROOT/lib/forge/$f"
    done
    # Skip comments that mention the old two-state helper.
    run bash -c "grep -rn 'function Test-Running' '$DR_ROOT/lib/forge'/*.ps1 | grep -vE ':[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
}

# An absent reply or an internal server error cannot show that the
# server requires its token. Make sure that the probe gets the
# expected reply with and without the token.
@test "install-automation.ps1: checks the responses with and without a token" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'function Get-McpProbeStatus' "$au"
    grep -q 'if (\$noToken -eq 401)' "$au"
    grep -q "bad += 'auth'" "$au"
    # The same endpoint must accept the request with a valid token.
    grep -q 'if (\$withToken -eq 401)' "$au"
    grep -q "bad += 'auth control'" "$au"
}

# If Git is absent, git --version | head -1 can still produce
# "bash: line 1: git: command not found". Test for the program itself.
@test "install-base-tools.ps1: uses command -v to check for tools" {
    local bt="$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
    grep -q 'command -v \$bin >/dev/null 2>&1 && echo DRAUGR_FOUND' "$bt"
    grep -q 'DRAUGR_FOUND' "$bt"
    # Check the package install by its exit status.
    grep -q '\$script:rc = \$LASTEXITCODE' "$bt"
    grep -q 'were not installed' "$bt"
}

@test "install-msys2.ps1: uses the pacman exit code to check package sync" {
    local ms="$DR_ROOT/lib/forge/guest/install-msys2.ps1"
    grep -q '\$script:rc = \$LASTEXITCODE' "$ms"
    grep -q 'the first package sync failed on its second pass' "$ms"
    # The first pass can stop after pacman updates itself.
    grep -Fq 'Starting pass 2.' "$ms"
}

# Compare line numbers to make sure that the setting is read before reboot.
@test "live 2026-10-29: EnableLinkedConnections is read before the reboot" {
    local va="$DR_ROOT/lib/forge/vault-access.ps1"
    local read_at reboot_at
    # Exclude comments that reproduce the reboot command.
    read_at=$(grep -nE 'elcQuery = ' "$va" | grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    reboot_at=$(grep -nE 'shutdown /r /t 0' "$va" | grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$read_at" ]
    [ -n "$reboot_at" ]
    [ "$read_at" -lt "$reboot_at" ]
}

# An empty answer can mean the guest never received the request.
# Report that separately from a missing value.
@test "live 2026-10-29: distinguishes an unreadable reply from a missing value" {
    local va="$DR_ROOT/lib/forge/vault-access.ps1"
    grep -q 'if (-not \$elc) {' "$va"
    grep -q 'could not read EnableLinkedConnections from the guest' "$va"
    grep -q 'could not tell whether Explorer can see the mapped drives' "$va"
    # Also check the branch for a value that does not match.
    grep -q "elseif (\$elc -ne '1')" "$va"
}

# --- 2c: .NET 3.5, the one phase that is off unless you ask for it ------------------------

@test "dr-layer provision: --netfx becomes a Windows path" {
    run dr-layer provision base --netfx /mnt/d/iso/sxs --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-NetFxSource D:\iso\sxs'* ]]
}

# .NET 3.5 needs a CAB from an ISO. Leave the phase off by default.
@test "dr-layer provision: passes the .NET 3.5 source only with --netfx" {
    run dr-layer provision base --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" != *"-NetFxSource"* ]]
    [[ "$(sent)" != *"-SkipNetFx"* ]]
}

@test "dr-layer provision: --netfx needs a path, and says where to find one" {
    run dr-layer provision base --netfx
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs a path"* ]]
    [[ "$output" == *"sxs"* ]]
}

# --netfx controls this phase. If the user tries --skip-netfx,
# name the supported flag in the error.
@test "dr-layer provision: rejects --skip-netfx and names --netfx" {
    run dr-layer provision base --skip-netfx
    [ "$status" -eq 1 ]
    [[ "$output" == *"already off"* ]]
    [[ "$output" == *"--netfx"* ]]
}

@test "dr-layer: --netfx is refused on the layer verbs" {
    run dr-layer freeze layer-1 --netfx /x/sxs
    [ "$status" -eq 1 ]
    [[ "$output" == *"--netfx is an option of dr-layer provision"* ]]
}

# Keep netfx outside the shared list so --skip-netfx stays invalid.
@test "dr-layer provision: netfx is not in the skippable phase list" {
    run dr-layer provision base --skip-nonsense
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a phase"* ]]
    [[ "$output" != *"netfx"* ]]
}

# --- .NET 3.5 steps in PowerShell -------------------------------------------

@test "stage 2c: checks the payload before VM creation" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    # The check must have a smaller line number than phase 0.
    local check phase0
    check=$(grep -n '^if (\$NetFxSource) {' "$ps" | head -1 | cut -d: -f1)
    phase0=$(grep -n '^# =*.*0\. create the VM' "$ps" | head -1 | cut -d: -f1)
    [ -n "$check" ]
    [ -n "$phase0" ]
    [ "$check" -lt "$phase0" ] || {
        printf 'the -NetFxSource check is at %s, phase 0 at %s - it must come first\n' \
            "$check" "$phase0" >&2
        return 1
    }
}

# Copy the CAB from the host. The vault is unavailable until
# it receives its credential and reboots the guest.
@test "stage 2c: copies the CAB to the guest from the host" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'Copy-ToGuest @(\$netFxCab.FullName)' "$ps"
    grep -q -- '-Source \$(\$sxs' "$ps"
    # provision uses the host path rather than -Share.
    ! grep -q -- '-Share ' "$ps" || return 1
    # A direct run of the guest script can still use the vault.
    grep -q "Share    = '\\\\\\\\127.0.0.1\\\\vault'" \
        "$DR_ROOT/lib/forge/guest/install-netfx3.ps1"
}

@test "stage 2c: reports a missing CAB separately from a disabled phase" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    # Include the disabled phase in the summary.
    grep -q "Phase 'netfx3' 'not requested'" "$ps"
    # Exit 2 means the copied payload was missing. Report this
    # separately from a DISM failure.
    grep -Fq 'CAB file missing in the guest' "$ps"
}

# Check the file extension on the host. A wrong file that copies
# successfully would otherwise look like a lost CAB.
@test "stage 2c: rejects a file with the wrong name before copying" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -q "if (\$f.Name -like '\*netfx3\*.cab')" "$ps"
    grep -Fq 'The file name does not match *netfx3*.cab' "$ps"
}

# --- Use the child guard from both layer actions ----------------------------
#
# A child can live outside the three scanned locations. The tests in
# forge-ps.bats run the decision against a mocked Get-VHD. Here,
# make sure that the actions call those same checks.

# --- Set layer values and resolve layer paths ------------------------------
#
# Check the commands without comments. Save layer.json before writing
# the VM block so a failed write cannot leave a change that thaw
# would lose.
@test "layer.ps1: set writes layer.json before the VM block" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" blk sl wl
    blk=$(sed -n "/Mode -eq 'set'/,\$p" "$ps" | grep -vE '^[[:space:]]*#')
    printf '%s\n' "$blk" | grep -qF 'Save-LayerInfo'
    printf '%s\n' "$blk" | grep -qF 'Write-Cfg'
    sl=$(printf '%s\n' "$blk" | grep -nF 'Save-LayerInfo' | head -1 | cut -d: -f1)
    wl=$(printf '%s\n' "$blk" | grep -nF 'Write-Cfg' | head -1 | cut -d: -f1)
    [ -n "$sl" ] && [ -n "$wl" ]
    [ "$sl" -lt "$wl" ]
}

# The metadata write runs with administrator permissions and can
# follow links. Check that the path guard runs before the write.
# Check the read too, since this file controls the GPU and network
# settings that a child can inherit.
@test "layer.ps1: checks the metadata path before reading or writing" {
    # Search within the function and skip comments. Make sure
    # that the write path uses the result of the check.
    local p="$DR_ROOT/lib/forge/layer.ps1" blk ask act write
    blk=$(sed -n '/^function Save-LayerInfo/,/^}/p' "$p" | grep -vE '^[[:space:]]*#')
    ask=$(printf '%s\n' "$blk" | grep -nF '$bad = Get-MetadataFileProblem' | head -1 | cut -d: -f1)
    act=$(printf '%s\n' "$blk" | grep -nF 'if ($bad) {' | head -1 | cut -d: -f1)
    write=$(printf '%s\n' "$blk" | grep -nF 'WriteAllText' | head -1 | cut -d: -f1)
    [ -n "$ask" ] && [ -n "$act" ] && [ -n "$write" ]
    [ "$ask" -lt "$act" ]
    [ "$act" -lt "$write" ]
    # Leave the function before writing if the check rejects the path.
    printf '%s\n' "$blk" | grep -qF 'exit 22'

    # Skip the record if the read path fails the check.
    blk=$(sed -n '/^function Read-LayerInfo/,/^}/p' "$p" | grep -vE '^[[:space:]]*#')
    printf '%s\n' "$blk" | grep -qF '$bad = Get-MetadataFileProblem'
    printf '%s\n' "$blk" | grep -qF 'if ($bad) {'
    printf '%s\n' "$blk" | grep -qF 'return $null'

    # Apply the check once each in the two functions.
    [ "$(grep -vE '^[[:space:]]*#' "$p" | grep -cF 'Get-MetadataFileProblem')" -eq 2 ]

    # Look for the reparse-point check so an existence check cannot pass alone.
    grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/layerpath.ps1" \
        | grep -qF 'Test-ReparsePoint $p'
}

# set edits RAM and cores. thaw reads the disk's real capacity.
# Disk growth is a separate operation.
@test "layer.ps1: set never writes HddGB" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" blk
    blk=$(sed -n "/Mode -eq 'set'/,\$p" "$ps" | grep -vE '^[[:space:]]*#')
    ! printf '%s\n' "$blk" | grep -q 'HddGB' || return 1
}

# Apply sizing to the object that both writers use. Read their
# first occurrences for new. The set action also uses the writer.
@test "layer.ps1: new applies a sizing override to the source, before both writers" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" code ov si nb
    code=$(grep -vE '^[[:space:]]*#' "$ps")
    ov=$(printf '%s\n' "$code" | grep -nF "Set-CfgVal \$src 'RamMB'" | head -1 | cut -d: -f1)
    si=$(printf '%s\n' "$code" | grep -nF 'Save-LayerInfo $disk $src "inherited from' | head -1 | cut -d: -f1)
    nb=$(printf '%s\n' "$code" | grep -nF 'New-VmBlock $Name $src' | head -1 | cut -d: -f1)
    [ -n "$ov" ] && [ -n "$si" ] && [ -n "$nb" ]
    [ "$ov" -lt "$si" ]
    [ "$ov" -lt "$nb" ]
}

# Look up a layer across stores for reads and updates. drop
# uses the directory under the selected root for removal.
@test "layer.ps1: searches across stores while keeping drop scoped to the selected root" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" code dropblk
    code=$(grep -vE '^[[:space:]]*#' "$ps")
    printf '%s\n' "$code" | grep -qF '$parentDisk = Resolve-LayerDiskWide $Parent'
    printf '%s\n' "$code" | grep -qF '$disk = Resolve-LayerDiskWide $Name'
    # Check both callers that normalize the result of the lookup.
    [ "$(printf '%s\n' "$code" | grep -cF 'Get-FullPath (Resolve-LayerDiskWide $Name)')" -eq 2 ]
    printf '%s\n' "$code" | grep -qF '$dir = Join-Path $Root $Name'
    dropblk=$(printf '%s\n' "$code" | sed -n "/Mode -eq 'drop'/,/Mode -eq 'set'/p")
    [ -n "$dropblk" ]
    ! printf '%s\n' "$dropblk" | grep -qF 'Resolve-LayerDiskWide' || return 1
}

# Stop when more than one store has a matching name. If a listing
# failed, report that the search could not check every store.
@test "layer.ps1: reports multiple matches and incomplete searches" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" fn
    fn=$(sed -n '/^function Resolve-LayerDiskWide/,/^}/p' "$ps" | grep -vE '^[[:space:]]*#')
    [ -n "$fn" ]
    printf '%s\n' "$fn" | grep -qF 'Count -gt 1'
    printf '%s\n' "$fn" | grep -qF 'exit 20'
    printf '%s\n' "$fn" | grep -qF 'cand.Errors'
}

@test "layer.ps1: thaw and drop check scanned and recorded children" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # Use the same helper that forge-ps.bats exercises.
    grep -q "parents.ps1" "$ps"
    # Count one call each in thaw and drop.
    [ "$(grep -c 'Get-LayerGuard \$disk' "$ps")" -eq 2 ]
    # Both actions use the result from the scan and the index.
    [ "$(grep -c 'if (\$guard.Blocks)' "$ps")" -eq 2 ]
    # Check that callers cannot use the old scan-only helper.
    ! grep -q 'Get-LayerChildren' "$ps" || return 1
}

# A recursive removal must stop if it cannot tell whether the
# disk has children. Only thaw has a -Force override.
@test "layer.ps1: drop stops when the child check blocks removal" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -qF 'if ($guard.Blocks) { exit 20 }' "$ps"
    # thaw is the one that is allowed to proceed, and only on an explicit -Force.
    grep -q 'if (-not \$Force) { exit 20 }' "$ps"
}

# Record the parent during creation to cover children outside the scan.
@test "layer.ps1: new records the parent before returning for -KeepRegistered" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" rec keep
    grep -qF 'Add-ParentRecord -Child $disk -Parent $parentDisk' "$ps"
    # Write the record before the early return can leave the child
    # without a VM block or a path in any scanned store.
    rec=$(grep -n 'Add-ParentRecord -Child \$disk' "$ps" | cut -d: -f1)
    keep=$(grep -n 'if (\$KeepRegistered)' "$ps" | cut -d: -f1)
    [ -n "$rec" ] && [ -n "$keep" ]
    [ "$rec" -lt "$keep" ]
    # Report a failed record so the user knows that only the scan
    # can find this child.
    grep -Fq 'Draugr could not record the parent reference.' "$ps"
}

# Remove the record so it cannot describe a later disk at the same path.
@test "layer.ps1: drop removes the deleted layer from the parent index" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -qF 'Remove-ParentRecords -Children @($disk)' "$ps"
    # Both actions prune records that the guard verified, except in a dry run.
    [ "$(grep -c 'Remove-ParentRecords -Children \$guard.Prunable' "$ps")" -eq 2 ]
    [ "$(grep -c 'Prunable).Count -and -not \$WhatIfOnly' "$ps")" -eq 2 ]
}

# Keep listing errors so the guard can stop if the scan is incomplete.
@test "layer.ps1: preserves errors when a layer store cannot be listed" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'ErrorVariable listErr' "$ps"
    grep -q 'listErr).Count' "$ps"
    # Make sure that the guard receives the errors.
    grep -q 'ScanErrors \$cand.Errors' "$ps"
}

# list can report a damaged index without elevation. A damaged
# index stops both thaw and drop.
@test "layer.ps1: list reports the recorded parent references" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'Read-ParentIndex -Index \$script:parentIndex' "$ps"
    grep -q 'recorded parent references' "$ps"
    # Both reports explain what the scan can miss if the index is deleted.
    [ "$(grep -Fc 'It can miss children outside its search paths.' "$ps")" -ge 2 ]
}

# --- Default layer store ---
#
# Only layer.ps1 defines the default path. Leave the Bash value empty so
# PowerShell can report where the path came from.

@test "the layer store default has one definition, in layer.ps1" {
    local l="$DR_ROOT/lib/forge/layer.ps1" code
    grep -qF "[string]\$Root = 'C:\\ForgeLayers'," "$l"

    # Ignore comments and count the path in all code. Counting only
    # assignments to $Root missed a duplicate in another parameter.
    code=$(grep -vE '^[[:space:]]*#' "$l")
    [ "$(printf '%s\n' "$code" | grep -cF "C:\\ForgeLayers")" -eq 1 ]
}

# If the key is empty, omit -Root. Otherwise PowerShell reports the default as
# a configured value.
@test "bin/dr-layer omits -Root rather than carrying its own default" {
    local d="$DR_ROOT/bin/dr-layer" code
    code=$(grep -vE '^[[:space:]]*#' "$d")
    printf '%s\n' "$code" | grep -qF '[ -n "$root" ] || root=${DRAUGR_FORGE_LAYERS:-}'
    printf '%s\n' "$code" | grep -qF '[ -z "$root" ]            || args+=(-Root "$root")'
}

# Reject the full default path in bin/ and lib/common.sh. Some PowerShell
# scripts search for the directory name ForgeLayers on each fixed drive.
@test "bin/ and lib/common.sh omit the default layer store path" {
    local f bad=0
    while IFS= read -r f; do
        if grep -qF 'C:\ForgeLayers' "$f"; then
            printf '%s spells the layer store default. It belongs in lib/forge/layer.ps1 only.\n' \
                "${f#"$DR_ROOT"/}"
            bad=1
        fi
    done < <(find "$DR_ROOT/bin" -type f; printf '%s\n' "$DR_ROOT/lib/common.sh")
    [ "$bad" -eq 0 ]
}
