# Agent support

Draugr runs Claude Code and Codex through the same workflow. Each adapter
handles the agent's own arguments, state, sign-in advice, model providers,
and plugins. Git, data review, mounts, ports, dependencies, and Forge
transport are shared. Other sbx agents can use those shared features.

The `hermes-local` adapter runs Hermes Agent with a model on your machine.
It supports fewer features than the other two adapters. You need no account.
[Hermes Agent on a local model](#hermes-agent-on-a-local-model)

The `antigravity` adapter runs Google's `agy` agent. It signs in inside the
mound, because sbx holds OAuth tokens only for `openai` and `anthropic`.
[Google Antigravity](#google-antigravity)

| Capability | Claude Code | Codex |
|---|---|---|
| Create, attach, shell, and suspend/resume through SSH | Shared workflow | Shared workflow |
| Native arguments and per-agent defaults | Supported | Supported, including model and reasoning settings |
| Continue on first use | Drops `--continue` only on known absence | Drops ordinary `resume --last` only on known absence |
| Memory transfer | Project memory directory, and the conversation that `DRAUGR_MEM_TRANSCRIPTS` selects | Snapshot of memories, transcripts, indexes, and selected databases while Codex is idle. `DRAUGR_MEM_TRANSCRIPTS=off` keeps the sessions, the index and the thread history in the mound |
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

Set `DRAUGR_AGENT=hermes-local` to run [Hermes Agent](https://github.com/NousResearch/hermes-agent)
with a local model server. The Hermes kit blocks access to cloud model
services. You need no sign-in or API key. Hermes requires `DRAUGR_MODEL`.

In the project configuration, replace the example model and context size
with the values for your model.

```bash
DRAUGR_AGENT=hermes-local
DRAUGR_MODEL="qwen3.8-27b-128k"   # a model that ollama list shows
DRAUGR_MODEL_CTX="131072"         # the model's own num_ctx. See CONFIG.md
DRAUGR_MODEL_URL="11435"          # the query-only proxy, not Ollama's 11434
DRAUGR_WSL_REACH="11435"          # the rule that lets the mound reach it
```

In WSL, install the hook that starts the proxy. Run this command once.
The hook applies to all projects that use a local model. Start Ollama
separately. The hook starts the proxy only if Ollama answers.

```bash
dr-init --model-hook
```

After a reboot, the proxy must start again. If the proxy does not answer,
`dr-go` stops before it starts the agent. `dr-up` and `dr-status` explain
how to start the proxy by hand or install the hook.

### What is supported

| Capability | Hermes Agent |
|---|---|
| Create, attach, open a shell, suspend and resume through SSH | Same workflow as Claude Code and Codex |
| Native arguments and defaults | Set `DRAUGR_AGENT_ARGS_HERMES_LOCAL` |
| Continue on first use | Draugr drops `--continue` only if it knows that no session exists |
| Local or custom provider | Hermes requires `provider: custom` and your model server address |
| Separate fast model | Hermes uses the main model. Draugr warns you if you request a separate fast model |
| Sign-in | Hermes needs no sign-in and offers none |
| Memory transfer | You can transfer notes, learned skills and sessions |
| Persona | If you supply `SOUL.md`, Draugr copies it to each Hermes mound |
| Plugins | Draugr supports some operations on plugins from the catalog in the image |
| Extra tools | The kit installs Python 3, pip, venv, `sqlite3`, `xz`, `file`, `patch` and `zip` |

#### What `dr-mem` moves

Hermes stores its files in `~/.hermes`. All sessions in one mound share
these files. Each mound has its own home directory. On the host, `dr-mem`
stores each repository's files separately. You can import the memory of
one project into another.

| In the mound | In the export | Contents |
|---|---|---|
| `memories/` | Root of the export | Notes such as `USER.md` |
| `skills/` | `skills/<group>/<skill>/` | Learned skills. Draugr excludes the skills that the image lists in `skills/.bundled_manifest` |
| `state.db` | `conversation/` | All sessions in one SQLite database and its write-ahead log (`state.db-wal`), if present |

Review the files before you import them. An import replaces the notes
and copies learned skills into the existing skills directory. If the import
includes a database, it replaces all sessions in the mound. Otherwise,
the existing sessions stay in place.

For Hermes, `DRAUGR_MEM_TRANSCRIPTS=newest` exports the same data as `all`.
`dr-mem export` explains why. Hermes stores all sessions together, and
`hermes sessions import` reads only Claude Code and Codex exports.
You cannot restore a single Hermes session from JSONL. To export only
notes and learned skills, set `DRAUGR_MEM_TRANSCRIPTS=off`.

Draugr inspects the layout on the host before upload and again in the
mound before installation. It rejects a skill with the same name as a
bundled skill. Only `state.db` and its optional log belong in
`conversation/`. Draugr copies these files directly into `~/.hermes`.
Other files there can replace `config.yaml`, change the model server
or overwrite plugins.

The export excludes `SOUL.md`, the 3.7 MB of bundled skills and the plugins
that `dr-plugin` manages. It also excludes gateway runtime files, locks,
caches and `.disk_reserve`.

#### Your own persona

Hermes reads its persona from `~/.hermes/SOUL.md` each time it starts.
The image includes a default persona. Memory exports exclude this file.
To use the same persona in every Hermes mound, save your file on the host
at this path.

```
~/.config/draugr/hermes-local/SOUL.md
```

Run `dr-status` to see which persona Draugr selects. You need no extra
configuration. On each `dr-go`, Draugr replaces the mound's copy with
your file before Hermes starts. You can edit the host file without a
rebuild or a gateway restart.

If the host file is missing or empty, Draugr leaves the mound's copy
in place. Draugr encodes the text in base64 so quotes and backslashes
stay intact. It rejects files over 64 KB because the encoded text must
fit in one command argument.

#### Tools that the kit adds

Docker publishes Hermes as a Docker Hardened Image of Debian 13.
It includes Git, `gh`, curl, `jq`, `rg`, Vim, Make and coreutils.
The kit in `share/hermes-local/spec.yaml` adds the following tools.
It allows access to the Debian archives only during installation.

| Package | Purpose |
|---|---|
| `python3`, `python3-pip`, `python3-venv` | Run Python scripts and install packages. Debian 13 manages the system Python, so install packages in a virtual environment |
| `xz-utils` | Compress and extract files with `xz`, as in the Codex image |
| `sqlite3` | Read the SQLite databases for sessions (`state.db`) and the kanban board |
| `file`, `patch`, `zip` | Identify file types, apply patches and create ZIP archives |


#### Plugins, and the broken plugin manager

Use `dr-plugin` to search the catalog, copy plugins and select which
plugins Hermes loads. The image includes 3,333 YAML files in
`/opt/hermes-agent/app/plugin-catalog/`. Each entry specifies an HTTPS
repository, a 40-character commit ID, a tier, a category and an optional
subdirectory. The catalog lists 29 official plugins, 23 verified plugins
and community plugins for the rest.

A maintainer must merge a pull request to add an entry. The kit blocks
the online catalog update, so the mound uses the copy in the image.
There is no marketplace to register with `market-add`.
`lib/plugins/hermes.sh` handles plugins directly. The adapter does not implement
`dr_agent_plugin_cli` for Hermes.

The plugin manager needs its own runtime. The Docker image uses
`distribution: docker` and `payload: bootstrap`. It lacks the runtime
and the `pmRuntime` entry in `/opt/hermes-agent/app/install-stamp.json`.
System Python cannot replace that runtime. The issue report covers
the Hermes 1.1.0 Docker image.

In tests, commands that publish or enable a plugin reported
`pm-runtime: packaged PM runtime is missing - reinstall this application`.

| Operation | Result in the published image |
|---|---|
| `hermes plugins install <name>` | Cloned the repository from GitHub. Publication failed, but the command returned exit status 0 |
| `hermes plugins enable <name>` | `plugins_admission` rejected the request because the runtime was missing |
| Copy a plugin directory by hand | Hermes loaded the plugin without an installation record or `.git`. `hermes plugins doctor` confirmed discovery, import and registration of 15 tools and 4 hooks |
| `hermes config set plugins.enabled` | Wrote the list without the plugin manager. Hermes then loaded the plugin |

Run these commands on the host to manage the library.

```sh
dr-plugin search lean          # read the catalog in the image
dr-plugin add proof-finder     # clone at the pinned commit into the library
dr-plugin list                 # name, version, tier, commit, enabled
dr-plugin disable proof-finder # stop loading it, keep it in the library
dr-plugin remove proof-finder  # take it out of the library
```

`dr-plugin add` clones the repository in a temporary build mound.
Draugr records the origin and commit in `library.json` and removes the
large `.git` directory before export. An update clones the repository
again. Draugr applies the same publication checks as for Codex and
keeps the previous library in `seed.old`.

#### How a Hermes mound receives its plugins

Hermes loads plugins only from `~/.hermes/plugins`. Changing `HERMES_HOME`
also moves memory and sessions. Instead, `dr-up` mounts the shared library
read-only. When you attach, Draugr copies enabled plugins into the mound.

Draugr replaces the library directory when it publishes an update.
An existing mount can still show the previous directory. Before it copies
a package, Draugr compares the commit ID on the package with the ID in
the host's `library.json`. If the package or its ID is missing, or the
IDs differ, Draugr stops and suggests `dr-up --recreate`.

If the installed copy already has the requested ID, Draugr skips the copy.
When you disable a plugin, Draugr removes its stamped copy from the mound
the next time you attach. It leaves plugins you installed by hand in place.

#### Plugin permissions and dependencies

Writing `plugins.enabled` directly skips the Hermes prompt for permissions.
Hermes calls these permissions capabilities. Draugr rejects plugins that
declare capabilities in `plugin.yaml`. It recognizes both quoted and
unquoted keys. If the file is missing, the inspection fails or Draugr
cannot read the result, it rejects the plugin. A question about a
permission that Draugr could not ask is not permission to grant it.

The `capabilities:` section in the catalog lists tools and hooks that
a plugin provides. It grants no permissions. In the image tested, 3,307 of
3,333 entries had this section. No bundled plugin declared capabilities
in its own manifest.

Read the requirements before you add a plugin. The missing runtime also
prevents the manager from installing third-party Python packages.
Only 95 catalog descriptions mention dependencies. Of these, 47 say
"No Python dependencies".

Once the image includes a working plugin manager, maintainers can switch
`dr-plugin` to the manager's install and enable commands. The manager
can then ask users to approve permissions.

### How Draugr starts Hermes

sbx reserves `kit.shortcuts.<name>` for built-in agents. For `hermes-local`,
`dr_agent_workload_ref` supplies a kit reference to `sbx create`.
Inside the mound, `dr-go` runs `hermes`, the name that
`dr_agent_command` returns.

| Piece | What it is |
|---|---|
| The workload | `docker.io/sbx/hermes-agent`, published by Docker. Schema v3, so it composes with the v3 kits `dr-init` writes |
| `share/hermes-local/` | A Draugr mixin that closes the cloud model endpoints |
| `share/ollama-proxy/post-up.hook` | The hook `dr-init --model-hook` installs |
| `dr_agent_skills_attach` | Places `share/skills/` in `~/.hermes/skills` at every attach |

The Docker workload allows 16 hosts. If you bind a matching secret,
the sbx proxy supplies credentials for Anthropic, OpenAI, OpenRouter
or Copilot. A mixin adds configuration to a workload. It cannot remove
an existing rule. In schema v3, a deny rule takes priority over an
allow rule, so the Hermes mixin blocks the cloud model services.

The default rules still allow `github.com`, `api.github.com` and
`raw.githubusercontent.com` for Git operations. To see the rules in
effect for your mound, run these commands on the host.

```bash
dr-policy                      # every rule that applies, defaults included
dr-policy --check api.openai.com
```

The mixin adds no runtime allow rule. Set `DRAUGR_WSL_REACH` to let
the mound reach your model server. `dr-policy` shows this rule and
`dr-up` reports changes. The cloud deny rules apply to every Hermes
project, even when `DRAUGR_KIT` is empty.

Hermes reads the server address from `~/.hermes/config.yaml`.
No flag sets this address. Version 1.0.4 ignores `CUSTOM_BASE_URL`.
With only that variable set, Hermes reported `provider 'custom' resolved without credentials`.

If `DRAUGR_MODEL_URL` contains only a port, Draugr looks up the current
WSL address each time you attach. That address can change after a restart.
`dr_attach_rc` runs the commands from `dr_agent_model_setup` before
Hermes starts.

On startup, the workload can write a cloud provider and URL to the file
if you bound a vendor secret. For example, an Anthropic secret selects
`provider: anthropic`. Draugr writes the local provider, URL, model and
any configured context size to the file. Command flags alone affect
only one session.

Use `custom` for the provider. Hermes accepts the alias `ollama`, but
`hermes doctor` does not recognize it. For tools, Hermes requires a
context window of at least 64,000 tokens.

## Google Antigravity

Set `DRAUGR_AGENT=antigravity` and run `dr-up`. Draugr adds the mixin in
`share/antigravity-kit` to the published workload
`docker.io/sbx/antigravity:latest`. The workload declares a Google
credential, a lifecycle of its own — it sets `modelProvider` for the
API-key path and registers the sandbox MCP gateway — and a network policy.
The mixin adds rules on top of that policy; a mixin can add rules but never
remove them. `sbx kit inspect` does not show a workload's capabilities, so
read `/var/log/sbx-kit-startup.log` in a mound for its startup commands and
`sbx policy inspect` for the composed rules. The program inside the mound
is `agy`.

### Signing in

`agy` signs in **inside the mound**. sbx stores OAuth tokens for `openai`
and `anthropic` only, so it cannot carry a Google account session the way
it carries a Claude one.

Run `dr-go`. `agy` starts with your terminal attached, prints a sign-in URL
and waits for a code. Open the URL in a browser, sign in, and paste the
code back. Your terminal is what makes that URL clickable, so do not pipe
the output of `dr-go`: a pipe removes both the link and the prompt, because
`agy` reads the code from standard input.

The session is a 0600 file at
`~/.gemini/antigravity-cli/antigravity-oauth-token-unified` in the mound.
The image has no keyring: no dbus, no `secret-tool`, no `/run/dbus`.

A sign-in survives `sbx stop` and a restart. It does not survive
`dr-up --recreate`, which replaces the mound's home, so `dr-up` carries it
over: it reads the sign-in before removing the mound and writes it back
into the new one. It prints `carrying the antigravity sign-in into the new
mound` when it does. Set [`DRAUGR_CRED_CARRY=off`](CONFIG.md) to stop that,
which is what you want if you are recreating in order to drop a session.

The value never reaches the host disk and is never an argument, so
`DRAUGR_DEBUG` does not print it. Draugr does not store the token: holding
a live OAuth token would make Draugr its keeper, and a mound can read the
obvious places it would go. A failed carry costs one sign-in and nothing
else, and `dr-up` continues.

The sign-in is **two** files, and the second is empty.
`antigravity-oauth-token-unified-session` holds nothing, but `agy` reports
that it is not signed in when it is missing, even beside a byte-identical
token. `installation_id` and `jetski_state.pbtxt` sit in the same directory
and are not part of it: removing each in turn left the session signed in.

### A Gemini API key instead

The account path spends the Antigravity plan you already have. A key is the
alternative and bills a Gemini API account instead, where the free tier
carries fewer models: Helium and Hydrogen are free, Neon and Carbon are
not.

```bash
sbx secret set -g google
```

`agy` needs the key in `GEMINI_API_KEY` **and** `modelProvider` set to
`gemini` in `~/.gemini/antigravity-cli/settings.json`. The key alone does
nothing. The published workload writes that setting itself, on every
container start, and Draugr's kit leaves it alone.

That condition is the point. sbx always sets `GEMINI_API_KEY`, and with
nothing bound its value is the sentinel `proxy-managed` — not empty, and
not a key. Writing the setting whenever the variable exists would let `agy`
start and then fail on every request. The workload reads
`SBX_CRED_GOOGLE_MODE`, which says `apikey` only once a key is bound, and
removes the setting again for any other value. It edits the file with `jq`,
so any other setting in it survives.

### Skills

`agy` reads `~/.agents/skills`, the same directory sbx mounts the shared
store at for Claude Code and Codex. sbx does not mount it for Antigravity:
a mound created for this agent has no `~/.agents` directory at all.

Draugr copies the skills in `share/skills` into that directory when you
attach, as it does for Hermes, and `agy` then lists them beside the skills
it ships and any a plugin installs. The copy carries a `.draugr-skill`
stamp, so Draugr replaces only what it placed and leaves anything you
installed by hand alone. `DR_SKILLS_MAX` caps the combined size, because
the files travel as command arguments.

Draugr does not mount the shared store for this agent, for two reasons.
sbx refuses a host mount that reaches its own state tree and answers
`overlaps Sandboxes configuration, data, state or credentials`; the setting
it suggests, `mounts.allowSensitiveState`, would open sbx's credentials to
every mount. And the store is writable by other agents, so copying it
whole would carry in files that never passed `dr-scan`. Skills you keep in
the shared store therefore reach Claude Code and Codex but not Antigravity.
A skill that travels inside a plugin does reach it, because `agy` installs
the plugin's skills with the plugin. See Plugins below.

### Plugins

Antigravity keeps no plugin library of its own. `agy plugin install` reads
a Claude Code package directory and converts it, so Draugr installs the
packages that `dr-plugin` already builds for Claude Code, and the
Antigravity side holds only your choice of which ones this agent gets:

```text
$DRAUGR_PLUGIN_STORE/seed                      the packages
$DRAUGR_PLUGIN_STORE/antigravity/library.json  which ones are enabled
```

So there is no second copy of a package and nothing to fetch for this
agent. That matters because a marketplace install needs an active sign-in,
and because nothing fetched is nothing to review.

The kit does not deny GitHub, and this paragraph used to say it did. The
kit's only denials are the updater host and `**.run.app`. Whether a mound
reaches GitHub is decided by the composed policy, and the published
workload allows `raw.githubusercontent.com` itself, which a mixin cannot
take away. Read the policy of the mound in front of you rather than this
page: the command is under
[What the kit blocks](#what-the-kit-blocks).

Choose plugins per agent, as you can for Codex:

```bash
dr-plugin list                                 # the library, and your choices
dr-plugin enable simple-english@simple-english
dr-plugin disable superpowers@superpowers-marketplace
dr-plugin sync                                 # after updating the library
dr-up && dr-go                                 # apply it
```

`add`, `update`, `remove` and `search` refuse here and name the command
that does the work: `DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>`.
One library serves every agent, so a plugin is fetched once.

At attach, Draugr runs `agy plugin install` for each enabled plugin and
`agy plugin uninstall` for each one you disabled. It records the version
and commit it installed in `~/.draugr/agy-plugins/<name>`, outside every
directory `agy` manages, and skips a plugin whose package has not changed.
That is worth doing: installing again is harmless and reports `replaced
existing installation`, but it took 0.5 s for a one-skill plugin and 2.7 s
for one with fourteen skills and a hook, while reading the installed list
takes 0.2 s once. A plugin you installed in the mound by hand has no such
record, so Draugr leaves it alone.

When the mount still shows an older library than the one you enabled from,
the startup file stops and tells you to run `dr-up --recreate`, rather than
install a package that is not the one recorded. It compares the commit the
mounted library records for the package against the commit you enabled,
because the package directory is named for the version: a fix published at
the same version looks identical from the outside. Getting this wrong was
worse than installing the old package once, because Draugr then recorded
the *requested* commit against the old files and every later attach found
the record already correct and skipped the update for good.

The record in `~/.draugr/agy-plugins/<name>` says Draugr installed the
plugin once. It does not say the plugin is still there, so Draugr checks
the installed list as well, and installs again when the list does not
answer. If `agy plugin list` fails, Draugr removes nothing at all and says
so: an empty list and a failed query mean different things, and treating
them alike would delete every record while the plugins stayed. If `agy
plugin uninstall` fails, Draugr keeps the record so the next attach tries
again, rather than forget a plugin that is still installed.

`dr-plugin disable` needs only your saved choice. The package can be gone
from the shared library — that is when you are most likely to want it off.

Two things to know. `agy` names a plugin from its manifest, not from the
identity you enable; the two agreed for every plugin tested, including one
that ships a Gemini manifest as well, and a mismatch is reported rather
than ignored. And a converted plugin can bring hooks, which run code in the
mound: `superpowers` installs fourteen skills and one hook, `superlite`
eleven skills, seven agents and one hook. The mound is the boundary, as it
is for Claude Code plugins.

`dr_agent_plugin_cache_var` and `dr_agent_plugin_seed_var` stay on the
defaults, because there is no variable to point `agy` at a library.
`ANTIGRAVITY_PLUGIN_CLI_CONFIG_DIR` exists in the binary and looks like the
one, but `install` and `list` ignore it and still write to
`~/.gemini/config`. That is why this agent cannot use the Claude Code path
in `dr-plugin`.

### Models

`DRAUGR_MODEL` names a model slug, which Draugr passes as `--model`. Run
`agy models` in the mound for the list your plan or key allows; the two
differ. A slug can carry a thinking level, as in `gemini-helium-xhigh`. An
unknown slug makes `agy` exit with an error rather than fall back.

`DRAUGR_MODEL_URL` sets `GOOGLE_GEMINI_BASE_URL`. That applies to the key
path only, because an account session always talks to Google.

### What the kit blocks

`agy` updates itself: the image carries an updater lock and a check
timestamp, and a sandbox with every host denied tried to reach a Cloud Run
updater. An agent that replaces its own binary makes the digest pin on the
image meaningless and can move configuration keys under a long-lived mound.

The kit denies two names, and these are the only two it denies:

```text
antigravity-cli-auto-updater-974169037036.us-central1.run.app
**.run.app
```

The project number in the first can change, which is why the second is
there as well. A deny beats an allow in schema v3, so this holds even
where the machine policy permits them — and it has to, because **the
workload allows its own updater**. The deny is the only thing that stops
it, and a live mound recorded it working:
`denied: rule "kit:<sandbox>:deny" matched … us-central1.run.app:443`.

Nothing else is denied. In particular the kit does not deny GitHub, and
the workload allows `raw.githubusercontent.com` itself.

The kit allows three hosts, each measured by denying everything for one
sandbox and reading `sbx policy log`: `play.googleapis.com` for the session
check, `oauth2.googleapis.com` for the authorization-code exchange, and
`generativelanguage.googleapis.com` for the Gemini API.

Those three are not the mound's whole reach. The workload brings a network
policy too, and a mixin cannot remove a rule, so the composed policy for a
live mound held **22 allow rules** — five names from the kit, the rest from
the workload, including `accounts.google.com`, `aicode.googleapis.com`,
`cloudcode-pa.googleapis.com`, `daily-cloudcode-pa.googleapis.com`,
`storage.googleapis.com`, `safebrowsing.googleapis.com`, `www.gstatic.com`,
`lh3.googleusercontent.com`, `raw.githubusercontent.com`,
`antigravity.google`, `antigravity.google.com` and
`antigravity-unleash.goog`. `antigravity.google` is the OAuth callback host
and the kit adds no rule for it, because your browser handles the callback
on the host — but the workload allows it, and the kit cannot close it.

Read what a given mound actually permits, rather than this list:

```bash
sbx policy ls
sbx policy inspect <the kit policy for that sandbox>
```

The workload runs `agy` with `--dangerously-skip-permissions` as its
default argument. The mound is the boundary that matters here, the same
reasoning Draugr applies to Claude, but it does mean the agent approves its
own tool calls inside that boundary.

### What the kit installs

The base is the Debian 13 hardened image, the same one Hermes uses, and it
leaves out the same tools. The kit installs the same set, so an agent finds
the same mound whichever of the two it is in:

```text
python3 python3-pip python3-venv xz-utils sqlite3 file patch zip
```

Debian manages the system Python, so use a virtual environment for Python
packages. `sqlite3` is there because every Antigravity conversation is a
SQLite database and `dr-mem` copies them without reading them.

The packages are fetched in the kit's install phase, when the image is
built rather than when a mound starts, so a mound takes no longer to start.
The network policy allows `deb.debian.org` and `dhi.io` for that phase
only, and the rule adds nothing at runtime: `dhi.io` answers 403 through
the proxy in a running mound. `deb.debian.org` answers 200 there, from the
machine-wide sbx policy rather than from this kit — a Claude mound with no
such kit answers 200 for it too. A kit must never deny `**.debian.org`: a
deny beats an allow, so it would break the install phase as well.

### Conversations

Antigravity has no memory feature. It keeps conversations, and nothing
else, so everything `dr-mem` moves for this agent is conversation content.
`dr-mem` says so when it exports, and prints the command that deletes the
export again.

The store is `~/.gemini/antigravity-cli`, one SQLite database per
conversation in `conversations/<id>.db` with `conversation_summaries.db`
beside them as the index. It cannot be moved: the binary carries
`GEMINI_HOME`, `ANTIGRAVITY_APP_DATA_DIR`, `ANTIGRAVITY_GEMINI_DIR` and
`ANTIGRAVITY_MEDIA_CAS_DIR`, and a prompt run with each of them pointing at
an empty directory still wrote to the default home.

What travels, relative to `~/.gemini`:

```text
antigravity-cli/conversations/            one database for each conversation
antigravity-cli/conversation_summaries.db the index, with its -wal log
antigravity-cli/media_cas/                images and other media a conversation used
antigravity-cli/cache/
  last_conversations.json                 the conversation --continue resumes
  conversation_metadata.json              each conversation's summary and preview
  agent_view_working_set.json             the conversations Agent View opens
config/projects/<id>.json                 the project each conversation names
```

The transfer is based at `~/.gemini`, one level above the store, because of
that last line. Every conversation belongs to a project, and the record of
the project is a sibling of the store rather than part of it. Without it
`agy` resumes the conversation, answers, and then reports `Invalid
Project`, telling you to `/fork` into a new one; it does not write the
record again by itself. The records are copied one file at a time rather
than as a directory, so a project you made in the mound with `/fork`
survives an import that predates it. That last line is a glob, so those
names come from the file system rather than from Draugr: the selection
splits on line breaks alone and expands no pattern, so a record named
`two words.json` travels whole. The two directories on the way to it,
`config` and `config/projects`, are tested for being links on both sides
of a transfer, because a link at either would send a copy out of the tree.

`DRAUGR_MEM_TRANSCRIPTS=off` is refused for this agent rather than obeyed.
Antigravity has no memory to keep once the conversations are left out, so
`off` would transfer nothing, `dr-mem check` would then report the mound
as fully exported while it still held every conversation, and `dr-rm`
would delete them without its warning. To keep conversations off the host,
set `DRAUGR_MEM_SYNC=manual`, which still warns about unexported work, or
`DRAUGR_MEM_SYNC=off`. `newest` is accepted and does what `all` does,
because every conversation shares one index and one summary database.

Everything else is this mound's own and stays behind: the sign-in,
`installation_id`, `jetski_state.pbtxt`, `settings.json`, `config/config.json`,
`config/mcp_config.json`, the plugins, the MCP gateway cache, logs, crash
reports, presence locks and the updater. `config/` holds the project records
**and** the plugins, and only the projects travel, because `dr-plugin`
installs the plugins at attach and an import that replaced them would undo
what you enabled. `cache/default_project_id.txt` stays too: which project
the mound opens by default is its own choice, and each conversation carries
its own project id.
`implicit/` stays too; it holds one encrypted file per installation rather
than per conversation, and its name appears in no database and in no log.
`-shm` files stay behind because SQLite builds them again, and an old one
is worse than none.

Both databases use write-ahead logging, so a copy taken while a connection
is open can miss the newest writes. `dr-mem` refuses while `agy` runs and
names what to stop. A **shared CLI server** counts as running even with no
window open: `--server`, `--hub` and Remote Control all start one, and it
runs as `agy server run`. Stop it with `agy server stop` in the mound, or
stop the mound.

Three records key a conversation to the directory it ran in:
`workspace_uris` and `app_data_dir` in the index, the same URI inside each
conversation database, and `cache/last_conversations.json`, which maps a
directory to its last conversation. Draugr copies them and does not rewrite
them. The kit does install `sqlite3`, so rewriting them is possible rather
than impossible, but it would mean editing an agent's live databases, and
no command asks for it. So an export and an import work for the same
project, and a project that moves orphans its conversations, exactly as
Codex does.

### What is not supported

`dr-mem import --from-host` has nothing to read. An Antigravity store on
your host holds conversations for every directory you have opened, keyed
inside the databases, and Draugr cannot select one project's conversations
out of it. Use `dr-mem import --source` with a directory that holds
conversations for this project.

`DRAUGR_MODEL_FAST` does nothing here. Draugr uses one model for the whole
session and says so rather than selecting a second one silently.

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

### Results on sbx 0.57.0

The earlier tables identify the versions that first produced each result.
These tests used sbx 0.57.0.

| Feature | Result on 0.57.0 |
|---|---|
| SSH environment | The proxy ignores `AcceptEnv`. `SendEnv` passed no variables. The mound kept its own `LANG=C.UTF-8` |
| `ls --json` | Returns an array |
| `create -q` | Still unavailable |
| Shared skills | `--skills` defaults to `readonly`. The store is read-only. The directory that contains its links stays writable |
| `ip` | Available at `/usr/sbin/ip` |
| `kit add` | Adds a kit and warns that the command is deprecated. A future release will accept kits only at creation |
| Copy a directory with a symbolic link out of a mound | Windows refused to create the link. The message included `symlinkat … A required privilege is not held by the client` |
| Copy the same directory with `-L` | Succeeded and wrote the link target as a regular file. Earlier tests returned HTTP 500 |
| Git in clone mode | Since 0.54, `/sandbox/<name>` replaces `git://127.0.0.1:<port>`. Git uses `remote.<name>.uploadpack` to run `sbx upload-pack` through the daemon socket. `dr-doctor` reads both the URL and the command |
| Published ports | Version 0.54 added `sbx port ls`, `publish` and `unpublish`. `sbx ports` prints a warning. `dr-ports` requires the new commands |
| Windows and WSL paths | Version 0.56 added a confirmation prompt. With a Windows workspace and a `\\wsl.localhost\...` kit path, `sbx create --no-input` returned 0. If sbx needs an answer, it stops and prints a command |
| Host directories | sbx rejects mounts that overlap its configuration, data, state or credentials. The error names `mounts.allowSensitiveState`. The test did not affect Draugr's mounts |

The test account lacked permission to create a symbolic link on `C:`.
This prevented a repeat test of copying a directory with a link into
the mound.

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
