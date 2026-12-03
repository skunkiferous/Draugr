# authorize-key.ps1: let a public key log in to this guest, idempotently (safe
# to run twice).
#
# WHICH FILE, and why not ~/.ssh/authorized_keys: the default sshd_config of
# Windows OpenSSH ends with
#
#     Match Group administrators
#            AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
#
# Thus, for a member of Administrators (the forge user is one), sshd does NOT
# read the file of the user. It ignores a key there, and the failure looks like
# a wrong key, not like a key in the wrong place.
#
# THE CODE COMPARES THE KEY BODY, not the whole line. The comment at the end of
# a public key is free text. ssh-keygen, ssh-copy-id, and people all write it
# differently. A comparison of lines adds the same key twice, with two comments.
# With two entries for one key, a revocation looks like a success.
#
# THE ACL OF THE FILE IS NECESSARY. If others than Administrators and SYSTEM can
# write administrators_authorized_keys, sshd ignores it, and says so only in its
# own log. Replacing a file preserves its ACL. A new file gets the ACL explicitly.
#
#   powershell -ExecutionPolicy Bypass -File .\authorize-key.ps1 -PubKeyFile C:\Windows\Temp\k.pub
#
# Through ssh, use -PubKeyFile. The remote command goes through the default
# shell of the guest first, and a key pasted as an argument breaks at its
# spaces.
param(
    [string]$PubKey = '',
    [string]$PubKeyFile = '',
    [string]$ReplaceComment = '',
    [switch]$List,
    [string]$RemoveComment = '',
    [string]$RemovePubKeyFile = '',
    [string]$TunnelOptions = ''
)

$ErrorActionPreference = 'Stop'

# Authorized keys may begin with options whose quoted values contain spaces.
# A comment is the entire text after the key body, and its case matters.
$keyFields = '(?<type>(?:ssh|ecdsa|sk)-\S+)\s+(?<body>[A-Za-z0-9+/]+={0,2})(?:\s+(?<comment>.*))?'
$publicKeyPattern = [regex]("\A$keyFields\z")
$options = '(?:(?:[^\s"]|"(?:\\.|[^"\\])*")+\s+)?'
$entryPattern = [regex]("\A(?!#)$options$keyFields\z")
$moundCommentPattern = '\Adraugr-mound:([A-Za-z0-9_.+][A-Za-z0-9_.+\-]*)\z'
$infrastructureComments = 'appsandbox', 'draugr_admin_ed25519', 'draugr-tunnel', 'draugr_tunnel_ed25519'
$removing = $RemoveComment -or $RemovePubKeyFile

if (-not $List -and -not $RemoveComment) {
    if ($RemovePubKeyFile) { $PubKeyFile = $RemovePubKeyFile }
    if ($PubKeyFile) { $PubKey = Get-Content -LiteralPath $PubKeyFile -Raw -Encoding UTF8 }
    if (-not $PubKey) { throw 'authorize-key.ps1: -PubKey or -PubKeyFile is required' }
    $PubKey = $PubKey.Trim()
    $incoming = $publicKeyPattern.Match($PubKey)
    if (-not $incoming.Success -or $PubKey -match '[\r\n]') {
        [Console]::Error.WriteLine('input does not look like a public key on one line')
        exit 1
    }
    $body = $incoming.Groups['body'].Value
    if ($ReplaceComment -and $incoming.Groups['comment'].Value -cne $ReplaceComment) {
        throw 'the public key comment must match -ReplaceComment'
    }
    if ($TunnelOptions) { $PubKey = "$TunnelOptions $($incoming.Groups['type'].Value) $body draugr-tunnel" }
}

$file = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'

function Format-KeyComment([string]$Comment) {
    # Like Format-ProbeField in banner.ps1, keep guest text safe to print.
    return ($Comment -replace '\p{Cc}', '?')
}

function Show-KeyComments([string[]]$Lines) {
    Write-Host '--- authorized entries, by comment ---'
    $count = 0
    foreach ($line in $Lines) {
        $entry = $entryPattern.Match($line.Trim())
        if (-not $entry.Success) { continue }
        $count++
        $comment = $entry.Groups['comment'].Value
        switch -CaseSensitive ($comment) {
            '' { Write-Output '  (no comment)' }
            { $_ -cin 'draugr_forge_wsl', 'draugr-forge-wsl' } { Write-Output "  $comment (WSL key)" }
            { $_ -cmatch $moundCommentPattern } {
                Write-Output "  $comment"
            }
            default { Write-Output "  $(Format-KeyComment $comment) (unmanaged)" }
        }
    }
    if ($count -eq 0) { Write-Output '  (none)' }
}

function Set-KeyFileAcl([string]$Path) {
    & icacls.exe $Path /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'could not set the ACL for administrators_authorized_keys' }
}

