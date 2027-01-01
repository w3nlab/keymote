# 本地听写整理与助手验证

## 使用方式

在「模型管理 → 内容处理模型」下载 Qwen3 8B、Qwen3 14B 或 Gemma 4 E2B。也可从「管理 → 模型来源」获取指定的 Q4_K_M GGUF 文件后导入。Gemma 4 E2B 使用 Unsloth 的文本权重。两种用途共享一份安装文件。切换模型会释放旧的推理进程。语音识别使用独立的模型和进程。

- 「语音输入 → 语音识别」为听写和助手选择共用的识别模型。选择云端识别时，录音会发送到所选服务。
- 「语音输入 → 内容整理」选择本地或云端整理模型。快速模式跳过整理。失败时选择插入原文、重试或复制。
- 「语音输入 → 助手配置」位于「内容整理」下方。选择本地已安装的模型，或单独选择云端供应商和助手模型。点「试用助手」可直接输入问题。切换助手模型会结束当前助手会话。
- 在「模型管理 → 内容处理模型」点「用于整理」或「用于助手」可分别指定用途。云端可以使用供应商默认模型，也可以为同一供应商的不同用途分别指定模型。
- 使用 OpenAI 时，在「模型管理 → 云端模型供应商 → OpenAI API」启用并保存密钥，点「刷新账号模型」。也可以点「语音输入 → 语音识别」中 OpenAI 识别模型旁的刷新图标。「内容整理」和「助手配置」共用刷新后的列表。刷新只请求[账号模型列表](https://developers.openai.com/api/reference/resources/models/methods/list/)，不发送录音或文字。列表按用途筛选，超过 10 项时可搜索。「未列出」表示上次刷新没有在该用途下列出此模型。刷新保留现有选择，更换或清除密钥会清除本机缓存的模型列表。
- 本地助手支持语音与手动提问、选文、草稿、页面摘要和追问。模型只能生成文本。明确的系统操作仍走原有指令处理。助手本地模式不进行联网搜索、仓库查询或团队提交。
- 翻译和选区修改指令仍使用云端文本服务。
- 对比测试会顺序运行选定模型。普通听写可以中断本地对比测试。显式选择云端测试时会要求确认发送。

### Gemma 听写验证

使用Gemma 4 E2B Q4_K_M 权重在 Metal 上运行 7 条中文短句。测试从独立目录导入并核验 SHA-256，使用应用的提示词和本地推理进程。Gemma 4 E2B 能处理样例中的改口、去重和分行。这些样例用于验证接入，不代表整体准确率。

## 共享下载模块

SwiftPM 产品和目标均为 `KeymoteDownloads`。它只依赖系统框架。调用方构造 `DownloadFile(url:destination:size:sha256:)`，向主线程的 `DownloadQueue.shared.enqueue(id:files:finish:failure:)` 提交任务。每个模块使用独立 ID 前缀和专属文件路径。订阅 `current` 和 `queued` 展示运行状态。暂停调用 `cancel(_:keepingPartial: true)`，重新提交相同描述即可续传。取消会丢弃临时下载，已经验证并发布的文件由调用方管理。

队列按提交顺序工作，一次处理一组文件。实际收到的数据写入带摘要后缀的临时文件，每约 250 毫秒发布一次已写入字节数。多文件任务累计所有已完成文件的大小。恢复时校验 HTTP Content-Range，服务端返回完整响应会清空断点并重新计数。SHA-256 校验通过后原子替换目标文件。网络中断最多自动重试三次。重启后保留部分文件，用户点击继续恢复。

测试期间实际从 Hugging Face 获取 Qwen3 8B 的部分数据，检查进度发布和暂停。另从文件末尾续传 256 KiB 并比对原始文件。TinyASR 双文件完整下载得到 35 个递增字节读数，最终为 39,185,302 字节。上述验证覆盖界面订阅的数据源，未逐帧测量界面渲染。

## 实机结果

在 64 GB Apple Silicon 开发机上，用打包脚本生成的 llama.cpp b13833 辅助进程和 Metal 运行。每个模型使用 100 条合成样本，包括 10 个主题的模板变体，另对三种输入各连续测量 10 次。时间单位为秒，统计从生成请求到辅助进程返回的耗时。P95 取最近秩，10 次样本中等于最大值。

| 模型 | 15 字中位数 / P95 | 100 字中位数 / P95 | 310 字中位数 / P95 | 进程峰值 RSS |
| --- | --- | --- | --- | --- |
| Qwen3 8B | 1.37 / 2.15 | 6.32 / 7.26 | 9.45 / 11.10 | 6.41 GB |
| Qwen3 14B | 1.87 / 1.98 | 5.31 / 6.03 | 12.75 / 14.08 | 10.54 GB |

测试期间有其他编译和测试任务。RSS 不代表全部 GPU 内存。短句中位数达到首版目标，100 字和 310 字均超过原定目标。结果不代表其他设备的速度，或两款模型在相同空闲负载下的相对速度。

两款模型在明确的“三点不对四点”样本中都保留了“四点”。校对前有针对明确钟点改口的规则。部分无标点句仍有断句歧义，并出现过丢失问句语气、凭空添加列表编号的情况。客户端对数字、部分否定词和问句增加了保护。样本计时基于辅助进程的原始输出，不能视为人工质量评分。尚未完成 90% 人工可用率验收、低内存机型、云端真实付费对比或完整语音语料回归。

## 复测

在 apps/client 目录运行。模型放在 .build/lm/8.gguf 与 .build/lm/14.gguf。Gemma 可选用 .build/lm/gemma4.gguf，将 KEYMOTE_LANGUAGE_SIZE 设为 gemma4。设置 KEYMOTE_LANGUAGE_SMOKE=1 可仅运行 7 条代表性听写样本。测试安装目录是独立的临时路径。网络测试仅在显式设置对应环境变量后运行。

```sh
swift test
scripts/build-language.sh .build/lm/test -
KEYMOTE_HF_PROBE="$PWD/.build/lm" KEYMOTE_ASR_DOWNLOAD_PROBE=1 swift test --filter KeymoteDownloadsTests
KEYMOTE_ASSISTANT_PROBE="$PWD/.build/lm" swift test --filter offlineAssistantWorkerSmoke
# 直接读取已安装的 Qwen3-8B。若同时装有 Gemma 4 E2B，还会在助手问答前后测试本地整理。
KEYMOTE_INSTALLED_ASSISTANT_HELPER="$PWD/dist/Keymote.app/Contents/Helpers/keymote-language" swift test --filter offlineAssistantWorkerSmoke
for size in 8 14; do
  KEYMOTE_LANGUAGE_BENCH="$PWD/.build/lm" KEYMOTE_LANGUAGE_SIZE="$size" KEYMOTE_LANGUAGE_REPEATS=10 swift test --filter languageWorkerBenchmark
done
```

### Gemma 4 E2B 技术步骤回归

在应用中安装 Qwen3-ASR Q5 和 Gemma 4 E2B，构建应用后，从 apps/client 运行以下命令。测试使用系统合成语音和内存中的临时词条，不修改个人词典。

```sh
mkdir -p .build/lm
say -v Tingting -o .build/lm/mysql.wav --data-format=LEI16@16000 '现在按以下操作步骤操作。第一，打开 Docker 管理器。第二，看一下 MySQL 官方的镜像。第三，找到 MySQL 八点四最新的镜像。第四，将它下载。'
KEYMOTE_DICTATION_HELPERS="$PWD/dist/Keymote.app/Contents/Helpers" \
KEYMOTE_DICTATION_WAV="$PWD/.build/lm/mysql.wav" \
swift test --filter gemmaTechnicalDictation
```

合成录音分别以空关键词和 Docker、MySQL 两个关键词转写，再整理为四个编号步骤。检查模型保留产品名、版本号、时间和否定词。提供其他音频时，应使用相同内容。输出不包含粘贴到目标应用后的变化。

本次测试中，单独使用“盗卡”作为 Docker 的别名时，模型遗漏了“管理器”。改为“盗卡管理器”对应 Docker 管理器、“美色口”对应 MySQL 后，两处错误均得到修正。若只听到 Microsoft 八，缺少还原 MySQL 8.4 的信息，不应补出小版本或替换品牌。
