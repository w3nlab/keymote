# Keymote 一期已完成能力

一期已完成 Keymote 的 macOS 本地遥控器映射基础、应用 Profile、语音转写和配置诊断能力。

## Siri Remote 支持

- 支持第三代 Apple Siri Remote（A2854）已验证的 HID 按键输入。
- 支持方向键、中央键、返回、TV、播放/暂停、静音、音量加减和 Siri 键。
- 提供输入诊断模式和触控板原始 HID 报告采集，便于校验设备事件。
- 通过 Input Monitoring 接收 HID 输入，通过 Accessibility 向前台应用注入键盘操作。

## 按键映射与手势

- 每个按键支持单击、双击和长按三种手势。
- 双击间隔可配置，默认 300ms；长按阈值可独立配置。
- 所有 Profile 的双击默认均为 `No Action`。
- 支持方向、回车、Escape、Delete、播放/暂停、静音、音量、切换应用、退出应用切换器、启动选定应用等预定义 Action。
- TV 键可启动用户选择的 macOS 应用；长按 TV 可进入应用切换器，并用方向/中央/返回键完成选择、确认和取消。
- 支持交互式遥控器布局编辑器与表单列表编辑器；遥控器布局会随主窗口宽度缩放。

## 内置 Profile

- 内置 Default、Terminal、Ghostty、Otty、Kitty、Chrome、Edge 和 ChatGPT Profile。
- 根据前台应用的 bundle identifier 自动切换 Profile。
- 非默认 Profile 可以将某一按键手势设为“Default”，以继承 Default Profile 的对应动作。
- 支持终端/浏览器 Profile 的标签页切换映射，并保持不适用 Profile 的安全默认值。

## Siri 键语音转写

- Siri 键轻按启动或停止 Mac 麦克风录音，结束后提交至选定的云端识别服务。语音输入需要网络连接和有效的服务密钥。
- 输入语言支持自动、英文和简体中文。关闭 AI 整理时，普通输入直接使用云端转写原文。
- 所有语音操作共用语音输入页面和会话管理。写入目标无法确认时可预览并复制。

## 云端模型配置

- 已提供 Claude、OpenAI 和 OpenRouter 的统一模型配置入口。
- OpenAI 与 OpenRouter 可作为云端转写提供者；Claude 可用于文本整理。
- API Key 使用每台安装独立的 Keychain 密钥进行 AES-GCM 加密后保存在本地配置中。
- 提供连接测试、模型名称配置以及诊断日志，便于定位权限和转写失败原因。

## 应用体验与运维

- 提供中文与英文界面、浅色/深色/跟随系统外观、Dock 显示开关。
- 主窗口默认尺寸为 972 × 760，最小尺寸为 900 × 640。
- 诊断页可查看并复制 HID 事件和云端处理阶段耗时。
- 本地构建脚本会使用稳定的本地开发签名，帮助 macOS 隐私授权在重建后保持可用。

## 一期边界

- 用户自定义 Profile、用户自定义快捷键 Action 与自动更新机制列入二期。
