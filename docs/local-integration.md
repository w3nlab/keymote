# Keymote AI 团队本机验收

## P6 多项目试用

在仓库根目录运行 `make preview-projects`，首次准备依赖用 `make server-install`。预览会打开独立 SwiftUI 窗口并连接临时服务。先用「电商系统 → 资产权限」核对团队权限，再到「品牌运营」创建无代码任务。详见[操作步骤、验收和限制](p6-local.md)。常规 App 连接新版服务后，在「AI 团队 → 全局管理 → 服务端」管理连接。旧服务保留「AI 团队 → 服务端」。

日常服务的 `demo` 项目通过「新建任务 → 开发团队 → 版本页源码 → 创建候选提交」运行版本演练。`make smoke-demo` 用临时服务自动验证。下文保留旧协议的独立复现步骤。

## P1–P5 验收记录

2026-12-23 · macOS 27.3 arm64 · Swift 6.4.4 · Python 3.11.16 · uv 0.14.0 · Git 2.54.0 · Go 1.27.5

**本轮范围**　在这台 Mac 上运行 Agent Server、原生 Swift 客户端代码和 Telegram 网关。测试使用临时数据库、独立 Git 仓库与回环端口。保留 VPS 模板。未连接实际 VPS、外部 IM 或付费模型，未提交业务改动、安装系统服务或发布生产版本。

### 兼容项目演练

1. 首次安装需要 Python 3.11 至 3.13、Git 和 uv。在仓库根目录运行 `make server-install`、`make build-client`。本机已完成这两步。
2. 运行 `KEYMOTE_PROJECT=v1-example KEYMOTE_STATE="$PWD/apps/server/.state/v1-example" KEYMOTE_PORT=8766 make server-rehearsal` 并保持终端开启。等待服务就绪，打开 `apps/client/dist/Keymote.app`。在设置窗口按 ⌘7，进入「AI 团队 → 服务端」。填入 `http://127.0.0.1:8766` 和首次启动生成的 `apps/server/.state/v1-example/token` 文件内容，点击「测试并连接」。
3. 在「工作台」新建“检查版本页面”。如果已配置助手及语音转写，在没有选中文本的情况下使用助手模式说“让开发团队检查版本页面”。普通听写会保留文字。试用文字入口无需开启麦克风。
4. 在「任务」查看规划、分支、两次提交、独立审核及失败后返工。此模式始终使用固定版本页，输入不会写入业务项目。
5. 在「审批」打开浏览器预览，核对页面显示 `Build version: 1.0`、提交与摘要。可以拒绝，或确认批准本地演练版本。批准后仅切换 `apps/server/.state/v1-example/rehearsal/current.html`，待审批链接随即失效。
6. 重新打开客户端可查看任务。停机用 Ctrl+C。「停用并清除连接」清除本机凭据和任务缓存，服务端保留历史记录。自动验收的临时服务均会在测试后关闭。

只需要生成方案时，可改用 `make server-local-model` 调用 Mac 本机模型，或用 `make server-crew` 运行固定离线规划。两者的 plan 模式都不会改代码。需要切换服务时先停止当前实例。工作流、环境及权限详见[服务端说明](../apps/server/README.md)。

## 已通过的验收

| 阶段 | 命令与证据 | 覆盖结果 |
|---|---|---|
| P1 服务 | `make server-install`、`make test-server`、`make smoke-server` | 锁定安装、curl 原生 AG-UI、单任务与全局 SSE、同一请求只执行一次、双订阅、断开补发、鉴权、文件锁与数据库恢复 |
| P1 真实规划 | `make smoke-local-model` | Apple Foundation Models → 单 Agent CrewAI → Swift。一次记录有 7 段文本，从首段到结束 1.172 秒。接收端在任务完成前看到输出 |
| P1 代理 | `make smoke-proxy` | Nginx 1.31.11 载入两个 location 模板并通过语法检查。回环 HTTPS 验证临时证书，5 个增量跨 0.49 秒到达，首段到达时状态仍为 planning。/ag-ui 未透出，GET /telegram 被拒绝 |
| P2 客户端 | `make test`、`make build-client`、`codesign --verify --deep --strict apps/client/dist/Keymote.app` | 应用构建与本机签名有效。原有 ⌘1 至 ⌘6 保留。中文四个子页面通过 SwiftUI 离屏渲染检查 |
| P2 任务交互 | `make smoke-client`、`make smoke-client-faults` | 走遥控器按下与结束处理路径，识别和输入目标使用替身。提交响应丢失后沿用原键，重建客户端恢复缓存，工具结果回传重试两次只打开一次任务 |
| P3 编码与审核 | `make smoke-cli`、[流水线用例](../apps/server/tests/test_pipeline.py) | 两种 CLI 分别实测跨进程续接。交换编码与审核角色，各自通过首次成功、返工成功、连续打回停止，合计六组。检查候选提交数、审核隔离、测试证据和预算，均无发布 |
| P4 Telegram | `make test-gateway`、`go vet ./...`、`go test -race ./...`、`make smoke-gateway` | 后两个 Go 命令在 apps/im-gateway 运行。校验回调密钥、时效、机器人、群、用户与话题，重复回调仅一项任务，支持编号查询、限流退避、失败记录及回滚通知 |
| P4 双向同步 | `make smoke-cross`、`make smoke-reverse` | Mac 发起后由模拟 Telegram 审批。反向从模拟群重复提交，网关退出，Mac 审批，新网关从已确认游标补发一次完成通知 |
| P5 审批与恢复 | `make smoke-approval`、`make smoke-restart` | Swift 根据预览链接实际读取页面再发起演练审批。预览后强制中断临时进程，离线时本机动作仍能分流，重启后原任务与审核记录不变，只有一份发布回执 |
| P5 回滚与备份 | `make smoke-restore`、[发布用例](../apps/server/tests/test_pipeline.py) | 首次启动生成私有令牌，两个版本停机备份后原路径还原，数据库完整，原幂等键和分支可复核。回滚命令恢复上一版本。另以故障注入验证自动回滚与丢失回执的处理 |

