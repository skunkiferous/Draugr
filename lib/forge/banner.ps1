# banner.ps1: read one line from a socket with BOTH bounds, and make a probe
# field safe to print.
#
# ==> lib/forge/probe.ps1 DOT-SOURCES IT. You do not run this file. <==
#
# WHY IT IS ITS OWN FILE. probe.ps1 is a script with a param block, and it runs
# top to bottom, so nothing can call one piece of it and the suite can only grep
# it. These two functions decide something, need no network, no VM and no
# daemon, and each was wrong in a way that no grep can see. So they live here,
# and tests/forge-ps.bats runs them against a MemoryStream.
#
# WHAT WAS WRONG. The probe read the sshd version line with
# StreamReader.ReadLine() and the socket's ReceiveTimeout. That timeout bounds
# ONE read, and ReadLine loops until it sees a newline. So an endpoint that
# sends a byte at a time and never ends the line keeps the call going for as
# long as it likes, and the string grows the whole time. There was a test
# asserting the read was "bounded at both ends", and it passed, because it
# checked for the connect timeout and the receive timeout -- neither of which is
# a bound on the whole operation.
#
# WHY IT MATTERS. dr-forge status waits here, and so does the far-end check that
# the transfer commands use. That is the one report you read when the channel is
# in doubt, so it is the last thing that may hang.
#
# WHO THE ENDPOINT IS. Whatever holds Windows 127.0.0.1:18022. When the forge is
# down that is any process on this machine that bound the port first, and the
# probe cannot know which. That is why it reports the answer instead of trusting
# it, and why the answer must be unable either to hang the probe or to write
# control characters into the terminal of whoever reads it.

# Read-BannerLine <stream> <deadlineMs> <maxBytes>
#
# Returns @{ text = <the line, with no CR or LF>; why = <why it stopped> }.
# The reasons are separate values because they are different failures, and the
# caller renders them differently:
#
#   line     a newline arrived, so this is a whole line
#   eof      the far end closed first: also whole, possibly empty
#   timeout  the total budget ran out, so the line is a fragment
#   toolong  more bytes than any banner has, so it is a fragment too
#   error    the socket failed, which includes the per-read timeout
#
# ONE BYTE AT A TIME. A banner is short -- RFC 4253 allows 255 characters before
# the CRLF -- and the loop has to stop AT the newline without reading past it
# into the key exchange that follows.
function Read-BannerLine($stream, [int]$deadlineMs, [int]$maxBytes) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $buf = New-Object byte[] 1
    $sb = New-Object Text.StringBuilder
    while ($true) {
        # Checked BEFORE each read, so a stream that always has a byte ready
        # cannot run past the deadline either. A deadline that has already
        # passed reads nothing at all, which is what makes this testable.
        if ($sw.ElapsedMilliseconds -ge $deadlineMs) {
            return @{ text = $sb.ToString(); why = 'timeout' }
        }
        if ($sb.Length -ge $maxBytes) {
            return @{ text = $sb.ToString(); why = 'toolong' }
        }
        try { $n = $stream.Read($buf, 0, 1) }
        catch { return @{ text = $sb.ToString(); why = 'error' } }
        if ($n -le 0) { return @{ text = $sb.ToString(); why = 'eof' } }
        if ($buf[0] -eq 10) { return @{ text = $sb.ToString(); why = 'line' } }   # LF
        if ($buf[0] -ne 13) { [void]$sb.Append([char]$buf[0]) }                   # not CR
    }
}

# Format-ProbeField <text>: one line of it, printable.
#
# CR and LF would split one key=value into two, and the bash side reads this
# output with `read`. The other C0 bytes and DEL are worse than that: they move
# the cursor, and can overwrite what the reader has already been shown. This
# text comes from whatever answered on the port, so it is not Draugr's text.
#
# dr_text_printable in lib/common.sh does the same thing to archive fields, for
# the same reason, and says so in its own comment. Bytes above 0x7f are left
# alone there and here, so that UTF-8 stays readable.
function Format-ProbeField($v) {
    $s = [string]$v -replace '[\r\n]+', ' '
    $s -replace '[\x00-\x1f\x7f]', '?'
}
