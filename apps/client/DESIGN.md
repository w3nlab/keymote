# Keymote · macOS 设计规范

[返回项目设计规范与页面索引](../../DESIGN.md)

参考 [Starbucks DESIGN.md](https://getdesign.md/starbucks/design-md) 的圆角、间距、字体层次和按钮反馈。Keymote 使用独立的暖米白、雾蓝、深蓝灰配色，圆形声波标记用于识别应用。

## 颜色与外观

从 [KMTheme](Sources/SriVibe/DesignSystem/Theme.swift) 引用语义颜色。深蓝灰侧栏、雾蓝导航选中背景和主按钮在两种外观中保持一致。其他颜色随窗口外观变化。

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
- 主侧栏从 188 pt 折叠至 64 pt 后保留图标、悬停提示、快捷键和辅助功能标签。列表选中行使用 10 pt 圆角，横向标签使用胶囊形。
- 按钮按下时以 0.2 秒缓出动画缩至 95%。整行操作和开启减少动态效果的用户不使用缩放。搜索框和选择器使用 8 pt 圆角。保留原生开关、系统对话框、遥控器示意图和录音胶囊的形态。

![浅色设备页](docs/screens/zh-device.png)
![深色窄窗](docs/screens/en-device.png)

## 组件选用

输入框和标签切换见 [SettingsFields.swift](Sources/SriVibe/DesignSystem/SettingsFields.swift)，公共控件见 [SettingsControls.swift](Sources/SriVibe/DesignSystem/SettingsControls.swift)，导航见 [SettingsComponents.swift](Sources/SriVibe/SettingsComponents.swift)。

| 场景 | 组件 | 使用方式 |
| --- | --- | --- |
| 标准设置页 | SettingsPage | 首行使用 settingsTitle()，内容按 SettingsSection 分组 |
| 分栏、固定页头、弹窗 | settingsControls() | 在容器上统一字体、底色、按钮、开关和强调色 |
| 普通设置项 | SettingsRow、SettingsSwitch、SettingsLink | 左侧标题与可换行说明，右侧放值或操作 |
| 操作 | SettingsAction | primary 用蓝底白字，secondary 用蓝色描边，text 悬停下划线，icon 补充朗读标签，row 整行可点 |
| 删除或移除 | Button(role: .destructive) | 用明确动词和危险色，禁用时降低透明度 |
| 单选与数值 | SettingsSelector、TimingControl | 下拉支持方向键、回车与退出，步进器到边界时禁用对应按钮 |
| 标签切换 | SettingsTabs | 适用于模型类型、识别方式、质量和词条筛选，左右键可切换 |
| 搜索与输入 | SettingsSearch、settingsField() | 常态 1 pt 轮廓，聚焦时 2 pt 蓝线。已有焦点绑定的控件使用 settingsField(focused:) |
| 编辑弹窗 | panelTitleStyle()、ProjectForm | 标题和操作区固定，长表单在两者之间滚动 |
| 导航与列表 | SidebarItem、SettingsSelectionStyle | 复用选中、悬停、按压和辅助功能状态 |
| 状态和提示 | StatusLine、settingsNote()、notice() | 短状态用图点和文字，长说明允许换行，块级提示用半透明雾蓝底 |

## 新页面示例

```swift
SettingsPage {
    Text("设备").settingsTitle()
    SettingsSection(title: "遥控器", symbol: "dot.radiowaves.left.and.right") {
        SettingsRow(title: "连接状态") {
            StatusLine(title: model.statusText, active: model.remoteIsListening)
            Button("重新连接") { model.reconnect() }
        }
    }
}
```

上线前在 965 × 640 和 1161 × 780 两种窗口下检查中英文布局，尤其是长项目名、团队页操作区和折叠侧栏。切换外观后复查禁用、选中、焦点、错误与离线状态。
