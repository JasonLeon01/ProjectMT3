# ProjectMT3 构建与部署

`Package Game` 在推送 `vX.Y.Z`、`X.Y.Z` 标签或手动运行时调用 `Package Server`。也可以从 Actions 单独手动运行 `Package Server`，选择 `main` 或版本标签。**上述入口只要构建并上传了服务端包，就会立即部署该版本**，无需等待客户端构建。单个平台打包、Windows Standalone 和普通分支推送不会部署游戏服务端。

## Windows Standalone 自动同步到 SVN

在 [Settings → Environments](https://github.com/JasonLeon01/ProjectMT3/settings/environments) 新建 `SVN` 环境。将部署分支限制为 `main`，在 **Environment secrets** 中添加以下三项。游戏服务端继续使用独立的 `WebGL` 环境。

| Secret | 填写内容 |
| --- | --- |
| `SVN_SSH_TARGET` | `ludork@公网域名或IP`，SSH 端口 22。用 `ssh -G lcloud` 查看实际的 `user` 和 `hostname`。不要填本机别名、`svn://` 地址或路径。 |
| `SVN_SSH_KEY` | 该账号可用的无口令部署私钥，保留首尾行和换行。对应公钥需要已获服务器授权。 |
| `SVN_KNOWN_HOSTS` | 与上述主机匹配、已核实的 SSH 主机公钥整行，例如 `svn.example.com ssh-ed25519 AAAA…`。可用 `ssh-keygen -F 主机名` 查看本机已信任的记录。 |

GitHub Actions 通过 SSH 上传原始 ZIP 和构建信息，调用服务器的 `~/update-projectmt3.sh apply`。服务器在 `/etc/svn-artifact-sync/config.json` 中配置仓库地址，使用本机保存的 `robot` 凭据更新 `trunk/ProjectMT3`。GitHub 无需配置 SVN URL、SVN 账号或密码。

### 分片上传与断点续传

发布任务限时 360 分钟。Runner 将 ZIP 按 2 MiB 切分，最多同时用 8 条独立 SSH 连接上传。每片最多尝试 4 次，单次限时 15 分钟。上传期间每 30 秒显示服务器已接收的字节数、百分比、已校验分片数、本次平均速度和预计剩余时间。

上传中断时，在 Actions 中重跑失败的 `Publish Windows Standalone to SVN` 任务即可。Runner 会重新下载原始 ZIP，再校验服务器缓存，只补传缺失或损坏的分片。续传要求原构建仍符合下方发布条件。重新构建生成的 ZIP 若摘要不同，会单独上传。

分片缓存在服务器 `~/svn-artifact-sync/ProjectMT3-uploads/<ZIP 的 SHA-256>/` 下。每片和合并后的整包都通过 SHA-256 校验后才会交给 SVN。确认发布成功后清除分片，失败时保留，下次上传时清理超过 7 天的旧缓存。

### 自动触发与防回写

- `main` 收到推送时，按最新提交的标题和正文匹配 `SVN`，忽略大小写。命中时跳过自动构建，发布工作流也独立检查同一提交，避免 SVN 回传后再次写回。普通提交仍遵守构建工作流的路径过滤规则。
- `Build Windows Standalone` 成功结束后，`Publish Windows Standalone to SVN` 只接受当前 `main` 最近一次构建。Runner 校验运行编号、重试次数和产物 SHA-256，服务器再次核验并返回 SVN 版本号。已发布的相同产物不会重复提交。
- 在 Actions 手动运行 `Build Windows Standalone` 可以为含 `SVN` 的提交生成产物，仍会跳过自动发布。只有明确手动运行 `Publish Windows Standalone to SVN` 才能发布此类产物。若分支已前进或产物过期，请先重新构建。
- **发布会替换目录内容，删除构建包中不存在的文件，并排除根目录的 `EditorCache`。** 有待合入 `main` 的 PR 时会停止。当前服务器未配置 SVN 回传进度检查，直接在 SVN 修改的内容需先回传合入 GitHub，避免被覆盖。可用 `ssh lcloud '~/update-projectmt3.sh check'` 做不提交的预检。

## 客户端构建工具

客户端打包和 Windows Standalone 只使用 Ludork 主分支 [Export BuildTools](https://github.com/JasonLeon01/Ludork/actions/workflows/export-buildtools.yml) 发布的工具包。CI 分别选择 Windows x64 和 macOS ARM64 最近一次平台任务成功且产物未过期的归档。`Package Game` 会固定所选提交、运行和产物编号，供各平台复用。

## 移动端性能监视

`Package Game` 和单独运行的 Android、HarmonyOS、iOS 打包任务使用相同规则。普通版本标签（如 `1.2.3`）和手动选择 `main` 时启用 Ludork 性能监视，带 `v` 前缀的标签（如 `v1.2.3`）关闭监视。CI 在发布前检查包内的原生程序，并将结果写入 `build-info.json` 的 `performance_monitor` 字段。编辑器通过 `Main.proj` 中的 `projectId` 匹配设备上的游戏。

## WebGL 的 H5Mota 接入

单独运行 `Package WebGL` 或从 `Package Game` 调用时，预检和打包都会启用 `--enable-h5mota-api`。平台登记的游戏名应与 `Scripts/Entry.lua` 中的 `APP_NAME` 一致，当前为 `ProjectMT3`。部署时保留小写的 `main.js`、`project/floors.min.js` 和带哈希的 `Main.*` 文件。

通关事件调用 `GlobalFunctions.Scene.GameClear`，等 `Finished` 分支再返回标题。可复用 `Data/Blueprints/Actors/BP_Actor_GameClear.json`。目前 `Scripts/Source/Configs/H5MotaBoards.lua` 只配置了「生命榜」，提交的 `ending` 固定为 `生命榜`，`hp` 取结算时当前角色的剩余生命值。玩家确认后才会提交，取消或跳过不会提交成绩。

本地测试启用 API 的包时应拦截或模拟 H5Mota 请求，避免产生真实的开局统计和成绩。

## Windows Standalone 的 MCP 配置

`Build Windows Standalone` 从所选 BuildTools 对应提交的 `Editor/AgentTemplates/` 读取项目指南、任务提示词和客户端模板。解压后，在 `ProjectMT3/Main.proj` 所在目录运行 `.\MCP\Setup.ps1`，即可为 Codex 和 Claude Code 创建本机只读配置。已有配置会保留，合并方法见 [MCP 使用说明](standalone-mcp/README.md)。

## GitHub 配置

在 **Settings → Secrets and variables → Actions** 配置仓库 Secrets。

| 名称 | 用途 |
| --- | --- |
| `LUDORK_SERVER_URL` | 客户端访问的游戏服务地址，格式为 `https://域名` 或 `http(s)://主机:端口`。不要附加项目名或 API 路径。使用 HTTPS 时必须配置匹配域名的证书和 WebSocket 转发。 |
| `LUDORK_SERVER_KEY` | 客户端和服务端共用的项目密钥，使用不含空格的可见 ASCII 字符。单独更新服务端时保留该值，以免旧客户端无法连接。 |
| `LUDORK_SERVER_ADMIN_PASSWORD` | 独立的高强度后台管理密码。服务端包包含密钥哈希、密码盐和密码哈希。 |
| `LUDORK_SERVER_PORT` | 游戏服务内部端口，当前使用 `6666`。修改时同步调整反向代理。 |
| `LUDORK_SERVER_MANAGEMENT_PORT` | 独立管理后台端口，当前使用 `3333`。 |

在 **Settings → Environments → webgl** 配置以下环境 Secrets。仓库之间的同名环境不会共享 Secret。将该环境的部署来源限制为受信任的主分支和版本标签。

| 名称 | 用途 |
| --- | --- |
| `WEBGL_SSH_TARGET_SERVER` | `user@host:directory`，目录为 SSH 用户家目录下的单层目录名。首次部署后保持不变。 |
| `WEBGL_SSH_KEY` | 该账号用于非交互部署的 SSH 私钥，保留完整多行格式。 |
| `WEBGL_KNOWN_HOSTS` | 与目标主机名匹配、已核实的 SSH 主机公钥行。 |

## 运行与恢复

部署使用 Linux 用户级 systemd、Node.js 24+、npm、tar 和 flock。SSH 用户须有可用的用户服务管理器并已启用 linger。安装程序会查找 `~/.local/bin` 下的 Node.js 与 npm。

每次只部署当前运行上传的服务端包。先在私有目录解包、安装生产依赖并检查端口，再停服、保留 `data/`、替换程序并启动 `projectmt3-server.service`。成功时验证游戏健康接口、后台首页、后台代理和进程归属。启动失败会尝试恢复上一版程序，已写入的数据保持原样。若回滚未完成，先检查 `~/.projectmt3-server.previous` 和日志，再决定恢复方式。

```sh
systemctl --user status projectmt3-server.service
journalctl --user -u projectmt3-server.service -n 80
curl -fsS http://127.0.0.1:6666/api/v1/health
```

游戏代理使用 `/api/v1/health` 和 `/api/v1/net`，后者需要支持 WebSocket 升级。管理页面从管理端口的根路径访问。源码工程 Play 使用本机服务，游戏和管理端口分别为 `6666` 和 `3333`。
