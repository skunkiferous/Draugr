# C and C++ mound kit

A mixin adds tools to a mound kit. This v3 mixin installs GCC, Clang, LLD, Make, CMake, Ninja, and pkg-config.
It also installs the Clang sanitizer runtimes (`libclang-rt-dev`), so that Clang can link AddressSanitizer, UndefinedBehaviorSanitizer, and ThreadSanitizer builds. GCC brings its own sanitizer runtimes.
The mound uses Docker Hardened Debian 13 (trixie) on x86_64 with glibc 2.41.
The mixin allows access to the two hosts that supply the Debian packages during installation.
The base image's apt repositories determine the package versions.

## Create a mound

On the host, run `dr-init` in the new project. Copy this directory to `.draugr/kits/cpp`.
Set `DRAUGR_KIT` in `.draugr.conf`. If the project already uses v3 mixins, append the new path to the list.

```bash
DRAUGR_KIT=".draugr/kit .draugr/kits/cpp"
```
Run these commands in the host shell.

```bash
dr-kit validate
dr-up
```

If the mound already exists, append the mixin. Then run `dr-kit apply`.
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

These builds test the Linux binaries with the mound's system libraries.
If the code is shared with Unreal, use the C++ standard of the project's UnrealBuildTool (UBT) target.
Compile the sources as part of the Unreal module too.
If you distribute a library to the module, rebuild it with the target's toolchain and ABI settings.
An ABI defines how compiled code works with other binaries. Use the target's C++ standard library.

## Build a UE 5.8 project on Linux

