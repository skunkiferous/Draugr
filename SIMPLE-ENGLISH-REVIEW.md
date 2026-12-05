# Simple English review plan

The review covers all 179 files tracked at commit `9b63634`.
Use Plain mode from Simple English 2.1.2. Review documentation, comments,
help, diagnostics, prompts, other text that scripts show, and `CHANGELOG.md`.
The two security review reports in the working directory are untracked.

## Work and checkpoints

1. Read each file for its intended audience and behavior. Use short sentences,
   clear actors, and precise terms.
2. Keep commands, flags, identifiers, paths, examples, protocol text, and
   quoted errors intact. Keep the published license wording.
3. When you change a message, search its callers, documentation, and tests
   for the original wording. Update assertions that match the text.
4. Run the tests and lint checks for the batch. Record checks that need Windows.
5. Mark each file when you finish the review. For a file still in progress,
   record the sections or functions that remain. Commit the batch and this
   checklist together.

To resume, read the latest checkpoint and run `git status --short`. Use the
unchecked list to pick up the next batch. If a guide has partial edits,
start at the section recorded in the checkpoints.

Before the last checkpoint, make sure that every file is accounted for.
Run the full test suite and lint checks.

## Progress

- Inventory recorded at `9b63634`. Begin with the shared CLI help, setup comments, and small user-facing commands.
- Reviewed 10 entry points. Updated the `dr-stop` output assertion in `tests/mound.bats`.
  The targeted Bats run passed 47 tests. Bash syntax and all four repository lint checks passed.
- Reviewed 12 setup files, including the installation guide, SSH templates, and CI comments. All 27 targeted Bats tests passed.
  Verified that the fenced examples in the setup guide match the previous version. The MIT license and SSH markers keep their standard wording.
- The full baseline run at the starting revision reported 1,707 passed, 1 failed, and 96 Windows-only skips.
  The failure was `trust survives the case the path was typed in` in `tests/paths.bats`.
- Reviewed the project and kit examples, the Forge disk guide, and the VS Code notes.
  Compared the fenced commands with the previous version and fixed an incoming link to the disk guide.
  Only that link has been reviewed in `docs/FORGE.md`. The 211 targeted Bats tests passed. A second run of 85 docs and config tests passed after editing the config example.
  Also fixed a ShellCheck warning in the installation message for a path already in `~/.bashrc`.
- Reviewed the remaining gateway and Ollama proxy templates and all four shipped skills.
  Verified that the network rules, nginx directives, and fenced commands match the previous version.
  Updated the Forge guidance assertions in `tests/skills.bats`. Its other tests still need a prose pass.
  All 134 targeted Bats tests passed. ShellCheck and the four repository lint checks passed.
  The gateway tests use mocks. This mound does not have a live Forge or nginx instance.
- Reviewed the trust, scan, and skills commands and their assertions and test prose in
  `tests/exposure.bats`, `tests/guards.bats`, and `tests/skills.bats`.
  The scan now describes potential credentials and the writable skills mount in older mounds.
  All 290 targeted tests passed. A final run of the 83 tests in the edited suites also passed.
  ShellCheck and all four repository lint checks passed.
- Reviewed the network policy, mound removal, and status commands. Updated assertions in
  `tests/mem.bats`, `tests/mound.bats`, `tests/policy.bats`, and `tests/sync.bats`.
  These four suites still need a full prose pass. The six-suite run passed all 422 tests,
  and a focused run passed 58 tests. ShellCheck and all four repository lint checks passed.
- Reviewed the design notes, agent support guide, four lint scripts, executable-path list,
  five test mocks, and the pseudo-terminal runner. The guides keep their headings and code blocks.
  Ran all four linters on the repo and on deliberate bad inputs. Verified that the runner keeps
  the child's output and status. Bats passed 156 tests for docs, repo, attach, and reach, then 71
  tests for docs and agent support.
- Reviewed nine Forge guest scripts covering SSH, vault mapping, network checks, naming,
  TightVNC, .NET Framework 3.5, and cleanup. Updated the preflight message assertion in
  `tests/layer.bats`, which still needs a full prose pass. The Forge run passed 314 tests
  and skipped 81 that need Windows. The follow-up filtered run also passed. All four
  repository lint checks passed.
