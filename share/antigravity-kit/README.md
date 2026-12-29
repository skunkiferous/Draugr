# Google Antigravity in a mound

This kit runs Google's Antigravity agent, `agy`, in a mound. Set
`DRAUGR_AGENT=antigravity` in your project configuration and run `dr-up`.

Draugr adds this mixin to the published workload
`docker.io/sbx/antigravity:latest`. That workload declares a Google
credential, a lifecycle with two startup commands, **and a network policy
of its own**. The mixin in `spec.yaml` beside this file adds its own rules
on top — a mixin can add but never remove — plus an install phase for the
tools the base image leaves out. See "What the workload allows" below.

## Signing in

Antigravity signs in **inside the mound**. sbx stores OAuth tokens only for
`openai` and `anthropic`, so it cannot hold a Google account session for
you.

Run `dr-go`. `agy` starts with your terminal attached, prints a sign-in URL
and waits. Open the URL in a browser, sign in, and paste the code back.

Your terminal makes that URL clickable, so do not pipe the output of
`dr-go` through anything. A pipe takes away both the link and the prompt:
`agy` reads the code from standard input.

The session lives in
`~/.gemini/antigravity-cli/antigravity-oauth-token-unified` inside the
mound, with mode 0600. The image has no keyring, so there is nowhere else
for it to go.

A sign-in survives `sbx stop` and a restart. It does not survive
`dr-up --recreate`, which replaces the mound's home, so `dr-up` carries it
over: it reads the sign-in before removing the mound and writes it into the
new one. Set `DRAUGR_CRED_CARRY=off` to stop that, which is what you want
if you are recreating in order to drop a session.

The value never reaches the host disk and is never an argument, so
`DRAUGR_DEBUG` does not print it. Draugr does not store the token: that
would make Draugr the keeper of a live OAuth token, and the obvious places
to put it are readable from a mound.

The sign-in is **two** files, and the second is empty.
`antigravity-oauth-token-unified-session` holds nothing, but `agy` reports
that it is not signed in when it is missing, even beside a byte-identical
token.

## Using a Gemini API key instead

The account path uses the Antigravity plan you already have. A key is the
alternative, and it bills a Gemini API account instead. The free tier of
that API carries fewer models: Helium and Hydrogen are free, while Neon and
Carbon are not.

Bind a key and sbx supplies it:

    sbx secret set -g google

`agy` needs two things to use a key: the key itself in `GEMINI_API_KEY`,
and `modelProvider` set to `gemini` in
`~/.gemini/antigravity-cli/settings.json`. Setting the key alone does
nothing. The published workload writes that setting itself, on every
container start, and this kit leaves it alone.

That condition matters. sbx always sets `GEMINI_API_KEY`, and with nothing
bound its value is the sentinel `proxy-managed`, which is neither empty nor
a key. Writing the setting whenever the variable exists would let `agy`
start and then fail on every request. The workload reads
`SBX_CRED_GOOGLE_MODE` instead, which says `apikey` only once a key is
bound, and removes the setting again for any other value.

It edits the file with `jq`, so any setting you added by hand survives.
Draugr shipped a second command that did the same job until it was measured
running after the workload's, overwriting the whole file. Do not add one
back. See the note in `spec.yaml`.

## Choosing a model

`DRAUGR_MODEL` names a model slug, which Draugr passes as `--model`. Run
`agy models` in the mound for the list your plan or key allows; it differs
between the two. A slug can carry a thinking level, as in
`gemini-helium-xhigh`. An unknown slug makes `agy` exit with an error
rather than fall back, so a typo is loud.

`DRAUGR_MODEL_URL` sets `GOOGLE_GEMINI_BASE_URL` for a different endpoint.
That applies to the API key path only; an account session always talks to
Google.

## What the kit blocks

`agy` updates itself. The image carries an updater lock and a check
timestamp, and a sandbox with everything denied tried to reach a Cloud Run
updater. An agent that replaces its own binary makes the digest pin on the
image meaningless, and it can move configuration keys under a long-lived
mound. The kit denies that host and `**.run.app`. A deny beats an allow in
schema v3, so the rule holds even on a machine policy that permits them.

The kit allows three hosts, each one measured by denying everything for a
sandbox and reading `sbx policy log`:

| Host | Why |
| --- | --- |
| `play.googleapis.com` | `agy` checks the account session |
| `oauth2.googleapis.com` | the sign-in exchanges its authorization code |
| `generativelanguage.googleapis.com` | the Gemini API, for the key path |

### What the workload allows, which this kit cannot take back

A mixin adds rules. It never removes them, and the published workload
brings a network policy of its own. The composed policy for a live mound
held **22 allow rules**, five names of which came from this kit. The rest
are the workload's, among them `accounts.google.com`,
`aicode.googleapis.com`, `cloudcode-pa.googleapis.com`,
`daily-cloudcode-pa.googleapis.com`, `storage.googleapis.com`,
`safebrowsing.googleapis.com`, `www.gstatic.com`,
`lh3.googleusercontent.com`, `raw.githubusercontent.com`,
`antigravity.google`, `antigravity.google.com` and
`antigravity-unleash.goog`.

So `antigravity.google` **is** reachable, by the workload's rule, even
though this kit adds none for it. The browser handles the OAuth callback on
the host side, so the mound does not need it, but the kit cannot close it.

To see the whole set for a mound rather than only this kit's part:

    sbx policy ls
    sbx policy inspect <the kit policy for that sandbox>

The workload also **allows its own auto-updater**. The deny above is the
only reason it does not run, and a live mound logged it working:
`denied: rule "kit:<sandbox>:deny" matched … us-central1.run.app:443`.

## What the kit installs

The base is the Debian 13 hardened image, which carries Git, `gh`, `curl`,
`jq`, `rg`, Vim, Make, `less`, `tree`, `rsync` and `unzip`, and leaves out
rather a lot. The kit adds the same set the `hermes-local` kit adds, so an
agent finds the same mound whichever of the two it is in:

    python3 python3-pip python3-venv xz-utils sqlite3 file patch zip

Use a virtual environment for Python packages. Debian manages the system
Python and `pip` refuses to install into it.

`sqlite3` is there for a particular reason. Every Antigravity conversation
is a SQLite database, and `dr-mem` copies those databases without reading
them, so `sqlite3` is how you look at what it moved.

The packages are fetched during the install phase, which runs when the
image is built rather than when a mound starts, so a mound takes no longer
to start.

The network policy allows `deb.debian.org` and `dhi.io` for that phase
only, and the rule adds nothing at runtime: `dhi.io` answers 403 through
the proxy in a running mound. `deb.debian.org` answers 200 there, but that
comes from the machine-wide sbx policy, which allows the Debian archives
for every sandbox — a Claude mound with no such kit answers 200 for it as
well. A kit must never deny `**.debian.org`, because a deny beats an allow
and would break `apt` for the install phase too.

## What Draugr does not do yet

`dr-mem import --from-host` has nothing to read for this agent. An
Antigravity store on your host holds conversations for every directory you
have opened, keyed inside the databases, and Draugr cannot pick one
project's conversations out of it. Use `dr-mem import --source` with a
directory that holds conversations for this project.

## Checking the kit

Run this from the Draugr checkout, because the path is relative to it.

    sbx kit validate share/antigravity-kit

A valid kit reports `share/antigravity-kit — valid (directory)`. Run the same
command from another directory and sbx reports that OCI references are not
supported for validation. That error means sbx did not find the path and
read the argument as the name of a published kit. Check the directory you
are in before you look for a fault in the kit.
