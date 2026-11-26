# C and C++ mound kit

The v3 mixin in this directory installs GCC, Clang, LLD, Make, CMake, Ninja and
pkg-config from the base image's configured apt repositories. The Draugr mound
uses Docker Hardened Debian 13 (trixie), x86_64, with glibc 2.41. The two
repository hosts are explicitly allowed during installation. Package versions
follow the base image's Debian repositories.

## Create a mound

In a new project, run `dr-init`, copy this directory to `.draugr/kits/cpp`,
and set the following in `.draugr.conf`. Append the new path if you
already use other v3 mixins.

```bash
DRAUGR_KIT=".draugr/kit .draugr/kits/cpp"
```
Run these commands in the host shell.

```bash
dr-kit validate
dr-up
```

For an existing mound, append the mixin and use `dr-kit apply`.
See [Draugr kit configuration](../../docs/CONFIG.md#draugr_kit).

For a portable CMake project, run these inside the mound:

```bash
CC=gcc CXX=g++ cmake -S . -B build/gcc -G Ninja
cmake --build build/gcc
ctest --test-dir build/gcc --output-on-failure

CC=clang CXX=clang++ cmake -S . -B build/clang -G Ninja
cmake --build build/clang
ctest --test-dir build/clang --output-on-failure
```

These builds validate Linux binaries against the mound's system libraries.
For code shared with Unreal, set the C++ standard to match the project's UBT
target and compile the sources as part of the Unreal module as well. If
distributing a library to an Unreal module, rebuild it with the target's
toolchain and ABI settings, including its C++ standard library.

## Build a UE 5.8 project on Linux

Epic specifies its **v26 Clang 20.1.8 toolchain and bundled sysroot** for UE 5.8
and recommends Ubuntu 22.04 or Rocky Linux 8. Debian 13 is the measured mound
base and needs a build smoke test with the chosen engine and project.
[Epic Linux requirements](https://dev.epicgames.com/documentation/unreal-engine/linux-development-requirements-for-unreal-engine?application_version=5.8)

1. Sign in to Epic, accept the Unreal Engine terms and obtain the exact UE 5.8
   Linux build used for the project. For a source build, link GitHub and accept
   Epic's organization invitation. Keep the engine archive or source checkout
   and account credentials outside the shared kit.
   [Linux quickstart](https://dev.epicgames.com/documentation/unreal-engine/linux-development-quickstart-for-unreal-engine?application_version=5.8)
   [Epic source access](https://www.unrealengine.com/ue-on-github?lang=en-US)
2. Stage the archive or checkout locally and expose it through
   [DRAUGR_MOUNTS](../../docs/CONFIG.md#draugr_mounts). Extract or copy it to a
   writable Linux location with enough space for intermediates. For a
   precompiled engine run its
   `Engine/Build/BatchFiles/Linux/SetupToolchain.sh`. For a source checkout run
   `./Setup.sh` and follow Epic's source build procedure. If setup needs network
   access, use the actual denied hosts from `dr-policy --denied` to identify
   the required downloads.
   [Epic source build instructions](https://dev.epicgames.com/documentation/unreal-engine/building-unreal-engine-from-source?application_version=5.8)
3. As the mound's agent user, set `UE_ROOT` to the prepared engine directory
   and `PROJECT` to the absolute path of the `.uproject`. Use the target names
   declared by the project. Start with the Editor target, then build the Game
   target if the engine distribution and project support it.

   ```bash
   "$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGameEditor Linux Development "-Project=$PROJECT"
   "$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGame Linux Development "-Project=$PROJECT"
   ```

   UnrealBuildTool builds and links the project, including Unreal's generated
   code. Running the game or doing a cook/package check is a further test and
   depends on project assets, plugins and runtime support.
   [Epic build configurations](https://dev.epicgames.com/documentation/unreal-engine/compiling-game-projects-in-unreal-engine-using-cplusplus?application_version=5.8)

## Win64 client with a dedicated server

Use the basic mound for the day-to-day loop, Linux for the first Unreal
server build, and the Windows forge for the Win64 targets.

| Where | What to verify |
| --- | --- |
| Basic C/C++ mound | Build and test portable gameplay rules, simulation and serialization with CMake and CTest. Keep these sources usable by the Unreal module and keep replication, engine types and platform services in the Unreal-facing code. |
| Mound with UE 5.8 staged | Compile and link the actual Linux Server target with UnrealBuildTool. Cook and stage its server content, boot the dedicated server headlessly, and exercise any server-side tests supported by the project. |
| Windows host or forge VM | Build the Win64 Client target for changes that affect Windows, client code, Unreal modules or dependencies. Build Win64 Server too if it is a deployment target. For integration checks, cook and stage the client, connect it to the Linux server, and verify join, replication and gameplay. |

A standalone pass covers only the sources its tests compile. Unreal reflection
and generated code, target rules, plugins, and replication need an Unreal
build or runtime test. Run one Win64 client build and client-to-Linux-server
connection early to establish that the toolchain, plugin set and networking
work together. Then reserve the Windows environment for target-specific
checks and integration milestones. Use matching engine and project revisions
for the client and server, and test the server on its deployment distro before
shipping.

Epic's dedicated-server setup uses a C++ multiplayer project and a UE source
build. Define a Server target with `TargetType.Server` and a Client target
with `TargetType.Client`, using the project's actual target names. Stage a
prepared UE 5.8 source build when the project is ready for these checks.
[Epic dedicated server setup](https://dev.epicgames.com/documentation/unreal-engine/setting-up-dedicated-servers-in-unreal-engine?application_version=5.8)

```bash
"$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGameServer Linux Development "-Project=$PROJECT"
```

```powershell
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameClient Win64 Development "-Project=$env:PROJECT"
# Run this when Windows is also a server deployment target.
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameServer Win64 Development "-Project=$env:PROJECT"
```

These commands check compile and link. Cook and stage separately for the
Client and Server targets before running the packaged builds. For a
connection test across the mound or VM boundary, make the server's configured
game port reachable from the Windows client. With Unreal's default game
networking this normally means UDP 7777. Confirm the connection in the
server log and verify replicated state in the client.
[Epic client and server cook and test workflow](https://dev.epicgames.com/documentation/unreal-engine/setting-up-dedicated-servers-in-unreal-engine?application_version=5.8)


## Check Windows compatibility

Epic's supported desktop cross-compilation path is Windows to Linux. A
successful Unreal Linux build validates the Linux target. Windows-only code
paths, libraries, plugins and Windows packaging need their own validation.
[Epic cross-compilation support](https://dev.epicgames.com/documentation/unreal-engine/linux-development-requirements-for-unreal-engine?application_version=5.8)

For standalone code, an optional check is to compile representative translation
units with `clang --driver-mode=cl --target=x86_64-pc-windows-msvc /Zs` and the project's
Windows defines, include paths and language flags. For code using Windows or
MSVC headers, this needs a matching, separately provisioned Windows SDK and
MSVC headers. Review Microsoft's terms before staging those files on Linux.
This gives a Windows-target Clang diagnostic pass. It leaves MSVC diagnostics,
Unreal's Win64 build rules, and linking unverified.
[Clang command-line reference](https://clang.llvm.org/docs/UsersManual.html#clang-cl)
[Microsoft license terms](https://visualstudio.microsoft.com/license-terms/)

For a definitive Win64 answer without a VM, run the Unreal build on an existing
Windows machine with the same project revision, engine build and plugins.
Epic recommends Visual Studio 2026 for general UE 5.8 development. Use the
MSVC and Windows SDK versions accepted by the exact UE build. A command-line
build can run without opening the IDE. The machine owner handles any
Microsoft and Epic license or account prompts during setup.
[Epic Windows requirements](https://dev.epicgames.com/documentation/unreal-engine/hardware-and-software-specifications-for-unreal-engine?application_version=5.8)

```powershell
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameEditor Win64 Development "-Project=$env:PROJECT"
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGame Win64 Development "-Project=$env:PROJECT"
```
