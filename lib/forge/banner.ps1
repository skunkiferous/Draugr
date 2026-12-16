# Read one line from an SSH banner with a time and size limit.
# probe.ps1 loads these functions. Tests use a memory stream.
#
# StreamReader.ReadLine kept reading while the server sent one byte at
# a time. A receive timeout only limits one read. dr-forge status and
# the file transfer checks need a bound across reads and a size limit.
#
# Any local process could listen on the pinned Windows SSH port while the
# Forge is down. Treat the response as data and clean it for display.

# Return text without CR or LF, and a reason.
#
#   line     read a newline
#   eof      the other end closed the stream
#   timeout  reached the total time limit
#   toolong  reached the size limit
#   error    the socket read failed, including a per-read timeout
#
# A timeout or size limit can leave part of a line. Read one byte
# at a time to stop at the newline before SSH starts its key exchange.
# RFC 4253 limits the version line to 255 characters before CRLF.
function Read-BannerLine($stream, [int]$deadlineMs, [int]$maxBytes) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $buf = New-Object byte[] 1
    $sb = New-Object Text.StringBuilder
    while ($true) {
        # Check before each read so a stream that keeps sending bytes
        # still reaches the deadline.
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

# Keep each key=value field on one line for Bash. Replace control
# characters that could affect the terminal. Keep higher bytes readable
# as in dr_text_printable.
function Format-ProbeField($v) {
    $s = [string]$v -replace '[\r\n]+', ' '
    $s -replace '[\x00-\x1f\x7f]', '?'
}
