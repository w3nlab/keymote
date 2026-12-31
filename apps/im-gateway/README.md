# Keymote Telegram 网关

Go 1.23 或更新版本，无第三方 Go 依赖。默认保留 v1 单群模式，v2 可按群和话题路由到多个项目。只在用户明确设置机器人后连接 Telegram。运行单元测试和联调无需真实令牌。

| 仓库根目录命令 | 范围 |
|---|---|
| `make test-gateway` | 本地模拟传输、回调校验、去重、游标恢复、限流、审批 |
| `make smoke-gateway` | 临时 Python 服务和真实 CrewAI Flow。两次模拟同一条群消息，核对单一任务、关键节点和审批 |
| `make smoke-cross` | Swift 客户端提交，Go 网关接收并模拟审批，Swift 校验同一任务已完成 |
| `make smoke-reverse` | 模拟群聊提交，网关退出后 Mac 审批，网关新进程读取持久游标，只补发遗漏的完成通知 |
| `make smoke-project-telegram` | 本机 v2 服务和真实 Go 网关。模拟不同群与话题的任务、通知、审批和路由变更 |

## v2 多项目路由

1. 设置 `KEYMOTE_MULTIPROJECT=1`。沿用下文网关地址、网关令牌、用户白名单、机器人、Webhook 和游标配置。无需为每个项目提供 `KEYMOTE_PROJECT` 或 `TELEGRAM_CHAT`。
2. 在 Keymote 的「AI 团队 → 项目设置 → Telegram 入口」选择团队，填写群 ID、话题 ID、允许用户和审批者。普通群话题填 0。路由以群和话题的组合唯一确定，审批者还须在服务端 `KEYMOTE_TELEGRAM_APPROVERS` 中。
3. 网关获取服务身份和有效路由。多项目游标保存到 `KEYMOTE_CURSOR` 指定文件名加 `.v2`，与旧文件分开。进度按投递目标保存。重绑不会赋予新群读取旧任务的权限。若服务身份改变，保留旧游标并核实新库再启用。
4. 文字任务只能进入指定团队，不接受群消息提供的项目覆盖、资产选择和跨团队交接。网关仅接收获准的状态与发布信息。群审批只支持相符的本地发布请求。资产操作请在 Mac 确认。

## v1 单群配置

[环境变量模板](.env.example)只用于填写外部服务管理器参数。不要提交任何实际密钥。网关进程单独运行，不读取 Mac 令牌或模型凭据。

1. 设 `KEYMOTE_MULTIPROJECT=0`，在服务端与网关配置相同的 `KEYMOTE_PROJECT`（例如 `v1-example`）和独立的 `KEYMOTE_GATEWAY_TOKEN`。默认 `demo` 项目使用上面的 v2 多项目路由。令牌至少 24 个随机 ASCII 字符，不能复用 Mac 令牌。
2. 两端 KEYMOTE_TELEGRAM_USERS 填允许发起任务的数字用户 ID，逗号分隔。服务端单独填写 KEYMOTE_TELEGRAM_APPROVERS，仅该子集可审批。配置 TELEGRAM_CHAT 为目标群的负数 ID。
3. 设置 TELEGRAM_BOT_NAME、TELEGRAM_BOT_TOKEN 和独立随机的 TELEGRAM_WEBHOOK_SECRET。将 KEYMOTE_CURSOR 指向网关用户独占的持久文件。切换群或项目应核对并更换游标文件。首次连接从事件 0 开始，会补发已有关键事件，接真实群前请使用干净的测试实例。
4. 在本目录构建 `go build -o ../../.build/keymote-telegram .`。服务只监听 127.0.0.1:8787。仅将 /telegram 通过 HTTPS 转发给网关，保留 X-Telegram-Bot-Api-Secret-Token 请求头。按 [Telegram setWebhook 文档](https://core.telegram.org/bots/api#setwebhook) 注册匹配的 secret_token 与 message、callback_query 更新。仓库中不自动创建 webhook。
5. 在授权群使用 `@机器人用户名 任务内容`，发 `@机器人用户名 进度 #1234abcd` 或 `@机器人用户名 status #1234abcd` 查询。编号取 8 至 32 位十六进制前缀，必须唯一匹配。群里发起的任务还须匹配原话题。消息最多允许滞后 5 分钟。群、发送人、来源、回调密钥均须通过检查。

### 通知和审批

网关只向绑定群返回任务编号、里程碑和演练版本摘要，保留原话题与回复关联。任务仍排队时，可先收到带编号的回执。后续会通知开始、待审批、完成、失败、拒绝、撤销、取消、过期或需人工核查。健康检查失败且已确认回滚时，通知包含回滚结果。需求正文、模型输出、差异和原生会话不会进入通知。

默认在 Mac 端核对预览。仅当批准向该群分享固定示例页面时，才将 KEYMOTE_PREVIEW_ORIGIN 配置为已授权的 HTTPS 预览站点根地址，例 `https://preview.example.org`。网关会带上限时预览链接并禁用 Telegram 自动展开。获得链接的人在有效期内均可访问该演练页面。严禁在此通道共享业务源码、服务令牌或部署凭据。

入站幂等键由平台、群和消息 ID 生成。审批按钮引用任务和一次性审批请求，网关核对原机器人身份与话题，服务端再次校验身份、版本、产物与有效期。当前只支持本地演练审批。

网关处理完每条 SSE 事件后原子保存游标。失败时保留最近已确认的 Cursor，保存 FailedID、Attempts、UpdatedAt 和脱敏原因 Reason，收到限流指令后另存 RetryAt。重启会遵守未到期的等待时间。投递采用至少一次语义，远端已接受而本地尚未写入游标时异常退出，可能重复通知。持续失败时先排查权限、群绑定、令牌及代理，避免手工跳过游标。

VPS 可使用[单独的 systemd 单元](../server/deploy/keymote-telegram.service)和[只转发 webhook 的 HTTPS location](../server/deploy/telegram-location.conf)。部署目标为 /opt/keymote/bin/keymote-telegram，环境文件为 /etc/keymote/telegram.env，运行账户为 keymote-telegram。模板本身不会启用网络服务。