- Reviewed ten Forge host helpers for SSH, disk paths, VM state and sizing, staging, vault setup,
  and AppSandbox configuration. Updated wording checks in `tests/forge-ps.bats` and
  `tests/layer.bats`. Both test files still need a full prose pass. The Forge run passed
  282 tests and skipped 96 Windows-only tests. A follow-up run passed 21 targeted checks.
  All four repository lint checks passed.
- Reviewed the dependency guide, the dr-dep command, and its test suite.
  The guide keeps its headings, configuration examples, and recorded output.
  The four-suite run passed 362 tests. The final dependency suite passed 52 tests.
  ShellCheck and all four repository lint checks passed.
- The full suite at checkpoint `799ddf7` reported 1,707 passed, 1 failed, and
  96 Windows-only skips. The only failure matched the starting revision. The Linux
  fixture for `tests/paths.bats` uses a case-sensitive filesystem.
- Reviewed the project configuration, initialization, and file copy commands, and
  `tests/cp.bats`. Updated the output samples in the opening of `docs/CONFIG.md`
  through "Where settings come from". Its later sections still need a pass.
  Updated assertions in `tests/config.bats` and `tests/mound.bats`. Their other
  comments and test names still need a pass. Bats passed 375 tests for configuration
  and initialization and 44 tests for file copy and documentation.
  ShellCheck and all four repository lint checks passed.
- Reviewed dr-send, dr-sync, and the workflow guide, and updated the wording assertions
  in `tests/sync.bats` and `tests/mound.bats`. Both files still need full prose passes.
  Verified that the workflow guide keeps its headings and fenced examples. All 223
  targeted Bats tests passed. ShellCheck and all four repository lint checks passed.
- Reviewed the changelog introduction and releases 0.14.1 through 0.13.0. All release
  headings are intact. The change log remains unchecked until the older releases have
  been reviewed. Resume there at 0.12.0.
- Reviewed the README, including the workflow, command tables, Forge, and shared skills.
  Replaced older descriptions of Forge access and writable skills with the version and
  setup that each claim applies to. Its headings and executable examples match the
  previous version. All 34 docs and repo tests passed.
  Next batch starts with the troubleshooting guide or resumes the changelog at 0.12.0.

- Reviewed the troubleshooting guide. All 99 documentation and diagnostic tests passed.
  The existing fenced examples match. The clipboard workaround now uses a fenced example.

- Reviewed dr-name and dr-migrate. Clarified the startup, dirty-tree, and
  automatic transfer messages in dr-go, the setup and model diagnostics in
  dr-doctor, and the help and gateway share messages in dr-up. Those three
  commands still need their remaining comments and diagnostics reviewed.
  Updated the assertions in tests/migrate.bats, tests/mound.bats, and
  tests/names.bats. The nine-suite run passed all 442 tests. After the final
  migration wording edits, all 24 migration tests passed. The troubleshooting
  guide now describes when the agent can read a stash.

- Reviewed the 0.12.0 release notes. Resume the changelog at 0.11.0.
  Reviewed the opening of the Claude Code plugin guide, the machine names
  in the configuration reference, the Forge introduction, the section on
  documenting shared patterns in the contributor guide, and the safety
  model introduction and first two risks through the skills opt-out heading.
  These guides still need the other sections reviewed. The headings and
  fenced examples match. All 34 documentation and repository tests passed.

- Reviewed the default agent module and the tests for agent selection,
  session environment, and the test harness. Also reviewed the test helper,
  AppSandbox mock, and PowerShell mock. The eight-suite run passed 379
  tests and skipped 15 Windows-only tests. A follow-up passed 51 tests
  and skipped the same 15 Windows-only tests. ShellCheck and all four
  repository lint checks passed.

- Reviewed the Forge gateway SMB helper and guest SSH key management.
  Updated output assertions in tests/forge.bats and tests/forge-gateway.bats.
  Both test files still need their own prose review. The seven-suite run
  passed 348 tests and skipped 96 checks that need Windows. The final
  gateway checks use mocked Samba and SSH.

- Reviewed the 0.11.0 release notes. The original headings and fenced
  examples match. Resume the changelog at 0.10.0.
- Reviewed the help and selected diagnostics in dr-archive, dr-data, dr-kit,
  dr-layer, dr-mem, dr-plugin, and dr-reach. Updated wording assertions in
  tests/archive.bats and tests/data.bats. These commands and test files still
  need their remaining prose reviewed. All 589 targeted Bats tests passed.
  ShellCheck and all four repository lint checks passed.

