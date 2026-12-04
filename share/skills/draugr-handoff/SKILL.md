---
name: draugr-handoff
description: Help the operator receive your commits, send you a file, or reach a service in a Draugr mound. Use when handing off work, asking for a host file, or publishing a port.
---

# Share work across the mound boundary

## Commit your work

Commit each finished batch in the mound. You can make commits without asking.
The operator reviews them on the host. Write the commit message for someone
who was away during the work.

```
git add -A && git commit -m "..."
```

In a clone, the operator fetches your commits. A push to the read-only source
mount fails with "unable to create temporary object directory".
See the **draugr** skill for how to identify a clone.

## Send your changes to the host

On the host, the operator can use three commands.

1. `dr-sync` fetches your commits as `draugr/<branch>`. `dr-go` normally
   fetches them when the operator leaves the agent.
2. `dr-diff` shows `HEAD...draugr/<branch>`, the changes from the mound branch.
3. `dr-merge` merges them. The operator can then amend, rebase, or push them.

When you report your work, give the result and say where you committed it.
Name `dr-sync` and `dr-diff`. Say what remains open, who owns it, and which
files you could not move. A rebuild can erase anything still in the mound.
See **draugr-recreate**.

## Receive changes from the host

`dr-send` fetches the operator's branch into the mound as
`refs/remotes/host/<branch>`. Your branch stays where it is. Merge the changes
when you are ready.

```
git merge host/<branch>
```

Read a host file that is missing from your clone at
`/run/sandbox/source/<path>`. The mount is live and read-only.

## Copy files without Git

- To copy out, the operator runs `dr-cp <path> .`.
- To copy in, the operator runs `dr-cp --to <hostfile> <path>`.
- To move a large data file in either direction, use `dr-data`. It uses
  rsync and keeps the file's path the same on both sides.

Copy individual files or ask the operator to copy a symlink's target. In a
test, copying a directory stopped at the first symlink, skipped later files,
and still returned success.

## Publish a port

The operator publishes the port on Windows loopback. A rebuild is unnecessary.

- `dr-ports 5173` publishes port 5173 with a host port that sbx chooses.
- `dr-ports 8080:80` publishes mound port 80 as Windows port 8080.
- `dr-ports` lists the published ports.

sbx can choose a different host port after a rebuild. Set a fixed host port
in `DRAUGR_WIN_PUBLISH` if a URL must stay the same. In a test, `sbx create`
rejected a kit that tried to name the Windows port.

Inside the mound, `localhost` is the mound. Reach a Windows service at
`host.docker.internal:<port>`. The operator opens it for this mound with
`DRAUGR_WIN_REACH`. For a WSL service, the operator uses `DRAUGR_WSL_REACH`
and binds the service to `0.0.0.0`. The WSL address can change on each boot.

In a test, the HTTP proxy returned 403 before the operator opened the port
and 200 afterward. A raw TCP request can time out for a missing rule or a
stopped service. Read the proxy's HTTP response when one is available.
