# Hacking on Draugr

This guide explains the Bash constructs and project rules that you need
to read or change Draugr. The examples show how commands handle
configuration, failures, and tests.

---

## The shape of every command

The `bin/dr-*` commands share this structure. Current commands also use
`readlink -f` in the path lookup so they work from a symbolic link.

```bash
#!/usr/bin/env bash
# dr-thing: one line that says what it does.
#
#   dr-thing            usage examples, which --help reprints
set -euo pipefail

DR_PROG=dr-thing
_dr_bin=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
. "$_dr_bin/../lib/common.sh"
```

| Line | Effect |
|---|---|
| `#!/usr/bin/env bash` | Finds Bash on `PATH` |
| `set -e` | Exits after an unhandled failure, with the exceptions below |
| `set -u` | Treats an unset variable such as a typo in `$nmae` as an error |
| `set -o pipefail` | Reports failure if any command in a pipeline fails |
| `DR_PROG` | Gives `common.sh` the command name for reports |
| `${BASH_SOURCE[0]}` | Gives the current file path even after sourcing |
| `$(cd … && pwd)` | Gives the directory as an absolute path |
| `.` | Sources a file in this shell so its functions and variables stay available |
| `# shellcheck source=…` | Gives ShellCheck the path to the sourced library |

`dr_help "$0"` reads the header from line 2. Use a single block of `#`
lines, including a bare `#` for blank lines. An empty line or a
`# shellcheck` directive stops the reader.

> The previous `sed -n '2,Np' "$0"` cutoff exposed `set -euo pipefail` in
> 17 of 27 commands. A short cutoff truncated `dr-status` help. A test
> now checks each command's help for code.

---

## Parameter expansion

Bash uses parameter expansion to read or transform a variable's value.

| Form | Result |
|---|---|
| `${VAR:-default}` | Uses `default` if `VAR` is unset or empty |
| `${VAR:+value}` | Uses `value` if `VAR` is set and nonempty |
| `${VAR+set}` | Uses `set` if `VAR` exists, even if it is empty |
| `${path##*/}` | Removes the longest prefix that matches `*/`, leaving the file name |
| `${path%/*}` | Removes the shortest suffix that matches `/*`, leaving the parent path |
| `${p:5:1}` | Uses one character starting at offset 5 |

`#` removes a prefix. `%` removes a suffix. Use two of the same symbol to
remove the longest match. In `dr_load_config`, use the form that treats
`DRAUGR_WIN_PUBLISH=` as an explicit empty value.

---

## Indirect expansion, and `printf -v`

`DR_KEYS` lists the configuration keys. Indirect expansion lets the loader
read and write each variable using the name from that list.

```bash
k=DRAUGR_AGENT

echo "${!k}"              # prints $DRAUGR_AGENT's value  - indirect READ
printf -v "$k" '%s' claude  # sets DRAUGR_AGENT=claude    - indirect WRITE
```

`${!k}` reads the variable whose name is stored in `k`.
`printf -v NAME` writes its result into `NAME`.

`_dr_snapshot_into` copies the keys to `_DR_PREV_*` before the loader reads
a configuration file. Then `_dr_attribute` compares the two sets. The
`FROM` column in `dr-config` uses that comparison.

---

## `declare -g`, and a bug it caused

```bash
declare -gA DR_ORIGIN=()
```

`-A` creates an associative array, which uses string keys. `-g` gives
the variable global scope.

If you call `declare` from a function, Bash normally creates a local
variable. This also applies when that function sources `common.sh`.
Without `-g`, the array disappeared when the Bats helper returned. Bash
then evaluated the subscript of the later assignment as arithmetic.

```
line 314: .draugr/kit: syntax error: operand expected
```

The tests caught this because their helpers source the library inside a
function.

---

## `[` versus `[[`

Use `[` for simple tests and `[[` where you need features such as pattern
matching. `[` is a command that expects separate arguments.
Quote variables inside `[ ]` because an unquoted empty `$x` can turn
`[ -z $x ]` into `[ -z ]`.

| Operator | Test |
|---|---|
| `-f`, `-d`, `-e` | Is a regular file, is a directory, or exists |
| `-L` | Is a symbolic link. Use `-e` to test through the link. |
| `-s` | Exists and contains data |
| `-x` | Is executable |
| `-z`, `-n` | String is empty or nonempty |
| `-gt`, `-eq` | Numeric greater-than and equality tests. Use `=` and `!=` for strings. |

---

## `case` uses globs, not regexes

```bash
case "$p" in
    /mnt/[A-Za-z]/*) : ;;    # `:` is the do-nothing command
    *) return 1 ;;
esac
```

`case` matches the value after `case` against the patterns after `in`.
`[A-Za-z]` matches one letter from those ranges. `*` matches any number of
characters. `|` separates alternatives. Bash uses the first matching branch.

### Quoting is what makes something a wildcard

Quote the input value. Inside a pattern, quotes make the text literal.
Leave wildcards unquoted when you want Bash to interpret them.

