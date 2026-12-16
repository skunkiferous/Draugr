# install-tunnel-key.ps1: authorize the host's restricted tunnel key.
#
# Run as administrator inside the guest or through the admin SSH key.
# The host uses this key to keep the tunnel open. Keep the admin key
# separate because it grants a shell.
#
#   restrict          disables PTY, agent and X11 forwarding, and user rc files
#   port-forwarding   enables the forwards that restrict would otherwise block
#   permitlisten      limits -R listeners to the proxy and SMB ports
#   permitopen        limits the guest destinations that -L can reach
#   command           prints a message and exits if the client asks for a shell
#
#   powershell -ExecutionPolicy Bypass -File .\install-tunnel-key.ps1 -PubKey 'ssh-ed25519 AAAA... draugr-tunnel'
#   powershell -ExecutionPolicy Bypass -File .\install-tunnel-key.ps1 -PubKeyFile C:\ProgramData\draugr-tunnel.pub
#
# Use -PubKeyFile over SSH. The guest shell can split the spaces in
# a key that you pass as an argument.

param([string]$PubKey,
      [string]$PubKeyFile,
      [string[]]$Listen = @('127.0.0.1:3128', '127.0.0.1:445'),
      # Port 8765 serves desktop UI Automation and 8000 serves the
      # Unreal Editor MCP plugin. Allow both before the tools start.
      #
      # Port 22 reaches the guest SSH server. The host forwards it
      # through its pinned SSH port so Git and data commands can reach
      # the VM even when the AppSandbox relay port changes.
      # A login through that channel still needs an authorized guest key.
      [string[]]$Open   = @('127.0.0.1:8765', '127.0.0.1:8000', '127.0.0.1:22'))

$ErrorActionPreference = 'Stop'

if ($PubKeyFile) { $PubKey = (Get-Content $PubKeyFile -Raw) }
if (-not $PubKey) { throw 'Use -PubKey or -PubKeyFile to supply the public key.' }

# sshd accepts one permitlisten per listener and one permitopen per destination.
$listenOpts = ($Listen | ForEach-Object { "permitlisten=`"$_`"" }) -join ','
$openOpts = ($Open | ForEach-Object { "permitopen=`"$_`"" }) -join ","
$opts = "restrict,port-forwarding,$listenOpts,$openOpts,command=`"cmd.exe /c echo tunnel-only`""

# sshd reads these options when the tunnel authenticates. When the
# options change, reconnect the tunnel. Restart-Service leaves the
# existing sshd.exe children running.
#
# In a test, adding port 22 left an open tunnel reporting
# channel 7: open failed: administratively prohibited: open failed
# even though the listener stayed bound and port tests passed.
#
# authorize-key.ps1 reads and updates the file under one lock so an
# old copy cannot bring back a revoked key. Keep the scripts together.
$global:LASTEXITCODE = 0
& "$PSScriptRoot\authorize-key.ps1" -PubKey $PubKey -TunnelOptions $opts
exit $LASTEXITCODE