### 一次可追溯的跨端演练

[脱敏任务时间线](contracts/rehearsal-trace.json)来自 `make smoke-cross` 在 08:41 UTC 的一次运行。该轮由测试代码模拟授权人决定。不同轮次重新生成 ID。临时仓库、会话和链接不再有效。

| 时间 UTC | 任务 #e41aeba6 | 证据 |
|---|---|---|
| 08:41:49.743 | 从 Swift 语音路径进入队列 | 基线 c92a0c0b，独立分支 keymote/e41aeba6… |
| 08:41:49.979 | 审核第一次提交 576cd7a2 | 版本检查退出码 1，反馈缺少版本号 |
| 08:41:50.083 | 返工后再次审核 ac7d2272 | 审核会话已更换，版本检查退出码 0 |
| 08:41:50.120 | 等待审批 | 演练 HTML 共 92 字节，SHA-256 以 70c60ed19956 开头 |
| 08:41:50.122 | 模拟 Telegram 用户 42 批准 | 绑定 local-rehearsal、提交与产物摘要 |
| 08:41:50.180 | 完成 | 发布 ID 87fd8d04…，健康检查通过，构建、批准与回执的摘要一致 |

### 故障覆盖与断点

- [服务端用例](../apps/server/tests/test_server.py)验证模型失败、超时后队列继续、凭据轮换、跨项目拒绝、工具离线过期、执行配置与权限变化。限制临时 SQLite 最大页数触发真实空间不足，返回 507，无半条任务或孤立事件。解除限制后可使用原请求标识重试。
- [审批与执行用例](../apps/server/tests/test_pipeline.py)验证越权、过期、拒绝、撤销、产物替换、工作树变动、命令取消与输出上限。Mac 和网关并发批准只接受一次。发布确认丢失时，重启会核对文件与回执。确认成功或健康检查失败后已回滚时恢复对应结果。回执缺失、字段错误、跳转链接或内容不一致时转人工核查。
- [Swift 用例](../apps/client/Tests/SriVibeTests/TeamTests.swift)与[语音分流用例](../apps/client/Tests/SriVibeTests/VoiceFlowTests.swift)覆盖显式请求、听写和本机命令优先、停用状态、地址约束、UTF-8、心跳、多行数据、未知字段及事件样例。[网关用例](../apps/im-gateway/main_test.go)使用相同 SSE 样例及 Telegram 请求样例。
- `make test-all` 通过。Swift Testing 两组报告为 152 和 45，其中两项回环测试在常规运行跳过，已用独立联调命令启用。Python 44 项通过。Go 包测试通过，依赖临时服务的 TestLocalRehearsal 在三条 Telegram 联调命令中单独运行。

### 实测资源

环境使用 CrewAI 1.15.54、ag-ui-crewai 1.1.0、ag-ui-protocol 1.0.0、FastAPI 0.115.14、SQLite 3.53.1。连续三次 `make baseline-server` 各自启动新进程和空数据库，关闭诊断入口，执行一次使用离线模型的规划。峰值来自操作系统进程高水位，包含启动与退出，不含 Mac 模型和 CLI 子进程的额外成本。

| 轮次 | 就绪耗时 | 空闲 RSS | 规划后 RSS | 单任务峰值 |
|---|---:|---:|---:|---:|
| 1 | 1.66 秒 | 356 MiB | 359 MiB | 359.2 MiB |
| 2 | 1.64 秒 | 355 MiB | 357 MiB | 357.8 MiB |
| 3 | 1.65 秒 | 355 MiB | 357 MiB | 358.0 MiB |

日常开发界面可用 `make server` 运行轻量模拟事件源。本机代理测试时该模式约 0.24 秒就绪、空闲 45 MiB。以上均为这台 Mac 的样本，目标 VPS 需重新测量。

## 尚需指定环境或人工完成

- **真实设备**　已验证 Swift 控制器、临时偏好设置、测试密钥存储和离屏界面。实体 Siri Remote、实际麦克风、转写服务、真实钥匙串授权和浏览器人工验收留待实机操作。真实语音识别仍遵循客户端的语音服务配置。
- **实际模型与仓库**　Mac 本机模型生成了真实方案。Codex CLI 0.179.0 与 Claude Code 2.1.345 使用真实可执行文件、临时 HOME、隔离网络和本机模拟推理。会话目录备份后恢复，再核对原会话历史。未向付费模型发送代码，未进行 VPS 专用账户 SSH 恢复。
- **外部服务**　保留 [systemd 和 Nginx 模板](../apps/server/deploy/)。未启用目标机、实际 DNS、外部证书或真实 Telegram webhook。Bot API 全程使用替身。生产需要受控仓库、独立账户、健康检查和当次人工批准。当前发布器只支持本机演练，无生产发布或数据迁移能力。
- **已知提示**　Python 测试有依赖弃用提示。ag-ui-crewai 在复制诊断 Flow 时启用了兼容回退。Release 构建仍有原有 ActionExecutor.swift 的并发捕获警告。签名验证和上述联调均通过。

参考[协议与样例](contracts/README.md)、[网关配置](../apps/im-gateway/README.md)及[运维与恢复](operations.md)。