```bash
entry='*.parquet'
case "$p" in  $entry ) …    # unquoted: matches a.parquet, lib/b.parquet, …
case "$p" in "$entry") …    # quoted:   matches ONLY a file called *.parquet
```

ShellCheck reports SC2254 for an unquoted variable pattern. The two
intentional uses disable it where the variable must act as a pattern.
`dr_data_matches` also combines literal text and wildcards for directories.

```bash
case "$path" in "${entry%/}"/*) return 0 ;; esac
```

`"${entry%/}"` removes the trailing slash and quotes the directory name.
This treats a name such as `odd[name]` as text. The literal slash after
it makes the pattern match `scratch/raw/r1` and skip `scratch/rawdata/r1`.

### `*` crosses `/` here, but not when globbing filenames

Bash uses the same symbol for matching a string and expanding paths.
The path separator matters only for the second operation.

```bash
ls tmp/*                          # tmp/deep  tmp/x.bin   — stopped at the slash
case tmp/deep/y.bin in tmp/*)     # MATCHES               — crossed it
```

Pathname expansion reads one directory at a time, so `*` stops at a slash.
`case` matches the whole string. In `case`, `**` matches the same strings
as `*`. Draugr also passes patterns such as `tmp/**` to rsync, where the
two forms differ.

`install.sh` surrounds `PATH` and the target entry with colons.

```bash
case ":$PATH:" in *":$bindir:"*) ;; esac
```

Searching for `:/opt/bin:` matches the full entry and skips
`/opt/bin-other`.

---

## `set -e` and `&&` chains

In an `&&` or `||` list, `set -e` acts only on a failure of the last
command. The earlier commands can fail without exiting.

```bash
[ -f "$f" ] && [ -n "$(tail -c1 "$f")" ] && printf '\n'   # don't
```

Use an explicit `if` when you need separate success and failure branches.
In `A && B || C`, `C` also runs when `A` succeeds and `B` fails.
These shorter forms exit a function or skip a loop iteration.

```bash
command || return 1          # bail out on failure
[ -f "$f" ] || continue      # skip this loop iteration
```

### The same exemption kills bats assertions, silently

`set -e` ignores failures in commands after `!`. Bats reports the final
status if a test reaches its last line.

| Test | Bats result |
|---|---|
| `@test "x" { ! true; }` | `not ok` |
| `@test "x" { ! true; true; }` | `ok` |
| `@test "x" { false; true; }` | `not ok` |

This hid sixteen failures in 59 inverted assertions. Two new assertions
also passed after a test deliberately put the bug back. A corrected
assertion then found that a search for `18445` had matched a comment in the
configuration file. Match the configuration line that decides the port.

Make each inverted assertion return its failure.

```bash
! grep -q nope "$f" || return 1              # do this
! grep -q nope "$f"                          # dead unless it is the last line
run grep -q nope "$f"; [ "$status" -ne 0 ]   # also fine - but it overwrites $output
```

`tests/lint-inverted.sh` accepts `! cmd || return …` or `! cmd || fail …`.
For a port setting, a positive assertion such as
`grep -q 'DRAUGR_WIN_PUBLISH="…"'` helps identify the line that you expect.

---

## Native stderr under `Stop`

If `$ErrorActionPreference` is `'Stop'`, leave native stderr on the
console or set the preference to `'Continue'` around the capture.
In PowerShell 5.1, either `2>$null` or `2>&1` can turn a native stderr line
into a terminating `NativeCommandError`.

The test used `Stop` and queried an absent task in the guest.

| Form | Result |
|---|---|
| `schtasks /query /tn draugr-shot /fo list 2>$null` | `NativeCommandError` |
| `Get-ScheduledTask -TaskName draugr-shot -ErrorAction SilentlyContinue` | `$null` |

`schtasks` wrote `ERROR: The system cannot find the file specified.` to
stderr. The first run of `install-shot.ps1` therefore returned `FAILED (1)`
after writing the files but before registering the task.

Use a cmdlet if one can answer the question. If you need native stderr,
save the existing preference and restore it after the call.

```powershell
# 1. Do not ask a native command a question a cmdlet answers.
Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue   # not schtasks /query
Get-Service $n -ErrorAction SilentlyContinue                   # not sc query

# 2. When the native command IS the right tool - and when its stderr is WANTED, which is
#    usually why it was redirected - drop the preference around the call.
$eapWas = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try { $out = & thing.exe -args 2>&1 } finally { $ErrorActionPreference = $eapWas }
```

`lib/forge/provision.ps1` uses `Invoke-Native { … }` for the second form.
`tests/lint-native-stderr.sh` accepts that wrapper.

---

## Give PowerShell parameters and local variables distinct names

PowerShell ignores case in variable names. `$replaceOnly` and
`$ReplaceOnly` refer to the same variable. A parameter keeps its declared
type throughout the script. In this example, PowerShell cannot assign
the string to the `[switch]` parameter.

