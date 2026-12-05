#!/usr/bin/env bats
# dr-layer: the front end for the disk layers of the forge. docs/FORGE.md, "The
# layer mechanism as a command".
#
# WHAT IS TESTED HERE, AND WHAT CANNOT BE. lib/forge/layer.ps1 edits vms.cfg,
# and controls the VHD cmdlets. Neither exists without Windows, and a mock only
# pretends to do both. Thus this file tests the bash half: the verbs, the flags,
# the PowerShell parameter for each, and what dr-layer does with the codes that
# come back. The PowerShell half is the tested forge-layer.ps1 of the gateway.
# It was adopted, not rewritten. A run of it tests it (its `list` is read-only).
#
# THE OPPOSITE GATE IS THE PURPOSE OF THE FIRST TEST. Each other forge command
# does nothing unless DRAUGR_FORGE names a VM. dr-layer cannot work so. It
# CREATES what that key names.

load helper

setup() {
    dr_test_setup
    export WSL_DISTRO_NAME=Test
    # NOT set, on purpose. dr-layer must work without it. A test that needs it
    # says so.
    unset DRAUGR_FORGE || :
    cd "$DR_TMP" || return 1
}

teardown() { dr_test_teardown; }

# The argv that the mock recorded. Each "what did it send" assertion uses it.
sent() { grep '^powershell ' "$DR_MOCK_LOG" | tail -1; }

# --- the gate, which is the opposite of the gate of dr-forge -----------------------------

