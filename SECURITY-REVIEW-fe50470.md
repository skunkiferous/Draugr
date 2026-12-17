# Security review of fe50470

**Protect the shared Codex library from writes first.** A mound with an existing writable mount can change the packages and receipt that other projects now use automatically. Until Draugr checks for this, keep the store outside every directory that a mound can write to.

I reviewed only `fe50470` (“Fixed Codex Plugin library”), the single commit in `bb37444..fe50470`. It changed 18 files. The host and the mound both pointed to `fe50470` at review time. I found one conditional high risk, three medium risks and three low risks.

## High · A writable mount can supply plugins to other projects

When a configured mount covers the library or a parent directory, Draugr strips the access suffix before it decides to omit its read-only mount. It passes the original access mode to `sbx` and still requests the generated install kit. I confirmed this with `:rw` on both the Codex directory and its parent. A read-only parent stayed read-only.

This requires write access that the operator already granted. The new risk is the reach of a change to that shared store. One writable mound can alter package files or the list of enabled plugins after publication. Other Codex projects can then install changed instructions at creation without selecting that library in their own configuration. The security guide promises read-only access.

**Fix.** Reject writable overlaps before creation, including writable subdirectories, aliases and mounts with an unknown effective mode. Check all mounts even when one already covers the library read-only. Test each overlap and keep a read-only parent as a control.

[Mount selection](lib/common.sh#L4088) · [Access passed to sbx](bin/dr-up#L148) · [Installation](lib/common.sh#L4130) · [Security guide](docs/SECURITY.md#L18)

## Medium · Skipping a project file can undo a plugin opt-out

The access check stops commands when Draugr skips an untrusted file that sets mounts or kits. It misses three settings that now determine whether to mount a host directory and which packages to install. They are `DRAUGR_PLUGIN_AUTO`, `DRAUGR_PLUGIN_STORE` and `DRAUGR_AGENT`. Automatic installation defaults to true.

I configured Codex and an enabled library on the machine, then approved a project file containing only `DRAUGR_PLUGIN_AUTO=false`. The preview omitted the library. Changing a comment invalidated approval. Draugr warned that it skipped the file, then called the mock `sbx create` with the library and install kit. The skipped shell code never ran.

**Fix.** Include these settings in the existing access check. Test a changed opt-out, a different store and a change of agent. Keep reporting and removal available while approval is pending.

[Default](lib/common.sh#L992) · [Guarded settings](lib/common.sh#L821) · [Skipped files](lib/common.sh#L1384) · [Decision to stop](lib/common.sh#L1767)

## Medium · A dependency can remove or replace the parent's install kit

All projects under one configuration home share `generated-kits/codex-plugins`. Each run can overwrite the specification or delete the directory. Even `dr-up --print` in an unrelated Claude project removed the Codex kit in my test.

I also reproduced this in one `dr-up` call. The Codex project prepared its kit path, then started a required shell mound. The dependency deleted the kit. The parent passed the missing path to the mock and wrote no kit record. A dependency with another Codex library could replace the specification instead. During `--recreate`, Draugr can remove the old mound after dependency startup and before discovering that creation fails.

**Fix.** Publish each specification atomically under a path derived from its contents and library identity. Keep that copy unchanged through creation and recording. Check it after dependency startup and before removing an old mound. Test a shell dependency, two distinct libraries and overlapping previews.

[Shared path](lib/common.sh#L4108) · [Deletion and overwrite](lib/common.sh#L4148) · [Kit arguments](bin/dr-up#L84) · [Startup order](bin/dr-up#L294) · [Dependency call](bin/dr-dep#L187) · [Creation and recording](bin/dr-up#L452)

## Medium · A plugin security update can leave the old package in use

The generated commands depend on the library path, marketplace and enabled plugin IDs. The kit hash covers the generated files. Neither the selected version nor the package contents enter that hash. Each mound has a private cache, so changing the host package alone can leave an older version installed.

I changed a receipt from version 1 to 2 with the same plugin ID. `dr-kit drift` reported a match and `dr-kit apply --yes` reported nothing to apply. The existing change test adds a second ID, which changes the commands.

**Fix.** Record the selected version and a digest of the package and catalog inputs used for installation. Report changes and give a working refresh or recreation instruction. Test a version update, changed bytes under one version, rollback and an unchanged library.

[Enabled rows](lib/common.sh#L4079) · [Kit contents](lib/common.sh#L4117) · [Hash](lib/common.sh#L3277) · [Apply decision](bin/dr-kit#L320) · [Current test](tests/kits.bats#L1130) · [Cache guidance](docs/AGENT-SUPPORT.md#L156)

## Low · Applying a kit can skip the required mount check

I created a mock mound with a starter kit and automatic installation off. After enabling it, `dr-kit apply --yes` called `sbx kit add` and recorded success. The creation record still showed an empty `codex-plugin-library` and no manual library mount. Only the creation path adds the automatic mount. A real install could fail or find unrelated files at the expected path.

**Fix.** Before adding the kit, verify that the existing mound has the expected read-only source, including any manual mount. If the mount is missing or cannot be verified, direct the operator to recreate the mound. Test older records that lack the new field.

[Kit preparation](bin/dr-kit#L138) · [Add and record](bin/dr-kit#L379) · [Mount at creation](bin/dr-up#L163) · [Creation record](lib/common.sh#L3886) · [Missing fields](lib/common.sh#L3935)

## Low · Status can misstate which plugins a mound can use

With no mound present, I ran only `dr-up --print`. Both `dr-doctor` and `dr-status` then said “mounted and installed”. The doctor checks for a shared specification. Status counts enabled entries in the host receipt.

Conversely, after turning automatic installation off for an existing mock mound, `dr-plugin status` said the project gets no plugins. The launch arguments still enabled the receipt's plugin. Turning off automatic installation allows manual kits and does not remove a previous mount or cached files. In this case `dr-up` correctly warned about the changed creation setting.

**Fix.** Distinguish the next build's configuration, the last recorded build and the running agent's observed state. Report an unverified installation as unknown. Test a preview, a missing mound, a manual kit and a change to automatic installation after creation.

[Doctor](bin/dr-doctor#L553) · [Status](bin/dr-status#L202) · [Plugin status](lib/plugins/codex.sh#L179) · [Launch settings](lib/agents/codex.sh#L393) · [Manual kits](docs/AGENT-SUPPORT.md#L146)

## Low · The automatic mount includes unpublished and previous files

Draugr mounts the whole `codex` directory when any plugin is enabled. That directory also holds `.stage`, `.build` and the previous publication in `seed.old`. A mound with this read-only mount can see files outside the current publication, including staged package files left by a failed update and older packages removed from the current catalog. I found no evidence that credentials are stored there.

**Fix.** Keep build, staging and rollback data outside the directory exposed to mounds. Test which paths a mound can read during a build, after a failed update and after rollback.

[Mounted root](lib/common.sh#L4064) · [Directory layout](lib/plugins/codex.sh#L218) · [Staging](lib/plugins/codex.sh#L35) · [Publication and backup](lib/plugins/codex.sh#L119)

## Verification and limits

All 567 tests passed without skips across the Codex, doctor, kits, mound, skills, plugin, config, attach and repo Bats suites. All four repository lint scripts, Bash syntax checks, ShellCheck on the changed scripts and `git diff --check bb37444 fe50470` passed.

I used temporary repositories and the supplied `sbx` mock to check command arguments, generated files, records and messages. The mock accepts missing kit paths and does not install plugins. I did not verify live Windows mount permissions, container rebuilds or the contents of a running Codex cache. The staging exposure follows from the directory layout and mount arguments. This review changes no application code.