```powershell
param([switch]$ReplaceOnly)
$replaceOnly = if ($ReplaceOnly) { ' -ReplaceOnly' } else { '' }
#   Cannot convert value "System.String" to type
#   "System.Management.Automation.SwitchParameter".
```

With `Continue`, the script continues after the error. The string then
contains the switch value, `True` or `False`. In a test, `guest.ps1` added
`False` to a mound key comment and `dr-forge key add` reported success.

Choose a different name for the local variable. `tests/lint-param-case.sh`
reports assignments that differ from a `[switch]` parameter only in case.
It treats an exact match as an intentional reassignment.

---

## Quoting

Single quotes keep the enclosed text as written. Double quotes allow
expansions such as `$var` and `$(cmd)`. To insert a literal single quote
into a single-quoted string, close the string. Escape the quote and
open the string again.

```bash
printf 'echo '\''hello'\''\n'      # outputs: echo 'hello'
```

Use `printf '%s\n' "$x"` for arbitrary text. Shells handle `echo -n`,
leading dashes, and backslashes differently. If you use `printf "$x"`,
a percent sign in the value acts as a format specifier.

---

## Pattern: the config cascade

Each configuration layer can replace a value from a preceding layer.

```
built-in defaults
  → ~/.config/draugr/config          your machine
    → <repo>/.draugr.conf            the project, committed
      → <repo>/.draugr.local.conf    the project, just you, gitignored
        → DRAUGR_* in the environment
          → command-line flags
```

`dr_load_config` saves the incoming environment in `_DR_ENV_*` before it
sources the files. It restores those values afterward so they take
priority. `${!k+set}` preserves a deliberate empty value such as
`DRAUGR_WIN_PUBLISH=`.

`_dr_snapshot_into _DR_PREV_` saves the configuration before each file.
`_dr_attribute` records which values the file changed. `dr-config`
shows the resulting origin for each key.

Command-line flags replace a configured list. In `dr-go`, `args_given`
records whether the caller supplied a list, even if it was empty.

```bash
--bare) args_given=1; agent_args=() ;;          # explicitly nothing
--)     shift; args_given=1; agent_args=("$@") ;;
...
if [ -z "$args_given" ] && [ -n "$DRAUGR_AGENT_ARGS" ]; then …   # only then fall back
```

This lets `--bare` omit configured arguments for one launch. An empty
array at startup still falls back to the configuration.

For a new key, add its name to `DR_KEYS` and its default to `_dr_defaults`.
Document it in [the configuration reference](CONFIG.md).

If a project configuration is untrusted, `dr_load_config` skips that
file and continues reading the other layers. Commands can then stop if
they require the skipped file.

---

## Pattern: the dispatcher

`bin/dr` runs `dr go` as `exec dr-go`. The `dr-*` scripts also run directly.

- `exec` replaces the current process. The target receives signals and
  controls the terminal. The shell reports the target's exit status.
- The dispatcher lists the `bin/dr-*` files in its help. A new command
  appears when its file exists.
- Put a different `dr-sync` earlier on `PATH` to make the dispatcher use it.
  An unknown verb reports close matches based on substrings.

---

## Pattern: agent modules

Agents share the mound, Git, and data workflows. Native support differs
for context, resume, sign-in, model providers, plugins, and skills. Keep
the measured behavior in `lib/agents/<agent>.sh`.

```bash
dr_agent_load() {
    local agent=${DRAUGR_AGENT:-claude} file default
    default="$DRAUGR_ROOT/lib/agents/default.sh"
    file="$DRAUGR_ROOT/lib/agents/$agent.sh"
    [ -f "$file" ] || file=$default
    [ "$file" = "$default" ] || . "$default"
    . "$file"
}
```

The interface handles source preparation, context paths, import readiness,
launch and provider arguments, session variables, and session preparation.
`dr_agent_session_env` exports its values before `DRAUGR_MODEL` and
`DRAUGR_ENV`. Session preparation sets `DR_AGENT_SESSION_ARGS` and
`DR_AGENT_SESSION_DROPPED` and keeps requests that it does not recognize.
Argument helpers write one argument per line.

Only `dr-plugin` loads `lib/plugins/codex.sh`. Lint that module too. It uses
the receipt and packages in `DRAUGR_PLUGIN_STORE/codex`.

- `lib/agents/default.sh` defines the interface and the fallback behavior
  for agents without a module. For example, it reports that memory
  transfers are unavailable.
- Define only what differs from the default. `dr_agent_load` sources
  `default.sh` first, every time, so a module that leaves a function out
  gets the default and never the module loaded before it.
- Do not repeat a default. A copied body freezes that answer, so a later
  change to `default.sh` reaches every agent except the one that copied
  it. `tests/agents.bats` compares the bodies and fails on a repeat.
  Record the reason the default is right as a comment instead.
- `lib/common.sh` loads the default functions on source.
  `dr_load_config` loads the active module after reading configuration.
