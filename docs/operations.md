# Keymote 服务运维与恢复

仓库根目录执行本机命令。服务进程、Git 工作树、原生会话、网关游标和演练发布回执共同决定一项任务的实际结果。故障时先停止新提交，核对外部副作用后再恢复服务。以下发布命令只接受本机演练目录。

## 启动与停止

1. 首次运行 `make server-install`，核对[服务配置](../apps/server/.env.example)。本机单独目录可用 `export KEYMOTE_STATE="$PWD/apps/server/.state/trial"`，默认目录为 `apps/server/.state`。每个目录只运行一个实例。
2. 运行 `make server-rehearsal`。首次自动生成的 token 文件仅需当前用户可读。手动指定 KEYMOTE_TOKEN 时使用独立随机值，脚本不会生成文件。正常日志不应含令牌、预览路径、模型输入和源码。
3. 在另一终端检查 `curl -fsS http://127.0.0.1:8765/healthz` 与 `curl -fsS http://127.0.0.1:8765/readyz`。再按[项目协议](contracts/v2/README.md)验证身份、项目和工作流。本机连接可用 HTTP，远程连接使用 HTTPS。
4. 先停止网关入站，等待运行中的工具完成，或在 Mac 明确取消并确认子进程已退出。待审批任务可以保留。前台服务按 Ctrl+C 停止。重启同一数据目录时，未开始的任务会核对项目、执行配置和 Telegram 发起人权限。中断的编码或审核需要人工核对。

### 预留 VPS 配置

[部署模板](../apps/server/deploy/)分别为 keymote 与 keymote-telegram 设置非特权账户、只读系统目录和独立状态目录。目标机获准后再部署。将代码放到 /opt/keymote，按 uv.lock 在 apps/server 建立虚拟环境，网关放到 /opt/keymote/bin/keymote-telegram。为两者分设 /etc/keymote/server.env 和 /etc/keymote/telegram.env，权限 0600。保留 KEYMOTE_DIAGNOSTICS=0。模板未开放编码工作区或发布账户。

在已获准的 Linux 测试机上，安装前用 `systemd-analyze verify` 检查两个单元。安装后按顺序运行 `systemctl daemon-reload`、`systemctl start keymote`，核对就绪探针与 `journalctl -u keymote`。在受限的 HTTPS 站点加入 nginx-location.conf，先 `nginx -t` 再加载。用 curl -N 核对文本在任务结束前抵达。对外只暴露独立 Telegram 站点的 /telegram。真实群、凭据、允许的操作者及回调注册均确认后，才运行 `systemctl start keymote-telegram`。停机顺序相反。

## 备份与还原

先用 `make smoke-restore` 在完全独立的临时目录复现一次首次启动、两个演练版本、停机备份、原路径还原、幂等查询和指令回滚。需要可用的 git、sqlite3 和 shasum。

停机后在受保护的备份卷中生成全新目录。下面给出本机还原演练，备份包含令牌、任务和代码，仅可在受控临时目录中使用。长期备份需单独加密保存凭据。运行中的 SQLite 需使用 SQLite backup API 获取一致快照，单独复制主文件会漏掉 WAL。数据库快照仍需与文件、Git 和原生会话的同一恢复点配套。

```sh
umask 077
state="${KEYMOTE_STATE:-$PWD/apps/server/.state}"
snapshot=$(mktemp -d)
cp -pR "$state" "$snapshot/state"
sqlite3 -readonly "$snapshot/state/tasks.sqlite3" 'PRAGMA integrity_check;'
sqlite3 -readonly "$snapshot/state/tasks.sqlite3" \
  'SELECT status, count(*) FROM tasks GROUP BY status;'
```

