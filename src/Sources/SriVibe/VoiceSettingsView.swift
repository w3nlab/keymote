import AVFoundation
import KeymoteASR
import SwiftUI
import SriVibeCore

// Keep the original native names used by saved sessions and translation prompts.
// Localized menu labels never become part of the prompt.
struct TranslationPreset {
    let abbreviation: String
    let native: String
    let chinese: String
    let english: String

    static let all: [Self] = {
        let zh = Locale(identifier: "zh-Hans")
        let en = Locale(identifier: "en")
        let codes = "en ja ko ar fr de es pt it ru hi th vi id ms tr fa he nl pl sv da fi nb el cs hu ro uk bn ur ta fil sw ca sk bg hr sr sl lt lv et is ga km lo my ne pa te gu ml mr kn si am az ka hy uz kk".split(separator: " ")
        var items = codes.compactMap { code -> Self? in
            let id = String(code)
            guard let native = Locale(identifier: id).localizedString(forLanguageCode: id),
                  let chinese = zh.localizedString(forLanguageCode: id),
                  let english = en.localizedString(forLanguageCode: id) else { return nil }
            return Self(abbreviation: id.uppercased(), native: native, chinese: chinese, english: english)
        }
        items.insert(contentsOf: [
            Self(abbreviation: "简中", native: "简体中文", chinese: "简体中文", english: "Simplified Chinese"),
            Self(abbreviation: "繁中", native: "繁體中文", chinese: "繁体中文", english: "Traditional Chinese")
        ], at: 0)
        return items
    }()

    private static let abbreviations: [String: String] = {
        var names = ["中文": "ZH", "chinese": "ZH", "zh-cn": "简中", "zh-tw": "繁中",
                     "zh-hans": "简中", "zh-hant": "繁中", "português (brasil)": "PT"]
        for item in all {
            for name in [item.native, item.english, item.chinese] {
                names[name.lowercased()] = item.abbreviation
            }
        }
        return names
    }()

    static func shortName(_ language: String) -> String {
        let key = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let code = abbreviations[key] { return code }
        return String(key.prefix(2)).uppercased()
    }

    func label(_ language: AppLanguage) -> String {
        let name = language.resolved() == .chinese ? chinese : english
        return name == native ? name : "\(name) · \(native)"
    }

    func matches(_ names: [String]) -> Bool {
        names.contains { name in
            let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return [native, chinese, english].contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
    }

    static func available(excluding names: [String]) -> [Self] {
        all.filter { !$0.matches(names) }
    }
}

struct VoiceSettingsView: View {
    @ObservedObject var model: AppModel
    let showCloud: () -> Void
    let showLocal: () -> Void
    let showLanguage: () -> Void
    @ObservedObject private var languageDownloads = LanguageDownloads.shared
    @ObservedObject private var downloads = LocalModelManager.shared
    let showPermissions: () -> Void
    @State private var panel: Panel?
    @State private var testingPolish = false
    private var options: Binding<VoiceConfiguration> { $model.voiceOptions }
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private func cloudModelPicker(_ title: String, provider: CloudProvider, kind: ModelKind,
                                  selection: Binding<String?>) -> some View {
        let saved = model.cloudConfiguration(for: provider)
        let defaultName = kind == .transcription ? saved.transcriptionModel : saved.textModel
        let presets = provider.modelChoices(kind, saved: saved)
        let extra = selection.wrappedValue.flatMap { !presets.contains($0) && !$0.isEmpty ? [$0] : nil } ?? []
        let label = defaultName.isEmpty ? l("请选择模型", "Select model")
            : l("默认 · ", "Default · ") + saved.modelLabel(defaultName, kind: kind, language: model.language)
        let detail = saved.openAIModels.map { catalog in
            l("账号列出 \(catalog[kind].count) 个模型", "\(catalog[kind].count) models listed for this account")
        }
        return SettingsRow(title: title, detail: detail) {
            HStack(spacing: 6) {
                SettingsSelector(title: title, selection: selection, choices: extra + presets,
                                 none: label, filterable: provider == .openAI) {
                    saved.modelLabel($0, kind: kind, language: model.language)
                }
                if provider == .openAI && kind == .transcription {
                    OpenAIModelRefresh(model: model, compact: true)
                }
            }
        }
    }