- Pass paths to module functions as arguments. Use `dr_mound_sh` with
  single-quoted scripts to make the mound expand variables such as `$HOME`.

To add an agent, start from an empty module and add one function for each
measured difference. Read `default.sh` for the interface, but do not copy
it: every function you leave out already has a tested answer. Add a case
to `tests/agents.bats`. `dr_agent_known` reads the directory to find the
supported modules.

---

## Pattern: mocking `sbx` and `ssh`

`tests/mocks/sbx` records arguments in `$DR_MOCK_LOG` and supplies
`ls --json` output based on `$DR_MOCK_STATE`. Build the argument list
before calling `dr_sbx` so tests can compare the actual arguments.

`tests/mocks/ssh` writes to the same log with an `ssh` prefix. Decode
the base64 startup file to inspect the command that Bash runs in the mound.
Git can also fetch over `ssh://`. To inspect only the attach, set
`DRAUGR_AUTO_SYNC=false` or read the first call.

Use `dr_make_win_repo` to create a fixture under `/mnt/<drive>/`. WSL can
use the Windows drive. CI supplies a writable Linux directory at the
same path. CI counts skips and allows only the documented cases that
need Windows PowerShell. A read-only fixture directory would leave
other tests unrun and fails that check.

### Standing in for the mound's git repository

`tests/sync.bats` uses Git's URL rewrite to redirect
`ssh://<name>.sbx/<path>` to a local clone. The production command can
run its normal fetch.

```bash
git config "url.$fake.insteadOf" "ssh://$name.sbx$mound"
```

`dr_fake_mound` in `tests/helper.bash` sets up the clone.
`dr_mound_commit` writes commits there. The test fetches real refs and
counts real commits.

`git remote get-url` applies the rewrite, so use
`git config remote.draugr.url` to check the stored URL. The real fetch
also caught an earlier bug where an unreachable mound returned success
with `--check-only`.

### Standing in for the mound's filesystem

Set `DR_MOCK_MOUND` to make the mock run `exec` and `cp` against a fixture
directory on the host.

- `exec` maps each absolute argument into the fixture. The command or
  script body runs as supplied.
- `cp` expects the Windows spelling for host paths. The mock converts
  `C:\…` back to `/mnt/c/…` without calling `dr_path_win`. A mistake in
  the production conversion then points to a file the mock cannot find.

Call `dr_mound_memory_dir` and `dr_fake_sbx_root` directly. They export
variables. Command substitution runs in a subshell, so its variables
would stay there.

These tests exercise project-key conversion. A wrong key such as one
without `-c-Code-…` where expected leaves the file under a path that
the test cannot find.

---

## Pattern: the mound commands

`dr-up`, `dr-go`, `dr-shell`, `dr-stop`, `dr-rm`, and `dr-status` use
`dr_context` to find the repository and load configuration. It requires a
repository on a Windows drive for these operations.

```bash
dr_context      # sets DR_REPO, DR_REPO_WIN; fills in DRAUGR_* and DR_ORIGIN
```

`dr-up` handles startup. If the mound is absent, it uses `sbx create`. If
the mound is stopped, it uses `sbx exec <name> true`. A running mound needs
no startup. `dr-go` calls `dr-up` as a separate process, so `dr-up --print`
previews the same startup logic.

The sandbox specification fixes ports, memory, template, and kits at
creation. `dr-up` reports a change to that configuration. For settings
that require a rebuild, use `dr-up --recreate`.

Use `sbx exec <name> true` to start a stopped sandbox without attaching.
`sbx run` also attaches a terminal.

---

## Pattern: the git loop, and which direction is which

`dr-sync` fetches through `ssh://<name>.sbx/<mound path>` using
`$DRAUGR_REMOTE`. The remote that sbx adds uses a Git daemon on Windows
loopback. From WSL, `127.0.0.1` points to WSL, so that fetch gives
`Connection refused`. The SSH connection starts a stopped sandbox without
a published port.

`dr-send` runs Git in the mound to fetch from the read-only host mount.
A normal push to the checked-out branch would fail.

```bash
sbx exec <name> git -C <clone> fetch /run/sandbox/source main:refs/remotes/host/main
```

The fetch uses the mounted checkout. It writes a remote-tracking ref
and leaves the agent's working tree alone.

Use `dr-cp` for uncommitted files. `sbx cp` writes to the mound as
`root:root`. Draugr changes the copied files to the agent's uid 1000 so
the agent can edit them.

`dr-status` reads local refs because connecting can start a stopped mound.
It reports the state as of your last `dr-sync`.

---

## Pattern: reports go to stdout, diagnostics to stderr

Use `dr_info`, `dr_ok`, `dr_warn`, `dr_error`, and `dr_heading` for
diagnostics and prompts on stderr. Write report headings and rows to
stdout so they stay together in a pipe.

`dr-status` once printed its headings to stderr and its rows to stdout.
The streams had separate buffers, so a row could appear before its heading.
Its local `heading()` writes to stdout. A test captures stdout and checks
the order.