- Reviewed prose in the AppSandbox daemon, guest command, VM removal, and
  snapshot scripts. Clarified comments and file permission diagnostics in
  the opening and private-file sections of lib/common.sh. Updated the
  assertions in tests/config.bats. Reviewed the log, path, documentation,
  and repository test descriptions.
- A full run after the transfer and Forge share changes reported 1,707
  passed, 1 baseline path-case failure, and 96 Windows-only skips. The
  follow-up ten-suite run after the AppSandbox and private-file wording
  changes reported 505 passed, the same path-case failure, and 96 skips.
  The failing assertion needs a case-insensitive Windows drive fixture.
  The local fixture is case-sensitive.

- Finished the dr-go prose pass. The writable mount prompt names the
  working tree, and the data warnings explain when to run dr-data push.
  Updated the configuration example and the matching positive and negative
  assertions in tests/mound.bats. The full test-file prose pass is pending.
  All 307 targeted tests passed.
- Reviewed the 0.10.0 Added section. Resume at 0.10.0 Changed. The Claude
  Code plugin guide now describes the shared library and distinguishes
  older writable skills mounts from new read-only mounts. Its headings and
  fenced examples match. All 34 documentation and repository tests passed.

- Reviewed comments and test descriptions in the host binding and
  migration suites. All 73 tests passed.

- Reviewed the guest tool, VS Code, desktop capture, and manifest scripts.
  Updated the PATH comment assertions in tests/layer.bats. That test file
  still needs a prose review. The installer run passed all 383 tests. The
  follow-up run after the desktop and manifest edits passed all 316 tests.
- Reviewed the agent sign-in instructions and the session resume and attach
  settings in docs/CONFIG.md. The guide now sends Claude Code users to sign
  in inside the mound. Other sections still need review.

- Reviewed the remaining dr-doctor and dr-reach wording, plus the kit
  and mount sections of docs/CONFIG.md. Updated matching assertions in
  tests/doctor.bats and tests/reach.bats. These test files still need their
  prose reviewed. All 394 command tests and 193 configuration and
  documentation tests passed. ShellCheck and all four lint checks passed.

- Reviewed Forge desktop access and the viewer script. Reviewed the
  dr-forge help and selected doctor messages. Updated assertions in
  tests/forge.bats and tests/layer.bats. The remaining dr-forge
  comments and messages and those test files still need review.
  All 316 targeted tests passed after the output assertions were updated.
- Reviewed the mount and port configuration descriptions and kept their
  fenced examples. Reviewed the 0.10.0 Changed section of the changelog.
  Resume the release history under 0.10.0 Fixed.

- Reviewed the opening explanations in parents.ps1, probe.ps1, tunnel.ps1,
  and guest/reduce-churn.ps1. The rest of each file still needs review. All
  non-comment lines match the previous revision. The Forge, layer, and
  repository run passed all 296 tests for the first three files.
  The next Forge batch can start with the banner and supervisor checks in
  probe.ps1, then continue with the log messages in tunnel.ps1.

- Reviewed the safety guide sections on the source mount, shared project
  configuration, and trust record permissions. Resume docs/SECURITY.md
  at "The data channel has no commit to read". The 34 documentation and
  repository tests passed.
- Reviewed the MSYS2 installer wording and updated the retry message
  assertion in tests/layer.bats. All 148 targeted tests passed.
- The full run after the Forge command and viewer changes reported 1,707
  passes, 96 Windows-only skips, and the same baseline failure in
  tests/paths.bats. Linux treats MixedCase and mixedcase as different paths
  in this fixture. The remaining Forge installer and guide edits had their
  own targeted runs.

- Reviewed the diagnostic and host port test descriptions. All 116
  tests passed. The repository ShellCheck run and all four lint checks
  also passed. Start the next command batch with dr-archive and dr-data
  after their help and diagnostics checkpoint above. The release notes,
  Forge and configuration guides, shared library, and remaining tests
  have separate unchecked entries below.

- Finished the dr-archive and dr-data prose review. Updated output assertions
  in tests/archive.bats and tests/data.bats. Those files still need their own
  prose review. The transfer, documentation, and repository suites passed
  all 184 tests. The headings and fenced examples in the edited guides match.
