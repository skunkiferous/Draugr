# Google Antigravity in a mound

Set `DRAUGR_AGENT=antigravity` in your project configuration. Run `dr-up`.

Draugr starts with the published workload `docker.io/sbx/antigravity:latest`.
The workload supplies the agent (`agy`), a Google credential and a network
policy. At startup, it configures the Gemini API and registers the sandbox
MCP gateway.

Draugr adds a mixin, a kit that extends the workload.
`share/antigravity-kit/spec.yaml` installs extra tools and adds network
rules. A mixin cannot remove rules from the workload.

## Signing in

Run `dr-go` in your terminal. Do not pipe its output to another command.
A pipe hides the sign-in link and prompt. `agy` reads the code from
standard input.

1. In your browser, open the URL that `agy` prints.
2. Sign in to your Google account.
3. Paste the code into the terminal that runs `dr-go`.

sbx stores OAuth tokens only for `openai` and `anthropic`.
Antigravity saves your Google session inside the mound. The image has no
keyring service, `secret-tool` or `/run/dbus`.

The session needs two files in `~/.gemini/antigravity-cli/`.
`antigravity-oauth-token-unified` holds the token with permissions `0600`.
`antigravity-oauth-token-unified-session` is empty. Without this file,
`agy` reports that you need to sign in again, even if the token is valid.

You stay signed in after `sbx stop` and a restart. By default,
`dr-up --recreate` copies both files before it replaces the home directory.
It restores them in the new mound. Draugr keeps the token in memory
during the transfer. It never writes the token to the host disk or
passes it as a command argument. `DRAUGR_DEBUG` does not print it.

If you want to start without the old session, set `DRAUGR_CRED_CARRY=off`
before you run `dr-up --recreate`. This does not revoke the session.
If someone else has the token, revoke the session with Google.

## Using a Gemini API key instead

When you sign in with a Google account, you use your Antigravity plan.
If you use an API key, Google bills your Gemini API account.
The free API tier includes Helium and Hydrogen. Neon and Carbon require
a paid plan.

To use an API key, run this command on the host.

```bash
sbx secret set -g google
```

`agy` needs both the key in `GEMINI_API_KEY` and `modelProvider` set to
`gemini` in `~/.gemini/antigravity-cli/settings.json`. Without a key, sbx
sets `GEMINI_API_KEY` to the placeholder `proxy-managed`. If you force
`modelProvider` to `gemini` with this placeholder, every request fails.

At each start, the workload sets `modelProvider` to `gemini` only when
`SBX_CRED_GOOGLE_MODE` is `apikey`. Otherwise, it removes `modelProvider`.
It uses `jq` to preserve the rest of the file.

Do not add a second startup command for `modelProvider`. An earlier
version ran after the workload and overwrote the entire file.
See `spec.yaml`.

## Choosing a model

Run `agy models` in the mound to see which models your plan or key allows.
The lists can differ. Set `DRAUGR_MODEL` to a model name from the list.
The name can include a thinking level, as in `gemini-helium-xhigh`.
Draugr passes the name to `agy` with `--model`. If `agy` does not
recognize the name, it exits with an error.

If you use an API key, `DRAUGR_MODEL_URL` sets the server address in
`GOOGLE_GEMINI_BASE_URL`. An account session always connects to Google.

## What the kit blocks

The workload allows `agy` to update itself. An update can change the
program and its configuration even if you keep the same image.
The image includes an updater lock and a timestamp for the last update
request. In a sandbox that blocked all hosts, `agy` tried to reach the
Cloud Run updater.

The kit blocks only these two names.

```text
antigravity-cli-auto-updater-974169037036.us-central1.run.app
**.run.app
```

The second rule covers changes to the project number in the first name.
In schema v3, a deny rule takes priority over an allow rule, even if the
machine policy allows the host. A test mound logged
`denied: rule "kit:<sandbox>:deny" matched … us-central1.run.app:443`.

The kit adds three allow rules for a running mound. Tests identified them
with `sbx policy log` while the sandbox blocked all hosts.

| Host | Purpose |
| --- | --- |
| `play.googleapis.com` | Confirm that the account session is active |
| `oauth2.googleapis.com` | Exchange the sign-in code for a token |
| `generativelanguage.googleapis.com` | Use the Gemini API with a key |

The combined policy in a test mound had 22 allow rules. The kit supplied
five names, including two for installation. The workload supplied the
rest. These included `accounts.google.com`, `aicode.googleapis.com`,
`cloudcode-pa.googleapis.com` and `daily-cloudcode-pa.googleapis.com`.
It also allowed `storage.googleapis.com`, `safebrowsing.googleapis.com`,
`www.gstatic.com`, `lh3.googleusercontent.com`, `antigravity.google`,
`antigravity.google.com` and `antigravity-unleash.goog`.

The kit does not block GitHub. The workload allows
`raw.githubusercontent.com`. It also allows `antigravity.google`, even
though the browser on your host handles the OAuth callback there.

To see which hosts your mound can reach, find its kit policy and inspect it.

```bash
sbx policy ls
sbx policy inspect <the kit policy for that sandbox>
```

## What the kit installs

The hardened Debian 13 image includes Git, `gh`, `curl`, `jq`, `rg`, Vim,
Make, `less`, `tree`, `rsync` and `unzip`. The kit adds the same tools as
the `hermes-local` kit when it builds the image. Installation adds no
time to mound startup.

```text
python3 python3-pip python3-venv xz-utils sqlite3 file patch zip
```

Use a virtual environment for Python packages. Debian manages the system
Python, so `pip` refuses to install packages there.

Antigravity stores each conversation in a SQLite database. `dr-mem` copies
the databases without reading their contents. Use `sqlite3` to inspect them.

The kit allows `deb.debian.org` and `dhi.io` only during installation.
In a running test mound, the proxy returned HTTP 403 for `dhi.io`.
The machine policy allowed `deb.debian.org`, which returned HTTP 200 in
both this mound and a Claude mound without the kit.

Do not block `**.debian.org` in a kit. A deny rule overrides the install
rule and prevents `apt` from downloading packages.

## Importing conversations

`dr-mem import --from-host` does not support Antigravity. The host store
includes conversations from every directory you opened. Draugr cannot
select one project from those databases. Use `dr-mem import --source`
with a directory that holds conversations for this project.

See [Google Antigravity](../../docs/AGENT-SUPPORT.md#google-antigravity)
for details about conversations, plugins and skills.

## Checking the kit

Run this command from the Draugr checkout.

    sbx kit validate share/antigravity-kit

A valid kit reports `share/antigravity-kit — valid (directory)`.
If sbx reports that it cannot validate OCI references, make sure that
you are in the Draugr checkout. When sbx cannot find the directory, it
reads the path as the name of a published kit.
