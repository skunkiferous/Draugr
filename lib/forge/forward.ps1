# Build the message for a Forge VM when another VM owns the forwards.
# vm.ps1 loads this function so tests can call it without starting a VM.
#
# A supervisor between reconnects can reserve the forwards while no
# process listens on the port. Report which case applies. Stopping the
# SSH child leaves the supervisor free to reconnect to the wrong VM,
# so name the supervisor process. dr-forge down leaves it running.
#
# taskkill.exe takes simple arguments that survive the trip from WSL
# to a Windows program without Windows path quoting issues.

# Use the VM, supervisor PID, and binding state from Get-ForwardOwner.
# The caller adds the forge-vm prefix.
function Get-ForwardOwnerRefusal($own, [string]$wantedVm, [int]$port) {
    # A reservation can stay in place while the port is free.
    $what = if ($own.Bound) {
                "holds 127.0.0.1:$port"
            } else {
                'has reserved the host forwards and is between connections'
            }

    # A PID of 0 means the owner check could not read the number.
    # Point to the claim file instead of printing a command with PID 0.
    $how = if ([int]$own.SupervisorPid -gt 0) {
               "Stop that supervisor with taskkill.exe /PID $([int]$own.SupervisorPid) /F"
           } else {
               'Find the supervisor PID on the first line of ' +
               '%LOCALAPPDATA%\Draugr\forge-tunnel.claim.'
           }

    "The supervisor for '$($own.Vm)' $what. It cannot serve '$wantedVm'. $how"
}
