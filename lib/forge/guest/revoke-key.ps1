# Revoke a mound's managed entries, or the explicitly selected WSL key.
param([string]$Comment = '', [string]$WslPubKeyFile = '')

$ErrorActionPreference = 'Stop'
$global:LASTEXITCODE = 0
if ($WslPubKeyFile) {
    if ($Comment) { throw 'revoke-key.ps1: choose either a mound or the WSL public key' }
    & "$PSScriptRoot\authorize-key.ps1" -RemovePubKeyFile $WslPubKeyFile
} else {
    if ($Comment -cnotmatch '\A[A-Za-z0-9_.+][A-Za-z0-9_.+\-]*\z') { throw 'revoke-key.ps1: a mound name is required' }
    & "$PSScriptRoot\authorize-key.ps1" -RemoveComment "draugr-mound:$Comment"
}
exit $LASTEXITCODE
