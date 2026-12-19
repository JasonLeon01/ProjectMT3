# 在 Windows Standalone 工程中使用 Ludork MCP

解压后，用 Ludork 打开工程根目录的 `Main.proj`。根目录的 `AGENTS.md` 列出了地图、蓝图、UI 等任务的提示词，Claude Code 通过 `CLAUDE.md` 引用同一份指南。

## 连接 Codex 和 Claude Code

在 `Main.proj` 所在目录打开 PowerShell，运行以下命令。默认使用 `C:\Program Files\Ludork\Ludork.exe`。

```powershell
.\MCP\Setup.ps1
```

如果编辑器安装在其他位置，指定实际的可执行文件路径。

```powershell
.\MCP\Setup.ps1 -EditorPath 'D:\Tools\Ludork\Ludork.exe'
```

脚本只创建缺失的配置文件。如果已有配置或需要手动安装，请从解压后的模板合并 `ludork` 条目，保留其他服务。

| 客户端 | 模板 | 本地配置 |
| --- | --- | --- |
| Codex | `MCP/CodexConfig.toml.template` | `.codex/config.toml` |
| Claude Code | `MCP/ClaudeMcp.json.template` | `.mcp.json` |

手动合并时，将 `@LUDORK_EDITOR@` 和 `@LUDORK_PROJECT@` 分别替换为本机编辑器和 `Main.proj` 的绝对路径，路径分隔符可用 `/`。移动工程或编辑器后，更新两个文件中的路径并重新连接。

在客户端打开工程根目录，按提示确认项目和服务器。连接默认只读。可以让助手调用 `ludork_capabilities` 和 `ludork_project_status`，确认连接的是当前工程。编辑、运行等额外权限由你按需开启。
