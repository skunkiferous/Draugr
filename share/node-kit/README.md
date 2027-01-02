# Node kit for JavaScript hooks

A mixin adds tools to a mound kit. This version 3 mixin installs Node
from the Debian 13 package archive. Draugr adds it automatically for
Claude, Antigravity and Codex. Leave it out of `DRAUGR_KIT`.

## Why plugins need Node

The agent images include Python but lack Node. Without Node, plugin
hooks written in JavaScript fail. Claude reports the failure.

```text
SessionStart:compact hook failed
/bin/sh: 1: node: not found
```

In Codex, the same hook uses `[ ... ] && node ... || true`.
This hides the error, so the hook fails without a message.

Hermes uses the plugin catalog in its own image. It does not convert
Claude packages. Nobody has measured whether a catalog plugin needs Node.
A plugin whose hook calls `node` fails in a Hermes mound.

## How to skip the kit

If you skip the kit, Draugr saves one `apt-get` step when it creates
the mound. Without Node, JavaScript hooks fail.

For one project, add this line to `.draugr.conf`. For all projects on
the machine, add it to your user configuration.

```bash
DRAUGR_NODE_AUTO=false
```

See [Draugr configuration](../../docs/CONFIG.md#draugr_node_auto).

## Packages and network access

The kit installs Node. It does not run `npm` or download plugin
dependencies. It allows access to the package archives only during
installation. The agent gains no network access at runtime.
