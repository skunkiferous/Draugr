# Draugr security review through ae8ab86

**Fix Forge key recovery first.** A new sandbox can inherit administrator access to a Windows guest when it has the same name as a previously authorized mound. Until Draugr can verify which project owns the replacement, require an explicit `dr-forge key add` for a new key.

## Scope

I reviewed all 13 commits in `a76188e..ae8ab86`, covering 55 changed files. The host and the mound both pointed to `ae8ab86`. The previous report was committed in `74d8a2a`. The follow-up commit titled “Security Review” was `a76188e`, so I excluded it. The two SSH guidance commits have identical trees. Both are in the history through the merge.

| Commit | Change |
|---|---|
| `9f238c8` | Forge SSH logon and PATH guidance |
| `0b0e9dc` | Same guidance on the host branch |
| `d409f77` | Corrections to the SSH guidance |
| `94db501` | Forge job fixes |
| `2f49235` | Further Forge job fixes |
| `660e520` | WSL drive paths in starter kits |
| `284e5bb` | Checks for linked stores and directories |
| `5fda992` | Fewer visible windows during tests |
| `d659628` | Merge of the mound branch |
| `33c50a1` | Forge jobs and WSL drive path wording |
| `38a25e4` | Follow-up changes to permissions guidance, messages and tests |
| `35849e3` | Version 0.16.0 |
| `ae8ab86` | Forge key recovery, Git remote checks, network approvals and shared port definitions |

## High · A reused mound name can inherit Forge administrator access

`dr-forge up` checks every running sandbox, including those created outside Draugr. It treats a matching guest key comment and missing key files as proof of a rebuild. It then enrolls the public key supplied by that sandbox. `dr-up` also does this for projects configured to reach Forge. Neither path verifies that the new sandbox belongs to the project that received the original grant.

The default name comes from the last directory in the project path. I confirmed that two projects in different directories named `app` both produce `draugr-app`. Removing a mound leaves the guest entry behind. If the name is reused, the replacement can receive a new administrator key without a separate decision. Signing in still requires a route to the guest. The reverse check is also weak. The doctor calls a key healthy when both files and the comment exist, even if the public keys differ.

**Fix.** Require explicit enrollment unless the host can tie the rebuild to the original trusted project, VM and grant. Compare key fingerprints before reporting a match. Test two distinct projects with the same default name, an unrelated sandbox, and a mismatched key pair.

