---
name: draugr
description: Identify the Draugr mound and explain what the operator must do on the host. Use for blocked hosts, Git handoff, ports, Forge access, rebuilds, and service credentials.
---

# Work inside a Draugr mound

A **mound** is a Docker sandbox with its own kernel on a Windows machine.
`IS_SANDBOX=1` identifies the sandbox. Give the operator the value of
`SANDBOX_NAME` if they have more than one mound. In a test, sbx also set
`SANDBOX_VM_ID` and `SANDBOX_ID`. `hostname` was unavailable.

The **operator** runs Draugr's `dr-*` commands and `sbx` from WSL on the host.
If you need one of those commands, give the operator the command and its
purpose. Ask for the output when it matters.

A **Forge** is an optional Windows VM. You reach it over SSH after the
operator authorizes the mound. The **vault** is a read-only share the Forge
can use.

## Check which working tree you have

```
/c/Code/<project>        your working tree. A CLONE, taken when this mound was made
/run/sandbox/source      the real repository of the operator. LIVE, and read-only
```

With a clone, the operator fetches your commits. They use `dr-send` to
send you theirs. Read current host files under `/run/sandbox/source`.
That mount is read-only. A Git remote that points to it rejects pushes.

If the source mount is absent, check for `DRAUGR_CLONE=false`. In that
mode, your working tree is the host tree. Your edits appear there immediately.

## Host commands

| Task | Command or owner |
|---|---|
| Identify and allow a blocked host | The operator runs `dr-policy --denied`, then `dr-policy --allow <host>` if they approve. |
| Keep a host for future sessions | You update the kit's setup commands. The operator keeps the host with `dr-kit adopt`. |
| Receive your commits | The operator runs `dr-sync`, then `dr-diff` and `dr-merge`. |
| Send you commits | The operator runs `dr-send`. They arrive as `host/<branch>`. |
| Copy an uncommitted file out | The operator runs `dr-cp <path> .`. |
| Transfer a large data file | The operator runs `dr-data`. |
| Publish a port | The operator runs a command such as `dr-ports 5173`. |
| Apply a kit change | The operator runs `dr-kit apply` or `dr-up --recreate`. |
| Run a Forge command | You run `ssh <vm>.forge <command>` from the mound. |
| Save or restore memory and conversations | The operator runs `dr-mem export` or `dr-mem import`. |
| Sign in to a service | The operator runs `sbx secret set <service> --sandbox <mound>` if the task needs it. |
| List Draugr commands | The operator runs `dr` with no arguments. |

## Work in a Forge

Connect from the mound with `ssh <vm>.forge`. The mound proxy carries SSH to
`host.docker.internal:18022` on Windows and on to the guest. The project
needs `DRAUGR_WIN_REACH="18022"`. When the mound and Forge are up, the
operator runs `dr-forge key add` from the project directory. That command creates
the key in the mound, configures its SSH alias, and gives the guest its
public key.

Use the fixed port 18022. The AppSandbox relay can choose a new port
while logs or API responses still show the old one. All Forge aliases
use the same fixed port. The tunnel supervisor decides which guest
answers. If the guest looks wrong, report what you reached.

The operator manages VMs through `dr-forge`. Use SSH to work inside the guest.
The operator handles VM creation, removal, snapshots, and configuration.
Keep the AppSandbox API and its credentials on the host. The host can run
`dr-sync`, `dr-diff`, and `dr-merge` for the VM, or `dr-data` for large files.

### Session 0 is not the desktop

SSH lands you in **session 0**, which has no desktop. The operator watches
**session 1**, the one the VNC viewer shows. A program you start from
session 0 runs where they cannot see it, so when it stops in front of a
dialog, the one person who could clear it does not know it is there.

Do not start a graphical program, or anything you may want help with, from
session 0.

### Pipe a script, do not quote one

A command typed after the host name crosses your shell, SSH, `cmd.exe` and
PowerShell, and each of the four has its own idea of a quote. Pipe the
script in instead. Then nothing is quoted at any layer, and the whole
script runs together. There is also no length limit: `cmd.exe` caps a
command line at 8191 characters, and standard input has no cap at all.

```sh
ssh <vm>.forge draugr-exec    < build.ps1
ssh <vm>.forge draugr-visible < setup.ps1
```

`draugr-exec` is **headless**: no window, and it needs nobody signed in.
`draugr-visible` is **visible**: it runs the script in session 1, in a
window with its own title and colour. Use `draugr-visible` for anything the
operator should see or might have to rescue, such as an installer, a
sign-in, a dialog, or the editor.

Ask before you rely on it. `ssh <vm>.forge draugr-visible --check` answers 0
when somebody is signed in at the guest console, 1 when nobody is, and 2
when it cannot tell.

Standard output is your script's own. A diagnostic from the wrapper begins
`draugr-exec:` or `draugr-visible:`. The exit code is your script's, and 125
means the wrapper itself refused.

### Each call is a new process

