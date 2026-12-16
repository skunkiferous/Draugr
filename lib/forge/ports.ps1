# Read the pinned Forge ports from lib/forge/ports.conf, which is the one
# definition. Dot-source this file; it sets one variable per port.
#
#   $DrForgeSshPort    the guest's sshd, forwarded with -L
#   $DrForgeUiaPort    the guest's UIA MCP server, forwarded with -L
#   $DrForgeUePort     the Unreal Editor MCP plugin, forwarded with -L
#   $DrForgeProxyPort  published by the gateway mound; the way out of the VM
#   $DrForgeVaultPort  published by the gateway mound when a vault is configured
#
# PARSE, never dot-source ports.conf as code. It is read by two languages, so
# it holds data only, and a parser cannot be surprised by something that looks
# like a command.
#
# A missing or malformed name THROWS. Do not add a fallback value here: a
# fallback is a second definition, which is what ports.conf exists to remove,
# and it would be the copy that silently disagrees after someone edits the
# other one.

function Read-DrForgePorts {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "forge-ports: the port definitions are missing at $Path"
    }

    $ports = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        # Anchored on purpose. A line this does not match is a malformed
        # definition, not something to skip quietly.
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

# $PSScriptRoot is empty while PowerShell evaluates parameter defaults, so a
# caller must dot-source this file in its body rather than in a param block.
# See the same note in lib/forge/probe.ps1 about banner.ps1.
$DrForgePorts     = Read-DrForgePorts (Join-Path $PSScriptRoot 'ports.conf')
$DrForgeSshPort   = Get-DrForgePort $DrForgePorts '_DR_FORGE_SSH_PORT'
$DrForgeUiaPort   = Get-DrForgePort $DrForgePorts '_DR_FORGE_UIA_PORT'
$DrForgeUePort    = Get-DrForgePort $DrForgePorts '_DR_FORGE_UE_PORT'
$DrForgeProxyPort = Get-DrForgePort $DrForgePorts '_DR_FORGE_PROXY_PORT'
$DrForgeVaultPort = Get-DrForgePort $DrForgePorts '_DR_FORGE_VAULT_PORT'
