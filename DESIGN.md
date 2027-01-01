# Keymote 界面设计规范

Keymote 内置石墨橙、苹果原生和午夜蓝三套配色，默认使用午夜蓝。布局、圆角和按压反馈参考 [Starbucks DESIGN.md](https://getdesign.md/starbucks/design-md)，色彩由 Keymote 独立定义。支持浅色、深色和跟随系统。

![应用设置页浅色预览](src/docs/screens/zh-device.png)

[配色表与 SwiftUI 用法](src/DESIGN.md) · [24 类公共组件](src/DESIGN.md#公共组件) · [主题定义](src/Sources/SriVibe/DesignSystem/Theme.swift) · [基础控件](src/Sources/SriVibe/DesignSystem/SettingsControls.swift) · [表单与筛选](src/Sources/SriVibe/DesignSystem/SettingsFields.swift)

## 页面结构

| 区域 | 规范 |
| --- | --- |
| 导航 | 侧栏宽 188 pt，收起后宽 64 pt，仅保留图标。点击顶部 Logo 或按 `⌃⌘S` 切换，记住手动选择。默认在窗宽低于 1089 pt 时自动收起。 |
| 内容 | 标准页内容列最大宽度 760 pt，页边距 40 pt，分区间距 20 pt。按键映射和任务浏览器使用分栏。 |
| 卡片 | 同一组设置共用一张 12 pt 圆角卡片。用 16 pt 行距和轻阴影区分层级，只有密集列表才在条目之间加分隔线。 |
| 列表 | 卡片内容水平内边距 20 pt。整行可点击项的高亮向两侧各延伸 12 pt，与卡片边缘各保留 8 pt。任务及审批分栏的选中行在列表内留 12 pt。 |
| 标题 | 页标题 26 pt，弹窗标题 21 pt，分区标题 16 pt。用半粗字重和颜色区分层级。英文保留原始大小写。 |
| 操作 | 主操作使用主题实色填充，次操作使用细描边。按钮为胶囊形，按下缩至 95%，开启减少动态效果时只改变透明度。 |
| 表单 | 标准控件高 32 pt，输入框使用 8 pt 圆角和 2 pt 聚焦边框。长列表支持滚动，空选择器说明当前是否有可用选项。 |
| 状态 | 绿色表示已连接或已完成，橙色表示待处理，红色表示错误或危险操作。状态同时提供文字或图标。 |

## 页面索引

以下图片由真实 SwiftUI 视图和隔离测试数据渲染。设备、语音和模型页可滚动，图片展示初始可见区域。

| 页面 | 主要内容 | 预览 |
| --- | --- | --- |
| 数据总览 | 今日与累计用量、趋势、纠正率、性能、热力图 | [浅色](src/docs/screens/zh-overview-active.png) · [深色窄窗](src/docs/screens/en-overview-active.png) |
| 应用设置 | 遥控器连接、应用偏好、按键时序 | [浅色](src/docs/screens/zh-device.png) · [深色窄窗](src/docs/screens/en-device.png) |
| 按键映射 | 应用配置、遥控器、手势动作、按键图例 | [映射](src/docs/screens/zh-mappings.png) |
| 语音输入 | 快捷键、识别与翻译、个性化、助手、历史 | [语音](src/docs/screens/zh-voice.png) · [词典](src/docs/screens/zh-dictionary.png) · [高级设置](src/docs/screens/zh-advanced.png) · [结果浮层](src/docs/screens/zh-result.png) |
| 模型管理 | 本地模型与对比测试、云端服务配置 | [本地](src/docs/screens/zh-cloud.png) · [云端](src/docs/screens/zh-providers.png) |
| 权限 | 输入监控、辅助功能、麦克风 | [权限](src/docs/screens/zh-permissions.png) |
| 诊断 | 运行状态、事件日志、复制诊断 | [诊断](src/docs/screens/zh-diagnostics.png) |

## 验证改动

在仓库根目录运行下列命令。第一条检查行内留白、内容列、筛选区和弹窗操作区。第二条使用独立偏好与临时词典，渲染中文浅色默认窗口、英文深色最小窗口和编辑面板。

```sh
swift test --package-path src --filter 'settings(Sidebar|ListRow|SelectableRow|Columns|Sheet|Filter|Card)'
KEYMOTE_LAYOUT_DIR="$PWD/.build/ui-preview" swift test --package-path src --filter settingsPageLayouts
```

`zh-device-collapsed.png` 展示宽窗折叠，`en-mappings-expanded.png` 展示窄窗展开。更新页面时对照截图检查文字折行、控件遮挡、空状态和选中标记。截图可能包含当前机器的应用名和安装状态，提交前请检查内容。
