# Check RAM and CPU settings for a Forge VM. provision.ps1 and
# layer.ps1 share this logic. It returns values and messages for the
# caller to print. The limits come from the AppSandbox API.

# Read host RAM from Windows so the query works with or without the
# AppSandbox daemon. Return 0 if the size is unknown.
function Get-HostRamMb {
    try {
        $b = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
        if ($b) { return [int][math]::Round($b / 1MB) }
    } catch { }
    0
}

# Return the settings and any explanation, warning, or refusal.
# A value of 0 means no change was requested. dr-layer new and set
# keep the inherited value for such a setting.
function Test-VmSizing([int]$Ram, [int]$Cores, [int]$HostRamMb = 0, [int]$HostCores = 0) {
    $notes = @()
    $warn = @()
    $refuse = ''

    if ($Ram) {
        # AppSandbox rejects odd RAM values with HTTP 400. Round down
        # before checking the minimum, so 513 MB becomes 512 MB.
        if ($Ram % 2) {
            $Ram--
            $notes += "Rounded RAM down to $Ram MB. AppSandbox requires multiples of 2 MB."
        }
        # Check the final size against the supported minimum.
        if ($Ram -lt 512) { $refuse = 'RAM must be at least 512 MB.' }
        elseif ($HostRamMb -and $Ram -gt ($HostRamMb / 2)) {
            $warn += ("This uses more than half the host RAM ({0} GB). The host and mound also need memory." -f
                      [math]::Round($HostRamMb / 1024))
        }
    }

    if ($Cores) {
        if ($Cores -lt 1) { $refuse = 'The core count must be at least 1.' }
        elseif ($HostCores -and $Cores -gt $HostCores) {
            $warn += "This requests more cores than the host has ($HostCores). It can slow the guest."
        }
    }

    [pscustomobject]@{ Ram = $Ram; Cores = $Cores; Refuse = $refuse; Notes = $notes; Warn = $warn }
}