- Reviewed the safety guide from "The data channel has no commit to read"
  through "The network policy". Resume at "Opening a port of your own machine
  to the mound". Reviewed the first four entries under 0.10.0 Fixed in the
  changelog. Resume at the paragraph that introduces the ten security review
  fixes.

- Finished the safety guide, including skills opt-out, host ports,
  credentials, local models, and Forge. The headings, explicit link
  anchors, and fenced examples match. All 34 documentation and
  repository tests passed.
- Reviewed the remaining Forge tunnel and guest disk comments and messages.
  The Forge run passed 296 tests and skipped 96 that require Windows.
  The PowerShell scripts still need a Windows run for live verification.
- Reviewed the incoming-file and local-model test descriptions and
  comments. All 76 tests passed. The commands and assertions match the
  previous revision. The CI ShellCheck command and all four repository
  lint checks passed for this session.

- Reviewed dr-kit, dr-layer, and the Codex plugin adapter. Updated the
  output assertions in tests/kits.bats and tests/layer.bats. Those test
  files still need their own prose review. The kit, layer, policy, docs,
  and repository run passed 286 tests. The plugin and incoming-file run
  passed 121 tests. ShellCheck and all four repository lint checks passed.
- Reviewed the ten 0.10.0 fixes from the security review of 0.9.0. Resume
  at the first dr-kit apply entry about v3 kits. The release headings and
  fenced examples match. All 34 documentation and repository tests passed.

- Finished the dr-mem command and its test suite. Clarified when exports
  stop, where conversation files are saved, and why an import can fail.
  Updated the matching assertions. All 299 targeted Bats tests passed.
  After the test prose edits, all 92 memory tests passed.
- Reviewed the 0.10.0 fixes for v3 kits, sandbox names, and host paths.
  Resume at the paragraph that introduces the last four security review
  fixes. The release headings and fenced examples match. All 34
  documentation and repository tests passed.

- Finished the Codex agent adapter and its test suite. Updated the
  memory and mound assertions for changed diagnostics. All 351 tests in
  the Codex, memory, mound, agent, model, and attach suites passed.
- Finished the 0.10.0 release notes, including the remaining security fixes.
  Resume at 0.9.0 Added. The release headings and fenced examples match.
  All 34 documentation and repository tests passed.

- Finished dr-up and the attach and missing-repository test suites.
  Updated assertions for missing kits, kit install errors, and automatic
  memory import. All 50 attach tests and 25 missing-repository tests passed.
- Reviewed the 0.9.0 and 0.8.0 release notes. The release headings and fenced
  examples match. All 34 documentation and repository tests passed.
  Resume at 0.7.0 Added.
- The full Bats run after the dr-up changes passed 1,707 tests and skipped
  96 Windows PowerShell tests. The only failure matched the baseline
  path-case test in tests/paths.bats. This mound's Linux fixture treats
  MixedCase and mixedcase as different paths.

- Finished the Forge parent-index and connection probe wording.
  Updated the banner message assertion in tests/forge.bats. That suite
  still needs its own prose review. The Forge, layer, and repository
  test run passed 296 tests and skipped 81 that require Windows.
  The CI ShellCheck command and all four repository lint checks passed.

- Reviewed the 0.7.0 and 0.6.0 release notes. The release headings and fenced
  examples match. All 34 documentation and repository tests passed.
  Resume at 0.5.0 Added.

- Finished the Claude Code adapter and plugin guide. Updated the two
  memory assertions for an export that stops. The agent, memory, mound,
  attach, and model run passed 317 tests. The docs, repo, and plugin run
  passed 81 tests. The plugin guide keeps its headings and fenced examples.

- Finished dr-plugin and its test suite. Clarified the library settings,
  build steps, and cleanup errors. Cleanup can stop after an earlier
  deletion, so the error no longer claims that nothing was deleted.
  Corrected the Codex selector in the plugin guide to DRAUGR_AGENT=codex.
  Updated matching assertions. All 144 targeted tests passed. ShellCheck
  and all four repository lint checks passed.

- Finished the configuration reference, including agent arguments, local
  models, data transfers, memory, dependencies, and Forge. The headings and
  fenced examples match. All 160 configuration, documentation, model, and
  repository tests passed.
- Reviewed the 0.5.0 release notes. The release headings and fenced examples
  match. All 34 documentation and repository tests passed.
  Resume at 0.4.0 Added.

