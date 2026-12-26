# Agent support

Draugr runs Claude Code and Codex through the same workflow. Each adapter
handles the agent's own arguments, state, sign-in advice, model providers,
and plugins. Git, data review, mounts, ports, dependencies, and Forge
transport are shared. Other sbx agents can use those shared features.

A third adapter, `hermes-local`, runs Hermes Agent against a model on your
own machine. It supports a smaller set, and it is the only agent here that
needs no account anywhere.
[Hermes Agent on a local model](#hermes-agent-on-a-local-model)

| Capability | Claude Code | Codex |
|---|---|---|
| Create, attach, shell, and suspend/resume through SSH | Shared workflow | Shared workflow |
| Native arguments and per-agent defaults | Supported | Supported, including model and reasoning settings |
| Continue on first use | Drops `--continue` only on known absence | Drops ordinary `resume --last` only on known absence |
| Memory transfer | Project memory directory, and the conversation that `DRAUGR_MEM_TRANSCRIPTS` selects | Snapshot of memories, transcripts, indexes, and selected databases while Codex is idle |
| Conversation recovery after recreation | Supported: the newest transcript travels by default | Supported for the measured Codex layout |
| Import from a host installation | Project memory directory | A source directory you review and supply |
| Plugin lifecycle | Existing Claude seed library | Native CLI build and published local marketplaces |
| Plugin enablement and skills report | Claude settings and registry | Codex receipt and invocation overrides |
| Local or custom provider | Anthropic Messages API | Responses API, native provider overrides |
| Separate fast model | Haiku tier mapping | Uses the main model and warns when you request a separate fast model |
| MCP and hooks | Native configuration and plugins | Native configuration and plugins. You must still review hooks |
| Repository instructions | Optional `CLAUDE.md` | Optional `AGENTS.md` |

## Choose native models and reasoning

To select a cloud model, use the agent's arguments. Use `DRAUGR_MODEL`
for a separate model provider. The example uses a model that the account
must offer.

```bash
DRAUGR_AGENT=codex
DRAUGR_AGENT_ARGS_CODEX='resume --last --model gpt-6.1-sol -c model_reasoning_effort="xhigh"'
```

Choose a reasoning level that the model supports. If Codex says the model
is unsupported, choose one your account offers. If the login expired,
sign in again. For provider or network errors, read `dr-doctor` and the
agent's error before changing settings.
[Native configuration](https://learn.chatgpt.com/docs/config-file/config-reference)

Explicit session IDs, `--all`, fork, prompts, and unfamiliar options pass
through to the agent. If the session check fails, Draugr keeps the request.
Codex selects the session when Draugr cannot identify it. Use
`dr-go --bare` to clear configured arguments for one launch.

## Codex context recovery

Use one repository per Codex mound. The Codex home can hold context from
every directory that Codex used. An export saves the selected context
from that whole home. It cannot pick out one project's database records.

The format-2 export selects `memories/`, `memories_v2/`, `sessions/`,
`archived_sessions/`, `session_index.jsonl`, `history.jsonl`, and these databases
with their matching WAL files: `state_*`, `thread_history_*`, `memories_*`,
`goals_*`, and `queue_*`. Database names end in `.sqlite`. The export excludes the indexes
of shared memory, logs, credentials, configuration, plugin caches, and connection secrets.
Draugr refuses selected links and special files before staging or upload.

Leave Codex and its background server before importing or exporting.
Draugr stops if it finds an active writer or cannot check for one. Codex
can keep a process running after you leave. Stop the mound first if
needed with `dr-stop && dr-mem export`. With `DRAUGR_STOP_ON_EXIT`,
`dr-go` tries the export again after the stop.

A failed export leaves the last complete store in place. Draugr compares
hashes before and after the copy, but it cannot lock another launcher.
Leave the mound detached during a transfer. Import removes stale WAL
and shared-memory files before restoring the supplied database and WAL.

Draugr reads `CODEX_HOME` from the mound and `DRAUGR_ENV`. It refuses a
separate `CODEX_SQLITE_HOME` or any visible `sqlite_home` setting,
including in profiles, quoted keys, and configured arguments. If it
cannot read the configuration, it reports an unknown state. Use a
separate backup if you run a native command with its own state path.
Use an image with a compatible Codex version so Codex can migrate
the databases. Older exports without a version can import, but they
may lack transcripts. Export again from the old mound if possible.

To import host context, review a dedicated directory and put only the
context you intend to transfer in it. Run `dr-mem import --source DIRECTORY`.
Codex does not support Draugr's `--from-host` option. Keep the whole host
`.codex` home out of the upload. A database can expose unrelated records
as soon as Draugr uploads it.

Import keeps the target's configuration and memory settings. Restoring a
conversation leaves memory generation as it was. Run `dr-mem status` to
check it. To turn generation on, run
`dr-shell -- codex features enable memories`. Automatic import only
fills an empty target. A database created by native startup counts as
state. If it blocks recovery, review the target and use an explicit import.

When you change agents, Draugr checks for unsaved state and exports
using the agent in the old mound. It keeps a store for each project
and agent. Named mounds need an agent identity from sbx. If sbx cannot
report it, Draugr stops the context operation. Export mounds for the
same project and agent one at a time because they share the store.

## Codex plugins

Set `DRAUGR_AGENT=codex` to use `dr-plugin` with the Codex part of
`DRAUGR_PLUGIN_STORE`. The Claude library remains at the store's root.

```bash
DRAUGR_PLUGIN_STORE=/mnt/c/Code/agent-plugins
dr-plugin add /mnt/c/Code/my-marketplace my-plugin
dr-plugin list
dr-plugin skills
dr-plugin status
```

For a local source, use a dedicated marketplace directory. Draugr
passes Git sources to the Codex marketplace CLI. It builds in a temporary
mound with an empty Codex home. The host gets the packaged files and a
receipt. The build's authentication, settings, and writable plugin data
stay in the build home. A failed build leaves the published library in
place. Review a leftover `.build` before retrying with `--force`.

### How Codex projects use the plugin library

Claude Code reads its library when a session starts. One `DRAUGR_ENV`
entry on the host can supply plugins to every Claude mound. Codex needs
the packages installed before the session starts.

By default, the first `dr-go` calls `dr-up` to create the mound.
If the Codex library has enabled plugins, `dr-up` mounts the library and
generates an installation kit. You can leave both out of `.draugr.conf`.
Project values for `DRAUGR_MOUNTS` and `DRAUGR_KIT` replace earlier values
for those keys. They do not remove the automatic mount or kit.

The automatic mount gives read-only access to the published files in
`$DRAUGR_PLUGIN_STORE/codex/seed`. If a read-only mount already covers
that directory, `dr-up` uses it. A mount of the parent directory also
exposes the build workspace, staged packages and the backup in `seed.old`.

If a mount in `DRAUGR_MOUNTS` overlaps the Codex library, give it the
`:ro` suffix. Otherwise, `dr-up` stops. A writable mount can let one
project change the packages that other projects install.

Draugr writes the kit in
`~/.config/draugr/generated-kits/codex-plugins-<digest of the library path>`.
The digest is a short code for the library path. The kit registers
each marketplace once and installs its enabled plugins.

### Changes to the library

Run `dr-plugin status` to see the mount and kit. Run `dr-status` to see
the number of enabled plugins. If you turn off automatic installation
while plugins are enabled, `dr-doctor` warns you.

The kit also includes a digest of the enabled entries and package files.
If a package changes, `dr-up` reports a kit change even if the plugin ID
and marketplace stay the same. If the mount changes, `dr-up` reports
the difference from the build record and suggests `dr-up --recreate`.

Only mound creation adds the automatic mount. Before adding the kit,
`dr-kit apply` asks `sandboxd` about the existing mount. It stops if the
mount is missing, writable or impossible to verify.

### Install plugins manually

To skip automatic installation, set `DRAUGR_PLUGIN_AUTO=false`.
Run `dr-plugin kit` to write one kit per plugin. Mount the library
read-only and add the kits you need to `DRAUGR_KIT` as in this example.

```bash
DRAUGR_PLUGIN_AUTO=false
DRAUGR_MOUNTS='/mnt/c/Code/agent-plugins/codex/seed:ro'
DRAUGR_KIT='.draugr/kit plugin-codex-my-marketplace-my-plugin'
```

Each mound installs packages from the mounted marketplace into its
private cache. It needs no download from the original source. In a test
with codex-cli 0.177.4, `codex plugin add` wrote nothing to the marketplace.
You can run the install commands again. Current sbx uses the v3 lifecycle
capability.

- `update` refreshes packages from their original sources.
- `enable` and `disable` apply on the next `dr-go` in both attach modes.
  Check in the agent whether a plugin signed in or loaded.
- `remove` deletes the catalog entry and disables previous installations.
  Draugr updates the automatic kit from the receipt. If you added a kit
  manually, remove it from `DRAUGR_KIT`.
- `clean` leaves unused package versions out of the next publication.
- `rollback` swaps `seed` and `seed.old`.

A running session keeps its loaded plugins until it restarts.
`dr-kit apply` can append a new kit. If the installed kit changes,
rebuild the mound to refresh its private cache.

Before rebuilding, [save your work](../share/skills/draugr-recreate/SKILL.md).
A rebuild removes the mound's clone and the agent's home directory.
After you save your work, run `dr-up --recreate` on the host.

`dr-plugin skills` lists packaged skills. Run `codex plugin list --json`
inside the mound to see what the agent installed and enabled. Check
sign-in, dependencies, and runtime errors in the native agent.

A package can contain skills, MCP servers, and hooks. Packages need
components for the selected agent. In the tested Codex version, a
bundled stdio MCP server used `cwd: "."` and a relative script argument.
Codex left `${PLUGIN_ROOT}` literal in MCP arguments. It handles hook
paths separately.

Review hooks with `/hooks` in Codex. The operator approves the hooks.
Hook approvals and service credentials stay in their own mound.
[Plugin packaging](https://developers.openai.com/plugins/build/plugins)
[Hook review](https://learn.chatgpt.com/docs/hooks)

## Local providers

Draugr passes `-c` values to Codex for one launch. They select
`draugr-local`, the model, `wire_api="responses"`, and
`requires_openai_auth=false`. Draugr appends `/v1` to the base URL if
needed. The settings apply in both attach modes and take priority over
native model and provider arguments. Leave `DRAUGR_MODEL` empty to use
the existing sbx cloud configuration.

The endpoint must support Responses streaming and tool calls.
Draugr's reachability check only shows that the endpoint answers.
Use the query-only proxy for inference. This provider needs no model
discovery or administration calls.
[Local model setup](CONFIG.md#running-the-agent-on-a-local-model)
[Network limits](SECURITY.md#running-the-agent-on-a-local-model)

## Hermes Agent on a local model

`DRAUGR_AGENT=hermes-local` runs [Hermes Agent](https://github.com/NousResearch/hermes-agent)
against a model server on your own machine. There is no vendor behind it:
no sign-in, no key, and the cloud model endpoints are closed. It is also the
only agent that will not start without `DRAUGR_MODEL`.

The whole configuration:

```bash
DRAUGR_AGENT=hermes-local
DRAUGR_MODEL="qwen3.8-27b-128k"   # a model that ollama list shows
DRAUGR_MODEL_CTX="131072"         # the model's own num_ctx. See CONFIG.md
DRAUGR_MODEL_URL="11435"          # the query-only proxy, not Ollama's 11434
DRAUGR_WSL_REACH="11435"          # the rule that lets the mound reach it
```

Then install the hook that starts the proxy, once for every project:

```bash
dr-init --model-hook
```

Without the hook the proxy is not running after a reboot, and `dr-go`
refuses to attach because nothing answers. `dr-up` and `dr-status` say so
and name both fixes, and stop saying it once either one is in place.

### What is supported

| Capability | Hermes Agent |
|---|---|
| Create, attach, shell, and suspend/resume through SSH | Shared workflow |
| Native arguments and per-agent defaults | Supported, through `DRAUGR_AGENT_ARGS_HERMES_LOCAL` |
| Continue on first use | Drops `--continue` only on known absence |
| Local or custom provider | Required. `provider: custom` against your endpoint |
| Separate fast model | Uses the main model and warns when you request a separate fast model |
| Sign-in | None needed, and none offered |
| Memory transfer | Supported, including learned skills and the conversation |
| Persona | Your own `SOUL.md` is pushed into every mound, if you keep one |
| Plugin lifecycle | Partly supported, from the catalog in the image. See below |
| The mound itself | `python3`, pip, venv, `sqlite3`, `xz`, `file`, `patch` and `zip` are added by the kit |

#### What `dr-mem` moves

Hermes keeps all of its state under `~/.hermes`, and that state is **global
to the mound**: there is no per-project directory, unlike Claude Code's
`~/.claude/projects/<key>`. Each mound has its own home, so the mound is the
project boundary. `dr-mem` still keys its host store by repository, which is
what lets one project's memory be imported into another.

Three things in that tree are worth moving:

| In the mound | In the export | Why |
|---|---|---|
| `memories/` | the root of the packed tree | The notes Hermes writes. Asking it to remember a fact produced `memories/USER.md` |
| `skills/` | `skills/<group>/<skill>/` | Only skills Hermes **learned**. `skills/.bundled_manifest` names each skill the image ships, so a skill it does not name is one the agent made, and that is memory in every sense |
| `state.db` | `conversation/` | Every session, in SQLite, with the `-wal` beside it |

**An import may hold only those three shapes.** A name at the root is a
note, `skills/<group>/<skill>/` is a learned skill, and `conversation/` holds
`state.db` with its optional `-wal` and nothing else. Draugr refuses anything
else, on the host before it uploads and again in the mound before it installs,
and it refuses a learned skill that takes the name of one the image ships.
Everything under `conversation/` is copied into `~/.hermes` itself, so without
that check an import could replace `config.yaml`, which carries
`model.provider` and `model.base_url`, or the `plugins/` tree. Memory is
content the agent is told not to trust, so it must not be able to become
configuration or code.

An import that carries no database leaves the sessions of the mound alone.
Removing them for an import that replaces nothing destroys what it does not
carry.

Left behind on purpose: `SOUL.md`, which is the shipped persona, so importing
an old copy would pin an old default; the 3.7 MB of shipped skills, which the
image already supplies in the mound that receives the import; `plugins/`,
which is `dr-plugin`'s job; and the gateway's runtime files, locks, caches
and `.disk_reserve`, none of which mean anything in another mound.

Two differences from the other agents are worth knowing before you use it:

- **`DRAUGR_MEM_TRANSCRIPTS=newest` carries the same bytes as `all`.** Hermes
  keeps every session in one database, and `hermes sessions import` reads
  only Claude Code and Codex exports, so Draugr can neither move a single
  session nor put a JSONL export back. `dr-mem export` says so when it runs.
  `off` still carries the notes and the learned skills and no conversation.
- **An import replaces the conversations of the mound it lands in**, for the
  same reason: there is one database, so there is no merge. Learned skills
  *are* merged into the shipped tree, and the notes are replaced.

#### Your own persona

Hermes keeps its personality in `~/.hermes/SOUL.md`, and the image ships one.
That file is the opposite of memory: it is yours, you almost certainly want
the same one in every mound, and nothing a mound did to it should come back.
So the memory export leaves it alone and Draugr pushes your copy in instead.

Put yours here:

```
~/.config/draugr/hermes-local/SOUL.md
```

Having the file is the only switch. There is no key to set, and with no file
Draugr writes nothing and the image default stands, so this is invisible to
anyone who does not want it. `dr-status` names the persona that will be used,
whichever it is.

The file is pushed at **attach**, before the agent starts, not when the mound
is built. An edit therefore reaches an existing mound on your next `dr-go`,
with no rebuild. Measured: Hermes reads `SOUL.md` again on each run, so the
replacement takes effect immediately and its long-running gateway does not
need restarting. The push replaces the mound's copy every time, which is what
makes the personality the same everywhere.

The contents travel base64-encoded, so a persona can contain anything prose
contains — quotes, backslashes, a line that reads like a heredoc delimiter —
without breaking the attach file. Draugr refuses a file over 64 KB, because
the whole thing becomes one command argument, and it ignores an empty file
rather than blanking the persona the image ships.

#### What the mound is missing, and what the kit adds

The published workload is a Docker Hardened Image of Debian 13. It carries
git, `gh`, curl, `jq`, `rg`, vim, make and the usual coreutils, and it has
**no `python3` and no pip**, which the Claude and the Codex images both have.
An agent that cannot write a short script is not working in a development
environment, so `share/hermes-local/spec.yaml` installs them.

| Package | Why |
|---|---|
| `python3`, `python3-pip`, `python3-venv` | Parity with the Claude and Codex images. Debian 13 marks its `python3` as externally managed, so a virtual environment is how a package gets installed |
| `xz-utils` | Parity. The Codex image has `xz` |
| `sqlite3` | Hermes keeps its sessions and its kanban board in SQLite, and nothing in the image could read one. `dr-mem` carries `state.db`, so being able to check it matters |
| `file`, `patch`, `zip` | Ordinary tools, a few hundred kilobytes each |

They are fetched in the kit's **install phase**, which is why the Debian
archives appear in that phase's egress and nowhere else: reaching them while
the mound is built grants the running mound nothing.

#### Plugins, and the broken plugin manager

Hermes has a plugin catalog and a complete CLI for it. In the published image
most of that CLI is dead, so Draugr does the two steps it cannot.

**There is a catalog, and it ships in the image.**
`/opt/hermes-agent/app/plugin-catalog/` holds **3333 YAML files, one per
plugin**, each with an `https` repository, an exact 40-character commit, an
optional subdirectory, a tier and a category. 29 entries are official, 23
verified, the rest community. Entries are added only by a pull request a
maintainer merges, so presence in that directory is the trust signal. A live
refresh is published over HTTPS as well, which this agent's mixin denies, so
a mound reads the copy in its own image.

It is not a marketplace in the Claude Code sense: there is nothing to
register, so `dr-plugin`'s `market-add` path does not apply and
`dr_agent_plugin_cli` stays unimplemented. `lib/plugins/hermes.sh` does the
work directly instead.

**The plugin manager cannot publish or enable anything.** Its runtime is
resolved from `pmRuntime` in `/opt/hermes-agent/app/install-stamp.json`, and
that image is built with `distribution: docker` and `payload: bootstrap`,
carrying no such key and no runtime to point one at. Every verb that
publishes or admits a plugin ends in `pm-runtime: packaged PM runtime is
missing - reinstall this application`. This is an upstream fault, reported
against a Docker image of Hermes 1.1.0, and Draugr cannot repair it: the
payload is absent rather than unreferenced, and building one needs the
runtime that is missing. A system `python3` does not satisfy it.

What was measured in a mound running the published workload:

| Command | Result |
|---|---|
| `hermes plugins install <name>` | Clones from GitHub, then fails to publish. **It exits 0 while printing that error** |
| `hermes plugins enable <name>` | Refused by the same check, through `plugins_admission` |
| a plugin directory placed by hand | Loads with no install record and no `.git` at all. `hermes plugins doctor` reported runtime discovery, import and registration passing, with 15 tools and 4 hooks registered |
| `hermes config set plugins.enabled` | Writes the list without consulting the plugin manager, and the plugin then loads |

So `dr-plugin` places the directory and writes the enabled list:

```sh
dr-plugin search lean          # read the catalog in the image
dr-plugin add proof-finder     # clone at the pinned commit into the library
dr-plugin list                 # name, version, tier, commit, enabled
dr-plugin disable proof-finder # stop loading it, keep it in the library
dr-plugin remove proof-finder  # take it out of the library
```

`add` runs in a temporary build mound, so third-party code is never cloned
or unpacked on the host. The clone's `.git` directory is dropped: it is most
of the bytes, and Draugr records the origin and the commit in `library.json`
and re-clones to update. The library is published through the same checks as
the Codex one, keeping the previous copy as `seed.old`.

#### How a Hermes mound receives its plugins

Hermes loads plugins from `~/.hermes/plugins` and from nowhere else.
`HERMES_HOME` would redirect the whole home, taking the memory and the
session store with it, so there is no variable that can point the agent at a
mounted library. `dr-up` therefore mounts the library read-only, and the
attach file copies each enabled plugin into place.

Each published package carries the commit it was built from, and the mound
compares that stamp with the one the receipt asks for before it places
anything. A mound keeps the mount it was created with, and publishing a
library replaces the directory by renaming it, so a running mound can still
see the previous copy. Without the comparison an update looked applied while
the old code stayed in place. A package that is missing, unstamped or at
another commit stops the attach and names `dr-up --recreate`.

Each placed directory carries the commit it came from, so an attach that
finds a match copies nothing. A plugin that leaves the enabled list is
removed from the mound at the next attach, and only directories carrying
that stamp are removed, so a plugin installed by hand inside the mound
survives.

#### What this gives up

Writing `plugins.enabled` skips the step where Hermes asks about declared
capabilities, which it calls *"a consent and audit layer over host API
surfaces"*. Draugr therefore **refuses a plugin that declares any** in its
own `plugin.yaml`, rather than granting them in silence.

The check fails closed. An inspection that cannot run, a package with no
manifest, and an answer Draugr cannot read all refuse the plugin, because an
unanswered question about a capability grant is not permission to grant it.
The match accepts a quoted key as well as a plain one, since YAML allows
both.

That check reads the plugin's manifest, not the catalog entry. The catalog
has a `capabilities:` block of its own, and 3307 of the 3333 entries carry
one, but it lists the tools and hooks a plugin provides: a description, not
a grant. No plugin shipped in the image declares the other kind, so the
refusal is for the rare exception.

A plugin that needs a third-party Python package cannot work either, because
installing one is what the missing runtime did. 47 catalog descriptions say
"No Python dependencies" and 95 discuss them at all, so most entries need
reading before use.

When upstream ships an image with a working runtime, `add` and the enabled
list should become calls to the agent's own CLI, and the capability refusal
should become its consent prompt.

### How it is put together

This agent is the one case where the name Draugr uses is not a name sbx
knows. sbx has a fixed list of built-in agents, and `kit.shortcuts.<name>`
can only be set for those, so a custom agent can never have a bare name at
the sbx level. It does not need one: sbx accepts a **kit reference** in the
same position, and `dr_agent_workload_ref` in the agent module supplies it.

The name is split in a second place. The program inside the mound is called
`hermes`, not `hermes-local`, so `dr_agent_command` in the module names it and
`dr-go` runs that rather than the configured agent name. The two are the same
word for every agent sbx installs, which is why the distinction did not exist
until this agent needed it.

| Piece | What it is |
|---|---|
| The workload | `docker.io/sbx/hermes-agent`, published by Docker. Schema v3, so it composes with the v3 kits `dr-init` writes |
| `share/hermes-local/` | A Draugr mixin that closes the cloud model endpoints |
| `share/ollama-proxy/post-up.hook` | The hook `dr-init --model-hook` installs |
| `dr_agent_skills_attach` | Places `share/skills/` in `~/.hermes/skills` at every attach |

The workload is built for the cloud. It allows sixteen hosts and declares
credentials for Anthropic, OpenAI, OpenRouter and Copilot, each injected by
the sbx proxy when a matching secret is bound. A mixin cannot remove a rule
the workload declares, but in v3 a **deny wins over an allow**, so the mixin
closes the model endpoints among them with deny rules. A key that cannot
reach its host cannot be used. `github.com`, `api.github.com` and
`raw.githubusercontent.com` stay open: they are in the machine-wide sbx
defaults anyway, they are not model endpoints, and closing them would break
git inside the mound.

Check what a mound really ended up with, rather than trusting this list:

```bash
dr-policy                      # every rule that applies, defaults included
dr-policy --check api.openai.com
```

The mixin adds **no allow rule**. The model endpoint is an ordinary Draugr
resource, so its allow comes from `DRAUGR_WSL_REACH` along with every other
rule the project has, where `dr-policy` can show it. An allow hidden in the
kit would be the one rule those commands could not explain. The deny rules
are different: they are what makes this agent the local one, not a
project's choice.

Hermes reads its endpoint from `~/.hermes/config.yaml`. No flag carries it,
and the documented `CUSTOM_BASE_URL` environment variable is not implemented
in v1.0.4: with it set and nothing in the file, the agent answers `provider
'custom' resolved without credentials`.

**So Draugr writes that file at attach, not when the mound is built.** A bare
`DRAUGR_MODEL_URL` resolves to this machine's current address, and WSL gets a
new one when it restarts, so a value written at build time is stale from the
next reboot with nothing to say so. Attach is the only moment Draugr knows
the current address, which is why `dr_attach_rc` exists. The agent module
supplies the lines through `dr_agent_model_setup` and they run in the mound
just before the agent starts.

It writes all four values — provider, endpoint, model and context window —
and not only the two that have no flag. The workload's own startup command
resolves whichever vendor secret is bound and pins it in the same file on
every start, so a mound belonging to someone with an Anthropic secret comes
up holding `provider: anthropic` and that vendor's base URL. Flags would
cover one invocation while the file still said otherwise.

Two values matter and are easy to get wrong:

- The provider must be spelled `custom`. `ollama` is an alias for the same
  thing and works at runtime, but `hermes doctor` does not expand the
  aliases and calls it unrecognised.
- The context window must be at least 64000. Below that Hermes refuses to
  use tools and says so.

## Native configuration and optional workflows

To add MCP servers, use a reviewed project `.codex/config.toml` or the native commands inside the mound.
For the optional forge, configure its existing bridge URL:

```toml
[mcp_servers.forge]
url = "http://GATEWAY:PORT/mcp"
```

Use the endpoint that the Forge configuration and network policy
allow. Keep the AppSandbox control token on the host. A mound can use
Codex without Forge. [Codex MCP reference](https://learn.chatgpt.com/docs/extend/mcp)

Use optional repository instruction files for shared guidance. Keep
personal instructions in ignored files and load them explicitly.
Draugr leaves global host instructions on the host. The agents have
their own repository instructions in `CLAUDE.md` and `AGENTS.md`.

You can run native commands such as `codex review`, `fork`, and
`exec --json` inside a mound. `dr-shell -- codex ...` runs Codex directly.
Supply the model and provider settings yourself because the attach
environment comes from `dr-go`. Use the usual sync and `dr-diff` for
patches from the mound.

## Compatibility and evidence

The tests used sbx **0.53.0** and codex-cli **0.167.2**. In the older sbx
0.37.1, a local model selected with `--model` could fall back to OpenAI.
Use sbx 0.53.0 or later for Codex local providers.
[sbx 0.53.0 release notes](https://github.com/docker/sbx-releases/releases/tag/v0.53.0)

Disposable mounds covered these cases:

- SSH and sbx attach, an OAuth conversation, and export followed by
  import and resume in a fresh Codex mound.
- Native plugin installation from a read-only local marketplace,
  plus add, update, kit replay, failed publication, enable, disable,
  removal, clean, and rollback.
- A packaged skill, a bundled stdio MCP marker, and a hook. Codex
  skipped the hook until the test authorized it for one invocation.
  Draugr leaves that approval with Codex.
- A Responses fixture that completed a shell-tool round trip without
  an Authorization header and reported an error for a missing model.
- A real request and project memory transfer with Claude Code 2.1.323.

sbx 0.53 returns an array from `ls --json`. Draugr also accepts the
older object form. sbx 0.53 removed `create -q`. Its built-in agents
use v3 kits, which cannot compose with v2 mixins. Starter kits and
generated plugin kits use the current format. Review a migration for
existing project kits before applying it.
[Docker kit compatibility guide](https://docs.docker.com/ai/sandboxes/customize/)

sbx 0.53 mounts shared skills read-only by default. Earlier writable
mount measurements used sbx 0.37.1.

### The older measurements, checked again on this baseline

The following tests repeated the sbx 0.37.1 measurements on sbx 0.53.0.

| Claim as Draugr recorded it | On 0.53.0 |
|---|---|
| the ssh proxy ignores `AcceptEnv`, so `SendEnv` carries nothing, not even `LANG` | holds |
| the agent is in the sudo group with no password | holds |
| a `localhost:<port>` rule reaches the Windows loopback, and a denied host answers 403 through the proxy | holds, both halves |
| `kit add` replays the install commands of every kit, so each must be idempotent | holds |
| sandboxd stops a mound 30 s after its last session | holds (stopped between +28 s and +33 s) |
| a kit directory on the ext4 of WSL is refused | holds |
| `--kit` is accepted more than one time | holds |
| `sbx cp -L` follows links anywhere in the tree | **changed.** The copy stops at the first link, drops the rest, and exits 0. `-L` changes nothing. See [plugins](CLAUDE_PLUGINS.md) |
| `kit add` refuses a kit that declares startup commands | **changed.** It accepts such a kit now, so such a project can take a kit change in place |
| can a kit fix the Windows side of a published port? (never measured) | **answered: no.** `kit validate` accepts `host-port@1` and `create` refuses it as an unsupported capability |

### The same measurements on sbx 0.57.0

Draugr runs on sbx 0.57.0. Each row keeps the version that first produced
its answer, because a measurement that still holds is the same measurement.

| Claim as Draugr recorded it | On 0.57.0 |
|---|---|
| the ssh proxy ignores `AcceptEnv`, so `SendEnv` carries nothing, not even `LANG` | holds. The mound answered with its own `LANG=C.UTF-8` |
| `ls --json` returns an array | holds |
| `create -q` is gone | holds |
| shared skills are mounted read-only by default | holds. `--skills` documents `readonly` as the default: the store is linked in read-only and the directory stays writable |
| `ip` is in the image | holds (`/usr/sbin/ip`) |
| `kit add` adds a kit to an existing mound | holds, and warns that it is deprecated. Only creation will take kits in a later release |
| a tree holding a symbolic link cannot be copied out of a mound | holds. The error now names the cause: `symlinkat … A required privilege is not held by the client`, which is Windows refusing to create the link |
| with `-L`, a tree holding a link can return HTTP 500 | **changed.** `-L` now succeeds and writes the link's target as a real file |
| the clone mound publishes a Git service on loopback as `git://127.0.0.1:<port>` | **changed.** From 0.54 the remote URL is `/sandbox/<name>`, a placeholder Git never resolves, and `remote.<name>.uploadpack` carries the transport: it runs `sbx upload-pack` against the daemon socket. `dr-doctor` reads the uploadpack as well as the URL |
| `sbx ports` lists and changes published ports | **changed.** 0.54 replaced it with `sbx port ls`, `publish` and `unpublish`, and the old verb warns. `dr-ports` uses the subcommands, which is why Draugr needs 0.54 |
| does the Windows/WSL boundary confirmation in 0.56 stop an unattended `dr-up`? (new in 0.56) | **answered: no.** `sbx create --no-input`, with a Windows workspace path and a `\\wsl.localhost\...` kit path, created the sandbox and exited 0. `--no-input` fails with the command to run when an answer is needed, so nothing was waiting |
| can a host directory be mounted anywhere? (never measured) | **answered: no.** A mount overlapping Sandboxes configuration, data, state or credentials is refused and names `mounts.allowSensitiveState`. The directories Draugr mounts are unaffected |

A tree holding a link copied **into** a mound could not be re-measured. Making
a symbolic link on `C:` needs a privilege this account does not hold, which is
the same thing that makes the copy out fail.

Validation checks only part of what sbx enforces at creation.
`sbx kit validate` accepted a capability that `sbx create` refused.
Duplicate kit names and `requires: agent:` can also fail later.

Two `sbx exec` sessions share one process view. The later session
could see the PID and the file that the first session held open.
`dr-mem` uses that visibility to check whether the agent is writing.

To repeat a compatibility test, use a disposable committed project with
separate configuration, memory, plugin, and kit stores.

1. Create a fresh named mound. Record `sbx --version`, `codex --version`,
   the native plugin help, selected provider keys, and state filenames.
2. Start a test conversation with a distinctive marker. Leave the agent,
   export the context, and check its contents. Import it into a second
   mound with the same CLI layout and resume the conversation by ID.
3. Build a local marker plugin and its kit. Install from a read-only
   parent mount. Check the skill, MCP server, and hook in the native agent.
4. For a local provider, use an isolated Responses fixture. Check the
   route, model, presence of the credential header, and tool results.
   Repeat with a missing model and with the endpoint unavailable.

The tests used no live Forge or real Ollama model. A protocol fixture
can check the response format and tool calls. Each local model needs
its own compatibility test.
