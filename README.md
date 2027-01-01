# Keymote

macOS 菜单栏应用，提供遥控器按键映射、语音输入、本地和云端模型及个人助手。

[客户端说明](src/README.md) · [设计规范与页面预览](DESIGN.md) · [SwiftUI 组件](src/DESIGN.md)

## 客户端开发

在 macOS 15 或更高版本上使用 Swift 6。可用 Xcode 打开 `src/Package.swift`，或在仓库根目录执行以下命令。

| 命令 | 用途 |
| --- | --- |
| `make client` | 启动客户端 |
| `make test` | 运行客户端测试 |
| `make build-client` | 构建并签名应用，直接覆盖旧版客户端，不保留旧版备份 |
| `open src/dist/Keymote.app` | 打开新构建的应用 |

[客户端文档](src/docs/)和打包脚本中的相对路径以 `src/` 为基准。本地测试模型位于 `src/.local/lm/`，不纳入 Git。
