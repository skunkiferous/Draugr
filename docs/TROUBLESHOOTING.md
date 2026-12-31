# Troubleshooting

Run `dr-doctor` first. Use `DRAUGR_DEBUG=1` to see the sbx command
that Draugr runs. When a command fails, try the named sbx command
directly to see its own error.

Run PowerShell examples in a Windows terminal. sbx is a Windows
program and WSL may not have it on `PATH`.

## Setup

### `dr-sync` fails with `Connection refused`, or `ssh: Could not resolve hostname`

WSL has its own `~/.ssh/config`, separate from that of Windows. `sbx setup ssh` writes only the
Windows one.

```bash
dr-setup            # writes the *.sbx block into WSL's config
dr-setup --print    # see what it would write, first
```

### `cannot find sbx.exe`

Draugr checks `PATH`, `%LOCALAPPDATA%`, and the usual install paths on
your drives. If it cannot find sbx, give it the installed path.

```bash
export DRAUGR_SBX=/mnt/c/path/to/sbx.exe
```

### `sbx: command not found`, when you run it yourself

Run commands such as `sbx secret`, `sbx diagnose`, and `sbx reset`
from a Windows terminal. Use Windows for commands that open a browser,
such as OAuth sign-in.

If you also want `sbx` in WSL, use a function that quotes the path.
Alias expansion can split an install path that contains a space.

```bash
export DRAUGR_SBX="$(wslpath "$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '
')")/DockerSandboxes/bin/sbx.exe"
sbx() { "$DRAUGR_SBX" "$@"; }
```

Draugr also reads `DRAUGR_SBX` when it starts.

### `sbx` commands hang, or say the daemon is unreachable

```powershell
sbx daemon status
sbx diagnose
```

Reboot Windows after enabling hypervisor features. `sbx diagnose`
checks settings on the Windows host.

### `<path> is not on a Windows drive`

