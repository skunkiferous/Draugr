# Run-state dependencies: one `dr-up` starts what the mound needs

`dr-up` starts the mounds a project needs before it starts the project's
own mound. Draugr reuses running mounds. A dependency can stop after its
last user releases it.

This page records the design, test results, and changes made during
implementation. The tests are in `tests/dep.bats`.
[Changes during implementation](#what-shipped-differently)

## What this is, and what it is not

A run-state dependency keeps one repository's mound running for another
repository. Each repository still has its own mound. A mound is the
Docker sandbox where an agent runs. A Forge is the Windows VM that
AppSandbox runs. Forge uses this feature to start its gateway mound.
[Single-repository design](DESIGN.md#deliberately-not-in-v1)
[Forge design](FORGE.md)

The dependent project needs the other mound to be running and ready.
The dependency's own `dr-up` checks readiness. A short-lived warden
process keeps a dependency up while projects use it.
[Warden and idle delay](#counting-the-linger-and-the-warden)

## The case that forced it

A Forge game project needs six steps before the agent can work.
[Forge dependency design](FORGE.md#run-state-dependencies-planned-separately)

| # | Link | Up when | Whose job |
|---|---|---|---|
| 1 | AppSandbox daemon | its API answers | **the human**, once for each boot: *decided, refer to the next section* |
| 2 | Gateway mound | `dr-up` in its repo returns, and its post-up probe passed | **core**, this plan |
| 3 | Forge VM | the API reports it online, and `sshd` answers | `dr-forge` |
| 4 | Tunnel | `vm-tunnel.ps1` holds the reverse forward | `dr-forge` |
| 5 | Preflight | the request of the guest through the proxy is neither `000` nor `500` | `dr-forge` |
| 6 | The mound of the agent | as today | `dr-up`, as today |

Draugr's shared dependency code handles the gateway mound.
`dr-forge` handles the Windows VM, tunnel, and network check.

## Decided already

- Start AppSandbox by hand once per host boot. Use `--headless` when
  Draugr needs the API. In a test, the GUI did not serve it. Draugr checks
  the daemon. Elevation and host setup remain with the operator.
- The dependency declares whether its access is exclusive. A gateway for
  one desktop can require one project at a time. A database can stay
  shared. Shared access is the default.
- Draugr waits before it stops a dependency after its last claim ends.
  A restart, crash, or quick retry can reclaim the dependency during
  this delay, called the linger.

## The model

Draugr uses the following terms to describe who needs each dependency.

| Noun | What it is |
|---|---|
| **Resource** | something that must run: a mound, or, for `dr-forge`, the forge VM. A key identifies it: the sandbox name for a mound, `vm:<name>` for a forge |
| **Claimant** | a repository that needs it. Always a repository, never a person or a process |
| **Claim** | a file that records that a claimant needs a resource, and since when |
| **Warden** | one process for each running dependency. It keeps the dependency alive, and lets it go when the last claim goes |

### Claims, and what makes one valid

Draugr stores claims under
`${XDG_STATE_HOME:-$HOME/.local/state}/draugr/run/<resource-key>/`.
Each claimant's file name is a hash of the repository path. The file
holds the path, its sandbox name, and a timestamp.

A claim is valid while its mound runs or while the claim is still
within its five-minute grace period.

```text
valid(claim) = sandbox(claim) is running        # the ordinary case
             OR claim is younger than 5 minutes # the window between claiming and starting
```

The grace period lets a consumer claim a dependency before its own mound
starts. It also keeps another project out of an exclusive resource during
that window. When a consumer stops, releases its claim, or fails to start,
the claim can expire. Claims identify the repository, so a second
terminal in the same project can use its existing claim.

### The lock is a claim that refuses company

Set `DRAUGR_EXCLUSIVE=true` in the dependency's `.draugr.conf` to allow
one project at a time. Draugr uses `mkdir` as a lock. Under that lock, it
checks for a valid holder and either records the claim or reports who
holds it.

```text
dr-up: draugr-gateway is exclusive, and /home/you/code/TabuLua uses it since 14:02
  Its own configuration says DRAUGR_EXCLUSIVE=true, so only one project at a time can use it.
  Stop the mound of that project, or release it there:  dr-dep release
```

Draugr can take over an expired lock. It leaves a lock alone if it
cannot read its age. It asks sbx for mound state before it takes the
lock so the lock only covers filesystem operations. A second claimant
can wait briefly for those operations. If another project has a valid
exclusive claim, the second request stops and names the holder.

Draugr gives the gateway and the Forge separate claims. The gateway
can remain up while its Forge VM is off.

### Counting, the linger, and the warden

The warden counts valid claims once a minute. When the count reaches
zero, it starts the linger timer. A new claim cancels the timer.
When the delay expires, the warden ends its keeper, stops the mound,
and exits.

A keeper holds an `sbx exec <name> sleep infinity` session. Tests on
sbx 0.37.1 showed that a mound stopped about 30 seconds after its
last session. Traffic through a published port did not count as a session.

Draugr starts a warden for a mound it starts as a dependency. A direct
`dr-up` in the dependency's repository starts no warden. Such a project
can keep its own session in a hook, as the Forge gateway does. The warden
stops only its own keeper. `sbx stop` ends all remaining sessions.

The next `dr-up` can replace a failed warden or start a stopped dependency.
The shipped keeper runs from WSL. An explicit `wsl --shutdown` can end
it. [Changes during implementation](#what-shipped-differently)

### Bringing a dependency up is just `dr-up` in the other repository

Draugr runs `dr-up` in the dependency's repository. That command creates
an absent mound, starts a stopped one, or reuses a running one. It runs
the dependency's `post-up` hook. The Forge gateway hook starts tinyproxy
and checks its route, as a test confirmed. If the dependency's
`dr-up` returns an error, the consumer's `dr-up` stops too.

## Config surface

Set `DRAUGR_REQUIRES` in the consumer. Set `DRAUGR_EXCLUSIVE` and
`DRAUGR_LINGER` in the dependency. An empty requirement list leaves
the feature unused. [Optional Forge setup](FORGE.md#optional-by-construction)

```bash
# In the CONSUMER's .draugr.conf - what this project needs running.
DRAUGR_REQUIRES=                     # space-separated repo paths. EMPTY = no dependencies

# In the DEPENDENCY's .draugr.conf - what kind of resource this repo's mound is.
DRAUGR_EXCLUSIVE=false               # true = one claimant at a time, refused by name
DRAUGR_LINGER=10m                    # idle time before the last user's exit stops it; off = never
```

`DRAUGR_REQUIRES` names repositories. For example,
`DRAUGR_REQUIRES=~/code/draugr-gateway` uses a path from your home directory.
You can also use an absolute path or a path relative to the project.

`DRAUGR_LINGER` applies to mounds that run as dependencies. The default
of 10 minutes lets a slow dependency stay up during a quick restart.
`off` disables the timed stop.

## `dr-dep`

Run `dr-dep` or `dr-dep status` to see the project's claims.

| Command | Mound? | What it does |
|---|---|---|
| `dr-dep` (= `status`) | no | what this repo requires, the state of each resource, and who else holds a claim |
| `dr-dep up` | yes | start the chain, but not the mound of this repo. `dr-up` calls this |
| `dr-dep release` | no | drop the claims of this repo now, and start the linger |
| `dr-dep claim <key> [--exclusive]` | no | the helper that `dr-forge` uses for the forge VM, which is not a mound |
| `dr-dep unclaim <key>` | no | its opposite |
| `dr-dep warden <key>` | no | internal: the loop above, started detached by `dr-dep up` |

`dr-forge` uses `dr-dep claim` to reserve a Forge VM. It follows
the same rules for validity and exclusivity as a mound claim.

### What changes in the commands that exist

| Command | Change |
|---|---|
| `dr-up` | before its own work, and before `--recreate` destroys anything: resolve `DRAUGR_REQUIRES`, start each in order, claim each. `--skip-deps` is the way out. Refuses if one does not come up |
| `dr-stop` | after the stop of the mound of this repo, release its claims. Thus the linger starts when you left, not at the next tick |
| `dr-rm` | the same, after removal. A destroyed mound is the one case where nobody comes back |
| `dr-go` | also releases, but only when `DRAUGR_STOP_ON_EXIT` really stopped the mound |
| `dr-status` | a line for each dependency: its mound and the state of that mound, or that its configuration is not trusted |
| `dr-doctor` | each declared path exists, is a repository, and is trusted. Also claims that this repo still holds on things that it does not require now |
| `dr-ls` | **unchanged.** It lists what sbx knows, and a dependency is a mound as all others are. `dr-dep` holds the relationships |

---

## Security

A dependency runs its project configuration and hooks on the host as
you. This includes `.draugr.conf`, `pre-up`, `post-create`, and `post-up`.

- Review and approve the dependency's files before starting it.
  `dr-trust` identifies the dependency. A normal configuration read
  can warn and use defaults. Dependency startup stops because those
  defaults could select a different mound.
- Draugr records which repositories it visits during startup. If it
  finds the same repository in the chain, it reports the cycle and stops.
- A claim records who needs a resource. It grants no access to hosts,
  ports, or VM tunnels.
- Run-state files stay in `${XDG_STATE_HOME:-$HOME/.local/state}/draugr`.
  They belong to the current machine. Keep them out of configuration
  backups. [House rules](HACKING.md#house-rules)

## Failure modes, and what each one does

| Situation | What happens |
|---|---|
| A required path does not exist, or is not a git repository | `dr-up` refuses, and names the path and the configuration line that asked for it |
| Its configuration or a hook is not trusted | refuses, and names `dr-trust <file>` |
| Its `dr-up` fails (create fails, `post-up` probe fails) | refuses, and prints the own error of that repository. `--skip-deps` starts only this mound |
| It is exclusive, and somebody else holds it | refuses, and names the holder and since when |
| A cycle: A requires B requires A | refuses, and prints the cycle |
| The host rebooted | the validity rule makes each claim old. The first `dr-up` builds the chain again |
| The warden was killed | the dependency stays up. The next `dr-up` starts a new one |
| The own 30 s timer of sbx stops the mound of a consumer | its claim becomes invalid at the next warden tick. The linger then runs normally |
| Two `dr-up`s race for an exclusive resource | `mkdir` decides. Draugr refuses the loser by name |

The commands stop on errors that prevent them from checking a resource.
The message names the dependency and the next step when one is known.

## What the forge adds on top

The shared code handles mound startup and claims. `dr-forge` manages
the rest of the Forge startup sequence.

| Link | Where it lives |
|---|---|
| AppSandbox daemon running (1) | `dr-forge`, as a **test that refuses**, never a start |
| Gateway mound (2) | core: `DRAUGR_REQUIRES=<gateway repo>` in the project |
| Forge VM (3) | `dr-forge`, which claims `vm:<name>` through `dr-dep claim --exclusive` |
| Tunnel (4) and preflight (5) | `dr-forge`, after the forge is online |
| The mound of the agent (6) | `dr-up`, as today |

The original design planned `DRAUGR_FORGE_STOP` and
`DRAUGR_FORGE_LINGER` as wrappers around the shared lifecycle.

## Order of work

The following table records the original implementation order.

| Phase | What ships | State |
|---|---|---|
| 1 | Claims: the directory, the validity rule, `dr-dep status`, `dr-dep claim/unclaim` | **done** |
| 2 | `dr-dep up` and the `dr-up` integration, with no stop | **done**, with `--skip-deps` |
| 3 | Exclusivity: `DRAUGR_EXCLUSIVE`, the atomic claim, the refusal text | **done** |
| 4 | The warden: keeper, count, `DRAUGR_LINGER`, stop | **done** |
| 5 | `dr-stop`/`dr-rm`/`dr-status`/`dr-doctor` | **done**. `dr-ls` did not change: it lists what sbx knows, and a dependency is a mound as all others are |
| 6 | `dr-forge` moves its forge claim onto `dr-dep claim` | waits for `dr-forge`, which does not exist yet |

The tests use an sbx mock with a separate state for each mound. Claim
tests check the arguments and files written by the command. The grace,
linger, and poll settings let tests run the warden one tick at a time.
[Testing with mocks](HACKING.md#pattern-mocking-sbx-and-ssh)

## Acceptance criteria

| # | Criterion | State |
|---|---|---|
| B1 | One `dr-up` starts a chain | **measured with real `sbx`**: with all stopped, `dr-dep up` in a repo that requires `draugr-gateway` had it running and claimed in 68 s. Also tested through the mock |
| B2 | Idempotent | the own idempotence of `dr-up` covers it, and is older than this. The second run above started nothing |
| B3 | Order | **tested**: the claim exists, and the dependency is up, before Draugr creates the mound of this repo |
| B4 | The dependency owns its readiness | **measured**: the `post-up` of the gateway ran and probed (`gateway answers -> 403`) before `dr-dep up` returned. A hook that fails makes the `dr-up` of the consumer fail |
| B5 | Shared by default | **tested** |
| B6 | Exclusive refuses by name and since when | **tested**, two times: at the helper and through `dr-up` |
| B7 | Re-entrant | **tested** |
| B8 | Repairs itself | **tested**: Draugr takes over a lock whose holder is stopped |
| B9 | Counted stop | **measured with real `sbx`**: with the claim released, a warden tick after the linger killed the keeper, and left the mound `stopped`. Tested tick by tick through the mock |
| B10 | Linger cancels | **tested**: a claim during the window leaves it alone |
| B11 | Reboot recovery | **not measured**. It is A5 of the gateway plan, and needs a real reboot |
| B12 | Not trusted refuses | **measured**: a dependency that was not trusted stopped `dr-dep` before it read anything. `dr-doctor` and `dr-dep status` both report it |

---

## What shipped differently

- The warden starts the keeper in WSL with `setsid`. The original plan
  started it from Windows through PowerShell. Starting in WSL lets
  `wsl --shutdown` close the keeper with the warden.
- The warden closes file descriptors above stdin, stdout, and stderr.
  In a Bats run, it inherited descriptor 3 and kept the test runner
  open after the tests had passed.
  [Detached process pattern](HACKING.md#pattern-a-process-that-outlives-the-command-that-started-it)
- The claim file stores the original resource key. A directory name can
  replace a colon with an underscore, such as `vm:UE5-Test` becoming
  `vm_UE5-Test`. `dr-doctor` needs the original key.
- The warden writes its PID and a startup line before other work.
  `dr-dep up` checks a second later that the warden is still running.
  In an end-to-end test, it once died before writing a PID and the log
  was empty. The retry worked. The cause was unknown.

The grace period is five minutes and the polling interval is one minute.
Tests can override them with `DR_DEP_GRACE` and `DR_DEP_POLL` and
run one warden tick with `--once`.

## Rejected alternatives

- **A separate dependency daemon.** The warden covers the lifecycle
  without an extra service to install and supervise.
- **Reference counts inside sbx.** sbx does not supply them. Depending
  on a new undocumented command would add a compatibility risk.
  [Current risks](DESIGN.md#standing-risks)
- **Reading `.draugr.conf` to find the mound name.** The file is shell
  code and requires trust. `dr-config KEY` can read it using the
  dependency's existing trust check.
- **A claim for each process.** It would block a second terminal in the
  same project and rely on a process ID that can change after a reboot.
- **A queue for an exclusive resource.** The command reports who holds
  the resource so the operator can decide what to do.

## Open questions

1. **Parallel startup.** The original measurements put a cold gateway
   at 60 to 90 seconds. Starting the VM and gateway in parallel may
   save time. The reporting would need to explain failures in either.
2. **Startup timeout.** If the dependency's `dr-up` hangs, the consumer
   waits. Today the operator can press Ctrl-C. A timeout and a running
   progress message remain options to test.
3. **Linger by resource type.** A slow Forge and a database that starts
   in seconds may need different defaults.
4. **A claim for `dr-go`.** An attached session already keeps its
   mound running. In-use measurements would show whether a separate
   claim is needed.
5. **Claims across users or machines.** Each user's state directory is
   local to that account and machine.
