# The forge: a Windows VM your agent can build and test in

A forge is a Windows virtual machine (VM) with GPU acceleration.
An agent in a Linux mound can use it to build and test Windows software.
To enable the feature, set `DRAUGR_FORGE` to the VM name.
[Optional by construction](#optional-by-construction)

Live tests covered `dr-forge status`, `doctor`, `up`, `down`, `screen`,
`exec`, `push`, and `pull`. They also covered `base` and `rollback`.
`dr-setup --forge` writes the SSH configuration that WSL needs.
`dr-forge init` sets up a new VM. `dr-forge rm` removes a VM.
`dr-forge gateway` creates the project for the gateway mound.
`dr-layer` manages the virtual disk layers.

`dr-layer provision` can build a Windows base from an ISO.
It sets up MSYS2, the base tools, the automation and screen servers,
the vault mount, and VS Code.
To install .NET Framework 3.5, supply the CAB file with `--netfx`.
Live tests covered individual steps and the full network path.
The original provision tests stopped at the network test.
A complete provision run still needs a live test.

Sections marked *measured* describe tests and their results.
Sections marked *read* use source code or documentation.
Sections marked *unmeasured* describe work that still needs a test.
For the manual disk backup procedure, see the disk guide.
[Forge disk layers](FORGE-DISKS.md)

## Optional by construction

- Set `DRAUGR_FORGE` to a VM name to use Forge. If it is empty, the normal
  mound workflow can run without Forge. `dr-doctor` skips Forge diagnostics.
- The Forge commands and helpers live in `bin/dr-forge`, `bin/dr-layer`,
  and `lib/forge/`. The usual mound commands need no AppSandbox or
  PowerShell module.
- The shell tests use mocks. `tests/forge-api.bats` uses real Windows
  PowerShell with `tests/appsandbox_mock.py` in place of AppSandbox.
- The Forge has fewer guarantees than a mound. The gateway kit carries
  the Unreal network rules. [Forge safety model](SECURITY.md)

---

## Where the line falls: Draugr owns the mechanism, you own the contents

| Draugr provides | The project supplies |
|---|---|
| Commands to create, prepare, and remove a VM | The parent disk and its contents |
| SSH, desktop access, Git, and file transfers | The project that uses the VM |
| Disk layers and the `adopt`, `new`, `freeze`, `thaw`, `drop`, and `list` operations | What goes into layer 1 and later layers |
| A general Windows base, named layer-0 | Which optional components to enable |
| A gateway for the VM | The allowlist for the project's work |

Asset libraries can span many engine versions. The editors you need
depend on the versions that your purchases support. Keep the Visual
Studio and engine layers in the project that uses them. Unreal motivated
the design and many measurements in this guide.
[Project layers](#what-is-a-layer-not-the-base)

The shared base includes MSYS2, Unix tools, VS Code, desktop automation,
VNC, and a desktop capture task. A Windows VM for another purpose can
use the same tools.

Optional components default to off. UE 4.27 needed .NET Framework 3.5 and
showed "an app on your PC needs the following Windows feature". Enable
it for a project that needs it. Windows calls it a Feature on Demand.
Since the guest cannot use Windows Update, `install-netfx3.ps1` gets its
payload from the Windows ISO in the vault. Draugr checks for that source
before provisioning.

[Directory layout](#which-directories-exist-and-which-of-them-you-keep)

---

## Why not the obvious things

| Option | Result |
|---|---|
| UE5 in Linux or Docker | Builds Linux software. UE5 does not support cross-compiling Windows games from Linux. |
| Windows containers | Process isolation needs matching guest and host builds. Hyper-V isolation does not supply GPU-PV. The editor needs a desktop. |
| A second physical PC | Runs the build on a separate machine that the agent must reach over a network. |
| A GPU-accelerated Windows VM on this host | Runs the editor and build in Windows. The mound controls it over SSH. |

---

## The shape

The usual three repositories remain. The build runs in the Forge clone.
The gateway mound gives the VM network access and holds no project clone.

```text
      YOUR REMOTE  (origin)
           ▲  │
      push │  │ pull
           │  ▼
      HOST REPO  ◄──────── dr-sync ────────►  FORGE CLONE
   /mnt/c/Code/MyGame                         (Windows 11 VM: UE5, MSVC,
           │                                   a slice of the GPU — and
           │                                   where the build runs)
           └── the vault, READ-ONLY ────────►            │
                                                         │ no network adapter
                                                         ▼
                                         GATEWAY MOUND ◄── ssh -R tunnel
                                         (tinyproxy; the sbx policy is the allowlist.
                                          EGRESS ONLY — no clone, no files)
                                                         │
                                                         ▼
                                                     internet
```

The guest has no external network adapter. Its proxy reaches the
gateway mound through an SSH tunnel, and the gateway applies sbx network
policy. The project mound runs the agent.
[Project and gateway mounds](#two-mounds-two-policies)

| Path | Who uses it |
|---|---|
| VM control | Draugr in WSL calls the AppSandbox API on the Windows host to create, start, stop, snapshot, or delete the VM. |
| Project data | Draugr uses the usual Git and file commands over SSH, with the Forge clone as the destination or source. |
| Guest network access | The guest proxy goes through the gateway mound and its sbx policy. |

---

## What the base image must contain

The base holds installed tools shared by Forge VMs. A flattened disk
contains the files from the whole chain as one image, which can preserve
an installed base.
[Forge disk layout](FORGE-DISKS.md)

| Capability | Purpose | Implementation |
|---|---|---|
| Shared screen | Lets a person take over the desktop | TightVNC on loopback through SSH |
| Host directories | Reads vault assets and writes scratch data | SMB through the tunnel, with read-only `V:` and writable `S:` |
| Git | Transfers project commits | MSYS2 |
| rsync | Transfers artifacts and logs | MSYS2 |
| Package manager | Installs tools from the allowed repository | MSYS2 pacman |
| Desktop automation | Reads accessibility controls and handles GUI dialogs | An MCP server in session 1 |
| Unlocked automatic sign-in | Gives desktop tools access to the interactive session | AppSandbox keeps the password from expiring |
| Tunnel and proxy | Gives the guest a path to the gateway | `guest/install-tunnel-key.ps1` and `127.0.0.1:3128` |
| Loopback adapter | Lets certificate revocation checks start | [Loopback adapter](#the-loopback-adapter) |
| Windows Update | Prevents automatic restart during a long build | Automatic updates off in the base |

### The default base, item by item

Use `dr-layer provision` on the host to build the base from a Windows 11
guest. It starts the gateway and tunnel before the guest downloads
anything. The phases are safe to run again. Select phases with `--only`
or skip one with its `--skip-<phase>` flag.

Install AppSandbox first. Create the VM and install Windows. Add the first
SSH key and complete any sign-ins. The AppSandbox API provides no command
execution or initial key deployment.

Windows-MCP serves SSE or Streamable HTTP on a chosen address and port.
This lets SSH forward the endpoint from the desktop session. With stdio
over SSH, the server runs in session 0 and cannot see desktop controls.
The deploymenttheory server detects this and disables its desktop tools.
Windows-MCP reads the Windows accessibility tree. Test actions took
0.2–0.5 seconds each. The setup uses a token and a loopback binding.
[CursorTouch Windows-MCP](https://github.com/CursorTouch/Windows-MCP) · [deploymenttheory Windows MCP server](https://github.com/deploymenttheory/windows-mcp-server)

The server uses Python 3.14 or later through `uv`. The gateway allows
downloads from `**.astral.sh`, `pypi.org`, `files.pythonhosted.org`,
`github.com`, and `objects.githubusercontent.com`. GitHub serves the
interpreter. The deploymenttheory alternative runs as one Go binary and
recommends a server started at logon in an unlocked session. If the base
drops Python, a stdio-to-TCP adapter in session 1 is another option.

Windows prevents a non-elevated process from controlling administrator
windows and UAC prompts. The test identified these rights in the guest.
[Windows elevation notes](https://github.com/sbroenne/mcp-windows)

| Entry point | Session | Rights |
|---|---|---|
| `ssh` | 0 | Full administrator token, with `IsInRole(Administrator)` true |
| PowerShell tool of the MCP server | 1 | Filtered token in the desktop session |

The test used default UAC values `EnableLUA=1`,
`ConsentPromptBehaviorAdmin=5`, and `PromptOnSecureDesktop=1`. The SSH
session ran the installers as administrator without a UAC prompt. If an
existing desktop program requests elevation, its prompt appears on the
secure desktop, outside UI Automation, AutoHotkey, and VNC.

For a VM where a person needs to read and accept that prompt through the
viewer, `PromptOnSecureDesktop=0` moves the prompt to the regular desktop.
The base keeps the default. The tests did not need this change or
`ConsentPromptBehaviorAdmin=0`.

Use AutoHotkey v2 to replay a known series of actions in a Slate window
with an empty accessibility tree. Run it in session 1. For a window
with accessible controls, Windows-MCP can select them by name.
[Accessibility measurements](#what-the-tree-actually-sees-measured)

#### Both installed and driven end to end *(measured)*

`lib/forge/guest/install-automation.ps1` installed the tools over SSH in
the test. uv 0.12.19 took 4 seconds to install into
`%USERPROFILE%\.local\bin`. `uv tool install windows-mcp` took 40 seconds
and installed CPython 3.14.7 and windows-mcp 0.8.6 with fastmcp 4.0.10.
The test extracted AutoHotkey 2.0.28 to `C:\Tools\AutoHotkey` without an
installer or file association.

| | Size |
|---|---|
| `uv` itself | 41.2 MB |
| CPython 3.14 | 60 MB |
| the server's environment | 153 MB |
| AutoHotkey | 4.3 MB |
| **total in the base** | **≈258 MB** |

The tool's wheel cache used 150.7 MB before and after `uv cache prune`.
The environment still used those entries. `uv cache clean` removed them.

`windows-mcp install` registered the task. The server started in session 1.
From the host, `ssh -L 18765:127.0.0.1:8765` carried `initialize`, which
returned HTTP 200. `Snapshot` returned the 1920x1080 desktop, its open windows,
and controls with coordinates and `[action: click]`. Without a token, the
request returned 401.

Keep the desktop server on port 8765. The Unreal Editor plugin uses
`http://127.0.0.1:8000/mcp`. The tunnel already forwards port 8000 for it.
[Unreal MCP plugin](#an-optimisation-not-the-target-unreals-own-mcp-plugin)

The same AutoHotkey script gave different results in the two sessions.

| Launched from | What `WinGetTitle("A")` and `WinGetList()` returned |
|---|---|
| `ssh` (session 0) | `<error: Target window not found.>`, and **no windows** |
| the `PowerShell` tool of the MCP server (session 1) | `C:\Windows\SYSTEM32\cmd.exe`, and the window list with `Program Manager` |

The test used the same user, binary, and VM for both launches. The SSH
session could not see the desktop windows.

#### Pixels, and what they actually need

Screen recognition can use different tools depending on what it needs to
find.

| the job | what it needs | cost |
|---|---|---|
| find known **text** on a window | OCR, and **Windows has one offline**: `Windows.Media.Ocr` | milliseconds, CPU, no download |
| find a known **icon** | template matching, of the OpenCV class | milliseconds, CPU |
| understand an **unfamiliar** screen | a vision-language model | the only one that needs a model |

For a known label in a Slate window, Windows OCR can read it. After you
find the path through the screen, replay it with AutoHotkey.
[Replay technique](#discovery-is-expensive-repetition-should-not-be)

For an unfamiliar screen, give the image to the agent in the mound.
The installed `windows-mcp` server has a tested `Screenshot` tool. The
agent can read the image from the existing conversation.

GPU-PV gives the VM access to the GPU. A model server running there
would add several GB to the base and compete with the editor, shader
compilation, and lighting builds. CUDA through GPU-PV is untested here.
The gateway policy keeps model access outside the VM.

If a project needs a local model, it can use the host's query-only
Ollama proxy. Ollama's native port `11434` has no authentication and
accepts administration requests such as `DELETE /api/delete`.
`DRAUGR_MODEL_URL` defaults to the proxy port `11435`. Ollama loads
the model on request and unloads it after the keep-alive period.
[Ollama proxy](../share/ollama-proxy/)

The test host has a 24 GB RTX 4090. `Win32_VideoController` reports
4 GB because its field is 32-bit. Ollama was absent from that host.
The loopback access test comes first. If the host access rule reaches
a proxy listening on Windows loopback, the proxy can stay on that address.

The base adds no pixel processing tools for this case. Revisit that
decision if the work needs frequent progress checks or repeated waits
for a dialog. That path is still untested.

The base takes these packages from the permitted MSYS2 repository.

| Package | Why it is in the default base |
|---|---|
| `git` | projects are versioned. git *is* the replication path to the host |
| `rsync` | artifacts and logs without a share |
| `openssh` | keys, `ssh-keygen`, `scp` |
| `curl`, `wget` | fetches through the gateway proxy |
| `unzip`, `zip`, `p7zip` | assets arrive as archives |
| `jq` | `.uproject` is JSON. This sets `EngineAssociation` without a GUI |
| `diffutils`, `patch` | to compare and patch configuration between engine versions |
| `make` | build glue |
| `openssl` | hashes and certificates |
| `less`, `file`, `tree`, `nano` | the minimum for a human who must look around over ssh |
| `ripgrep`, `fd` | search of a 100+ GB tree at a usable speed (**UCRT64** builds, into `/ucrt64/bin`) |

After installing and testing the packages, MSYS2 grew from 439 MB to
487 MB.

- Use the `mingw-w64-ucrt-x86_64-` prefix for native UCRT64 packages.
  The binaries go into `/ucrt64/bin`. The older prefix
  `mingw-w64-x86_64-` can give "target not found".
- Close pacman's stdin when you run it over SSH. If `--noconfirm` leaves
  a prompt, the command can hang without new log lines. Use
  `< /dev/null` to get an error instead. If you need to close input for
  a pipeline, put it in a subshell. `foo | head -1 < /dev/null` gives
  the empty input only to `head`.

Use the Windows Python from `uv` for MCP. It supplies COM and Windows UI
Automation support. The MSYS2 Python is a POSIX build.

#### Licences, since this base installs itself

The table comes from the license metadata of 26 MSYS2 packages and 90
Python distributions in a built guest. Most components use
OSI-approved licenses. The p7zip clause below is an exception.

| from | toolset | the engines that accept it |
|---|---|---|
| VS 2017 | 14.16 | 4.15 - 4.24 |
| VS 2019 | 14.29 | 4.22 - 5.0 |
| VS 2022 | **14.38** | 5.0 - 5.5, which refuse anything newer (*read*) |
| VS 2022 | **14.44** | 5.4 and up, with **5.8** (*measured*) |
| MIT / BSD / Apache-2.0 / ISC / Unlicense | curl, jq, openssl, zip, openssh, ripgrep, fd, `uv`, and about 85 of the 90 Python packages |
| Other permissive | unzip (Info-ZIP), file, pillow (MIT-CMU), pywin32 and `typing_extensions` (PSF) |
| Weak copyleft | `certifi` (MPL-2.0) |

These licenses permit unattended installation. GPLv2 §5 and GPLv3 §9
allow a user to run the software without accepting the license. The
provisioning script fetches each component from its upstream source to
the machine that runs the build.

If you distribute a VHDX, snapshot, or disk with GPL binaries, follow
the source requirements in GPLv2 §3 and GPLv3 §6. Depending on how you
distribute the binaries, these can require the matching source or a
written offer. A provisioning script downloads packages without
distributing a prepared disk image.

- `p7zip` uses LGPL plus `custom:unRAR`. The unRAR clause bars using
  the code to build a RAR-compatible archiver. `bsdtar` covers most of
  the base's use of p7zip.
- `windows-mcp` uses MIT and installs the GPL dependencies
  `fuzzywuzzy` and `python-levenshtein`. The Python environment therefore
  contains GPL code.

Website terms can also govern downloads. PyPI and `repo.msys2.org`
serve packages. The vendor publishes `astral.sh/uv/install.ps1` for
shell use and `autohotkey.com/download/2.0/version.txt` for version
checks. The test did not review the terms at `tightvnc.com`. If you
already have the installer, pass it to `install-screen-access.ps1 -Msi`.

### What is a layer, not the base

Keep the Epic Games Launcher and Unreal Engine out of the shared base.
The launcher uses a personal account. The editor version depends on
the assets you need to open.

Marketplace assets support the engine versions that were current when
the authors sold them. Authors can stop updates when sales stop. A
library built over ten years can include assets for Unreal Engine 4.x.
Open an older asset in the last editor that supports it. Add it to a
project, then migrate the project to a later editor. At over 100 GB
per editor, a dozen versions take more than a terabyte.

Start with a base that has no engine and one layer per engine version.
The layers can [stack further](#layers-stack-and-only-the-top-one-is-appsandboxs).

```text
layer-1.vhdx                 the accounts and toolchains layer   <- read-only parent
  +-- layer-2-ue427.vhdx     differencing child: one editor
  +-- layer-2-ue53.vhdx      differencing child: one editor
  +-- layer-2-ue58.vhdx      differencing child: one editor
```

A differencing VHDX stores changes to its parent disk.
`New-VHD -ParentPath
<base> -Differencing` creates a child. AppSandbox uses `VhdxPath`
[exactly as written](FORGE-DISKS.md#how-appsandbox-stores-a-vm). You can
give AppSandbox a child disk that you create yourself. This avoids its
[snapshot bug](#it-has-a-bug-that-decides-the-design). Each child adds
one engine without a full copy of Windows.

- After you create a child, keep its parent read-only. Any write to
  the parent makes its children invalid. Keep the parent outside
  each VM folder. See the [VM folder deletion rules](FORGE-DISKS.md#the-vm-folder-comes-from-the-disk-path).
- Windows updates, caches, and configuration also go into the child.
  A child grows as Windows writes to new blocks. Deleting a 10 GB
  file in the guest does not shrink the disk file.

After five days of normal use, the `ue-427-test` child used 31.0 GiB
over a 21.6 GiB parent. The engine stayed in its read-only parent.
The chain was `layer-0` → `layer-1` → `layer-2-ue427` → the VM. Most of the
growth came from two large files that Windows rewrites.

The base image let Windows manage `pagefile.sys` and `hiberfil.sys`.
The page file can keep growing with the commit charge, the amount
of memory Windows promises to back. The hibernation file takes
40–75% of RAM. This VM does not use it to resume.

Microsoft gives no single formula for the size of a page file that
Windows manages. The crash-dump configuration sets the minimum. The
file grows if the commit charge passes about 90% of the commit limit.
With the default automatic dump, it starts small. A second crash
within four weeks raises it to min(RAM, 32 GB).

“1.5× RAM” and “3× RAM” are troubleshooting rules. On the host with
127.9 GiB of RAM, Windows allocated 8192 MB, about one sixteenth of RAM.
Peak use was 0. Set a limit on the page file because writes to a child
are permanent until you flatten the chain or rebuild the VM.

[`dr-forge init`](#making-a-forge-usable-and-unmaking-it-init-and-rm)
now handles both files for each VM. This works with existing layers.
A change to the base image would require you to rebuild the whole
chain. The fix limits future growth. The child keeps the blocks it
already holds. The proposed layer layout still needs a disk test
on a test VM.

### Where Visual Studio goes, and why it is one layer rather than many

The engine version determines which Visual Studio version it needs.
Epic's table for 4.27 lists *"4.22 or Later: VS 2017 / VS 2019"* and
*"4.25 or Later: VS 2019 (Default)"*. It omits VS 2022 for 4.x.
Unreal Engine 5.x moves to VS 2022. A library that spans 4.x and
5.x needs at least two Visual Studio versions.

Microsoft supports installing VS 2017, 2019, and 2022 side by side.
Each version has its own folder. The installations share SDKs, C++
toolsets, and runtimes. If you change a workload in one version,
you can change what another version sees. Uninstalling one version
removes file associations for all of them. Keep them in one layer.

Within VS 2022, UE 5.0 through 5.5 needs MSVC 14.38 or earlier. UE
5.8 built with the current toolset in this project. VS 2022 can hold
several toolsets in the same installation. Keep both toolsets in
the layer.

#### Where the installer comes from, and why the URL is also the checksum

Use the `aka.ms` short link. It redirects the guest to the download.

```text
https://aka.ms/vs/17/release/vs_community.exe     ->  301
https://download.visualstudio.microsoft.com/download/pr/<guid>/<sha256>/vs_Community.exe
```

The `kits/unreal` policy allows `aka.ms` and
`download.visualstudio.microsoft.com` through `**.visualstudio.microsoft.com`.
For the compiler without the IDE, use `vs_BuildTools.exe` in place of
`vs_community.exe`.

The URL uses a product version number. All three links resolved,
and the SHA-256 of each download matched the redirect URL.

| URL | Visual Studio | bootstrapper | SHA-256 (from the redirect) |
|---|---|---|---|
| `aka.ms/vs/15/release/vs_community.exe` | **2017** | 4,420,888 B | `1bf11fc98cf22d93498180d50794219a0cbb860a98880e29836bb66acadc0123` |
| `aka.ms/vs/16/release/vs_community.exe` | **2019** | 4,422,856 B | `d70a79f50e37c337227a928875fcef8d233b71056d4c967f070d92f1584d2c7e` |
| `aka.ms/vs/17/release/vs_community.exe` | **2022** | 4,474,136 B | `e6b61fd64e03ffa252060602e3873ef09dff477c168d3aeab233e07299e82344` |

An invalid version such as `vs/19` or `vs/22` returns an HTML page
from Bing with HTTP 200.

```text
302 -> https://www.bing.com?ref=aka&shorturl=vs/19/release/vs_community.exe
200    Content-Type: text/html
```

Both `curl -O` and `Invoke-WebRequest -OutFile` can save the web page as `vs_community.exe`
and report success. Compare the SHA-256 to make sure that the file
matches the redirect. To detect an HTML page first, check
`Content-Type`. The bootstrapper returns `application/octet-stream`. Bing returns
`text/html`.

The part before the filename in the redirect URL is the SHA-256.
In the test, `aka.ms/vs/17/release/vs_community.exe` resolved to a URL that ends in
`.../e6b61fd64e03ffa252060602e3873ef09dff477c168d3aeab233e07299e82344/vs_Community.exe`. `sha256sum` returned that hash for the 4,474,136-byte
download. Use `curl -I` to read the redirect and keep its target URL.
MSYS2 publishes no `.sha256` file. See `lib/forge/guest/install-msys2.ps1` for how to make
a pin for that installer.

Microsoft's download page also gives
`c2rsetup.officeapps.live.com/c2r/downloadVS.aspx?sku=community&channel=Release&version=VS2022`.
It serves a 4,475,880-byte bootstrapper with different branding.
The guest would need a separate rule for `c2rsetup.officeapps.live.com`. Use the
`aka.ms` link that the kit already allows.

The bootstrapper is about 4.3 MB. It downloads the installation
files from `download.visualstudio.microsoft.com`. Microsoft previously moved downloads
for older releases behind a `my.visualstudio.com` sign-in. These channel
manifests returned HTTP 200 without credentials in the test.

| | channel manifest | build it serves |
|---|---|---|
| `aka.ms/vs/15/release/channel` | 200, 73,540 B | `VisualStudio.15.Release/15.9.83`, the final servicing build of VS 2017 |
| `aka.ms/vs/16/release/channel` | 200, 134,478 B | `VisualStudio.16.Release/16.11.60` |
| `aka.ms/vs/17/release/channel` | 200, 91,781 B | `VisualStudio.17.Release/17.14.41` |

The VS 2017 manifest points to `vs_Setup.exe`, a 4,420,872-byte file
on `download.visualstudio.microsoft.com`. It returned HTTP 200 without a
`WWW-Authenticate` header. The hosts in `kits/unreal` served the
installers for all three versions.

#### Mounting the vault so the desktop can see it

`V:` and `S:` are SMB shares that the guest maps through the
tunnel. Run `guest\mount-vault.ps1` inside the guest. The
visibility of a drive depends on where and how you sign in.

- A drive belongs to one logon session. A drive that SSH maps
  stays in that session. The script reported `V: -> \\127.0.0.1\vault` and
  `vault entries: 1516`, but `dir V:` on the desktop returned
  *"A drive with the name 'V' does not exist"*.
- An administrator logon uses two elevation tokens. A token records
  the permissions of a process. A mapping made with one token stays
  with that token by default.

Only SYSTEM and Administrators can read the vault password file.
The mapper needs administrator permissions to read it. By default,
Explorer and the Epic Games Launcher run without elevation. They
cannot see a drive that the elevated process maps.

The base image sets `EnableLinkedConnections` in section 9b of
`install-guest-base.ps1`. After a reboot, Windows copies a mapping to
the linked token. That lets an unelevated process use a connection
that an elevated process made. The guest has one local administrator
account, and the agent's own session runs with elevation. The
credential gives read access to the vault and write access to
the scratch share. To skip the registry change, use `-SkipLinkedConnections`.

If you instead let an unelevated process read the password file,
it can map the drive without elevation. An installer that runs
with elevation still cannot see `V:`. With linked connections
enabled, map the drives once from the desktop session.

#### Additional read-only gateway mounts

If the gateway runs the SMB vault service, set each directory to
`:ro` in `DRAUGR_MOUNTS`. In the gateway's trusted `.draugr.conf` or
`.draugr.local.conf`, list the paths that SMB can serve in
[`DRAUGR_FORGE_EXPORTS`](CONFIG.md#draugr_forge_exports).
The export list starts empty. If you upgrade, choose which existing
mounts to share.

```bash
DRAUGR_FORGE_EXPORTS="/mnt/c/UE4/Source/TabuLua"
```

Run `dr-up --recreate` to add new bind mounts. Run `dr-up` to change
exports for existing mounts. Draugr reads the kernel's mount flags
and publishes only read-only mounts.

If you remove a path from the list, the next `dr-up` removes the
share and disconnects its live SMB connections. A path change with
the same share name also disconnects clients. Map the share again
if you add it back or change its path. Shares that keep their
paths keep their connections. If Samba is stopped, the list takes
effect at its next start.

For the access rules, see the [security guide](SECURITY.md#the-forge-if-you-turn-it-on).
Draugr builds share names from `mount-` and a lowercase form
of the directory name. For example, `/mnt/c/UE4/Source/TabuLua:ro` becomes
`\\127.0.0.1\mount-tabulua` in the Forge. Only automatic exports use the
`mount-` prefix. If Draugr reports a share-name conflict,
fix it in the gateway configuration before applying it again.

Run `dr-forge doctor` in the gateway project to see its read-only
mounts and Samba configuration. To make sure that a share works,
connect to it from the Forge.

In Windows PowerShell in the Forge, run the installed mapper to
sign in to SMB. Run `net.exe view '\\127.0.0.1'` to list the shares.
Use the network paths in the same SSH logon. Run the mapper again
if you open a new SSH connection.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\draugr-vault\mount-vault.ps1"
net.exe view '\\127.0.0.1'
```

#### Download once, install many times: `--layout`

A layout is an offline copy of the Visual Studio installation files.
Download it on the host. The guest reads it from the vault.

```powershell
# on the HOST, which has internet. One directory per product version - they cannot share.
& $bootstrapper --layout D:\VaultHolder\installers\vs2022 `
                --add Microsoft.VisualStudio.Workload.NativeGame `
                --includeRecommended --lang en-US --wait
```

In the guest, run the installer from an elevated PowerShell session
after you map the vault.

```powershell
# in the GUEST, after mount-vault.ps1, from an ELEVATED prompt. One per layout.
# Start-Process -Wait is not optional - see below.
$p = Start-Process -FilePath 'V:\installers\vs2022\vs_setup.exe' `
     -ArgumentList '--noWeb','--quiet','--norestart' -Wait -PassThru
$p.ExitCode   # 0 = done, 3010 = done with a reboot pending, anything else = failed
```

Use `Start-Process -Wait -PassThru` to get the installation result. If you run
`vs_setup.exe` directly, the shell returns while the installer
runs. `$LASTEXITCODE` gives the result of starting the process.
In one test, it gave 0 and the install failed fourteen seconds later.

A layout includes `response.json`. The bootstrapper passes this file
to the installer, as the log entry `--in "V:\installers\vs2022\Response.json"` shows. The VS 2022
layout includes `Workload.NativeGame` and `Component.VC.14.38.17.8.x86.x64`. If you pass
`--add Workload.NativeGame` at install time, you can get 14.44 without the
14.38 toolset that UE 5.0–5.5 needs.

Use `--lang` when you create the layout. If you use it at
install time, the installer prints `Option 'lang' is unknown` and exits 87
(`ERROR_INVALID_PARAMETER`). This happens before `--quiet` applies. The install
flag is `--addProductLang`. If the layout has one language, the
bootstrapper already passes `--locale`.

A failed install still leaves about 125 MB in
`C:\Program Files (x86)\Microsoft Visual Studio\Installer`. The next run reuses that installer. For
the cause of a failure, read the first fifteen lines of
`%TEMP%\dd_installer_*.log`.

Pair `--norestart` with `--quiet` or `--passive`. In a VS 2017
test, the installer opened a usage dialog and returned without
an error code. It made no installation changes. `--passive`
shows progress without asking for input. `--quiet` shows no
window. Exit code 3010 reports a successful install that still
needs a reboot.

When you build the layout, include the components and language
that the guest needs.

- Use `--add` to select the components. Without it, `--layout`
  downloads the full product, which takes more than 100 GB.
- Use `--lang en-US` to download English. Without it, the layout
  includes every language pack.
- Include the required MSVC toolsets and Windows SDKs at download
  time. `--noWeb` prevents the guest from fetching a missing
  component. Include MSVC 14.38 or earlier if you use UE
  5.0–5.5.
- To resume an interrupted download, run `--layout` again in
  the same directory. It keeps the files you already downloaded.

If you need to download the same bytes again, record the redirect
target on `download.visualstudio.microsoft.com`. Its path contains the SHA-256.
`aka.ms/vs/17/...` follows the latest servicing build, and the hash
changes when the file changes. You can document the `aka.ms` link
and use the resolved target as the pin. VS 2017 stays at its
final build, 15.9.83.

#### Will this layer build the engine versions I need?

The toolsets in this layer cover Unreal Engine 4.15 through 5.8.
The project tested 5.8 directly. Versions 5.6 and 5.7 still need
their own tests.

Unreal uses C++. Even in a Blueprint project, Unreal can call the
Microsoft compiler to rebuild a plugin or compile code from an asset
pack. It also calls the compiler if you build the engine from source.

A toolset is a versioned set of compiler tools. One Visual Studio
installation can hold several toolsets. The engine selects one and
can reject a version newer than it supports.

The guest had these toolsets.

| | |
|---|---|
| A mapped drive belongs to a **logon session** | A drive mapped from an ssh session never reaches the desktop. The script reported `V: -> \\127.0.0.1\vault` and `vault entries: 1516`, and `dir V:` on the desktop answered *"A drive with the name 'V' does not exist"* |
| Within one logon, it belongs to one **elevation token** | The logon of an administrator has two, and a drive mapped in one is not in the other |

With the current toolset in the offline guest, `UnrealBuildTool` reported
`Result: Succeeded` for 5.8. Build Solution also succeeded in the IDE.
For a different engine version, read the preferred and minimum
toolchain versions under `Engine/Source/Programs/UnrealBuildTool/Platform/Windows/`. A build reports a toolset
mismatch in its first few lines.

If an engine requires a toolset newer than 14.44, update Visual
Studio beyond the 2022 17.14 servicing build. Refresh the offline
layout, then install from it again.

The layer includes Windows SDK `10.0.19041.0` and `10.0.26100.0`. If an engine
requires a newer SDK, add it with `--add` and run the installer again.
Unreal's build tools use their own .NET under `Engine/Binaries/ThirdParty/DotNet`.

#### Rebuilding the layouts

Update the layout when you need a new build or a different toolset.
Each layout records its components in `response.json`. All three
layouts used this selection.

```json
"add": ["Microsoft.VisualStudio.Workload.NativeGame;includeRecommended"], "addProductLang": ["en-US"]
```

`--includeRecommended` adds the current toolset for the release channel.
The 2022 layout first held only 14.44. Add 14.38 to the layout
before you use it with `--noWeb` in the guest.

```powershell
# on the HOST. Incremental - this fetches the extra toolset, not the 4 GB again.
& $bootstrapper --layout D:\VaultHolder\installers\vs2022 `
                --add Microsoft.VisualStudio.Workload.NativeGame `
                --add Microsoft.VisualStudio.Component.VC.14.38.17.8.x86.x64 `
                --includeRecommended --lang en-US --wait
```

The layout's `Catalog.json` lists toolset component IDs from 14.29
to 14.44 in the form `VC.<toolset>.<product>.x86.x64`. Use the matching ID with
`--add` for other engine versions. Keep a record of the toolset
versions so that you can build the same layer again.

### Layers stack, and only the top one is AppSandbox's

A differencing disk can also be the parent of another disk. The
diagram shows three read-only disks under the disk that the VM uses.

```text
layer-0.vhdx               Windows, toolchain, screen, mounts, tunnel   read-only
  \__ layer-1.vhdx         the Launcher, VS 2017 / 2019 / 2022          read-only
        \__ layer-2.vhdx   one editor                                   read-only
              \__ layer-3.vhdx   empty on creation - the VM writes here
```

The number in a layer name gives its depth. `layer-0` is the
default base from this repository. You choose the contents of the
other layers. Layer 2 is a child of layer 1 regardless of what the
disks contain. Every layer below the top stays read-only.

Layers 0 and 1 are single disks in this layout. At layer 2, give each
engine version its own name, such as `layer-2-ue553`. At layer 3,
give each project its own name, such as `layer-3-tabulua`.

The 15-character limit comes from the Windows guest hostname. The disk
path can use a longer name, such as `layer-2-ue-5.5.3\disk.vhdx`.
[AppSandbox locates the VM folder from that path](FORGE-DISKS.md#the-vm-folder-comes-from-the-disk-path).
You only need a VM while you build a layer or work in a project layer.

AppSandbox uses the top disk. `asb_vm_delete` removes the whole
VM folder. Keep every parent disk outside it so VM removal cannot
delete a shared layer. To replace a disposable top disk, use
`New-VHD -Differencing`.

Build the chain from the bottom. Boot the layer you want to build
as the top disk. Install its software and shut the guest down
cleanly. After you create a child, keep the parent read-only.

In a test, three `New-VHD -Differencing` calls made a four-level
chain from a 512 MB dynamic base. `Resize-VHD` increased the top
disk's capacity to 1 GB. The report showed `VhdType: Differencing`,
`Size: 1073741824`, and `ParentPath: L2.vhdx`. Each file still
used 4 MB on disk. The PowerShell cmdlet grew the child without
changing the parent or calling the AppSandbox template API.

The test measured disk creation and resize. Booting a four-level
guest through HCS and measuring reads through the chain still need
tests. Keep layers that change often near the top. Children also
inherit the same Windows security identifier (SID) and hostname.
If you plan to run children at the same time, test how the shared
SMB service handles their identities.

The planned workflow includes creating, freezing, listing, replacing,
and merging layers. A two-level chain on a test VM is the first
test for that workflow.

### Which disks difference from this one, and why a scan is not enough

`dr-layer thaw` and `dr-layer drop` stop when the target has a
differencing child. A write to the parent can damage the child
without an error. The damage can appear later when the child boots.

The old check scanned the current layer root, each fixed drive's
`ForgeLayers` directory, and each `VhdxPath` in `vms.cfg`.
That covers a base on one drive and engine layers on another. It can
miss a disk outside those paths. For example, `dr-layer new --root
<somewhere else> --keep-registered` can create a disk that the scan
does not find.

`Get-VHD` reports a disk's parent. It has no property that lists
that disk's children. To find children outside the scan, `new`
records each relationship in one file for the machine.

```text
%ProgramData%\Draugr\forge-parents.json
  { "version": 1, "entries": [ { "child": "D:\...\disk.vhdx",
                                 "parent": "C:\...\disk.vhdx",
                                 "id": "7B02A3FF-..." } ] }
```

`ParentPath` names the specific parent. `DiskIdentifier`
identifies the chain. In tests, the parent, child, and grandchild
reported the same identifier. `Set-VHD -ParentPath -IgnoreIdMismatch`
moved a child to another chain and left the identifier unchanged.
Read both values to see whether the current parent and chain agree.

| What the child reports | What dr-layer does |
|---|---|
| It names the same parent and chain. | Stops. `thaw` accepts `--force`. `drop` has no such override. |
| It names the same parent with a different chain. | Stops and reports the expected chain. |
| The file exists but the command cannot read it, for example because the VM is running or the shell lacks elevation. | Stops. |
| It names a different parent and the chain agrees. | Removes the stale record and continues. |
| It names a different parent and the chain disagrees. | Warns and continues. The current disk is no longer the child's parent. |
| The file is missing. | Removes the stale record and continues. |

The index can block an operation. `drop` still uses `-Name`
and `-Root` with its usual target checks. If the index is corrupt,
`thaw` and `drop` stop. Deleting the index leaves the disk files
and scan in place, but loses records for children outside the
scan. Run `dr-layer list` to see the file and its entries.
The list needs no elevation.

### One forge per project, which the layers decided

[Open question 1](#open-questions) considered sharing a Forge
because each one took over 100 GB. A dozen full copies would take
over a terabyte. A shared Forge also lets agents from different
projects reach each other's code. Read-only layers let the projects
share installed software and keep separate work disks.

```text
layer-0  Windows + the default base        ~35 GB    shared, read-only
layer-1  accounts, Visual Studio           ~25 GB    shared, read-only
layer-2  one engine version               ~100 GB    shared, read-only
layer-3  one project                     the delta   per project, writable
```

Three projects on the same engine use one copy of the 160 GB in
layers 0 through 2. Each project adds its own writable changes.

`DRAUGR_FORGE_DIR` sets the location of the working tree. A clone
at `DRAUGR_FORGE_DIR=D:\work\MyGame` uses the VM's own disk.
The agent works on its copy and pushes changes for review. The
host repository and its history stay outside the agent's reach by
this path. For large assets, one copy can save disk space. You can
place the tree on the writable scratch share. The `V:` vault is
read-only.

| `DRAUGR_FORGE_DIR` | Storage | Review |
|---|---|---|
| `D:\…` on the VM disk | Each side has a copy, including large binary assets. | The agent pushes for review. |
| `S:\…` on the scratch share | The host and the agent share one working tree and its history. | The agent's changes appear directly in that tree. |

You can rebuild the DDC, `Saved\`, `Intermediate\`, and cooked
output. If you put them on `S:`, they take no space in layer 3.
A clone on `D:` holds the changes until the agent pushes them.
Before replacing a project disk, make sure that its work is saved.
For a Visual Studio update or an engine patch, build a new layer
beside the old one. Move each project to it after you save its work.

Plan the RAM budget for one running Forge at a time. Each child
inherits the SID and hostname from layer 0. With one Forge at a
time and no direct network adapter, the guests do not use that
identity at the same time.

A run-state lock prevents two agents from using one desktop, cache,
and editor together. Separate project VMs remove that case. The lock
can still help when a shared working tree has more than one writer,
such as a user on the host and an agent on the `S:` share.

### Which directories exist, and which of them you keep

Use one Forge VM per project. Draugr generates a separate gateway
directory for the current network configuration.

| Directory | How many | Where to push | Contents |
|---|---|---|---|
| Draugr | One | Public repository | `dr-forge`, `dr-layer`, layer 0, and the gateway template. |
| Your Forge project | One | Private repository | The allowlist, build steps for layer 1 and above, and the enabled layer-0 components. |
| Game project | One per game | The game's repository | The mound, `DRAUGR_FORGE`, and the Git checkout that receives the agent's work. |
| Gateway | One active generated directory | Local only | The template with the current allowlist. |

`DRAUGR_WIN_PUBLISH` publishes Windows ports `18888` and
`18445`. The SSH port `18022` is
[fixed](#the-pinned-port-has-a-price-a-far-end-is-not-identified-by-the-vm-being-up).
The supervisor also uses one mutex, `Global\Draugr.forge.tunnel`.
Even if you have several gateway directories, only one gateway
can run and make a Forge reachable at a time.

Draugr generates the gateway with Tinyproxy, Samba, and a default
deny policy for sbx. Supply the allowlist for the job. The hosts
that Epic uses for 4.27 and 5.8 are the same. Generate a new gateway
when a job needs different hosts. Keep the list as narrow as the
job allows.

Draugr uses `DRAUGR_ON_MISSING_REPO=create-data-only` for the
generated directory. Its `.gitignore` contains `*`. You can
run Draugr commands there without tracking or pushing the files.

Game code and data live in the VM. The gateway controls what the VM
can reach. Git brings commits back to the game project on the host.
The `S:` scratch share is writable. The vault mount uses `:ro`.
See [What crosses](#what-crosses).

A different SSH port per VM would let several Forges run at once,
with a separate mound rule and gateway for each VM. The fixed
`18022` port gives one stable rule for the current design.

### An updates layer, for when there are many project VMs

A read-only layer cannot take software updates. Put Windows and tool
updates in an empty layer above the engine. When you need new patches,
replace that layer. The chain stays the same length. Keep each old
layer until you rebuild every VM that depends on it.

| Change | Disk space during the change |
|---|---|
| Rebuild the base layers | Old and new bases, about 160 GB each |
| Replace an updates layer | One base plus the old and new updates layers, tens of GB each |

Use one updates layer per engine version. If you put the updates
below the engine, replacing the updates layer would invalidate the
engine installation. You would need to reinstall over 100 GB
for a Windows patch.

```text
layer-1  accounts, Visual Studio
  +-- layer-2-ue553
  |     \__ layer-U-ue553     patches; replaced, never extended
  |           +-- layer-3-projectA
  |           \__ layer-3-projectB
  \-- layer-2-ue58
        \__ layer-U-ue58
```

Keep the active engine's updates layer current. An older engine
that you use only for [asset migration](#the-asset-migration-workflow-and-what-it-means-for-the-disks)
can keep its existing updates layer or run without one. Projects that
use the same engine can share its updates.

Use the layer for Windows cumulative updates, Visual Studio, and
tool updates such as `pacman -Syu` and `uv self update`. A
new engine version gets a separate layer 2. The base disables
Windows Update with `NoAutoUpdate=1` and stops `wuauserv`.
To refresh the update layer, enable Windows Update in that layer,
install the updates, then disable it again.

Create new project disks on the new updates layer. A differencing
disk stores only the blocks that changed, and its NTFS metadata
points to blocks in its parent. `Set-VHD -ParentPath -IgnoreIdMismatch`
can change the parent path, but it cannot make a disk with different
contents safe to use as the new parent.

> ### The annual rebuild is a copy and a merge, not a reinstall *(measured)*
>
> Copy the engine disk. Repoint the updates disk to that copy and
> merge it into the copy. In `tmp/test-merge.ps1`, all 16 checks
> passed on 512 MB test disks.
>
> - `Set-VHD` accepted the byte-for-byte copy without
>   `-IgnoreIdMismatch`. The copy kept the VHDX identity.
> - Before the merge, the child could read the parent files and see
>   its own new files, edits, and deletions through the copied parent.
> - The merge produced a standalone disk with all those changes,
>   including the deletion, and consumed the child.
> - The original parent stayed a `Dynamic` disk. It kept the
>   original files and did not receive the updates.
>
> In the test on one volume, 100 MB copied in 0.1 s and merged in 1.0 s.
> A real engine layer takes over 100 GB. A cross-volume copy took
> [about 11 minutes](FORGE-DISKS.md#plan-the-time-for-a-disk-copy).
> Merge time follows the size of the child. Expect minutes for an
> updates layer with tens of GB of changes.

If one or two projects share an engine, you can update them in
their own layer 3. That saves the work of maintaining another
layer. If several projects share an engine, one updates layer
lets them share the patches.

[Layer numbers give the disk depth](#layers-stack-and-only-the-top-one-is-appsandboxs).
An updates layer can hold a newer Visual Studio than the parent
that installed it.

### The asset-migration workflow, and what it means for the disks

The tested asset migration workflow uses one engine version at a
time.

1. If the asset comes as a project, use that project. Otherwise,
   import it into a new empty project.
2. Open the project in an engine version that supports the asset.
   Run validation and review the result. Remove any files you do
   not need. Close the engine.
3. Back up the project.
4. Open the target engine, usually 4.27. Show incompatible projects
   and select the project. Choose *convert in place*. Open the
   converted project and run validation again.
5. Create a second empty project. Copy only the assets into it.
   Validate this project too. The asset can depend on files
   outside its own directory, which the copy exposes.
6. If validation passes, add the asset to the library.

With one child per engine version, changing versions takes a
`VhdxPath` edit and a restart. Without layers, moving over
100 GB for each change can take tens of minutes.

Backup and copying work on files. The `EngineAssociation`
field in the `.uproject` JSON file selects the engine version.
Setting it directly to the target version could avoid a dialog,
but that still needs a test. Newer engines offer a commandlet, a
command you can run without the editor, for validation. Try
[rung 1](#the-ladder-of-doors) of the automation guide first.

### Why a shared screen is not optional

The guest in this setup uses Windows Home and has no RDP server.
On AppSandbox 0.1.8 and 0.1.4, `open_display` crashed the
daemon for a GPU-PV guest. The AppSandbox GUI also cannot run
with the headless daemon. Opening the GUI for a screen check
would interrupt the API and require a VM stop and restart.

If the agent needs help with an installer, the user must be able to
act on its open dialog. RDP takes over the console while a user
connects. VNC shares the existing console session, so both can
use the same desktop.

Put a VNC server in the base image. In one test, the base image
predated the VNC install. After moving the VM to that image,
`ssh -L` opened the local port, but the viewer disconnected
because the guest had no server. Running
`windows\install-screen-access.ps1` installed the server in
about a minute.

`forge-screen.ps1` reads the guest's VNC greeting through
the forward before opening the viewer. In a test, a live
server greeted it in 0.50 s and a refused forward closed in
2.01 s. `forge-repoint.ps1` checks the screen server after
the VM boots. If you restore a flattened base, you lose
software you installed afterward.

### When the clipboard stops crossing, look at the host, not the VM

In one test, copy and paste worked inside the guest, but text
could not cross between the host and guest in either direction.
Both a VM restart and a viewer restart left the fault in place.

| Test | With the fault | After the fix |
|---|---|---|
| `GetClipboardOwner()` | No owner | A live window |
| `SetClipboardData` and `GetClipboardData` through Win32 | Worked | Worked |
| `Clipboard.SetText` through WinForms and OLE | Failed | Worked |
| The guest's clipboard, service, and policies | Worked | Worked |
| `tvnviewer` as the first clipboard listener | Responded to `WM_NULL` in under 2 s | Responded |

The Windows clipboard can ask the window that supplied some
content to generate it when a reader needs it. Windows sends
`WM_RENDERFORMAT` for this. If the owning window closes,
the reader can get no data. Direct API calls that do not wait
for the owner can still work.

The stuck clipboard belonged to the host. Restarting the VM
could not reset it. TightVNC Viewer listens for updates through
`SetClipboardViewer`, so restarting the viewer did not
replace the clipboard owner.

On the Windows host, run the following command. This clears the
clipboard and puts empty content on it from `clip.exe`.
Then copy the text you want again.

```cmd
cmd /c "type nul | clip"
```

After copying something, run the following check on the host.

```powershell
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class Clip {
  [DllImport("user32.dll")] public static extern IntPtr GetClipboardOwner();
  [DllImport("user32.dll")] public static extern IntPtr GetOpenClipboardWindow();
}
'@
"owner : $([Clip]::GetClipboardOwner())"     # 0 after you have copied something = this fault
"open  : $([Clip]::GetOpenClipboardWindow())" # non-zero = something is holding it, different fault
```

An owner value of `0` right after a copy matches this fault.
A nonzero open-window value means a process is holding the
clipboard open.

`Set-Clipboard` and WinForms use OLE. OLE needs
`OleInitialize` on an STA thread. A script or tool can
lack that setup. It can report *"Requested Clipboard operation
did not succeed"* even if the clipboard is healthy.
To test from a script, call `OpenClipboard`,
`SetClipboardData`, or `GetClipboardData` directly.
You can also test from an interactive session.

---

### The loopback adapter

If Windows has no network adapter, CryptoAPI does not request
certificate revocation or issuer data. `certutil -urlfetch -verify`
reports `ERROR_NOT_CONNECTED (0x800708ca)` for the URLs and
ends with `CRYPT_E_REVOCATION_OFFLINE`. The gateway logs no
request. The Visual Studio engine integration needs this data,
so an earlier test with a client that accepts missing revocation
results did not expose the failure.

A Microsoft KM-TEST Loopback Adapter gives Windows a local
network interface. It receives a link-local address and no
default route. This lets CryptoAPI send requests through the
existing proxy. In the same guest, the test gave these results.

| Test | No adapter | With the loopback adapter |
|---|---|---|
| `INetworkListManager.IsConnected` | False | True. `IsConnectedToInternet` stays False. |
| `certutil -urlfetch -verify` on the GitHub certificate | `CRYPT_E_REVOCATION_OFFLINE` | Passed with `dwErrorStatus=0` |
| `curl` to `api.github.com` through the proxy | TLS failure | HTTP 200 |
| Direct `curl` to `1.1.1.1`, DNS for `example.com`, and ping | Failed | Failed |

To install the adapter by hand, run `hdwwiz.exe` in the guest.
Select *Install the hardware that I manually select*. Select
*Network adapters*, then *Microsoft*, then *Microsoft KM-TEST
Loopback Adapter*. On Windows 11, `netcfg` installs protocols,
services, and clients. Use the equivalent of `devcon` for a
scripted adapter installation.

```powershell
# create a root-enumerated *MSLOOP device and bind netloop.inf to it (elevated)
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class DevInst {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVINFO_DATA {
    public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  public static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="SetupDiCreateDeviceInfoW")]
  public static extern bool SetupDiCreateDeviceInfo(IntPtr set, string name, ref Guid cls, string desc,
    IntPtr hwnd, int flags, ref SP_DEVINFO_DATA data);
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="SetupDiSetDeviceRegistryPropertyW")]
  public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr set, ref SP_DEVINFO_DATA data,
    int prop, byte[] buf, int len);
  [DllImport("setupapi.dll", SetLastError=true)]
  public static extern bool SetupDiCallClassInstaller(int fn, IntPtr set, ref SP_DEVINFO_DATA data);
  [DllImport("newdev.dll", SetLastError=true, CharSet=CharSet.Unicode, EntryPoint="UpdateDriverForPlugAndPlayDevicesW")]
  public static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr hwnd, string hwid, string inf,
    int flags, out bool reboot);
}
'@
$cls = [Guid]'4d36e972-e325-11ce-bfc1-08002be10318'   # GUID_DEVCLASS_NET
$set = [DevInst]::SetupDiCreateDeviceInfoList([ref]$cls, [IntPtr]::Zero)
$dev = New-Object DevInst+SP_DEVINFO_DATA
$dev.cbSize = [Runtime.InteropServices.Marshal]::SizeOf([type][DevInst+SP_DEVINFO_DATA])
[void][DevInst]::SetupDiCreateDeviceInfo($set, 'NET', [ref]$cls, $null, [IntPtr]::Zero, 0x1, [ref]$dev)
$hwid = [Text.Encoding]::Unicode.GetBytes("*MSLOOP" + [char]0 + [char]0)  # REG_MULTI_SZ
[void][DevInst]::SetupDiSetDeviceRegistryProperty($set, [ref]$dev, 0x1, $hwid, $hwid.Length)
[void][DevInst]::SetupDiCallClassInstaller(0x19, $set, [ref]$dev)         # DIF_REGISTERDEVICE
$reboot = $false
[void][DevInst]::UpdateDriverForPlugAndPlayDevices([IntPtr]::Zero, '*MSLOOP',
  "$env:windir\inf\netloop.inf", 0x1, [ref]$reboot)
Get-NetAdapter
```

The change takes effect without a restart and stays after reboots.
To remove it, uninstall the adapter in Device Manager. Run
`Get-NetRoute -DestinationPrefix '0.0.0.0/0'` and make sure
that it returns no entries. A default route would give the
guest a path that the gateway cannot control.

## The backend: AppSandbox

[AppSandbox](https://github.com/jamesstringer90/appsandbox) runs
without a window. It exposes an HTTP/JSON API and a Python SDK.
It uses HCS and HCN, the Windows services that WSL2 uses for
virtual machines and networking. Draugr uses the API to control
the Forge.

- `gpuMode=1` gives the VM the default GPU. AppSandbox prepares
  the registry, sizes MMIO, and installs the host driver in the
  guest. It updates that driver after the host driver changes.
  The Forge commands accept `0` for none and `1` for the
  default GPU.
- AppSandbox exposes snapshots through the API. See the limitation
  in [Backup and rollback](#backup-and-rollback).
- `networkMode=0` gives the VM no adapter. The other modes are
  `1` for NAT, `2` for external, and `3` for internal.
  You can change `networkMode` and `gpuMode` on a stopped VM.
- AppSandbox supports Windows 11 editions including Home and
  needs no Hyper-V role.
- AppSandbox uses the MIT license.

ExHyperV uses the Hyper-V role and provides a GUI under GPL-3.0.
It has no CLI for the agent to call. The Hyper-V role also
prevents checkpoints on a VM with a GPU partition.

> ### The cost of this choice, stated plainly
>
> At the time of this review, one person maintained AppSandbox.
> The latest release was 0.1.14, and upstream `main` was twenty
> commits ahead. The test host ran 0.1.8. The test host now runs
> 0.1.19, which is the current release, and its guests still run
> the 0.1.8 components.
>
> The upstream pull request template describes contributions as
> "suggestions and examples of possible solutions" that the author
> is "unlikely to formally review or merge". The author uses them
> as a reference for their own fixes. Keep Draugr compatible with
> released versions.
>
> `dr-forge` gives callers commands such as `up`, `down`,
> `exec`, `snapshot`, and `rollback`. Draugr can implement
> them with a different backend. Forge requires an explicit
> `DRAUGR_FORGE` value. See the
> [standing risks](DESIGN.md#standing-risks) for the backend and
> snapshot bug.
>
> AppSandbox releases use EV Authenticode signatures for the
> binaries and Microsoft attestation for the drivers. API changes
> and bugs remain risks even when the release files are signed.

### AppSandbox 0.1.14: what it changes for Draugr

The source comparison covered 108 commits between 0.1.8 and
0.1.14. The test host still ran 0.1.8. The comparison found two
configuration fields to test before moving to 0.1.14.

#### Confirmed unchanged, which is the important part

- `src/backend_win/snapshot.c` matches across 0.1.8, 0.1.14,
  and upstream `main`. The snapshot bug in
  [#152](https://github.com/jamesstringer90/appsandbox/issues/152)
  remains, and [#199](https://github.com/jamesstringer90/appsandbox/pull/199)
  did not merge. Draugr still uses the disk layer workflow and
  `lib/forge/vmscfg.ps1`.
- 0.1.14 gives each VM an ID and adds `/v1/vm-ids/{id}`.
  Its README says *"VM subroutes also accept `/vms/{name}` in
  place of `/vm-ids/{vm_id}`"*. That keeps the VM name routes
  that `dr-forge` uses.
- `vms.cfg` keeps its block format and adds two fields.
  `Read-Cfg` keeps the raw lines so unknown fields survive
  a read and write.
- `sshInfo` still reports the relay port. The source comparison
  found no stable relay port, so Draugr keeps the forward on `18022`.

#### Worth having, and none of it is reachable from WSL

The API listens on the Windows loopback. Forge PowerShell
scripts under `lib/forge/*.ps1` already run on Windows.

- `POST /vms/{name}/screenshot` gives a PNG at the guest's
  resolution and includes metadata. `/vms/{name}/input` sends
  mouse and keyboard actions. An agent claims a control session
  with its identity, vendor, model, and purpose. It can wait
  for a session, and the status can report a canceled claim.
  The upstream README says *"screenshot capture, SSH, and desktop
  input can be used with the viewer open or closed"*. Test that
  on a GPU-PV guest before retiring `lib/forge/screen.ps1`.
  On 0.1.4 and 0.1.8, `open_display` crashed the daemon for
  that kind of guest.
- `POST /vms/{name}/ssh/sessions` opens an SSH session with
  an optional command. The API can read, write, and close it.
  `dr-forge exec` currently uses the pinned forward, an
  `ssh_config` alias, the gateway mound, and a base64 wrapper
  across five parsers. The session API can simplify Windows-side
  commands. Git and data transfers from Linux still need the tunnel.
- `GET /v1/operations` lists the HTTP method, path, and input
  schema for each operation. `GET /v1/version` lists
  `capabilities`, which includes `snapshots`, `templates`,
  `screenshots`, `input`, `sshSessions`, `gpuSelection`,
  `guestOs`, and `templateGuestOs`. `dr-forge doctor`
  could use the list to report a missing capability before a command runs.
- The API can grow the disk of a stopped VM. `POST /vms/{name}/sas`
  sends Ctrl+Alt+Del. See `dr-layer set` for the constraints
  on a disk that is part of a layer chain.

#### What must be measured before the forge moves onto it

Test the following behavior on 0.1.14 before using it for the
regular Forge workflow.

| Test | Source change |
|---|---|
| `dr-layer provision --iso` **measured, it works** | *"Stop attaching installer ISOs to Hyper-V VMs"* removes the ISO from the runtime VM document. Phase 0 uses an ISO to install Windows. See the 0.1.19 section below. |
| `dr-layer thaw` | *"Preserve Hyper-V VM state files across starts"* changes how AppSandbox handles the files that `thaw` restores. |
| Gateway network | *"Improve HCS VM startup and HCN switch selection"* and *"Support existing external switches"* change switch selection under `NetworkMode`. |
| Clipboard behavior in `docs/SECURITY.md` | *"Improve clipboard transfers and add per-VM sharing controls"* and *"Harden clipboard validation"* change the behavior that guide describes. |
| GPU-PV | *"Keep NVIDIA CUDA compatibility working across driver updates"* and the shim changes affect the guest GPU. |

0.1.14 writes `Id=` and `DiskResizeSupported=1` into each
VM block. `New-VmBlock` writes fourteen fixed keys, so
`new` and `thaw` omit these two.

- If `Id=` is missing, AppSandbox assigns an ID on load.
  `new` needs a fresh identity. `thaw` restores the layer
  under a new ID, which matters to callers that identify VMs by ID.
  Draugr uses the name.
- `DiskResizeSupported=1` allows the API to grow the disk.
  The block that `thaw` writes loses this value.

One option is for `freeze` to save the complete source
block and for `thaw` to restore compatible fields. Test which
fields can be restored first. Copying `Id` back blindly could
reuse a stale identity.

### AppSandbox 0.1.19: what changed, measured on this host

The host moved from 0.1.14 to 0.1.19. The guests kept their
0.1.8 components. Everything below was measured on that
combination, with the gateway mound on sbx 0.57.

#### The forge works, and nothing in Draugr had to change

`dr-forge up` brought up the whole chain: the gateway published
on 18888, the vault share on 18445, the VM started, the guest
keys were restored, the SSH test command ran, the tunnel
supervisor started, and guest egress answered 403 through the
proxy. `dr-forge doctor --deep` passed ten of its eleven checks.
`status`, `exec`, `key list`, `key add` and `down` all behaved as
documented. `dr-layer provision --verify-only` reported
seventeen of nineteen phases ok.

The eleventh check and the two failed phases are the same guest
gap: `draugr-exec`, `draugr-job` and `draugr-visible` are not
installed in that guest. A host upgrade cannot remove commands
that were never there. `dr-forge init` installs them.

#### What the API gained, and what a 0.1.8 guest answers

`host.json` keeps its eight keys, the API port, and the MCP
endpoint. `GET /v1/version` reports `fileTransfers` and
`diskResize` among its capabilities, and `guestOs` gained
`ubuntu2604lts`. The VM status route gained three fields. On a
guest running the 0.1.8 components they read:

```json
"diskResizeSupported":  false,
"fileTransferSupported":  false,
"agentVersion":  "unknown"
```

That is the measured cost of leaving the guests alone. File
transfer, added in 0.1.15, does not reach the forge, and the
guest agent version that 0.1.19 displays reads `unknown`.

The Python SDK is additive. `headless-api\README.md` is
byte-identical to the 0.1.14 one, and `asb.py` only gains
`file_list`, six `file_transfer_*` methods, a `pty` option on
`ssh_open`, and `hdr_enabled` on `configure_display`. No method,
route or argument was removed or renamed.

#### Re-checked, and unchanged

- `src/backend_win/snapshot.c` is byte-identical at 0.1.8,
  0.1.14 and 0.1.19. Issue
  [#152](https://github.com/jamesstringer90/appsandbox/issues/152)
  is open and
  [#199](https://github.com/jamesstringer90/appsandbox/pull/199)
  is unmerged. The disk layer workflow stays.
- A screenshot through the API still answers HTTP 409 while the
  display is closed, as it did on 0.1.14.
- Thirty consecutive `dr-forge exec` calls all succeeded, each
  taking about 1.3 s, with one periodic outlier near 3.4 s and
  no cumulative slowdown. 0.1.17 *added* interactive SSH
  terminals to the API rather than fixing a session limit, and
  Draugr calls none of the API's SSH session routes.

#### Swarm Manager cannot reach Draugr

Swarm Manager is the headline feature of 0.1.19. Its release
notes say it "requires the App Sandbox desktop app, including
when you control it through the API or MCP" and that it "is
unavailable when you launch App Sandbox with `--headless`".
Draugr always starts the daemon with `--headless`.

#### The host display stack hung during this session

The measurements above are what the forge did. They are not a
statement that the session was safe. While that session ran, the
host's display stopped responding and the machine had to be
power-cycled. This is the same failure that a guest display
driver update produced on 0.1.14, so a host on 0.1.19 does not
cure it.

Windows recorded nothing. There is no TDR, no event from
`Display` or `nvlddmkm`, no event 4101, and no file under
`C:\Windows\LiveKernelReports`. The stack hangs rather than
resetting, so an empty event log is not evidence that it did not
happen.

The guest ran at `gpuMode=1` throughout. The session included the
provision `shot` phase and one screenshot request through the
API, which are the display-adjacent paths. Which call did it is
not established, and the daemon's own record does not help: a
daemon started with `--headless` writes to
`C:\ProgramData\AppSandbox\headless.log` and adds nothing to
`C:\AppSandbox\appsandbox.log`, so the large log is not the one
to read after an incident.

Treat a GPU-PV guest as able to take the host's display down at
any time. Do not leave unsaved work on the host while the forge
runs.

#### `dr-layer provision --iso`, measured on 0.1.19

The ISO change is harmless. A full run built a new layer at
`gpuMode=0` and Windows installed from the ISO, reaching
`online` in **7 minutes**. The 0.1.14 change that stopped
attaching installer ISOs to the runtime VM document does not
break phase 0.

Two things worth knowing from that run.

`dr-layer provision --help` says the install takes 20 to 60
minutes. It took 7, because AppSandbox builds from a prepared
image carrying its own `autounattend.xml` rather than running
Windows setup interactively.

The ISO claim cannot be checked from the API. A VM object
carries no image field at all, and `vms.cfg` still records
`ImagePath=<iso>` for every VM, including ones with
`InstallComplete=1`, beside a `LastIsoPath` under `[Settings]`.
The install completing is the evidence.

The run also found two Draugr bugs that only an `--iso` run
reaches, both now fixed. The staging directory in the guest was
created before the phase that installs the Draugr admin key, so
a guest that trusted only the AppSandbox deploy key stopped
there, immediately above the fallback written for that case.
And `vault-access.ps1` and `screen-access.ps1` passed a quoted
Windows path to a remote `mkdir`: the quotes cost the
backslashes between WSL, `powershell.exe` and `ssh.exe`, so the
directory was never made, and a trailing `2>nul & exit 0`
reported success for it. The copies that followed failed, and
the vault phase still printed `installed`, which then broke the
VS Code phase because it reads its installer from that share.
The vault phase now asks the guest whether the files arrived.

Still untested: a run at `gpuMode=1`. This one used `gpuMode=0`
deliberately, because a GPU-PV guest can take the host's
display down and the ISO behaviour does not involve the GPU.

### Getting it: the release zip

Install from the release zip. It includes the display driver
`AppSandboxVDD`, the audio driver `AppSandboxVAD`, and
`AppSandboxSHM`, a transport for Windows guests on a Mac host.
The Microsoft attestation process requires an EV certificate on
a hardware token and a Partner Center Hardware account. A regular
local build produces test-signed drivers that retail Windows
does not load. The zip also includes the SDK at `headless-api\asb.py`.

If you need to patch AppSandbox, rebuild the user-mode parts and
reuse the signed release drivers. The upstream author says
*"For regular app changes, reuse the released drivers; don't rebuild
them or install the WDK"*. `AppSandbox.exe` and
`appsandbox_core.dll` have publisher signatures. Windows does
not enforce those for user-mode code. See `tools/sign/SIGNING.md`
and the project files. The snapshot change described below is
a user-mode change.

Keep a source clone for reference. Read `src/` if an API call
behaves differently from the documentation. Use the clone to
record the version you tested. `dr-forge` uses the installed
AppSandbox.

There is no installer, so an upgrade is unpacking the zip over
the installation directory. Older tags keep their assets, and
`https://api.github.com/repos/<owner>/<repo>/releases/tags/<tag>`
lists them. Keep the zip of the version you run, because
unpacking a release overwrites and adds but never deletes: going
back to an earlier zip leaves the newer version's extra files in
place. They are inert, and an exact rollback deletes them too.

---
## Network: no adapter, and egress through a gateway

Keep the guest's network mode at `networkMode=0`. For internet
access, use an SSH reverse tunnel into a gateway mound. The gateway's
sbx kit sets the destinations that the guest can reach. Run
`dr-policy --denied` to see blocked destinations.

In an end-to-end test, the Epic Games Launcher, Fab, a 131 MB
project download, the Visual Studio updater, and Windows Update
used the gateway at full line speed. The guest administrator
found no direct internet route. The gateway template contains
the test allowlist in `kits/unreal`.

Updates and downloads can use the gateway. An initial engine
install of about 100 GB still needs a test over the gateway.
The prior setup tested that installation with NAT. After setup,
a Forge with no gateway can run builds that need no internet access.

### Two mounds, two policies

The agent runs in the game project's mound. The gateway runs in
a separate mound without an agent. Its policy controls guest traffic.

- Each mound gets the network access it needs. In a test, the
  gateway's `kits/unreal` allowed `docs.unrealengine.com`.
  The project mound blocked it.
- The gateway needs to run while the VM uses it. You can stop,
  recreate, or remove the project mound without interrupting
  the gateway.
- If several projects use one Forge, they can use the same
  gateway. See [open question 1](#open-questions).

The gateway needs a separate mound and 2 GiB of RAM.
[`dr-up` in the project](#commands) starts it.

The project mound starts with sbx defaults and its own kits.
The default policy blocked Epic documentation and forums,
Microsoft Learn, and Stack Overflow in a test. Give the
project mound the reference kits that its agent needs.

- The design includes the Unreal reference kit by default for Forge
  projects. It covers `dev.epicgames.com`,
  `docs.unrealengine.com`, `forums.unrealengine.com`,
  and `learn.microsoft.com`. It also covers
  `docs.microsoft.com`, which redirects to Microsoft Learn.
  These sites document Unreal, Visual Studio, MSVC errors,
  and Windows APIs.
- The general coding guides kit can include Stack Overflow and
  applies to other projects too.

The agent reads these references from its mound. This keeps
the requests inside the mound that has the credential scan.

> In tests, two names that shared an IP address could both
> connect even though `sbx policy check` reported one as
> denied. The result applied to both the gateway and the
> project mound.

---

## The channel: how the mound reaches the forge

AppSandbox connects SSH through Hyper-V sockets. If you set
`sshEnabled` and `sshDeployKey` at creation, the daemon
makes an Ed25519 key pair. The guest agent installs its public
key. `ssh_info(name)` reports the relay port on Windows
loopback. This connection works with `networkMode=0` and
requires no guest IP address.

The project mound connects to Windows loopback through its proxy.
In the test, this needed no `netsh`, WSL address, or administrator
permissions on the host.

- Set [`DRAUGR_WIN_REACH`](CONFIG.md#draugr_win_reach)
  to `18022` in the project's `.draugr.conf`. `dr-up`
  applies the `localhost:18022` rule at each start.
  Use `dr-reach win 18022` to add it to a running mound.
  The equivalent manual rule is
  `sbx policy allow network --sandbox <agent-mound> localhost:18022`.
- From inside the mound, connect through its proxy with
  @@ssh -o ProxyCommand='socat - PROXY:gateway.docker.internal:%h:%p,proxyport=3128' -p <SshPort> <user>@host.docker.internal`.

The test reached SSH authentication. The rule lets
`host.docker.internal` reach a service bound to Windows
`127.0.0.1` through the mound's proxy. A direct TCP
connection cannot use this route.

Use `DRAUGR_WSL_REACH` for a service that listens on a WSL
address such as `0.0.0.0`. Windows loopback needs
`DRAUGR_WIN_REACH`. Earlier versions needed a manual rule
for Windows loopback.

Give the mound access only to the Forge SSH port. Keep the
AppSandbox API on the host. Require public-key authentication
before you add the SSH rule because Windows sshd accepts
passwords by default.

Use the fixed host port `18022` in the rule. The AppSandbox
relay port can change while SSH reports the same ready state.
In one test, `vms.cfg` held 57351 while the guest used 54501.
The API later changed from 57351 to 57589 with `sshState: 2`
throughout. The supervisor reads the current relay on each
reconnect and uses `-L 127.0.0.1:18022:127.0.0.1:22` for
the stable host port. The other fixed ports are 18888 for the
proxy and 18445 for SMB.

Old relay numbers in a host log can be out of date by the time
an agent reads them. `tests/skills.bats` keeps numbers from
the dynamic port range, starting at 49152, out of `share/skills/`.
The mound gets the allowed fixed ports from its kit.

| Hop | Test result |
|---|---|
| WSL → mound | The SSH configuration for `*.sbx` uses `ProxyCommand "sbx.exe ssh proxy %n"`. The host can attach by name without a mound IP. |
| Mound carries a connection | `ssh -W localhost:12345` returned the far end's reply. The mound also had `socat`. |
| Mound → Windows loopback | Ports 18888, 18445, and 19999 refused the request without a `localhost:` rule. A connection with a rule used the mound proxy. |
| Windows loopback 18022 → guest sshd | A test forward returned `SSH-2.0-OpenSSH_for_Windows_10.0` from 127.0.0.1:18022. |
| Guest tools and paths | SSH found `git 2.56.0`, `rsync`, and `bash` under `C:\msys64\usr\bin`. `git -C /c/Users` returned *"not a git repository"*. The path resolved to the Windows directory. |

`dr-forge status` reads the SSH banner on port 18022. It
reports a guest SSH banner, a connection with no response,
or a different response. The supervisor can hold the port
open after its connection to the guest is gone. Reading the
banner uses two seconds for the connect and two for the line.
It sends no data and performs no authentication.

In the test, the guest initially reported
`passwordauthentication yes`. The guest offered only
`publickey` after the configuration and restart took effect.

- Add global directives above the first `Match` block in
  `sshd_config`. The default Windows file ends with
  `Match Group administrators`. Statements below it
  apply only to that group. `sshd -T` reports the global
  setting.
- Restart sshd so the listener reads the new file. Use a
  one-shot scheduled task as SYSTEM. Restarting from the
  SSH session itself can interrupt the restart.
- Poll for a reply that offers only `publickey`. The old
  listener can still offer `publickey,password,keyboard-interactive`
  while the task waits to run. The listener can also refuse
  connections during the restart. A failed connection gives
  no evidence that passwords are off.

The following SSH configuration worked in a live test.

```sshconfig
Host <vm name>
    HostName host.docker.internal
    Port 18022
    User forge
    IdentityFile ~/.ssh/draugr_forge_ed25519
    IdentitiesOnly yes
    ProxyCommand ssh -o BatchMode=yes <mound>.sbx socat - PROXY:gateway.docker.internal:%h:%p,proxyport=3128
```

Set `DRAUGR_WIN_REACH="18022"` in the project mound as
well. Set the alias to the VM name that `dr_sandbox_url`
uses. The command uses `socat` to send CONNECT through the
mound proxy. `ProxyJump` would try a direct TCP connection.

Keep a separate SSH key in WSL for this route. SSH can refuse
a private key in `/mnt/c` because the file looks readable
by other users. A separate key lets you revoke the mound's
access independently of the Windows admin key.

In the test, `git push ssh://<vm>/c/Temp/x.git` sent commit
`a088b64`. Git in the guest read back the same SHA.
Guest paths use the mound path convention.

AppSandbox rewrites `administrators_authorized_keys` at
VM startup and keeps its deploy key. Draugr reinstalls the
admin and tunnel keys through `vm.ps1 -Mode keys`. Both
`-Mode start` and `-Mode tunnel` restore keys before
they depend on them. `dr-layer provision` uses the same
entry point. See the [measurements](#technique-notes-that-cost-hours-to-find).

A supervisor can try to reconnect before the keys return.
Its log then reports `Permission denied`. A later check
in `up` can report that the forward failed. Run the
following from the host to restore the keys on an existing
VM without starting a full provision.

```powershell
powershell -ExecutionPolicy Bypass -File lib\forge\vm.ps1 -Mode keys -Vm forge-0
```

The frozen base can leave these keys unset. They are restored
when each VM starts.

The tunnel key has `restrict,port-forwarding` and one
`permitopen` entry per destination. SSH reads those options
when a session authenticates. An existing session keeps the
old options. In a test, provisioning added `127.0.0.1:22`
while the supervisor was connected. The tunnel refused that
destination for forty minutes.

```text
ssh: channel 7: open failed: administratively prohibited: open failed
```

The port stayed bound throughout. `dr-forge doctor --deep`
reported 9 of 10 working links and pointed to the mound.
The supervisor log, `%LOCALAPPDATA%\Draugr\forge-tunnel.log`,
held the error.

Windows OpenSSH starts a separate `sshd.exe` for each
connection. `Restart-Service sshd` can leave those
processes running. The stale options survived three restarts
in the test.

Ending the supervisor's SSH child makes the supervisor
reconnect and read the new options. It logs `ssh exited`
and reconnects within ten seconds. `forge-vm-setup.ps1`
does this when the options change and the supervisor serves
the VM that the script is provisioning.

### Control plane and data plane, split

The AppSandbox API uses Windows loopback and a random bearer
token from a discovery file. Keep that token on the host.

| Access | Who uses it | Actions |
|---|---|---|
| Control plane, the VM management API | Draugr on the host | Create, start, stop, snapshot, branch, and delete VMs. |
| Data plane, the SSH connection to the guest | The agent in the mound | Build, test, and read results over the guest's SSH port. |

### What crosses

| Command | Action |
|---|---|
| `dr-forge exec '<cmd>'` | Run a command in the guest and stream its output back. |
| `dr-sync`, `dr-send`, `dr-merge`, `dr-status` | Review and transfer commits with the VM as the remote end. |
| `dr-data push` or `dr-data pull` | Transfer data such as logs, cooked artifacts, and screenshots when the data command can address the guest. |

The code and data live in the VM. The transfer design uses the existing
Git and rsync over SSH. Forge commands manage the VM and its connection.

Use `dr-forge push` or `dr-forge pull@@ to move one path over the
SSH relay. Use Git to transfer a repository and its history.

---

## How the agent works the UI

### Most of the loop needs no UI at all

| Task | Where it happens | Needs the desktop? |
|---|---|---|
| Install or update the engine and sign in | Epic Games Launcher | Yes |
| Install some Fab items such as engine plugins | Epic Games Launcher | Yes |
| Create a project | The editor's Project Browser | Yes |
| Add Fab assets to a project | The editor's Fab window, on by default in 5.8 | Yes |
| Change project configuration | `.uproject` (JSON) and `Config/*.ini` | No |
| Delete a project | The project folder | No |
| Edit, build, and run C++ | Source files and `UnrealBuildTool` | No, as measured |
| Debug C++ | Visual Studio debugger or headless `cdb` | Usually. The headless path needs a test. |

You can edit C++ in the mound, send it to the guest, build it,
run it, and read the logs without opening Visual Studio. Engine
setup and sign-in use the Launcher, which has no official
automation. The editor's Project Browser and Fab window also
need the desktop.

### Putting a screen in front of a human

The VNC server shares the guest console session on loopback.
AppSandbox gives the guest no network adapter with
`networkMode=0`. Its SSH relay over Hyper-V sockets lets the
host forward the VNC port to its viewer. In tests, AppSandbox
`open_display` crashed the daemon on a GPU-PV guest. Its GUI
also took the API offline while it was open.

Start the AppSandbox daemon first. Run `dr-forge up --screen`
to bring up the VM and open the desktop. If the Forge is already
running, use `dr-forge screen`. The viewer can open while
the agent still uses the VM and its API.

The screen opens after the other startup steps. The command
returns after the forward answers. `lib/forge/screen.ps1`
runs in the background and closes the temporary forward when
the viewer closes. It logs to
`%LOCALAPPDATA%\Draugr\forge-screen.log`. If the screen
fails to open during `up`, the command warns and keeps
the successful startup result.

The temporary VNC forward uses the admin key. Keeping it
outside the supervisor's permanent set keeps the restricted
key's `permitopen` list smaller. It also keeps the host
VNC port closed after the viewer exits.

The older `forge-screen.ps1` helper also started the daemon
with elevation. A Windows logon task that runs
`AppSandbox.exe --headless` can handle that step.

Automatic sign-in opens the console session. VNC and UI
Automation use that session, so the human can see the same
desktop as the agent. This Windows Home guest has no RDP server.
A test received `RFB 003.008` through the forward and captured
a 1920×1080 desktop from session 1.

### Session 0: why ssh alone cannot do it

Windows runs SSH commands in session 0, the non-interactive
services session. UI Automation, `EnumWindows`, and
`BitBlt` act within one desktop. Session 0 has no user
desktop. See the [Cua Windows SSH guide](https://cua.ai/docs/how-to-guides/driver/windows-ssh)
and [Win32-OpenSSH #998](https://github.com/PowerShell/Win32-OpenSSH/issues/998).

Run desktop helpers in the user's interactive session, for
example through a scheduled task. Use SSH to call the helper.
If you launch a GUI program directly over SSH, Windows can
start it in session 0 outside the user's desktop.

Keep the desktop signed in and unlocked for these operations.
AppSandbox 0.1.8 includes "Keep Windows VM automatic login and
passwords from expiring".

The following test ran from WSL without a desktop viewer or
MCP client.

```text
dr-forge exec draugr-shot   ->  schtasks runs the task in session 1  ->  C:\Draugr\shot.png
dr-forge pull C:\Draugr\shot.png  ->  1920x1080 PNG on the host, legible
```

The new screenshot's timestamp and taskbar clock agreed. The
previous `shot.png` was from October 4. A shell-only agent
can pull the screenshot to inspect a visual result.

Draugr ships `lib/forge/guest/install-shot.ps1`. It writes
`draugr-shot.cmd` and `capture.ps1` for the guest. The
installer came from the gateway checkout, as did
`harden-sshd.ps1`, `install-tunnel-key.ps1`,
`authorize-key.ps1`, and `set-computer-name.ps1`. All
are available in Draugr.

Layer-0 provisioning runs the capture installer by default.
`init` can add the capture tools to a VM built from an
older base. `DRAUGR_CHANGED` lets it report a new install
separately from reuse. The installer compares the two generated
files before writing them and registers the task only if absent.
Repeating `Set-Content` or `Register-ScheduledTask -Force`
unconditionally would report a change on every run.

The interactive task captures everything visible on the guest
desktop. `pull` can carry that image to the host. See the
[Forge access rules](SECURITY.md#the-forge-if-you-turn-it-on).

### Desktop automation, through MCP

Run a Windows Model Context Protocol (MCP) server in the guest's
interactive session. Reach its endpoint through the SSH forward.
[Windows-MCP](https://github.com/CursorTouch/Windows-MCP) and
[windows-mcp-server](https://github.com/deploymenttheory/windows-mcp-server)
provide access to the desktop. The Cua driver reaches the
interactive session from SSH through a scheduled task and
a named pipe.

Claude Code, Codex, Cursor, and OpenCode support
MCP. They can use the same endpoint. Each agent has its own
way to register a server. Draugr keeps agent-specific behavior
in `lib/agents/<agent>.sh`.

### What the tree actually sees *(measured)*

The test read UI Automation elements from session 1 on the
AppSandbox virtual display. It ran with no host viewer attached.

| Application | Framework | Window | Elements to depth 6 |
|---|---|---|---|
| Character Map | Win32 | | Named elements throughout |
| Notepad | XAML | | Named elements after a walk with `TreeWalker` |
| Visual Studio 2022 | WPF | `class='Window' name='Microsoft Visual Studio'` | 50, including `Button 'Create a new project'`, `Button 'Clone a repository'`, `Button 'Continue without code'`, and `Button 'Open a project or solution'` |
| Epic Games Launcher | Slate + CEF | `class='UnrealWindow'` | 0 |
| Unreal Editor 5.8 | Slate | `class='UnrealWindow' name='Unreal Engine 5.8'` | 0 |

UI Automation found named controls in the Win32, XAML, and WPF
windows. It found only the outer window in the Slate cases.
The tested Epic Launcher also opened no Chrome DevTools
endpoint with `--remote-debugging-port=9222`. Neither
9222 nor 9223 had an Epic listener.

### The ladder of doors

Use the first method that can perform the task without inspecting
screenshots at every step.

| Rung | Method | Result in this project |
|---|---|---|
| 1 | Unattended flags, CLI, configuration files | Covers the C++ loop, using `.uproject` and `Config/*.ini` |
| 2 | In-app scripting such as Unreal Python, Remote Control, and the [5.8 MCP plugin](#an-optimisation-not-the-target-unreals-own-mcp-plugin) | Works within the editor when enabled |
| 3 | Chrome DevTools Protocol (CDP) for an embedded browser | The Launcher did not open an endpoint |
| 4 | UI Automation, which finds elements by name | Win32, XAML, and WPF exposed controls. The Slate windows did not |
| 5 | Screenshots and a vision model | Requires model calls. The project did not test this path |

Use UI Automation for tested installers, dialogs, and Visual
Studio. Use in-app controls for the editor. The human uses the
Launcher for sign-in and the engine install, consistent with the
[credential rules](#security).

### Discovery is expensive; repetition should not be

Use the UI tree, screenshots, or a person to find the steps
through a new window. When the steps work, record them in
AutoHotkey or with direct UI Automation calls. Replaying a known
sequence can take milliseconds without a model call. The
sequence is specific to the application and version.

For a Slate window without UI Automation elements, recorded clicks
need screen coordinates. A window resize, DPI change, or version
change can move the controls. Set the expected window size and
check the result after running the sequence. If it stops working,
find the steps again.

### Technique notes that cost hours to find

- `StrictHostKeyChecking=accept-new` accepts an unknown host and
  rejects a changed key. The pinned `127.0.0.1:18022` address
  can serve a different VM with a different key. Using only the
  address as the key in `known_hosts` makes that look like the
  first guest changed its identity.

  | Connection | Test result |
  |---|---|
  | `127.0.0.1:18022` through `Test-Forward` | `rc=255`, `REMOTE HOST IDENTIFICATION HAS CHANGED!` |
  | `127.0.0.1:<relay>`, same guest and key | rc=0 |
  | `127.0.0.1:18022` with `-o HostKeyAlias=draugr-forge-0` | rc=0 |

  The supervisor log showed that it connected at `10:03:53`.
  The forward stayed open until the VM stopped. The check still
  waited 300 s and reported *"the forward never carried"*.
  Use `HostKeyAlias` with the name `draugr-<vm>` for both
  the stable port and the dynamic relay. This lets SSH report
  a real change to that VM's key.

- AppSandbox can rewrite `administrators_authorized_keys`
  at startup and keep only its deploy key. The test recorded
  these contents.

  | When | Bytes | Keys | File time or result |
  |---|---|---|---|
  | After the morning boot | 93 | `appsandbox` | Boot +8 s |
  | After restoring two keys | 292 | `appsandbox, draugr_admin_ed25519, draugr-tunnel` | SSH accepted the admin key |
  | After one stop and start | 93 | `appsandbox` | Boot +7 s |

  This made both admin access and the forwards on `18765`
  and `18000` fail after startup. Installing the keys in a
  frozen layer could not prevent AppSandbox from rewriting them.
  `vm.ps1 -Mode keys` tries the admin key first and then the
  deploy key. It uses `guest/authorize-key.ps1` and
  `guest/install-tunnel-key.ps1` to restore the keys.

  VMs from `dr-layer new` can have no deploy key because
  `New-VmBlock` leaves out `SshDeployKey` and
  `SshPubKey`. An earlier check waited 300 s for that key
  before trying an admin key that already worked.
  `-Mode start` and `provision.ps1` both use the shared
  key setup.

- Keep the last SSH reply in `Wait-GuestCommand`. An earlier
  check ran `cmd /c echo DRAUGR_OK` and kept only whether
  the token appeared. Sixty replies of
  `Permission denied (publickey,password,keyboard-interactive)`
  became *"the VM did not answer a command within 300 s (state: online)"*.
  `fsutil dirty query C:` showed that the guest disk was clean.
  The report now distinguishes a rejected key, a refused
  connection, and missing output.

- Windows PowerShell 5.1 can turn redirected native stderr into
  `NativeCommandError`. With `Stop`, that can end the
  script. In a guest with no screenshot task yet, a task query
  printed *"ERROR: The system cannot find the file specified."*.

  | Command | Result with the task absent |
  |---|---|
  | `schtasks /query /tn draugr-shot /fo list 2>$null` | Threw `NativeCommandError` |
  | `Get-ScheduledTask -TaskName draugr-shot -ErrorAction SilentlyContinue` | Returned `$null` without an error |

  The test reproduced the exception with redirection. The same
  native stderr without redirection did not stop the script.
  The `Invoke-Native` helper in `provision.ps1` temporarily
  sets `Continue` and restores the preference when the block
  finishes. `mount-vault.ps1`, `install-netfx3.ps1`, and
  `install-vscode.ps1` also save and restore the preference
  around native calls. `tests/lint-native-stderr.sh` checks
  this pattern. Use a cmdlet for a query when it gives the
  required result directly.

- Pin the CPython series for the automation tools. An unpinned
  `uv python install` selected 3.15.2. Then
  `uv tool install windows-mcp` resolved `pyyaml==6.0.3`
  and found no Windows `cp315` wheel. The source build
  failed with *"Microsoft Visual C++ 14.0 or greater is required"*.
  PyPI had `cp313` and `cp314` wheels at that time.
  The guest base has no compiler. The installer uses a
  `CPython 3.14` pin and the tested version was `Python 3.14.8`.

- Read `EnableLinkedConnections` before rebooting the guest.
  `vault-access.ps1` reboots it to release port 445 from
  `srv2` and `srvnet`. The former check ran during shutdown
  and printed *"EnableLinkedConnections is not set in this guest ('')"*.
  The setting was `1` before the reboot. Both the original
  command and `-EncodedCommand` read `1` from a running
  guest. A missing reply means the check could not read the value.

- Test how a remote path crosses each shell. In one run from WSL,
  `-File "C:\Windows\Temp\x.ps1"` reached the guest as
  `C:WindowsTempx.ps1`. The same forms behaved differently
  when launched in Windows PowerShell.

  | Form | From Windows PowerShell | From WSL Bash through `powershell.exe` |
  |---|---|---|
  | `-File "$remote"` | Kept the path | Received `C:WindowsTempx.ps1` |
  | `-File \"$remote\"` | Kept the path | Kept the path |
  | `-File $remote` | Kept the path | Kept the path |

  The lack of spaces in the path does not protect its backslashes.

- `powershell -File <missing>` returned 0 and wrote
  *"The argument '…' to the -File parameter does not exist"*.
  The path problem above made fourteen phases look successful.
  A script that ran and exited 4 still returned 4. The shared
  `Get-GuestRunCommand` in `lib/forge/guestexec.ps1` checks
  the file with `if exist` and returns 127 if it is missing.
  Use it from `provision.ps1`, `vm.ps1`, and `init.ps1`.
  `Invoke-GuestScript` stops on 127 instead of returning a
  phase result for a script that never ran.

- Stage each run's guest files in its own directory. A failed
  copy to the old fixed path could leave a script or public
  key from an earlier run at the destination. An existence
  check alone could accept that file.
  `New-GuestRunDir` creates `C:\Windows\Temp\draugr-<id>\`.
  Each caller checks its `scp` status and removes its staging
  directory after use.

  Use backslashes for `cmd.exe`, `-File`, and
  `-PubKeyFile`. Use forward slashes for the `scp`
  destination. During provisioning, cleanup empties
  `C:\Windows\Temp`, so the script recreates its run
  directory before copying the manifest script.

- Use the Windows curl by its full path when parsing a status
  code. The MSYS2 bin directory precedes System32 on PATH.
  Calling `curl.exe` by name can select a Cygwin build.

  | `curl.exe` | Result of `-w '%{http_code}'` in the test |
  |---|---|
  | `C:\Windows\System32\curl.exe` (Windows 8.18.0) | `500` |
  | `C:\msys64\usr\bin\curl.exe` (Cygwin 8.22.0) | `%http_code` |

  The old preflight compared `%http_code` to `000` and
  reported network access with a closed proxy port. The same
  gateway hook in WSL reported a real `403`. Validate the
  output format before treating it as a status. `preflight.ps1`
  returns 3 for a broken check and 1 when the guest cannot connect.

- Windows OpenSSH can add a trailing quote to
  `cmd /c echo %VAR%`. In the test, the renamed guest
  returned `TEST"`. Use `cmd /c hostname` or
  `powershell -Command` to read the value. The
  `cmd /c echo DRAUGR_*` checks search for a marker within a
  reply and do not use the whole text as a setting.

- PowerShell can turn a one-element array into the element
  itself when a function returns it. The caller can then get
  an empty `.Count`. Wrap the call in `@(Real ...)` when
  you need an array, such as a snapshot list.

- For an unfamiliar window, walk UI Automation elements with
  `TreeWalker::ControlViewWalker` and set a depth limit. A
  `FindAll(TreeScope::Descendants)` call threw `E_UNEXPECTED`
  on XAML Notepad. The depth limit also keeps the Visual Studio
  walk from taking a minute.

- Use `CharSet = CharSet.Unicode` for P/Invoke strings
  passed to `GetWindowTextW` and `GetClassNameW`. Default
  ANSI marshaling returned one character per title in the test.

- From SSH in session 0, use a temporary interactive scheduled
  task to reach session 1. The test used `schtasks /create /it`,
  `/run`, waited, and then used `/delete`.
  `windows-mcp install` registers an interactive task itself.

- `powershell -Command -` processes standard input as typed
  lines. It can drop part of a multi-line `foreach (...) {`
  block and return 0 without output. Use `-EncodedCommand`
  with UTF-16LE base64 or run a copied script with `-File`.

- Check a WSL listener from Windows when Windows will connect.
  Hyper-V can reserve ports in the dynamic range.
  `netsh int ipv4 show excludedportrange protocol=tcp` listed
  about 1,260 excluded ports in blocks of a hundred starting
  at 49684. WSL could bind and use those ports locally, but its
  Windows relay could not publish them. From Windows, a failed
  connect took about 2.1 s. A published port answered within
  40 ms of the WSL side. `netstat -ano` showed no Windows
  socket for the excluded port.

  In `tests/forge-api.bats`, three of ten tests failed in
  about half of the full runs even though the same file passed
  alone. The local mock answered WSL but not `powershell.exe`.
  `snap.ps1` returned 10 for the failed connection. Select a
  different test port when the Windows probe cannot reach it.

- A second SSH process can bind the same Windows local forward
  with `SO_REUSEADDR`. Two supervisors shared a port in a
  test. The supervisor uses the named mutex
  `Global\Draugr.forge.tunnel` to limit it to one owner.
  A default access list can name the logon SID, which differs
  between session 0 and an interactive session for the same
  user. The older code treated access denied as an unavailable
  check and allowed a second supervisor.

  Use an explicit access list for the current user. Handle
  `UnauthorizedAccessException` separately from failure to
  create the mutex. A process must hold a handle for the mutex
  to exist. The probe reports an inaccessible owner as
  `tunnel_mutex=other-session`.

- Check that the old server has released its log files and port
  before starting another. `windows-mcp uninstall` once
  printed *"Stopped the running server"* while the process
  still answered. The next `start-server.cmd` failed to open
  its `>>` redirects and exited 1. Use the process path to
  identify the server to stop.

### Which server, then

For the UI Automation tasks, use a server in session 1 that
can list controls, send input to a named window, and take a
screenshot on request. For Slate windows with no tree, a
script can use coordinates. The editor's own MCP plugin
can do some work directly inside the editor.

### An optimisation, not the target: Unreal's own MCP plugin

Unreal Engine 5.8 includes an experimental Unreal MCP plugin.
It runs in the editor process at `http://127.0.0.1:8000/mcp`.
It can work with actors, lighting, materials, Slate widgets, and
automation tests. See [Epic's Unreal MCP documentation](https://dev.epicgames.com/documentation/unreal-engine/unreal-mcp-in-unreal-editor).
Enable it in the editor for tasks it supports. It starts off
and cannot control the Launcher.

The endpoint has no authentication. Epic calls it
"not safe to expose beyond the local machine". Keep access
on the authenticated SSH channel. `lib/forge/tunnel.ps1`
forwards host `18000` to guest `8000`. The desktop
MCP server uses guest port 8765. An SSH `-L` forward
connects to the target when a client uses it.

### Considered: Claude Desktop's computer use

The design considered computer use in Claude Desktop.
[Anthropic's help article](https://support.claude.com/en/articles/14128542-let-claude-use-your-computer-in-cowork)
described a beta for Claude Pro and Max. The feature runs on
the computer that hosts the app. It has no documented API or
MCP interface for the agent in the mound to call. It also
asks for permission for each new application.

Using it in the guest would require another signed-in agent.
The [design keeps the agent in the mound](#considered-and-rejected).
A Windows MCP server can return screenshots to that agent.

---

## Backup and rollback

AppSandbox provides these snapshot calls.

| Call | Effect |
|---|---|
| `snap_take(name, snapname)` | Take a snapshot of a stopped VM. |
| `start(name, snap_index=N, branch_name="x")` | Start the VM from a new writable disk based on the snapshot. This disk is a branch. |
| `start(name, snap_index=-2, branch_name="x")` | Start the VM from a branch of the base disk. |
| `snap_delete` / `snap_delete_branch` | Delete a snapshot or one of its branches. |

AppSandbox protects the base disk from snapshot deletion.

### It has a bug that decides the design

Only the first snapshot captures the current state of the VM.
In AppSandbox 0.1.8, `snapshot_take` makes each snapshot a child
of the disk from the first snapshot. It then switches the VM
to a branch of the new snapshot. The call in
`src/backend_win/snapshot.c` shows which disk it uses.

```c
hr = vhdx_create_differencing(vhdx_path, tree->base_vhdx);
```

A second snapshot saves the old state. Work since the first
snapshot stays on the previous branch. Select that branch to
get the work back.

A later snapshot needs the current disk as its parent. Once a
disk has a child, it must stay read-only. AppSandbox still lists
that disk as a bootable branch. Booting it can corrupt the
snapshots that depend on it. The proposed fix freezes the
current branch as the new snapshot and makes a new branch for
the VM. See [issue #152](https://github.com/jamesstringer90/appsandbox/issues/152)
and [pull request #199](https://github.com/jamesstringer90/appsandbox/pull/199).

Draugr uses the first snapshot as its only baseline.

- `dr-forge base` takes the baseline once. It refuses to take a second snapshot.
- `dr-forge rollback` discards the working branch and starts a new branch from the baseline.
- Updating the baseline depends on the AppSandbox fix.

If the first snapshot fails with the GPU attached, a possible
fallback is to stop the VM and copy its disk file. A copy takes
minutes and runs outside AppSandbox. This fallback has no test
result.

> Save the work from the VM in a separate location before you
> take a snapshot. This bug left work on a previous branch in a
> live test.

### Two properties of rollback, whatever the implementation

- Rollback restores the whole machine, including the derived data
  cache (DDC). It discards cache entries that the working branch
  added. A warm cache helps only if its entries stay valid after
  rollback. The first local test took a cold baseline. There is
  no measurement of the difference.
- AppSandbox requires a stopped VM for snapshot operations.
  `base` and `rollback` both report the stop before it happens.

### The call sequence was read, not guessed *(built)*

The single-baseline design works while the AppSandbox fix is
pending. The calls below come from `asb.py` and
`examples\full_lifecycle.py` under `C:\AppSandbox\headless-api\`.
An earlier call based on a nearby endpoint returned 405 during
`dr-forge rm`.

| Request | Effect or response |
|---|---|
| `GET /vms/<n>/snapshots` | `{snapshots:[{index,name,branchCount,branches}], baseBranches, current:{snapIndex,branchIndex}}` |
| `POST /vms/<n>/snapshots` `{"name":…}` | Take a snapshot. If the VM runs, AppSandbox returns `409`. |
| `POST /vms/<n>/start` `{"snapIndex":i,"branchName":n}` | Create the branch by starting the VM. |
| `DELETE /vms/<n>/snapshots/<i>/branches/<b>` | Delete a branch of a stopped VM. |

Rollback stops the VM, deletes the working branch, and starts
the VM on a new branch. Starting the VM creates the branch.
`full_lifecycle.py` demonstrates that AppSandbox can delete
the current branch after a shutdown. If the next start fails,
the baseline stays intact. A later run can create the new branch.

`base` requires a graceful stop because its snapshot must keep
the current work. A forced stop leaves a disk image that
reflects an abrupt loss of power. `rollback` can force a stop
because it discards that branch.

AppSandbox refuses `snap_delete(name, -2)`. Deleting the base
disk deletes the VM, which requires the safeguards in
`dr-forge rm`. A test checks that each `DELETE` in
`lib/forge/snap.ps1` uses a `/branches/` path.

The live test used an empty VM named `test`. It wrote a marker
file after taking the baseline. `Test-Path` returned `False`
after rollback, which showed that a command ran and the file
was gone. A failed `exec` alone cannot show whether the file
exists.

| Step | Result |
|---|---|
| Graceful shutdown | Stopped within the grace period. |
| Second `base` | Returned 1 before stopping anything. |
| Delete `Default Branch` | AppSandbox deleted it as a normal branch. |
| Start a new branch | `work-20261021-2139` started from snapshot 0. |
| Check the marker | `Test-Path` returned `False`. |

AppSandbox reused index 0 from the deleted branch. Use
`current` to identify the active branch. The snapshot also
moved the VM to a working branch. That is the state that
`rollback` expects after `base`.

The live test found two errors in the output. The rename
report gave the wrong result, and the snapshot report gave the
wrong count. See the [technique notes](#technique-notes-that-cost-hours-to-find).

---

## Security

A Forge gives the agent a shell in a Windows VM with a GPU.
The [safety guide](SECURITY.md#the-forge-if-you-turn-it-on)
explains how this changes the mound's access.

- The guest has no network adapter, default route, or DNS. In a
  live test, even a guest administrator could reach the network
  only through the gateway's `sbx` policy. Leave the VM's
  `networkMode` at `0`.
- The mound uses an SSH key to reach one port. The AppSandbox
  bearer token stays on the host. Turn off password logins
  before you give the mound its `localhost:<SshPort>` rule.
- The guest has its own checkout and no credential scan.
  Commands run as a Windows user who usually has administrator
  access in the guest.
- The agent can use a signed-in Epic Games Launcher and read its
  session token. The gateway rules for `**.fab.com` and
  `**.epicgames.com` also allow purchases. Use an Epic account
  without a saved payment method. A separate account has its
  own Fab library.
- GPU partitioning (GPU-PV) lets guest code reach the host GPU
  driver. This driver runs in the host kernel and drives the
  display.
- Rollback can restore the single baseline. Save work that you
  need before you roll back.

The safety guide also covers desktop access and
`DRAUGR_FORGE_NOSCAN=*`. That setting declares that the guest
runs with real-time protection off. The guide's refusals
table lists the checks that can stop Forge commands.

---

### The two passwords, and why they are not one

Provisioning asks for the Windows and VNC passwords at the
start and offers generated defaults. It saves both on the
host beside the SSH keys, outside the repository.

| Password | How the guest gets it | Host file |
|---|---|---|
| Windows account | The unattended setup creates the account from `adminUser` and `adminPass` in `create()`. | `~/.ssh/draugr_forge.pass` |
| VNC | The MSI gets eight generated characters. The installer deletes the guest copy afterward. | `~/.ssh/draugr_vnc.pass` |

The agent signs in with an SSH key. `ssh_info()` gives it the
guest user name. In a live test, the session could write to
System32, read HKLM, and control services without a prompt.

Draugr uses the Windows password once, as `adminPass` at VM
creation. Keep it for a locked desktop or a failure of
automatic sign-in. AppSandbox stores it as a cleartext
`String` at `Winlogon\DefaultPassword`. The agent can read
that value with its guest permissions.

TightVNC uses eight bytes of a password and cuts longer
values. It stores the eight bytes in
`HKLM\SOFTWARE\TightVNC\Server` as a `Byte[]` encrypted
with a public, fixed DES key. Administrators and SYSTEM can
recover the password. Keep the two generated passwords.
Using the same value either limits the Windows password or
makes the VNC password match its first eight characters.

## Config surface

Draugr reads these settings to set up access to Forge.

```bash
DRAUGR_FORGE=                        # BUILT. VM name. EMPTY = no forge, invisible
DRAUGR_FORGE_NOSCAN=                 # BUILT. the Defender state you declare for the guest,
                                     # separated by SEMICOLONS. init CHECKS it, and never
                                     # changes Defender. Empty declares nothing
DRAUGR_FORGE_DIR=                    # planned. where the clone lives in the guest. D:\work\MyGame
                                     # keeps it on the VM's own disk, out of the agent's reach
                                     # on the host; S:\... puts it in your tree. See above.
DRAUGR_FORGE_START=auto              # planned. auto|manual|off — dr-up starts gateway+VM?
DRAUGR_FORGE_STOP=auto               # planned. auto|manual|off — stop when the last user leaves
DRAUGR_FORGE_LINGER=10m              # planned. grace after the last user, before stopping
DRAUGR_FORGE_SNAPSHOT=               # planned. the baseline rollback returns to. Empty = base disk
```

Draugr currently reads `DRAUGR_FORGE` and `DRAUGR_FORGE_NOSCAN`.
The other keys in the example are planned. When a key is
implemented, add it to `docs/CONFIG.md` and
`share/config.example`. `tests/docs.bats` checks both.

`DRAUGR_REQUIRES` names the required repositories. The gateway
is the one whose mound publishes `127.0.0.1:18888`. Draugr can
read the declaration while the mound is stopped. This replaces
the earlier proposed `DRAUGR_FORGE_GATEWAY` key.

`ssh_info()` supplies the user and port. AppSandbox sets
`gpuMode`, `networkMode`, `ramMb`, and `hddGb`.
`dr-forge status` reports them. A planned command for
maintenance over NAT would make network access an explicit
operator action.

The usual file locations still apply. AppSandbox owns its
storage, just as `sbx` owns mound storage.

---

## Commands

Use `dr-forge` to manage a Windows VM from the project directory.

| Command | What it does |
|---|---|
| `dr-forge` | Report the VM state, SSH access, `gpuMode`, `networkMode`, working branch, and gateway. |
| `dr-forge init` | Prepare a registered VM for use. You can run it again. |
| `dr-forge up` | Start the gateway, VM, and tunnel in order. Then test the connection from the guest. |
| `dr-forge up --screen` | Start Forge and open its desktop viewer without holding the terminal. |
| `dr-forge screen` | Open the desktop viewer for a running Forge. |
| `dr-forge down` | Request `shutdown`. If it times out, use `stop`. |
| `dr-forge rm` | Delete the VM. Refuse when its disk is in a folder that must be kept. |
| `dr-forge exec <cmd>` | Run a command in the guest and stream its output. |
| `dr-forge key add` | Authorize the current project's mound and configure its SSH alias. |
| `dr-forge key list` | List the guest's authorized SSH keys by comment. |
| `dr-forge key rm <name>` | Revoke a managed mound SSH key. |
| Git and data commands | Use the usual commands to transfer files between WSL and the clone in the VM. |
| `dr-forge base` | Stop the VM and take its one baseline snapshot. |
| `dr-forge rollback` | Ask for confirmation. Stop the VM, discard its working branch, and start it on a new branch from the baseline. |
| `dr-forge doctor` | Test each connection and report how to fix each failure. |
| `dr-forge gateway <dir>` | Write the gateway project into `<dir>`. Leave it stopped. |

Run `dr-up` in the game project to start missing dependencies.
Draugr starts the gateway, VM, and tunnel before it starts the
agent's mound. See [run-state dependencies](#run-state-dependencies-planned-separately).

Start the AppSandbox daemon with `AppSandbox.exe --headless`
and approve its elevation prompt. You can schedule that at
Windows logon. Once the daemon runs, Draugr handles the mound,
VM, and tunnel. The tunnel supervisor is
`lib/forge/tunnel.ps1`, beside the `vm.ps1` that starts it.
Earlier versions depended on a separate gateway checkout for
the supervisor and gave the wrong recovery instruction when
the daemon was down.

Both the old gateway copy and the shipped supervisor use
`Global\Draugr.forge.tunnel` and
`%LOCALAPPDATA%\Draugr\forge-tunnel.{log,claim}`.
`probe.ps1` and `vm.ps1` use the claim to find the owner.
Keeping the same names lets them see a supervisor from
either copy. A live test detected the claim of an older
logon-task supervisor that held the mutex for another VM.

`Get-ForwardOwner` checks the claim even when nothing
listens on port 18022. A supervisor between reconnects can
hold a claim with no open port for up to ten seconds.
Earlier code skipped the claim in that situation. It started
a second supervisor, which read the claim and exited.
The first could recover after `up` reported *"the forward
never carried"*.

`Write-Claim` runs after the supervisor decides to stay.
A supervisor that exits leaves the first claim intact.
`Read-Claim` checks that the process is still a PowerShell
process before it trusts the PID.

| Forward | Live claim | Result |
|---|---|---|
| Carries traffic | Any | Return without changes. |
| Listens but cannot pass traffic | This VM | End the SSH child so the supervisor can reconnect. The guest or its `permitopen` rule can have changed. |
| No listener | This VM | Wait for that supervisor to reconnect. |
| No listener | Another VM | Refuse and report the other supervisor's PID. |
| No listener | None | Start a supervisor. |

During a reconnect there is no SSH child to end. Draugr waits
and reports the PID if the wait fails. A logon task or a
manual command can own the supervisor. Stopping a session-0
supervisor can require elevation. `dr-forge doctor` reports
`sup_pid` and `sup_vm` from the claim, even with no listener.

The supervisor asks the AppSandbox `sshInfo` API for the
relay port and waits if the daemon is down. In one test,
`vms.cfg` listed port `57351` when the guest used `54501`.

`dr-dep up` starts each repository named in
`DRAUGR_REQUIRES`. The gateway declares
`127.0.0.1:18888` in `DRAUGR_WIN_PUBLISH`.
Draugr checks trust, records a claim before startup, and uses
a clean environment for each dependency. It also checks for
cycles and keeps `sbx` from stopping an idle dependency after
30 seconds. `up` claims `vm:<name>`. If another project
holds a valid claim, `down` requires a second request before
it stops the VM.

### The pinned port has a price: a far end is not identified by the VM being up

A fixed port lets the mound use one rule for all Forge VMs.
Two aliases from a live `ssh -G` test resolved to the same
destination.

```text
test          hostname host.docker.internal  port 18022
ue-427-test   hostname host.docker.internal  port 18022
```

SSH uses the `Host` name to look up that destination. The
supervisor decides which VM receives the connection.

A test for the stopped VM `ue-427-test` used to report
`ok 10 WSL reaches the VM — a command ran over the alias`
because the command ran in `test`. Link 10 now stops before
it tests a stopped VM or a forward that serves another VM.

`dr-sync`, `dr-send`, `dr-merge`, and `dr-data` also use the
alias. `dr_forge_far_end_running` checks that the requested
VM runs and that the supervisor names it. If Draugr cannot
read the supervisor's VM, it refuses the transfer. Link 7 of
`doctor` can accept unknown because it only reports status.

#### Where the pinned ports are defined

Forge uses the same five Windows ports on every host. Environment
variables cannot override them.

| Port | Who opens it | Purpose |
| --- | --- | --- |
| 18022 | Tunnel supervisor (`-L`) | Guest SSH server for `dr-sync`, `dr-send`, `dr-merge` and `dr-data` |
| 18765 | Tunnel supervisor (`-L`) | UIA MCP server in the guest |
| 18000 | Tunnel supervisor (`-L`) | Unreal Editor MCP plugin in the guest |
| 18888 | Gateway mound | Destination of the guest proxy tunnel (`-R`), the only route out of the VM |
| 18445 | Gateway mound with a vault | Read-only vault |

`lib/forge/ports.conf` defines the ports. Bash reads this file through
`lib/common.sh` and sets `_DR_FORGE_SSH_PORT` and four other variables.
PowerShell uses `lib/forge/ports.ps1` to set `$DrForgeSshPort` and the
other four variables. If a definition is missing or invalid, the command
stops. A fallback value can differ from the definition.

The two SSH templates use `@SSH_PORT@`. The gateway templates also use
`@PROXY_PORT@` and `@VAULT_PORT@`. Draugr refuses to install a file with
an unresolved placeholder. An incomplete SSH configuration can direct
Forge aliases to port 22. `tests/forge.bats` rejects copies of the five
port numbers elsewhere in `bin/` and `lib/`. The guides keep the numbers
for reference.

Before you change a port, save your work in the gateway mound.
The published ports and the Forge `known_hosts` file keep copies of port
numbers. `dr_load_config` does not update them. After a change, recreate
the gateway mound. Remove the old `[host.docker.internal]:<old>` entry
from the Forge `known_hosts` file.

### Naming the phases you want: `provision --only` *(designed)*

`cleanup` empties temporary directories. `manifest` records
what the disk contains. A layer above layer-0 can run both
without reinstalling Windows or the toolchain from its parent.

Use `--only <phase>[,<phase>...]` to select the phases.
For example, run
`dr-layer provision layer-2-ue412 --only cleanup,manifest`.
Draugr calculates the skip flags from `_DR_LAYER_PHASES`.
If a later release adds a phase, the same command still runs
only the phases you named. `provision.ps1` receives its usual
skip arguments.

Draugr refuses `--only` together with a `--skip-` flag.
If a phase name is unknown, it lists the available names.
Use `--netfx <path>` to enable `netfx`. That phase is off by
default and does not belong in `--only`.

Draugr builds layer-0. The project owns the layers above it.
Use the same cleanup and manifest phases when the project's
installations are complete. See [what Draugr manages](#where-the-line-falls-draugr-owns-the-mechanism-you-own-the-contents).

### Taking the daemon down is a command, not a recipe *(built)*

`dr-layer adopt`, `freeze`, `thaw`, `drop`, and `new`
rewrite `vms.cfg`. Stop AppSandbox before you run one of
these commands. Use `dr-forge daemon <verb>`.

| Verb | What it does | Elevation |
|---|---|---|
| `status` | Report the daemon state, version, and running VMs. | None |
| `stop` | Shut down each running VM gracefully. Then stop the daemon. | None |
| `start` | Run `AppSandbox.exe --headless`. | One UAC prompt |
| `restart` | Run `stop`, then `start`. | One UAC prompt |

AppSandbox needs elevation for HCS and the `http.sys`
listener when it starts. An authenticated API call uses the
bearer token. A test ran `POST /vms/<n>/stop` from a normal
shell. `Start-Process -Verb RunAs` prompts only for daemon
startup.

If `GET /v1/vms` fails, `status` reports the unknown state
and returns 4. `stop` leaves the daemon running and returns
20, the same code it returns if a VM fails to stop.
`lib/forge/vmstate.ps1` reports running, stopped, absent, or
unknown. `down`, `base`, `rollback`, and `rm` wait for a
known state. A 404 can mean an unknown route or an unknown VM,
so Draugr also checks the VM list.

AppSandbox returns 409 from `POST /shutdown` if a VM is
running. The API can force shutdown with `{"force":true}`,
which can leave a dirty disk. The daemon command waits for
a graceful stop. It reads the executable path from the
running process and saves it for later starts. The default
install path is the fallback.

Many Forge VMs can use port `18022` over time. In a live
test, SSH refused the second VM with
`REMOTE HOST IDENTIFICATION HAS CHANGED`. Draugr passes
`-o HostKeyAlias=draugr-<vm>` to SSH and SCP so that each
VM gets its own entry. See the [technique notes](#technique-notes-that-cost-hours-to-find).
A mound uses `sbx ssh proxy %n`, so its name reaches the
proxy and `dr_sandbox_state` can check the same name.

`up` starts AppSandbox dependencies in order. `doctor`
tests whether traffic reaches each destination. For link 4
it asks if `127.0.0.1:3128` answers inside the guest.
Link 5 runs the separate guest preflight. An open tunnel
port on the host can lead to a guest port that does not
answer. After a host reboot in one test, the missing tunnel
supervisor made Unreal Engine report no internet connection.
If an AppSandbox request fails, Draugr names the API call.

### `down` asks the daemon, not the guest *(corrected)*

`vm.ps1` calls `POST /vms/<name>/shutdown` to send a
graceful ACPI power-off. The API reports `stopping` while
the VM shuts down. This also reaches a guest whose SSH
server does not respond. `POST /vms/<name>/stop` is the
separate forced power-off call. See the API README and
reference client in `C:\AppSandbox\headless-api\`.

### Making a forge usable, and unmaking it: `init` and `rm`

`dr-layer new` registers a VM on a frozen parent disk.
The VM needs its own computer name, SSH server settings,
and authorized keys on its writable disk. Bring up the
daemon before you run `dr-forge init`. You can run it again
to apply the same setup.

`init` checks that the SSH server offers only `publickey`.
A server can offer password prompts through
`keyboard-interactive`. The command also sets `permitopen`
for the tunnel key, asks the supervisor to reconnect if
needed, adds the WSL public key, and sets the computer name
last because that change needs a reboot.
`lib/forge/init.ps1` uses the shipped guest scripts.
Pass a file path to `-WslPubKey`. A key's text contains
spaces. `dr_path_win_kit` gives Windows a WSL path in the
form `\\wsl.localhost\<distro>\...`.

The command reports one line for each phase. A required
phase that reports `FAILED (<rc>)` makes it return 13.
It can skip a phase when you did not supply its key.
The disk tuning phase is optional. Use `--no-tune` to
skip it.

A test in `ue-427-test` found a 31.0 GiB child disk above
a 21.6 GiB parent. The change since creation was 6.63 GiB
across 3,907 files. A 4 KB change to a file on the parent
can allocate a 2 MB block on the child. In the same test
there was no `hiberfil.sys`. `pagefile.sys` was 512 MB,
with a peak use of 71 MB.

| Setting | Default change and reason |
|---|---|
| Scheduled defrag | Disable it. It rewrites large parts of the guest volume, while the host VHDX chain controls the disk layout. |
| SysMain | Stop and disable it. It writes many small records to predict program launches. |
| System Restore | Turn it off and delete existing shadow copies. Forge provides [rollback](#backup-and-rollback) at the VM level. |
| Hibernation | Turn it off. A hibernation file can take 40–75% of RAM. |
| Pagefile | Set the range to 512–8192 MB. WMI requires both limits. Windows chose the same minimum in the test. |

Restart the VM to apply a pagefile change. Hibernation
changes take effect immediately. The optional tuning reduces
writes that make child disks grow.

`init` reads Defender settings and compares them with
`DRAUGR_FORGE_NOSCAN`. An empty value declares no state.
If you need to change Defender, use Windows Security in
the guest. See [the configuration guide](CONFIG.md#draugr_forge_noscan).
Draugr omits commands that change real-time protection.
Defender once quarantined a transcript because the command
appeared as text. `tests/repo.bats` enforces this for code
and docs. Tamper Protection can also block a scripted change
without a command error.

Windows reserved storage stays enabled. In a live test,
`fsutil storagereserve query C:` showed about 6.9 GB
reserved and 291 MB in use, with 467 GB free in the guest.
Turning off the reservation would reclaim little host
storage. The Windows shell, Themes, and UWP stack stay
because UI Automation needs a working desktop. The derived
data cache stays inside the VM so rollback can restore it.

The vault mount and screen server need the setup described
above. The design adds guest setup to `init` as commands need
it. The desktop camera goes with screenshot retrieval, and
the automation server goes with UI commands. Bash tests use
a mock. `tests/forge-api.bats` runs the PowerShell calls
against a mock daemon. Guest changes to the registry,
scheduled tasks, Defender, and SSH need a live Windows guest.

`dr-forge rm` checks the directory AppSandbox will delete.
AppSandbox derives that directory from the disk path. See
[the disk guide](FORGE-DISKS.md#the-vm-folder-comes-from-the-disk-path).
In a live test, each VM reported `diskDirectory: C:\ForgeLayers`.
Each actual disk lived in its own subfolder beside the frozen
layers. A disk one level higher can put the whole store at
risk.

`lib/forge/rm.ps1` confirms the directory by finding a disk
in it. It refuses to delete the layer store, a directory
with a read-only `.vhdx` anywhere under it, or a directory
with another nested disk. In other cases it lists the
directory, its size in GiB, and its contents before it asks
for confirmation. A refusal still applies if Draugr cannot
read its details.

`rm` also clears the shared port entry from the
separate Forge known-hosts file. Review `DRAUGR_FORGE` in
the project if you replace the VM. The command keeps that
configuration value.

`dr-setup --forge` writes one `*.forge` SSH block in WSL,
like the `*.sbx` block for mounds. A later plain
`dr-setup` keeps the block. The setup creates a WSL key
separate from the Windows admin key. SSH refuses the key
with the permissions it sees under `/mnt/c`. Forge has its
own `UserKnownHostsFile` so key cleanup does not affect
other servers.

The block's `ProxyCommand` names the gateway mound. The
default is `draugr-gateway`. To override it, run
`dr-setup --forge-gateway <mound>`. A rewrite of the
block keeps the recorded gateway. Git can call SSH from
any directory because the block already names the route.

`dr_sandbox_ssh_host` builds `<vm>.forge` for `dr-sync`,
`dr-data`, and `dr-code`. The suffix appears in
`lib/common.sh` and `lib/forge/common.sh` because core
scripts can run without the Forge library. A test checks
that the suffixes match.

### SSH from a mound to its forge

Set `DRAUGR_WIN_REACH="18022"` in the mound's project configuration and set `DRAUGR_FORGE`
to the same VM in the project and the gateway. With the project mound, Forge VM, and forward
running, the operator runs `dr-forge key add` in the project directory. The command asks the mound
to generate an Ed25519 key at `~/.ssh/draugr_forge` if it needs one. Draugr transfers only the public
key. It installs and validates the mound's `Host *.forge` block before authorizing that key in the
guest under `draugr-mound:<name>`. The block uses the mound's own proxy to reach
`host.docker.internal:18022`.

From inside the mound, run `ssh <vm>.forge` for a shell or `ssh <vm>.forge whoami` for a single
command. The alias uses the pinned port, so the VM served by the tunnel supervisor answers.
`dr-forge doctor` reports the VM serving that port and can flag a running mound with no key.

The block reuses one connection for a burst of commands, with `ControlMaster auto`,
`ControlPath ~/.ssh/cm-%n` and `ControlPersist 2m`. Without reuse, every command pays a TCP connect,
a key exchange, a host-key check and a public-key authentication, and forks another `socat`.

`ControlPath` uses `%n`, the name as typed, and this matters for correctness rather than for tidiness.
`%C` is a hash of `%l%h%p%r%j`, and the block pins `HostName`, `Port` and `User` for every `*.forge`,
so `%C` is the same string for every Forge VM. A command meant for one guest would reach another and
would still succeed, which no test that asserts only "ssh worked" can catch. Measured with `ssh -G`:
`%n` gives `cm-vm-a.forge` and `cm-vm-b.forge`, while `%C` gives one identical hash for both names.
`tests/forge.bats` asks `ssh -G` the same question, so the two paths have to differ.

`ControlPersist` is short on purpose. `dr-forge` runs one VM at a time, so starting a second Forge
stops the first, and a master that outlives its guest makes `ssh` wait rather than fail. Run
`ssh -O check` before relying on a master. A short persist keeps that window small, which is why the
cure is a duration rather than a cleanup step on the host: the control socket lives inside the mound,
and `dr-forge` runs on the host.

A mound that was authorized before this block gained the three options keeps its old configuration
until `dr-forge key add` runs for it again.

`dr-forge key list` shows authorized key comments, using `draugr-mound:<name>` for managed mound
entries and labeling the conventional WSL comments. `dr-forge key rm <name>` removes that mound's
managed entries. Use its full mound name, for example `dr-forge key rm draugr-researcher`.
Revocation applies to new connections using the removed key. Running `dr-forge key add` again after
a mound recreate replaces its previous managed entry. If the guest's authorized keys were reset
by an AppSandbox boot, run `dr-forge key add` again to restore the project's authorization.

#### A rebuilt mound and its key

`dr-up --recreate` replaces the mound's home directory. This removes
`~/.ssh/draugr_forge` and the managed `Host *.forge` block. The guest
can still authorize the old public key under `draugr-mound:<name>`.
The new mound needs a key that the guest accepts.

`dr-forge doctor` compares the mound's public key with the key in the
guest's `authorized_keys` file. It compares the key data because two
different keys can have the same name. Draugr keeps no separate record.

| Guest entry | Mound key | State | Result |
|---|---|---|---|
| Present | Same key | `healthy` | Draugr also examines `ControlPath`. |
| Present | Different key | `mismatched` | Sign-in fails. Draugr leaves both keys in place. |
| Present | None | `recreated` | Startup can replace the guest entry. |
| Absent | Present | `revoked` | The guest does not accept this key. |
| Absent | None | `none` | Neither side has a key for this mound. |
| Unknown or incomplete information | Unknown or incomplete information | `unreadable` | Draugr cannot determine the key state. |

If the keys differ, decide which key to authorize. To authorize the
mound's key, run `dr-forge key add` in the project directory.
To revoke the guest entry, run `dr-forge key rm <name>`.
Automatic replacement of a different key can undo a revocation.

After `post-up`, `dr-up` examines the mound only if the project uses
Forge and can reach the fixed SSH port. If the key exists, one `sbx exec`
is enough. This step does not compare the key with the guest entry.
To detect a mismatch, run `dr-forge doctor`.

If the key is missing, `dr-up` looks for an entry in the running guest.
If the Forge is off, `dr-up` reports the problem and leaves the VM off.
When the tunnel is ready, `dr-forge up` reads the guest entries once
and examines all running mounds, even those from other projects.

Both commands can replace an existing entry for a mound with no key.
The guest replaces the key in one write using
`-ReplaceComment draugr-mound:<name>` and `-ReplaceOnly`.
If the entry no longer exists, automatic replacement stops.
For first access, run `dr-forge key add` in the project directory.

##### When two projects use the same mound name

A Forge key grants Administrator access to the guest. The guest identifies
the mound by name. By default, two projects in different directories
named `app` both use `draugr-app`. If the old entry remains, a new mound
with that name can inherit access. Sign-in also requires a route to the
guest's SSH port.

Run `dr-forge key list` to see the guest entries. When the Forge is
available, `dr-rm` tries to revoke the entry for the mound it removes.
If you use `sbx rm` directly or the Forge is off, the entry can remain.
To revoke it, run `dr-forge key rm <name>`.

A rebuild also removes routes that you added with `dr-reach win <port>`.
To restore the route at startup, include the port in `DRAUGR_WIN_REACH`
in the project configuration.

A plain mound comment from an earlier checkout appears as unmanaged. Verify the old entry against
the mound's public key before removing it from the guest as an Administrator, then run `dr-forge key add`
to enroll it under the managed name. Revoking the WSL key requires `--force` and
`~/.ssh/draugr_forge_ed25519.pub`. The public key selects the credential even if its guest comment
changed. This cuts off `dr-sync`, `dr-send`, `dr-merge`, and `dr-data` access to the forge.

### A script on standard input: `draugr-exec` *(designed and built)*

In `ssh <vm>.forge <command>`, the command passes through your shell, SSH,
`cmd.exe`, and PowerShell. Each can interpret quotes differently.
Each separate call runs in a new process with its own working directory.
Windows creates a logon for a new SSH connection. If SSH reuses the
connection, later commands share its logon and can see its SMB mounts.
If SSH opens a new connection for each command, each command gets its
own logon. The next logon cannot see shares mounted by the previous one.

Send a script to `draugr-exec` through standard input. It runs the whole
script in one PowerShell process and one Windows logon. Piping avoids the
8,191-character limit that `cmd.exe` applies to command lines. Standard
input has no such limit.

The guest probe in `dr-forge doctor --deep` uses a command line so that it
can run before you install `draugr-exec`. `tests/forge.bats` checks the size
of the probe script against that limit.

```sh
ssh "$VM.forge" draugr-exec < build.ps1

cat <<'PS' | ssh "$VM.forge" draugr-exec
  & $env:ProgramData\draugr-vault\mount-vault.ps1
  Push-Location \\127.0.0.1\mount-example
  .\Build.bat            # the SMB mount from the first line is still here
PS
```

`lib/forge/guest/install-exec.ps1` installs it at `C:\ProgramData\draugr-exec\`, on the machine
PATH. `dr-forge init` runs the installer in every VM, including VMs built from an older layer, and
`dr-layer provision` has an `exec` phase. Through SSH the PATH change needs a new session.

**The contract.** Standard output is the script's own, unchanged, which is where machine-readable
output belongs. Every line of a diagnostic from the wrapper itself begins `draugr-exec:`; the
script's own errors also reach stderr, without that prefix, which is how a reader tells the two
apart. The exit code is the script's own, and 125 means the wrapper refused.

**It does not share `dr-forge exec`'s error handling, on purpose.** That wrapper sets
`$ErrorActionPreference = 'SilentlyContinue'` and then writes every `$Error` entry to stderr
afterwards. For an operator reading `dr-forge exec` that is a feature: it surfaces what
`SilentlyContinue` would otherwise hide. For a script an agent wrote it is a false failure, because
a script that handles an error and then carries on exits 0 **with an error message on stderr**.
`draugr-exec` imposes no preference and replays nothing, so the script's own choice is what decides.
`tests/forge.bats` asserts both halves, so the two cannot quietly converge.

**Two things about the exit code, both measured.** It comes from `$LASTEXITCODE`. A native command
that fails early still decides it, even when later statements succeed, so nothing hides a failed
build; end the script with an explicit `exit 0` to decide the status yourself. A non-terminating
PowerShell error does not reach the exit code at all — a failing `Get-Item` as the last statement
exits 0, exactly as it would at an interactive prompt — so a script that wants those counted sets
`$ErrorActionPreference = 'Stop'` itself.

**Measured details worth knowing before the first script.** Standard input is consumed by the
submitted script, so a child process that reads it finds end of file: `set /p` leaves its variable
unset and a child `powershell.exe` reads nothing. Give a child a file or a here-string. Both
encodings are explicit, because both directions were wrong without them: `[Console]::In` decodes
through the console input code page, which through SSH is never UTF-8, and turned three non-ASCII
characters into seven; on the way out the console code page replaced `U+2713` with the single byte
`0x56`, the letter `V`, which is valid text with the wrong content. The script is compiled in
memory rather than written to a temporary `.ps1`, so nothing is left on disk, nothing depends on
`$env:TEMP`, and no new script file appears for a virus scanner to open on every call. One
consequence of that: `$PSScriptRoot` and `$PSCommandPath` are empty inside the script and
`#Requires` is not honoured, so a script needing a directory of its own has to be given one.

### The job store and `draugr-job` *(designed and built)*

A build can run for an hour, and an SSH command that runs for an hour is a connection that has to
stay up for an hour. Detaching a job is the next piece of work; what it needs first is somewhere to
put a job and something that can read one back. Both are built before either launcher exists, and
the reader is proven against a store written by hand, which is why its contract could be settled
without a producer to argue with.

**The store.** One directory per job under `C:\Draugr\jobs\`, holding `status.json`, `stdout.log`
and `stderr.log`. The id begins with a UTC timestamp of fixed width, so sorting by name sorts by
age and nothing has to be parsed to order a listing. Code lives in `C:\ProgramData\draugr-exec\`
and data the agent reads lives under `C:\Draugr\`, which is what the rest of the guest already
does: `shot.png` and `manifest.json` are there too.

`install-exec.ps1` installs `draugr-job` alongside `draugr-exec` and makes the store, so the `exec`
phase covers both and `--skip-exec` skips both. There is no phase of its own, because the two
commands share the directory, the store and the one machine PATH entry; a second phase would be two
names for one decision. The store is made at install time rather than by the first job, so
`draugr-job list` answers before anything has run and the operator can find the place over VNC.

```sh
ssh "$VM.forge" draugr-job list
ssh "$VM.forge" draugr-job list --json
ssh "$VM.forge" draugr-job status "$ID"
ssh "$VM.forge" draugr-job log "$ID" --tail 50
ssh "$VM.forge" draugr-job log "$ID" --stderr
ssh "$VM.forge" draugr-job stop "$ID"
```

**It never starts a job, and it deliberately cannot wait for one.** There is exactly one place per
mode where a job is created, and neither of them is here; a second place would be a second
definition of what a job is. There is no `wait` verb for the same reason: waiting is the
synchronous launchers' job, and a wait here would be a session by another name.

If a process exits without writing a result, it cannot record the failure.
Draugr determines the `lost` state when it reads the record. The same
rule applies to `list`, `status` and `--json`.

Windows can reuse a process ID. To identify a job, Draugr compares
the process start time with the time in the job record. `startedUtc`
shows whole seconds for readers. `startedTicksUtc` stores the full
precision of `Process.StartTime`. The tick counts must match exactly.

Older records lack `startedTicksUtc`. When reporting job status, Draugr
accepts a start time from one minute before the recorded time to five
minutes after it. This can miss a reused ID within those five minutes.

For older records, if the process exists but Draugr cannot compare times,
it reports the job as running. For records with `startedTicksUtc`, a failed
comparison means the process does not count as running.

Before `stop` ends a process, it requires matching ticks or, for older
records, matching whole seconds. If it cannot confirm the identity of a
running process, it reports the ID and exits with status 1. It leaves
the record unchanged.
Marking a live job as `stopped` can let pruning delete its directory.

Draugr keeps logs for the newest 20 finished jobs and records for the
newest 200. The guest can be off for days, so retention uses counts.
`status` reports `reclaimed by pruning` after Draugr removes a log.
Pruning leaves jobs that have yet to finish alone. Run `draugr-job prune`
to apply the retention rules. The visible runner runs the same command
under the queue lock when its queue empties.

Pruning deletes directories and their contents. It only considers names
that match the job ID format, a fixed-width UTC timestamp followed by
four hexadecimal characters. If you set `-Store` to a directory with other
files, pruning lists unrelated directories and leaves them in place.

Pruning removes job directories with unreadable records and counts them
separately. This prevents incomplete jobs from filling the store. If a
locked log prevents removal, pruning reports the directory and excludes
it from the removal count.

**Exit codes.** 0 means the verb did what it says, 1 means the id is not in the store, and 125
means `draugr-job` itself refused — a bad verb, a missing argument, an unknown option. 125 is the
code `draugr-exec` uses for its own refusals, so one rule covers the family, and as there every
diagnostic line begins `draugr-job:`. An agent that cannot tell a status from a failure retries the
wrong one, which is why 1 and 125 are kept apart.

Draugr trims logs when the job ends. The job holds both log files open
while it runs. A test could read the log during a job, and a rewrite
failed with "because it is being used by another process". Truncation
during the job would leave the writer at its old file offset.

If a stream grows past its cap, the runner reports it once.
`draugr-job status` also reports it using the cap in the job record.
After the job ends, Draugr keeps the newest bytes. Both `draugr-job log`
and `status` report that the beginning was trimmed.

**Two measured details.** A truncated log says so on **stderr**, not in the log, so nothing reading
the log can take the notice for part of it; a log that stops without saying it stopped is worse
than no log, because the reader concludes the build stopped there. And `ConvertTo-Json`'s famous
single-element unwrap is a **pipeline** effect: `$recs | ConvertTo-Json` answers with an object when
there is one record and with nothing at all when there are none, while
`ConvertTo-Json -InputObject $recs` keeps the array in both cases. `list --json` is always an array.

**`cleanup.ps1` removes the store.** That script otherwise keeps logs under `C:\Draugr`; the job
store is the one exception, because a job log is a build log and a build log must not be baked into
a base image that every other VM is copied from. The records go with the logs: a record naming a
log that is gone, in a guest that never ran the job, is worse than no record at all.

The installer recommends a job store off the system disk. You can set
the path with `-Store` in `install-visible.ps1`. Cleanup first uses
`-JobStore` if you supply it. Otherwise, it reads the registered runner
task's arguments. The fallback path is `C:\Draugr\jobs`. Cleanup prints
the path and its source so you can compare it with the runner's path.

Cleanup measures the size before and after each deletion. If files
remain in the job store, cleanup fails. `dr-layer provision` reports
`FAILED` for that phase and exits with status 1. A running job usually
holds its logs open. Run `draugr-job list` to see the jobs. Use
`draugr-job stop <id>` to stop a job that no longer needs to run. Then
retry cleanup. Another process can also hold a file briefly.

Before deleting the store, cleanup stops and disables the runner task.
A job can still write a log after the first count. At the end, cleanup
counts the remaining files again. If the runner still runs, cleanup
reports a separate failure.

If cleanup cannot list a directory, it reports the path and fails.
Earlier versions counted an unreadable directory as empty.

Cleanup refuses a link at any level of the job store path. In a test,
`Remove-Item -Recurse -Force` removed a junction and left its target.
The remaining file check then passed because the link was gone.
The current check reports the linked path and fails before deletion.
Inspect the link and its target before you copy the disk into an image.

#### Job store and task checks

A script from the job store runs in the operator's guest session.
Accounts that can write to the store control what runs in that session.

`draugr-job`, the submitter, and the runner refuse junctions and
symbolic links at any level of the store path. A junction at
`C:\Draugr` can redirect an ordinary `jobs` directory. The submitter
returns 125 for a linked store. Before reading the job record, the runner
skips any job whose directory or `script.ps1` is a link.

The runner examines the full store path on every scan. A link added
after installation can redirect the whole store. Each job directory
under the new location can still look like an ordinary directory.

The installers check every level of the code directory before writing
to `C:\ProgramData\draugr-exec` or `C:\ProgramData\draugr-visible`.
The runner applies the same check to the path to `draugr-job` before
it runs the pruning command. `Test-Path` alone only tells it whether
a path exists.

The installer compares an existing scheduled task's action, account,
and logon type with the expected values. If a value differs, it
registers the task again. It converts account names to security
identifiers (SIDs) so both forms of the same account match.

The installer reports the owner of the store and code directory. It
lists allow entries with write access for accounts outside the expected
set. That set includes the current account, SYSTEM, Administrators,
and CREATOR OWNER. The report also counts `Delete`,
`DeleteSubdirectoriesAndFiles`, `ChangePermissions`, and `TakeOwnership`.
These rights can let an account replace a script.

The report lists entries. Actual access also depends on group
membership and deny entries. If an unexpected account can write there,
use a directory where only the Forge account and administrators can
write. `tests/repo.bats` checks that the installers limit their work to
reporting permissions.

### A window the operator can see: `draugr-visible` *(designed and built)*

`ssh <vm>.forge` lands in **session 0**, which has no desktop. The VNC viewer shows **session 1**.
So a graphical program an agent starts over SSH runs where nobody can see it, and when it stops in
front of a dialog the one person who could clear it does not know it is there.

`draugr-visible` takes the script on standard input, like `draugr-exec`, and has it run in session 1
in a window instead. It is `draugr-shot`'s mechanism with the hard-coded screenshot taken out.

```text
agent (session 0) -> draugr-visible.cmd -> submit.ps1 -> the scheduled task
                                                               |
                                       runner.ps1 (session 1) <-+
                                             |
                         C:\Draugr\jobs\<id> <-+   script, logs, status
```

```sh
ssh "$VM.forge" draugr-visible            < job.ps1   # wait, stream the output, return its code
ssh "$VM.forge" draugr-visible --detach   < job.ps1   # print the job id and return at once
ssh "$VM.forge" draugr-visible --check                # is anybody signed in at the console?
ssh "$VM.forge" draugr-visible --cwd D:\work --timeout 600 < job.ps1
```

`lib/forge/guest/install-visible.ps1` installs four files in `C:\ProgramData\draugr-visible\` and
registers one task. `dr-forge init` runs it in every VM, including VMs built from an older layer,
and `dr-layer provision` has a `visible` phase. `draugr-job` reads what it leaves behind.

**`schtasks /run` cannot pass an argument**, so the job travels through the filesystem rather than
on a command line: the submitter writes `script.ps1` into a new job directory and starts a task
whose action never changes. That has one pleasant consequence — `$PSScriptRoot` inside the job is
the job's own directory, which is a place it may write — and one measured requirement: the file is
written **with a UTF-8 BOM**, because PowerShell 5.1 reads a BOM-less file as ANSI and a script with
a non-ASCII character in it then becomes mojibake and fails to parse. `draugr-exec` compiles its
script in memory and needs no BOM; this one has to be a file.

The runner starts jobs with `Start-Process -WindowStyle Normal`, which
opens a window in the guest. The test suite runs jobs on the
developer's computer with `-WindowStyle Hidden`.

A test showed that `-WindowStyle` works with
`-RedirectStandardOutput` even though redirection sets
`UseShellExecute=false`. The child reported that its console window
was hidden. When WSL piped the output of `powershell.exe`, that process
had no console window. The runner accepts `Normal` and `Hidden`.
In the test, `Minimized` brought the window to the foreground.
`tests/forge-ps.bats` asks the window manager whether the job is visible.

**The drain loop, and the race it exists for.** The task is registered `MultipleInstances
IgnoreNew`, so a second trigger while an instance is up is dropped without a word — a job submitted
in that moment would never run. So the runner does not exit after one job: it looks for another
first, and **the look and the exit decision both happen while holding a queue lock** that the
submitter also takes to publish. Only two orders are then possible: the job is published first and
this runner finds it, or this runner exits first and the submitter's trigger starts a new instance.

That leaves one window, and it is the one worth describing because a **detached** submitter has
already returned and cannot poll or re-trigger anything on its own behalf. If the runner released
the lock and then exited, it would still be a running process for that moment, so the trigger would
be dropped as a duplicate and the job would sit in the store with nobody coming for it. **The runner
therefore exits without releasing the lock.** The operating system frees a mutex only when the
holding process is gone, so a submitter can take it only once there is no instance left to drop its
trigger. `tests/forge-ps.bats` asserts this by keeping a second handle open and checking that the
wait comes back *abandoned* rather than clean — a clean release is the bug.

Before starting a job, the runner writes `claim.json` so a second runner
leaves the job alone. If the first runner exits, another runner can take
over. Windows can reuse process IDs, so the runner also compares the
start time with the time range for the claim.

Only runners use this range to decide who owns a claim. For new job
records, `draugr-job` compares the exact process start time to report
status or stop a process. The job stays `accepted` until its own process
runs. Its state then changes to `started`.

**The streams are teed, and the exit code is measured.** The job's output is shown in the window and
captured to the job directory, with stdout and stderr kept apart — an agent reading stdout should
not have to filter diagnostics out of its own data. Two measurements make that work. A redirect to a
**file** still passes through the console output code page, so without the wrapper setting UTF-8 an
accented character reaches the log as cp850 and `U+2713` becomes the single letter `V`; and
`Start-Process -PassThru` leaves `ExitCode` **empty** after `WaitForExit` unless the process
`Handle` was touched while it was alive, so every job would otherwise report no result at all.

**Two tiers of limit, both for a measured reason.** The task's `ExecutionTimeLimit` is **hours**, not
`draugr-shot`'s two minutes: a cold Unreal Editor build took 3 h 56 min, so even a two-hour default
would kill a build that was going to succeed. `-TimeLimitHours 0` means no limit at all. Separately,
a log past its cap is trimmed from the **front**, keeping the newest bytes, because the end of a
build log is what says what went wrong; `draugr-job status` reports the original size rather than
leaving a quietly shorter log behind.

**`--check`, so the agent can ask instead of waiting.** The task runs with `LogonType Interactive`,
which means `schtasks /run` succeeds when nobody is signed in and then nothing happens. `--check`
follows the project's three-answer convention — 0 a session is signed in, 1 nobody is, 2 cannot tell
— the shape `dr-sync --check-only` and `dr-mem check` already use. A synchronous call that waits more
than twenty seconds on a job that has not started says the same thing, and names `draugr-exec` for
the jobs that need no window.

**What the test suite does not reach.** The scheduled task itself and the window in session 1 are
the guest's half: starting a real task on a development host would change that host. So the tests
publish each job against a task name that does not exist — the documented refusal, which leaves the
job in the store — and then run `runner.ps1` directly. Everything else, including both races, is
exercised on the host.

### What the guest already has: `doctor` link 11 *(designed and built)*

`dr-forge init` installs the agent commands in a VM built from an older layer, so a Forge can have
all of them, some of them, or have them installed and out of reach. Nothing reported which, and the
way to find out was to run one and read the failure. Link 11 of `dr-forge doctor --deep` answers it
in one line.

```text
  ok   11 agent commands            4 of 4 installed, session 1 signed in at the console
```

```text
  BAD  11 agent commands            missing: draugr-job draugr-visible
       Run dr-forge init to install them. It installs the agent commands on an
       existing Forge without a rebuild, and reports what each phase changed.
```

**It needs `--deep`,** because only a command in the guest can answer it. The answers ride inside
the request the deep probe already sends for the proxy result and the computer name, so the link
costs no extra round trip.

`doctor` reports which launcher files exist and which names the guest
probe can find on its PATH. If a launcher file exists, it can still be
missing from the session's PATH. `install-exec.ps1` adds the launcher
directory to the machine PATH. Windows OpenSSH reads that value when
it creates a logon for a new connection.

One guest test showed that a new connection picked up the PATH entry
while the SSH service kept running. A second test showed that two
channels over one master use the same Windows logon. The expected
PATH reuse follows from that shared logon. The test only measured
that the channels share the logon.

The doctor probe measures command lookup in its own session. The state of the
machine PATH and the SSH master is unknown when that lookup fails.

```text
  ok   11 agent commands            4 of 4 installed, nobody signed in at the console
dr-forge: This SSH session cannot find these installed launchers on PATH: draugr-visible
dr-forge:   A shared SSH connection (the master) can keep an older PATH.
dr-forge:   Closing the master ends every SSH channel on that connection.
dr-forge:   If the mound has an open master for this VM, run this in the mound.
dr-forge:     ssh -O exit <vm>.forge
dr-forge: Nobody is signed in at the guest console, so draugr-visible has no window to use.
dr-forge:   A job it submits waits in the store until somebody signs in.
dr-forge:   draugr-visible --check reports the same thing. draugr-exec needs no session.
```

| What the line says | What it means |
|---|---|
| `4 of 4 installed` | every launcher the probe looks for is in the guest |
| `missing: <names>` | `dr-forge init` has not run since those commands were added |
| `This SSH session cannot find these installed launchers on PATH` | The launcher files exist. The SSH session cannot find them by name. |
| `nobody signed in at the console` | not a failure: `draugr-exec` needs no session, and a `draugr-visible` job waits in the store |
| `did not answer this part of the probe` | an older guest, or a probe that stopped after the connection check |

**Nobody signed in is not a failure.** `draugr-exec` runs without a session, so an empty console is
reported in the detail and only a missing launcher fails the link. Treating it as a failure would
make every headless Forge report a broken connection.

**The expected set comes from the guest.** The probe sends the list it looked for and `dr-forge`
reads that, rather than carrying a copy. A copy would cover the commands somebody remembered to add
to it, and the failure would be silent: `doctor` would report the old set as complete.
`tests/forge.bats` requires every `draugr-*.cmd` an installer writes to appear in the probe's table,
so a new command reaches this report with no edit in `dr-forge`.

**An empty list is the word `none`.** An empty probe field cannot be told from a field the guest
never answered, and `doctor` has to tell "nothing installed" from "no answer" — the first is a
failure with a cure, the second is a guest too old to ask.

**The size budget.** The guest half of the probe travels as base64 of UTF-16LE on a command line,
which `cmd.exe` caps at 8191 characters. That encoding is 8/3 of the script's size, so the script
has about 3000 characters. Over the cap it arrives truncated and comes back as a parse error that
says nothing about the cause, so the explanation lives on the host side of `probe.ps1`, the in-guest
half stays terse, and `tests/forge.bats` measures the encoded length. `tests/forge-ps.bats` runs
that extracted script with the real PowerShell against a fixture directory, which is the only place
outside a VM where its three answers are checked.

#### The mound's half: was it authorized before multiplexing?

A mound authorized before the control options existed still works, which is why nothing reported it.
Every command in it pays a fresh connect, key exchange, host-key check, authentication and `socat`,
and a burst of them is slow for no visible reason. `doctor` now reads the managed block in a running
mound and names the cure.

```text
dr-forge: the running mound 'draugr-testrepo' was authorized before SSH multiplexing.
dr-forge:   Every command in it pays a new connection, so a burst of them is slow for no visible reason.
dr-forge:   Run dr-forge key add in this project to rewrite the managed block. It keeps the existing key.
```

The marker is the `ControlPath` line rather than `ControlMaster`, so a block written before the `%n`
fix is reported as well. That matters because `%C` is one identical hash for every `*.forge` name, so
a command meant for one guest would run on another and succeed. The Forge key check and this one are
answered by one `sbx exec`, because the slow part is entering the mound and not the test.
`tests/forge.bats` uses the shipped snippet as the positive control, so a change to its `ControlPath`
line fails that test instead of leaving this report quietly wrong.

### The gateway, generated: `dr-forge gateway` *(designed and built)*

Generate the gateway project from `share/gateway.example/`.
The command writes files and leaves the gateway stopped.

```text
dr-forge gateway <dir> [--vault <host path>] [--scratch <host path>] [-y]
```

| File | Template | Values the generator fills in |
|---|---|---|
| `.draugr.conf` | `draugr.conf.in` | VM name, mound name, and host paths. |
| `.draugr/kit/spec.yaml` | `kit/spec.yaml` | None. The deny list stays fixed. |
| `.draugr/hooks/post-up` | `hooks/post-up` | Host paths. The generator also sets the executable bit. |
| `kits/base/spec.yaml` | `kits/base/spec.yaml` | None. |
| `kits/unreal/spec.yaml` | `kits/unreal/spec.yaml` | None. |
| `README.md` | `README.md.in` | Paths for the commands in the README. |

The VM name comes from `DRAUGR_FORGE`. Pass the vault and
scratch paths for this host. The template supplies tinyproxy,
the keeper, the SMB share, and the deny list. The deny list
narrows about 190 defaults in `sbx` to the hosts the tools
used in tests.

The generator writes
`DRAUGR_ON_MISSING_REPO=create-data-only`. On first use,
`dr-up` or `dr-init` can create the repository. Draugr uses
a `.gitignore` with `*` and two initial commits. The
generated template does not need its own `.gitignore`.

`dr_hook` skips a hook that lacks the executable bit.
Without an executable `post-up` hook the mound can start
without its keeper, proxy, or vault share. It can stop after
30 seconds. The source template stays non-executable as
required by `tests/executable-paths.sh`. A test checks the
mode of the generated hook.

Draugr records trust for the configuration and hook it
writes. Both files can run code on the host. A file that
Draugr keeps because it differs does not receive a new
approval. The command reports whether it created a file,
found identical content, or kept your version. If you want
to overwrite a changed template file, use `-y`. Files
outside the template stay in place, including `.git/`,
`.draugr/tmp/`, `.applied` stamps, `.draugr.local.conf`,
and passwords beside the gateway.

Use an empty directory or regenerate an existing gateway
that declares port 18888. An earlier check let the command
write into the Draugr checkout because it had no
`.draugr.conf`. The current check refuses that directory.

Stop the first gateway before starting another. Windows
port `18888`, optional SMB port `18445`, and the forward
on `18022` are shared. Windows can allow two listeners
on a port and send requests to both. The tunnel supervisor
uses one mutex. `dr-forge up` starts the required gateway
through `DRAUGR_REQUIRES`. See the [directory layout](#which-directories-exist-and-which-of-them-you-keep).

### The layer mechanism as a command: `dr-layer`

Run the disk commands with AppSandbox stopped. The daemon
rewrites `vms.cfg` and can lose edits made while it runs.
`dr-forge` uses the daemon API. `dr-layer` can create
a VM before a project sets `DRAUGR_FORGE`.

Run `dr-layer` from a normal terminal. If a Draugr command
starts `sandboxd` from an elevated shell, the keeper can
keep the elevated daemon alive. Normal terminals then fail
to read its process details. In a live test, `dr-up`
reported `Status: stopped` while the daemon still served
requests. Draugr elevates only the disk work that needs the
VHD cmdlets and returns the output through a transcript.

The disk commands edit `vms.cfg` because AppSandbox lacks
a call to promote a VM to a template. The
[snapshot bug](#it-has-a-bug-that-decides-the-design)
also prevents use of later snapshots as layers. One file
handles the undocumented format. The Bash commands call
PowerShell for disk access, the Windows loopback API, and
guest setup.

#### What it is, verb by verb

| Verb | What it does | Elevation for disk work |
|---|---|---|
| `list` | Report registered VMs, disk chains, and layers. Report limits when access is missing. | No |
| `adopt` | Save the configuration, move the disk, check its new path, freeze it, unregister the VM, and remove its empty folder. | Yes |
| `new` | Create a child disk from a frozen parent. Register it with an SSH port. | Yes |
| `freeze` | Mark the disk read-only. If you pass `--unregister`, remove its VM block. | Yes |
| `thaw` | Make the disk writable, restore `vm_state.json`, and rebuild the VM block from `layer.json`. | Yes |
| `drop` | Remove the layer directory and VM block. | Yes |
| `set` | Change RAM or cores in the VM block and `layer.json`. | Yes |

`lib/forge/vmscfg.ps1` reads and writes the VM blocks and
preserves the UTF-8 byte order mark and CRLF line endings
that AppSandbox writes. `lib/forge/layer.ps1` does the disk
work and saves `layer.json`. `bin/dr-layer` handles
commands, flags, and refusals. An AppSandbox API for
promoting templates would remove the need for the
configuration format workaround.

A frozen layer can have no registered VM block.
`layer.json` keeps `RamMB`, `CpuCores`, `GpuMode`,
`GpuName`, and `NetworkMode` for later children. An
earlier fallback copied values from the first unrelated VM
in `vms.cfg`. A child could get the wrong GPU or network
mode.

Pass `--ram` and `--cores` to `new` to override the
inherited values. Use `set` to change them on an existing
layer. Earlier layers could inherit the 8192 MB build
default through the whole chain. `set` writes both records
when both exist, so `thaw` does not restore an old value.
For an unregistered layer it writes only `layer.json`.
`new` supplies both writers with the same values.
A manual edit of `vms.cfg` bypasses the backup in
`Write-Cfg`. A freeze with `--unregister` also rewrites
`layer.json` before it removes the block.

`set` supports RAM and cores. `thaw` reads the real disk
capacity, and the parent bounds the size of a child disk.
AppSandbox 0.1.14 can grow a stopped VM disk through its
`hddGb` edit call. It refuses snapshots and base branches.
There is no test result for growing a differencing child.

`lib/forge/sizing.ps1` serves all three sizing callers.
It rounds odd megabytes down because the API refuses
them, refuses less than 512 MB, and warns above half of the
host's RAM or above its core count. It reads
`Win32_ComputerSystem` so it can work with the daemon
stopped.

`freeze`, `thaw`, `set`, and `new --parent` can resolve
a layer name across stores. `Get-LayerCandidates` checks
`-Root`, the `ForgeLayers` directory on each fixed drive,
and the `VhdxPath` entries in `vms.cfg`. If a name matches
two stores, Draugr lists both and refuses. If it cannot
list a store, it reports that it cannot tell. Use `--root`
to select a store. For `drop`, use the intended store or
give the full path because it deletes a directory.

Before `drop` calls `Remove-Item`, Draugr makes sure
that the target meets these requirements.

| Check | Requirement |
|---|---|
| Name | Start with a letter or digit. Use letters, digits, `.`, `_`, or `-`. Names such as `..\..\x`, `.`, `C:`, `-Recurse`, and `layer-0.` fail. |
| Location | Use a directory strictly under the store, with no junction or symlink on the path. |
| Contents | Keep `disk.vhdx` and `layer.json` together in the directory. |

`tests/forge-ps.bats` runs the checks in
`lib/forge/layerpath.ps1` with Windows PowerShell, including
a junction test. `adopt` uses `-Force` to find hidden disks
before it cleans the old folder. It refuses a failed
directory listing or a folder that contains the layer store
or is the store itself.

`thaw` and `drop` check for disks that depend on the target.
A write to a parent can corrupt its children. The search
includes every fixed drive and the registered disk paths.
One test found `D:\ForgeLayers\layer-2-ue411` using
`C:\ForgeLayers\layer-1` as its parent. If Draugr cannot
read a disk, it reports that state so the caller can refuse.

| Exit code | Meaning |
|---|---|
| `0` | Completed. |
| `2` | Invalid arguments. |
| `3` | AppSandbox is running. Nothing changed. |
| `20` | A guard refused the request. Examples include a writable parent, children, a name or port in use, or a disk size below its parent's. |
| `21` | The named item does not exist. |
| `24` | The user declined elevation. |

Set [`DRAUGR_FORGE_LAYERS`](CONFIG.md#draugr_forge_layers)
to choose the store. Its default is `C:\ForgeLayers`.
`--root` overrides it for one call. Put busy parent disks
on a fast drive because reads can pass through several
parents to reach Windows, Visual Studio, or the engine.

#### What the build changed

Draugr checks the daemon before requesting elevation.
With the daemon running, `dr-layer freeze test` returned 3
and showed how to stop it. There was no UAC prompt.

The Bash command rejects flags for other verbs, including
`--force` for `drop`. It also reports a missing
`--parent` for `new` before it calls Windows.

A live `dr-layer new my-test-layer3 --parent layer-2-ue427 --dry-run`
test ran from WSL while AppSandbox was up.

```text
  the VHD cmdlets need elevation - asking for it once (accept the UAC prompt).

=== new layer 'my-test-layer3' on layer-2-ue427 ===
  parent  C:\ForgeLayers\layer-2-ue427\disk.vhdx (512 GB)
  child   C:\ForgeLayers\my-test-layer3\disk.vhdx
  size    512 GB (inherited)
  nothing was created (-WhatIfOnly)
```

The elevated child called `Get-VHD`. The transcript
returned its output to WSL. The dry run left the daemon
running and created no disk.

#### What is deliberately not in it

Engine layers belong to the Forge project. For example,
`forge-engine-layer.ps1` controls the Launcher, names the
layer `layer-2-ue412`, and calls `dr-layer new` and
`dr-layer freeze`. See [the repository layout](#which-directories-exist-and-which-of-them-you-keep).
The next section covers the separate provision command
that installs the shared base from an ISO.

#### Stage two: `dr-layer provision` *(designed and built, in three stages)*

`dr-layer provision` prepares layer-0, a Windows guest
that an agent can control. It uses SSH and reaches the
network through the gateway. The provision command adapts
the original `forge-provision.ps1` and guest scripts.

The original main script had 1,243 lines. Guest scripts
that Draugr did not yet ship added 2,738 lines. Provision
reuses `authorize-key`, `harden-sshd`, `install-shot`,
`install-tunnel-key`, `reduce-churn`, and
`set-computer-name`.

The first stage installs the base. Phase 0 creates the
VM from an ISO and runs unattended Windows setup. It
sets the network to `None` and installs an SSH key.
The next phases record host keys, configure the guest,
set the Windows online state, install the restricted
tunnel key, and test gateway access. Cleanup and the
manifest come at the end. The Windows password is needed
at VM creation. The VNC password is needed only if the
screen phase runs.

The second stage added these standard components between
the gateway access test and cleanup.

| Phase | Component | Source |
|---|---|---|
| `msys2` | MSYS2 with one mirror set before its first sync. | `repo.msys2.org`, allowed by `kits/base`. |
| `tools` | 19 Unix tools, including git, rsync, jq, ripgrep, make, and openssl. | The same pinned mirror. |
| `automation` | `uv`, Python, a session-1 UIA MCP task, and AutoHotkey. | Hosts allowed by `kits/base`. |
| `shot` | Desktop screenshots that the agent can get from a shell. | `install-shot.ps1`. |
| `screen` | TightVNC on loopback. | A vendor MSI that the host checks against a SHA-256 pin. |
| `vault` | Mount credentials and `mount-vault.ps1`, then a reboot. | The gateway's SMB share. |
| `vscode` | VS Code, 233 MB at the time of the test. | A copy in the vault or a vendor download. |

Mount the vault before installing VS Code so the guest
can use a copy of the installer there. Otherwise it
downloads the installer through the gateway again.

The third stage added optional .NET Framework 3.5.
Installing UE 4.27 prompted for it in a test. Windows
usually downloads `NetFx3` as a Feature on Demand.
This guest has Windows Update off and no network adapter.
Use `--netfx <path>` with a host path to the CAB or
its directory under `\sources\sxs` on a matching ISO.
If you also pass `--iso`, use the CAB from that ISO.
A mismatched build can cause `DISM` to return
`0x800f081f`.

Draugr checks the path before phase 0 and sends the
68 MB payload by SCP over loopback. This works even
before the vault phase adds credentials and reboots the
guest. Manual runs of `install-netfx3.ps1` can still
use `-Share` and `-SubDir`. Draugr asks you to locate
the payload because `Mount-DiskImage` needs elevation.
Without `--netfx`, the phase stays off. Draugr refuses
`--skip-netfx`.

The original checks covered the Bash flags and refusals,
PowerShell parsing, and conditions against a live
AppSandbox 0.1.8 daemon. A test checks that the CAB path
test comes before phase 0. Moving the block below phase 0
made that test fail. Those checks did not run the full
ISO install or guest phases.

Run provisioning from the project that names the
gateway. Phase 4 uses `DRAUGR_REQUIRES` and `dr-dep up`
to check trust, record claims, prevent cycles, and keep
idle dependencies running. If there is no gateway,
Draugr refuses phases that need network access. Phase 5
uses `vm.ps1 -Mode tunnel` to start the shipped supervisor.
It does not depend on a logon task or another checkout.

Start provisioning from a normal shell. The Bash
command starts the gateway there. PowerShell talks to
the daemon using the token in `host.json`. Those calls
do not need elevation. The original
`-AllowElevatedGateway` flag was for an elevated script
that started the mound itself.

##### 2b's own five decisions

- Guest installers run from `lib/forge/guest/`.
  `lib/forge/screen-access.ps1` and
  `lib/forge/vault-access.ps1` run on the host. They send
  the pinned MSI and the share password to the guest.
- Pass `--install-viewer` to install the TightVNC viewer
  on the host. It needs a UAC prompt. Without it,
  `lib/forge/screen.ps1` can leave the forward open for
  any viewer at `127.0.0.1:15900`.
- The vault phase needs a gateway with port `18445`
  and a host file named `draugr_vault_smb.pass`. The
  generator publishes that port only with a valid
  `--vault` path. Without the share or the password
  the phase reports the skip and does not reboot.
  A restart can free port 445 from the guest's
  `LanmanServer`.
- The screen phase uses an eight-byte VNC password.
  If `Get-Secret` cuts a long password, it warns and
  saves the same value it sends to the server.
- The guest scripts keep copies of
  `Add-ToMachinePath` so each script can run by itself.

The guest MCP server uses port `8765`. The tunnel
forwards `18765` to it. `provision.ps1` passes the
same port to the automation phase and manifest. The
Bash command has no `--mcp-port` flag.

Install AppSandbox, enable `VirtualMachinePlatform`,
and obtain a Windows ISO before provisioning. Enabling
the Windows feature requires a reboot. If an existing VM
has its own network access, provisioning reports the
network mode and refuses. Make the network change in
AppSandbox before you provision it.

Choose `-DiskGb` before you build children from the
disk. They inherit its capacity. The VHDX file grows
as you use it, and AppSandbox snapshots take no sizing
argument. The 512 GB default allows room for an engine,
a project, and a warm cache.

#### The one tension, stated rather than hidden

`dr-layer` can create the VM before you set
`DRAUGR_FORGE`. If AppSandbox is missing on the host,
the command reports that requirement and points to this
guide.

### Run-state dependencies, planned separately

Run `dr-up` in the game project to start missing
dependencies, then the agent's mound. Dependencies that
already run stay up. The [dependency guide](DEPENDENCIES.md)
describes the claims, optional lock, stop delay, and
trust checks.

Draugr core starts the gateway mound for link 2.
Forge checks the AppSandbox daemon, VM, tunnel, and
guest for links 1, 3, 4, and 5. It does this when the
project sets `DRAUGR_FORGE`.

A keeper session prevents `sbx` from stopping an idle
dependency. The 30-second delay came from a live test.
The gateway's own `post-up` hook also starts a keeper
for manual starts. Both keepers can run together.

---

## What runs where

The AppSandbox daemon runs on Windows. Draugr runs in
WSL and calls `powershell.exe` with Windows paths.
The reference client `asb.py` can run with Windows Python
and needs no extra packages.

Start the daemon with elevation. Once it is up,
normal shells can use its authenticated API.
The tunnel supervisor and gateway keeper run as
Windows processes. Draugr starts them through
PowerShell with `Start-Process -WindowStyle Hidden`.

---

## Considered and rejected

- ExHyperV has no CLI and uses GPL-3.0. Its Hyper-V
  role cannot take checkpoints of VMs with a GPU
  partition.
- Custom GPU-PV driver injection can break if the host
  GPU driver updates. AppSandbox supplies `gpuMode=1`.
- Running the agent or Claude Desktop computer use
  inside the guest would remove the mound boundary.
  The agent runs in the mound and accesses the VM
  through SSH.
- Putting the daemon bearer token in the mound would
  let the agent create and delete VMs on the host.
  Keep the token on the host.
- A `netsh portproxy` hop into WSL needs Windows
  administrator rights and a second connection.
  `DRAUGR_WIN_REACH` reaches Windows loopback directly.
- A guest firewall gives an administrator in the guest
  control over network access. A live NAT test showed
  that the administrator can turn it off.
- A separate project would duplicate the mound proxy,
  Git transfer, file transfer, network policy, and
  trust checks that Draugr already supplies.

---

## Open questions

Draugr uses disk layers to give each project
[its own Forge](#one-forge-per-project-which-the-layers-decided).
The [directory layout](#which-directories-exist-and-which-of-them-you-keep)
describes the generated gateway.

1. Choose which Epic account to use. A dedicated account has
   its own Fab library. See [Security](#security) for the risks
   of using an account with purchases or a payment method.
2. Track AppSandbox fixes before depending on newer behavior.
   The snapshot bug affects rollback, and AppSandbox determines
   when a fix ships.
3. Review whether `dr-layer` is clear as a public command name.
