# authorize-key.ps1: manage SSH public keys that can sign in to this guest.
# You can repeat an add for the same key.
#
# Windows OpenSSH uses this rule in its default sshd_config:
#
#     Match Group administrators
#            AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
#
# The Forge user belongs to Administrators. sshd reads this shared file
# for that user and ignores ~/.ssh/authorized_keys.
#
# Compare the key body. Tools and users can give the same key different
# comments. If the file contains two entries for the same key, removing one
# entry still leaves the key authorized.
#
# The ACL controls who can write the file. If someone outside Administrators
# or SYSTEM can write it, sshd ignores it and records the reason in its log.
# Keep the ACL when replacing an existing file. Set it for a new file.
#
#   powershell -ExecutionPolicy Bypass -File .\authorize-key.ps1 -PubKeyFile C:\Windows\Temp\k.pub
#
# When you run this through SSH, use -PubKeyFile. The guest shell can split
# the spaces in a key passed as an argument.
param(
    [string]$PubKey = '',
    [string]$PubKeyFile = '',
    [string]$ReplaceComment = '',
    [switch]$ReplaceOnly,
    [switch]$List,
    [switch]$ListMoundKeys,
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

if (-not $List -and -not $ListMoundKeys -and -not $RemoveComment) {
    if ($RemovePubKeyFile) { $PubKeyFile = $RemovePubKeyFile }
    if ($PubKeyFile) { $PubKey = Get-Content -LiteralPath $PubKeyFile -Raw -Encoding UTF8 }
    if (-not $PubKey) { throw 'authorize-key.ps1: -PubKey or -PubKeyFile is required' }
    $PubKey = $PubKey.Trim()
    $incoming = $publicKeyPattern.Match($PubKey)
    if (-not $incoming.Success -or $PubKey -match '[\r\n]') {
        [Console]::Error.WriteLine('Expected a public key on one line.')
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

# The same entries as Show-KeyComments, for a caller that has to COMPARE
# them rather than read them. One line per managed mound entry, as
# `<mound><tab><key body>`, and nothing else: no header, no count, no
# unmanaged entries. A name is not an identity, so the body travels with it.
# Without the body, a mound holding a key the guest does not authorize cannot
# be told from one holding the right key, and the first reports as healthy.
#
# Both fields come from anchored patterns over a restricted character set, so
# neither can carry a tab, a newline or a control character into the output.
function Show-MoundKeys([string[]]$Lines) {
    foreach ($line in $Lines) {
        $entry = $entryPattern.Match($line.Trim())
        if (-not $entry.Success) { continue }
        $comment = $entry.Groups['comment'].Value
        if ($comment -cmatch $moundCommentPattern) {
            Write-Output ("{0}`t{1}" -f $Matches[1], $entry.Groups['body'].Value)
        }
    }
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

# Hold the lock from the read through the update. Replace the whole file
# in one operation so sshd always reads a complete file.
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
    if ($ListMoundKeys) { Show-MoundKeys $lines; return }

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
        # Save the comment so the error can name the conflicting entry.
        if ($bodyMatches) { $sameBody = $true; $sameBodyComment = $comment }
        $kept.Add($line)
    }

    # Refuse to CREATE an entry when the caller asked only to replace one.
    # This runs under the same mutex as the read above, so an entry removed
    # between an automatic repair's reading of the list and its write is
    # noticed here instead of being silently restored.
    if ($ReplaceOnly -and -not $removing -and $matched.Count -eq 0) {
        throw ("nothing to replace: the guest authorizes no entry with the comment " +
               "'$(Format-KeyComment $ReplaceComment)'. An automatic repair never creates an " +
               "authorization. Run dr-forge key add in that project to authorize it.")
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
        # Reject a second entry for the same key. Name the entry and explain
        # how to revoke it. The procedure depends on who added it.
        $cure = if ($sameBodyComment -cmatch $moundCommentPattern) {
                    "Revoke that one first:  dr-forge key rm $($Matches[1])"
                } else {
                    'Draugr did not write that entry. Remove it in the guest as an Administrator, ' +
                    'after checking it against the public key of its owner.'
                }
        throw ("this public key is already authorized under the comment " +
               "'$(Format-KeyComment $sameBodyComment)', not '$(Format-KeyComment $ReplaceComment)'. $cure")
    } elseif ($sameBody -or ($matched.Count -eq 1 -and $matched[0] -ceq $PubKey)) {
        Write-Host 'This key is already authorized.'
        Write-Host 'DRAUGR_CHANGED=0'
    } else {
        $kept.Add($PubKey)
        Set-KeyLines $kept.ToArray() $exists
        if ($TunnelOptions) { Write-Host 'Installed the tunnel key with the allowed port forwards.' }
        elseif ($matched.Count) { Write-Host "replaced $($matched.Count) authorized key entries for '$(Format-KeyComment $ReplaceComment)'" }
        else { Write-Host "authorized $($incoming.Groups['type'].Value) $(Format-KeyComment $incoming.Groups['comment'].Value)" }
        Write-Host 'DRAUGR_CHANGED=1'
        $lines = $kept.ToArray()
    }
    # Show the current entries so the operator can review the result.
    Show-KeyComments $lines
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
