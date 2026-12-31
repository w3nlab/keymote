# Keymote 任务协议 v1

默认 `demo` 通过 `/v1/info` 协商能力，任务使用 [v2](v2/README.md)。v1 任务接口仅访问显式配置的其他兼容项目的默认团队。新客户端先用 `/v1/info` 检查能力，支持 `projects.v2` 时使用[项目协议 v2](v2/README.md)。v1 客户端仍先取快照，随后订阅事件。任务连接中断时服务继续运行。单击「刷新」或重新启动客户端都会重新取快照，无需重新提交。

## 最小请求

本机启动 `KEYMOTE_PROJECT=v1-example KEYMOTE_STATE="$PWD/apps/server/.state/v1-example" KEYMOTE_PORT=8766 make server-crew` 后，在仓库根目录的另一个终端执行。示例从文件读取启动脚本生成的令牌，不在命令行参数中展开令牌。使用外部凭据时改用自己的受保护配置。

```sh
base=http://127.0.0.1:8766
team_request() {
    printf 'Authorization: Bearer %s\n' "$(cat apps/server/.state/v1-example/token)" |
        curl -fsS -H @- "$@"
}
team_request "$base/v1/info"
key=$(uuidgen)
task=$(team_request -H "Idempotency-Key: $key" -H 'Content-Type: application/json' \
    -d '{"project":"v1-example","prompt":"给测试站点增加构建版本页","source":"mac"}' "$base/v1/tasks")
id=$(printf '%s' "$task" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
team_request -N "$base/v1/tasks/$id/events"
team_request "$base/v1/tasks/$id"
```

## API

| 请求 | 行为 |
|---|---|
| GET /healthz、/readyz | 存活探针、数据库与工作进程就绪性，均不返回凭据 |
| GET /v1/info | version、project、engine、offline、onDevice 和 workflow。offline 表示该模式无需外部模型，onDevice 表示选择了 Apple 本机规划 |
| GET /v1/metrics?after=N | 仅 Mac。当前项目的排队、审批、返工、CLI 用量、失败率、磁盘与 N 之后的事件数 |
| POST /v1/tasks | 必填 Idempotency-Key。需求 1 至 8000 字符，来源为 mac、voice、telegram。202 返回快照，重复输入复用原任务，冲突返回 409 |
| GET /v1/tasks | 创建顺序倒序，limit 为 1 至 100，默认 50。返回 items、下一页 before 值 next、全局游标 cursor。支持精确 status、status=active 和 8 至 32 位小写十六进制 prefix |
| GET /v1/tasks/{id} | 任务快照含 runId、步骤、输出、状态与最后 seq。开发任务可含 flowId、branch、sessionId、sessions、commit、diff、reviews、validation、build 和 deployment |
| GET /v1/events | 当前项目的所有任务事件，使用全局 id。Swift 与 Telegram 各自保存进度 |
| GET /v1/tasks/{id}/events | 单任务回放与跟随，使用任务内 seq，在终态后自动结束 |
| POST /v1/tasks/{id}/cancel | Mac 或原发起者可请求取消。取消中等待后台工具退出，已批准的任务需走撤销批准。开始部署后禁止取消 |
| POST /v1/tasks/{id}/tool-results | 仅 Mac 可回复。字段 callId 和 result，选值 shown、declined。相同回复幂等，冲突返回 409 |
| POST /v1/tasks/{id}/approvals | 提交 artifact 内的 approvalId、commit、digest、environment，并指定 decision，选值 approve、reject、revoke。身份由认证上下文确定 |
| GET /v1/previews/{id}/{approvalId} | 演练专用限时浏览器链接，仅待审批的固定示例页面可读。链接本身具有访问权，禁止在日志中保留。审批结束即失效 |

除探针和限时预览外，接口要求 Bearer 令牌。网关用独立令牌，代用户写入时附 X-Telegram-User。Mac 不接受外部身份覆盖。401 表示令牌无效，403 表示权限或项目不匹配，404 表示目标不存在或不可见，409 表示状态或幂等冲突，422 表示输入错误。503 表示存储或执行器不可用，507 表示 SQLite 空间不足。提交结果不明时使用原幂等键和原请求重试。

### 请求与记录样例

