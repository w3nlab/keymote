# Keymote

Keymote 使用 monorepo 管理 macOS 客户端、Claude AI 服务端和 IM 网关。目前只有客户端可运行，客户端按用户配置直接调用模型提供商。

| 目录 | 职责 | 状态 |
| --- | --- | --- |
| [apps/client](apps/client/README.md) | macOS 菜单栏、遥控器、语音与助手 | Swift 6，使用 SwiftPM |
| [apps/server](apps/server/README.md) | Claude AI 服务端 | 预留目录 |
| [apps/im-gateway](apps/im-gateway/README.md) | IM 平台接入与消息转发 | 预留目录 |

## 客户端开发

在 macOS 15 或更高版本上使用 Swift 6。可用 Xcode 打开 `apps/client/Package.swift`，或在仓库根目录执行以下命令。

| 命令 | 用途 |
| --- | --- |
| `make client` | 启动客户端 |
| `make test` | 运行客户端测试 |
| `make build-client` | 构建并签名应用 |
| `open apps/client/dist/Keymote.app` | 打开新构建的应用 |

[客户端文档](apps/client/docs/)和打包脚本中的相对路径以 `apps/client/` 为基准。根目录旧的 `dist/` 不再更新。
