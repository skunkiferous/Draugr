# Workflow

Start a session, review the agent's commits, and publish the changes you accept.

## The loop

```bash
cd /mnt/c/src/myproject

dr-go                    # preflight, mound, agent
                         # ... the agent works and commits inside the sandbox ...
                         # Ctrl+D when you are done

dr-sync                  # fetch its commits onto draugr/main
dr-diff                  # review what it actually did
dr-merge                 # accept it
git push                 # publish, exactly as you always did
```

`dr-go` checks the daemon and scans for files that may hold credentials.
It creates the mound with your kit if needed, imports memory, and attaches
to the agent. Later runs can reuse the mound.

With the default `DRAUGR_AUTO_SYNC=true`, Draugr fetches commits when you
leave the agent. Use `dr-diff` to review them and `dr-merge` to accept them.

## Ctrl+Z, and the shell you did not have to open

Press **Ctrl+Z** to suspend the agent. You get a shell in the mound's
repository clone with the agent's environment.

```bash
agent@draugr-myproject:/c/src/myproject$ ls -la node_modules/.bin
agent@draugr-myproject:/c/src/myproject$ fg      # back into the agent, exactly as you left it
```

Run `jobs` to list the suspended agent and `fg` to resume it. Use Ctrl+D
from the agent to leave the session.