- 结果应为 `ok`。另存代码版本、uv.lock、环境配置、网关的 KEYMOTE_CURSOR 文件、完整测试仓库与必要 Git 引用、专用用户的原生 CLI 会话目录。备份目录不得位于正在复制的数据目录内。
- 还原前停止服务及网关，把故障现场单独保留。先在空目录验证快照。切换前恢复到原用户和原绝对路径，或在受控副本中修复 Git worktree 引用并逐一核对。不要直接运行仍引用原库的备份工作树。
- 使用 `sqlite3 -readonly` 核对 tasks、events 和 PRAGMA user_version。P6 的数据库结构版本为 2。若数据库比服务新，先恢复匹配的代码。不要手改版本号。
- 网关游标和任务事件必须属于同一个项目、群和备份时间点。确认游标没有超过当前事件最大 ID 后再恢复投递。可能出现重复通知，禁止仅为消除重复而跳过尚未确认的事件。
- 最后重启服务，检查 /readyz、现存任务及审批请求，再恢复网关。核对结束后按保留策略安全清理临时副本。

## 升级

### 本机示例项目

`KEYMOTE_PROJECT=demo` 默认使用普通 v2 项目。先备份完整状态和旧代码，在副本上演练。原始 `demo` 未归档、未改名、默认团队启用且没有未完成任务时，下次启动会把原团队转为开发团队，添加运营、运维和四项本机资产。保留服务标识、项目和原团队 ID、既有任务、事件、工作目录和连接令牌。新增配置会推进事件游标。用户已有的同名资产不会自动绑定。

存在运行中、待设备响应或待审批任务时先在原流程完成或取消，再重启。初始化在一次事务中完成，失败可修复后重试。已转为普通项目后，改名、归档、撤权或解绑都不会触发重建。`/v1/info` 继续提供能力协商，任务和历史记录从 `/v2` 查看。

### 从 v1 到多项目

1. 运行 `make smoke-migration` 验证合成旧库和并列恢复。实际升级前停止写入，保留上一版程序、依赖锁、配置、单群游标和完整状态。先用副本演练，保持 `KEYMOTE_PROJECT` 与原值相同。
2. P6 首次打开旧库，会在数据库旁用 SQLite backup API 写入 `tasks.sqlite3.v1-<随机标识>.bak`，权限 0600。核验完整性后在事务中迁移。此文件只覆盖数据库。任务目录、原生会话、发布回执、令牌、网关游标和外部资产源仍需另行保存。
3. 升级后核对 `PRAGMA integrity_check`、`PRAGMA foreign_key_check`、`PRAGMA user_version`、任务与事件总数、最大事件 ID、旧请求重放与重复启动。v1 应只读写兼容项目的默认团队。使用受限反向代理时同步放行 `/v2/`，验证 `/v2/bootstrap` 和流式 `/v2/events`。旧客户端仍走 `/v1/`。
4. 关注 `needs_attention`、中断的执行和已批准但缺少回执的发布。逐个核验文件与外部结果，避免重复操作。多项目网关另存 `KEYMOTE_CURSOR` 路径加 `.v2` 的游标，需与匹配的 `serverId` 一并恢复。
5. 回退先暂停写入，保留升级后的完整目录、审计和所有新增记录。在另一目录用旧代码验证旧备份。只有确认不会损失新增数据和副作用时才能切回旧快照。已有新业务时，用并列只读恢复、核对导出或向前修复处理。不要用旧库覆盖新库。

### 路径核对

下文 `runs/` 与 `rehearsal/` 示例针对兼容团队。P6 新团队的运行目录为 `projects/<projectId>/teams/<teamId>/runs/<taskId>/<runId>/`，草稿位于其中的 `artifacts/`，受控 Git 候选位于 `workspace/`。演练发布目录为 `projects/<projectId>/rehearsal/<targetId>/`，其中 `targetId` 为本项目的仓库绑定 ID。回滚命令仍使用状态根目录和准确的发布 ID，它会定位对应目标并核验当前版本。

`KEYMOTE_ASSET_DIR` 需单独备份和校验，避免把状态目录、原生凭据或非目标项目混入资产根。内联资产、资料和任务内容可能留在服务端 SQLite 与历史备份中。撤权会阻断之后的公开访问和执行，历史存储的保留、销毁与备份管理需另行处理。

