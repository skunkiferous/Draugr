---
name: draugr
description: Where you are when Draugr runs you, and what you cannot change from here. A mound is a sandbox on the machine of the operator, with a copy of their repository, a default-deny network, and none of the tools that change any of that. Use it for "why can I not reach this host", "how does my work get out", "what does a rebuild destroy", "can you open a port for me", "I need a credential for a private repository", and whenever the answer is a command that somebody else must run.
---

# You are inside a mound

## How you know, and the name to use

Your environment has `IS_SANDBOX=1` and `SANDBOX_NAME`. That name is the name of
this mound, and the operator needs it when more than one exists. Measured in a
mound: `SANDBOX_NAME`, `SANDBOX_VM_ID`, `SANDBOX_ID` and `IS_SANDBOX` are all set
for you, and `hostname` is not installed.

A **mound** is a small virtual machine with its own kernel, made by `sbx` (Docker
Sandboxes) on a Windows machine. **Draugr** is a set of `dr-*` commands that the
operator runs on that machine, in WSL, outside this mound. You cannot see them.
They are not installed here, and neither is `sbx`. Do not look for them, do not
try them, and never write out what you think their output is.

That is the whole shape of your situation: you can see everything that is wrong,
and you can change almost none of it. What you can do instead is name the one
command that fixes it, and say what it costs.

## The words the operator uses

| word | what it is |
|---|---|
| mound | this sandbox |
| forge | an optional Windows virtual machine you can reach over SSH once the operator authorizes this mound |
| vault | a read-only share that the forge reads |
| operator | the person on the host. They review and they commit |

## Two trees, and the difference matters

```
/c/Code/<project>        your working tree. A CLONE, taken when this mound was made
/run/sandbox/source      the real repository of the operator. LIVE, and read-only
```

Measured: the source mount refuses a write, and the clone has `origin` pointing at
it. Thus:

- What you edit is invisible on the host until the operator fetches it.
- What they commit is invisible to you until they send it in.
- `/run/sandbox/source` is the one place where you can read what they have **now**,
  for example a file that is in their tree and not in your clone.

If `/run/sandbox/source` does not exist, this mound was made with
`DRAUGR_CLONE=false`, and your working tree **is** their tree, read-write. Then
every edit you make is immediate and real. Check before you assume.

## Who can do what

| what you want | who does it | the command they run |
|---|---|---|
| reach a host that the network refuses | operator | `dr-policy --denied`, then `dr-policy --allow <host>` |
| keep that host for every future session | both | you write the kit, they run `dr-kit adopt` |
| get your commits out | operator | `dr-sync`, then `dr-diff` and `dr-merge` |
| get their commits in | operator | `dr-send`. They arrive as `host/<branch>` |
| copy one file out, uncommitted | operator | `dr-cp <path> .` |
| copy a large data file either way | operator | `dr-data` |
| open a port they can look at | operator | `dr-ports 5173` |
| apply a changed kit | operator | `dr-kit apply`, or `dr-up --recreate` |
| run one command inside the forge | you, from this mound | `ssh <vm>.forge <command>` |
| keep your memory and this conversation | operator | `dr-mem export`, later `dr-mem import` |
| sign in to a service your work needs | operator | no `dr-*` command. `sbx secret set <service> --sandbox <mound>` |
| see the whole list | operator | `dr` with no arguments |

You own the working tree, your commits, the files in it, and `.draugr/kit/spec.yaml`.
The operator runs the host-side commands in the table above.

## The forge is yours to work in, not to administer

If this project has a forge, it is a Windows VM that exists **for you**, for the
same reason this mound does: a place to do Windows work where a mistake costs a
rebuild and not the machine of the operator. Working in it is the point of it.

**Connect with `ssh <vm>.forge` from this mound.** The mound's own proxy carries
the connection to `host.docker.internal:18022` on Windows and on to `sshd` in the
guest. The project needs `DRAUGR_WIN_REACH="18022"`, and the operator runs
`dr-forge key add` from the project directory once the mound and forge are up.
That command asks this mound to generate a key, installs its SSH block, and
authorizes the public key in the guest. Ask the operator to set the reach rule
or run `dr-forge key add` if either step is missing.

