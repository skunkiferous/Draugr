# Install the UI Automation MCP server and AutoHotkey in the Forge base.
#
# Run in the guest over SSH with the tunnel up. kits/base allows the
# download hosts: **.astral.sh, pypi.org, files.pythonhosted.org,
# github.com, and **.autohotkey.com.
#
# The MCP server reads controls by name and returns coordinates. AutoHotkey
# can replay actions in windows that have no accessible control tree. The
# test found zero controls in Slate and CEF windows from Unreal Editor and
# Epic Games Launcher. See the desktop automation section of docs/FORGE.md.
#
# SSH runs in session 0, away from the desktop. In a test, AutoHotkey gave
# "Target window not found", WinGetList() was empty, and UI Automation found
# no controls. The MCP server in session 1 listed the desktop windows.
# Use windows-mcp install to register the desktop task. A plain serve
# command runs in the current session.
#
# Use the pinned artifacts and verify their hashes. Bind windows-mcp auth
# to 127.0.0.1 because the default is 0.0.0.0. Use /mcp as the endpoint.
# /mcp/ returns 307, and a client can fail if it does not repeat the POST.
# Keep the key in ~/.windows-mcp/config.toml inside the guest.
#
# The test used 41 MB for uv, 60 MB for CPython 3.14, 153 MB for the server
# environment, and 4.3 MB for AutoHotkey. The wheel cache used 150.7 MB before
# and after uv cache prune because the entries remained in use. -CleanCache
# runs uv cache clean. A later install downloads the wheels again.
#
#   powershell -ExecutionPolicy Bypass -File .\install-automation.ps1
#   powershell -ExecutionPolicy Bypass -File .\install-automation.ps1 -VerifyOnly
#   powershell -ExecutionPolicy Bypass -File .\install-automation.ps1 -CleanCache
#
# Use port 8765. The Unreal MCP plugin in UE 5.8 uses
# http://127.0.0.1:8000/mcp in the editor process.
param(
    [int]$Port = 8765,
    [string]$AhkDir = 'C:\Tools\AutoHotkey',
    # When you update an artifact, update its version and SHA256 together.
    # Compare Get-FileHash -Algorithm SHA256 with the value published by
    # the vendor. uv publishes a .sha256 release asset. AutoHotkey publishes
    # AutoHotkey_<v>.zip.sha256. The recorded values matched both artifacts.
    [string]$UvVersion  = '0.13.10',
    [string]$UvSha256   = '297b3881fe1adfb922becc2c1613202abb41dc83ea5ff43d472aa087ca1f8683',
    [string]$AhkVersion = '2.0.32',
    [string]$AhkSha256  = '384a4c125e8d7b5b77ddbd5a593ec761d3e9e96e97a95931cf56e9a077fda114',
    # Use the pinned Python version so uv can install prebuilt wheels. In a
    # test without the pin, uv selected 3.15.2. PyYAML 6.0.3 had Windows
    # wheels for cp313 and cp314, so uv tried to build it and stopped with
    # "Microsoft Visual C++ 14.0 or greater is required". Python 3.14.8 worked.
    # When the dependencies provide wheels for a later version, test it
    # with -PythonVersion.
    [string]$PythonVersion = '3.14',
    # Choose how the server console appears in the desktop session:
    #   Normal     Show a titled console.
    #   Minimized  Keep a titled entry in the window list.
    #   Hidden     Hide the console. See Set-McpWindow.
    [ValidateSet('Normal', 'Minimized', 'Hidden')]
    [string]$McpWindow = 'Minimized',
    [switch]$VerifyOnly,
    [switch]$CleanCache,
    [switch]$ShowKey
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # through ssh, progress records become CLIXML noise

$uvBin = "$env:USERPROFILE\.local\bin"
$uv    = Join-Path $uvBin 'uv.exe'
$wmcp  = Join-Path $uvBin 'windows-mcp.exe'
$cfg   = "$env:USERPROFILE\.windows-mcp\config.toml"

# Set the console title, color, and display mode after windows-mcp install.
# The --force install replaces start-server.cmd with its own template.
#
# Task Scheduler gives cmd.exe a console in the interactive session. A
# test with pythonw.exe still showed the cmd window because cmd /c waits
# for its child. wscript.exe starts without a console and passes the
# requested display mode to the .cmd file through VBScript. cmd still
# redirects the server logs.
#
# The test image had Windows Terminal 1.18.10301.0 in session 1.
# where wt.exe from SSH missed the app alias in session 0. Use the
# launcher display mode because start /min depends on the terminal.
#
# Session 0 cannot see the console title in session 1. View the
# desktop over VNC to inspect it.
function Set-McpWindow([string]$StartCmd, [string]$Mode, [string]$Title) {
    if (-not (Test-Path $StartCmd)) {
        Write-Host "  Cannot set the window mode. $StartCmd is missing."
        return
    }
    $txt = Get-Content $StartCmd -Raw

    if ($Mode -ne 'Hidden' -and $txt -notmatch '(?m)^title ') {
        # Set bright white on blue with color 1F after @echo off.
        $txt = $txt -replace '(?m)^@echo off\r?\n', "@echo off`r`ntitle $Title`r`ncolor 1F`r`n"
        Set-Content $StartCmd $txt -Encoding ASCII
        Write-Host "  window title '$Title', with a blue background"
    } else {
        Write-Host '  the console already has a title'
    }

    # Pass the documented WScript.Shell.Run values. 0 hides the console,
    # 7 minimizes it without focus, and 1 opens it normally.
    $show = @{ 'Hidden' = 0; 'Minimized' = 7; 'Normal' = 1 }[$Mode]
    $vbs = Join-Path (Split-Path $StartCmd -Parent) 'run-server.vbs'
    # Rewrite the launcher so a changed -McpWindow value takes effect.
    @(
        "' Draugr made this with lib/forge/guest/install-automation.ps1. Do not edit it.",
        "' wscript.exe is GUI-subsystem, so Task Scheduler gives this no console. The",
        "' show-command below decides whether the console of the server is visible.",
        "CreateObject(""WScript.Shell"").Run """"""$StartCmd"""""", $show, False"
    ) | Set-Content $vbs -Encoding ASCII

    $act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`""
    # Warn if setting the window mode fails. Provisioning can continue.
    try {
        Set-ScheduledTask -TaskName 'windows-mcp-server' -Action $act -EA Stop | Out-Null
        Write-Host "  task window mode set to $Mode"
    } catch {
        Write-Host "  could not set the task window mode to ${Mode}: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# Compare the download with the pinned SHA256. Delete it if the hash
# differs so the file cannot be run by mistake.
function Get-PinnedFile([string]$Url, [string]$Dest, [string]$Sha256, [string]$What) {
    Invoke-WebRequest -UseBasicParsing $Url -OutFile $Dest
    $got = (Get-FileHash $Dest -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $Sha256.ToLower()) {
        Remove-Item $Dest -Force -EA SilentlyContinue
        throw ("The SHA256 for $What differs from the pin. The script rejected the download." +
               "`n  from     $Url" +
               "`n  expected $($Sha256.ToLower())" +
               "`n  got      $got" +
               "`n  If a verified vendor release changed, update the version" +
               " and SHA256 together.")
    }
    Write-Host ("  SHA256 matches the pin ({0} MB)" -f `
                [math]::Round((Get-Item $Dest).Length / 1MB, 1))
}
# Insert the directory before System32 on machine PATH. MSYS2 find.exe
# and sort.exe then take priority over the Windows versions. Entries
# before System32 still take priority, including Windows OpenSSH.
#
# At the head of PATH, MSYS2 ssh.exe replaces Windows OpenSSH and uses
# POSIX rules for HOME, keys, and known_hosts. A test found this with
# C:\msys64\usr\bin first. In a Visual Studio developer shell,
# vcvars64.bat still prepended the MSVC linker. UnrealBuildTool uses an
# absolute linker path.
#
# Windows puts machine PATH before user PATH. MSYS2 has no python.exe,
# so it does not hide the shim in %USERPROFILE%\.local\bin.
#
# Keep this helper and install-base-tools.ps1 in sync. Each script
# runs on its own after transfer to the guest.
function Add-ToMachinePath([string]$Dir, [string]$Before = "$env:SystemRoot\system32") {
    $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $parts = @($cur -split ';' | Where-Object { $_ })
    $norm = $parts | ForEach-Object { $_.TrimEnd('\').ToLower() }
    if ($norm -contains $Dir.TrimEnd('\').ToLower()) {
        Write-Host "  PATH already has $Dir"
        return $false
    }
    $at = [Array]::IndexOf($norm, $Before.TrimEnd('\').ToLower())
    if ($at -lt 0) { $at = 0 }
    $new = @()
    if ($at -gt 0) { $new += $parts[0..($at - 1)] }
    $new += $Dir
    $new += $parts[$at..($parts.Count - 1)]
    [Environment]::SetEnvironmentVariable('Path', ($new -join ';'), 'Machine')
    Write-Host "  added $Dir to machine PATH before $Before"
    return $true
}

# Run the installed server with --help to find out whether its environment
# is whole, and build it again when it is not. uv records the version it
# installed, so a plain install does nothing for an environment that a failed
# earlier run left half replaced: the executable is still there, and the
# first import inside it fails with ModuleNotFoundError. Only --reinstall
# repairs that, and it costs a download, so ask before paying for it.
function Repair-McpTool {
    # Read the output as text. Under Stop, PowerShell 5.1 turns a redirected
    # line of native stderr into a terminating error.
    $eapWas = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $wmcp --help 2>&1 | Out-Null } finally { $ErrorActionPreference = $eapWas }
    if ($LASTEXITCODE -eq 0) { return }
    Write-Host "  $wmcp exited $LASTEXITCODE. Building its environment again."
    & $uv tool install --quiet --reinstall --python $PythonVersion windows-mcp
    if ($LASTEXITCODE -ne 0) { throw "uv tool install --reinstall windows-mcp exited $LASTEXITCODE." }
}

function Get-Mb([string]$p) {
    if (Test-Path $p) {
        [math]::Round((Get-ChildItem $p -Recurse -File -Force -EA SilentlyContinue |
            Measure-Object Length -Sum).Sum / 1MB, 1)
    } else { 0 }
}

if (-not $VerifyOnly) {
    # --- Install uv --------------------------------------------------------------
    if (Test-Path $uv) {
        Write-Host "uv already present: $(& $uv --version)"
    } else {
        # Download the pinned release archive from GitHub. kits/base allows
        # that host.
        Write-Host "installing uv $UvVersion..."
        $zip = Join-Path $env:TEMP "uv-$UvVersion-x86_64-pc-windows-msvc.zip"
        Get-PinnedFile "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip" `
                       $zip $UvSha256 "uv $UvVersion"
        New-Item -ItemType Directory -Force -Path $uvBin | Out-Null
        Expand-Archive -Path $zip -DestinationPath $uvBin -Force
        Remove-Item $zip -Force
        if (-not (Test-Path $uv)) { throw "uv did not appear at $uv" }
        Write-Host "  $(& $uv --version)"
    }

    # --- Install the Python shim -------------------------------------------------
    # uv stores Python under %APPDATA%\uv\python. --default creates the
    # python.exe and python3.exe shims under %USERPROFILE%\.local\bin.
    # That directory comes before the Windows Store alias on user PATH.
    # In the test, python -V showed 3.14.8. The interpreter was already
    # on disk, and adding the shim took 46 ms.
    #
    # uv treats --default as experimental. --preview-features hides the
    # warning. If uv removes this flag, a shim can call uv run python.
    #
    # Check the version before installing. An earlier failed run left a
    # 3.15.2 shim, so checking only the file missed the wrong version.
    # On a repeat install uv can write "Python is already installed. Use `uv python
    # install <request>` to install another version." to stderr. Under Stop,
    # PowerShell 5.1 can turn that into a terminating error if redirected.
    # Use -V to avoid passing a quoted Python program to a native process.
    $pyShim = Join-Path $uvBin 'python.exe'
    $shimVer = ''
    if (Test-Path $pyShim) {
        if ("$(& $pyShim -V)" -match '(\d+\.\d+)') { $shimVer = $Matches[1] }
    }
    if ($shimVer -eq $PythonVersion) {
        Write-Host "python $shimVer already reachable: $pyShim"
    } else {
        if ($shimVer) {
            Write-Host "Python $shimVer is on PATH. Installing the pinned version $PythonVersion."
        } else {
            Write-Host 'installing the Python command'
        }
        $eapWas = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $uv python install $PythonVersion --default --preview-features python-install-default 2>&1 |
                ForEach-Object { Write-Host "  $_" }
        } finally { $ErrorActionPreference = $eapWas }
        # Make sure that the new shim runs the pinned version.
        if (-not (Test-Path $pyShim)) { throw "uv did not create $pyShim" }
        $after = ''
        if ("$(& $pyShim -V)" -match '(\d+\.\d+)') { $after = $Matches[1] }
        if ($after -ne $PythonVersion) {
            throw "$pyShim reports '$after'. The pinned version is $PythonVersion."
        }
    }

    # Read the UTF-8 output of uv and windows-mcp as UTF-8. A test using
    # code page 1252 rendered the dash in the task message incorrectly.
    # This setting applies only to the current process.
    [Console]::OutputEncoding = [Text.Encoding]::UTF8

    # --- Install the MCP server ---------------------------------------------------
    # Stop old servers by executable path before the install. A running
    # server holds files in its own tool environment open, so uv cannot
    # replace that directory and stops with "Access is denied. (os error 5)",
    # leaving the environment half replaced. A fresh guest runs nothing, so
    # only a second provision of the same guest reaches that.
    # Registering the task below needs the same stop: a surviving server can
    # hold server.log and server.error.log open, and the new cmd launcher
    # then fails to open its redirects and exits 1. Nothing starts the server
    # between here and there, so one stop serves both.
    # An older launcher used pythonw.exe, so look for that process too.
    Get-Process python, pythonw -EA SilentlyContinue | Where-Object { $_.Path -like '*\uv\tools\windows-mcp\*' } |
        ForEach-Object { Write-Host "  stopping the running server (pid $($_.Id))"; Stop-Process -Id $_.Id -Force }

    # Pass --python explicitly. uv otherwise selects the newest interpreter
    # for the tool environment, even if the Python shim uses the pin.
    Write-Host "installing windows-mcp on python $PythonVersion..."
    & $uv tool install --quiet --python $PythonVersion windows-mcp
    # Read the exit status. A failed install leaves the executable of the
    # previous one in place, so the path check below cannot see the failure.
    if ($LASTEXITCODE -ne 0) { throw "uv tool install windows-mcp exited $LASTEXITCODE." }
    if (-not (Test-Path $wmcp)) { throw "windows-mcp did not appear at $wmcp" }
    Repair-McpTool

    # --- Create the bearer token and desktop task --------------------------------
    if (Test-Path $cfg) {
        Write-Host "auth config already present: $cfg"
    } else {
        Write-Host 'creating the authentication key'
        & $wmcp auth --transport streamable-http --host 127.0.0.1 --port $Port --force | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "windows-mcp auth exited $LASTEXITCODE." }
    }

    Write-Host 'registering the desktop login task'
    & $wmcp install --transport streamable-http --host 127.0.0.1 --port $Port --force |
        ForEach-Object { "  $_" }
    # Without this task nothing starts the server in the desktop session.
    # When the command failed and the script carried on, the task registered
    # before the guest was renamed survived, and setting the window mode then
    # failed on an account name that no longer resolves.
    if ($LASTEXITCODE -ne 0) { throw "windows-mcp install exited $LASTEXITCODE." }

    # Apply the display mode after install. With Minimized or Hidden,
    # the detached server can keep running after the task returns to Ready.
    # Check the listener below.
    Set-McpWindow -StartCmd "$env:USERPROFILE\.windows-mcp\start-server.cmd" `
                  -Mode $McpWindow -Title 'Draugr: UIA MCP server (leave it running)'

    # --- Install AutoHotkey from the pinned ZIP ----------------------------------
    # Extract the archive without an installer or file association.
    $exe = Join-Path $AhkDir 'AutoHotkey64.exe'
    if ((Test-Path $exe) -and (Get-Item $exe).VersionInfo.ProductVersion -eq $AhkVersion) {
        Write-Host "AutoHotkey $AhkVersion already present"
    } else {
        Write-Host "installing AutoHotkey $AhkVersion..."
        $zip = Join-Path $env:TEMP "AutoHotkey_$AhkVersion.zip"
        Get-PinnedFile "https://www.autohotkey.com/download/2.0/AutoHotkey_$AhkVersion.zip" `
                       $zip $AhkSha256 "AutoHotkey $AhkVersion"
        New-Item -ItemType Directory -Force -Path $AhkDir | Out-Null
        Expand-Archive -Path $zip -DestinationPath $AhkDir -Force
        Remove-Item $zip -Force
    }

    # Add the binary to PATH so scripts can invoke AutoHotkey64 directly.
    Write-Host ''
    Write-Host 'PATH'
    [void](Add-ToMachinePath $AhkDir)
}

if ($CleanCache) {
    $before = Get-Mb "$env:LOCALAPPDATA\uv\cache"
    & $uv cache clean --quiet
    Write-Host "wheel cache: $before MB -> $(Get-Mb "$env:LOCALAPPDATA\uv\cache") MB"
}

# --- Verify the guest automation setup ---------------------------------------
Write-Host ''
Write-Host '--- verification ---'
$bad = @()

# The task can return to Ready after starting a detached server.
# Report its state and then check the listener. Get-ScheduledTask
# can report an absent task. Redirected stderr from schtasks /query
# can cause a terminating error when Stop is active.
$state = Get-ScheduledTask -TaskName 'windows-mcp-server' -ErrorAction SilentlyContinue
if ($state) {
    Write-Host "  task        registered (state: $($state.State))"
} else {
    Write-Host '  scheduled task is missing' -ForegroundColor Red; $bad += 'task'
}

# The listener must run in session 1 to see the desktop. A test
# showed that it took about four seconds to bind after task start.
$c = $null
for ($i = 0; $i -lt 25; $i++) {
    $c = Get-NetTCPConnection -LocalPort $Port -State Listen -EA SilentlyContinue |
         Where-Object { $_.LocalAddress -eq '127.0.0.1' } | Select-Object -First 1
    if ($c) { break }
    Start-Sleep -Seconds 1
}
if ($c) {
    $sess = (Get-Process -Id $c.OwningProcess -EA SilentlyContinue).SessionId
    if ($sess -ge 1) {
        Write-Host "  listener    127.0.0.1:$Port in session $sess"
    } else {
        Write-Host "  listener on 127.0.0.1:$Port is in session $sess. UI Automation needs session 1." -ForegroundColor Red
        $bad += 'session'
    }
} else {
    Write-Host "  nothing listens on port $Port" -ForegroundColor Red; $bad += 'listener'
}

# The token controls access to the desktop through the forwarded port.
# Send one request without a token and require HTTP 401. Then send one
# with the token and require a response other than 401. HTTP 400 for
# an empty JSON-RPC body is enough for the second probe.
#
# Return 0 if no response arrived. There is no StatusCode to read in
# that case.
function Get-McpProbeStatus([string]$Token) {
    $headers = @{}
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "http://127.0.0.1:$Port/mcp" `
             -ContentType 'application/json' -Body '{}' -TimeoutSec 10 -Headers $headers
        return [int]$r.StatusCode
    } catch {
        $resp = $null
        try { $resp = $_.Exception.Response } catch { }
        if ($null -eq $resp) { return 0 }
        try { return [int]$resp.StatusCode } catch { return 0 }
    }
}

$noToken = Get-McpProbeStatus ''
if ($noToken -eq 401) {
    Write-Host '  without a token, the probe returned HTTP 401'
} elseif ($noToken -eq 0) {
    Write-Host '  the probe without a token received no response' `
        -ForegroundColor Red
    $bad += 'auth'
} else {
    Write-Host "  the probe without a token returned HTTP $noToken. It must return 401." -ForegroundColor Red
    $bad += 'auth'
}

# Read the token from the auth_key field in the guest configuration.
$token = ''
if (Test-Path $cfg) {
    $line = @(Get-Content $cfg | Where-Object { $_ -match 'auth_key' }) | Select-Object -First 1
    if ("$line" -match 'auth_key\s*=\s*"?([^"\r\n]+)"?') { $token = $Matches[1].Trim() }
}
if (-not $token) {
    Write-Host "  cannot test with a token. auth_key is missing from $cfg." `
        -ForegroundColor Red
    $bad += 'auth control'
} else {
    $withToken = Get-McpProbeStatus $token
    if ($withToken -eq 401) {
        Write-Host '  the probe with a token also returned HTTP 401.' `
            -ForegroundColor Red
        Write-Host '              make sure that the server uses the token in the guest configuration.' -ForegroundColor Red
        $bad += 'auth control'
    } elseif ($withToken -eq 0) {
        Write-Host '  the probe with a token received no response' -ForegroundColor Red
        $bad += 'auth control'
    } else {
        Write-Host "  with a token, the probe returned HTTP $withToken"
    }
}

$exe = Join-Path $AhkDir 'AutoHotkey64.exe'
if (Test-Path $exe) {
    Write-Host "  autohotkey  $((Get-Item $exe).VersionInfo.ProductVersion)  ($AhkDir)"
} else {
    Write-Host '  AutoHotkey is missing' -ForegroundColor Red; $bad += 'autohotkey'
}

# Report machine PATH. This session can still use an older value.
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';'
$ahkOnPath = $machinePath | Where-Object { $_.TrimEnd('') -ieq $AhkDir.TrimEnd('') }
Write-Host ("  PATH        AutoHotkey {0}" -f $(if ($ahkOnPath) { 'is on machine PATH' }
                                                else { 'is missing from machine PATH' }))
$pyExe = Join-Path $uvBin 'python.exe'
if (Test-Path $pyExe) {
    # Leave native stderr on the console. Redirecting it under Stop can
    # prevent the script from reporting a broken interpreter. Compare the
    # version with -PythonVersion as well as checking that the shim exists.
    $pyV = "$(& $pyExe -V)"
    $pyMinor = ''
    if ($pyV -match '(\d+\.\d+)') { $pyMinor = $Matches[1] }
    if ($pyMinor -eq $PythonVersion) {
        Write-Host "  python      $pyV  ($pyExe)"
    } else {
        Write-Host "  python      $pyV  ($pyExe). Expected version $PythonVersion." -ForegroundColor Red
        $bad += 'python version'
    }
} else {
    Write-Host '  python      the uv directory has no python.exe. Windows can select the Store alias.' -ForegroundColor Yellow
}

Write-Host ("  disk use    uv {0} MB, python {1} MB, venv {2} MB, ahk {3} MB, cache {4} MB" -f `
    (Get-Mb $uvBin), (Get-Mb "$env:APPDATA\uv\python"), (Get-Mb "$env:APPDATA\uv\tools"),
    (Get-Mb $AhkDir), (Get-Mb "$env:LOCALAPPDATA\uv\cache"))

Write-Host ''
if ($ShowKey -and (Test-Path $cfg)) {
    Get-Content $cfg | Where-Object { $_ -match 'auth_key' } | ForEach-Object { "  $_" }
} else {
    Write-Host "The guest stores the bearer token in $cfg. Use -ShowKey to print it."
    Write-Host 'Keep the token out of the repository.'
}
if ($bad.Count) { Write-Host "FAILED: $($bad -join ', ')" -ForegroundColor Red; exit 1 }
Write-Host 'The guest automation setup passed verification.' -ForegroundColor Green
