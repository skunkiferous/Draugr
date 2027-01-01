# Configuration reference

This reference lists the settings Draugr reads. The documentation tests
check that every key in `lib/common.sh` appears here.

## Where settings come from

Use shell syntax such as `KEY=value` and `#` for comments. Draugr reads
the following files in order.

| File | Scope | Commit it? |
|---|---|---|
| `~/.config/draugr/config` | All projects on this machine | Keep it in your home directory. |
| `<repo>/.draugr.conf` | This project and its team | Yes. |
| `<repo>/.draugr.local.conf` | Your settings for this project | Git ignores it after `dr-init`. |

Each source overrides the ones before it.

```
built-in defaults → user config → project config → project-local → DRAUGR_* env → flags
```

`dr-config` shows the final values and their sources. `dr-config --changed`
shows values that came from a source other than the built-in defaults.

Draugr runs project configuration as shell code. Use `dr-trust` after
reviewing it. Draugr records a hash and checks it before reading the file.
If the file changes, review and approve the new version.

`dr-config` reports a skipped file before and after the table. The table
uses values from other sources, which can include defaults.

```
DRAUGR_STOP_ON_EXIT        false                              built-in default

dr-config: Draugr skipped 1 configuration file because it is not trusted.
  /mnt/c/src/myproject/.draugr.conf
  The table uses values from other sources.
  Read it, then run dr-trust to approve the configuration.
```

The report still exits with status 0. To check files directly, run
`dr-config --files`. To review project configuration and hooks, run
`dr-trust` with no arguments.

Skipping a project file can change what the mound can reach. In a test,
a skipped file requested its own mount, kit, and exclusive access.
Draugr showed the mount and kit from the user settings and the default
`false` for exclusive access. An alternate kit can grant different network access.

Draugr shows the settings in force and their sources.

```
dr-status: Draugr skipped /mnt/c/src/myproject/.draugr.conf because it is not trusted.
  Approving this file lets Draugr run its shell code.
  Read the file. If you trust it, run dr-trust /mnt/c/src/myproject/.draugr.conf
dr-status: Draugr skipped 3 access setting(s) in untrusted files. These values apply now:
    DRAUGR_EXCLUSIVE       in force: false                        from built-in default
    DRAUGR_KIT             in force: .draugr/kit vim              from ~/.config/draugr/config
    DRAUGR_MOUNTS          in force: /mnt/c/Code/other:ro          from ~/.config/draugr/config
  Draugr cannot determine the values in the skipped files without loading them.
```

A command that acts on these settings stops and names `dr-trust`.
This covers the kit and kit store, clone mode, mounts, ports and host
ports, `DRAUGR_ENV`, model URL, `DRAUGR_EXCLUSIVE`, `DRAUGR_REQUIRES`,
the three `DRAUGR_SCAN*` keys, `DRAUGR_DATA`, `DRAUGR_DATA_PUSH`,
`DRAUGR_DATA_DELETE`, `DRAUGR_AGENT_ARGS`, and `DRAUGR_FORGE_NOSCAN`.

Reporting commands continue so you can see which settings apply.
These include `dr-status`, `dr-log`, `dr-diff`, `dr-ls`, `dr-doctor`,
and the reporting actions of `dr-dep`, `dr-mem`, `dr-ports`, and
`dr-policy`. `dr-rm` and `dr-stop` can still remove or stop a mound.
`dr-up --recreate` checks the settings because it creates another mound.

---

## Which machine do you mean?

Draugr runs in WSL on a Windows PC. The PC also runs the sandboxes.
Use these names to identify which machine runs a command or listens on a port.

| Name | What it is | What `localhost` means there |
|---|---|---|
| Windows | The host PC | The Windows loopback at `127.0.0.1` |
| WSL | The Linux environment where Draugr runs. Its address changes after each boot. | WSL |
| The mound | The sbx sandbox where the agent works | The sandbox |
| The forge | An optional Windows guest that AppSandbox runs. SSH uses port `18022`. | The guest |

- Inside a mound, `host.docker.internal` identifies the Windows host. Draugr writes
  the WSL address into the mound separately. There, `ip -4 route get` reports
  the mound's network.
- Inside a mound, `gateway.docker.internal` is the sbx proxy. The mound uses that
  proxy to reach Windows services. The Forge gateway mound serves the Forge VM.
- A port that you publish listens on Windows loopback. From WSL, `127.0.0.1`
  points to WSL, so a request to that address misses the Windows port.

