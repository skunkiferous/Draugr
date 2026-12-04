# set-computer-name.ps1: set the guest computer name to the VM name.
#
# A layered VM inherits the base image's computer name. For example,
# ue-427-test reported layer-0 in a test. Give each guest its own name
# so logs and tools identify it correctly. vms.cfg is on the host.
#
# NetBIOS allows up to 15 letters, digits, or hyphens. The name
# cannot be all digits or start or end with a hyphen.
#
# The new name takes effect at the next boot. Use -Restart to reboot now.
#
#   powershell -ExecutionPolicy Bypass -File .\set-computer-name.ps1 -Name ue-427-test
#   powershell -ExecutionPolicy Bypass -File .\set-computer-name.ps1 -Name ue-427-test -Restart
param([string]$Name = '', [switch]$Restart)

$ErrorActionPreference = 'Stop'

if (-not $Name) { Write-Error 'set-computer-name.ps1: -Name is required'; exit 2 }

# Report each rule the name fails.
$why = @()
if ($Name.Length -gt 15)             { $why += "It has $($Name.Length) characters. NetBIOS allows up to 15." }
if ($Name -notmatch '^[A-Za-z0-9-]+$') { $why += 'Use only letters, digits, and hyphens.' }
if ($Name -match '^-|-$')            { $why += 'Start and end with a letter or digit.' }
if ($Name -match '^[0-9]+$')         { $why += 'Include a letter or hyphen.' }
if ($why.Count) {
    Write-Error ("Cannot use '$Name' as the computer name. " + ($why -join ' '))
    Write-Host '  Choose a name that follows these rules and run the command again.'
    exit 1
}

$current = $env:COMPUTERNAME
if ($current -ieq $Name) {
    Write-Host "The guest is already named '$current'."
    Write-Host 'DRAUGR_CHANGED=0'
    exit 0
}

Write-Host "Renaming '$current' to '$Name'."
# Skip the prompt during provisioning or SSH. Print the result before
# the optional restart.
Rename-Computer -NewName $Name -Force
Write-Host 'The new name takes effect at the next boot.'
Write-Host 'DRAUGR_CHANGED=1'

if ($Restart) {
    Write-Host 'Restarting the guest.'
    Restart-Computer -Force
} else {
    Write-Host 'Restart the guest when you are ready to use the new name.'
}