Epic specifies the v26 Clang 20.1.8 toolchain and its bundled sysroot for UE 5.8.
A sysroot contains headers and libraries for the target system.
Epic recommends Ubuntu 22.04 or Rocky Linux 8.
Run a trial build with the chosen engine and project on the Debian 13 mound.
[Epic Linux requirements](https://dev.epicgames.com/documentation/unreal-engine/linux-development-requirements-for-unreal-engine?application_version=5.8)

1. Sign in to Epic. Accept the Unreal Engine terms. Get the exact UE 5.8 Linux build for the project.
   If you build from source, link your GitHub account. Then accept Epic's invitation to its GitHub organization.
   Keep the engine archive or source checkout and your credentials outside the shared kit.
   [Linux quickstart](https://dev.epicgames.com/documentation/unreal-engine/linux-development-quickstart-for-unreal-engine?application_version=5.8)
   [Epic source access](https://www.unrealengine.com/ue-on-github?lang=en-US)
2. On the host, place the engine archive or checkout in a local directory. Mount the directory with
   [`DRAUGR_MOUNTS`](../../docs/CONFIG.md#draugr_mounts).
   Extract the archive or copy the checkout to a writable Linux directory with room for temporary build files.
   If the engine is precompiled, run its `Engine/Build/BatchFiles/Linux/SetupToolchain.sh`.
   If you have a source checkout, run `./Setup.sh`. Then follow Epic's source build procedure.
   If setup needs network access, use `dr-policy --denied` to find the hosts it could not reach.
   [Epic source build instructions](https://dev.epicgames.com/documentation/unreal-engine/building-unreal-engine-from-source?application_version=5.8)
3. In the mound, as the agent user, set `UE_ROOT` to the prepared engine directory.
   Set `PROJECT` to the absolute path of the `.uproject` file. Use the target names that the project declares.
   Build the Editor target first. If the engine and project support the Game target, build it next.

   ```bash
   "$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGameEditor Linux Development "-Project=$PROJECT"
   "$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGame Linux Development "-Project=$PROJECT"
   ```

   UnrealBuildTool builds and links the project, including Unreal's generated
   code. To test further, run the game or prepare and package its assets.
   These tests depend on the project's assets, plugins, and runtime support.
   [Epic build configurations](https://dev.epicgames.com/documentation/unreal-engine/compiling-game-projects-in-unreal-engine-using-cplusplus?application_version=5.8)

## Win64 client with a dedicated server

Use the basic mound for daily C++ work. Use Linux for the first Unreal server build. Use the Windows forge for Win64 targets.

| Where | What to test |
| --- | --- |
| Basic C/C++ mound | Build and test portable gameplay rules, simulation, and serialization with CMake and CTest. Keep this code usable from the Unreal module. Keep replication, engine types, and platform services in the code that uses Unreal. |
| Mound with UE 5.8 installed | Compile and link the Linux Server target with UnrealBuildTool. Cook the content to prepare it for the target. Stage the content, then start the dedicated server without a graphical interface. Run any server tests that the project supports. |
| Windows host or forge VM | Build the Win64 Client target for changes to Windows code, client code, Unreal modules, or dependencies. If you deploy a Win64 Server, build that target too. For integration tests, cook and stage the client. Connect it to the Linux server. Test joining, replication, and gameplay. |

Standalone tests cover the sources they compile.
Test Unreal reflection, generated code, target rules, plugins, and replication with an Unreal build or a runtime test.
Build the Win64 client early. Connect it to the Linux server to test the toolchain, plugins, and network together.
Then use Windows for tests that need it. Use matching engine and project revisions for the client and server.
Test the server on the Linux distribution where you will deploy it.

Epic's dedicated server setup uses a C++ multiplayer project and a UE source build.
Define a Server target with `TargetType.Server`. Define a Client target with `TargetType.Client`.
Use the project's target names. When the project is ready, stage a prepared UE 5.8 source build.
[Epic dedicated server setup](https://dev.epicgames.com/documentation/unreal-engine/setting-up-dedicated-servers-in-unreal-engine?application_version=5.8)

```bash
"$UE_ROOT/Engine/Build/BatchFiles/Linux/Build.sh" MyGameServer Linux Development "-Project=$PROJECT"
```

```powershell
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameClient Win64 Development "-Project=$env:PROJECT"
# Run this when Windows is also a server deployment target.
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameServer Win64 Development "-Project=$env:PROJECT"
```

These commands test compilation and linking. Cook and stage the Client and Server targets separately before you run the packages.
If the client connects from outside the mound or VM, make the server's game port reachable from Windows.
Unreal uses UDP 7777 by default. Make sure that the server log records the connection.
Make sure that the client sees the state that the server sends.
[Epic client and server cook and test workflow](https://dev.epicgames.com/documentation/unreal-engine/setting-up-dedicated-servers-in-unreal-engine?application_version=5.8)

## Test Windows compatibility

Epic supports cross-compiling from Windows to Linux for desktop builds.
An Unreal Linux build tests the Linux target.
Test Windows-only code, libraries, plugins, and packaging on the Windows target.
[Epic cross-compilation support](https://dev.epicgames.com/documentation/unreal-engine/linux-development-requirements-for-unreal-engine?application_version=5.8)

For standalone code, you can compile selected source files with `clang --driver-mode=cl --target=x86_64-pc-windows-msvc /Zs`.
Pass the project's Windows defines, include paths, and language flags.
If the code uses Windows or MSVC headers, supply the matching Windows SDK and MSVC headers separately.
Read Microsoft's terms before you copy those files to Linux.
This command reports Clang diagnostics for the Windows target. It does not check MSVC diagnostics,
Unreal's Win64 build rules, or linking. A Windows build checks those.
[Clang command-line reference](https://clang.llvm.org/docs/UsersManual.html#clang-cl)
[Microsoft license terms](https://visualstudio.microsoft.com/license-terms/)

If you need to test Win64 without a VM, run the Unreal build on an existing Windows machine.
Use the same project revision, engine build, and plugins.
Epic recommends Visual Studio 2026 for UE 5.8 development.
Use the MSVC and Windows SDK versions that the specific UE build accepts.
Run the build from the command line if you want to keep the IDE closed.
Ask the machine owner to handle any Microsoft and Epic prompts during setup.
[Epic Windows requirements](https://dev.epicgames.com/documentation/unreal-engine/hardware-and-software-specifications-for-unreal-engine?application_version=5.8)

```powershell
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGameEditor Win64 Development "-Project=$env:PROJECT"
& "$env:UE_ROOT\Engine\Build\BatchFiles\Build.bat" MyGame Win64 Development "-Project=$env:PROJECT"
```