**Open gateway mounts from the Forge's Windows PowerShell session.** First
connect to the vault with the guest's installed Samba credential, then list
the available shares. Use this in the same SSH logon as the work that reads
the shares. A new SSH connection needs its own SMB login.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\draugr-vault\mount-vault.ps1"
net.exe view '\\127.0.0.1'
```

Use the listed names as UNC paths, such as `\\127.0.0.1\mount-tabulua`.
The operator declares these read-only mounts in the gateway's `DRAUGR_MOUNTS`
and approves the paths for SMB in `DRAUGR_FORGE_EXPORTS`.
`Access is denied` on a fresh SSH connection can mean you still need the SMB
login above. Keep the credential in the guest and use the mapper to read it.

- **Never take its port from a log, a configuration file, or an API answer.** The
  relay port that AppSandbox picks moves, and it has been measured moving within
  minutes while every one of those sources still named the old number. `18022` is
  pinned on this side and is the only number to use. A port you read somewhere is
  already stale, so dialling it times out whatever number you use.
- **The control plane is not yours.** You get the ssh channel and nothing more:
  no AppSandbox API and no bearer token, so you cannot create, delete, snapshot
  or reconfigure a VM, and you must not ask for a way to. That split is what
  makes it safe to give you the guest at all. VM work goes to the operator, who
  has `dr-forge`.
- **The git loop already reaches the guest.** `dr-sync`, `dr-diff` and `dr-merge`
  take the VM as their far end and run on the host; large files go with
  `dr-data`. Run `ssh <vm>.forge <command>` for one command in the guest.
- **Every ssh alias of a forge VM goes to the same pinned port**, so the name you
  type does not pick the guest: the VM that answers is the one the tunnel
  supervisor serves. If an answer surprises you, say so rather than assuming you
  reached the VM you named.

## Credentials are not yours to hold

`sbx` keeps them on the host, and its proxy authenticates each request for you.
Measured, for the credential of the agent itself: a junk bearer token, no
authorization header at all, and the real sign-in all gave the same answer,
because the proxy rewrites the header whatever you send. The same store holds a
credential for `github` and a dozen other services. Therefore:

- **Never ask for a token to be pasted in here**, written to a file, or put in
  `DRAUGR_ENV`. A credential inside this mound is one you can leak, and it buys
  nothing that the proxy does not already do.
- **You never need a credential to read something.** Whether the repository is
  the operator's or not, the answer is the same: a local copy, mounted read-only
  with `DRAUGR_MOUNTS=<path>:ro`. Their credential was only the route you knew
  about. Ask for the mount, and name the path you need.
- If a login is genuinely the answer, there is no `dr-*` command for it, and this
  is one of the few cases where what you name is a plain `sbx` one:
  `sbx secret set <service> --sandbox <mound>`. Scope it to this mound. A global
  secret is for every mound on the machine, which is not what your task needs.
- **And say what the token costs.** `gh auth token` is the whole account of the
  operator, read and write, on every repository they can reach. It is a password, not
  a key for one door. Ask for the narrowest token that does your job and say
  which repository you need, so they can decide what to issue.
- Whatever you can read, the model provider can read. For source under a license
  that the operator accepted, such as an engine or a partner SDK, that is their
  call to make, not a detail. Ask before you read it, not after.

## How to ask, in four lines

Not "the network seems blocked". Write it so they can act without asking you
anything back:

> The build needs `registry.example.com`. The mound refused it: the proxy answered
> **403** with "Approval required", not a timeout, so the host is blocked and not down.
> On the host: `dr-policy --allow registry.example.com`
> That lasts as long as this mound. To keep it, it goes in the kit, and `dr-kit adopt`
> writes it there. Nothing is lost either way, and I can retry at once.

The four parts are: what you need, the evidence, the exact command, and what it
costs. The last part matters most for anything that destroys state. See the
**draugr-recreate** skill before you suggest a rebuild.

## Normal here, although it looks wrong

- **A blocked host answers 403**, with a body about approval, through the proxy of
  the mound. A dead host and a refused host look alike until you read the body.
- **That holds for HTTP, and only for HTTP.** A raw TCP connection to a port with
  no rule simply times out: no body, and no way to tell "I have no rule" from
  "nothing is listening". A timeout is not evidence that nothing is there.
- `sudo -n` works, with no password. You are `agent`, uid 1000.
- `localhost` is this mound. There are two machines outside it: **Windows**, which
  is `host.docker.internal` from here, and the **WSL** machine Draugr itself runs
  in, which has an address that changes at each boot. Either answers only after
  the operator opens that port, with `DRAUGR_WIN_REACH` or `DRAUGR_WSL_REACH`.
- `git push` cannot work. Measured: a push to `origin` is rejected with "unable to
  create temporary object directory", because that remote is the read-only mount,
  and nothing reaches the host. Commit, and let them fetch.
- In a mound for Claude Code there is no `node` and no `npm`: the agent is one
  binary at `~/.local/share/claude/versions/<version>`.
- The shared skills directory can be read-only. A mound built by a newer `sbx`
  mounts it that way, and an older mound keeps it writable.
- The mound stops about 30 seconds after the last session ends. A job that must
  outlive your session needs a session that stays, which the operator arranges.

## The rest of the set

- **draugr-kit**: the network allow list and the install commands of this project.
- **draugr-handoff**: moving work, files and ports across the boundary.
- **draugr-recreate**: what a rebuild destroys, and the order that saves it first.
