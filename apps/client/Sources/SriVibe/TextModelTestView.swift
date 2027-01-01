import SwiftUI
import KeymoteASR
import SriVibeCore

struct TextModelTestView: View {
    @ObservedObject var model: AppModel
    let initial: LanguageModel?
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var format = VoiceFormatting.automatic
    @State private var local = Set<LanguageModel>()
    @State private var cloud = Set<CloudProvider>()
    @State private var confirm = false
    @State private var task: Task<Void,Never>?
    @State private var results: [ResultRow] = []
    @State private var original = ""
    @State private var current = ""
    private struct ResultRow: Identifiable {
        let id = UUID()
        let name: String
        var model: LanguageModel?
        var text = ""
        var stats = ""
        var failure = ""
    }
    private let examples = ["嗯那个我觉得我觉得现在识别挺好的就是希望能补一下标点",
                            "明天下午三点不对四点我们开个会", "第一写代码第二做测试第三发布",
                            "Keymote 不要修改 ASR 这部分可以吗"]
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var available: [LanguageModel] { LanguageModel.allCases.filter(LanguageModelStore.shared.installed) }
    private func polishingConfig(_ provider: CloudProvider) -> CloudProviderConfiguration {
        provider == model.voiceOptions.textProvider ? model.configuration.polishingCloudConfiguration : model.cloudConfiguration(for: provider)
    }
    private var providers: [CloudProvider] {
        CloudProvider.allCases.filter { polishingConfig($0).isReadyForText }
    }
    private func toggle<T: Hashable>(_ value: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) }, set: {
            if $0 { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
        })
    }

    var body: some View {
        SettingsSheet(l("内容整理对比测试","Compare polishing"), actions: {
            Button(l("完成","Done")) { dismiss() }.buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
        }) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsField(title: l("原始转写", "Transcript"), text: $input, kind: .multiline(height: 90))
                HStack {
                    Button(l("粘贴","Paste")) { input = NSPasteboard.general.string(forType: .string) ?? "" }
                    Menu(l("历史原文","History")) {
                        ForEach(model.voiceHistory.entries.filter { $0.mode == .dictate && $0.raw != nil }) { entry in
                            Button(String((entry.raw ?? "").prefix(45))) { input = entry.raw ?? "" }
                        }
                    }
                    Menu(l("示例","Examples")) { ForEach(examples, id: \.self) { t in Button(t) { input = t } } }
                    Button(l("清空","Clear")) { input = ""; results = [] }
                    Text(l("排版", "Format"))
                    SettingsSelector(title: l("排版", "Format"), selection: $format,
                                     choices: VoiceFormatting.allCases) { $0.title(model.language) }
                }
                HStack {
                    Text(l("本地","Local"))
                    ForEach(available) { item in Toggle(item.rawValue, isOn: toggle(item, in: $local)) }
                    if available.isEmpty { Text(l("尚未安装模型","No installed model")).settingsNote() }
                }
                ForEach(providers, id: \.self) { p in
                    Toggle(l("云端 · ","Cloud · ") + p.title + " / " + polishingConfig(p).textModel,
                           isOn: toggle(p, in: $cloud))
                }
            }.disabled(task != nil || confirm)
            HStack {
                if task != nil {
                    SettingsLoading()
                    Text(current)
                    Button(l("停止","Stop")) { task?.cancel() }
                } else {
                    Button(l("开始测试","Run tests")) {
                        if cloud.isEmpty { run() } else { confirm = true }
                    }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (local.isEmpty && cloud.isEmpty))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(results) { row in
                        Text(row.name).font(KMTheme.heading)
                        if row.failure.isEmpty {
                            difference(row.text).textSelection(.enabled)
                            Text(row.stats).settingsNote()
                            HStack {
                                Button(l("复制","Copy")) { _ = VoiceHistory.copy(row.text) }
                                if let item = row.model {
                                    Button(l("设为日常模型","Use for dictation")) { model.useLanguage(item); dismiss() }.disabled(task != nil)
                                }
                            }
                        } else { Text(row.failure).foregroundStyle(KMTheme.danger) }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(width: 720, height: 650)
        .onAppear {
            model.voiceHistory.trim()
            local = Set(available.filter { initial == nil || $0 == initial })
            format = model.voiceOptions.formatting ?? .automatic
        }
        .onDisappear { task?.cancel() }
        .alert(l("发送测试文本和允许的词典术语？","Send test text and approved terms?"), isPresented: $confirm) {
            Button(l("发送并测试","Send and test")) { run() }
            Button(l("取消","Cancel"), role: .cancel) {}
        } message: { Text(cloud.map(\.title).sorted().joined(separator: ", ")) }
    }

    private func difference(_ text: String) -> Text {
        var value = AttributedString(text)
        let source = Array(original), target = Array(text)
        if max(source.count, target.count) <= 3000 {
            for change in target.difference(from: source) {
                if case let .insert(offset, _, _) = change {
                    let i = value.characters.index(value.startIndex, offsetBy: offset)
                    value[i..<value.characters.index(after: i)].foregroundColor = KMTheme.link
                }
            }
        }
        return Text(value)
    }

    private func run() {
        original = input
        results = []
        let settings = model.voiceOptions.snapshot("")
        let request = TextProcessingRequest(mode: .dictate, transcript: original, targetLanguage: nil, selectedText: nil,
            style: .general, subject: false, dictionary: settings.terms, formatting: format)
        task = Task {
            defer {
                if !local.isEmpty && !LanguageRuntime.shared.busy { LanguageRuntime.shared.finishComparison() }
                task = nil
            }
            for item in available where local.contains(item) {
                if Task.isCancelled { return }
                if LanguageRuntime.shared.busy { current = l("模型忙","Model busy"); results.append(ResultRow(name: item.rawValue, failure: current)); return }
                LanguageRuntime.shared.unload()
                var config = settings
                config.localPolishingModel = item
                config.languageModelLoadPolicy = .automatic
                for pass in 0...1 {
                    if Task.isCancelled { return }
                    current = item.rawValue + (pass == 0 ? l(" · 首次"," · First") : l(" · 连续"," · Warm"))
                    let start = Date()
                    do {
                        let reply = try await LocalTextProcessor(settings: config, testing: true).generate(request)
                        try Task.checkCancellation()
                        let text = VoiceFormattingResult.resolve(reply.text ?? "", for: request)
                        let stats = (reply.device ?? "—") + String(format: l(" · 加载 %.2fs · 首字 %.2fs · 处理 %.2fs · 总计 %.2fs · %.1f tok/s · 峰值 %.2f GB",
                            " · Load %.2fs · First token %.2fs · Process %.2fs · Total %.2fs · %.1f tok/s · Peak %.2f GB"),
                            reply.load ?? 0, reply.first ?? 0, reply.elapsed ?? 0, -start.timeIntervalSinceNow, reply.speed ?? 0, Double(reply.peak ?? 0)/1e9)
                        results.append(ResultRow(name: current, model: item, text: text, stats: stats))
                    } catch is CancellationError {
                        if !Task.isCancelled { results.append(ResultRow(name: current, failure: l("已让出模型处理听写或助手请求","Interrupted by a foreground request"))) }
                        return
                    } catch {
                        if !Task.isCancelled { results.append(ResultRow(name: current, failure: error.localizedDescription)) }
                        if LanguageRuntime.shared.busy { return }
                        break
                    }
                }
            }
            for provider in providers where cloud.contains(provider) {
                if Task.isCancelled { return }
                let config = polishingConfig(provider)
                current = provider.title + " / " + config.textModel
                let start = Date()
                do {
                    let raw = try await CloudTextProcessor(provider: provider, configuration: config).process(request)
                    try Task.checkCancellation()
                    results.append(ResultRow(name: current, text: VoiceFormattingResult.resolve(raw, for: request),
                        stats: String(format: l("总计 %.2fs · 其他指标不可用","Total %.2fs · Other metrics unavailable"), -start.timeIntervalSinceNow)))
                } catch {
                    if !Task.isCancelled { results.append(ResultRow(name: current, failure: error.localizedDescription)) }
                }
            }
        }
    }
}