Pass a working directory on every call and set any environment variable
again. Each call runs a fresh PowerShell process, even when the connection
is reused, so nothing a previous call set survives.

The logon is a different matter, and it is not always new. Your mound reuses
one SSH connection for a burst of commands, and Windows gives a connection
one logon, so those calls share it. What the logon holds therefore does
survive: an SMB mount made by one call is still there for the next. Do not
treat a new call as a clean slate.

Do multi-step work in **one** piped script even so. A script carries its own
working directory and its own variables, and it does not depend on whether
the connection happened to be reused.

### Jobs that outlive the call

`draugr-visible --detach` prints a job id and returns at once, which is what
to use for a build that takes hours. Read it back with `draugr-job`:

```sh
ssh <vm>.forge draugr-job list
ssh <vm>.forge draugr-job status <id>
ssh <vm>.forge draugr-job log <id> --tail 50
ssh <vm>.forge draugr-job stop <id>
```

A detached job does its own mounting. It runs in a logon of its own, so a
share the submitting call mounted is not there for it.

`draugr-job list` also finds work you have forgotten, which makes it the
first thing to run after your context has been compacted.

### Look at the desktop

`ssh <vm>.forge draugr-shot` takes a picture of the whole desktop and
**prints the path it wrote**, so you do not need to know that path in
advance and can read the file straight back. It runs from session 0 and
shows session 1, so it is how a shell-only agent sees a visual result.

### Move files with SFTP

```sh
sftp <vm>.forge
sftp> put build.zip work/build.zip
sftp> get work/out/report.txt
```

Use a home-relative path on the Forge side. A drive-qualified remote path
such as `D:\work\build.zip` is read under the Forge user's home rather than
as an absolute path, which puts the file somewhere you did not mean. The
other side of a `put` or a `get` is a path in the mound.

### Prefer not to touch the UI

Flags and configuration files first. In-app scripting second. UI Automation
only for what exposes controls. A screenshot last, to confirm what happened.

### Open a gateway share

From the Forge's Windows PowerShell, sign in to the vault with the
credential already installed in the guest. Run these commands in the
same SSH logon that needs the shares. A new logon needs its own SMB login.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\draugr-vault\mount-vault.ps1"
net.exe view '\\127.0.0.1'
```

Use a listed share as a UNC path, for example `\\127.0.0.1\mount-tabulua`.
The operator lists read-only mounts in the gateway's `DRAUGR_MOUNTS`
and approves the paths in `DRAUGR_FORGE_EXPORTS`. If a fresh SSH
connection returns `Access is denied`, check whether that logon has
connected to SMB. Keep the password in the guest and use the mapper.

## Keep credentials on the host

sbx stores credentials on the host and the proxy authenticates requests.
A test of agent requests found the same result with a different token,
no header, or the real sign-in. The proxy fills in the credentials.

- Keep tokens out of the conversation, files in the mound, and
  `DRAUGR_ENV`. For read access to a private repository or other files,
  ask the operator for a local copy with `DRAUGR_MOUNTS=<path>:ro`.
- If a service needs a login, name `sbx secret set <service> --sandbox <mound>`.
  Scope the credential to this mound. A global secret affects every mound.
- Explain the access the credential grants. For example, a token from
  `gh auth token` can grant access to many repositories. Name the
  repository you need so the operator can choose a narrower token.
- Ask before reading licensed material such as an engine or partner
  SDK. The model provider may receive material that the agent reads.

## Report what the operator needs

Name the resource, the evidence, the host command, and what the command
changes. For example:

> The build needs `registry.example.com`. The proxy returned HTTP 403
> for that host. Check the response and `dr-policy --denied` on the host.
> If you approve the access, run `dr-policy --allow registry.example.com`.
> This applies to the current mound. Use `dr-kit adopt` to keep it.

See **draugr-recreate** before you suggest anything that replaces the mound.

## Common mound behavior

- When the proxy returns HTTP 403, read the body for the reason. A raw TCP
  request can time out for a missing rule or a stopped service. A timeout
  alone cannot tell you whether the service is running.
- `sudo -n` works without a password. The agent runs as user `agent`,
  UID 1000.
- `localhost` is the mound. For a Windows service, use
  `host.docker.internal` after the operator opens a port through
  `DRAUGR_WIN_REACH`. For a WSL service, use its current WSL address
  after the operator opens a port through `DRAUGR_WSL_REACH`.
- In a Claude Code mound, the agent is a binary at
  `~/.local/share/claude/versions/<version>`. The image has no Node.js or npm.
- Mounds created by newer sbx versions can mount the shared skills
  directory read-only. Mounds created earlier can keep a writable mount.
- The mound can stop about 30 seconds after the last session ends.
  Ask the operator to keep a session open if a job must keep running.

## Related skills

- **draugr-kit** covers build setup and network rules.
- **draugr-handoff** covers commits, files, and ports.
- **draugr-recreate** covers backup and restore before a rebuild.