- Reviewed comments and test names in the policy, Forge API, and Forge
  gateway suites, and comments in the sbx mock. The commands and assertions
  match the previous revision. The seven-suite sbx mock run passed 495
  tests. The Forge gateway and API run passed 32 tests and skipped 15 that
  need Windows PowerShell. All four repository lint checks passed.

- Finished the 0.4.0 through 0.1.0 release notes. The release headings,
  fenced examples, and release links match. All 34 documentation and
  repository tests passed.

- Reviewed the Forge guest installers for the Windows base, sign-in
  connectivity, and desktop automation. Updated the matching assertions
  in tests/layer.bats. That test file still needs its own prose review.
  The three guest copies of the PATH helper now describe the change with
  the same wording. The Forge, layer, documentation, and repository run
  passed 316 tests and skipped 81 that need Windows PowerShell.
- Finished the contributor guide and kept its headings and fenced
  examples. All 34 documentation and repository tests and all four lint
  checks passed.

- Reviewed the shared Forge shell functions and Windows VM startup,
  shutdown, key installation, tunnel, and viewer messages. Updated the
  Forge and gateway assertions and the gateway output wording in
  docs/FORGE.md. The Forge guide and tests/forge.bats still need their
  remaining prose reviewed. The six-suite run passed 348 tests and skipped
  15 that need Windows PowerShell. ShellCheck and the native-stderr lint
  passed.

- Finished dr-forge and the Windows guest initialization script. Updated
  assertions in tests/forge.bats for the changed diagnostics. The other
  comments and titles in that suite still need review. The guest
  initialization run passed 296 tests with 81 Windows-only skips. The
  final command run passed all 348 tests.
- Reviewed the opening of docs/FORGE.md through the base image tools and
  license notes. The headings and fenced examples match. All 34 docs and
  repository tests passed. Resume at "What is a layer, not the base".

- Reviewed the configuration test comments and names. The commands and
  assertions match the previous revision. All 65 configuration tests passed.
- Reviewed the Forge guide from "What is a layer, not the base" through
  "Rebuilding the layouts". The headings and fenced examples match, and
  all 34 documentation and repository tests passed. Resume at "Layers stack,
  and only the top one is AppSandbox's".
- Reviewed the archive test comments and names. The commands and
  assertions match the previous revision. All 78 archive tests passed.
- Reviewed data transfer and sync test comments and names. The commands
  and assertions match the previous revision. All 153 tests passed.
- Reviewed lib/common.sh from the opening through dr_sbx_disk_held.
  The missing-sbx message gives a Windows installation command and the
  variable to set for an existing installation. No assertions matched
  the changed wording. All 113 diagnostic, doctor, documentation, and
  repository tests passed. ShellCheck and all four lint checks passed.
  Resume at "Path translation". The private-file section had an earlier
  pass, as recorded above.
- Reviewed Forge provisioning through the host requirements, including
  guest script errors, reboot waits, and the .NET package check. Updated
  matching assertions in tests/layer.bats. The Forge, layer, and repository
  run passed 296 tests and skipped 81 that need Windows. Resume at
  "secrets on the host". The rest of the provisioning script and the layer
  test prose still need review.
- Reviewed the Forge guide through "Which directories exist, and which of
  them you keep". The headings and fenced examples match. All 34
  documentation and repository tests passed. Resume at "An updates layer,
  for when there are many project VMs".
- Reviewed the kit test comments and names. The commands and assertions
  match the previous revision. All 94 kit tests passed.
- The full suite at checkpoint `60f7436` passed 1,707 tests and skipped 96
  that need Windows. Its one failure was the baseline path-case test in
  tests/paths.bats. The focused path and repository run passed 119 tests
  and reproduced the same failure.
- Reviewed path translation, repository helpers, configuration defaults,
  and source tracking in lib/common.sh. Clarified path errors and hints
  for the two retired port keys. Corrected the comments to describe the
  first recorded source of a retired value. All 208 targeted tests,
  ShellCheck, and all four repository lint checks passed. Resume at
  "Named host values".
- Reviewed the Forge guide through "The loopback adapter", including
  update layers, asset migration, VNC, and clipboard failures. Its
  headings and fenced examples match. All 34 documentation and
  repository tests passed. Resume at "The backend: AppSandbox".
- Reviewed Forge PowerShell test names and comments. The commands,
  fixtures, and assertions match the previous revision. The Forge, layer,
  and repository run passed 296 tests and skipped 81 that need Windows.
