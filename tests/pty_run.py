"""Run a shell command in a pseudo-terminal and return its exit status.

    python3 tests/pty_run.py 'dr-go --flag'

dr-go and dr-shell require a terminal. The test runner uses Python
because the sbx base image may lack the script command from bsdextrautils.
Keep this file named pty_run.py so it can import the standard pty module
without importing itself.

The child gets a terminal for stdin, stdout, and stderr. This helper
copies its output but does not copy its own stdin. That keeps a closed
stdin from ending the session early. Use a different helper for tests
that need keystrokes.
"""

import os
import pty
import sys


def main():
    if len(sys.argv) != 2:
        sys.stderr.write("usage: pty_run.py <shell command>\n")
        return 2

    pid, master = pty.fork()
    if pid == 0:
        # pty.fork attaches the child to the terminal on all three streams.
        os.execvp("bash", ["bash", "-c", sys.argv[1]])

    # Let callers inspect the output. On Linux, reading the terminal after
    # the child exits can raise EIO. Treat that as the end of the session.
    while True:
        try:
            data = os.read(master, 1024)
        except OSError:
            break
        if not data:
            break
        os.write(1, data)

    status = os.waitpid(pid, 0)[1]
    os.close(master)

    # Follow the exit status convention used by script -e.
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


sys.exit(main())
