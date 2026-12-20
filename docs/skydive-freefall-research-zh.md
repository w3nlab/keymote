# Keymote 调研笔记 · Skydive 与 Freefall

2026-12-20 · 已归档，暂缓开发 · [助手路线图](assistant-roadmap-zh.md) · [系统操作原方案](assistant-system-actions-plan-zh.md)

**下次从这个问题继续讨论：用户最常需要的是一句话触发一个确定动作，还是让助手看着屏幕完成多步任务？** 前者可以复用 Keymote 的原生能力。后者需要处理屏幕数据、任务归属、权限、接管和误操作。两者可以独立决策。

本次查阅了 OpenAI 公开资料、Freefall 仓库文档及部分核心源码。未安装、运行或实测 Freefall，未验证它在 Rex、OTTY 等应用中的兼容性。下文的接入方案均为候选，尚未排期。

## 1. 产品重叠与差异

| 维度 | OpenAI Skydive | Freefall | 对 Keymote 的意义 |
|---|---|---|---|
| 交互 | 语音和文字实时指导，支持中途纠正、屏幕标注与接管 | 提供模拟、后台、前台控制、指导四种模式 | 保留 Fn 听写与助手入口的区别，避免一句口述意外变成系统动作 |
| 屏幕理解 | 持续桌面视频流和实时音频 | 根据画面变化筛选帧，模型和语音后端可选 | 一次性原生操作无需采集屏幕 |
| 外部集成 | 本次未找到公开的完整 Skydive 第三方接口 | 提供 MCP 和本机通信协议 | 可以先验证外部执行器，保留替换空间 |
| 产品侧重 | 实时协作与跨应用操作 | 可扩展的桌面自动化 | Keymote 的差异化在高频输入、中文整理、TUI 写入保护和遥控器交互 |

Skydive 在 Mac 上默认使用 Control + 空格。Freefall 默认按住相同组合键讲话。若同时试用，需先检查快捷键冲突。Skydive 的后台聆听会消耗额度。OpenAI 公开的 Computer Use 示例与完整 Skydive 产品需分开评估。

参考 [Skydive 发布与技术说明](https://openai.com/index/meet-skydive/)、[使用指南](https://help.openai.com/zh-hans-cn/articles/20001745-using-skydive-on-mac-and-windows)、[Computer Use 示例](https://github.com/openai/openai-cua-sample-app)和 [Freefall README](https://github.com/walidboulanouar/freefall#readme)。

## 2. Freefall 的实现与可借鉴之处

调研时 README 标注发布版为 0.3.0，源码链接指向会变化的 main 分支。macOS 客户端使用 [Swift](https://github.com/walidboulanouar/freefall/blob/main/app/Package.swift)，负责采集和执行，通过[本机服务](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/server/__init__.py)与 Python 引擎通信。项目采用 [MIT 许可](https://github.com/walidboulanouar/freefall/blob/main/LICENSE)。未来复用代码时需保留许可并单独核对依赖及模型条款。

| 机制 | 可以解决的问题 | Keymote 需要注意的边界 |
|---|---|---|
| [本地快速指令](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/instant.py) | 简单动作跳过模型规划 | 当前规则以英文为主。中文需覆盖否定、引用、改口、选区修改和听写隔离 |
| [提前转写](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/audio/early.py) | 利用说完话到结束录音之间的停顿减少等待 | 继续讲话时丢弃提前结果。Keymote 目前只用云端转写，需评估重复费用、尾字丢失及取消前音频已上传的影响 |
| [部分转写与快速决策](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/audio/voice.py) | 在完整指令到达前开始准备 | 可先准备资源，避免依据半句话执行动作 |
| [画面变化检测](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/capture/gate.py) | 减少重复帧和传输量 | 仅在明确授权的视觉任务中考虑，限制窗口范围 |
| [流式规划](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/brain/loop.py)与[逐条校验](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/safety/gate.py) | 规划、风险判断、执行分工，降低首步等待 | 每步核对目标，用户接管或画面变化后重新判断，敏感操作需明确确认 |

**后台写入值得单独研究。** Freefall 的 Background 模式优先使用辅助功能，也可尝试定向输入。项目记录的成功案例是自带的 FixtureApp。即使应用进程匹配，也不能据此确定终端窗口、标签页或分屏仍是原目标。验证前保留 Keymote 的等待写入机制。

## 3. 三种候选接入方案

| 方案 | 主要收益 | 主要代价 |
|---|---|---|
| A · 外部 Freefall MCP | 可以用现成任务接口验证需求 | 另装应用、独立权限、任务并发和版本兼容 |
| B · 内置 Python 引擎 | 统一 Keymote 界面，复用任务规划 | 打包、签名、进程管理、模型凭据及上游升级 |
| C · 纯 Swift 自研 | 原生交互统一，可复用现有模块 | 完整视觉执行和跨应用兼容测试投入最大 |

若恢复调研，建议先选择一个任务验证。打开应用、打开标准目录、调音量可独立走原生接口。对于“找到某应用的通知设置页”这类需要界面导航的任务，可先用方案 A 模拟执行，比较实际收益后再讨论 B 或 C。

### MCP 集成需先确认的约束

- [MCP 源码](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/mcp/__init__.py)提供 stdio 和 HTTP 接入。可用 `freefall_run_task` 提交任务，通过 `freefall_task_status` 查询结果。没有连接客户端时只支持模拟执行。模拟执行仍可能采集或提交屏幕内容。
- `freefall_stop` 没有任务 ID 参数。多个客户端共用服务时，不能保证只取消 Keymote 提交的任务。重连后若任务状态未知，先核对结果，避免重复执行。
- Freefall 默认快捷键、屏幕采集范围和授权与 Keymote 分开管理。接入前需确认数据流向、确认界面和停止方式。参阅[安全说明](https://github.com/walidboulanouar/freefall/blob/main/SECURITY.md)。
- [项目基准报告](https://github.com/walidboulanouar/freefall/blob/main/BENCHMARKS.md)记录过模型在目标不清时直接删除测试对象的情况。其测试与 Skydive 的评测环境不同，不据此判断两者性能高低。

## 4. 留待下次讨论

1. 哪三个真实任务最常用？现有遥控器按键映射是否已经足够？
2. 能否接受独立安装 Freefall、授予屏幕权限及向视觉模型发送画面？
3. 是否优先独立验证提前转写或后台写入？评估结束录音到写入的延迟、额外请求数及错写风险。
4. 是否有必要让 Keymote 自身提供 MCP 服务，供 Codex 等工具请求遥控器确认或显示胶囊通知？此方向与调用 Freefall 分开评估。