### 常规版本切换

记录当前 Git 版本与依赖锁，按前述步骤停机备份。在隔离目录准备新代码，核对 `uv lock --check` 与 `make server-install`，运行 `make test-server`、`make test-gateway` 和 `make smoke-server`。有 Mac 时补跑 `make test`、`make build-client`、`make smoke-restart` 和双向联调。先用副本检查数据库与权限，再切换。失败时停机并恢复成套旧代码、依赖和状态，核对实际版本，最后恢复流量。

## 编码会话

在「任务 → 运行信息」记下完整任务 ID、工作流 ID、分支、基线和候选提交。在任务快照的 sessions 中核对工具、用户 UID、相对目录、会话 ID、上次退出码与耗时。按原用户和原 HOME 恢复工具配置及会话目录。原生目录以实际 CLI 配置为准，常见位置为 CODEX_HOME 与 CLAUDE_CONFIG_DIR。会话文件可能含完整输入、源码和登录信息。

```sh
work="$state/runs/$task_id/workspace"
git -C "$work" status --short --branch
git -C "$work" rev-parse HEAD
git -C "$work" log -3 --oneline
```

确认没有存活的写入进程，且分支、提交、身份、工具配置和批准的模型预算一致。进入该工作树后按原工具使用 `codex resume <会话 ID>` 或 `claude --resume <会话 ID>`。原生工具可能调用外部模型，需在指定测试环境中执行。会话丢失或 ID 不匹配时停止续接，记录人工处理结果。新任务应另行记录与旧任务的关系。fixture 开头的演练标识没有原生历史。确认提交可恢复且不再需要现场后，才清理工作树。

## 发布核对与回滚

1. 核对 `$state/runs/$task_id/build.json`、预览文件和任务中的最后一次审核。审批记录必须匹配项目、提交、环境、有效期及摘要。只有 local-rehearsal 支持发布。
2. 服务使用独立的 Python 进程和只读 SQLite 连接检查已授权记录，子进程不继承服务令牌。演练使用同一系统用户，真实环境仍需独立权限与凭据隔离。
3. 读取当前链接和回执，确认同一发布 ID 的 commit、digest、actor、healthy、previous 与预期一致。摘要也应匹配审批记录。回执缺失、链接异常或摘要不同，停止操作并保留现场。

```sh
readlink "$state/rehearsal/current.html"
shasum -a 256 "$state/rehearsal/current.html"
cat "$state/rehearsal/$release_id.json"
```

健康检查失败时发布器会切回上一版本，首次演练失败则移除当前链接。服务会记录回滚结果并通知网关。重启时只在回执和文件都可验证时确认结果，其他中断转为 needs_attention。不会盲目重放发布。

需要人为回滚本机演练时，先停止新发布并备份，确认 release_id 是当前版本的 32 位十六进制编号。工具只接受当前成功版本。

```sh
apps/server/.venv/bin/python -I apps/server/keymote_server/deployer.py \
  rollback "$state" "$release_id"
```

检查返回值为 rolled_back，并重新核对链接和上一版本摘要。手工回滚更新文件回执，SQLite 中原任务保留当时的执行结果，应额外记录操作人与原因。不要用旧批准重新发布。这个工具不执行数据库变更，也没有生产发布目标。不可逆变更须单独准备恢复方案。

## 值守检查

「AI 团队 → 服务端 → 服务端统计」可查看任务总数、平均排队时间、最长等待审批时间、失败率、返工、已记录的 CLI 用量、待同步事件与磁盘余量。空值表示暂时没有测量结果。待同步事件数以本机游标为准。网关失败请检查独立游标文件的 FailedID、Reason、Attempts 与 RetryAt。空间不足时暂停新提交，保护必要状态及分支，恢复空间后使用同一请求标识重试。凭据失效时使用新令牌连接，撤销旧令牌并检查异常调用。