function Set-KeyLines([string[]]$Lines, [bool]$Exists) {
    $temp = "$file.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllLines($temp, $Lines)
        if ($Exists) {
            if ($TunnelOptions) {
                Copy-Item -LiteralPath $file -Destination "$file.draugr-backup" -Force
            } elseif (-not (Test-Path -LiteralPath "$file.draugr-bak")) {
                Copy-Item -LiteralPath $file -Destination "$file.draugr-bak"
                Write-Host 'backed up to administrators_authorized_keys.draugr-bak'
            }
            # Windows keeps the destination ACL when replacing the file.
            [IO.File]::Replace($temp, $file, [NullString]::Value)
        } else {
            Set-KeyFileAcl $temp
            [IO.File]::Move($temp, $file)
            Write-Host 'created administrators_authorized_keys with an ACL that sshd accepts'
        }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

# SSH sessions can run these commands concurrently. Serialize each read and
# update, and replace the completed file in one operation for sshd readers.
$mutex = New-Object Threading.Mutex($false, 'Global\DraugrForgeAuthorizedKeys')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw 'timed out waiting to update the guest SSH keys' }

    $exists = Test-Path -LiteralPath $file
    if ($TunnelOptions) {
        if (-not $exists) { throw "not found: $file (is sshd installed in this guest?)" }
        Set-KeyFileAcl $file
    }
    $lines = @()
    if ($exists) { $lines = @(Get-Content -LiteralPath $file -Encoding UTF8) }
    if ($List) { Show-KeyComments $lines; return }

    $kept = [Collections.Generic.List[string]]::new()
    $matched = [Collections.Generic.List[string]]::new()
    $matchComment = if ($RemoveComment) { $RemoveComment } else { $ReplaceComment }
    $plainMoundComment = if ($RemoveComment -cmatch '^draugr-mound:(.+)$') { $Matches[1] }
    $foundUnmanaged = $false
    $sameBody = $false
    $sameBodyComment = ''
    foreach ($line in $lines) {
        $entry = $entryPattern.Match($line.Trim())
        $comment = $entry.Groups['comment'].Value
        if ($plainMoundComment -and $comment -ceq $plainMoundComment) { $foundUnmanaged = $true }
        $bodyMatches = $entry.Success -and $body -and $entry.Groups['body'].Value -ceq $body
        if ($RemovePubKeyFile -and $bodyMatches -and $comment -in $infrastructureComments) {
            throw 'the supplied WSL public key also identifies a Forge infrastructure credential'
        }
        if (($entry.Success -and $matchComment -and $comment -ceq $matchComment) -or
            ($bodyMatches -and ($RemovePubKeyFile -or $TunnelOptions))) {
            $matched.Add($line)
            continue
        }
        # Keep the comment of the colliding entry. A refusal that cannot name
        # the entry it found leaves the operator to guess which one it means.
        if ($bodyMatches) { $sameBody = $true; $sameBodyComment = $comment }
        $kept.Add($line)
    }

    if ($removing) {
        $target = if ($RemovePubKeyFile) { 'the WSL public key' } else { "comment '$(Format-KeyComment $RemoveComment)'" }
        if ($matched.Count -eq 0) {
            Write-Host "No authorized key matching $target. Removed 0 entries."
        } else {
            Set-KeyLines $kept.ToArray() $exists
            Write-Host "Removed $($matched.Count) authorized key entries matching $target."
            $lines = $kept.ToArray()
        }
        if ($foundUnmanaged) { Write-Host "An unmanaged entry with comment '$(Format-KeyComment $plainMoundComment)' remains." }
    } elseif ($ReplaceComment -and $sameBody) {
        # NAME THE ENTRY, AND THE WAY OUT. Adding a second comment for one key
        # is refused because a revocation would then remove one entry and leave
        # the other, and report success. Which command clears the old entry
        # depends on whether Draugr wrote it.
        $cure = if ($sameBodyComment -cmatch $moundCommentPattern) {
                    "Revoke that one first:  dr-forge key rm $($Matches[1])"
                } else {
                    'Draugr did not write that entry. Remove it in the guest as an Administrator, ' +
                    'after checking it against the public key of its owner.'
                }
        throw ("this public key is already authorized under the comment " +
               "'$(Format-KeyComment $sameBodyComment)', not '$(Format-KeyComment $ReplaceComment)'. $cure")
    } elseif ($sameBody -or ($matched.Count -eq 1 -and $matched[0] -ceq $PubKey)) {
        Write-Host 'already authorized. Nothing to do.'
        Write-Host 'DRAUGR_CHANGED=0'
    } else {
        $kept.Add($PubKey)
        Set-KeyLines $kept.ToArray() $exists
        if ($TunnelOptions) { Write-Host 'installed the tunnel key with its permitted forwards' }
        elseif ($matched.Count) { Write-Host "replaced $($matched.Count) authorized key entries for '$(Format-KeyComment $ReplaceComment)'" }
        else { Write-Host "authorized $($incoming.Groups['type'].Value) $(Format-KeyComment $incoming.Groups['comment'].Value)" }
        Write-Host 'DRAUGR_CHANGED=1'
        $lines = $kept.ToArray()
    }
    # After a removal too. A revocation whose output does not show what is left
    # makes the operator run a second command to learn whether it worked.
    Show-KeyComments $lines
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
