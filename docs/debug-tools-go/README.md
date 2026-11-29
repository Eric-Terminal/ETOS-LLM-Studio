# ETOS LLM Studio 调试工具（Go 版）

这是面向电脑端精细化调试的 Go 版工具，启动后默认进入 Bubble Tea TUI，同时保留同源 WebUI。

## 为什么要有 Go 版

- 用户机器没有 Python 环境也能直接运行
- 单文件可执行程序，下载即用
- 可通过 GitHub Actions 自动跨平台编译并发布 Release

## 功能覆盖

- WebSocket 调试通道（推荐）
- HTTP 轮询调试通道（备用）
- OpenAI 兼容请求导入代理（`/v1/chat/completions`）
- Bonjour/mDNS 自动发现（服务类型 `_etos-debug._tcp`）
- Bubble Tea TUI：文件、提供商、MCP、会话、记忆、SQLite 统一操作
- 内置 Web GUI 控制台（同源 API，无 CORS）
- SQLite 调试 API：列出 chat/config/memory 数据库表、执行只读查询与受保护写入
- 与现有 iOS/watchOS 设备端协议兼容（命令字保持一致）

## 本地运行

```bash
cd docs/debug-tools-go
go run .
```

启动后会直接进入 TUI。按 `Tab` 切换模块，按 `r` 刷新当前模块，按 `Esc` 返回侧栏或取消输入，按 `Ctrl+C` 退出。所有输入表单都嵌在当前 TUI 内，不会清空原页面；在高屏终端里会保留上方上下文，在小屏终端里保持可取消和可滚动。

会话列表会显示提示词、世界书、标签与隔离等信息摘要；会话页按 `Enter` 进入气泡预览，`↑/↓` 选择消息气泡，再按 `Enter` 查看更多，`Esc` 会按层级返回。Provider 页支持 `a` 新增 Provider、`e` 编辑 Provider、Header Overrides 与独立代理、`m` 新增模型、`M` 选择并编辑已有模型参数。MCP 页复用现有 SQLite 调试能力，可按 `a` 新增 Streamable HTTP/SSE/OAuth 服务器、`e` 编辑 Endpoint/API Key/Header、`t` 切换是否加入聊天路由、`P` 选择缓存工具并设置启用状态与审批策略、`p` 直接编辑禁用工具与审批策略 JSON、`g` 设置全局 MCP 工具暴露开关、`x` 删除服务器。OAuth Payload JSON 至少需要 `tokenEndpoint`、`clientID`、`grantType`；HTTP/SSE 只保存 Bearer Key 与 Header，OAuth 只保存 OAuth Payload，避免切换传输类型后残留无关字段。SQLite 页的查询/写入表单支持 Parameters JSON、返回行数限制，写入时可显式允许无 WHERE 的 UPDATE/DELETE。

默认只监听一个端口：

- 调试服务: `7654`
- WebUI/API/HTTP 轮询: `http://电脑IP:7654`
- WebSocket: `ws://电脑IP:7654/ws`
- OpenAI 兼容导入代理: `http://电脑IP:7654/v1/chat/completions`
- Bonjour/mDNS: `_etos-debug._tcp`（发布同一个调试服务端口）

### Web GUI 控制台

启动后可直接打开：

```bash
http://127.0.0.1:7654/
```

GUI 主要功能：

- Finder 风格文件浏览（左侧目录树 + 中间目录列表 + 右侧预览区）、文本/JSON/图片预览、上传/下载/删除
- 提供商配置表单化编辑（Provider、API Key、Header Overrides、独立代理、模型类型、模态、能力、请求体覆盖、Override Parameters 与 Pricing），也保留 JSON 高级编辑入口
- 会话列表、会话元数据编辑、消息表单/JSON 双模式高级编辑
- 记忆列表编辑与重嵌入触发
- SQLite 表结构浏览、查询与写入 API
- OpenAI 捕获队列查看与保存/忽略
- 关键写操作默认二次确认（删除、覆盖保存、会话/记忆保存等）
- `/api/*` 错误响应统一带 `error_code`（如 `INVALID_ARGS`、`NOT_FOUND`、`TIMEOUT`、`DEVICE_DISCONNECTED`）

连接策略：

- 设备端会优先通过 Bonjour 自动发现电脑端服务并询问是否填入地址；仍可手动输入 IP。
- 设备端可优先走 WebSocket，若连接失败会自动回退 HTTP 轮询；两种模式共用 `7654` 端口。

### 自定义端口

```bash
go run . <port>
```

例如：

```bash
go run . 7654
```

### 调试日志开关

默认关闭详细日志，避免后台连接日志打乱 TUI。需要排查协议时可用环境变量开启：

```bash
ETOS_DEBUG_MODE=true go run .
```

## HTTP API

WebUI 和 TUI 共用同一组服务端能力。常用 SQLite API：

- `GET /api/app-config?query=...`：列出 `app_config` 配置键、类型、当前值、默认值与同步属性
- `POST /api/app-config/set`：参数 `key`、`value`，按配置原始类型写入单项设置
- `POST /api/providers/upsert`：按 `provider_id` 更新或按 `name` 新增 Provider，可写入 `base_url`、`api_key`、`api_format`、`header_overrides`、`proxy_configuration` 等字段
- `POST /api/providers/models/upsert`：按 `provider_id` 为指定 Provider 新增或更新模型，可写入 `model_name`、`display_name`、`kind`、`input_modalities`、`output_modalities`、`capabilities`、`request_body_override_mode`、`raw_request_body_json`、`override_parameters`、`request_body_controls` 与 `pricing`
- `POST /api/sqlite/tables`：参数 `database` 为 `chat`、`config` 或 `memory`，可选 `include_internal`、`include_create_sql`
- `POST /api/sqlite/query`：参数 `database`、`sql`，可选 `parameters`、`max_rows`
- `POST /api/sqlite/mutate`：参数 `database`、`sql`，可选 `parameters`、`allow_without_where`、`returning_max_rows`