- Reviewed the secrets and password prompts in Forge provisioning.
  Resume at "0. create the VM, if asked to". Reviewed the start of
  lib/forge/layer.ps1 through its AppSandbox shutdown message. Resume at
  "elevation". The Forge, layer, and repository tests passed, and all four
  repository lint checks passed.
- Reviewed the AppSandbox backend and gateway network sections of the
  Forge guide. The text now describes the GPU modes that Forge accepts.
  All 34 documentation and repository tests passed. Resume at "The
  channel: how the mound reaches the forge".
- Reviewed mound lifecycle test names and comments. The commands,
  fixtures, and assertions match the previous revision. All 122 tests
  passed. The checklist covers all 179 files from the starting revision.
  Six entries remain open below.
- Finished the Forge layer script and the layer test prose. Clarified
  status and error messages for disk selection, freeze, adoption, and
  removal. Updated assertions in both layer and Forge tests. The Forge,
  layer, documentation, and repository run passed 316 tests and skipped
  81 that need Windows. The separate layer run passed all 114 tests.
  All four lint checks passed.
- Finished the Forge provisioning script, including VM creation, guest
  setup, gateway checks, and the final instructions. Updated the status
  checks in tests/layer.bats. The Forge, layer, documentation, and
  repository run passed 316 tests and skipped 81 that need Windows.
  All four lint checks passed.
- Reviewed the Forge guide from "The channel: how the mound reaches the
  forge" through "What crosses". Its headings and fenced examples match.
  All 34 documentation and repository tests passed. Resume at "How the
  agent works the UI".
- Finished the Forge shell test comments and names. The commands,
  fixtures, and assertions in that prose pass match the previous
  revision. All 168 Forge tests passed.
- Reviewed named host bindings, configuration loading, and agent module
  selection in lib/common.sh. Clarified binding and resume errors and
  updated the matching test. All 499 targeted tests passed. Bash syntax,
  ShellCheck, and all four lint checks passed. Resume at "Trust". The
  private-file checks in that section had a pass earlier.
- Reviewed the Forge guide from "How the agent works the UI" through
  "Discovery is expensive; repetition should not be". Its headings and
  fenced examples match. All 34 documentation and repository tests passed.
  Resume at "Technique notes that cost hours to find".
- Reviewed the Forge technique notes through "Considered: Claude
  Desktop's computer use". All 34 documentation and repository tests
  passed. Resume at "Backup and rollback".
- Reviewed trust and private-file comments and output in lib/common.sh.
  Updated the configuration guide example and the trust warning test.
  All 239 targeted tests passed. Resume at "The shared preamble".
- The full suite at `9bd8f66` found an outdated assertion for invalid
  DRAUGR_AGENT_CONTINUE values. Updated it to match the current message.
  The baseline path-case test still failed.
- Finished the Forge guide, including rollback, security, command setup,
  gateway generation, and layers. Its headings, anchors, and fenced
  examples match. All 34 documentation and repository tests passed.
- Reviewed lib/common.sh from "The shared preamble" through the SSH
  attach helpers. Updated examples and assertions for skipped settings,
  renamed settings, host bindings, and model endpoints. All 455 targeted
  tests, ShellCheck, and all four repository lint checks passed.
  Resume at "Sandbox identity and state".
- Reviewed sandbox identity, state, and data helpers in lib/common.sh.
  Clarified daemon and rsync errors and updated the mound test assertions.
  The 661-test run found one outdated state assertion. After the update,
  all three focused state tests passed. Resume at "Kits".
- Reviewed kit selection, kit stamps, network policy, and host ports in
  lib/common.sh. All 309 targeted tests passed. Bash syntax, ShellCheck,
  and the comments and exit-status lint checks passed.
  Resume at "Values that are fixed at creation".
- Reviewed creation stamps, skills, memory paths, staging, incoming files,
  and archive checks in lib/common.sh. Updated the matching assertions.
  The 494-test run found one outdated stamp warning assertion. All three
  focused stamp tests passed after the update. Bash syntax and ShellCheck
  passed. Resume at "git to and from the mound".
- Finished lib/common.sh, including Git transfers, dependency claims,
  and hooks. Updated the dependency and configuration examples and
  the matching tests. All 179 files from the starting revision are
  now checked.
