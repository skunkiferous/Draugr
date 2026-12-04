# Clear the Windows known_hosts entry for a removed Forge VM.
# rm.ps1 and layer.ps1 load this function.
#
# vm.ps1 connects with HostKeyAlias=draugr-<vm>. Each VM has its own
# saved key even when several VMs use the same host port. ssh keeps the
# entry after VM removal. If a VM reuses the name, accept-new correctly
# rejects the changed key until the stale entry is removed.
#
# vm.ps1 uses the Windows user's default %USERPROFILE%\.ssh\known_hosts.
# The WSL known_hosts file is separate.

function Clear-ForgeHostKey([string]$Vm) {
    if (-not $Vm) { return $null }
    $kh = Join-Path $env:USERPROFILE '.ssh\known_hosts'
    if (-not (Test-Path $kh)) { return $null }
    $alias = "draugr-$Vm"

    # ssh-keygen -R can find hashed aliases and saves a backup in
    # known_hosts.old.
    if (-not (Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue)) { return $null }

    # Compare line counts because ssh-keygen -R may return success
    # even when it found no entry.
    $before = @(Get-Content $kh -ErrorAction SilentlyContinue).Count

    # ssh-keygen reports a removal on stderr. Windows PowerShell with
    # Stop can treat redirected native stderr as a terminating error.
    # Temporarily use Continue for this call.
    $eapWas = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $null = & ssh-keygen.exe -R $alias -f $kh 2>&1 }
    catch { return $null }
    finally { $ErrorActionPreference = $eapWas }

    $after = @(Get-Content $kh -ErrorAction SilentlyContinue).Count
    if ($after -lt $before) { return "Removed the saved SSH host key for '$alias' from $kh." }
    return $null
}