    private var polishReady: Bool {
        let v = model.voiceOptions
        if !v.ai || v.preferences.quality == "quick" { return true }
        if v.usesLocalPolish { return v.localPolishingModel.map(languageDownloads.installed.contains) == true && LanguageRuntime.available }
        return model.configuration.polishingCloudConfiguration.isReadyForText
    }

    private var setup: some View {
        let audioReady = model.configuration.recognitionReady
        let textReady = polishReady
        let canDictate = audioReady && (textReady || (model.configuration.recognition.local && !model.voiceOptions.usesLocalPolish))
        return SettingsSection(title: l("开始使用", "Get started"), symbol: "checklist") {
            Label(canDictate ? l("听写模型已选择","Dictation models selected") : l("听写模型未配置完整","Dictation setup incomplete"),
                  systemImage: canDictate ? "checkmark.circle" : "exclamationmark.circle")
            if !model.microphoneGranted || !model.accessibilityGranted || !model.inputMonitoringGranted {
                Button(l("检查麦克风、辅助功能和输入权限…","Review microphone, accessibility and input permissions…"), action: showPermissions)
            }
            if !audioReady { Button(l("管理本地模型…", "Manage local models…"), action: showLocal) }
            if !textReady && model.voiceOptions.usesLocalPolish {
                Button(l("管理内容处理模型…", "Manage text models…"), action: showLanguage)
            } else if !textReady || !audioReady {
                Button(l("配置与测试云端模型供应商…", "Configure and test cloud models…"), action: showCloud)
                Text(l("本地听写无需密钥。AI 整理、翻译、代码输入与选区修改需要文本模型。", "Local dictation needs no key. Polishing, translation, code input and editing require a text model."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 12) {
                SettingsPageHeader(l("语音输入", "Voice"), actions: {
                    Toggle(l("智能语音输入", "Smart voice input"), isOn: options.enabled).labelsHidden()
                })
                SettingsNotice(text: l("本地识别时录音留在本机。云端识别时录音和授权的词典术语将发送至所选服务。本地整理不上传文本。云端整理、翻译与修改会向所选文本服务发送本次转写、场景和授权的词典。代码输入、选区修改与助手可附带选中文字。普通听写时，AI 整理会自动附带光标前最多 200、后最多 80 个 UTF-16 单位的正文，终端和密码框除外。", "Local recognition keeps audio on this Mac. Cloud recognition sends audio from the selected microphone and supported dictionary hints when you finish. Local polishing stays on this Mac. Cloud processing sends the current transcript, scene, approved terms and, for code input, edits or assistant requests, selected text to your text provider. AI dictation automatically includes up to 200 UTF-16 units before and 80 after the cursor in verified fields, excluding terminals and secure fields."), symbol: "lock")
            }
            if model.voiceOptions.enabled {
                if !model.microphoneGranted || !model.accessibilityGranted || !model.inputMonitoringGranted ||
                    (model.voiceOptions.ai && !polishReady) ||
                    !model.configuration.recognitionReady {
                    setup
                }
                shortcuts
                recognition
                polishing
                assistant
                SettingsSection(title: l("个性化","Personalization"), symbol: "slider.horizontal.3") {
                    if model.dictionaryError {
                        Text(l("词典无法读写，请检查钥匙串和磁盘权限。","Dictionary unavailable. Check Keychain and disk permissions.")).foregroundStyle(KMTheme.warning)
                    }
                    if model.voiceOptions.words.contains(where: { $0.pending && ($0.hits ?? 0) >= 2 }) {
                        Button(l("查看重复纠正的候选词","Review repeated corrections")) { panel = .dictionary }
                    }
                    SettingsList {
                        ForEach([Panel.styles, .dictionary, .advanced], id: \.self) { item in
                            SettingsLink(title: panelTitle(item), value: l("管理", "Manage")) {
                                panel = item
                            }
                        }
                    }
                }
            }
            SettingsSection(title: l("语音历史记录", "Voice history"), symbol: "clock") {
                SettingsSwitch(title: l("在本机保存历史记录", "Save results on this Mac"),
                               detail: l("默认在本机加密保存结果、原始转写和录音。关闭后仍保留已有记录。", "Results, transcripts and audio are encrypted locally by default. Turning this off keeps existing entries."),
                               isOn: Binding(get: { model.voiceOptions.saveHistory != false }, set: { model.voiceOptions.saveHistory = $0 }))
                if model.voiceOptions.saveHistory != false {
                    SettingsSwitch(title:l("保存原始转写","Keep transcripts"),isOn:options.preferences.original)
                    SettingsSwitch(title:l("保存录音","Keep audio"),detail:l("本机加密，最多 16 MiB，7 天到期。关闭后停止新增。","Encrypted locally for up to 7 days or 16 MiB. Turning off stops new saves."),isOn:options.preferences.audio)
                    HStack {
                        let limit = l("最多保留", "Limit")
                        let retention = l("期限", "Retention")
                        Text(limit)
                        SettingsSelector(title: limit, selection: options.preferences.limit,
                                         choices: [25, 50, 100, 200]) { String($0) }
                        Text(retention)
                        SettingsSelector(title: retention, selection: options.preferences.days,
                                         choices: [0, 7, 30, 90]) { $0 == 0 ? l("不限", "Unlimited") : String($0) + l(" 天", " days") }
                    }
                }
                SettingsLink(title: panelTitle(.history), value: l("查看", "View")) { panel = .history }
            }
        }
        .sheet(item: $panel) { panelContent($0) }
    }

    @ViewBuilder func panelContent(_ item: Panel) -> some View {
        if item == .history {
            VoiceHistoryView(model:model, history: model.voiceHistory, chinese: model.language == .chinese)
        } else {
            SettingsSheet(panelTitle(item), scrolls: true, actions: {
                Button(l("完成", "Done")) { panel = nil }
                    .buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
            }) {
                switch item {
                case .languages: languages
                case .styles: WritingStylesView(model: model)
                case .dictionary: VocabularyView(model: model)
                case .advanced: AdvancedSettings(model: model, metrics: model.metrics)
                case .assistant: AssistantView(model: model)
                case .history: EmptyView()
                }
            }
            .frame(width: 660, height: 500)
        }
    }

    enum Panel: String, Identifiable {
        case languages, dictionary, styles, history, advanced, assistant
        var id: String { rawValue }
    }

    private func panelTitle(_ item: Panel) -> String {
        switch item {
        case .languages: l("翻译语言", "Translation languages")
        case .dictionary: l("个人词典", "Personal dictionary")
        case .styles: l("应用写作场景", "App writing styles")
        case .advanced: l("输入、学习与统计","Input, learning and statistics")
        case .assistant: model.voiceOptions.usesLocalAssistant
            ? l("试用助手", "Try assistant") : l("助手与联网查询","Assistant and search")
        case .history: l("历史记录", "History")
        }
    }

    private var shortcuts: some View {
        Group {
            SettingsSection(title: l("键盘快捷键", "Keyboard shortcuts"), symbol: "keyboard") {
                SettingsSwitch(title: l("全局键盘快捷键", "Global shortcuts"), isOn: options.keyboard)
                if model.voiceOptions.keyboard {
                    keyRow(l("普通输入或结束","Dictate or finish"), ["Fn"])
                    keyRow(l("翻译","Translate"), ["Fn", l("左 Shift","Left Shift")],
                           detail: l("按住 Fn，再点按左 Shift 循环切换目标语言。", "Keep holding Fn and tap Left Shift again to cycle through languages."))
                    keyRow(l("助手或修改选中文字","Assistant or edit selection"), ["Fn", "Space"])
                    keyRow(l("代码输入","Code input"), ["Fn", "`"],
                           detail: l("说出 SQL 或其他代码需求，按 Fn 结束。转写和可编辑的选区会发送给云端文本模型。只输入，不执行。",
                                     "Describe code and press Fn to finish. The cloud text model receives the transcript and editable selection. Keymote inserts the code without running it."))
                    keyRow(l("取消","Cancel"), ["Esc"])
                    if !model.shortcutReady {
                        Button(l("检查辅助功能与输入监控权限","Check Accessibility and Input Monitoring")) { model.refreshPermissions(request: true) }
                    }

                }
            }
            SettingsSection(title: "Apple Siri Remote", symbol: "appletvremote.gen4") {
                SettingsSwitch(title: l("启用遥控器语音输入","Enable remote voice input"), isOn: options.remote)
                if model.voiceOptions.remote {
                    SettingsRow(title: l("普通输入或结束","Dictate or finish")) { Text(l("轻按 Siri","Tap Siri")) }
                    SettingsRow(title: l("翻译","Translate"), detail: l("使用方向键切换语言","Use the arrows to change language")) { Text(l("长按 Siri","Hold Siri")) }
                    SettingsRow(title: l("修改选中文字","Edit selection")) { Text(l("双击 Siri","Double tap Siri")) }
                    SettingsRow(title: l("取消","Cancel")) { Text(l("返回键","Back")) }
                    SettingsSwitch(title: l("优先使用语音手势","Prioritize voice gestures"),
                                   detail: l("覆盖冲突的 Siri 自定义操作","Overrides conflicting custom Siri actions"), isOn: options.overrideSiri)
                    if model.siriMappingConflict && !model.voiceOptions.overrideSiri {
                        Text(l("当前配置有冲突，已保留原 Siri 按键操作。","Custom Siri bindings are active for this profile.")).foregroundStyle(KMTheme.warning)
                    }
                }
            }
        }
    }

    private func keyRow(_ title: String, _ keys: [String], detail: String? = nil) -> some View {
        SettingsRow(title: title, detail: detail) {
            HStack(spacing: 5) {
                ForEach(keys, id: \.self) { key in
                    Text(key).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 25)
                        .background(KMTheme.card, in: KMTheme.fieldShape)
                        .fieldBorder()
                }
            }
        }
    }

    private func setting<T>(_ key: WritableKeyPath<RecognitionSettings,T>) -> Binding<T> {
        Binding(get: { model.configuration.recognition[keyPath:key] }, set: { value in
            var options = model.configuration.recognition
            options[keyPath:key] = value
            if options.local && !downloads.installed.contains(options.model),
               let first = ASRModel.allCases.first(where: downloads.installed.contains) { options.model = first }
            model.setRecognition(options)
        })
    }

    @ViewBuilder private var recognitionPicker: some View {
        let config = model.configuration.recognition
        SettingsRow(title: l("识别方式","Recognition")) {
            SettingsTabs(title: l("识别方式", "Recognition"), selection: setting(\.local), options: [
                (true, l("本地", "Local")), (false, l("云端", "Cloud"))
            ]).frame(width: 160)
        }
        if config.local {
            if !downloads.installed.isEmpty {
                SettingsRow(title: l("识别模型","Speech model"), detail: model.localDevice) {
                    SettingsSelector(title: l("识别模型","Speech model"), selection: setting(\.model),
                        choices: ASRModel.allCases.filter(downloads.installed.contains)) { $0.title }
                }
            }
            SettingsRow(title: l("实时预览","Live preview"),
                        detail: l("仅在录音胶囊上方显示，结束后识别完整录音。","Shown above the capsule. The full recording is transcribed when you stop.")) {
                SettingsSelector(title: l("实时预览","Live preview"),
                    selection: Binding(get: { config.previewIntervalMS ?? 500 }, set: { value in
                        var updated = config
                        updated.previewIntervalMS = value
                        model.setRecognition(updated)
                    }), choices: [0, 300, 500, 1000]) { $0 == 0 ? l("关闭","Off") : "\($0) ms" }
            }
            Button(l("管理与对比识别模型…","Manage and compare speech models…"),action:showLocal)
            DisclosureGroup(l("高级设置","Advanced settings")) {
                VStack(alignment: .leading, spacing: 16) {
                    SettingsSwitch(title:l("GPU 加速","GPU acceleration"),
                        detail: config.model.supportsMetal ? l("优先 Metal，不可用时使用 CPU。","Prefer Metal with CPU fallback.") : l("当前模型仅支持 CPU。","This model uses CPU only."),
                        isOn:setting(\.metal)).disabled(!config.model.supportsMetal)
                    SettingsSwitch(title:l("后台预加载","Preload in background"),isOn:setting(\.preload))
                    if config.model == .tiny {
                        SettingsRow(title:l("解码宽度","Beam width"), detail:l("仅识别中文，输出简体。","Chinese only, simplified output.")) {
                            SettingsSelector(title:"Beam",selection:setting(\.beam),choices:[1,4]) { String($0) }
                        }
                    }
                }
            }
        } else {
            let audio = l("识别供应商","Speech provider")
            SettingsRow(title: audio) {
                SettingsSelector(title: audio, selection: Binding(get: { model.cloudTranscriptionProvider }, set: model.setCloudTranscriptionProvider),
                                 choices: CloudProvider.allCases.filter(\.supportsTranscription)) { $0.title }
            }
            cloudModelPicker(l("识别模型", "Speech model"), provider: model.cloudTranscriptionProvider,
                kind: .transcription, selection: Binding(get: { model.configuration.cloudTranscriptionModel },
                                                       set: model.setCloudTranscriptionModel))
        }
    }

    var recognition: some View {
        SettingsSection(title: l("语音识别","Speech recognition"), symbol: "waveform") {
            RecognitionAudioSettings(model: model)
            KMTheme.line.frame(height: 1)
            let spoken = l("输入语言","Spoken language")
            SettingsRow(title: spoken) {
                SettingsSelector(title: spoken, selection: Binding(get: { model.speechRecognitionLanguage }, set: model.setSpeechRecognitionLanguage),
                                 choices: [.automatic, .englishUS, .chineseSimplified]) { language in
                    switch language {
                    case .automatic: l("自动","Automatic")
                    case .englishUS: "English"
                    case .chineseSimplified: "简体中文"
                    }
                }
            }
            SettingsLink(title: panelTitle(.languages), value: model.voiceOptions.languages.first ?? "") { panel = .languages }
            recognitionPicker
        }
    }

    private var cloudTextProvider: some View {
        let title = l("云端文本供应商", "Cloud text provider")
        return SettingsRow(title: title) {
            SettingsSelector(title: title, selection: Binding(get: { model.voiceOptions.textProvider },
                set: { model.voiceOptions.selectTextProvider($0) }), choices: CloudProvider.allCases) { $0.title }
        }
    }

    var polishing: some View {
        let config = model.voiceOptions
        let local = config.polishingSource == .local
        return SettingsSection(title: l("内容整理", "Text polishing"), symbol: "text.alignleft") {
            SettingsSwitch(title: l("启用 AI 整理", "Polish dictation with AI"), isOn: options.ai)
            if config.ai {
                let source = l("整理方式", "Polishing source")
                SettingsRow(title: source) {
                    SettingsTabs(title: source, selection: Binding(
                        get: { config.polishingSource ?? .cloud }, set: { model.voiceOptions.polishingSource = $0 }
                    ), options: [(PolishSource.local, l("本地", "Local")), (.cloud, l("云端", "Cloud"))])
                    .frame(width: 160)
                }
                if local {
                    let title = l("整理模型", "Polishing model")
                    let models = LanguageModel.allCases.filter(languageDownloads.installed.contains)
                    if models.isEmpty {
                        Text(l("请先下载或导入内容处理模型。", "Download or import a text model first.")).settingsNote()
                    } else {
                        SettingsRow(title: title) {
                            SettingsSelector(title: title, selection: options.localPolishingModel,
                                             choices: models.map(Optional.some)) { $0?.rawValue ?? l("请选择", "Select") }
                        }
                    }
                } else {
                    cloudTextProvider
                    cloudModelPicker(l("整理模型", "Polishing model"), provider: config.textProvider,
                                     kind: .text, selection: options.polishingCloudModel)
                }
                let formatting = l("智能排版", "Smart formatting")
                SettingsRow(title: formatting, detail: l("口述排版要求优先。", "Spoken formatting requests take priority.")) {
                    SettingsSelector(title: formatting, selection: Binding(
                        get: { config.formatting ?? .automatic }, set: { model.voiceOptions.formatting = $0 }
                    ), choices: VoiceFormatting.allCases) { $0.title(model.language) }
                }
                if config.preferences.quality == "quick" {
                    Text(l("快速模式跳过整理。", "Quick mode skips polishing.")).settingsNote()
                } else if local {
                    Text(l("整理失败时显示原文，不自动上传。", "Failures show the transcript without uploading.")).settingsNote()
                } else if model.configuration.recognition.local {
                    Text(l("云端整理会发送文本和允许的上下文。未配置时直接输出本地转写。", "Cloud polishing sends text and approved context. Without a provider, local dictation stays verbatim.")).settingsNote()
                }
                HStack {
                    Button(l("管理内容处理模型…","Manage text models…"), action: showLanguage)
                    Button(l("测试整理效果…","Test polishing…")) { testingPolish = true }
                }
                .sheet(isPresented: $testingPolish) {
                    TextModelTestView(model: model, initial: config.localPolishingModel)
                }
            }
            DisclosureGroup(l("高级设置", "Advanced settings")) {
                VStack(alignment: .leading, spacing: 16) {
                    if config.ai && local {
                        SettingsRow(title: l("加载策略", "Loading")) {
                            SettingsSelector(title: l("加载策略","Loading"), selection: Binding(
                                get: { config.languageModelLoadPolicy ?? .automatic }, set: { model.voiceOptions.languageModelLoadPolicy = $0 }
                            ), choices: LanguageLoadPolicy.allCases) { policy in
                                switch policy {
                                case .automatic: l("自动 · 空闲 5 分钟释放","Auto · release after 5 min")
                                case .resident: l("常驻内存","Keep loaded")
                                case .economical: l("节省内存","Load on demand")
                                }
                            }
                        }
                        SettingsSwitch(title: l("内容整理 Metal 加速", "Metal for polishing"), isOn: Binding(
                            get: { config.languageModelMetal ?? true }, set: { model.voiceOptions.languageModelMetal = $0 }))
                    }
                    SettingsSwitch(title: l("在本机检查输入位置和重复内容","Check cursor position and repeated text locally"), isOn: options.context)
                    if !config.ai || local { cloudTextProvider }
                    Text(l("翻译和选区修改使用云端文本服务。助手模型在下方单独配置。",
                           "Translation and selection edits use the cloud. Choose the assistant model separately below.")).settingsNote()
                }
            }
        }
    }

    var assistant: some View {
        let config = model.voiceOptions
        let provider = config.resolvedAssistantProvider
        let source = l("助手方式", "Assistant source")
        let title = l("助手模型", "Assistant model")
        return SettingsSection(title: l("助手配置", "Assistant settings"), symbol: "sparkles") {
            SettingsSwitch(title: l("启用语音助手", "Enable voice assistant"),
                detail: l("按 Fn + 空格或双击 Siri 提问。与听写共用上方的语音识别设置。",
                          "Press Fn + Space or double-press Siri. The assistant shares speech recognition with dictation."),
                isOn: options.preferences.assistant)
            SettingsRow(title: source) {
                SettingsTabs(title: source, selection: Binding(
                    get: { config.assistantSource ?? .cloud }, set: { model.voiceOptions.assistantSource = $0 }
                ), options: [(PolishSource.local, l("本地", "Local")), (.cloud, l("云端", "Cloud"))])
                .frame(width: 160)
            }
            if config.usesLocalAssistant {
                let installed = LanguageModel.allCases.filter(languageDownloads.installed.contains)
                if installed.isEmpty {
                    Text(l("请先下载或导入内容处理模型。", "Download or import a text model first.")).settingsNote()
                } else {
                    SettingsRow(title: title) {
                        SettingsSelector(title: title, selection: options.localAssistantModel, choices: installed,
                            none: l("请选择已安装的模型", "Select installed model")) { $0.rawValue }
                    }
                }
                if model.configuration.recognition.local {
                    Text(l("语音识别和助手回答都在本机完成，不联网搜索。",
                           "Speech recognition and answers run on this Mac without web search.")).settingsNote()
                } else {
                    Text(l("助手在本机生成回答，不联网搜索。录音仍由上方选择的云端服务转写。",
                           "Answers stay on this Mac without web search. Audio still goes to the selected cloud speech provider.")).settingsNote()
                }
            } else {
                let label = l("助手供应商", "Assistant provider")
                SettingsRow(title: label) {
                    SettingsSelector(title: label, selection: Binding(get: { provider },
                        set: { model.voiceOptions.selectAssistantProvider($0) }), choices: CloudProvider.allCases) { $0.title }
                }
                cloudModelPicker(title, provider: provider, kind: .text, selection: options.assistantCloudModel)
                SettingsSwitch(title: l("助手联网搜索", "Assistant web search"),
                    detail: l("联网问答使用 OpenAI，可能产生额外费用。", "Web answers use OpenAI and may cost extra."),
                    isOn: options.preferences.search)
                if !model.configuration.assistantCloudConfiguration.isReadyForText {
                    Text(l("请选择助手模型，并在云端供应商中配置密钥。", "Choose an assistant model and configure its provider credentials.")).settingsNote()
                }
            }
            HStack {
                if config.usesLocalAssistant {
                    Button(l("管理内容处理模型…", "Manage text models…"), action: showLanguage)
                } else {
                    Button(l("配置云端供应商…", "Configure cloud providers…"), action: showCloud)
                }
                Button(l("试用助手…", "Try assistant…")) { panel = .assistant }
            }
        }
    }

    private var languages: some View {
        let choices = TranslationPreset.available(excluding: model.voiceOptions.languages)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(l("第一项是默认翻译语言，可拖动或使用箭头排序。", "The first language is the default. Drag or use the arrows to reorder.")).settingsNote()
                Spacer()
                Menu {
                    ForEach(choices, id: \.native) { item in
                        Button(item.label(model.language)) {
                            guard !item.matches(model.voiceOptions.languages) else { return }
                            model.voiceOptions.languages.append(item.native)
                        }
                    }
                } label: {
                    Label(choices.isEmpty ? l("已全部添加", "All added") : l("添加语言", "Add language"), systemImage: "plus")
                }
                .fixedSize()
                .disabled(choices.isEmpty)
            }
            ForEach(model.voiceOptions.languages, id: \.self) { name in
                HStack {
                    Text(name).font(KMTheme.control)
                    Spacer()
                    Button { move(name, -1) } label: { Image(systemName: "arrow.up") }
                        .accessibilityLabel(l("上移", "Move up")).disabled(name == model.voiceOptions.languages.first)
                    Button { move(name, 1) } label: { Image(systemName: "arrow.down") }
                        .accessibilityLabel(l("下移", "Move down")).disabled(name == model.voiceOptions.languages.last)
                    Button(role: .destructive) { model.voiceOptions.languages.removeAll { $0 == name } } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel(l("移除", "Remove") + " " + name)
                        .disabled(model.voiceOptions.languages.count == 1)
                }
                .buttonStyle(SettingsAction(kind: .icon))
                .padding(8).settingsSurface()
                .draggable(name)
                .dropDestination(for: String.self) { items, _ in
                    guard let item = items.first, let i = model.voiceOptions.languages.firstIndex(of: item),
                          let j = model.voiceOptions.languages.firstIndex(of: name) else { return false }
                    move(item, j-i)
                    return true
                }
            }

        }
    }