SQLite 查询和写入的 `parameters` 必须是 JSON 数组；省略或传 `null` 均按 `[]` 处理。其他类型返回 HTTP 400 和 `INVALID_ARGS`，不会转发到设备。

写入 SQL 默认只允许 `INSERT/UPDATE/DELETE/REPLACE`，且 `UPDATE/DELETE` 必须带 `WHERE`，除非显式传入 `allow_without_where=true`。

### 文件传输与数据库

手表上对话消失时，在网页的「文件管理」打开 `ChatSessions`。如果看到 `DatabaseQuarantine`，点「导出隔离库 ZIP」，即可在电脑保存该目录内的原始库及其旁文件。排查模型配置时，对 `Config` 目录执行相同操作。工具只向设备发送列目录和下载命令，单个文件读取失败会显示其路径。

单文件可直接选中后点「下载到本机」。设备允许时会按原名下载所选文件；如果设备拒绝读取活动库的旁文件，网页可按你的选择改为下载主库快照，并以主库的文件名保存。

设备端的聊天、配置、记忆及向量数据库属于受管理文件。普通 `upload`、旧版 `upload_file`、`delete` 和 `mkdir` 不能覆盖或删除这些库及其 `-wal`、`-shm`、`-journal` 文件，也不能删除包含它们的父目录。名称大小写变体和现存硬链接别名同样受保护。数据库记录应通过 SQLite 调试接口修改；数据库文件整体替换须使用经过宿主协调的 `upload_all` / `upload_list` 或应用的快照恢复。旧式“`clear_documents` 后逐个 `upload_file`”不能用来恢复数据库；`clear_documents` 本身仍会清空应用数据，`upload_complete` 只是协议确认，不会将单文件上传转换为整体恢复。

下载受管理数据库时，设备端先在后台导出独立数据库文件，包含已提交的 WAL 数据并保留现有加密格式；向量数据库沿用现有明文格式。导出失败会返回错误，不会改为读取活动数据库原始字节。临时导出在发送数据前已读入内存并清理。不要另行下载 WAL、SHM 或 journal：直接请求会失败，`list_all` 和全量下载会将这些文件列入 `skipped_paths`。普通文件的传输方式不变。

`list` 的条目新增可选布尔字段 `isManagedDatabase` 和 `isDatabaseSidecar`；侧文件的两个字段均为 `true`。`download` 和全量下载的文件条目新增可选 `database_snapshot`，为 `true` 时表示内容来自数据库导出；`path` 仍为原请求路径，`size` 是实际返回字节数，可能与目录列表中的活动文件大小不同。现有客户端可以忽略新增字段。

全量上传只有在聊天、配置和记忆库通过业务迁移验证后才清理原目录；旧版 ChatSessions 下的辅助库也参与验证。验证使用当前版本的实际迁移逻辑和本次读取的加密密码，不启动后台维护，也不进入自动隔离/空库重建。迁移报错会关闭验证连接并回滚目录，包括撤回迁移新建的条目；回滚再次失败则保留恢复材料。提交开始后的断开仍等待迁移和回滚收尾，不能跳过验证。

每个数据库分别导出，目录下载不提供数据库之间、数据库与附件之间的统一时点。迁移验证不检查全部记录语义、跨库关系和向量内容，也不覆盖验证之后的启动或宿主刷新故障。文件访问目前不保证抵御校验后并发替换路径，进程中断恢复仍待完善；迁移失败回滚尚待运行验证。跨设备恢复前还需满足原有加密凭据与数据库版本要求，目录传输不能视为已经验证的整应用备份。

## 构建二进制

```bash
cd docs/debug-tools-go
go build -o etos-debug-server-go
```

当前 Charmbracelet TUI 依赖要求 Go 1.24.2 或更新版本；Release CI 会按 `go.mod` 自动安装对应 Go 版本。

## 回归测试

```bash
cd docs/debug-tools-go
go test ./...
```

当前已覆盖：

- 命令发送在无 WebSocket 时自动入队（HTTP 轮询回退路径）
- `sendCommandWithResponse` 的 request_id 关联、超时清理
- `/api/*` 错误码推断与 HTTP 状态码映射
- 典型接口参数校验（如文件读取缺少 path）
- app_config 设置接口参数校验与命令转发
- Provider 与模型 upsert 接口参数校验、命令转发，以及 TUI 模型高级编辑 payload 生成
- TUI 内嵌表单在多种终端尺寸下保留当前上下文，MCP 服务器 upsert、SSE Endpoint 推断与审批策略校验
- SQLite API 参数校验与命令转发

## Release 下载（CI）

仓库提供了 GitHub Actions 工作流：

- 文件：`.github/workflows/debug-tools-go-release.yml`
- 触发：推送 tag `debug-tools-go-v*`

示例：

```bash
git tag debug-tools-go-v0.1.0
git push origin debug-tools-go-v0.1.0
```

CI 会自动构建多平台压缩包并附加到 GitHub Release。
