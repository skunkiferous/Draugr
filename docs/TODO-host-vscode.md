# VS Code cleanup on the Windows host

These notes apply to VS Code on this Windows workstation.

The workstation had 64 installed extensions and 70 extension directories. The inventory came from
`code --list-extensions`, `%USERPROFILE%\.vscode\extensions`, and `%APPDATA%\Code\User\settings.json`.

Use these commands to list and remove extensions.

```
code --list-extensions --show-versions
code --uninstall-extension <publisher.name>
```

Edit `C:\Users\<you>\AppData\Roaming\Code\User\settings.json` to change the user configuration.

---

## 1. Python paths point at a project that no longer exists

```json
"python.autoComplete.extraPaths": ["C:\\UE4\\UnrealProjects\\CPPTest\\Intermediate\\PythonStub"],
"python.analysis.extraPaths":     ["C:\\UE4\\UnrealProjects\\CPPTest\\Intermediate\\PythonStub"]
```

- [ ] `C:\UE4\UnrealProjects\CPPTest\` no longer exists. The inventory found `AA_53_CPP`,
      `AS_53_CPP_LOC`, `DAW_Plugin`, `SurvivalGame`, `ThirdPartySounds`.
- [ ] None of those has an `Intermediate\PythonStub` either. The UE editor creates the stub after you enable the Python plugin for that project.
- [ ] Delete the old path or point `python.analysis.extraPaths` at a live
      project after its stub exists.
- [ ] Remove `python.autoComplete.extraPaths` in all cases. That is the legacy Jedi value, which
      `python.analysis.extraPaths` replaces under Pylance.

Pylance uses the stub to complete names from the `unreal` module.

## 2. Duplicate Lua language servers

- [ ] `sumneko.lua@3.19.1` and `tangzx.emmylua@0.9.41` are both installed.
- [ ] The two language servers can return completions and diagnostics for the same file.
- [ ] `settings.json` already selects one for formatting:
      `"[lua]": { "editor.defaultFormatter": "tangzx.emmylua" }`. Keep the language server you use. Uninstall the other.
- [ ] `pdesaulniers.vscode-teal@0.11.0` handles Teal, a typed form of Lua. Keep it if you still use Teal.

## 3. Codeium files and configuration

- [ ] `code --list-extensions` omits Codeium. The directory `codeium.codeium-1.48.2` remains.
- [ ] Remove these five unused keys from `settings.json` `codeium.enableConfig`, `codeium.snoozeTime`,
      `codeium.disableTabJump`, `codeium.detectProxy`, `codeium.languageServerStartupTimeout`.

## 4. Stale duplicate versions on disk

The inventory found 70 directories for 64 extensions. The following extensions each had two versions.

- [ ] `anthropic.claude-code`: 2.1.288 and 2.1.289
- [ ] `openai.chatgpt`: 26.930.31730 and 26.930.41038
- [ ] `openai.codex-audio`: 26.930.31730 and 26.930.41038
- [ ] `ms-toolsai.jupyter`: 2025.6.0 and 2025.9.1

Close VS Code before you delete the older directory of each pair.

## 5. Five overlapping CSV/TSV tools

- [ ] `ctenbrinke.vscode-tsv`, `mechatroner.rainbow-csv`, `janisdd.vscode-edit-csv`,
      `grapecity.gc-excelviewer`, `ms-toolsai.datawrangler`.
- [ ] Only `janisdd` has configuration values here. Its `csv-edit.*` keys control headers, quotes, and escapes.
- [ ] Keep the `"files.associations": { "*.mod": "csv" }` configuration.

## 6. Six AI assistants installed at once

- [ ] `anthropic.claude-code`, `saoudrizwan.claude-dev` (Cline), `openai.chatgpt`,
      `openai.codex-audio`, `doublebot.doublebot`, `lastmile-ai.vscode-aiconfig`.
- [ ] `"chat.disableAIFeatures": true` is already set, so the built-in one is off.
- [ ] Keep the assistants you use. Each one runs a background process and can offer completions.

## 7. Unused language extensions

Remove these extensions if your projects do not use them.

- [ ] Java (5): `redhat.java`, `vscjava.vscode-java-pack`, `vscjava.vscode-gradle`,
      `vscjava.vscode-java-debug`, `vscjava.vscode-java-dependency`
- [ ] .NET/C# (3): `ms-dotnettools.csharp`, `ms-dotnettools.csdevkit`,
      `ms-dotnettools.vscode-dotnet-runtime`. Keep `csharp` if you edit UnrealBuildTool, which uses C#.
- [ ] `ms-vscode.cmake-tools`: Unreal Engine uses UnrealBuildTool. Keep CMake Tools if another project needs it.

## 8. Workspace trust

- [ ] `"security.workspace.trust.untrustedFiles": "open"` opens files from untrusted folders with no
      trust prompt. Review whether you want that behavior.

---

## Extensions installed in the Forge base VM

The base VM uses four extensions.

| extension | for |
|---|---|
| `ms-vscode.cpptools` | C/C++ without the CMake Tools dependency of the pack |
| `ms-python.python` | Python. Pylance and debugpy come as dependencies |
| `tangzx.emmylua` | Lua (matching the formatter choice of the host) |
| `mechatroner.rainbow-csv` | TSV colors, alignment, RBQL |

Add `janisdd.vscode-edit-csv` if you want the TSV *table editor*.

Install `hazelight.unreal-angelscript` per project. The base omits the C++ extension pack,
GitHub Copilot, and GitLens. The kit denies `**.githubcopilot.com`.

Use the built-in `json-language-features` and the guest's `jq` for JSON. The kit denies
`json.schemastore.org`. Set
`"json.schemaDownload.enable": false` in the VM, so that it stops its retries and errors.
