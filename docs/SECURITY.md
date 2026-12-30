# Safety model

The version of Docker Sandboxes determines what an agent can read and write.
The original tests in this guide used sbx `v0.37.1` on Windows 11 with WSL2.
Tests on sbx `0.53.0` found a read-only skills mount in new Claude Code and Codex
mounds. The source mount also stayed read-only. Tests on 0.57.0 gave
the same results. `sbx create --skills` lists `readonly` as the default.
[Current agent evidence](AGENT-SUPPORT.md#compatibility-and-evidence)

Codex context transfer selects supported state before it copies files to the host
or uploads them. It refuses to use the global Codex home directory as a source.
It leaves out credentials, Codex configuration, logs, and plugin connection data.
Import requires a target that is idle. It preserves the user's approval settings.

Draugr publishes plugin package files. Each mound keeps its own plugin runtime
data and hook approvals. Review imported instructions and third-party plugins
before you use them.

For Codex, `dr-plugin` builds the library in a separate mound. The
receipt lists which plugins are enabled. Plugins can supply instructions
that the agent reads. Review each plugin before you enable it.

By default, `dr-up` mounts `$DRAUGR_PLUGIN_STORE/codex/seed` read-only
and generates a kit to install enabled plugins. In a test, `codex plugin add`
wrote nothing to the marketplace. The automatic mount excludes the build
workspace, staged packages that can fail validation and the previous
publication in `seed.old`. If you mount the parent directory yourself,
the mound can read those files too.

A writable mount can let one project change the packages that other
projects install. `dr-up` requires `:ro` on any entry in `DRAUGR_MOUNTS`
that covers the plugin store, a parent or a subdirectory. With no suffix,
sbx chooses the access mode, so Draugr rejects that entry too. A suffix
Draugr does not recognise is treated as writable rather than trusted.

When you set `DRAUGR_PLUGIN_STORE`, `dr-up` protects the whole store in
every project. This rule applies even if the project uses another agent
or all plugins are disabled. The check once asked whether this project
installs plugins. A project running a third agent could then mount a
library with write access. `DRAUGR_PLUGIN_AUTO=false` stops automatic
installation. It leaves access through your own mounts unchanged.

The check guards the store rather than one directory inside it. Draugr
had one check per agent, each covering `$DRAUGR_PLUGIN_STORE/<agent>`,
and that shape left two gaps. The packages Claude Code and Antigravity
projects install sit at `$DRAUGR_PLUGIN_STORE/seed`, a sibling of those
directories that belonged to no agent's check, so any project could mount
them writable. Each check also gave up when its own directory was absent,
so on a host whose store held only a Claude library, a writable mount of
the entire store went unreported. One check now covers the store, does
not require it to exist, and runs in `dr-up`, `dr-status`, `dr-doctor`
and `dr-plugin status`.

A mound can only install from the library its mount pointed at when the
mound was built. If you publish a fix to a plugin afterwards, that mound
still sees the old package. The package directory is named for the
version, not the commit, so an unchanged version looks right. Draugr
installed it and recorded the commit it had asked for, after which every
later attach compared the same two values, found them equal, and skipped
the update for good. The install now reads the commit out of the mounted
library's own manifest and stops when it does not match, naming
`dr-up --recreate`. A library that records no commit for a chosen plugin
is refused the same way.

Draugr keeps a record, per mound, of each plugin it installed there. The
record says Draugr installed the plugin once. It does not say the plugin
is still there, and anyone with a shell in the mound can remove one. Two
failures used to erase the record anyway: a removal that failed, and a
plugin listing that failed. The second is worse, because an empty list and
a failed query were read the same, so one failed query deleted every
record while the plugins stayed installed with their hooks live, and
nothing afterwards knew Draugr had put them there. Draugr now keeps the
record unless a removal succeeds, removes nothing while the listing has
not answered, and installs again rather than trust a record alone.

`dr-plugin disable` works from the saved choice by itself. It used to read
the shared library first, which meant a package removed from that library
could no longer be turned off — exactly when turning it off mattered.
`dr-plugin enable` still requires the files, because it has to copy them.

`DRAUGR_PLUGIN_AUTO`, `DRAUGR_PLUGIN_STORE` and `DRAUGR_AGENT` affect
library access. If Draugr skips an untrusted file that sets one of these
keys, it stops commands that act on the configuration.

Run `dr-status` to see how many plugins are enabled. Run `dr-plugin status`
to see the mount and kit. To skip automatic installation on the next
build, set `DRAUGR_PLUGIN_AUTO=false`. An existing mound keeps its files.

The kit includes a digest, a value that changes when enabled entries
or package files change. This lets Draugr report an update even if the
marketplace and plugin ID stay the same. Each mound has its own cache.
Only mound creation adds the automatic mount. Before adding the kit,
`dr-kit apply` asks `sandboxd` to confirm that the mount exists and is
read-only. If it cannot confirm both, it stops.

## The short version

This table reports the tests on sbx `v0.37.1` in clone mode.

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

By `/proc/mounts`, the four are: your working tree at `/run/sandbox/source` (ro),
`/etc/resolv.conf` (ro), `/etc/hosts` (ro), and `/home/agent/.claude/skills` (**rw**). `/mnt/c`,
`/c/Users`, your other repositories and your host SSH keys are all absent. We looked for them from
inside.

The kernel enforces the read-only guarantee. It is not a convention. A write to
`/run/sandbox/source` fails with `Read-only file system`, and `/proc/mounts` shows
`virtiofs ro,relatime`.

---

## Trap 1 — what the agent can read

Git can ignore a file that the agent can still read. The source mount exposes
the working tree, including untracked files such as `.env`, `secrets.env`,
and `credentials.json`. The agent can read these files and send them to
hosts that the network policy permits. The source mount only permits reads.

In a test, a process in the mound read all of an ignored `secrets.env`.
Its output included `AWS_SECRET_KEY=hunter2`.

`dr-scan` matches `DRAUGR_SCAN_PATTERNS` against the last part of each
untracked path. By default, `DRAUGR_SCAN_FAIL=block` stops `dr-go` on a match.
`git ls-files --others` lists both ignored and other untracked files.
Adding `--exclude-standard` omits ignored files. Adding
`--ignored --exclude-standard` omits untracked files that Git does not ignore.

The scan covers only untracked files. A committed credential stays outside
the scan. This matters when `DRAUGR_ON_MISSING_REPO=create-add-all` makes the
first commit. Previously, any existing `.gitignore` prevented Draugr from
adding its credential rules. In one test, a file with only `*.log` let
`git add -A` stage `private.key`.

Draugr now appends a marked block of rules to an existing `.gitignore`.
Before the first commit, it checks the index for names that match the same
credential patterns. It reports each match, removes it from the index,
and adds a rule to the block. The file stays on disk for `dr-scan` to report.

Keep credentials outside a directory that you give to an agent.

## Trap 2 — the skills store is a writable door out

Older sbx versions mount `~/.claude/skills` read-write from the host.
The store is at `…\DockerSandboxes\sandboxes\state\agent-skills\`.
The shared store keeps skills after `sbx rm`. In a test, a file written
inside a mound appeared on the host immediately.

In tests on sbx 0.53, writes to the shared store failed in new Claude Code
and Codex mounds. The mount paths were `~/.claude/skills` and
`~/.agents/skills`. sbx sets the mount mode when it creates a mound.
If you upgrade sbx, recreate an older mound to get the read-only mount.

With a writable store, a mound can change instructions that a later mound
loads. `dr-skills accept` records the contents of the store.
`dr-skills diff` reports new or changed entries since that record.
`dr-scan` lists the store on each `dr-go`.

These commands include hidden directories. Claude Code 2.1.221 listed
a test skill named `.hidden-probe` alongside visible entries.
In the same test, Claude Code did not read an entry nested one level deeper.

For the agents sbx does not mount that store for, Draugr sends its own
skills as file contents instead and writes them into the agent's skills
directory inside the mound. That directory is shared: the agent can ship
skills there — Hermes keeps 12 categories in it — and so can you. Draugr
stamps what it writes, and removes only stamped directories. The write
used to be less careful than the removal, so a Draugr skill whose name
collided replaced a skill of yours and changed what the agent did with
nothing left to say what it had replaced. Draugr now refuses to write into
a directory holding a `SKILL.md` it did not stamp, and reports the
collision; rename either side to resolve it. Both the write and the
removal refuse to follow a link.

`sbx skills import --help` describes five agent directories on the host
that sbx merges into one store. Each agent has its own mount path.
The same shared entries can reach both Claude Code and Codex mounds.

### The opt-out works, but it is hidden

Enable the sbx feature flag before you use `--no-share-skills`.
The flag is off by default. `sbx skills --help` mentions the option,
and `sbx create` and `sbx run` show it after you enable the feature.

```bash
sbx settings set feature.shareSkills true    # now the flag exists
sbx create --no-share-skills claude .        # and this mound has no skills mount
```

In tests with the feature off, sbx mounted the store read-write.
With the feature on and `--no-share-skills` set at creation, the mound
had no skills entry in `/proc/mounts` and no `~/.claude/skills` directory.
Recreate an existing mound if you want to remove its skills mount.

Run `dr-skills list` to see the current setting. sbx can receive feature
settings from a remote source. For example, one test reported
`feature.ssh` as `enabled:true` from `remote`.

---

## What the read-only mount actually contains — including `.git`

In clone mode, the agent can read the working directory at
`/run/sandbox/source`. This includes the `.git` directory. A test inside
a mound found the refs, objects, and reflog on the source mount.

- A secret that you committed and later removed can stay in the object
  store. The agent can read it through the source mount.
- A Git clone omits `refs/stash`. The source mount retains it.
  `git --git-dir=/run/sandbox/source/.git stash show -p` read the stashed
  contents in a test.
- A stash can remove a file from the working tree. `dr-scan` then stops
  reporting that file, even though the agent can still read the stash.
  `dr-scan` reports the number of stashes.

If `DRAUGR_REQUIRE_CLEAN` stops a session, commit work you want the agent
to see. If the agent must have no access to a file, keep it outside the
repository and out of its Git history. Moving a tracked file out of the
working tree leaves any committed copy in Git.

## Can the agent weaken Draugr's own configuration?

In clone mode, use `dr-diff` to review the agent's Git changes before
you accept them with `dr-merge`. Data and context transfers have their
own review steps.

Draugr records a hash for each project configuration file you approve.
If the file changes, Draugr skips it until you review the new contents
and run `dr-trust`. In a test, Draugr skipped a changed `.draugr.conf`
that set `DRAUGR_SCAN=false` and `DRAUGR_CLONE=false`. Both values
came from the built-in defaults.

The old writable mount prompt used `DRAUGR_CLONE` to decide whether
to ask. If a mound could write the project configuration, the agent could
change that key or invalidate the file's trust record. Either way, the
prompt could go away while the mound still held the writable mount.
The agent could also change `.draugr/create.applied` in the same checkout.

Draugr now asks sandboxd about the actual mount. If it cannot establish
the mode, it still prompts before attach.
[Things Draugr refuses to do](#things-draugr-refuses-to-do)

Draugr uses the same hash check for `.draugr/hooks/*`. A hook runs on
the host as you, with the merged configuration in its environment.
Before the check existed, a merged `.draugr/hooks/pre-up` could run
code on the host the next time you ran `dr-up`.

Review changes to `.draugr/kit/` before you use them. A kit can change
the network policy of the mound. `dr-up` reports a changed kit.
Use `dr-kit apply` for kits added to the list. Use `dr-up --recreate`
for a kit you edited, because sbx keeps the old rules when it adds a kit.

Put host-specific values in `.draugr.local.conf`. Git ignores that file
after `dr-init`. Keep reviewing the changes you merge because a valid
configuration value can grant access that the project does not need.

### Where the trust record itself can live

The default trust record is `~/.config/draugr/trusted`. A line in it
allows Draugr to run a configuration file as shell code.
Anyone who can write this record can change what Draugr runs.

Tests on Windows 11 with WSL 2 found these results.

| File location | Result of `chmod 600` |
|---|---|
| The default WSL home on ext4 | Linux enforced mode 600. Windows could not read an ACL at that path. |
| A Windows drive at `/mnt/c/…` | Files kept mode 777. Directories also kept mode 777 after `chmod 700`. A file with `chmod 644` stayed executable. |

The Windows drive in the test used 9p without the `metadata` option.
New files inherited NTFS permissions from the parent folder.

| Parent folder | Who can read a new file | Who can write it |
|---|---|---|
| `%LOCALAPPDATA%`, `%USERPROFILE%` | You, Administrators, and SYSTEM | You, Administrators, and SYSTEM |
| `%ProgramData%` | Every local user | You, Administrators, and SYSTEM |
| `C:\Temp` | Every local user | Any authenticated account |

With `options = "metadata"` in `/etc/wsl.conf`, a file can report mode
600 on a Windows drive. Linux processes follow that mode. Windows
processes follow the NTFS permissions. Draugr checks both the path and
the Linux mode.

Keep the trust record on a Linux filesystem. Unset `DRAUGR_CONFIG_HOME`
to use the default, or set it to a directory in your WSL home.
`dr-trust` and `dr-doctor` report unprotected trust files.
`dr-setup` checks `~/.ssh/config` and the Forge key. SSH also refuses
a private key if other accounts can read it.

Draugr asks you to move the trust record from a Windows drive.
`tests/repo.bats` keeps `icacls` out of the shell commands.
The Forge PowerShell scripts set the Windows ACL that SSH requires for
its private key. They also set an ACL on password files needed for VNC
and the SMB vault.
[Forge guide](FORGE.md)

The project repository must stay on a Windows drive because sbx mounts
Windows paths. Draugr checks the hash of project configuration files
wherever the repository lives. When a file changes, review it before
you run `dr-trust` again.

## The data channel has no commit to read

`dr-data pull` copies files from the mound to your working tree over rsync.
With Git, you can read the changes in commits before you run `dr-merge`.
To see what a data pull would change, run `dr-data diff`.

On a Windows drive, DrvFs can report mode 0777 for a copied file. In a test on
`/mnt/c`, a file that rsync copied with `--chmod=D755,F644` arrived as
`-rwxrwxrwx`, passed `test -x`, and ran. `DRAUGR_DATA_CHMOD` sets modes on
a push into the mound. Draugr never runs the data files it copies.

`dr-data status` and `dr-data pull` use names such as `.sh`, `.py`,
`.ps1`, `.exe`, `.so`, `Makefile`, and `Dockerfile` to flag files
that a person or build step can run. If a staged file has such a name,
`dr-data pull` asks before it writes to your working tree. The list
excludes common data extensions such as `.bin`, `.ts`, and `.dat`.

`dr-data diff` fetches changed files into a temporary directory that the
host owns. It compares them with your copies using the unified diff
format, which shows lines added and removed. It shows text files up to
[`DRAUGR_DATA_DIFF_MAX`](CONFIG.md#draugr_data_diff_max) (256 KB).
It reports larger files and binary files by name and size.
Run this comparison when you need it. It fetches each changed file.

### Paths are checked by Draugr, not only by rsync

Path traversal means writing outside the intended directory. The transfer
tools have path checks. Draugr also checks the files and paths it receives
before it writes them to the destination. If a data path is absolute,
contains a `..` component, or contains a control character, the pull stops.
A newline in a name can split one entry across two lines of a report.

Windows can resolve different names to the same entry. For example, on
a real Windows drive with rsync 3.2.7 and `--exclude=.git`, the results were:

| the mound sends | what the host got |
|---|---|
| `.GIT/hooks-marker` | `.git/hooks-marker` |
| `GIT~1/config` | `.git/config`, **overwritten** |

On that drive, `dir /x` lists `GIT~1` as the short name of `.git`.
The Git configuration can control which programs Git runs.
Draugr checks every part of each path. It rejects `.git` and `.draugr`
in any case and their short aliases. It also rejects trailing dots and
spaces, backslashes, and colons because Windows treats them as special
in paths. Ordinary names such as `.gitignore` and `my.git/` still pass.

`dr-data` passes `--no-links --no-devices --no-specials` in both directions.
A symlink is a filesystem entry that points to another path. A later write
through a symlink can reach a path outside the working tree. rsync can
skip a symlink and still exit with status 0. If rsync reports a skipped
entry, `dr-data status` and `dr-data diff` stop because the list is incomplete.
`dr-data pull` tests the type of each staged entry on disk.

Draugr stages the files before it reviews a pull. Staging means writing
to a temporary directory before writing to the destination. The mound can
change while it runs, so a dry run can describe an earlier set of files.
The pull uses `find -print0` to read the actual names from disk. If any entry
fails a check, the pull leaves the working tree alone.

With rsync 3.2.7, `%n` can display a newline as `\#012`, a `\001` as
`\#001`, and a backslash as `\#134` when it needs to distinguish an escape.
It can display a tab as a tab. A test makes sure that the preview rejects
escaped names that contain backslashes.

On the same volume, rsync can use a hard link, another name for the same
file. This saves a copy when the contents already match. In one measurement
with an ext4 source and a `/mnt/c` repository, each stage of the pull took
about 65 ms for 128 MB of unchanged data. For 128 MB of changed data, a
staged pull took 1130 ms and a direct copy took 1104 ms. The two transfer
steps use `--no-perms` because `--link-dest` normally compares file modes
and `/mnt/c` reports mode 0777. A push still uses `--chmod`.

If the preview fails, `dr-data status` and `dr-data diff` stop.
They also stop if rsync prints an unexpected line in the file list.
An older preview could mistake an rsync failure for an empty list.
If the transfer into staging fails, `dr-data pull` stops.

If Draugr skips an untrusted project configuration, it reads the user
configuration and built-in defaults. Those layers can select a different
mount, kit, or value for `DRAUGR_EXCLUSIVE`. Commands report the values that
control what the mound can reach and where those values came from.
Commands that use those values to change access wait for `dr-trust`.
Reports still work. You can also use `dr-rm` and `dr-stop`.
[CONFIG.md](CONFIG.md) lists the settings.

`dr-mem export` also validates the received tree on the host. Checks that
run inside the mound depend on the files and tools in that mound. The host
makes sure that the copy contains only the allowed types and names.
In a test with sbx 0.53.0, a link caused the copy from the mound to fail
with "a required privilege is not held by the client" and status 1.
On 0.57.0 the same error mentions `symlinkat`. Windows refused to
create the link.
The host check also covers changes in how future versions of sbx copy links.

On a copy into the mound, sbx 0.53.0 could skip a link, report it on stderr,
and exit with status 0. `dr-cp --verify` lists names and types on both sides
and stops if they differ. It skips size comparisons so that you can still
copy a log that the agent is writing. The two listings require two more
requests to the mound. Without `--verify`, `dr-cp` warns when it finds a link
in the source.

`dr-data pull`, `dr-data diff`, and `dr-mem export` use a host-owned
staging directory outside the checkout. The default is
`%LOCALAPPDATA%\Draugr\stage\stage.XXXXXXXX`. Draugr chooses a random name
and rejects links in the path. Set `DRAUGR_STAGE_ROOT` to change the location.
Use a Windows drive so that `sbx cp` can reach the directory.

### Nothing rides out on the ssh transport

The `*.sbx` block that `dr-setup` installs uses `SendEnv LANG LC_*`.
SSH offers only variables whose names match this allowlist.
The older `SendEnv *` offered all variables in your WSL environment.
In a test with `sbx 0.37.1`, the proxy ignored `AcceptEnv` and even `LANG`
stayed on the host. A test guards against a return to the wildcard.

### The terminal is a channel too, and the clipboard uses it

When you attach to an agent, its output reaches your terminal. Programs
in the mound can send escape sequences, which are codes that a terminal
can act on. OSC 52 can set the host clipboard if the terminal accepts it.

`sbx` also offers a clipboard bridge through the Wayland socket.
`clipboard.textCopy` and `clipboard.imagePaste` control that bridge.
Both settings are off by default. The terminal has its own controls.

Draugr sets `WAYLAND_DISPLAY=none` for each Codex session. Codex then uses
OSC 52 to copy text. This worked with `sbx 0.53.0`, Codex 0.171.0, and
Windows Terminal. Without that setting, Codex could report a copy after
sending text to the disabled bridge, where sbx did not forward it.

- Treat text from the clipboard like a file from the mound if you did not
  copy the text yourself.
- If the terminal rejects OSC 52, programs in every mound lose this path
  to the clipboard.
- OSC 52 can also ask to read the clipboard. These tests did not measure
  whether a request from inside a mound returns clipboard text.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) if a copy in Codex does not arrive.

---

## What arrives from a mound, and what it has to pass

Three commands can write files from the mound to your host.

| channel | the transfer | what it publishes into |
|---|---|---|
| `dr-data pull` | rsync over SSH | your working tree |
| `dr-mem export` | `sbx cp` | `DRAUGR_MEM_STORE` |
| `dr-plugin` (Codex) | `sbx cp` from a build mound | `DRAUGR_PLUGIN_STORE` |

Each command uses the transfer that fits its source. Its checks follow
the steps below. The security review calls this change *hardening 1*.

| step | what Draugr does |
|---|---|
| stage | Copies the files into a temporary directory that the host owns outside the repository. |
| shape | Rejects links, devices, sockets, and FIFOs (named pipes). Rejects names with control characters or backslashes. |
| size | Applies `DRAUGR_INCOMING_MAX_FILES` and `DRAUGR_INCOMING_MAX_SIZE`. |
| place | Makes sure that the destination stays inside the directory Draugr owns. Rejects links along the path. |
| publish | Renames the staged directory into place and keeps the copy it replaces. |

If a check fails, the command removes the staged copy when it exits.
The temporary files can use disk space before the size check runs.

`dr-data pull` merges files into the working tree. It checks each part of
each incoming path and reports all entries it rejects before it writes
any files. By default, rsync replaces a symlink at the destination with
the file or directory from staging. In a test with rsync 3.2.7, the
target of the link stayed intact. `tests/data.bats` guards against
`--keep-dirlinks` because that flag makes rsync follow directory links.

### The sign-in archive that crosses a recreate

For an agent that signs in inside the mound, `dr-up --recreate` carries
the sign-in into the new mound rather than make you sign in again.
`DRAUGR_CRED_CARRY=off` turns that off. The archive comes out of the
mound being replaced, which is the thing Draugr does not trust, so it is
outside data even though both ends are Draugr's.

The receiving mound used to unpack it straight into the home directory,
which is enough for an archive holding `../`, an absolute path or a link
to write wherever it points. That reaches `.bashrc` and every other file
that runs on the next shell, in a mound you are about to work in. The
agent module names the files it expects. The receiver now lists the
archive first, refuses it whole if it holds any other name, refuses a link
or a directory under an expected name, caps the size on both sides, and
sets the mode itself rather than taking the sender's. One bad entry stops
the carry, and a stopped carry costs one sign-in.

## Archives from another machine

<a name="an-archive-is-a-fourth-thing-that-arrives-and-it-comes-from-another-machine"></a>

`dr-archive` moves one project between hosts in a `.tar.gz` file.
Export reads files on the source host. Import writes files on the target host.
Use `dr-mem`, `dr-data`, and `dr-send` to transfer files or commits between a host and a mound.

Treat an archive as untrusted input. The review after 0.10.0 found eight issues, including two with a high severity.
Import could write data through a link or replace a kit that other projects use.

Draugr makes sure that the archive passes these steps before it publishes any part of the import.

1. Accept only regular files and directories. Reject absolute paths and paths with a `..` component.
   The allowed types exclude links and special files.
2. Count the members and sum their sizes before extraction.
   Apply `DRAUGR_INCOMING_MAX_SIZE` and `DRAUGR_INCOMING_MAX_FILES` to the values in the member headers.
   Draugr reads the listing one line at a time, including when you run `dr-archive info`.
3. Extract the archive into a temporary directory with `--no-same-owner --no-same-permissions`.
   These flags stop the archive from choosing the owner and preserving its exact permissions.
4. Run `dr_incoming_validate_tree` on the files on disk. Reject links, special files, and names with control characters.
   A newline in a name can split one entry into two lines in a listing.
5. Read `SHA256SUMS` before passing it to `sha256sum -c`. Require 64 lowercase hexadecimal digits, two spaces, and a relative file name.
   Reject repeated names. These rules keep the hash command from reading paths outside the archive.
6. Require one hash for every extracted file except `SHA256SUMS` itself. Require each listed file to exist.
   Then make sure that each file matches its hash. Import finds data files in the extracted tree, so it matters that the list covers every file.

Before import copies data files, it examines the destination one path component at a time.
It refuses links, including links that the Git checkout itself creates.
If different data already exists at a destination path, import requires `--force`.
`dr-data pull` uses rsync, which replaces a linked destination directory with a real directory.

### What the archive leaves out

- The trust store. The bundled `.draugr.conf` needs review and trust on the new host.
- The bindings table, `~/.config/draugr/names`. A source binding can open the wrong port on the target host.
  The `MANIFEST` lists the source bindings as text for you to review.
- Agent sign-in credentials. These stay in the mound. Codex export also excludes configuration and connection secrets.
- Repositories listed by `DRAUGR_REQUIRES`. The archive covers one repository. `REPORT.md` tells you to bind the required repositories on the target.

### What import writes on the target

Import places saved agent context in the memory store under the target repository's key.
It removes any `.draugr-export` marker that came with the archive and adds a marker that identifies the context as imported.
A marker from the exporting host cannot count as local approval.
`dr-mem import` asks before it loads the context. The automatic `dr-mem import --if-empty` path restores only context that this host exported.

Import copies kits to `.draugr/imported/kits/` inside the target repository. The receipt lists them, and `git status` shows them.
`dr_kit_resolve` searches the repository before the shared store.
Import leaves the shared kit store alone because a kit can change other projects' network rules or run commands at startup.

Import leaves any plugin library in the archive. The receipt can print a command to extract it.
The library is shared across projects on the target host.

Each agent adapter inspects the import before upload. Hermes accepts
notes at the root, learned skills in `skills/<group>/<skill>/` and the
session database in `conversation/state.db` with its optional `state.db-wal`.
The mound inspects the layout again before installation.

Draugr copies the contents of `conversation/` into `~/.hermes`. It rejects
other entries there because they can replace `config.yaml`, change the
model server or overwrite plugins. An agent is told not to trust its own
memory, so memory must never become configuration or code.

Read the project configuration after import. Run `dr-trust` to approve it. Then run `dr-name check` in the target repository.
While the configuration is untrusted, the command can only report an incomplete result or a problem it already found.
Import prints both commands. A trusted configuration can run code that reads the repository files that import just wrote.

### What export scans

Export applies the same file name patterns as `dr-scan` to the data, context, kits, and plugin library.
`DRAUGR_SCAN_FAIL` decides whether a match stops the export. Its default, `block`, stops it.

A pattern such as `DRAUGR_DATA="*"` can match Git metadata, including metadata in a nested checkout.
Export lists the Git and Draugr metadata it leaves out. A checkout's `.git/config` can contain a credential in a remote URL.

Read `REPORT.md` before sharing an archive. The file name scan cannot see inside `repo.bundle`.
A secret that you delete from the working tree can still exist in the Git history that the bundle carries.

Export sets mode `600` on a temporary file in the output directory before it writes the archive.
It renames the file into place only when it is complete.
If the output path is a link, export refuses it even with `--force`.
Use a Linux file system if you need mode `600` to protect the file.
[Where the trust record itself can live](#where-the-trust-record-itself-can-live)

---

## Two more, worth knowing before they bite

Do not mount `~/.claude` into a sandbox. It contains `.credentials.json`,
which holds the agent's sign-in token. The sandbox can read every file
that a mount exposes. `dr-mem` copies only the `memory` subdirectory.

Read memory from a colleague or template before you import it. An agent
can treat the text in a memory file as instructions. `dr-mem import`
asks before it loads content that this host did not export.

---

## The network policy

`sbx` includes about 190 network allow rules for each sandbox.
They cover package managers, OS packages, common code hosts, and AI services.
The rules in your kit add to those defaults. For example, `npm`, `pip`,
and `github.com` can work without a kit.

If no rule allows a host, sbx refuses the connection with
`no matching allow rule (default deny)`.
If you need to narrow the defaults, add a `deny` to the kit.
A deny rule takes priority over an allow rule.

| Command | What it does |
|---|---|
| `dr-policy` | Lists all active rules and their sources. |
| `dr-policy --defaults` | Lists the default rules. |
| `dr-policy --check <host>` | Reports whether the policy allows a host. |
| `dr-policy --allow <host>` | Allows a host in a running sandbox. |

Use `--allow` for a temporary rule. If the project needs the host again,
add the rule to its kit.

---

## Opening a port of your own machine to the mound

A reach rule gives a mound access to a service that runs on your host.
Use `dr-reach` or the setting for the system where the service runs.
[`DRAUGR_WIN_REACH`](CONFIG.md#draugr_win_reach)
[`DRAUGR_WSL_REACH`](CONFIG.md#draugr_wsl_reach)

`DRAUGR_WSL_REACH` uses the address of the WSL machine.
`DRAUGR_WIN_REACH` uses the Windows loopback address, `127.0.0.1`.
The retired `DRAUGR_HOST_PORTS` setting applied to WSL.
[Which machine do you mean?](CONFIG.md#which-machine-do-you-mean)

For WSL, bind the service to `0.0.0.0` so that the mound can reach the
WSL address. Inside the mound, `127.0.0.1` refers to the mound itself.
If the sandbox drops the connection, the agent can wait without an
error message. `dr-reach wsl` warns when it can detect this.

For Windows, the reach rule uses `localhost:<port>`. In a test, the
sandbox proxy reached a Windows service bound to `127.0.0.1`. Review
what the service lets callers do before you open its port.

Many local services have no authentication. For example, Ollama
uses the same port for model queries and administration. Access
to the port also grants access to `POST /api/pull`, `POST /api/create`,
and `DELETE /api/delete`. The create operation can read local files.

To limit access to queries, run a reverse proxy in front of the service
in WSL. A reverse proxy forwards requests to another service. Allow
only the paths that the agent needs. Bind Ollama to WSL loopback.
Open the proxy port for the mound.

```
Ollama        127.0.0.1:11434    loopback only - not even the mound can reach it
proxy         0.0.0.0:11435      the only way in, query-only
the mound     DRAUGR_WSL_REACH="11435"
```

On WSL, `0.0.0.0` listens on every interface of the distribution.
With the default NAT network, callers on the Windows host and its
WSL distributions can reach it. Two Windows settings can extend
access to the local network (LAN).

| Setting | Effect |
|---|---|
| `networkingMode=mirrored` in `%USERPROFILE%\.wslconfig` | WSL shares the host interfaces. The proxy can answer on the LAN. |
| A `netsh interface portproxy` rule into WSL | Windows can forward a LAN port to WSL in either mode. |

`dr-doctor` reads `networkingMode` from `[wsl2]` and checks the rules from
`netsh`. It reports that access stays on this machine, also reaches the
LAN, or could not be established.

It reports "not established" for `consomme`, which WSL can use if NAT
fails. It gives the same answer if it finds `networkingMode` outside
`[wsl2]`, because older versions used `[experimental]`. WSL treats
unrecognized values as NAT, so Draugr uses the NAT result for them.

The Ollama example uses its own nginx instance. It can run without root
and leaves `/etc/nginx` alone. Read its README before you start it.
To start it on each `dr-up`, use the trusted `post-up` hook on the host.
[Ollama proxy example](../share/ollama-proxy/)

Path filtering can limit access to administration. It does not limit
GPU use or the data in a prompt. To restrict requests by model, a proxy
would need to read the request body.

### Reach ports in shared configuration

<a name="a-port-number-in-a-shared-file-is-a-guess-about-your-machine"></a>

A shared `.draugr.conf` with `DRAUGR_WSL_REACH="5432"` opens access to whatever service uses port 5432 on the WSL machine of whoever runs it.
Use `DRAUGR_WSL_REACH="@db"` to let each machine name its own port.
If a binding is missing, `dr-up` stops and prints the command to add it.
A port opened through a binding gives the mound the same access as a port opened directly.
[Names for host values](CONFIG.md#names-for-host-values)

`dr-up` passes each list to `dr-reach <machine> --only`, once for `win` and once for `wsl`. Draugr records the ports that it opens from that project's configuration under `$DR_RUN_DIR`, with a separate record for each machine, so a reconcile of one side cannot close the other side's ports.
If a binding changes from 5432 to 5433, the next successful run opens 5433 and closes 5432.
An empty list closes all recorded ports of that machine for that project.

Draugr reports other rules and leaves them open. The rules themselves cannot tell Draugr who created them.
If a name no longer resolves, use `dr-reach wsl --close 5432` to close the port by number.
The configuration gate lets commands that only report or remove access run.

### The bindings table

Draugr reads `~/.config/draugr/names` as data. Each row holds a type, a name, and a value.
A process with write access to the table can change which host ports or paths the mound can reach.
Keep this table with the rest of your private configuration. Only `dr-name` writes it.

`dr-name` creates a temporary file with a unique name and sets mode `600` before it writes the table.
It then renames the temporary file. A lock protects the whole operation, from the read through the rename, so two writers cannot lose an edit.
`dr-doctor` reports the protection of the table alongside the trust file.

Each binding must fit on one line. A newline in a value would add a second row, so `dr-name` refuses the value.
Draugr reports an invalid row separately from a missing binding. Either problem stops a command that would act on the configuration.

If Draugr skips a configuration file, `dr-name check` returns `2` for an incomplete result.
A problem it already found still returns `1`. It returns `0` only when the review is complete and every name resolves.

## The credential a mound never needs

For read access to a private repository or SDK, clone it on the host.
Then add a read-only mount such as `/mnt/c/Code/SomeEngine:ro`. Keep the
host credential on the host. [`DRAUGR_MOUNTS`](CONFIG.md#draugr_mounts)

In clone mode, `origin` points to the read-only source mount.
Fetch and review the agent's work on the host with `dr-sync` and
`dr-diff`. Use `dr-merge` if you accept the changes. Open pull requests
or publish packages from the host after review.

The agent still needs its own sign-in. sbx holds that credential on
the host and adds it to the agent's requests.
[Running the agent on a local model](#running-the-agent-on-a-local-model)

If you add a credential with `sbx secret`, scope it to
`--sandbox <mound>` and give it only the access it needs. A token from
`gh auth token` can have broad access to repositories under your account.

The agent can send any file it can read to its model provider.
Before you mount source under a license, read the license terms.

## Running the agent on a local model

Set `DRAUGR_MODEL` to select the model. Set `DRAUGR_MODEL_URL` to name
its server. The sandbox network policy still controls where programs
in the mound can connect. The default rules include AI service endpoints,
package managers, and code hosts. [`DRAUGR_MODEL`](CONFIG.md#draugr_model)
[The network policy](#the-network-policy)

The sbx proxy adds credentials from the host. In a mound test, a request
to `api.anthropic.com` gave the same result with a junk bearer token,
the proxy sentinel, and no authorization header. Outside the proxy,
requests returned `Invalid bearer token` and
`x-api-key header is required`. The proxy rewrites the header for
`api.anthropic.com`, `console.anthropic.com`, `claude.ai`,
and `mcp-proxy.anthropic.com`.

Set credentials for these endpoints with `sbx secret` on the host.
A credential for one sandbox takes priority over a global one.
The proxy replaces credentials set inside the mound, including through
`DRAUGR_ENV` or the placeholder `ANTHROPIC_AUTH_TOKEN`.

Sign-in applies to existing mounds. If a token expires, prompts can fail
with 401. `SBX_CRED_ANTHROPIC_MODE` reports `none` for an OAuth login and
for a missing credential. [TROUBLESHOOTING.md](TROUBLESHOOTING.md)

### Making the claim true, and what it costs

If the code must stay on the machine, restrict the network policy as
well as the model URL. Run `dr-policy --defaults` to read the inherited
rules. Use `dr-policy --check <host>` to read the result for one host.
Add kit `deny` rules for hosts the work does not need.

A mound without access to package repositories cannot install packages
from them. Arrange for the kit to install dependencies from a cache if
the project needs them. Blocking code hosts can also stop dependency
fetches. Add access one rule at a time for the work you need to do.

### The trade runs both ways

A model on your host needs a port that the mound can reach.
Open only the port that exposes the model operations you want.
[Opening a port of your own machine to the mound](#opening-a-port-of-your-own-machine-to-the-mound)

### Why the default port is 11435

Ollama serves queries and administration on port `11434`.
`DRAUGR_MODEL_URL` defaults to port `11435` for the query proxy.
[`DRAUGR_MODEL_URL`](CONFIG.md#draugr_model_url)
[Ollama proxy example](../share/ollama-proxy/)

```
Ollama        127.0.0.1:11434    loopback only - not even the mound can reach it
proxy         0.0.0.0:11435      the only way in, query-only
the mound     DRAUGR_WSL_REACH="11435"
```

The example rules gave these results with nginx 1.24.0 and Ollama 0.32.14.

```
POST /v1/messages            200      POST /api/pull        403
POST /v1/chat/completions    200      POST /api/create      403
GET  /v1/models              200      DELETE /api/delete    403
GET  /api/version            200      GET  /v1/files        404
```

Claude Code uses `/v1/messages`. The proxy rules allow that path as part
of the `/v1/` prefix. In this test, that prefix contained no management
operations.

Draugr probes the configured endpoint. For this setup, `GET /healthz`
returns `200` from the proxy and `404` from Ollama itself. If no server
answers, `dr-go` stops before it attaches. [Model endpoint checks](CONFIG.md#what-checks-that-the-model-is-really-there)

`DRAUGR_ENV` sets variables in the agent session. The same `dr-trust`
decision covers the shell code in the project configuration.
Draugr rejects `PATH` and `HOME` because those values replace the
session's existing paths and can stop the agent from starting.

### What this does not buy

The model location leaves the other sandbox boundaries in place.
If you use a company gateway or another hosted endpoint, its operator
can read requests and keep logs. The agent can include any data it
can read in its requests.

A model that fits on one GPU can have trouble with long sequences of
tool calls. Try the model on the kind of work your project needs.

## The forge, if you turn it on

Forge gives a mound access to a Windows VM. To enable it, name the VM in
the trusted project configuration. `DRAUGR_FORGE` is empty by default.
[`DRAUGR_FORGE`](CONFIG.md#draugr_forge)

Inside the guest, the agent signs in as a Windows Administrator.
In tests, the SSH session could write to System32, read HKLM, and control
services without a prompt. The mound's source mount and credential scans
do not protect files inside the guest. The agent can recover the guest
passwords. [Forge passwords](FORGE.md#the-two-passwords-and-why-they-are-not-one)

`dr-forge key add` asks the mound to generate a key and transfers the
public key. It adds the key to
`%ProgramData%\ssh\administrators_authorized_keys`. Windows OpenSSH uses
this file for Administrator logins, including the account named `forge`.
The WSL Forge key also grants Administrator access. When you accept a
key from a running mound, you trust it to supply the right public key.
Draugr cannot tell who else holds the private key.

To block new logins with a managed key, run `dr-forge key rm <mound-name>`.
Existing SSH sessions keep their access. An Administrator can leave
other credentials or programs that keep running. If the guest is
compromised, rebuild it from a trusted source.

An Administrator can edit the key comments inside the guest. Draugr
replaces control characters when it displays them. It suggests a host
revocation command only for a comment that matches a managed mound name.

On a gateway that serves the vault in its `post-up` hook, `dr-up` can
share additional read-only mounts named in `DRAUGR_FORGE_EXPORTS`.
It names the additional shares `mount-<slug>`. The list defaults to empty. Set it in the gateway's
trusted `.draugr.conf` or `.draugr.local.conf`.
[`DRAUGR_FORGE_EXPORTS`](CONFIG.md#draugr_forge_exports)

The gateway publishes SMB on Windows `127.0.0.1:18445`.
Other host processes can reach it. In tests, other mounds with a
`localhost:18445` reach rule could also reach that listener. SMB requires
the Samba password for `agent`. The host keeps it in
`~/.ssh/draugr_vault_smb.pass`. The guest also has a copy.
[Windows reach rules](CONFIG.md#draugr_win_reach)

`lib/forge/gateway-shares.sh` uses `findmnt` to make sure that the exact
mount point has `ro`. Generated shares set `guest ok = no` to require
sign-in and `follow symlinks = no` to prevent access through links.

The current gateway template stops Samba if the vault path is unset or
the password file is missing. An older gateway can still serve shares
with the credential in Samba's database. Run `dr-forge doctor` in the
gateway project to detect this. Update its `post-up` hook or stop Samba
before you rely on password-file removal to stop sharing.

Remove exports before you remove the gateway role or its hook.
If you retire the gateway, stop Samba.

The guest has no network adapter, IP route, or DNS server of its own.
Its network requests use the gateway mound's sbx policy. Tests found
that a guest Administrator could not reach the network another way.
The AppSandbox daemon manages VM creation, startup, shutdown, and
removal. Its bearer token stays on the host. The mound receives SSH
access to the guest on one port.

### Five things worth knowing before you enable it

- An agent can use a store account that you sign in to inside the guest.
  Stores such as Fab sell assets. The Unreal kit allows `**.fab.com` and
  `**.epicgames.com`. Use a store account without a saved payment method.
  That account has its own library.
- `gpuMode=1` gives guest code access to the real host GPU and display
  drivers through GPU passthrough. This exposes those drivers to guest code.
- `dr-forge init` installs a task that can capture the guest desktop.
  `dr-forge pull` copies the image to the host. It can contain open apps,
  including signed-in pages. The task runs on request and has no trigger.
- If `DRAUGR_FORGE_NOSCAN` is `*`, it declares that real-time protection
  is off in the guest. `dr-forge init` reports the setting. The guest can
  still connect to the internet through the gateway.
  [`DRAUGR_FORGE_NOSCAN`](CONFIG.md#draugr_forge_noscan)
- `draugr-visible` lets the agent put a window on the guest desktop, with a
  title and a colour it chooses. This adds no privilege: the agent is already
  an Administrator in the guest and could already start a program in session 1
  by hand. What is new is that it can ask for your attention, and that the
  window it opens looks like any other window on that desktop. Read what a
  window asks for before you answer it, and treat a prompt for a password or a
  card the way you would treat one that arrived in a browser.
  [`draugr-visible`](FORGE.md#a-window-the-operator-can-see-draugr-visible-designed-and-built)
- `draugr-visible` reads scripts from `C:\Draugr\jobs` and runs them in the
  guest session you see. An account with write access to the store can
  change what runs there. Draugr refuses links in the paths to the job
  store and code directory. It compares the scheduled task with the
  expected action and account.

  Draugr reports the owner and unexpected write entries for both
  directories. This includes rights to delete files, change permissions,
  or take ownership. The report lists access entries. Actual access also
  depends on group membership and deny entries. Draugr never changes a
  Windows permission, here or anywhere else. If you find an unexpected
  account with write access, use a location that only your account and
  administrators can write to.

  Other local accounts can usually read `C:\Draugr` on a default install.
  Treat job scripts and logs as readable by anyone with an account in the guest.
  [the job store](FORGE.md#the-job-store-and-draugr-job-designed-and-built)

### One alias, every VM

Each Forge SSH alias resolves to Windows loopback port `18022`.
The tunnel supervisor chooses which VM answers. A stale alias can reach
a different guest after you delete the VM it names. Use `dr-forge doctor`
to see which VM answers before you push. `dr-setup --forge` writes one
wildcard SSH block for this shared port.

### What claims a layer, and the one file that remembers

A differencing disk stores changes from its parent disk. A write to
the parent can damage a child disk. `dr-layer thaw` and `dr-layer drop`
stop when they find a child. Earlier versions scanned three locations
and could report "children none" if the child was elsewhere.

`Get-VHD` does not list a disk's children. When Draugr creates a child,
it records the child, parent, and chain ID in
`%ProgramData%\Draugr\forge-parents.json`.
[How Forge tracks disk children](FORGE.md#which-disks-difference-from-this-one-and-why-a-scan-is-not-enough)

A record can stop an operation. It grants no permission to delete or
write a disk. `dr-layer drop` still uses `-Name` and `-Root` and checks
the disk it resolves. A bad record can stop a command. A missing record
leaves only the results from the scan. Use `dr-layer list` to see the file
and its contents without elevation. A refusal names the file.

Draugr uses `%ProgramData%` so that regular and elevated commands use
one record. Elevation can run the command as a different account.
Under `%LOCALAPPDATA%`, each account would use a separate record.
In tests, all local users could read a new directory in `%ProgramData%`.
The owner, Administrators, and SYSTEM could write it. Local users can
therefore see layer names and paths in the record.
[Where the trust record itself can live](#where-the-trust-record-itself-can-live)

---

## Things Draugr refuses to do

Draugr stops in the cases below. When a way to continue exists, the table lists it.

| Refusal | Override |
|---|---|
| `dr-go` with a dirty tree: the clone contains only committed history | `dr-go --dirty` |
| `dr-go` with files that look like credentials in reach | `DRAUGR_SCAN_FAIL=warn` |
| `dr-rm` with commits that you did not fetch | `dr-rm --force` |
| `dr-rm` with memory that you did not export | `dr-rm --force` |
| `dr-merge` onto a dirty tree | commit or stash first |
| A source of a project configuration that you did not accept | `dr-trust` |
| `dr-data pull` with incoming files that look runnable | accept at the prompt, after `dr-data diff` |
| `dr-data pull` that offers an absolute or `..` path | none: examine the mound |
| A repo that is not on a Windows drive | none: `sbx` cannot mount it |
| A directory that is not a git repository | [`DRAUGR_ON_MISSING_REPO`](CONFIG.md#draugr_on_missing_repo) |
| `dr-forge rm` when the folder of the VM holds a frozen layer, a read-only disk, or another VM | none: move the disk out first |
| `dr-forge base` when a baseline already exists | none: only the first snapshot captures the current state |
| `dr-forge base` when the guest does not shut down gracefully | none: Draugr takes no baseline from a guest whose power was cut |
| `dr-forge rollback` without confirmation | `dr-forge rollback -y` |

A writable mount gives the agent access to the files in your working
tree. `dr-go` asks before you attach to a mound with that mount.

`DRAUGR_CLONE` applies when Draugr creates a mound. A mound created with
`DRAUGR_CLONE=false` can keep its writable mount after you change the
setting. `dr-go` reads the mount state from `sbx inspect <name> --json`.
In tests on sbx 0.53, each `host_mount` listed its `read_only` flag. With
`--clone`, the repository mount at `/run/sandbox/source` was read-only.
`dr-go` prompts if the repository mount is writable or its mode is unknown.
`dr-status` reports the current mode. It names the setting if it differs.

Draugr stops if it cannot find a named kit. Otherwise it could create a
mound without the kit's deny rules. If the default kit location is
absent and you did not name a kit, Draugr continues.

---

## What Draugr itself touches

Project setup can write `.draugr.conf`, `.draugr/`, and entries in
`.gitignore`. The create modes of `DRAUGR_ON_MISSING_REPO` also create
`.git`. Draugr writes user configuration to `~/.config/draugr` and
memory exports to `$DRAUGR_MEM_STORE`.

The trust record `~/.config/draugr/trusted` uses mode 600. It stores a hash
for each accepted configuration. Editing a trusted file changes the hash.
Draugr skips that configuration until you accept it again.

---

## Reporting something

If Draugr gives access that this guide says it blocks, report it as a
security bug. Include the repository path format and the output of
`dr-doctor` and `sbx version`.
