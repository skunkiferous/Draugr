# lib/forge/sizing.ps1: how much RAM and how many cores a forge VM may have.
#
# ==> YOU DO NOT TYPE THIS. layer.ps1 and provision.ps1 dot-source it. <==
#
# WHY IT IS A FILE OF ITS OWN. These rules were three lines inside
# provision.ps1, the only place that could set a size. Two more callers exist
# now -- `dr-layer new` and `dr-layer set` -- and three copies of a rule like
# "the API refuses an odd number of megabytes" is how the two .gitignore lists
# in dr-init drifted apart until one of them was missing an entry.
#
# NOT IN vmscfg.ps1, although that file is where the plan put it. vmscfg.ps1
# says in its own header that it is a workaround, and that the fix is to DELETE
# it if PR #199 is merged. These rules are about the AppSandbox API and survive
# that deletion. They also belong to no file format.
#
# It is here, and not inside layer.ps1, so that a test can run it: layer.ps1 has
# a param block and top-level code, so dot-sourcing it RUNS it. layerpath.ps1,
# vmstate.ps1 and sshauth.ps1 were split out for the same reason, and
# tests/forge-ps.bats executes all of them under the real powershell.exe.
#
# IT PRINTS NOTHING AND EXITS NOTHING. It answers, and each caller says it in
# its own voice: provision.ps1, layer.ps1 and the mock in the tests all have
# their own Note/Warn/Fail. A function that both decides and prints cannot be
# tested by its answer.

# The RAM of this machine, in megabytes, or 0 when it cannot be read.
#
# FROM WINDOWS, NOT FROM THE APPSANDBOX API. The API reports hostRamMb, and
# provision.ps1 used that, but the API needs the daemon UP while every verb of
# dr-layer except provision needs it DOWN. Win32_ComputerSystem answers either
# way, so one source serves all three callers.
#
# 0 IS "I DO NOT KNOW", and a caller must not warn on it. A missing figure is
# not a small figure, and a warning computed from one reads as a measurement.
function Get-HostRamMb {
    try {
        $b = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
        if ($b) { return [int][math]::Round($b / 1MB) }
    } catch { }
    0
}

# Test-VmSizing: the value to use, or the reason it is refused.
#
#   .Ram     the RAM to write, after rounding. 0 when none was asked for
#   .Cores   the cores to write. 0 when none was asked for
#   .Refuse  a sentence, or '' when the sizing is usable
#   .Notes   what was changed and why. Zero or more
#   .Warn    what is allowed and probably wrong. Zero or more
#
# 0 MEANS "NOT GIVEN" for both numbers, and nothing is judged. `dr-layer new`
# and `dr-layer set` forward only the flags that were typed, so a layer keeps
# the value it inherited unless somebody names a new one. provision.ps1 has
# defaults, so it always gives both.
function Test-VmSizing([int]$Ram, [int]$Cores, [int]$HostRamMb = 0, [int]$HostCores = 0) {
    $notes = @()
    $warn = @()
    $refuse = ''

    if ($Ram) {
        # ramMb must be a multiple of 2 MB: the API refuses an odd value. The
        # refusal arrives as a plain 400 three steps later, which reads as a
        # fault in Draugr rather than as a number to change.
        if ($Ram % 2) {
            $Ram--
            $notes += "RAM rounded down to $Ram MB: the API takes only multiples of 2 MB"
        }
        # After the rounding, as provision.ps1 has always done it: 513 becomes
        # 512 and passes, and 511 becomes 510 and does not.
        if ($Ram -lt 512) { $refuse = 'RAM must be at least 512 MB.' }
        elseif ($HostRamMb -and $Ram -gt ($HostRamMb / 2)) {
            $warn += ("that is more than half the RAM of this host ({0} GB). The mound and the host also need RAM." -f
                      [math]::Round($HostRamMb / 1024))
        }
    }

    if ($Cores) {
        if ($Cores -lt 1) { $refuse = 'the core count must be at least 1.' }
        elseif ($HostCores -and $Cores -gt $HostCores) {
            $warn += "that is more cores than this host has ($HostCores). The guest will be slower, not faster."
        }
    }

    [pscustomobject]@{ Ram = $Ram; Cores = $Cores; Refuse = $refuse; Notes = $notes; Warn = $warn }
}
