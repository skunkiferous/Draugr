# Node runtime mound kit

A mixin adds tools to a mound kit. This v3 mixin installs Node from the mound's
Debian 13 archive, so that plugin hooks written in JavaScript can run.

Draugr applies this kit by itself for the agents that need it: Claude,
Antigravity and Codex. You do not add it to `DRAUGR_KIT`.

## Why it exists

A plugin can register hooks, and many write them in JavaScript. No agent image
carries Node, so those hooks fail. In a Claude mound the failure is visible:

```text
SessionStart:compact hook failed
/bin/sh: 1: node: not found
```

In a Codex mound the same hook is written as `[ ... ] && node ... || true`, so
it fails silently and the hook simply never does anything. Hooks that call
`python3` have always worked, because every agent image carries Python.

Hermes is left out. It builds plugins from its own in-image catalog and never
converts a Claude package, so nothing there has been measured to need Node.

## Turning it off

```bash
DRAUGR_NODE_AUTO=false
```

Set it in `.draugr.conf` for one project, or in your user configuration for the
machine. The cost it saves is one `apt-get` during mound creation. The cost of
turning it off is that JavaScript hooks stop working again, silently under
Codex. See [Draugr configuration](../../docs/CONFIG.md#draugr_node_auto).

## What it does not do

It installs a runtime and nothing else. It does not run `npm`, fetch packages,
or give the agent any new network access: the archive hosts are allowed for the
install phase only.
