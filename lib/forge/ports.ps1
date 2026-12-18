# Load this script with the dot operator to read the five fixed ports from
# lib/forge/ports.conf. It sets one variable for each port.
#
#   $DrForgeSshPort    the guest's sshd, forwarded with -L
#   $DrForgeUiaPort    the guest's UIA MCP server, forwarded with -L
#   $DrForgeUePort     the Unreal Editor MCP plugin, forwarded with -L
#   $DrForgeProxyPort  published by the gateway mound; the way out of the VM
#   $DrForgeVaultPort  published by the gateway mound when a vault is configured
#
# Bash also reads ports.conf. Treat it as data. Never run its contents.
#
# If a definition is missing or invalid, throw an error. A fallback can hide
# conflicting values.

function Read-DrForgePorts {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "forge-ports: the port definitions are missing at $Path"
    }

    $ports = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        # Match the whole line to catch invalid definitions.
        if ($t -notmatch '^([A-Za-z_][A-Za-z0-9_]*)=([0-9]+)$') {
            throw "forge-ports: $Path has a line that is not NAME=NUMBER: $t"
        }
        $n = [int]$Matches[2]
        if ($n -lt 1 -or $n -gt 65535) {
            throw "forge-ports: $Path gives $($Matches[1]) the value $n, which is not a port number"
        }
        $ports[$Matches[1]] = $n
    }
    return $ports
}

function Get-DrForgePort {
    param([hashtable]$Ports, [string]$Name)

    if (-not $Ports.ContainsKey($Name)) {
        throw "forge-ports: ports.conf does not define $Name"
    }
    return $Ports[$Name]
}

# Load this file in the script body. PowerShell leaves $PSScriptRoot empty
# while it evaluates parameter defaults. See lib/forge/probe.ps1.
$DrForgePorts     = Read-DrForgePorts (Join-Path $PSScriptRoot 'ports.conf')
$DrForgeSshPort   = Get-DrForgePort $DrForgePorts '_DR_FORGE_SSH_PORT'
$DrForgeUiaPort   = Get-DrForgePort $DrForgePorts '_DR_FORGE_UIA_PORT'
$DrForgeUePort    = Get-DrForgePort $DrForgePorts '_DR_FORGE_UE_PORT'
$DrForgeProxyPort = Get-DrForgePort $DrForgePorts '_DR_FORGE_PROXY_PORT'
$DrForgeVaultPort = Get-DrForgePort $DrForgePorts '_DR_FORGE_VAULT_PORT'
