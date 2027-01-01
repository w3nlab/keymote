# Keymote · macOS 设计规范

[返回项目设计规范与页面索引](../DESIGN.md)

参考 [Starbucks DESIGN.md](https://getdesign.md/starbucks/design-md) 的圆角、间距、字体层次和按钮反馈。Keymote 提供三套内置配色，圆形声波标记用于识别应用。

## 颜色与外观

从 [KMTheme](Sources/SriVibe/DesignSystem/Theme.swift) 引用语义颜色。在应用设置中单独选择主题配色与外观。石墨橙使用中性灰背景和橙色强调，苹果原生跟随 macOS 控件和强调色，午夜蓝沿用原有蓝灰配色。下表列出默认的午夜蓝主题。

| 用途 | Swift 名称 | 浅色 | 深色 |
| --- | --- | --- | --- |
| 页面底色 | canvas | #F6F3EE | #1C2531 |
| 辅助栏、下拉菜单 | rail | #EDEAE5 | #222F3E |
| 卡片、输入框 | card | #FFFFFF | #293749 |
| 主侧栏 | sidebar | #2F3F52 | #2F3F52 |
| 主侧栏选中、声波标记 | selection | #D3E4F3 | #D3E4F3 |
| 内容选中、提示底色 | raised | #D3E4F3 | #3A526B |
| 主按钮、开关、遥控器选中键 | accent | #416790 | #416790 |
| 主按钮悬停 | accentHover | #355477 | #355477 |
| 标题 | brand | #2F3F52 | #D3E4F3 |
| 正文强调 | ink | #263443 | #F2F5F9 |
| 辅助文字 | body | #536376 | #C1CDDD |
| 分隔线 | line | #DCDFE2 | #46576B |
| 表单轮廓 | outline | #808E9C | #90A5BB |
| 输入焦点 | focus | #416790 | #9BC5F0 |
| 链接、次按钮、文字差异 | link | #365E88 | #B4D7FA |
| 连接、完成 | success | #217555 | #7DD9B3 |
| 警告、待审批 | warning | #924411 | #FFC48A |
| 错误、破坏性操作 | danger | #B52936 | #FFAAA7 |

## 字体和布局

- 使用 macOS 系统字体，中文随系统回退。页标题 26 pt、弹窗标题 21 pt、分区标题 16 pt，统一使用圆体设计和半粗字重。页标题字距 −0.2 pt，分区标题 −0.15 pt。保留英文原有大小写。
- 控件文字 13 pt，说明 12 pt。计时数值用等宽数字。长说明换行，模型 ID 和项目名称过长时从中间截断。
- 标准内容列最大宽度 760 pt，四周留白 40 pt，分区间距 20 pt。固定页头与滚动内容共用 `settingsColumn()`。
- `SettingsSection` 自带卡片和标题，水平内边距 20 pt，垂直内边距 16 pt。白色或蓝灰卡片使用 12 pt 圆角，阴影仅绘制在卡片背景。避免嵌套卡片。
- 主侧栏展开时宽 188 pt，折叠后宽 64 pt，保留声波标记、菜单图标、状态图标和选中底色。各入口保留悬停提示、快捷键和辅助功能标签。列表选中行使用 10 pt 圆角，横向标签使用胶囊形。
- 点侧栏顶部的声波标记或 Keymote 名称或按 `⌃⌘S` 可随时收起或展开。手动选择保存在本机，切换页面、调整窗口和重启时继续沿用。右键点声波标记，选择「跟随窗口宽度」恢复默认行为，窗宽小于 1089 pt 时自动收起。
- 按钮按下时以 0.2 秒缓出动画缩至 95%。整行操作和开启减少动态效果的用户不使用缩放。搜索框和选择器使用 8 pt 圆角。保留原生开关、系统对话框、遥控器示意图和录音胶囊的形态。

![浅色应用设置页](docs/screens/zh-device.png)
![深色窄窗](docs/screens/en-device.png)

## 公共组件

SwiftUI 组件集中在 [DesignSystem](Sources/SriVibe/DesignSystem)。页面负责文案、数据、校验和操作，组件负责布局、外观和交互状态。所有设置页共用 `KMTheme`，新增样式应先检查已有语义颜色、字号和尺寸。

| 编号 | 场景 | 组件 | 页面示例 |
| --- | --- | --- | --- |
| 01 | 内容列与滚动 | `SettingsPage` | 设备、语音、模型。固定页头和滚动区使用同一条对齐线 |
| 02 | 页标题、上下文与操作 | `SettingsPageHeader` | 页标题旁切换项目，右侧放状态与新建任务 |
| 03 | 分区卡片 | `SettingsSection` | 设备详情、语音偏好。分区操作放在 `actions` |
| 04 | 主从分栏 | `SettingsSplitView` | 按键映射。共用分隔线和详情区 |
| 05 | 弹窗 | `SettingsSheet` | 语音历史、模型对比。长表单固定标题与底部操作 |
| 06 | 侧栏与选中反馈 | `SettingsSidebar`、`SidebarItem`、`SettingsSelectionStyle` | 主侧栏展开、收起和选中状态 |
| 07 | 标签切换 | `SettingsTabs` | 模型、语音导航。支持左右方向键，窄窗优先保留文字 |
| 08 | 设置项 | `SettingsRow` | 标题、可选图标、说明及右侧控件，长说明换行 |
| 09 | 带说明的开关 | `SettingsSwitch` | 设备与语音偏好，保留系统开关行为 |
| 10 | 卡片中的可点击行 | `SettingsList`、`SettingsListRow` | 语音偏好。统一点击范围和悬停底色 |
| 11 | 跳转行 | `SettingsLink` | 语音词典和启动应用。右侧显示值与箭头 |
| 12 | 可选中行 | `SettingsSelectableRow` | 应用配置、按键图例。高亮始终留在列表内 |
| 13 | 展开与收起 | `SettingsDisclosureRow`、`SettingsDisclosureStyle` | 云端服务、服务端统计、运行信息和高级设置 |
| 14 | 只读键值行 | `SettingsMetadataRow` | 模型元数据 |
| 15 | 操作按钮 | `SettingsAction` | 主操作、次操作、文字和图标按钮。移除等操作传入 `role: .destructive` |
| 16 | 单选 | `SettingsSelector` | 模型、语言。支持显式默认项、无可选项、方向键、回车和退出 |
| 17 | 数值步进 | `TimingControl` | 长按与双击时序。在上下限禁用对应按钮 |
| 18 | 输入 | `SettingsField` | 单行、密钥、随内容增高的文本框和固定高度编辑器。支持外部焦点绑定 |
| 19 | 带标题的表单项 | `SettingsFormField` | 配置编辑。行内错误优先于说明 |
| 20 | 搜索与筛选 | `SettingsSearch`、`SettingsFilterBar` | 历史、词典、写作场景。清空后保留搜索焦点 |
| 21 | 短状态与标记 | `StatusLine`、`SettingsBadge` | 连接状态、任务进度、权限、模板版本、模型状态 |
| 22 | 说明、警告与错误 | `SettingsNotice` | 工作流说明、授权变更、服务错误。按需提供关闭操作 |
| 23 | 空列表 | `SettingsEmptyState` | 暂无词条、历史或诊断记录 |
| 24 | 等待反馈 | `SettingsLoading` | 连接、保存、下载校验与提交。可传入当前操作文字 |

### 对齐与交互

- `SettingsPage` 和 `SettingsSheet` 自带 `settingsControls()`。自定义分栏使用同一套字体、强调色、开关和按钮。可展开的自定义卡片用 `settingsCard()` 获得与分区相同的内边距、背景和阴影。
- 卡片内的普通行与可点击行共用 20 pt 文字起点。整行按钮最小高度 32 pt，文字与悬停底色左右各隔 12 pt，底色距卡片两边各 8 pt。点击范围覆盖整块底色。业务页直接使用 `SettingsLink` 或 `SettingsListRow`，无需额外补边距。
- 独立设置项间距 16 pt。历史等密集列表可选择 `SettingsList(compact: true)`，行间距 4 pt。单独的分栏列表使用 `SettingsSelectableRow`，选中与未选中时的文字位置相同。
- 按钮和标签用胶囊形，选中行用 10 pt 圆角，卡片用 12 pt 圆角，输入控件用 8 pt 圆角。图标按钮提供朗读标签。展开项读出状态，选中项提供选中标记，状态标识同时提供文字。
- 说明与短标记使用 `SettingsTone` 对应的主题色。长文本用 `settingsNote()`，代码预览等自带排版的内容可用 `notice()`。服务器地址与令牌的连续输入使用 `settingsField(focused:)` 保留原有焦点顺序。

[页面与弹窗](Sources/SriVibe/DesignSystem/SettingsLayout.swift) · [列表行](Sources/SriVibe/DesignSystem/SettingsRows.swift) · [导航](Sources/SriVibe/DesignSystem/SettingsNavigation.swift) · [基础控件](Sources/SriVibe/DesignSystem/SettingsControls.swift) · [输入与筛选](Sources/SriVibe/DesignSystem/SettingsFields.swift) · [状态反馈](Sources/SriVibe/DesignSystem/SettingsFeedback.swift)


## 新页面示例

```swift
SettingsPage {
    SettingsPageHeader("设备")
    SettingsSection(title: "遥控器", symbol: "dot.radiowaves.left.and.right") {
        SettingsRow(title: "连接状态") {
            StatusLine(title: model.statusText, active: model.remoteIsListening)
            Button("重新连接") { model.reconnect() }
        }
        SettingsRow(title: "主题配色") {
            ThemePicker(selection: model.configuration.palette, chinese: true, select: model.setPalette)
        }
    }
}
```

运行[组件布局测试](Tests/SriVibeTests/SettingsComponentTests.swift)与[页面渲染测试](Tests/SriVibeTests/SettingsLayoutTests.swift)后，在 965 × 640 和 1161 × 780 两种窗口下检查中英文布局。复查长项目名、折叠侧栏、悬停、选中、禁用、焦点、错误和离线状态。更多命令见[项目设计规范](../DESIGN.md#验证改动)。

## 数据总览与动效

数据总览使用最大 1000 pt 内容列，保留 36 pt 边距。顶部固定展示今日与累计数据，时间选择器仅影响使用分析、输入质量、效率、分布与性能。活动区固定显示最近 84 天及累计统计。无样本的比率显示破折号。

使用分布以环形图显示四种模式的次数与占比，应用排行仅统计已记录应用的输入。质量条分别标注分子和分母。效率条以每分钟字符数对比听写、含等待速度和打字基准。性能图中，实心点为中位数，空心圈为 P95，各阶段共用同一时间刻度。

[浅色图表预览](docs/screens/zh-charts-active.png) · [深色窄窗预览](docs/screens/en-charts-active.png)

主页面使用 8 pt 位移与 240 ms 淡入，离开时淡出 120 ms。侧栏和分段按钮使用共享选中背景，折叠行同步旋转箭头。数字使用圆体等宽数字和 380 ms 原生过渡。启用减少动态效果时直接更新。录音胶囊继续使用音量驱动的声波，已验证输入时显示字符数。
