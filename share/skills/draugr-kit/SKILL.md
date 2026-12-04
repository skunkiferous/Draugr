---
name: draugr-kit
description: Build a project inside a Draugr mound and record its setup commands in the sbx kit. Use when a build needs packages or access to a host that the network blocks.
---

# Build a project and update its kit

A mound has its own kernel and blocks network access unless a rule allows it.
You can run the build and edit `.draugr/kit/spec.yaml`. The operator runs
`dr-policy`, `dr-kit`, and `sbx` on the host. Ask the operator for output
from those commands when you need it.

## Use the kit's existing format

Read the first lines of `.draugr/kit/spec.yaml`. `dr-init` writes the format
that the host's sbx accepts.

| Setting | v2 | v3 |
|---|---|---|
| Header | `schemaVersion: "2"` | `# syntax=docker/sandbox-kit:3`, then `schemaVersion: "3"` |
| Hosts at runtime | `caps.network.allow` | `network-policy@1` under `config.runtime.allow` |
| Hosts during install | The same list | `config.install.allow` |
| Install commands | `commands.install` | `lifecycle@1` under `config.install` |
| Commands at each start | `commands.startup` | `lifecycle@1` under `config.startup` |
| Published ports | `publishedPorts` | One `port@1` for each port, with `transport` |
| Require an agent | `requires: agent:` | No equivalent |

Keep the existing schema version. Recent sbx versions can reject v2, and
sbx cannot compose v2 with v3. Ask the operator to run the kit migration
when needed. Changing the version line alone leaves fields in the old format.
On versions that accept v1, sbx reports a deprecation warning.

```yaml
# syntax=docker/sandbox-kit:3
schemaVersion: "3"
kind: mixin
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        allow: [packages.example.com]
  - type: com.docker.sandbox/lifecycle@1
    config:
      install:
        - command: "apt-get update && apt-get install -y jq"
          user: "0"
          description: Install jq
```

The tested v3 format accepts `allow: []`. Add a `lifecycle@1` capability
only if it has a hook. The operator can check the format with `dr-kit validate`.

## Find the hosts the build needs

1. Run the build as the project documents it.
2. If a network request fails, ask the operator to run `dr-policy --denied`.
   Use the proxy log to identify the host. In a test, the same blocked host
   made curl print nothing, Git name the host, and pip report
   "Could not find a version that satisfies the requirement".
3. Give the operator one reason for each host. They decide whether to run
   `dr-policy --allow <host>`. A temporary rule takes effect immediately.
4. Retry the build. Repeat as needed.

Write the install commands in `commands.install` or `config.install`.
The operator uses `dr-kit adopt` to save the runtime hosts that were
opened. Edits to that list in both places can conflict. You can propose ports
and environment settings. Use `dr-ports` for a temporary port, and keep
one-time requests out of the kit. Keep credentials out of the kit because
Git tracks it.

## Write setup commands

Install runs when sbx creates a mound. Applying a kit can rebuild the mound
and rerun install commands from all its kits. Startup runs on each start.
Make both kinds of commands safe to run again.

```yaml
# v2
commands:
  install:
    - command: "npm ci"
      user: "1000"
      description: Install dependencies
```

```yaml
# v3, the same thing
capabilities:
  - type: com.docker.sandbox/lifecycle@1
    config:
      install:
        - command: "npm ci"
          user: "1000"
          description: Install dependencies
```

In v2, use a string for an install command. Startup needs a list such as
`["sh", "-c", "…"]`. In the tested v3 version, both forms worked for both
types of command. Use `user: "1000"` for the agent. Use `"0"` for a command
that needs root, such as `apt-get install`. Give each command a description.

Install runs before sbx fills the workspace. On sbx 0.37.1, the initial
directory was empty in both clone and mount mode. Read project files from
the read-only mount at `/run/sandbox/source`. Write results outside the
workspace, where sbx will leave them in place.

This example fails from the empty directory.

```yaml
- command: "uv pip install -r requirements.txt"     # error: File not found
```

Use the full path to the requirements and put the virtual environment in
the agent's home directory.

```yaml
- command: "uv venv /home/agent/.venv"
- command: "uv pip install --python /home/agent/.venv/bin/python -r /run/sandbox/source/requirements.txt"
```

You can test the commands in the current mound. Only the operator can test
the install phase by creating a mound. Say which tests you ran and which
still need a new mound. If sbx reports
`500 ... failed to run sandbox container`, check the sandboxd log entry
that newer versions of Draugr print with it.

## Set an interpreter path

Put the interpreter's path in the program, for example `.venv/bin/python3`.
In v2, a `PATH` in `environment.variables` replaces the image's value for the
mound. In v3, use a hook's `env:` list to limit the scope to that hook.

This v2 example hid Codex at `/usr/local/share/npm-global/bin/codex`. The
next `dr-go` reported `bash: codex: command not found`.

```yaml
environment:
  variables:
    PATH: "/home/agent/.venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
```

If you must change `PATH`, preserve each directory from the image. Report
the change so the operator knows what to check if the agent cannot start.

## Apply the kit

1. Commit your kit changes in the mound.
2. On the host, use `dr-diff` and `dr-merge` to review and merge the changes.
   `dr-go` fetches on exit. If still attached, run `dr-sync` first.
3. Run `dr-kit adopt` to save the hosts opened during the build, then
   commit the kit. Do this after merging because an uncommitted kit can
   cause `dr-merge` to refuse.
4. Run `dr-kit validate` to check the file's format.
5. Run `dr-up --recreate` when needed to test on a new mound. Adopt before
   recreating or removing a mound. New mounds lose the temporary rules.
   Draugr checks for open hosts that the kit does not include.

In your handoff, describe the commands you added, the hosts the build
needed, build errors outside the network policy, and the host steps that
still need to run.
