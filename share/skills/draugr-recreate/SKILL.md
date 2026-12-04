---
name: draugr-recreate
description: Save work before rebuilding or removing a Draugr mound. Use before suggesting dr-up --recreate or dr-rm, when a kit change needs a rebuild, or when work must survive this session.
---

# Save work before rebuilding a mound

`dr-up --recreate` replaces the mound. Use it to change memory, CPU count,
clone mode, or a kit setting that cannot apply in place. Tell the operator
what a rebuild can erase before you suggest it.

| Work in the mound | How to save it |
|---|---|
| Uncommitted files | Commit them in the mound. |
| Commits the host has not fetched | Run `dr-sync` on the host. |
| Agent memory and conversations | Run `dr-mem export` on the host. |
| Hosts opened through `dr-policy --allow` | Run `dr-kit adopt` and commit the kit. |
| Packages and tools installed by hand | Add their install commands to the kit. |

`dr-up --recreate` and `dr-rm` check for unfetched commits, memory or conversations
that need export, and open hosts missing from the kit. `--force` skips those
checks. Check uncommitted files and tools you installed by hand yourself.

## Save and restore in this order

1. Commit your work in the mound.
2. On the host, run `dr-sync` to save the commits. Review and merge can wait.
3. Run `dr-mem export` to save the memory and the newest transcript by default.
4. Run `dr-kit adopt` and commit the kit. A rebuild clears the old network rules.
5. Run `dr-up --recreate`.
6. Run `dr-mem import` to restore the saved memory and conversation.

## Apply a kit to a running mound

Run `dr-kit validate` first. It checks the kit file's format. It cannot run
the install commands.

`dr-kit apply` adds a kit to the mound. On the tested sbx version, it reruns
the install commands of every kit. Make each command safe to run again.
That version accepts kits with startup commands. Earlier versions rejected them.

For a host you need in this session, `dr-policy --allow <host>` applies
immediately. You can retry without a rebuild.

## Memory and conversations

The memory is the agent's notes. The conversation is a transcript, which can
be hundreds of megabytes. `--continue` reads the transcript.

`dr-mem export` copies the memory. `DRAUGR_MEM_TRANSCRIPTS` chooses which
transcripts to copy: `off`, `newest`, or `all`. After a rebuild,
`dr-mem import` restores what you saved.

Leave the agent before exporting. The exporter stops while the agent may be
writing to the files. It prints the host path of the copy and the command to
delete it.

## Keep a job running

On the tested sbx version, the mound stopped about 30 seconds after the last
session ended. An earlier test found that traffic through a published port did
not count as a session. If a job must outlive your session, ask the operator
to keep a session open. Use `dr-dep` for a service that other repositories need.

## Example handoff

> This change requires a rebuild to apply its creation settings. I committed
> my work in the mound. Run `dr-sync` to save it, `dr-mem export` to save the
> conversation, and `dr-kit adopt` to save the two hosts we opened. The kit
> now installs the `jq` package I added by hand. Run `dr-up --recreate`, then
> `dr-mem import`.
