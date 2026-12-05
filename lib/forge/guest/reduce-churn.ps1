# Reduce writes to a Forge differencing disk. Run this in the guest
# with administrator rights. A guest SSH session runs with those rights.
#
# The child disk stores 2 MB blocks. A 4 KB change to a file in the
# parent can use a whole new block in the child. Deleting the guest
# file does not free the blocks that the child allocated.
#
# In a test, ue-427-test used a 31.0 GiB child and a 21.6 GiB parent.
# The guest wrote 6.63 GiB across 3,907 files. Scattered writes and NTFS
# metadata such as $MFT, $LogFile, and $Bitmap accounted for most of the
# difference. The guest had no hiberfil.sys. Its 512 MB page file had
# a peak use of 71 MB.
#
# Windows grows a system-managed page file according to its crash-dump
# configuration and its committed memory. With automatic dumps, a second
# crash within four weeks can grow it to the smaller of RAM and 32 GB.
# The test host had 127.9 GiB of RAM and an 8192 MB page file with no use.
#
# Use a minimum and maximum to limit future writes. An equal minimum
# and maximum allocates the maximum even if the guest needs less.
# This script cannot reclaim blocks that the child already holds.
# To reclaim them, flatten the disk chain or rebuild the VM.
# Repeating this script checks each setting before it changes it.
#
#   -PageFileInitialMb <n>  the floor. 0 does not touch the pagefile.
#   -PageFileMaxMb <n>      the ceiling. Must be at least the floor.
param(
    [int]$PageFileInitialMb = 0,
    [int]$PageFileMaxMb     = 0,
    [string]$NoScanFile     = ''
)
if ($PageFileInitialMb -gt 0 -and $PageFileMaxMb -lt $PageFileInitialMb) {
    Write-Host 'reduce-churn.ps1: -PageFileMaxMb is below -PageFileInitialMb' -ForegroundColor Red
    exit 2
}

$ErrorActionPreference = 'Continue'
$changed = $false
# Changes to the page file need a restart. Disabling hibernation removes
# hiberfil.sys immediately, so track the restart separately.
$rebootNeeded = $false

function Say([string]$m) { Write-Host "  $m" }

# --- scheduled defrag ----------------------------------------------------------------------
# Defragmentation rewrites guest blocks. Each changed block takes space
# in the child disk. The host still controls the layout of the VHDX chain.
$defragPath = '\Microsoft\Windows\Defrag\'
$defrag = Get-ScheduledTask -TaskName 'ScheduledDefrag' -TaskPath $defragPath -ErrorAction SilentlyContinue
if (-not $defrag) {
    Say 'scheduled defrag: task not found'
} elseif ($defrag.State -eq 'Disabled') {
    Say 'scheduled defrag: already disabled'
} else {
    $null = Disable-ScheduledTask -TaskName 'ScheduledDefrag' -TaskPath $defragPath -ErrorAction SilentlyContinue
    $now = Get-ScheduledTask -TaskName 'ScheduledDefrag' -TaskPath $defragPath -ErrorAction SilentlyContinue
    if ($now -and $now.State -eq 'Disabled') {
        $changed = $true
        Say 'scheduled defrag: disabled'
    } else {
        Say "scheduled defrag: could not disable the task (state $($now.State))"
    }
}

# --- SysMain -------------------------------------------------------------------------------
# SysMain writes prefetch and trace data in small pieces. On this disk,
# scattered writes can allocate many 2 MB blocks.
$sm = Get-Service -Name SysMain -ErrorAction SilentlyContinue
if (-not $sm) {
    Say 'SysMain: not present'
} else {
    $mode = (Get-WmiObject Win32_Service -Filter "Name='SysMain'").StartMode
    if ($mode -eq 'Disabled' -and $sm.Status -eq 'Stopped') {
        Say 'SysMain: already stopped and disabled'
    } else {
        # Disabled FIRST, so that the service control manager cannot restart it
        # before the next line runs.
        Set-Service -Name SysMain -StartupType Disabled -ErrorAction SilentlyContinue
        Stop-Service -Name SysMain -Force -ErrorAction SilentlyContinue
        $sm = Get-Service -Name SysMain -ErrorAction SilentlyContinue
        $changed = $true
        Say "SysMain: disabled, now $($sm.Status)"
    }
}

