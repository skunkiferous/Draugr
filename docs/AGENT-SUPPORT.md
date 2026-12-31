# Agent support

Draugr runs Claude Code and Codex through the same workflow. Each adapter
handles the agent's own arguments, state, sign-in advice, model providers,
and plugins. Git, data review, mounts, ports, dependencies, and Forge
transport are shared. Other sbx agents can use those shared features.

The `hermes-local` adapter runs Hermes Agent with a model on your machine.
It supports fewer features than Claude Code and Codex. You need no
account.
[Hermes Agent on a local model](#hermes-agent-on-a-local-model)

The [Google Antigravity](#google-antigravity) adapter runs `agy`.
You sign in to your Google account inside the mound.

| Capability | Claude Code | Codex |
|---|---|---|
| Create, attach, shell, and suspend/resume through SSH | Shared workflow | Shared workflow |
| Native arguments and per-agent defaults | Supported | Supported, including model and reasoning settings |
| Continue on first use | Drops `--continue` only on known absence | Drops ordinary `resume --last` only on known absence |
| Memory transfer | Project memory directory, and the conversation that `DRAUGR_MEM_TRANSCRIPTS` selects | Snapshot of memories, transcripts, indexes, and selected databases while Codex is idle. With `DRAUGR_MEM_TRANSCRIPTS=off`, sessions, the index and thread history stay in the mound. |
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

By default, a format-2 export includes `memories/`, `memories_v2/`,
`sessions/`, `archived_sessions/`, `session_index.jsonl` and `history.jsonl`.
It also copies the SQLite databases and their write-ahead logs (WAL files).
The database names start with `state_`, `thread_history_`, `memories_`,
`goals_` or `queue_` and end in `.sqlite`.

The export excludes shared memory indexes, application logs, credentials,
configuration, plugin caches and connection secrets. Draugr rejects
links and special files before it stages or uploads selected files.

To exclude conversations from new exports, set `DRAUGR_MEM_TRANSCRIPTS=off`.
Draugr leaves `sessions/`, `archived_sessions/`, `session_index.jsonl`,
`history.jsonl` and the thread history databases and logs in the mound.
An import still restores all files from an earlier export.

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

Set `DRAUGR_AGENT=antigravity` in your project configuration. Run `dr-up`.

Draugr starts with the published workload `docker.io/sbx/antigravity:latest`.
The workload supplies the agent (`agy`), a Google credential and a network
policy. At startup, it configures the Gemini API and registers the sandbox
MCP gateway.

Draugr adds a mixin, a kit that extends the workload.
`share/antigravity-kit/spec.yaml` installs extra tools and adds network
rules. A mixin cannot remove rules from the workload.

`sbx kit inspect` omits the capabilities of the workload. To see the
startup commands, read `/var/log/sbx-kit-startup.log` inside the mound.

### Signing in

Run `dr-go` in your terminal. Do not pipe its output to another command.
A pipe hides the sign-in link and prompt. `agy` reads the code from
standard input.

1. In your browser, open the URL that `agy` prints.
2. Sign in to your Google account.
3. Paste the code into the terminal that runs `dr-go`.

sbx stores OAuth tokens only for `openai` and `anthropic`.
Antigravity saves your Google session inside the mound. The image has no
keyring service, `secret-tool` or `/run/dbus`.

The session needs two files in `~/.gemini/antigravity-cli/`.
`antigravity-oauth-token-unified` holds the token with permissions `0600`.
`antigravity-oauth-token-unified-session` is empty. Without this file,
`agy` reports that you need to sign in again, even if the token is valid.

You stay signed in after `sbx stop` and a restart. By default,
`dr-up --recreate` copies both files before it replaces the home directory.
It restores them in the new mound. Draugr keeps the token in memory
during the transfer. It never writes the token to the host disk or
passes it as a command argument. `DRAUGR_DEBUG` does not print it.

If you want to start without the old session, set `DRAUGR_CRED_CARRY=off`
before you run `dr-up --recreate`. This does not revoke the session.
If someone else has the token, revoke the session with Google.

During the copy, `dr-up` prints
`carrying the antigravity sign-in into the new mound`. If the restore
fails, `dr-up` warns you and continues. Sign in again with `dr-go`.
Tests showed that the session still worked after removal of
`installation_id` and `jetski_state.pbtxt`.

### A Gemini API key instead

When you sign in with a Google account, you use your Antigravity plan.
If you use an API key, Google bills your Gemini API account.
The free API tier includes Helium and Hydrogen. Neon and Carbon require
a paid plan.

To use an API key, run this command on the host.

```bash
sbx secret set -g google
```

`agy` needs both the key in `GEMINI_API_KEY` and `modelProvider` set to
`gemini` in `~/.gemini/antigravity-cli/settings.json`. Without a key, sbx
sets `GEMINI_API_KEY` to the placeholder `proxy-managed`. If you force
`modelProvider` to `gemini` with this placeholder, every request fails.

At each start, the workload sets `modelProvider` to `gemini` only when
`SBX_CRED_GOOGLE_MODE` is `apikey`. Otherwise, it removes `modelProvider`.
It uses `jq` to preserve the rest of the file.

### Skills

`agy` reads `~/.agents/skills`. sbx mounts the shared skills store there
for Codex and at `~/.claude/skills` for Claude Code. A new Antigravity
mound has no `~/.agents` directory.

When you attach, Draugr copies the skills from `share/skills` into
`~/.agents/skills`. `agy` lists these skills alongside its own skills and
those from plugins. Draugr marks each copy with `.draugr-skill`.
If a skill with the same name lacks this marker, Draugr leaves it alone.
`DR_SKILLS_MAX` limits the total size because Draugr sends the files as
command arguments.

sbx rejects mounts that include its state directory with the message
`overlaps Sandboxes configuration, data, state or credentials`.
Do not enable `mounts.allowSensitiveState` to mount the shared store.
This can expose sbx credentials through other mounts.

On older mounts, other agents can write to the shared store. Copying the
entire store can bring in files that bypassed `dr-scan`. To give
Antigravity a skill from a plugin, enable the plugin.

### Plugins

`agy plugin install` converts Claude Code packages. Antigravity uses the
packages that `dr-plugin` already builds for Claude Code. This avoids
duplicate downloads and the sign-in that a marketplace install requires.

```text
$DRAUGR_PLUGIN_STORE/seed                      shared packages
$DRAUGR_PLUGIN_STORE/antigravity/library.json  your choices for Antigravity
```

A plugin can install hooks that run code inside the mound. In tests,
`superpowers` installed 14 skills and one hook. `superlite` installed 11
skills, seven agents and one hook.

The mound is the boundary, the same as for Claude Code plugins. Draugr
does not restrict what a plugin does once it is inside one. Judge a
plugin by what it could do to that mound and to the files you mount into
it, not by the fact that it carries a hook.

A hook written in JavaScript needs `node`, which no agent image carries.
Draugr adds the Node kit by itself for Claude, Antigravity and Codex, so
these hooks run. Hooks written in Python have always worked. Hermes does
not get the kit, so a catalog plugin whose hook calls `node` would fail
there.
[The Node kit](CONFIG.md#draugr_node_auto)

Use `dr-plugin list` to see available packages. Only Hermes supports
`dr-plugin search`. Use the Claude adapter for `add`, `update` and `remove`.
For example, to add a package, run
`DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>`.

In an Antigravity project, choose which plugins to install.

```bash
dr-plugin list                                 # Show packages and your choices.
dr-plugin enable simple-english@simple-english
dr-plugin disable superpowers@superpowers-marketplace
dr-plugin sync                                 # Refresh plugin versions.
dr-up && dr-go                                 # Apply the changes.
```

`dr-plugin disable` uses your saved choice. It works even if the package
is gone from the shared library.

When you attach, Draugr runs `agy plugin install` for enabled plugins and
`agy plugin uninstall` for plugins you disabled. It saves the version
and commit in `~/.draugr/agy-plugins/<name>`, outside the directories
that `agy` manages. Draugr leaves plugins without a record alone during
removal.

A package directory uses the version as its name. Two commits can share
one version. If the mounted library still lists an older commit,
Draugr stops before installation. Run `dr-up --recreate` to mount the
current library.

Draugr stops because the alternative is permanent. An earlier version
installed the older files and then saved the commit it had asked for.
Every later attach compared those two values, found them equal, and
skipped the package. A fix published at the same version never arrived.

Draugr skips installation only if the record matches and `agy plugin list`
shows the plugin. In tests, listing plugins took 0.2 seconds.
Reinstallation reported `replaced existing installation` and took
0.5 seconds for one skill or 2.7 seconds for 14 skills and a hook.

If `agy plugin list` fails, Draugr retries installation and skips removals
while the list remains unavailable. If `agy plugin uninstall` fails,
Draugr keeps the record and tries again the next time you attach.

`agy` reads the plugin name from its manifest, the file that describes
the package. Draugr reports a name mismatch. In tests, every name matched,
even for a package with a Gemini manifest.

`agy plugin install` and `agy plugin list` ignore
`ANTIGRAVITY_PLUGIN_CLI_CONFIG_DIR` and still use `~/.gemini/config`.
The adapter keeps the defaults for `dr_agent_plugin_cache_var` and
`dr_agent_plugin_seed_var` because no variable selects the library.

### Models

Run `agy models` in the mound to see which models your plan or key allows.
The lists can differ. Set `DRAUGR_MODEL` to a model name from the list.
The name can include a thinking level, as in `gemini-helium-xhigh`.
Draugr passes the name to `agy` with `--model`. If `agy` does not
recognize the name, it exits with an error.

If you use an API key, `DRAUGR_MODEL_URL` sets the server address in
`GOOGLE_GEMINI_BASE_URL`. An account session always connects to Google.

### What the kit blocks

The workload allows `agy` to update itself. An update can change the
program and its configuration even if you keep the same image.
The image includes an updater lock and a timestamp for the last update
request. In a sandbox that blocked all hosts, `agy` tried to reach the
Cloud Run updater.

The kit blocks only these two names.

```text
antigravity-cli-auto-updater-974169037036.us-central1.run.app
**.run.app
```

The second rule covers changes to the project number in the first name.
In schema v3, a deny rule takes priority over an allow rule, even if the
machine policy allows the host. A test mound logged
`denied: rule "kit:<sandbox>:deny" matched … us-central1.run.app:443`.

The kit adds three allow rules for a running mound. Tests identified them
with `sbx policy log` while the sandbox blocked all hosts.

| Host | Purpose |
| --- | --- |
| `play.googleapis.com` | Confirm that the account session is active |
| `oauth2.googleapis.com` | Exchange the sign-in code for a token |
| `generativelanguage.googleapis.com` | Use the Gemini API with a key |

The combined policy in a test mound had 22 allow rules. The kit supplied
five names, including two for installation. The workload supplied the
rest. These included `accounts.google.com`, `aicode.googleapis.com`,
`cloudcode-pa.googleapis.com` and `daily-cloudcode-pa.googleapis.com`.
It also allowed `storage.googleapis.com`, `safebrowsing.googleapis.com`,
`www.gstatic.com`, `lh3.googleusercontent.com`, `antigravity.google`,
`antigravity.google.com` and `antigravity-unleash.goog`.

The kit does not block GitHub. The workload allows
`raw.githubusercontent.com`. It also allows `antigravity.google`, even
though the browser on your host handles the OAuth callback there.

To see which hosts your mound can reach, find its kit policy and inspect it.

```bash
sbx policy ls
sbx policy inspect <the kit policy for that sandbox>
```

The workload starts `agy` with `--dangerously-skip-permissions` by
default. The agent approves its own tool calls inside the mound. The
mound is the boundary, the same reasoning Draugr applies to Claude.

### What the kit installs

The hardened Debian 13 image includes Git, `gh`, `curl`, `jq`, `rg`, Vim,
Make, `less`, `tree`, `rsync` and `unzip`. The kit adds the same tools as
the `hermes-local` kit when it builds the image. Installation adds no
time to mound startup.

```text
python3 python3-pip python3-venv xz-utils sqlite3 file patch zip
```

Use a virtual environment for Python packages. Debian manages the system
Python, so `pip` refuses to install packages there.

Antigravity stores each conversation in a SQLite database. `dr-mem` copies
the databases without reading their contents. Use `sqlite3` to inspect them.

The kit allows `deb.debian.org` and `dhi.io` only during installation.
In a running test mound, the proxy returned HTTP 403 for `dhi.io`.
The machine policy allowed `deb.debian.org`, which returned HTTP 200 in
both this mound and a Claude mound without the kit.

Do not block `**.debian.org` in a kit. A deny rule overrides the install
rule and prevents `apt` from downloading packages.

### Conversations

Antigravity saves conversations and has no separate memory feature.
By default, `dr-mem` exports every conversation. It prints a command
that deletes the conversation files from the current and previous exports.

Antigravity uses a shared index, so `newest` works the same as `all`.
Draugr rejects `DRAUGR_MEM_TRANSCRIPTS=off`.
An empty export can make `dr-mem check` report that all work is safe.
Then `dr-rm` can delete conversations without warning.

To prevent automatic exports, set `DRAUGR_MEM_SYNC=manual`. Draugr still
warns you about work you did not export. To turn off transfers and that
warning, set `DRAUGR_MEM_SYNC=off`.

The store is in `~/.gemini/antigravity-cli`. Tests set `GEMINI_HOME`,
`ANTIGRAVITY_APP_DATA_DIR`, `ANTIGRAVITY_GEMINI_DIR` and
`ANTIGRAVITY_MEDIA_CAS_DIR` to empty directories in turn.
`agy` still wrote to the default location.

`dr-mem` copies these paths relative to `~/.gemini`.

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

Each conversation refers to a project in `config/projects`, outside
`antigravity-cli`. Without the record, `agy` can resume and answer a
prompt but then reports `Invalid Project`. It suggests `/fork` and
does not recreate the missing record.

Draugr copies each project record separately. This preserves projects
that you created with `/fork` after the export. Draugr splits the list
only at line breaks and treats names such as `two words.json` literally.
It rejects symbolic links at `config` and `config/projects` on both sides
of the transfer. A link can redirect the copy outside the intended directory.

Draugr copies only project records from `config/`. The mound keeps its plugins,
`config/config.json` and `config/mcp_config.json`. This preserves the
plugins that `dr-plugin` installs when you attach.

The sign-in, `installation_id`, `jetski_state.pbtxt` and `settings.json`
stay in the mound. So do the MCP gateway cache, logs, crash reports,
presence locks and updater. `cache/default_project_id.txt` selects the
default project for this mound. Each conversation already has a project ID.
`implicit/` holds one encrypted file per installation. Tests found no
reference to its name in the databases or logs.

SQLite writes recent changes to a separate log before it updates the
database. Draugr copies the `-wal` log. SQLite rebuilds the `-shm` file.
A copy can miss recent changes while the database is open.

Stop `agy` before you transfer conversations. `dr-mem` refuses the transfer
while `agy` runs. The shared CLI server can run as `agy server run` even
with no window open. `--server`, `--hub` and Remote Control start this
server. Run `agy server stop` in the mound or stop the mound.

Keep the same project path when you import. The index stores the path in
`workspace_uris` and `app_data_dir`. Each conversation database also
stores the directory URI. `cache/last_conversations.json` maps each
directory to its last conversation. Draugr copies these records without
editing the databases. If you move the project, `agy` loses the link to
its conversations.

### What is not supported

`dr-mem import --from-host` does not support Antigravity. The host store
includes conversations from every directory you opened. Draugr cannot
select one project from those databases. Use `dr-mem import --source`
with a directory that holds conversations for this project.

Antigravity uses one model for the entire session. If you select a
different model with `DRAUGR_MODEL_FAST`, Draugr warns you and ignores it.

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