- [Telegram 回调](telegram-update.json)经网关转换为[创建任务](create-task.json)。测试刷新消息时间，并核对请求身份、幂等键、群与话题。
- [审批请求](approval.json)展示请求体。真实请求的各个绑定字段必须取自同一个待审批任务，服务端拒绝客户端指定审批人。
- [本机演练记录](rehearsal-trace.json)来自 `make smoke-cross` 的已结束临时任务。仅保留执行记录、测试证据、版本、审批与回执。演练会话不可用于 CLI 续接。

### 指标口径

任务与计数仅覆盖当前项目。meanQueueMs 取已有 queueMs 记录的平均值，oldestApprovalSeconds 取待审批任务中的最长等待秒数，reworks 汇总首轮以外的编码次数。failureRate 分子包含 failed 和 needs_attention，分母再加 succeeded。空分母返回 null。未传 after 时 eventsAfterCursor 返回 null，传入时统计游标之后的全部项目事件，包含文字增量。

cliCalls 统计原生工具调用，knownCLIInputTokens、knownCLIOutputTokens 仅汇总工具明确报告的用量，unmeteredCalls 统计用量字段不完整的调用。无法计量的数值保留 null。diskFreeBytes 为任务数据目录所在卷的剩余字节数。

## 事件与恢复

SSE 使用 UTF-8、空行分隔事件，冒号开头为心跳。请求中的 Last-Event-ID 优先于 after，均为已处理游标，服务器只返回更大的事件编号。全局流和单任务流不能交换游标。全局编号可能不连续。服务端不自动裁剪事件，备份还原后应重新获取快照，网关更换数据库时需核对游标。

每个 data 对象含 version、id、taskId、runId、seq、time、project、status 和 event。event 是符合 AG-UI 类型的载荷。CUSTOM 的 task.status 表示状态改变，task.updated 表示元数据改变。遇到未知业务事件或跳号时客户端取最新快照。不要根据单个 token 判断是否完成，最终结果以任务状态为准。

- [成功样例](task.sse) 包含任务入队、运行开始、文本增量和结束。
- [失败样例](failure.sse) 仅包含稳定错误码，隐藏模型和命令行异常详情。
- [本机工具样例](tool.sse) 对应 plan 模式提交时附加 `"presentOnMac":true`。唯一支持的工具 show_task 只打开本任务，不执行路径、URL 或命令。120 秒内未确认则过期。

以上 SSE 样例由隔离测试服务生成，替换了标识符。任务协议在 AG-UI 事件外附带持久化元数据。仅显式开启的本地诊断路径 POST /ag-ui 接收原生 RunAgentInput，返回未包裹的 AG-UI Flow 事件。两条路径由 `make smoke-server` 分别验证。

## 任务与审批语义

- plan 生成规划文本，可选等待本机动作。coding 运行受限 CLI 编辑、审核和测试，完成后保留分支，不发布。
- rehearsal 固定演示版本页，经历一次审核打回后进入 awaiting_approval。审批者核对环境、提交和 SHA-256。首个有效决定生效。在 approved 至 deploying 之前，原审批者或 Mac 可通过 revoke 撤销批准。expiresAt 使用 Unix 秒，事件时间使用 ISO 8601。
- 待审批重启可恢复。执行中断后，若能核对发布回执、文件与当前版本，恢复已确认的成功或回滚。否则标记 needs_attention。排队时的执行配置或提交者权限发生变化也会阻止执行。
- rejected、revoked、expired、failed、cancelled、needs_attention 和 succeeded 是终态。REWORK_LIMIT、CLI_BUDGET、SESSION_MISMATCH、INTERRUPTED、CONFIG_CHANGED、RELEASE_UNCONFIRMED 等代码需要人工检查。MODEL_FAILED、TIMEOUT、ARTIFACT_CHANGED、HEALTH_CHECK_FAILED 分别表示规划失败、超时、产物变动和发布验证失败。

网关仅收到项目内的标识、状态、来源路由、审核结论 reviewOutcome、测试结果 validationPassed、回滚标志 rolledBack、演练审批字段和关键事件。服务端移除需求、输出、源码差异、预览正文及原生会话。网关事件编号会跳跃，按收到的编号保存进度。
