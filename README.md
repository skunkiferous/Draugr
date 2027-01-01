# Draugr

Draugr runs a coding agent in a Docker Sandbox that you control from
WSL. It gives the agent a private clone of one repository by default.
The kernel keeps the host source mount read-only. Draugr helps you
review and merge the agent's work. [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/)

Draugr calls the Linux sandbox a **mound**, after the creature that
guards a burial mound in Norse folklore.

Projects that need Windows can also use a **Forge**, a Windows 11 VM
that AppSandbox runs on the host. An authorized mound can work inside
it over SSH. The guest uses a filtered gateway for network access.
Set `DRAUGR_FORGE` to the VM name to turn on this feature.
[AppSandbox](https://github.com/jamesstringer90/appsandbox) · [Forge guide](docs/FORGE.md)

The author built this project with Claude Code, tested it on Windows
11 with WSL2 and sbx 0.57.0, and is its only user so far. The command
tables below describe Draugr 0.20.0. This README describes the intended
behavior. [Claude Code](https://claude.ai)

## Documentation

| | |
|---|---|
| [docs/SETUP.md](docs/SETUP.md) | From a bare machine to a working session |
| [docs/WORKFLOW.md](docs/WORKFLOW.md) | The daily loop, review, data, memory, skills |
| [docs/CONFIG.md](docs/CONFIG.md) | Each `DRAUGR_*` key, and what happens if you get it wrong |
| [docs/CLAUDE_PLUGINS.md](docs/CLAUDE_PLUGINS.md) | Claude Code plugins in a mound, with no install on your host |
| [docs/AGENT-SUPPORT.md](docs/AGENT-SUPPORT.md) | Claude/Codex support, native plugins, recovery, models, and compatibility |
| [docs/FORGE.md](docs/FORGE.md) | The optional Windows VM: what it is for, and the boundary that it keeps |
| [docs/SECURITY.md](docs/SECURITY.md) | What the agent can and cannot reach, and how we measured it |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Symptoms, causes, fixes |
| [docs/DESIGN.md](docs/DESIGN.md) | Why it has this shape, with the rejected alternatives |
| [docs/HACKING.md](docs/HACKING.md) | **Start here if you read the source**, not with a script |
| [CHANGELOG.md](CHANGELOG.md) | What changed, and when |

---

## Why this exists

Running an agent directly on your machine with
`--dangerously-skip-permissions` gives it your access. A mound limits
what it can reach while letting it work without a prompt for each step.

Docker Sandboxes supplies the isolation. Draugr sets up Git remotes
and translates paths between Windows, WSL, and the mound. It also
transfers data and agent memory.

## The daily loop

Run these commands from WSL.

```bash
cd /mnt/c/src/myproject

dr-go                    # preflight, create-or-start the mound, attach, launch the agent
                         # ... the agent works and commits inside the sandbox ...
                         # Ctrl+Z for a shell in the mound, fg to go back
                         # Ctrl+D when you're done

dr-sync                  # fetch its commits onto draugr/main
dr-diff                  # review what it actually did
dr-merge                 # accept it
git push                 # publish, exactly as you always did
```

`dr-go` checks the daemon, scans for files that may hold credentials,
and creates the mound with your kit if needed. It imports memory and
starts the agent. Later sessions can reuse the mound.

With SSH attach, **Ctrl+Z** suspends the agent and opens a prompt in
the mound. Run `fg` to return to the agent.
[Attach setting](docs/CONFIG.md#draugr_attach)

## The mental model

Your project has a remote, a host repository, and the agent's clone.

```
      YOUR REMOTE  (origin)
           ▲  │
      push │  │ pull                    ← unchanged, exactly as you always did it
           │  ▼
      HOST REPO  ◄────── dr-sync ──────  SANDBOX CLONE
   /mnt/c/src/myproject                 (inside the microVM)
           │
           └──── mounted READ-ONLY ────►  visible to the agent at /run/sandbox/source
```

In clone mode, the agent writes to its clone. The kernel protects
the host source mount from writes. Extra mounts and the shared
skills store have their own permissions. [Safety model](#safety-model)

Fetch the agent's commits with `dr-sync`, review and merge on the
host, then push to your usual remote. Draugr adds its own remote
and leaves `origin` alone. This works with any Git host, with a bare
repository, or with no remote.

## Requirements

| | |
|---|---|
| Windows 11 Pro, x86_64 | Hypervisor Platform feature enabled |
| WSL2 | Draugr runs here. Ubuntu tested. |
| `sbx` ≥ 0.54 | `winget install Docker.sbx`. Docker Desktop is optional. |
| git ≥ 2.40 | on both sides |
| A repo **on a Windows drive** | refer to the next section |
> ### Your repo must live under `/mnt/<drive>/…`
> `sbx.exe` needs a Windows workspace path. Put the repository on a
> Windows drive such as `C:` and open it from WSL through `/mnt/c/…`.
> A Linux path such as `~/code/myproject` cannot be used for clone mode.
>
> Git operations from WSL can run more slowly on a large Windows
> checkout. Windows tools use it directly through NTFS. The mound's
> clone uses ext4 inside the sandbox.
>
> A `subst` drive for a WSL path can work in bind-mount mode. In a clone
> test Git reported dubious ownership. After allowing that path, sbx
> still could not mount it through the Windows network redirector.
> [Test details](docs/DESIGN.md#repos-on-ext4-via-a-subst-drive)

## Install

```bash
git clone https://github.com/YOU/draugr.git ~/draugr
echo 'export PATH="$HOME/draugr/bin:$PATH"' >> ~/.bashrc
exec bash

dr-setup      # one-time: writes the *.sbx block into your WSL ~/.ssh/config
dr-doctor     # verifies everything, tells you exactly what is missing
```

Run `dr-setup` in WSL even if you ran `sbx setup ssh` in Windows. The
Windows command sets up the Windows SSH client. `dr-setup` gives WSL
its own SSH block for `ssh <name>.sbx` and Git's `ssh://` transport.

Set up each project from its repository.

```bash
cd /mnt/c/src/myproject
dr-init       # writes a starter .draugr.conf and trusts it
```

---

## Configuration

Use shell syntax such as `KEY=value` and `#` for comments. Draugr reads
these three files in order.

| File | Scope | Commit it? |
|---|---|---|
| `~/.config/draugr/config` | each project on this machine | n/a |
| `<repo>/.draugr.conf` | this project, shared with the team | **yes** |
| `<repo>/.draugr.local.conf` | this project, only you | no, add it to .gitignore |

The order, from lowest to highest:

```
built-in defaults  →  user config  →  project config  →  project-local  →  DRAUGR_* env  →  flags
```

`dr-config` shows each setting's value and where it came from.

> ### `.draugr.conf` is executed, so you trust it on first use
>
> Draugr runs project configuration as shell code. After reviewing it,
> run `dr-trust` to record its hash in `~/.config/draugr/trusted`.
> If the file changes, review and approve the new version.

### What you will want to change

**The agent, and the size of the mound**

```bash
DRAUGR_AGENT=claude                  # antigravity|claude|codex|copilot|cursor|devin|
                                     # docker-agent|droid|hermes-local|kiro|opencode|shell
DRAUGR_AGENT_ARGS=                   # passed to the agent every time, e.g. "--continue"
DRAUGR_SANDBOX=                      # default: draugr-<repo-folder-name>, lower-cased
DRAUGR_MEMORY=8g                     # default: 50% of host RAM, capped at 32 GiB
DRAUGR_CPUS=                         # default: all
DRAUGR_CLONE=true                    # false = bind-mount your tree READ-WRITE. Think first.
DRAUGR_TEMPLATE=                     # custom container image
```

`DRAUGR_CLONE=false` gives the agent write access to your host working
tree. Draugr asks you to confirm each time you use that mode.

Set `DRAUGR_AGENT_ARGS` to pass the same arguments on each run. To resume
the last session, use the syntax your agent expects.

```bash
DRAUGR_AGENT_ARGS="--continue"       # Claude Code
DRAUGR_AGENT_ARGS="resume --last"    # Codex — a subcommand, and it works here too
```

The attach line shows the arguments Draugr uses. For a single run,
you can clear or replace the configured arguments.

| | |
|---|---|
| `dr-go --bare` | pass the agent **nothing**: a clean session |
| `dr-go -- --model opus` | pass these **instead**: the command line replaces the configuration, and does not add to it |

Draugr passes these arguments to the agent. Use only arguments
that the selected agent understands.

**Network rules and setup commands**

```bash
DRAUGR_KIT=.draugr/kit              # default. A directory, ZIP, git ref or OCI image.
```

Put network rules and setup commands in an sbx kit. `dr-init` writes
a starter kit in the format your sbx version supports. The example uses
the older v2 format. [Kit format](https://docs.docker.com/ai/sandboxes/customize/kits/)

The starter kit links `/mnt/c`, `/mnt/d`, and `/mnt/e` to the drive roots
inside the mound. You can use those paths as you write them in WSL.
[WSL paths inside a mound](docs/WORKFLOW.md#wsl-paths-inside-a-mound)

```yaml
# .draugr/kit/spec.yaml — commit this
schemaVersion: "2"
kind: mixin
name: myproject

caps:
  network:
    allow:
      - internal-registry.example.com   # ADDS to the defaults — see below
    deny:
      - telemetry.example.com           # deny wins over allow

commands:
  install:                          # runs once, at creation
    - command: "npm ci"
      user: "1000"
      description: Install dependencies
```

> ### Your kit is not the full allowlist
> sbx has about 190 machine-wide allow rules. They cover common
> package managers, OS packages, code hosts, and AI services. Your
> kit adds to those rules. Requests that match no allow are refused.
>
> Run `dr-policy` to see the effective rules and their sources.
> Run `dr-policy --defaults` for the machine defaults or
> `dr-policy --check <host>` to check one host. Use a deny rule
> in the kit to narrow the defaults.

Commit the kit so teammates get the same setup. It also works
with `sbx run --kit .draugr/kit`, and you can publish it for other
repositories to use.

`dr-up` reports when the kit differs from what the running mound uses.
Run `dr-kit validate` to check its format before applying a change.
Use `dr-policy --allow <host>` to open a host in the running mound and
`dr-kit adopt` to save a rule the project needs.

sbx records blocked requests in the proxy log. Run `dr-policy --denied`
to see them. Requests that need your approval go to a separate queue.
Requests in that queue never appear in the log.
Run `dr-policy --pending` to see those requests. Both `dr-up` and
`dr-doctor` tell you when requests need your approval.

**A library of named kits**
List kits in `DRAUGR_KIT`, separated by spaces. sbx merges them.
A shared kit can add its setup commands and network rules to
the project's kit.

```bash
dr-kit save lua                  # from the repo that already has the kit you want to reuse
dr-kit list                      # what is in your library

# then in any other Lua project's .draugr.conf:
DRAUGR_KIT=".draugr/kit lua"     # its own kit, plus the shared one
```

`DRAUGR_KIT_STORE` defaults to `~/.config/draugr/kits`. In a test, sbx
could read and pack a kit on WSL ext4 through the UNC path. Workspaces
still need a Windows drive.

`dr-kit save` copies the kit. Editing the shared copy makes each
project that uses it report a kit change until you apply the update.

**Ports and extra material**

```bash
DRAUGR_WIN_PUBLISH="5173:5173 8080:8080"   # a mound port, reachable from Windows
DRAUGR_WIN_REACH="18022"                  # ports on WINDOWS the mound may reach
DRAUGR_WSL_REACH="11434"                  # ports on the WSL machine it may reach
DRAUGR_MOUNTS="/mnt/c/Docs/api:ro"   # extra read-only workspaces
```

A kit can publish a mound port. sbx picks its Windows port, which
can change on a rebuild. Use `DRAUGR_WIN_PUBLISH` for a fixed port,
or `dr-ports` for a publication in the current session.

The reach settings let a mound connect to host services. Use
`DRAUGR_WIN_REACH` for Windows loopback or `DRAUGR_WSL_REACH` for WSL.
WSL can get a different IP address each boot. `dr-up` refreshes the
rule and removes old addresses. Use `dr-reach win` or `dr-reach wsl`
during a session.

Bind a WSL service to `0.0.0.0` for `DRAUGR_WSL_REACH`. Windows
services can stay on Windows `127.0.0.1` for `DRAUGR_WIN_REACH`.
Either setting lets the agent connect to an outside service. Review
and approve a shared project configuration with `dr-trust` first.

A shared configuration can use a name such as `@db` in place of a port number. A binding assigns a local value to a name.
If a project instead specifies `5432`, a mound can reach whatever service uses port 5432 on the machine of whoever runs it.

```bash
# .draugr.conf uses names that each host defines
DRAUGR_WSL_REACH="@db @model"
DRAUGR_MOUNTS="@plugins:ro"
```

```console
$ dr-name set port db 5432
$ dr-name set path plugins /mnt/c/Code/agent-plugins
$ dr-name list
NAME           TYPE   VALUE                      USED BY
db             port   5432                       DRAUGR_WSL_REACH
plugins        path   /mnt/c/Code/agent-plugins  DRAUGR_MOUNTS
```

Draugr reads the bindings from `~/.config/draugr/names`, beside `trusted`. It treats the file as data.
If a binding is missing, `dr-up` stops and prints the command to add it.
Use `dr-name check` in a script. Use `dr-doctor` to see the name report with the other diagnostics.
See [Names for host values](docs/CONFIG.md#names-for-host-values) for the supported keys and types.

**The agent on your own model**

```bash
DRAUGR_MODEL="qwen3.8:27b"           # run the AGENT on this, not on its vendor's cloud
DRAUGR_MODEL_URL="11435"             # a port here (resolved per boot), or a full URL elsewhere
DRAUGR_WSL_REACH="11435"            # required for a bare port - dr-go refuses without it
```

Use `DRAUGR_MODEL` to choose the model that runs the agent. Use a
reach setting to let software in the mound contact a local service.
For a local model on a bare port number, put that port in the
corresponding reach setting.

The agent sends inference requests to the local model. Other network
rules still apply, including sbx's default AI service rules. Use kit
deny rules if the project needs to block those paths.
[Local model network limits](docs/SECURITY.md#running-the-agent-on-a-local-model)

Port 11435 is the query-only Ollama proxy. Ollama's own port 11434
also serves management endpoints such as `DELETE /api/delete`.
`dr-doctor` checks whether the proxy answers.
[Ollama proxy](share/ollama-proxy/)

Draugr selects the local model when you attach. To change it, leave
with Ctrl+D and run `dr-go` again. The model's performance depends on
its size, the available hardware, and the job.
[Local model setup](docs/CONFIG.md#running-the-agent-on-a-local-model)

**Data files that are not ready to commit**: refer to [Working with data files](#working-with-data-files)

```bash
DRAUGR_DATA="tmp/** *.parquet scratch/raw/"   # repo-relative globs
DRAUGR_DATA_PUSH=auto                # auto|manual|off   host → sandbox, before the agent starts
DRAUGR_DATA_PULL=manual              # auto|manual|off   sandbox → host, when you detach
DRAUGR_DATA_DELETE=false             # propagate deletions (rsync --delete)
DRAUGR_DATA_CHMOD=D755,F644          # /mnt/c is mode 777 under WSL; normalise on the way in
```

**Git behavior**

```bash
DRAUGR_BRANCH=main
DRAUGR_REMOTE=draugr                 # name of the git remote pointing at the sandbox
DRAUGR_REQUIRE_CLEAN=true            # refuse dr-go with a dirty tree — the clone only sees commits
DRAUGR_AUTO_SYNC=true                # fetch on detach, before and after dr-merge, and after dr-send
DRAUGR_SEND_MERGE=false              # true makes a plain dr-send fast-forward the agent's branch too
DRAUGR_AUTO_SEND=false               # true sends your commits into the mound when dr-go starts
DRAUGR_AUTO_MERGE=off                # off, ff-only or on: merge the agent's commits when you detach
```

The mound clones committed history. The clean-tree check catches
uncommitted source changes before `dr-go` starts from older code.
It skips paths that match `DRAUGR_DATA`.

**Directories that are not repositories**

```bash
DRAUGR_ON_MISSING_REPO=fail          # fail|create-add-all|create-data-only
```

Clone mode needs a Git repository. The default `fail` stops in a
plain directory. The other options let Draugr create a repository.

| | |
|---|---|
| `create-add-all` | *"this is a code project, and I forgot `git init`."* Commits the files, and gives you a normal repo, with the dirty-tree test on each later session. Names that look like credentials, and `DRAUGR_DATA` patterns, go into .gitignore first, and are never committed. |
| `create-data-only` | *"this is not a code project."* Creates a repo whose `.gitignore` is a single `*`. Thus git tracks nothing, and `git status` is always empty. Your files travel by `dr-data`, and Draugr writes `DRAUGR_DATA="*"` for you. |

Use `create-data-only` for a folder of documents or data. The
working files stay outside Git, so review them with `dr-data status`
and `dr-data diff`. The latter shows text changes and reports names
and sizes for binary or oversized files.
[Diff size limit](docs/CONFIG.md#draugr_data_diff_max)

Only `dr-init` and `dr-up` can create a repository. The new
repository writes `.git/`, a `.gitignore`, and a `.draugr.conf`
to the directory. Reporting commands leave it alone.

**Memory**

```bash
DRAUGR_MEM_SYNC=auto                 # auto|manual|off
DRAUGR_MEM_STORE=~/.local/share/draugr/memory
```

`auto` imports on `dr-up` and exports when you leave the agent.
With `manual`, you choose when to transfer. `dr-rm` still checks for
unexported memory and `dr-status` still reports it. `off` skips those
checks and transfers. The store can be on WSL ext4. Draugr stages the
files on a Windows path for `sbx cp`.

**Safety rails**

```bash
DRAUGR_SCAN=true
DRAUGR_SCAN_PATTERNS=".env *.pem *.key id_rsa credentials.json secrets.*"
DRAUGR_SCAN_FAIL=block               # warn|block
```

See [Safety model](#safety-model) for which files the scan checks.

Use executable scripts under
`.draugr/hooks/{pre-up,post-up,post-create,pre-attach,post-attach,post-sync,pre-rm}`
to run commands on WSL. Each hook gets the merged configuration.
An error from the hook stops the surrounding command. Kit setup runs
inside the mound.

`post-create` runs when Draugr creates a sandbox. `post-up` runs on
each `dr-up`, including when it starts a stopped mound.

## Commands

Each command is a Bash script in `bin/`. You can call it from a
script or override it with a script earlier on `PATH`. The dispatcher
lets you use `dr <verb>` for `dr-<verb>`.

### Lifecycle

| Command | |
|---|---|
| `dr-init` | Write a starter `.draugr.conf` into this repo |
| `dr-up` | Create or start the mound: kit, ports, memory. Idempotent, no attach |
| `dr-go` | `dr-up`, then attach and start the agent. **The command that you run each day** |
| `dr-shell` | An extra shell in the mound, beside the running agent |
| `dr-status` | Show this project’s mound state, fetched commits, working tree, and memory |
| `dr-ls` | All Draugr mounds on this machine |
| `dr-stop` | Shut down. Filesystem, login and memory all stay |
| `dr-rm` | Remove a mound after checking for unsaved commits, context, and network rules |
| `dr-dep` | The mounds that this repo needs (`DRAUGR_REQUIRES`), and who else uses them |

### Moving code

| Command | |
|---|---|
| `dr-sync` | Fetch the agent's commits into `draugr/<branch>`. By default, `dr-merge` and `dr-send` run this command for you |
| `dr-log` | What is new, that you did not see |
| `dr-diff` | Review it |
| `dr-merge` | Merge the agent's commits or use `--pick <sha>` for one commit. Use `--no-sync` to skip the fetch |
| `dr-send` | Send host commits to the mound, then fetch the mound's commits |
| `dr-cp` | Copy files into or out of the mound |

`dr-sync` fetches through SSH. The sbx Git daemon binds to Windows
loopback on a port that can change after restart, which WSL cannot
reach directly. SSH can start a stopped mound when it connects.

### Moving data

| Command | |
|---|---|
| `dr-data status` | Dry run, both directions: what moves, and how much |
| `dr-data diff` | What a pull **changes**, as a real diff where possible |
| `dr-data push` | Host → sandbox, for paths that match `DRAUGR_DATA` |
| `dr-data pull` | Sandbox → host, same paths |

### Context

| Command | |
|---|---|
| `dr-mem status` | Where memory is on each side, and how much |
| `dr-mem export` | Sandbox memory → `$DRAUGR_MEM_STORE`. Do this before `dr-rm` |
| `dr-mem import` | Store → sandbox. Do this *before* you start the agent |
| `dr-mem import --from-host` | The own memory of the agent on your host → sandbox: the migration |
| `dr-mem diff` | What each side knows that the other does not |
| `dr-mem check` | Does `dr-rm` lose memory? For scripts: `0` no, `1` yes, `2` unreachable |
| `dr-skills list` | What is in the shared skills store, and whether you can decline it |
| `dr-skills diff` | What is new or changed in it since your last accept |
| `dr-skills accept` | Record the current contents of the store as reviewed |
| `dr-skills import` | Fill the store from your own host skill directories |
| `dr-skills install` | Put the skills of Draugr into the store, so that agents can use them |
| `dr-plugin` | What the plugin library holds, and whether your mounds point at it |
| `dr-plugin add <owner>/<repo>` | Register the **marketplace**, and install each plugin that it lists |
| `dr-plugin add <owner>/<repo> <plugin>…` | The same, but install only the plugins that you name |
| `dr-plugin update` | Refresh the catalogs and the plugins |
| `dr-plugin remove <plugin>@<mkt>` | Remove it from the library of the selected agent. Use `clean` to reclaim retained Codex package versions |
| `dr-plugin enable` / `disable` | Only the switch. No mound, instant |
| `dr-plugin clean` | Remove old versions. Nothing else removes them |
| `dr-plugin rollback` | Go back to the previous library |

### The forge (optional, and off by default)

| Command | |
|---|---|
| `dr-forge` | Status: the full liveness chain on the host side, in one screen |
| `dr-forge status --deep` | Also asks the **guest** whether it can reach the internet |
| `dr-forge doctor` | Each link, tested by its effect, each with its own fix |
| `dr-forge exec <command>` | Run it in the guest, and return the exit code of the **guest** |
| `dr-forge key add` | Authorize this project's running mound and configure its Forge SSH alias |
| `dr-forge key list` | List the guest's authorized SSH keys by comment |
| `dr-forge key rm <name>` | Revoke this mound's managed guest SSH key. Revoking the WSL key requires `--force` and its local public key |
| `dr-forge push <local> <guest path>` | Copy one path in: the file-level tool, not the data loop |
| `dr-forge pull <guest path> <local>` | Copy one path out |
| `dr-forge init` | Make a registered VM usable: its name, keys-only `sshd`, the tunnel key, the desktop camera. Idempotent |
| `dr-forge up` / `down` | The gateway mound, the VM and the tunnel, up in that order, and down again |
| `dr-forge screen` | The desktop of the guest on screen, on a forge that is up |
| `dr-forge base` / `rollback` | One baseline, and the way back to it |
| `dr-forge rm` | Delete the VM, after it shows what goes with it |
| `dr-forge gateway <dir>` | Make the gateway mound from the template of Draugr. Writes files, and starts nothing |
| `dr-forge daemon <verb>` | AppSandbox itself: `status`, `stop`, `start`, `restart`. Each `dr-layer` verb that rewrites `vms.cfg` needs it stopped. Only `start` shows a UAC prompt |
| `dr-layer` | The disk layers of the VM: `list`, `adopt`, `new`, `freeze`, `thaw`, `drop`, `set` |
| `dr-layer new <name> --parent <layer>` | Create a differencing disk from a frozen parent |
| `dr-layer new <name> --parent <layer> --ram 49152` | Create a child with its own RAM allocation |
| `dr-layer set <name> --ram 49152 --cores 16` | The RAM or cores of a layer that exists. Writes the VM block and the `layer.json` beside the disk |
| `dr-layer provision <name> --iso <path>` | Build a base: create the VM, install Windows unattended, set up the guest |
| `dr-layer provision <name> --skip-screen` | ... without one phase. `--help` names them all |
| `dr-layer provision <name> --netfx <cab>` | ... and .NET 3.5, from a cab on the matching ISO |

Use a Forge for work that needs Windows, such as building a game.
`DRAUGR_FORGE` names the VM for project commands. `dr-layer` can set
up the first VM before a project names it. Commands that edit
`vms.cfg` need the AppSandbox daemon to be down so it cannot overwrite
the changes. [Forge guide](docs/FORGE.md)

`dr-forge status` and `dr-forge doctor` report the state without starting
the VM. The checks cover AppSandbox, the guest's SSH server, the
supervisor, the gateway session, and tinyproxy. A listening local port
can still have a silent far end. The deep check asks the guest to make
a request through the proxy.

`dr-forge gateway` writes a gateway from the template. The gateway
holds the proxy, a session to keep the mound running, and optional SMB
shares. Its sbx policy limits the hosts the Forge can reach. Git ignores
the generated files. The generator reports local changes and keeps them
unless you accept the template.

`dr-forge exec` uses UTF-16LE base64 to carry a command through WSL,
PowerShell, and SSH. Tests found that PowerShell 5.1 can remove braces
from native arguments and that `powershell -Command -` can lose multiline
input. `exec` joins arguments with spaces and runs one command line.
It does not pass stdin or preserve separate arguments. The wrapper
uses `$LASTEXITCODE` and `$?` to report the guest's exit status.

The AppSandbox API binds to Windows loopback. WSL can read `host.json`
over `/mnt/c`, but in a test its loopback and the Windows host address
could not connect to port 8787. The probe calls `powershell.exe` on
Windows and returns `key=value` lines.

Plugins can run hooks, MCP servers, and commands. `dr-plugin` builds
the library in a temporary mound. The host stores it and mounds mount
it read-only. Set `DRAUGR_PLUGIN_STORE` and run `dr-plugin` for the
setup steps.

For Codex, `dr-up` mounts the published library and creates a kit to
install the enabled plugins. Codex needs the packages before the session
starts. If a configured mount can give the mound write access to the
library, Draugr stops. A change to the library can affect every project
that uses it. To skip automatic installation on the next build, set
`DRAUGR_PLUGIN_AUTO=false`.
[Claude plugins](docs/CLAUDE_PLUGINS.md) · [Codex plugins](docs/AGENT-SUPPORT.md#codex-plugins)

`dr-mem import` asks before reading a store that Draugr did not write.
Automatic import only fills an empty mound. Draugr translates Claude
Code's project key between host paths and mound paths, then gives the
agent ownership of the copied files. Codex context uses selected
databases and needs the agent to stop writing during a transfer.
[Agent support](docs/AGENT-SUPPORT.md) · [Memory workflow](docs/WORKFLOW.md#memory)

Put rules that should apply to every session in `AGENTS.md` for Codex
or `CLAUDE.md` for Claude Code. The files travel with the Git repository.
Review edits to them with the rest of the agent's work.

> ### The project-key trap, and how Draugr handles it
>
> Claude Code names its memory folder from the project's absolute path.
> Draugr selects the right key when it moves the files.
>
> | Where you ran the agent | Path | Project key |
> |---|---|---|
> | Windows | `C:\src\myproject` | `c--src-myproject` |
> | WSL | `/mnt/c/src/myproject` | `-mnt-c-src-myproject` |
> | Sandbox | `/c/src/myproject` | `-c-src-myproject` |


### Where the disk goes

Draugr writes little. sbx writes a great deal on Draugr's behalf: a mound's
disk, the image layers under it, and the blobs those came from. On this
project's own machine that tree reached 26 GB while everything Draugr itself
wrote came to under a gigabyte.

`dr-space` lists every location, largest first, with a safety word:

| Word | Meaning |
|---|---|
| `safe` | delete it; Draugr builds it again |
| `review` | it can go, but read what you lose first |
| `keep` | deleting it loses something no command can recreate |

`dr-space --detail <id>` says what one location holds and what deleting it
costs. `dr-space --json` gives the same report to a script.

The command reads. It never deletes anything and has no flag that would.
Where a location can be removed it prints the command and leaves the typing
to you.

**Never run `sbx prune`.** It deletes stopped sandboxes, and nearly every
mound is stopped. To remove one mound and its storage together, run `dr-rm`
in that project.

#### What gets left behind

A memory store outlives the project it came from, and a mound outlives the
directory it was built for. Nothing else reports either, so:

```
dr-space --orphans
```

It exits 1 when it finds something, so a periodic check can use it. Where it
cannot tell who owns a store it says so rather than guessing: a memory store
holds whole conversations, and it is the only copy.

### Operations

| Command | |
|---|---|
| `dr-doctor` | Test each condition, and say exactly what to fix |
| `dr-config` | The merged configuration, with the origin of each value |
| `dr-scan` | Find files that look like credentials, which the agent can read |
| `dr-space` | Every place data ends up because Draugr is installed, its size, and what deleting it costs |
| `dr-space --orphans` | Data whose owner is gone: memory for a deleted project, a mound whose project moved |
| `dr-kit` | `validate` and `show` the kits of this project, warn about drift, and `apply` kits added to the end of the list |
| `dr-kit save`/`list` | keep a library of named kits, shared between repositories |
| `dr-policy` | Show the current network rules. Use `--allow <host>` to allow all ports on that host for this mound. |
| `dr-policy --pending` | List requests that need approval. Use `--approve <host>` to allow the requested ports on that host. |
| `dr-ports` | Publish a mound's port so that **Windows** can reach it |
| `dr-reach win <port>` | Let the mound reach a port on **Windows**, at its `127.0.0.1` |
| `dr-reach wsl <port>` | Let the mound reach a port on the **WSL** machine, at its address of today |
| `dr-reach` | What this mound can reach, on both machines |
| `dr-hostport` | Points users to `dr-reach` and exits |
| `dr-migrate` | Rename retired keys in existing configuration files |
| `dr-code` | Open VS Code Remote-SSH into the mound, on the clone of the agent |
| `dr-trust` | Accept a project configuration after you review it |
| `dr-name` | Assign local values to names such as `@db` |

### Moving a project to another machine

`dr-archive` packs the Git repository, project data, saved agent context, and named kits into one file.
It stores relative paths. On import, Draugr uses the target repository's path to place saved context in the new host's memory store.

| Command | Result |
|---|---|
| `dr-archive export` | Write the repository, data, agent context, and named kits to `<project>.draugr.tar.gz` |
| `dr-archive info` | Read the archive's `MANIFEST` without extracting files |
| `dr-archive verify` | Make sure that every file matches its recorded hash, then remove the temporary copy |
| `dr-archive import <file> --into <dir>` | Import the Git bundle and place the project files on this host |

Export and import work with files on the host. Use `dr-mem`, `dr-data`, or `dr-send` to transfer files or commits across the mound boundary.
Treat archives from another machine as untrusted input. The archive leaves out the trust store, agent sign-in credentials, and the bindings table.
The `MANIFEST` lists the source host's bindings for reference.
[Archive security](docs/SECURITY.md#archives-from-another-machine)

Import places kits in `.draugr/imported/kits/` and leaves the shared kit store alone.
If a data file differs from the one at the destination, import requires `--force` to replace it.
`dr-mem import` asks before it loads context from an archive.

After import, read the project configuration. Run `dr-trust` to accept it. Then run `dr-name check` in the target repository.
Import prints both commands so that you can run them after review.

---

## Working with data files

Use `DRAUGR_DATA` to transfer large or changing working files alongside
the Git history. Data can keep the same relative path on the host
and in the mound.

```bash
# .draugr.conf
DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
DRAUGR_DATA_PUSH=auto        # dr-up pushes before the agent starts
DRAUGR_DATA_PULL=manual      # you run dr-data pull when you want results back
```

Draugr transfers matching files with rsync over SSH. The clean-tree
check skips them. Put scratch data in `.gitignore` to keep it out of
commits. A test that added 21 bytes to a 3 MB file sent 375 bytes on
the next push. The files arrive owned by the agent.

> ### The direction is explicit, on purpose
>
> A transfer takes the version from its source side. Use `dr-data status`
> to preview a push or pull. With the default `DRAUGR_DATA_DELETE=false`,
> deleting a host file does not delete the mound's copy on the next push.

Both ends need rsync. `dr-up` tries to install it in new mounds that
lack it, and in older mounds with data transfer configured. If the
install fails, `dr-up` warns and continues. `dr-data` gives the install
command when you need it. `dr-doctor` checks the WSL side.

Large first transfers take time. If you want to decide when they run,
use `DRAUGR_DATA_PUSH=manual`. Windows files commonly appear as mode
777 in WSL. Draugr applies `--chmod=D755,F644` when copying into the
mound, unless you set `DRAUGR_DATA_CHMOD`.

For files the agent only reads, you can mount the directory with
`DRAUGR_MOUNTS="/mnt/c/data:ro"`.
[Data workflow](docs/WORKFLOW.md#working-with-data-files)

## Safety model

These measurements used sbx 0.37.1 in clone mode. sbx 0.53 mounts the
shared skills store read-only in a new mound. An existing mound keeps
the mount mode it had when sbx created it.
[Compatibility notes](docs/AGENT-SUPPORT.md#compatibility-and-evidence)

| | |
|---|---|
| The clone of the agent contains committed history | yes |
| The clone of the agent contains your uncommitted changes | **no** |
| Your working tree is readable at `/run/sandbox/source` | **yes** |
| Writing to `/run/sandbox/source` | **blocked**: read-only filesystem |
| Files in `.gitignore` are in the clone | no |
| Files in `.gitignore` are readable through `/run/sandbox/source` | **yes** |
| All outside the workspace: other repos, SSH keys, browser profiles | unreachable |
| Host directories mounted into the mound | **exactly four** |
| …of those, writable from inside | **one**: the shared skills store |

In that test, the four host mounts were `/run/sandbox/source`,
`/etc/resolv.conf`, `/etc/hosts`, and the Claude Code skills directory.
The host's other repositories, Windows user directory, and SSH keys
were absent.

> ### Trap 1: what the agent can read
>
> The agent can read ignored files such as `.env` through the source
> mount. If those files hold credentials, the agent can send them to
> hosts the network policy allows.
>
> `dr-scan` checks names of untracked files. The default
> `DRAUGR_SCAN_FAIL=block` stops on a match. Keep real credentials out
> of directories you give the agent.

> ### Trap 2: the skills store is a writable door out
>
> sbx 0.37.1 mounted the shared skills store read-write. A test wrote a
> file in the mound and saw it on the host at once. The host store
> lives under `…\DockerSandboxes\sandboxes\state\agent-skills\` and
> remains after `sbx rm`.
>
> A later mound can load files that an older mound wrote there as
> instructions. sbx shares the store across agents. Claude Code and
> Codex both listed a marker skill present only in the store in a test.
> Codex saw a second marker without a restart.
>
> Use `dr-skills accept` to record what you reviewed. Run
> `dr-skills diff` to detect additions, changes, and removals, including
> hidden directories. `dr-scan` can list the store when you run `dr-go`.
>
> On the tested sbx version, the mount opt-out flag appears after you
> turn on `feature.shareSkills`.

> ```bash
> sbx settings set feature.shareSkills true    # now the flag exists
> sbx create --no-share-skills claude .        # and this mound has no skills mount
> ```
>
Inspected on sbx 0.37.1, a mound created with `--no-share-skills`
had no skills mount. Existing mounds keep their current mounts.
Run `dr-skills list` to check whether the option is available.

Keep host agent homes such as `~/.claude` outside the mound. They can
contain authentication files such as `.credentials.json`. `dr-mem`
selects context files to transfer. Review imported memory because the
agent can read it as instructions.

## Project layout

```
draugr/
├── bin/                    one Bash script per command
│   ├── dr                  dispatcher: `dr go` → `dr-go`
│   ├── dr-init  dr-up  dr-go  dr-shell  dr-stop  dr-rm  dr-ls  dr-status
│   ├── dr-sync  dr-log  dr-diff  dr-merge  dr-send  dr-cp
│   ├── dr-data  dr-mem  dr-skills  dr-plugin
│   ├── dr-doctor  dr-config  dr-scan  dr-kit  dr-policy  dr-ports  dr-reach
│   │   dr-code  dr-setup  dr-trust  dr-name  dr-dep
│   ├── dr-hostport  dr-migrate   tools for migrating renamed settings
│   └── dr-forge  dr-layer  the forge, and the only two commands that need it.
│                           Delete them with lib/forge/ and nothing else notices
├── lib/
│   ├── common.sh           config loading, path translation, guards, output
│   ├── agents/             one file per agent, for the parts that differ
│   │   ├── default.sh      the interface, and the answer for an unmeasured agent
│   │   ├── claude.sh       where Claude Code keeps its memory
│   │   └── codex.sh        the same for Codex, which files memory differently
│   └── forge/              the Windows side — PowerShell, reached through powershell.exe
│       ├── common.sh       shared shell helpers for Forge
│       ├── probe.ps1       the liveness chain, answered as key=value lines
│       ├── guest.ps1  vm.ps1  snap.ps1  init.ps1  layer.ps1  provision.ps1
│       ├── tunnel.ps1  screen.ps1  hostkey.ps1  daemon.ps1  rm.ps1  vmscfg.ps1
│       ├── screen-access.ps1  vault-access.ps1
│       └── guest/          scripts that run inside the VM
├── share/
│   ├── config.example      the user-home config, fully commented
│   ├── project.example     .draugr.conf starter, written by dr-init
│   ├── kit.example/        starter sbx kit, also written by dr-init
│   ├── gateway.example/    the gateway mound, written by dr-forge gateway
│   ├── skills/             Draugr's own skills, installed by dr-skills install
│   ├── ollama-proxy/       a query-only proxy for a local Ollama server
│   ├── ssh-config.snippet  the *.sbx block dr-setup installs
│   └── ssh-config-forge.snippet   the same shape, for reaching the VM
├── docs/
│   ├── SETUP.md            bare machine → working session
│   ├── WORKFLOW.md         the daily loop, data, memory, skills
│   ├── CONFIG.md           every key (a test fails if one is undocumented)
│   ├── SECURITY.md         the boundary, and how each claim was measured
│   ├── TROUBLESHOOTING.md  symptoms → causes → fixes
│   ├── DESIGN.md           why it is shaped this way, and what was rejected
│   ├── DEPENDENCIES.md     DRAUGR_REQUIRES: one repo's mound needing another's
│   ├── CLAUDE_PLUGINS.md   plugins in a mound, uninstalled on your host
│   ├── FORGE.md            the optional Windows VM, and the boundary it keeps
│   ├── FORGE-DISKS.md      its disk layers, and which directories you keep
│   ├── TODO-host-vscode.md host-side VS Code notes, not part of the tool
│   └── HACKING.md          the bash this project uses, and the house rules
├── tests/                  Bats suites, lint checks, and mocks/
├── .githooks/pre-commit    sets the executable bit git cannot carry from /mnt/c
├── .github/workflows/      Bats, ShellCheck, and repository lint jobs
├── CHANGELOG.md
├── LICENSE
└── install.sh
```

---

## Design notes

Bash is already available in WSL. Separate scripts let you read the
command you plan to run. The scripts use sbx clone mode for a read-only
host source mount and a private agent clone.

Shell configuration supports comments and computed values such as
`DRAUGR_WIN_PUBLISH="$(cat .ports)"`. Reading project configuration runs
its shell code, so Draugr checks for approval first.

Kits set up the mound's network and software. sbx can apply a kit
outside Draugr and supply credentials through a host proxy. Draugr
handles WSL paths, Git remotes, and the host's data and memory stores.
It also checks for possible credentials and unsaved work before
operations that expose or remove files. [Design notes](docs/DESIGN.md)

## License

MIT.

---

*Draugr is not affiliated with Docker, Inc. or Anthropic. "Docker Sandboxes" and "Claude Code" are
the names that their owners give to their own products.*
