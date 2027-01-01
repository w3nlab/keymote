import KeymoteASR
import SriVibeCore
import SwiftUI

struct HistoryDetail: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: VoiceHistory
    @State var item: VoiceHistory.Entry
    @State private var draft = ""
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ObservedObject private var downloads = LanguageDownloads.shared
    @State private var local = false
    @State private var processedBy: String?
    @State private var elapsedMS: Int?
    @State private var selected: LanguageModel?
    @State private var provider = CloudProvider.openAI
    @State private var name = ""
    @State private var format = VoiceFormatting.automatic
    @State private var term: DictionaryEntry?
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var audioProvider: CloudProvider { model.cloudTranscriptionProvider }
    private var choices: [String] {
        let saved = provider == model.voiceOptions.textProvider ? model.configuration.polishingCloudConfiguration : model.cloudConfiguration(for: provider)
        return provider.modelChoices(.text, saved: saved)
    }
    private func run(audio: Bool) {
        busy = true
        processedBy = nil
        elapsedMS = nil
        status = ""
        task = Task {
            defer { busy = false }
            do {
                let result: String
                if audio, let data = item.audio {
                    let lang = model.configuration.speechRecognitionLanguage?.languageCode
                    let config = model.configuration
                    let hints = config.recognition.local ? config.smartVoice?.snapshot("").localTerms ?? [] : []
                    result = try await config.recognizer().transcribe(.init(audio: data, language: lang, keywords: hints)).text
                    if VoiceLanguageGuard.mismatchedTranscript(result, language: lang) {
                        throw VoiceTranscriptionError.unexpectedLanguage
                    }
                } else {
                    var config = model.cloudConfiguration(for: provider)
                    config.textModel = name
                    let request = TextProcessingRequest(
                        mode: .dictate, transcript: item.source, targetLanguage: nil,
                        selectedText: nil, style: item.scene ?? .general, subject: false, dictionary: [],
                        formatting: format)
                    let processor: any VoiceTextProcessor
                    if local {
                        var settings = model.voiceOptions
                        settings.localPolishingModel = selected
                        processor = LocalTextProcessor(settings: settings)
                    } else {
                        processor = CloudTextProcessor(provider: provider, configuration: config)
                    }
                    let started = Date()
                    let label = local ? "Local/" + (selected?.rawValue ?? "") : provider.rawValue + "/" + name
                    let generated = try await processor.process(request)
                    guard !VoiceLanguageGuard.changedLanguage(generated, request: request) else {
                        throw VoiceTranscriptionError.unexpectedLanguage
                    }
                    result = VoiceFormattingResult.resolve(generated, for: request)
                    processedBy = label
                    elapsedMS = Int(-started.timeIntervalSinceNow * 1000)
                }
                try Task.checkCancellation()
                draft = result
                status = l("已生成预览，确认后保存", "Preview ready. Save to confirm.")
            } catch { status = L10n.error(error, model.language) }
        }
    }
    private func commit(undo: Bool) {
        var next = item
        next.text = undo ? item.previous ?? item.text : draft
        next.previous = undo ? nil : item.text
        if undo {
            next.models = item.previousModels ?? item.models
            next.polishingMS = item.previousModels == nil ? item.polishingMS : item.previousPolishingMS
            next.previousModels = nil
            next.previousPolishingMS = nil
        } else {
            next.previousModels = item.models ?? ""
            next.previousPolishingMS = item.polishingMS
            if let processedBy {
                let recognition = item.models?.components(separatedBy: " · ").first ?? ""
                next.models = recognition + " · " + processedBy
                next.polishingMS = elapsedMS
            }
        }
        next.version = (item.version ?? 1) + 1
        let learn = !undo && model.voiceOptions.preferences.suggest && item.feedback != true && item.app != nil
        if learn { next.feedback = true }
        history.replace(next)
        guard !history.failed, history.entries.contains(next) else {
            status = l("无法保存", "Save failed")
            return
        }
        item = next
        processedBy = nil
        draft = next.text
        if learn, let app = item.app { model.voiceOptions.preferences.preferences[app, default: .init()].add(draft) }
    }
    private func difference(_ lhs: String, _ rhs: String) -> (String, String) {
        let prefix = zip(lhs, rhs).prefix { $0 == $1 }.count
        let a = lhs.dropFirst(prefix)
        let b = rhs.dropFirst(prefix)
        let suffix = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        return (String(a.dropLast(suffix)), String(b.dropLast(suffix)))
    }
    private func highlight(_ lhs: String, _ rhs: String) -> Text {
        let prefix = zip(lhs, rhs).prefix { $0 == $1 }.count
        let delta = difference(lhs, rhs).1
        return Text(String(rhs.prefix(prefix))) + Text(delta).bold().foregroundColor(KMTheme.link)
            + Text(String(rhs.dropFirst(prefix + delta.count)))
    }
    private func learn() {
        let base = draft == item.text ? item.raw ?? item.text : item.text
        let delta = difference(base, draft)
        var word = VoiceLearning.correction(base, draft) ?? DictionaryEntry()
        if word.term.isEmpty {
            word.term = delta.1
            word.aliases = delta.0
        }
        word.cloud = false
        word.source = "manual"
        word.hits = nil
        term = word
    }
    private func download(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Keymote.wav"
        if panel.runModal() == .OK, let url = panel.url {
            do { try data.write(to: url, options: .atomic) } catch { status = L10n.error(error, model.language) }
        }
    }
    var body: some View {
        SettingsSheet(l("对照与纠正", "Compare and correct"), scrolls: true, actions: {
            Button(l("完成", "Done")) { dismiss() }.buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
        }) {
            Text(
                [
                    item.app, item.scene.map { l($0.chineseName, $0.rawValue.capitalized) }, item.format?.title(model.language), item.delivery.map { L10n.delivery($0, model.language) }, item.models,
                    "v\(item.version ?? 1)",
                ].compactMap { $0 }.joined(separator: " · ")
            ).settingsNote()
            if let asr = item.recognitionMS, let ai = item.polishingMS {
                Text(l("识别 ", "Recognition ") + "\(asr) ms · " + l("整理 ", "Polishing ") + "\(ai) ms").settingsNote()
            }
            if let raw = item.raw {
                Text(l("原始转写", "Transcript")).sectionHeading()
                highlight(item.text, raw).textSelection(.enabled)
            } else {
                Text(l("仅有整理结果", "Result only")).settingsNote()
            }
            Text(l("已保存结果", "Saved result")).sectionHeading()
            highlight(item.raw ?? item.text, item.text).textSelection(.enabled)
            SettingsField(title: l("编辑结果", "Edit result"), text: $draft, kind: .multiline(height: 96))
            if draft != item.text { highlight(item.text, draft).textSelection(.enabled) }
            HStack {
                Button {
                    copied = VoiceHistory.copy(draft)
                    if !copied { status = l("复制失败", "Copy failed") }
                } label: {
                    Label(copied ? l("已复制", "Copied") : l("复制", "Copy"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                        .animation(reduced ? nil : .easeOut(duration: 0.16), value: copied)
                }
                .onChange(of: draft) { copied = false }
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                    copied = false
                }
                Button(l("纠正并学习…", "Learn correction…"), action: learn)
                Button(l("保存版本", "Save version")) { commit(undo: false) }.disabled(
                    draft.isEmpty || draft == item.text || busy)
                if item.previous != nil { Button(l("撤销", "Undo")) { commit(undo: true) } }
            }
            KMTheme.line.frame(height: 1)
            Toggle(l("在本机重新整理", "Polish locally"), isOn: $local).disabled(busy)
            Text((item.mode == .dictate && item.raw != nil ? l("使用原始转写。", "Using transcript. ") : l("使用已保存结果。", "Using saved text. ")) +
                 (local ? l("仅在本机处理。", "Processed locally.") : l("文本与场景将发送到云端供应商。", "Text and scene will be sent to the provider."))).settingsNote()
            HStack {
                if local {
                    SettingsSelector(title: l("本地模型", "Local model"), selection: $selected,
                                     choices: LanguageModel.allCases.filter(downloads.installed.contains),
                                     none: l("请选择", "Select")) { $0.rawValue }
                } else {
                    SettingsSelector(title: l("服务商", "Provider"), selection: $provider,
                                     choices: CloudProvider.allCases) { $0.title }
                    SettingsSelector(title: l("模型", "Model"), selection: $name, choices: choices,
                                     filterable: provider == .openAI) {
                        model.cloudConfiguration(for: provider).modelLabel($0, kind: .text, language: model.language)
                    }
                }
                SettingsSelector(title: l("格式", "Format"), selection: $format,
                                 choices: VoiceFormatting.allCases) { $0.title(model.language) }
                Button(l("重新整理", "Polish")) { run(audio: false) }.disabled(
                    busy || (local ? selected == nil : !model.cloudConfiguration(for: provider).isEnabled))
            }
            if let data = item.audio {
                HStack {
                    Button(l("下载 WAV", "Export WAV")) { download(data) }
                    Button(
                        model.configuration.recognition.local ? l("本地重转写", "Retranscribe locally") + " · " + model.configuration.recognition.model.title : l("发送录音重转写", "Retranscribe audio") + " · " + audioProvider.title + " / "
                            + model.configuration.speechCloudConfiguration.transcriptionModel
                    ) { run(audio: true) }.disabled(busy)
                    Button(l("删除录音", "Delete audio"), role: .destructive) {
                        var copy = item
                        copy.audio = nil
                        history.replace(copy)
                        if !history.failed { item = copy }
                    }.disabled(busy)
                }
            }
            if busy { SettingsLoading() }
            Text(status).settingsNote()
        }.frame(width: 700, height: 560)
            .onAppear {
                draft = item.text
                local = model.voiceOptions.polishingSource == .local || item.models?.contains(" · Local/") == true
                selected = model.voiceOptions.localPolishingModel ?? LanguageModel.allCases.first(where: downloads.installed.contains)
                provider = model.voiceOptions.textProvider
                name = choices.first ?? ""
                format = item.format ?? .automatic
            }
            .onChange(of: provider) { name = choices.first ?? "" }
            .onDisappear { task?.cancel() }
            .sheet(item: $term) { WordEditor(model: model, item: $0) }
    }
}
