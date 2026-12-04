# Build commands to stage and run a script in the Forge guest.
#
# In a test, powershell -File printed an error for a missing file and
# returned status 0. Check the path in cmd.exe first and use status 127
# when the file is absent. Real script exit codes still pass through.
#
# Use a generated path with no spaces. In a test, plain double quotes
# caused WSL to lose the backslashes on the way to powershell.exe. A
# bare path survived. Values that contain spaces need escaped quotes.
# See Format-GuestArg in provision.ps1.
#
# Create a directory for each run. A fixed path could still hold an
# earlier file after a failed copy. An existing file in the new
# directory belongs to this run. Check the scp status before running
# it so a failed copy can report its own error.
function Get-GuestRunCommand([string]$Remote, [string]$ScriptArgs = '') {
    return ("if exist $Remote " +
            "(powershell -NoProfile -ExecutionPolicy Bypass -File $Remote $ScriptArgs) " +
            'else (exit /b 127)')
}

# Use backslashes for cmd.exe, -File, and -PubKeyFile. Use forward
# slashes for the scp destination. Both paths refer to the same folder.
#
# Keep the original file names. Removing the whole directory at the
# end avoids a list of files to maintain. A short GUID avoids clashes
# between runs that share a PID after a reboot or start in one second.
function New-GuestRunDir() {
    $n = "draugr-$([guid]::NewGuid().ToString('N').Substring(0, 12))"
    return @{
        Name = $n
        Win  = "C:\Windows\Temp\$n"
        Scp  = "C:/Windows/Temp/$n"
    }
}

# Create the destination before scp. Skip mkdir if it already exists,
# because bare mkdir would then return an error.
function Get-GuestMkdirCommand([string]$Dir) {
    return "if not exist $Dir mkdir $Dir"
}

# Remove the entire staging directory and its files.
function Get-GuestRmdirCommand([string]$Dir) {
    return "if exist $Dir rmdir /s /q $Dir"
}