@test "dr-layer: works with no forge configured, unlike every other forge verb" {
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

@test "dr-layer: an unknown verb is refused and names the real ones" {
    run dr-layer frobnicate
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown action: frobnicate"* ]]
    [[ "$output" == *"list, adopt, new, freeze, thaw, drop"* ]]
}

# Each verb that the help lists must dispatch. An "unknown action" for a verb
# that the docs promise sends somebody to search for their own typo. provision
# was a refusal until stage two arrived, so it is the one to name here.
@test "dr-layer: every verb in the help is dispatched, provision included" {
    local v
    for v in list adopt new freeze thaw drop set provision; do
        run dr-layer "$v" x --parent y
        [[ "$output" != *"unknown action"* ]]
    done
}

# DERIVED FROM THE HELP, not copied. The test above names its verbs by hand, so
# it says nothing about a verb that the help promises and the dispatch has never
# heard of. That reader goes looking for their own typo. This one reads the help
# itself, so a new verb is covered on the day it is documented.
@test "dr-layer: every verb the help names is dispatched" {
    local v verbs
    verbs=$(sed -n 's/^#   dr-layer \([a-z][a-z-]*\).*/\1/p' "$DR_ROOT/bin/dr-layer" | sort -u)
    [ -n "$verbs" ]
    # A guard on the guard: the sed must find the real set, not two lines of it.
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

@test "dr-layer: two names are refused rather than one being ignored" {
    run dr-layer freeze layer-1 layer-2
    [ "$status" -eq 1 ]
    [[ "$output" == *"one layer name"* ]]
}

# --- new, whose parent has no default ------------------------------------------------------

# Caught in bash, before something crosses to Windows. With the daemon up,
# layer.ps1 answers "AppSandbox is running" to a command that cannot work
# anyway.
@test "dr-layer new: --parent is required, and the answer comes from here" {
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

# A size that is not a number arrives as 0, and reads as "inherit the capacity
# of the parent". That is a silent wrong answer where a refusal belongs.
@test "dr-layer new: a non-numeric size is refused, not passed as zero" {
    run dr-layer new layer-3 --parent layer-2 --disk-gb big
    [ "$status" -eq 1 ]
    [[ "$output" == *"number of gigabytes"* ]]
}

# --- the sizing of a layer ---------------------------------------------------
#
# Draugr wrote RamMB into every VM block and gave no way to set it. A child
# inherits RamMB and CpuCores from its parent, so the 8192 MB that provision
# uses for the BUILD propagated down a whole chain, and the comment on that
# default says "A working forge wants ~48 GB. Edit it later." Nothing could edit
# it later: --ram and --cores existed only on provision, which creates a VM from
# an ISO.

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

# A `set` with no number changes nothing, and a command that changes nothing
# silently reads as one that worked. Refused in bash, before a crossing.
@test "dr-layer set: with neither number it is refused, and nothing crosses" {
    run dr-layer set layer-2
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs --ram, --cores, or both"* ]]
    [ ! -s "$DR_MOCK_LOG" ] || ! grep -q 'layer.ps1' "$DR_MOCK_LOG"
}

# layer.ps1 declares -Ram for every mode and would accept it on any of them.
# A flag taken on a verb that ignores it reads as a setting that was applied.
@test "dr-layer: --ram on a verb that cannot use it is refused" {
    run dr-layer freeze layer-1 --ram 4096
    [ "$status" -eq 1 ]
    [[ "$output" == *"--ram is an option of dr-layer provision or new or set"* ]]
    run dr-layer thaw layer-1 --cores 4
    [ "$status" -eq 1 ]
    [[ "$output" == *"--cores is an option of"* ]]
}

# The same reason as --disk-gb: a non-numeric value fails to bind [int] on the
# PowerShell side and comes back as a message about a type.
@test "dr-layer: a non-numeric --ram or --cores is refused here" {
    run dr-layer set layer-2 --ram lots
    [ "$status" -eq 1 ]
    [[ "$output" == *"--ram takes a number of megabytes"* ]]
    run dr-layer new layer-3 --parent layer-2 --cores many
    [ "$status" -eq 1 ]
    [[ "$output" == *"--cores takes a number of cores"* ]]
}

# THE MODE THAT NEVER EXISTED. The refusal here used to read "--gpu-mode needs
# 0, 1, or 2", and provision.ps1's comment offered "2 try all". AppSandbox
# defines ASB_GPU_NONE 0 and ASB_GPU_DEFAULT 1, and its API answers "gpuMode
# must be 0 (None) or 1 (Default GPU)." on 0.1.8 as on 0.1.14. So a value this
# command invited came back as a 400 from the daemon, three steps later.
@test "dr-layer: --gpu-mode takes only the two modes that exist" {
    run dr-layer provision base --gpu-mode 2 --skip-gateway
    [ "$status" -eq 1 ]
    [[ "$output" == *"0 (None) or 1 (Default GPU)"* ]]
    [[ "$(sent)" != *"provision.ps1"* ]]

    # And the two that do exist still pass.
    run dr-layer provision base --gpu-mode 0 --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-GpuMode 0"* ]]
}

# Nothing in the tree may offer a third mode again. The message and the comment
# in provision.ps1 disagreed with the daemon for as long as both existed.
@test "dr-layer: nothing offers a gpu mode of 2" {
    ! grep -q 'gpu-mode needs 0, 1, or 2' "$DR_ROOT/bin/dr-layer" || return 1
    ! grep -q '2 try all' "$DR_ROOT/lib/forge/provision.ps1" || return 1
}

@test "dr-layer: a non-numeric ssh port is refused" {
    run dr-layer thaw layer-1 --ssh-port http
    [ "$status" -eq 1 ]
    [[ "$output" == *"port number"* ]]
}

# --- the flags, each belonging to one verb -------------------------------------------------

# layer.ps1 accepts all of them, and uses each where it has a meaning. Thus it
# silently takes a flag on the wrong verb. `drop x --force` reads as "I forced
# it", but forces nothing.
@test "dr-layer: a flag aimed at the wrong verb is refused" {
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

# An unset key must give NO -Root. layer.ps1 reports a default differently from
# a choice. An argument C:\ForgeLayers makes it call the default a decision of
# somebody. That happens twice, because its elevation relaunch forwards what it
# got.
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

# A REFUSAL IS NOT A FAILURE, and a front end tells them apart by the codes. 3
# means that the daemon is up. 20 means that a guard did its job. Both pass on
# with no change, with a line that says which. Most of all 20, because a guard
# that stopped a drop must not look like a bug.
@test "dr-layer: the daemon being up is relayed as 3, and said out loud" {
    DR_MOCK_LAYER_RC=3 run dr-layer freeze layer-1
    [ "$status" -eq 3 ]
    [[ "$output" == *"AppSandbox is running"* ]]
}

@test "dr-layer: a guard refusing is relayed as 20, and nothing claims success" {
    DR_MOCK_LAYER_RC=20 run dr-layer drop layer-1
    [ "$status" -eq 20 ]
    [[ "$output" == *"The layer check stopped the command"* ]]
    [[ "$output" == *"Nothing changed"* ]]
}

@test "dr-layer: an absence is relayed as 21" {
    DR_MOCK_LAYER_RC=21 run dr-layer freeze nosuchlayer
    [ "$status" -eq 21 ]
    [[ "$output" == *"does not exist"* ]]
}

@test "dr-layer: a declined UAC prompt is relayed as 24" {
    DR_MOCK_LAYER_RC=24 run dr-layer new layer-2 --parent layer-1
    [ "$status" -eq 24 ]
    [[ "$output" == *"did not get administrator rights"* ]]
}

# The output must stay, whatever the code. A refusal explains itself in the own
# words of the PowerShell. Without them, only the one-line summary is left.
@test "dr-layer: the script's output is relayed even when it refuses" {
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

# Before, it refused with "not built yet". A test that it does not do that now
# is the cheapest guard against half-done wiring. A verb that reaches the wrong
# script still exits 0.
@test "dr-layer provision: reaches provision.ps1, not layer.ps1" {
    run dr-layer provision base --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"provision.ps1"* ]]
    [[ "$(sent)" != *"layer.ps1"* ]]
    [[ "$(sent)" == *"-Vm base"* ]]
}

# -Mode belongs to layer.ps1, and provision has none. A stray -Mode is a
# parameter that it does not declare, and PowerShell refuses it by name.
@test "dr-layer provision: sends no -Mode" {
    run dr-layer provision base --skip-gateway
    [[ "$(sent)" != *"-Mode"* ]]
}

@test "dr-layer provision: the ISO becomes a Windows path" {
    run dr-layer provision base --iso /mnt/d/iso/Win11.iso --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-IsoPath D:\iso\Win11.iso'* ]]
}

@test "dr-layer provision: the sizing flags map one for one" {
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

# An EMPTY --timezone means "do not touch the clock of the guest". That is a
# real answer, so it must be forwarded, not taken as absent. If not, the guest
# inherits the unattended default of Windows, Pacific, in each layer built on
# it.
@test "dr-layer provision: an empty --timezone is still forwarded" {
    run dr-layer provision base --timezone '' --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-TimeZone"* ]]
}

# ALL FOURTEEN AT ONCE. That is the purpose. The mapping is a case statement,
# and in a case statement, one phase can silently fall through to nothing. For
# the caller, a -Skip that never arrives reads as "I turned that off", but the
# phase runs anyway. For the components, that is an hour of installs.
@test "dr-layer provision: each --skip-X becomes its switch" {
    run dr-layer provision base --skip-guest-base --skip-online --skip-tunnel-key \
        --skip-gateway --skip-tunnel --skip-msys2 --skip-tools --skip-automation \
        --skip-shot --skip-screen --skip-vault --skip-vscode \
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
    [[ "$sentline" == *"-SkipScreen"* ]]
    [[ "$sentline" == *"-SkipVault"* ]]
    [[ "$sentline" == *"-SkipVsCode"* ]]
    [[ "$sentline" == *"-SkipCleanup"* ]]
    [[ "$sentline" == *"-SkipManifest"* ]]
}

# --- --only, which is --skip said the other way round ---------------------------------------
# It exists because a request for two phases cost twelve --skip- flags. That
# list is a COPY of the phase table, in the repository of somebody else. Add a
# fifteenth phase, and each copy starts to run it on a finished layer.
# docs/FORGE.md, "Naming the phases you want".

@test "dr-layer provision --only: everything but the named phases is skipped" {
    run dr-layer provision base --only cleanup,manifest
    [ "$status" -eq 0 ]
    local sentline sw
    sentline=$(sent)
    # The two requested are exactly the two that must NOT be skipped.
    [[ "$sentline" != *"-SkipCleanup"* ]]
    [[ "$sentline" != *"-SkipManifest"* ]]
    # grep -w, not a substring match. `-SkipTunnel` is a prefix of
    # `-SkipTunnelKey`. Thus a plain *"-SkipTunnel"* also matches the WRONG
    # switch.
    for sw in -SkipGuestBase -SkipOnline -SkipTunnelKey -SkipGateway -SkipTunnel -SkipMsys2               -SkipTools -SkipAutomation -SkipShot -SkipScreen -SkipVault -SkipVsCode; do
        printf '%s' "$sentline" | grep -qw -- "$sw" || { echo "not skipped: $sw"; return 1; }
    done
}

# THE INVERSION IS DERIVED, NOT COPIED, and this test says so. A map from --only
# to -Skip* written by hand passes the test above. It fails this one on the day
# that a phase goes into _DR_LAYER_PHASES, but not into the map. --only exists
# to end exactly that drift. The list comes from the own refusal of the program,
# so the test also has no second copy of it.
@test "dr-layer provision --only: the skips are counted off the phase list itself" {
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

# Two switches for one decision can be different. A run that obeys both obeys
# neither. That is also why --skip-netfx is refused.
@test "dr-layer provision --only: refused alongside --skip-" {
    run dr-layer provision base --only cleanup --skip-vault
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot give --only and --skip- together"* ]]
    [[ "$(sent)" != *"provision.ps1"* ]]
}

@test "dr-layer provision --only: a name that is not a phase names the alternatives" {
    run dr-layer provision base --only cleanup,nonsense
    [ "$status" -ne 0 ]
    [[ "$output" == *"--only nonsense is not a phase"* ]]
    [[ "$output" == *"cleanup"* ]]
    # netfx is off unless --netfx names its payload. Thus a request for it here
    # is a second switch for a decision of that flag. Refused with that reason,
    # not silently ignored.
    run dr-layer provision base --only cleanup,netfx
    [ "$status" -ne 0 ]
    [[ "$output" == *"off until you ask for it"* ]]
    # An empty name is a typo, not a request for nothing.
    run dr-layer provision base --only 'cleanup,,manifest'
    [ "$status" -ne 0 ]
    [[ "$output" == *"empty name"* ]]
}

@test "dr-layer provision --only: belongs to provision alone" {
    run dr-layer new child --parent base --only cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"--only is an option of dr-layer provision"* ]]
}

# The partner of the test above, and the cheaper half. A phase name that the
# front end accepts, but does not map, passes the tests beside that one, and
# silently fails this one.
@test "dr-layer provision: a component --skip is no longer refused" {
    run dr-layer provision base --skip-msys2 --skip-screen --skip-vault
    [ "$status" -eq 0 ]
    [[ "$output" != *"stage 2b"* ]]
}

# The phase list wraps across three lines in the source, so it reaches this
# message through `tr -s`. A list that still has the newlines prints as three
# broken lines. (The membership test matches in both cases, because the
# indentation gives the leading space. Thus this assertion is about the message,
# the half that a person reads.)
@test "dr-layer provision: an invented --skip is refused and the phases listed" {
    run dr-layer provision base --skip-nonsense
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a phase"* ]]
    [[ "$output" == *"guest-base"* ]]
    [[ "$output" == *"vscode"* ]]
    # One line, not three. After the collapse, spaces separate the names.
    [[ "$output" == *"tunnel msys2 tools automation shot screen vault vscode cleanup"* ]]
}

# Each phase in the list must be a name that the mapping knows. Tested as a
# loop, not by eye. The list and the case statement are 90 lines apart, and the
# failure is a phase that is accepted, and then dropped.
@test "dr-layer provision: every phase the list accepts also maps to a switch" {
    local phase
    for phase in guest-base online tunnel-key gateway tunnel msys2 tools automation \
                 shot screen vault vscode cleanup manifest; do
        run dr-layer provision base "--skip-$phase"
        [ "$status" -eq 0 ] || {
            printf 'phase %s was refused:\n%s\n' "$phase" "$output" >&2
            return 1
        }
        [[ "$(sent)" == *"-Skip"* ]] || {
            printf 'phase %s sent no -Skip switch: %s\n' "$phase" "$(sent)" >&2
            return 1
        }
    done
}

# --- the two flags that came with the component phases ------------------------------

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

# The default is the half to test. The install of the viewer of the host
# elevates. Thus a run that did it without a request shows a UAC prompt after an
# hour.
@test "dr-layer provision: the host viewer is not installed unless asked" {
    run dr-layer provision base --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" != *"-InstallViewer"* ]]
    run dr-layer provision base --install-viewer --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *"-InstallViewer"* ]]
}

@test "dr-layer: the provision-only flags are refused on the layer verbs" {
    run dr-layer freeze layer-1 --vnc-msi /x.msi
    [ "$status" -eq 1 ]
    [[ "$output" == *"--vnc-msi is an option of dr-layer provision"* ]]
    run dr-layer drop layer-1 --install-viewer
    [ "$status" -eq 1 ]
    [[ "$output" == *"--install-viewer is an option of dr-layer provision"* ]]
}

@test "dr-layer provision: a layer flag is refused on it" {
    run dr-layer provision base --parent layer-0
    [ "$status" -eq 1 ]
    [[ "$output" == *"--parent is an option of dr-layer new"* ]]
}

@test "dr-layer: a provision flag is refused on the layer verbs" {
    run dr-layer freeze layer-1 --iso /x.iso
    [ "$status" -eq 1 ]
    [[ "$output" == *"--iso is an option of dr-layer provision"* ]]
}

@test "dr-layer provision: with no name it says what it needs" {
    run dr-layer provision
    [ "$status" -eq 1 ]
    [[ "$output" == *"needs the name of a layer"* ]]
}

@test "dr-layer provision: the script's exit code is relayed" {
    DR_MOCK_PROVISION_RC=4 run dr-layer provision base --skip-gateway
    [ "$status" -eq 4 ]
}

# --- what the port left behind ------------------------------------------------------------
#
# A path into the gateway checkout is the one failure that passes each test
# above. dr-layer sends the right arguments to a script. That script then uses
# C:\Code. It works on this machine, and fails on each other one. The port of 2a
# had exactly that bug in a comment. These assertions are why the port of 2b
# does not.

@test "stage 2b: every file it adopted is here" {
    local f
    for f in lib/forge/screen-access.ps1 lib/forge/vault-access.ps1 \
             lib/forge/guest/install-msys2.ps1 lib/forge/guest/install-base-tools.ps1 \
             lib/forge/guest/install-automation.ps1 lib/forge/guest/install-screen-server.ps1 \
             lib/forge/guest/install-vscode.ps1 lib/forge/guest/mount-vault.ps1; do
        [ -f "$DR_ROOT/$f" ] || { printf 'missing: %s\n' "$f" >&2; return 1; }
    done
}

# TWO PATTERNS, because there are two different things here, and we want one of
# them.
#
# A PATH is always a bug: draugr-gateway/ or draugr-gateway\ (the sibling
# checkout), windows\ or ..\guest (its directory layout, which Draugr does not
# share), C:\Code (this machine). Each of those works only here. The port of 2b
# found one of each, in lib/forge/layer.ps1 and lib/forge/guest.ps1.
#
# A MENTION is attribution, on purpose. The header of provision.ps1 says which
# gateway file each test came from, because a test with no source is only a
# claim. Thus a bare mention is a bug only where a USER reads it: in code and in
# strings, not in a comment. That caught guest.ps1 when it told somebody to "see
# draugr-gateway" for a key that Draugr generates itself.
@test "stage 2b: no file points at the gateway checkout or a one-machine path" {
    local f hits
    for f in "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/guest/*.ps1; do
        hits=$(grep -n 'draugr-gateway[/\]\|windows\\\|\.\.\\guest\|C:\\Code' "$f" || :)
        [ -z "$hits" ] || { printf 'PATH in %s:\n%s\n' "$f" "$hits" >&2; return 1; }
    done
}

@test "stage 2b: the gateway is named in comments only, never to a user" {
    local f hits
    for f in "$DR_ROOT"/lib/forge/*.ps1 "$DR_ROOT"/lib/forge/guest/*.ps1; do
        # All except comment lines. A line whose first non-blank character is #
        # is a comment. Each other line that says draugr-gateway can reach a
        # reader. ^[0-9]*: and not :[0-9]*:. With ONE file, grep prints
        # "line:text", with no filename. Thus a pattern for the three-field form
        # matches nothing, and each comment is reported as visible to a user.
        # This test showed it, when it failed on a comment.
        hits=$(grep -n 'draugr-gateway' "$f" | grep -v '^[0-9]*: *#' || :)
        [ -z "$hits" ] || { printf 'user-visible in %s:\n%s\n' "$f" "$hits" >&2; return 1; }
    done
}

# The host-side pair has no install- prefix. In Draugr, that prefix means "runs
# in the guest", in lib/forge/guest/. With the right name in the wrong place,
# the next person copies the file to the wrong side.
@test "stage 2b: install- means the guest, and the host pair does not claim it" {
    [ ! -f "$DR_ROOT/lib/forge/install-screen-access.ps1" ]
    [ ! -f "$DR_ROOT/lib/forge/install-vault-access.ps1" ]
    local f
    for f in "$DR_ROOT"/lib/forge/*.ps1; do
        case "$(basename "$f")" in
            install-*) printf 'host-side script with a guest-side name: %s\n' "$f" >&2
                       return 1 ;;
        esac
    done
    # And each says where it runs, in its first six lines, because that is the
    # question.
    grep -Fq 'Run this on the Windows host.' "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q 'Run on the Windows host' "$DR_ROOT/lib/forge/vault-access.ps1"
}

# Each .ps1 call that a person can copy from a comment has the prefix. Without
# it, the line fails on a stock Windows, with an execution-policy error that
# looks like a broken script.
@test "stage 2b: the .ps1 lines in the new files are copy-pasteable" {
    local f bad
    for f in "$DR_ROOT"/lib/forge/screen-access.ps1 "$DR_ROOT"/lib/forge/vault-access.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-msys2.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-base-tools.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-automation.ps1 \
             "$DR_ROOT"/lib/forge/guest/install-vscode.ps1 \
             "$DR_ROOT"/lib/forge/guest/mount-vault.ps1; do
        # A comment line that runs a .ps1 by path, and does NOT have
        # -ExecutionPolicy Bypass.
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
    # The two host-side ones are CALLED, not copied. They run here, and reach
    # in.
    grep -q "Join-Path \$PSScriptRoot 'screen-access.ps1'" "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Join-Path \$PSScriptRoot 'vault-access.ps1'" "$DR_ROOT/lib/forge/provision.ps1"
    # THOSE two push install-screen-server.ps1 and mount-vault.ps1, not
    # provision.
    grep -q "guest.install-screen-server.ps1" "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q "guest.mount-vault.ps1" "$DR_ROOT/lib/forge/vault-access.ps1"
}

@test "stage 2b: every phase name provision reports is one dr-layer can skip" {
    local phase
    # Phase '<name>' makes the summary rows, so this is the list that a person
    # sees.
    while read -r phase; do
        case "$phase" in
            # Cannot be skipped BY DESIGN, each for its own reason:
            #   create     phase 0. Whether --iso was given decides it. A --skip-create
            #              is a second switch for one question.
            #   egress     the proof that makes all below it possible.
            #   ssh keys   the own half of the host. It generates them.
            #   netfx3     the placeholder of stage 2c. --skip-netfx is refused, with its name.
            create|egress|'ssh keys'|netfx3) continue ;;
        esac
        # The front end spells two of them differently from the summary, on
        # purpose.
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

# --- the four decisions, in the code ------------------------------------------------------

# This prevents a UAC prompt after an hour of an unattended run. The default is
# the important part, so it is asserted from both ends. provision gives
# -SkipHostViewer unless asked, and screen-access still obeys that switch.
@test "stage 2b: the host viewer is off unless -InstallViewer" {
    grep -q 'if (-not \$InstallViewer) { \$a.SkipHostViewer = \$true }' \
        "$DR_ROOT/lib/forge/provision.ps1"
    grep -q '\[switch\]\$SkipHostViewer' "$DR_ROOT/lib/forge/screen-access.ps1"
    grep -q 'if (-not \$SkipHostViewer)' "$DR_ROOT/lib/forge/screen-access.ps1"
}

# The vault phase reboots the guest, so it must ask first. post-up skips the
# share in TWO cases, and that is the full test. No vault directory (no listener
# on 18445, because the generator publishes it only with a vault). No share
# password on the host (published, it answers, but nothing is behind it).
@test "stage 2b: the vault phase checks both ways the share can be absent" {
    grep -q 'LocalPort 18445' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Phase 'vault' 'no vault served'" "$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'draugr_vault_smb.pass' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q "Phase 'vault' 'no share password'" "$DR_ROOT/lib/forge/provision.ps1"
}

# AND THE PORT MUST HAVE A MEANING. That makes the test above useful. The
# publisher binds a published port. Thus an 18445 that is always there answers
# on a gateway with no share, and the phase believes it.
@test "stage 2b: the gateway publishes 18445 only when it serves a vault" {
    grep -q 'DRAUGR_WIN_PUBLISH="@PORTS@"' "$DR_ROOT/share/gateway.example/draugr.conf.in"
    # 18445 must not be a literal in the template now. That is the bug.
    ! grep -q '18445:445' "$DR_ROOT/share/gateway.example/draugr.conf.in" || return 1
    grep -q "ports=\"\$ports 127.0.0.1:18445:445\"" "$DR_ROOT/lib/forge/common.sh"
}

# The MSI cache must not go into the repository. A mound can read the content
# of a checkout, and git must then ignore it.
@test "stage 2b: the pinned MSI is cached outside the repository" {
    grep -q 'CacheDir = "\$env:LOCALAPPDATA' "$DR_ROOT/lib/forge/screen-access.ps1"
    ! grep -q "CacheDir = (Join-Path" "$DR_ROOT/lib/forge/screen-access.ps1"
}

# The own bearer token of the guest stays in the guest. install-automation says
# so where a person who wants to copy it reads it. That sentence is necessary,
# not decoration.
@test "stage 2b: the automation token is not to be copied into the repository" {
    grep -q 'Keep the token out of the repository' "$DR_ROOT/lib/forge/guest/install-automation.ps1"
}

# lib/forge/tunnel.ps1 forwards to 8765. A --mcp-port flag lets somebody move
# the server away from the tunnel that reaches it. Thus there is none, on
# purpose.
@test "stage 2b: the MCP port is not a dr-layer flag" {
    ! grep -q -- '--mcp-port' "$DR_ROOT/bin/dr-layer" || return 1
    grep -q '\[int\]\$McpPort = 8765' "$DR_ROOT/lib/forge/provision.ps1"
    # Given to BOTH the automation phase and the manifest, so that the two
    # cannot drift.
    grep -q -- '-Port \$McpPort' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q -- '-McpPort \$McpPort' "$DR_ROOT/lib/forge/provision.ps1"
}

# Forty identical lines in two files. Both must say so. If not, the next person
# changes one.
@test "stage 2b: both copies of the PATH helper match and reference each other" {
    grep -Fq 'update the copy in install-automation.ps1' \
        "$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
    grep -q 'Keep this helper and install-base-tools.ps1 in sync' \
        "$DR_ROOT/lib/forge/guest/install-automation.ps1"
    # And they really are identical, except that one line. A drift here gives a
    # guest where one PATH entry goes to a different place from the other.
    local a b
    a=$(sed -n '/^function Add-ToMachinePath/,/^}/p' "$DR_ROOT/lib/forge/guest/install-base-tools.ps1")
    b=$(sed -n '/^function Add-ToMachinePath/,/^}/p' "$DR_ROOT/lib/forge/guest/install-automation.ps1")
    [ -n "$a" ]
    [ "$a" = "$b" ]
}

# --- what the live run found -------------------------------------------------
#
# NO test was able to catch these. They need a guest, an ssh hop, and the
# specific launch context of bin/dr-layer. The suite was ALL GREEN, 936 of 936,
# while each guest-side phase failed and reported ok. This file CAN test that
# the fixes stay. That is the useful half.

# The path must reach the guest with no damage. Plain " quotes lose their
# backslashes when WSL starts provision.ps1 (docs/FORGE.md, the technique
# notes). Thus there must be no quotes around it. The path is always
# C:\Windows\Temp\<name>, and needs none.
#
# THE WRAPPER MOVED, and that is the point of this version of the test.
# init.ps1 had its own copy of this call WITHOUT the `if exist` guard, so the
# weaker one can run a stale script and report its result. There is one
# wrapper now, in guestexec.ps1, and neither caller builds its own.
@test "live 2026-10-26: the remote path is sent unquoted" {
    local ps="$DR_ROOT/lib/forge/guestexec.ps1"
    grep -q 'if exist \$Remote ' "$ps"
    # The exact form that lost the backslashes must not come back.
    ! grep -q -- '-File `"\$Remote`"' "$ps" || return 1
    ! grep -q -- '-File "\$Remote"' "$ps" || return 1
    local f
    for f in provision.ps1 init.ps1; do
        grep -q 'Get-GuestRunCommand' "$DR_ROOT/lib/forge/$f"
        # A second copy of the command is how the two drifted apart.
        ! grep -q 'if exist ' "$DR_ROOT/lib/forge/$f" || return 1
    done
}

# A FAILED COPY MUST NOT RUN THE DESTINATION. The remote path is fixed
# (C:\Windows\Temp\<name>), so a copy that failed leaves whatever an earlier
# run of any VM left there. init.ps1 discarded the status of scp and ran it.
@test "init.ps1 does not run a guest script whose copy failed" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'the copy of \$Name into the guest failed' "$ps"

    # AND THE THREE DATA FILES, which the scripts above read as an argument from
    # the same fixed directory. Two of them AUTHORIZE A PUBLIC KEY: a copy whose
    # status nobody read can hand install-tunnel-key.ps1 or authorize-key.ps1
    # the .pub of an earlier run, or of another VM, and the phase then reports
    # 'permitopen set'. The cmd.exe wrapper cannot see those, because a data
    # file is not run.
    run bash -c "grep -c 'the copy of .* into the guest failed' '$ps'"
    [ "$output" -ge 4 ]

    # The form that threw the status away must not come back. Copy-ToGuest
    # RETURNS it for the caller to read, and all three callers assigned it to
    # $null. Comments are removed first, because the fixes explain that.
    run bash -c "grep -vE '^[[:space:]]*#' '$ps' | grep -F 'null = Copy-ToGuest'"
    [ -z "$output" ]
}

# `powershell -File <missing>` exits 0. Thus absence needs its own code. If not,
# a script that never ran looks like a phase that worked. That gave fourteen
# green rows for fourteen failures.
@test "live 2026-10-26: a guest script that never arrived cannot report success" {
    grep -q 'exit /b 127' "$DR_ROOT/lib/forge/guestexec.ps1"
    # Thrown, not returned. A return adds a code to fourteen call sites that
    # each judge \$rc differently, and one of them gets it wrong.
    grep -Fq 'the guest could not find $remote' "$DR_ROOT/lib/forge/provision.ps1"
    grep -Fq '$Name did not run. Provisioning stopped here.' "$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'if (\$rc -eq 127)' "$DR_ROOT/lib/forge/provision.ps1"
    # init.ps1 has no throw to catch, so it ends the run with its own Die.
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

# The PATH decision in one script broke a test in another. The comment that
# argues for the decision must name the binary that it cost.
@test "live 2026-10-26: the PATH block names curl among what it shadows" {
    grep -Fq 'MSYS2 curl.exe can hide' "$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
}

# A phase that prints what it WANTED, sees something else, and exits 0. That is
# the fourth of this shape in the port. A TEST on a guest six minutes old showed
# it. The script read IPv4=NoTraffic / LocalAccess, and printed "WANTED:
# IPv4=Internet and InternetAccess" directly below it. It did not compare the
# two, and returned success. Thus the summary said "windows online ok" above its
# own proof of the failure. Eight minutes later, the same guest, with no change,
# read the wanted pair. NLA evaluates again on its own clock. Thus the one read
# at the earliest moment is always pessimistic.
@test "live 2026-10-29: the online fiction is waited for and judged, not just printed" {
    local ws="$DR_ROOT/lib/forge/guest/install-windows-online.ps1"
    # Waited for, as phase 5 of provision already waits for the tunnel
    # forwards.
    grep -q 'foreach (\$i in 1..90)' "$ws"
    # And JUDGED: a verdict in both cases, not a WANTED line for the reader to
    # resolve.
    grep -q 'Windows reports IPv4=Internet and WinRT InternetAccess' "$ws"
    grep -q 'Windows still reports limited connectivity' "$ws"
    grep -q 'exit 4' "$ws"
}

# 4 must not stop the run. All was applied, and only the pair that Windows
# REPORTS is missing. That costs only the identity broker. Do not discard a base
# that is worth a finish. But it must also not be called ok.
@test "live 2026-10-29: not-online-looking is its own verdict, neither ok nor fatal" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'applied, but not online-looking yet' "$ps"
    grep -q 'elseif (\$rc -eq 4)' "$ps"
    # It continues: no exit in that branch, unlike the egress guard, which
    # stops.
    run grep -c 'exit 5' "$ps"
    [ "$status" -eq 0 ]
}

# --- what the components run found -------------------------------------------
# Five of seven phases worked the first time. Two did not, for unrelated
# reasons. A guest that already had the thing can never show either defect.

# THE GUARD THAT DID NOT SEE ABSENCE. install-shot.ps1 registered its task "only
# when absent", and asked schtasks. Under Stop, the stderr line of schtasks for
# a missing task became a terminating NativeCommandError. A TEST in the guest
# showed that the schtasks form threw, and the cmdlet returned $null. The fix is
# not a guard, but a better question.
@test "live 2026-10-29: the task is looked up with a cmdlet, not redirected schtasks" {
    local sh="$DR_ROOT/lib/forge/guest/install-shot.ps1"
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'Get-ScheduledTask -TaskName \$Name' "$sh"
    grep -q "Get-ScheduledTask -TaskName 'windows-mcp-server'" "$au"
    # And the form that threw is gone from both. A positive grep misses that
    # half.
    #
    # COMMENTS REMOVED FIRST, for a reason. Both fixes have a comment that names
    # the removed form. That is the purpose of the comment. Thus a plain grep
    # for it matches the explanation, and fails on a correct file. The own prose
    # of this suite broke it three times. A negative grep of source must read
    # code.
    run bash -c "grep -h 'schtasks /query' '$sh' '$au' | grep -vE '^[[:space:]]*#'"
    [ -z "$output" ]
}

# The rule, as a test, because three files each learned it alone, and the
# fourth then made the same mistake. A linter that nobody runs is not a rule.
# Thus its wiring is also asserted: the shared list in lint-comments.sh, and the
# CI step.
@test "live 2026-10-29: the native-stderr rule is a check, and it is wired in" {
    [ -x "$DR_ROOT/tests/lint-native-stderr.sh" ]
    grep -q 'lint-native-stderr.sh' "$DR_ROOT/tests/lint-comments.sh"
    grep -q 'lint-native-stderr.sh' "$DR_ROOT/.github/workflows/ci.yml"
    # It passes on this tree. Assert that, and do not assume it. The full reason
    # for it was that five sites did not.
    run "$DR_ROOT/tests/lint-native-stderr.sh"
    [ "$status" -eq 0 ]
}

# The same shape, for the same reason. This rule came from four red releases
# in a row, and tmp/predict-ci.sh cannot find it, because a race between
# tests needs real contention. So the wiring is asserted rather than trusted.
@test "the pkill-scope rule is a check, and it is wired in" {
    [ -x "$DR_ROOT/tests/lint-pkill-scope.sh" ]
    grep -q 'lint-pkill-scope.sh' "$DR_ROOT/tests/lint-comments.sh"
    grep -q 'lint-pkill-scope.sh' "$DR_ROOT/.github/workflows/ci.yml"
    # It passes on this tree. Assert that, and do not assume it.
    run "$DR_ROOT/tests/lint-pkill-scope.sh"
    [ "$status" -eq 0 ]
}

# AN INTERPRETER WITH NO PIN IS A BUILD THAT BREAKS ON THE SCHEDULE OF SOMEBODY
# ELSE. uv took 3.15.2, pyyaml had no cp315 wheel, and the install tried to
# compile it in a guest with no compiler.
@test "live 2026-10-29: CPython is pinned, and the pin reaches both installs" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q "\[string\]\$PythonVersion = '3.14'" "$au"
    # The interpreter, and the own venv of the tool. The venv picks its own,
    # unless told. That is what really built against 3.15.
    grep -q 'uv python install \$PythonVersion --default' "$au"
    grep -q 'uv tool install --quiet --python \$PythonVersion windows-mcp' "$au"
}

# Presence was the honest test while each python was enough. With a pin, it is a
# test that passes on the wrong interpreter. The failed run left a 3.15.2 shim.
# Thus this is the exact state that the next run must not accept.
@test "live 2026-10-29: the shim is checked by version, not by existing" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'if (\$shimVer -eq \$PythonVersion)' "$au"
    # Also after the install. The throw makes it a test, not a hope.
    grep -q "The pinned version is \$PythonVersion" "$au"
}

# --- the security review: a failure that reported itself as a result ---------
#
# These four come from a review of 0.9.0, and they are all the same defect in
# the forge PowerShell: a phase that could not prove its claim said nothing, or
# said it in yellow, and the run ended green. The behavior of the first two is
# executed in tests/forge-ps.bats and tests/forge-api.bats. What is asserted
# here is the wiring, which no mock can see.

# A ROW IN A TABLE THAT NOTHING READS IS NOT A RESULT. Each phase wrote
# `FAILED (<rc>)` into its row, and the script ended with `exit 0`. Thus
# `dr-forge init` answered "'<vm>' is set up. Re-running changes nothing" over a
# run in which the password logins stayed on and the restricted tunnel key
# never arrived.
@test "init.ps1: a phase that failed decides the exit code" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'function Add-FailedPhase' "$ps"
    # The security phase is the one that used to only warn. COMMENTS REMOVED
    # FIRST: a mutation run commented this call out, and a plain grep still
    # matched the commented line, so the test passed with the defect back. A
    # negative or a presence grep of source must read code.
    grep -vE '^[[:space:]]*#' "$ps" | grep -q "Add-FailedPhase 'sshd auth"
    grep -q 'if (\$script:failed.Count -gt 0)' "$ps"
    # 13 is the documented code, and bin/dr-forge already turns it into a
    # refusal that names the detail. A new code is silence again.
    grep -q 'exit 13' "$ps"
    grep -q '13) dr_die' "$DR_ROOT/bin/dr-forge"
}

# `-notmatch 'password'` passes a server that offers keyboard-interactive. The
# predicate and its reasoning are in sshauth.ps1, and forge-ps.bats runs it.
@test "init.ps1: keys-only is every method offered, not the absence of one word" {
    local ps="$DR_ROOT/lib/forge/init.ps1"
    grep -q 'Test-KeysOnlyList \$o' "$ps"
    # And the weaker test is gone from the code. Comments first: the comment
    # that explains the fix names the form it replaced, which is its purpose.
    ! grep -vE '^[[:space:]]*#' "$ps" | grep -qE "notmatch .password." || return 1
}

# EVERY RUN OWNS A DIRECTORY IN THE GUEST, and no caller builds a path from the
# fixed temp directory any more. That fixed destination was the premise of the
# whole stale-file problem: a copy that failed left an older file under the name
# the run was about to use, and two of those files are public keys that a guest
# script then authorizes.
@test "the forge scripts stage into a directory the run owns, not a fixed one" {
    local f
    for f in init.ps1 provision.ps1 vm.ps1; do
        # The forbidden thing is BUILDING a guest path from the fixed directory:
        # the literal, then a variable. Comments are removed first, because they
        # keep the history of why this changed, and a message that merely names
        # C:\Windows\Temp is not a path being built.
        run bash -c "grep -vE '^[[:space:]]*#' '$DR_ROOT/lib/forge/$f' | grep -E 'C:.Windows.Temp.\\\$'"
        [ -z "$output" ]
        # And each of them gets the directory from the one place that makes it.
        grep -q 'New-GuestRunDir' "$DR_ROOT/lib/forge/$f"
    done
    # guestexec.ps1 is that one place, and the only file that spells it out.
    grep -q 'C:.Windows.Temp' "$DR_ROOT/lib/forge/guestexec.ps1"
    # The cleanup is the directory. A list of names is a second place to keep in
    # step with the copies, and the list of init.ps1 had fallen out of step.
    #
    # ALL THREE REMOVE THEIR OWN. provision.ps1 is the one that seals a layer,
    # so a directory it leaves behind is in the image forever: a look inside
    # layer-0 found the staged write-manifest.ps1 of the run that built it,
    # under a name that a later run copies in again.
    for f in init.ps1 provision.ps1 vm.ps1; do
        grep -q 'Get-GuestRmdirCommand' "$DR_ROOT/lib/forge/$f"
    done
}

# A NAME THAT BECOMES A RECURSIVE DELETE. `drop` did `Join-Path $Root $Name`
# on a bare [string] and removed what it found, so `..\..\x` left the store and
# `.` selected the root. The predicates are executed in forge-ps.bats. What
# this test can say is that the verb which deletes actually calls them, and
# that is worth saying, because the verb itself needs Hyper-V and a closed
# AppSandbox to run at all.
@test "layer.ps1: drop asks for a name, a place and a marker before it deletes" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # The predicates come from the file that forge-ps.bats can dot-source.
    grep -q "layerpath.ps1" "$ps"
    # One chokepoint for every verb that takes a name, and the deleting verb
    # asks again for itself.
    [ "$(grep -cE '^[[:space:]]*if \(.*Test-LayerName' "$ps")" -ge 2 ]
    # The place: canonical, strictly inside -Root, no reparse point.
    grep -q 'Test-UnderRoot \$dir \$Root' "$ps"
    # The marker: a layer has a disk and a layer.json beside it. An existing
    # directory is not a layer.
    grep -q "Join-Path \$dir 'layer.json'" "$ps"
}

# An enumeration that FAILED is not an enumeration that found nothing, and
# the answer "no stray disks in there" is what leads to Remove-Item -Recurse.
@test "layer.ps1: adopt does not read a failed listing as an empty folder" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'ErrorVariable strayErr' "$ps"
    grep -q 'strayErr.Count' "$ps"
    # -Force, or a HIDDEN .vhdx is not listed and the folder looks empty.
    grep -qE 'Get-ChildItem \$old -Recurse -Force' "$ps"
    # And never the root: the header of that file warns that a VM built inside
    # the layer store is one delete from taking every layer with it.
    grep -q 'isRootish' "$ps"
}

# "The disk is gone" is not "nothing here matters". adopt removed the VM folder
# whole as long as no .vhdx was left in it, so a note or a build output that
# somebody had put beside the VM went with it, unnamed. Source assertions: the
# verb needs Hyper-V and a closed AppSandbox, so only a real adopt can run it.
@test "layer.ps1: adopt removes only what the forge itself leaves behind" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # The allowlist, by name. These four are what AppSandbox leaves next to a
    # VM, measured on the layer store of this machine.
    grep -qF "ownArtifacts = @('vm.vmgs', 'vm.vmrs', 'vm_state.json', 'snapshots')" "$ps"
    # Anything else means the folder stays and the extra entries are named.
    grep -q 'foreign.Count' "$ps"
    # A CHECKPOINT disk is a disk. `-Filter *.vhdx` does not match .avhdx, so
    # the test is on the extension and both are listed.
    grep -qF "Extension -in '.vhdx', '.avhdx'" "$ps"
}

@test "the forge scripts share one four-answer VM state, and keep no boolean copy" {
    local f
    for f in vm.ps1 snap.ps1 rm.ps1; do
        grep -q 'vmstate.ps1' "$DR_ROOT/lib/forge/$f"
    done
    # The two-answer function is gone from the files that had it. Comments are
    # removed first, because vmstate.ps1 quotes it to say why it exists.
    run bash -c "grep -rn 'function Test-Running' '$DR_ROOT/lib/forge'/*.ps1 | grep -vE ':[0-9]+:[[:space:]]*#'"
    [ -z "$output" ]
}

# A WARNING IS NOT A FINDING. Only an ANSWERED request marked the auth phase
# bad. A timeout, a 500 and a refused connection each printed a yellow
# "(expected 401)" and the run still ended in "automation ready", with the
# claim "only the token protects the desktop" resting on nothing.
@test "install-automation.ps1: the token test needs a 401, and a control that is not one" {
    local au="$DR_ROOT/lib/forge/guest/install-automation.ps1"
    grep -q 'function Get-McpProbeStatus' "$au"
    grep -q 'if (\$noToken -eq 401)' "$au"
    grep -q "bad += 'auth'" "$au"
    # The control: with the token the answer must NOT be 401, or a server that
    # refuses everyone proves its own security by being broken.
    grep -q 'if (\$withToken -eq 401)' "$au"
    grep -q "bad += 'auth control'" "$au"
}

# `git --version | head -1` for a git that does not exist prints
# "bash: line 1: git: command not found": a non-empty first line, which was the
# whole test. It was printed in the column where a version belongs.
@test "install-base-tools.ps1: a tool is proved by command -v, not by printing something" {
    local bt="$DR_ROOT/lib/forge/guest/install-base-tools.ps1"
    grep -q 'command -v \$bin >/dev/null 2>&1 && echo DRAUGR_FOUND' "$bt"
    grep -q 'DRAUGR_FOUND' "$bt"
    # And the package install is judged by the status of pacman, not by its words.
    grep -q '\$script:rc = \$LASTEXITCODE' "$bt"
    grep -q 'were not installed' "$bt"
}

@test "install-msys2.ps1: the sync is judged by pacman's status, not by a grep for 'error'" {
    local ms="$DR_ROOT/lib/forge/guest/install-msys2.ps1"
    grep -q '\$script:rc = \$LASTEXITCODE' "$ms"
    grep -q 'the first package sync failed on its second pass' "$ms"
    # The first pass can legitimately end non-zero, because it can update
    # pacman itself and stop. That is why there are two passes.
    grep -Fq 'Starting pass 2.' "$ms"
}

# A TEST BELOW THE REBOOT THAT MAKES ITS ANSWER TRUE. The order is the defect,
# so this asserts the order. Line numbers, because nothing else can say
# "before".
@test "live 2026-10-29: EnableLinkedConnections is read before the reboot" {
    local va="$DR_ROOT/lib/forge/vault-access.ps1"
    local read_at reboot_at
    # Comments excluded. The comment that explains this fix QUOTES the reboot
    # command, and is above the read. Thus the prose alone reports the defect as
    # still present.
    read_at=$(grep -nE 'elcQuery = ' "$va" | grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    reboot_at=$(grep -nE 'shutdown /r /t 0' "$va" | grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1)
    [ -n "$read_at" ]
    [ -n "$reboot_at" ]
    [ "$read_at" -lt "$reboot_at" ]
}

# '' means "the question did not reach the guest", not "not set". A report of
# the first as the second made a reader fix a value that was already correct. A
# test that cannot pass.
@test "live 2026-10-29: an unreadable answer is its own case, not a missing value" {
    local va="$DR_ROOT/lib/forge/vault-access.ps1"
    grep -q 'if (-not \$elc) {' "$va"
    grep -q 'could not read EnableLinkedConnections from the guest' "$va"
    grep -q 'could not tell whether Explorer can see the mapped drives' "$va"
    # And the real negative still has its own branch, which shows the value.
    grep -q "elseif (\$elc -ne '1')" "$va"
}

# --- 2c: .NET 3.5, the one phase that is off unless you ask for it ------------------------

@test "dr-layer provision: --netfx becomes a Windows path" {
    run dr-layer provision base --netfx /mnt/d/iso/sxs --skip-gateway
    [ "$status" -eq 0 ]
    [[ "$(sent)" == *'-NetFxSource D:\iso\sxs'* ]]
}

# The default is the full decision. A base with no .NET 3.5 is the normal case,
# because its payload is a cab that only a person can take from an ISO.
@test "dr-layer provision: nothing is sent for .NET 3.5 unless --netfx is given" {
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

# ONE FLAG, NOT TWO. --skip-netfx is a second switch for a decision of --netfx.
# Two switches for one decision can be different. The refusal must say which
# flag is the real one. If not, it reads only as "unsupported".
@test "dr-layer provision: --skip-netfx is refused, naming --netfx as the switch" {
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

# netfx must NOT be in the phase list. There, --skip-netfx is accepted again,
# and this stage decided against that shape.
@test "dr-layer provision: netfx is not in the skippable phase list" {
    run dr-layer provision base --skip-nonsense
    [ "$status" -eq 1 ]
    [[ "$output" == *"is not a phase"* ]]
    [[ "$output" != *"netfx"* ]]
}

# --- 2c in the PowerShell, as far as grep can see it ---------------------------------------

@test "stage 2c: the payload is checked before phase 0, not after phase 11" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    # The test is in the preconditions, so its line number is below the heading
    # of phase 0.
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

# The cab goes in from the HOST. Only that lets the test happen at the start.
# The guest cannot reach the vault until phase 11 installs a credential and
# reboots it.
@test "stage 2c: the cab is pushed into the guest, not fetched from the vault" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -q 'Copy-ToGuest @(\$netFxCab.FullName)' "$ps"
    grep -q -- '-Source \$(\$sxs' "$ps"
    # -Share is the vault route of the guest script, and provision must not use
    # it.
    ! grep -q -- '-Share ' "$ps" || return 1
    # And the guest script still HAS that route, for a person who runs it by
    # hand.
    grep -q "Share    = '\\\\\\\\127.0.0.1\\\\vault'" \
        "$DR_ROOT/lib/forge/guest/install-netfx3.ps1"
}

@test "stage 2c: a failure is reported rather than thrown away with the base" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    # 'not requested' is the off case, and the summary SAYS it. With a silently
    # absent row, somebody later asks why Windows wanted .NET 3.5.
    grep -q "Phase 'netfx3' 'not requested'" "$ps"
    # Exit 2 of the guest script is "no payload where I was told to look". After
    # the precondition, that can only mean that the copy did not arrive.
    # Different from a DISM failure.
    grep -q 'the cab did not arrive in the guest' "$ps"
}

# Before, the code trusted a --netfx that pointed at the WRONG FILE. The file
# was pushed, the guest found no *netfx3*.cab beside it, and exited 2. The
# summary said "the cab did not arrive in the guest" about a file that arrived.
# Now this side tests the name.
@test "stage 2c: a file that is not a cab is refused here, not mistaken for a lost copy" {
    local ps="$DR_ROOT/lib/forge/provision.ps1"
    grep -q "if (\$f.Name -like '\*netfx3\*.cab')" "$ps"
    grep -Fq 'The file name does not match *netfx3*.cab' "$ps"
}

# --- U05: a scan is bounded by where it looks ---------------------------------------------
#
# `thaw` and `drop` refuse to touch a layer that another layer differences from,
# and both learned about children by scanning three places. A child outside all
# three was invisible, and the two verbs then did the one thing the guard exists
# to prevent. The decisions are executed in forge-ps.bats against a mocked
# Get-VHD. What these say is that the verbs CALL them, which is worth saying
# because each verb needs Hyper-V, elevation and a closed AppSandbox to run.

# --- the PowerShell half of `set`, and the wide resolve ----------------------
#
# COMMENTS ARE REMOVED FIRST in each of these. The prose of a fix has passed the
# test of the fix five times in this project, and the comments below these very
# lines name every string they look for.

# THE BOTH-RECORDS RULE. The VM block is what AppSandbox reads now; layer.json
# is what `thaw` builds the next block from. A value written to only one of them
# is reverted by an unrelated later command: the worst shape of bug this area
# can have.
#
# layer.json FIRST, because a failure in the middle must not leave a VM block
# that no later thaw can reproduce.
@test "layer.ps1: set writes both records, and layer.json before the block" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" blk sl wl
    blk=$(sed -n "/Mode -eq 'set'/,\$p" "$ps" | grep -vE '^[[:space:]]*#')
    printf '%s\n' "$blk" | grep -qF 'Save-LayerInfo'
    printf '%s\n' "$blk" | grep -qF 'Write-Cfg'
    sl=$(printf '%s\n' "$blk" | grep -nF 'Save-LayerInfo' | head -1 | cut -d: -f1)
    wl=$(printf '%s\n' "$blk" | grep -nF 'Write-Cfg' | head -1 | cut -d: -f1)
    [ -n "$sl" ] && [ -n "$wl" ]
    [ "$sl" -lt "$wl" ]
}

# THE WRITE RUNS ELEVATED. layer.ps1 re-launches itself for the VHD cmdlets,
# and [IO.File]::WriteAllText follows a symbolic link like any other path, so a
# link left at that name sends an administrator's write wherever it points. The
# security review found this on the `set` path, which is new.
#
# LINE NUMBERS, not a comment that says "first": an order a comment claims is
# not an order. And the READ is checked too, because layer.json is what decides
# the GpuMode and NetworkMode a new layer inherits, so its content decides what
# the layer becomes.
@test "layer.ps1: the metadata file is checked before the elevated write, and on the read" {
    # COMMENTS OUT FIRST, and the function body only. Both names appear in the
    # prose above the code, and the first run of this test compared two comment
    # lines to each other: docs/HACKING.md has the rule, and this is the sixth
    # time the prose of a fix passed the test of the fix.
    #
    # ASKED, AND ACTED ON. The second version of this test counted the calls and
    # compared line numbers, and a mutation that left the question in place and
    # turned `if ($bad)` into `if ($false)` passed it. A check whose answer is
    # thrown away is not a check.
    local p="$DR_ROOT/lib/forge/layer.ps1" blk ask act write
    blk=$(sed -n '/^function Save-LayerInfo/,/^}/p' "$p" | grep -vE '^[[:space:]]*#')
    ask=$(printf '%s\n' "$blk" | grep -nF '$bad = Get-MetadataFileProblem' | head -1 | cut -d: -f1)
    act=$(printf '%s\n' "$blk" | grep -nF 'if ($bad) {' | head -1 | cut -d: -f1)
    write=$(printf '%s\n' "$blk" | grep -nF 'WriteAllText' | head -1 | cut -d: -f1)
    [ -n "$ask" ] && [ -n "$act" ] && [ -n "$write" ]
    [ "$ask" -lt "$act" ]
    [ "$act" -lt "$write" ]
    # The refusal leaves, rather than printing and carrying on into the write.
    printf '%s\n' "$blk" | grep -qF 'exit 22'

    # The read asks, acts, and answers "no record".
    blk=$(sed -n '/^function Read-LayerInfo/,/^}/p' "$p" | grep -vE '^[[:space:]]*#')
    printf '%s\n' "$blk" | grep -qF '$bad = Get-MetadataFileProblem'
    printf '%s\n' "$blk" | grep -qF 'if ($bad) {'
    printf '%s\n' "$blk" | grep -qF 'return $null'

    # Save-LayerInfo and Read-LayerInfo, one each, and nowhere else.
    [ "$(grep -vE '^[[:space:]]*#' "$p" | grep -cF 'Get-MetadataFileProblem')" -eq 2 ]

    # And the answer is about a reparse point, not merely about existence.
    grep -vE '^[[:space:]]*#' "$DR_ROOT/lib/forge/layerpath.ps1" \
        | grep -qF 'Test-ReparsePoint $p'
}

# HddGB IS REFUSED, not accepted and ignored. It can only grow, `thaw` takes the
# capacity from the real disk rather than from the record, and the API's `edit`
# does not accept it. Growing a disk is a separate feature.
@test "layer.ps1: set never writes HddGB" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" blk
    blk=$(sed -n "/Mode -eq 'set'/,\$p" "$ps" | grep -vE '^[[:space:]]*#')
    ! printf '%s\n' "$blk" | grep -q 'HddGB' || return 1
}

# THE OVERRIDE GOES INTO $src, which is what makes one assignment reach both
# writers. Save-LayerInfo and New-VmBlock are built from that one block.
#
# head -1 is the occurrence in `new`: it comes before `set` in the file, and
# `set` has its own pair further down.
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

# READING RESOLVES ACROSS STORES; DELETING DOES NOT. -Root is recorded nowhere,
# so a layer made with --root elsewhere was invisible to every later verb. But
# `drop` removes a directory, so widening what a bare name can reach there is
# wrong, and it keeps building its own path from -Root.
@test "layer.ps1: the wide resolve serves the readers, and drop keeps its own path" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" code dropblk
    code=$(grep -vE '^[[:space:]]*#' "$ps")
    printf '%s\n' "$code" | grep -qF '$parentDisk = Resolve-LayerDiskWide $Parent'
    printf '%s\n' "$code" | grep -qF '$disk = Resolve-LayerDiskWide $Name'
    # thaw and set both canonicalise it, and nothing else does.
    [ "$(printf '%s\n' "$code" | grep -cF 'Get-FullPath (Resolve-LayerDiskWide $Name)')" -eq 2 ]
    printf '%s\n' "$code" | grep -qF '$dir = Join-Path $Root $Name'
    dropblk=$(printf '%s\n' "$code" | sed -n "/Mode -eq 'drop'/,/Mode -eq 'set'/p")
    [ -n "$dropblk" ]
    ! printf '%s\n' "$dropblk" | grep -qF 'Resolve-LayerDiskWide' || return 1
}

# AMBIGUITY IS A REFUSAL. Two stores can hold a layer of the same name, and
# picking one would write to a disk on another drive -- the failure the wide
# resolve exists to prevent. A store that could not be listed is a third answer:
# "cannot tell", not "not found".
@test "layer.ps1: a name in two stores is refused, and an unreadable store is not an empty one" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" fn
    fn=$(sed -n '/^function Resolve-LayerDiskWide/,/^}/p' "$ps" | grep -vE '^[[:space:]]*#')
    [ -n "$fn" ]
    printf '%s\n' "$fn" | grep -qF 'Count -gt 1'
    printf '%s\n' "$fn" | grep -qF 'exit 20'
    printf '%s\n' "$fn" | grep -qF 'cand.Errors'
}

@test "layer.ps1: thaw and drop ask the one guard that knows about the index" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    # The decisions come from the file that forge-ps.bats can dot-source.
    grep -q "parents.ps1" "$ps"
    # Both verbs, and nothing else, ask it. Two calls: thaw and drop.
    [ "$(grep -c 'Get-LayerGuard \$disk' "$ps")" -eq 2 ]
    # And both decide on the merged answer, not on the scan alone.
    [ "$(grep -c 'if (\$guard.Blocks)' "$ps")" -eq 2 ]
    # The scan-only guard is GONE, rather than left beside the new one for
    # somebody to call by mistake.
    ! grep -q 'Get-LayerChildren' "$ps" || return 1
}

# A scan that cannot see a child is the finding. A scan that cannot see a child
# AND says "children none" is the bug. `drop` deletes a directory recursively,
# so "I could not tell" has to cost the command and not the disk, and unlike
# `thaw` it has no -Force to get past that.
@test "layer.ps1: drop has no way past the child guard" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -qF 'if ($guard.Blocks) { exit 20 }' "$ps"
    # thaw is the one that is allowed to proceed, and only on an explicit -Force.
    grep -q 'if (-not \$Force) { exit 20 }' "$ps"
}

# THE RECORD IS WRITTEN WHERE THE EDGE IS MADE. Nothing else knows about it: a
# later scan finds this child only if it happens to land in a place the scan
# looks at.
@test "layer.ps1: new records the parent reference, before the -KeepRegistered exit" {
    local ps="$DR_ROOT/lib/forge/layer.ps1" rec keep
    grep -qF 'Add-ParentRecord -Child $disk -Parent $parentDisk' "$ps"
    # BEFORE the early return for -KeepRegistered, which is the flag that
    # leaves a child in no layer store and in no vms.cfg, the one case the
    # scan cannot reach at all.
    rec=$(grep -n 'Add-ParentRecord -Child \$disk' "$ps" | cut -d: -f1)
    keep=$(grep -n 'if (\$KeepRegistered)' "$ps" | cut -d: -f1)
    [ -n "$rec" ] && [ -n "$keep" ]
    [ "$rec" -lt "$keep" ]
    # A disk that exists and was not recorded is said out loud. Silence there
    # leaves the scan as the only guard, with nothing to show it.
    grep -q 'the parent reference was NOT recorded' "$ps"
}

# A record of a disk that no longer exists is reported as stale by every
# later guard, and a path that something re-creates is a different layer with
# the same name.
@test "layer.ps1: drop forgets the record of the layer it removed" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -qF 'Remove-ParentRecords -Children @($disk)' "$ps"
    # And both verbs prune what the guard PROVED stale, never under -WhatIfOnly,
    # which writes nothing anywhere.
    [ "$(grep -c 'Remove-ParentRecords -Children \$guard.Prunable' "$ps")" -eq 2 ]
    [ "$(grep -c 'Prunable).Count -and -not \$WhatIfOnly' "$ps")" -eq 2 ]
}

# A LISTING THAT FAILED IS NOT A LISTING THAT FOUND NOTHING, the same bug
# `adopt` had with its stray-disk listing, in the function whose whole job is to
# find every child.
@test "layer.ps1: a layer store that could not be listed is not an empty one" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'ErrorVariable listErr' "$ps"
    grep -q 'listErr).Count' "$ps"
    # And it reaches the guard, which turns it into a refusal.
    grep -q 'ScanErrors \$cand.Errors' "$ps"
}

# The index decides whether a layer verb refuses, so a corrupt one locks both
# verbs. `list` is the verb that can show it without elevation, which is what
# makes that recoverable rather than a mystery.
@test "layer.ps1: list reports the recorded parent references" {
    local ps="$DR_ROOT/lib/forge/layer.ps1"
    grep -q 'Read-ParentIndex -Index \$script:parentIndex' "$ps"
    grep -q 'recorded parent references' "$ps"
    # The way out is named where it is needed, in both places: the index only
    # ever ADDS a refusal, so deleting it is safe and the scan still runs.
    [ "$(grep -c 'only ever ADDS a refusal' "$ps")" -ge 2 ]
}
