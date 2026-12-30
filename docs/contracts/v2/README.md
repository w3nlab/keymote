# Keymote 项目协议 v2

服务端沿用一个地址和一套 Mac 凭据。`GET /v1/info` 仍返回 `version=1`。仅当 `capabilities` 包含 `projects.v2` 时进入下述流程。旧服务继续走 [v1](../README.md)，切换项目不需要重新鉴权。以下路径都以 `/v2` 为前缀，`{p}` 表示项目 ID。除专门标明的网关入口外，使用 Mac 的 Bearer 令牌。所有样例来自临时实例，标识和摘要仅在其原上下文有效。

## 接入与同步

1. 获取 [GET /bootstrap](bootstrap.json)。保留 `serverId`、项目、团队和统计、待定位的 `deviceTasks` 及全局 `cursor`。存储按服务身份隔离。同一地址换库后旧游标、待重试请求和项目缓存不能套用。
2. 以这一游标开启一次 `GET /events?after=N`。重连可传 `Last-Event-ID`，优先级高于查询参数。测试用 `once=true` 读完现有记录即结束。游标非法返回 400，超出最新事件返回 409，此时重新取快照。
3. 按需取 [GET /projects/{p}](project.json) 和 `GET /projects/{p}/tasks?limit=50`。`teamId`、`status`、`prefix` 可筛选，`limit` 为 1 至 100。下一页把结果的 `next` 原样传入 `before`，为空即结束。分页结果中的 `cursor` 仅描述读取时点，不推进全局订阅。
4. [两个项目交错的事件摘录](interleaved.sse) 中的 SSE `id` 用于全局续传，`seq` 用于单任务去重与查漏。按项目、团队和任务 ID 落位，再更新未打开项目的角标。配置事件可以没有任务 ID。收到 `access.changed` 先使对应缓存失效、再取最新快照。权限变化后回放以当前访问权为准，受限事件不含原来的文本增量。

## 管理入口

| 路径 | 方法和规则 |
|---|---|
| `/projects`、`/projects/{p}` | GET 列表或详情。POST 集合创建，必填 `name`，可选 `description`。PATCH 单项可改工作范围、名称和归档状态 |
| `/team-templates`、`/team-templates/{id}/versions` | GET 集合，POST 新建或追加版本。GET `/team-templates/{id}/versions/{n}` 读指定版本。定义含 `workflow`、`model` 和 1 至 8 个角色。角色仅声明可用的读写工具类别 |
| `/projects/{p}/teams`、`/projects/{p}/teams/{id}` | GET 列表，POST 带 `name`、`templateId` 和可选 `templateVersion`。PATCH 修改实例或显式升级。保留原角色 ID 才能延续对应授权，新增角色默认无权 |
| `/assets`、`/assets/{id}` | GET 列表，POST 登记全局资产，PATCH 更新。列表不返回文件路径和原文。停用影响所有项目 |
| `/projects/{p}/assets`、`/projects/{p}/assets/{id}` | GET 绑定列表，POST 带 `assetId`、`scope`、`allowedActions` 及可选 `approvalActions`。PATCH 更改范围、上限，或用 `active=false` 解绑。这里的 ID 是绑定 ID |
| `/projects/{p}/grants` | GET 当前规则，PUT 原子提交一批指定团队和绑定的规则。先 POST [修改请求](revoke-grants.json) 到 `/grants/preview` 查看[差异和受影响任务](revoke-preview.json) |
| `/projects/{p}/teams/{id}/effective-assets` | GET [团队可用资产、角色、动作与审批要求](effective-assets.json)。不向执行角色公开全局资产库 |
| `/projects/{p}/knowledge` | POST `title`、`content`，可选 `teamId` 与来源绑定 ID 列表 `sources`。DELETE `/knowledge/{id}`。来源改变或不可用时详情只返回受限条目，重新授权不会恢复旧内容 |
| `/projects/{p}/channels` | PUT 绑定群、话题、团队、用户及审批者。POST `/channels/remove` 移除。新建传 `expectedVersion=0`，修改和移除使用当前绑定版本 |
| `/projects/{p}/metrics`、`/projects/{p}/audit` | GET 项目统计和管理审计 |

PATCH 和模板升级携带对象的 `expectedVersion`，批量授权提交项目版本。团队、资产、项目资产的单项 PATCH 均有同路径追加 `/preview` 的 POST 预览。预览不加锁，收到 409 时重新加载后复核，不能直接覆盖。

每个授权包含 `bindingId`、`teamId`、`allow`、`deny`、`approval` 和可选 `roles`。省略 `roles` 时，服务端按**当前**角色和工具展开并保存规则。显式传空数组则没有角色取得权限。项目上限、团队、角色、工具类型、任务选择共同限制可执行动作。拒绝优先，任一层要求审批都要保留。任务和仓库文本都不能改变这些规则。

## 任务与审批

- POST `/projects/{p}/tasks`，使用独立的 `Idempotency-Key` 和[提交请求](create-task.json)。必填 `teamId` 和 `prompt`。`assets` 可为空，最多 8 个绑定，各自明确选择动作。返回 202。相同身份、项目、团队和键重试获得原任务，同键不同输入返回 409。重试要保留原项目，不能套用当前选择。
- GET `/projects/{p}/tasks/{t}` 读取状态与回执，POST 追加 `/cancel` 取消。权限不再满足时返回[受限快照](restricted.json)。GET `/projects/{p}/approvals` 查看待处理项。审批都 POST 到 `/projects/{p}/approvals/{requestId}/decisions`，任务 ID 与目标摘要必须匹配。
- **资产操作**使用[待审批任务](awaiting-operation.json)中具体动作的 `id` 和 `digest` 提交[决策](operation-decision.json)。只允许 Mac 处理。操作绑定执行、角色、范围和策略版本，待批有效期 15 分钟。所需批准全部完成后排队。实际访问时再次校验并单次消费。
- **演练发布**使用[预览摘要](release-preview.json)中的审批标识，提交[发布决策](release-decision.json)，另需匹配 `commit` 与 `environment`。GET `/projects/{p}/tasks/{t}/previews/{approvalId}` 仅在有效审批窗口可用。发布与资产操作的批准不能互换。
- **交接文档**由 Mac 读取 `/projects/{p}/tasks/{t}/drafts/{operationId}` 的成品、摘要和接收团队。提交新任务时带 `handoff={taskId, operationId, digest}`，不附加其他资产。仅允许同项目、不同团队、单次转交。接收角色须同时有文档和全部来源的读取权。团队私有资料不能转交。上游撤权后重新校验下游可见性。

未通过身份验证返回 401。无权执行通常返回 403，跨项目或不可见资源返回 404，版本或状态冲突返回 409，不合法的结构和范围返回 422。不要在日志中记录令牌、任务正文、候选文件或预览链接。

## Telegram 入口

独立网关身份 GET `/channels` 获取有效路由，订阅 `/events` 只获得投递所需的状态和目标。网关以 `X-Telegram-Chat`、`X-Telegram-Topic`、`X-Telegram-Binding` 绑定上下文，用户请求另传 `X-Telegram-User`。创建时 `source=telegram` 且 `telegram={chat,topic,message}` 与路由一致。群消息不能提交资产、成品交接或资产审批。服务端逐次核对路由版本、群、话题和用户。参见[网关配置](../../../apps/im-gateway/README.md)。

[本机体验与适配器范围](../../p6-local.md) · [输入类型](../../../apps/server/keymote_server/project_models.py) · [项目路由](../../../apps/server/keymote_server/project_routes.py) · [任务路由](../../../apps/server/keymote_server/task_routes.py)