## Pattern: one definition per constant

Define each value that stays the same across hosts in one place. Read
the value there or pass it as an argument. Add a test that rejects extra
copies. In two cases, comments that asked readers to keep values in sync
missed some copies.

### Fixed Forge ports

`lib/forge/ports.conf` holds five lines in `NAME=NUMBER` format.
Bash and PowerShell read the same file.

| Reader | When it reads the file | Variables |
| --- | --- | --- |
| Bash | `_dr_read_forge_ports` when `lib/common.sh` loads | `_DR_FORGE_SSH_PORT` and four other port variables |
| PowerShell | When a script loads `lib/forge/ports.ps1` with the dot operator | `$DrForgeSshPort` and four other port variables |

The tests enforce these rules.

- Read the file as data. Never run its contents as commands.
- If a definition is missing or invalid, stop the command. A fallback value can differ from the definition.
- Use placeholders such as `@SSH_PORT@` in templates. If any placeholder remains, refuse to install the file.

Load `ports.ps1` with the dot operator in the script body. PowerShell
leaves `$PSScriptRoot` empty when it evaluates defaults in a `param` block.

### Defaults for the layer store and model port

The `-Root` parameter in `lib/forge/layer.ps1` defines the default layer
store. If `DRAUGR_FORGE_LAYERS` is empty, `bin/dr-layer` omits `-Root`.
PowerShell supplies the path and identifies it as the default.
Keep that path out of `lib/common.sh`.

The model port has two definitions because `share/ollama-proxy/ollama-proxy`
can run without Draugr. A comment at each definition points to the other.
If you change either default, update both. `tests/model.bats` fails if
they differ.

---

## Pattern: one list, two syntaxes

`dr-data` uses `DRAUGR_DATA` to select rsync files. `dr-go` uses the
same patterns to exempt data files from the clean-tree check.
`lib/common.sh` keeps both implementations together.

| Entry | Means | `case` form | rsync form |
|---|---|---|---|
| `scratch/raw/` | that directory and all under it | `"${entry%/}"/*` | two rules: the dir and `/**` |
| `tmp/**` | a pattern, anchored at the repo root | `$entry` unquoted | `--include=/tmp/**` |
| `*.parquet` | a bare name, matched at **any** depth | `$entry` against the basename | unanchored `--include=*.parquet` |

