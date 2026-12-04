# preflight.ps1: check that the Forge VM can reach a site through its proxy.
#
# provision.ps1 runs this in the guest before downloads. Run it before
# starting Unreal, Visual Studio, or a build. The VM uses a reverse SSH
# tunnel through 127.0.0.1:3128 for network access.
#
# HTTP 000 means curl got no response. HTTP 500 means tinyproxy could
# not reach the site. Other HTTP codes, including a 403 from the site,
# show that the request reached it.
#
# Exit 0 means the request reached the site. Exit 1 means it could not
# reach it. Exit 3 means the check itself failed.
#
#   powershell -ExecutionPolicy Bypass -File .\preflight.ps1 [-Url https://www.unrealengine.com/] [-Proxy 127.0.0.1:3128]

param([string]$Url = 'https://www.unrealengine.com/',
      [string]$Proxy = '127.0.0.1:3128')

# Use Windows curl by full path. The MSYS2 version can appear first
# on PATH. It removed the braces from %{http_code} in a test. The
# probe then reported success against a dead port. It also wrote an
# ordinary file named NUL when given -o NUL.
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
if (-not (Test-Path $curl)) {
    Write-Host "preflight: Cannot find curl at $curl. The network check stopped." -ForegroundColor Red
    Write-Host '  This check needs the curl executable that ships with Windows 11.'
    exit 3
}
$code = & $curl -s -x "http://$Proxy" -o NUL -w '%{http_code}' --max-time 25 $Url

# Require a three-digit status. An invalid reply means the check failed.
if ($code -notmatch '^[0-9]{3}$') {
    Write-Host "preflight: The network check failed before it could verify access." -ForegroundColor Red
    Write-Host "  curl returned '$code' for %{http_code}. Expected a three-digit status."
    Write-Host "  Check the curl executable at $curl."
    exit 3
}

if ($code -eq '000' -or $code -eq '500') {
    Write-Host "preflight: Could not reach $Url through $Proxy. curl returned $code." -ForegroundColor Red
    Write-Host "  On the host, go to the project that names this Forge."
    Write-Host "    dr-forge up        # starts the gateway, VM, and tunnel"
    Write-Host "  To see which part is down without starting it, run"
    Write-Host "    dr-forge doctor"
    exit 1
}

Write-Host "preflight: Reached $Url through $Proxy. HTTP $code." -ForegroundColor Green
exit 0
