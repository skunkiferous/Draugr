# Remove the managed SSH keys for a mound or the selected WSL public key.
param([string]$Comment = '', [string]$WslPubKeyFile = '')

$ErrorActionPreference = 'Stop'
$global:LASTEXITCODE = 0
if ($WslPubKeyFile) {
    if ($Comment) { throw 'revoke-key.ps1: Choose a mound name or a WSL public key file.' }
    & "$PSScriptRoot\authorize-key.ps1" -RemovePubKeyFile $WslPubKeyFile
} else {
    if ($Comment -cnotmatch '\A[A-Za-z0-9_.+][A-Za-z0-9_.+\-]*\z') { throw 'revoke-key.ps1: Give a valid mound name.' }
    & "$PSScriptRoot\authorize-key.ps1" -RemoveComment "draugr-mound:$Comment"
}
exit $LASTEXITCODE