SSH gives the mound its own terminal with job control. With `sbx run`,
Ctrl+Z suspends the Windows relay. The session can then end with
`inspect exec: context deadline exceeded`. Draugr uses SSH by default.
[Attach setting](CONFIG.md#draugr_attach)

Run `dr-shell` for a separate shell while the agent keeps running.
`dr-shell --root` starts that shell as root.

## Three repositories

Your project has a remote, a host repository, and the agent's clone.

```
      YOUR REMOTE  (origin)
           ▲  │
      push │  │ pull                    ← unchanged, exactly as you always did it
           │  ▼
      HOST REPO  ◄────── dr-sync ──────  SANDBOX CLONE
   /mnt/c/src/myproject                 (inside the microVM)
           │
           └──── mounted READ-ONLY ────►  visible at /run/sandbox/source
```

In clone mode, the agent can read the host repository through the
read-only mount. It writes to its own clone. Fetch its commits to the
host, review them, and publish the changes you accept from the host.

## Reviewing

`dr-sync` fetches into a remote-tracking branch. Your current branch
and working tree stay in place until you merge.

| Command | What it shows or does |
|---|---|
| `dr-log` | what is new, that you did not see |
| `dr-diff` | the full changes: host tree against the work of the agent |
| `dr-merge` | accept it: a merge, or `--pick <sha>` to take one commit |

`dr-diff` uses a three-dot diff to show what the agent added since
your branches split. `dr-merge` needs a clean working tree. It returns
success when there is nothing to merge.

## Sending work the other way

When you commit something on the host that the agent needs, send it to the mound.

```bash
dr-send
```

The mound fetches through the read-only mount into `host/<branch>`.
Its current branch stays in place. The host's tracking branch
`draugr/<branch>` can still be behind after a successful send.

| | |
|---|---|
| `N commit(s) not in draugr/main. Use dr-send.` | the mound never saw them |
| `N commit(s) delivered, not merged. Use dr-send --merge.` | they are in there, but nobody took them |

The agent can run `git merge host/main` in the mound. From the host,
use `dr-send --merge` to fast-forward a clean clone on the branch you sent.

To copy an uncommitted file, such as a log or scratch output, use `dr-cp`.

```bash
dr-cp <path-in-mound> <destination>
```

---

## Working with data files

Use `DRAUGR_DATA` to transfer large or unfinished data files alongside
the Git history.

```bash
DRAUGR_DATA="tmp/** *.parquet scratch/raw/"
DRAUGR_DATA_PUSH=auto        # dr-up pushes before the agent starts
DRAUGR_DATA_PULL=manual      # you run dr-data pull when you want results back
```

Draugr uses rsync over the same SSH transport as `dr-sync`. The paths
stay the same relative to the repository on both sides. A script can
read `tmp/raw/2024.parquet` in either working tree.

| | |
|---|---|
| `dr-data status` | dry run, both directions: what moves, and how much |
| `dr-data diff` | what a pull **changes**, as a real diff where possible |
| `dr-data push` | host → sandbox, the host wins |
| `dr-data pull` | sandbox → host, the sandbox wins |

- The clean-tree check skips matching files. Changed data can go to the
  mound even when Git has no commit for it.
- Put scratch files in `.gitignore` to keep them out of commits.
  Tracked files can match too. For example, `DRAUGR_DATA="*.tsv"` can
  send uncommitted data edits through rsync. Use Git to review committed
  changes. Keep `DRAUGR_DATA_PUSH=auto` if the agent needs those edits.
- rsync sends only changed data after the first transfer. In one test,
  adding 21 bytes to a 3 MB file sent 375 bytes on the next push.
- A pull stages files first under `%LOCALAPPDATA%\Draugr\stage`. Draugr
  checks the paths and file types that it would publish. One refused
  path stops publication of the whole pull. Both steps use hard links.
  Keep the staging root and project on the same volume, or move the
  staging root with `DRAUGR_STAGE_ROOT`.
- Data pushed through rsync belongs to the agent in the mound. A copy
  through sbx starts with root ownership. `dr-cp --to` tries to give
  that copy to the agent.

A transfer takes the version on its source side. If both sides changed
a file, select the source you want to keep. `dr-data status` previews
both directions. The default `DRAUGR_DATA_DELETE=false` protects the
agent's generated data when a file disappears from the host.

For data the agent only reads, add a read-only mount such as
`DRAUGR_MOUNTS="/mnt/c/data:ro"`. The mound can read the original files
without copying or changing them.

## A project that depends on the one next door

Each mound has one project repository. To make a sibling available,
add a read-only mount or publish a kit.

| | |
|---|---|
| **Mount it read-only** | `DRAUGR_MOUNTS="/mnt/c/Code/Sibling:ro"`: your live working tree, with uncommitted edits |
| **Package it as a kit** | the version that you last published, fixed until you publish again |

Draugr mounts the path in the same position relative to the clone.
The project can still use `../Sibling`.

```text
/c/Code/MyProject      ← the clone, writable
/c/Code/Sibling        ← the mount, read-only
```

Use a mount when developing the two projects at the same time. It
shows the current files, including uncommitted changes. Use a kit
for a specific release or when the dependency needs installation.

`dr-scan` checks the current repository. Review extra mounts yourself
before adding them. The agent can read files such as `.env` in them.

Draugr sets mounts when the mound is created. If the list changes,
`dr-up` reports it. Run `dr-up --recreate` to apply the new list.

### Mount a directory whose path varies by host

A shared `.draugr.conf` can refer to a sibling directory by name. Set the path for that name on each host.

```bash
# .draugr.conf, committed
DRAUGR_MOUNTS="@sibling:ro"
DRAUGR_REQUIRES="@sibling"
```

```bash
dr-name set path sibling /mnt/c/Code/Sibling     # Set the path on this host
dr-name check                                    # Make sure that the host can resolve the names
```

If a binding is missing, `dr-up` stops and prints the command that adds it.
`dr-doctor` lists the names that the project needs and their values on this host.
Use paths without spaces for `DRAUGR_MOUNTS` and `DRAUGR_REQUIRES`. Both keys split their entries on whitespace.
[Names for host values](CONFIG.md#names-for-host-values)

---

## WSL paths inside a mound

A mound mirrors the Windows drives. `C:\Code\MyProject` is at
`/c/Code/MyProject` inside it. WSL, `.draugr.conf` and most documentation
spell that same place `/mnt/c/Code/MyProject`, so a path copied from any of
them fails inside a mound for one missing prefix.

The starter kit that `dr-init` writes links the two spellings together, so
both work:

```text
/mnt/c -> /c
/mnt/d -> /d
/mnt/e -> /e
```

The links are made while the kit installs, which happens before sbx puts the
repository in the workspace. They point at nothing for that moment and start
resolving when the mount appears.

A project that does not want them deletes the command from its own
`.draugr/kit/spec.yaml`. An existing project does not get them by itself: its
kit is already committed, so add the command to that kit, or keep the links
in a separate kit and name both in `DRAUGR_KIT`.

If you take the second route, look at what the other kit does to `/mnt`
itself. A kit that carries `[ -e /mnt ] || ln -s / /mnt` makes `/mnt` a link to
`/`, and then `/mnt/c` is `/c` — the drive mirror, not a directory to replace.
This command refuses to run at all in that case and says so. Delete that line
from the other kit rather than relying on the refusal.

The command is longer than it looks like it needs to be. Three shorter forms
were each tried and measured wrong:

- `[ -e /mnt ] || ln -s / /mnt` does nothing at all when `/mnt` is already
  there, with exit status 0 and no output. Whether it is there is not
  something a kit can assume: one codex mound here held an empty
  `/mnt/c/Temp`, and another, built from a different codex kit digest, had no
  `/mnt` at all. Where the guard does link, `/mnt -> /` makes `/mnt/mnt/mnt`
  resolve without end. Twenty-five levels of it still resolve, `find -L`
  stops with `File system loop detected` and exit status 1, and `grep -R`
  warns `recursive directory loop`.
- `ln -sfn /c /mnt/c` puts the link INSIDE an existing directory, giving
  `/mnt/c/c -> /c`. It does not replace the directory, does not fail, and
  prints nothing.
- `rmdir /mnt/c` before linking fails, and unlike the other two it fails
  loudly: exit status 1 and a message, `Directory not empty` when the
  directory holds anything, `No such file or directory` when there is no
  `/mnt/c` to remove.

So each drive is handled on its own, in a loop over the three letters: an
existing link is left alone, the empty directory TREE is removed with
`find $m -depth -type d -exec rmdir {} +`, and then the link is made.

Two checks come before any of that, because the command runs **as root**:

- `/mnt` itself has to be a real directory. If it is a symlink, or a file, the
  command prints one line and does nothing. The removal would otherwise follow
  the link: with `/mnt -> /`, the tree it walks is the drive mirror, and in a
  measured stand-in root it took six directories, including an empty mount
  point, and then reported that it had left things alone.
- a drive that holds a file is left alone **before** anything is removed,
  found with `find $m ! -type d -print -quit`. `rmdir` refuses a directory
  that holds a file, so the files themselves were never at risk — but the
  empty directories beside them were, and the command said it had left the
  drive alone after removing them.

---

## Memory

`dr-stop` keeps the mound disk. `dr-rm` deletes it, so export memory
and conversations before removing a mound that holds them.

| | |
|---|---|
| `dr-mem status` | where memory is on each side, and how much |
| `dr-mem export` | mound → `$DRAUGR_MEM_STORE` |
| `dr-mem import` | store → mound |
| `dr-mem diff` | what each side knows that the other does not |

With the default `DRAUGR_MEM_SYNC=auto`, Draugr exports when you leave
the agent and imports on `dr-up`. Automatic import only fills an empty
target. `dr-rm` and `dr-up --recreate` stop if they find unexported
memory or conversations. `--force` skips those checks.

Memory contains the agent's notes. A transcript records the conversation.
`--continue` reads the newest transcript. By default, export includes
that transcript with memory. To change the amount, set
`DRAUGR_MEM_TRANSCRIPTS` to `off`, `newest`, or `all`. Export reports
the amount, the host path, and the command to delete the copy.
[Transcript setting](CONFIG.md#draugr_mem_transcripts)

Leave the agent before exporting. A running agent can write between
turns. Draugr checks for an active agent and open files, and compares
hashes before and after the copy. A failed export keeps the last
complete store.

> ### The project-key trap, handled
> Claude Code names its memory folder from the project's absolute path.
> The same project has a different key in each environment.
>
> | Where you ran the agent | Path | Project key |
> |---|---|---|
> | Windows | `C:\src\myproject` | `c--src-myproject` |
> | WSL | `/mnt/c/src/myproject` | `-mnt-c-src-myproject` |
> | Sandbox | `/c/src/myproject` | `-c-src-myproject` |
>
> `dr-mem` uses the destination key so Claude Code finds the files. It
> makes the agent (UID 1000) their owner because sbx copies as root.

To move existing Claude Code memory from the host, run the import.

```bash
dr-mem import --from-host
```

The agent can read imported memory as instructions. Review context
from other sources before importing. If Draugr did not write the
memory store, import asks before proceeding.

### The same commands, a different shape: Codex

Codex stores context under `$CODEX_HOME` (`/home/agent/.codex` by default).
The home can hold context from every project that used it. Draugr's
usual setup uses one project per mound.
[Codex recovery details](AGENT-SUPPORT.md#codex-context-recovery)

Draugr transfers selected memories, session transcripts, indexes,
and databases. A test on codex-cli 0.167.2 exported a conversation
that used `thread_history_1.sqlite` and `state_5.sqlite`, then resumed it
in a fresh mound.

Leave Codex and its background server before a transfer. If the
server keeps running, use `dr-stop && dr-mem export`.
With `DRAUGR_STOP_ON_EXIT`, `dr-go` retries export after it stops the
mound. An active writer, an unknown writer, or a changing hash stops
the transfer. Leave the mound detached until it finishes.
[Stop on exit](CONFIG.md#draugr_stop_on_exit)

Import keeps the target's memory generation setting. Check it with
`dr-mem status` while the mound runs. Turn it on separately if needed.

```bash
dr-shell -- codex features enable memories    # or turn it on yourself
```

For host context, review a dedicated directory and use `--source`.
Draugr refuses `--from-host` for Codex because the home can span unrelated
projects. Keep credentials and config out of staging. Draugr also
refuses a separate SQLite home.

### `AGENTS.md` and `CLAUDE.md` are not memory

Put project instructions in tracked files such as `AGENTS.md` for Codex
or `CLAUDE.md` for Claude Code. The files arrive with the rest of the
clone. When the agent edits one, fetch the change with `dr-sync` and
review it with `dr-diff`. Use memory for notes the agent keeps between
sessions.

## Skills

The shared skills store remains after `sbx rm`. A mound created with
sbx 0.53 mounts it read-only by default. In a test, a mound from an
older sbx kept its writable mount after an upgrade. Recreate an older
mound to change its mount mode. Host changes to the store still reach
mounds that read it.

> ### One store, two mount paths, both of them read
>
> sbx mounts the same store at `~/.claude/skills` for Claude Code and
> `~/.agents/skills` for Codex. Both agents listed a marker skill when
> asked to report their skills without using the shell.
>
> ```text
> claude:  draugr-probe · dataviz · update-config · simplify · claude-api · …
> codex:   imagegen · openai-docs · plugin-creator · skill-creator · skill-installer · draugr-probe
> ```
>
> Only the shared store contained `draugr-probe`. Codex saw a second marker
> as soon as the host added it, without a restart. Skills in the store can
> reach every mound that mounts it.

Older mounds with write access can leave skills for other agents to read.
Use `dr-skills` to review the store. Its report includes hidden directories.
A test found that Claude Code listed a hidden entry called `.hidden-probe`.

| | |
|---|---|
| `dr-skills list` | what is in the store, and whether you can decline the mount on this machine |
| `dr-skills diff` | what is new or changed since your last accept |
| `dr-skills accept` | record the current contents as reviewed |
| `dr-skills import` | fill the store from your own host skill directories |
| `dr-skills install` | put the skills of Draugr into the store |

### What Draugr ships, and why

Draugr ships four skills that explain the mound's setup and give the
agent the commands to ask the operator to run on the host.

| skill | what it teaches |
|---|---|
| `draugr` | where the agent is, what only you can change, and how to ask for it in four lines |
| `draugr-kit` | the network allow list and the install commands of the project, in either kit format |
| `draugr-handoff` | moving work, files and ports across the boundary, and why a push cannot work |
| `draugr-recreate` | what a rebuild destroys, and the order that saves each thing first |

`dr-skills install` lists the shipped skills and asks before copying
them into the shared store. `dr-skills diff` reports later changes.
`dr-doctor` reports changes that need review and counts installed
Draugr skills.

```text
  ! skills store                       2 entr(ies), a change is not reviewed
  · draugr skills                      1 of 4 in the store
```

The first line warns about an unreviewed change. The second reports
optional skills and is hidden by `--quiet`.

### Letting the agent build the kit

Install the `draugr-kit` skill so the agent can identify setup
commands and blocked hosts during a build. A rule added with
`dr-policy --allow` applies to the running mound immediately, so the
agent can retry in the same session.

```bash
dr-skills install            # once per machine
dr-go                        # the agent builds; it fails; it stops and asks
dr-policy --denied           # the proxy's list — correct whatever the toolchain
dr-policy --allow <host>     # per host you accept; the agent retries immediately
   # … until the build is clean …
dr-diff                      # review the install commands the agent wrote
dr-merge                     # take them out of the mound
dr-kit adopt                 # write the hosts into the kit, from the daemon's own record
dr-kit validate              # schema check, before a recreate destroys a working mound
dr-up --recreate             # the real test: commands.install only runs at create
```

Merge the agent's changes before `dr-kit adopt`. Adopt edits the kit,
and `dr-merge` needs a clean tree. `dr-kit adopt` reads the proxy's
record, adds opened hosts to the kit's runtime allow list, and skips
entries already there.

Use `dr-policy --denied` to see blocked hosts. In a test, a single
blocked host made curl print nothing, Git name the host, and pip
report `Could not find a version that satisfies the requirement`.
The proxy recorded the same refusal for all three.

The operator decides which hosts to allow. Opening a host for the
running mound creates a temporary rule. A rebuild removes that rule
unless the kit records it. `dr-rm` and `dr-up --recreate` check for
rules that need adoption. Run `dr-kit adopt` before rebuilding.

The full install phase runs when sbx creates the mound. Install
commands run before the workspace fills. Use the project's read-only
source path where needed. If sbx reports a 500 error, read the
sandboxd log entry that `dr-up` prints.
[Installation failures](TROUBLESHOOTING.md#dr-up-fails-with-500-internal-server-error-failed-to-run-sandbox-container)

`dr-scan` can list shared skills when you run `dr-go`.
[Shared skills and access](SECURITY.md#trap-2--the-skills-store-is-a-writable-door-out)

## Ending a session

| | |
|---|---|
| `dr-stop` | shut down the mound. Filesystem, login and memory all stay |
| `dr-stop --all` | stop **each** running sandbox on the machine, after a list of them |
| `dr-rm` | **destroy it.** Refuses until commits are synced and memory is exported |

Use `dr-stop` to free memory and keep the mound's files for the next
session. `dr-rm` removes the clone. Before removal, it checks every
branch in the mound for unfetched commits, which can start a stopped
mound. It also checks for memory, conversations, and temporary rules
that you still need to save.

## Moving a project to another machine

`dr-archive` packs four parts of a project into one file. A `git clone` carries only the first.

| What | Where Draugr keeps it | Travels with a `git clone`? |
|---|---|---|
| Git history | The repository, including `refs/draugr/**` | Yes |
| Data files | The working tree, including files that Git ignores | No |
| Agent context | `$DRAUGR_MEM_STORE/<key>/<agent>/`, where the key depends on the repository's Windows path | No |
| Named kits | The kit store that projects share on the host | No |

Run the export from the source repository. On the target host, use `info` to read the archive's `MANIFEST` without extracting it.
Use `verify` to make sure that every file matches its recorded hash. Then import the archive.

```bash
dr-archive export                                  # Write <project>.draugr.tar.gz
dr-archive info    myproject.draugr.tar.gz
dr-archive verify  myproject.draugr.tar.gz
dr-archive import  myproject.draugr.tar.gz --into ~/code/myproject
```

Import computes the memory store key from the target repository's Windows path. Data files keep their paths relative to the repository root.
If the repository already exists, import puts the bundle refs under `refs/draugr/imported/<leaf>/*`. The local mound keeps its `draugr/<branch>` ref.

Kits go into `.draugr/imported/kits/` in the target. `dr_kit_resolve` searches the repository before the shared kit store.
Import leaves the shared store alone because a kit can set network policy or run startup commands for other projects.
The receipt can print a command to unpack the plugin library by hand.

Import accepts an existing data file if its contents match. This is common when Git tracks the same file.
If the contents differ, move the existing file aside or use `--force` to replace it.

After import, read the project configuration. Run `dr-trust` to accept it. Then run `dr-name check` in the target repository.
Import prints both commands. Until you trust the configuration, Draugr cannot read the names it declares.
Use `dr-archive info` to see what the source host bound. `dr-mem import` asks before an agent reads context from an archive.

Use `--no-data` to leave out project data. Use `--plugins` to include the shared plugin library.
Use [`DRAUGR_ARCHIVE_MAX`](CONFIG.md#draugr_archive_max) to limit the size of an export.
[Archive security](SECURITY.md#archives-from-another-machine)

---

## What is durable, and what is not

Fetched commits stay in the host repository when you remove the
mound. By default, `DRAUGR_AUTO_SYNC=true` runs `dr-sync` when you leave
the agent. The refspec `+refs/heads/*` fetches all branches.

The time between a new agent commit and your next sync matters. A
host reboot once left empty objects in a running mound's repository.
The work already fetched to the host was safe, but the clone could
not be recovered.

If you disable auto-sync, run `dr-sync` yourself. Run `dr-stop` when
you finish using a mound, or `dr-stop --all` before shutting down
Windows. Set `DRAUGR_STOP_ON_EXIT=true` to stop it after the sync.
An idle mound used about 1.4 GB in a test. Starting again took about
four seconds. A stop also ends services on published ports.
[Stop on exit](CONFIG.md#draugr_stop_on_exit)

### Why there is no WSL shutdown hook

sandboxd runs on Windows on the named pipe
`\\.\pipe\docker_kaname_sandboxd`. Hyper-V runs the mounds under
`vmcompute`. WSL calls `sbx.exe` as a client. Shutting down WSL can
end WSL keeper processes. It cannot stop Windows Hyper-V mounds directly.

A shutdown script that calls `sbx stop` would have to run on the
Windows side. Check that you fetched the work before shutting down.
After removal, use `dr-sync --no-fetch` to see what the host kept.

### Agents invent branch names

The agent may use a branch such as `sbx-kit-lua-deps` or `feature/x`.
`dr-sync` fetches those branches too. `dr-log`, `dr-diff`, and `dr-merge`
use the branch in `DRAUGR_BRANCH` for review. `dr-sync` and `dr-status`
list other branches with unmerged work. Set `DRAUGR_BRANCH` for one
command to review or merge that branch.

```bash
DRAUGR_BRANCH=sbx-kit-lua-deps dr-diff
DRAUGR_BRANCH=sbx-kit-lua-deps dr-merge
```
