# Claude Code plugins

The tests in this guide used sbx 0.37.1 and Claude Code 2.1.246.
Current built-in sbx agents use v3 kits. `dr-plugin kit` selects that
format for current installations. Review and update older generated kits
and project mixins before you combine them with v3 agents.
[Agent support and compatibility](AGENT-SUPPORT.md)

A Claude Code plugin is a directory with a `.claude-plugin/plugin.json`
manifest. It can contain `skills/`, `commands/`, `agents/`, `hooks/`,
`.mcp.json`, `.lsp.json`, and `bin/`.
A marketplace is a repository with a `.claude-plugin/marketplace.json`
file that lists plugins. Register the marketplace before you install a
plugin from it.

The tests started with an empty plugin library in the mound. A seed is
a prepared copy of the plugin library. Claude Code reads it on startup
to register marketplaces. Each mound still needs its own plugin installs.
[What a seed actually saves](#what-a-seed-actually-saves)

## The short version: `dr-plugin`

```bash
DRAUGR_PLUGIN_STORE="/mnt/c/Code/claude-plugins"     # in ~/.config/draugr/config
```

```bash
dr-plugin                              # what the library holds, and what is missing to use it
dr-plugin add anthropics/claude-code   # register the marketplace, install, enable
dr-plugin update                       # refresh catalogues and plugins
dr-plugin clean                        # drop superseded versions, which nothing else reaps
dr-plugin remove <plugin>@<mkt>        # uninstall, deregister, disable, reclaim the space
dr-plugin rollback                     # swap back to the previous library
```

Give `add` a marketplace repository. The command registers the marketplace
and installs plugins from it. If you omit plugin names, it installs every
plugin in the marketplace. If you supply names, it installs those plugins.

```bash
dr-plugin add obra/superpowers                     # every plugin it lists
dr-plugin add obra/superpowers superpowers         # only that one
dr-plugin add anthropics/claude-code a b c         # only those three
```

`dr-plugin` reads the marketplace name from the repository. For example,
`obra/superpowers` registers as `superpowers-marketplace`. Give the plugin
name without the marketplace suffix. Draugr adds the suffix.

If you run `add` again with only the same repository, it reads the registered
name and reports what is installed and enabled. Use `dr-plugin update` to
refresh the installed plugins.

Run `dr-plugin` with no arguments to see the settings the mound needs.
If a setting is missing, the command prints the line to add.

Draugr uses a temporary mound for plugin installs, updates, and removals.
The host mounts the result read-only in other mounds. Draugr works on a copy
and publishes it when the operation succeeds. It keeps the previous copy
as `seed.old`.

`sbx cp` extracts a tar archive. It merges directories and replaces files of
the same name. Copying a rebuilt library over an old one leaves obsolete files
in place. `dr-plugin` replaces the library directory when the new copy is ready.

## Why plugins are a different problem from skills

A skill supplies instructions. A plugin can run code. Hooks can run when a
session starts or a tool finishes. MCP servers run as separate processes.
The Bash tool adds `bin/` to `PATH`.

A plugin with a `package.json` gets no dependency installation in a Draugr
mound. An earlier version of this page said installation runs
`npm ci --ignore-scripts`; that step has never run here. No agent image
carries `npm`, and `dr-plugin` builds in a mound made from the same image
with no kits applied. Draugr's Node kit installs `nodejs` so that hooks
written in JavaScript can run, and Debian packages `npm` separately, so the
kit does not supply it either. A plugin that needs its dependencies must
bring them with it.
[The Node kit](CONFIG.md#draugr_node_auto)

Run installation in a mound. Keep any host copy as files for the mound to
read. The next sections describe how to keep plugins after `dr-rm` without
running their code on Windows. The shared skills store was writable from
mounds that older versions of sbx created.
[Safety model](SECURITY.md#trap-2--the-skills-store-is-a-writable-door-out)

## Where a plugin lives inside a mound

Claude Code keeps its plugin library in `~/.claude/plugins/`:

```text
known_marketplaces.json                      the catalogues you have registered
marketplaces/<name>/                         each catalogue, cloned
cache/<marketplace>/<plugin>/<version>/      the plugin itself
data/<plugin-id>/                            per-plugin state, including .credentials.json
```

Claude Code writes to the mound's root filesystem, which holds the agent's sign-in.

| | |
|---|---|
| Stays after `dr-stop` and the next `dr-up` | Yes |
| Stays after `dr-rm` | No |
| Shared with your other mounds | No |
| Reachable from the host | No |

`~/.claude/projects` and `~/.claude/sessions` use disk images for each sandbox.
`~/.claude/skills` uses a host directory that the mounds share.
[Shared skills safety](SECURITY.md#trap-2--the-skills-store-is-a-writable-door-out)

## The five options

Each option runs the plugin code in the mound.

| | Reach | Stays after `dr-rm` | Host stores it | Writable from a mound | Cost for each extra plugin |
|---|---|---|---|---|---|
| 1. Install in the mound | one mound | no | nothing | n/a | one command, for each mound |
| 2. Kit `commands.install` | each mound of one repo | yes, installs again | nothing | no | two lines in the kit |
| 3. `--plugin-dir` | where you set it | yes | inert files | **no** | a clone **and** a flag |
| 4. Seed directory | each mound | the content, yes | inert files | **no** | one command, and an install in each mound |
| 5. Shared skills store | each mound, each agent | yes | inert files | yes on older mounds | a clone |

See [the seed setup](#option-4-in-detail-a-seed-directory) for option 4.

### 1. Install it in the mound

```bash
dr-shell -- claude plugin marketplace add anthropics/claude-code
dr-shell -- claude plugin install commit-commands@claude-code-plugins -y
```

If you run `claude plugin install` in a terminal, pass `-y` to skip the prompt.
The machine-wide sbx rules allow `github.com` for the clone. To make sure that
your machine allows it, run `dr-policy --check github.com`.

> ### `dr-shell --` takes a command, not a command *line*
>
> Draugr passes each word after `--` as a separate argument. It uses
> `printf '%q'` to quote each one for the mound shell. If you put a full
> command in quotes, the shell receives it as one word.
>
> ```bash
> dr-shell -- "claude plugin list"          # one word; "command not found"
> dr-shell -- "FOO=/tmp/seed claude plugin list"   # a variable assignment. Exit 0, silence
> ```
>
> In the second example Bash treats the whole word as an assignment. The shell
> sets the variable and exits with status 0 without running the plugin command.
> Pass the arguments separately. To set a variable, use `env`.
>
> ```bash
> dr-shell -- env FOO=/home/agent/seed claude plugin list
> ```
>
> `env` runs the command directly. Use absolute mound paths because it does
> not expand `~`.

Use this option to try a plugin in one mound. `dr-rm` removes the installation.

### 2. Bake it into the kit

Add the same two commands to `.draugr/kit/spec.yaml` under `commands.install`.
Each new mound for the repository then installs the plugin.

```yaml
commands:
  install:
    - command: "env HOME=/home/agent claude plugin marketplace add anthropics/claude-code"
      user: "1000"
      description: Register the demo marketplace
    - command: "env HOME=/home/agent claude plugin install commit-commands@claude-code-plugins -y"
      user: "1000"
      description: Install the commit-commands plugin
```

`user: "1000"` runs installation as the agent user. Set `HOME` explicitly
because the kit commands run outside a login shell.

Commit the kit if collaborators need the plugin. Their clones will carry the
install commands. Review the third-party code as you would other dependencies.

### 3. `--plugin-dir`, off a read-only mount

Claude Code can load a plugin directly from its directory. Clone the plugin.
Mount the directory read-only. Add its path to the agent arguments.

```bash
DRAUGR_MOUNTS="/mnt/c/Code/claude-plugins:ro"
DRAUGR_AGENT_ARGS_CLAUDE="--plugin-dir /c/Code/claude-plugins/commit-commands"
```

`C:\Code\claude-plugins` on Windows appears as `/c/Code/claude-plugins` in the
mound. Give one `--plugin-dir` flag per plugin. Update the agent arguments
each time you add another. The flag can also point to a plugin inside a seed.
[Mount configuration](CONFIG.md#draugr_mounts) · [Load a plugin from the seed](#follow-up---plugin-dir-pointed-straight-at-the-seed)

### 4. A seed directory

Mount the host directory that holds your plugin library read-only in each mound.
To add a plugin, update the seed. Claude Code reads the marketplace entries at
session start. Each mound can use a kit from option 2 to install the plugins.

Apply the mount and seed path machine-wide. Set
`DRAUGR_AGENT_ARGS_CLAUDE` for the arguments that only Claude Code reads.
[Agent arguments](CONFIG.md#draugr_agent_args_agent) · [Seed configuration](#the-configuration)

### 5. The shared skills store

Claude Code mounts the shared skills store at `~/.claude/skills`. It can
load a plugin directory as `<name>@skills-dir` without a marketplace or an
install step. The host copy stays after `dr-rm` and reaches other mounds.

Older mounds can mount this store read-write. A mound can then change a
plugin hook and another mound can run that copy later. Use
`dr-skills diff` to review changes and `dr-skills accept` to record the
contents. Use a read-only seed directory when a writable store would let
other mounds change the plugin. sbx 0.53 uses a read-only mount for new
mounds.
[Shared skills safety](SECURITY.md#trap-2--the-skills-store-is-a-writable-door-out)

Codex mounds can also read files from this shared store. Codex does not
load Claude Code plugins from it.

---

## Option 4 in detail: a seed directory

A plugin seed is a prepared copy of the `~/.claude/plugins` library. Claude
Code reads it at session start to register the marketplaces and find their
cached files. It leaves the seed unchanged.

Build the seed in a temporary mound. Copy the files out and mount them
read-only in the mounds that need them.

### The layout

```text
C:\Code\claude-plugins\
├── seed\                        ← CLAUDE_CODE_PLUGIN_SEED_DIR
│   ├── known_marketplaces.json
│   ├── marketplaces\<name>\…
│   └── cache\<marketplace>\<plugin>\<version>\…
└── settings.json                ← which of them are switched on
```

Claude Code reads the three entries shown under `seed\`.

### Building it, inside a mound

Use a repository that has a mound. Set the plugin cache to a build directory
inside it. Install the plugins that you want. Copy the result to the host.
The seed serves all mounds on this machine.

```bash
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin marketplace add anthropics/claude-code
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin install commit-commands@claude-code-plugins -y

dr-shell -- ls -la /home/agent/seed            # confirm it exists before copying
mkdir -p /mnt/c/Code/claude-plugins
dr-cp -L --raw /home/agent/seed /mnt/c/Code/claude-plugins
```

### Why `-L`

A symbolic link is a file that points to another path. The `superpowers` plugin
uses one for `AGENTS.md`, which points to `CLAUDE.md`. A copy without `-L` can
fail on that link.

```text
ERROR: extract to C:\Code\claude-plugins: symlink CLAUDE.md
       …\superpowers\6.3.0\AGENTS.md: A required privilege is not held by the client.
```

Windows requires `SeCreateSymbolicLinkPrivilege` to create a symbolic link on
NTFS. A normal account needs Developer Mode to create one. If a copy fails,
remove the partial seed before you try again. Mount only a complete seed.

On sbx 0.37.1, `sbx cp -L` followed links throughout the directory. A test copied
2262 files from three marketplaces. It wrote `AGENTS.md` as an 8873-byte regular
file. `cp -L` and `docker cp -L` follow a link named as the source.

> The tests on sbx 0.53.0 tried links at the start and end of the copy, and
> inside a subdirectory.
>
> - Into the mound, sbx left out each link, copied the other files, and
>   exited with status 0. It wrote `Can't add file …\mlink to tar: unknown file mode`
>   to stderr. Windows junctions behaved the same way. `-L` gave the same result.
> - Out of the mound, sbx exited with status 1 and reported
>   `symlinkat …: A required privilege is not held by the client`. The partial
>   copies contained four files in one test, one in another, and none in a third.
>   A named pipe gave `Object Name not found.`. A name with a control character
>   gave `The filename, directory name, or volume label syntax is incorrect.`.
>   `-L` on such a tree gave `500 Internal Server Error: failed to archive`
>   and copied nothing.
>
> `dr-cp` warns before a copy with links. Use `dr-cp --verify` to compare the
> files on both sides after the copy.
>
> On sbx 0.57.0, the copy still fails with the same `symlinkat` message.
> With `-L`, sbx copies the directory and writes each link target as a
> regular file. It no longer returns HTTP 500.

When `-L` works, the plugin gets the contents of `CLAUDE.md` at both paths.
Use this flag only if you want to replace links with copies of their targets.

The clone, `npm ci`, and plugin install steps run inside the temporary mound.
The host receives the resulting directory. Before copying it, use the `ls`
command above to make sure that it contains `known_marketplaces.json`,
`marketplaces/`, and `cache/`. If any are missing, read the install output.
`dr-cp` reports `path not found in container` if the install leaves no build path.

Build under `/home/agent`. That directory stays between stops and starts.
`dr-cp` can restart the mound before the copy. A build in `/tmp` can disappear.

Build on the mound's root filesystem. A test on a mounted Windows directory
cloned a Git repository but could not rename that clone.

```text
git clone -q https://github.com/… X   →  clone: OK
mv X Y                                →  mv: cannot move 'X' to 'Y': Permission denied
```

The same mount let the test rename a plain directory. Both renames worked on
the mound's root filesystem. `claude plugin marketplace add` clones to a
temporary name and then renames it. That rename fails on the Windows mount.
`uninstall` can still remove files there. `dr-plugin` builds in
`/home/agent/seed` and then copies the result with `cp -a`.

If the copy destination already exists, `sbx cp` puts the source directory inside
it, as `docker cp` does. The example creates `claude-plugins\seed\`.

The test seed also contained `installed_plugins.json` and `.last_inuse_sweep`.
The seed loader reads only `known_marketplaces.json`, `marketplaces/`, and
`cache/`. The test build did not create `data/`.

> Do not build the seed with `cp -r ~/.claude/plugins`. A plugin can save
> credentials in `data/<plugin-id>/`, including `.credentials.json`. A copy
> of that directory would share the credentials with every mound that reads
> the seed. If you build with `CLAUDE_CODE_PLUGIN_CACHE_DIR`, use a fresh build
> directory. If you copy by hand, copy only the three entries listed above.

If you also run Claude Code on Windows, leave `CLAUDE_CODE_PLUGIN_SEED_DIR`
unset on Windows. The host then stores the plugin files for the mound.

### Available is not enabled

Use `enabledPlugins` to select which installed plugins Claude Code loads. If
the plugin's marketplace is in the seed, Claude Code can use the cached copy.
Set the values in `settings.json` beside the seed.

```json
{
  "enabledPlugins": {
    "commit-commands@claude-code-plugins": true
  }
}
```

Use identifiers in the form `<plugin-name>@<marketplace-name>`. Pass the path
to the file with `--settings`. It overrides the keys that it names and leaves
omitted keys to the user and project configuration.

You can also put plugin configuration such as `"outputStyle": "<plugin>:<style>"`
in that file. Settings in the mound's `~/.claude/settings.json` disappear on
`dr-rm`. The host file serves every mound that uses it.

In a test with an empty library, Claude Code registered all three marketplaces.
It still listed zero installed plugins.

```text
known_marketplaces.json    839 bytes     <- all three, from the seed
installed_plugins.json     {"plugins": {}}
$ claude plugin list
No plugins installed.
```

Since v2.1.195, Claude Code requires an install before it loads a plugin
from an external marketplace. After installation, the test passed the same
settings file and `claude plugin list` showed `✔ enabled` for each plugin.

### What a seed actually saves

| Operation | Where it happens |
|---|---|
| Register marketplaces | Claude Code reads the URLs from the seed at startup |
| Install plugins | Run `claude plugin install` in each mound |
| Store installed plugins | The mound's `~/.claude/plugins/cache`, which `dr-rm` removes |

The seed saves the marketplace network fetch for every mound that uses it.
In a test with an empty local library, Claude Code installed three plugins
from the seed and wrote 6.9 MB to its own cache.

Set up the seed in your machine-wide configuration. Use the kit to install
the plugin in each mound from the seed.

```yaml
commands:
  install:
    - command: "env HOME=/home/agent CLAUDE_CODE_PLUGIN_SEED_DIR=/c/Code/claude-plugins/seed claude plugin install simple-english@simple-english -y"
      user: "1000"
      description: Install from the seed, no marketplace add and no clone
```

### The configuration

Set the mount and seed path in `~/.config/draugr/config` so they apply to
every mound. Agents that do not use `CLAUDE_CODE_PLUGIN_SEED_DIR` ignore it.

```bash
DRAUGR_MOUNTS="/mnt/c/Code/claude-plugins:ro"
DRAUGR_ENV="CLAUDE_CODE_PLUGIN_SEED_DIR=/c/Code/claude-plugins/seed"
```

In the same file, set `DRAUGR_AGENT_ARGS_CLAUDE` to point Claude Code at the
settings file.

```bash
DRAUGR_AGENT_ARGS_CLAUDE="--settings /c/Code/claude-plugins/settings.json"
```

A value in the general `DRAUGR_AGENT_ARGS` also reaches Codex, Devin, and
Copilot. Draugr reads `DRAUGR_AGENT_ARGS_<AGENT>` after it reads all configuration
layers and selects `DRAUGR_AGENT`.
[Per-agent arguments](CONFIG.md#draugr_agent_args_agent)

> The Claude Code 2.1.246 binary contains `CLAUDE_CODE_MANAGED_SETTINGS_PATH`.
> Its use in place of `--settings` is untested. The CLI subcommands gave no
> error when the variable pointed to invalid JSON. Test it in a real session
> before you rely on it. Managed settings take priority over a project's
> `.claude/settings.json`. `--settings` has lower priority than managed settings.

- Keep `:ro` on the mount. A writable mount lets one mound change hooks that
  other mounds will run.
- Draugr sets mounts when it creates a mound. It applies `DRAUGR_ENV` and agent
  arguments when you run `dr-go`. After the mount exists, start a new session to
  pick up changes to the variables.
- `dr-go` writes `DRAUGR_ENV` into the agent's startup file. `dr-shell` runs
  commands over SSH without reading that file. Pass the seed path explicitly
  to commands that need it.
- Claude Code reads the seed during session startup. With the seed path set
  and the mount present, both test commands below still listed no marketplaces.

  ```bash
  # both of these say "No marketplaces configured", with everything working
  dr-shell -- claude plugin marketplace list
  dr-shell -- env CLAUDE_CODE_PLUGIN_SEED_DIR=/c/Code/claude-plugins/seed claude plugin marketplace list
  ```

  Once a session starts, Claude Code registers the marketplaces in the mound's
  own library. The same shell command then lists them. Use `/plugin` inside a
  `dr-go` session to see what the session loads.
- `DRAUGR_ENV` splits entries on spaces. Use paths without spaces. If an
  entry is invalid, `dr-go` stops before it starts the agent.
  [Agent environment](CONFIG.md#draugr_env)
- If a project's `.draugr.conf` sets `DRAUGR_ENV`, that value replaces the
  machine-wide value. In a test that set the compaction point for a local
  model, the mount stayed in place but the seed path was missing.

  ```text
  $ dr-config DRAUGR_ENV
  CLAUDE_CODE_DISABLE_1M_CONTEXT=1 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=25
  ```

  Draugr reads the configuration layers in one shell. Append project variables
  to keep the machine-wide value.

  ```bash
  DRAUGR_ENV="${DRAUGR_ENV:+$DRAUGR_ENV }CLAUDE_CODE_DISABLE_1M_CONTEXT=1"
  ```

  Run `dr-config DRAUGR_ENV` from the project to see the final value.
- If you already set `DRAUGR_AGENT_ARGS`, include the old arguments in the
  new value. For example, use
  `DRAUGR_AGENT_ARGS="--continue --settings /c/Code/claude-plugins/settings.json"`.
- Draugr applies `DRAUGR_AGENT_ARGS_CLAUDE` after the other configuration layers.
  That key can replace `DRAUGR_AGENT_ARGS` in a project's `.draugr.conf`.
  On the test machine, this dropped a project's `--continue` and started a
  new conversation. `dr-doctor` now reports the override. Append the
  project argument to the per-agent key to keep both values.
  `DRAUGR_AGENT_ARGS_CLAUDE="${DRAUGR_AGENT_ARGS_CLAUDE:+$DRAUGR_AGENT_ARGS_CLAUDE }--continue"`.
  If you change a trusted `.draugr.conf`, run `dr-trust` again.

If the mound already exists, use `dr-up --recreate` to add the mount. Later
sessions can read the mounted seed without a rebuild.

> Before you rebuild a mound that you used, fetch its commits with `dr-sync`.
> Export its memory with `dr-mem export`. Save accepted network rules with
> `dr-kit adopt`. Draugr stops the rebuild if it finds work of these kinds
> that it cannot save. `dr-up --recreate --force` discards it and rebuilds.

### Adding the next plugin

If the build mound still holds `/home/agent/seed`, use it to add the next plugin.
If you removed the build mound with `dr-rm`, follow the fresh mound procedure.

```bash
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin marketplace add <owner>/<repo>
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin install <plugin>@<marketplace> -y
dr-shell -- ls -la /home/agent/seed
dr-cp -L --raw /home/agent/seed /mnt/c/Code/claude-plugins
```

Add the new plugin to `settings.json`. Each mound reads the change at its next
session start. The Draugr configuration and the existing mount can stay in use.

### Adding one from a fresh mound

Before adding a plugin from a fresh mound, restore the current seed there.
`sbx cp` extracts a tar archive over the destination. It merges directories
and replaces files of the same name. A test copied two unrelated trees into
one host directory in order.

| Path in the seed | Result |
|---|---|
| `marketplaces/<new>`, `cache/<new>` | Added |
| `marketplaces/<old>`, `cache/<old>` | Kept because the names differ |
| `known_marketplaces.json` | Replaced with a file that names only the new marketplace |

The old plugin files stay on disk. At the next startup, the session loads only
the marketplaces in the new registry.

Remove an abandoned build directory before the copy. If it stays in place,
the copy can retain files from that earlier build. Use `dr-cp --to` to restore
the seed at the build path and give the agent access to it.

```bash
dr-shell -- rm -rf /home/agent/seed
dr-cp --to /mnt/c/Code/claude-plugins/seed /home/agent    # -> /home/agent/seed

# the check that it took: your existing marketplaces, before adding anything
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin marketplace list
```

Once the marketplace list shows the restored entries, run the add procedure.
`marketplace add` adds to the library at the build path. In the test, it added
a fourth marketplace to a seed that already held three.

### Updating a plugin

Copy the current seed back to a writable build directory in a mound. Update
the marketplace catalogs there. Run the plugin update.

```bash
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin marketplace update                       # a name updates just that one
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin update <plugin>@<marketplace> -y
```

`marketplace update` refreshes the catalogs. `plugin update` uses their new
contents. Both commands need access to `github.com`, which the machine-wide
sbx rules allow. The test produced this output.

```text
Updating marketplaces...✔ Successfully updated 3 marketplaces
Checking for updates for plugin "superpowers@superpowers-marketplace" at user scope…
✔ superpowers is already at the latest version (6.3.0).
```

Review any install command that the marketplace changed before you pass
`-y`. The flag accepts the change without a prompt.

Replace the old seed with the updated copy. Copying over the old seed keeps
previous versions because each one has its own directory.

```text
cache/superpowers-marketplace/superpowers/6.3.0
```

In a test, `claude plugin update`, `claude plugin prune`, and
`claude plugin list` left version `0.9.0` beside `1.0.0`. The list showed
only `1.0.0`. The old directory still used disk space and was still mounted.

Follow the procedure for [replacing the seed](#rebuilding-the-seed-and-the-swap).

### Removing a plugin

Uninstall the plugin. If the seed has no other plugins from its marketplace,
remove that marketplace too.

```bash
# 1. the plugin
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin uninstall <plugin>@<marketplace> -y

# 2. its marketplace, if nothing else came from it
dr-shell -- env CLAUDE_CODE_PLUGIN_CACHE_DIR=/home/agent/seed \
    claude plugin marketplace remove <marketplace>
```

Remove the plugin from `enabledPlugins` in `settings.json`. Claude Code
ignores an entry if it cannot find the plugin.

In the test, `uninstall` deleted the version directory and its entry in
`installed_plugins.json`. `marketplace remove` deleted the marketplace clone
and its entry in `known_marketplaces.json`. The seed went from 37 MB to 32 MB.
The empty parent directory `cache/<marketplace>/<plugin>/` stayed in place,
so `find` still listed it.

Replace the seed after removal. If you copy over the old directory, the new
`known_marketplaces.json` removes the listing but the old plugin files stay
mounted in every mound.

If you only want to stop loading a plugin now, use `/plugin disable` in the
mound. The plugin stays in the seed.

### Rebuilding the seed, and the swap

Copy the finished build to a separate directory. Move the current seed to
`seed.old`. Move the new seed into place.

```bash
dr-cp -L --raw /home/agent/seed /mnt/c/Code/claude-plugins-new
mv /mnt/c/Code/claude-plugins/seed /mnt/c/Code/claude-plugins/seed.old
mv /mnt/c/Code/claude-plugins-new/seed /mnt/c/Code/claude-plugins/seed
```

Keep `seed.old` until a session starts with the new seed. If the new copy
fails, you can move the saved copy back. New sessions read the replacement at
startup.

A plugin build writes `installed_plugins.json` inside a mound. Draugr uses
its plugin and marketplace identifiers to find the version directories that
`dr-plugin clean` can remove. A security review found that an invalid
identifier could point cleanup outside the store.

`dr-plugin` rejects invalid names and versions before it publishes a build.
During cleanup, it also resolves each target directory. If a link takes it
outside the cache, cleanup stops at that target. If an entry omits its version,
cleanup warns and leaves that plugin's cache alone.

`dr-plugin` with `DRAUGR_AGENT=codex` prepares the library on the host in a directory
outside the build mound's workspace. The host checks the entire tree. After
the build mound stops, the host renames the prepared library into place.

### What the seed will not do

- Update plugins in a build mound. The shared seed is read-only, so
  `git pull` cannot change it in a session. Review changes before you publish
  them. [Plugin update procedure](#updating-a-plugin)
- `/plugin marketplace remove` and `update` report that the marketplace comes
  from the seed. At startup the seed replaces matching marketplace entries
  in the mound. Use `/plugin disable` to stop loading a plugin.
- `dr-scan` checks the current repository. Inspect the seed yourself as you
  would other paths in `DRAUGR_MOUNTS`.

### What a plugin still needs from the mound

A plugin can need credentials and network access even if it installs and
loads without errors.

Plugins save state under `plugins/data/<plugin-id>/` in the mound. A test that
ran two plugins found these directories.

```text
/home/agent/.claude/plugins/data/simple-english-simple-english
/home/agent/.claude/plugins/data/superpowers-superpowers-marketplace
```

`dr-rm` removes the local state. Sign in again in the next mound if the plugin
needs credentials. Keep `data/` and any `.credentials.json` files out of the
seed. If the plugin needs a credential across mounds, configure it through
`DRAUGR_ENV` or an sbx secret.

Machine-wide sbx rules allow the build to reach `github.com`. A plugin's MCP
server or hook can need other hosts at session time. The proxy replies with
HTTP 403 if the network policy denies a request.

```text
$ curl -o /dev/null -w '%{http_code}\n' https://httpbin.org/get
403
```

A client can report this response as an authentication failure. Run
`dr-policy --denied` to see which hosts the policy blocked.

```text
$ dr-policy --denied
5 host(s) refused for draugr-claude
  example.invalid.test
  httpbin.org
  http-intake.logs.us5.datadoghq.com
  ...
```

```bash
dr-policy --denied              # what this mound tried to reach and was refused
dr-policy --allow <host>        # open it on the RUNNING mound, no rebuild
dr-kit adopt                    # write what you accepted into the kit
```

Record the network access in the project kit. A reviewer can then see the
hosts that the project needs.

### Install-time network: github over SSH, which a mound cannot do

`claude plugin install` uses SSH to clone plugin sources on GitHub.
`claude plugin marketplace add` can fall back to HTTPS. A test with
`iha2/superlite` produced these messages.

```text
Adding marketplace…SSH not configured, cloning via HTTPS: https://github.com/iha2/superlite.git
✔ Successfully added marketplace: superlite-dev

Installing plugin "superlite@superlite-dev"...✘ Failed to install plugin:
  Failed to clone repository: Cloning into '/home/agent/seed/cache/temp_github_…'
  Connection closed by 140.82.121.4 port 22
```

The marketplace clone used HTTPS. The plugin install tried port 22, and GitHub
closed the connection because the mound had no SSH key. A blocked host would
give HTTP 403 from the proxy.

The failed clone belonged to a dependency. `superlite` uses `"source": "./"`
and depends on `claude-agent-map`. The marketplace lists that dependency as
`{"source": "github", "repo": "iha2/claude-agent-map"}`. The CLI reported the
failure under the parent plugin's name.

`dr-plugin` passes Git's URL rules to each plugin command.

```bash
GIT_CONFIG_COUNT=2
GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf   GIT_CONFIG_VALUE_0=git@github.com:
GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf   GIT_CONFIG_VALUE_1=ssh://git@github.com/
```

`build_run` passes the rules in the environment. Every Git process the CLI
starts uses them without changing the mound's configuration files. Git accepts
both values for the same `insteadOf` key.

With these rules, the test installed `superlite` and its dependency.
`dr-plugin skills` listed eleven skills.

### Layering more than one seed

You can mount a team seed read-only beside your own. Put both paths in
`CLAUDE_CODE_PLUGIN_SEED_DIR`. Claude Code uses the first match for each
marketplace.

```bash
DRAUGR_MOUNTS="/mnt/c/Code/claude-plugins:ro /mnt/c/Code/team-plugins:ro"
DRAUGR_ENV="CLAUDE_CODE_PLUGIN_SEED_DIR=/c/Code/claude-plugins/seed:/c/Code/team-plugins/seed"
```

Use `:` between paths. The agent runs on Linux, so use the Linux separator
even when the paths come from a Windows drive.

### Follow-up: `--plugin-dir` pointed straight at the seed

`--plugin-dir` can load a plugin from the seed without copying it into the
mound's own library. This test started a session with the seed mounted and
the plugin absent from the local library.

```bash
DRAUGR_AGENT_ARGS_CLAUDE="--plugin-dir /c/Code/claude-plugins/seed/cache/claude-code-plugins/commit-commands/1.0.0"
```

```text
$ claude -p 'List every slash command whose name contains the word commit. Names only.'
- commit-commands:commit-push-pr
- commit-commands:commit
```

Claude Code loaded the plugin and registered its commands. The test mount
refused writes with `Read-only file system`. The host copy stays after `dr-rm`.

A separate test plugin ran a `SessionStart` hook from the same read-only mount.

```text
PROBE_HOOK_FIRED root=/c/Code/claude-plugins/probe-plugin write=READONLY
```

`CLAUDE_PLUGIN_ROOT` pointed to the mount. The mount refused the hook's test
write. Claude Code kept running the session and used the context that the
hook printed.

The tested `superpowers` hook used `cat` to read a skill file and print JSON.
The normal installation of that version left no `node_modules` directory.

- Include the version in the path. When you update the plugin, update the path
  in your Draugr configuration.
- Give one `--plugin-dir` flag per plugin.
- Start a session to check that the plugin loads. `claude plugin list` omits
  plugins loaded this way. `claude plugin list --plugin-dir …` gives
  `error: unknown option '--plugin-dir'`.
- `--plugin-dir` loads the plugin without reading `enabledPlugins`.
  `/plugin disable` cannot disable that load.
- `--bare` disables the flag along with hooks, `--settings`, and `--agents`.
- If a hook needs to write into its own directory, the read-only mount refuses
  that write. Look for an error in the hook output.

Use this form to try a plugin or to load one whose version stays fixed.

## Which plugins ship skills, and where they are

Claude Code reads plugin skills at session start from the plugin's own files.
The shared skills store and the plugin library use separate mounts.

| | Skills store | Plugin library |
|---|---|---|
| Host directory | `…\DockerSandboxes\sandboxes\state\agent-skills` | `$DRAUGR_PLUGIN_STORE` |
| Command | `dr-skills` | `dr-plugin` |
| Mound mount | `~/.claude/skills`, read-write in older mounds | Read-only through `DRAUGR_MOUNTS` |
| Contents | Skills copied to the store | Marketplaces and plugin content |

Before `dr-skills list` included plugin skills, it reported one skill on a
machine with fifteen more in plugin directories.

Draugr looks for `skills/<name>/SKILL.md` in each installed plugin version.
`plugin.json` lists hooks and MCP servers. The skills follow the directory
convention. The test library contained these versions.

| Plugin | Skills |
|---|---|
| `commit-commands` 1.0.0 | none: no `skills/` directory |
| `simple-english` 2.1.1 | 1 |
| `superpowers` 6.3.0 | 14 |

Each `SKILL.md` starts with YAML metadata called front matter. Claude Code
matches the `name:` field, so Draugr reads that field. The directory can use
a different name.

> Draugr reads the one-line `name:` field with `sed`. A `description:` can span
> several lines or use quotes. The listing needs only the name. `dr-kit`
> reads `displayName:` the same way.

Use either command to list the plugin skills.

```bash
dr-plugin skills      # every skill an installed plugin ships, with the plugin it comes from
dr-skills list        # the store, then the same list under "also shipped by plugins"
```

Both commands call `dr_plugin_skills` in `lib/common.sh`. If
`DRAUGR_PLUGIN_STORE` is unset, `dr-skills list` omits the plugin section.
A listed plugin skill becomes available after you install its plugin in the mound.

## `dr-plugin kit`: the per-mound install, generated

Use `dr-plugin kit` to generate the install command for each plugin. You can
combine the generated kits with the other kits in the project.
[What a seed actually saves](#what-a-seed-actually-saves)

```bash
dr-plugin kit                                   # one kit per installed plugin
dr-plugin kit simple-english@simple-english     # or only the ones you name
```

The command writes `$DRAUGR_KIT_STORE/plugin-<plugin>/spec.yaml` and prints
the entry to add to `DRAUGR_KIT`. The mixin contains one `commands.install`
entry with the seed path as it appears in the mound.

Each plugin gets its own kit. To add another plugin to a running mound,
append that kit to the kit list and run `dr-kit apply`. If you edit or
remove a kit in the existing list, use `dr-up --recreate`.

### Why the generated kit pins no version

The generated command names `<plugin>@<marketplace>` and uses the version
available in the seed when installation runs. After `dr-plugin update`,
the same kit installs the newer version. A version pin would require a kit
edit after each update, and an edited kit needs a mound rebuild.

- A mound that installed the old plugin keeps its local copy. To update that
  mound, run the install there again or recreate the mound.
- If you remove a plugin, its generated kit can still name it.
  `dr-plugin remove` warns when it finds such a kit. It keeps the file so it
  does not discard edits that you made.

### `commands.install` runs on apply

The test on sbx 0.37.1 wrote a marker line each time a command ran. Two
sandboxes gave these results.

1. If you add a kit to a running sandbox, sbx says "Recreating sandbox to apply augmented kit list".
   It starts a replacement container and runs the install commands.
2. The replacement runs the install commands for every kit. Write each
   command so that it is safe to run again. For example, guard a command
   that appends to a file or clones into a fixed path. `claude plugin install`
   skips a plugin that is already installed.
3. Restarting a sandbox leaves the install line count unchanged. Three
   start cycles left one line from creation.
4. sbx 0.37.1 refused a kit with startup commands. It said "the kit-add recreate flow does not yet apply"
   and pointed to `sbx rm` and `sbx create --kit`. It returned status 1 and
   left the sandbox alone. sbx 0.53 accepted the same kit. The test did not
   determine whether a startup hook added this way runs at the next start.
   The install-only kits from `dr-plugin kit` worked with both versions.

If neither command sets `user:`, install runs as root and startup runs as
`agent` (uid 1000). A startup command that writes to a file owned by root can
get "permission denied" without a message in the normal output. Use a path
that the startup user owns, or set `user: "0"` for that command.

Startup commands run in the background at creation and at each start. If you
use `sbx exec` to inspect a marker file, wait for the startup command to write it.

## Checks worth running once

Run these commands to find a missing installation, a mount problem, or a
blocked request.

| Command | Result to look for |
|---|---|
| `/plugin` inside a `dr-go` session | Which plugins are installed and which are enabled |
| `dr-shell -- claude plugin marketplace list` | Marketplaces after the first session starts |
| `dr-shell -- ls /c/Code/claude-plugins/seed` | The seed at the path that the mound reads |
| `dr-shell -- touch /c/Code/claude-plugins/seed/x` | `Read-only file system` confirms the mount refuses writes |
| `dr-shell -- grep claude-plugins /proc/mounts` | `virtiofs ro,relatime` confirms the mount flags |
| `dr-policy --check github.com` | Whether the build can reach the marketplace |
| A session with `--plugin-dir` at a seed path | The plugin loads at session start |
| `dr-policy --denied` after a session | Hosts the network policy blocked |
| `dr-shell -- python3 --version` | The Python interpreter that plugin hooks can use |

If a hook needs a missing interpreter, the hook can fail on every edit
without showing an error in the session.
