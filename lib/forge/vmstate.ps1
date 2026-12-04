# Read the AppSandbox state of one VM.
#
# Return running, stopped, absent, or unknown. A failed request used to
# look like a stop. That could let a caller delete or freeze a disk or
# clear a host key without knowing whether the VM was down.
#
# AppSandbox uses 404 for an unknown VM or a missing route. Check the
# VM list before returning absent. The caller supplies Asb with a
# timeout suited to its operation. A status check needs a shorter wait
# than a snapshot.

# Read the HTTP status from the exception. Return 0 when a network
# error, such as a timeout, gives no HTTP response.
function Get-ForgeHttpStatus($ErrorRecord) {
    $r = $null
    try { $r = $ErrorRecord.Exception.Response } catch { return 0 }
    if ($null -eq $r) { return 0 }
    try { return [int]$r.StatusCode } catch { return 0 }
}

function Get-ForgeVmState([string]$Vm) {
    $r = $null
    try {
        $r = Asb GET "/vms/$Vm"
    } catch {
        if ((Get-ForgeHttpStatus $_) -ne 404) { return 'unknown' }
        $list = $null
        try { $list = Asb GET '/vms' } catch { return 'unknown' }
        # An empty vms list confirms that no VM is registered. If the
        # field is missing, the response cannot confirm absence.
        if ($null -eq $list -or $null -eq $list.vms) { return 'unknown' }
        if (@($list.vms | ForEach-Object { $_.name }) -contains $Vm) { return 'unknown' }
        return 'absent'
    }
    # Require the running field before reporting the VM's state.
    if ($null -eq $r -or $null -eq $r.running) { return 'unknown' }
    if ($r.running) { return 'running' }
    return 'stopped'
}

# Wait for a state in $Until. Read once more after the deadline so the
# caller gets the last state observed.
function Wait-ForgeVmState([string]$Vm, [string[]]$Until, [int]$Seconds, [int]$EverySec = 5) {
    $t0 = Get-Date
    do {
        $s = Get-ForgeVmState $Vm
        if ($Until -contains $s) { return $s }
        Start-Sleep -Seconds $EverySec
    } while (((Get-Date) - $t0).TotalSeconds -lt $Seconds)
    return (Get-ForgeVmState $Vm)
}

# Only a confirmed stop or absence counts as down.
function Test-ForgeVmDown([string]$State) {
    return ($State -eq 'stopped' -or $State -eq 'absent')
}
