# Forge VM disks

The Forge disk holds the installed toolchain, caches, and guest settings. The AppSandbox snapshot
bug leaves new work on the old branch. A new snapshot uses the first baseline and starts an empty
branch from it. [AppSandbox snapshot analysis](FORGE.md#it-has-a-bug-that-decides-the-design)

To preserve the current disk, flatten its chain into one VHDX file. A flat file contains the
data from all its parent disks. You can archive that file on a different volume or use a copy
to register a VM. These manual procedures run in an elevated PowerShell on the Windows host.

---
## How AppSandbox stores a VM

AppSandbox records each VM in a block in `%ProgramData%\AppSandbox\vms.cfg`. It reads the file at
startup and rewrites it when the configuration changes. To import a disk, add its block by hand.
The UI and API have no import command.
```ini
[VM]
Name=Forge
OsType=Windows
ImagePath=C:\path\to\Win11.iso
VhdxPath=C:\ProgramData\AppSandbox\Forge\snapshots\branch_<guid>.vhdx
RamMB=16384
HddGB=256
CpuCores=8
GpuMode=1
GpuName=Default GPU
NetworkMode=0
AdminUser=<guest user>
SshEnabled=1
SshPort=57349
InstallComplete=1
```

AppSandbox accepts the path in `VhdxPath`, including a disk on another volume. It uses
`ImagePath` for the install ISO. Set `InstallComplete=1` to skip the Windows install prompt.

### The VM folder comes from the disk path

`get_vm_disk_root` in `src/backend_win/asb_core.c` removes the file name from `VhdxPath`.
For a `branch_*` or `snapshot_*` file, it also removes the trailing `\snapshots` directory.

| File | Location |
|---|---|
| `vm_state.json` | Beside the disk file. It holds `{"installComplete":1}`. |
| `snapshots\tree.dat` | The snapshot tree in the VM folder. |
| `snapshots\*.vhdx` | The chain in the VM folder. |
| `language.json`, `display_settings.json` | The VM's UI files in the VM folder. |

> Keep each archive outside the folder of any VM that points to it. When you delete a VM,
> `asb_vm_delete` calls `remove_dir_recursive` on its folder. It only guards against a drive
> root. A VM at `D:\Archive\base.vhdx` can therefore lose all of `D:\Archive\` when you delete it.

### Disk chain observed after the snapshot bug

The project measured this chain after the snapshot bug occurred three times.

| file | size | what it holds |
|---|---|---|
| `disk.vhdx` | 65.5 GB | the original base |
| `snapshots\snapshot_<a>.vhdx` | 0 bytes | a "snapshot", empty |
| `snapshots\snapshot_<b>.vhdx` | 0 bytes | the same |
| `snapshots\snapshot_<c>.vhdx` | 0 bytes | the same |
| `snapshots\branch_<x>.vhdx` | 67.4 GB | the installed tools and the work |

Use `tree.dat` to identify each branch. Read `VhdxPath` in `vms.cfg` to see which branch
the VM boots.

---
## 1. Flatten the current disk into a standalone base

`Convert-VHD` reads a differencing disk and its parents. A differencing disk stores changes
to its parent. The command writes one file and leaves the source chain intact.

Stop the VM before you copy it. A running VM locks the source disk. Open an elevated
PowerShell. If Hyper-V lacks elevation, it reports "You do not have the required permission"
even when `vmms` runs. Write the archive to a separate volume from the source.

To practice, use a disposable directory at `D:\vhdtest`. The last command removes it.
```powershell
New-VHD -Path D:\vhdtest\parent.vhdx -SizeBytes 1GB -Dynamic
New-VHD -Path D:\vhdtest\child.vhdx -ParentPath D:\vhdtest\parent.vhdx -Differencing
Convert-VHD -Path D:\vhdtest\child.vhdx -DestinationPath D:\vhdtest\flat.vhdx -VHDType Dynamic
Get-VHD D:\vhdtest\flat.vhdx | Select-Object VhdType,ParentPath   # ParentPath must be empty
Remove-Item D:\vhdtest -Recurse
```

For the real copy, get the source path from `VhdxPath` in `vms.cfg`.
```powershell
New-Item -ItemType Directory D:\AppSandbox-archive -Force
Convert-VHD -Path 'C:\ProgramData\AppSandbox\Forge\snapshots\branch_<guid>.vhdx' `
            -DestinationPath 'D:\AppSandbox-archive\forge-base-<date>.vhdx' -VHDType Dynamic
Get-VHD 'D:\AppSandbox-archive\forge-base-<date>.vhdx' |
    Select-Object VhdType,ParentPath,FileSize
```

Make sure that `ParentPath` is empty. The standalone file contains the used blocks from the
whole chain. You can use that file alone to restore the VM.

In one test, a 65.5 GB base under a 69.8 GB branch produced a 107.7 GiB disk.
It took 10 minutes and 48 seconds, about 170 MB/s between NVMe volumes. The progress percentage
lagged the write. Use volume throughput to plan the wait.

Keep the old chain until the VM boots from the new disk.

---
## 2. Turn a disk into a VM

Copy the disk into the new VM's own folder. Keep the archive in a place that no VM uses.
```text
D:\AppSandbox-archive\forge-base-<date>.vhdx   <- yours; nothing points here
D:\AppSandbox\Forge-Flat\disk.vhdx             <- a copy; AppSandbox owns this folder
D:\AppSandbox\Forge-Flat\vm_state.json         <- {"installComplete":1}
```

Close AppSandbox and its daemon before you edit `vms.cfg`. AppSandbox can overwrite changes
while it runs. Copy the original VM block.
```ini
[VM]
Name=Forge-Flat
OsType=Windows
ImagePath=C:\path\to\Win11.iso
VhdxPath=D:\AppSandbox\Forge-Flat\disk.vhdx
RamMB=16384
HddGB=256
CpuCores=8
GpuMode=1
GpuName=Default GPU
NetworkMode=0
AdminUser=<guest user>
SshEnabled=1
SshPort=57350
InstallComplete=1
```

- Give `Name` a new value.
- Set `VhdxPath` to the new VM's copy.
- Give `SshPort` a port that the other VMs do not use.

Keep the original `GpuMode`, `GpuName`, and `NetworkMode` values. `NetworkMode=0` leaves the
Forge VM without a network adapter. It uses the gateway for network access.
[Forge network](FORGE.md#network-no-adapter-and-egress-through-a-gateway)

Save `vms.cfg` as UTF-8. Start AppSandbox and make sure that the new VM appears in the list.
AppSandbox creates a `snapshots\` directory beside the disk on the first load.

### Or repoint the VM you already have

To reuse a VM, change `VhdxPath` in its existing block. Place `vm_state.json` beside the flat
disk. The VM keeps its name and SSH port. It boots from a standalone disk, so the snapshot
bug cannot orphan work in a parent chain. Later VM deletion removes the new folder.

---
## How often this has to be repeated

Create a new base when you install something that the last archive lacks.
`Convert-VHD` merges the entire chain on each run. Its cost depends on the size of the disk.
[What belongs on the base image](FORGE.md#what-the-base-image-must-contain)
| what the guest holds | protected by | on the disk? |
|---|---|---|
| the engine, the compiler, the toolchain, MSYS2, the screen server | **this flatten**: you must *install* them, not copy them | yes, and that is the full purpose |
| the own settings of the guest, autologin, tunnel key, mapped drives | this flatten | yes |
| project source and assets | **git**, pushed to the host | no |
| Fab / vault assets | **the vault**, mounted read-only over SMB | no |
| derived data, shader and DDC caches | nothing: you can build them again | yes, but disposable |

Make a new flat base after an engine upgrade, a new Visual Studio workload, or a Windows
update that you want to keep. Keep project files in Git and shared assets in the vault.
Use the archive for changes that you would have to install again by hand.

### Plan the time for a disk copy

- Run the conversion in an elevated shell while the VM is stopped. Read `Get-VHD` after it finishes.
- To duplicate an existing flat archive, use `robocopy /j` or `Copy-Item`. These copy one file.
- To keep using the flat disk, repoint the VM. The next flatten then reads one file.
  [Repoint the VM](#or-repoint-the-vm-you-already-have)

AppSandbox does not expose its VMs to Hyper-V backup tools. The project did not test incremental
backup through Hyper-V changed-block tracking. Managing an AppSandbox disk directly through Hyper-V
can damage it.

## Rules that keep this safe

- Keep each archive outside the folder of any VM. Deleting a VM removes its folder and all its contents.
- Give each VM its own VHDX. Two blocks can otherwise boot the same disk.
- Close AppSandbox and its daemon before you edit `vms.cfg`.
- Mount a chain with `Mount-VHD -NoDriveLetter`. Use `Add-PartitionAccessPath -AccessPath <empty dir>`
  to reach the files. A parent and its differencing child share a volume identity, so Windows can
  try to reuse the parent's drive letter. In a test, Explorer froze and reported
  `E:\ is not accessible. The parameter is incorrect.`
- Keep the previous chain until the VM boots from the new disk.

## Registering the disk as a template

AppSandbox accepts `[Template]` blocks with a `VhdxPath`. A VM created from one uses a
differencing disk. This workflow expects an image prepared with Sysprep. AppSandbox boots
it in audit mode and runs `sysprep /generalize /oobe /shutdown`. Its descendants then run
Windows mini-setup. The project did not test this with an existing configured disk.
If you test it, use a disposable VM in a separate data directory.

## Measured

| finding |
|---|
| `vms.cfg` takes `VhdxPath` exactly as written. The UI and the API have no import |
| The folder of the VM comes from the disk path, and `asb_vm_delete` removes it with all its contents |
| AppSandbox reads `vm_state.json` from beside the disk file, not from the derived folder |
| The Hyper-V cmdlets are present and `vmms` runs, but each one needs elevation |
| Three snapshots of a real forge VM were 0 bytes. The branch held all 67.4 GB |
| A 135 GB chain became one 107.7 GiB dynamic VHDX with an empty `ParentPath`. The write took 10 m 48 s (~170 MB/s). The progress percentage of `Convert-VHD` showed much less progress than the real progress |
| A copy of that 107.7 GiB base **within one volume** (D: to D:) took **29.8 min**, about 60 MB/s. That is a third of the rate of the cross-volume `Convert-VHD` that made it, because one disk serves both the read and the write. Plan a same-volume copy at about three times a cross-volume one |
| The repoint works: the VM moved onto the flat disk, and booted in 30 s, with `vms.cfg` rewritten in place. The layer mechanism now does that job, and `dr-layer new` gives a VM a disk with no chain |
