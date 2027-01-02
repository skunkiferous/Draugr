# Changelog

All notable changes to Draugr are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Draugr uses
[semantic versioning](https://semver.org/spec/v2.0.0.html).

Semantic versioning applies to the `dr-*` commands, their exit codes,
`DRAUGR_*` configuration keys, and hook names. `lib/common.sh` is internal.

## [0.21.0] — 2027-01-02

### Added

### Removed

### Changed

### Fixed

### Security

## [Unreleased]

### Added

- `dr-kit adopt` saves a deny rule, not only an allow. A rule written by
  `dr-policy --deny` used to die with the mound: adopt read allow rules
  only, so it reported nothing to adopt and the rule was gone after the next
  recreate. Losing a deny is not the mirror of losing an allow, because it
  reopens a host that was deliberately closed and nothing said so. `dr-up
  --recreate` and `dr-rm` now refuse while a deny is missing from the kit,
  as they already did for an allow, and `--force` still overrides. One run
  of `adopt` writes both lists and asks once. It warns before writing a
  deny that a kit's deny closes the install phase as well as the runtime
  one, so denying a package host stops the kit building and the build
  failure does not name the cause. One parser reads both the `allow:` and
  `deny:` lists and one query reads both decisions, so the next change to
  either shape cannot leave one half behind. [Workflow](docs/WORKFLOW.md)
- `dr-policy --deny <host>[,<host>...]` refuses a host for good. `--allow`
  and `--approve` say yes; this says no from now on, which is the answer to
  a host that keeps asking and that the project will never need. It writes
  a deny rule for the running mound and dismisses the requests that host
  already has waiting, because a deny stops the next request but does not
  retract a queued one, and `--pending` would otherwise go on naming a host
  that can never be granted. A deny beats every allow, including a kit's
  and the machine-wide defaults. sbx refuses a deny, and writes nothing,
  while the same scope already allows the host: `dr-policy` reports that
  state and names the commands that find and remove the rule. Two things
  the report says plainly, because neither is guessable. `dr-kit adopt`
  saves a deny, so the rule outlives the mound. And a denied host answers HTTP
  403 through the proxy exactly as a waiting one does, so from inside the
  mound the two are indistinguishable and `dr-policy --check` is what tells
  them apart. [Workflow](docs/WORKFLOW.md)

- `dr-space`, an inventory of every place data ends up because Draugr is
  installed: the stores Draugr writes, and the sbx tree it does not. The sbx
  tree is the reason the command exists. On this project's own machine it
  held 26 GB while everything Draugr itself wrote came to under a gigabyte,
  and until now nothing said so. Each location carries one of three safety
  words, `safe`, `review` or `keep`, and `--detail <id>` says what deleting
  it would cost; `--json` gives the same report to a script, `--repo` narrows
  it to the current project. Sizes count the blocks a path actually
  occupies. A mound disk is a sparse image declared at 10 GiB whatever it
  holds, so apparent size overstated this machine's tree as 489 GB against a
  real 26 GB, and a figure seventeen times too large is worse than none. A
  walk that cannot finish within its budget reports the gap instead of a
  number. The command reads: it never deletes, moves or creates anything and
  offers no flag that would, and where a location can be removed it prints
  the command and leaves the typing to you. [README](README.md)
- `dr-space --orphans`, for data whose owner is gone: memory and
  conversations for a project that was deleted, and a mound whose project
  directory has moved or gone. Nothing else reported either, and both
  outlive the thing they were made for. It exits 1 when it finds something,
  so a periodic check can act on it. Where it cannot tell who owns a store
  it says so rather than guessing, because a memory store holds whole
  conversations and is the only copy: a project key is an encoded Windows
  path, the encoding is not reversible, and Draugr resolves it by putting
  candidates back through the same encoder instead of inverting it.
- `dr-doctor` reports the free space on the drive sbx keeps its state on,
  and names `dr-space` for the breakdown. One `df` call, about a fiftieth of
  a second, deliberately not a walk of the tree. It is a note rather than a
  warning: Draugr has no business deciding how much free space is enough on
  someone else's machine, and a threshold picked here would fire on a machine
  that is fine and stay quiet on one that is not.
- `dr-doctor` reports a missing global sbx network policy. After `sbx reset`
  there is none, and then every `sbx create` fails with the same line, so no
  mound starts for any project. The fix line is `sbx policy init balanced`.
  A query that fails for another reason is reported separately, because sbx
  returns the same status for both and the two need different answers.
- `dr-doctor` reports a missing known-hosts directory, with the `mkdir` that
  fixes it. It reads the path out of the `*.sbx` block rather than deriving
  it a second time.
- `dr-doctor` reports the WSL "Performance Tip" toast, which asks you to move
  your project off the Windows drive that Draugr requires, and whose own
  "Don't Show Again" button cannot work. Draugr does not write the registry:
  the check names the command and says nothing once the value is set. See
  [Troubleshooting](docs/TROUBLESHOOTING.md).
- A Node runtime in mounds for Claude, Antigravity and Codex, so that plugin
  hooks written in JavaScript run. No agent image carries `node`, so such a
  hook failed on every session start. Under Claude it printed
  `/bin/sh: 1: node: not found`; under Codex the hook swallowed its own error
  and reported nothing at all. Draugr applies `share/node-kit` by itself, so
  you do not list it in `DRAUGR_KIT`. Hermes does not get it: it builds
  plugins from its own in-image catalog.
- `DRAUGR_NODE_AUTO`, default `true`, turns that kit off. The only thing it
  saves is one `apt-get` while a mound is created.
  [Configuration](docs/CONFIG.md#draugr_node_auto)
- `dr-send --merge` says why a fast-forward could not happen. It asks the
  mound once for the commits it has that `host/<branch>` does not, then
  checks each against your repository: an object the host has never held is
  the agent's own work, and a sha in your branch's reflog is a commit your
  branch pointed at and left. The advice differs for each, and for a mixed
  set, or a branch with no reflog, it lists what it found and advises
  nothing. [Workflow](docs/WORKFLOW.md)
- `dr-send --reset` discards mound commits that your own history dropped. It
  classifies the commits again rather than trust the message you read,
  refuses unless every commit ahead is one your branch dropped, and asks
  before it moves anything. Every other test happens inside the mound, in
  the same call that resets, so nothing can change in between: the clone
  must be on the branch you named and not on a detached HEAD, its tree
  must hold nothing uncommitted and nothing untracked, and both its tip
  and the commit it is being reset to must still be the ones you were
  shown. Untracked files are the reason that list is strict. A reset
  replaces an untracked file that the incoming commits also carry, and
  there is no copy of one: the reflog holds commits, and the host never
  had the file. It then says
  that the commits remain in the mound as objects and in its reflog, so a
  reset does not finish a history rewrite; only `dr-up --recreate` does.
- `dr-send -y`, `--yes`, answers the `--reset` confirmation in advance.
- `DRAUGR_SEND_MERGE`, default `false`. Set it to `true` and a plain
  `dr-send` behaves as `dr-send --merge`, so the agent's branch moves to the
  commits you sent instead of only `host/<branch>`. The merge is `--ff-only`
  and refuses rather than forces, so it can neither conflict nor write a
  merge commit. One thing to plan for in a script: with the key on, a send
  whose merge is refused exits 1 where the same send exits 0 with the key
  off. [Configuration](docs/CONFIG.md#draugr_send_merge)
- `dr-send --no-merge` gives a plain send back for one run on a project with
  `DRAUGR_SEND_MERGE=true`. That is what you want while the agent is in the
  middle of a task. It does not conflict with `--reset`: both say not to
  fast-forward, so the pair is one request and not two.
- `DRAUGR_AUTO_SEND`, default `false`. Set it to `true` and `dr-go` sends
  your host commits into the mound before the agent starts, so each session
  begins from what you have now. It needs no second key for the merge half:
  `dr-go` runs a plain `dr-send`, so `DRAUGR_SEND_MERGE` decides whether the
  agent's branch moves too. Draugr sends only to a clone, and asks sandboxd
  what the mound has rather than reading `DRAUGR_CLONE`, which configures
  the next creation and can disagree with the mound in front of you. A
  failed send warns and attaches rather than refusing the session.
  [Configuration](docs/CONFIG.md#draugr_auto_send)
- `dr-send -q`, `--quiet`, says nothing unless something moved. It compares
  the two records it keeps on the host, so deciding costs no extra round
  trip to the mound. `dr-go` uses it for the automatic send.
- `DRAUGR_AUTO_MERGE`, default `off`, merges the agent's commits into your
  branch when you leave the agent. `DRAUGR_AUTO_SYNC` fetches them; this
  merges what it fetched. Three values rather than a boolean: `off`,
  `ff-only`, which moves your branch only where Git needs no merge commit
  and so can never conflict, and `on`, a full merge. `true` reads as `on`
  and `false` as `off`; any other value is refused rather than read as
  `off`, so a typo cannot silently turn it off. Start with `ff-only`.
  [Configuration](docs/CONFIG.md#draugr_auto_merge)
- The automatic merge skips quietly rather than failing on the states that
  are ordinary at detach time: a dirty working tree, nothing fetched yet,
  and nothing to merge. It never changes `dr-go`'s exit code, which stays
  the agent's own. It passes `--no-sync`, so it does not run `dr-merge`'s
  review step, which would otherwise stop every session because the agent
  has just committed. In `on` mode a conflict is undone with
  `git merge --abort` and reported as a warning: you would otherwise return
  to a repository mid-merge without having asked for one, and the commits
  are in `draugr/<branch>` either way. A merge that worked prints the commit
  to reset to, because `git merge --abort` cannot undo one of those.

### Changed

- Mounds for Claude, Antigravity and Codex now list one more kit, so an
  existing mound of those agents reports kit drift once and `dr-up` suggests
  `dr-up --recreate`. The mound keeps working until you rebuild it; only the
  JavaScript hooks stay broken until then. Set `DRAUGR_NODE_AUTO=false` to
  keep the old list.
- The Node kit is placed before the project's own kits. `dr-kit apply` can
  only append, and requires the kits a mound was built with to stay at the
  start of the list, so a kit added at the end would make every later
  `dr-kit apply` fail and demand a recreate instead.
- When `sbx.exe` cannot be given the path of the Node kit, Draugr leaves the
  kit out instead of failing. That happens for an installation outside
  `/mnt/<drive>` on a machine with no `$WSL_DISTRO_NAME`, and it used to stop
  `dr-up`, `dr-kit validate`, `dr-kit drift` and `dr-kit adopt`. Draugr adds
  this kit by itself, so it must not stop a command you did ask for; a kit
  you list in `DRAUGR_KIT` still does, because that one you chose. `dr-up`
  says so when it creates the mound, and the mound then runs without a Node
  runtime, so plugin hooks written in JavaScript do not run in it.
- `dr-send --merge` asks the mound twice instead of five times. The
  clean-tree test, the checked-out branch, the merge and the reading back of
  the result are one script now, so only the fetch is a separate call. Each
  call costs about three quarters of a second, so the command returns about
  three seconds sooner.
- `dr-send` exits **3**, not 1, when the commits reached `host/<branch>` but
  the merge or reset did not happen. The two were one code before, and they
  need different answers: at 3 your work is in the mound and the agent can
  merge it, at 1 nothing arrived. `dr-go` reads the 3 and says which it was.
  Exit codes are covered by semantic versioning, so a script that treats any
  non-zero `dr-send --merge` as a failed send still works, while one that
  checks for 1 exactly needs updating.

### Fixed

- A kit whose `allow:` or `deny:` was written as an inline list, as in
  `allow: [a.example, b.example]`, read as empty. YAML writes a list two
  ways and Draugr's reader knew only the indented one, so every rule in an
  inline list was reported as unsaved however many times you adopted it.
  `dr-kit adopt` then wrote a second key of the same name, after which a
  reader sees one of the two lists and which one it sees depends on the
  reader. That made `dr-up --recreate` and `dr-rm` report a deny rule as
  saved when the kit had lost it, which is the case worth naming: a deny
  that disappears reopens a host somebody closed on purpose, and nothing
  said so. The reader now takes both forms, adopt rewrites an inline list
  as one indented list holding what it had and what is being added, and it
  refuses outright rather than write a second key when the layout is one it
  does not edit. Every edit is now read back before it replaces the kit, so
  adopt either reports the rule saved and the rule is there, or it changes
  nothing. Found by a security review. [Workflow](docs/WORKFLOW.md)
- `dr-send --merge` reported "The agent has uncommitted changes" for a mound
  it had never reached. It asked whether the clone was clean and read a
  failed call as a dirty tree, so an unreachable mound and a mound in the
  middle of an edit gave the same message and only one of them was true. The
  mound now answers with a status word, and no answer at all is its own
  case: Draugr says it could not run the merge and points at `dr-status`.
- `dr-kit validate` reported success for a project whose own kit is missing.
  It answered "did any kit resolve" by counting them, which was the same
  question only while every kit came from `DRAUGR_KIT`. Now that Draugr adds
  a kit by itself there is always one, so the count said yes while nothing
  you named had been found. It compares the entries you listed against the
  ones it could not find, which is what its message always said it tested.

- `dr-setup` creates the directory that holds the sbx known-hosts file.
  Without it, every `dr-sync` and `dr-mem` printed `Failed to add the host to
  the list of known hosts`. The transfer always worked, so the line was noise,
  but nothing removed it. `dr-setup --print` still writes nothing.
- `dr-forge key add` checks both prerequisites before it stops, and names the
  start order that works as one line. It used to check the mound first and
  send you round a circle: it asked for `dr-up`, the next run asked for
  `dr-forge up`, and by then the mound was down again.
- `docs/CLAUDE_PLUGINS.md` said that a plugin with a `package.json` gets
  `npm ci --ignore-scripts` at installation. That step has never run: no agent
  image carries `npm`, and `dr-plugin` builds in a mound made from the same
  image with no kits applied. The page now says so. The Node kit does not
  change it either, because Debian packages `npm` separately.

### Security

- A project file Draugr skipped could turn automatic actions back on.
  `DRAUGR_MEM_SYNC` and `DRAUGR_MEM_TRANSCRIPTS` were not among the keys the
  trust guard watches, so a project that set them was overruled by the
  machine's values and by Draugr's own defaults, and the default for
  transcripts carries whole conversations out of the mound. The keys added
  this release that decide whether an agent's commits reach your working
  tree are guarded the same way. All five now stop the action until you
  resolve the skipped file, while the commands that only report, and the
  ones that only take a mound away, keep working as before.
  [Configuration](docs/CONFIG.md)
- `dr-rm <name>` skipped the project's checks when the project chose its
  own mound name. It compared the name you gave against the two names it
  derives from the directory, and a project that sets `DRAUGR_SANDBOX`
  matches neither, so removing it by the name it actually uses skipped the
  checks for unfetched commits, unexported memory and conversations, and
  network rules the kit does not list. The help said `--yes` keeps those
  checks, and for that project it did not. Draugr now reads the project's
  own name as well, and when a name belongs to no project here it says
  which three checks cannot run before it asks. Found by a security review.
- A policy query that could not be run read as a mound with no rules. sbx
  answers with the same exit status whether it listed the rules or failed
  to, so an empty answer and an empty rule set were the same thing to
  Draugr. The guards in `dr-up --recreate` and `dr-rm` exist to stop a
  mound being thrown away while a rule lives only inside it, and an
  unreadable answer let them through. They now stop and say they could not
  tell, which is the same answer they give when a rule really is missing.
  Found by a security review.

## [0.20.0] — 2026-12-30

### Added

- `DRAUGR_AGENT=antigravity` runs Google's Antigravity agent, `agy`, in a
  mound. Set `DRAUGR_MODEL` to a model slug if you want one other than the
  default; run `agy models` in the mound for the list your account allows.
  Sign-in happens inside the mound: run `dr-go` and follow the URL `agy`
  prints. sbx stores OAuth tokens only for `openai` and `anthropic`, so it
  cannot carry a Google account session; `dr-up` carries it across a
  `--recreate` itself, as the next entry describes. A Gemini API key is
  supported as an alternative with
  `sbx secret set -g google`, which bills a Gemini API account rather than
  the Antigravity plan. See `share/antigravity-kit/README.md`.

- `dr-up --recreate` carries an agent's sign-in into the new mound, for an
  agent that signs in inside the mound and whose session sbx cannot hold.
  Antigravity is the first. Claude Code and Codex are unaffected, because
  sbx injects their credentials at creation. `dr-up` says
  `carrying the <agent> sign-in into the new mound` when it does it, and
  `DRAUGR_CRED_CARRY=off` turns it off, which is what you want if you
  recreate a mound in order to drop a session. The value goes from the old
  mound into one shell variable and into the new one on standard input. It
  never reaches the host disk and is never an argument, so `DRAUGR_DEBUG`
  does not print it. A failed carry costs one sign-in: `dr-up` warns and
  continues. Agent modules name their own files with
  `dr_agent_cred_files`, and the default names none.

- Draugr's own skills now reach Antigravity. sbx mounts its shared skills
  store only for the agents it builds in, so an Antigravity mound had no
  `~/.agents` directory at all and the agent started without the guidance in
  `share/skills`. Draugr copies those skills into `~/.agents/skills`, the
  same directory sbx uses for Claude Code and Codex, and `agy` lists them
  beside its own and any a plugin installs. Draugr cannot mount the shared
  store instead: sbx refuses a host mount that reaches its own state tree,
  and the setting it suggests would open its credentials to every mount.
  `DR_SKILLS_MAX` caps the combined size and replaces
  `DR_HERMES_SKILLS_MAX`, because Hermes and Antigravity now share one
  implementation.

- `dr-plugin` works for Antigravity. It keeps no library of its own: `agy
  plugin install` reads a Claude Code package directory and converts it, so
  Draugr installs the packages `dr-plugin` already builds for Claude Code,
  and the Antigravity side records only which of them this agent gets, in
  `$DRAUGR_PLUGIN_STORE/antigravity/library.json`. Nothing is fetched and no
  package is stored twice, which matters because a marketplace install needs
  an active sign-in and nothing fetched is nothing to review. Choose per agent with
  `dr-plugin enable <plugin>@<marketplace>` and `dr-plugin disable`, then
  `dr-plugin sync` after the shared library changes; `add`, `update`,
  `remove` and `search` refuse and name
  `DRAUGR_AGENT=claude dr-plugin add <owner>/<repo>` instead. At attach
  Draugr installs the enabled plugins and removes the ones you disabled,
  skipping any whose package has not changed, and leaving alone a plugin you
  installed in the mound by hand. A mount that still shows an older library
  stops the attach instead of installing the wrong package. A converted
  plugin can carry hooks, which run code in the mound. See
  `docs/AGENT-SUPPORT.md`.

- `dr-mem` works for Antigravity. The agent has no memory feature, so
  everything it moves is conversation content, and `dr-mem` names all of it
  as a transcript and prints the command that deletes an export again. An
  export carries `conversations/`, `conversation_summaries.db` with its
  write-ahead log, `media_cas/`, `cache/last_conversations.json`, which is
  the file `--continue` reads, `cache/conversation_metadata.json`, which
  holds the cached summary and preview of each conversation, and
  `cache/agent_view_working_set.json`, which is the list Agent View opens.
  It also carries the project each conversation names, which is a record in
  `~/.gemini/config/projects`, a sibling of the store rather than part of
  it. Without that record `agy` resumes the conversation and then reports
  `Invalid Project`, and it does not write the record again. The records are
  copied one file at a time, so a project you made in the mound with `/fork`
  survives an import that predates it. The sign-in, `installation_id`,
  `settings.json`, the plugins, the logs and the presence locks stay in the
  mound, so an import does not sign you out or change how the mound is set
  up. Both databases use write-ahead logging, so `dr-mem` refuses while
  `agy` runs; a shared CLI server started by `--server`, `--hub` or Remote
  Control counts as running even with no window open, and `dr-mem` says so.
  Conversations are keyed to the directory the agent ran in, in three
  records, and Draugr copies them without rewriting, so a project that
  moves orphans them, as it does for Codex. `dr-mem import --from-host` is
  not supported for this agent: a host store holds every directory you have
  opened and Draugr cannot pick one project out of it. See
  `docs/AGENT-SUPPORT.md`.

- The Antigravity kit installs the tools its base image leaves out:
  `python3`, `python3-pip`, `python3-venv`, `xz-utils`, `sqlite3`, `file`,
  `patch` and `zip`. That is the same set the `hermes-local` kit installs,
  from the same Debian 13 hardened base, so an agent finds the same mound
  whichever of the two it runs in, and a test compares the two lists rather
  than trusting a copy. `sqlite3` matters here in particular, because every
  Antigravity conversation is a SQLite database and `dr-mem` copies those
  databases without reading them. The packages are fetched in the kit's
  install phase, so a mound takes no longer to start, and the rule that
  allows the archives adds nothing at runtime: `dhi.io` answers 403 through
  the proxy in a running mound, and the 200 that `deb.debian.org` answers
  comes from the machine-wide sbx policy, which answers the same in a mound
  with no such kit.

### Removed

- The forty functions in `lib/agents/claude.sh`, `codex.sh`,
  `antigravity.sh` and `hermes-local.sh` that repeated
  `lib/agents/default.sh` word for word. They were needed while a missing
  function meant the previous module's answer; now that `dr_agent_load`
  loads the default first, a copy only freezes that answer, so a later
  change to the default would reach every agent except the ones that
  copied it. Behaviour is unchanged: with the default and the module both
  loaded, every function of all four agents has the same body as before.
  Where the default is right for a reason particular to the agent, that
  reason stays as a comment. A new test in `tests/agents.bats` compares
  each module's functions against the default and fails on a repeat, so
  this cannot come back unnoticed.

### Changed

- `dr-mem status` and the line `dr-mem import` ends with now name the
  directory that holds every file they just counted, rather than the parent
  of the memory directory. The two were the same until an adapter needed to
  copy something further afield: Antigravity's export carries the record of
  the project a conversation names, which is a sibling of its store, so the
  old line counted twelve files and named a directory holding ten of them.
  Agent modules answer with `dr_agent_mem_root`, whose default is the parent
  of `dr_agent_mem_dir`, so the reports for Claude Code, Codex and
  `hermes-local` are unchanged and a test pins each of them to that default.

### Fixed

- An agent module that left a function out served the answers of the module
  loaded before it. `lib/common.sh` loads an agent when the library loads,
  before any configuration is read, so that module is normally `claude`.
  With `DRAUGR_AGENT=antigravity`, `dr-mem` therefore reported memory as
  supported, labelled it `Claude Code` and named `~/.claude/projects`, a
  directory the Antigravity image does not have; `dr-plugin` claimed support
  for the same reason. `dr_agent_load` now loads `lib/agents/default.sh`
  before the selected module, so a module answers only for itself and need
  define only what differs. The agents that already defined the whole
  interface are unaffected.

- `lib/agents/default.sh` did not define `dr_agent_mem_quiesce`, although
  `dr_agent_mem_quiesce_wait` calls it and three modules implement it. An
  agent without a memory layout now reports that it has finished writing
  rather than reaching a function that is not defined.

### Security

- A writable mount of the shared plugin store is now refused in every
  project, whatever agent it runs. Draugr had one check per agent, each
  guarding `$DRAUGR_PLUGIN_STORE/<agent>`, and the packages that Claude
  Code and Antigravity projects install sit at `$DRAUGR_PLUGIN_STORE/seed`,
  a sibling of all three. No check named that path, so any project could
  declare a writable mount of it and change the packages other mounds
  install, hooks included. The same per-agent shape left a second hole: each
  check gave up when its own directory was absent, so on a host whose store
  held only a Claude library, a writable mount of the whole store was
  reported by nobody. One check, `dr_plugin_mount_conflict`, now guards the
  store itself, does not require it to exist, and ignores `DRAUGR_AGENT` and
  `DRAUGR_PLUGIN_AUTO`, because a project can write through a mount even
  when it installs nothing. `dr-up` refuses, and `dr-status`, `dr-doctor`
  and `dr-plugin status` report. `dr-status` and `dr-doctor` gain the
  Antigravity case, which only `dr-up` had checked.

- `DRAUGR_CRED_CARRY` joins the guarded configuration keys, so Draugr stops
  rather than acts when it skips an untrusted file that sets it. Recreating
  a mound is how you drop a session you no longer trust, and until now a
  skipped file holding `DRAUGR_CRED_CARRY=off` restored the default, which
  carries the sign-in into the new mound. The key also took any value but
  the exact string `off` as permission to carry, so `DRAUGR_CRED_CARRY=no`
  read as a refusal and carried the sign-in anyway; `dr-up` now takes only
  `on` and `off` and names the mistake. Skipping the copy does not revoke
  the session: revoke it with the provider if you believe it is known to
  someone else.

- `DRAUGR_MEM_TRANSCRIPTS` now reaches Codex and Antigravity. Both ignored
  it, so a mound exported its whole conversation history to the host however
  the key was set. For Codex, `off` keeps `sessions`, `archived_sessions`,
  `session_index.jsonl`, `history.jsonl` and the thread-history databases in
  the mound and still exports the memory; `newest` does what `all` does,
  because Codex keeps every session in one index. For Antigravity, `off` is
  refused rather than obeyed: that agent keeps no memory apart from its
  conversations, so `off` would transfer nothing, `dr-mem check` would then
  call the mound fully exported while it still held every conversation, and
  `dr-rm` would delete them without its warning. The message names
  `DRAUGR_MEM_SYNC=manual`, which keeps conversations off the host and keeps
  that warning. The probe behind the warning reads the full list whatever
  the setting says, for both agents, so a privacy setting can never present
  unexported work as nothing to lose.

- The archive that carries a sign-in into a recreated mound is now checked
  before anything is written. It comes out of the mound being replaced, so
  it is outside data, and the receiving mound used to unpack it with `tar
  -x` straight into the home directory. An archive holding `../`, an
  absolute path, a link or any name the agent module did not ask for wrote
  wherever it pointed, which reaches `.bashrc` and every dotfile that runs
  on the next shell. Draugr now names the files it expects, refuses the
  archive whole if it holds anything else, refuses a link or a directory
  under an expected name, caps the size, and sets the mode itself rather
  than taking the sender's. One bad entry stops the carry, which costs one
  sign-in.

- A mound no longer installs a plugin package older than the commit it was
  asked for. A mount is fixed when the mound is built, so a library
  republished afterwards still shows the old package, and the package
  directory is named for the version, not the commit, so an unchanged
  version looked right. Draugr installed it and then recorded the
  *requested* commit against it, after which every later attach skipped the
  update, a security fix included. The install now compares the mounted
  library's own record of the commit and stops, naming `dr-up --recreate`.

- Draugr no longer loses track of a plugin it installed in a mound. The
  cleanup deleted its ownership record even when `agy plugin uninstall`
  failed, so the plugin stayed with its hooks live and nothing afterwards
  knew Draugr had put it there. A failed `agy plugin list` was also read as
  an empty list, which made the cleanup delete every record while the
  plugins remained. The record is now kept unless a removal succeeds,
  nothing is removed while the list has not answered, and a failed list
  reinstalls rather than trusts a record that only says Draugr installed
  the plugin once.

- `dr-plugin disable` works when the package is gone from the Claude
  library. It went through the same code as `enable`, which reads that
  library and stops when the package is missing, so a choice became
  impossible to withdraw exactly when withdrawing it mattered: the plugin
  stayed enabled and every mound that already had it kept running it.
  `dr-plugin sync` even advised disabling it. A disable now works from the
  saved choice alone, and `enable` still requires the files.

- A bundled Draugr skill no longer replaces a skill Draugr did not write.
  The directory it writes into is shared with the agent and the user —
  Hermes ships 12 categories in it — and the cleanup had always been
  careful to remove only stamped directories while the write was not, so a
  Draugr skill whose name collided silently changed what the agent did. A
  write into a directory holding an unstamped `SKILL.md` is now refused and
  reported, and both the write and the cleanup refuse to follow a link.

- `dr-plugin status` reports a writable mount of the plugin store before it
  reports anything else. All three agent modules tested it only after
  returning early for another agent, for `DRAUGR_PLUGIN_AUTO` being off, or
  for no plugin being enabled, so the one command meant to explain the
  wiring stayed silent about the thing that stops `dr-up`.

- The Antigravity export no longer expands the names of the project records
  it selects. Those names come from a glob over `config/projects/*.json`,
  and the loop that read the list split on spaces and expanded patterns a
  second time, so a record named `two words.json` broke the export and one
  holding `*` could have matched other files. The selection now splits on
  line breaks alone with globbing off. Both sides of a transfer also test
  `config` and `config/projects` for being links, which the previous check
  did only for the final entry, so a link at either no longer sends a copy
  out of the tree.

## [0.19.0] — 2026-12-27

### Added

- `DRAUGR_AGENT=hermes-local` runs Hermes Agent against a model on your own
  machine. It is the first agent here with no vendor behind it: no sign-in,
  no key, and the cloud model endpoints closed. Set `DRAUGR_MODEL`,
  `DRAUGR_MODEL_CTX`, `DRAUGR_MODEL_URL` and a matching reach rule, and the
  rest is configured. The kit also installs `python3`, pip, venv, `sqlite3`,
  `xz`, `file`, `patch` and `zip`: the published image carries none of them,
  and the Claude and Codex images carry the first four, so a Hermes mound was
  not the usable one those are. Plugins work through `dr-plugin`, with the
  limits the next entry records.
  [Hermes Agent on a local model](docs/AGENT-SUPPORT.md#hermes-agent-on-a-local-model)
- `dr-plugin` manages Hermes Agent plugins, as far as the published image
  allows. Hermes carries its own catalog of **3333 plugins** at
  `/opt/hermes-agent/app/plugin-catalog`, one YAML file each, every entry
  pinning a full 40-character commit and admitted only by a merged pull
  request. `dr-plugin search` reads it, `dr-plugin add` clones at that commit
  into the shared library, and `list`, `enable`, `disable`, `remove`,
  `update` and `rollback` work as they do for the other agents. The build
  runs in a temporary mound, so third-party code is never cloned on the host.

  **It works around a broken plugin manager, and gives two things up.** Every
  verb of the agent's own plugin CLI that publishes or enables a plugin fails
  with `pm-runtime: packaged PM runtime is missing`, because the image is
  built with no `pmRuntime` in its install stamp and no runtime to name. A
  plugin directory placed by hand loads perfectly well, and
  `hermes config set plugins.enabled` takes effect, so Draugr does those two
  steps itself. Writing that list skips the step where Hermes asks about
  declared capabilities, so Draugr **refuses a plugin that declares any** in
  its own manifest rather than grant them silently; and a plugin that needs a
  third-party Python package cannot work at all. An install through the
  agent's CLI also **exits 0 while reporting that it failed**, which is why
  nothing here reads its status.

  Hermes loads plugins only from `~/.hermes/plugins`, and `HERMES_HOME` would
  move the memory and the session store with them, so no variable can point
  it at a mounted library. `dr-up` mounts the library read-only and the
  attach file copies each enabled plugin in. A placed directory records the
  commit it came from, so a later attach copies nothing; one that leaves the
  enabled list is removed, and only directories carrying that record are, so
  a plugin installed by hand in the mound survives.
  [Plugins, and the broken plugin manager](docs/AGENT-SUPPORT.md#plugins-and-the-broken-plugin-manager)
- `dr-mem` transfers Hermes Agent memory. Hermes keeps its state under
  `~/.hermes` and keeps it global to the mound, with no per-project
  directory, so the mound is the project boundary. The export carries the
  notes from `memories/`, the skills Hermes **learned** rather than the 3.7 MB
  the image ships, and the session store. `skills/.bundled_manifest` names
  every shipped skill, so a skill it does not name is one the agent made.
  `SOUL.md` stays behind: it is the shipped persona, and importing an old
  copy would pin an old default. Two differences from the other agents:
  `DRAUGR_MEM_TRANSCRIPTS=newest` carries the same bytes as `all`, because
  every session is in one database and `hermes sessions import` reads only
  Claude Code and Codex exports; and an import replaces the conversations of
  the mound it lands in, for the same reason. Learned skills are merged into
  the shipped tree, not substituted for it.
- Draugr pushes your own copy of an agent's persona file into every mound.
  Hermes Agent keeps its personality in `~/.hermes/SOUL.md` and the image
  ships one; put yours in `~/.config/draugr/hermes-local/SOUL.md` and it
  replaces the mound's copy at attach, before the agent starts. Having the
  file is the only switch, and `dr-status` names the persona in force. A
  persona is the opposite of memory, so this only ever pushes: the memory
  export leaves `SOUL.md` in the mound, because one mound's edit should not
  travel to the next. The file is sent base64-encoded, so any prose survives
  it; an empty file is ignored rather than blanking the shipped persona, and
  one over 64 KB is refused. Nothing changes for Claude Code or Codex, which
  read their instructions from the repository.
- Agent modules can prepare the agent inside the mound at attach, through
  `dr_agent_model_setup`. This is for an agent whose endpoint lives in a
  configuration file that no flag and no variable reaches: attach is the only
  moment Draugr knows the current address of this machine, so anything
  written earlier is stale once WSL restarts. Nothing changes for Claude
  Code, which uses a variable, or Codex, which uses arguments.
- Agent modules can name a workload other than their own name. sbx accepts
  a kit reference wherever it accepts one of its ten built-in agent names,
  and `kit.shortcuts.<name>` can only be set for those ten, so an agent
  Draugr adds supplies the reference from `dr_agent_workload_ref`. Nothing
  changes for the built-in agents, which are their own reference.
- Hooks can live in `~/.config/draugr/hooks/<name>` as well as in a
  project. The global hook runs first, then the project's, so a project
  adds to the setup rather than replacing it. A global hook needs no
  `dr-trust` entry: it is trusted by sitting in your own configuration
  directory, which is the same rule that already covers the files beside it.
- `dr-init --model-hook` installs a `post-up` hook that starts the
  query-only Ollama proxy, in every project at once. It refuses to
  overwrite an existing hook without `--force`, and does nothing in a
  project that sets no `DRAUGR_MODEL`.
- `DRAUGR_MODEL_CTX` sets the context window to ask the model server for.
  With Ollama this is a load-time allocation, not a per-request limit: a
  value that differs from the one the resident model was loaded with
  reloads it. The same `qwen3:8b` measured 5.6 GB of VRAM at 4096 and
  7.5 GB at 16384. [`DRAUGR_MODEL_CTX`](docs/CONFIG.md#draugr_model_ctx)
- `dr-up` and `dr-status` say when the model endpoint is down and no hook
  starts it, and name both fixes. They say nothing once either one is in
  place, and `dr-up` never refuses over it: the probe runs after the hook
  has had its chance.

### Security

A review of the Hermes work found nine weaknesses. All nine are fixed here.

- **A Hermes memory import could replace the agent's settings.** Every name
  under `conversation/` was copied into `~/.hermes` itself, so an import could
  write `config.yaml`, which carries `model.provider` and `model.base_url`, or
  replace the `plugins/` tree. Memory is content the agent is told not to
  trust, so it must not be able to become configuration or code. An import may
  now hold only the three shapes an export produces: notes at the root,
  `skills/<group>/<skill>/`, and `conversation/state.db` with its optional
  `-wal`. The layout is checked on the host before anything is uploaded and
  again in the mound before anything is installed, a learned skill may not
  take the name of one the image ships, and an import carrying no database
  leaves the mound's sessions alone instead of deleting them.
- **An agent's own kit could be left off the sbx command line.** `dr-up`
  entered the kit loop only for a non-empty `DRAUGR_KIT` or a generated Codex
  kit, while the build record, `dr-kit drift` and `dr-kit apply` all read
  `dr_kit_refs`, which adds the kit the agent needs whatever `DRAUGR_KIT`
  holds. `DRAUGR_KIT=` therefore built a `hermes-local` mound without the deny
  rules that close the published workload's sixteen cloud endpoints, while
  `.draugr/kit.applied` recorded that the kit had been applied. The condition
  is gone, so one list serves creation, the record and the drift report, and a
  missing agent kit now refuses instead of building the cloud configuration.
  `dr-kit` carried a second copy of the same condition and refused outright
  with "this project has no kit"; it asks `dr_kit_refs` too.
- **A failed plugin inspection counted as consent.** The capability check
  discarded the result of its own `sbx exec`, so a build mound that had gone
  away read as a plugin that declares nothing, which is the one answer the
  check exists to refuse. It now fails closed on an inspection error, a
  package with no manifest, and an answer it cannot read, and the verdict
  travels on a marked line so a banner on stdout cannot be mistaken for one.
  The match also accepts `"capabilities":` and `'capabilities':`, which YAML
  allows and the old pattern missed.
- **A writable mount reached libraries the project did not use.** The
  writable-mount check asked whether *this* project installs plugins, so a
  project running a third agent was never checked against either shared
  library, and the check went quiet when installation was off or every plugin
  was disabled. A library is shared by every project on the host, so both
  libraries are now checked for every project whenever the store is
  configured. The advice no longer offers `DRAUGR_PLUGIN_AUTO=false`, which
  silenced the check and left the writable mount in place.
- **A stale plugin could be recorded as updated.** Publishing a library
  replaces the directory by renaming it, and a running mound keeps the mount
  it was created with, so an attach could stamp the new commit onto the
  previous copy and every later session trusted that stamp. Each published
  package now carries the commit it was built from, the mound compares it
  before placing anything, and a package that is missing, unstamped or at
  another commit stops the attach and names `dr-up --recreate` instead of
  warning and enabling it anyway.
- **`dr-merge` could merge commits made after the review.** The documented
  workflow is `dr-diff` then `dr-merge`, and the fetch inside `dr-merge` swept
  in whatever the mound had committed in between. It now remembers where the
  branch stood, and stops and lists the new commits when the fetch moves it.
  Running it again accepts what that listing showed, so the stop is once per
  change.
- **`hermes-local` could start with no model.** Only `dr-doctor` noticed, so
  the agent started and read whatever endpoint its own settings file still
  held. `dr-go` now refuses before either attach method runs, and a failed
  `hermes config set` ends the attach instead of printing a warning and
  leaving an earlier address in use.
- **The forge could report a vault it had not installed.** The share password
  reached the guest two copies before the command that restricted access to
  it, so a failure in between left it readable, and that command's result was
  never checked. The directory is restricted first, every access change is
  checked, the result is read back, and the password is removed again if a
  later step fails. `provision.ps1` also recorded the phase as installed
  whenever the two files were present, which files from an earlier run
  satisfy; a caught error now keeps the phase failed.
- **A plugin search could delete a build's files.** `dr-plugin search` takes
  no transaction lock, by design, but it reused the shared `.build` directory
  and the shared build mound name, so its exit handler removed a workspace
  that a running `dr-plugin add` was filling. It now uses a private workspace
  and a private mound name. The cleanup also recorded the mound name before
  the create, so a failed create asked sbx to force-remove a name that might
  belong to another command; it records the name only once the mound exists.

### Fixed

- An automatic memory export no longer fails because the agent has only just
  left. Leaving the agent closes the SSH connection before its process is
  gone, and `dr-go` exports at once, so the probe found the agent's own file
  open and refused the export for a state that cleared a second later. The
  advice it printed was "Leave the agent", which the operator had just done.
  Each agent now waits up to five seconds for a writer to go before giving
  up. Reported against a Claude and a Hermes mound; Claude Code, Codex and
  Hermes Agent all share the check and all three wait.

  A running agent is still refused, which is correct and unchanged: the wait
  is bounded so that an agent Codex left behind cannot hold the operator at a
  prompt. The second probe each agent makes *after* copying stays immediate,
  because it asks a different question -- whether anything wrote during the
  copy -- and waiting there would defeat it.
- `dr-policy --approve` now takes the comma-separated host list that
  `dr-policy --allow` already took. `--allow` never parsed the commas: it
  hands the string to sbx, which splits it. `--approve` reads the approval
  queue itself and matched the host literally, so a list matched no waiting
  request and the command exited 1 reporting that nothing was waiting.

  The match is still on whole names, now against a set, because a shared
  prefix must not let one named host carry in another. A host in the list
  with nothing waiting is named and no longer hides the others, and the
  confirmation names only the hosts that really have requests.
- Draugr's own skills now reach a `hermes-local` mound. sbx mounts the shared
  skills store into the mound for the agents it installs, at the path each one
  reads, and it does not do that for an agent Draugr adds:
  `/home/agent/.claude/skills` does not exist in a Hermes mound, so `draugr`,
  `draugr-handoff`, `draugr-kit` and `draugr-recreate` never arrived at all.
  Every `dr-go` now places them in `~/.hermes/skills`, where Hermes loads them
  as local skills with nothing to register. An unchanged skill is not
  rewritten, and an edit under `share/skills/` travels on the next attach.

  Only the skills Draugr ships are sent. The shared store also holds what
  other agents have written into it, and `dr-scan` exists so that somebody
  reads those before they reach an agent as instructions; copying the store
  wholesale into another agent would route around that review. Removal reads
  a stamp Draugr writes, so the twelve category directories the Hermes image
  keeps in the same place are never touched.
- `dr-doctor` now reports an agent that cannot work without `DRAUGR_MODEL` and
  has none. Every model check sat inside "if `DRAUGR_MODEL` is set", so the one
  agent that needs the setting to run at all was the one agent never asked
  about it. A `hermes-local` mound came up pointed at the model its image
  names, holding no credential for it, and said so only in its own banner once
  a session had started. The condition comes from the agent's module, not a
  list of names: an agent that takes a model endpoint and has no vendor secret
  to fall back on has nothing to talk to until the setting exists.
- `dr-go` now starts the agent's own program rather than the configured agent
  name. For every agent sbx installs the two are the same word, but
  `hermes-local` is a Draugr-side name and the program in the image is
  `hermes`, so a session ended immediately with
  `bash: hermes-local: command not found`. The agent module names the program
  through a new `dr_agent_command`, alongside the `dr_agent_workload_ref` that
  already names the kit for sbx. Nothing changes for the other agents: the
  default answer is the agent's own name.
- Draugr now refuses an agent name it cannot run, instead of passing it to
  sbx and letting the mound fail at creation. `DRAUGR_AGENT=hermer-local`
  used to survive `dr-init`, a commit and `dr-status` without a word, and
  surfaced only as `unknown agent` from sbx two commits later. `dr-init`
  stops before writing the name, `dr-up` and every command that acts stop
  before using it, and `dr-status` and `dr-doctor` report it and carry on.
  Each message names the near miss and the file the value came from.

  Nothing that worked before is refused. The built-in list is a snapshot of
  `sbx create --help`, so a name missing from it is put to sbx itself, and
  an agent a newer sbx adds still needs no Draugr release. A value holding a
  `/`, `:` or `.` is a kit reference and is passed through. If sbx cannot
  answer, the name is accepted.
- `dr-init --agent <name>` now reloads the agent's module, so the rest of the
  command asks the agent that was selected. Without the reload it still held
  the module for the agent the configuration named, which is why
  `dr-init --agent hermes-local` never offered the `--model-hook` setup that
  a local model needs: it asked `claude.sh`, saw an Anthropic sign-in, and
  stayed quiet.
- `hermes-local` no longer drops `--continue` from every session. It read
  `~/.hermes/sessions`, which exists in the image and stays empty because
  Hermes keeps every session in `~/.hermes/state.db`, so the check answered
  "no session" for a mound that held a conversation. It now asks the session
  store. Released in the same version that added the agent, so no setup that
  worked before is affected.

- `dr-layer provision --iso` can finish. It created the VM and installed
  Windows, then always stopped at the first guest command with `Permission
  denied`. A guest built from an ISO trusts only the key that the AppSandbox
  agent deployed, and the phase that installs the Draugr admin key ran after
  the step that needed it, so the fallback written for exactly this case sat
  below an `exit 2` and could never run. The guest staging directory is now
  created after the keys phase. Measured on AppSandbox 0.1.19: Windows
  installs from the ISO and reaches `online` in 7 minutes, so the 0.1.14
  change that stopped attaching installer ISOs to the runtime VM document
  does not break this path.
- The vault and screen phases no longer copy into a directory they failed to
  create. Both sent a quoted Windows path to a remote `mkdir`, and the quotes
  cost the backslashes between WSL, `powershell.exe` and `ssh.exe`, so the
  directory was never made. A trailing `2>nul & exit 0` then reported success
  for it, every copy failed with `No such file or directory`, and the run
  carried on. Both use the unquoted helper that the staging directory already
  used, and each copy is checked.
- `dr-layer provision` reports the vault phase as `FAILED` when the guest did
  not get the files. It printed `installed` whatever happened, so a run that
  copied nothing still claimed a vault, and the Visual Studio Code phase then
  failed on a share that was never set up. The phase now asks the guest
  whether the two files arrived. A vault failure also no longer ends the run,
  because the vault is optional.
- `dr-policy --pending` no longer reports a host as waiting for a decision
  when sbx did not answer the question. `sbx policy check` exits 1 for a
  denial and exits 1 for a query it could not answer, and Draugr read that
  status alone, so a sandbox that had gone or a daemon that did not reply
  became a confident "waiting for an answer" with the reason dropped on the
  discarded stderr. Draugr now reads the answer from the output, and stops
  and names the host when sbx answered nothing. `dr_policy_adhoc` and
  `dr_policy_pending` already separated a failure from an empty answer this
  way.
- `dr-policy --check` treats a denial as a successful report, which is what
  the documentation always described. It previously passed sbx's exit status
  through, so on a real machine a denial left the command exiting 1. A query
  sbx cannot answer still fails. The test suite did not catch this because
  the sbx mock exited 0 on a denial where the real tool exits 1; the mock now
  matches, and a test holds it there.
- `dr-reach` no longer treats a policy query that failed as "no rule is in
  force". Four readers shared that fault, and each turned a failed query into
  a confident claim: a `--close` removed nothing and reported the port closed,
  a listing said the mound could reach nothing on that machine, an open
  replaced rules it had not read, and the file that carries the open ports
  into the mound was rewritten to say every port was shut. The three readers
  now return 2 when the query fails, and each caller stops, or warns where the
  work it reports on had already succeeded. `_close_port` and the open path
  already wrote `|| dr_die` for this, which could never fire, because the
  helper had no way to signal a failure.
- `dr-doctor` says when sbx did not answer the question about the agent's
  credentials, instead of reporting that no secret is configured and that the
  agent starts signed out. The sbx mock grew a `secret` branch, without which
  a host that genuinely has no secret could not be told apart from a query
  that never ran.
- The sbx mock answers even when it cannot write the journal of calls that
  some tests read. It journals each call before answering, under `set -e`, so
  an append that failed ended it with empty output, and empty output reads as
  a denial. That is the only mechanism found by which the mock can answer "no"
  for a host a rule allows, which is how `dr-policy --pending: marks a host a
  rule already covers` failed twice on CI and never once here.

## [0.18.0] — 2026-12-23

### Added

- `--no-sync`, on `dr-merge` and `dr-send`, runs the command without the
  automatic fetch below. Use it on a merge to apply exactly the commits you
  reviewed with `dr-diff`.
- `DRAUGR_AGENT_ARGS_DEVIN`, because sbx lists `devin` among the agents it can
  run and Draugr's list left it out, so that agent could take no arguments.

### Removed

- `DRAUGR_AGENT_ARGS_GEMINI`. sbx has no `gemini` agent: `sbx create --help`
  on 0.57.0 lists `claude, codex, copilot, cursor, devin, docker-agent,
  droid, kiro, opencode, shell`, and creation refuses any other name. The key
  could never reach an agent. sbx supplies the agents and Draugr only passes
  the name through, so Draugr's list is now a copy of that one.

### Changed

- `DRAUGR_AUTO_SYNC`, default `true`, now covers `dr-merge` and `dr-send` as
  well as leaving the agent, so a separate `dr-sync` is no longer part of the
  routine. `dr-merge` fetches before the merge, so it applies what the agent
  has committed by now, and fetches again after it, so its last report
  describes the state the merge left. `dr-send` fetches after the send, in
  place of the line that asked you to run `dr-sync` yourself; that line still
  prints when no fetch ran. Until now a merge applied whatever the previous
  fetch had caught, so a mound holding new commits could answer `dr-merge`
  with "nothing to merge". A missing mound skips the fetch rather than ending
  the command, because the commits already on the host are still worth
  merging, and a failed fetch warns for the same reason. `dr-go` behaves as
  before and now shares the one implementation.
- `dr-sync --quiet` no longer prints "Run dr-diff to review or dr-merge to
  apply the commits". A next step is not new work, which is what `--quiet`
  asks for, and `dr-merge` now runs that fetch itself, where the line named a
  command that was already running.
- **Draugr now needs sbx 0.54 or newer**, raised from 0.37. `dr-ports` calls
  `sbx port ls`, `sbx port publish` and `sbx port unpublish`, which 0.54
  introduced when it deprecated `sbx ports`. From 0.56 the old verb warns on
  every call. `dr-doctor` reports a version below 0.54 as an error.
- The measurements in `docs/AGENT-SUPPORT.md` were repeated on sbx 0.57.0, in
  a new table beside the 0.53.0 one. Each row keeps the version that first
  produced its answer. Two changed: `sbx cp -L` now copies a tree holding a
  symbolic link out of a mound instead of returning HTTP 500, and the clone
  mound's Git remote moved off loopback TCP. The 0.56 confirmation for a
  workspace across the Windows/WSL boundary does not fire on the arguments
  Draugr passes, so unattended `dr-up` is unaffected.
- `docs/FORGE.md` records AppSandbox 0.1.19, measured on a host running it
  with guests still on the 0.1.8 components. No Draugr code had to change:
  `dr-forge up`, `status`, `doctor --deep`, `exec`, `key add`, `key list` and
  `down` all behaved as documented, and the Python SDK only gained methods.
  The VM status route now reports `fileTransferSupported`,
  `diskResizeSupported` and `agentVersion`, which a 0.1.8 guest answers with
  `false`, `false` and `unknown`. The snapshot source is byte-identical at
  0.1.8, 0.1.14 and 0.1.19, so the open upstream bug and Draugr's disk layer
  workflow are unchanged. Swarm Manager, the headline feature of 0.1.19, is
  unavailable under `--headless`, which is how Draugr starts the daemon. The
  host's display stack hung during that session and the machine had to be
  power-cycled, so 0.1.19 does not cure the hang a GPU-PV guest can cause.
  Windows logged no TDR and no display event for it.

### Fixed

- `dr-doctor` again recognises the Git remote that `sbx --clone` writes. From
  sbx 0.54 that remote's URL is `/sandbox/<name>`, a placeholder Git never
  resolves, and `remote.<name>.uploadpack` carries the transport, which runs
  `sbx upload-pack` against the daemon socket. Draugr matched only the older
  `git://127.0.0.1:<port>` form, so its check for a project whose remotes all
  reach into its own mound stopped matching, and a branch left tracking that
  remote went unreported. `dr-doctor` now reads the uploadpack as well as the
  URL, because a remote that fetches through sbx reaches a mound whatever its
  URL says.

## [0.17.1] — 2026-12-19

### Added

- `tests/lint-param-case.sh`, which refuses a local variable that differs from
  a `[switch]` parameter in its case alone. A name that collides this way
  assigns the parameter instead of making a new variable. The check runs in CI
  beside the other four lints, and `tests/repo.bats` now reads the lint
  directory, so a lint that no CI step runs is reported.

### Fixed

- The `automation` phase of `dr-layer provision` failed on every guest that had
  been provisioned before. `install-automation.ps1` stopped the running MCP
  server fifteen lines below `uv tool install`, for the unrelated reason that
  registering the login task needs it too. A running server holds files in its
  own tool environment open, so uv could not replace that directory, stopped
  with "Access is denied. (os error 5)" and left the environment half
  replaced. Nothing read uv's exit status, and the check that followed asked
  only whether the executable existed, which it did, from the install before.
  The phase then went on to an `auth` call, a task registration and a window
  mode that each failed in their own way, and reported a dead listener. The
  stop now runs first, and the three calls each report a non-zero status. One
  stop still serves both purposes, because nothing starts the server in
  between.
- `install-automation.ps1` builds the tool environment again when the
  installed server does not run. uv records the version it installed, so a
  plain install repaired nothing on the next provision: the executable was in
  place and every import inside it failed. The repair is conditional, because
  `--reinstall` downloads the wheels again.
- `dr-forge key add` authorized nothing and reported success.
  `lib/forge/guest.ps1` built the optional `-ReplaceOnly` argument in a
  variable named `$replaceOnly`, which PowerShell reads as the parameter
  `[switch]$ReplaceOnly`, because it matches variable names without case. The
  string did not convert to the parameter's type, and the script ran on with
  the switch still in the variable, so the mound key comment it sent to the
  guest ended in `False`. `dr-up` re-adding the key of a rebuilt mound took
  the same path.

## [0.17.0] — 2026-12-18

### Added

- A Codex project gets the enabled plugins of its Codex library with nothing in
  `.draugr.conf` about plugins or mounts. `dr-up` adds a read-only mount of
  `$DRAUGR_PLUGIN_STORE/codex/seed` and one generated kit that registers each
  marketplace and installs its plugins, for the same reason it already passes
  the repository: neither is the project's business. Claude Code needed none of
  this, because it reads its library when a session starts; Codex has no
  session-time path, so the package has to be installed in the mound and the
  kit needs the library mounted while it runs. Both values used to be written
  by hand in `DRAUGR_MOUNTS` and `DRAUGR_KIT`, and both of those keys replace
  their earlier value instead of adding to it: a project that named its own
  reference material deleted the machine-wide library in the same line, and
  nothing reported the loss. A researcher project did exactly that, and its
  Codex mound could not see a skill whose plugin was built, published and
  enabled the whole time. The generated kit registers each marketplace once
  however many of its plugins are enabled, and is written only when its bytes
  change.
- `DRAUGR_PLUGIN_AUTO`, default `true`, turns that off for one project or for
  the host. With it false, `dr-plugin kit` still writes one kit per plugin and
  you mount the library yourself.
- `dr-up` skips its own mount when the project already mounts the library or a
  directory above it, so a machine-wide
  `DRAUGR_MOUNTS="/mnt/c/Code/agent-plugins:ro"` is not joined by a second,
  nested mount of its `codex` subdirectory.
- `dr-status` names how many plugins Draugr puts in the mound, `dr-plugin
  status` names the mount and the generated kit, and `dr-doctor` reports the
  state of the pair, warning when plugins are enabled while
  `DRAUGR_PLUGIN_AUTO` is false. A mount that no configuration key records is
  one that nobody would otherwise see.

- `dr-doctor` reports a project whose git remotes all point into its own mound, and reports as an
  error a branch whose upstream is one of them, with the two `git config --unset` lines that undo
  it. A git client that finds no upstream can choose such a remote: one did, pushed a project into
  its own sandbox, and left the branch tracking it for two days. Detection is by URL shape, never
  by remote name, because `DRAUGR_REMOTE` is configurable and the remote sbx adds
  (`sandbox-<mound>`, pointing at `git://127.0.0.1:<port>/`) is not named by Draugr at all. A
  project with no remotes is not reported.
- `dr-up` re-adds the Forge SSH key of a mound that was rebuilt, and `dr-forge up` does the same
  for every running mound after its tunnel probe passes. A rebuilt mound has a new home, so its
  key is gone while the guest still authorizes the old public key under `draugr-mound:<name>`:
  the mound looked healthy and every forge command in it failed, and only `dr-forge key add`
  repaired it. Neither command starts the VM for this, and neither performs a first
  authorization: only a mound the guest already lists is re-added. The state is the pair (guest
  entry, mound key), readable at both ends, and Draugr stores nothing else.
- `dr-forge doctor` reports every state of that pair — `healthy`, `mismatched`, `recreated`,
  `revoked` and `none` — instead of the two it reported before, each with the command that
  resolves it.
- `dr-policy --pending` lists the network requests sbx is HOLDING for an answer
  in this mound, and marks the ones a rule already covers. `dr-policy
  --approve <host>` answers every waiting request for that host. These read the
  approval queue, which is a different source from the proxy log that
  `dr-policy --denied` reads: a request that is held is never logged as a
  block, so the log can be empty while the queue is full. The two verbs differ
  in what they open, not in how long it lasts: `--allow` writes a rule for the
  bare host and so for every port, while answering an approval writes
  `<host>:<port>`. Both are editable rules scoped to the mound, and `dr-kit
  adopt` saves both. Neither replays the request that failed, so the agent has
  to retry it.
- `dr-doctor` reports the approval queue: the number of requests waiting for
  this mound, or that Draugr could not ask. Those are different answers and
  only one of them means there is nothing to do.
- `dr-up` ends by reporting a non-empty approval queue, where the operator is
  already looking, and names `dr-policy --pending`. A failed query is silent
  there and only there: `dr-up` has finished its work by that point, and
  `dr-doctor` reports the failure.
- `lib/forge/ports.conf` is now the one definition of the five pinned Forge
  ports: 18022 for the guest's sshd, 18765 for the UIA MCP server, 18000 for
  the Unreal Editor MCP plugin, 18888 for the gateway proxy, and 18445 for the
  read-only vault. Bash reads it through `lib/common.sh`, which sets
  `_DR_FORGE_SSH_PORT` and its four siblings; PowerShell reads the same file
  through the new `lib/forge/ports.ps1`, which sets `$DrForgeSshPort` and its
  siblings. Neither reader has a fallback value, because a fallback is the copy
  that silently disagrees after somebody edits the other one; a missing or
  malformed definition stops the command instead.

### Security

- `dr-up` refuses to build a Codex mound while `DRAUGR_MOUNTS` overlaps the plugin library with
  anything other than `:ro`. The mount's access suffix was stripped before Draugr decided whether
  its own read-only mount was needed, so a `:rw` item on the library or on a directory above it
  suppressed that mount and went to sbx with its mode intact. Every Codex project on the machine
  now installs from that one library, so a single writable mound could change the packages and the
  enable state that all of them read, which `docs/SECURITY.md` promises cannot happen. Any overlap
  counts, in either direction, because a writable mount of a directory inside the library reaches
  the staging tree that gets published; an item with no access suffix counts too, because a missing
  suffix leaves the mode to sbx rather than promising read-only.
- `DRAUGR_PLUGIN_AUTO`, `DRAUGR_PLUGIN_STORE` and `DRAUGR_AGENT` are guarded settings. Each decides
  whether a host directory of instructions is mounted and which packages are installed, and a
  command that acts now stops when an untrusted file sets one. A project file holding only
  `DRAUGR_PLUGIN_AUTO=false` used to leave automatic installation at its default of true when
  Draugr skipped the file, so an opt-out Draugr could not read was silently undone.
- The mount is `$DRAUGR_PLUGIN_STORE/codex/seed`, the current publication, instead of the directory
  above it. That directory also holds the build mound's own writable workspace, a staging tree that
  can hold a package which failed validation, and the packages removed from the catalog in
  `seed.old`. None of those is part of what a mound installs, and a mound can no longer read any of
  them. `dr-plugin` replaces `seed` by renaming a new directory over it, so a running mound keeps
  the publication it was built from: the kit reads the mount only while it installs, each mound
  copies the package into its own cache, and a library change is reported as kit drift.
- The generated kit carries a digest of the enabled rows and of each enabled package's bytes. Its
  install commands name only the marketplace and the plugin id, so replacing a plugin with a fixed
  version left the kit byte-identical: `dr-kit drift` reported a match, `dr-kit apply` reported
  nothing to apply, and every mound kept the old package in its private cache. A disabled plugin is
  left out of the digest, because nothing installs it.
- `dr-kit apply` asks sandboxd what the mound actually has before adding the generated kit, and
  refuses when the library mount is absent, writable, or cannot be read. Only creation adds that
  mount, so the install could run against a path holding nothing, or something else, and then
  record success.
- Each project gets its own generated kit, at a path carrying a digest of the library it was built
  from. Every project under one `DRAUGR_CONFIG_HOME` shared a single path: a project with a second
  library replaced the first's specification, and any project with the feature off deleted the
  directory outright, which included a Claude project running nothing but `dr-up --print`. An
  opt-out now stops referencing the kit and deletes nothing, because the kit belongs to a library
  rather than to a project. The specification is written through a temporary file in the same
  directory and renamed into place.
- `dr-up` checks the kit paths again after starting the mounds this project requires, and stops
  before removing an existing mound if one has gone. Starting a dependency runs `dr-up` in another
  repository, which writes kits of its own, and the sbx arguments already held a fixed path for
  each local kit.

- The Forge key state compares the **key body** at both ends, not just whether each side has a
  key. A mound holding a key the guest does not authorize was reported as `healthy` while nothing
  in it could sign in to the guest: both sides had an entry under the same name, and only their
  existence was compared. That state is now `mismatched`, and it is never repaired automatically,
  because replacing the guest's entry would settle a conflict nobody decided and is also how a
  revocation made moments earlier gets undone.
- `dr-rm` revokes the guest's authorization for the mound it removes. The guest's entry is keyed
  on the mound's name, and a mound is named after the last directory of its project path, so two
  projects in different places both called `app` are both `draugr-app`. An entry left behind was
  a grant waiting for the next mound of that name, which need not belong to the project that
  earned it, and signing in to the guest is Administrator access. An entry left by any other
  route — `sbx rm`, or a removal while the forge was down — still needs `dr-forge key rm <name>`;
  `docs/FORGE.md` says so, with what does and does not narrow the risk.
- The automatic repairs in `dr-up` and `dr-forge up` may replace the guest's entry and may no
  longer create one. `dr-forge up` reads the guest's entries once and then writes, so a
  revocation that landed in that window was undone. The refusal is enforced inside the guest,
  under the same mutex as the read. An operator running `dr-forge key add` is making the
  decision, so that path still authorizes a mound for the first time.
- `dr-doctor` reads every URL a git remote can use, and both of a branch's destinations. Git
  pushes to `remote.<name>.pushurl` when it is set, and a branch pushes to
  `branch.<name>.pushRemote` or `remote.pushDefault` before falling back to its upstream. Reading
  only the fetch URL and the upstream called a remote that fetches from a server and pushes into
  the mound safe.
- `dr-doctor` quotes every argument of the repair commands it prints. A branch named
  `release&docs` produced a line that the shell split at the ampersand, so the paste ran
  `git ... --unset branch.release` in the background and then `docs.remote` as a command. A
  repository path with a space broke the same lines.
- `dr-policy --pending` names the ports each waiting host asked for, and `--approve` names every
  port it is about to open before it asks. The report grouped by host and the confirmation
  counted requests, so neither said what an answer would open — including a port that arrived
  between reading the report and answering it.
- Image cleanup asks the registered runner task where the job store is, instead of holding a
  second copy of the default path. `install-visible.ps1` takes `-Store` and the installer
  recommends relocating the store, so a relocated store left cleanup checking an empty default:
  it reported success with the jobs still in the image, and the next step is saving that image.
  Cleanup now prints the store it used and which of the three sources answered — the `-JobStore`
  argument, the task, or the default.
- Image cleanup fails when it cannot read the job store, instead of counting it as empty.
  Enumerating a directory it has no access to answered zero, and zero reads as "nothing is left".
  It also stops and disables the runner task before deleting the store, and counts what remains
  again after every other cleanup step: the first count was taken before those steps, and a job
  still finishing then could write a log afterwards.
- The visible job runner checks the whole store path for a junction on **every scan**, not only
  at submission. A junction at the store redirects every job directory under it, and each per-job
  check passed because those directories are ordinary ones. A job directory is also refused
  before its record is read now, because the record is what names the script the task runs.
- `draugr-job prune` deletes only directories whose name has a job id's shape. It deletes
  recursively, an operator can point `-Store` at a directory of their own, and a directory whose
  record cannot be read was treated as a finished job. Anything that is not a job is now listed
  for the operator and left where it is. The counts only rise for removals that happened: a
  locked log left its directory on disk while the report said the store had been reclaimed.
- `draugr-job stop` confirms that the process it is about to kill is the job's own, and refuses
  to kill one it cannot confirm. The record carries the process creation time as ticks, which is
  compared exactly, and a record written before that field is compared to the whole second rather
  than through the five-minute window the reader falls back to. Windows reuses process ids, so a
  record naming a number that has come round again named somebody else's process. A refusal exits
  1 and leaves the record alone: writing the stopped state would report a live job as finished,
  and `stopped` is terminal, so pruning may then reclaim its directory.

### Removed

- The `-ForwardPort` parameter of `lib/forge/vm.ps1` and `lib/forge/init.ps1`.
  No caller ever passed it, so its only effect was to hold a second copy of
  18022. Both scripts now read the pinned port from `lib/forge/ports.conf`.

### Changed

- `dr-status`, `dr-doctor` and `dr-plugin status` report the next build, the recorded build and an
  unverified state as three different answers about the Codex plugin library. With no mound at all,
  the first two said "mounted and installed", and `dr-plugin status` said a project got no plugins
  as soon as automatic installation was off, although turning it off removes neither an existing
  mount nor the packages already installed. A record that is absent is now distinguished from one
  that is present and empty.

- `dr-skills list` names the agent of each plugin library it lists, and lists
  both. It reads machine settings only, so it cannot know a project's agent: in
  a Codex project it used to print the Claude library's 22 skills under "Skills
  in your plugin library", none of them installable there. That answer is what
  sent one investigation to the wrong library first.
- `dr-plugin kit` for Codex says that Draugr already installs the enabled
  plugins, and that these kits are for a disabled plugin or for
  `DRAUGR_PLUGIN_AUTO=false`.
- `dr_create_drift` compares the line `dr_create_facts` printed instead of
  reading the key's variable again. A fact that is computed rather than stored
  in a configuration key could not otherwise be compared, and the Codex plugin
  mount is such a fact.

- `dr-policy --denied` no longer says "no blocked hosts" while requests are
  waiting for an answer. With an empty log it reports the size of the approval
  queue and names `dr-policy --pending`. The old wording read as "nothing to
  do", and an agent that hit it told its operator to run raw `sbx policy
  approval` commands, because nothing in Draugr named the queue.
- The Draugr skill now maps the approval queue onto the Draugr verbs and
  refuses to relay `sbx policy approval ls`, `inspect` and `respond`.
- The two SSH snippets and the gateway templates carry a placeholder instead of
  a port number: `@SSH_PORT@` in both snippets, and `@SSH_PORT@`,
  `@PROXY_PORT@` and `@VAULT_PORT@` in the gateway templates. `dr-setup`,
  `dr-forge key add` and the gateway generator fill them from the one
  definition and refuse to install a block that still has a placeholder in it,
  because an unfilled `Port` line would quietly send every Forge alias to port
  22. The written files are unchanged.
- `lib/forge/probe.ps1` names its port facts `port_ssh`, `port_ssh_far`,
  `port_proxy`, `port_vault`, `port_uia` and `port_ue`, replacing
  `port_18022`, `port_18022_far`, `port_18888`, `port_18445`, `port_18765` and
  `port_18000`. A number inside a fact name was a second definition that
  `bin/dr-forge` had to repeat in order to read the answer, so the two would
  have had to be renumbered together. These names are internal to the probe and
  `dr-forge`; no command's output or exit code changes.
- The comment that kept the layer store default equal in two files is gone. The
  default has one definition, the `-Root` parameter of `lib/forge/layer.ps1`,
  and `lib/common.sh` no longer repeats the path. `bin/dr-layer` still omits
  `-Root` when `DRAUGR_FORGE_LAYERS` is empty, so reports still identify the
  value as a default.
- The model port keeps its two copies, `DRAUGR_MODEL_URL` in `lib/common.sh`
  and `OLLAMA_PROXY_PORT` in `share/ollama-proxy/ollama-proxy`, and that is now
  a recorded decision rather than an oversight. The proxy is a standalone
  script that is useful without Draugr, so it must not have to find a Draugr
  installation to learn which port to bind. Each side says why, and
  `tests/model.bats` now fails if the two disagree.

### Fixed

- `dr_forge_key` in `lib/forge/common.sh` returned the exit status of `tr` rather than of
  PowerShell, so only a caller that had set `pipefail` could see that a call to the guest had
  failed. It now captures the output and returns the real status, which is what lets Draugr tell
  "the guest authorizes nothing" from "the guest did not answer".

## [0.16.0] — 2026-12-08

### Added

- The mound's `Host *.forge` SSH block now reuses one connection for a burst of
  commands, with `ControlMaster auto`, `ControlPath ~/.ssh/cm-%n` and
  `ControlPersist 2m`. Each command used to pay a TCP connect, a key exchange, a
  host-key check and a public-key authentication, and to fork another `socat`.
  `ControlPath` is keyed by the name as typed, because every `*.forge` shares one
  `HostName`, `Port` and `User`, so a hashed key would give one control socket
  for every Forge VM and send a command to the wrong guest. A mound authorized
  before this change keeps its old configuration until `dr-forge key add` runs
  for it again.
- `draugr-exec` in the Forge guest runs a PowerShell script that arrives on
  standard input, in one logon. An agent reaching the guest with
  `ssh <vm>.forge <command>` had to get its script past four separate ideas of
  what a quote is, and each command was a separate logon with its own working
  directory and its own view of any mounted share, so a share mounted by one
  command was gone by the next. Now `ssh <vm>.forge draugr-exec < build.ps1`
  sends the script with no quoting at any layer and runs all of it together.
  Standard output is the script's own, diagnostics go to stderr prefixed with
  `draugr-exec:`, and the exit code is the script's. `dr-forge init` installs it
  in every VM, including VMs built from an older layer, and `dr-layer provision`
  has a new `exec` phase. Unlike `dr-forge exec`, it does not impose
  `SilentlyContinue` and never replays handled errors, so a script that handles
  an error and then succeeds exits 0 and says nothing.
- The Forge guest now has a job store at `C:\Draugr\jobs` and `draugr-job` to
  read it: `list`, `list --json`, `status`, `log` with `--tail` and `--stderr`,
  `stop` and `prune`. It is the reader for the detached launchers that follow,
  and it never starts a job itself. A job whose process died without writing a
  result is reported as `lost`, worked out at read time because the thing that
  would have recorded it is what died, and a process id is checked against the
  recorded start time so a reused id cannot make a dead job look alive.
  Retention has two tiers: logs for the newest 20 finished jobs and records for
  the newest 200, counted rather than aged because the guest is often off for
  days. A job that is not in a terminal state is never pruned. 0 means the verb
  worked, 1 that the id is not in the store, and 125 that `draugr-job` refused.
  `lib/forge/guest/cleanup.ps1` removes the store, which is its one exception to
  keeping logs under `C:\Draugr`: a build log must not travel inside a base
  image.
- `draugr-visible` in the Forge guest runs a PowerShell script from standard
  input in the session the operator can see. An agent reaching the guest over
  SSH lands in session 0, which has no desktop, so a graphical program it
  started was invisible and a dialog that stopped it was invisible with it. The
  script now travels through the job store and a scheduled task runs it in
  session 1 in a window with its own title and colour, output shown there and
  captured to the job's logs at the same time. `--detach` prints a job id and
  returns, `--check` answers whether anybody is signed in at the console (0, 1
  or 2), and `--cwd` and `--timeout` are there for the rest. The task's
  execution limit is eight hours by default and configurable, because a
  measured cold Unreal Editor build took 3 h 56 min. The runner takes
  `-WindowStyle`, `Normal` by default and `Hidden` for a caller that wants no
  window, which is the test suite: it starts real jobs and opened one window
  per job on the developer's desktop. `Minimized` is refused, because measured
  it still makes a window and takes the foreground. One runner instance drains
  the whole queue, oldest first, and it exits without releasing the queue lock
  so that a job submitted as it leaves cannot be dropped as a duplicate
  trigger. `dr-forge init` installs it in every VM, including VMs built from an
  older layer, and `dr-layer provision` has a new `visible` phase.
- The Draugr skill now tells an agent what working in a Forge actually
  requires. It had nothing about session 0, nothing about where a window
  appears, nothing about the cost of a new logon, and nothing about
  `draugr-shot`, which has existed and printed the path it wrote the whole
  time. The new sections cover session 0 against session 1 and the instruction
  that follows from it, piping a script rather than quoting one, which launcher
  is headless and which is visible, what does not survive between calls,
  reading a detached job back with `draugr-job`, SFTP with the drive-qualified
  path trap named, and the order to try before touching the UI at all.
  `tests/skills.bats` asserts the sentences that carry behaviour literally, so
  a later prose pass cannot quietly drop one.
- `dr-forge doctor --deep` has an eleventh link: which agent commands the guest
  has, which of them an SSH session can reach, and whether anybody is signed in
  at the console. `dr-forge init` installs those commands in a VM built from an
  older layer, so a Forge can have all of them, some of them, or have them
  installed and out of reach, and the only way to find out was to run one and
  read the failure. The link tests the launcher FILE rather than the PATH,
  because a multiplexed channel shares the master connection's Windows logon
  and so the environment that logon was given, and can be missing a directory
  added since; a command in that state is told to close the master instead of
  to install anything. Nobody signed in at the console is reported and is not a failure,
  since `draugr-exec` needs no session. The expected set of commands comes from
  the guest probe's own answer, so a command added to an installer reaches this
  report without an edit in `dr-forge`, and `tests/forge.bats` requires every
  `draugr-*.cmd` an installer writes to appear in the probe's table. The answers
  ride inside the request the deep probe already sends, so the link costs no
  extra round trip.
- `dr-forge doctor` now reports a running mound that was authorized before SSH
  multiplexing, and names `dr-forge key add` as the cure. Such a mound works, so
  nothing reported it: every command in it pays a fresh connect, key exchange,
  host-key check, authentication and `socat`, and a burst of them is slow for no
  visible reason. The marker is the `ControlPath` line rather than
  `ControlMaster`, so a block written before the `%n` fix is reported too. The
  Forge key check and this one are answered by one `sbx exec`.
- The starter kit that `dr-init` writes now links `/mnt/c`, `/mnt/d` and
  `/mnt/e` to the mound's drive roots, so a path copied from WSL, from
  `.draugr.conf` or from the documentation resolves inside a mound. A mound
  mirrors the Windows drives at `/c`, `/d` and `/e`, and the `/mnt` prefix was
  the only difference between the two spellings of the same place. Both
  templates carry the command, because `dr-init` picks one by sbx version. A
  project that does not want the links deletes the command from its kit; an
  existing project keeps its committed kit and does not get them by itself.
  Three shorter ways to write it were each measured wrong. A
  `[ -e /mnt ] || ln -s / /mnt` guard does nothing at all when `/mnt` is
  already there, with exit status 0 and no output, and where it does link,
  `/mnt -> /` makes `/mnt/mnt/mnt` resolve without end, which `find -L`
  reports as a file system loop. `ln -sfn /c /mnt/c` onto a real directory
  puts the link inside it, giving `/mnt/c/c`, also with exit status 0 and no
  output. A plain `rmdir /mnt/c` fails loudly instead: exit status 1 with
  `Directory not empty`. Whether a `/mnt` is there at all is not something a
  kit can assume, and the images differ: one codex mound here held an empty
  `/mnt/c/Temp`, another built from a different codex kit digest had no
  `/mnt`. The command therefore loops over the three letters and removes the
  empty directory tree for each with
  `find $m -depth -type d -exec rmdir {} +`, which cannot lose a file, because
  `rmdir` refuses a directory that holds one and that refusal protects its
  parents. In a live test, sbx ran the command as root in 20 ms and the
  workspace was then readable through both spellings.

  Because it runs as root, two checks come first. `/mnt` itself has to be a
  real directory: a kit that carries `[ -e /mnt ] || ln -s / /mnt` leaves it a
  symlink to `/`, and then `/mnt/c` is the drive mirror rather than a
  directory to replace, so removing the empty tree there walked the mirror —
  six directories in a measured stand-in root, including an empty mount point
  — and then reported that it had left things alone. A `/mnt` that is a file is
  refused for the same reason. And a drive that holds a file is now found
  before anything is removed, with `find $m ! -type d -print -quit`, because
  the old order took every empty directory beside the files and still called
  the drive untouched. `tests/repo.bats` measures both by extracting the
  shipped command and running it against a stand-in root, so a grep cannot be
  what stands for the guard.

### Fixed

- `draugr-job stop` no longer reports success while the job goes on to run. It
  takes the visible runner's queue lock, so a stop cannot land in the window
  between a runner claiming a job and recording the process it started. In that
  window `stop` saw a job with no process, wrote `stopped` and returned 0, while
  the runner started the script on the guest desktop, so an operator could not
  rely on the result to prevent an unwanted action. The runner now starts its
  child with that lock still held, and refuses to start a job whose record no
  longer says `accepted`. `stop` also confirms the process has really gone
  before writing `stopped`, because `Stop-Process` returns before a process has
  finished dying, and it reports the task and process failures it used to drop
  with `-ErrorAction SilentlyContinue`: a stop that cannot end the job exits 1
  and leaves the record alone, so `status` keeps saying `started`. A stop that
  cannot take the lock within `-LockWaitSeconds` exits 1 and changes nothing.
  Two limits, stated rather than hidden: a scheduled interleaving of cancel and
  start is not tested, because the window is closed by construction once both
  sides take the lock and pausing the runner between its claim and its start
  would mean instrumenting the shipped script; and the refused-kill branch is
  reasoned rather than measured. Found by the security review of `dc9c01d`.
- The Forge guest's job store now refuses a reparse point, and the scheduled
  task that drains it is verified rather than assumed. The store holds scripts
  that `draugr-visible` runs in the operator's own session, so whoever decides
  what is in it decides what runs on that desktop. Three things changed.
  `draugr-job`, the submitter and the runner all refuse a store that is a
  junction or a symlink, or that sits under one, checked at every level of the
  path rather than at the leaf, because a junction at `C:\Draugr` with a plain
  `jobs` inside defeats a leaf test; the runner also skips a job directory or a
  `script.ps1` that is a link, and the submitter exits 125 instead of
  publishing into one. Image cleanup refuses one too, and removes nothing:
  measured, `Remove-Item -Recurse -Force` on a junction removes the link and
  leaves the target alone, so a removal that followed one looked done while
  every build log stayed on the disk and the leftover count found nothing. The
  installers refuse a linked code directory as well — `C:\ProgramData\draugr-exec`
  and `C:\ProgramData\draugr-visible`, which hold the scripts the scheduled
  task actually runs, and `New-Item -Force` writes through a link — and the
  runner checks the path of `draugr-job` before running it at idle, because
  `Test-Path` answers that a file is there and not that it is where you think.
  The task is now registered again when its action,
  account or logon type does not match this install, where before a task of the
  right name was reused with nothing looked at; an account name is translated
  to a SID first, so one account under two spellings does not read as two and
  cause a correct task to be replaced on every run. And the installers report
  the store's owner and any account outside the expected set that its access
  list lets write, naming the ones found. They report on the code directory as
  well as the store, since that is where the scripts that run live, and they
  count four rights beyond write itself: deleting a file, deleting
  subdirectories and files, changing permissions and taking ownership, each of
  which ends in a different script at that path. That third one is a report
  and stays
  a report: Draugr sets no Windows permission, so the cure it names is a store
  in a location only this account and administrators can write. It is an entry
  listing and says so, not an effective-permissions answer: group membership
  and deny entries are not resolved, so an entry it prints is something to look
  at rather than a proven hole. `tests/repo.bats` now covers these two files as
  well, which keeps a permission from being applied here later as a
  convenience. Found by the security review of `dc9c01d`.
- Image cleanup in the Forge guest no longer reports the job store as freed
  while it is still on the disk, and a store it cannot remove now fails the
  run. `cleanup.ps1` printed the store's size, then deleted it with its errors
  suppressed, and never looked again. A log held open by a job that was still
  running therefore counted as reclaimed space, `dr-layer provision` recorded
  the phase as ok, and the operator went on to copy a base image with another
  machine's build logs inside it. Every outright deletion in that script now
  measures before and after, so the figure printed is what actually went — the
  cache sections already worked that way — and the job store, which is the one
  whose leftovers are a confidentiality problem rather than a cost, is counted
  afterwards. If anything remains, the script says so, names `draugr-job list`
  and `draugr-job stop` for the jobs that are probably holding it, and exits 1,
  which `provision.ps1` already turns into a FAILED phase and a failed run. The
  rest of the cleanup still runs, because a store that will not go is a reason
  not to image the disk rather than a reason to leave the caches in it. Found
  by the security review of `dc9c01d`.
- A Forge job's log now says it is over its cap while the job is still
  running, the visible runner applies the retention rule by itself, and
  `draugr-job` says which end of a trimmed log is missing. The cap was applied
  only after a job exited, so a long build grew its log without limit and
  without saying so, and an interrupted job left its log untrimmed. Trimming
  it earlier is not possible: the running job owns the file handle, and a
  rewrite fails with a sharing violation, measured rather than assumed. So the
  runner reports the overrun once per stream instead, saying why the trim
  waits, and `draugr-job status` reports it too, using the cap recorded in the
  job's own record. Retention is no longer waiting for somebody to type
  `draugr-job prune`: the runner runs that script when its queue empties, with
  the queue lock still held, so the documented counts now describe what
  happens. `draugr-job` is where the rule lives and the runner has no copy of
  it; a guest without `draugr-job` installed is told that nothing was pruned
  rather than left to assume it was. Two messages about a trimmed log were also
  wrong in both halves: they named the log's original size as "the per-job cap"
  and said "the rest was not written", when the cap keeps the NEWEST bytes and
  it is the beginning that goes. A reader deciding whether a build log is still
  useful needs to know which end is missing. One limit, stated rather than
  hidden: a job whose runner died while it was writing keeps its whole log
  until pruning reclaims it, because the trim lives in the runner that is
  gone. Automatic pruning bounds how many such logs a store can hold, which is
  as far as this goes — trimming inside `draugr-job` would mean a second copy
  of the trimming code in the one place that is meant to hold one copy of the
  retention rule. Found by the security review of `dc9c01d`.
- The `dr-trust` suggestion printed by `dr-name check` and `dr-dep status` now
  quotes the path, so the line works when it is pasted. An unquoted path that
  held a space reached `dr-trust` as two arguments and failed on both. This
  closes the caveat recorded in the 0.15.0 notes. The defect stayed hidden in
  `dr-name` because its output also carries the trust warning from
  `lib/common.sh`, whose own suggestion was quoted already.
- `dr_kit_allow_list` no longer reports a capability header as an allowed
  host. A v3 capability starts with `- type: …`, which is also a YAML list
  item, and the awk tested for a list item before it tested the indent, so an
  open `allow:` block swallowed every following capability and printed a host
  named `type: com.docker.sandbox/lifecycle@1`. `dr-policy` and the `dr-kit
  adopt` report both read that list. Nothing showed it until now, because
  every capability after the network one was commented out in both shipped
  kit examples, and the awk skips a comment; a project that uncommented one
  of its own would have seen it. The rule that recognises a capability header
  now closes any open allow block, rather than the list-item branch comparing
  indents, because YAML allows a list item at the same indent as its key and
  comparing there would drop a real host from a kit written that way. That
  rule now requires whitespace or a line end after `type:`, and that is what
  keeps an allowed host out of it: Draugr documents `host:port` entries, so a
  host called `type` reads as `- type:8080`, and while anything could follow
  the colon that entry and every entry below it vanished from the report. YAML
  needs a space or a line end after a mapping key, so a capability header
  always has one of the two and a `host:port` entry has neither. The line end
  is part of it because a capability can be written with its type on the
  following line.

## [0.15.0] — 2026-12-05

### Changed

- The Simple English review covered the whole repository: comments, user
  messages, and documentation in 176 files, across the commands, the shared
  library, the test suites, the shipped kits, and the guides. It changed prose
  and the matching test assertions. The commands kept their behavior. Unlike
  the earlier passes, this one also rewrote the release notes below, so the
  wording of a past entry may differ from the release it describes. The
  recorded facts, versions, and dates are unchanged.

### Fixed

- `dr-trust` and every trust lookup now read the file under the spelling on
  disk. A lookup hashed the path as the caller typed it, so on a filesystem
  that keeps two spellings of one name apart it opened a different file and
  reported a trusted configuration as untrusted. A path from
  `DRAUGR_REQUIRES` is the case that reaches this.
- Draugr now quotes the path when it suggests a `dr-trust` command after
  skipping an untrusted configuration file. A path with a space in it produced
  a line that did not work when pasted. The suggestion from `dr-name check`
  still prints the path unquoted.
- The generated gateway configuration no longer says that an extra `:ro` mount
  becomes a read-only Forge share. Since 0.14.1 a mount is a share only when
  `DRAUGR_FORGE_EXPORTS` names it, so the comment described the older
  behavior.

## [0.14.1] — 2026-12-03

### Fixed

- When a guest already allows a mound's public key under another comment,
  `dr-forge key add` names the existing comment and explains how to clear it.
  Duplicate entries could make revocation appear to work while the guest
  still accepted the key. Revocation now shows which entries remain.

### Added

- Gateway SMB exports start empty. Set `DRAUGR_FORGE_EXPORTS` in the
  gateway's trusted project configuration to choose which `:ro` mounts
  to share. `dr-up` checks the kernel's mount flags and requires the
  Samba password. Use `dr-up --recreate` to add a bind mount, or `dr-up`
  to change which existing mounts are exported. `dr-forge doctor`
  reports the mounts, Samba configuration, and a missing vault password file.

### Fixed

- `dr-up` asks Samba to close connections when a share is removed or
  its path changes. Generated shares turn off guest access. New gateway
  hooks stop Samba when the vault path or password file is missing.
- Draugr removes control characters from guest key comments before
  printing them. A duplicate-key error suggests a host command only
  when the comment names a valid managed mound.

## [0.14.0] — 2026-12-02

### Added

- `dr-forge key add` lets a mound reach its Forge VM over SSH. It
  authorizes a key from the running mound and sets up its `*.forge`
  alias. Run it again after rebuilding the mound to replace the old
  authorization. `dr-forge key list` shows key comments in the guest.
  `dr-forge key rm` revokes managed mound keys. Revoking the WSL key
  requires `--force` and the local public key.
- Enrollment checks the mound's SSH configuration before it grants
  access. The tunnel installer shares the authorization lock so it
  cannot bring back a revoked entry.

### Fixed

- When another VM's tunnel supervisor reserves the host forwards,
  `dr-forge` names the supervisor and prints `taskkill.exe /PID <pid> /F`.
  This command works from WSL without Windows path quoting. Stopping
  the SSH child alone lets the supervisor reconnect to the same VM.
  The message says whether the port is bound or the supervisor is
  between connections. `dr-forge down` leaves the supervisor running.
  The message lives in `lib/forge/forward.ps1` so tests can call it directly.

## [0.13.0] — 2026-12-01

### Fixed

The port-key security review found eight issues. Tests reproduced the original
failures and caught each one when the fix was removed.

- `dr-migrate` could record trust for a file that changed after it wrote
  the new settings. It now takes a snapshot, checks trust against that
  snapshot, and records the hash of the bytes it wrote.
- Draugr now scans a skipped configuration file as text for retired keys.
  This catches old keys even when Draugr did not run the file and cannot
  find the variables in its environment. The error names the skipped file.
- `dr-reach <machine> --only` keeps a record of ports that it failed to
  close. It can retry them on the next run.
- The WSL side reads the old `dr-hostport` port record when it has none
  of its own. It removes the old record after writing the new one. An
  upgrade can now keep track of the rules it already applied.
- `dr-reach` now names itself in its close command and in the comment
  in `host.env`. The docs tests reject retired commands on code lines in
  `bin/` and `lib/`. Comments can still refer to the old commands.
- The Forge probe limits the SSH banner's total read time and byte count.
  A partial line cannot count as a banner. The probe removes control
  characters from fields supplied by whatever answers on port 18022.
- `dr-send --merge` records the clone's `HEAD` after the fast-forward.
  Another send can advance `host/<branch>` without merging it, so that
  ref could record a commit the agent never took.
- `dr-layer` checks `layer.json` before reading or writing it. A
  symbolic link could redirect an administrator's write or alter the
  settings a layer inherits. The review did not establish which
  accounts can write a layer store on a real host.

### Changed

- **Breaking change.** `DRAUGR_PORTS` became `DRAUGR_WIN_PUBLISH`.
  `DRAUGR_HOST_PORTS` became `DRAUGR_WSL_REACH`. The new
  `DRAUGR_WIN_REACH` gives a mound access to services on Windows
  loopback. `dr-hostport` became `dr-reach`, which takes a machine
  as its first argument, such as `dr-reach win 18022` or
  `dr-reach wsl 11434`.

  When Draugr sees a retired key, it names the file and replacement.
  For `DRAUGR_HOST_PORTS`, it shows both reach keys and names the one
  that preserves the old behavior. Reporting commands still show the
  current settings. The `dr-hostport` stub and migration tools were
  planned to remain for one release.

  Update reach rules with the next `dr-up`. Existing published ports
  stay as sbx created them. The drift check skips keys that an older
  `.draugr/create.applied` did not record.

  Windows reach uses `localhost:<port>`. WSL reach uses the address
  that WSL has at its current boot, so `dr-up` refreshes its rules.
  Each side keeps its own record. Bind a WSL service to `0.0.0.0`
  for access from the mound. A bare port in `DRAUGR_MODEL_URL` can
  use either reach key. The mound's `~/.draugr/host.env` adds
  `DRAUGR_WSL_ADDR` and keeps `DRAUGR_HOST_ADDR` for one release.

- `dr-migrate` renames these keys in existing configuration files.
  Use `--scan` to list files and `--dry-run` to preview edits. The
  command looks in the machine configuration, the current or named
  repository, the trust record, and repository paths in memory export
  markers. The list covers the files it can find.

  It renames assignments and commented assignments and preserves
  values, comments, spacing, and line endings. A reference such as
  `DRAUGR_MODEL_URL="$DRAUGR_HOST_PORTS"` needs manual review. Draugr
  leaves the whole file in place in that case. It lists mentions in
  prose comments without changing them. Trust carries over only if
  the file was trusted beforehand. The command leaves commits to you.

- The networking docs name each machine. Inside a mound,
  `host.docker.internal` reaches Windows. `gateway.docker.internal`
  names the mound's proxy. Published ports are on Windows loopback
  and WSL cannot reach them through its own loopback.

  The docs now show `DRAUGR_WIN_REACH="18022"` for Forge SSH, both
  reach keys for bare model ports, and the
  `ADDRESS:WINDOWS:MOUND` form of `DRAUGR_WIN_PUBLISH`. They also
  explain why a Windows service bound to loopback can still be
  reached through a Windows reach rule.

  Tests require each machine-specific key to name the machine in
  its section without counting names inside the keys. They also
  check for copyable examples with retired keys or commands.
  The changelog keeps the names each release used.

### Added

- `dr-layer set <name> --ram N --cores N` resizes the RAM and CPU
  allocation of an existing layer. `dr-layer new` takes the same
  flags. Before this release, only provisioning could set them, and
  child layers inherited the values. The update writes both the VM
  block and `layer.json` so a later thaw keeps the chosen values.
  A frozen layer only has `layer.json`. These commands require the
  daemon to be down.

  Disk growth remains separate. Differencing disks depend on the
  size of their parent disks, and thaw reads the disk's real capacity.
  The sizing flags also leave `GpuMode`, `GpuName`, and `NetworkMode`
  as they were.

- `freeze`, `thaw`, `set`, and `new --parent` can look up a bare layer
  name in the configured root, fixed drives' `ForgeLayers` directories,
  and disks registered in `vms.cfg`. If a name matches on more than one
  drive, Draugr lists the matches. If it cannot list a store, it reports
  the uncertainty. Use `--root` to choose a store. `drop` still requires
  `--root` or a full path because it removes the layer directory.

- `dr-init` adds `appsandbox.log` to `.gitignore` so a Forge project can
  put a host log in the read-only source mount without tracking it. It
  adds the entry to existing projects when missing.

### Changed

- `dr-forge status` checks port 18022 for the guest's SSH version line.
  It can distinguish a guest reply, a silent far end, and a reply that
  does not look like SSH. The probe sends no credentials or commands.
  Connection setup and the banner read each have a two-second limit.
  `dr-forge doctor` can report a bound but silent port without `--deep`.

- The tunnel report explains when an absent scheduled task is normal.
  The task is optional. A supervisor can hold the forwards without it.
  The report shows when the forwards themselves are missing.

- The shipped Draugr skills explain which path reaches a Forge and why
  a relay port copied from a log can be stale. The handoff skill also
  explains that HTTP refusals have response bodies, while an unallowed
  raw TCP connection can time out. The shipped skills tests reject
  port numbers in AppSandbox's dynamic relay range.

- The Forge guide covers changes in AppSandbox 0.1.14, including
  screenshots, desktop input, SSH sessions, capability discovery,
  and disk growth for a stopped VM. VM names still work in API
  calls. The snapshot source matched older releases, so the layer
  workaround stays. The guide also records assumptions that need a
  live upgrade test, including how thaw handles `Id=` and
  `DiskResizeSupported=1` in VM entries.

- `dr-init` and repository creation use the same list of per-checkout
  ignore entries. This keeps `.draugr/create.applied` from blocking
  `dr-go` as an untracked file in a newly created repository.

### Fixed

- Draugr temporarily clears the read-only attribute on `vms.cfg`
  when writing it and restores the attribute afterward. This lets
  layer commands finish when AppSandbox leaves the file read-only.
- `dr-layer --gpu-mode` accepts 0 (None) or 1 (Default GPU). It
  rejects 2 before calling AppSandbox.
- `dr-layer --ram` and `--cores` report invalid numbers before passing
  them to PowerShell or AppSandbox.

## [0.12.0] — 2026-11-29

### Added

- `DRAUGR_AGENT_CONTINUE=true` resumes the last session. The agent module supplies
  `--continue` for Claude Code or `resume --last` for Codex. The Codex subcommand
  goes before `DRAUGR_AGENT_ARGS`. Draugr adds these arguments once.

  If Draugr does not know how to resume this agent, `dr-doctor` reports that the key
  has no effect. Set `DRAUGR_AGENT_ARGS_<AGENT>` to supply the agent's own arguments.
  `DRAUGR_AGENT_CONTINUE` accepts a Boolean, so `DRAUGR_AGENT_CONTINUE="--continue"`
  makes Draugr stop. Both `dr-go --bare` and `dr-go -- …` override the key.
  If the mound has no session to resume, Draugr drops the resume argument for that run.

- `dr-doctor` reports when a stopped mound last failed to start. After a hard reset,
  the sandboxd startup recovery can open the block images of a sandbox with a runtime
  record. A later start can then fail with `500 Internal Server Error: failed to
  start runtime`. `sbx ls` can still report the mound as stopped. Run `sbx daemon stop`
  to release the images. The next sbx command starts a new daemon.

  The `mound last start` line reads the last start from the sandboxd log. A log entry
  gives the sandbox name, status, and cause. A later successful start of the mound or a
  later daemon start clears the warning. `dr-doctor` reads the log without starting the mound.

### Fixed

- Codex copies now reach the Windows clipboard through OSC 52. By default, sbx accepts
  copies through its Wayland bridge but leaves the Windows clipboard unchanged because
  `clipboard.textCopy` is off. Draugr starts Codex with `WAYLAND_DISPLAY=none`.
  Codex then uses OSC 52, which asks Windows Terminal to copy the text.
  Codex reports the copy as unconfirmed because the terminal sends no reply.

  The test used sbx 0.53.0 with Codex 0.171.0. The `dr_agent_session_env` function supplies
  the default to the shell startup file. The settings from `DRAUGR_MODEL` and
  `DRAUGR_ENV` follow it. On a host where `clipboard.textCopy` is on, set
  `DRAUGR_ENV="WAYLAND_DISPLAY=wayland-0"` to use the bridge. `dr-go` reports the override.
  `DRAUGR_ATTACH=sbx` now uses the startup file for Codex so it receives the setting.
  [Clipboard troubleshooting](docs/TROUBLESHOOTING.md#codex-says-it-copied-but-nothing-arrives-in-the-windows-clipboard)

- `dr-merge` now passes `--no-edit` by default. When Git writes a merge commit,
  it uses the proposed message without opening an editor. Run `dr-merge --edit`
  to edit the message.

- `dr-status` and `dr-sync` report a merge into the mound after `dr-send --merge`.
  Previously they continued to ask for a merge because `dr-send --merge` updates
  `host/<branch>` inside the mound. It leaves the host branch and its tracking refs in place.

  `dr-send --merge` records the merge in `refs/draugr/merged/<branch>`.
  The send state gains the value `merged`. `dr-status` prints
  `delivered and merged into the mound. dr-sync refreshes this view.`
  `dr-sync` updates the host view when run.

  The host ref `<remote>/<branch>` keeps the commits fetched from the agent reachable.
  `dr-send --merge` leaves that ref in place and leaves the next fetch to the operator.
  Draugr compares the recorded commit with the delivered commit. A later delivery
  calls for a new merge if it changes that commit.

### Security

- `dr-doctor` advises a daemon restart only if the log shows that the daemon holds
  the mound's disk images open. `sbx daemon stop` stops all running mounds on the
  machine. `dr-doctor` and `dr-up` use `dr_sbx_disk_held` to identify this error.
  For other failures, `dr-doctor` points to `dr-up` for the full error and advice.

- `dr-doctor` and `dr-up` filter recorded sandboxd errors through `dr_text_printable`.
  The filter stops control characters from moving the terminal cursor or adding
  lines that look like Draugr output. `dr_sbx_last_start_failed` reports one line,
  so it also replaces embedded newlines with `?`. The disk error signature uses ASCII.

- The merge receipt records the commit that the mound reports on `host/<branch>`
  after the merge. Previously the receipt used the host branch after the fetch.
  If that branch moved in the meantime, `dr-status` could report a commit that
  never reached the mound. If the mound gives no answer, Draugr records no receipt.
  If the two refs differ, `dr_send_state` reports `unmerged` and asks for another `dr-send`.

- The safety guide describes clipboard writes from a mound. A process attached to
  your terminal can use OSC 52 to put text in the clipboard. The terminal controls
  whether it accepts the sequence. The sbx Wayland bridge setting applies to the
  bridge. The review did not measure clipboard reads.
  [Safety model](docs/SECURITY.md)

## [0.11.0] — 2026-11-28

### Added

- `dr-archive` moves a project between hosts in one `.tar.gz` file.
  A Git clone carries committed work. The archive also carries local project data,
  named kits, and agent context. Agent context needs a new path on the target
  because the source store names it after the Windows path of the repository.

  `dr-archive export` writes relative paths. It includes a Git bundle with every
  branch, tag, and `refs/draugr/**` ref. It also includes `DRAUGR_DATA` files,
  context for every agent found under the repository key, and named kits.
  `info` reads `MANIFEST` without extracting files. `verify` checks the hashes in
  a staging directory. `import --into <dir>` clones the bundle and places the
  remaining files under the paths for the target.

  Export and import use files on the host. Use `dr-mem`, `dr-data`, and `dr-send`
  to transfer work between the host and a mound. The archive excludes the trust
  record, saved sign-in credentials, and the bindings table. The `MANIFEST` lists the source
  bindings for review. The target host supplies its own values.

  Import accepts regular files and directories with relative paths. It extracts
  to a temporary directory with `--no-same-owner --no-same-permissions`.
  It runs `dr_incoming_validate_tree` and compares the files with the hash list.
  Every staged file must appear in the list and every listed file must exist.
  `sha256sum -c` only checks files that the list names.

  Export stops if it finds unexported agent context, unfetched commits, or data
  names that match credential patterns. Run `dr-mem export` or `dr-sync` to
  collect missing work. The export limit defaults to `2G`. Use `--no-data` to
  omit data or `--max-size` to set a different limit.
  [Archive configuration](docs/CONFIG.md#draugr_archive_max)

  Export reads each source in place and leaves large data files outside staging.
  It writes a fixed owner and a stable member order. `dr-doctor` reports the
  version of `tar` because `--sort=name` needs GNU tar 1.28 or later.

  After import, review the project configuration and run `dr-trust`.
  Then run `dr-name check`. Until Draugr reads that configuration, it cannot
  see the names that the project uses.

- `dr-name` lets a project use names for values that each host supplies.
  A literal port such as `DRAUGR_HOST_PORTS="5432"` opens the service on that
  port on the current host. A shared file can use `DRAUGR_HOST_PORTS="@db"`
  and `DRAUGR_MOUNTS="@plugins:ro"` instead. Set the values in
  `~/.config/draugr/names`.

  ```
  port  db        5432
  path  plugins   /mnt/c/Code/agent-plugins
  ```

  Use `dr-name list`, `get`, `set`, `unset`, and `check` to manage the table.
  Draugr checks a value before it records the binding. `check` returns `0`
  when all references resolve, `1` for a known problem, and `2` outside a
  repository. `dr-config` shows the name, its value, and the source line.
  `dr-doctor` reports the bindings that the project needs on this host.

  These keys accept names at the start of an item: `DRAUGR_HOST_PORTS`,
  `DRAUGR_PORTS`, `DRAUGR_MODEL_URL`, `DRAUGR_MOUNTS`, `DRAUGR_REQUIRES`,
  `DRAUGR_KIT_STORE`, `DRAUGR_MEM_STORE`, and `DRAUGR_PLUGIN_STORE`.
  `@web:5173` supplies the host port and `@plugins:ro` supplies the path.
  `DRAUGR_KIT` reserves `@` for OCI digests. `DRAUGR_ENV` sends its values to the agent.

  If a name has no binding, Draugr keeps the reference and stops commands that
  would act on it. `dr-config`, `dr-trust`, and `dr-name` still work.
  Literal values work as before. Use `@db` because Bash expands `${db}` while
  it reads `.draugr.conf`. A binding can store a path with spaces. Draugr
  refuses that path in `DRAUGR_MOUNTS` or `DRAUGR_REQUIRES` because those keys split at spaces.

- The schema-3 example at `share/cpp-kit.example/` installs GCC, Clang,
  LLD, Make, CMake, Ninja, and pkg-config from the apt repositories in the
  base image. Copy the example to `.draugr/kits/cpp`. Add its path to
  `DRAUGR_KIT`. Run `dr-kit validate`, then `dr-up` for a new mound or
  `dr-kit apply` for an existing one. The kit grants network access only
  during installation. [Kit configuration](docs/CONFIG.md#draugr_kit)

  The kit includes `libclang-rt-dev` so Clang can link AddressSanitizer,
  UndefinedBehaviorSanitizer, and ThreadSanitizer builds on Debian.
  GCC includes its own runtimes. The example guide covers CMake, CTest,
  and the requirements for UE 5.8 on Debian 13. It also describes the
  checks that need a Windows host or a Forge VM.

### Fixed

- `dr-status` reports missing uncommitted changes only for a mound with a
  clone. Previously the `tree` row said "The clone does not have them." even
  when the mound used the working tree directly or no mound existed.
  With no mound, the row now says "A new clone starts from committed work only."

### Security

A review of `dr-name` and `dr-archive` found twelve issues, including two high
severity issues. This release fixes all twelve.

- Import could follow a link outside the target directory (high). The link
  could already be present or could appear in the files that Git checks out
  from the bundle. Import now checks each part of the target path and refuses
  links. It requires `--force` to replace an existing file with different
  contents. It reports names that indicate executable files. `dr-data pull`
  uses rsync, which replaces a destination directory link with a directory.

- Import could replace a kit shared by every project on the host (high).
  A kit can set network policy and run install or startup commands. Import
  now writes kits to `.draugr/imported/kits/` in the target project and lists
  them in the receipt. `dr_kit_resolve` finds kits in the project before the
  shared store.

- Imported context could look like a local export. `dr-mem import` previously
  accepted a `.draugr-export` marker that named the current repository and
  skipped the confirmation. Archive import now replaces that marker with one
  that identifies an archive. `dr-mem import --if-empty` restores only context
  that this host exported. `dr-up` uses that path for automatic import.

- An archive could make its hash check open a file on the host.
  Draugr now parses `SHA256SUMS` before using it. Each record requires 64
  lowercase hexadecimal digits, two spaces, and a distinct relative name.
  The list must match the staged files exactly. Import also reads
  `MANIFEST` from the checked staging tree. That file supplies the ref namespace.

- Export could include host credentials or Git metadata in the data files.
  Export now excludes Git and Draugr metadata and reports the skipped paths.
  It scans the data, context, kits, and plugin library for names that match
  credential patterns. A Git bundle can still contain secrets from earlier
  commits. [Archive safety](docs/SECURITY.md#archives-from-another-machine)

- Import used to check size limits after extraction. It now applies
  `DRAUGR_INCOMING_MAX_SIZE` and `DRAUGR_INCOMING_MAX_FILES` to archive member
  headers before extraction. It still checks the extracted files with
  `dr_incoming_within_limits`. Draugr reads the listings without storing
  them in a shell variable. Export now counts named kits in its size estimate.

- Archive output now uses mode `600` from the first write. Export creates a
  temporary file in the destination directory and renames it after completion.
  A link at the destination blocks export, including with `--force`.

- `dr-archive info` replaces control characters in archive text with question
  marks. Bytes above `0x7f` stay intact so names in other languages stay
  readable. Draugr quotes paths in suggested commands and rejects a project
  name that has more than one path component.

- `dr-name set` could write a second binding when a value contained a newline.
  The reader and writer now use the same check to reject control characters in
  values. This protects projects that already refer to the second name.

- Draugr now creates a unique temporary file before it updates the bindings or
  trust table. It sets the mode before writing and renames the completed file.
  `dr-name set` holds a lock from the read through the replacement so that two
  updates cannot overwrite each other. `dr-doctor` reports the protection of
  both tables.

- `dr-name check` now returns `2` if it skips a configuration file and cannot
  give a complete answer. A definite problem still returns `1`.

- When a host port binding changes, `dr-up` now passes the complete list to
  `dr-hostport --only`. Draugr closes ports that it previously opened from
  this project's configuration and that the list no longer includes.
  An empty list closes all such ports. Draugr records them per mound under
  `$DR_RUN_DIR`. It reports manually opened ports. A close-only invocation
  can proceed when a missing binding blocks other commands.

## [0.10.0] — 2026-11-26

### Added

- `dr-doctor` reports which network can reach a service bound to
  `0.0.0.0` in WSL. The Ollama proxy uses that address so a mound can
  connect from outside the distribution. Tests on WSL 2.6.1 found NAT
  with no `.wslconfig` or `portproxy` rule. In that setup, the binding
  stayed on the host.

  With `networkingMode=mirrored`, WSL shares the host interfaces and
  the same binding can reach the LAN. A `netsh interface portproxy` rule
  can also forward a LAN port. The `WSL networking` section reports
  the network mode and the forwarding rules.

  The report gives three answers: this machine only, also on the LAN, or
  not established. It reports `consomme` and a `networkingMode` outside
  `[wsl2]` as not established. WSL can fall back to `consomme` when NAT
  fails. WSL 2.0.0 used `[experimental]` for the network mode. Microsoft's
  documentation says WSL falls back to NAT for an unrecognized mode.

  If `DRAUGR_HOST_PORTS` and `DRAUGR_MODEL` are both empty, the report
  gives a note for mirrored networking. Neither feature exposes a port
  in that configuration. [Contributor guide](docs/HACKING.md)

- `DRAUGR_INCOMING_MAX_FILES` and `DRAUGR_INCOMING_MAX_SIZE` limit
  what a data pull, memory export, or Codex plugin build can publish on
  the host. The defaults are `100000` files and `8G`. Set either value
  to empty or `0` to turn off that check. The size accepts `K`, `M`,
  `G`, and `T`. A number without a suffix counts bytes.

  Draugr checks the limits after the files arrive in staging and before
  it copies them into the repository, memory store, or plugin library.

- The `draugr` skill explains what to do when a mound needs access to a
  service. Keep service tokens on the host. sbx manages them and its proxy
  authenticates the requests. Keep tokens out of the mound, its files,
  and `DRAUGR_ENV`. If a secret is necessary, scope it to a single mound
  with `--sandbox`.

  When the agent needs to read a private repository, clone it on the host
  and mount it with `DRAUGR_MOUNTS=<path>:ro`. A token from `gh auth token`
  can grant broad access under the operator's account. Review the license
  before the agent reads restricted source. The model provider can receive
  the source that the agent reads.

  Run `sbx secret` on the host. `dr-doctor` reports the agent credential
  it needs to start the mound. Host access to the agent's work still follows
  the normal fetch and review workflow. [Troubleshooting](docs/TROUBLESHOOTING.md)
  [Safety model](docs/SECURITY.md#the-credential-a-mound-never-needs)

### Changed

- Draugr now derives lowercase mound names and drops `+`. The directory
  `C:\Code\MyApp` now gives `draugr-myapp`. sbx uses the mound name in
  the `sandboxes-swap/<sandbox>` image name when it adds a kit in place.
  An image name cannot contain uppercase letters or `+`. sbx keeps
  the name that it assigned at creation.

  `dr-ls` recognizes both the old name and the new one. If the old mound
  exists, `dr-up` stops before it creates a second one. To keep the old
  mound, set `DRAUGR_SANDBOX=draugr-MyApp` in `.draugr.conf`. To switch,
  run `dr-rm` on the old mound and `dr-up` under the new name.
  `dr-init` keeps the original project spelling in descriptive kit
  fields. The kit `name:` uses the derived value.

  When `dr-rm <name>` names the current project's mound, it checks for
  unfetched commits and unexported memory under either spelling.
  For an unrelated mound name, the command has no project repository
  for those checks.

- `dr-forge init` now checks the Defender state requested by
  `DRAUGR_FORGE_NOSCAN`. It reports which declared paths are excluded.
  A value of `*` declares that the operator turned off real-time protection
  in the guest. The command reports a difference and leaves the settings
  in place. [Configuration reference](docs/CONFIG.md#draugr_forge_noscan)

  In a test, Defender quarantined an agent transcript that quoted a command
  to turn off protection. The quarantine occurred even though the agent
  only read the command as text. `tests/repo.bats` checks scripts, comments,
  and documentation for that command text.

  Use Windows Security in the guest to change the settings. In the test,
  Windows 11 Tamper Protection blocked the scripted change and returned no
  error. A nonadministrator shell can also return a message in place of
  the exclusion list. Draugr reports that failure to read the list.

- Both CI jobs pin `actions/checkout` to the commit for `v4.4.0`.
  The trailing comment records the version. A tag such as `v4` can move
  to another commit. The installer downloads still needed a separate
  review in a disposable Windows VM at this release.

### Fixed

- The Forge automation installer now uses fixed versions and expected hashes for uv and AutoHotkey.
  Set them with `-UvVersion`/`-UvSha256` and `-AhkVersion`/`-AhkSha256`.
  `Get-PinnedFile` checks the downloaded file, deletes it if the hash differs, and stops the install.
  [install-msys2.ps1](lib/forge/guest/install-msys2.ps1) and
  [install-vscode.ps1](lib/forge/guest/install-vscode.ps1) already use this pattern.
  uv comes from its release archive on `github.com`, which the base kit already allows.
  The expected hashes match the vendor's published `.sha256` files.

  The old installer used `Invoke-Expression` on a script from `https://astral.sh/uv/install.ps1`.
  It selected the AutoHotkey archive through `version.txt`. A later build could get different
  programs even though Forge treats a sealed base layer as reusable.

  [tests/repo.bats](tests/repo.bats) rejects `Invoke-Expression` calls in PowerShell source.
  It also checks that each guest installer compares the hash of each download with its expected
  hash and stops on a mismatch. The automation installer must specify both version and
  64-character hash for each tool. The tests caught six deliberate changes that broke these rules.

  A temporary child of `layer-0` downloaded and checked both archives. The uv download was
  15,641,577 bytes (14.9 MB). `uv 0.13.10` ran and the installer reported `automation ok`.

  To repeat the download test, run the install without `-VerifyOnly`. A child of `layer-0`
  already contains both tools, so remove the existing tools from the test child first.
  The `windows-mcp-server` task starts at logon and keeps `%APPDATA%\uv\tools\windows-mcp` open.
  Stop it before removing that directory. Otherwise `uv tool install` can fail with `Access is denied`
  even after you remove `%USERPROFILE%\.local\bin` from the test child.

- `dr-go` now retries an automatic memory export after it stops a mound, if the first export
  reports that the agent still writes its context. With `DRAUGR_STOP_ON_EXIT` and
  `DRAUGR_MEM_SYNC=auto`, it stops the mound again after the second export.
  `dr-mem export` uses status `3` for this case. If the agent still runs and automatic stop is off,
  Codex users now see the command `dr-stop && dr-mem export`.

  In the reported case, Codex kept running after the window closed ("Any running work continues").
  Its last commit was 40 minutes old. The first export stopped with "Leave the agent, then run:
  `dr-mem export`". The next step stopped Codex, but the context stayed in the mound, where
  `dr-rm` would delete it. After a stop, the database and its write-ahead log form a consistent
  pair for export. Two exports on the real mound completed and `dr-mem diff` matched both copies.

  A later manual export reported "could not locate the context of the agent". sbx lost the
  junction, a Windows directory link, from `C:\Temp\sboxd-<hash>` to its state directory.
  The daemon failed to start mounds with a 500 error. `dr_agent_mem_init` now returns `1`
  for an unsupported layout and `2` when the probe cannot get an answer. On `2`, `dr-mem`
  asks sbx once more and quotes its response. The configuration probe now expects a word from
  the probe itself, so an sbx failure cannot look like the default layout.
  See "sbx cannot find its own files" in [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

  `dr-doctor` reports the junction on its `sbx state alias` line. `dr_sbx_state_alias` reads
  the last path from `daemon.log`. WSL exposes the junction as a symlink.
  A link to the current state passes. An absent path also passes if the daemon is stopped.
  A plain directory, a link elsewhere, or a missing path while the daemon runs is a failure.
  If the log gives no path, the check reports that it could not find one.
  A bad alias gets its own instructions before the daemon check.
  Tests on temporary junctions showed that WSL `rm` removed a junction without
  removing its target. `rm -r` preserved the target of a junction inside a test directory.
  On the real machine the line read `C:\Temp\sboxd-933c2433, a junction to its state`.

  The tests caught ten deliberate changes to the alias checks. They caught twelve changes to
  the export retry and its mock. `DR_MOCK_AGENT_UNTIL_STOP` makes the pgrep mock report that
  the agent runs until the first `stop`.

- `dr-mem` now reports why it stopped an export or import with the detail the probe returned.
  The agent probes use `0` if it is safe, `1` for a known problem, and `2` for an unknown result.
  `dr_agent_mem_pack` now uses those same statuses. Both agent modules preserve the status
  with `|| return $?`. A `1` tells the reader to use the cause printed above.
  A `2` reports that the probe could not tell and points the reader to the mound.
  Both statuses still stop the operation.

  Before this change, the export could print "Is the mound running? `dr-status`" just below
  the agent's report that it was running. If the import probe could not get an answer,
  it reported "the context of the agent is in use". Tests caught nine changes that broke
  the new reports.

  See "Pattern: a reporter with three answers" in [HACKING.md](docs/HACKING.md).
  `bin/dr-status` shows how to use the results. `bin/dr-rm` and `bin/dr-up`
  also report unexpected statuses. `DR_MOCK_AGENT_RUNNING` and `DR_MOCK_PGREP_BROKEN`
  let tests select either error. `lib/agents/default.sh` uses fixed results because the default
  agent module provides no memory operations.

- `dr-data pull`, `dr-mem export`, and the Codex plugin build now apply shared limits to received
  content. The security review calls this *hardening 1*. Each command uses its own transfer.
  Each stages files outside the repository in a directory that the host owns.
  Draugr checks for unsafe names and special entries such as links, devices, sockets, and FIFOs.
  The memory and plugin paths also check that the destination stays inside their stores.
  They rename an accepted directory into place. A symlink in the memory destination now stops the
  copy and the error names the link.

  The limits apply after the transfer to staging. A refused transfer can still use temporary
  disk space until the command exits and removes it. See [SECURITY.md](docs/SECURITY.md) for
  the sequence and [HACKING.md](docs/HACKING.md) for how to use it in another command.

  A data pull merges individual files into the working tree. It checks each part of each path
  and lists every entry it rejects before it writes files. In measurements with rsync 3.2.7,
  the default behavior replaced destination links with the staged files or directories and
  left the link targets intact. `tests/data.bats` guards against `--keep-dirlinks`.

  The shared function `dr_incoming_validate_tree` replaces `dr_mem_validate_tree`.
  The new name applies to both memory and plugins.

The next ten fixes come from a security review of 0.9.0. In each case,
a failed check could look like a result that allowed the command to continue.

- `dr-scan` now reads `DRAUGR_SCAN_PATTERNS` with `read -ra`.
  This keeps the patterns intact before the scan applies them to file names.
  An older scan could expand a pattern against files in the current directory
  before using it. It could also treat a failed Git listing as an empty list.
  A failed listing now stops the scan. The listing separates names with NUL
  so that newlines in file names cannot split an entry.

- `dr-hostport --close` now counts only rules that sbx removed.
  It reports failed removals and returns a failure status. Before this change
  it could report `closed host port 8080 … (1 rule(s))` after a removal failed.
  A refresh also stops if it cannot remove an old rule. If the rule list
  fails, Draugr reports the failure.

- `dr_sandbox_exists` and `dr-rm` now make sure that the check of the
  sandbox daemon succeeded before using its answer. A failed
  `dr_sandbox_state` call inside `$(...)` could leave empty output.
  The old comparison treated it as a sandbox that exists. Bash can also
  suppress `set -e` when a function runs in an `&&` or `||` list.
  Both callers now test the status directly.

- `dr_dep_prune` and `dr_dep_claims` now return `2` and leave claims in
  place when `sbx ls` fails. A claim records which mound uses a resource.
  The old result looked like an empty list, so pruning could remove active
  claims after the grace period. The warden could then stop a resource
  that still had users.

  `dr_dep_claim_valid` requires the caller to supply a list of running
  mounds. If the list is unavailable, the warden keeps the resource
  running and reports any failed stop. The exclusive claim check stops
  when it cannot rule out another holder. It now preserves the claim
  command's status, which a pipe to `head` previously hid.

  The Forge checks for other users of a shared VM also preserve that
  status before stop, removal, and rollback. `dr-doctor` and
  `dr-dep status` report `unknown` if they cannot read the claims.

- `dr-rm` and `dr-up --recreate` now stop if they cannot tell whether the
  mound holds unfetched commits, unexported memory, or temporary host rules.
  Use `--force` if you decide to destroy the mound without those answers.
  `--yes` answers the confirmation prompt only. The commands treat an
  unexpected status as an unknown result.

  `dr_policy_adhoc` now keeps the status from sbx when it reads the
  temporary rules. A pipeline could return the status of `sort` after sbx
  failed. A process substitution could then give the caller the status
  of `mapfile`. Both made a missing result look like an empty list.
  `dr-kit adopt` could report `nothing to adopt. The kit already declares
  all hosts that you opened.` before a recreate erased those rules.

- `lib/forge/vmstate.ps1` now reports four VM states: running, stopped,
  absent, and unknown. A failed request used to look like a stopped VM.
  That could produce `clean shutdown complete` or let a command freeze
  the disk before it knew the guest was idle. A failed check after a delete
  could also produce `phase=gone` and clear the pinned SSH host key too soon.

  Forge waits now report the state they last measured. If a VM lookup
  returns 404, Forge checks the VM list before it reports that the guest
  is absent. The API can also return 404 for an unknown route. A failed
  `GET /vms` now stops daemon operations that need the inventory.

- `lib/forge/guestexec.ps1` now checks a guest script copy before it runs
  that script. `init.ps1`, `provision.ps1`, and `vm.ps1` use a separate
  `C:\Windows\Temp\draugr-<id>\` directory for each run. They remove it
  after the run. Before this change, `dr-forge init` could run an earlier
  copy from `C:\Windows\Temp\<name>` if `scp` failed.

  The wrapper uses the guest's `cmd.exe` and
  `if exist … else (exit /b 127)`. In tests,
  `powershell -File <missing>` could report the missing file and exit 0.
  The transfer also checks each copy of the tunnel public key, the WSL
  public key, and the Defender declaration. If a copy fails, its phase
  stops before it can read stale input.

- `dr-forge init` now returns `13` if a required security phase fails.
  It used to print `FAILED (<rc>)` for the phase and still exit 0.
  Optional disk tuning and phases skipped because their input is absent
  leave the overall result alone.

  `lib/forge/sshauth.ps1` checks that the server offers `publickey`
  and no other authentication method. A server that still offered
  `keyboard-interactive` could pass the old check. An empty list cannot
  confirm that the server requires a public key.

- The automation port check now requires an HTTP 401 without the token.
  It then checks that the server accepts a request with the token.
  Before this change, a timeout or other failed request could report
  `(expected 401)` and the run could still end with `automation ready`.

- `install-base-tools.ps1` now checks tool presence with `command -v`.
  It shows the version separately and reports a tool that prints no
  version. The old check could accept `bash: line 1: git: command not found`
  as a version line. The final `head` in the pipeline also hid the
  tool's exit status.

  `install-base-tools.ps1` and `install-msys2.ps1` now stop when a
  package install fails or times out. Earlier versions looked for
  `error` in the output and could print `done` after status `124`.
  The first `pacman -Syu` pass can stop after updating pacman itself.
  The second pass determines the result of that update.

- `dr-kit apply` can now add a kit to a mound built from a v3 kit.
  A v3 kit has no `name:` field. The recorded format
  `kit<TAB><ref><TAB><name><TAB><hash>` has two adjacent tabs when that field
  is empty. Bash treats consecutive tabs as one separator with
  `IFS=$'\t' read -r ref name hash`, so the reader put the hash in the name
  field. It then reported `changed after <mound> was built` and suggested
  `dr-up --recreate`. That command removes the clone and the agent's home.

  The new reader, `dr_kit_stamp_split`, uses parameter expansion to read
  the first three fields after the record type. It keeps empty fields
  and rejects a line with too few fields. The record format stays the same.
  The fix also covers remote references, which have no name field.
  Earlier tests all used kits with a `name:` field.

- If adding a kit requires an image name that sbx cannot use,
  `dr-kit apply` now stops before it changes the mound.
  `sbx kit add` commits the container to `sandboxes-swap/<sandbox>`.
  Image names must be lowercase and cannot include `+`. Some existing
  mounds have a capital letter or a `+` in the name.
  With sbx 0.53.0, the attempt on `draugr-Draugr` interrupted the agent
  before sbx returned this error:

  `500 Internal Server Error: swap-image: commit original container: invalid reference format:
  repository name (sandboxes-swap/draugr-Draugr) must be lowercase`

  The check runs after `apply` decides whether there is anything to add.
  A mound that needs no kit changes still gets `nothing to apply`.
  The error hint now covers both an unsuitable name and a sandbox built
  before kit support. `dr-up --recreate` can apply the kit under the
  existing name, but a future in-place apply can hit the same limit.
  Use a compatible lowercase `DRAUGR_SANDBOX` for in-place kit updates.
  sbx cannot rename a mound. If a kit changes on a mound with an
  unsuitable name, `dr-up` now points to `dr-up --recreate`.

The next entries cover cases where a path from the mound could change
where the host copied, published, or deleted files.

- `dr-data pull` now rejects incoming names that Windows interprets as
  protected paths. The old transfer excluded `.git` and `.draugr`.
  Linux treats `.GIT` and `.git` as different directories, but Windows
  can resolve them to the same directory. With rsync 3.2.7 and the old
  exclusions in place, `.GIT/hooks-marker` arrived as `.git/hooks-marker`.
  `GIT~1/config` also overwrote `.git/config` in the test. `GIT~1` was the
  short name for `.git`, as shown by `dir /x`. Git reads settings such
  as `core.sshCommand`, `core.fsmonitor`, and aliases from that file.

  The host now inspects each part of the path. It rejects `.git` and
  `.draugr` in any case, their `~1` aliases, a final dot or space, a
  backslash, and a colon. For example, Windows can read `report.` as
  `report`. The host still accepts `.gitignore`, `my.git/`, and ordinary
  data names. The rsync exclusions also cover case variants.
  `dr_data_exec_shaped` now checks a lowercase copy of each name, so
  files such as `payload.PS1` and `SETUP.CMD` trigger the runnable-file
  prompt on Windows.

- `dr-data` now transfers only regular files and directories.
  In rsync, `-a` includes `-l` and `-D`, so links, devices, and sockets
  could cross as those entry types. A symbolic link points to another path.
  An incoming link at `.draugr/tmp` could send a later host write outside
  the checkout. The flags `--no-links --no-devices --no-specials` apply
  in both directions. rsync can exit `0` when it skips an entry, so the
  preview reads the skip from its output.

- `dr-data status`, `diff`, and `pull` now report when the shared
  preview fails. The old pipeline,
  `rsync … 2>/dev/null | grep -v '/$' || true`, discarded the failure.
  An unreachable mound, an SSH refusal, or missing rsync in the mound
  could then look like an empty preview. The pull could proceed without
  a review of the transfer. Draugr now keeps the preview status and
  requires a marker on each file name. If the preview contains an
  unmarked line, the pull stops.

- `dr-data diff` and `dr-mem export` now stage files outside the checkout.
  They used to replace `.draugr/tmp/<pid>` on every run. A mound with a
  writable bind mount could replace a path with a link and redirect the
  deletion and copy. Draugr now creates a new, randomly named host
  directory at `%LOCALAPPDATA%\Draugr\stage\stage.XXXXXXXX`. It refuses
  links anywhere on that path and needs no deletion to make room.
  `DRAUGR_STAGE_ROOT` selects a different root. `dr-init` still ignores
  `.draugr/tmp` so old copies in that directory do not block `dr-go`.

- `dr-plugin clean` now checks plugin IDs when it publishes and uses them.
  Plugin builds write the keys in `installed_plugins.json` in a sandbox.
  The cleanup used to turn `<plugin>@<marketplace>` directly into
  `$SEED/cache/<marketplace>/<plugin>`. An ID such as `x@../../..` could
  send the cleanup outside the store. Every deletion target must now
  resolve to a directory below the cache. This also catches a link
  that points outside the cache. If a plugin records no version, Draugr
  warns and keeps its directories.

- Draugr now assembles the Codex plugin library in a host-owned directory
  that the build mound cannot write. Earlier builds wrote `library.json`,
  `library.json.next`, and the marketplace catalogs in the build mound's
  workspace. A link at `library.json.next` could redirect the host's
  `jq` output. Draugr now stops the build mound, checks the entire
  staging tree, and publishes it with a rename. If it copies an older
  library with `cp -a`, it checks that copy before the first write because
  the copy keeps links intact.

- `dr-layer drop` now deletes only a layer directory inside the store.
  Before, `-Name` could contain a path. A value such as `..\..\something`
  could select a directory outside the store, and `.` selected the
  store itself. Each command that takes a name now accepts one path
  component. The directory must resolve below the root, without a
  junction or symbolic link on the way, and contain `disk.vhdx` and
  `layer.json`.

  During `adopt`, the listing uses `-Force` to see hidden disks.
  If listing fails, the script cannot treat the old VM directory
  as empty. It also refuses to delete a directory that is the layer
  root or contains it.

The review also found commands that used configuration or another
indirect result to make a security decision.

- `dr-go` now asks sandboxd about the existing mound before attaching.
  `DRAUGR_CLONE` sets the mode for the next build. If a mound was built
  with `DRAUGR_CLONE=false`, it keeps the writable working tree after
  you change the setting to `true`. In a test with a pseudo-terminal,
  `dr-go` attached to that mound without asking.

  A writable bind mount also lets the agent change `.draugr.conf`.
  Editing it makes the trust hash differ. Draugr then skips the
  file and can use the built-in clone setting. The agent can also
  change `.draugr/create.applied`. Neither file can establish the mode
  of the running mound.

  In sbx 0.53, `sbx inspect <name> --json` returned `host_mounts` entries
  with `{container_target, host_path, read_only}`. A clone mound carries
  the repository read-only at `/run/sandbox/source`. The help for
  `sbx create` describes `--clone` as "instead of bind-mounting the workspace".
  `dr-go` prompts if the repository is writable or the mode is unknown.
  It reports either type of mismatch with the configuration.
  `dr-status` reports the existing mound's mode.

- `dr-up` now stops if any configured kit is missing. It used to warn
  and create the mound without the kit. A kit can hold a project's deny
  rules, and machine-wide allow rules still apply if the kit is missing.
  A script could receive a success status for a mound with more access
  than the project specified.

  The refusal lists all missing configured kits before any
  `--recreate` removal. The default kit location remains optional.
  `dr-rm` can still remove a mound without loading its kits.

- `create-add-all` now excludes credentials even when a `.gitignore`
  already exists. In a test, a `.gitignore` with only `*.log` kept the
  command from writing its credential rules. The following `git add -A`
  included `private.key`. Once tracked, the file no longer appears in
  the results from `dr-scan`, which reports untracked files.

  Draugr appends a marked block to `.gitignore` and keeps the existing
  lines in order. Patterns in the block can override an earlier
  negation. Before committing, Draugr checks the staged paths with
  the same function that `dr-scan` uses. It reports and unstages each
  match, then adds a rule for it to the block. The commit proceeds
  without the file. The file stays untracked on disk.

- `dr-layer adopt` now removes the old VM directory only if its contents
  are limited to AppSandbox files in the allowlist. That list includes
  `snapshots`, `vm.vmgs`, `vm.vmrs`, and `vm_state.json`.
  The old command could also remove a note or build output beside the
  disk. The new command reports other entries and keeps the directory.
  The disk check includes `.avhdx` checkpoints because `-Filter *.vhdx`
  misses them.

- `dr-up` now holds a lock when it claims an exclusive dependency.
  Two processes could previously read an empty claim directory before
  either wrote a claim. Both could proceed with `DRAUGR_EXCLUSIVE=true`.

  Cleanup, the owner check, and the claim write now run under one
  resource lock. `mkdir` lets only one process create the lock
  directory. The next claimant sees the first claim and gets a refusal.
  A shared claim uses the same lock because it also affects exclusive
  claims. Both checks use one list from sbx, obtained before the lock.
  A later claimant can clear a lock left by a dead process after the
  age limit. If it cannot read the age, it leaves the lock in place.

- `dr-data pull` now reviews the files in the staged copy. The old
  `rsync --dry-run` and transfer were separate requests. A mound could
  change the files after the preview. For example, a Windows drive
  can resolve `.git.` to `.git`, which is outside the protection of an
  exact exclude pattern.

  The transfer now runs once into a temporary directory outside the
  checkout. Draugr reads the staged names with `find -print0` and
  inspects the entry types on disk. If any entry fails the rules, the
  pull stops and removes the temporary directory without publishing it.

  In tests with rsync 3.2.7, `%n` printed a newline as `\#012`. It
  escaped backslashes when necessary and printed tabs as tabs.
  A name from that report can differ from the name that
  `--files-from` needs. The staged review reads the names on disk.
  The tests cover these name cases.

  Draugr uses hard links, which let two names refer to the same file.
  It can link unchanged files from the repository into staging and link
  staged files into the published tree. On one host with an ext4 source
  and a repository on `/mnt/c`, 128 MB of changed data took 1130 ms
  through staging and 1104 ms directly into the repository.
  For 128 MB of unchanged data, each step took 65 ms.
  Hard links need the staging root and repository on the same volume.
  The pull passes `--no-perms` because `/mnt/c` reports modes of 0777.
  `--link-dest` only links matching files. `--chmod` now applies only
  on a push into the mound.

  A pull applies `--delete` during publication. It uses the data filters
  and the reviewed tree to decide which data files to remove.
  `dr-data status` still uses a dry run and identifies it as a preview.

- `dr-mem export` now inspects the transferred tree on the host before
  publishing it. The adapter inside the mound already checks for links
  and the reserved name `transcripts`, and produces a list of hashes.
  The agent can write to the filesystem that holds its `sh`, `find`,
  and `cp`. The hash comparison uses `-type f`, which leaves links,
  named pipes, and sockets out of the list. The host now applies the
  same tree rules that memory import uses.

  In a test with sbx 0.53.0, a link in an outgoing copy stopped
  extraction with status 1 and "a required privilege is not held by
  the client". sbx 0.37.1 and sbx 0.53.0 handled links differently.
  The host check now gives Draugr its own rule for the received copy.

- `dr-cp --verify` now compares the source list before the copy with
  the destination list after it. If names or types differ, it reports
  the missing or extra entries. The check allows sizes to differ.
  For example, with `dr-cp out.log .`, the agent can still be writing
  the file. Use the flag when you need the extra checks, which take two
  more requests to the mound.

- `dr-cp` now reports how links affect each transfer direction.
  In sbx 0.53.0 tests, copying into the mound skipped the link, copied
  the other files, and returned 0. Copying out failed with status 1.
  Depending on the fixture, the host received all four regular files,
  one file, or none. Tests placed the link first, last, and inside a
  subdirectory. A named pipe or a name with a control character also
  caused a partial copy and reported its own error.

  `-L` left the result unchanged for a copy in. For a tree with a
  link, a copy out with `-L` returned `500 Internal Server Error`
  and copied nothing. Draugr now warns before a copy out and reports
  after a failure that part of the tree can already be on the host.

- Commands that would act on sensitive project settings now stop if
  Draugr cannot load the configuration. Draugr sources trusted project
  configuration, which means that it runs the file as shell code.
  If a file's content hash does not match the trust record, Draugr
  skips it. Before this change, the command could continue with values
  from earlier layers. In a test, the mount and kit came from
  `~/.config/draugr/config` and `DRAUGR_EXCLUSIVE` kept its default
  of `false`. Those values differed from the project file.

  Draugr reports any affected sensitive key, its effective value, and
  where the value came from. Affected keys include the kit and kit store,
  clone mode, mounts, ports and host ports, and the model URL. They also
  include `DRAUGR_ENV`, `DRAUGR_EXCLUSIVE`, `DRAUGR_REQUIRES`, the
  three `DRAUGR_SCAN*` keys, `DRAUGR_DATA`, `DRAUGR_DATA_PUSH`,
  `DRAUGR_DATA_DELETE`, `DRAUGR_AGENT_ARGS`, and `DRAUGR_FORGE_NOSCAN`.
  Draugr reads the untrusted file as text. It looks for assignments at
  the start of a line, with or without `export`. It includes the
  equals sign in the match to tell `DRAUGR_DATA_CHMOD=` from
  `DRAUGR_DATA`.

  Reports still run so you can inspect the effective state. They include
  `dr-status`, `dr-log`, `dr-diff`, `dr-ls`, `dr-doctor`, and the
  report actions of `dr-dep`, `dr-mem`, `dr-ports`, and `dr-policy`.
  You can still stop or remove the mound with `dr-stop` or `dr-rm`.
  `dr-config` reports the values and `dr-trust` updates the trust record.

  If you edit a sensitive value in `.draugr.conf`, review the file and
  run `dr-trust` before using `dr-up`, `dr-go`, or `dr-init`.
  `dr-init` checks the file before it creates anything.
  `dr-up --recreate` also stops because it would create a mound.

- `dr-layer thaw` and `dr-layer drop` now check recorded child disks
  before changing a parent. A child disk stores changes relative to
  the parent. Writing to the parent can damage the child and cause
  a later boot failure. The old scan read the current layer root,
  `ForgeLayers` on each fixed drive, and each `VhdxPath` in `vms.cfg`.
  A child from `dr-layer new --root <somewhere else> --keep-registered`
  could be outside all those locations.

  `Get-VHD` provides no child list. `new` now records the parent
  path and chain ID in `%ProgramData%\Draugr\forge-parents.json`.
  `ParentPath` identifies the disk. `DiskIdentifier` identifies the
  chain, which can include a parent, child, and grandchild. Tests
  also showed that `Set-VHD -ParentPath -IgnoreIdMismatch` can move a
  child to a different chain without updating its chain ID.

  A child that still names the disk blocks the operation, regardless
  of chain ID. A chain mismatch elsewhere gives a warning. A child
  that Draugr cannot inspect, or a store that it cannot list, blocks
  the operation. The index can block a write or removal. `drop` still
  resolves the target from `-Name` and `-Root` and applies its path
  checks.

  If the index is corrupt, both commands stop and report its path.
  They explain that you can delete the index to use the scan again.
  `dr-layer list` shows the records without elevation. The index uses
  `%ProgramData%` so that relaunching with another Windows account
  for elevation uses the same file.

- Draugr now checks the location and mode of the trust file.
  `~/.config/draugr/trusted` records which project configuration
  files Draugr can run without asking. A user who can change the
  trust record can change what Draugr runs.

  Tests on a Windows drive mounted with 9p and without WSL metadata
  showed that `chmod 600` and `chmod 700` leave the reported mode at
  777. The kernel still treated a file set to 644 as executable.
  Windows applies NTFS permissions from the parent directory.
  In the test, a new file under `C:\Temp` inherited
  `Authenticated Users:(M)`, which allows authenticated accounts
  to write.

  `dr-trust` checks the resolved path as well as the mode.
  `dr-setup` uses the same check for `~/.ssh/config` and the Forge key.
  Even with `options = "metadata"`, where Linux can report mode 600,
  Windows processes use NTFS permissions. Resolving the path also
  catches a home directory that links to a Windows drive.
  The Trusted state row in `dr-doctor` reports the result without
  changing permissions.

  The default WSL home is on a Linux filesystem, which enforces the
  mode. `DRAUGR_CONFIG_HOME` can move the trust state. See
  `docs/SECURITY.md` for locations that work. The repository stays on
  a Windows drive, and Draugr still trusts project files by their
  content hashes.

  Draugr reports a safer location for the trust file. The shell
  commands leave Windows access control lists alone, and
  `tests/repo.bats` checks this. Forge still sets the permissions
  that sshd requires.

## [0.9.0] — 2026-11-15

### Added

- `dr-status` shows the latest commit in the host repository, for
  example `last commit  a561d60 (re) created mounds, start at git HEAD`.
  Asking sbx for the commit in the mound could start a stopped mound.
  The report therefore uses `<remote>/<branch>` from the last `dr-sync`
  to show the `unmerged` and `unsent` differences. The last commit row
  prints only the first line of the message, up to 80 columns, and adds
  an ellipsis if it cuts the line. An empty repository has no row.

### Changed

- The v3 kit template now explains when `network-policy@1` rules apply.
  Tests with sbx 0.53 used four one-command kits. Each tried to fetch
  a host during installation and recorded its HTTP status.
  With no rule, the installation got 403. With a runtime allow, both
  installation and the session got 200. With an install allow, the
  installation got 200 and the session got 403. An install allow under
  a runtime deny still got 403 during installation.

  Use `runtime:` for access that the agent needs. Use `install:` for
  a host needed only during creation. A deny applies to both phases.
  `dr_kit_allow_list` continues to count only runtime permissions as
  adopted rules. The tests followed a kit migration that put the same
  host in both phases because the earlier template was unclear.

### Fixed

- `dr-plugin kit` now writes the same `displayName` and `description`
  for v3 kits as for v2 kits. This helps identify the kit in `dr-kit`
  and tells readers that the next `dr-plugin kit` overwrites the file.
  A v3 kit has no `name` field. Earlier tests used the v2 branch because
  `tests/mocks/sbx` reports a version only when `DR_MOCK_VERSION` is set
  and `dr_sbx_v3` requires sbx 0.51 or later. Three tests now cover the
  v3 branch. They all fail if the generator writes v2 instead.
  One compares the two formats' labels and requires `schemaVersion: "3"`.

- `dr-up` now warns when Git reports a creation record as untracked.
  The command writes `.draugr/create.applied` and, when there are kits,
  `.draugr/kit.applied`. Older projects can lack the ignore rules that
  `dr-init` adds. With `DRAUGR_REQUIRE_CLEAN=true`, those files could
  stop `dr-go`. The warning uses `??` from `git status` so it applies
  only to untracked files. Run `dr-init` to add missing ignore rules.

- `dr-up` now updates an existing `draugr/<branch>` reference after it
  creates a mound from HEAD. The reference stays on the host after
  removal, so it could still name the old mound's commit. In one case,
  `dr-status` showed five unsent commits even though `git ls-remote`
  showed the same `refs/heads/main` in the mound and on the host.
  The reference still pointed to the first mound from two and a half
  months before.

  Draugr keeps any fetched commits that are absent from HEAD.
  It also keeps the reference if `DRAUGR_BRANCH` names a branch that
  is not checked out. If the reference is absent, only `dr-sync`
  creates it. An update records its cause in the reflog, Git's log
  of reference changes. Eight tests cover these cases. They caught six
  deliberate changes that broke the fix.

- The generated gateway's `post-up` hook can now start tinyproxy and
  return. The old command,
  `pgrep -x tinyproxy >/dev/null || setsid tinyproxy … &`, put the
  whole list in the background. Bash started a subshell that waited
  for tinyproxy, and `sbx exec` waited for that shell. Three sbx 0.53
  runs timed out at 45 or 66 seconds even though the proxy was running.
  The new `if` backgrounds only `setsid … &`. It returned in one
  second and could run again safely. `tests/repo.bats` checks for
  backgrounded compound lists in `bin/`, `lib/`, and shipped or Git
  hooks. The check handles the ampersand in `2>&1`.

- The generated gateway kit now uses HTTPS for both apt sources.
  sbx 0.53 let the machine-wide rule for `**.debian.org:443` reach
  Debian, but the image used `http://` on port 80. The proxy returned
  `403 Forbidden` after the old mound was already gone. A Claude Code
  mound has its own `debian.org:80` rule. A gateway uses the
  shell image without that rule.

  The kit also leaves `**.debian.org`, `debian.org`, and `dhi.io` out
  of its deny list. Deny rules take precedence over allows and cover
  all ports. In sbx 0.37.1, the deny left installation access alone.
  In sbx 0.53, it blocks installation too. The base image uses
  `dhi.io` for Docker Hardened Images. Removing that source made apt
  remove hardened packages, with `Removing python-3.14 …` in the log.
  Then both installs failed. The kit keeps that source on HTTPS and
  creates the `adm` group that tinyproxy needs for `tinyproxy:adm`.
  Comments in the kit explain when to put those hosts back in the
  deny list.

- `share/gateway.example/kits/base/spec.yaml` now uses v3, as the
  other gateway templates do. The old file made `dr-forge gateway`
  create a v2 kit that sbx 0.53 refused. `tests/repo.bats` now checks
  that all three gateway kits use v3. It also checks that
  `kit.example` and `kit-v3.example` remain examples of v2 and v3.
  Each gateway template names its source and says that the generated
  copy does not need a separate backup.

- `tests/docs.bats` now compares `DRAUGR_VERSION` with the latest release
  heading in this file. It skips `[Unreleased]`. The older check
  accepted any heading that matched the constant. When 0.8.0 shipped
  with the value still at 0.7.0, it matched the 0.7.0 heading.
  The new check reports `CHANGELOG says 0.8.0, lib/common.sh says 0.7.0`.
  It also catches a version bump without a release heading.

## [0.8.0] — 2026-11-14

### Added

- The existing `dr-plugin` commands now manage native Codex plugins.
  Builds publish local marketplaces, generate install kits, and keep a
  previous copy for rollback. Attach applies plugin enable choices.
  It keeps native configuration and host credentials out of the copy.
- `DRAUGR_MODEL` now supports local and custom Codex providers through
  the Responses API. Both attach methods apply the provider to one
  session. Use sbx 0.53 or later to avoid the older cloud fallback.
  Draugr warns if you request a separate fast model for Codex.
- Codex drops `resume --last` when Draugr can establish that there is
  no session. It preserves model and configuration arguments, explicit
  session choices, scope changes, and requests when the probe fails.
  The agent support guide now describes support and recovery.
- `dr-mem` now exports Claude Code conversations with memory files.
  Set `DRAUGR_MEM_TRANSCRIPTS` to `off`, `newest`, or `all`.
  The default, `newest`, saves the transcript that `--continue` reads.
  You can restore it after recreating a mound. The size can differ
  widely. In this project memory used 184 KB and one transcript used
  180 MB.
- A memory export reports its size, the paths of conversation files
  on the host, and the command to delete them. The agent module
  supplies those paths through `dr_agent_mem_transcript_paths`.
- `dr-doctor` now reports the number of entries in the shared skills
  store and warns about changes that the user did not review. Every
  mound on the machine reads that store. It also reports how many
  Draugr skills are installed. That count is a note, which does not
  affect the result. `--quiet` hides it. Installing the skills is optional.
- `share/skills/` adds three skills for agents in a mound.
  `draugr` explains what the operator controls and how to ask for a
  change. `draugr-handoff` explains how commits, files, and ports cross
  the boundary. `draugr-recreate` explains what a rebuild removes and
  how to save it first. `dr-skills install` reads each directory under
  `share/skills/` and now lists the full set before installing.
- `dr-up` now makes sure that every new mound has rsync.
  The base image in sbx 0.53 lacked it in a Claude Code test.
  Both ends need rsync because `dr-data` runs it over SSH.
  `dr-up` probes an existing mound only when `DRAUGR_DATA` is set.
  If rsync is already installed, the probe makes no network request.
  If installation fails, `dr-up` warns and leaves the mound running.
  The agent, Git, and `dr-cp` still work. `dr-data` reports how to
  install rsync by hand.

  A live test with sbx 0.53 installed rsync 3.5.0 in a nine-second
  `dr-up` run. The next run found it and printed no install message.
  The agent kit fetches the apt package list in the background. The
  first attempt found no list and never started a transaction in
  `/var/log/apt/history.log`. Draugr now fetches that list itself.
  The second attempt got `Could not get lock /var/lib/apt/lists/lock`
  because the background job held it. `DPkg::Lock::Timeout` does not
  cover that lock. Draugr retries only for that message. Other
  failures show the last lines of apt output.

### Changed

- Codex exports now include transcript directories, indexes, newer
  memory files, and selected databases with their write-ahead logs
  (WAL files). Draugr requires an idle agent and a stable copy.
  A partial export leaves the complete store in place. Import
  preserves the agent's memory setting.
- Draugr refuses to import a full Codex home from the host.
  Use an explicit source that contains the project's context.
  Draugr checks for links and unsafe entries before staging or
  uploading. An older export can give a warning about missing history.
- New starter kits and Claude Code plugin kits use v3 on current sbx.
  Codex plugin kits use v3. Existing kits stay in place until the
  user reviews and migrates them.
- `dr-rm` and `dr-up --recreate` now stop if a conversation needs an
  export. You can still use `--force` to proceed without the export.
- `dr-mem export` for Claude Code now requires an idle agent. The
  adapter reports whether the agent is idle, active, or unknown.
  If the result is unknown, the export stops.

  In a mound, the executable is
  `~/.local/share/claude/versions/<version>`. The process name is the
  version, so `pgrep -x claude` found nothing. Draugr checks the
  executable path instead. A test found a stand-in under that path
  and ignored a copy in another directory. Draugr also looks for an
  open transcript file, which can record activity from other
  processes. A comparison of hashes around the copy can catch
  writes between probes.
- The `draugr-kit` skill reads the version from the existing kit.
  A mound cannot run `sbx --version` because it has no sbx CLI.
  The skill gives the correct field names for v2 and v3.
  Changing only the schema version can make sbx reject the kit.
- sbx 0.53 makes the shared skills store read-only when it creates a
  Claude Code or Codex mound. Tests covered both agents. The access
  mode is set at creation, so upgrading sbx leaves older writable
  mounts in place.
- Tests repeated the sbx 0.37.1 measurements with sbx 0.53. Eight
  results stayed the same. `kit add` now accepts startup commands.
  `sbx create` still rejects the `host-port@1` capability even
  though `kit validate` accepts it. The tests for this release also
  reported that `sbx cp` could stop at a link and return 0, where
  `-L` used to follow links. The 0.10.0 notes record the later
  measurements by copy direction. See [agent support](docs/AGENT-SUPPORT.md).
- `dr-mem export` now compares the list in the mound with the files
  that arrive. A mismatch stops the export before it replaces the
  store. `dr-cp` warns before copying a host tree that contains a
  link because sbx can return success for a partial copy.
- The Simple English review covered 25 files changed since the 0.7.0
  review. It covered the agent support guide, messages from `dr-doctor`,
  `dr-go`, `dr-mem`, and `dr-plugin`, and comments in the agent
  adapters, Codex plugin module, and shared library. The test
  assertions match the new wording. The spelling follows the
  repository's American English.

### Fixed

- The tests now run inside a mound. Mound commands need a repository
  under `/mnt/<letter>/`, but a mound mounts drives under `/c`.
  This made about a hundred tests skip and made `tests/codex.bats`
  fail 28 times. The harness creates the fixture root with the same
  two `sudo` commands as CI when `IS_SANDBOX=1` identifies a
  disposable microVM. `tests/harness.bats` exercises this path.

  The sbx image also lacked two test tools. Without `script`, 32
  tests could not give `dr-go` and `dr-shell` a terminal. They now use
  `dr_pty` and `tests/pty_run.py` to create one with Python.
  The host comparison showed the same output and arguments, and
  both suites passed.

  Without rsync, seven data tests failed and one passed with an
  empty file list. The eight tests that transfer actual files now
  skip with a reason if rsync is missing. CI lists rsync beside
  `bats`, `jq`, and `python3` in its dependencies. The 1,117-test
  run in a cold mound had no failures. Ten tests needed Windows
  PowerShell and eight needed rsync.

- The README and troubleshooting guide now describe the rsync
  requirement. A Claude Code mound in sbx 0.53 lacked rsync in its
  base image. The earlier documentation also claimed automatic
  installation before that feature existed, and named a tar
  fallback that `dr-data` does not have. The guide gives a kit
  command and a `dr-shell` command for an already running mound.
- Test fixtures now limit Git discovery to the fixture root. A
  directory without its own repository cannot write to the real
  checkout around it.
- When switching agents, Draugr checks and exports context for
  the agent installed in the existing mound.
- Draugr now accepts both sbx JSON listing formats. Plugin builds
  no longer pass the obsolete `create -q` flag.
- If a context probe fails, Draugr stops the automatic import or
  export. An empty store or mound must come from a successful probe.
- `dr-go` now stops if the existing mound has a different agent.
  sbx installs the agent at creation. Earlier attaches could end with
  `bash: codex: command not found` after a change to `DRAUGR_AGENT`.
  Draugr now names both agents and shows how to use
  `dr-up --recreate` or select the installed agent for one session.
  It asks sbx for the installed agent because a noninteractive shell
  can use a different PATH from the attach. If sbx omits the
  installed agent name, the attach can still proceed.
- `dr-send` now identifies broken Git references in the clone.
  `git fetch` reads every reference before it transfers commits.
  In one case a failed write left an empty tag file, so Git could not
  read the reference. Draugr reports the affected files and gives the
  `rm` command for each one. `git update-ref -d` must read a reference
  before deleting it and refuses a broken one.

## [0.7.0] — 2026-11-09

### Added

- `dr-plugin skills` lists the skills that your plugins provide. `dr-skills list` lists them under
  their own heading. Claude Code loads these skills from the plugin. On the test machine, the
  previous listing showed one skill out of fifteen.
- `dr-plugin kit` writes one kit per plugin to run `claude plugin install` in each mound. To add
  another plugin to a running mound, append its kit. The kit leaves the version open, so
  `dr-plugin update` needs no new kit.

### Changed

- The Simple English review covered comments, user messages, and documentation in 140 files.
  It changed prose and the matching test assertions. The commands kept their behavior. That review
  left the release notes as written.
- The follow-up Simple English review covered 23 files. It updated messages in `dr-doctor`,
  `dr-go`, `dr-kit`, `dr-plugin`, `dr-send`, and `dr-up`, along with the matching assertions.
  The commands kept their behavior.
- Added warnings about `.gitignore`.
- `dr-plugin remove` warns when a generated kit still installs the removed plugin. It keeps the kit
  because you can edit the copy in your library.
- `dr-plugin` reports when it copies the library, starts the build mound, and copies the result
  to the staging directory.

### Fixed

- When the project directory has no transcript, Claude Code prints
  `No conversation found to continue` and exits. With `DRAUGR_AGENT_ARGS="--continue"`, that stopped
  the first session after a create or `dr-up --recreate`. The memory store carried only the memory
  directory at this release. `dr-go` now asks the mound whether it has a session to resume. If the
  answer is no, it drops `--continue` for that run and reports where the argument came from. It
  keeps the argument if the mound cannot answer or Draugr does not know the agent's session layout.
- `sbx kit add` runs `commands.install` for the new kit and every kit already in the mound.
  `dr-kit apply` warns about the repeat work, such as calls to `apt-get` or `uv pip`.
  `share/kit.example/spec.yaml` tells authors to make install commands safe to run again.
  `sbx kit add` refuses kits that declare `commands.startup`, so generated plugin kits declare only
  install commands.
- `DRAUGR_AGENT_ARGS_<AGENT>` replaces `DRAUGR_AGENT_ARGS` after Draugr reads all configuration layers
  and selects `DRAUGR_AGENT`. A value in `~/.config/draugr/config` can therefore replace the general
  value in a project's `.draugr.conf`. This disabled `--continue` in every repository on one test
  machine. If the general value was set, `dr-doctor` now shows both values, their sources, and how
  to append arguments to keep both.
- `dr-up` now reports the sandboxd error when a start fails. The previous message was
  "Look at: dr-ls". After a hard reset, sandboxd can reopen a sandbox's block images during
  recovery and then fail to open them at boot. In the recorded case, the log listed the cause
  nine times. The message names the daemon that holds the disk and suggests `sbx daemon stop`.
  The next sbx command starts a daemon in the background. `sbx daemon start` runs in the foreground.
- The sandboxd log reader now looks for VM errors inside `.msg`. The `sailor` supervisor writes
  its JSON error record there as a string, under an outer level of `INFO`. Reading only that outer
  level found the later error `endpoint not connected`. If an entry names a `stage`, the reader
  still gives that create error priority.
- `dr_model_probe` now bypasses the proxy when `DRAUGR_MODEL_URL` is a port on the host. The sbx
  proxy could return `403 Blocked by network policy` for a denied address. The probe treated any
  status other than `000` as `alive`, so the agent could attach and then fail at the first prompt.
  A full URL still uses the proxy so that the probe can reach company endpoints.
- `dr-sync` reports the branch it counted, for example "nothing new on draugr/main". It still warns
  when it finds work on an untracked branch.
- `dr-go` now says that the mound stops on its own after the last session disconnects.
  `DRAUGR_STOP_ON_EXIT` controls whether it stops immediately. The measured delay with sbx 0.37.1
  was 30 seconds. The delay is set by sbx.
- If a fast-forward fails, `dr-send --merge` names the branch that the mound has checked out and
  gives the two ways to proceed. Previously it could say "could not fast-forward the mound to host/main"
  even if `draugr/main` matched the local branch. If the mound has a detached HEAD, the command
  still lets Git attempt the merge.
- `dr-send` now writes `refs/draugr/sent/<branch>`. Previously, only a later `dr-sync` wrote that
  record. If you synced first and then sent your work, `dr-status` kept saying "Use dr-send".
- `dr-mem export` now stops if it cannot tell whether Codex is running. `pgrep` returns 1 for
  "no match", and 2 or 3 for errors. The previous probe treated every nonzero exit as "not running".
  Copying a SQLite database while Codex writes to it can leave the database and its write-ahead
  log (WAL) out of step.
- If a source is already registered, `dr-plugin add` names the marketplace and the plugins
  installed from it. It reports whether each is enabled and points to `dr-plugin update`.
  It also completes a bare plugin name from the registry.
- `dr-skills` now loads the machine-wide configuration. It skips `dr_context`, so it previously
  missed configured values for `DRAUGR_SBX` and `DRAUGR_PLUGIN_STORE`.
- Every plugin command now uses Git's `insteadOf` rule to use HTTPS for GitHub repositories.
  `claude plugin install` uses SSH for these sources, including dependencies, and a mound has no
  SSH key. `marketplace add` can already fall back to HTTPS.

## [0.6.0] — 2026-11-06

### Added

- The Forge is an optional Windows VM that AppSandbox runs on the host. An agent in a Linux mound
  can use it to build, run, and inspect Windows software. `dr-forge` manages the VM and the
  AppSandbox daemon. `dr-layer` manages its disks. The three new keys, `DRAUGR_FORGE`,
  `DRAUGR_FORGE_NOSCAN`, and `DRAUGR_FORGE_LAYERS`, default to empty. Forge starts only when
  `DRAUGR_FORGE` is set.

  The Windows guest reaches the network through a gateway mound. That mound's sbx policy filters the
  proxy traffic. The gateway gives the guest a read-only share. See [docs/FORGE.md](docs/FORGE.md)
  for the design and the failures found during testing. The real VM test included a multi-hour
  engine installation through the gateway with the `unreal` kit.

- `dr-layer` builds a chain of VHDX files, with each child disk storing changes to its parent.
  It makes each completed layer read-only. AppSandbox registers only the top disk. Rebuilding the
  work disk takes minutes. A fresh Windows, toolchain, and engine install took a day.
  `dr-layer provision` builds the base layer from an ISO in named phases that you can run again.
  See [docs/FORGE-DISKS.md](docs/FORGE-DISKS.md) for the disk layout.

- `dr-forge gateway <dir>` generates the gateway mound configuration from a template. It includes
  the vault and scratch paths that the gateway serves.

### Removed

- `dr-forge gateway` replaces the manual setup in `docs/FORGE-GATEWAY.md`. The section on the
  host loopback adapter moved to [docs/FORGE.md](docs/FORGE.md).

### Fixed

- `dr-forge gateway` now writes the configuration when Windows or the VM is unavailable. The command
  writes a directory and starts nothing. Previously, `bin/dr-forge` probed the VM first. A stopped
  daemon, a missing VM, or a checkout outside `/mnt` without `WSL_DISTRO_NAME` blocked generation.

  Local tests ran on WSL, which can get a Windows path for `lib/forge/probe.ps1`. CI could not
  convert the path, and 24 of the 25 tests in `tests/forge-gateway.bats` failed there. The regression
  test checks the order in the source so it can also run on WSL.

- `dr-kit apply` now calls `sbx kit add <name> <kit>`. The old command was
  `sbx kit add <kit> --sandbox <name>`. The mock accepted any arguments. The new tests compare the
  arguments with the form that sbx accepts.

  A test on sbx 0.37.1 found the following behavior.

  - `sbx kit add` refuses a kit whose name the sandbox already has:
    `duplicate kit name "x" —
    each kit in a composition must have a unique name`. Use a rebuild to apply an edited kit.
  - If you add a kit with a new name, sbx rebuilds the container from the current source for
    every kit. It writes a network rule and leaves the old one in place. A host that you removed
    from a kit therefore stays reachable.
  - Adding a kit in place kept the clone and the agent's home. `dr-up --recreate` replaces both.

  `dr-kit apply` now adds kits appended to `DRAUGR_KIT`. If you edit, remove, or reorder a kit,
  the command stops and points to `dr-up --recreate`. It also stops if a new kit uses a name that
  the mound already has. Tests with sbx added an appended kit, left the mound alone after refusing
  an edited kit, and removed the stale rule on rebuild.

  `.draugr/kit.applied` now records the reference, name, and hash of each kit below the combined
  hash on the first line. Draugr still reads the old record to detect a change. If `dr-kit apply`
  needs the individual records and finds the old format, it asks for a rebuild.

## [0.5.0] — 2026-09-22

### Added

- `DRAUGR_REQUIRES` lists repositories whose mounds must start before the current one.
  `dr-up` starts those mounds in order. The feature supports the Forge gateway and other
  dependencies. If you list no dependencies, `dr-up` starts only the current mound.

  Draugr runs `dr-up` in each dependency repository. That command is safe to run again.
  The dependency's `post-up` hook can check readiness. A return status of 0 from its
  `dr-up` means that the dependency is ready.

  A claim is a record that one project uses a dependency. It counts if the project's
  mound is running or if the claim is less than five minutes old. The grace period
  covers the time between making the claim and starting the mound. After a reboot,
  crash, `dr-stop`, or `dr-rm`, the same rule expires old claims. Draugr keeps claims
  in `$XDG_STATE_HOME/draugr/run` so they stay out of copies of `~/.config/draugr`.

  A dependency can set `DRAUGR_EXCLUSIVE=true` to allow one project at a time.
  If a second project requests it, Draugr reports the current holder and when it
  took the lock. Draugr takes over a lock if the holder is gone. Two terminals from
  one project can share the same lock.

  A warden process holds a session open for each running dependency. This keeps sbx
  from stopping it after 30 seconds of idle time. If no claim remains for
  `DRAUGR_LINGER` (default `10m`), the warden stops the mound. The delay lets a project
  rebuild or reopen a terminal without restarting a slow dependency. If the warden
  exits early, the mound stays up and the next `dr-up` starts a new warden.

  Review the configuration and hooks of each dependency. Accept the dependency with
  `dr-trust` before you use it. If the configuration is untrusted, Draugr stops before
  it can start a mound under a default name such as `draugr-<leaf>`. It reports
  dependency cycles by name. `dr-doctor` reports each dependency's path, trust, and state.

  `dr-up --skip-deps` starts only the current mound. `dr-dep claim` also works for other
  resources, such as a Forge VM.
  [Dependency design](docs/DEPENDENCIES.md)

- `dr-plugin` manages a shared plugin library. It can add, update, remove, enable, disable,
  clean up, and roll back plugins. Its status shows which configuration values to add
  if your mounds do not use the library. `DRAUGR_PLUGIN_STORE` is empty by default.

  Add, update, and remove run the plugin CLI in a temporary mound. The host stores
  the resulting files for other mounds to mount read-only. Draugr copies the current
  library with `cp -a`. It swaps the result into place when a build succeeds.
  `sbx cp` would merge the two directories and leave removed files in place.

  In tests, removing one plugin reduced the library from 33 MB to 30 MB. Running
  `clean` after an update reduced it from 38 MB to 33 MB by removing an older version.

  If a build fails, the current library stays in place. After a successful build,
  `seed.old` holds the previous copy. `dr-plugin rollback` swaps the two. A second
  rollback returns to the starting copy.

  The agent interface for plugins is `dr_agent_plugin_*` in `lib/agents/<agent>.sh`.
  This release supports Claude Code and stops for other agents.

- [The Claude Code plugin guide](docs/CLAUDE_PLUGINS.md) covers five ways to use plugins
  inside a mound. A seed is a prepared library that you build in a mound and mount
  read-only in other mounds. The guide covers adding, updating, and removing plugins,
  including adding to a seed from a fresh mound.

  `sbx cp` extracts a tar archive. It merges directories and replaces files of the same
  name. A copy over an old seed can keep the old plugin files and replace
  `known_marketplaces.json` with a registry that no longer names them.

  Each mound keeps its own plugin state and credentials under `data/`. `dr-rm` removes
  those files. If a hook or MCP server needs network access at session time, use the
  project policy to grant it. The sbx proxy returns HTTP 403 for a blocked request,
  which some clients report as an authentication error. `dr-policy --denied` names the host.

  The test also used `--plugin-dir` to load a plugin directly from a read-only seed.
  Its `SessionStart` hook ran. The mount refused the hook's test write, and the session
  continued. The path pins a version. To make sure that the plugin loads, start a
  session because the CLI subcommands do not accept that flag.

- `dr-cp -L` (`--follow-link`) passes the flag to `sbx cp`. Windows needs
  `SeCreateSymbolicLinkPrivilege` to create symbolic links. A copy of the `superpowers`
  link from `AGENTS.md` to `CLAUDE.md` can stop with only part of the tree copied.

  On sbx 0.37.1, the flag followed links anywhere inside a tree. A seed with three
  marketplaces and 2262 files copied successfully. `cp -L` and `docker cp -L` follow
  a link named as the source. Use `dr-cp -L` when you want a copy of each link target.

- `dr-up --force` skips the rebuild guards. `--yes` accepts prompts. These flags have
  the same roles as in `dr-rm`.

- `DRAUGR_AGENT_ARGS_<AGENT>` sets machine-wide arguments for one agent. Use the
  uppercase agent name and replace hyphens with underscores. For example, the
  `docker-agent` key ends in `DOCKER_AGENT`.

  Claude Code uses `--continue` and Codex uses `resume --last`. A general
  `DRAUGR_AGENT_ARGS` value can give an agent arguments it cannot use.
  `dr_load_config` selects the per-agent key at step 5, after the project's
  configuration can set `DRAUGR_AGENT`. A shell conditional in
  `~/.config/draugr/config` would see the earlier value.

  If you leave the key unset, Draugr uses the general value. If you set it to `""`,
  Draugr passes no configured arguments for that agent. The same replacement rule
  applies to `.draugr/kit.<agent>/` and `.draugr/kit/`. `dr-config` reports the
  source, for example `~/.config/draugr/config (via DRAUGR_AGENT_ARGS_CLAUDE)`.

- `tests/cp.bats` checks the arguments that `dr-cp` passes to sbx. The mock accepts both
  path forms because it also handles paths on the mound side.

### Fixed

- `dr-cp --to` now changes ownership of the copied files to the agent. `sbx cp` writes
  as `root:root`. The old `sbx exec` call ran the ownership change as the agent (uid
  1000), so it failed and left the files unwritable to that user.

  ```text
  dr-cp: copied, but could not chown /home/agent/seed to the agent (uid 1000)
  drwxr-xr-x 4 root root  /home/agent/seed
  ```

  Draugr now uses `sbx exec -u root` for the change. The failure first appeared when
  `claude plugin marketplace add` needed to write to a seed copied into a fresh mound.

- `dr-doctor` now gets the sign-in instructions from `dr_agent_signin` in the agent
  module. The old hint always used `sbx secret set -g <service> --oauth`. For
  `anthropic`, sbx responds with this error.

  ```text
  ERROR: anthropic OAuth cannot be started from `sbx secret set`;
         sign in from inside the Claude sandbox
  ```

  For Claude Code, run `dr-go` and then `/login` in the mound. For Codex, the hint
  keeps the `--oauth` form for `openai`. Other agents get an interactive
  `sbx secret set` command.

- `dr-config` uses `${!k-}` to read values. The previous `${!k}` stopped the entire
  listing under `set -u` if a key had no built-in value.

- `dr-cp` converts absolute WSL paths on the host side with `dr_path_win`. Without
  conversion, Windows sbx tried to read the WSL spelling as a Windows path.

  ```text
  ERROR: extract to /mnt/c/Code/x: GetFileAttributesEx \mnt\c\Code: The system cannot find the
         path specified.
  ```

  For a relative path, Windows uses the current directory. `dr-cp out.log .` keeps
  working the same way.

- `dr-cp` now uses the sbx error to report the reason a copy failed. For
  "a required privilege is not held", it points to symbolic links and `-L`.
  For "not found in container", it points to the path inside the mound.

- Before `dr-up --recreate` removes the mound, it checks for unfetched commits and
  unexported memory. Previously it called `sbx rm --force` and skipped those checks
  from `dr-rm`. `dr-up --force` can override both checks and the check for network
  rules that you added by hand.

## [0.4.0] — 2026-09-05

### Added

- `DRAUGR_ENV` sends `NAME=value` entries to the agent in the Bash startup file.
  One use is to set the compaction point for a local model. On the test GPU,
  `qwen3.8:27b` advertised a 1M context to Claude Code. The card held about 50k.

  `CLAUDE_CODE_MAX_CONTEXT_TOKENS` and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` were absent
  from Claude Code 2.1.63 and present in 2.1.261. The documentation did not list
  them. Both releases included `CLAUDE_CODE_DISABLE_1M_CONTEXT` and
  `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`. `DRAUGR_ENV` lets the user choose the variable
  without waiting for a Draugr release.

  `dr-go` stops before building the mound if an entry lacks an equals sign or
  uses a name that Bash cannot export. It also rejects `PATH` and `HOME` because
  replacing either can prevent the session from starting. Spaces separate
  entries, so a value cannot contain a space.

  The entries apply after the values from `DRAUGR_MODEL`. If they replace a value,
  Draugr reports the conflict. They apply at attach time and stay out of
  `dr_create_facts`. They reach the agent session. `dr-shell` starts without the
  startup file.

- `DRAUGR_MODEL`, `DRAUGR_MODEL_URL`, and `DRAUGR_MODEL_FAST` select a local model
  for the agent. Use `DRAUGR_HOST_PORTS` to let the project code call a host
  service. You can use both features together.

  Draugr generates the Bash startup file on the host when it knows the current
  address. The sbx 0.37.1 SSH proxy ignored `AcceptEnv`, so
  `SendEnv ANTHROPIC_BASE_URL` had no effect. `share/ssh-config.snippet` sends only
  `LANG` and `LC_*`. Kit `environment.variables` would keep a stale IP address
  after a reboot. To switch models, leave the session and run `dr-go` again.

  The agent module defines `dr_agent_model_supported` and `dr_agent_model_env`.
  For Claude Code, it exports `ANTHROPIC_BASE_URL`, a placeholder
  `ANTHROPIC_AUTH_TOKEN`, and all three `ANTHROPIC_DEFAULT_*_MODEL` values.
  Claude Code requires a token value to send a request. Without a local model
  for a tier, it can send a cloud model name and get "model not found". This
  release does not support a local Codex provider. Codex reads its provider
  from `config.toml`.

  If `DRAUGR_MODEL_URL` is a port, `dr-go` requires it in `DRAUGR_HOST_PORTS`
  before it builds the mound. This grants access to the named port. `dr-go`
  also stops if the agent module cannot select an alternate endpoint.

  `DRAUGR_MODEL_URL` defaults to `11435`, the query-only proxy in
  `share/ollama-proxy/`. Ollama's native port `11434` also accepts
  `DELETE /api/delete`. `dr_model_probe` reports `proxy`, `stalled`, `bare`,
  `alive`, `dead`, or `unknown`. A company endpoint can return 404 for
  `/healthz` and still answer prompts. The probe reports that endpoint as `alive`.

  `dr-go` stops before attach if the result is `dead` or `stalled`. Otherwise
  the first prompt can fail with `500 dial tcp ...: connectex: No connection could be made`.
  `dr-doctor`, `dr-status`, and `dr-go` share the probe. `dr-status` reports the
  model and the result if you set a model. `dr-doctor` skips the `anthropic`
  secret hint when `DRAUGR_MODEL` is set.

  With nginx 1.24.0 and Ollama 0.32.14, `POST /v1/messages` returned `200`
  through the shipped allowlist. `/api/pull`, `/api/create`, and `/api/delete`
  returned `403`. The proxy allowed all of `/v1/` because that version had no
  administration endpoints there. That assumption depends on what the API adds.

  If the mound must stay off external AI services, add kit `deny` rules.
  sbx allowed about 190 hosts by default, including AI service endpoints.
  Denying package registries also prevents installs from them.
  [Local model network policy](docs/SECURITY.md#running-the-agent-on-a-local-model)

### Changed

- [The safety guide](docs/SECURITY.md) now reports a credential test from inside
  the mound. A junk bearer token, the sbx placeholder, and an absent
  authorization header each received the same authenticated response from
  `api.anthropic.com`. This showed that the proxy supplies the credential and
  replaces the mound's value. `SBX_CRED_ANTHROPIC_MODE=none` alone could not show
  this because sbx also reports `none` for OAuth sign-in.

- `DRAUGR_MODEL_URL` can name the vendor API. `dr-doctor` skips the missing
  credential hint whenever `DRAUGR_MODEL` is set, even if the vendor endpoint
  still needs a secret.
  [Model endpoint configuration](docs/CONFIG.md#draugr_model_url)

- The troubleshooting guide explains how to run sbx from WSL when its path
  contains spaces and it is absent from `PATH`. It also covers HTTP 401 on
  every prompt after a host token expires.
  [Troubleshooting](docs/TROUBLESHOOTING.md)

### Fixed

- A blank line in `docs/CONFIG.md` keeps `---` from turning "machinery."
  into a heading.

- An unclosed Bash fence under the `500 Internal Server Error` entry in
  `docs/TROUBLESHOOTING.md` made three paragraphs and two YAML examples render
  as code. The example now uses `$DRAUGR_SBX` to find the daemon log because
  `command -v sbx.exe` found nothing in WSL.

- The 28 commands installed by the default `install.sh` mode now resolve their
  symbolic links with `readlink -f` before locating the library. Previously,
  `dirname "${BASH_SOURCE[0]}"` gave the directory of the link in
  `~/.local/bin`. That made the relative path point to `~/.local/lib`.

  ```
  /home/you/.local/bin/dr-config: line 16: /home/you/.local/bin/../lib/common.sh: No such file or directory
  ```

  `./install.sh --path` already pointed to the repository's `bin/` directory.
  The same fix lets a linked `share/ollama-proxy/ollama-proxy` find its template.
  Previously it could report
  `template not found: /home/you/.local/bin/nginx.conf.template`.

- `dr-init` avoids a kit name that collides with an agent. For example,
  `C:\Code\claude` previously generated `name: claude`, which collided with the
  built-in agent kit. sbx reported this error at composition time.

  ```
  ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
  duplicate kit name "claude" — each kit in a composition must have a unique name
  ```

  `dr-kit validate` previously reported `valid, and composable with claude`
  because it checked only `requires: agent:`. `sbx kit validate` also accepted
  the name before composition. `dr_kit_slug` now changes a reserved name such
  as `claude` to `claude-project`. `dr_kit_name_conflicts` finds collisions in
  existing kits. The reserved names come from `$DRAUGR_AGENT` and the modules
  in `lib/agents/`.

## [0.3.0] — 2026-09-02

### Added

- `.githooks/pre-commit` sets the executable bit in the Git index for staged
  files that need it. With `core.fileMode=false` on `/mnt/c`, Git ignores
  mode changes from `chmod +x`. A script can therefore work locally and fail
  to run after checkout on Linux. Previously, a contributor had to remember
  `git update-index --chmod=+x`.

  For ten commits, `tests/mocks/ssh` had mode `100644`. Bash skipped it during
  PATH lookup, and the attach tests found the real `ssh` instead.
  `tests/repo.bats` checks the mode in CI, after the commit is already made.

  The hook updates only files already in the index. It reports each change.
  Enable it once per clone with `git config core.hooksPath .githooks`.
  `tests/repo.bats` also checks clones without the hook.

- `share/ollama-proxy/` provides a query-only nginx endpoint for Ollama. Ollama
  has no authentication or read-only mode. The same port accepts inference
  and `POST /api/pull`, `POST /api/create`, and `DELETE /api/delete`. Model creation
  can read local files. The proxy uses an allowlist for inference.

  The proxy runs on the host and needs no mound or Draugr configuration.
  Start it from a trusted `post-up` hook. That hook runs on every `dr-up`.

  With nginx 1.28.3, permitted requests returned 200 and administration
  requests returned 403. The proxy also refused `GET /api/chat`,
  `POST /api/tags`, and a path that Ollama did not serve. In that Ollama
  version, `/v1/` had no file or fine-tuning endpoints.
  `/v1/files` returned 404.

  The proxy runs nginx as a regular user with its own prefix,
  configuration, PID, logs, and five temporary paths. `nginx -T` showed no
  references to `/etc/nginx`. The test ran an unrelated system instance on
  `:80` at the same time. `-s quit` stopped only the proxy instance.
  Without the temporary paths, nginx can start and then fail when a response
  needs buffering.

### Changed

- `tests/executable-paths.sh` now holds the list that the test and pre-commit
  hook both read. The list includes every mock and hook. It previously
  included only `tests/mocks/sbx` among the mocks.

- `docs/HACKING.md` now lists the same checks as CI. The older ShellCheck
  command missed `lib/agents/`, `.githooks/`, `tests/executable-paths.sh`, and
  `share/ollama-proxy/`. The guide now also lists the comment lint.

### Fixed

- `dr-up` writes the current host address into a running mound at
  `~/.draugr/host.env`.

  ```
  DRAUGR_HOST_ADDR=172.19.192.26
  DRAUGR_HOST_PORTS="11435"
  ```

  A service that the mound can reach still needs a host address.
  The image has no `ip` command, and `host.docker.internal` points to the
  mound gateway. `dr-hostport` gets the address from the host at each
  `dr-up` because the address changes after reboot.

  Read this file from a project script or kit startup command if you need
  its values. Draugr leaves the agent's startup files alone. It uses the
  rules in force for the port list so the file also reflects `--close`.

- `dr_policy_unadopted` now skips rules for a bare IPv4 address on a port in
  `DRAUGR_HOST_PORTS`. These rules come from `dr-hostport` and use an IP
  address that changes at reboot. Previously, `dr-up --recreate` suggested
  `dr-kit adopt` for `172.19.192.26:11435` and reported
  `1 host(s) are open ... and not in the kit`. Now `dr-up --recreate` and
  `dr-rm` leave those rules out of the warning. `dr-kit adopt` omits them too.
  Hostnames on the same port still count as manual rules.

- The README and configuration guide explain that a kit can publish a
  container port but cannot select a fixed host port. `spec.PublishedPort`
  rejects `host`, `hostPort`, `published`, and `publishedPort` with
  "field not found". sbx picks a host port that can change on each rebuild.
  Use `DRAUGR_PORTS` to set the host port.

- `dr-merge` names a staged mode-only change. The previous report said
  `M  run.sh` under "uncommitted changes", even when only the executable
  bit changed and the incoming commit already carried that change.

  ```
  M  run.sh   (mode 100644 => 100755, no content change)
    A mode-only change is often the one the mound is already sending.
    Unstage it and let the merge carry it:  git restore --staged <path>
  ```

  The note appears when the index and HEAD have identical file contents
  with different modes. On `/mnt/c` with `core.fileMode=false`, a mode can
  reach the index through `git update-index --chmod`, checkout, or merge.

- When the mound is absent, `dr-status` points to `dr-up` for commits already
  in HEAD. Previously it reported `2 commit(s) not in draugr/main - dr-send`,
  and `dr-send` refused because there was no mound. `dr-rm` keeps the
  tracking ref because it can hold the agent's only copy of a fetched
  commit. A new clone starts from HEAD and already includes the host commits.
  With a mound present, the answer is still `dr-send` or `dr-send --merge`
  if the commits arrived but the mound did not merge them.

- `dr_other_branches` ignores the full remote HEAD ref. On Git 2.49 or later,
  `git fetch` can add `refs/remotes/<remote>/HEAD` by default
  (`remote.<name>.followRemoteHEAD=create`). Git shortens
  `refs/remotes/draugr/HEAD` to `draugr`. The old filter looked for the short
  form `draugr/HEAD`, so `dr-sync` warned about a branch that did not exist.

  ```
  dr-sync: the agent also worked on 1 branch(es) you are not tracking:
      draugr                                       2 commit(s)
    Review one with:  DRAUGR_BRANCH=draugr dr-diff
  ```

  The phantom row also appeared in `dr-status`. If a real new branch existed,
  the review hint could point to the phantom row first. CI found this on Git
  2.49 or later while the test machine used 2.43. The regression test
  creates the ref itself so it exercises both versions.

## [0.2.0] — 2026-08-30

### Added

- `DRAUGR_HOST_PORTS` grants the mound access to a service on the WSL host,
  such as a local Ollama server. Set it in `.draugr.conf` or use `dr-hostport`
  during a session. `DRAUGR_PORTS` and `dr-ports` open ports in the other direction.

  Define the port without the host address. WSL's NAT subnet can change on each
  Windows boot, and DHCP assigns its address. WSL 2.6.1 reads `networkingMode`,
  `dhcpTimeout`, and `vmIdleTimeout` in `.wslconfig` but has no `natNetwork` or
  `natGateway` keys. With a stale address, the sandbox accepted the connection
  and dropped it without an error in the test.

  `dr-up` resolves the address on every start. It removes older rules only if
  they are editable, apply to this mound, and hold one bare IPv4 address on the
  declared port. It leaves kit rules, domain rules, and rules with several
  resources in place.

  sbx 0.37.1 saved a CIDR rule for `172.19.192.0/20:11434` but denied it in
  `sbx policy check` and in a traffic test. The wildcard `172.19.192.*:11434`
  matched the final label. `172.19.*` matched nothing. `host.docker.internal`
  resolved in the mound but did not reach the WSL host.

  `dr-hostport` warns when a service binds only to loopback. Inside the mound,
  `127.0.0.1` points to the mound itself.

- Three commands support building a project kit while the mound runs.

  - `dr-policy --denied` reads blocked hosts for the mound from `sbx policy log`.
    In a test, `curl` printed nothing, `git` named the host, and `pip` reported
    `Could not find a version that satisfies the requirement`. The proxy logged
    all three requests the same way.
  - `dr-kit adopt` reads manual allow rules from the daemon and adds hosts
    that are missing from `caps.network.allow`. A second run adds nothing.
    If it cannot identify where to write entries, it reports the problem and
    keeps the kit file as it is.
  - `dr-skills install` copies Draugr's skills into the shared store.
    `sbx skills import` scans five fixed directories and accepts no path. Draugr
    makes skill installation a separate command because all mounds can see
    the shared instructions.

  `dr-policy --allow` takes effect in a running mound. A test host first
  answered `Blocked by network policy`, then gave its own 404 after the grant.
  Review and allow each host, then record the rules in the kit when the build works.

- The `draugr-kit` skill ships in `share/skills/` and installs with
  `dr-skills install`. If a build fails on a network request, it tells the
  agent to stop and ask for `dr-policy --denied`. The host manages
  `caps.network.allow` through `dr-kit adopt`. The agent edits
  `commands.install`. This avoids conflicting edits to `spec.yaml`.
  Both Claude Code and Codex listed the same test skill from the store.

- If creation fails, `dr-up` reads the sandboxd log. sbx can report only
  `500 Internal Server Error: failed to run sandbox container`. The log can
  name the failing command, its status, and its output. Draugr reads from
  the byte offset where the attempt started. If the log or `jq` is missing,
  or the format changes, the command gives the usual advice.

- With sbx 0.37.1, `commands.install` started in an empty workspace in both
  clone and mount mode. The repository was read-only at `/run/sandbox/source`.
  A command such as `uv pip install -r requirements.txt` gave `File not found`.
  The kit template and `draugr-kit` skill now show how to read project files.
  `dr-up` reports the rule when the failure names `commands.install`. At this
  release, an agent could not test the install command because it ran only
  at creation.

- `DRAUGR_AGENT=codex` runs Codex in the existing workflow. A real mound test
  verified Ctrl+Z. The attach code already passed `$DRAUGR_AGENT`, and the
  clone, mirrored paths, Git transfers, and data transfers already worked
  without agent-specific paths.

- `dr_agent_load` selects `lib/agents/<agent>.sh` after reading all configuration
  layers. `lib/agents/default.sh` defines the interface and provides the
  default behavior. A test requires every module to define all the
  interface functions so no function survives from the previous module.

- `dr-mem` stops for the eight agents whose memory layout Draugr does not
  support. Their other commands still work.

- The guide explains how to select a Codex model on a ChatGPT plan. sbx writes
  `model_provider` but leaves `model` unset in the mound's `config.toml`.
  If the plan excludes the built-in default, the API reports
  `The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account`.
  `sbx secret ls` can still show `openai (oauth configured)`. Set
  `DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"` for the next attach. Read
  `~/.codex/models_cache.json` on a signed-in host to see the available models.
  Draugr cannot determine the account's model access from outside the mound.
  sbx leaves `~/.codex/auth.json` alone in both homes.

- `dr-doctor` reports a missing agent credential. sbx also warns at creation.
  The proxy authenticates each request, so you can sign in without rebuilding.
  A test mound reported `SBX_CRED_ANTHROPIC_MODE=none` while `sbx secret ls`
  showed the OAuth credential.

### Changed

- The memory store uses `<project-key>/<agent>/`. Claude Code memory uses
  Markdown, and Codex uses Markdown and SQLite. The first `dr-mem` or
  `dr-status` after an upgrade moves an older copy under `claude/` and reports it.

- `dr-init` leaves `requires: agent:` out of the generated kit. sbx accepted a
  kit without that field for any agent in the test. A pinned kit returned
  `400 Bad Request: … requires base agent "claude" but was composed with "codex"`.
  Network rules, install commands, and ports can stay in the shared project kit.

- For each `DRAUGR_KIT` entry, Draugr looks for `<entry>.<agent>` first. For example,
  it selects `.draugr/kit.codex` before `.draugr/kit`, and `lua.codex` before `lua`.
  The suffix keeps a per-agent kit distinct from a regular folder inside a kit.

- `dr-skills` describes the shared store without assuming one mount path.
  sbx combines five source directories into one store when it imports skills.
  Claude Code reads it at `~/.claude/skills` and Codex at `~/.agents/skills`.
  In tests, both agents named a marker they could read only from the store.
  Codex also found a second marker added after creation without a restart.

### Fixed

- `dr-skills list`, `diff`, and `accept` now include hidden directories.
  Claude Code 2.1.221 listed `.hidden-probe` in a test. It skipped skills
  nested one level deeper. Codex creates `.system/` on its first run.

- `dr-rm` and `dr-up --recreate` stop if a manual allow rule is missing from
  the kit. A rule added by `dr-policy --allow` belongs to the sandbox.
  After `sbx rm`, looking it up by ID gave `policy or rule not found`.
  Save the rule with `dr-kit adopt` before rebuilding.

- `dr-up`, `dr-kit validate`, and `dr-doctor` report both agent names if a kit
  pins an agent other than the configured one. `sbx kit validate` accepts
  the kit because the mismatch appears at composition time. `dr-up --recreate`
  checks this before it removes the existing mound.

- If a new project has an empty memory store, the automatic import skips it
  without reporting "auto memory import failed". `--if-empty` gives this
  behavior for `DRAUGR_MEM_SYNC=auto`. An explicit `dr-mem import` still reports
  that the store is empty.

## [0.1.0] — 2026-08-19

### Fixed

- `dr-up` reports changes to mounts, ports, memory, image, and agent after
  creation. The sandbox specification fixes these values when Draugr builds
  it. The command points to `dr-up --recreate`, or to `dr-ports` when only the
  ports changed. Draugr stores the record in `.draugr/create.applied` and
  ignores it in Git alongside `kit.applied`.
- If a mound predates the record, `dr-up` skips the comparison.
- `dr-status` and `dr-send` count files that match `DRAUGR_DATA` separately
  from other uncommitted changes. These files arrive by rsync.
  `dr-status` reports `clean apart from data` when no other changes exist.
  `dr-send` omits data files from its warning about unsent work.
- `dr-sync` and `dr-status` distinguish commits that the mound has received
  from commits you still need to send. `dr-send` writes to
  `refs/remotes/host/<branch>` in the mound and leaves the agent's branch where it
  was. If the commits arrived but the agent did not merge them, the hint now
  points to `dr-send --merge`. The fetch copies the mound's `host/*` refs into
  `refs/draugr/sent/*`, outside the remote refs used to list agent branches.
- If a changed file matches `DRAUGR_DATA` and `DRAUGR_DATA_PUSH` is not `auto`,
  `dr-go` warns that the mound can still hold an older copy. The clean-tree
  check exempts these files because they can travel through `dr-data`.

### Documented

- An extra mount appears at the corresponding path in the mound.
  `C:\Code\TabuLua` appears at `/c/Code/TabuLua`. For a sibling repository,
  `../TabuLua` still reaches it from the clone. The test also showed that
  `:ro` refused writes and that host edits appeared immediately.
- Extra mounts expose the live host working tree, including uncommitted changes.
  A kit instead holds the dependency version you published. `dr-scan` scans the
  current repository and skips extra mounts.

The release was tested with Docker Sandboxes `v0.37.1` on Windows 11 and WSL2.
CI ran 390 tests.

### The daily loop

- `dr-go` checks the project, creates or starts the mound, and starts the agent.
- `dr-sync` fetches commits to `draugr/<branch>`. Review them with `dr-log` or
  `dr-diff`. Accept them with `dr-merge`. These commands leave `origin` alone.
- `dr-send` sends host commits to a running mound. `dr-cp` can retrieve
  uncommitted files.
- `dr-up`, `dr-shell`, `dr-stop`, `dr-rm`, `dr-ls`, and `dr-status` manage and
  inspect the mound. You can run them again.
- `dr-stop --all` lists and asks before stopping every running sandbox,
  including ones created outside Draugr. It can run outside a repository.

### Attaching

- Press Ctrl+Z to suspend the agent and open its mound shell. Run `fg` to
  resume the session.
- `dr-go` and `dr-shell` use SSH. With `sbx run` or `sbx exec`, WSL runs
  the Windows relay `sbx.exe`. Ctrl+Z suspends the relay before it reaches
  the agent. The daemon can then report `inspect exec: context deadline exceeded`.
- Bash starts the agent through `PROMPT_COMMAND` after it enables job control.
  Starting it from the startup file hung in the test. A suspended job gives
  status 148. On a normal exit, `dr-go` returns the agent's status.
- Set `DRAUGR_ATTACH=sbx` to use the original transport. Ctrl+Z cannot reach
  the agent in that mode. With SSH, `dr-shell --root` runs `sudo -s` because
  SSH signs in as the agent and that user has passwordless sudo.

### Configuration

- Draugr reads built-in defaults, `~/.config/draugr/config`,
  `<repo>/.draugr.conf`, and `<repo>/.draugr.local.conf` in that order. Then it
  applies `DRAUGR_*` environment variables and flags.
- `dr-config` reports the final values and their sources.
- Draugr runs a project configuration as shell code. Use `dr-trust` to
  accept its hash in `~/.config/draugr/trusted` before Draugr loads it.
- `dr-config` reports a skipped file at the bottom of the table in red.
  The first warning still appears above the table. `--files` marks the
  file too. The command returns status `0`.
- The configuration guide documents all 29 keys. A test fails if the
  guide omits a key from the code. [Configuration reference](docs/CONFIG.md)
- If `DRAUGR_STOP_ON_EXIT` is on, `dr-go` stops the mound after sync, memory
  export, and data pull. The default is off. On one machine the running mound
  used about 1.4 GB. A cold start took 4.2 seconds and attaching to a running
  mound took 0.36 seconds. Stopping also ends services that the kit starts.
- `dr_help` reads each command's header for `--help`. The old
  `sed -n '2,Np' "$0"` cutoff exposed `set -euo pipefail` in 17 of 27 commands
  and cut off a sentence in `dr-status`. A test checks help for leaked code.

### Safety

- `dr-scan` reports files that can contain credentials. The read-only mount
  lets the agent read untracked files even if `.gitignore` hides them from Git.
  `DRAUGR_SCAN_FAIL=block` stops a session when the scan finds a possible
  credential. The scan counts stashes without reading their contents.
  The `.git` directory in the mount can still hold a stashed file.
- A hook in `.draugr/hooks/*` runs on the host as your user. Review hooks you
  receive in a merge before accepting them. `dr-trust` offers them with
  the configuration files.
- `dr-data pull` reports incoming files, warns about names that suggest
  executable code, and asks before it transfers them. Draugr rejects
  absolute paths, `..`, and control characters before rsync.
- The `*.sbx` SSH block sends `LANG LC_*` in place of `*`. sbx 0.37.1 ignores
  `AcceptEnv`. If that changes, the new rule still limits which WSL variables
  SSH can send.
- `DRAUGR_REQUIRE_CLEAN` stops a session when the working tree has uncommitted
  work that the clone would miss.
- `dr-rm` checks every mound branch for unfetched commits and also checks
  for unexported memory. It previously checked only `DRAUGR_BRANCH` for commits.
- `dr-sync` and `dr-status` report mound branches with unmerged commits.
  The fetch already included `+refs/heads/*`. To review another branch,
  run `DRAUGR_BRANCH=<name> dr-diff`.
- `dr-sync --no-fetch` can report fetched work after `dr-rm`.
- `dr-kit` wraps `sbx kit` and reports changes to kits since the mound was built.
- `dr-init` gives each kit a `name:` with lowercase letters, digits, and hyphens.
  `displayName` keeps the project's spelling. `dr-up` points to
  `dr-kit validate` when creation fails and it used kits.
- `DRAUGR_KIT` accepts a list because sbx combines kits. Keep named kits at
  `DRAUGR_KIT_STORE` (`~/.config/draugr/kits`) with `dr-kit save <name>` and
  `dr-kit list`. `dr-setup` creates the store and the SSH block. Changes to
  any kit in the list count as configuration changes.
- `dr-policy` lists active rules, including the roughly 190 machine-wide
  defaults that also apply to projects that omit them from their kits.

### Data and context

- `DRAUGR_DATA` moves large or unfinished files separately from Git. It uses
  rsync over the same `ssh://` transport and transfers in one direction per run.
- If `DRAUGR_REQUIRE_CLEAN` stops a session, it lists the blocking files and
  counts the exempt files. The old full `git status --short` could hide
  one changed source file among many data changes.
- Before a pull, use `dr-data diff` to see line changes in text files up to
  `DRAUGR_DATA_DIFF_MAX`. Larger files and binary files appear by name and size.
- `dr-mem` saves agent memory before `dr-rm` and converts the project key for
  the new location. The agent searches for memory under the key for its
  current path.
- `dr-skills` lets you review changes in the shared store. At this release,
  a mound can write to the shared skills mount on the host.

### Directories that are not repositories

- Clone mode needs a Git repository. The default `DRAUGR_ON_MISSING_REPO=fail`
  stops if none exists. The other modes are `create-add-all` and
  `create-data-only`. Use `create-data-only` for documents or data that you want
  Git to leave untracked.

### Known limitations

- Draugr runs in WSL on Windows and uses WSL path conversion.
- `dr-code` opens VS Code for the mound. Manage extensions inside the mound.
- In `create-data-only` mode, review with `dr-data status` and `dr-data diff`.
  There are no commits to pass to `dr-diff` or `dr-merge`.
- DrvFs can ignore `chmod` and give a pulled file mode 0777.
  `DRAUGR_DATA_CHMOD` applies to pushes into the mound. `dr-data` flags incoming
  files whose names suggest executable code.
- Use one repository per mound.

[Unreleased]: https://github.com/skunkiferous/draugr/compare/v0.21.0...HEAD
[0.21.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.21.0
[0.20.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.20.0
[0.19.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.19.0
[0.18.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.18.0
[0.17.1]: https://github.com/skunkiferous/draugr/releases/tag/v0.17.1
[0.17.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.17.0
[0.16.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.16.0
[0.15.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.15.0
[0.14.1]: https://github.com/skunkiferous/draugr/releases/tag/v0.14.1
[0.14.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.14.0
[0.13.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.13.0
[0.12.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.12.0
[0.11.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.11.0
[0.10.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.10.0
[0.9.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.9.0
[0.8.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.8.0
[0.7.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.7.0
[0.6.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.6.0
[0.5.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.5.0
[0.4.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.4.0
[0.3.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.3.0
[0.2.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.2.0
[0.1.0]: https://github.com/skunkiferous/draugr/releases/tag/v0.1.0
