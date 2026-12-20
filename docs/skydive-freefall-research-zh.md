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

## 4. Token 用量与 API 费用估算

**预算结论**　按每天 100 次语音操作、其中 75 次由本机完成、每月使用 30 天估算，GPT-5.4 mini 的操作费用约为每月 4.63 美元。加上 300 分钟 GPT-Transcribe 转写，合计约 **5.98 美元/月**。如果这些语音本来就会经过 Keymote 转写，只计算新增操作费用即可。可将每月 5～10 美元作为这个使用场景的试验目标。

以下按 2026-12-20 调研时的标准短上下文 API 单价计算，均为美元。未发起真实付费调用。估算不含额外的普通听写、文本整理、联网搜索、工具服务费、重试和提前转写产生的重复请求。Skydive 订阅额度另计。

### 4.1 从公开数据看消耗来源

Freefall 的[基准报告](https://github.com/walidboulanouar/freefall/blob/main/BENCHMARKS.md)给出两组不同的参考数据。

- 小型测试应用中，GPT-6 Luna 规划方案的估算费用为每次 0.0012 美元，成功率约 87%。任务规模有限，不能据此外推真实办公成本。
- 动态屏幕模拟测试中，优化后滚动、问答、点击和搜索平均分别提交 0、3、5、5.4 张画面。后三类任务平均只调用一次规划模型，但判断界面变化和检查操作也可能用到图片。统计时应覆盖所有模型请求。

Freefall [默认配置](https://github.com/walidboulanouar/freefall/blob/main/src/freefall/config.py)将画面最长边设为 1,280 像素。按 [OpenAI 图像计量规则](https://developers.openai.com/api/docs/guides/images-vision/)，GPT-5.4 mini 在 high 模式下，未触发缩放限制的图片约消耗 `ceil(ceil(宽 / 32) × ceil(高 / 32) × 1.2)` 个输入 Token。

| 画面尺寸（像素） | 单张输入 Token | 提交 10 张 |
|---|---:|---:|
| 640 × 400 | 312 | 3,120 |
| 1,024 × 640 | 768 | 7,680 |
| 1,280 × 800 | 1,200 | 12,000 |
| 1,920 × 1,080 | 2,448 | 24,480 |

**持续上传的成本风险**　若每秒把一张 1,280 × 800 的画面作为独立图片提交，每小时就是 432 万输入 Token。按 GPT-5.4 mini 的价格，仅图像输入便需 3.24 美元/小时，每天 8 小时、每月 30 天合计 777.60 美元。这是普通图片 API 的压力测试假设，不能套用到 Skydive 实时视频或 Freefall 的实际账单。降低 JPEG 文件大小主要节省带宽，减少提交次数、裁剪区域和降低像素尺寸才能直接控制这里的图片用量。

### 4.2 Keymote 每天 100 次操作的预算样例

每行按一次任务中所有请求的累计输入与输出计量。输入包括系统提示词、用户指令、图片、控件信息和历史，输出包括计费的推理与操作指令。假设全程不命中缓存。语音转写在下一节单算。

| 操作场景 | 次/日 | 单次输入 Token | 单次输出 Token | GPT-5.4 mini 单次费用（美元） |
|---|---:|---:|---:|---:|
| Swift 本地规则，如设置音量 | 60 | 0 | 0 | 0 |
| 本地辅助功能定位已知控件 | 15 | 0 | 0 | 0 |
| 纯文本意图判断 | 10 | 700 | 100 | 0.00098 |
| 单张截图解释报错 | 10 | 2,550 | 500 | 0.00416 |
| 三轮视觉操作，如定位设置页 | 4 | 11,100 | 500 | 0.01058 |
| 跨应用任务，约 10～15 轮 | 1 | 63,000 | 3,000 | 0.06075 |

每日合计 139,900 输入、11,000 输出。每月合计 **4,197,000 输入、330,000 输出，共 4,527,000 Token**。每天仅一次的跨应用任务就占操作费用约 39%。若每天多做一次同等复杂的任务，月操作费用约增加 1.82 美元。

### 4.3 模型价格与月费用对比

按 [OpenAI API 价格表](https://developers.openai.com/api/docs/pricing/)和 [GPT-5.4 mini 模型页](https://developers.openai.com/api/docs/models/gpt-5.4-mini)记录单价。假设每次指令录音 6 秒，按 [GPT-Transcribe](https://developers.openai.com/api/docs/models/gpt-transcribe) 每分钟 0.0045 美元计，每月转写费用为 `100 × 6 ÷ 60 × 30 × 0.0045 = 1.35` 美元。

| 模型 | 输入/百万 | 缓存输入/百万 | 输出/百万 | 月操作费 | 含转写月合计 |
|---|---:|---:|---:|---:|---:|
| GPT-6 Luna | 0.10 | 0.01 | 0.50 | 0.58 | 1.93 |
| GPT-5.4 mini | 0.75 | 0.075 | 4.50 | 4.63 | 5.98 |
| GPT-6.1 Terra | 1.00 | 0.05 | 5.00 | 5.85 | 7.20 |
| GPT-6.2 Sol | 2.00 | 0.10 | 10.00 | 11.69 | 13.04 |
| GPT-6.3 Astra | 8.00 | 0.40 | 40.00 | 46.78 | 48.13 |

各行沿用同一用量以对比单价。实际的图像编码、推理长度、操作轮数和成功率随模型而变。复算时按模型分别计算 `(未缓存输入 × 输入单价 + 缓存输入 × 缓存单价 + 计费输出 × 输出单价) ÷ 1,000,000`，汇总后再加转写与工具费。缓存输入已包含在总输入时先扣除，推理用量已计入输出时不再重复相加。

### 4.4 若恢复开发，先验证成本控制

1. **按需调用。** 优先使用 Swift 规则和已知辅助功能控件。语义不明确时用轻量文本模型判断，只有明确授权的视觉任务才提交截图。复杂规划单独评估高性能模型。权限不足时停止，不自动扩大画面范围。
2. **减少重复输入。** 复用稳定提示词前缀，筛选控件，缩短历史，仅提交有意义的画面变化。空闲时不上传。提前转写单独测试延迟收益、重复计费和用户取消时的行为。
3. **试验限额。** 可先试用每任务最多 10 次模型请求、15 张画面、60 秒、预计费用 0.10 美元，任一触限暂停，月累计 10 美元时提醒。上表的长任务用于估算未设限时的开销，启用限额后可能无法一次完成。这些数字尚未配置到应用中。
4. **对账与验收。** 按任务和模型记录实际输入、缓存、输出、音频分钟数、图片数、重试、延迟及成功率，不记录画面或原文。若外部 MCP 未返回完整用量，标为未知并对照服务商账单。重点比较每个成功任务的总成本，计入失败尝试。

## 5. 留待下次讨论

1. 哪三个真实任务最常用？现有遥控器按键映射是否已经足够？
2. 能否接受独立安装 Freefall、授予屏幕权限及向视觉模型发送画面？
3. 是否优先独立验证提前转写或后台写入？评估结束录音到写入的延迟、额外请求数及错写风险。
4. 是否有必要让 Keymote 自身提供 MCP 服务，供 Codex 等工具请求遥控器确认或显示胶囊通知？此方向与调用 Freefall 分开评估。