[Name generation](lib/common.sh#L2421) · [Running sandboxes](lib/common.sh#L2656) · [Removal](bin/dr-rm#L139) · [Key classification](lib/forge/common.sh#L442) · [Forge startup](bin/dr-forge#L302) · [Mound startup](bin/dr-up#L536) · [Guest privileges](docs/SECURITY.md#L721)

## Medium · Automatic recovery can undo a completed revocation

Forge startup reads the guest key list once. A later write uses the same operation as a first enrollment. The guest locks each individual operation, but the write still adds a key if the old entry has disappeared. If an operator revokes the grant after the list was read and before the write, recovery can restore access. A concurrent key rotation can also be overwritten.

**Fix.** Give automatic recovery a replace-only operation. Under the guest key lock, require exactly one entry with the expected name and old fingerprint. Stop if it changed or disappeared. Reserve creation for explicit enrollment. Test a revocation and a rotation between the initial read and the update.

[Cached list](bin/dr-forge#L302) · [Key update](lib/forge/common.sh#L341) · [Guest call](lib/forge/guest.ps1#L181) · [Lock and current entries](lib/forge/guest/authorize-key.ps1#L118) · [Add when absent](lib/forge/guest/authorize-key.ps1#L184)

## Medium · The interactive runner skips the store path check

The submitter checks the store and its parents. The generated runner defines the same helper but calls it only for the pruning program. It enumerates the store and reads job records before checking individual job directories and scripts. If the store or a parent has been redirected since installation, ordinary files under that target can run in the signed-in user's session. This requires control of the path or an existing misconfiguration. The guide says the runner rejects such a store.

**Fix.** Check the complete store path before each scan, and validate the job directory before reading its record. Refuse unreadable paths. Test the generated runner directly with a linked store and a linked parent. The existing source test counts helper definitions and distinct argument names across files, so it misses the absent call.

[Submitter](lib/forge/guest/install-visible.ps1#L528) · [Runner scan](lib/forge/guest/install-visible.ps1#L950) · [Pruning check](lib/forge/guest/install-visible.ps1#L1224) · [Source test](tests/forge.bats#L2133) · [Guide](docs/FORGE.md#L2792)

## Medium · Image cleanup can still miss private job files

Cleanup now catches a locked log it can list. It suppresses deletion and enumeration errors, so a directory it cannot read can still yield a count of zero. It checks the count once, before the rest of cleanup, while submissions can continue. There is also a path mismatch. The installer recommends moving a writable store and accepts `-Store`, but cleanup always checks `C:\Draugr\jobs`. A successful cleanup can leave scripts and build logs in a base image.

**Fix.** Use the actual configured store throughout installation, job management and cleanup. Stop new submissions and check for active jobs before deletion. Treat any failure to verify removal as a failed cleanup. Recheck before image capture. Cover an unreadable directory, a relocated store and a submission during cleanup in Windows tests.

[Store option](lib/forge/guest/install-visible.ps1#L42) · [Relocation advice](lib/forge/guest/install-visible.ps1#L230) · [Removal and count](lib/forge/guest/cleanup.ps1#L71) · [Fixed path](lib/forge/guest/cleanup.ps1#L134) · [Final decision](lib/forge/guest/cleanup.ps1#L198) · [Provisioning](lib/forge/provision.ps1#L1162)

## Medium · Cancellation can still stop an unrelated process

The shared queue lock now covers launch and the PID write. The remaining risk is how `draugr-job stop` identifies a running process. It accepts a missing or unreadable start time and a start time from one minute before to five minutes after the recorded time. The runner now records the child's own start time. A different process that reuses the PID can pass the check. The stop command then selects the process again by PID.

**Fix.** Record the full process creation time. Open the process once, verify that time and stop it through the same handle. Refuse to stop a process whose identity cannot be verified. Test stale records with a close but different creation time, a missing time and an unreadable time. Keep the queue lock tests.

[Recorded child identity](lib/forge/guest/install-visible.ps1#L1099) · [Identity check](lib/forge/guest/install-exec.ps1#L631) · [Stop and confirmation](lib/forge/guest/install-exec.ps1#L918) · [Current tests](tests/forge-ps.bats#L1507)

## Medium · The operator cannot see which ports an approval will open

With the repository's mock queue, I checked two requests for the same host on ports 80 and 443. `--pending` showed one host. The confirmation for `--approve` showed two requests and neither port. The command obtains a fresh list and approves every matching request for that mound and host. A port added since the operator read the report can be included. The rules last for the lifetime of the mound and can be saved in the kit.

**Fix.** Show the exact destination ports in the report and again before confirmation. Let the operator select a single port. Answer only the displayed request IDs and clearly report partial success. Test a second port arriving between listing and confirmation.

[Host grouping](bin/dr-policy#L151) · [Selection and confirmation](bin/dr-policy#L250) · [Response loop](bin/dr-policy#L280) · [Two-port test](tests/policy.bats#L668)

## Medium · Git repair commands include unquoted repository data

`dr-doctor` prints commands for the operator to paste into a shell. It inserts the working directory and branch name directly. A valid branch name such as `release&docs` appeared unchanged in both suggested commands in a local fixture. The shell interprets the ampersand as syntax. Spaces in a project path also break the commands. The risk arises when someone copies the advice. The doctor itself only prints it.

**Fix.** Quote each complete argument for the target shell, including each Git configuration key. Test a path with spaces and a branch with shell punctuation. Check that the advice refers to exactly that repository and branch.

[Printed commands](bin/dr-doctor#L414) · [Current test](tests/doctor.bats#L624)

## Low · Automatic pruning can delete directories it cannot identify

The runner now invokes pruning whenever the queue empties. The pruning code includes every ordinary subdirectory in the store and treats a missing, unreadable or invalid record as a finished job. Once enough newer directories exist, it deletes that directory recursively. This can discard evidence from an interrupted job or unrelated files in a directory that an operator chose as a replacement store. The deletion counters also increase when removal fails.

**Fix.** Require a dedicated store and a recognizable job directory with a valid terminal record before automatic deletion. Flag unknown directories for inspection. Count only successful removals. Test an unreadable record and an unrelated directory beyond the retention limit.

[Automatic pruning](lib/forge/guest/install-visible.ps1#L1220) · [Directory selection](lib/forge/guest/install-exec.ps1#L602) · [Deletion](lib/forge/guest/install-exec.ps1#L954)

## Low · The Git remote check can miss a push into a mound

The new check reads the first fetch URL and each branch's upstream. Git can use a separate push URL or a push-specific remote. In a temporary repository with an ordinary HTTPS fetch URL and an SSH push URL pointing to a mound, Git listed both routes and the doctor gave no warning. This matters when an operator relies on the check to tell where code will go.

**Fix.** Check all effective push URLs and account for branch and repository push overrides. Report fetch and push destinations separately. Test a split fetch and push configuration.

[Remote check](bin/dr-doctor#L389) · [Workflow guidance](docs/WORKFLOW.md#L462)

## Follow-up on the previous review

The ordinary claim-to-launch race now has a shared lock. The installers compare the scheduled task's action, account and logon type. They report unexpected permissions and leave changes to the operator. The SSH guidance now distinguishes a fresh process from a reused logon. The runner warns when a log exceeds its limit and prunes finished jobs when the queue drains. A live log can still fill the disk before the job ends.

## Verification and limits

- I checked the commit list and the combined diff against both copies of the repository. I used temporary Git repositories and the supplied sandbox mock to check name collisions, Git destinations, printed repair commands and approval prompts. I made no live network grants or Forge key changes.
- Of 1,972 Bats tests, 1,817 passed on the full run, 9 failed because of the fixture paths and 146 required Windows PowerShell. All 9 passed when rerun with the CI drive layout in a private mount namespace. That gives 1,826 passes and 146 skips.
- Bash syntax, ShellCheck, all four repository lint checks and Git's whitespace check passed.
- The Windows findings come from source review. I could not verify the live scheduler, Windows access controls, concurrent guest key updates or image contents on this Linux host.
