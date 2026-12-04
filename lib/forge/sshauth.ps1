# sshauth.ps1: check that the running SSH server offers only public keys.
#
# Connect from outside the guest. The configuration file may differ
# from what the running server uses. With public-key login disabled on
# the client, ssh -v reports what the server offers:
#
#     Authentications that can continue: publickey,password,keyboard-interactive
#
# Keyboard-interactive can prompt for a password on Windows. The check
# requires a nonempty list in which every method is publickey. A dropped
# connection or an unknown method cannot confirm the setting.
function Test-KeysOnlyList([string]$Offered) {
    if ($null -eq $Offered) { return $false }
    $methods = @($Offered -split '[,\s]+' | Where-Object { $_ -ne '' })
    if ($methods.Count -eq 0) { return $false }
    foreach ($m in $methods) {
        if ($m -ne 'publickey') { return $false }
    }
    return $true
}
