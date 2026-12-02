# Revoke every authorized entry with the given comment, using the same
# parser and file update as authorization.
param([string]$Comment = '')

if (-not $Comment.Trim()) { throw 'revoke-key.ps1: -Comment is required' }
& "$PSScriptRoot\authorize-key.ps1" -RemoveComment $Comment