- The final full Bats run at `ec48ea5` passed 1,707 tests and skipped
  96 that require Windows PowerShell. Its only failure was
  `trust survives the case the path was typed in` in tests/paths.bats.
  A separate run at the starting commit `9b63634` reproduced the
  same failure on the case-sensitive Linux fixture. ShellCheck and
  all four repository lint checks passed. Git confirmed that every
  file from the starting revision appears once in this checklist.

## Documentation and release notes

- [x] `CHANGELOG.md`
- [x] `README.md`
- [x] `docs/AGENT-SUPPORT.md`
- [x] `docs/CLAUDE_PLUGINS.md`
- [x] `docs/CONFIG.md`
- [x] `docs/DEPENDENCIES.md`
- [x] `docs/DESIGN.md`
- [x] `docs/FORGE-DISKS.md`
- [x] `docs/FORGE.md`
- [x] `docs/HACKING.md`
- [x] `docs/SECURITY.md`
- [x] `docs/SETUP.md`
- [x] `docs/TODO-host-vscode.md`
- [x] `docs/TROUBLESHOOTING.md`
- [x] `docs/WORKFLOW.md`

## Project configuration and install files

- [x] `.gitattributes`
- [x] `.githooks/pre-commit`
- [x] `.github/workflows/ci.yml`
- [x] `.gitignore`
- [x] `.vscode/settings.json`
- [x] `LICENSE`
- [x] `install.sh`

## Commands

- [x] `bin/dr`
- [x] `bin/dr-archive`
- [x] `bin/dr-code`
- [x] `bin/dr-config`
- [x] `bin/dr-cp`
- [x] `bin/dr-data`
- [x] `bin/dr-dep`
- [x] `bin/dr-diff`
- [x] `bin/dr-doctor`
- [x] `bin/dr-forge`
- [x] `bin/dr-go`
- [x] `bin/dr-hostport`
- [x] `bin/dr-init`
- [x] `bin/dr-kit`
- [x] `bin/dr-layer`
- [x] `bin/dr-log`
- [x] `bin/dr-ls`
- [x] `bin/dr-mem`
- [x] `bin/dr-merge`
- [x] `bin/dr-migrate`
- [x] `bin/dr-name`
- [x] `bin/dr-plugin`
- [x] `bin/dr-policy`
- [x] `bin/dr-ports`
- [x] `bin/dr-reach`
- [x] `bin/dr-rm`
- [x] `bin/dr-scan`
- [x] `bin/dr-send`
- [x] `bin/dr-setup`
- [x] `bin/dr-shell`
- [x] `bin/dr-skills`
- [x] `bin/dr-status`
- [x] `bin/dr-stop`
- [x] `bin/dr-sync`
- [x] `bin/dr-trust`
- [x] `bin/dr-up`

## Shared shell code and agent adapters

- [x] `lib/agents/claude.sh`
- [x] `lib/agents/codex.sh`
- [x] `lib/agents/default.sh`
- [x] `lib/common.sh`
- [x] `lib/plugins/codex.sh`

## Forge scripts

- [x] `lib/forge/banner.ps1`
- [x] `lib/forge/common.sh`
- [x] `lib/forge/daemon.ps1`
- [x] `lib/forge/forward.ps1`
- [x] `lib/forge/gateway-shares.sh`
- [x] `lib/forge/guest.ps1`
- [x] `lib/forge/guest/authorize-key.ps1`
- [x] `lib/forge/guest/cleanup.ps1`
- [x] `lib/forge/guest/harden-sshd.ps1`
- [x] `lib/forge/guest/install-automation.ps1`
- [x] `lib/forge/guest/install-base-tools.ps1`
- [x] `lib/forge/guest/install-guest-base.ps1`
- [x] `lib/forge/guest/install-msys2.ps1`
- [x] `lib/forge/guest/install-netfx3.ps1`
- [x] `lib/forge/guest/install-screen-server.ps1`
- [x] `lib/forge/guest/install-shot.ps1`
- [x] `lib/forge/guest/install-tunnel-key.ps1`
- [x] `lib/forge/guest/install-vscode.ps1`
- [x] `lib/forge/guest/install-windows-online.ps1`
- [x] `lib/forge/guest/mount-vault.ps1`
- [x] `lib/forge/guest/preflight.ps1`
- [x] `lib/forge/guest/reduce-churn.ps1`
- [x] `lib/forge/guest/revoke-key.ps1`
- [x] `lib/forge/guest/set-computer-name.ps1`
- [x] `lib/forge/guest/write-manifest.ps1`
- [x] `lib/forge/guestexec.ps1`
- [x] `lib/forge/hostkey.ps1`
- [x] `lib/forge/init.ps1`
- [x] `lib/forge/layer.ps1`
- [x] `lib/forge/layerpath.ps1`
- [x] `lib/forge/parents.ps1`
- [x] `lib/forge/probe.ps1`
- [x] `lib/forge/provision.ps1`
- [x] `lib/forge/rm.ps1`
- [x] `lib/forge/screen-access.ps1`
- [x] `lib/forge/screen.ps1`
- [x] `lib/forge/sizing.ps1`
- [x] `lib/forge/snap.ps1`
- [x] `lib/forge/sshauth.ps1`
- [x] `lib/forge/tunnel.ps1`
- [x] `lib/forge/vault-access.ps1`
- [x] `lib/forge/vm.ps1`
- [x] `lib/forge/vmscfg.ps1`
- [x] `lib/forge/vmstate.ps1`

