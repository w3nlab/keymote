# Keymote

Keymote 使用 monorepo 管理 macOS 客户端、Agent Server 和 IM 网关。AI 团队默认关闭，原有本地命令、听写和云端模型配置独立运行。

[客户端设计规范与页面预览](DESIGN.md) · [SwiftUI 组件使用指南](apps/client/DESIGN.md)

| 目录 | 职责 | 状态 |
| --- | --- | --- |
| [apps/client](apps/client/README.md) | macOS 菜单栏、遥控器、语音与助手 | Swift 6，使用 SwiftPM |
| [apps/server](apps/server/README.md) | AI 团队任务、事件和审批 | Python、FastAPI、CrewAI、SQLite |
| [apps/im-gateway](apps/im-gateway/README.md) | Telegram 双向任务与审批 | Go，支持离线联调 |

## 多项目 AI 团队

一个服务地址、一套 Mac 凭据、一条事件订阅。项目在 Keymote 中创建，每个项目可以从模板建立独立团队。全局资产先分配给项目，再按团队和角色授权。纯文字任务可以从空项目开始。

在仓库根目录执行 `make preview-projects`，首次使用先执行 `make server-install`。临时窗口包含「电商系统」和「品牌运营」，可以切换项目、调整授权、提交任务和处理审批。演示使用离线 CrewAI 与临时数据，关闭窗口即清理。已有服务无需停机。详见[本机体验和验收](docs/p6-local.md)与[协议 v2](docs/contracts/v2/README.md)。

## 客户端开发

在 macOS 15 或更高版本上使用 Swift 6。可用 Xcode 打开 `apps/client/Package.swift`，或在仓库根目录执行以下命令。

| 命令 | 用途 |
| --- | --- |
| `make client` | 启动客户端 |
| `make test` | 运行客户端测试 |
| `make build-client` | 构建并签名应用，直接覆盖旧版客户端，不保留旧版备份 |
| `open apps/client/dist/Keymote.app` | 打开新构建的应用 |

[客户端文档](apps/client/docs/)和打包脚本中的相对路径以 `apps/client/` 为基准。根目录旧的 `dist/` 不再更新。


## AI 团队与默认示例项目

在仓库根目录准备 Python 3.11 至 3.13、uv 和 Git。首次运行 `make server-install`、`make build-client`，然后用 `make server-rehearsal` 启动本机服务。

打开 `apps/client/dist/Keymote.app`，在设置窗口按 ⌘7，进入「AI 团队 → 服务端」。地址填 `http://127.0.0.1:8765`，令牌使用首次启动生成的 `apps/server/.state/token` 文件内容。点击「测试并连接」。已有连接可直接在项目选择器中打开 `demo`。

1. 在「资产权限」查看四项示例资产和三个团队的权限。点「团队视角」核对每个团队可见的范围。
2. 点「新建任务」，选择「开发团队」。点「版本页源码」右侧的「不使用」，选「创建候选提交」，填写“在版本页显示构建版本 1.0”并提交。只提交文字会生成方案。
3. 在「任务」检查审核和 Git 差异，再到「审批」预览或批准。演练固定使用 `index.html` 和版本 `1.0`，只切换本机项目的示例页面。

`demo` 可以像其他项目一样改名、编辑团队和撤权。详见[项目试用与升级](docs/p6-local.md)。服务用 Ctrl+C 停止。

| 命令 | 用途 |
|---|---|
| `make test-all` | Swift、Python 和 Go 全量单元测试 |
| `make smoke-demo` | 临时启动默认项目，验证 Swift 客户端、离线 CrewAI、候选提交和报表审批 |
| `make smoke-multiproject`、`make smoke-project-crew` | 单订阅、断线和重试，分别使用测试模型和离线 CrewAI |
| `make smoke-asset-policy`、`make smoke-migration` | 团队资产策略、执行和旧库副本验证 |
| `make smoke-project-telegram`、`make smoke-project-preview` | 多项目模拟群回调、临时 SwiftUI 窗口连接 |
| `make build-project-client` | 在 `.build/p6-client/` 独立打包，不替换日常构建 |
| `make smoke-server` | 临时离线 CrewAI 服务与 curl、SSE |
| `make smoke-client`、`make smoke-client-faults` | 语音路径、任务同步、连接中断和工具回执重试 |
| `make smoke-local-model` | Apple 本机模型 → CrewAI 流式增量 → Swift |
| `make smoke-proxy`、`make baseline-server` | HTTPS 代理转发和单次规划的内存峰值 |
| `make smoke-cli` | Codex 和 Claude Code 原生会话、测试仓库与独立审核，本机模拟模型 |
| `make smoke-approval` | Mac 端查看预览与审批本地演练版本 |
| `make smoke-restart` | 待审批时中断临时服务，核对重启及 Mac 重连后的版本 |
| `make smoke-restore` | 两个演练版本、停机备份、同路径还原和指令回滚 |
| `make smoke-gateway` | Telegram 模拟收发及审批 |
| `make smoke-cross` | Mac 提交 → 模拟 Telegram 审批 → Mac 同步 |
| `make smoke-reverse` | 模拟 Telegram 提交 → Mac 审批 → 网关重启并补发 |

详见[服务端与工作流](apps/server/README.md)、[协议与样例](docs/contracts/README.md)、[网关配置](apps/im-gateway/README.md)、[本机验收记录](docs/local-integration.md)和[运维与恢复](docs/operations.md)。
