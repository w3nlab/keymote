# Keymote Agent Server

本机使用 Python 3.11 至 3.13 和 uv。以下命令在仓库根目录执行。

```sh
make server-install
make test-server
make smoke-server
make server-crew
```

默认监听 `127.0.0.1:8765`。首次启动在 `apps/server/.state/token` 生成访问令牌。打开 Keymote → AI 团队 → 服务端，输入地址与令牌，点击「测试并连接」。在 Mac 上可用 `pbcopy < apps/server/.state/token` 复制，粘贴后清空剪贴板。令牌不要提交到 Git。同一管理者的多个项目复用一个服务实例和一个 Mac 身份。连接成功后可从「全局管理 → 服务端」返回连接设置。

首次体验优先使用 `make preview-projects`，它自带隔离服务与预设项目，不读取已有服务的令牌。已有数据库的首次升级先阅读[迁移和备份说明](../../docs/operations.md#升级)。

- `make server` 使用模拟事件源。只跑此模式时，可在本目录执行 `uv sync --locked`，无需安装 crew 扩展。
- `make server-crew` 运行真实 CrewAI。兼容团队使用项目经理，v2 团队按实例角色和获准材料分步执行。默认提供方为确定性的离线模型，回复用于验证传输。设置 `KEYMOTE_MODEL` 与提供方所需的环境凭据才会调用外部模型并产生费用。
- `make server-local-model` 在支持 Foundation Models 的 Mac 上构建 Swift 辅助程序，借助 Apple 本机模型生成规划。需要 macOS 26 或更新版本、相应的 SDK 和可用的系统模型。系统模型不可用时会报告失败，服务不会自行切换到在线提供方。用 `make smoke-local-model` 核对真实增量和 Swift 客户端。
- `make smoke-server` 在临时目录和随机回环端口启动离线进程，curl 检查原生 AG-UI Flow，随后验证任务创建、去重、断开和补发。诊断路由 `/ag-ui` 仅在 Crew 引擎使用 offline 或 apple-local 并显式设置 `KEYMOTE_DIAGNOSTICS=1` 时启用，正常客户端统一走[任务 API](../../docs/contracts/README.md)。
- `make smoke-client` 追加 macOS Swift 客户端联调。测试使用临时偏好设置和测试密钥存储，不读取用户的模型凭据。
- `make baseline-server` 关闭诊断并执行一次离线规划，记录就绪时间、空闲内存与进程峰值。使用编译了 TLS 支持的 Nginx 和 OpenSSL 时，`make smoke-proxy` 可验证本机 HTTPS 转发。找不到 Nginx 时通过 `NGINX_BIN` 指定可执行文件绝对路径。

配置见 [.env.example](.env.example)。启动脚本读取已导出的环境变量，不会自动加载 .env。SQLite 与会话目录应位于持久磁盘。每个数据目录只运行一个进程，文件锁阻止重复启动。未开始的队列和待审批请求可保留。重启时会用回执及当前页面核对发布结果，无法确认的操作转人工核查。

## VPS 部署模板

在目标机创建独立非特权用户 keymote，将代码和锁定的虚拟环境放到 /opt/keymote/apps/server。配置 /etc/keymote/server.env 并限制为 root 可读。将 [systemd 单元](deploy/keymote.service) 安装到 /etc/systemd/system/，先验证单元、执行 daemon-reload，再启动 keymote。检查本机 /readyz 与 journal。通过受限网络和已有 HTTPS 站点引入 [Nginx location](deploy/nginx-location.conf)，检查配置并验证事件逐条到达。模板不开放公共端口，不代理 /ag-ui。

升级前停止服务，备份状态目录和密钥，记录代码版本与 uv.lock。操作步骤见[运维与恢复](../../docs/operations.md)。当前模板保留给指定测试机，本机联调不会安装 systemd 单元、修改已有站点或注册机器人。

## v2 项目和团队

服务默认提供[项目协议](../../docs/contracts/v2/README.md)。首次使用 `KEYMOTE_PROJECT=demo` 时创建普通项目，配有开发、运营、运维三个独立的离线团队和四项本地资产。以后在 App 内调整团队、工作流和授权。撤权、改名和归档在重启后保持。服务端不会把用户的同名资产自动授权给示例团队。

在「新建任务 → 开发团队」点「版本页源码」右侧的「不使用」，选择「创建候选提交」。服务会在独立 Git 工作树演练给 `index.html` 添加版本号 `1.0`，审批通过后仅更新该项目的本地预览。未选择资产的文字任务只做规划。`make smoke-demo` 用临时目录和 Swift 客户端验证开发团队的版本审批和运营团队的报表审批。

同一服务可同时执行纯文字任务和隔离编码任务。`KEYMOTE_SLOTS` 控制调度并发，范围 1 至 8，默认 2。对同一资源的写入会排队。

文件和 Git 适配器仅在明确配置 `KEYMOTE_ASSET_DIR` 后可用。选择独立于服务状态的受控目录，只放可授权的测试文件和可信仓库。全局资产登记使用相对路径。项目绑定文件夹或仓库时，范围精确到一个相对文件。v2 的文档写入仅产出草稿，代码写入仅生成单文件候选副本。完整限制见[本机验收](../../docs/p6-local.md)。

## 兼容团队的三种工作流

旧客户端需要在独立状态目录显式指定 `KEYMOTE_PROJECT` 为 `demo` 以外的项目名。`KEYMOTE_WORKFLOW` 仅控制该兼容团队。`demo` 保留 `/v1/info` 能力协商，日常任务通过 `/v2` 提交。

| KEYMOTE_WORKFLOW | 用途 | 本机结果 |
|---|---|---|
| plan | 默认入口，验证规划、流式输出与断线补发 | 只写任务及事件，不接触项目 |
| rehearsal | 固定的构建版本页示例。使用真实 Git、受控的编码与审核替身、真实审批状态机 | 首轮故意缺少版本，返工一次通过。审批后仅切换状态目录内的 rehearsal/current.html |
| coding | 仅在显式配置专用测试仓库与命令后开启 | 调用原生 CLI，审核和测试后保留 Git 分支，此模式没有发布能力 |

运行 `KEYMOTE_PROJECT=v1-example KEYMOTE_STATE="$PWD/apps/server/.state/v1-example" KEYMOTE_PORT=8766 make server-rehearsal` 可单独演练兼容团队。向此团队提交任何文本都会执行同一示例。打开审批页，检查版本、差异和预览。预览仅在待审批且未过期时有效。关闭窗口不会取消任务。默认可返工两轮，审批有效期一小时，执行超时三分钟。不同管理者或信任边界应分设实例和状态目录。

### 可选的原生编码适配器

配置专用低权限系统用户，使用同一账户登录 CLI。先通过本机离线测试，再在隔离机器上配置以下变量。任何真实 CLI 调用都可能向模型服务发送需求、文件与差异并产生费用。即便项目经理使用 offline，coding 仍会调用外部编码工具。

| 配置 | 约束 |
|---|---|
| KEYMOTE_REPO | 已有至少一次提交的可信 Git 仓库绝对路径 |
| KEYMOTE_FILES | 逗号分隔的 1 至 8 个仓库内文本文件，每个最多 64 KB。仅允许普通文件，不允许隐藏路径、符号链接或通配符 |
| KEYMOTE_CODER、KEYMOTE_REVIEWER | codex 或 claude，默认依次为 codex、claude。审核始终另开会话 |
| KEYMOTE_TEST_RUNNER | 可信、仓库外的可执行文件绝对路径。参数依次为候选提交的临时副本路径、候选提交 SHA。副本由 git restore 生成，不包含 .git。退出零表示通过 |
| KEYMOTE_TIMEOUT、KEYMOTE_REWORKS | 单次工作流秒数与最大返工次数。默认分别为 180 和 2，返工范围为 0 至 5 |
| KEYMOTE_MAX_CLI_CALLS | 每项任务合计允许的编码与审核调用数，默认 6，可设置 2 至 12。此上限无法保证实际模型账单金额 |

服务使用 stdin 传入内容，要求 CLI 生成 JSON，由适配器写入白名单文件并提交。会话标识来自 Codex JSONL 或 Claude 结果。若续接 ID 不一致则停止。审核独立接收需求、验收标准、基线、候选提交、差异与测试证据。测试证据包含测试程序名、退出码、耗时与标准输出的 SHA-256，原始日志不进入任务快照。文件白名单限制服务写入，仍须配置系统级的读取、网络及测试进程隔离。不要向同一账户授予生产访问权。

`make smoke-cli` 在临时 HOME、配置目录和仓库中调用已安装的两种 CLI。模型服务由回环地址模拟。测试复制并恢复会话目录，核对两次进程间的历史和会话 ID。两个工具互换编码与审核角色，各自验证一次通过、一次返工后通过、连续三次打回停止。macOS 下用 sandbox-exec 将 CLI 的出站网络限制在当轮本机端口。其他系统需自行提供网络隔离。

发生错误时按任务详情中的 Git 分支、会话 ID 和任务 ID 核对现场。工作树位于 `$KEYMOTE_STATE/runs/<任务 ID>/workspace`。在原系统用户、相同 HOME 与工作树下使用 `codex resume <会话 ID>` 或 `claude --resume <会话 ID>`。演练生成的 fixture 标识不能在 CLI 恢复。清理前核对候选提交、归档分支、备份原生会话和数据库。当前版本不自动删除历史工作树。VPS 示例单元适用于 plan 和 rehearsal，启用 coding 前需另行配置原生工具 PATH、仓库写入权限和隔离测试机。