`dr_data_matches` combines literal directory names with wildcard suffixes.
[Quoting in patterns](#quoting-is-what-makes-something-a-wildcard)

Pass `--include='*/'` first so rsync enters directories. Add the configured
entries, then `--exclude='*'`. rsync uses the first match. Add `-m` to omit
empty directories.

An unquoted expansion splits a list and also expands path patterns.

```bash
for entry in $DRAUGR_DATA; do …      # don't
```

For example, Bash can replace `tmp/**` with the files in the current
directory. Use `read -ra` to split on `IFS` and keep the patterns intact.

```bash
read -ra entries <<< "$DRAUGR_DATA"  # do
```

The tests run real rsync. This caught a pattern expansion that changed
the list before rsync read it.

---

## Pattern: a process that outlives the command that started it

A warden is a process that keeps a dependency mound running. It holds a
session so sbx does not stop the mound after 30 seconds of idle time. It
counts claims and stops the mound when none remain for the configured
delay. It runs after `dr-dep up` returns.

```bash
setsid "$_dr_bin/dr-dep" warden "$name" --sandbox "$name" --linger "$lingering" \
    </dev/null >>"$(dr_dep_dir "$name")/warden.log" 2>&1 &
```

1. Use `setsid` so the warden has a separate session from the terminal.
2. Redirect stdin from `/dev/null` and both outputs to its log. An unread
   pipe can fill and block a writer.
3. In the child, close inherited file descriptors above the standard
   streams. Keep fd 255 because Bash uses it to read the script.

   ```bash
   for _fd in /proc/self/fd/*; do
       case "${_fd##*/}" in 0|1|2|255) continue ;; esac
       eval "exec ${_fd##*/}>&-" 2>/dev/null || true
   done
   ```

   A test run left fd 3 open to a Bats pipe. All tests passed, but the
   runner waited for the inherited pipe to close.

Check the PID in `warden.pid` with `kill -0` before starting a replacement.
If the warden dies, the mound stays up and the next `dr-up` starts another
warden. Keep that failure behavior for long-lived helpers.

---

## Pattern: a reporter with three answers

Commands that ask the mound, sbx, a process table, or the network need
a result for a failed query. The original rule in `bin/dr-sync` protected
the removal guard from interpreting a failed connection as permission to
delete the mound.

```
0   the clean answer                 nothing to lose, quiet, no credential needed
1   the definite other answer        unfetched commits, the agent is running, in use
2   could not find out               the mound did not answer, the probe is missing
```

Keep the query failure distinct from both valid answers. Otherwise
a removal guard can discard unfetched work, or an export can tell the
user to close an agent when the query did not reach the mound.

Use `|| return $?` to preserve the status. Let the function that knows
the cause print it. Consumers include `dr-sync --check-only`, `dr-mem check`,
the agent memory probes, and the policy queries. Other functions use
named states. For example, `Get-VaultAccess` in
`lib/forge/vault-access.ps1` returns an empty string if it cannot tell.

A more specific failure code can keep the older contract. `dr-mem export`
returns 3 if the agent was writing and the copy did not run. Other
export failures return 1. A caller that only needs success or failure
still stops on 3. `dr-go` can use 3 to retry after it stops a running agent.

Handle each result where the caller needs to report it. Here is the
shape from `bin/dr-status`.

```sh
mcheck=0
"$_dr_bin/dr-mem" check >/dev/null 2>&1 || mcheck=$?
case "$mcheck" in
    0) row mound "nothing unexported" ;;
    1) row mound "has memory that is not in the store. Use dr-mem export." ;;
    *) row mound "could not be read" ;;
esac
```

`dr-rm` and `dr-up` report unrecognized statuses explicitly. If a probe
adds a new result, the caller can still stop and show the reported status.

Keep the reason from the module. For example, if it reports that Codex
is running, a second message asking whether the mound runs can mislead
the user. A default agent module can return a fixed answer because it
already knows that it has no memory implementation.

Test all outcomes. `tests/mocks/pgrep` uses `DR_MOCK_AGENT_RUNNING`
for running processes and `DR_MOCK_PGREP_BROKEN` for status 2. That lets
a test trigger a query failure without using the host's process table.

## Pattern: receiving a tree from a mound

`dr-data pull`, `dr-mem export`, and the Codex plugin build copy files
from a mound to the host. Keep each command's transfer tool. Use the
incoming file helpers in `lib/common.sh` for the checks before publication.

```sh
dr_stage                            # $DR_STAGE: host-owned, outside the repo
<your transfer into "$DR_STAGE">    # rsync, sbx cp, cp -a: your business
dr_incoming_validate_tree "$tree"   # shape: links, special files, odd names
dr_incoming_within_limits "$tree"   # size: DRAUGR_INCOMING_MAX_FILES / _SIZE
dr_incoming_dest_ok "$root" "$dest" # place: inside the root, after resolution
dr_incoming_publish "$staged" "$dest" "$keep"   # the swap, by rename
```

Check file types before counting bytes. A file count can miss a link
that points outside the staged tree.

`dr-data pull` uses the shared limits. It checks paths and reports
refusals itself, then merges files into the working tree. A directory
swap serves transfers such as memory, where the publish helper keeps
a named copy such as `memory.previous` or `seed.old`.

If a helper fails, it reports the failure and returns 1. The caller
uses `dr_die` to name the command, the action to take, and the stage
path. Set the caller's cleanup trap when it creates the stage.

## Two traps that cost real time

ShellCheck reads a comment that starts with its name as a directive.
The second line in this example produces SC1073 or SC1072.

```bash
# read -ra splits on whitespace, rather than leaving it to word splitting, which
# shellcheck (rightly) complains about
```

Start the comment with another word so ShellCheck reads it as prose.

`jq @tsv` turns `C:\Code` into `C:\\Code`. `dr-ls` uses `join("\t")` because
its fields cannot contain a tab. Use `@tsv` only when your data contains
no backslashes or when your reader decodes them.

---

## When you add a pattern, document it here

When you add a shared pattern, explain it here in the same change.
Describe what it does, why it exists, and what a reader would miss
if they only read one of the files that use it.

---

## House rules

1. Keep one script per command so a reader can follow that command alone.
2. When a command stops, use `dr_die` to report the error and the action
   the user can take. For "Not a git repository", suggest `git init` or
   changing to the project directory.
3. Keep diagnostics on stderr so stdout stays usable in a pipe.
4. Require a clean state or an explicit `--force` for destructive actions.
5. Name the sbx command that failed so a reader can repeat the call.
6. Prefix internal helpers with `_dr_` to reduce conflicts when Draugr
   sources a project's `.draugr.conf`.
7. Keep persistent state with the repository or its store. Use
   `~/.config/draugr` for user configuration, `$DRAUGR_MEM_STORE` for memory,
   and `${XDG_STATE_HOME:-~/.local/state}/draugr` for claims and warden PID
   files. Claims describe the current machine and can expire without a
   backup.
8. Add a section here for a new shared pattern in the same change.
9. Add a full-line comment to each block of more than five lines of code.
10. Write inverted Bats assertions as `! cmd || return 1` so a failure
    propagates from any part of the test.
11. In PowerShell with `$ErrorActionPreference = 'Stop'`, leave native stderr
    on the console or use the capture pattern in [Native stderr under Stop](#native-stderr-under-stop).
12. In a source assertion, remove comments and anchor the match to what
    the test requires. A comment can quote removed code. A prefix can
    match a different name. Reverse the fix to make sure that the test
    fails for the expected reason.
13. In tests, limit `pkill -f` and `pgrep -f` to `$DR_TMP` or
    `$DR_MOCK_MOUND` so they match only that test's processes. If the
    pattern cannot include a test path, use the PID.
    `tests/lint-pkill-scope.sh` checks this.

---

## The comment-density rule

Add at least one full-line comment to a block with more than five lines
of code. Describe what the next lines do or why they are needed. A
comment immediately before a function can cover the function's opening
block. A blank line separates the comment from the code.

The linter excludes heredoc bodies and blank lines when it counts code.
A trailing comment can document one statement. The lint rule counts
only full-line comments.

```bash
./tests/lint-comments.sh              # everything CI checks - use this form
MAX=8 ./tests/lint-comments.sh …      # relax it while refactoring
```

Run the script without arguments to use the same file list as CI.
If a long block needs no comment, consider splitting it at a boundary
that makes the code easier to read.

---

## Working on Draugr

Run `dr-go` in a Draugr development checkout to start a mound for it.
The agent works in a clone. Its mount of your host checkout is read-only
in clone mode. Fetch the agent's commits with `dr-sync` and review them
with `dr-diff` before merging.

`dr-init` writes `.draugr.conf` and the kit's `.draugr/kit/spec.yaml`.
Commit both. It adds `.draugr/kit.applied`, `.draugr/create.applied`, and
`.draugr/tmp/` to `.gitignore` so the clean-tree check leaves state files
out of its report.

A test in a Claude Code mound on sbx 0.53, without `/mnt` at startup,
reported 1117 tests, 18 skips, and no failures. Eight skips were for
rsync, which a current `dr-up` installs when it can. CI runs the same
suite on Ubuntu and allows the documented Windows PowerShell skips.

- The tested mound had `bats`, `jq`, `shellcheck`, and `python3`. If a tool
  is missing, install it with the kit. Install commands run before the
  repository arrives in the workspace.
- Install PyYAML (`python3-yaml`) to run `tests/kits.bats`. It parses both
  shipped kit templates. The other tests read the templates as text and once
  passed with invalid YAML. CI fails if this module is missing. Its two
  allowed skip reasons apply to Windows PowerShell.
- The tests need a writable Windows-style path. `dr_win_root` looks for
  `/mnt/c/Temp` and then `/mnt/c`. With `IS_SANDBOX=1`,
  `dr_win_root_make` can run `sudo -n mkdir -p /mnt/c/Temp` and
  `sudo -n chmod 1777 /mnt/c/Temp`. CI makes the same directory.
- `dr-go` and `dr-shell` need a terminal. The test image lacked `script`
  from `bsdextrautils`, which caused 32 failures. `dr_pty` uses Python's
  `tests/pty_run.py` instead. Keep that name. If you call the file
  `pty.py`, Python imports it in place of its own module and `pty.fork`
  is unavailable.
- The data filter tests need real rsync. Without it, a result can look
  empty and let exclusions pass incorrectly. `need_rsync` skips those
  tests if the tool is missing. `dr-data` also needs rsync in the mound
  to move files across SSH.

### What cannot happen in a mound

Run these tests on a host with the required Windows tools.

- `forge-api.bats` needs Windows PowerShell and uses
  `tests/appsandbox_mock.py` for the daemon.
- Live `dr-forge` and `dr-layer` runs need AppSandbox on Windows 11 with
  `VirtualMachinePlatform` enabled.
- Live mound tests need sbx and a running sandbox.
  [Testing strategy](#testing-strategy)

### Keep a live run off your own configuration

Live tests run the host commands as your user. Use
`DRAUGR_CONFIG_HOME=$(mktemp -d)` to give the test its own configuration,
trust store, and kit library. If it uses dependencies, set a disposable
`XDG_STATE_HOME` as well. These development variables stay outside
`DR_KEYS`.

Use a test repository under `/mnt/<drive>/Temp`. `dr_win_root` finds a
fixture path for the suite.

### Separate checkouts for releases and development

`~/draugr` is a symlink, which points to the checkout that provides your `dr-*` commands.
If it points to the development checkout, each edit takes effect the next time a command runs.

Keep a second checkout at a release tag for daily use. Point `~/draugr` to that checkout.
`install.sh --path` adds `$HOME/draugr` to PATH, so changing the link switches the commands.
Keep `tmp/` out of the release checkout. The test harnesses in that directory point to the development checkout.
Never run a command with its working directory inside the release checkout.
That checkout can have an untrusted configuration.
Its mound name can match the development checkout's mound name.

The test suite must use the checkout that contains the tests. For example, `run dr-doctor` finds its command through PATH.
An assertion such as `grep -q … "$DR_ROOT/bin/dr-up"` reads directly from the checkout.
If PATH points to another checkout, a command can miss a fix or pass because it still has a guard that you removed.
A mutation test under `tmp/mut-*.py` changes the development files. If PATH runs another checkout,
the mutation survives and reports a passing check that never ran.

`tests/helper.bash` puts `"$DR_ROOT/tests/mocks:$DR_ROOT/bin"` first on PATH before any test runs.
Keep the mocks first. `tests/forge-ps.bats` removes that exact prefix to find the real `powershell.exe`.
`tests/harness.bats` makes sure that three commands resolve to files under `$DR_ROOT`.

Both checkouts share `~/.config/draugr/`, the memory store, `%LOCALAPPDATA%\Draugr`, and
`%ProgramData%\Draugr\forge-parents.json`. The forge index records its file format version.
If the development checkout writes a newer format, `dr-layer thaw` and `drop` can refuse it in the release checkout.
Update the release checkout if it no longer supports the format.

---

## Running the checks

The test helper sets a Git discovery boundary at the Windows fixture root. This matters when
`DRAUGR_TEST_WINROOT` is inside a checkout: a plain-directory fixture must not inherit the real
repository and let a mocked `dr-init` or `dr-up` write the setup files of that checkout.

```bash
sudo apt install jq shellcheck bats python3  # the sqlite3 module of Python verifies real WAL recovery

shellcheck --external-sources --shell=bash lib/common.sh lib/agents/*.sh lib/plugins/*.sh lib/forge/*.sh \
    install.sh tests/mocks/* bin/* .githooks/* tests/executable-paths.sh \
    share/ollama-proxy/ollama-proxy
./tests/lint-comments.sh                # the comment-density rule, below
./tests/lint-inverted.sh                # `! cmd` assertions that cannot fail
./tests/lint-native-stderr.sh           # native stderr that `Stop` would make fatal
./tests/lint-pkill-scope.sh             # test patterns that match another test's processes
./tests/lint-param-case.sh              # locals that differ from a `[switch]` parameter in case alone
bats -j 8 tests/                        # -j 8 takes the suite from ~280s to ~70s
```

Run these seven checks before a commit. If you change the workflow or
this block, compare the two lists. A stale local ShellCheck list once
missed modules, mocks, hooks, and Forge code that CI checked. The globs
pick up new files in the listed directories. `./tests/lint-comments.sh`
gets its list from the script.

Use targeted ShellCheck directives such as `# shellcheck disable=SC2034`
for configuration values that another script reads. Keep the rest of the
check active for real unused variables and typos.

### Enable the commit hook, once per clone

```bash
git config core.hooksPath .githooks
```

On `/mnt/c` with `core.fileMode=false`, Git ignores the executable bit
on disk. Use `git update-index --chmod=+x` to record it.
`.githooks/pre-commit` applies that change to staged paths from
`tests/executable-paths.sh` and reports each file that it updates.

`tests/repo.bats` checks the mode even if the hook is off. For ten commits,
`tests/mocks/ssh` had mode `100644`. Bash skipped it on `PATH` and found
the runner's real `ssh`.

### The runner is not this machine

CI uses Ubuntu. Development under WSL on `/mnt/c` gives the tests a
different filesystem and toolchain.

- With `core.fileMode=false`, a script can work locally but reach CI
  without an executable mode. Enable the commit hook above.
- Git 2.49 can create `refs/remotes/<remote>/HEAD` during fetch. That ref
  exposed the wrong filter in `dr_other_branches`. Tests on Git 2.43
  did not create it by default. The regression fixture creates the ref
  with `git symbolic-ref` so it works across versions.
- A checkout on `/mnt/c` has a Windows path. Elsewhere, WSL needs
  `WSL_DISTRO_NAME` to form a UNC path. CI lacks that variable.
  `dr-forge gateway` once tried to convert `lib/forge/probe.ps1` before
  it wrote the gateway. CI failed 24 of 25 gateway tests while WSL passed.

If CI and your checkout differ, reproduce the runner's conditions.
Try a clone on the WSL filesystem with `WSL_DISTRO_NAME` unset and
the Windows interop tools off `PATH`.

---

## Testing strategy

The Bats suite runs in CI with mock calls to sbx and SSH. It tests path
translation, configuration precedence, rsync filters, project keys, and
trust hashes. Use real rsync for data filters and real Git for repository
creation. These tests exposed transfers that could include `.git` and
patterns that Bash expanded too early.

Use a real sandbox to test creation, the mounts in `/proc/mounts`, memory
transfers, and rsync timing. CI does not run that tier. When the docs
give a measured result, see the design and safety guides for the setup
and observations.
[Design](DESIGN.md) · [Safety](SECURITY.md)

1. Make sure that a guard test reaches that guard. A scan test once passed
   because the earlier clean-tree check stopped it.
2. Make sure that lint checks see the right files. The comment lint once
   succeeded with an empty file list. `git ls-files` can miss a new script
   that you did not stage.
3. Check skips separately from the exit status. CI allows two skip
   reasons for missing Windows PowerShell. A skip from an unwritable
   Windows-style fixture path fails CI.