Move the repository under a Windows drive such as `/mnt/c/`. sbx needs
a Windows path for the workspace. A `subst` drive for a WSL path failed when sbx tried to start the container in clone mode.
[Test details](DESIGN.md#repos-on-ext4-via-a-subst-drive)

### WSL offers to move your project off the Windows drive

WSL shows a "Performance Tip" toast when an I/O-heavy program such as `git`
runs against a Windows drive, and offers to move your project to the Linux
file system. Do not follow it. Draugr requires the opposite, for the reason
in the previous entry, and `dr-doctor` fails a project that is not under
`/mnt/<drive>/`. Draugr also causes the toast: `dr-sync`, `dr-merge`,
`dr-send` and `dr-status` all run Git on the host repository.

The toast's own "Don't Show Again" button cannot work. It runs `wslhost.exe`,
which writes the setting with `RegSetKeyValueW`. That function opens a
registry subkey and never creates one, so on a machine where the
`Notifications` key does not exist the write fails. `wslhost.exe` is
headless, so the click looks like it worked and the toast comes back.

`reg.exe add` does create the missing key. Run this from WSL:

```bash
reg.exe add 'HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss\Notifications' /v DrvFsPerfDisabled /t REG_DWORD /d 1 /f
wsl.exe --shutdown
```

The single quotes keep the backslashes intact. `HKCU` needs no elevation.
The shutdown is needed because WSL reads the setting once, when a session's
telemetry worker starts.

Draugr never writes this value for you. `dr-doctor` reports it and names the
command, and says nothing once any non-zero value is set.

### `Failed to add the host to the list of known hosts`

```text
Failed to add the host to the list of known hosts (<sbx home>/sandboxes/config/ssh/known_hosts)
```

ssh writes that file and does not create the directory above it. The
connection still works and `dr-sync` still reports correctly, so this is
noise rather than a failure, but it appears on every transfer.

`dr-setup` now creates the directory. On a machine configured by an older
version, run it again, or make the directory yourself using the path in the
message. `dr-doctor` reports a missing one and prints the `mkdir` command.

### `global network policy has not been initialized`

Every `sbx create` fails with this line, so no mound starts, for any
project. `sbx reset` leaves a machine in this state.

```powershell
sbx policy init balanced
```

That writes default-deny plus the default allow rules. `dr-doctor` reports
the missing policy and names this command.

### `jq: command not found`

```bash
sudo apt install jq
```

Draugr uses `jq` to read `sbx ls --json`.

## Sessions

### `dr-go` refuses: uncommitted changes

The clone starts from committed history. Commit the changes or move
the files outside the repository. The agent can read stashed files
through the source mount. To start the agent with the current changes
on the host, run

```bash
dr-go --dirty
```

Changed files that match `DRAUGR_DATA` do not block the clean-tree check.

### `dr-go` refuses: credential-shaped files

The scan found an untracked file name that can indicate credentials.
The agent can read ignored files through the source mount. Move the
file outside the repository. Set `DRAUGR_SCAN_FAIL=warn` only if you
want to continue after reviewing it.
[Which files the agent can read](SECURITY.md#trap-1--what-the-agent-can-read)

### `dr-go` needs a terminal

Interactive attach needs a terminal. Without one, sbx can fail with
`inspect exec: context deadline exceeded`. To run one command without a
terminal, use

```bash
dr-shell -- <command>
```

### Ctrl+Z kills the session with "inspect exec: context deadline exceeded"

Run `dr-config DRAUGR_ATTACH` to check the setting. The default `ssh`
supports job control. With `DRAUGR_ATTACH=sbx`, Ctrl+Z stops the Windows
relay before the keystroke can reach the agent. The relay can then time
out and drop the interactive session.

With SSH, Ctrl+Z suspends the agent and opens a shell inside the mound.
Run `fg` to resume the same session.

### Codex says it copied, but nothing arrives in the Windows clipboard

sbx provides a clipboard bridge through `WAYLAND_DISPLAY`. Codex can
copy into the bridge even when sbx's `clipboard.textCopy` setting
blocks forwarding to Windows. That setting is off by default.

Draugr launches Codex with `WAYLAND_DISPLAY=none` so it uses the
terminal's OSC 52 copy feature. In Windows Terminal, the copy can work
while Codex calls it unconfirmed and leaves the selection highlighted.
Start a new `dr-go` session to pick up the setting. `dr-shell` does
not add the agent's environment.

If your terminal does not support OSC 52, hold Shift and drag in
Windows Terminal to let the terminal select the text. You can also
enable the sbx bridge and point Codex to it. This lets any process in
any mound on that machine write to the Windows clipboard.

```bash
  sbx settings set clipboard.textCopy true
  DRAUGR_ENV="WAYLAND_DISPLAY=wayland-0"     # then: dr-go
```

`dr-go` reports that `DRAUGR_ENV` replaces its default for Codex.

### Codex refuses every prompt: "model is not supported ... with a ChatGPT account"

```text
ERROR: {"detail":"The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account."}
```

The account lacks access to the selected model. sbx configures Codex
to use its proxy but can leave the model unset, so Codex picks its
default. Signing in again leaves that choice in place. Name a model
that your account offers.

```bash
DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"      # then: dr-go
```

To see which models your account offers, read the cache written by
Codex on the host after sign-in.

```bash
jq -r '.. | .id? // empty' ~/.codex/models_cache.json | sort -u
```

Leave the agent and run `dr-go` again. It passes the new arguments
when it attaches.

### Every prompt fails with `401 OAuth access token has expired`

The host's Anthropic credential has expired. The sbx proxy fills in the
authorization header. `sbx secret ls` confirms only that a secret exists.
From a Windows terminal, open the service and scope picker.

```powershell
sbx secret set
```

Update the credential in the sbx secret store. The proxy uses its
stored value in place of a token passed from the mound. Updating a
shell variable such as `ANTHROPIC_API_KEY` or passing it through
`DRAUGR_ENV` cannot change that value. A secret for one sandbox takes
priority over a global one.

```powershell
sbx secret set draugr-<project> anthropic
```

Claude Code can show `API Usage Billing` even with a placeholder token.
Check the result of the first prompt after updating the secret.

### The agent seems to have forgotten everything

For Claude Code, check the project path. It names the memory directory
from the absolute path, which differs on Windows, WSL, and the mound.

```bash
dr-mem status       # shows all three keys and what is on each side
```

If the mound uses a key Draugr did not expect, the report lists the
directories it finds. [Memory workflow](WORKFLOW.md#memory)

### The agent can read a memory but cannot write new ones

sbx copies files in as root. `dr-mem import` tries to give the agent
ownership and warns if that fails. To fix the ownership, use the
path for that project's memory directory.

```bash
dr-shell -- sudo -n chown -R agent:agent ~/.claude/projects/<key>/memory
```

---

## Getting work in and out

### `dr-sync` says there is nothing, but the agent definitely committed

Run `dr-status` to see what the host knows about the mound.

```bash
dr-status
```

The tracking ref describes the last fetch. If the agent used another
branch, `dr-sync` fetches it and reports it as work outside the
tracked branch. Set `DRAUGR_BRANCH` for `dr-diff` to review it.

### `dr-merge` refuses

Commit or stash any local changes before merging. If the agent
committed nothing, `dr-merge` reports "Nothing to merge" and succeeds.

### I removed the sandbox and lost work

Look for preserved refs on the host before giving up on the work.

```bash
git for-each-ref refs/sandboxes/
```

Use `dr-rm` to check the mound for unfetched commits before removing it.

### A web server in the sandbox is not reachable from Windows

Ports must be published, and Draugr publishes them to Windows loopback:

```bash
dr-ports 5173                    # on a running mound
DRAUGR_WIN_PUBLISH="5173:5173"   # or in config, for every session
```

Publishing makes a mound service available to Windows. To let the
mound reach a host service, use the reach setting for its machine.
[Windows reach](CONFIG.md#draugr_win_reach)
[WSL reach](CONFIG.md#draugr_wsl_reach)

`dr-sync` uses SSH because the sbx Git daemon binds to Windows loopback
on a port that can change after startup. WSL cannot use that loopback
as its own.

## Builds and the network

### Builds fail with network errors

The sandbox denies each host that matches no allow rule. Find what is really in force:

```bash
dr-policy --check registry.example.com
dr-policy --allow registry.example.com     # temporary, on the running mound
```

Save a host the project needs in its kit. The kit adds rules to the
machine defaults. Use `dr-policy --defaults` to see those defaults.

### The kit changed but the sandbox did not

`dr-up` reports a change to the kit. The way to apply it depends on
whether you added a kit or edited one already in use.

```bash
dr-kit validate     # before you find out the hard way
dr-kit apply        # kits ADDED to the end of DRAUGR_KIT: added in place, clone kept
dr-up --recreate    # a kit EDITED, removed or reordered: the only thing that applies it
```

`dr-kit apply` can add a kit at the end of the list. sbx refuses to
add a kit it already has and reports `duplicate kit name`. In a test,
adding a kit kept the old rules. Recreate the mound to apply kits that
you changed, removed, or reordered.

### The name of the mound has a capital letter in it

sbx uses the mound name when it builds the image for an in-place kit
addition. Image names cannot contain uppercase letters or a plus sign.
An older mound called `draugr-MyApp` can therefore report this error.

```text
500 Internal Server Error: swap-image: commit original container:
invalid reference format: repository name (sandboxes-swap/draugr-MyApp) must be lowercase
```

`dr-kit apply` checks the name before starting the operation. Draugr
0.10 and later use lowercase by default. sbx has no rename command.

### `dr-up` says this repo already has a mound under an older name

Draugr 0.9 and older used `draugr-MyApp` for `C:\Code\MyApp`. Current
versions use `draugr-myapp` by default. `dr-up` stops when it finds the
old mound. To keep it, give the old name in the project configuration.

```bash
echo 'DRAUGR_SANDBOX=draugr-MyApp' >> .draugr.conf
dr-trust .draugr.conf       # Draugr reads no configuration that you have not trusted
```

An uppercase name still blocks `dr-kit apply`. If you want the new
name, remove the old mound after saving its commits and context.

```bash
dr-rm draugr-MyApp          # tests first for unfetched commits and unexported memory
dr-up                       # builds draugr-myapp, with every kit of the list
```

`dr-rm` checks for unfetched commits, unexported context, and temporary
network rules before removing the old mound. `dr-ls` recognizes both names.

### `dr-up` fails with `500 Internal Server Error: failed to run sandbox container`

Look under `sandboxd recorded:` in the output of `dr-up` for the
failed command, its exit code, and its output. You can also read the
log directly.

```bash
# $DRAUGR_SBX is the path to sbx.exe - see "sbx: command not found" above
log="$(dirname "$(dirname "$DRAUGR_SBX")")/sandboxes/state/sandboxd/daemon.log"
jq -r 'select(.level == "ERROR") | .error' "$log" | tail -1
```

Kit install commands run before sbx fills the workspace. In tests
with sbx 0.37.1, the initial working directory was empty and the
repository was read-only under `/run/sandbox/source` in clone and
mount mode. This example fails from the empty directory.

```yaml
- command: "uv pip install -r requirements.txt"     # error: File not found
```

Read the source path and put the virtual environment outside the workspace.

```yaml
- command: "uv venv /home/agent/.venv"
- command: "uv pip install --python /home/agent/.venv/bin/python -r /run/sandbox/source/requirements.txt"
```

`dr-kit validate` checks the kit format. It cannot tell whether an
install command can read its inputs.

### `rsync` is missing inside the mound

`dr-data` needs rsync on both sides of the transfer. In a test on
sbx 0.53, the Claude Code base image did not include it.

Draugr tries to install rsync in new mounds, and in older mounds when
`DRAUGR_DATA` is set. If the install fails, `dr-up` prints the apt
output and continues. It can fetch the package list itself and retry
if the base kit still holds the apt lists lock.

For an existing mound, use the agent's passwordless sudo to install rsync.

```bash
dr-shell -- sudo -n apt-get install -y rsync
```

A package survives stop and start. A rebuild replaces the filesystem.
Add the install command to the kit if another kit command needs rsync
during creation. `dr-doctor` checks rsync on the WSL side.

## Data transfers

### `dr-data` moved more than I expected

Preview both directions before copying.

```bash
dr-data status      # dry run, both directions, with sizes
```

A pattern without a slash matches at any depth. For example,
`*.sample` matches `vendor/x/y.sample`. Draugr excludes `.git` and `.draugr`.

### `dr-data` deleted something

`DRAUGR_DATA_DELETE=true` copies deletions too and asks before doing so.
A push after you clean the host directory can remove generated files
from the mound. The default is `false`.

## Last resorts

### Sandbox will not start: "block device … used by another process"

Every start returns `500 Internal Server Error: failed to start runtime`, and the daemon log names
the cause:

```
failed to open block device <...>.img: The process cannot access the file because it is
being used by another process. (os error 32)
```

After a hard reset, sandboxd can hold a disk file open during recovery
and then fail to open it again for startup. In a test, `sbx ls` correctly
showed a stopped mound. Stopping the daemon released the file without
a Windows reboot.

```powershell
sbx daemon stop
```

Run the next Draugr command to start a new daemon.

```bash
dr-up
```

Let Draugr start the daemon in the background. `sbx daemon start`
would keep it in your terminal.

`dr-up` recognizes this error from the log and shows the commands
above. `dr-doctor` can warn about a previous start failure. It stops
warning after a later successful start or daemon restart.

### sbx cannot find its own files: every start fails with `GetFileAttributesEx …\sboxd-…`

Either of these:

- A start fails, for every mound. `dr-mem` says the mound did not answer, and quotes sbx:
  `failed to find valid erofs layer blob: GetFileAttributesEx
  C:\Temp\sboxd-<hash>\containerd\root\…: The system cannot find the path specified.`
- sbx does not start its daemon at all, and `daemon-stderr.log` (beside `daemon.log`, see above)
  says `socket state alias "C:\Temp\sboxd-<hash>" is not a directory junction`.

sbx keeps state under `%LOCALAPPDATA%\DockerSandboxes\sandboxes\state\sandboxd`.
It reaches that directory through a short junction. The tested host
used `C:\Temp\sboxd-<hash>`. If the junction goes missing, startup can
leave a plain directory that sbx refuses to use. The mound disks
remain in the state directory.

`dr-doctor` reports the alias path from the daemon log. To inspect it
in Windows, stop the daemon and list the matching entries.

```powershell
sbx daemon stop
Get-Item C:\Temp\sboxd-* -Force | Select-Object FullName, LinkType, Target
```

Leave an entry with `LinkType` set to `Junction` in place. A recursive
delete can follow it into the state directory. If `LinkType` is empty,
inspect the plain directory first. The tested directory held only
empty directories and `resolv.conf`.

```powershell
Get-ChildItem C:\Temp\sboxd-<hash> -Recurse -Force
Remove-Item C:\Temp\sboxd-<hash> -Recurse      # only after LinkType was empty
sbx ls                                         # starts the daemon, which makes the junction again
Get-Item C:\Temp\sboxd-* -Force | Select-Object LinkType, Target   # Junction, to ...\sandboxd
```

### `sbx rm` fails with "stdin is not a terminal"

`dr-rm` runs the sbx removal with `--force` after Draugr's own checks
and prompt. That flag skips the sbx prompt and allows removal with an
old SSH connection open.

### Start over completely

```powershell
sbx reset              # destroys ALL sandboxes and sbx state, including the skills store
```

Save work and export project context before running `sbx reset`.
It also removes the shared skills store.

## Reporting a problem

Include the output of `dr-doctor` and `sbx version`. Run the failing
command with `DRAUGR_DEBUG=1` and include the lines it prints for sbx.