## Templates and shipped skills

- [x] `share/config.example`
- [x] `share/cpp-kit.example/README.md`
- [x] `share/cpp-kit.example/spec.yaml`
- [x] `share/gateway.example/README.md.in`
- [x] `share/gateway.example/draugr.conf.in`
- [x] `share/gateway.example/hooks/post-up`
- [x] `share/gateway.example/kit/spec.yaml`
- [x] `share/gateway.example/kits/base/spec.yaml`
- [x] `share/gateway.example/kits/unreal/spec.yaml`
- [x] `share/kit-v3.example/spec.yaml`
- [x] `share/kit.example/spec.yaml`
- [x] `share/ollama-proxy/README.md`
- [x] `share/ollama-proxy/nginx.conf.template`
- [x] `share/ollama-proxy/ollama-proxy`
- [x] `share/project.example`
- [x] `share/skills/draugr-handoff/SKILL.md`
- [x] `share/skills/draugr-kit/SKILL.md`
- [x] `share/skills/draugr-recreate/SKILL.md`
- [x] `share/skills/draugr/SKILL.md`
- [x] `share/ssh-config-forge-mound.snippet`
- [x] `share/ssh-config-forge.snippet`
- [x] `share/ssh-config.snippet`

## Tests, fixtures, and lint scripts

- [x] `tests/agents.bats`
- [x] `tests/appsandbox_mock.py`
- [x] `tests/archive.bats`
- [x] `tests/attach.bats`
- [x] `tests/codex.bats`
- [x] `tests/config.bats`
- [x] `tests/cp.bats`
- [x] `tests/data.bats`
- [x] `tests/dep.bats`
- [x] `tests/diag.bats`
- [x] `tests/docs.bats`
- [x] `tests/doctor.bats`
- [x] `tests/env.bats`
- [x] `tests/executable-paths.sh`
- [x] `tests/exposure.bats`
- [x] `tests/forge-api.bats`
- [x] `tests/forge-gateway.bats`
- [x] `tests/forge-ps.bats`
- [x] `tests/forge.bats`
- [x] `tests/guards.bats`
- [x] `tests/harness.bats`
- [x] `tests/helper.bash`
- [x] `tests/incoming.bats`
- [x] `tests/kits.bats`
- [x] `tests/layer.bats`
- [x] `tests/lint-comments.sh`
- [x] `tests/lint-inverted.sh`
- [x] `tests/lint-native-stderr.sh`
- [x] `tests/lint-pkill-scope.sh`
- [x] `tests/mem.bats`
- [x] `tests/migrate.bats`
- [x] `tests/missingrepo.bats`
- [x] `tests/mocks/ip`
- [x] `tests/mocks/netsh.exe`
- [x] `tests/mocks/pgrep`
- [x] `tests/mocks/powershell.exe`
- [x] `tests/mocks/sbx`
- [x] `tests/mocks/ss`
- [x] `tests/mocks/ssh`
- [x] `tests/model.bats`
- [x] `tests/mound.bats`
- [x] `tests/names.bats`
- [x] `tests/paths.bats`
- [x] `tests/plugin.bats`
- [x] `tests/policy.bats`
- [x] `tests/pty_run.py`
- [x] `tests/reach.bats`
- [x] `tests/repo.bats`
- [x] `tests/skills.bats`
- [x] `tests/sync.bats`