Use [`DRAUGR_WIN_PUBLISH`](#draugr_win_publish) to publish a mound port on Windows.
Use [`DRAUGR_WIN_REACH`](#draugr_win_reach) to give a mound access to Windows ports.
Use [`DRAUGR_WSL_REACH`](#draugr_wsl_reach) to give it access to WSL ports.
These keys replace `DRAUGR_PORTS` and `DRAUGR_HOST_PORTS`. If Draugr finds a retired key,
it stops and names the replacement.

## Names for host values

A shared `.draugr.conf` can refer to a host value by name. Each host stores its own binding, which assigns a value to that name.
For example, `@db` can refer to port 5432 on one host and port 5433 on another.
A literal port opens access to whatever service listens on that number on the current host.
See [`DRAUGR_WSL_REACH`](#draugr_wsl_reach) and [`DRAUGR_WIN_REACH`](#draugr_win_reach).

```bash
# <repo>/.draugr.conf uses names that each host defines
DRAUGR_WSL_REACH="@db @model"
DRAUGR_WIN_PUBLISH="@web:5173"
DRAUGR_MOUNTS="@plugins:ro"
DRAUGR_REQUIRES="@tabulua"
```

```
# ~/.config/draugr/names belongs to this host
port  db        5432
port  model     11435
port  web       8080
path  plugins   /mnt/c/Code/agent-plugins
path  tabulua   /mnt/c/Code/TabuLua
```

Use `dr-name` to manage the bindings table. The command tests the value before it records the binding.

```bash
dr-name set port db 5432     # Set the binding and report any previous value
dr-name set path plugins /mnt/c/Code/agent-plugins
dr-name list                 # List bindings and the keys that use them
dr-name get db               # Print only the value for a script
dr-name unset db
dr-name check                # Report whether this host can resolve the names
```

`dr-name check` returns `0` if all references resolve. It returns `1` if it finds a problem.
If you run it outside a Git repository or Draugr skips a configuration file, it returns `2` for an incomplete result.
A known problem still returns `1`.

### The rules

Start a reference with `@`. Bash expands `${db}` when it reads `.draugr.conf`.
Draugr resolves names after Bash runs the file, so names work in computed values such as `DRAUGR_WIN_PUBLISH="$(cat .ports)"`.
A leading `@` survives that step.

Put the reference at the start of the item. The reference fills one field.
For example, `@web:5173` fills the host port, and `@plugins:ro` keeps the read-only mode.
`DRAUGR_KIT` uses `@` for an OCI digest such as `ghcr.io/org/kit@sha256:…`.
Draugr passes the environment entries in `DRAUGR_ENV` to the agent as written.

Use a number from 1 to 65535 for a `port`, with no leading zero. Use an absolute path for a `path`.
Draugr reports a type mismatch by name. By default, `dr-name set` requires a path to exist when you record it.
Draugr can resolve a path before a store creates the directory. `dr-name list` marks bindings for paths that are absent.

If a name cannot resolve, Draugr keeps the original reference and stops commands that would act on it.
The same [exemptions](#where-settings-come-from) apply when Draugr skips a configuration file.
Use `dr-config` to see the problem. If Draugr skipped a file, use `dr-trust` to accept it after review.
If a binding is missing, use `dr-name` to add it.

A binding can hold a path with spaces. `DRAUGR_MOUNTS` and `DRAUGR_REQUIRES` split their entries on whitespace.
A literal path with spaces splits into separate entries. Draugr reports an error if a name resolves to such a path in either list.
The three store keys accept paths with spaces. `DRAUGR_MODEL_URL` accepts names of type `port`.

Draugr reads the table as data and writes it with mode `600`, like `trusted`.
Keeping shell code out of the file lets `dr-name` rewrite it safely.
[The bindings table](SECURITY.md#the-bindings-table)

---

## The agent and the mound

### `DRAUGR_AGENT`
The default is `claude`. Draugr recognizes `antigravity`, `claude`,
`codex`, `copilot`, `cursor`, `devin`, `docker-agent`, `droid`,
`hermes-local`, `kiro`, `opencode` and `shell`.

For `antigravity` and `hermes-local`, Draugr passes a kit reference to
`sbx create`. For the other agents, it passes the name.

If a name is missing from this list, Draugr asks the installed version of
sbx whether it supports that agent. This lets you use agents that newer
versions of sbx add. Draugr passes values that contain `/`, `:` or `.`
directly to sbx as kit references. If Draugr cannot recognize a name,
`dr-init` stops before it writes the name to `.draugr.conf`.

Use the same commands to attach to the mound, move code, and review data
for each agent. Memory transfers, resume, plugins, and local models depend on
the agent. [Agent support matrix](AGENT-SUPPORT.md)

| Agent | Memory location | `dr-mem` support |
|---|---|---|
| `claude` | `~/.claude/projects/<PATH-KEY>/memory/` for each project | Memory and transcript transfers |
| `codex` | Selected memories, transcripts, indexes, and databases in `$CODEX_HOME` | Copies the selected context for the mound when Codex is idle |
| `hermes-local` | Notes, learned skills and the session database in `~/.hermes` | Transfers notes and learned skills. An import with `state.db` replaces all sessions |
| `antigravity` | Conversations in `~/.gemini/antigravity-cli` and project records in `~/.gemini/config/projects` | Copies all conversations and project records while `agy` is idle |
| Other agents | Untested | Reports that transfers are unavailable |

You can attach to agents without a memory module. Set `DRAUGR_MEM_SYNC=off`
to skip automatic memory transfers.

The sandbox specification fixes the agent at creation. If you change it
later, `dr-up` reports a configuration change and asks you to rebuild. To keep
Claude Code and Codex mounds for one project, set a different mound name and
remote for each in `.draugr.local.conf`.

```bash
DRAUGR_SANDBOX=draugr-myproject-codex
DRAUGR_REMOTE=draugr-codex
```

For credentials that sbx keeps on the host, its proxy signs requests
for the agent. You can sign in after creation. For Claude Code, sign in
inside the mound. For Codex, run `sbx secret set -g openai --oauth` on
Windows. `dr-doctor` reports a missing credential.

For [Antigravity](AGENT-SUPPORT.md#google-antigravity), run `dr-go`
and follow the Google sign-in instructions. The session stays inside
the mound. See [`DRAUGR_CRED_CARRY`](#draugr_cred_carry) for rebuilds.

[Agent support](AGENT-SUPPORT.md)

### `DRAUGR_AGENT_ARGS`
Default empty. Draugr passes these arguments to the agent on each `dr-go`.
Set flags that you use in every session here.

```bash
DRAUGR_AGENT_ARGS="--continue"        # dr-go resumes by default
```

Arguments on the command line replace the configured value for one run.

| Command | Arguments passed |
|---|---|
| `dr-go --bare` | No configured agent arguments |
| `dr-go -- --model opus` | `--model opus` |

To resume a session, Claude Code, Hermes and Antigravity use `--continue`.
Codex uses the subcommand `resume --last`.

```bash
DRAUGR_AGENT_ARGS="resume --last"     # dr-go resumes the last Codex thread
```

The `shell` agent does not use either form.

If the mound has no Claude Code transcript, Claude Code prints
`No conversation found to continue` and exits. When the mound reports that
it has no session, `dr-go` drops `--continue` for one run. It reports the flag
and the configuration that set it. If the probe cannot answer, `dr-go` keeps
the arguments.

For Codex, Draugr also handles `resume --last`. If the probe finds no session,
Draugr can drop the resume arguments and keep the model and configuration
arguments. It leaves explicit IDs, changes of scope, unfamiliar flags, and
unknown probe results to Codex. If only a database holds the history, Codex
selects the thread itself.

Use native model and reasoning arguments for a model that your account offers.

```bash
DRAUGR_AGENT_ARGS_CODEX='resume --last --model gpt-6.1-sol -c model_reasoning_effort="xhigh"'
```

Make sure that the model supports the reasoning value. Use `DRAUGR_MODEL`
to select a local provider. Draugr leaves the host `config.toml` and host
sign-in files on the host.

> ### Codex on a ChatGPT plan usually needs a model named here
>
> sbx sets `model_provider = "sandboxd"` in the mound's `config.toml` and leaves
> the model to Codex. If your ChatGPT plan does not include that default,
> each prompt can fail with this error.
>
> ```text
> ERROR: {"detail":"The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account."}
> ```
>
> If `sbx secret ls` shows `openai (oauth configured)`, select a model that
> your plan includes.
>
> ```bash
> DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"
> ```
>
> The sbx image test used Codex 0.146.0. Both `codex` and `codex exec`
> accepted `-m/--model`. To list models, read the cache of a Codex
> installation where you signed in on the host.
>
> ```bash
> jq -r '.. | .id? // empty' ~/.codex/models_cache.json | sort -u
> ```

### `DRAUGR_AGENT_CONTINUE`
Default empty. To resume the last session on each `dr-go`, set this
key to `true`.

```bash
DRAUGR_AGENT_CONTINUE=true
```

Draugr supplies the resume arguments for the configured agent.

| `DRAUGR_AGENT` | Resume arguments |
|---|---|
| `claude` | `--continue` |
| `codex` | `resume --last` |
| `hermes-local` | `--continue` |
| `antigravity` | `--continue` |

For Codex, the subcommand goes before the other arguments.
With `DRAUGR_AGENT_ARGS_CODEX="--model gpt-6.1-sol"`, Draugr runs
`codex resume --last --model gpt-6.1-sol`. If the arguments already
start with `resume --last`, Draugr leaves them as written.

If Draugr cannot resume sessions for an agent, `dr-doctor` reports it.
Set `DRAUGR_AGENT_ARGS_<AGENT>` to supply that agent's own arguments.

```text
! agent continue   Draugr has no continue argument for devin
```

Command-line arguments override both `DRAUGR_AGENT_CONTINUE` and
`DRAUGR_AGENT_ARGS` for one run.

| Command | Arguments for the agent |
|---|---|
| `dr-go --bare` | None |
| `dr-go -- --model opus` | `--model opus` |

Set this key to `true` or `false`. A value like
`DRAUGR_AGENT_CONTINUE="--continue"` makes `dr-go` stop.
If the mound has no session to resume, `dr-go` drops the resume
argument for that run.

### `DRAUGR_AGENT_ARGS_<AGENT>`
Unset by default. If you set the key for the active agent, Draugr uses it in
place of `DRAUGR_AGENT_ARGS`.

| | |
|---|---|
| `DRAUGR_AGENT_ARGS_CLAUDE` | `DRAUGR_AGENT_ARGS_CODEX` |
| `DRAUGR_AGENT_ARGS_COPILOT` | `DRAUGR_AGENT_ARGS_CURSOR` |
| `DRAUGR_AGENT_ARGS_DEVIN` | `DRAUGR_AGENT_ARGS_DROID` |
| `DRAUGR_AGENT_ARGS_KIRO` | `DRAUGR_AGENT_ARGS_OPENCODE` |
| `DRAUGR_AGENT_ARGS_SHELL` | `DRAUGR_AGENT_ARGS_DOCKER_AGENT` |
| `DRAUGR_AGENT_ARGS_HERMES_LOCAL` | `DRAUGR_AGENT_ARGS_ANTIGRAVITY` |

Use the agent name in uppercase and replace any hyphen with an underscore.
For example, `docker-agent` uses `DRAUGR_AGENT_ARGS_DOCKER_AGENT`.

Set machine-wide agent flags in `~/.config/draugr/config` with these keys.
A general value would also give Claude Code flags such as `--settings` to
Codex.

```bash
DRAUGR_AGENT_ARGS_CLAUDE="--continue"
DRAUGR_AGENT_ARGS_CODEX="resume --last"
```

Draugr reads the machine-wide file before the project's configuration.
A conditional in that file sees the current agent, which the project can
override later. Draugr selects the per-agent key after reading both files.

If the key is unset, Draugr uses `DRAUGR_AGENT_ARGS`. Set it to `""` to pass
no configured arguments to this agent. The same replacement rule applies to
`.draugr/kit.<agent>/` when `.draugr/kit/` also exists. Run `dr-config` to see
the selected source.

```text
DRAUGR_AGENT_ARGS   --continue   ~/.config/draugr/config (via DRAUGR_AGENT_ARGS_CLAUDE)
```
### `DRAUGR_ATTACH`
Default `ssh`. This key selects how `dr-go` and `dr-shell` open a
terminal in the mound.

| Value | What Ctrl+Z does |
|---|---|
| `ssh` | Suspends the agent and opens a shell inside the mound. Run `fg` to resume. |
| `sbx` | Stops the Windows relay. The session can end with `ERROR: inspect exec: context deadline exceeded`. |

With `sbx`, WSL runs the Windows `sbx.exe` through interop. Ctrl+Z
suspends that process before the keystroke reaches the agent. The
daemon can then time out. The test used sbx 0.37.1 in both modes.

SSH gives the agent a terminal inside the mound, where job control runs.
`dr-sync` and `dr-data` also use SSH. `dr-setup` writes the `*.sbx`
entry in the WSL SSH configuration.

Over SSH, Draugr gives Bash a startup file with `bash --rcfile`.
It sets the agent environment and starts the agent through `PROMPT_COMMAND`.
Bash needs to enable job control before it starts the agent.
When the agent exits normally, `dr-go` returns the agent's exit status.

```text
Ctrl+Z   →  $? is 148 (128 + SIGTSTP)  →  stay, and you have the mound's shell
exit     →  the agent's own status      →  leave
```

If you select `DRAUGR_ATTACH=sbx`, use a separate `dr-shell` session
when you need a shell in the mound. With this mode, `dr-shell --root`
passes `-u root` to sbx.

### `DRAUGR_SANDBOX`
Default `draugr-<repo folder name>`. Draugr lowercases the name and keeps only
letters, digits, periods, and hyphens. For example, `My_Project` becomes
`draugr-my-project`.

Set this key to use a sandbox that you created by hand. When sbx applies a
kit in place, it saves an image named `sandboxes-swap/<sandbox>`. Image names
reject capital letters and `+`. sbx cannot rename a sandbox, so use a name
that works as an image name when you create the mound.

Draugr 0.9 and earlier kept the folder's case. For example, `C:\Code\MyApp`
gave `draugr-MyApp`. `dr-ls` still marks that mound for the current project.
`dr-up` stops before it creates a second one. To keep the old mound, set this
key to the old name. To use the new name, remove the old mound and rebuild.
[Troubleshooting](TROUBLESHOOTING.md)

### `DRAUGR_MEMORY`
Default empty, which means the default of `sbx`: 50% of host RAM, with a limit of 32 GiB. Binary
units: `8g`, `1024m`.

### `DRAUGR_CPUS`
Default empty, which means all host CPUs.

### `DRAUGR_CLONE`
Default `true`. The agent works in a private clone inside the mound. Draugr
mounts your working tree read-only at `/run/sandbox/source`.

If you set `false`, the agent gets a writable mount of your host working
tree. `dr-go` asks you to confirm each time.
[Safety model](SECURITY.md)

### `DRAUGR_TEMPLATE`
Default empty. A container image to use in place of the default of the agent.

---

## What the agent may reach

### `DRAUGR_KIT`
Default `.draugr/kit`. List the directories, ZIP archives, Git refs, or OCI
images that hold kits. Separate the entries with spaces.
sbx reads each kit for network rules, setup commands, and other features.
`dr-init` writes a starter `spec.yaml`. Commit it with the project.
[sbx kit documentation](https://docs.docker.com/ai/sandboxes/customize/kits/)

sbx combines the entries in the list. In a test with two mixins, sbx
applied both sets of install commands and network rules.

```bash
DRAUGR_KIT=".draugr/kit lua"     # this project's kit, plus the library's "lua"
```

Draugr tries an absolute path, a path inside the repository, and then a
kit name in `DRAUGR_KIT_STORE`. If an entry with `:` or `@` does not match
any of those, Draugr passes it to sbx as an OCI or Git reference.

For a local path or library kit, Draugr tries the `.<agent>` suffix first.
With `DRAUGR_AGENT=codex`, it prefers `.draugr/kit.codex` to `.draugr/kit`
and `lua.codex` to `lua`. It passes remote references without a suffix.

A kit that declares `requires: agent: claude` only works with Claude Code.
An attempt to use it with Codex can produce this sbx error.

```text
ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
kit "myproject" requires base agent "claude" but was composed with "codex"
```

`sbx kit validate` accepts this kit because the mismatch depends on the
agent chosen at creation. `dr-up`, `dr-kit validate`, and `dr-doctor`
report the mismatch before creation. If you want collaborators to choose
their own agent, leave the field out of the committed kit.

`dr-up` reports changes to the kit list since mound creation. Use
`dr-kit apply` to add new kits at the end of the list and keep the clone.
If you edit, remove, or reorder a kit, run `dr-up --recreate`. sbx keeps
the old rules while it adds new ones. `dr-kit drift` compares remote
references by name. A tag that moves can still have the same name.

### `DRAUGR_KIT_STORE`
> Accepts a name of type `path`, as in `DRAUGR_KIT_STORE="@kits"`. See [Names for host values](#names-for-host-values).

Default `~/.config/draugr/kits`. This is the library of kits that projects
on this host can share.

| Command | Result |
|---|---|
| `dr-kit save <name>` | Copies the project kit to the library. |
| `dr-kit list` | Lists the kits and their `displayName` values. |
| `dr-kit adopt` | Writes hosts opened with `dr-policy --allow` into the project kit. |

`dr-kit adopt` skips hosts that the kit already allows. It adds the other
hosts to `caps.network.allow` in a v2 kit or to `runtime.allow` in the
network-policy capability of a v3 kit. If Draugr cannot read the kit format,
it reports the problem and stops.
[Build a project kit](WORKFLOW.md#letting-the-agent-build-the-kit)

`dr-kit save` makes a separate copy. If you edit the shared copy, projects
that use it report a kit change. Run `dr-up --recreate` to apply the edit.
To share a kit across hosts, use `sbx kit pack` and `sbx kit push`. Each
host can then use its OCI reference in `DRAUGR_KIT`.

### `DRAUGR_WIN_PUBLISH`
> Accepts a name of type `port`, as in `DRAUGR_WIN_PUBLISH="@web:5173"`. See [Names for host values](#names-for-host-values).
> This key replaces `DRAUGR_PORTS`.

Default empty. Give each pair as `WINDOWS:MOUND` and separate pairs with
spaces. Windows connects to the first port. The service in the mound
listens on the second port.

```bash
DRAUGR_WIN_PUBLISH="5173:5173 8080:8080"
```

To select a Windows bind address, use `ADDRESS:WINDOWS:MOUND`.
Draugr passes the value to `sbx create -p`. The Forge gateway uses
`127.0.0.1` to publish on Windows loopback.

```bash
DRAUGR_WIN_PUBLISH="127.0.0.1:18888:8888 127.0.0.1:18445:445"
```

A kit can declare the mound port. sbx then picks a Windows port that
can change when you recreate the mound. Use `DRAUGR_WIN_PUBLISH` to
choose a fixed Windows port. For a running mound, use `dr-ports`.

A v2 kit uses `publishedPorts` and `protocol`. A v3 kit uses the
`com.docker.sandbox/port@1` capability and its `transport` field.
On the tested version, `sbx kit validate` accepted `host-port@1`.
`sbx create` refused it with "unsupported capability type com.docker.sandbox/host-port@1".

If the port listens on Windows loopback, open it in a Windows browser.
`127.0.0.1` in WSL reaches WSL loopback. For a change to this configuration,
run `dr-up --recreate`.

### `DRAUGR_WIN_REACH`
> Accepts a name of type `port`, as in `DRAUGR_WIN_REACH="@db"`. See [Names for host values](#names-for-host-values).

Default empty. List the Windows loopback ports that the mound can reach.
Separate port numbers with spaces.

```bash
DRAUGR_WIN_REACH="18022"         # the ssh forward of a forge VM, say
```

Inside the mound, connect to `host.docker.internal` through the sbx
proxy. An HTTP client can use the configured proxy. An SSH client
needs a proxy command for its TCP connection.

```sh
ssh -o ProxyCommand='socat - PROXY:gateway.docker.internal:%h:%p,proxyport=3128' \
    -p 18022 forge@host.docker.internal
```

`gateway.docker.internal` is the proxy for this mound.
[Machine names](#which-machine-do-you-mean)

The Forge uses the fixed forward on `18022` because the AppSandbox relay
port can change. The Windows rule uses `localhost:<port>`, so it works
across reboots. A kit can also carry it as `runtime: allow: - localhost:18022`.

`lib/forge/ports.conf` defines this port and the other four fixed Forge
ports. They have the same values on every host. You cannot change them
in the configuration. See
[Where the pinned ports are defined](FORGE.md#where-the-pinned-ports-are-defined).

### `DRAUGR_WSL_REACH`
> Accepts a name of type `port`, as in `DRAUGR_WSL_REACH="@db"`. See [Names for host values](#names-for-host-values).
> This key replaces `DRAUGR_HOST_PORTS`.

Default empty. List the WSL ports that the mound can reach.
Separate port numbers with spaces.

```bash
DRAUGR_WSL_REACH="11434"         # an Ollama running in WSL, say
```

`dr-up` applies the configured Windows and WSL port rules at startup.
To open a port while the mound runs, use `dr-reach win` or `dr-reach wsl`.

Set the WSL service to listen on `0.0.0.0` so it accepts connections
to the WSL address. If it only listens on `127.0.0.1`, `dr-reach` warns
when it can detect the listener. Draugr reads the WSL address each time
it applies the rules. After a reboot, sbx can drop connections to an
old address without an error. Draugr removes rules for the old addresses.

`dr-up` calls `dr-reach wsl --only` with the full list. It opens the
requested ports and closes ports that the project previously opened
and that the new list omits. An empty list closes every recorded WSL port.
If you change `@db`, the next successful run closes its old port.
Draugr reports other open ports for review. Windows and WSL have
separate records.

`dr-up` writes the current address into `~/.draugr/host.env` in the mound.

```
DRAUGR_WSL_ADDR=172.19.192.26
DRAUGR_HOST_ADDR=172.19.192.26
DRAUGR_WSL_REACH="11435"
```

`DRAUGR_HOST_ADDR` is the former name. Use `DRAUGR_WSL_ADDR` in new scripts.
Draugr still writes both values for compatibility.

The mound sees its own network. Running `ip -4 route get 1.1.1.1` inside
it returns the mound gateway. `host.docker.internal` reaches the Windows
host. Use the environment file to find WSL. If a project needs the
address, read the file in its run script or kit startup command.

```sh
. "$HOME/.draugr/host.env"
OLLAMA_URL="http://$DRAUGR_WSL_ADDR:11435"
```

A reach rule gives the agent access to the service on that port. Review
which data the service exposes before you run `dr-trust` on a project
configuration that opens access.

### `DRAUGR_MOUNTS`
> Accepts a name of type `path`, as in `DRAUGR_MOUNTS="@plugins:ro"`. See [Names for host values](#names-for-host-values).

Default empty. List the host directories with a space between each
`PATH[:ro]` entry.

```bash
DRAUGR_MOUNTS="/mnt/c/Docs/api:ro"
```

Use a path on a Windows drive. Draugr converts it to the form sbx needs.
The agent can read all files in an extra mount. Keep `~/.claude` and other
directories with credentials outside the mounts.

Draugr preserves the path under the Windows drive in the mound.
For example, `C:\Code\TabuLua` appears at `/c/Code/TabuLua`.

```bash
# in C:\Code\MyGame/.draugr.conf
DRAUGR_MOUNTS="/mnt/c/Code/TabuLua:ro"
```

```text
/c/Code/MyGame                ← the clone, writable
/c/Code/TabuLua               ← the mount, read-only
```

From inside the clone, `../TabuLua` reaches the mount. In a test with
`:ro`, the agent could read files in the mount. Both `echo >>` and
`touch` failed there. The clone stayed writable.

If the Forge gateway has SMB, approve a read-only mount for authenticated
SMB separately. [Forge exports](#draugr_forge_exports)

The mound reads the live host directory. It can see uncommitted changes
as soon as they appear. `dr-scan` checks the current repository, so review
the contents of every extra mount for credentials.

Draugr sets mounts at creation. To apply a change to an existing mound,
run `dr-up --recreate`.

---

## Running the agent on a local model

### `DRAUGR_MODEL`
Default empty. Set the name of the model that the agent will use at the
configured endpoint.

```bash
DRAUGR_MODEL="qwen3.8:27b"
```

If this value is empty, `dr-go` stops for `hermes-local`. Other agents
use their usual provider. See [Hermes setup](AGENT-SUPPORT.md#hermes-agent-on-a-local-model).

Set
`DRAUGR_WSL_REACH` to let code in the mound call a WSL service. Set
`DRAUGR_MODEL` to change the endpoint for the agent itself. You can use both
keys in the same project.

Use a model name that the endpoint serves. For Ollama, read the name from
`ollama list`. `qwen3.8:27b` and `qwen3.8` name different models. The
endpoint reports an unknown model at the first prompt.

> If the mound must stay off external AI services, add kit `deny` rules.
> Changing the model leaves network access to the hosts that sbx allows,
> including the AI service endpoints.
> [Network policy for local models](SECURITY.md#running-the-agent-on-a-local-model)

### `DRAUGR_MODEL_URL`
> Accepts a name of type `port`, as in `DRAUGR_MODEL_URL="@model"`. See [Names for host values](#names-for-host-values).

Default `11435`. Use a port number on this machine or a full URL.

| Value | Meaning |
|---|---|
| `11435` | Draugr resolves this host's address each time you attach |
| `https://llm.corp.example` | Draugr uses the address you supplied |

A port number uses the same address lookup as `DRAUGR_WSL_REACH`. WSL can
get a new address at boot, so Draugr resolves it on demand.

If you set a port, include it in `DRAUGR_WSL_REACH` or `DRAUGR_WIN_REACH`.
That entry grants access from the mound to the model. Without it, `dr-go`
stops before starting the agent.

```
dr-go: The mound has no rule to reach DRAUGR_MODEL_URL on port 11435.
  Add one of the following settings before you start the agent.
  On the WSL machine:  DRAUGR_WSL_REACH="11435"
  On Windows:          DRAUGR_WIN_REACH="11435"
```

Use the reach key for the machine that runs the model server. The
`share/ollama-proxy` setup runs in WSL. For a full URL, the normal network
policy applies. Use `dr-policy --check` to test the hostname.

The default port `11435` is for the query-only Ollama proxy. Ollama's native
port `11434` also accepts `POST /api/pull`, `POST /api/create`, and
`DELETE /api/delete`. Model creation can read local files. Ollama has no
authentication or read-only mode.
[Ollama proxy](../share/ollama-proxy/)

The endpoint must support the API for your agent. Claude Code uses Anthropic
Messages at `/v1/messages`. Codex uses streaming Responses at
`/v1/responses`, including tool calls. Draugr adds `/v1` to the Codex base URL
if it is missing. Codex local providers need sbx 0.53 or later. Earlier
releases selected OpenAI when given `--model`.
[Local provider support](AGENT-SUPPORT.md#local-providers)

For agents with a cloud provider, you can also use the vendor's API URL.
For Anthropic hosts, the sbx proxy
adds the stored credential regardless of the token the mound sends. A test
request without a token reached the API. In this case, use this
configuration to select the model names. Use `sbx secret` to change the
credential.
[Credentials and local models](SECURITY.md#running-the-agent-on-a-local-model)

### `DRAUGR_MODEL_FAST`
Default is the value of `DRAUGR_MODEL`. Claude Code uses this value for the
Haiku tier, which handles tasks such as summaries and titles. Codex uses
`DRAUGR_MODEL` for the whole session. If you set a different fast model for
Codex, Draugr prints a warning.

```bash
DRAUGR_MODEL="qwen3.8:27b"
DRAUGR_MODEL_FAST="qwen3:8b"      # only if both fit in VRAM at once
```

Use a separate fast model only if both models fit in GPU memory. In the
example, a 17 GB model and a 5 GB model can exceed a 24 GB card once they add
the cache used for inference. If one model displaces the other, requests
have to reload them. Make sure that `ollama ps` shows `100% GPU` for both
models when both are loaded.

### `DRAUGR_MODEL_CTX`
The context window is the number of tokens the model can process at once.
Leave this value empty to let the agent choose.

For Ollama, match the model's `num_ctx`. Ollama allocates memory for the
context when it loads the model. If the values differ, the first prompt
must wait for Ollama to reload the model.

In tests, `qwen3:8b` used 5.6 GB of video memory at 4,096 tokens and
7.5 GB at 16,384 tokens. Use these commands to compare the model
definition with the loaded model.

```bash
ollama show qwen3.8-27b-128k --modelfile | grep num_ctx   # what it was built with
ollama ps                                                 # what is loaded now
```

Only `hermes-local` uses this key. Hermes requires at least 64,000 tokens
to use tools. For other agents, set the agent's own variable in `DRAUGR_ENV`.

### How it reaches the agent

Draugr writes local model settings to the Bash startup file that it sends
to the mound at attach. That is when it knows the current host address.
To change models, leave the session and run `dr-go` again.
[Attach behavior](#draugr_attach)

The sbx SSH proxy ignored `AcceptEnv` in the test on sbx 0.37.1.
`SendEnv ANTHROPIC_BASE_URL` therefore left the value unset. A kit also uses
static configuration that would keep an old address after a WSL reboot.
The shipped SSH snippet sends only `LANG` and `LC_*`.
[SSH configuration snippet](../share/ssh-config.snippet)

Each agent module supplies its own settings. These keys apply at attach
and stay out of `dr_create_facts`.
[Agent modules](../lib/agents/)

| | |
|---|---|
| `dr_agent_model_supported` | `0` when this agent can point at a different endpoint |
| `dr_agent_model_env <url> <model> <fast>` | the `KEY=value` lines to export |
| `dr_agent_model_args <url> <model>` | native argument lines, one argument per line |
| `dr_agent_model_setup <url> <model>` | commands to configure the model in the mound before the agent starts |

Hermes writes the provider, server address, model and optional context
size to `~/.hermes/config.yaml`. If a write fails, the session stops.

Claude Code uses `ANTHROPIC_BASE_URL`, a placeholder `ANTHROPIC_AUTH_TOKEN`,
and the three `ANTHROPIC_DEFAULT_*_MODEL` values. Codex uses `-c` overrides
for a Responses provider with `requires_openai_auth=false`. Both attach
methods use the same startup file. If the agent module does not support a
local provider, Draugr reports an error for `DRAUGR_MODEL`.

### What checks that the model is really there

`dr-go`, `dr-status`, and `dr-doctor` use `dr_model_probe` to report the
endpoint's state.

| | |
|---|---|
| `proxy` | The query-only proxy can reach its model server |
| `stalled` | The proxy answers but cannot reach its model server |
| `bare` | The model server answers without a query-only proxy |
| `alive` | The endpoint answers, for example a company endpoint with no `/healthz` |
| `dead` | The probe gets no response |
| `unknown` | The probe cannot run without `curl` |

If the result is `dead` or `stalled`, `dr-go` stops. Start the model service
and the proxy. If the agent supports a cloud provider, you can run
`DRAUGR_MODEL= dr-go` for one cloud session. Hermes requires a local model.

A `bare` result warns that the agent can also use the server's
administration API.

The probe runs after `dr-up` so that a `post-up` hook can start the proxy.
It runs before `dr-go` asks for a terminal. `dr-doctor` reports all six
states. If `DRAUGR_MODEL` is set, `dr-status` shows the model and its state.

### What `dr-doctor` has to stop saying

When `DRAUGR_MODEL` is set, `dr_agent_secret` tells `dr-doctor` to skip
the vendor sign-in check. A local model usually needs no vendor credential.
For example, the check normally reports "no 'anthropic' secret. The agent starts
signed out." when the Anthropic credential is missing.

If `DRAUGR_MODEL_URL` points to the vendor API, the sbx proxy still needs
the stored credential. An expired credential can return HTTP 401 on every
prompt. `dr-doctor` also skips the sign-in check for that URL.

---

## Environment for the agent

### `DRAUGR_ENV`
Default empty. `NAME=value` pairs, separated by spaces, exported into the session of the agent:

```bash
DRAUGR_ENV="CLAUDE_CODE_DISABLE_1M_CONTEXT=1 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=25"
```

Use this key for environment variables that the agent reads directly.
For example, set the Claude Code compaction point to fit what the GPU can
hold. Claude Code added the variable in a point release. Its documentation
did not list it in the tested version.

Separate entries with spaces. Keep spaces out of each value. `dr-go`
requires an equals sign and a valid shell name for each entry. It rejects
`PATH` and `HOME` because those values can stop the agent from starting.

`dr-go` writes these entries to the Bash startup file. After a change, leave
the agent and run `dr-go` again. The command reports a conflict when an
entry replaces a value from the agent module or local model configuration.
[Attach behavior](#draugr_attach)

```
dr-go: DRAUGR_ENV overrides the ANTHROPIC_BASE_URL value from DRAUGR_MODEL.
```

Draugr exports the agent module's session variables first, then the local
model variables, then your `DRAUGR_ENV` entries. The Codex module sets
`WAYLAND_DISPLAY=none` so that copying text can reach the Windows clipboard.
[Codex clipboard troubleshooting](TROUBLESHOOTING.md#codex-says-it-copied-but-nothing-arrives-in-the-windows-clipboard)

`dr-shell` starts without the agent startup file. The same `dr-trust` review
applies to a project that sets `DRAUGR_ENV` in its `.draugr.conf`.

---

## Moving code

### `DRAUGR_BRANCH`
Default empty, which means the current branch. Sets the branch that `dr-sync` fetches.

### `DRAUGR_REMOTE`
Default `draugr`. The name of the git remote that points at the mound. Draugr never touches your
`origin`.

### `DRAUGR_REQUIRE_CLEAN`
Default `true`. In clone mode, `dr-go` stops if the host working tree has
uncommitted changes. The agent starts from the committed history.
To skip this check for one run, use `dr-go --dirty`.

Files that match `DRAUGR_DATA` do not block the session. Use `dr-data`
to transfer those files. If one changed source file remains, `dr-go`
reports it and counts the files that match `DRAUGR_DATA`.

```text
dr-go: your working tree has uncommitted changes
?? skills.txt
?? skills/
dr-go: 15 other changed file(s) match DRAUGR_DATA and do not block this session.
```

If `.gitignore` has changes, commit them so the clone uses the new rules.
Otherwise, files that `dr-data` copies into the mound can appear untracked
there. The agent could commit a scratch file that you wanted to ignore.

If an ignore rule only applies on the host checkout, put it in
`.git/info/exclude`. Git keeps that rule local to the checkout.

### `DRAUGR_CRED_CARRY`
Default `on`. When `dr-up --recreate` replaces the home directory,
Draugr copies the agent's sign-in files to the new mound. Antigravity
needs these files because sbx cannot store a Google account session.
For Claude Code and Codex, sbx supplies the credentials at creation.

If you want a new session, set `DRAUGR_CRED_CARRY=off` before you recreate
the mound. This leaves the sign-in in the mound that Draugr deletes.
It does not revoke the session. If you suspect that someone else has
the token, revoke the session with the provider.

Use only `on` or `off`. For example, `DRAUGR_CRED_CARRY=no` stops the
rebuild. If Draugr skips an untrusted file that sets this key, it stops
commands that act on the configuration.

Before it removes the old mound, `dr-up` reads the files and prints
`carrying the <agent> sign-in into the new mound` if it can copy them.
Draugr keeps the files in a shell variable and sends them to the new
mound through standard input. It never writes the token to the host disk
or passes it as an argument, so `DRAUGR_DEBUG` does not print it.

If the restore fails, `dr-up` warns you and continues. Sign in again
in the new mound.

### `DRAUGR_STOP_ON_EXIT`
Default `false`. If set to `true`, `dr-go` stops the mound as soon as the
sync, memory export, and data pull finish. Otherwise, sandboxd waits briefly
after its last session disconnects.

Stopping at once ends services that the kit started. It also removes the
chance for a second terminal to attach to an already running mound. The
table shows the delay and start times from one machine.

If Codex leaves a process running after its window closes, memory export
stops because the process can still write to its databases. With this
setting on, `dr-go` stops the process with the mound, starts it to retry the
export, and stops it again. With the setting off, the export points to
`dr-stop && dr-mem export`.

| measured on one machine | |
|---|---|
| RAM that a running mound holds | ~1.4 GB, all of it freed on stop |
| cold start (`stopped → running`) | 4.2 s |
| attach to a running mound | 0.36 s |
| grace period before sandboxd stops an idle mound | 30 s on sbx 0.37.1 |

sbx sets the delay. Measure it again after upgrading sbx. Set this key
per project, or in `~/.config/draugr/config` to apply it machine-wide.
`dr-sync` fetches the agent's committed work before the stop.
[What data stays](WORKFLOW.md#what-is-durable-and-what-is-not)

### `DRAUGR_AUTO_SYNC`
The default is `true`. Draugr runs `dr-sync` at these times.

| Command | When Draugr fetches commits |
|---|---|
| `dr-go` | When you leave the agent |
| `dr-merge` | Before and after the merge |
| `dr-send` | After it sends your commits to the mound |

A fetch updates `draugr/<branch>` and leaves your current branch in place.
If the fetch fails, Draugr warns you and continues. If the fetch changes
an existing tracking branch, `dr-merge` stops so you can review the changes.
Use `dr-merge --no-sync` or `dr-send --no-sync` to skip automatic fetches
for one run. To turn them off for all commands, set `DRAUGR_AUTO_SYNC=false`.

### `DRAUGR_SEND_MERGE`
The default is `false`. Set it to `true` to make a plain `dr-send` behave as
`dr-send --merge`: after your commits reach the mound as `host/<branch>`,
Draugr fast-forwards the agent's branch to them, so the agent sees your work
without being asked to merge it.

The merge is `--ff-only`, so it can never conflict and never writes a merge
commit. It refuses, rather than forces, in every case where it could disturb
the agent: an unclean tree in the mound, a different branch checked out, a
fast-forward that is not possible, and a mound that cannot be reached at all.
Each refusal says what to do instead, and your commits are on `host/<branch>`
either way.

Use `dr-send --no-merge` for a plain send on a project configured this way.
That is what you want while the agent is in the middle of a task.

One consequence to plan for in a script: with this key on, a `dr-send` whose
merge is refused exits 1, where the same send exits 0 with the key off. That
is correct, because you asked for a merge and did not get one, but it is a
change in exit code for an otherwise unchanged command.

### `DRAUGR_AUTO_MERGE`
The default is `off`. `DRAUGR_AUTO_SYNC` fetches the agent's commits when
you leave the agent; this merges what it fetched into your branch.

| Value | What happens when you leave the agent |
|---|---|
| `off` | Nothing. Your branch stays where it is until you run `dr-merge`. |
| `ff-only` | Fast-forward your branch to `draugr/<branch>` where Git can. Never writes a merge commit, so it can never conflict. |
| `on` | A full `git merge`. Writes a merge commit when your branch has moved too, and undoes itself on a conflict. |

`true` is read as `on` and `false` as `off`, because those are the words you
would type next to `DRAUGR_AUTO_SYNC=true`. Any other value is refused
rather than read as `off`, so a typo cannot silently turn this off.

**Start with `ff-only`.** It is the value that cannot surprise you: either
your branch moves to exactly what the agent committed, or nothing happens
and Draugr says so.

The two keys are separate because a fetch and a merge are not the same
risk. A fetch writes only remote-tracking refs, so it can neither conflict
nor lose work, which is why `DRAUGR_AUTO_SYNC` can default to `true`. A
merge moves your branch.

**What it skips.** The automatic merge passes `--no-sync`, so it does not
run `dr-merge`'s review step. `dr-merge` normally stops when its own fetch
moves the tracking ref, so you can read the new commits before merging
them; at detach the agent has just committed, so that would stop every
session. Turning this key on is you saying you do not want that review.

**What it will not do.** It skips quietly, rather than failing, when your
working tree has uncommitted changes, when nothing has been fetched yet,
and when there is nothing to merge. It never changes `dr-go`'s exit code,
which stays the agent's own. In `on` mode a conflict is undone with
`git merge --abort` and reported as a warning: you would otherwise return
to a repository mid-merge without having asked for one, and the commits are
in `draugr/<branch>` either way.

A successful merge prints the commit to go back to, because
`git merge --abort` cannot undo a merge that worked:

```
  To undo the merge: git reset --hard 1a2b3c4
```

### `DRAUGR_AUTO_SEND`
The default is `false`. Set it to `true` and `dr-go` sends your host commits
into the mound before the agent starts, so the session begins from what you
have now rather than from whatever the mound saw the last time you ran
`dr-send`.

It needs no second key for the merge half. `dr-go` runs a plain `dr-send`,
so `DRAUGR_SEND_MERGE` decides whether the agent's branch is moved as well.
One key, one meaning, in the manual path and the automatic one.

| `DRAUGR_AUTO_SEND` | `DRAUGR_SEND_MERGE` | what `dr-go` does first |
|---|---|---|
| `false` | either | nothing |
| `true` | `false` | fetches your commits to `host/<branch>` |
| `true` | `true` | that, and fast-forwards the agent's branch |

This is the safest moment for a fast-forward. During a session it races a
working agent; at `dr-go` time the agent is not running at all.

**What it costs.** One round trip to the mound, measured at about 0.75 s,
and a second one if the merge happens too. For scale, starting a mound that
is already running takes about 0.36 s and a cold start about 4.2 s. The
default is `false` because that cost lands on every `dr-go`, not because the
send is risky.

Draugr sends only to a clone. With `DRAUGR_CLONE=false` the agent edits your
working tree through a read-write mount and there is no second repository to
fetch into, so the send is skipped. Draugr asks sandboxd what the mound
actually has rather than reading `DRAUGR_CLONE`, because that key configures
the next creation and can disagree with the mound in front of you.

A failed send never refuses the session. `dr-go` warns and attaches: the
agent can work, it just cannot see your newest commits.

### `DRAUGR_ON_MISSING_REPO`
Default `fail`. This key tells Draugr what to do if the current directory
has no Git repository.

| Value | Action |
|---|---|
| `fail` | Stop and list the available modes. Clone mode needs a Git repository. |
| `create-add-all` | Run `git init`, write ignore rules for credential patterns and `DRAUGR_DATA`, then commit the files that Git can add. |
| `create-data-only` | Run `git init` with `*` in `.gitignore`. Set `DRAUGR_DATA` to `*` to transfer the files separately. |

Only `dr-init` and `dr-up` can create the repository. Use `dr-data status`
to list files that differ in data-only mode. `dr-diff` and `dr-merge` need
commits.

---

## Moving data

Use `dr-data` to move files outside Git, including large and unfinished
files. [Data transfers](WORKFLOW.md#working-with-data-files)

### `DRAUGR_DATA`
Default empty. Separate the patterns with spaces. Each path is relative to
the repository root.

| Entry | Match |
|---|---|
| `scratch/raw/` | A trailing slash selects the directory and its contents |
| `tmp/**` | A slash within the pattern anchors it to the repository root |
| `*.parquet` | A pattern without a slash matches a name at any depth |

Draugr excludes `.git` and `.draugr` even if a pattern matches them.

### `DRAUGR_DATA_PUSH`
Default `auto`. Push from the host to the mound before the agent starts.
Use `auto`, `manual`, or `off`.

The first push of a large directory can delay `dr-up`. To control when it
runs, choose `manual`. Use `dr-data status` to see which files differ.

### `DRAUGR_DATA_PULL`
Default `manual`. This setting selects whether Draugr pulls data from the
mound after you leave the agent. Enable automatic pulls only if you want
them to overwrite matching host files.

### `DRAUGR_DATA_DELETE`
Default `false`. Set it to `true` to let `rsync --delete` remove files on
the destination when they are absent from the source. Draugr still asks
before each deletion run. Check which side holds the copy you need.

### `DRAUGR_DATA_CHMOD`
Default `D755,F644`. Set the permissions that data gets when you push it
into the mound. Windows files on `/mnt/c` can otherwise arrive with mode
777, which lets every user write and execute them.

This key applies only to pushes. DrvFs can ignore changes from `chmod`.
A test pulled a file to `/mnt/c` and saw mode `-rwxrwxrwx`. It passed
`test -x` and ran. Review incoming files with `dr-data diff` before you pull.
[Data transfer safety](SECURITY.md#the-data-channel-has-no-commit-to-read)

### `DRAUGR_DATA_DIFF_MAX`
Default `262144` (256 KB). `dr-data diff` shows line changes for text files
at or below this size. For larger text files and binary files, the report
lists the files without showing their contents. Raise the limit to see
changes in a larger text file.

---

## Memory

### `DRAUGR_MEM_SYNC`
Default `auto`.

| Value | Behavior |
|---|---|
| `auto` | Import on `dr-up` if the mound has no memory. Export when you leave the agent. |
| `manual` | Transfer only on request. `dr-rm` still stops for unexported memory, and `dr-status` reports it. |
| `off` | Turn off transfers, the memory status section, and the guard for unexported memory. |

### `DRAUGR_MEM_TRANSCRIPTS`
Default `newest`. This key selects which conversations Draugr exports
with the memory. Claude Code uses the newest transcript for `--continue`.
Codex, Hermes and Antigravity share a database or index across sessions.
For these agents, `newest` exports all sessions.

| Agent | `off` | `newest` | `all` |
|---|---|---|---|
| `claude` | Memory only | The newest transcript and its session files | Every project transcript |
| `codex` | Memory only | Every session | Every session |
| `hermes-local` | Notes and learned skills only | Every session | Every session |
| `antigravity` | Draugr refuses the transfer | Every conversation | Every conversation |

With `off`, Codex still exports `memories`, `memories_v2` and the state,
memories, goals and queue databases.
See also [Hermes Agent on a local model](AGENT-SUPPORT.md#hermes-agent-on-a-local-model).

Antigravity has no separate memory. With `off`, an empty export can make
`dr-mem check` report that all work is safe. Then `dr-rm` can delete
conversations without warning. Draugr rejects this combination.

To stop automatic transfers for Antigravity, set `DRAUGR_MEM_SYNC=manual`.
Draugr still warns you about work you did not export.
To turn off transfers and that warning, set `DRAUGR_MEM_SYNC=off`.

For agents that accept `off`, this value does not remove conversations
from earlier exports. An import still restores those conversations.

On the test project, Markdown memory used 184 KB and one transcript used
180 MB. With `all`, the store grows as more sessions are exported. Deleting
files in WSL does not automatically shrink its virtual disk.

Each export prints the size, the transcript location, and the command to
delete the host transcript copies. `dr-mem export` keeps the preceding
copy in `memory.previous`.

`dr-mem check` checks transcripts as well as memory. If it finds
unexported work, `dr-rm` and `dr-up --recreate` stop. Both commands can
discard that work with `--force`.

### `DRAUGR_MEM_STORE`
> Accepts a name of type `path`, as in `DRAUGR_MEM_STORE="@memories"`. See [Names for host values](#names-for-host-values).

Default `~/.local/share/draugr/memory`. `dr-mem export` writes to the
directory for the project key on the host. Each agent has its own directory
under that key.

```text
~/.local/share/draugr/memory/
└── c--Code-TabuLua/          the project, host-keyed so it never starts with "-"
    ├── claude/
    │   ├── .draugr-export    what was exported, from where, when
    │   ├── memory/           the exported copy
    │   └── memory.previous/  the one it replaced — one `mv` from getting it back
    └── codex/
        └── memory/           memories/*.md, and the SQLite session state
```

A store from before 0.2.0 keeps `memory/` directly under the project key.
After the upgrade, the first `dr-mem` or `dr-status` moves that directory
under `claude/` and reports the move.

The store can use a Windows or WSL path. Draugr stages transfers on a path
that the Windows sbx copy command can write to.

---

## Plugins

### `DRAUGR_PLUGIN_STORE`
> Accepts a name of type `path`, as in `DRAUGR_PLUGIN_STORE="@plugins"`. See [Names for host values](#names-for-host-values).

Default empty. Set this key to the host directory that `dr-plugin` manages.
Put it on a Windows drive so sbx can mount it. Mount the library read-only.

Codex uses `codex/seed` with its own build lock, receipt, and rollback copy.
Draugr mounts that directory and installs the enabled plugins itself. See
`DRAUGR_PLUGIN_AUTO` below.
[Codex plugin setup](AGENT-SUPPORT.md#codex-plugins)

Claude Code uses this layout.

```text
/mnt/c/Code/claude-plugins/
├── seed/           the library the mounds read
├── seed.old/       the one it replaced — `dr-plugin rollback` swaps them
└── settings.json   which plugins are switched on
```

For Claude Code, set the mount, seed path, and settings file as well.
Run `dr-plugin` with no arguments to see the lines to add.
[Claude Code plugin setup](CLAUDE_PLUGINS.md)

Hermes uses `hermes/seed`. Each plugin directory contains the commit
listed in the Hermes catalog. `library.json` records each plugin's source.
Like Codex, Hermes uses a build lock and keeps a copy for rollback.
[Hermes plugins](AGENT-SUPPORT.md#plugins-and-the-broken-plugin-manager)

### `DRAUGR_PLUGIN_AUTO`

The default is `true`. This key controls automatic installation for
Codex, Hermes and Antigravity. Claude Code reads its library through
`DRAUGR_ENV` when the session starts.

With `true`, `dr-up` automatically mounts the library and generates a kit
when it creates a Codex mound. The kit registers each marketplace and
installs only enabled plugins. If no plugin is enabled, `dr-up` skips both
steps. Project values for `DRAUGR_MOUNTS` and `DRAUGR_KIT` replace earlier
values for those keys. They do not cancel the automatic mount or kit.

The automatic mount covers only `$DRAUGR_PLUGIN_STORE/codex/seed`.
If a read-only mount already covers this directory, `dr-up` uses it.
A mount of the parent directory also exposes the build files, staged
packages and previous publication.

For Hermes, `dr-up` mounts `$DRAUGR_PLUGIN_STORE/hermes/seed` read-only
unless a read-only mount already covers it. When you attach, Draugr
copies enabled plugins into `~/.hermes/plugins`. Hermes needs no generated
plugin kit. With `false`, Draugr skips the automatic mount and copy.

For Antigravity, `dr-up` mounts `$DRAUGR_PLUGIN_STORE/seed` read-only
when you enable plugins. When you attach, `agy` converts and installs
the Claude Code packages you chose in `antigravity/library.json`.
With `false`, Draugr skips the automatic mount and installation.
See [Antigravity plugins](AGENT-SUPPORT.md#plugins).

If a mount overlaps the plugin store, give it the `:ro` suffix.
A writable mount lets one mound change packages that other projects use.
When `DRAUGR_PLUGIN_STORE` is set, `dr-up` rejects overlapping mounts
with `:rw` or no access suffix. This covers the store, its parents and
its subdirectories, including the shared packages in `seed`.
This rule also covers an empty or missing store. It applies to every
agent, even when automatic installation is off.

Draugr writes the Codex kit in
`~/.config/draugr/generated-kits/codex-plugins-<digest of the library path>`.
The digest identifies the library path, so each library has its own kit.
Draugr updates the kit when the enabled plugins change. It also updates the
kit when the files of an enabled package change under the same version.

Run `dr-status` to see the number of enabled plugins. Run `dr-plugin status`
to see the mount and kit. If the mount differs from the build record,
`dr-up` reports the change and suggests `dr-up --recreate`.

With `false`, the next build skips automatic installation. The existing
mound keeps its mount and installed packages. If the library has enabled
plugins, `dr-doctor` warns you. For manual installation, run `dr-plugin kit`,
mount the library read-only and add the kits you need to `DRAUGR_KIT`.
See [Codex plugin setup](AGENT-SUPPORT.md#codex-plugins).

### `DRAUGR_NODE_AUTO`

The default is `true`. With `true`, `dr-up` adds the Node kit in
`share/node-kit` when it creates a mound for Claude, Antigravity or Codex.
You do not list it in `DRAUGR_KIT`.

No agent image carries `node`. A plugin hook written in JavaScript therefore
fails without this kit. Under Claude the failure is printed:

```text
SessionStart:compact hook failed
/bin/sh: 1: node: not found
```

Under Codex the same hook is written to swallow its own error, so it fails
silently and simply never runs. Hooks written in Python have always worked,
because every agent image carries `python3`.

Hermes does not get the kit. It builds plugins from its own in-image catalog
and never converts a Claude package.

The kit allows `deb.debian.org` and `dhi.io` for the **install phase only**,
so the agent gains no network access at runtime. Never deny `**.debian.org`
in another kit: a deny closes the install phase too, and then nothing
installs.

With `false`, the next build skips the kit. The only thing this saves is one
`apt-get` while the mound is created. An existing mound keeps whatever it
already has; change the value and run `dr-up --recreate` to apply it.

---

## What arrives from a mound

`dr-data pull`, `dr-mem export`, and a Codex build with `dr-plugin` write
files that a mound produced. Draugr checks the file types, total size, and
destination before it moves the files into place.
[Incoming file validation](SECURITY.md#what-arrives-from-a-mound-and-what-it-has-to-pass)

The same file count and size limits apply to these transfers and to archives
that you verify or import with `dr-archive`.

### `DRAUGR_INCOMING_MAX_FILES`
Default `100000`. The largest number of files Draugr publishes from one transfer. Empty or `0`
turns the check off.

### `DRAUGR_INCOMING_MAX_SIZE`
Default `8G`. The largest combined size that Draugr accepts for one transfer.
Use `K`, `M`, `G`, or `T` as a suffix. A number without a suffix means
bytes. To turn off the limit, use an empty value or `0`. Draugr stops if it
cannot read the size.

For mound transfers, Draugr copies the files to a staging directory first.
It examines the same files that it will move into place. It removes the
staging files when the command exits.

For archives, Draugr reads the sizes in the archive headers first. After
extraction, it measures the staged files again.

If a transfer exceeds a limit, the error shows the limit and the measured
value. Raise the limit if the transfer contains the files that you expect.

### `DRAUGR_ARCHIVE_MAX`

Default `2G`. This limit applies to the uncompressed size that `dr-archive export` estimates before it writes the archive.
It includes each part of the archive, including named kits. It accepts the same suffixes as `DRAUGR_INCOMING_MAX_SIZE`.
Set it to an empty value or `0` to turn off the limit.

The export reads files that are already on the host. The limit does not affect which imports or mound transfers Draugr accepts.
For example, it can stop an export from packing a 40 GB build directory matched by `DRAUGR_DATA="*"`.

If the export exceeds the limit, the error reports the measured size. Use `--max-size` to raise the limit for one run.
Use `--no-data` to leave out the project data.

## Run-state dependencies

`dr-up` starts any mounds that this project requires before it starts this
one. It uses dependencies only when you configure them.
[Run-state dependency design](DEPENDENCIES.md)

### `DRAUGR_REQUIRES`
> Accepts a name of type `path`, as in `DRAUGR_REQUIRES="@tabulua"`. See [Names for host values](#names-for-host-values).

Default empty. List the repository paths that this project depends on.
Separate paths with spaces. A Forge project can use this key to start its
gateway mound.

```bash
DRAUGR_REQUIRES="$HOME/code/draugr-gateway"
```

Use absolute paths, paths starting with `~/`, or paths relative to the project.
Draugr runs `dr-up` in each dependency repository. That command is safe to
run again. It runs that project's `post-up` hook. The dependency is ready
when its `dr-up` returns 0.

> Review a dependency before you accept it with `dr-trust`. Its configuration
> is shell code, and its hooks run on your machine as your user. Draugr stops
> if the dependency is untrusted. Running with defaults could start the
> wrong mound, for example `draugr-<leaf>`.

Use `dr-up --skip-deps` to start only the current mound. Use `dr-dep` to see
its dependencies, their state, and their users.

### `DRAUGR_EXCLUSIVE`
Default `false`. Set `true` in the dependency's configuration if only one
project can use it at a time. For example, a gateway that serves one Windows
desktop can require exclusive use.

If a second project requests it, Draugr names the project that holds it.

```text
dr-up: gwmound is exclusive. /home/you/code/TabuLua claimed it at 2026-10-21 14:02.
```

If the holder has gone, Draugr takes the lock. A second terminal in the
same project can use the existing lock.

### `DRAUGR_LINGER`
Default `10m`. Configure this value in the dependency repository. It sets
how long a mound started for another project stays up after its last user
leaves. Use a value such as `30s`, `10m`, or `1h`. Use `off` to keep it
running until you stop it.

If a user returns during this period, Draugr cancels the stop. This lets a
project restart or reopen a terminal without restarting its dependencies.
Draugr leaves mounds that you started directly running.

---

## Safety rails

### `DRAUGR_SCAN`
Default `true`. Run `dr-scan` before creating the mound so it can report
possible credentials before the agent can read them.

### `DRAUGR_SCAN_PATTERNS`
Default `.env *.pem *.key id_rsa id_ed25519 credentials.json secrets.*`.
Each glob matches the file name without the directory. The scan includes
ignored files if Git does not track them.

### `DRAUGR_SCAN_FAIL`
Default `block`. With `block`, Draugr stops if the scan finds a possible
credential. With `warn`, Draugr reports the finding and continues.

Keep `block` if those files must stay private. A file in `.gitignore` can
still appear through the read-only mount of the host working tree.

### `DRAUGR_FORGE`
Default empty. Set the name of the Windows VM to enable `dr-forge`.
AppSandbox and the tunnel supervisor both use that name.
[Forge configuration](FORGE.md)

`dr-forge up` starts mounds named in `DRAUGR_REQUIRES`, including the gateway
if the project needs it. If you run the command in the gateway's own
repository, it starts that mound. Draugr identifies it by the
`DRAUGR_WIN_PUBLISH` entry for `127.0.0.1:18888`, where the VM reaches the
gateway. Draugr supplies the tunnel supervisor.

### `DRAUGR_FORGE_NOSCAN`
Default empty. List guest paths that you expect Microsoft Defender to
exclude. Separate paths with semicolons. A path can include spaces.

```bash
DRAUGR_FORGE_NOSCAN="C:\UE_4.27;D:\work\MyGame;D:\work\MyGame\DerivedDataCache"
```

`dr-forge init` reads the Defender settings and reports which paths match.
The build can run if the settings differ. Scanning each build file can
slow a build and make a differencing disk grow faster.
[Forge disk layers](FORGE.md#what-is-a-layer-not-the-base)

In a test, Defender quarantined an agent transcript that quoted a command
to disable real-time protection. The agent only read the command. An agent
can copy repository text into logs and transcripts. `tests/repo.bats`
checks that Draugr files carry no commands that write to Defender.

If you need to change the guest settings, open its desktop with
`dr-forge screen`. Open **Windows Security → Virus & threat protection →
Manage settings**. Use **Add or remove exclusions** for specific paths.
The real-time protection setting is on the same page.

If the expected state is that real-time protection is off, use `*` by
itself.

```bash
DRAUGR_FORGE_NOSCAN="*"
```

Other paths beside `*` have no effect. `dr-forge init` reports that it reads
the setting as a declaration about real-time protection.

The guest downloads installers and assets from vendor stores. Excluding
only build directories keeps scanning active elsewhere. The guest has
no network adapter, so its downloads pass through the gateway allowlist.
An agent that controls the guest can run code from the hosts on that list.
[Forge safety model](SECURITY.md)

Windows 11 enables Tamper Protection by default. It can ignore a scripted
change even when the call reports success. Windows can also turn
real-time protection back on after an update. `dr-forge init` reports the
new state.

Reading exclusions requires administrator rights. Without them, the query
can return a message in place of a path. `dr-forge init` reads the exclusions
over an elevated SSH session and reports if it cannot get the list.

---

### `DRAUGR_FORGE_EXPORTS`

Default empty. Space-separated host paths to share over SMB from a gateway with an SMB
vault. Set the list in the gateway's trusted `.draugr.conf` or `.draugr.local.conf`. Each
path must also be mounted read-only through `DRAUGR_MOUNTS`. Omit the `:ro` suffix from
the export list.

```bash
DRAUGR_FORGE_EXPORTS="/mnt/c/Code/TabuLua"
```

Accepts names of type `path`, such as `DRAUGR_FORGE_EXPORTS="@engine"`. See
[Names for host values](#names-for-host-values) and
[additional read-only gateway mounts](FORGE.md#additional-read-only-gateway-mounts).

### `DRAUGR_FORGE_LAYERS`
Default empty, which means `C:\ForgeLayers`. Where
[`dr-layer`](FORGE.md#the-layer-mechanism-as-a-command-dr-layer) keeps the disk layers of the forge.

```bash
DRAUGR_FORGE_LAYERS="D:\ForgeLayers"
```

Use fast storage for layers that the VM reads often. If a block is missing
from the top disk, the VM reads its parents until it finds that block.
Windows, Visual Studio, and the engine put regular reads on those parent
disks. Keep archives on larger storage if you read them only to restore.

Place the layers outside the AppSandbox directory to keep upgrades and
cleanup of that directory away from them. AppSandbox VM deletion can
remove the directory of a registered disk wherever it lives. Use
`dr-layer freeze --unregister` to remove that registration when you
freeze a layer.

You can keep layers on more than one drive. For example, keep `layer-0` on
the fastest drive and the large engine layers on a larger one. Use
`dr-layer --root <path>` to change the root for one command. Draugr searches
`ForgeLayers` on fixed drives for child disks because a child can be on a
different drive from its parent.

## Hooks

Draugr runs executable hooks from
`.draugr/hooks/{pre-up,post-up,post-create,pre-attach,post-attach,post-sync,pre-rm}`.

Hooks run in WSL on the host with the merged configuration in their
environment. Kit commands run inside the mound. If a hook returns a
nonzero status, the Draugr command stops.

`post-create` runs when Draugr builds a sandbox. `post-up` runs on every
`dr-up`, including when the command starts an existing mound.
