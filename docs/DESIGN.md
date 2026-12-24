# Design notes

Draugr uses Docker Sandboxes for isolation and adds commands for working with
those sandboxes from WSL. These notes explain the choices behind that workflow
and record approaches the project tested.

## Why this exists at all

An agent that runs directly on your machine with
`--dangerously-skip-permissions` can act with your access. A Draugr mound
limits what the agent can reach while letting it work without a prompt for
each tool call.

`sbx` creates the sandbox. Draugr connects your Git repository, agent memory,
and data files to it. The commands handle details such as the Git daemon on
Windows loopback and the different path-based keys for agent memory on the
host and in the mound.

### Prior art

In August 2026, before Draugr had code, the project surveyed existing sbx
wrappers. They included [sbxgo](https://github.com/HenrikPoulsen/sbxgo),
[sbx-toolkit](https://github.com/maxkrivich/sbx-toolkit),
[streamingfast/sbox](https://github.com/streamingfast/sbox),
[code-sandbox-console](https://github.com/ainova-systems/code-sandbox-console),
and others in [awesome-docker-sbx](https://github.com/ajeetraina/awesome-docker-sbx).

The tools had configuration files. The survey found gaps in fetching commits
from the sandbox, transferring memory, syncing data, and supporting WSL.
Draugr locates `sbx.exe`, translates between Windows, WSL, and mound paths,
and works with the Git daemon that binds to Windows loopback. WSL2 NAT
keeps it from reaching that loopback directly.

## Decisions, and what they cost

### Kits own the inside of the mound; Draugr owns the boundary

An sbx kit declares network allows and denies, install and startup commands,
published ports, seeded files, environment variables, and agent instructions.
sbx also supplies credentials through a host proxy. The secret stays on the
host. [Docker Sandboxes kits](https://docs.docker.com/ai/sandboxes/customize/kits/)

`DRAUGR_KIT` points to the kit. The project dropped the planned keys
`DRAUGR_NET_STRICT`, `DRAUGR_NET_ALLOW`, `DRAUGR_NET_DENY`, and
`DRAUGR_BOOTSTRAP` because kits cover those jobs. Use `dr-policy` to see the
effective rules or add a temporary rule to a running mound.

Draugr configures what the kit cannot see, including WSL paths, Git remotes,
the working tree, and the host's memory store. When `dr-up` creates a mound,
it records a hash of the kit directory. On later runs, it compares that hash
with the current files. Applying a changed kit can recreate the container,
so the operator chooses when to apply it.

### Bash, one script per verb

Bash is already available where Draugr runs. It avoids a binary release
pipeline or a Python package for the main commands. Separate scripts make it
easier to read a command before trusting it. A user can override one
command by placing a script earlier on `PATH`.

### Shell-syntax config rather than TOML or YAML

Shell configuration supports comments and computed values such as
`DRAUGR_WIN_PUBLISH="$(cat .ports)"` without a separate parser. Reading the
configuration runs its code as the host user. Draugr records approved
file contents for the same reason `direnv` asks for approval.

### Config provenance by snapshot-and-diff

Draugr saves each setting's value before and after it reads a configuration
layer. `dr-config` uses that comparison to show which file changed each
setting. The configuration files need no extra records.

Call `dr_load_config` once per process. A second call treats values set by
the first as environment variables and gives them priority over the files.

### `--clone` is the default, and `DRAUGR_CLONE=false` prompts every time

A clone gives the mound its own working tree. A writable bind mount lets
the agent change the host's working tree directly. Draugr asks for
confirmation when you use a writable mount. Configuration cannot turn off
that prompt.

### Names: `draugr-<leaf>` and the `draugr` remote

Draugr uses the repository's folder name to name the mound. It uses
lowercase letters and the characters sbx accepts. For example,
`My_Project` becomes `draugr-my-project`.

sbx names the image for an in-place kit addition after the mound. An image
name cannot contain uppercase letters. sbx cannot rename a mound, so an
uppercase name requires a rebuild before it can take a kit. The default
Git remote is `draugr`. Both names stay separate from the names sbx creates.

### `jq` is a dependency

Draugr uses `jq` to read JSON from commands such as `sbx ls --json`.
`dr-doctor` checks that it is installed.

### The forge is off by default, and `dr-forge` speaks verbs

A Forge is a Windows 11 VM with a desktop, GPU access, and an installed
toolchain. The operator manages the VM. An authorized agent can work
inside it over SSH. A Linux mound uses a different isolation model.
[Forge security](SECURITY.md#the-forge-if-you-turn-it-on)

To use Forge, name the VM in `DRAUGR_FORGE`. When the setting is empty,
`dr-forge` stops without picking a VM and `dr-doctor` skips Forge checks.
[Forge setting](CONFIG.md#draugr_forge)

`dr-forge` exposes actions such as `status`, `doctor`, `init`, `up`,
`down`, `screen`, `base`, `rollback`, `rm`, `exec`, `push`, and `pull`.
AppSandbox handles those actions today. A replacement would have to
implement the same actions. `base` and `rollback` support one baseline
because of the AppSandbox snapshot bug described below. [Forge design](FORGE.md)

## Directories that are not repositories

Since Draugr 0.1.0, `DRAUGR_ON_MISSING_REPO` can tell `dr-init` or `dr-up`
to create a repository. Other commands use `dr_context` and require an
existing one. The two creation commands use `dr_context_create`.
[Missing repository settings](CONFIG.md#draugr_on_missing_repo)

Only `sbx create --clone` requires a Git repository. Without `--clone`,
sbx mounts a plain directory read-write and skips `/run/sandbox/source`.
In a test, writing `report.md` in the mound replaced the host file.
Draugr can create a repository first to keep the separate clone.

- `create-add-all` commits the existing source files when it creates the
  repository. Later sessions still use the clean-tree check. Draugr adds
  `DRAUGR_SCAN_PATTERNS` to `.gitignore` first so matching files stay out
  of the first commit. A credential in a commit would reach the clone
  and stay in history. The name scan covers only untracked files.
- `create-data-only` ignores all user files and commits only setup files.
  The tree stays clean as you edit data files. `git ls-files --others`
  still lists ignored files such as `secrets.env`, so `dr-scan` can
  report them. Tests covered these properties with Git.

## Repos on ext4, via a `subst` drive

The project tested a Windows drive letter for a Linux repository.

```cmd
subst W: \\wsl.localhost\Ubuntu\home\me
```

1. On Windows 11, `subst` accepted the UNC path.
2. `sbx create claude W:\repo` worked in bind-mount mode. The sandbox
   could read the repository at `/w/repo`.
3. `sbx create --clone …` reported *"requires a Git repository, but
   `W:\repo` is not in a Git repository"*.
4. Git resolves the drive to `//wsl.localhost/Ubuntu/home/me/repo`.
   The file owner through the WSL redirector differs from the Windows
   user, so Git reported dubious ownership.
5. A `safe.directory` entry made Git accept the repository. sbx pulled
   the image but returned `500 Internal Server Error: failed to run sandbox container`.
   The microVM could not bind-mount a path through the Windows network redirector.

The test worked only with `DRAUGR_CLONE=false`. A `subst` drive would also
add work to path translation. A path such as `/mnt/c/x` always maps to
`C:\x`. A `subst` drive depends on the machine, can change at runtime, and
may have more than one reverse mapping. Draugr would still need all three
project-key forms, a Windows path for `sbx cp`, and `DRAUGR_DATA_CHMOD`
because files still arrive with mode 777.

A repository on ext4 would make Git faster in WSL. This approach would
need sbx to mount a WSL path directly for clone mode to work.

## Deliberately not in v1

- **Multiple repositories in one mound.** Draugr uses one repository per mound.
- **Linux or macOS hosts.** Path handling is specific to WSL.
- **An agent without a terminal, for CI.** Use `dr-shell -- <command>`
  to run a command without starting an agent.
- **A terminal UI.** sbx provides `sbx tui`.
- **Automatic pushes to `origin`.** The operator publishes the changes.
- **Two-way data merge.** Each transfer chooses one source. Draugr cannot
  merge simultaneous changes to a file such as a Parquet data file.

## Standing risks

- `sbx kit` and `sbx skills` are experimental and may change or disappear.
  Draugr relies on those commands and may need to adapt when they change.
- A remote source can set sbx feature flags such as `feature.ssh`.
  Check the current value and its source when investigating a change.
- `sbx settings` is undocumented. `dr-skills list` reads
  `feature.shareSkills` through it to report whether a new mound can
  skip the skills mount. A change to that command can break the report.
- AppSandbox is maintained by one person. Its pull request template
  treats contributions as "suggestions and examples of possible solutions"
  and says the author is "unlikely to formally review or merge" them.
  Draugr uses released versions. The Forge is optional and its commands
  could use another backend. AppSandbox ships EV Authenticode-signed
  binaries and drivers signed by Microsoft attestation.
  [AppSandbox version comparison](FORGE.md#appsandbox-0114-what-it-changes-for-draugr)
- The AppSandbox snapshot bug is open upstream. The first snapshot
  captures the VM's current state. Later snapshots branch from the base
  disk and can leave the captured work behind. The author asked for a
  change that keeps parent disks immutable and can recover after a failure.
  The proposed fix is open. At the time of review, `src/backend_win/snapshot.c`
  matched across 0.1.8 through 0.1.14 and upstream `main`. It still matches
  byte for byte at 0.1.19, so nothing has changed here. That is why
  `dr-forge base` keeps one baseline. If the fix lands, Draugr can revisit
  that limit. [Issue #152](https://github.com/jamesstringer90/appsandbox/issues/152)
  [Pull request #199](https://github.com/jamesstringer90/appsandbox/pull/199)
  [Backup and rollback](FORGE.md#backup-and-rollback)