# --- System Restore ------------------------------------------------------------------------
# System Restore keeps shadow copies, which are snapshots inside the VM.
# Forge can also restore the entire VM from the host. See "Backup and
# rollback" in docs/FORGE.md. The ue-427-test guest had two shadow copies
# and wrote about 1 GiB to System Volume Information.
$shadows = @(Get-WmiObject Win32_ShadowCopy -ErrorAction SilentlyContinue)
$srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
$srInterval = $null
try { $srInterval = (Get-ItemProperty -Path $srKey -Name RPSessionInterval -ErrorAction Stop).RPSessionInterval }
catch { $srInterval = $null }

if ($shadows.Count -eq 0 -and $srInterval -eq 0) {
    Say 'system restore: already off. No shadow copies'
} else {
    # Disable System Restore on C:. Remove any shadow copies it leaves behind.
    try { Disable-ComputerRestore -Drive 'C:\' -ErrorAction Stop } catch { Say "system restore: $($_.Exception.Message)" }
    foreach ($s in $shadows) {
        try { $s.Delete() } catch { }
    }
    $left = @(Get-WmiObject Win32_ShadowCopy -ErrorAction SilentlyContinue)
    $changed = $true
    Say ("system restore: disabled. Shadow copies {0} -> {1}" -f $shadows.Count, $left.Count)
}

# --- hibernation ---------------------------------------------------------------------------
# A guest can reserve 40-75% of RAM size for hiberfil.sys. The AppSandbox
# sample had no such file. Read HibernateEnabled directly because
# `powercfg /a` output varies by language and Windows release.
$powerKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
$hib = $null
try { $hib = (Get-ItemProperty -Path $powerKey -Name HibernateEnabled -ErrorAction Stop).HibernateEnabled }
catch { $hib = $null }

if ($hib -eq 0) {
    Say 'hibernation: already off'
} else {
    # Use powercfg to turn off hibernation and remove hiberfil.sys.
    # Changing the registry value alone leaves the file in place.
    $out = & powercfg.exe /hibernate off 2>&1
    $after = $null
    try { $after = (Get-ItemProperty -Path $powerKey -Name HibernateEnabled -ErrorAction Stop).HibernateEnabled }
    catch { $after = $null }
    if ($after -eq 0) {
        $changed = $true
        Say 'hibernation: turned off'
    } else {
        Say "hibernation: could not turn it off. $(($out | Out-String).Trim())"
    }
}

# Report whether the file remains after the registry value changes.
$hf = 'C:\hiberfil.sys'
if (Test-Path -LiteralPath $hf) {
    $sz = (Get-Item -LiteralPath $hf -Force).Length / 1GB
    Say ("hiberfil.sys: still present, {0:N1} GiB" -f $sz)
} else {
    Say 'hiberfil.sys: not present'
}

# --- the pagefile --------------------------------------------------------------------------
# Use Get-WmiObject to write the page file configuration in Windows
# PowerShell 5.1.
if ($PageFileInitialMb -le 0) {
    Say 'pagefile: not changed'
} else {
    $cs = Get-WmiObject -Class Win32_ComputerSystem
    $cur = @(Get-WmiObject -Class Win32_PageFileSetting)
    $want = "C:\pagefile.sys"

    # A match needs the requested path and both sizes. Also make sure that
    # Windows does not manage the file and that there is one setting.
    $match = $cur | Where-Object {
        $_.Name -ieq $want -and $_.InitialSize -eq $PageFileInitialMb `
            -and $_.MaximumSize -eq $PageFileMaxMb
    }
    if ((-not $cs.AutomaticManagedPagefile) -and $match -and $cur.Count -eq 1) {
        Say "pagefile: already $PageFileInitialMb-$PageFileMaxMb MB"
    } else {
        if ($cs.AutomaticManagedPagefile) {
            $cs.AutomaticManagedPagefile = $false
            $null = $cs.Put()
            Say 'pagefile: system management turned off'
        }
        # Keep one page file on C: so that the guest allocates space only once.
        foreach ($p in $cur) {
            if ($p.Name -ine $want) { Say "pagefile: removing the setting for $($p.Name)"; $p.Delete() }
        }
        $existing = @(Get-WmiObject -Class Win32_PageFileSetting | Where-Object { $_.Name -ieq $want })
        if ($existing.Count -gt 0) {
            $existing[0].InitialSize = $PageFileInitialMb
            $existing[0].MaximumSize = $PageFileMaxMb
            $null = $existing[0].Put()
        } else {
            $null = Set-WmiInstance -Class Win32_PageFileSetting -Arguments @{
                Name = $want; InitialSize = $PageFileInitialMb; MaximumSize = $PageFileMaxMb }
        }
        $changed = $true
        $rebootNeeded = $true
        Say "pagefile: $PageFileInitialMb-$PageFileMaxMb MB. Restart the guest to apply this."
    }

    # Report the current size. The guest applies the new settings at restart.
    $pf = 'C:\pagefile.sys'
    if (Test-Path -LiteralPath $pf) {
        try {
            $sz = (Get-Item -LiteralPath $pf -Force).Length / 1GB
            Say ("pagefile.sys: {0:N1} GiB on disk" -f $sz)
        } catch { Say 'pagefile.sys: present (in use, size not readable)' }
    }
}

# --- Defender settings ---------------------------------------------------------------------
# Compare the guest settings with DRAUGR_FORGE_NOSCAN. This script reports
# differences and continues because the build can still run. Defender scans
# build files, which can increase build time and writes to the child disk.
# See docs/CONFIG.md for the guest settings.
#
# tests/repo.bats guards the read-only design. In a test, Defender matched a
# command as text in an agent transcript and removed the transcript. The
# signature was Trojan:PowerShell/Killav.VDA.
if (-not $NoScanFile) {
    Say 'defender: no settings declared'
} elseif (-not (Test-Path -LiteralPath $NoScanFile)) {
    Say "defender: no list at $NoScanFile"
} else {
    # Trim whitespace and drop blank lines so that an empty list has no entries.
    $wanted = @(Get-Content -LiteralPath $NoScanFile | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $rtp = $null
    try { $rtp = (Get-MpComputerStatus -ErrorAction Stop).RealTimeProtectionEnabled }
    catch { Say "defender: cannot read the state. $($_.Exception.Message)" }

    if ($wanted.Count -eq 0) {
        Say 'defender: the list is empty'
    } elseif ($wanted -contains '*') {
        # * declares that real-time protection is off. Other paths add nothing.
        if ($wanted.Count -gt 1) {
            Say 'defender: "*" takes precedence over the paths in the list'
        }
        if ($null -eq $rtp) {
            Say 'defender: "*" declares real-time protection off. This shell cannot read its state.'
        } elseif ($rtp) {
            Say 'defender: real-time protection is on. The list declares it off.'
            Say '  Nothing here changes that, by design. In the guest: Windows Security >'
            Say '  Virus & threat protection > Manage settings. See docs/CONFIG.md'
        } else {
            Say 'defender: real-time protection is off, as the list declares'
        }
    } else {
        # Reading exclusions requires administrator rights. Without them, the
        # PowerShell call can return a message in place of the paths. It returned
        # "N/A: Must be an administrator to view exclusions" in a test.
        # Use the path separator to detect this case in any language. The guest's
        # SSH shell normally has administrator rights.
        $have = $null
        $unreadable = $false
        try { $have = @((Get-MpPreference -ErrorAction Stop).ExclusionPath | Where-Object { $_ }) }
        catch { Say "defender: cannot read the exclusions. $($_.Exception.Message)" }
        foreach ($e in $have) { if ($e -notmatch '\\') { $unreadable = $true } }
        if ($null -eq $have -or $unreadable) {
            Say "defender: the list declares $($wanted.Count) path(s). This shell cannot read the exclusions."
            Say '  To read the exclusions, use an SSH session in the guest. It runs with administrator rights.'
        } else {
            # Compare paths without case or a trailing separator, as Windows does.
            $haveKeys = @($have | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() })
            $missing = 0
            foreach ($p in $wanted) {
                if ($haveKeys -contains $p.TrimEnd('\').ToLowerInvariant()) {
                    Say "defender: excluded as declared: $p"
                } else {
                    $missing++
                    Say "defender: exclusion missing for $p"
                }
            }
            if ($missing -gt 0) {
                Say "defender: $missing of $($wanted.Count) declared path(s) are not excluded"
                Say '  Add them in the guest: Windows Security > Virus & threat protection >'
                Say '  Manage settings > Exclusions. See docs/CONFIG.md'
            } else {
                Say "defender: all $($wanted.Count) declared path(s) are excluded"
            }
        }
        if ($null -ne $rtp -and -not $rtp) {
            Say 'defender: real-time protection is off. These exclusions do not affect scanning.'
        }
    }
}

# Always print both markers. bin/dr-forge reads them to report whether
# this run changed anything and whether the guest needs to restart.
if ($changed) { Write-Output 'DRAUGR_CHANGED=1' } else { Write-Output 'DRAUGR_CHANGED=0' }
if ($rebootNeeded) { Write-Output 'DRAUGR_REBOOT=1' } else { Write-Output 'DRAUGR_REBOOT=0' }
exit 0
