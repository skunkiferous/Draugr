# Changelog

All notable changes to Draugr are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Draugr uses
[semantic versioning](https://semver.org/spec/v2.0.0.html).

The public surface — the thing semver applies to — is the `dr-*` commands, their exit codes, the
`DRAUGR_*` configuration keys and the hook names. `lib/common.sh` is internal: it is documented for
people reading the source, not for people calling it.

## [Unreleased]

### Added

### Removed

### Changed

### Fixed

## [0.14.1] — 2026-12-03

### Fixed

- **Two refusals of `dr-forge key` now name the way out.** A mound offering a key that the guest
  already authorizes under a different comment is still refused — two entries for one key would
  make a revocation look like a success — but the refusal now names that comment and the command
  that clears it, which differs depending on whether Draugr wrote the entry. And a revocation
  prints the entries that remain, so it takes no second command to see whether it worked.

### Added

- **Read-only gateway SMB exports are opt-in.** Set `DRAUGR_FORGE_EXPORTS` in the gateway's
  trusted project configuration to choose which `:ro` mounts to share. The list starts empty.
  `dr-up` checks the kernel's mount flags and requires the Samba credential. Use
  `dr-up --recreate` when adding a bind mount and `dr-up` when changing exports of existing
  mounts. `dr-forge doctor` reports the gateway's read-only mounts, its Samba share configuration
  and whether a configured vault share has lost its host password file.

### Fixed

- **SMB share revocation.** `dr-up` asks Samba to close connections to a removed share or a
  share whose path changed. Generated shares explicitly disable guest access, and newly
  generated gateway hooks stop Samba when the vault path is unset or the password file is missing.
- **Forge key diagnostics.** Guest key comments are sanitized for display. A duplicate-key
  refusal suggests a host command only when the comment matches a valid managed mound name.

## [0.14.0] — 2026-12-02

### Added

- **SSH access from a mound to its forge.** `dr-forge key add` authorizes a key generated in the
  running mound and configures its `*.forge` SSH alias. After a mound recreate, running it again
  replaces the old authorization. `dr-forge key list` shows guest key comments, and `dr-forge key rm`
  revokes managed mound keys. Revoking the WSL key requires `--force` and its local public key.
  Enrollment validates the mound's SSH config before granting access. The tunnel installer shares
  the authorization lock, so it cannot restore entries from before a revocation.

### Fixed

- **A refusal that told you to end a process, and not how.** Starting a forge while another VM's
  tunnel supervisor owns the forward said "End it first" and stopped there. A user asked, fairly,
  how they were meant to do that. The message now ends with the command —
  `End it:  taskkill.exe /PID <pid> /F` — and `taskkill.exe` is chosen because it carries no quotes
  and no backslashes, so the line survives being copied out of a WSL shell.

  Two further things were wrong in the same sentence, and both were measured on a real host rather
  than reasoned about. It named the ssh **child**, when ending that achieves nothing here: the
  supervisor reconnects within ten seconds and binds the port again for the same wrong VM. And in
  the case that prompted this the child pid was `0`, because there was no child at all. It also said
  it "holds 127.0.0.1:18022" while nothing was listening on that port — a supervisor between
  reconnects holds no port, which is the state `Get-SupervisorClaim` exists to see, so the message
  now says whether the port is held or merely claimed.

  The sentence moved to `lib/forge/forward.ps1` so that it can be tested by calling it. `vm.ps1` is
  a script that starts and stops VMs, so a grep was the only reach a test had into it, and a grep
  passes on all three of these.

  **Nothing in Draugr ends a supervisor.** There is no verb for it and `dr-forge down` does not
  touch one, which is why the command belongs in the message: that is where the reader is standing.

## [0.13.0] — 2026-12-01

### Fixed

A security review of the port-key rename found eight things. Each was reproduced before it was
fixed, and each fix was mutated back out to see the test that catches it fail.

- **`dr-migrate` could record trust for bytes it did not write.** It tested trust, read the file,
  replaced it, and then re-read the path to hash it — and the records are written after the whole
  batch, so for the first file of a run that last gap lasted as long as the rest of the migration.
  Anything that can write the checkout could therefore have had unreviewed shell code accepted
  into the trust record, and a mound has the repository mounted writable by design. The file is now
  read once into a snapshot: the trust test asks about the snapshot's bytes, the rewrite reads the
  snapshot, and the record names the hash of the bytes `dr-migrate` wrote. `dr_trust_add` accepts
  that hash, and the new `dr_trust_holds` answers for bytes you hold rather than for whatever is at
  the path now.

- **A retired key in a configuration file Draugr declined to read stopped nothing.** The scan that
  records a retired key asks whether the variable is set, which a file nobody sourced can never
  make true, and the two retired names had left `DR_KEYS_BOUNDARY`. So a legacy project file that
  was refused before the rename was passed over in silence afterwards, and the mound was built from
  the machine configuration instead. A skipped layer is now scanned as text for retired keys too,
  and the refusal names the file and says it was not read.

- **`dr-reach <machine> --only` forgot a port it had failed to close.** The record is the only
  thing that says Draugr opened a port, so dropping one that is still open turned a reported
  failure into an allow that nothing would ever revisit — and with an empty list, `dr-up` skips the
  side entirely. Ports that failed to close now stay in the record and are retried, which is what
  the explicit `--close` path already did.

- **The port record that `dr-hostport` wrote was never read again.** It lives under
  `$XDG_STATE_HOME`, so it survives reboots, and the rules it describes stay in the sandbox policy.
  An upgrade therefore lost ownership of rules it had applied, and changing a port left the old one
  open with nothing claiming it. The WSL side now reads that record when it has none of its own,
  and removes it once it has written one.

- **Two places printed a command this release renamed.** `dr-reach` advised `dr-hostport --close
  <port>`, which only refuses, and wrote "dr-hostport writes this file" into the mound's
  `host.env`, which was untrue. `tests/docs.bats` checked the documents and not the code; it now
  refuses a retired command name on any code line in `bin/` or `lib/`, leaving comments free so the
  history stays writable.

- **The forge probe's read of port 18022 had no total bound.** `ReceiveTimeout` bounds one read and
  the reader looped until a newline, so an endpoint that sent a byte at a time and never ended the
  line held `dr-forge status` and the far-end check the transfer commands use, and grew the string
  while it did. There was a test asserting the read was "bounded at both ends", and it passed. The
  read now has a deadline and a byte cap, a fragment is not reported as a banner, and every field
  the probe prints is stripped of control characters — the answer comes from whatever holds that
  port, not necessarily from the guest.

- **`dr-send --merge` could record a commit the mound had fetched and not merged.** The receipt was
  read from `host/<branch>` inside the mound after the merge, and a second `dr-send` moves that ref.
  It is now read from the clone's `HEAD`, which after a fast-forward is exactly what was merged and
  cannot describe more than the mound has.

- **`dr-layer` wrote `layer.json` elevated without checking the name.** It re-launches itself as an
  administrator for the VHD cmdlets, and `WriteAllText` follows a symbolic link, so a link left at
  that name would send that write elsewhere. The read is checked too, because that file decides
  which `GpuMode` and `NetworkMode` a new layer inherits. What remains open is noted in
  `lib/forge/layerpath.ps1`: which accounts can write a layer store on a real host is not yet
  established, and that is the question that decides whether anything further is needed.

### Changed

- **BREAKING: the port keys now name the machine they mean.** `DRAUGR_PORTS` is
  `DRAUGR_WIN_PUBLISH`, `DRAUGR_HOST_PORTS` is `DRAUGR_WSL_REACH`, and the new
  `DRAUGR_WIN_REACH` does the thing neither of them could: let a mound reach a service on
  **Windows** `127.0.0.1`. `dr-hostport` is `dr-reach`, and the machine is its first word —
  `dr-reach win 18022` or `dr-reach wsl 11434`.

  Draugr runs in WSL, on Windows, and drives sandboxes that are neither, so "host" named a
  different machine in every sentence. `DRAUGR_PORTS` published to the **Windows** loopback.
  `DRAUGR_HOST_PORTS` opened the **WSL** machine's address, and required the service to listen on
  `0.0.0.0`. Both called it the host, and a service on Windows `127.0.0.1` — a forge VM's ssh
  forward, say — was reachable through neither. That ambiguity cost an evening of a reader's time
  and more of mine, which is the whole reason for the rename.

  **Nothing is lost silently.** Nothing in Draugr reported an unknown `DRAUGR_*` key, so a rename
  would have dropped the setting from every project on every machine with no message. A retired key
  is now a refusal that names the file it came from and the key to use; because `DRAUGR_HOST_PORTS`
  **split**, its message names both new keys and says which one keeps the old behaviour. A reporting
  command still reports instead of refusing, through the one exemption list that every other
  configuration refusal uses. `dr-hostport` stays for one release as a stub that says the same
  thing, rather than becoming "command not found". Both go in 0.14.0.

  **No mound has to be rebuilt.** The reach rules are applied at every start, so the next `dr-up`
  writes them again from the new keys, and the published ports were fixed when `sbx` created the
  mound and are unaffected. An old `.draugr/create.applied` records the former key name, and drift
  skips a key that is not in the stamp, so no false warning follows.

  The two sides are genuinely different machines and are kept apart: a `win` rule names
  `localhost:<port>` and is stable across reboots, a `wsl` rule names the address of the day and is
  rewritten each start, each side keeps its own record so one reconcile cannot close the other's
  ports, and "bind it to `0.0.0.0`" is advice only on the WSL side. `DRAUGR_MODEL_URL` is satisfied
  by a port in **either** reach key, because the shipped `share/ollama-proxy` runs in WSL and
  nothing stops a model server on Windows.

  `~/.draugr/host.env`, which your own scripts source inside the mound, gains `DRAUGR_WSL_ADDR` and
  keeps `DRAUGR_HOST_ADDR` for one release. Nothing can warn about a script that reads the old name,
  because a variable in that file is not a Draugr key.

- **`dr-migrate` renames the retired keys in the configuration files you already have.** The
  refusal above tells one reader about one file, which is right for a stranger with one project and
  useless on a machine that already has twenty. `--scan` lists what it found, `--dry-run` shows the
  exact line change, and the plain command applies it after printing all of them. It goes in 0.14.0
  with the stubs.

  **Finding the projects is the hard half, and the trust record turns out to be the answer.** Draugr
  keeps no registry of projects, but `$DR_CONFIG_USER/trusted` holds the canonical path of every
  configuration file you have ever accepted, which is the closest thing to one that exists. It also
  reads the machine configuration, the repository you are standing in, any directory you name, and
  the `repo:` line inside each memory store's export marker — the store's own directory name cannot
  be used, because `/`, `\` and `:` all become `-` in it and a real hyphen is spelled the same way.
  The report says plainly that this is what Draugr can see and not what exists.

  **It renames a key, not a line.** Values, comments, spacing and line endings survive, and the
  preview shows the line it removes rather than the block it inserts. Three kinds of mention get
  three different answers: an assignment is renamed, including a commented-out one, because nothing
  refuses for those and nothing reports them either, so a copied template keeps teaching a key that
  is read by nothing; a key read as a *value*, as in `DRAUGR_MODEL_URL="$DRAUGR_HOST_PORTS"`, leaves
  the whole file untouched, because renaming one half of that line changes what it means and which
  half was meant is not for a command to decide; and an English mention in a comment is listed and
  left alone, because nearly every real configuration has one from the shipped template, and a
  sentence that records the old name on purpose would be made false by rewriting it.

  Editing a `.draugr.conf` drops its trust, so a migration with no answer for that would leave every
  project refusing at the next `dr-up`. Trust is re-added **only** for a file that was trusted
  before, and the only change made is a key name, so there is nothing new to review — the same
  reason `dr-init` trusts what Draugr itself wrote. A file that was not trusted stays untrusted. It
  does not commit: a `.draugr.conf` is shared, and on the host Draugr leaves that to you.

- **Every networking sentence in the documentation now says which machine it means**, and three
  tests keep it that way. A key whose name claims a machine must name that machine in its own
  `CONFIG.md` section, with the key names stripped out of the section first — `DRAUGR_WSL_REACH`
  contains "WSL", so a search over the raw text would pass for a section that explains nothing. No
  document may show a retired key in a line you could paste, or a renamed command with arguments
  after it; prose about the rename is fine, a copyable dead line is not. `CHANGELOG.md` is the one
  file exempt, because rewriting old entries to use today's names would make it a record of nothing.

  The sweep corrected real errors rather than only names. `SECURITY.md` and `README.md` both printed
  "the service must listen on `0.0.0.0`" under a heading that now covers both reach keys, and it is
  **false for the Windows one**: a `localhost:` rule reaches a service bound to Windows `127.0.0.1`,
  so on that side binding to loopback is not a defence and the `share/ollama-proxy` pattern gives
  none — it works because the WSL side demands `0.0.0.0`. `FORGE.md` had the measured route into a
  forge guest and could not say which key opens it, because until now none did, so it told the
  reader to run `sbx policy allow` by hand; `DRAUGR_WIN_REACH="18022"` is that key. `CONFIG.md` had
  two `dr-hostport --only` lines left over, the `host.env` example taught the variable name that
  goes away next release, and one paragraph appeared twice in the same section. Both shipped
  examples said a bare `DRAUGR_MODEL_URL` port must be in `DRAUGR_WSL_REACH`, while the check
  accepts either reach key. And `DRAUGR_WIN_PUBLISH` has always taken an `ADDRESS:WINDOWS:MOUND`
  triple — the generated forge gateway uses one — which was never written down.

- **`docs/CONFIG.md` names the four machines once, and every networking sentence says which it
  means.** Windows, the WSL machine, the mound, and the forge, with the three facts that are easiest
  to get backwards: `host.docker.internal` inside a mound is **Windows**, not WSL;
  `gateway.docker.internal` is the mound's **own proxy** and has nothing to do with the forge
  gateway mound; and a published port is on the Windows loopback, so `curl` from WSL does not reach
  it.

### Added

- **`dr-layer set <name> --ram N --cores N` changes the sizing of a layer that exists, and `new`
  takes the same two flags.** Draugr wrote `RamMB` into every VM block and gave no way to set it. A
  child inherits that key from its parent, so the 8192 MB that `provision` uses *for the build*
  propagated down a whole chain, and the comment on that default says what the number is for: "for
  the BUILD. A working forge wants ~48 GB. Edit it later." Nothing could edit it later, because
  `--ram` and `--cores` existed only on `provision`, which creates a VM from an ISO.

  `set` writes the VM block **and** the `layer.json` beside the disk, because `thaw` rebuilds the
  block from that file: a value written to one of them is reverted by an unrelated later command.
  For the same reason, `new` applies its override to the source block, which feeds both writers. A
  frozen, unregistered layer has only `layer.json`, which is the normal state of a base rather than
  an error. It refuses `HddGB`, which can only ever grow, which `thaw` reads from the real disk
  rather than from the record, and which on a differencing layer is bounded by the parent -- so
  growing one means growing every disk below it. AppSandbox 0.1.14 did add `hddGb` to its `edit`
  call, which removes one of those three obstacles and not the other two. It leaves `GpuMode`,
  `GpuName` and `NetworkMode` alone as well: a layer that differs from its parent in
  those behaves differently from its base, and that needs its own confirmation rather than a ride on
  a sizing flag. Like every layer verb except `provision`, it needs the daemon down.

  The three routes that existed before were all bad. A hand edit of `vms.cfg` loses the backup that
  Draugr makes and risks the byte format. The API's `edit` needs the daemon up, which the other
  layer verbs forbid. And freeze, edit, thaw is three steps with an ordering trap, because
  `freeze --unregister` rewrites `layer.json` from the block before removing it, so an edit made
  first is overwritten.

- **A bare layer name now resolves across every layer store, and an ambiguous one is refused.**
  `--root` is recorded nowhere, so a layer created with `--root D:\ForgeLayers` was invisible to
  every later verb unless the flag was repeated, and the refusal named
  `C:\ForgeLayers\<name>\disk.vhdx` — a path you never typed, about a disk Draugr could already
  see, since it scans the root, every fixed drive's `ForgeLayers` and every disk named in
  `vms.cfg`. `freeze`, `thaw`, `set` and the `--parent` of `new` use that scan now, so `--root` is a
  disambiguator rather than something to remember. A name that matches in two stores is a refusal
  that lists them, because picking one would write to a disk on another drive, and a store that
  could not be listed answers "cannot tell" rather than "not found". **`drop` is the exception and
  still requires `--root` or a full path**: it removes a directory, so it says where the layer is
  and never resolves one for you.

- **`appsandbox.log` is gitignored in a new project.** Draugr does not write that file: a forge
  project gets it by hand, from the host, so an agent can read the host's log through the source
  mount. It is large, it churns, and the name can mean nothing else, so it was per-project work in
  every forge project. Existing projects pick it up at the next `dr-init`, which only ever adds the
  entries that are missing.

### Changed

- **`dr-forge status` reports 18022, and tests it by effect.** That is the port the data path runs
  on — `dr-sync`, `dr-send`, `dr-merge` and `dr-data` all reach the guest through it — and it was
  the one forward the probe never looked at, so the screen you read when the channel is in doubt
  could not show the channel. It is checked now, and the check is the version line that `sshd`
  sends first, because the forward stays bound while the far end is gone: a listener on this side
  proves only that the supervisor runs. The row tells "the guest sshd answered" from "far end
  silent" from "something that is not sshd answered". Nothing is sent and nothing authenticates, and
  the read is bounded at two seconds for the connect and two for the line, so a silent far end
  cannot hang the report. Without `--deep`, `doctor` now says that a bound-but-silent 18022 cannot
  carry a command, which it could not say before at all.

- **`tunnel task absent` no longer reads as the fault.** Nothing in Draugr registers that scheduled
  task: it is optional host setup, so a supervisor can start before you log in, and a forge started
  with `dr-forge up` has no task for ever. The row now joins the facts that do decide traffic, which
  the code already had — `absent, which is normal. A supervisor holds the forwards, serving '<vm>'`,
  or `absent, and nothing holds the forwards. THAT is the fault here, not the task`. `doctor` says
  the same when the supervisor link is green. A session read that row as the cause of a failure
  three steps away.

- **The Draugr skill says the forge is out of reach, and why.** It mentioned the forge once, in a
  glossary row, and then taught that the operator's machine is `host.docker.internal` "after they
  add a rule for that port". Given a relay port out of a host log, that is a complete and correct
  chain of reasoning to the wrong answer, and an agent followed it: the port moves, and the only
  route from Linux is a separate gateway mound. The skill now says that reaching the forge from a
  mound is the design and not a fault, that the port must never be taken from a log, a config file
  or an API answer, and what to use instead. It also records the trap that made the agent's own
  probe unreadable: the 403-with-a-body is an HTTP answer from the proxy, while a raw TCP probe of
  a port with no rule simply times out, so a timeout is not evidence that nothing is listening.
  `draugr-handoff` repeats that caveat where it makes the 403 claim. **No relay port number appears
  under `share/skills/` any more, and a test refuses one**: a number in a file that every mound
  reads is a number an agent can dial.

- **The forge documentation describes AppSandbox 0.1.14, not 0.1.8.** `docs/FORGE.md` gains
  "AppSandbox 0.1.14: what it changes for Draugr", read from the source of that tag: what is
  confirmed unchanged (the snapshot bug, byte-identical from 0.1.8 to 0.1.14 and to upstream
  `main`, so the layer workaround stays; and VM-by-name addressing, which every `dr-forge` call
  uses), what is worth having (a screenshot and desktop-input API that 0.1.8 does not have at all,
  an SSH session API, a discoverable operation catalogue and capability list, disk growth on a
  stopped VM), and the five Draugr assumptions that a commit in that range puts in doubt. Two of
  those are on Draugr's own side: 0.1.14 writes `Id=` and `DiskResizeSupported=1` into each VM
  block, and `New-VmBlock` writes a fixed list of keys, so a `thaw` drops both. Nothing in Draugr
  has to change to keep working on 0.1.14; what is left of the upgrade is a measuring session,
  which needs the host on that version and no forge in use.

- **The per-checkout gitignore entries are one list, read by both writers.** `bin/dr-init` had four
  and the `create-add-all` path in `lib/common.sh` had three: `.draugr/create.applied` was in one
  and not the other, so a repository created in that mode reported Draugr's own stamp as an
  untracked file, which with `DRAUGR_REQUIRE_CLEAN=true` blocks `dr-go`. Nothing compared the two
  lists. A test does now.

### Fixed

- **A read-only `vms.cfg` no longer stops a layer verb at its last step.** The file carries the
  read-only attribute on this host even with the daemon down, and the write threw on it — after the
  disk and the `layer.json` had already been created, with a message about a path. The attribute is
  cleared for the write and set again afterwards, so the file is left as it was found. This is a
  file attribute, not a permission: nothing in Draugr reads, sets or relies on a Windows ACL.

- **`dr-layer --gpu-mode` no longer offers a mode that does not exist.** Its refusal said
  "needs 0, 1, or 2", and `provision.ps1` described mode 2 as "try all". AppSandbox has only two
  modes and its API answers `gpuMode must be 0 (None) or 1 (Default GPU).` — on 0.1.8, which this
  host runs, as on 0.1.14, both read from its source. So a value Draugr invited came back as a plain
  400 from the daemon, three steps after it was typed. The flag now takes 0 or 1, and says so here
  rather than after the crossing to Windows.

- **`dr-layer --ram` and `--cores` refuse a value that is not a number.** `--disk-gb` and
  `--ssh-port` have always been checked here. These two were `provision`-only, where a wrong value
  cost one refusal from the API; they reach `layer.ps1` now, where a non-numeric value fails to bind
  and comes back as a message about a type rather than about a flag.

## [0.12.0] — 2026-11-29

### Added

- **`DRAUGR_AGENT_CONTINUE=true` resumes the last session, whatever the agent calls that.**
  `DRAUGR_AGENT_ARGS` holds the own flags of the agent, so a `--continue` in it is the spelling of
  Claude Code and a codex mound fails at every attach on it. One value in `~/.config/draugr/config`
  could not serve two agents. The new key holds the *intention*, and `lib/agents/<agent>.sh` holds
  the spelling: `--continue` for claude, and the `resume --last` subcommand for codex, which goes in
  front of `DRAUGR_AGENT_ARGS` because a subcommand after a flag is not accepted. Arguments that
  already begin with those words are not given them twice.

  For every other agent Draugr writes nothing and guesses nothing: a wrong guess reaches the agent
  as an unknown flag, or as a prompt the session then starts on. `dr-doctor` reports the key as
  inert for that agent and names `DRAUGR_AGENT_ARGS_<AGENT>` to write its own flag in. It is a
  true/false key, and `DRAUGR_AGENT_CONTINUE="--continue"` is a refusal rather than a quiet "no",
  because that value names the thing you want. The command line replaces the key exactly as it
  replaces `DRAUGR_AGENT_ARGS`, so `dr-go --bare` and `dr-go -- …` both still mean "not today", and
  a mound with no session to continue drops the argument for that one run as before.

- **`dr-doctor` says when the last start of the mound failed.** After a hard reset, the startup
  recovery of sandboxd opens the block images of a sandbox that still has a runtime record, and then
  cannot open them again to boot the VM. Every start returns `500 Internal Server Error: failed to
  start runtime`, and the cure is `sbx daemon stop`, after which any sbx command starts a new,
  detached daemon. Nothing in the state shows this: the daemon answers, `sbx ls` is correct, and the
  mound really is stopped, so only an actual start fails. `dr-up` already diagnoses it at the moment
  of the failure. `dr-doctor` now says it beforehand.

  Its line `mound last start` reads the last start of this mound out of the daemon log of sbx, where
  one entry carries the name of the sandbox, the status and the cause together. It warns only when
  that start failed **and nothing since says otherwise** — a later start of the same mound that
  worked, or a later start of the daemon, which is what the cure produces. A wedge you have already
  cured is therefore silent. It reports only for a stopped mound, and it never starts one to find
  out, for the reason `dr-status` does not either.

### Fixed

- **A copy inside Codex never reached the Windows clipboard.** `sbx` gives each mound a clipboard
  bridge through `WAYLAND_DISPLAY`, and Codex copies into it. The bridge accepts, so Codex reports
  a copy, but `sbx` sends nothing on while `clipboard.textCopy` is off, which is its default. A
  drag-select or Ctrl+Insert in Codex looked like a copy and left the clipboard as it was. Codex
  sessions now start with `WAYLAND_DISPLAY=none`: Codex finds no bridge, falls back to OSC 52, and
  Windows Terminal makes the copy. Codex calls it unconfirmed, because a terminal never answers.
  Tested on `sbx` 0.53.0 with Codex 0.171.0. The value comes from a new function of the agent
  modules, `dr_agent_session_env`, whose lines go into the attach rcfile before those of
  `DRAUGR_MODEL` and `DRAUGR_ENV`. Thus `DRAUGR_ENV="WAYLAND_DISPLAY=wayland-0"` gives the bridge
  back to a host that turned `clipboard.textCopy` on, and `dr-go` says that it replaced the value.
  `DRAUGR_ATTACH=sbx` now takes the rcfile path for Codex too, because plain `sbx run` has no
  rcfile and would drop the variable without a word. See
  [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#codex-says-it-copied-but-nothing-arrives-in-the-windows-clipboard).

- **`dr-merge` opened a text editor, on some merges and not others.** git asks for a commit message
  whenever a merge writes a commit, and a fast-forward writes none, which is why the editor appeared
  only sometimes. `dr-merge` is one verb with one job, and the message it asked you to write was the
  message git had already composed. It now passes `--no-edit`. `dr-merge --edit` still opens the
  editor: that flag already went through to `git merge`, and the default is no longer added on top
  of it.

- **`dr-status` asked for a merge that had already happened.** It printed `3 commit(s) delivered, not
  merged. Use dr-send --merge.`; you ran that command, it succeeded, and the screen did not change.
  It could not change. `dr-send --merge` merges `host/<branch>` **inside the mound** and wrote
  nothing in the host repository, so neither the count nor the state moved, and `dr-sync` repeated
  the same advice. This is the loop that `refs/draugr/sent/<branch>` was added to break, one step
  later, and the same user reported it a second time.

  `dr-send --merge` now records the merge in `refs/draugr/merged/<branch>`, and the send state has a
  third answer, `merged`. `dr-status` prints `delivered and merged into the mound. dr-sync refreshes
  this view.` — naming the one command that moves `<remote>/<branch>` — and `dr-sync` says the same
  rather than asking for another merge.

  `<remote>/<branch>` deliberately does not move. It is the only ref in the repository that reaches
  the fetched work of the agent, so moving it can leave those commits unreachable at the next `gc`.
  For the same reason `dr-send --merge` does not run `dr-sync` for you: that fetch can bring back
  commits you have not looked at, which is your choice and not a side effect of a send.

  The recorded commit is compared with the delivered one for **equality**, not ancestry, so a later
  `dr-send` asks for a merge again instead of counting as merged for ever.

### Security

Four findings from a review of the changes above, in the order they are worth reading.

- **`dr-doctor` advised a daemon restart for any failed start.** `sbx daemon stop` stops every
  running mound on the machine, and only one start failure is evidence that stopping it will help:
  the daemon holding the disk images of a mound open. The advice now follows the error. The one
  signature that earns it lives in `dr_sbx_disk_held`, and `dr-up` tests the same text with the same
  function, so the two commands cannot come to disagree about one error. Every other refused start
  is still reported, and points at `dr-up`, which prints the whole error and the remedy that fits
  it.

- **Log text from sandboxd reached the terminal unfiltered.** `dr-doctor` quoted the recorded start
  error, and `dr-up` printed the recorded log, both as the daemon wrote them. A control character
  there can move the cursor or add a line that reads as Draugr's own report, and truncating the
  quote does not remove one. Both now pass the text through `dr_text_printable`, which `dr-archive`
  already used for the same reason. The answer of `dr_sbx_last_start_failed` is one line, so an
  embedded newline becomes `?` as well. The signature above is ASCII, so the filter cannot hide it.

- **The merge receipt could name a commit the mound never received.** `dr-send` writes the sent mark
  from your branch on the host, *after* the mound has fetched, so a branch that moves in that window
  leaves the mark ahead of what the mound got. The receipt was copied from that mark, and
  `dr-status` would then report work as merged that is not in the mound. The receipt now records the
  commit the mound reports on `host/<branch>`, asked of the mound after the merge, and a question
  that gets no answer records nothing. `dr_send_state` compares the two refs for equality, so the
  same race now answers `unmerged` and asks for another `dr-send`, which is true.

- **The clipboard channel is now in the safety model.** `docs/SECURITY.md` describes it: `sbx` has a
  Wayland clipboard bridge whose settings are off by default, Draugr sets `WAYLAND_DISPLAY=none` for
  Codex so that a copy falls back to OSC 52, and the host terminal performs that copy. This opens
  nothing that `sbx` had closed — the bridge setting never governed the terminal, and an attach
  connects the agent's own pty to your terminal, so any process in any mound can emit that sequence
  whatever Draugr sets. What follows is still worth knowing: a mound can put text in your clipboard
  that you paste somewhere later, the control is the terminal's own, and the read direction has not
  been measured here.

## [0.11.0] — 2026-11-28

### Added

- **`dr-archive`: one project, one file, another machine.** Everything Draugr keeps for a project
  lives in four places on one host, and only the commits travel with a `git clone`. The data files
  are gitignored, the named kits are in a store shared by every repository, and the agent context
  is in a directory named after the **Windows path of the repo**, so a hand copy of it arrives
  under a name that is wrong on the other machine. "Put this project on my other machine" was four
  commands, two of which landed in the wrong place, with nothing to report what had been missed.

  `dr-archive export` writes a single `.tar.gz` with every path inside it relative: a git bundle of
  every branch, tag and `refs/draugr/**`, the `DRAUGR_DATA` files at their paths relative to the
  repository root, the context of **every** agent found under this repo's key, and the named kits.
  `info` reads its `MANIFEST` and extracts nothing, so an archive can be looked at before anybody
  decides to trust it. `verify` checks every hash in a staging copy. `import --into <dir>` clones
  the bundle and **re-keys** the rest to the layout of the target, which is the reason the command
  exists rather than a `tar` and a `cp`.

  It never talks to a mound. Export reads host state and import writes host state, so every
  crossing of the boundary stays in `dr-mem`, `dr-data` and `dr-send`, where it is already
  hardened. An archive carries no trust record, no credential and **not the bindings table**: that
  last one decides which port is opened into the importing machine, so carrying it would bind a
  name there to the number it meant here, which is the mistake `dr-name` exists to prevent.
  `MANIFEST` records what the source host bound, as text, for a person to read.

  On the way in it is treated as what it is, which is untrusted input from a machine this one has
  never met: a whitelist that passes only a plain file or a directory with a relative name, then
  extraction into a directory of its own with `--no-same-owner --no-same-permissions`, then
  `dr_incoming_validate_tree`, then the hashes **in both directions**. That last point was found by
  a probe rather than reasoned out: `sha256sum -c` answers for the files its list names and says
  nothing about the others, so a file *added* to an archive after its list was written passed it
  untouched, and the data leg of an import publishes by walking the tree rather than the list.
  The two sets now have to be equal, and the refusal names the files the list does not mention.

  Export refuses before it writes: unfetched commits or uncaptured agent context (naming `dr-sync`
  or `dr-mem export`), a credential among the data files by the same patterns `dr-scan` uses, and
  anything over [`DRAUGR_ARCHIVE_MAX`](docs/CONFIG.md#draugr_archive_max), default `2G`, measured
  before a byte is written. `--no-data` and `--max-size` are the two ways past it. The archive is
  built by appending each source from where it already is, so a large data set is read once and
  never copied into staging, and it carries no host identity: fixed owner, stable member order.
  `dr-doctor` reports `tar`, since `--sort=name` wants GNU tar 1.28 or newer.

  One ordering consequence, because it reads as a bug: after an import the configuration is
  untrusted by design, so nothing has read it, and the `@names` live in that file. `dr-name check`
  would therefore find no references and answer `0`. Reported as success that would be a lie at
  exactly the moment the checklist exists for, so import does not run it. It names `dr-trust` and
  then `dr-name check`, in that order.

- **`dr-name`, and `@name` in the keys that hold a host fact.** A committed `.draugr.conf` cannot
  know a host fact. `DRAUGR_HOST_PORTS="5432"` means "the project database" on the machine where
  somebody wrote it; on the next machine that key opens a hole from the mound to whatever is
  listening on 5432 *there*. The project asked for a meaning and Draugr applied a number, in
  silence. So a project can now name what it needs — `DRAUGR_HOST_PORTS="@db"`,
  `DRAUGR_MOUNTS="@plugins:ro"` — and each host says what the name means, in
  `~/.config/draugr/names`:

  ```
  port  db        5432
  path  plugins   /mnt/c/Code/agent-plugins
  ```

  `dr-name list`, `get`, `set`, `unset` and `check` manage that table, validating a value before
  recording it. `check` answers in the three codes of `dr-sync --check-only` — 0 every reference
  resolves, 1 one or more do not, 2 this is not a repository — so a script can ask. `dr-config`
  shows the name beside the value it produced and the line it came from, and `dr-doctor` reports
  the names a project needs with what they resolve to here, which is the fastest answer to "it
  worked on the other machine".

  The keys that take a name: `DRAUGR_HOST_PORTS`, `DRAUGR_PORTS`, `DRAUGR_MODEL_URL`,
  `DRAUGR_MOUNTS`, `DRAUGR_REQUIRES`, `DRAUGR_KIT_STORE`, `DRAUGR_MEM_STORE` and
  `DRAUGR_PLUGIN_STORE`. A reference fills one field of an item and must begin it, so `@web:5173`
  resolves only the host side of the pair and `@plugins:ro` keeps its mode. `DRAUGR_KIT` takes
  none, because `@` there already means an OCI digest; `DRAUGR_ENV` takes none, because its values
  are opaque pairs for the agent.

  **A name that this host does not bind is never answered with a guess.** The reference stays in
  the value as written, and the commands that would act on it stop — the same gate, with the same
  exemptions, as a configuration layer Draugr could not read, because both mean "Draugr does not
  know what you asked for". `dr-config`, `dr-trust` and `dr-name` are never stopped by it: they are
  the commands that explain and end that state.

  Nothing existing changes. A literal value is still a literal value, and `@name` is syntax that
  means something only where it resolves. Two details worth knowing in advance: the reference is a
  leading `@` and not `${db}`, because `.draugr.conf` is *sourced* and bash would expand `${db}`
  before Draugr saw it; and a path that holds a space can be bound but cannot travel through
  `DRAUGR_MOUNTS` or `DRAUGR_REQUIRES`, which are whitespace-separated lists — writing such a path
  there literally fails the same way today, in silence, and through a name it is a refusal that
  says why.

- **A C and C++ kit, `share/cpp-kit.example/`.** A schema-3 mixin that installs a native toolchain
  into a mound: GCC, Clang, LLD, Make, CMake, Ninja and pkg-config, from the apt repositories the
  base image already configures. Copy the directory to `.draugr/kits/cpp`, append that path to
  [`DRAUGR_KIT`](docs/CONFIG.md#draugr_kit), then run `dr-kit validate` and `dr-up`. An existing
  mound takes it with `dr-kit apply`. It ships under `share/` as an example, so it is copied into
  a project and never installed into the kit store that every repository shares. Its network allow
  is scoped to the install phase, so the kit opens nothing for the agent at runtime.

  The install list includes `libclang-rt-dev`. Testing the kit in a real mound is what found that:
  without that package Clang cannot link an AddressSanitizer, UndefinedBehaviorSanitizer or
  ThreadSanitizer build, because Debian ships those runtimes as a package of their own. GCC carries
  its own, so only Clang was affected.

  The README covers more than the toolchain: the portable CMake and CTest loop, what a UE 5.8 Linux
  build needs on this Debian 13 base, and which checks belong on a Windows host or a forge VM
  rather than in the mound.

### Fixed

- **`dr-status` said the clone did not have your uncommitted changes, when there was no clone.** The
  `tree` row added "The clone does not have them." to any count of uncommitted changes, whether the
  mound held a clone of the repository or the working tree itself, and whether a mound existed at
  all. It now says that only for a mound that really is a clone. For a repository with no mound yet
  it says "A new clone starts from committed work only.", which is the fact that matters before the
  first `dr-up`.

### Security

A review of the two changes made after 0.10.0 — `dr-name` and `dr-archive` — found twelve issues,
two of them high. All twelve are fixed here. **An archive from another machine, and a bindings
table, are both things that decide what this host does**, and neither was being treated that way
throughout.

The sentence this release deletes from `docs/SECURITY.md` is *"what it moves has been reviewed once
already"*. An archive never talks to a mound, so every crossing of the *mound* boundary stays in
`dr-mem`, `dr-data` and `dr-send` where it is hardened — and that is not the same claim.

- **An archive could write outside the directory it was imported into** (high). `mkdir -p` follows
  a link and so does `cp`, so with `out` in the target a link to somewhere else, the data leg
  created nothing, wrote through the link, and printed the path inside the repository in its
  receipt. The link did not have to be planted by hand: the clone that import performs checks out
  the branch the bundle carries, and a committed `out -> /etc` is a link in a target that was empty
  a second earlier. Import now descends into the target one component at a time and refuses to
  create or traverse a link, and it refuses to replace a file that is already there unless you pass
  `--force`. A file already there with the **same bytes** is not a replacement, which is the
  ordinary case of a data file that is tracked and therefore arrives twice. Runnable incoming names
  are reported, the way `dr-data pull` reports them. (`dr-data pull` was never exposed to this:
  rsync replaces a symlinked destination with a real directory. A `cp` loop has no such default.)

- **An archive could replace a kit that every other project on the host uses** (high). Import
  installed each kit it carried into `$DRAUGR_KIT_STORE` by name. That store is shared, a kit
  decides network policy and can carry install and startup commands, and the next `dr-up` of an
  unrelated project reads the store — so the archive's own configuration did not even have to be
  trusted for the replacement to take effect. Kits now land in `.draugr/imported/kits/` inside the
  target, which `git status` there shows you, and the receipt names them and what to run.
  `dr_kit_resolve` searches the repository before the store, so an imported kit is usable without
  touching anything shared.

- **Imported agent context could impersonate a local export.** `dr-mem` writes `.draugr-export`
  beside the context it exported, and `dr-mem import` reads a marker naming the current repository
  as proof that the content came from the agent of this project — which skips the "memory is
  instructions" question every other source gets. The test is a `grep` over the whole file, so an
  archive carrying its own marker needed no luck at all: it could hold a hundred candidate
  repository paths and one of them is the directory you imported into. Import now strips any such
  marker and writes one that says the context came from an archive. And **`dr-mem import
  --if-empty` restores only context this host exported**: that is the path `dr-up` takes
  automatically with `--yes`, where the question is already answered for you. Every store a
  `dr-mem export` wrote carries the marker that satisfies it, so no path that worked before stops.

- **An archive's hash list could direct the check at files of the host.** The names in `SHA256SUMS`
  are the archive's, and nothing tied them to the member names: one line reading
  `<64 hex>  /etc/shadow` made `sha256sum -c` open a file of the host with the permissions of the
  operator, so the answer depended on a file the archive did not carry, and a line naming a fifo
  blocked the check for as long as nobody wrote to it. The list is now parsed before it is used —
  64 lower-case hex digits, two spaces, one relative name, no duplicates — and it must name exactly
  the staged files, in both directions. Import also reads its `MANIFEST` from the verified staging
  tree instead of reopening the file it was given; that value decides the ref namespace.

- **Export could pack credentials and the git metadata of the host.** `DRAUGR_DATA` holds patterns,
  an item with no slash is not anchored, and the walk is recursive, so `DRAUGR_DATA="*"` reached the
  `.git` of the host and a repository with a nested checkout has more than one — and the
  `.git/config` of a checkout holds the remote URL, which is where a credential lives. Export now
  leaves git and Draugr metadata out of the data, as `dr-data` has done for every transfer since it
  was written, and **names what it left out**: a copy that quietly holds fewer files than the
  pattern asked for is a copy somebody believes is complete. The credential scan covers everything
  that gets packed — the data, the context, the kits and the plugin library — and not the data
  alone. What no name scan can see is the bundle: a secret removed from the working tree is still
  in the commit that added it, so `REPORT.md` and `docs/SECURITY.md` say so in words.

- **Inbound size limits ran after extraction had written the tree.** The inventory of a tar can be
  read without extracting it, so `DRAUGR_INCOMING_MAX_SIZE` and `DRAUGR_INCOMING_MAX_FILES` are now
  checked against the member headers first; `dr_incoming_within_limits` stays as the gate that
  measures what actually landed. Neither listing is held in a shell variable any more: a tar with
  ten million members is a few megabytes compressed, and `dr-archive info` extracts nothing and
  still reads the inventory. On the way out, the size estimate counts the named kits, which the
  packer appends and the estimate had been ignoring.

- **The archive was written with whatever the shell's umask left.** It now goes through a temporary
  file in the destination directory, mode `600` before a byte of it exists, renamed into place when
  it is complete: no partial archive under the final name, and no window at that name. A link at
  the output path is a refusal, and `--force` does not lift it — `--force` means "replace the
  archive that is there", not "write somewhere else". `-e` is false for a dangling link, so the
  overwrite test never saw one at all.

- **`dr-archive info` printed archive-chosen text straight to the terminal.** It exists to answer
  questions about a file nobody has decided to trust yet, so an escape sequence in a `MANIFEST`
  value could repaint the report it appeared in. Control characters in displayed values become
  question marks, bytes above `0x7f` are left alone so a name in any language stays readable, and
  every path in a suggested command is quoted. A project leaf that is not one path component is
  refused rather than spliced into a refspec.

- **`dr-name set` could write a second binding.** The table is one record per line and `set` wrote
  the value it was given, so a newline inside it bound a name nobody asked for — making a
  previously unbound port available to every project that already references that name — while the
  command reported success for the single binding requested. It takes a caller that gets its path
  from somewhere else, which is what automation is. A value holding a control character is now
  refused, by the one function both the writer and the reader use.

- **The bindings table lacked the safeguards of the trusted state it is.** It is replaced through a
  temporary file that is *created* rather than spelled — `names.tmp` was a name anything able to
  write that directory could plant in advance, as a link, after which the write landed where the
  link pointed and the mode was set there instead — the mode comes before the content, and
  `dr-name set` holds a lock across the whole read-modify-replace, because a rename makes each
  write whole but does not make two of them ordered. `dr-doctor` reports the protection of this file
  beside the trust file. The trust file had the same temporary-name defect and now shares the fix,
  because two copies of it would drift.

- **`dr-name check` reported success with a configuration layer skipped.** The references a project
  declares live in its `.draugr.conf`; untrusted, that file is not read, so the check saw no
  reference at all and said *every name this repo uses is bound*, with status `0` — the one case it
  exists for, reported as success to a reader and to whatever read the exit status. It now answers
  `2`, "could not find out". A definite problem still answers `1`.

- **Changing a host-port binding left the old access in force.** `dr-hostport <port>` cleans up the
  rules for the port it was *given*, which is right for the case it was written for: the address of
  this host changes at every boot and the port does not. A name changes the port. With `@db` moved
  from 5432 to 5433, the next `dr-up` opened 5433 and nothing looked at 5432 again, so the old
  service — or whatever later listened on that number — stayed reachable under a project file that
  still said `@db`. Withdrawing the binding altogether left the hole open the same way, and
  `dr-hostport --close 5432` then stopped at the configuration gate *about the name that was gone*:
  taking a binding away was the act that made revocation impossible.

  `dr-up` now makes one `dr-hostport --only` call with the whole of `DRAUGR_HOST_PORTS`, which
  opens what is named and closes what Draugr opened from this project's configuration and is not
  named now — the empty list included, since "this project asks for no host port" is an
  instruction. What Draugr opened is recorded per mound under `$DR_RUN_DIR`, so **a port you opened
  by hand is reported and never closed**: the shape of a rule says nothing about who asked for it.
  And an invocation that opens nothing is no longer stopped by the configuration gate, for the
  reason the gate already exempts the commands that only take away.

## [0.10.0] — 2026-11-26

### Added

- **`dr-doctor` now measures what a `0.0.0.0` bind inside WSL reaches, where three documents used
  to assert it.** `share/ollama-proxy` binds `0.0.0.0`, and its own header, its README and
  [SECURITY.md](docs/SECURITY.md) all stated flatly that nothing off the host could reach it. That
  holds for a WSL on NAT, which is the default, and it held here when it was measured: WSL 2.6.1,
  no `.wslconfig`, no portproxy rule, `eth0` on a NAT subnet behind the host. It is not a fact
  about every machine. `networkingMode=mirrored` makes the distro share the interfaces of the host,
  so the same bind answers the whole network, and a `netsh interface portproxy` rule forwards a
  port of the LAN in whatever the mode says. Both are the machine owner's settings, and Draugr can
  change neither.

  **It does not bind somewhere else instead.** A mound reaches that proxy from *outside* the
  distro, so a loopback bind would turn the feature off — and under mirrored networking an address
  of the distro *is* an address of the host, so narrowing the bind is not the fix it looks like.
  The change is detection and a report: a `WSL networking` section with two lines, the networking
  mode and the forwarding rules. No new configuration key, and nothing binds differently.

  Both lines follow the three-answer contract in [HACKING.md](docs/HACKING.md) — confined to this
  machine, also on your LAN, or **not established** — and the reassuring answer is never printed
  for something nobody measured. `consomme` reports as not established, because WSL falls back to
  it from a failed NAT, so it is only *probably* as confined as NAT. A `networkingMode` written in
  a section other than `[wsl2]` reports as not established too: the key shipped under
  `[experimental]` in WSL 2.0.0 and errors in the wild still name `experimental.networkingMode`, so
  ignoring one there is the single path that could print a false "not on your LAN". A value WSL
  itself does not recognise reports as confined, because Microsoft's documentation says such a
  value means NAT. The level follows what the project actually opens: with no `DRAUGR_HOST_PORTS`
  and no `DRAUGR_MODEL`, mirrored networking is a note and not a warning, because Draugr exposes
  nothing on such a machine, and a warning there is the false colour that teaches people to ignore
  the real one.

- **`DRAUGR_INCOMING_MAX_FILES` and `DRAUGR_INCOMING_MAX_SIZE`** — one ceiling for everything that
  arrives from a mound: a data pull, a memory export and a Codex plugin build. Defaults `100000`
  and `8G`; empty or `0` turns a check off; the size takes `K`, `M`, `G` and `T` and a bare number
  is bytes. See the entry under Fixed for what they do and what they do not: the bytes are already
  in the staging directory when a limit is applied, so this is a ceiling on what gets **published**
  into your repository, memory store and plugin library, and not a disk quota.

- **The `draugr` skill now answers "my work needs a credential."** Its who-does-what table had no
  row for a service login, so an agent that needed one looked, found nothing under `dr-*`, and
  named `sbx secret set github --sandbox <mound> -t "$(gh auth token)"`: the right mechanism with
  the widest possible key, and without the cost that the skill's own four-part rule asks for. The
  row is there now, and a section with it. **Never ask for a token to be pasted into the mound**,
  written to a file or put in `DRAUGR_ENV` — `sbx` keeps service credentials on the host and its
  proxy authenticates each request, so a credential inside a mound buys nothing and can leak.
  Scope a secret to one mound with `--sandbox` instead of globally. Offer the cheaper answer first:
  for a private repository the operator can clone it on the host and mount it read-only with
  `DRAUGR_MOUNTS=<path>:ro`, and then no credential exists near the agent at all. And if a token
  really is the answer, say what it costs — `gh auth token` is the whole account, read and write,
  on every repository the operator can reach, which is a password and not a key for one door. The
  section ends with the part no command can check: whatever the agent reads, the model provider
  reads, so for source under a licence the operator accepted, the agent asks before reading it.
  Nothing in `dr-*` changes. `sbx secret` stays a command the operator types, as
  [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) already says, and `dr-doctor` still reports only
  the agent's own credential, because that is the one Draugr needs to build a working mound.
  [SECURITY.md](docs/SECURITY.md) states the rule the skill follows from, under **The credential a
  mound never needs**: for a repository that is yours and for one that is not, the answer is the
  same read-only mount, so a mound never needs a credential of yours to *look* at something. That
  is not a new restriction. It is the boundary Draugr already draws — a clone to work in, the real
  repository read-only, a `git push` to `origin` that cannot work because that remote **is** the
  read-only mount, and everything leaving on the host where you read it first — said for
  credentials. The two things it does not cover are named there too: the agent's own sign-in, which
  is required and which the proxy holds on the host, and *writing* to a service, which is yours to
  do.

### Changed

- **The name Draugr derives for a mound is now lower case, and holds no `+`.** `C:\Code\MyApp` gave
  `draugr-MyApp` and now gives `draugr-myapp`. The reason is the first entry under Fixed below:
  `sbx` adds a kit to a mound without destroying it by committing an image called
  `sandboxes-swap/<sandbox>`, an image name takes neither a capital letter nor a `+`, and `sbx` has
  no rename — so the name a mound is born with decides, for its whole life, whether a kit can ever
  be added to it in place. The only place to prevent that is before the mound is built. Every other
  character is treated as before, and the name is still `draugr-<repo folder>`.

  **This renames the mounds of every repo whose folder has a capital in it.** It renames nothing in
  `sbx`: the mound you have keeps the name it was built with and goes on working. What changed is
  the name Draugr looks for, and Draugr knows about both. `dr-ls` marks either one as this repo's
  mound. `dr-up` refuses to build a second mound beside the one you have, rather than quietly
  leaving the old one holding its disk and the work inside it, and names both ways on: keep it by
  putting `DRAUGR_SANDBOX=draugr-MyApp` in `.draugr.conf`, or `dr-rm` it and `dr-up` again under the
  new name — after which `dr-kit apply` works on it. `dr-init` writes
  your own spelling into the free-text fields of the kit it generates, as before; only the `name:`
  field and the mound follow the derived spelling.

  `dr-rm <name>` now runs its tests for unfetched commits and unexported memory when that name is
  this repo's mound under either spelling. It could not before: with a name it kept no repo to
  compare against, and silently skipped both. With any other name it still skips them, for that
  same reason, which is why the refusal above names `dr-rm` and not `sbx rm`.

- **`DRAUGR_FORGE_NOSCAN` is now a declaration that `dr-forge init` checks, and no longer a change
  that Draugr makes.** `init` reads the Defender state of the guest and reports which of the
  declared paths are excluded and which are not; `*` now means "I have turned real-time protection
  off in the guest", and is checked the same way. A difference is not a failure. Nothing fails, and
  nothing is applied.

  The reason is measured, not caution. Defender's own signature for a real-time-protection-off
  command matches the **text** of that command, in any file, and does not care whether anything
  runs it: on this project it quarantined the session transcript of an agent that had merely
  **read** that part of the guest script — a data file that nothing executes. The signature is right
  about what the line does. A project that ships the line hands the same incident to everybody who
  clones it, and to every agent whose log or patch then quotes what it read. So the line is gone,
  and `tests/repo.bats` keeps it out of the whole repository, docs and comments included.

  **What you lose:** `init` no longer makes the change for you. `docs/CONFIG.md` now says how to
  make it in the guest, in Windows Security, which needs no command — and Tamper Protection refused
  the scripted change on Windows 11 anyway, while the call returned with no error. **What you gain:**
  a report that is true about the state, and a clone that does not trip the antivirus of the person
  who made it. Also measured on the way: a shell without administrator rights does not *fail* to
  read the exclusion list, it returns a message where a path belongs, so the check says that it
  could not read them instead of reporting every declared path as missing.

- **CI runs the action it was given, not whatever the name points at today.** Both jobs used
  `actions/checkout@v4`. A tag is a name its owner can repoint at any commit, so that line said
  "whatever is published under `v4` when this job runs" — and a job with `contents: read` on a
  public repository is still a place where somebody else's code executes against the checkout. It
  is now the commit of `v4.4.0`, with the version in a trailing comment for people. This changes
  nothing for anyone using Draugr; it changes what has to happen for Draugr's own CI to run
  something nobody read. The guest installers that fetch a current remote version are the other
  half of this, and are not done: they need a disposable VM to change safely.

### Fixed

- **The forge's automation installer ran a script it downloaded, and installed whatever two
  vendors published that morning.** `lib/forge/guest/install-automation.ps1` fetched
  `https://astral.sh/uv/install.ps1` and handed the text straight to `Invoke-Expression` inside the
  guest, with no version and no integrity test of any kind; separately it read AutoHotkey's
  `version.txt` and extracted whatever zip that named, also unchecked. Two base layers built from
  the same sources on two mornings could therefore hold different binaries — and the forge *seals*
  base layers and reuses them, so "the same layer" has to mean it.

  Both are pinned now, as `-UvVersion`/`-UvSha256` and `-AhkVersion`/`-AhkSha256`, downloaded
  through one `Get-PinnedFile` that hashes before anything is used, refuses on a mismatch and
  deletes the file — the shape [install-msys2.ps1](lib/forge/guest/install-msys2.ps1) and
  [install-vscode.ps1](lib/forge/guest/install-vscode.ps1) already used for their own artifacts.
  **Nothing in the repository executes downloaded text any more**, and uv comes from its release
  archive on `github.com`, which the base kit's allowlist already permits, so no policy changes.
  Each pinned hash was compared against the vendor's own published `.sha256` for that artifact.

  Three source guards in [tests/repo.bats](tests/repo.bats) keep it that way, because a decision
  that lives only in prose gets proposed again as a convenience: no `.ps1` may call
  `Invoke-Expression`, every guest installer that writes a download to disk must hash it, compare
  that hash with its pin and refuse, and `install-automation.ps1` must carry both halves of each
  pin with a full 64-character hash. The second guard's first draft asked only that a hash be
  *computed* — a mutation showed that a comparison deleted outright would have passed it, which is
  why it now reads the comparison and the refusal too. **Six mutations, all caught.**

  **Both pins are verified in a guest**, in a throwaway child of `layer-0`: each archive
  downloaded, each hash matched — uv at `14.9 MB`, the same 15,641,577 bytes measured on the host
  — and `uv 0.13.10` ran. The phase then reported `automation ok`.

  For anyone repeating it, because three separate things make a careless run prove nothing.
  `-VerifyOnly` proves nothing at all: the single `if (-not $VerifyOnly)` wraps the whole install
  section, so it never reaches a download. A plain child of `layer-0` proves nothing either —
  that layer already carries both tools, and the installer reports them present. And removing
  `%USERPROFILE%\.local\bin` is not enough on its own: the `windows-mcp-server` task starts at
  logon and holds `%APPDATA%\uv\tools\windows-mcp` open, so a later `uv tool install` fails with
  `Access is denied` two steps past anything this change touches. Stop that task and remove that
  directory too.

- **A memory export that a still-running Codex refused stayed undone, and the next failure was
  blamed on the agent.** A Codex project was left with `DRAUGR_STOP_ON_EXIT` and
  `DRAUGR_MEM_SYNC=auto`. The export at exit refused, correctly: `codex` still ran in the mound, 40
  idle minutes after its last commit. Codex can keep a process after its window closes ("Any running
  work continues"). The advice was "Leave the agent, then run: `dr-mem export`", and the user had
  already left it. A moment later the stop ended that process, so the databases were quiet. But
  nothing exported them, and the memory stayed in the only copy that `dr-rm` destroys.

  Three changes. `dr-mem export` exits **3** when the agent was still writing its context, and
  `dr-go` uses that answer: under `DRAUGR_STOP_ON_EXIT`, it runs the export again after the stop,
  then stops the mound again. Without the key, it no longer says "try again", because a retry fails
  in the same way while the agent runs. The Codex advice is now `dr-stop && dr-mem export`. That
  sequence was checked twice on the real mound. After a stop nothing writes, so each database and
  its WAL are one consistent pair, which is what the export copies. Both exports were complete, and
  `dr-mem diff` found the store and the mound the same.

  **The manual `dr-mem export` then failed with "could not locate the context of the agent".** The
  real cause was in sbx. It had lost the junction from its short state path
  (`C:\Temp\sboxd-<hash>`) to its state directory, so every start of every mound failed with a 500.
  sbx said so on its stderr, and the quiet probe of `dr_agent_mem_init` dropped that stderr. The
  function now has the three answers of [HACKING.md](docs/HACKING.md). An unsupported layout is a
  `1`, and still says which layout. A probe with no answer is a `2`, and `dr-mem` then asks sbx once
  more and quotes its reply. The same function read its config probe by exit code, so an sbx failure
  there counted as "the default layout": a `2` that became a `0`. That probe now prints a word, which
  sbx cannot print. The sbx failure and its cure are in [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
  under "sbx cannot find its own files". The cure deletes only a plain directory, after a look
  inside, and never deletes through the junction.

  **`dr-doctor` now checks that junction: the `sbx state alias` line.** Where sbx puts it is not
  documented, and on the machine measured TEMP, TMP and `C:\Temp` were one directory, so a guessed
  location would report "missing" on a healthy machine. The daemon names the alias in ordinary log
  lines at each start, so `dr_sbx_state_alias` reads the last mention from `daemon.log`. WSL shows
  a junction as a symlink to its target, so the check needs no call to Windows. Three answers: a
  junction to this state, or nothing there while the daemon is stopped, is fine. A plain directory,
  a link elsewhere, or nothing there while the daemon runs is a failure, with the path in the fix.
  A log that names no alias is a note, never a tick. The alias is read before the daemon line is
  printed. Thus a daemon that the alias stops is sent to the alias, and not to the Hypervisor
  Platform advice. The fixes delete with `rm` from WSL, and that was measured on throwaway
  junctions: `rm` of a junction removes only the junction, and `rm -r` of a directory that holds
  one leaves its target intact. Ten mutations, run in a clone and not in the live tree, and each one
  turned a test red. On the real machine the line reads `C:\Temp\sboxd-933c2433, a junction to its
  state`.

  Mutation-tested: twelve mutations of the new code and of its mock lever, and each one turned a
  test red. The new lever is `DR_MOCK_AGENT_UNTIL_STOP`: with it, the agent of the pgrep mock ends at
  the first `stop`, as each process in a real mound does.

- **Two refusals in `dr-mem` named a cause nobody had measured.** On export, the agent module
  reports why it would not copy — "codex runs in `<mound>`. Its databases cannot be copied safely
  while it writes them" — and then the caller added a line of its own: "Is the mound running?
  `dr-status`". That hint is right for a mound that never answered and wrong for every other case,
  and it arrived directly under proof that the mound *had* answered, as the last thing the reader
  sees. On import, a probe that could not *tell* whether the context was in use was announced as
  "the context of the agent is in use", which sends you to close an agent that may not be running.

  The probes always had three answers — `0` safe, `1` definitely not, `2` could not find out — and
  the callers had been throwing two of them away. Now `dr_agent_mem_pack` carries the same three
  answers (and a step of the copy that does not answer is a `2`, because the mound and not the
  agent is what to look at), both agent modules propagate with `|| return $?` instead of
  `|| return 1`, and each refusal in `dr-mem` says only what was measured: on a `1`, that the lines
  above say why; on a `2`, that a step did not answer and the mound is worth a look.

  **None of this changes whether a command succeeds.** Both non-zero answers refuse, before and
  after. What changes is the sentence you act on — which is why it was mutation-tested rather than
  eyeballed: nine mutations, each seen to fail first, and a test that asserted only "the command
  refused" would have passed under every one of them.

  The rule is now written down as **"Pattern: a reporter with three answers"** in
  [HACKING.md](docs/HACKING.md), with the list of reporters that follow it, `bin/dr-status` as the
  model consumer, `bin/dr-rm` and `bin/dr-up` as the ones that also name a status they do not
  recognise, and the two mock levers (`DR_MOCK_AGENT_RUNNING`, `DR_MOCK_PGREP_BROKEN`) that make
  both non-zero answers the test's to choose. `lib/agents/default.sh` says why it is exempt: its
  answers are fixed because the agent has no memory support, so nothing there can go unanswered.

- **Three channels brought bytes out of a mound, and each one decided for itself what was allowed
  to stay.** `dr-data pull` (rsync), `dr-mem export` (`sbx cp`) and the Codex plugin build
  (`sbx cp` from a build mound) all write host files with content the agent produced, and all three
  did the same steps in their own order with their own gaps: none of them had any limit at all, and
  only the plugin build asked whether the place it was publishing to was the place it named. The
  security review calls this one defect — *hardening 1* — and asks for one quarantine that owns the
  whole transaction.

  **Draugr shares every step that decides, and leaves each channel its own transfer.** The three
  transfers genuinely differ, so one owning function would have needed a callback for the only part
  that is not shared, and three readable flows would have become one indirect one. What is shared
  now is the whole of the decision: a host-owned staging directory outside the repository, a shape
  test (no link, no device, no socket, no fifo, no control character or backslash in a name), a
  size test, a destination test, and a publication that is a rename and never a write in place.
  `docs/SECURITY.md` states the sequence, and `docs/HACKING.md` states it for whoever adds a fourth
  channel.

  **What this catches that nothing caught before.** A memory store whose `memory/` is a symlink out
  of the store published the agent's context wherever that link pointed, and printed the store's
  own path in the receipt afterwards; so did a store that was itself a link, because the old
  containment test compared names and a name cannot see a link. Both are now a refusal that names
  the entry and leaves the store untouched. And nothing in any of the three channels had an upper
  bound of any kind.

  **What a limit here does not do**, said plainly because the review's word is "quota": in all
  three channels the bytes are already on this disk when the limit is applied — a staged pull
  transfers first on purpose, so that the tree that was reviewed is the tree that is published, and
  `sbx cp` has no cap of its own either. The limit is a ceiling on what reaches the things that
  outlive the command, and a refused transfer leaves its bytes in the staging directory for the
  trap to remove.

  **`dr-data pull` takes one of the shared steps and states in its own code why it leaves three**,
  which is the point of a shared checklist rather than a shared owner: it publishes by merging into
  the working tree instead of replacing a directory, so the repository *is* the root and each name
  is judged component by component instead; and its shape test is its own because it reports every
  entry it refuses rather than stopping at the first, which is what makes the review worth reading.
  Measured with rsync 3.2.7 while deciding that: publishing a staged `data/out.txt` onto a working
  tree where `data` is a symlink out of the tree replaces that link with a real directory and
  leaves the outside file untouched, and the same holds for a symlinked file. The one flag that
  reverses it, `--keep-dirlinks`, is now kept out of the command by `tests/data.bats`.

  Internal, for anyone reading the source: `dr_mem_validate_tree` is now
  `dr_incoming_validate_tree`. The old name said `mem` while the plugin build already used it, and
  a name that is wrong is an invitation for a fourth caller to write its own copy.
The next ten entries come from a security review of 0.9.0. They are one defect in different
places: **an error was turned into a reassuring answer.** A probe that failed, a listing that could
not be read, a removal that was refused — each of them arrived at the code that had to decide as
"nothing is wrong", and the decision then went the unsafe way. Where the honest answer is "I cannot
tell", these now say so and stop, rather than guessing in the direction that destroys or permits.

- **`dr-scan` could report a clean repository while a credential sat in it.** `DRAUGR_SCAN_PATTERNS`
  was expanded unquoted, so each pattern went through **pathname expansion** against the directory
  the command happened to run in before it was ever used as a pattern. With a `visible.key` next to
  it, `*.key` became the single word `visible.key`, every candidate was then compared with that one
  name, and a `nested/hidden.key` was never reported — `DRAUGR_SCAN_FAIL=block` exited 0. The
  patterns are now split with `read -ra`, which does no pathname expansion. Separately, the file
  listing discarded git's failure (`2>/dev/null || true`), so a git that could not read the
  repository produced an empty candidate list and the same clean report; it is now a refusal, and
  the listing is NUL-delimited so that a name holding a newline cannot slip past either.

- **`dr-hostport --close` could report a port closed while the rule was still in force.** The
  counter was raised beside the warning, whatever `sbx policy rm` answered, so a failed removal
  still ended in `closed host port 8080 … (1 rule(s))` and exit 0. "Closed" is a security claim, so
  it is now made only about rules that are gone: failures are counted apart, named, and carried out
  in the exit status. The refresh path claimed the same thing about replaced rules, and now refuses
  rather than adding a new rule beside an old one it could not remove. A rule listing that fails is
  no longer read as "no rules".

- **An unreachable sandboxd read as "the mound exists".** `dr_sandbox_state` dies with a diagnostic
  when it cannot reach the daemon, but that death ends only the subshell of
  `[ "$(dr_sandbox_state …)" != absent ]`, and the empty output then differs from `absent`. `set -e`
  cannot catch it: the `[` succeeds, and bash suppresses errexit inside a function called in an `&&`
  or `||` list, which is how most callers call `dr_sandbox_exists`. `dr-rm` had the same line
  guarding its **destroy** path, so a mound whose state nobody had established could be handed to
  `sbx rm`. Both now test the probe's result explicitly and stop.

- **A failed `sbx ls` could delete the record that a shared resource was in use, and then stop it.**
  `dr_dep_prune` and `dr_dep_claims` read the running sandboxes with `|| true`, so a failed query
  became "nothing runs": every claim past its grace time looked stale, pruning deleted the claims of
  mounds that were running, and the warden then saw an unused resource and stopped it. Both now
  return 2 and change nothing when they cannot tell. `dr_dep_claim_valid` takes the running list as
  a required argument and only ever answers yes or no — the question of an unreachable daemon
  belongs to the callers, which are the only place that can tell "nothing runs" from "I could not
  ask". The warden treats unknown as "not idle" instead of starting the idle clock, and a stop that
  fails is reported instead of being discarded behind a successful exit. An exclusive claim refuses
  while a rival holder cannot be ruled out, which is the entire purpose of that key; it used to read
  the claims through a pipe into `head`, which replaced the status with head's. `dr-forge` asked
  "does another project use this VM?" the same way, before stopping, deleting and rolling back a
  shared VM, so "I could not tell" and "nobody" produced the same silence; all four sites now ask.
  `dr-doctor` and `dr-dep status` said `0 claim(s)` for the same reason and now say `unknown`.

- **`dr-rm` and `dr-up --recreate` could destroy a mound whose contents nobody had been able to
  read.** Both ask three questions before they destroy anything: are there commits you never
  fetched, memory the agent wrote that was never exported, and hosts you opened by hand that no kit
  declares. Each question has a third answer — "I could not reach the mound" — and that answer used
  to print a warning and then ask whether to go ahead anyway. That question was worth nothing: it
  asked you to agree to a destruction without the one fact it exists to supply, in the one case
  where nobody can recover that fact afterwards. Both commands now refuse, and name `--force` as
  the way to say "destroy it without knowing". `--yes` answers the question and has never answered
  these three; that is unchanged. A status that neither command knows is treated as unknown too, so
  a new one cannot become silence.

  The third question had the same defect one level further down, and in a worse form.
  `dr_policy_adhoc` piped `sbx` into `jq` into `sort`, and a pipeline reports the status of its
  **last** command — `sort` is content with nothing. A daemon that could not answer therefore
  produced an empty list, which reads as "nobody opened a host here", and the guard whose only
  purpose is to protect that list found nothing to protect, at the one moment where those rules are
  about to be destroyed with the mound. `dr-kit adopt` read the same list and reported `nothing to
  adopt. The kit already declares all hosts that you opened.` — and the step after that sentence is
  the recreate that discards them. `mapfile -t … < <(…)` hid the failure at all three call sites,
  because `mapfile` reports its own status, and an input that ended early is a success to it.

- **The forge control plane read "I could not ask the daemon" as "the VM is not running".** Four
  scripts carried a copy of the same two-answer test — `try { return [bool](Asb GET
  "/vms/$Vm").running } catch { return $false }` — which answers "it does not run" to a stopped VM,
  to a VM that was never registered, and to a daemon that could not be reached. The waits are built
  on it, so a **timeout returned true**: `dr-forge down` reported `clean shutdown complete` for a
  guest it had lost sight of, and `snap.ps1` went on to freeze a disk that nothing had confirmed was
  idle. `dr-forge rm` was the worst of them. Its proof after the delete was `try { Asb GET } catch {
  $still = $false }`, so a timeout, a 500 or an expired token all read as "the VM is gone": it
  printed `phase=gone` and cleared the pinned host key of a machine that may still have been
  registered. `dr-forge daemon` had the same defect one level up, where a failed `GET /vms` became an
  empty list: `status` said `no VM runs, so the daemon can stop directly`, and the per-VM wait in
  `stop` counted a guest that was missing from a listing it could not read as one that had shut
  down — which is how a daemon stops under a running guest and leaves a dirty disk.

  There are four answers now, in `lib/forge/vmstate.ps1`: running, stopped, absent, **unknown**. The
  waits report the state they ended on instead of a boolean, so "it still runs" and "the daemon went
  quiet" are different messages with different fixes. And **absent is confirmed, not assumed**: the
  API documents 404 as "unknown VM *or route*", so a route that moves in a later daemon would
  otherwise make every VM look deleted. A 404 about one VM is now checked against the list of VMs
  before anything acts on it.

- **`dr-forge init` could run a script that was already in the guest, and report its result as the
  phase's.** It copied each guest script to the fixed path `C:\Windows\Temp\<name>` and then ran
  that path — discarding the exit status of `scp`. Every run of every VM shares that path, so a copy
  that failed left whatever an earlier run had put there, and the stale script ran, succeeded and
  reported success for the phase that had just failed to arrive. One of those phases is the one that
  turns password logins off. The sibling in `lib/forge/provision.ps1` had already solved this, and
  the stronger version is now the only one: it is in `lib/forge/guestexec.ps1`, both callers use it,
  and the copy is checked before the run. It wraps the run in the guest's own `cmd.exe` with
  `if exist … else (exit /b 127)`, because `powershell -File <missing>` writes its complaint to
  stderr and **exits 0** — which is how a script that never ran used to look exactly like a phase
  that worked.

  **And each run now owns a directory in the guest, instead of sharing one fixed destination.**
  That fixed destination is the premise the whole defect rested on: `if exist` answers "is something
  there", never "is the **right** thing there". A run makes `C:\Windows\Temp\draugr-<id>\`, copies
  everything into it, and removes the whole directory afterwards — so the directory is empty until
  this run fills it, the 127 above becomes a true "my copy did not arrive", and a status check
  somebody forgets is no longer a stale file running under a name that looks right. It also replaces
  the hand-written list of eight fixed names that the cleanup deleted: a list is a second place to
  remember, and a file added to the copies and forgotten there stayed in the guest. All three
  scripts that put files into a guest — `init.ps1`, `provision.ps1` and `vm.ps1` — now stage this
  way, and `vm.ps1` loses the third copy of the `if exist` wrapper.

  **The three data files it copies in had the same defect, and two of them authorize a key.** The
  tunnel public key, the WSL public key and the Defender declaration go to fixed destinations in the
  same directory, and each copy's status was assigned to `$null`. So a failed copy left the `.pub`
  of an earlier run — or of another VM — in place, `install-tunnel-key.ps1` authorized **that** key
  with the permitopen, and the phase reported `permitopen set`. The wrapper above cannot catch this
  one: a data file is not run, it is read as an argument by a script that is. All three copies are
  now checked, and the phase that depends on one does not run when its copy failed.

- **`dr-forge init` reported success over a failed security phase.** Each phase wrote
  `FAILED (<rc>)` into its row and the script ended with `exit 0`, so the command answered
  `'<vm>' is set up. Re-running changes nothing, so it is safe to repeat` over a run in which the
  restricted tunnel key never arrived and the guest still offered password logins. The failures are collected
  now and decide the exit code (13, which `dr-forge` already turns into a refusal naming the
  detail). Tuning that a guest may refuse — the disk-churn phase, which `-NoTune` exists for — is
  not in that set, and a phase skipped because its input was not given is not a failure.

  The keys-only test in the same command was also weaker than it looked: it accepted any offered
  list without the word `password` in it, so a server still offering `keyboard-interactive` — the
  interactive path, where a Windows sshd password prompt comes back — passed. The test is now that
  **every** method offered is `publickey`, in `lib/forge/sshauth.ps1`. An empty list still proves
  nothing, which it must not: during the sshd restart the connection is refused and nothing at all
  is offered.

- **The guest's automation port could be left unprotected, and the check would print a warning.**
  Only an *answered* request marked that phase bad. A timeout, a 500 or a refused connection each
  printed a yellow `(expected 401)` and the run ended in `automation ready` — with the claim "only
  the token protects the desktop from all else that can reach the port" resting on a probe that
  never got an answer. The documented 401 is now required, and a second probe **with** the token
  must not be refused: a server that answers 401 to everybody — a different process on the port, a
  token file it cannot read, a half-written config — would otherwise prove its own security by being
  broken.

- **The guest installers judged themselves by the text they printed.** `install-base-tools.ps1`
  tested each tool by running `<tool> --version | head -1` and asking whether the first line was
  empty. For a tool that is not installed that line is `bash: line 1: git: command not found`, which
  is not empty — so it was printed in the column where a version belongs, in the rows that are not
  red, and a guest with no git at all passed. Presence is now a separate question, asked with
  `command -v`, whose answer cannot be confused with output; the version line is still printed, and
  a binary that is there and prints nothing is also a finding. (The exit status cannot do this job
  here: every one of those checks ends in a pipe, and a pipeline reports the status of its last
  stage, so `git --version | head -1` answers 0 for a git that does not exist.)

  The package installs in `install-base-tools.ps1` and `install-msys2.ps1` were the same shape:
  `pacman` output was grepped for the word `error`, the findings were printed in yellow, and then
  `done` was printed whatever had happened — including `124` from the `timeout` around it. Both now
  take the exit status and stop. The first of the two `pacman -Syu` passes is the exception, and the
  reason the loop exists: that pass can update pacman itself and stop, so it is allowed to end
  non-zero, and the second pass is the one that decides.

- `dr-kit apply` could never add a kit to a mound built from a **v3 kit**: it reported that the
  untouched kit had `changed after <mound> was built` and named `dr-up --recreate`, which destroys
  the clone and the home of the agent — the very loss the in-place path exists to avoid. Every
  mound on a current sbx is in that state, because v3 is what current sbx reads and v3 has no
  `name:` field. The record of a kit is `kit<TAB><ref><TAB><name><TAB><hash>`, so a kit with no
  name leaves two tabs together, and `IFS=$'\t' read -r ref name hash` does not read that line: a
  tab is IFS **whitespace**, so bash joins a run of tabs into one separator whatever `IFS` holds.
  The hash arrived as the name, the hash field was empty, and the comparison with the real hash
  could only fail. The format is unchanged and old records still read; what changed is the reader,
  now `dr_kit_stamp_split`, which splits with parameter expansion, takes exactly the first three
  fields, and refuses a line with fewer. A remote reference records no name either and was wrong
  the same way. No test saw any of it, because the kit every test built had a `name:`.

- `dr-kit apply` now refuses **before it touches the mound** when the name of that mound cannot be
  an image name, instead of letting sbx fail half way through. `sbx kit add` adds a kit in place by
  committing the container to an image called `sandboxes-swap/<sandbox>`, and an image name takes
  no capital letter, while the name Draugr derives keeps the case of the repo folder. So on
  `draugr-Draugr`, sbx first started the mound — which stops the agent — and only then answered
  `500 Internal Server Error: swap-image: commit original container: invalid reference format:
  repository name (sandboxes-swap/draugr-Draugr) must be lowercase` *(measured on sbx 0.53.0)*.
  The hint printed under it named the one cause Draugr knew, a sandbox older than kits, which was
  not this one; it now names both known causes. The new test runs after `apply` has decided that
  there is something to add, so a mound that needs nothing still hears `nothing to apply`, and it
  names the two ways on: `dr-up --recreate`, which keeps the name and can meet this again, or a
  lower-case `DRAUGR_SANDBOX`, after which kits add in place. sbx has no rename, so the name a
  mound is born with decides this for its whole life. A `+`, which a sandbox name may also hold,
  is refused the same way and for the same reason. `dr-up` reports a drifted kit by naming
  `dr-kit apply`; on a mound with such a name it now names `dr-up --recreate` instead, because
  `apply` there could only repeat this refusal.

The next entries come from the same review, and they are a different defect: **untrusted bytes
decided where the host writes.** A name chosen by a sandbox became a host path, and the host then
copied, published or deleted along it.

- **A mound could overwrite your `.git/config` through a `dr-data pull`.** The transfer excluded
  `.git` and `.draugr`, and the sender is a Linux filesystem where `.GIT` and `.git` are two
  directories, while the destination is a Windows drive — which Draugr requires — where they are
  one. Measured with rsync 3.2.7 on a real drive, with those excludes in force: a sender's
  `.GIT/hooks-marker` arrived as `.git/hooks-marker`. Worse, `GIT~1/config` **overwrote**
  `.git/config`: `GIT~1` is the 8.3 short name of `.git`, which this volume still generates
  (`dir /x` shows it for a directory made seconds earlier), and Win32 resolves the alias. That file
  decides what git runs for you — `core.sshCommand`, `core.fsmonitor`, every alias.

  The incoming-name check now works on each path component and refuses the names that resolve to
  something else: `.git` and `.draugr` in any case, their `~1` aliases, a trailing dot or space
  (Win32 strips both, so `report.` writes `report`), a backslash, and a colon. It still accepts
  `.gitignore`, `my.git/` and ordinary data. The rsync excludes carry the case variants too, as
  defence in depth, but the guarantee is the host-side refusal, which stops the whole transfer.
  Separately, `dr_data_exec_shaped` lowercases the name first: `payload.PS1` and `SETUP.CMD` used
  to arrive **without** the runnable-file question, on a destination that runs them.

- **`dr-data` transfers regular files and directories only.** `-a` includes `-l` and `-D`, so a
  symlink, device or socket crossed as itself. A symlink is a name that points anywhere, and it is
  what let two findings chain: ship `.draugr/tmp` as a link, and the next host command that writes
  through it writes elsewhere. `--no-links --no-devices --no-specials` turn the class off in both
  directions. Measured: rsync still exits **0** when it skips one, so the preview reads the skip
  from rsync's output rather than from the status.

- **A failed preview is no longer "nothing to pull".** The review that `dr-data status`, `diff` and
  `pull` share ran `rsync … 2>/dev/null | grep -v '/$' || true` — the status of *grep*, discarded.
  An unreachable mound, a refused ssh or a missing rsync inside produced an empty list, every
  caller read it as "this pull lands nothing", and the pull then ran **unreviewed**. The preview is
  captured with its status, each name carries a marker so that rsync's own remarks on stdout cannot
  be mistaken for file names, and a line that is not a name stops the pull.

- **Staging left the repository.** `dr-data diff` and `dr-mem export` staged through
  `.draugr/tmp/<pid>`: a path inside the checkout, which a mound with the repo bind-mounted can
  write, deleted and recreated on every run. A link in its place redirected both the deletion and
  everything staged afterwards. Staging is now `%LOCALAPPDATA%\Draugr\stage\stage.XXXXXXXX` —
  host-owned, outside every checkout, a random name created exclusively, refused if anything on the
  way is a link, and nothing deleted to make room. `DRAUGR_STAGE_ROOT` moves it. Nothing writes
  `.draugr/tmp` any more; `dr-init` keeps ignoring it so that a leftover from an older version does
  not block `dr-go`.

- **`dr-plugin clean` could delete outside the plugin store.** The keys of
  `installed_plugins.json` are written by a plugin build, which runs in a sandbox, and
  `<plugin>@<marketplace>` became `$SEED/cache/<marketplace>/<plugin>` with no check at all: an id
  of `x@../../..` selected a directory outside the store and the cleanup removed the version
  directories it found there. Identifiers are now validated where they are published *and* where
  they are used, and every deletion target must canonicalise to a strict descendant of the cache —
  which is what catches a link whose name is innocent. A plugin that records no version is left
  alone with a warning instead of being read as "keep nothing", which deleted every version it had.

- **The Codex plugin library is no longer built inside the build mound's workspace.** The host
  wrote `library.json`, `library.json.next` and every marketplace catalog into the directory it had
  just handed to a sandbox, then published that tree by renaming it. The review placed a link at
  `library.json.next` and watched the host's `jq` output land outside the build directory. The
  staging tree is now a directory no mound is given; the whole tree is validated — not only each
  exported package — the build mound is stopped before that judgement, and publication is a rename
  from host-owned state. A library copied in from a previous version is validated **before** the
  first host write into it, because `cp -a` keeps a link a link.

- **`dr-layer drop` is confined to the layer store.** `-Name` was a bare string: `drop` joined it
  to the root, accepted any directory that existed there, and removed it recursively, elevated. So
  `..\..\something` left the store and `.` selected the **root** — every layer in one call. A name
  is now one name, checked once for every verb that takes one; the directory must canonicalise to a
  strict descendant of the root with no junction or symlink on the way; and it must hold
  `disk.vhdx` and `layer.json`, so an ordinary directory is not mistaken for a layer. In `adopt`,
  the listing that decides whether the old VM folder still holds a disk now uses `-Force` (a hidden
  `.vhdx` was invisible) and keeps its errors: an enumeration that **failed** is no longer read as
  "no disks in there", which was the answer that led to the recursive delete. That delete also
  refuses outright when the folder is the layer root or holds it.

The last four come from the same review, and they are a third shape:
**something other than the fact decided a security question** — the
configuration instead of the mound, a warning instead of a refusal, a rule
instead of the result.

- **The bind-mount question was asked of the configuration, not of the mound.**
  `DRAUGR_CLONE` says what you want for the NEXT mound, and `dr-up` reuses the
  one you have — so a mound built with `DRAUGR_CLONE=false` keeps your working
  tree read-write after the key is set back to `true`, and `dr-go` attached to
  it with no prompt at all. A security review reproduced that with a recorded
  false setting, a current true setting and a pseudo-terminal.

  The key is the wrong source for a second reason, which this also closes: it
  lives in `.draugr.conf`, inside the repository — and in bind mode the agent
  can write that file. Editing it breaks the trust hash, the layer is then
  *skipped*, and the built-in default (`DRAUGR_CLONE=true`) applies, so the
  agent could remove its own warning by touching one file.
  `.draugr/create.applied` can be rewritten the same way, so neither of them is
  consulted here.

  `dr-go` now asks sandboxd about the mound that exists. Measured on sbx 0.53:
  `sbx inspect <name> --json` reports `host_mounts` as
  `{container_target, host_path, read_only}`, and a clone mound carries this
  repository **read-only** at `/run/sandbox/source` — which is what
  `sbx create --help` documents `--clone` to mean, "instead of bind-mounting
  the workspace". Only a confirmed clone is quiet: this repository mounted
  writable asks, and so does an answer in a shape Draugr does not recognise, or
  no answer at all. Both directions of the drift are named, and `dr-status`
  describes the mound rather than the key.

- **A configured kit that does not exist no longer creates the mound without
  it.** It warned and carried on, and what it left out is what was asked for: a
  kit is where a project's deny rules live, while the allow rules of the machine
  policy stay in force either way. So the mound came up *more open* than the
  configuration described, with one yellow line about it, and a script saw a
  successful create. It is now fatal, with no opt-out key, and the refusal names
  every missing kit at once rather than the first. The built-in default
  *location* is still silent: nobody asked for it, so a repo with no kit there
  is an ordinary repo. The refusal comes before the `--recreate` removal, so a
  typo can never leave you unable to remove the mound that the typo built, and
  `dr-rm` resolves no kits at all.

- **`create-add-all` could commit a credential when a `.gitignore` already
  existed.** The credential rules were written only when there was no
  `.gitignore` at all, so one ordinary pre-existing ignore file — a single
  `*.log` is enough — skipped every rule, and the `git add -A` then committed
  the `private.key` beside it. In history it is also invisible to `dr-scan` for
  ever, because that scan reports untracked files only.

  The rules are now **appended** in a marked block at the end of the file, so
  your own lines are neither rewritten nor reordered, and the credential
  patterns win over an earlier negation without touching it. And because a rule
  is only a claim about what git will do, the **index** is checked before the
  commit with the same predicate `dr-scan` uses: a match is unstaged, named,
  added to the block, and the commit goes ahead without it. The file stays on
  disk, untracked, where `dr-scan` reports it. That predicate is now one
  function, so the two answers cannot drift apart.

- **`dr-layer adopt` removed the old VM folder whole.** "The disk is gone" is
  not "nothing here matters": a note or a build output beside the VM went with
  the folder, unnamed. The folder is now removed only when everything in it is
  on the allowlist of what AppSandbox leaves — `snapshots`, `vm.vmgs`,
  `vm.vmrs`, `vm_state.json` — and anything else is named instead. The leftover
  check also covers `.avhdx`: a checkpoint disk is a disk, and `-Filter *.vhdx`
  does not match one.

The last one is a fourth shape: **two processes read the same state before
either of them had written it.**

- **Two `dr-up`s started together could both take an exclusive dependency.** A claim was a read
  followed by a write with nothing in between, so two claimants that started at the same moment
  both listed the claim directory before either had written into it, both saw no owner, and both
  went on — which is the one outcome `DRAUGR_EXCLUSIVE=true` exists to prevent. The cleanup, the
  test for another holder and the write now happen under one lock on that resource: a directory
  that `mkdir` creates, because `mkdir` either creates it or fails and two processes cannot both
  create the same one. The loser reads the directory after the winner wrote into it, so it gets
  the refusal that names the winner. A **shared** claim takes the same lock, because its write is
  what an exclusive claimant tests against. Nothing held under the lock asks `sbx`: that answer is
  taken once, before the lock, and then serves both the cleanup and the test — which also ends the
  second listing a claim used to cost, and the moment of difference between the two. A lock left
  behind by a process that died is broken once it is older than the limit, and a lock whose age
  cannot be read is left alone, because breaking that one would put two claimants inside at once.

And a fifth: **a decision taken about one observation, applied to another.**

- **The review of a `dr-data pull` judged a forecast, and the pull then landed whatever the mound
  had by the time it ran.** A pull was two separate conversations with the sender: an
  `rsync --dry-run` produced the list that decided what to refuse and what to ask about, and a
  second rsync did the transfer. The mound keeps working in between, so a sender could show a tidy
  tree to the dry run and write something else afterwards. That is not a theoretical gap: the host
  name check is the only thing that refuses a name like `.git.`, because the exclusion rules are
  exact patterns that do not match it and a Windows drive resolves it to `.git`, whose `config`
  decides what git runs.

  A pull now transfers **once**, into the staging directory outside the checkout, and the review
  reads that tree — names from `find -print0`, and the type of each entry from a test on the entry
  rather than from a sentence rsync prints on stdout with a zero exit status. One refused name stops
  the whole pull and nothing is published; the files are removed with the staging directory. What is
  judged is what is published.

  Reading the names from a disk instead of from rsync's report also ends a second, quieter problem:
  `%n` is presentation output, and a name is not always what it prints as. Measured with rsync
  3.2.7, a newline in a name arrives as the four characters `\#012` and a backslash is itself
  escaped where the result would be ambiguous, while a tab is passed through as itself — so a review
  of that text reviews an encoding, and feeding it back to `--files-from` finds no such file. It was
  refused either way, because the escape introduces a backslash that the name rule already refuses,
  and that is now a test rather than a lucky accident.

  **It is not slower.** Both legs hard-link instead of copying: an unchanged file is linked from the
  repository into the staging tree on the way in, and a published file is a link to the staged one
  on the way out. Measured on one host with an ext4 sender and a `/mnt/c` repository, 128 MB of
  changed data takes 1130 ms this way against 1104 ms straight into the repository, and 128 MB of
  unchanged data costs 65 ms a leg. The links need the staging root and the repository on one
  volume, and they need `--no-perms`, because `/mnt/c` reports every file as 0777 whatever `--chmod`
  asked for and `--link-dest` links only a file that matches in full. `--chmod` therefore now goes
  to the mound only, where a mode is a mode; on a pull it changed nothing on disk and cost the link.

  `--delete` on a pull moved to the publication step, where the data filters come with it, so it
  removes data files the mound no longer has and cannot touch anything else. It is also now
  consistent with the review: it deletes against the tree you were shown. `dr-data status` still
  prints a dry run, and now says that it is a forecast.

- **`dr-mem export` now judges the tree that arrived, on the host.** Three things looked at an
  agent's memory before it reached your store, and all three ran *inside the mound*: the agent
  module refuses a link before it packs, it refuses an entry named `transcripts`, and the hash list
  the export is compared against is the one that module produced. They run with the mound's own
  `sh`, `find` and `cp`, on a filesystem the agent can write, so an agent that wants past them
  replaces a binary rather than defeating a check. And the comparison could not see the problem
  either way: it lists `-type f`, so a link, a fifo or a socket is absent from *both* sides of it
  and would travel into the store without being counted. The received tree is now validated here,
  by the same rule the import path applies in the other direction, before anything is published.

  Measured on sbx 0.53.0 in a disposable sandbox, nothing of that kind gets as far as the new check
  today: a link in a tree copied out of a mound makes extraction fail with "a required privilege is
  not held by the client" and status 1. That is `sbx`'s guarantee, not Draugr's, and `sbx` changed
  its mind about links once already between 0.37.1 and 0.53.0.

- **`dr-cp --verify` lists both sides after a copy and compares them.** In the other direction the
  same measurement is worse: a copy *into* a mound leaves a link out, keeps every other file, and
  exits **0**. The only trace is a line on stderr that nothing read. `--verify` takes a listing of
  the source before the copy and of the destination after it, and refuses if the sets of names and
  types differ, naming what is missing or extra. By name and type and never by size — `dr-cp
  out.log .` on a log the agent is still writing is a documented use of this command, and its size
  differs between the two listings by design. It is a flag rather than the default because two
  listings are two more conversations with the mound.

- **What `dr-cp` says about a link was wrong, and is now measured in both directions.** The comment
  and the warning both said that a copy "stops at the first link in the walk, drops everything after
  it, and exits 0". Measured on sbx 0.53.0 in a disposable sandbox, with the link first in the walk,
  last in the walk, and inside a subdirectory: **into** the mound the link is skipped, every other
  file arrives, and the status is 0; **out of** the mound extraction fails with status 1 after
  writing a part of the tree that is not predictable — one fixture arrived with all four of its
  regular files, one with a single file out of four, one with nothing. A fifo and a name holding a
  control character fail the same way with their own messages. `-L` changes nothing in the first
  direction, and in the second, on a tree that holds a link, it answers `500 Internal Server Error`
  and copies nothing at all — so the old advice to "copy the target of the link: `dr-cp -L …`" was
  pointing at a command that cannot do it. A copy *out* of the mound now gets its own warning, which
  it never had, and the one that fails says that part of the tree is already on your disk.

And a sixth, which is not an error turned into an answer but **a refusal turned into somebody
else's answer.**

- **A configuration Draugr could not read no longer runs quietly on other people's values.**
  Draugr executes a project configuration rather than parsing it, so it refuses to source one whose
  hash it does not know, and every command has always said so. What it did not say is what that
  means for the settings in the file. The run does not continue with *nothing*: it continues with
  the values of the layers below, which are not the safe values — they are somebody else's.

  Measured with a throwaway repo whose `.draugr.conf` asked for one mount, its own kit and
  `DRAUGR_EXCLUSIVE=true`, none of it trusted: what was in force was a **different** mount and a
  **different** kit from `~/.config/draugr/config`, and `false` from the built-in default. A
  different kit is a different set of network rules, and `dr-up` would have built that mound.

  So each command now names the settings in question, with the value in force and the layer it came
  from, and a command that would **act** on them stops and names `dr-trust`. The keys are the ones
  that decide what the mound may reach, what leaves your host and what Draugr refuses: the kit and
  the kit store, the clone mode, the mounts, the ports and host ports, `DRAUGR_ENV`, the model URL,
  `DRAUGR_EXCLUSIVE` and `DRAUGR_REQUIRES`, the three `DRAUGR_SCAN*` keys, `DRAUGR_DATA`,
  `DRAUGR_DATA_PUSH`, `DRAUGR_DATA_DELETE`, `DRAUGR_AGENT_ARGS` and `DRAUGR_FORGE_NOSCAN`. The file
  is read as text and never sourced: an assignment at the start of a line, with or without
  `export`. The `=` is part of that pattern, so `DRAUGR_DATA_CHMOD=` is not reported as
  `DRAUGR_DATA`.

  **Two kinds of command carry on instead,** and they carry on for different reasons. Those that
  only report — `dr-status`, `dr-log`, `dr-diff`, `dr-ls`, `dr-doctor`, and the query verbs of
  `dr-dep`, `dr-mem`, `dr-ports` and `dr-policy` — because a command you run to see the state has
  to work in the state you are looking at, or the way out is hidden behind the problem. And those
  that only take away: `dr-rm` and `dr-stop`, on the same reasoning as "fail on create, let destroy
  proceed" — refusing to remove a mound over an untrusted file would leave no way out but trusting
  it. `dr-up --recreate` is not one of those, because it builds a mound afterwards. `dr-config` and
  `dr-trust` are never stopped: one explains this situation and the other ends it.

  **This is new friction on a path you use,** and deliberately so: `dr-up`, `dr-go` and `dr-init`
  now stop after an edit to `.draugr.conf` instead of running with the previous layers' values.
  `dr-init` stops *before* it creates anything, so there is nothing half-made to clean up. One
  `dr-trust` ends it, and the edit you just made is the reason you wanted it to take effect.

- **`dr-layer thaw` and `dr-layer drop` could say "children none" about a layer that had one.** Both
  verbs refuse for a layer another layer differences from, because a write to the parent of a
  differencing child damages the child with no message anywhere in the stack — it shows up later as
  a guest that boots wrong. Both found children by **scanning**: the layer root of this run, every
  fixed drive's `ForgeLayers`, and each `VhdxPath` in `vms.cfg`. A scan is bounded by where it looks,
  and `dr-layer new --root <somewhere else> --keep-registered` leaves a child in none of those three.
  The verb then reported no children and proceeded.

  A parent cannot be asked for its children — `Get-VHD` exposes no such property, on either side of
  a chain *(measured)* — so `new` now records each edge as it makes it, in
  `%ProgramData%\Draugr\forge-parents.json`, and both verbs re-check every record that names the
  disk they were given. **A record is the pair `(parent path, chain id)`, because neither key is
  enough alone:** `ParentPath` is exact about which disk an edge points at and is a path, while
  `DiskIdentifier` identifies the *chain* — a parent, its child and its grandchild all report one
  value — and `Set-VHD -ParentPath -IgnoreIdMismatch` moves a child to another chain without
  updating it *(both measured)*. A child that still names the disk refuses the verb whatever its
  chain says; a disagreement about a chain elsewhere is reported loudly and refuses nothing; a child
  that cannot be read refuses, because "cannot be asked" is not "not a child". A store that could
  not be listed now refuses too, instead of contributing no candidates.

  **The file can only ever add a refusal.** Nothing in it authorises a delete, a write or a
  publication: `drop` still resolves what it removes from `-Name` and `-Root` through the same two
  checks. So a corrupt one stops both verbs — with a message that names it and says deleting it is
  safe, after which the scan runs as before — and `dr-layer list` prints it and its records without
  elevation. It is under `%ProgramData%` and not `%LOCALAPPDATA%` because `dr-layer` re-launches
  itself elevated, and over-the-shoulder elevation would otherwise split the record and the reader
  between two accounts' files.

- **`chmod 600` on the trust file was a claim nobody checked, and in one place it achieves nothing.**
  A line in `~/.config/draugr/trusted` tells Draugr to source a `.draugr.conf` without asking, and
  to source a file is to run it — so whatever can write that file decides what Draugr runs. The mode
  that is supposed to prevent that is **inert on a Windows drive** *(measured)*: under WSL 2 such a
  path is a 9p mount with no `metadata` option, where a file reports 777 before and after
  `chmod 600`, a directory stays 777 after `chmod 700`, and a file chmodded 644 is still executable
  to the kernel. It keeps what NTFS hands down from its parent instead — and a new file under
  `C:\Temp` inherits `Authenticated Users:(M)`, which is every authenticated account on the machine,
  with write *(measured)*.

  Draugr now **verifies instead of claiming**, and says so when the claim does not hold: `dr-trust`,
  and `dr-setup` for `~/.ssh/config` and the forge key. The test is on the **path** as well as the
  mode, because with `options = "metadata"` the mode reports 600 and still keeps nobody out — a
  Linux mode binds Linux processes while every Windows process reads the NTFS permissions. A
  symlinked `HOME` is resolved first, so a link onto a Windows drive is caught too. `dr-doctor`
  gains a standing **Trusted state** row, because that file is written rarely and the exposure
  lasts; it reports without touching the mode, since a command you run to look at the state may not
  change it.

  **Nothing moves, and the default was already right:** the WSL home is a Linux file system, where
  the mode is enforced and Windows cannot even read an ACL on the path. `DRAUGR_CONFIG_HOME` is the
  only thing that moves this state, and `docs/SECURITY.md` now names the locations that work.
  Your repository is unaffected: it must be on a Windows drive, and the configuration in it is
  trusted by the hash of its content, which no file system can weaken.

  **What it does not do is tighten the ACL for you.** That is the other reading of the review's
  "validate Windows ACLs", and it was declined deliberately: on Windows a permission that gets in
  the way is something the machine's owner resets in order to carry on, which makes it a poor place
  to rest a guarantee — and the file is on a Windows drive in the first place only because you
  pointed `DRAUGR_CONFIG_HOME` at one. So the cure Draugr names is a location, and the shell side
  calls no `icacls`, which `tests/repo.bats` now checks. The forge still sets the ACL that `ssh`
  refuses to work without; that is sshd's requirement and not a guarantee of Draugr's.

## [0.9.0] — 2026-11-15

### Added

- `dr-status` names the last commit: `last commit  a561d60 (re) created mounds, start at git HEAD`.
  Coming back to a project after a month, "where was I" is the first question, and a branch name
  does not answer it. It is the **host** revision, and that is a constraint rather than a
  preference: this command may not ask the mound, because a question starts a stopped one and a
  report must not act, so a mound's own tip is unknowable here. What the repository knows about the
  mound is `<remote>/<branch>`, true only as of the last `dr-sync`, and the `unmerged` and `unsent`
  rows already report that difference. The subject is the first line only and is cut to 80 columns,
  ending in one ellipsis so the row stays one terminal line and says that it was cut; a repository
  with no commit prints no row rather than an empty one.

### Changed

- The v3 kit template records what the two halves of a `network-policy@1` really do, because
  "the two phases are SEPARATE" read as symmetry and is not. Measured on sbx 0.53 with four
  one-command kits, each fetching one host during its install phase and recording the HTTP code:
  with no rule the install is refused (403); with a **runtime** allow alone both the install and
  the session reach it (200/200); with an **install** allow alone the install reaches it and the
  session is refused (200/403); and an install allow under a runtime deny is refused (403). So a
  runtime allow also covers the creation commands, an install allow never reaches the agent, and a
  deny closes both halves whatever the other says. Most kits therefore want `runtime:` and nothing
  else, and the `install:` example now says it is for a host the create needs and the agent must
  not have. The same measurement supports what `dr_kit_allow_list` already does, counting only
  runtime rules as the permissions a mound adopted. This came out of migrating a project kit, where
  the old wording produced one host listed in both halves and a comment asserting a mechanism that
  no one had tested.

### Fixed

- `dr-plugin kit` gives a v3 kit the same identity as a v2 one. The v3 branch wrote
  `schemaVersion`, `kind` and `capabilities` and nothing else, so the file carried no
  `displayName` and no `description`: `dr-kit` showed a bare directory name, and the file itself
  did not say that `dr-plugin` generated it or that editing it is pointless, which it is — the next
  `dr-plugin kit` overwrites it. `name` stays gone, since v3 has no slug field. The cause was a
  gap in the tests rather than in the thinking: `tests/mocks/sbx` reports no version unless
  `DR_MOCK_VERSION` asks it to, and `dr_sbx_v3` needs 0.51 or later, so every existing test of
  that verb exercised the v2 branch while the codex generator had a v3 test of its own all along.
  Three tests now cover the v3 branch, one of them asserting that both formats carry the same
  identity, and the mutation that forces `dr_sbx_v3` false — writing v2 where v3 belongs — fails
  all three. The first version of the identity test did not: the v2 file carries those same two
  fields, so it passed with the v3 branch disabled until it was pinned to `schemaVersion: "3"`.
- `dr-up` says so when git ignores neither stamp it writes. It puts `.draugr/create.applied`, and
  `.draugr/kit.applied` for a mound with kits, into your repository at every create. Both describe
  that checkout rather than the project, so `dr-init` gitignores them — but `dr-init` runs once, at
  the start, and a project set up before one of those entries joined its list never received it.
  The stamp then shows as an untracked file indefinitely, and with `DRAUGR_REQUIRE_CLEAN=true` it
  eventually refuses `dr-go` with a message about an uncommitted file rather than about a missing
  rule. A real project hit exactly that, two months after its kit was written, and the fix was one
  `dr-init` away in a command nobody had reason to re-run. The test is `??` from `git status` and
  nothing else, because that is the symptom itself: an ignored stamp is silent, and a stamp somebody
  chose to commit is a different matter that this must not nag about. It warns and changes nothing,
  since writing to your `.gitignore` is `dr-init`'s job and not that of the command which starts a
  mound.
- A created mound no longer looks behind the host repository. `draugr/<branch>` lives in your
  repository rather than in the mound, so removing a mound leaves it behind, and the new mound starts
  at your current commit while that ref still names the commit of the one that went. `dr-status`
  subtracted the two and reported your own commits as unsent, under advice to `dr-send` them into a
  mound that already had every one. A user asked why a mound recreated a minute earlier was five
  commits behind; `git ls-remote` showed the mound's `refs/heads/main` identical to the host's, and
  the ref underneath it dated from the day the first mound of that project was made, two and a half
  months earlier. `dr-up` now points that ref at HEAD after a create, which is where the new mound
  starts. It refuses to move a ref that holds commits HEAD does not have: those are the fetched and
  unmerged work of an agent, and that ref is the only thing in the repository that reaches them, so
  moving it would leave them to the next `gc`. It also creates no ref where none existed, since only
  `dr-sync` earns one and "never synced" is the honest screen, and it leaves a configured
  `DRAUGR_BRANCH` alone when that is not the checked-out branch, because then nothing here knows
  what the mound holds for it. The move carries a reflog message, so that the one line explaining a
  jump of months does not read as a blank between two `fetch --prune draugr` entries. Eight tests
  cover it, and six mutations of the fix were each caught by a named one.
- The `post-up` hook of the generated gateway no longer hangs `dr-up` for ever. It started tinyproxy
  with `pgrep -x tinyproxy >/dev/null || setsid tinyproxy … &`, which backgrounds a **list**: bash
  forks a subshell for it, that subshell waits for tinyproxy, and the `sbx exec` carrying the script
  waits for the subshell. Measured on sbx 0.53, three runs timed out at 45 s and 66 s, with the
  proxy already running and the work already done, while an `if` around a simple `setsid … &`
  answers in 1 s and stays idempotent. `tests/repo.bats` now refuses a backgrounded compound list
  in `bin/`, `lib/`, a shipped hook or a git hook. The first version of that guard missed the very
  line it was written for, because its character class could not cross the `&` in `2>&1`.
- A generated gateway can be created again on sbx 0.53. Its kit let apt use the `http://` sources of
  the image, while the machine-wide policy of a mound allows `**.debian.org:443` and no port 80, so
  the proxy answered every fetch with `403 Forbidden` and the create died — after the old mound had
  already been removed. The kit now rewrites both apt sources to `https://`, the port that policy
  already allows. A claude mound hides this, because the kit of that agent adds `debian.org:80` for
  itself; the shell image behind a gateway has no such kit. Three hosts also had to leave the deny
  list of that kit: `**.debian.org`, `debian.org` and `dhi.io`. A deny beats an allow and carries no
  port, so a denied `**.debian.org` closes 443 as well, and on sbx 0.37.1 the same deny left the
  install phase alone while 0.53 applies it there too. `dhi.io` is the apt repository of the Docker
  Hardened Images, and the base image is one of them: deleting its source file to keep the deny made
  apt resolve against plain Debian, remove the hardened base of the image (`Removing python-3.14 …`)
  and fail both installs anyway. So the kit keeps that source, over https, and creates an `adm`
  group before it installs, because the postinst of tinyproxy chowns its log directory to
  `tinyproxy:adm` and this image ships no such group. The deny list says at both places why each
  host is missing and when to put it back.
- `share/gateway.example/kits/base/spec.yaml` is v3. Its two neighbours were migrated and it was
  not, so `dr-forge gateway` wrote a v2 kit into every new gateway, and sbx 0.53 refuses such a kit
  at create. `tests/repo.bats` now asserts that every gateway kit Draugr ships is v3, and that the
  `kit.example` and `kit-v3.example` pair keeps its deliberate v2 and v3 split, so a migration
  cannot skip one again. Each of the three gateway kit templates also says where the file comes
  from, and that the copy inside a gateway needs no saving.
- The release check in `tests/docs.bats` compares `DRAUGR_VERSION` with the newest released heading
  in this file. It used to ask whether that version appears anywhere in the file, which every past
  release answers, so the check could not fail in the one case it existed for: 0.8.0 was released
  and tagged with the constant still reading 0.7.0, and the test passed on the heading of 0.7.0. A
  run against that exact mistake confirms both halves. The old form answers `ok`, and the new one
  fails and prints `CHANGELOG says 0.8.0, lib/common.sh says 0.7.0`. It catches a bump with no
  heading as well, and `[Unreleased]` is skipped because work in progress is not a release.

## [0.8.0] — 2026-11-14

### Added

- Native Codex plugin management through the existing `dr-plugin` verbs. Agent-specific builds
  publish local marketplaces, generate install kits, retain rollback copies, and apply plugin
  switches at attach without copying host authentication or native configuration.
- Codex local/custom providers through `DRAUGR_MODEL`, using Responses and invocation-only
  configuration in both attach transports. sbx 0.53 or later is required to avoid its older cloud
  fallback bug. A separate fast model remains unsupported and produces a warning.
- Codex resume-last fallback on known absence, preserving native model/config arguments, explicit
  sessions, changed scope, and unknown probes. Public agent support and recovery documentation.
- `dr-mem` carries the conversation of Claude Code, and not only its memory.
  `DRAUGR_MEM_TRANSCRIPTS` selects how much: `off`, `newest` (the default) or `all`. `newest` is the transcript that
  `--continue` reads, so a recreate no longer loses the conversation. The two differ in size by
  three orders of magnitude: in this project the memory is 184 KB and one transcript is 180 MB,
  which is why the amount is a choice and not a fixed answer.
- Each export says how much it moved, names where the conversation now is on the host, and prints
  the command that deletes it again. Every agent can answer that through a new module function,
  `dr_agent_mem_transcript_paths`.
- `dr-doctor` reports the shared skills store: how many entries it holds, whether a change to it
  was never reviewed, and how many of the skills that Draugr ships are installed. The first is a
  warning, because every mound on the machine reads that store. The second is a new third level of
  report, a note, which counts toward no verdict and is hidden by `--quiet`: Draugr never installs
  those skills on its own, so a machine without them has made a choice and not a mistake.
- Three more skills in `share/skills/`, so that an agent inside a mound knows the shape of its own
  situation instead of guessing it: `draugr` (where it is, what only the operator can change, and
  how to ask), `draugr-handoff` (work, files and ports across the boundary, and why a push cannot
  work) and `draugr-recreate` (what a rebuild destroys, and the order that saves it first). Each one
  states what was measured rather than what seems likely. `dr-skills install` picks up every
  directory under `share/skills/`, so it needs no change, and its question now lists the whole set.
- `dr-up` installs `rsync` in every mound it creates. The base image of sbx carries none, measured
  in a claude mound on 0.53, and `dr-data` runs one rsync across the ssh, so the far end needs the
  same tool. A new mound therefore arrived with half of the data channel missing, and nothing said
  so until the first transfer failed. A mound that already has rsync is left alone, so the usual
  case costs one probe and no network. A mound built before this is given one at its next `dr-up`,
  but only where `DRAUGR_DATA` says the project uses the channel, so that nobody else pays for a
  probe. An install that cannot work is a warning, not a failure: a mound with no rsync still
  serves the agent, git and `dr-cp`, and `dr-data` refuses with the command to run by hand.
  Measured against a real mound on sbx 0.53: the `dr-up` that installed it took 9 seconds in all,
  rsync 3.5.0 arrived, and the next `dr-up` printed nothing, because the probe found it. A create
  needed two more things, and a live create found both. The kit of the agent fetches the apt package
  list **in the background** as the mound starts, so the first attempt had no list to read and no
  entry in `/var/log/apt/history.log`, because it never began a transaction: Draugr fetches the list
  itself now. The second attempt then met `Could not get lock /var/lib/apt/lists/lock`, held by that
  same background job, which `DPkg::Lock::Timeout` does not cover, so the command retries for that
  message and for nothing else: a mound with no network still fails at once, with its own words. A
  failure prints the last lines of what apt said, which is how both causes were found at all.

### Changed

- Codex context snapshots include transcript directories, indexes, newer memories, and selected
  metadata/transcript databases with their WAL files. A quiet agent and stable copy are required;
  partial exports no longer replace a complete store. Imports preserve memory feature choices.
- Codex whole-home host imports are refused. Curated explicit sources are filtered before staging
  or upload, with links and unsafe files refused. Legacy exports get a completeness warning.
- New starter kits and Claude plugin kits select v3 on current sbx. Codex plugin kits use v3.
  Existing user kits are left for a reviewed migration.
- `dr-rm` and `dr-up --recreate` also refuse while a conversation was never exported. `--force` is
  unchanged.
- `dr-mem export` for Claude Code requires a quiet agent, with the three-answer contract that the
  Codex module already used: quiet, writing, or unknown, where unknown is never read as quiet. It
  matches no process name, and that is measured: in a mound the agent is the binary
  `~/.local/share/claude/versions/<version>`, so the name of the process is the version itself and
  `pgrep -x claude` finds nothing. Two signals replace it. The path of the executable says whether
  the AGENT runs, which is the same question `pgrep -x codex` answers for Codex; measured in a
  mound, a stand-in binary under that directory was found and a copy of it elsewhere was not. An
  open handle on the conversation says whether anything is writing, whoever it is, and that one
  does not depend on where the agent is installed. Hashes are compared around the copy for a
  writer that pauses between two probes.
- The `draugr-kit` skill no longer contradicts itself. It told the agent to run `sbx --version`,
  which is not installed in a mound, while its own body said so; and its rules still required the
  v2 spelling under a v3 heading. It now reads the format from the kit that the project already has,
  names both spellings side by side, and says that changing the schema version alone produces a kit
  that fails at create.
- The shared skills store is read-only in a mound that sbx 0.53 builds, measured for a claude mound
  and for a codex mound. The mode is fixed when the mound is created, so an upgrade alone changes
  nothing and an older mound keeps the writable store.
- The measurements that Draugr carried from sbx 0.37.1 were taken again on 0.53. Eight held. Two
  changed: `sbx cp` now stops at the first link in the tree, drops everything after it and still
  exits 0, where `-L` used to follow every link; and `kit add` accepts a kit with startup commands,
  which it used to refuse. One open question was answered: a kit still cannot fix the host port,
  because `create` refuses the `host-port@1` capability that `kit validate` accepts. See the table
  in [agent support](docs/AGENT-SUPPORT.md).
- `dr-mem export` compares the list it made inside the mound with what arrived in the store, and
  refuses before it rotates anything. `dr-cp` warns before it copies a host tree that holds a link.
  Both exist because of the `sbx cp` change above: the old failure was loud, and this one is a
  partial copy with a success message.
- The comments, messages and docs that arrived after the 0.7.0 review are now in Simple English too.
  The review covered 25 files. `docs/AGENT-SUPPORT.md` was a page of telegraphic notes, and is full
  sentences now. The messages of `dr-doctor`, `dr-go`, `dr-mem` and `dr-plugin` have new words, and
  so do the comments of both agent modules, the Codex plugin module and `lib/common.sh`. The
  behavior is the same, and every test assertion still matches. The British spellings that came in
  with the new code are American now, to match everything around them.

### Fixed
- The test suite runs inside a mound. Each mound command refuses a repo that is not under
  `/mnt/<letter>/`, and a mound has no `/mnt` at all, because its Windows drives are at `/c`. Thus
  about a hundred tests skipped in there, and `tests/codex.bats` reported 28 failures where every
  other suite skips. The harness makes the root for itself, with the two `sudo` commands that the CI
  workflow uses, and only when `IS_SANDBOX=1` says the machine is a disposable microVM. A new suite,
  `tests/harness.bats`, covers the parts that no host run can reach. Two more absences came out of
  the same run, both of them a tool that the base image of sbx leaves out, and neither of them
  anything that the suite is there to test:
  - **no `script`**, which gives `dr-go` and `dr-shell` the terminal they refuse to start without.
    That was 32 failures. `tests/pty_run.py` makes a pty with `python3`, which every place that
    runs the suite has, and `dr_pty` is now the single way the suite asks for one. Measured against
    the old way on the host: the same output, the same recorded argv, and both suites still green.
  - **no `rsync`**, which `DRAUGR_DATA` needs at both ends. That was 7 failures, and one test that
    passed on an empty list while asserting that `.git` must never travel. The eight tests that
    move a real tree now skip where there is no rsync, and say so. The CI workflow installs rsync
    by name as well, beside `bats`, `jq` and `python3`: the runner image has one, and a test that
    needs a tool should name it.

  A full run in a mound, from a cold mound with no `/mnt` at all, is now 1117 of 1117, with 18
  skips: the 10 for PowerShell that CI already allows, and the 8 for rsync.
- The README and the troubleshooting page said that `rsync` is in the claude image, that `dr-up`
  installs it at creation where it is missing, and that `tar` over ssh is the fallback. None of the
  three is true. A claude mound on sbx 0.53 has no `rsync`, no code in `bin/` or `lib/` installs
  one, and `dr-data` has no tar path at all. Both pages now say what is really there, and give the
  kit command, plus the `dr-shell` line that fixes a mound which is already running.
- Test fixtures beneath a checkout now stop Git discovery at their configured root. A plain
  directory fixture can no longer discover and write the enclosing real repository.
- Context checks and exports use the agent installed in the old mound during agent switching.
- Accept both sbx JSON listing envelopes and remove the obsolete plugin-builder `create -q` flag.
- Failed context probes cannot authorize an empty-target import or a successful empty export.
- `dr-go` refuses a mound that was built for another agent, instead of attaching into `bash: codex:
  command not found`. sbx installs the agent when it CREATES a sandbox, so a changed `DRAUGR_AGENT`
  never reaches a mound that already exists. The shell of the mound reported that, with a message
  which named neither the cause nor the cure, and only after the session looked as if it had
  started. `dr-go` now asks sbx which agent the sandbox holds, names both of them, and gives
  `dr-up --recreate` together with the way to use the agent that IS in there for one session. The
  answer comes from sbx and not from a probe of the PATH: a non-interactive shell reads a different
  PATH than the attach, so a probe can call a working agent missing. An sbx that does not report
  the field refuses nothing, because unknown must not stop a session that was about to work.
- `dr-send` names a ref the clone cannot read, instead of asking whether the mound is running. A
  `git fetch` reads every ref before it transfers anything, so one unreadable ref inside the clone
  stops the send although the commits, the mound and the mount are all fine. It arrived that way: a
  tag ref file left empty by a write that never finished, which git reports as a broken ref. The old
  message asked whether the mound ran and whether the clone belonged to the agent — both were true,
  and neither was the cure. It now lists every broken ref and gives the `rm` for the file, because
  `git update-ref -d` reads a ref before it deletes it and refuses one that is broken.

## [0.7.0] — 2026-11-09

### Added

- `dr-plugin skills` names the skills your plugins ship, and `dr-skills list` now names them too
  under a heading of their own. They load from the plugin and never from the shared store, so
  nothing previously said they existed — on this machine that was fifteen skills reported as one.
- `dr-plugin kit` writes the per-mound `claude plugin install` out as a composable kit, one per
  plugin so adding another is an append rather than an edit — the only change sbx can apply to a
  running mound. No version is pinned, so `dr-plugin update` needs no regeneration.

### Changed

- Every comment, user-facing message and document rewritten into Simple English: short sentences,
  plain words, and no idiom or possessive apostrophes, so that the source reads for people whose
  first language is not English. 140 files, and no behaviour change — every edit is prose inside a
  comment or inside a string literal, and the test assertions that match a rewritten message moved
  with it. This file is the one deliberate exception: its existing entries stay exactly as they
  were written, so the record of what shipped when is never re-worded after the fact.
- The comments, messages and docs that later commits added are now in Simple English too. The
  review covered 23 files. The messages of `dr-doctor`, `dr-go`, `dr-kit`, `dr-plugin`, `dr-send`
  and `dr-up` have new words, but the behavior is the same. The test assertions still match.
- Specific warnings about the importance of .gitignore
- `dr-plugin remove` says when a generated kit still installs the plugin it dropped. The kit is not
  deleted: one in your library may have been edited since it was generated.
- `dr-plugin` names each of its three slow steps as it reaches them — the library copy, the build
  mound, and the staging copy — instead of printing nothing for the first several seconds.

### Fixed
- A configured `--continue` no longer stops you entering a mound that was just created. Claude Code
  prints `No conversation found to continue` and **exits** when the project directory holds no
  transcript, so `DRAUGR_AGENT_ARGS="--continue"` turned every create and every `dr-up --recreate`
  into a session that ended before it began. `dr-mem` does not cover it either: the store carries
  the memory directory, never the transcripts beside it. `dr-go` now asks the mound whether there is
  a session to continue, drops the argument for that one run when there is none, and says what it
  dropped and where it came from. It drops nothing when the mound cannot answer, because losing a
  session that was there is worse than the refusal this replaces, and nothing at all for an agent
  whose session layout Draugr has not measured.

- `commands.install` on `sbx kit add` is measured now, and three places said the wrong thing about
  it. It DOES run when a kit is applied, so `dr-plugin kit` no longer hedges: `dr-kit apply`
  installs the plugin into the mound you are in. It also re-runs the install commands of **every**
  kit the mound already has, which `dr-kit apply` now warns about, because on a kit that runs
  `apt-get` or `uv pip` that is where the time goes. And `share/kit.example/spec.yaml` no longer
  says install "runs once, when the sandbox is created": that is false for any sandbox that later
  gets a kit added, so **install commands must be idempotent**. `sbx kit add` also refuses a kit
  declaring `commands.startup`, which is why the generated plugin kit has to stay install-only.
- `dr-doctor` says when a per-agent key has thrown away a project value. `DRAUGR_AGENT_ARGS_<AGENT>`
  replaces the general `DRAUGR_AGENT_ARGS` after the *whole* cascade, once `DRAUGR_AGENT` is known,
  so a key in `~/.config/draugr/config` beats one in the `.draugr.conf` of a project, against the
  usual order of the layers. Setting up the plugin seed that way disabled `--continue` in every
  repo on one machine, and nothing said so. The note names both values with both origins, and the
  append that keeps them both. It appears only when a non-empty general value was discarded.
- `dr-up` now says what sandboxd recorded when a START is refused, and not only when a create is.
  The start path printed "Look at: dr-ls". After a hard reset — when the startup recovery of
  sandboxd reopens the block images of a sandbox that still had a runtime record, and then cannot
  open them to boot it — the log named the cause nine times and none of it reached you. It names
  the daemon as the process that holds the disk, and `sbx daemon stop` as the cure. It never
  advises `sbx daemon start`, which runs in the foreground; any later sbx command starts a
  detached daemon.
- The reader of the sandboxd log now finds the causes that the VM supervisor nests inside its own
  entries. `sailor` writes JSON inside JSON, so its level and its error sit in an escaped string in
  `.msg` while the outer level of that entry is `INFO`. A filter on the outer level found only
  `endpoint not connected`, which is what happens *after* a VM fails to boot, and reporting it read
  as an answer. An entry with a `stage` — sbx reporting a failed create on purpose — still comes
  first, so the create path is unchanged.
- `dr_model_probe` read the refusal of an intercepting proxy as a live endpoint. Inside a mound
  every request carries `http_proxy`, and the gateway of sbx answers `403 Blocked by network
  policy` for an address it denies. 403 is not `000`, so the rule "any other code means something
  is there" turned a dead endpoint into `alive`, `dr_model_check` raised no refusal, and the agent
  attached to nothing and failed at its first prompt. A bare `DRAUGR_MODEL_URL` port is the address
  of this machine, and no route to your own machine goes through a proxy, so that case now bypasses
  it. A full URL still goes through the proxy, because that is how the endpoint of a company is
  reached — to bypass it there would report `dead` for an endpoint that works.
- `dr-sync` said "nothing new in the mound" directly above the list of what the agent had done on a
  branch you do not track. The count behind that line covers one branch, so it now names it:
  "nothing new on draugr/main". The list of untracked branches still warns rather than informs,
  which is the half of this that was already right.
- `dr-go` claimed the mound "still runs" and told you to `dr-stop` it. sandboxd stops a mound a
  short time after its last session disconnects, and leaving the agent *is* that disconnect, so the
  claim expired within the minute and the advice was to do by hand what the daemon had already
  done — you ran `dr-stop` and were told it was already stopped. It now says that the mound stops
  itself. `DRAUGR_STOP_ON_EXIT` is documented for what it really decides, *now* or *shortly*, with
  the grace period measured at 30 s on sbx 0.37.1 and marked as sbx's to change.
- `dr-send --merge` blamed the wrong branch. `git merge` applies to whatever is checked out in the
  clone, which an agent habitually moves off, and nothing here read it — so a refused fast-forward
  said "could not fast-forward the mound to host/main" one line after `dr-sync` had said
  `draugr/main` matched your branch. It now names the branch the mound is really on and gives both
  ways forward. A detached HEAD still falls through to the merge: there the question cannot be
  asked, and a refusal would be a guess.
- `dr-send` writes `refs/draugr/sent/<branch>` itself. Before, only the extra refspec of `dr-sync`
  wrote it, so the mark appeared only if you synced *after* you sent. In the ordinary order —
  collect the agent's work, then hand it yours — it was never written, and `dr-status` said
  "Use dr-send" for ever. That is the loop the mark was added to break.
- `dr-mem export` could copy Codex's sqlite databases while Codex was writing them, which can give
  a WAL pair that does not agree. The "is the agent running" probe asked `pgrep` and read every
  non-zero exit as "not running" — but `pgrep` exits 2 and 3 for its own errors, not only 1 for "no
  match", so a probe that could not answer became the safe answer. It now reports the three answers
  its own rule always named: quiet, running and unknown, and unknown does not permit the copy.
- `dr-plugin add` on an already-registered marketplace said "registered no new marketplace" and
  advised naming a bare plugin — which the next branch then refused for want of the very same
  missing name. It now names the marketplace the source is registered as, what is installed from it
  and whether it is enabled, and points at `dr-plugin update`; a bare plugin name is completed from
  the registry rather than refused.
- `dr-skills` loaded no configuration at all. It skips `dr_context`, and `dr_context` is what
  sources the config — so `DRAUGR_SBX` named in a config file did nothing there, and
  `DRAUGR_PLUGIN_STORE` was always empty. It now loads the machine-wide layer, which is the one that
  applies to a machine-wide store.
- `dr-plugin add` and `update` failed on any plugin whose source is a github repository, including
  one pulled in as another plugin's dependency: `claude plugin install` clones it over SSH and does
  not fall back to HTTPS the way `marketplace add` does, and a mound has no SSH key. Every plugin
  command now carries git's own `insteadOf` redirect for github.

## [0.6.0] — 2026-11-06

### Added

- **The forge** — an optional Windows VM, run by AppSandbox on the host and driven from a mound, so
  an agent whose own world is Linux can build, run and look at Windows software. Two new commands:
  `dr-forge` (status, doctor, init, up/down, screen, exec, push/pull, base/rollback, rm, and the
  AppSandbox daemon itself) and `dr-layer` (its disks). Three new keys — `DRAUGR_FORGE`,
  `DRAUGR_FORGE_NOSCAN` and `DRAUGR_FORGE_LAYERS` — all empty by default. Nothing here acts while
  `DRAUGR_FORGE` is empty, so a machine that wants no VM behaves exactly as before.

  The guest reaches the network only through one generated gateway mound, whose proxy that mound's
  own sbx policy filters, and the share it serves the VM is read-only. The design, the boundary it
  keeps and the failure catalogue behind it are [docs/FORGE.md](docs/FORGE.md). Proven end to end on
  a real VM, including a multi-hour engine install driven through the gateway with the `unreal` kit.

- **`dr-layer`** — the VM's disk as a chain of differencing VHDXs, each frozen read-only once built,
  with only the top one ever registered as a VM. Rebuilding the work disk then costs minutes instead
  of the day a fresh Windows, toolchain and engine install takes, and `dr-layer provision` builds the
  base layer from an ISO in named, re-runnable phases.
  [docs/FORGE-DISKS.md](docs/FORGE-DISKS.md) is the hierarchy.

- **`dr-forge gateway <dir>`** — writes that gateway mound from Draugr's template, with the vault and
  scratch paths it serves, so the one mound the VM depends on is generated rather than hand-built.

### Removed

- **`docs/FORGE-GATEWAY.md`** — the hand-build log `dr-forge gateway` replaces. Its one durable
  section, the loopback adapter the host needs, moved into [docs/FORGE.md](docs/FORGE.md).

### Fixed

- **`dr-forge gateway` refused to generate whenever the Windows side was unreachable.** It writes a
  directory and starts nothing, but `bin/dr-forge` probed the VM before dispatching it — so a
  daemon that is down, a VM that does not exist yet, or a checkout outside `/mnt` (where
  `lib/forge/probe.ps1` has no Windows spelling unless `WSL_DISTRO_NAME` is set) each turned the
  generator into a refusal. Those are the moments you most want to generate a gateway.

  It passed everywhere it was run by hand, which is why it survived: a checkout on `/mnt/c`
  converts, and a WSL shell sets `WSL_DISTRO_NAME` anyway. CI is the one place neither holds, and
  it failed 24 of `tests/forge-gateway.bats`'s 25 tests there while every local run stayed green.
  The regression test asserts the gate in the source rather than by behaviour, because no run on a
  WSL host can observe a gate that the host satisfies.

- **`dr-kit apply` never worked, and now does the one thing it honestly can.** It ran
  `sbx kit add <kit> --sandbox <name>`; `sbx` wants `sbx kit add <name> <kit>` and has no such flag.
  The test counted `kit add` calls without looking at them, and the mock accepted any arguments, so
  nothing noticed. The new tests assert the argument vector.

  Fixing the order exposed the real question, now answered on a throwaway mound *(measured, sbx
  0.37.1)*:

  - `sbx kit add` **refuses** a kit whose name the sandbox already has: `duplicate kit name "x" —
    each kit in a composition must have a unique name`. An edited kit cannot be re-applied this way.
  - Adding a kit with a **new** name recreates the container from every kit's current source and
    writes their rules as a new rule, **without deleting the old one**. A narrowing edit applied that
    way narrows nothing: the host you removed stays reachable.
  - That in-place recreate kept the clone and the agent's home, where `dr-up --recreate` destroys
    both.

  So `dr-kit apply` now adds kits **appended to the end of `DRAUGR_KIT`**, in place, and refuses
  everything else — a kit edited, removed or reordered — naming `dr-up --recreate`, which is the only
  thing that applies such a change. It also refuses a new kit whose name clashes with one the mound
  has, before `sbx` gets to. Verified end to end against real `sbx`: an appended kit was added, an
  edited one refused with the mound untouched, and the recreate it pointed to removed the stale rule.

  To tell the cases apart, `.draugr/kit.applied` now records each kit's reference, name and hash
  after the combined hash on its first line. A stamp written by an older Draugr still reads correctly
  for drift; `apply` refuses to guess from one and asks for a rebuild.

## [0.5.0] — 2026-09-22

### Added

- **Run-state dependencies** — `DRAUGR_REQUIRES` names other repositories whose mounds have to be
  running before this one is any use, and one `dr-up` brings them up first, in order, idempotently.
  The forge's gateway is the case it was written for; nothing in the mechanism knows what a forge is.
  New command `dr-dep`, new keys `DRAUGR_REQUIRES`, `DRAUGR_EXCLUSIVE` and `DRAUGR_LINGER`, all
  empty or off by default, so a repository that requires nothing behaves exactly as before.

  **Bringing a dependency up is that repository's own `dr-up`**, which is the whole protocol: it is
  idempotent, and it runs that repository's `post-up` hook, which is where a readiness check already
  lives. "Ready" means its `dr-up` returned 0, and nothing else had to be invented.

  **A claim is never trusted because it exists.** It counts only while the claimant's mound is
  running, or while it is younger than a five-minute grace that covers the gap between claiming and
  building. So a reboot, a crash, a `dr-stop` and a `dr-rm` all release claims by the same rule,
  and there is nothing to clean up. Claims live in `$XDG_STATE_HOME/draugr/run`, which house rule 7
  now names: run-state is deleted freely and would make `~/.config/draugr` unsafe to copy.

  **The lock is optional and declared by the dependency**, not by the projects that use it, because
  exclusivity is a property of the resource: a gateway fronting one desktop is exclusive, a database
  that queues its callers is not. With `DRAUGR_EXCLUSIVE=true` the second project is refused **by
  name and since when**, a lock whose holder is gone is taken over rather than waited for, and a
  second terminal in the same project is never locked out by the first.

  **Stopping is counted, and late.** One warden process per running dependency holds the session
  that stops sbx auto-stopping an idle mound after 30 s, counts valid claims, and stops the mound
  once `DRAUGR_LINGER` (default `10m`) has passed with none. The delay is the point: a
  `dr-up --recreate` or a reopened terminal must not cost the minutes a forge VM takes to boot. Both
  deaths are safe in the same direction — if the warden dies the mound stays up, and the next
  `dr-up` starts another.

  **Requiring a repository means running its code**, so its config and hooks must be accepted with
  `dr-trust` first. Draugr refuses rather than carrying on with defaults, because a config that is
  not sourced leaves `DRAUGR_SANDBOX` at `draugr-<leaf>` — and claiming and starting the wrong mound
  is worse than stopping. Cycles are refused by name, and `dr-doctor` checks every declared path,
  its trust and its state before the next `dr-up` has to.

  `dr-up --skip-deps` starts a mound alone. `dr-dep claim` works on resources that are not mounds at
  all, which is how `dr-forge` will claim the forge VM with the same lock everything else uses.
  The design, its failure modes and its acceptance criteria are
  [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md).

- **`dr-plugin`** — the plugin library every mound reads, managed as one verb each instead of the
  four-to-six command recipes it replaces. `add`, `update`, `remove`, `enable`, `disable`, `clean`,
  `rollback`, and a `status` that checks whether your mounds are actually pointed at the library and
  prints the exact lines when they are not. New key `DRAUGR_PLUGIN_STORE`, empty by default.

  The three verbs that need a mound create one for the job and destroy it in a `trap`. Your host
  still never runs plugin code: it holds the result, mounted back read-only.

  **It does not use `dr-cp`, and that is the point.** `sbx cp` extracts a tar, so it merges
  directories and replaces same-named files — which is why a hand-built library accumulates
  superseded versions for ever and why a manual removal reclaims nothing. `dr-plugin` works on a
  host-side `cp -a` copy and swaps it into place, so a removal really removes. Measured end to end:
  removing one plugin took the library from 33 MB to 30 MB, and `clean` took an updated one from
  38 MB to 33 MB by dropping the version the CLI had superseded and left behind.

  A failed build changes nothing — the library being edited is always the copy — and the one it
  replaced stays as `seed.old`, which `dr-plugin rollback` swaps back. Running rollback twice
  returns you to where you started.

  Plugin support is per-agent, like memory: `dr_agent_plugin_*` in `lib/agents/<agent>.sh`, with
  Claude Code implemented and everything else refusing rather than guessing. A wrong guess here
  would put third-party code in a directory mounted into every mound on the machine.

- **[docs/CLAUDE_PLUGINS.md](docs/CLAUDE_PLUGINS.md)** — using Claude Code plugins in a mound
  without installing them on your host. A plugin is not a skill: it is code that runs, so it belongs
  inside the mound like the agent itself. Five options, ordered by reach, and the one that scales
  documented in full — a plugin *seed* built inside a mound, carried out as inert files, and mounted
  read-only into every mound afterwards.

  The page covers the whole life of a seeded plugin: adding one, adding one from a mound that never
  held the others, updating, removing, and the swap that all three end in. The thread running
  through it is that `sbx cp` extracts a tar, so **directories merge and same-named files are
  replaced** — which means a copy onto an existing seed adds and never removes, and the one file it
  does replace is `known_marketplaces.json`. Get that wrong and the seed keeps every byte of a plugin
  nothing registers any more.

  Two sections say what the seed does not carry: a plugin's `data/` directory, credentials included,
  which is created in the mound and dies with `dr-rm`; and egress for whatever a plugin's MCP server
  or hooks call at session time. The second is a `dr-policy` question rather than a seed one, and it
  is worth knowing what it looks like: sbx refuses with **HTTP 403 from the proxy** rather than a
  connection failure, so a blocked plugin reports an authentication problem and sends you to check
  credentials that were never wrong. `dr-policy --denied` names the host.

  It closes with a follow-up that turned out better than expected: `--plugin-dir` aimed straight at a
  plugin inside the read-only seed **works**, with no install and nothing copied into the mound —
  and so do hooks. Measured with a throwaway plugin in the mount whose `SessionStart` hook reported
  on itself: it ran, and its attempt to write into its own directory was refused without the session
  minding. It is still not the recommendation, because the seed path pins the plugin's version and no
  subcommand accepts the flag, so only a live session can ever confirm one is loaded.

- **`dr-cp -L`** (`--follow-link`), passed through to `sbx cp`. Windows will not create a symlink
  without `SeCreateSymbolicLinkPrivilege`, so a tree containing one cannot be copied to a Windows
  drive at all — and plugins contain them: `superpowers` ships `AGENTS.md` as a link to `CLAUDE.md`,
  which is enough to fail the whole copy and leave a partial tree behind.

  Note that `sbx`'s `-L` is not `cp -L` or `docker cp -L`, which follow only a link named as the
  source. It follows links found anywhere in the tree — measured against sbx 0.37.1, a seed of three
  marketplaces came out whole, 2262 files, with no link left in it. Opt-in, because for any other
  copy, silently turning links into copies would change what came out of the mound.

- **`dr-up --force`**, which skips the checks below. Separate from `--yes` for the reason `dr-rm`
  keeps them separate: `--yes` means "stop asking me", `--force` means "I know it is there and I
  want it gone".

- **`DRAUGR_AGENT_ARGS_<AGENT>`** — one per agent, winning over `DRAUGR_AGENT_ARGS` whenever that
  agent is the one configured. `DRAUGR_AGENT_ARGS_CLAUDE`, `..._CODEX`, and so on for every agent in
  the new `DR_AGENTS`; the name uppercases the agent and turns `-` into `_`, because `docker-agent`
  is a legal agent name and a hyphen is not legal in a variable name.

  `DRAUGR_AGENT_ARGS` holds the *agent's* own flags — `--continue` is Claude Code's, `resume --last`
  is Codex's — so a machine-wide value is a contradiction the moment a second agent is in play, and
  every mound running another agent is handed a flag it has never heard of at each attach. The
  generic key was therefore usable only per project, which is the wrong scope for a preference.

  It has to be a key rather than advice, because **a shell conditional cannot do this job**:
  `~/.config/draugr/config` is sourced before the project's config, and `DRAUGR_AGENT` is normally
  set by the project, so `$DRAUGR_AGENT` still holds the default while the machine-wide layer runs.
  The choice is made in `dr_load_config` STEP 5 instead, once the whole cascade has spoken.

  These are the only keys with **no built-in default**, deliberately. Leaving one unset falls
  through to the generic key; setting it to `""` is a decision — "nothing for this agent" — and beats
  a generic value. A default would have made those two indistinguishable. The per-agent key replaces
  rather than extends, the same rule `.draugr/kit.<agent>/` follows against `.draugr/kit/`, and
  `dr-config` names the winner: `~/.config/draugr/config (via DRAUGR_AGENT_ARGS_CLAUDE)`.

- **tests/cp.bats**, which did not exist. `dr-cp` had no tests at all, which is how the path bug
  below survived: `tests/mocks/sbx` accepts both spellings — it has to, since it also stands in for
  the mound side — so the tests assert on the argv Draugr *built*, not on whether the mock liked it.

### Fixed

- **`dr-cp --to` left everything it copied owned by root.** `sbx cp` writes into a mound as
  `root:root` while the agent is uid 1000, so `dr-cp` has always chowned the result afterwards. That
  chown ran through `sbx exec`, which defaults to the agent — and the agent cannot chown a root-owned
  tree. So it failed on every copy in, and surfaced as the warning written for the rare case:

  ```text
  dr-cp: copied, but could not chown /home/agent/seed to the agent (uid 1000)
  drwxr-xr-x 4 root root  /home/agent/seed
  ```

  The result was readable and not writable, which is the failure the chown exists to prevent, and it
  arrived looking like an aberration rather than the norm. `sbx exec -u root` is the fix. Found while
  putting a plugin seed back into a fresh mound, where an unwritable copy stops `claude plugin
  marketplace add` dead.

- **`dr-doctor` told you to sign in with a command sbx refuses.** Its hint was one hardcoded line,
  `sbx secret set -g <service> --oauth`, and against `anthropic` sbx answers:

  ```text
  ERROR: anthropic OAuth cannot be started from `sbx secret set`;
         sign in from inside the Claude sandbox
  ```

  The flag is real, but `sbx secret set --help` gives it only for `openai` — so the advice was
  correct for Codex and wrong for Claude Code, which is the agent Draugr was built against. The
  secret store holds the *result* of a login rather than the means to perform one, and for Anthropic
  the only thing that can run the flow is Claude Code itself.

  The hint now comes from the agent module as `dr_agent_signin`, alongside `dr_agent_secret` which
  already named the service. Claude Code's says to `dr-go` and run `/login` inside the mound; Codex's
  keeps the `--oauth` form that genuinely works there; an unmeasured agent gets the interactive
  `sbx secret set`, which cannot be wrong.

- **`dr-config` crashed on a setting with no built-in default.** It read values with `${!k}` rather
  than `${!k-}`, so an unset key under `set -u` aborted the whole listing. Nothing had no default
  until now, which is why it never showed; `${!k-}` is what the rest of the loader already used.

- **`dr-cp` now spells the host side of a copy the way Windows spells it.** `sbx.exe` is a Windows
  binary run over interop and translates nothing, so an absolute WSL path arrived as a Windows one:

  ```text
  ERROR: extract to /mnt/c/Code/x: GetFileAttributesEx \mnt\c\Code: The system cannot find the
         path specified.
  ```

  `dr_path_win` already existed for this and `dr-up` already used it for mounts; `dr-cp` simply
  never applied it. Relative destinations are deliberately left alone — interop resolves those
  against the Windows working directory, which is why `dr-cp out.log .` has always worked and had to
  keep working.

- **`dr-cp`'s failure hint named the wrong cause.** It said "check the path exists on the source
  side" for every failure, and the path existed in both of the real ones. It now names the two by
  the words `sbx` prints: "a required privilege is not held" means a symlink and `-L`, "not found in
  container" means the mound-side path.

- **`dr-up --recreate` was quietly more destructive than `dr-rm`.** It called `sbx rm --force`
  directly, so it skipped the two guards `dr-rm` runs before destroying a mound: the check for
  commits the agent made and you never fetched, and the one for memory you never exported. Its only
  warning was that uncommitted work would be lost.

  That is the worst place for the omission to sit. `--recreate` is what you run after editing the
  config — adding a mount, changing a port — which is not a moment anyone is thinking about the
  agent's memory. Both checks now run first, worded for the command you were actually running, and
  `--force` overrides them. The policy guard already there now honours `--force` too.

## [0.4.0] — 2026-09-05

### Added

- **`DRAUGR_ENV`** carries arbitrary `NAME=value` pairs into the agent's session, exported from the
  attach rcfile beside the model variables. The escape hatch for anything with no key of its own.

  It exists because of a specific hole. A local model advertises a context window it cannot honour —
  `qwen3.8:27b` reports 1M to Claude Code on a card holding about 50k — and the variables that bring
  the compaction point down are **undocumented**. Measured in the shipped binaries:
  `CLAUDE_CODE_MAX_CONTEXT_TOKENS` and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` are absent from 2.1.63 and
  present in 2.1.261, so they arrived between two point releases and have not reached the docs.
  `CLAUDE_CODE_DISABLE_1M_CONTEXT` and `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` are in both, and documented.

  A typed `DRAUGR_MODEL_CONTEXT` would have hardcoded one of those names, which is the shape that
  rots: wrong the day it is renamed, and unroutable-around when it is. A passthrough leaves the
  judgement with whoever is configuring the project.

  Entries are **validated rather than passed through**, and that is the load-bearing decision. An
  environment variable the agent does not recognise is *ignored*, not refused — so a typo'd name
  produces a session that looks correct and behaves as though the setting were never written, which
  is the failure the key exists to prevent, arrived at from the other side. `dr-go` refuses a
  malformed entry before the mound is built; a name that is not a shell identifier is refused because
  the rcfile would fail to source and take the session with it; and `PATH` and `HOME` are refused
  outright, both replacing rather than extending, the same hazard the kit spec already warns about.

  Values cannot contain spaces, because spaces separate entries — the limitation every list-shaped
  key here has. Exported *after* anything `DRAUGR_MODEL` derived, so an explicit setting wins, with a
  warning naming the collision: an escape hatch the tool can silently overrule is not one. Applied at
  attach, so it is not a `dr_create_facts` entry and never shows as drift. Reaches the agent's
  session only, not `dr-shell`, which starts without an rcfile at all.

- **`DRAUGR_MODEL`, `DRAUGR_MODEL_URL` and `DRAUGR_MODEL_FAST`** run the *agent itself* on a model you
  host, rather than on its vendor's cloud. Distinct from `DRAUGR_HOST_PORTS`, which lets the code you
  are working on call a local service; these change what the agent is. Both at once is ordinary.

  The variables reach the agent through the **attach rcfile**, and that is the only place they can go.
  `sbx`'s ssh proxy honours no `AcceptEnv` at all — measured against 0.37.1, and already the reason
  `share/ssh-config.snippet` sends only `LANG` and `LC_*` — so `SendEnv ANTHROPIC_BASE_URL` would be a
  setting that silently did nothing. A kit cannot carry them either: `environment.variables` is static
  and committed, while the local address is handed out per boot. The rcfile is generated on the host
  at every attach, which is the one moment the address is known. Consequence: these are not
  `dr_create_facts`, so changing a model is `Ctrl+D` and another `dr-go`, never a rebuild.

  Which variables an agent reads is per-agent, so it joins the module interface as
  `dr_agent_model_supported` and `dr_agent_model_env`. For `claude` that is `ANTHROPIC_BASE_URL`, a
  placeholder `ANTHROPIC_AUTH_TOKEN` — Claude Code sends no request without one even where it is
  ignored, and a real credential has no business on a local port — and **all three**
  `ANTHROPIC_DEFAULT_*_MODEL` tiers, because an unmapped tier reaches the endpoint as a cloud model
  name it has never heard of and fails as "model not found" at an unrelated moment. `codex` declines:
  it takes its provider from `config.toml`, not the environment, and guessing has not been measured.

  Two refusals rather than warnings, because neither has a working outcome. A bare `DRAUGR_MODEL_URL`
  that is not in `DRAUGR_HOST_PORTS` is refused by `dr-go` before anything is built — the two keys are
  not redundant, and Draugr will not manufacture consent for a hole into your machine out of the fact
  that you named an address. An agent whose module cannot point it anywhere is refused too: ignoring
  the setting would leave it talking to the cloud while you believed otherwise, which is the one
  failure this feature must not have.

  `DRAUGR_MODEL_URL` defaults to `11435`, the query-only proxy in `share/ollama-proxy/`, not Ollama's
  own `11434` — the port that serves inference there also serves `DELETE /api/delete`. A default that
  assumes a piece of software is a default that has to verify it, so `dr_model_probe` asks what is
  actually answering and reports one of `proxy`, `stalled`, `bare`, `alive`, `dead` or `unknown`.
  `alive` is why it is not a boolean: a company endpoint has never heard of `/healthz`, answers 404,
  and works perfectly, so "not the proxy" must not mean "not working".

  **`dr-go` refuses to attach on `dead` and `stalled`.** Neither has a partial session to offer -
  every prompt fails with `500 dial tcp ...: connectex: No connection could be made`, which names an
  address and nothing else. One probe serves `dr-go`, `dr-doctor` and `dr-status`, because a check
  that refuses and a check that explains have to be the same check or the second cheerfully approves
  what the first is about to reject. `dr-status` shows the model with its reachability whenever one
  is configured: a model that is not answering otherwise looks exactly like one that is, right up
  until the first prompt. `dr-doctor` also stops recommending the `anthropic` secret when
  `DRAUGR_MODEL` is set, since signing in to a service this session will not call is advice that
  makes things worse.
  Measured on nginx 1.24.0 against Ollama 0.32.14: `POST /v1/messages` — Claude Code's own endpoint —
  answers `200` through the shipped allowlist unchanged, while `/api/pull`, `/api/create` and
  `/api/delete` stay `403`. Nobody added a rule for it: `/v1/` was passed through whole because that
  surface carried no management verbs, and Ollama's Anthropic compatibility landed inside it. Which is
  also the limit of that reasoning, now written down — "no management verbs" is a claim about a surface
  that moves.

  **What this does not do is keep your code on the machine.** It closes the channel Draugr builds; it
  changes nothing about what the mound can reach, and `sbx`'s ~190 default allow rules cover the AI
  service endpoints along with everything else. Making that claim true needs kit `deny` rules as well,
  and `docs/SECURITY.md` is explicit about what narrowing the policy costs — a mound that cannot reach
  the package managers cannot install anything.

### Changed

- **The credential story is measured now, not inferred.** [SECURITY.md](docs/SECURITY.md) argued that
  the agent's token never enters the mound from `SBX_CRED_ANTHROPIC_MODE=none`, which proves nothing —
  that variable reports `none` for an OAuth login exactly as for no credential at all. Measured from
  inside a mound instead: a junk bearer token, sbx's own sentinel, and no authorization header at all
  all draw the same answer from `api.anthropic.com`, the one that exists only if a real token reached
  Anthropic. The property is stronger than was claimed, and it cuts both ways — the mound cannot
  present a credential of its own to those hosts, so `DRAUGR_ENV` cannot change it either.

- `DRAUGR_MODEL_URL` may name the vendor's own API. Documented in
  [CONFIG.md](docs/CONFIG.md#draugr_model_url), along with the case `dr-doctor` gets wrong there: it
  suppresses the missing-credential advice whenever `DRAUGR_MODEL` is set, including when the
  endpoint is the vendor's own and the secret is still load-bearing.

- [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) gained two entries: running `sbx` yourself from WSL,
  where it is not on `PATH` and an alias cannot work because the path contains a space; and the 401
  that every prompt fails with once the host-side token has expired.

### Fixed

- `docs/CONFIG.md` rendered "machinery." as a heading. A `---` with no blank line above it is a
  setext underline, not a horizontal rule.

- `docs/TROUBLESHOOTING.md` had an unclosed ```` ```bash ```` fence under the `500 Internal Server
  Error` entry, so three paragraphs and two YAML examples rendered as one code block. The snippet it
  opened could not work either: it located the daemon log with `command -v sbx.exe`, which finds
  nothing under WSL. It uses `$DRAUGR_SBX` now.

- **`install.sh`'s default mode produced commands that could not run.** It symlinks `bin/*` into
  `~/.local/bin`, and every command then resolved its library with
  `dirname "${BASH_SOURCE[0]}"` — which through a symlink is the *link's* directory, so `../lib`
  became `~/.local/lib`:

  ```
  /home/you/.local/bin/dr-config: line 16: /home/you/.local/bin/../lib/common.sh: No such file or directory
  ```

  Every one of the 28 commands, on the documented default install. It went unnoticed because
  `./install.sh --path` puts the repo's own `bin/` on `PATH` instead, where `BASH_SOURCE` is already
  the real file — so the author's machine never saw it. `readlink -f` now resolves the link first,
  which leaves the `--path` case and a copied directory identical.

  `share/ollama-proxy/ollama-proxy` had the same bug in the same shape, and it is the one that
  surfaced it: symlinked onto a `PATH` it looked for its template next to the link and failed with
  `template not found: /home/you/.local/bin/nginx.conf.template`, naming a path nobody had chosen.

- **A repository whose directory name is an agent's name produced a kit that could not be created.**
  `dr-init` slugs the kit's `name:` from the directory, so `C:\Code\claude` wrote `name: claude` — and
  sbx puts the agent's own kit in the same composition and refuses two that share one:

  ```
  ERROR: request failed: 400 Bad Request: kit_artifacts: compose:
  duplicate kit name "claude" — each kit in a composition must have a unique name
  ```

  which arrives at `dr-up` in sbx's vocabulary with nothing pointing back at the file that caused it —
  the same shape as the capitals bug the slug function was written for.

  The worse half was the diagnosis. `dr-up` tells you to run `dr-kit validate`, and that command
  replied **`valid, and composable with claude`**. It checked `requires: agent:` and nothing else, so
  it was answering a narrower question than the one it appeared to answer, and confidently. `sbx kit
  validate` passes such a kit too: the name is perfectly legal and the collision exists only at
  compose time.

  `dr_kit_slug` now steps aside from a reserved name (`claude` becomes `claude-project`), and
  `dr_kit_name_conflicts` catches the kits already written, since nothing regenerates those. The
  reserved set is `$DRAUGR_AGENT` plus the modules in `lib/agents/` — deliberately not a hardcoded
  list of sbx's ten agents, which would be wrong the day sbx adds one and silently. Both sources are
  derived, and an agent outside them is still caught the moment you configure it.

## [0.3.0] — 2026-09-02

### Added

- **`.githooks/pre-commit` sets the executable bit that `git add` cannot.** This repository is
  developed on `/mnt/c`, where `core.fileMode=false` makes git ignore the filesystem's executable bit
  entirely: `chmod +x` changes nothing git records, `git add` cannot carry it, and the mode exists
  only in the index. A new script therefore runs perfectly locally and arrives on Linux as a file
  nothing can execute — so remembering `git update-index --chmod=+x` was the only thing standing
  between a new command and a red build.

  `tests/repo.bats` already failed over this and CI already went red, but both happen *after* the
  commit, which is too late to be a reminder. It had cost one red release, and ten commits during
  which `tests/mocks/ssh` sat at `100644` while the attach tests quietly resolved a **real** `ssh` on
  the runner — PATH lookup skips a non-executable file and keeps searching rather than failing, which
  is the quietest way this can go wrong.

  The hook fixes rather than refuses, because there is no judgement to make: a file is on the list
  precisely because something executes it. It touches only files already in the index, so it never
  pulls anything into a commit that was not offered to it, and it names what it changed. Enable it
  once per clone with `git config core.hooksPath .githooks`; `tests/repo.bats` still fails the build
  independently, so a clone that never ran that is still caught.

- **`share/ollama-proxy/`** — a query-only front door for a local Ollama, and the worked answer to the
  question `DRAUGR_HOST_PORTS` raises: you have opened a port to a service on your own machine, so
  what is on the other side of it?

  For Ollama the answer is uncomfortable. It has no authentication and no read-only mode, so the port
  that serves inference also serves `POST /api/pull`, `POST /api/create` — which reads local files —
  and `DELETE /api/delete`. "Let the agent use my GPU" and "let the agent delete my models" are the
  same permission. This puts nginx in front with a default-deny allowlist and separates them.

  Optional and standalone: it imports nothing from `lib/`, reads no Draugr config and needs no mound.
  Start it from a `post-up` hook rather than a config key — that hook already runs on the host at
  every `dr-up` and is trust-checked, whereas a `DRAUGR_*` key would mean `dr-up` supervising a
  long-lived host daemon, which Draugr does not otherwise do.

  Measured end to end against nginx 1.28.3: every allowed endpoint 200, every management endpoint 403,
  methods enforced (`GET /api/chat` and `POST /api/tags` both refused), and an endpoint Ollama has not
  shipped yet refused by default — it is an allowlist, so a future release cannot widen it. `/v1/` is
  passed through whole because that surface carries no management verbs at all: `/v1/files` is a 404,
  Ollama implementing no file or fine-tune endpoints.

  It runs a **private** nginx — own prefix, config, pid, logs and all five temp paths, as an ordinary
  user, touching nothing under `/etc/nginx`. Also measured: `nginx -T` resolves zero references to
  `/etc/nginx`, a system instance on `:80` and this one serve simultaneously, and `-s quit` stops only
  this one. Redefining the temp paths is not decoration — omit one and the instance starts cleanly,
  then fails the first time a response needs buffering.

### Changed

- **The list of files that must be executable moved to `tests/executable-paths.sh`**, so the test and
  the new commit hook read one list and cannot drift. Widened at the same time from `tests/mocks/sbx`
  to every mock and every hook, which is what surfaced `tests/mocks/ssh`.

- **`docs/HACKING.md` said "CI runs exactly these" over a command that no longer did.** Its shellcheck
  line still named four paths while the workflow had gained `lib/agents/`, `.githooks/`,
  `tests/executable-paths.sh` and `share/ollama-proxy/`, and the comment-density lint was missing from
  the section entirely - so running the documented checks locally examined less than CI, which is the
  one thing that section exists to prevent. Both lists now agree, verified by expanding them.

### Fixed

- **The host address is written into the mound**, at `~/.draugr/host.env`, on every `dr-up`:

  ```
  DRAUGR_HOST_ADDR=172.19.192.26
  DRAUGR_HOST_PORTS="11435"
  ```

  `DRAUGR_HOST_PORTS` opens a path to a service on your machine, and then the application inside has
  to be *told where that machine is* - which it cannot find out. There is no `ip` command in the
  image, and `host.docker.internal` resolves to the mound own gateway rather than the host. Nor can
  the value be committed anywhere: it changes with every boot, so a kit or config carrying it is right
  until the next restart. Only the host knows, only at `dr-up`, which is exactly when `dr-hostport`
  runs.

  **Nothing sources the file.** Draugr does not touch the agent dotfiles or anything else inside the
  mound that the agent owns, so a project that wants the value asks for it, in its own run script or a
  kit startup command. The port list is read back from the rules in force rather than from
  `DRAUGR_HOST_PORTS`, so it describes what is true rather than what was asked for, and a `--close` is
  reflected without special-casing. Nothing is written into a mound that is not already running.

- **The recreate guard no longer fires on rules `DRAUGR_HOST_PORTS` owns.** `dr-up --recreate`
  refused with `1 host(s) are open ... and not in the kit`, naming `172.19.192.26:11435` and advising
  `dr-kit adopt`. Following that would have committed a per-boot address to the repository - the one
  value the whole feature exists to stop anyone writing down - and `dr-up` re-created the rule
  seconds later anyway, unprompted.

  `dr_policy_unadopted` now skips them, which fixes all three callers at once: `dr-up --recreate` and
  `dr-rm` stop warning about a loss that undoes itself, and `dr-kit adopt` stops offering to make it
  permanent. The exemption is narrow - only a bare IPv4 on a port this project declared can have come
  from `dr-hostport`, so a hostname on the same port is still reported.

- **The docs said to declare a project port in the kit. A kit cannot pin one.** `spec.PublishedPort`
  has no host-port field at all - `host`, `hostPort`, `published` and `publishedPort` are each
  rejected as "field not found" - so sbx assigns an ephemeral host port that changes on every
  recreate, and the service is never twice at the same URL. README and CONFIG.md both framed the
  choice as permanent-versus-temporary, which sent you to the one place that cannot give a stable
  address. Corrected: the kit declares that a port exists, `DRAUGR_PORTS` decides where it lands.

- **A staged mode-only change is now named as one.** `dr-merge` refused with `M  run.sh` under
  "uncommitted changes", which reads as a rewrite. It was the executable bit and nothing else - the
  same blob at a different mode, and the *same* change the mound's incoming commit was carrying. So
  the refusal was correct, the file looked untouched when opened, and the way out was not obvious.

  It now reads:

  ```
  M  run.sh   (mode 100644 => 100755, no content change)
    A mode-only change is often the one the mound is already sending.
    Unstage it and let the merge carry it:  git restore --staged <path>
  ```

  Worth distinguishing here more than elsewhere: this project is developed on `/mnt/c` with
  `core.fileMode=false`, where a mode cannot reach the index through `git add` at all - only through
  `git update-index --chmod`, a checkout, or a merge. The note is deliberately narrow, requiring the
  index and HEAD to hold the same blob under different modes, so an ordinary edit never attracts it.

- **`dr-status` no longer recommends `dr-send` when there is no mound.** With the sandbox removed it
  reported `2 commit(s) not in draugr/main - dr-send`, and `dr-send` then refused, because it
  delivers *into* a mound. The count was identical afterwards, so following the advice changed
  nothing — twice, before anyone suspected the advice rather than the repository.

  The tracking ref survives `dr-rm` deliberately: once fetched, it is the only copy of anything the
  agent committed, so deleting it would destroy work. But it then describes a mound that no longer
  exists, and the commits sitting ahead of it are not stranded at all — a new mound is cloned from
  `HEAD`, so `dr-up` brings them in from the start. That is what the row says now.

  Only the absent case changed; with a mound present the answer is still `dr-send`, or
  `dr-send --merge` once the commits have been delivered but not merged.

- **On git 2.49 or newer, every `dr-sync` invented a branch to warn you about.** The report read:

  ```
  dr-sync: the agent also worked on 1 branch(es) you are not tracking:
      draugr                                       2 commit(s)
    Review one with:  DRAUGR_BRANCH=draugr dr-diff
  ```

  `draugr` is not a branch. It is the branch you are already on, reported under the heading reserved
  for work that would otherwise be invisible - so the one warning in Draugr that has to be believed on
  the day it matters cried wolf on every single sync. Worse, when the agent *had* invented a branch,
  the phantom sorted first and took the review hint with it: the line pointing at the work pointed at
  `DRAUGR_BRANCH=draugr dr-diff`, which shows nothing. `dr-status` carried the same phantom row.

  git 2.49 made `git fetch` create `refs/remotes/<remote>/HEAD` by default
  (`remote.<name>.followRemoteHEAD=create`); before that, nothing in Draugr's use of git ever created
  it. The ref was already meant to be skipped - but the guard tested the *short* name, and
  `refs/remotes/draugr/HEAD` shortens to `draugr`, not to `draugr/HEAD`, because
  `refs/remotes/<name>/HEAD` is one of git's own rev-parse rules. So the guard never fired.
  `dr_other_branches` now filters on the full refname.

  Only CI ever saw this: the runner's git is 2.49 or newer and this machine's is 2.43, so three tests
  were green locally and red on every push. The regression tests create the ref by hand rather than
  relying on the fetch, so they fail on the old code at both git versions - a test that only fails on
  the machines that already have the bug is not much of a test.

## [0.2.0] — 2026-08-30

### Added

- **`DRAUGR_HOST_PORTS` and `dr-hostport`** — a service on your own machine that the agent is allowed
  to call, a local Ollama on the GPU being the case it was written for. The mirror image of
  `DRAUGR_PORTS`/`dr-ports`, and deliberately the same shape: declare it once in `.draugr.conf`, or
  reach for the command mid-session.

  The reason it exists as a feature rather than a line in the README telling you to run
  `dr-policy --allow 172.19.192.26:11434` is that the address in that line stops being true. WSL sits
  on a NAT'd network whose subnet is chosen per Windows boot and whose address within it comes from
  DHCP, and neither can be pinned — WSL 2.6.1 parses `networkingMode`, `dhcpTimeout` and
  `vmIdleTimeout` out of `.wslconfig` and contains no `natNetwork` or `natGateway` at all. So the
  rule is right until the next reboot and then fails **closed and silently**: measured, the
  connection is accepted by the sandbox's interception layer and dropped with no error to read, which
  is indistinguishable from the service being down.

  So only the port is ever named. `dr-up` re-resolves the address on every start — not only on the
  create, because the start that matters is the first one after a reboot — and removes the rules left
  behind for addresses this machine no longer has, which otherwise accumulate one per boot. Pruning
  is narrow on purpose: a rule is only ours if it is editable, scoped to this mound, and holds
  exactly one resource that is a bare IPv4 address on that port. A kit's rule, a rule naming a
  domain, and a rule bundling several hosts are all left alone, because the next thing that happens
  to a matched rule is `sbx policy rm`.

  Two things worth knowing independently of this feature, both measured against sbx 0.37.1:
  `sbx policy allow network` **accepts a CIDR and silently ignores it** — `172.19.192.0/20:11434` is
  stored as a rule, and then denied by both `sbx policy check` and real traffic. A wildcard last
  octet does work (`172.19.192.*:11434`), but only one label: `172.19.*` matches nothing. And
  `host.docker.internal` resolves inside a mound but does not reach the WSL host, so the Docker
  Desktop recipe for this does not transfer.

  `dr-hostport` also warns when the port is bound to loopback only, which is the mistake that sits
  next to this one: from inside the mound `127.0.0.1` is the mound, so the rule is perfect and the
  connection still fails.

- **The build-your-own-kit loop.** A new project's kit is the one thing you cannot write in advance,
  because you do not know what a build needs until it fails. Three additions make working it out an
  iteration inside one session rather than one recreate per host:

  - **`dr-policy --denied`** — the hosts this mound was refused, from `sbx policy log`. That is the
    proxy's own record, so it is right whatever the toolchain, and build output is not: measured
    against a single blocked host, `curl` printed nothing at all, `git` named it exactly, and `pip`
    reported `Could not find a version that satisfies the requirement`. One silent, one perfect, one
    actively misleading — the proxy logged all three identically.
  - **`dr-kit adopt`** — writes the hosts that were actually opened into the project's kit, read back
    from the daemon rather than remembered by hand. Skips what the kit already declares, so running
    it twice is a no-op, and edits only `caps.network.allow`. A kit whose shape it does not recognise
    is reported and left untouched rather than guessed at.
  - **`dr-skills install`** — puts Draugr's own skills into the shared store. `sbx skills import`
    cannot: it scans five fixed host directories and takes no path. Its own verb rather than
    something `dr-setup` does quietly, because the store is shared by every mound and its contents
    are instructions.

  The loop turns on a measured fact: **`dr-policy --allow` takes effect on the running mound.** A
  host that answered `Blocked by network policy` answered with its own 404 immediately afterwards,
  same mound, no restart. So the kit is written once at the end rather than being the mechanism
  during. What stays manual is the grant itself — you see each host before it opens, which is the
  review gate and is deliberately not automated.

- **A `draugr-kit` skill**, shipped in `share/skills/` and installed with `dr-skills install`. It
  teaches the agent its half of that loop: run the build, do **not** guess which host was refused,
  stop and ask for `dr-policy --denied`. It also draws the line between the two writers of
  `spec.yaml` — `caps.network.allow` belongs to `dr-kit adopt` on the host, `commands.install`
  belongs to the agent — because both editing it would mean a conflicting change in the clone. One
  `SKILL.md` serves both agents: measured, Claude Code and Codex each list a store skill by name.

- **`dr-up` prints what sandboxd recorded when a create fails.** sbx reports it as
  `500 Internal Server Error: failed to run sandbox container` and stops, while its own daemon log
  holds the failing command, its exit code and its captured output. Reading an undocumented file is a
  coupling, so every step of it is best-effort: no log, no `jq`, or a shape that has moved, and the
  advice is exactly what it was before. A byte offset taken before the attempt, rather than a
  timestamp, keeps last week's failure out of this one's report.

- **The install-time rule, which is what makes that failure worth explaining.** `commands.install`
  runs **before the repository is in the workspace** — the working directory is empty, and the repo
  is read-only at `/run/sandbox/source`. Measured against sbx 0.37.1 in both clone and mount mode. So
  `uv pip install -r requirements.txt` in a kit fails with `File not found` however right it looks,
  and until now said so only as a 500. `dr-up` now names the rule when the failure mentions
  `commands.install`; `share/kit.example/spec.yaml` shows the working form; and the `draugr-kit`
  skill states it outright, along with the fact that an agent **cannot test an install command** —
  they run only at create, which is the one thing it cannot do. The kit template previously offered
  `npm ci` as the example, which is exactly the shape that cannot work.

- **Codex is a supported agent.** `DRAUGR_AGENT=codex` works with the commands that already exist —
  including Ctrl+Z, verified end to end against a real mound. Everything except memory was already
  agent-agnostic: the attach path quotes `$DRAUGR_AGENT`, and the clone, the mirrored paths,
  `dr-sync`, `dr-send` and `dr-data` never knew which agent was in there.
- **`lib/agents/<agent>.sh`** — one file per agent for the parts that genuinely differ, chosen by
  `dr_agent_load` at the end of the config cascade. `lib/agents/default.sh` is both the interface and
  what an unmeasured agent gets, and a test fails if any module omits a function: sourcing a partial
  one would leave the previous agent's answers standing, which is how Claude's memory path ends up in
  a Codex mound with nothing on screen to say so.
- The other eight agents now get an honest refusal from `dr-mem` instead of a warning followed by a
  copy into a directory that agent will never read. Everything else about them works.
- Documented the **Codex model trap**, which fails every prompt in a way that reads as a broken
  login: `sbx` sets `model_provider` in the mound's `config.toml` but no `model`, so Codex falls back
  to a built-in default that a ChatGPT-plan account is often not entitled to, and the API answers
  `The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account`. `sbx secret ls`
  reads `openai (oauth configured)` throughout, and `sbx` never reads `~/.codex/auth.json` from
  either home, so there is nothing to copy and nothing to sign into. The fix is
  `DRAUGR_AGENT_ARGS="--model gpt-5.6-terra"`, applied at attach rather than at creation.
  `~/.codex/models_cache.json` on a host Codex lists what the account actually has. Deliberately
  *not* a `dr-doctor` check: Draugr cannot see the entitlements from outside the mound, and the only
  check it could write would fire for everyone who never hits this.
- `dr-doctor` reports a missing agent credential. `sbx` warns about one when it creates a sandbox and
  never again, which is the wrong moment — by the time it matters you are looking at a logged-out
  agent. The token stays on the host either way: sbx's proxy authenticates per request, so signing in
  after a mound was built needs no rebuild. Measured — a claude mound reports
  `SBX_CRED_ANTHROPIC_MODE=none` while `sbx secret ls` shows the OAuth token configured.

### Changed

- **The memory store is now keyed by project *and agent*:** `<project-key>/<agent>/`. Two agents'
  memories of one project are different things in different shapes — Claude Code's is a directory of
  markdown, Codex's is markdown plus SQLite — and they must not overwrite each other. A store written
  before this is moved under `claude/` by the first `dr-mem` or `dr-status` after upgrading, and says
  so. Moved under `claude/` specifically, never under whatever agent is configured now.
- **`dr-init` no longer writes `requires: agent:` into the kit it generates.** Measured: the field is
  optional, an agent-less kit composes with any agent, and a pinned one fails at creation with
  `400 Bad Request: … requires base agent "claude" but was composed with "codex"`. Freezing today's
  choice into a committed file would make trying another agent an edit rather than a setting. Almost
  nothing in a kit is agent-specific anyway — network rules, install commands and ports belong to the
  project.
- `DRAUGR_KIT` entries resolve `<entry>.<agent>` before `<entry>`, so `.draugr/kit.codex` beats
  `.draugr/kit` and a library kit `lua.codex` beats `lua`. The escape hatch for kits that genuinely
  differ, without duplicating the ninety per cent that does not. A suffix rather than a subdirectory,
  because `.draugr/kit/codex/` would be indistinguishable from a kit that happens to contain a
  directory of that name.
- `dr-skills` no longer claims the store mounts at `~/.claude/skills`. There is **one** store — `sbx`
  collapses five per-agent host directories into a single namespace, per `sbx skills import --help` —
  and it varies only where that store appears: `~/.claude/skills` for claude, `~/.agents/skills` for
  codex. Both are read by their agent, measured on each side by asking the agent itself to list its
  skills with shell use forbidden. A marker sitting only in the store was named by Claude Code in a
  claude mound and by Codex in a codex one, and a second marker added *after* the codex mound was
  built appeared with no restart. So a skill in the store is in reach of every mound on the machine,
  whichever agent it runs — which is what makes reviewing it worth a command of its own.

### Fixed

- **`dr-skills` no longer skips hidden directories.** `list`, `diff` and `accept` globbed `*/`, which
  does not match a name beginning with a dot — so the review commands had a blind spot exactly where
  someone would want one. Measured against Claude Code 2.1.221: a store entry named `.hidden-probe`
  appears in Claude's own list of available skills like any visible one, while anything a level
  deeper is ignored. Depth is the limit, not the dot. Not hypothetical either — Codex writes
  `.system/` into its skills directory the first time it runs.
- **`dr-rm` and `dr-up --recreate` refuse while a host is open and not in the kit.** A rule added by
  `dr-policy --allow` is scoped to the sandbox and does not outlive it — measured, after `sbx rm`
  looking one up by id gives `policy or rule not found`. Recreating is exactly what you do once the
  build finally works, so without this the list that made it work would be destroyed in the act of
  making it permanent. Same shape as the existing refusal over unfetched commits, and cleared the
  same way: write it down, with `dr-kit adopt`.
- `dr-up`, `dr-kit validate` and `dr-doctor` catch a kit pinned to a different agent **before**
  creation, naming both agents. `sbx kit validate` accepts such a kit — the mismatch exists only at
  compose time — so Draugr reading the field itself is the only thing that could catch it. Same class
  as the kit-slug failure fixed in 0.1.0: sbx's own words, two steps from the cause.
- That check runs **before** `dr-up --recreate` removes anything. Written the obvious way first, it
  refused at the point of creation — which is *after* the removal, so a working mound was destroyed
  over a problem that had been visible on disk the whole time. Found by running it, not by reading
  it.
- The **first `dr-up` on a new project no longer reports "auto memory import failed"**. With
  `DRAUGR_MEM_SYNC=auto` the import runs on every `dr-up`, and a project that has never had a session
  has nothing in the store — which is the ordinary state of affairs, not a failure. `--if-empty` now
  treats an empty store as the no-op it is. Asked for explicitly, `dr-mem import` still says there is
  nothing there.

## [0.1.0] — 2026-08-19

### Fixed

- `dr-up` notices when a **creation-time setting** has changed since the mound was built — the mounts,
  the ports, the memory cap, the image, the agent. Those are frozen into the sandbox spec, so editing
  one and re-running `dr-up` was a silent no-op: you add a read-only mount for a sibling project,
  start a session, and the directory simply is not there with nothing on screen to say why. It now
  names the settings that differ and points at `dr-up --recreate`, or `dr-ports` when only ports
  changed. Recorded in `.draugr/create.applied`, gitignored beside `kit.applied`.
- A mound built before that record existed is not reported as drift. Unknown is not a change, and
  crying wolf on every `dr-up` is how a warning stops being read.
- `dr-status` and `dr-send` count `DRAUGR_DATA` files apart from uncommitted work, the way `dr-go`
  already did. `dr-status` was not merely noisy but **wrong**: "16 uncommitted change(s) — the clone
  will not have them" was false of every one of those files, which arrive by rsync before the agent
  starts. It now reads `clean apart from data` with the data on its own row, named with its
  transport. `dr-send` no longer lists them under a warning about work it could not send, since they
  were never travelling that way.
- `dr-sync` and `dr-status` tell **"the mound has never seen these"** apart from **"it has them and
  the agent has not merged them"**. `dr-send` leaves your commits at `refs/remotes/host/<branch>`
  inside the mound and deliberately does not move the agent's branch, so `draugr/<branch>` stays
  behind afterwards — and both commands answered "send them with `dr-send`" for ever. Sending again
  was a no-op, so the messages had no way out of the loop. They now say `dr-send --merge` once the
  commits are delivered. Told apart by mirroring the mound's own `host/*` refs into
  `refs/draugr/sent/*` on the existing fetch: no extra round trip, and outside `refs/remotes/` so it
  is never mistaken for a branch of the agent's to review.
- `dr-go` warns when a dirty data file is exempted from the clean-tree check while
  `DRAUGR_DATA_PUSH` is not `auto`. The exemption assumes something will carry the file; with push
  off nothing does, and the agent silently works from whatever the clone was built with — the exact
  staleness `DRAUGR_REQUIRE_CLEAN` exists to prevent, reached through the setting meant to make it
  safe.

### Documented

- **Where an extra mount lands**, which was nowhere in the docs and is the whole question when one
  project depends on the one next door. It appears at the mirrored path, so `C:\Code\TabuLua` is
  `/c/Code/TabuLua` and a sibling stays a sibling — `../TabuLua` from the clone resolves unchanged.
  Measured, along with `:ro` actually refusing writes and host edits being visible live.
- The mount is your **live working tree**, not a clone: uncommitted changes are readable inside the
  mound immediately. That is the difference from packaging a dependency as a kit, which freezes it at
  whatever you last published. Also that `dr-scan` does **not** look inside extra mounts.

First release that is ready to be used rather than read. Everything below was verified against
Docker Sandboxes `v0.37.1` on Windows 11 + WSL2, and 390 tests run in CI.

### The daily loop

- `dr-go` — preflight, create-or-start the mound, attach, launch the agent. The one command a
  session needs.
- `dr-sync`, `dr-log`, `dr-diff`, `dr-merge` — fetch what the agent committed onto
  `draugr/<branch>`, review it, accept it. Your `origin` is never touched.
- `dr-send`, `dr-cp` — push host commits into a running mound; pull uncommitted files back out.
- `dr-up`, `dr-shell`, `dr-stop`, `dr-rm`, `dr-ls`, `dr-status` — lifecycle, all idempotent.
- `dr-stop --all` stops every running sandbox on the machine, listing them and asking first. It
  deliberately reaches past the ones Draugr named, because a running mound holds a Hyper-V microVM
  open whoever created it. Needs no repository.

### Attaching

- **Ctrl+Z works.** It suspends the agent and hands you a shell inside the mound; `fg` returns to the
  session as you left it. One window, no second connection, no restart.
- `dr-go` and `dr-shell` attach over **ssh** rather than `sbx run` / `sbx exec`. Those reach the
  sandbox through `sbx.exe`, a *Windows* binary WSL runs over interop, so Ctrl+Z suspends the relay
  instead of the agent: the keystroke never arrives, the daemon stops hearing from its client, and
  the session dies with `inspect exec: context deadline exceeded`. Job control was the reason for
  running in WSL at all, and the original `sbx run` attach threw it away.
- The agent runs as a job of an interactive bash, started from `PROMPT_COMMAND`. Starting it from
  the rcfile instead hangs — bash has not enabled job control while it is still running its startup
  files. A normal exit is unchanged: the session ends and `dr-go` returns the agent's status, which
  works because a suspended job leaves `$?` at 148 and an exited one does not.
- `DRAUGR_ATTACH=sbx` keeps the old transport, without Ctrl+Z. `dr-shell --root` uses `sudo -s`
  under ssh, since ssh authenticates as the agent and the agent has passwordless sudo.

### Configuration

- Four layers — built-in defaults, `~/.config/draugr/config`, `<repo>/.draugr.conf`,
  `<repo>/.draugr.local.conf` — then `DRAUGR_*` environment variables, then flags.
- `dr-config` prints the merged result with the origin of every value.
- Trust on first use: a project config is executed when sourced, so its hash is recorded in
  `~/.config/draugr/trusted` and an unseen one is refused until `dr-trust` accepts it.
- A refused config is reported again, in red, at the **bottom** of `dr-config`. It was already
  warned about at the top, which is the wrong end of a thirty-row table to put the one line
  explaining why the table is wrong — and a skipped layer is otherwise indistinguishable from one
  that set nothing. Exit status stays `0`: nothing failed. `--files` marks it too.
- 29 keys, all documented in [docs/CONFIG.md](docs/CONFIG.md), with a test that fails if a key
  exists in code but not in the documentation.
- `DRAUGR_STOP_ON_EXIT` stops the mound when you leave the agent — last of all, after the sync, the
  memory export and the data pull, each of which needs it alive. Off by default: an idle mound holds
  ~1.4 GB, but a cold start costs 4.2 s against 0.36 s to attach to a live one, and stopping kills
  anything the kit serves through `publishedPorts` or `startup` commands.
- Every command's `--help` **is** its header comment, printed by `dr_help`, so the two cannot drift.
  It replaced a hand-counted `sed -n '2,Np' "$0"` in each script, where `N` had gone stale in 17 of
  27 commands — each ending its help with a stray `set -euo pipefail`, while `dr-status` had drifted
  the other way and truncated its own help mid-sentence. A test fails if any help contains a line of
  code.

### Safety

- `dr-scan` finds credential-shaped files the agent could read through the read-only mount.
  `DRAUGR_SCAN_FAIL=block` is the default, because `.gitignore` hides files from git, not from the
  filesystem. It also reports how many stashes exist, which it cannot see into: the read-only mount
  includes `.git`, so stashing a file removes it from the scan without removing it from the agent's
  reach.
- Hooks are trust-checked like configs. `.draugr/hooks/*` are scripts that run on the host, as you,
  so an agent-authored one arriving through a merge would otherwise execute at the next `dr-up`.
  `dr-trust` with no arguments offers the hooks alongside the configs.
- `dr-data pull` is reviewed rather than merely reported. It classifies what is arriving, warns about
  anything shaped like something you would run, and asks before transferring it. Paths are validated
  by Draugr itself — absolute, `..` or control characters stop the pull — rather than left to rsync's
  own sanitising.
- The `*.sbx` ssh block sends `LANG LC_*` instead of `*`. The wildcard leaked nothing against
  `sbx 0.37.1`, which honours no `AcceptEnv` at all, but it stood ready to forward every WSL variable
  the day that changes.
- `DRAUGR_REQUIRE_CLEAN` refuses to start a session with uncommitted work the clone cannot contain.
- `dr-rm` refuses to destroy unfetched commits or unexported memory, checking **every** branch in the
  mound. It previously asked about `DRAUGR_BRANCH` alone, so an agent that committed to a branch of
  its own — which agents habitually do — was reported as "nothing to lose".
- `dr-sync` and `dr-status` name any mound branch holding commits you have not merged. The fetch
  always covered every branch (`+refs/heads/*`); only the report was narrow, which made a session's
  work appear to vanish while it sat fetched on the host's own disk. Review one with
  `DRAUGR_BRANCH=<name> dr-diff`.
- `dr-sync --no-fetch` no longer requires the mound to exist, so "what did I keep?" is answerable
  after `dr-rm`.
- `dr-kit` wraps `sbx kit` and detects drift between the kits and the mound built from them.
- The kit `name:` `dr-init` writes is a slug of the project name, because `sbx` requires lowercase
  alphanumeric with hyphens. A repository called `TabuLua` previously produced a kit that failed at
  `dr-up` with an sbx error two steps from the cause; `displayName` keeps the original spelling.
  `dr-up` now names `dr-kit validate` when creation fails and kits are in play.
- `DRAUGR_KIT` is a **list**, because `sbx` merges kits rather than choosing between them — so a
  shared kit adds to the project's instead of replacing it. `dr-kit save <name>` and `dr-kit list`
  keep a library of named kits at `DRAUGR_KIT_STORE` (`~/.config/draugr/kits`), which any repo can
  name in one word. `dr-setup` creates it, alongside the ssh block — those are the only two
  machine-level things Draugr sets up. Drift covers the whole list, so a library kit another project
  edited shows up here.
- `dr-policy` shows the network rules actually in force, including the ~190 machine-wide defaults
  that apply whether or not your kit mentions them.

### Data and context

- `DRAUGR_DATA` moves large or half-processed files beside git rather than through it, by `rsync`
  over the same `ssh://` transport. One direction at a time, always.
- The `DRAUGR_REQUIRE_CLEAN` refusal names **only the files that blocked**, and says how many were
  exempt. It printed `git status --short` in full, so a repo with fifteen churning `.tsv` files and
  one stray script showed sixteen lines with the only real one at the bottom — and read as
  "`DRAUGR_DATA` is being ignored" when the exemption was working exactly as intended.
- `dr-data diff` shows what a pull would change as a real unified diff — the review step the data
  channel otherwise lacks, since there is no commit to read. Text files up to `DRAUGR_DATA_DIFF_MAX`
  are shown in full; binaries and anything larger are reported by name and size.
- `dr-mem` carries agent memory across `dr-rm`, translating the project key — which differs on
  every side of the boundary, and produces a directory the agent silently never reads if you copy
  it across untranslated.
- `dr-skills` treats the shared skills store as a reviewable artifact. It is the one path by which a
  sandbox can leave bytes on the host.

### Directories that are not repositories

- `DRAUGR_ON_MISSING_REPO=fail|create-add-all|create-data-only`. Clone mode requires a git
  repository, so the default is to refuse rather than fall back to something weaker. `create-data-only`
  builds a repo that tracks nothing, for folders of documents or data.

### Known limitations

- WSL on Windows only. The whole path story is WSL-specific.
- `dr-code` opens VS Code against the mound but does not manage extensions inside it.
- Review in `create-data-only` mode is `dr-data status` and `dr-data diff` rather than `dr-diff` and
  `dr-merge`; there are no commits, so there is no history to compare against and no partial accept.
- `DRAUGR_DATA_CHMOD` cannot keep a pulled file non-executable. DrvFs ignores `chmod`, so anything
  landing on a Windows drive is mode 0777 — which is why `dr-data` flags runnable-looking files by
  name instead.
- One repository per mound.

[Unreleased]: https://github.com/skunkiferous/draugr/compare/v0.14.1...HEAD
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
