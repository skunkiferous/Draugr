# Draugr security review through 2a59b16

This review covers six commits in `1506676^..2a59b16`, including both endpoints.

| Commit | Subject |
|---|---|
| `1506676` | Post Simple English Review fixes |
| `0c887d8` | Fixed CI |
| `3e7aa2d` | Version 0.15.0 |
| `0e563ba` | Minor dr-trust fix |
| `dc9c01d` | Forge draugr-exec and draugr-visible |
| `2a59b16` | Minor doc fix |

## Medium · A visible job can run after cancellation reports success

The runner claims a job under the queue lock, releases the lock, and starts the child before it records the child's PID. During that handoff, `draugr-job stop` can see an accepted job with no PID, write `stopped`, and return success. The runner rereads the record after claiming but checks only that it exists. It can start the canceled script and overwrite the stopped state. For jobs that already have a PID, the stop command also suppresses task and process stop errors before reporting success. An operator cannot rely on the result to prevent or end an unwanted action on the guest desktop. [Runner claim and launch](lib/forge/guest/install-visible.ps1#L894) · [Job start](lib/forge/guest/install-visible.ps1#L796) · [Cancellation](lib/forge/guest/install-exec.ps1#L689)

Serialize cancel and launch under the same queue lock. Require a final state check before starting a child. For an active job, confirm that the intended job's processes ended before recording `stopped`. Verify process identity with the actual start time and a stable process handle. The current check accepts missing or unreadable start times and a window that can include a reused PID. [Process identity check](lib/forge/guest/install-exec.ps1#L439) · [Current cancellation test](tests/forge-ps.bats#L1462)

## Medium · The interactive task relies on inherited permissions for executable queue files

Both installers create the shared job store without setting or validating its access controls. The scheduled task runs as the installer account in its interactive session. It runs the script from any job directory with an accepted visible record. If an existing guest grants another local account write access to the store or queued files, that account can influence what runs in the Forge account's desktop session. Read access can also expose submitted scripts and logs. The effective permissions on a live Windows guest were outside this run. [Store creation in the exec installer](lib/forge/guest/install-exec.ps1#L88) · [Store creation in the visible installer](lib/forge/guest/install-visible.ps1#L119) · [Queue selection](lib/forge/guest/install-visible.ps1#L700) · [Task identity](lib/forge/guest/install-visible.ps1#L999)

Restrict writes to the intended Forge identity and administrators. Validate ownership and effective permissions on existing installations, reject junctions and links at the store and job files, and verify an existing task's action and account before reusing it. Treat the job store as executable input with confidential contents. [Task reuse](lib/forge/guest/install-visible.ps1#L997) · [Files written on submission](lib/forge/guest/install-visible.ps1#L319)

## Medium · Image cleanup can report success with job data still on disk

Cleanup reports the original size of the job store as freed before it tries to remove it. Removal errors are suppressed, and there is no final check for remaining files. Provisioning treats a successful exit as cleanup success. A locked log, a queued script, or concurrent activity can leave private job data in a disk that the operator then copies into a base image. [Cleanup report and deletion helper](lib/forge/guest/cleanup.ps1#L29) · [Job store cleanup](lib/forge/guest/cleanup.ps1#L64) · [Provisioning result](lib/forge/provision.ps1#L1157) · [Current cleanup test](tests/forge.bats#L1734)

Quiesce the queue before image cleanup, verify that the store is empty or absent, and return a failure if job data remains. Test a failed deletion and confirm that provisioning reports the failure.

## Low · The log cap only applies after a job exits

The runner redirects both streams to files and trims them after the child exits. A long build can fill guest storage while it runs, and an interrupted job can leave its logs untrimmed. The documented retention counts apply when someone runs `draugr-job prune`. The shipped launchers do not call it. [Log handling during and after a job](lib/forge/guest/install-visible.ps1#L816) · [Manual pruning](lib/forge/guest/install-exec.ps1#L728) · [Documented retention](docs/FORGE.md#L2664)

Bound storage while jobs run and apply retention automatically, or document the post-run trimming and manual cleanup requirements.

## Low · The Forge skill gives conflicting advice about SSH logon state

The guide explains that a command can reuse a master connection's Windows logon. The same guide and the shipped agent skill say each call starts a separate logon and loses earlier SMB mounts. A fresh PowerShell process on the same connection can still have access to resources opened in the earlier logon. The safety guide already explains that key removal preserves existing SSH sessions. Make clear that new commands on a retained master also share that existing authorization. [Earlier guidance in the Forge guide](docs/FORGE.md#L2555) · [Updated logon explanation](docs/FORGE.md#L2800) · [Shipped agent skill](share/skills/draugr/SKILL.md#L108) · [Key revocation guidance](docs/SECURITY.md#L735)

The new doctor message also treats an old master as the cause of a missing PATH entry. The probe checks file presence and command resolution, without inspecting the master or the machine PATH. The printed `ssh -O exit` command requires a destination. Present multiplexing as one possible cause. When the advice refers to a mound connection, name the Forge alias and tell the reader which client owns the socket. Closing a master can interrupt other jobs on that connection. [Probe checks](lib/forge/probe.ps1#L312) · [Doctor message](bin/dr-forge#L988) · [Mound socket location](docs/FORGE.md#L2531)

## Verification

The eight affected Bats suites passed 542 tests and skipped 111 that require Windows PowerShell. Bash syntax, ShellCheck, the native stderr lint, and Git's whitespace check passed. The local OpenSSH client returned usage and exit status 255 for the diagnostic command without a destination. Job cancellation, permissions, and image cleanup findings come from source review. The live scheduler and SMB behavior require a Windows guest.