    private func move(_ name: String, _ offset: Int) {
        var values = model.voiceOptions.languages
        guard let i = values.firstIndex(of: name), values.indices.contains(i+offset) else { return }
        values.remove(at: i)
        values.insert(name, at: i+offset)
        model.voiceOptions.languages = values
    }

}

extension WritingContext {
    var chineseName: String {
        switch self {
        case .general: "通用"
        case .chat: "聊天"
        case .email: "邮件"
        case .assistant: "AI 对话"
        case .development: "开发"
        case .document: "文档"
        case .notes: "笔记"
        case .terminal: "终端"
        case .coding: "AI 编程"
        }
    }
}

private struct RecognitionAudioSettings: View {
    @ObservedObject var model: AppModel
    @State private var showNoiseTest = false
    @State private var inputs = VoiceAudio.inputs
    private var prefs: Binding<AdvancedVoice> { $model.voiceOptions.preferences }
    private var values: AdvancedVoice { model.voiceOptions.preferences }
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSwitch(title: l("本地降噪与人声检测", "Local noise suppression and voice detection"),
                detail: l("抑制回声和背景噪声，整段无人声时不上传。蓝牙麦克风跳过系统降噪，仍会检测人声。",
                          "Reduce echo and noise and skip uploads without speech. Bluetooth microphones skip system noise suppression but still detect speech."),
                isOn: Binding(get: { values.usesLocalVoiceProcessing },
                              set: { model.voiceOptions.preferences.localVoiceProcessing = $0 }))
            let environment = l("录音环境", "Recording environment")
            SettingsRow(title: environment, detail: values.usesLocalVoiceProcessing
                ? l("自动模式在录音开始后检测。手动选择会保留，下次录音生效。",
                    "Automatic detection starts with recording. Manual choices apply from the next recording.")
                : l("开启上方的降噪开关后生效。", "Enable noise suppression above to use this setting.")) {
                SettingsSelector(title: environment, selection: Binding(
                    get: { values.recordingEnvironment ?? .automatic },
                    set: { model.voiceOptions.preferences.recordingEnvironment = $0 }
                ), choices: RecordingEnvironment.allCases) { $0.title(model.language == .chinese) }
                    .disabled(!values.usesLocalVoiceProcessing)
            }
            SettingsRow(title: l("麦克风", "Microphone")) {
                let ids = inputs.map(\.id)
                let offline = !values.microphone.isEmpty && !ids.contains(values.microphone)
                SettingsSelector(title: l("麦克风", "Microphone"), selection: prefs.microphone,
                                 choices: [""] + ids + (offline ? [values.microphone] : [])) { id in
                    id.isEmpty ? l("系统默认", "System default") :
                        inputs.first { $0.id == id }?.name ?? l("离线，回退为默认设备", "Offline · default fallback")
                }
            }
            SettingsLink(title: l("降噪测试", "Noise reduction test"), value: l("对比识别结果", "Compare transcripts")) {
                showNoiseTest = true
            }
        }
        .sheet(isPresented: $showNoiseTest) {
            NoiseTestView(configuration: model.configuration, language: model.language)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
            inputs = VoiceAudio.inputs
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
            inputs = VoiceAudio.inputs
        }
    }
}
