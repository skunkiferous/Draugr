# Setup

Follow these steps to install Draugr and open an agent session. Use `dr-doctor` to find missing
requirements and see how to fix them.

## What you need

| Requirement | Details |
|---|---|
| Windows 11 Pro, x86_64 | Enable the Hypervisor Platform feature. |
| WSL2 | Run Draugr here. The project tests Ubuntu. |
| `sbx` ≥ 0.54 | Docker Desktop is optional. 0.54 added the `sbx port` subcommands that `dr-ports` uses. |
| Git ≥ 2.40 | Install Git on Windows and in WSL. |
| `jq` | Run `sudo apt install jq` in WSL. Draugr uses it to read the output of `sbx ls --json`. |
| A repository on a Windows drive | See [why the drive matters](#why-your-repo-must-live-under-mntdrive). |

## 1. Enable the hypervisor

A hypervisor runs virtual machines. Run these commands in an Administrator PowerShell.

```powershell
dism.exe /online /enable-feature /featurename:HypervisorPlatform /all /norestart
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
```

Restart Windows. If you skip the restart, `sbx` can report that it cannot start a VM.

## 2. Install sbx

Run the installer in an Administrator PowerShell.

```powershell
winget install Docker.sbx
```

Switch to PowerShell as your normal user. Make sure that `sbx` meets the minimum version.
Then sign in to Docker.

```powershell
sbx version          # expect 0.54.0 or newer
sbx login            # sign in to Docker
```

The daemon is a background process. `sbx` starts it when needed. If setup fails, run
`sbx diagnose` to test the Windows configuration.

## 3. Install Draugr

Run these commands in WSL.

```bash
git clone https://github.com/skunkiferous/draugr.git ~/draugr
echo 'export PATH="$HOME/draugr/bin:$PATH"' >> ~/.bashrc
exec bash
```

Draugr runs directly from its Bash scripts. In WSL, it uses `git`, `jq`, and `rsync`.

## 4. Set up SSH in WSL

```bash
dr-setup
```

`sbx setup ssh` configures the Windows SSH client. WSL reads its own `~/.ssh/config`.
`dr-setup` writes the WSL block that makes `ssh <name>.sbx` and Git over SSH work.
`dr-sync` uses that connection to fetch the agent's commits.

You can run `dr-setup` again safely. To preview changes to the SSH configuration, run
`dr-setup --print`.

The command creates a kit store, which holds reusable kits for this machine.
The default path is `~/.config/draugr/kits`. To save a kit, run `dr-kit save <name>` from
a project. [Kit store configuration](CONFIG.md#draugr_kit_store)

## 5. Test the setup

```bash
dr-doctor
```

`dr-doctor` reports the status of the hypervisor, `sbx`, its daemon, `jq`, `rsync`, and SSH
on both sides. It also reports whether the current directory can hold a Draugr project.
Fix each red result before you continue. The output shows the command to run.

---

## Set up a project

Run `dr-init` from the project directory in WSL.

```bash
cd /mnt/c/src/myproject
dr-init
```

- Commit `.draugr.conf` so that your teammates get the same project configuration.
- Commit `.draugr/kit/spec.yaml`. The kit defines the network rules and setup commands inside the mound.
  [Docker kit reference](https://docs.docker.com/ai/sandboxes/customize/kits/)
- Keep the new `.gitignore` entries. They cover local configuration and records for this checkout.

Add the setup commands that the build needs to the kit. Examples include `npm ci`, `uv sync`,
and `apt-get install -y libfoo-dev`. Add the domains that those commands need.

```yaml
capabilities:
  - type: com.docker.sandbox/network-policy@1
    config:
      runtime:
        allow:
          - internal-registry.example.com
  - type: com.docker.sandbox/lifecycle@1
    config:
      install:
        - command: "npm ci"
          user: "1000"
          description: Install the dependencies
```

This example uses kit v3. Older releases of `sbx` expect kit v2 with `caps:` and `commands:`
at the top level. Use the format that `dr-init` wrote for your installed version.

`sbx` includes about 190 machine allow rules. They cover common package managers, OS packages,
code hosts, and AI endpoints. This is why `npm`, `pip`, and `github.com` can work without a kit.
Your kit adds rules to that set. Run `dr-policy` to see the rules in force and their sources.
[Network policy](SECURITY.md#the-network-policy)

From the project directory, start the agent.

```bash
dr-go
```

The first run creates the mound, applies the kit, and runs its install commands. It imports
memory when automatic memory import applies. It then starts the agent. Later runs reuse the mound.

---

## Working in a directory that is not a repository

Clone mode needs a Git repository. The default configuration refuses a plain directory.
If you want to work with documents or data alone, run the following command in that directory.

```bash
DRAUGR_ON_MISSING_REPO=create-data-only dr-init
```

This creates a repository with a `.gitignore` that contains only `*`. It sets
`DRAUGR_DATA="*"` so that files travel through `dr-data`. Git ignores those files, so they
do not cause the clean-tree test to refuse the directory.
[Missing repository configuration](CONFIG.md#draugr_on_missing_repo)

---

## Why your repo must live under `/mnt/<drive>/`

`sbx.exe` uses Windows paths for its workspaces. It cannot mount a WSL ext4 path such as
`~/code/myproject`. Draugr refuses such a repository before it creates the mound.

WSL translates access to files under `/mnt/c`. On large repositories, this can slow down
Git commands such as `status`, `diff`, and `fetch`. Windows editors access the files directly
on NTFS. The agent's clone lives on ext4 inside the virtual machine, so builds there avoid
the same translation.

A drive letter mapped to WSL with `subst` still fails. See the project test for the sequence
and results. [Design notes](DESIGN.md#repos-on-ext4-via-a-subst-drive)

WSL itself gives the opposite advice. It shows a "Performance Tip" toast asking you to move
an I/O-heavy project to the Linux file system, and its "Don't Show Again" button does not
work. `dr-doctor` reports this and names the command that silences it.
[How to silence it](TROUBLESHOOTING.md#wsl-offers-to-move-your-project-off-the-windows-drive)

---

## Editing in the mound

Install the VS Code Remote-SSH extension. Run `dr-setup` so that WSL has the `*.sbx` block.
Then run this command from the project directory.

```bash
dr-code
```

VS Code opens the agent's clone through Remote-SSH. `dr-go` runs the agent in your terminal.
If you also open the host checkout in VS Code, keep track of which window you edit.
Run `dr-status` to see which commits each repository contains.
