# forward.ps1: the words for a forward that belongs to a different VM.
#
# ==> lib/forge/vm.ps1 DOT-SOURCES IT. You do not run this file. <==
#
# WHY IT IS ITS OWN FILE, and the same reason as banner.ps1: vm.ps1 is a script
# with a param block that starts and stops VMs, so no test can call one branch
# of it, and this message was only ever reachable by grep. A grep passes on
# every one of the three defects below.
#
# WHAT WAS WRONG, all of it in one sentence of real output:
#
#   a supervisor for 'layer-3-unreal', not 'layer-2-uesrc', holds
#   127.0.0.1:18022. It can never serve this one. End it first. Its ssh child
#   is pid 0, and it keeps -Vm layer-3-unreal for its full life.
#
#   1. "End it first" is not an instruction. A reader who does not already know
#      how has been told to do a thing and not how to do it. A user said so.
#
#   2. The pid it named is the ssh CHILD. Ending that is the recovery path one
#      branch further down in vm.ps1, and here it is worse than useless: the
#      supervisor reconnects within ten seconds and binds the port again for
#      the same wrong VM. The pid to end is the SUPERVISOR's. In the output
#      above the child pid was 0, because there was no child at all.
#
#   3. It said "holds 127.0.0.1:18022" while nothing was listening on 18022.
#      A supervisor between reconnects holds no port, which is precisely the
#      state Get-SupervisorClaim was added to see. A reader who checks and
#      finds the port free stops believing the rest of the message.
#
# WHY THE COMMAND CAN BE GIVEN AT ALL. The comment in vm.ps1 said it could not:
# the script cannot know what started the supervisor, a logon task or a run by
# hand. That is true, and it means only that this cannot name what would start
# another one. Ending THIS one is the same line either way.
#
# taskkill.exe, and not Stop-Process: it takes no quotes and no backslashes, so
# the line survives the trip from a WSL shell to a native program unaltered. A
# double-quoted Windows path does not survive that trip, which is a trap this
# project has paid for more than once.
#
# NOTHING IN DRAUGR ENDS A SUPERVISOR. There is no verb for it, and `dr-forge
# down` does not touch one. Until there is, the command belongs in the message,
# because the message is the only place the reader is standing.

# Get-ForwardOwnerRefusal <owner> <wantedVm> <port>
#
# <owner> is what Get-ForwardOwner returned: Vm, SupervisorPid, ChildPid, Bound.
# Returns the sentence, with no "forge-vm:" prefix: Fail adds that.
function Get-ForwardOwnerRefusal($own, [string]$wantedVm, [int]$port) {
    # HOLDS IS A DIFFERENT CLAIM FROM CLAIMS, and the two branches of
    # Get-ForwardOwner already know which. Only this message flattened them.
    $what = if ($own.Bound) {
                "holds 127.0.0.1:$port"
            } else {
                'claims the forwards of this host and holds no port yet'
            }

    # A pid of 0 means Get-ForwardOwner could not read the process. It should
    # not happen when the VM name is known, because the name comes either from
    # that process's command line or from a claim whose pid matched it. But a
    # message that prints "/PID 0" teaches a command that kills nothing, so the
    # fallback names where the number is written down instead.
    $how = if ([int]$own.SupervisorPid -gt 0) {
               "End it:  taskkill.exe /PID $([int]$own.SupervisorPid) /F"
           } else {
               'Its pid is on the first line of ' +
               '%LOCALAPPDATA%\Draugr\forge-tunnel.claim.'
           }

    "a supervisor for '$($own.Vm)', not '$wantedVm', $what. It can never " +
    "serve this one, because it keeps -Vm $($own.Vm) for its full life. $how"
}
