import SwiftUI
import SriVibeCore

struct VoiceSettingsView: View {
    @ObservedObject var model: AppModel
    let showCloud: () -> Void
    let showPermissions: () -> Void
    @State private var panel: Panel?
    @State private var newLanguage = ""
    private var options: Binding<VoiceConfiguration> { $model.voiceOptions }
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private func modelName(_ provider: CloudProvider, text: Bool) -> String {
        let config = model.cloudConfiguration(for: provider)
        let name = text ? config.textModel : config.transcriptionModel
        return config.isEnabled && config.encryptedAPIKey != nil && !name.isEmpty ? name : l("请在云端模型中配置", "Configure in Cloud models")
    }
    private func configured(_ provider: CloudProvider, text: Bool) -> Bool {
        let config = model.cloudConfiguration(for: provider)
        return config.isEnabled && config.encryptedAPIKey?.isEmpty == false
            && !(text ? config.textModel : config.transcriptionModel).isEmpty
    }

    private var setup: some View {
        let audioReady = model.cloudConfiguration(for: model.cloudTranscriptionProvider).isReadyForTranscription
        let textReady = configured(model.voiceOptions.textProvider, text: true)
        let canDictate = audioReady && (!model.voiceOptions.ai || textReady)
        return SettingsSection(title: l("开始使用", "Get started"), symbol: "checklist") {
            Label(canDictate ? l("听写模型已选择","Dictation models selected") : l("听写模型未配置完整","Dictation setup incomplete"),
                  systemImage: canDictate ? "checkmark.circle" : "exclamationmark.circle")
            if !model.microphoneGranted || !model.accessibilityGranted || !model.inputMonitoringGranted {
                Button(l("检查麦克风、辅助功能和输入权限…","Review microphone, accessibility and input permissions…"), action: showPermissions)
            }
            if !textReady || !audioReady {
                Button(l("配置与测试云端模型…", "Configure and test cloud models…"), action: showCloud)
                Text(l("所有模式都需要云端识别。AI 整理、翻译与选区修改还需要文本模型。", "All modes require cloud transcription. Polishing, translation and editing also require a text model."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(l("语音输入", "Voice")).settingsTitle()
                    Spacer()
                    Toggle(l("智能语音输入", "Smart voice input"), isOn: options.enabled).labelsHidden()
                }
                Text(l("使用 Mac 麦克风，结束后将录音和启用的词典术语发送至所选云端识别服务。AI 整理、翻译与修改会向所选文本服务发送本次转写、场景和启用的词典。仅在选区修改时附带选中文字。", "The selected cloud recognizer receives your Mac microphone recording and supported dictionary hints when you finish. AI processing sends the current transcript, scene, active terms and, for edits only, selected text to your text provider.")).settingsNote()
            }
            if model.voiceOptions.enabled {
                if !model.microphoneGranted || !model.accessibilityGranted || !model.inputMonitoringGranted ||
                    !configured(model.voiceOptions.textProvider, text: true) ||
                    !model.cloudConfiguration(for: model.cloudTranscriptionProvider).isReadyForTranscription {
                    setup
                }
                shortcuts
                recognition
                SettingsSection(title: l("个性化","Personalization"), symbol: "slider.horizontal.3") {
                    ForEach([Panel.styles, .dictionary, .hud], id: \.self) { item in
                        SettingsLink(title: panelTitle(item), value: l("管理", "Manage")) { panel = item }
                    }
                }
            }
            SettingsSection(title: l("语音历史记录", "Voice history"), symbol: "clock") {
                SettingsSwitch(title: l("在本机保存最近 100 条结果", "Keep the last 100 results on this Mac"),
                               detail: l("仅加密保存文本，不保存录音。关闭后仍保留已有记录。", "Only text is encrypted and saved. Turning this off keeps existing entries."),
                               isOn: Binding(get: { model.voiceOptions.saveHistory != false }, set: { model.voiceOptions.saveHistory = $0 }))
                SettingsLink(title: panelTitle(.history), value: l("查看", "View")) { panel = .history }
            }
        }
        .sheet(item: $panel) { item in
            if item == .history {
                VoiceHistoryView(history: model.voiceHistory, chinese: model.language == .chinese)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(panelTitle(item)).font(.title2.weight(.semibold))
                        Spacer()
                        Button(l("完成", "Done")) { panel = nil }
                            .buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
                    }
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch item {
                            case .languages: languages
                            case .styles: styles
                            case .dictionary: dictionary
                            case .hud:
                                SettingsSwitch(title: l("显示指示窗口","Show indicator"), isOn: options.hud)
                                SettingsSwitch(title: l("实时波形","Live waveform"), isOn: options.waveform)
                                SettingsSwitch(title: model.voiceOptions.waveform ? l("悬停显示录音时长","Show duration on hover") : l("录音时长","Recording duration"), isOn: options.timer)
                                SettingsSwitch(title: l("成功反馈","Completion feedback"), isOn: options.success)
                            case .history: EmptyView()
                            }
                        }.padding(.horizontal, 4).padding(.vertical, 6)
                    }
                }
                .padding(24).frame(width: 620, height: item == .hud ? 300 : 440)
                .settingsControls()
            }
        }
    }

    private enum Panel: String, Identifiable {
        case languages, dictionary, styles, hud, history
        var id: String { rawValue }
    }

    private func panelTitle(_ item: Panel) -> String {
        switch item {
        case .languages: l("翻译语言", "Translation languages")
        case .dictionary: l("个人词典", "Personal dictionary")
        case .styles: l("应用写作场景", "App writing styles")
        case .hud: l("语音指示窗口 · Dock 上方", "Voice indicator · Above Dock")
        case .history: l("历史记录", "History")
        }
    }

    private var shortcuts: some View {
        Group {
            SettingsSection(title: l("键盘快捷键", "Keyboard shortcuts"), symbol: "keyboard") {
                SettingsSwitch(title: l("全局键盘快捷键", "Global shortcuts"), isOn: options.keyboard)
                if model.voiceOptions.keyboard {
                    keyRow(l("普通输入或结束","Dictate or finish"), ["Fn"])
                    keyRow(l("翻译","Translate"), ["Fn", l("左 Shift","Left Shift")])
                    keyRow(l("修改选中文字","Edit selection"), ["Fn", "Space"])
                    keyRow(l("取消","Cancel"), ["Esc"])
                    if UserDefaults(suiteName: "com.apple.HIToolbox")?.integer(forKey: "AppleFnUsageType") == 2 {
                        Text(l("若单按 Fn 仍出现表情面板，请将系统键盘设置中的地球键设为“不执行任何操作”。", "If Fn still opens Emoji, set the Globe key to Do Nothing in Keyboard settings."))
                            .foregroundStyle(.secondary)
                        Button(l("打开系统键盘设置…", "Open Keyboard Settings…")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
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
                        Text(l("当前配置有冲突，已保留原 Siri 按键操作。","Custom Siri bindings are active for this profile.")).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func keyRow(_ title: String, _ keys: [String]) -> some View {
        SettingsRow(title: title) {
            HStack(spacing: 5) {
                ForEach(keys, id: \.self) { key in
                    Text(key).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 25)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                        .fieldBorder()
                }
            }
        }
    }

    private var recognition: some View {
        SettingsSection(title: l("语言与模型","Languages and models"), symbol: "globe") {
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
            let audio = l("语音识别","Audio provider")
            SettingsRow(title: audio, detail: modelName(model.cloudTranscriptionProvider, text: false)) {
                SettingsSelector(title: audio, selection: Binding(get: { model.cloudTranscriptionProvider }, set: model.setCloudTranscriptionProvider),
                                 choices: CloudProvider.allCases.filter(\.supportsTranscription)) { $0.title }
            }
            SettingsSwitch(title: l("普通听写时使用 AI 整理","Polish dictation with AI"), isOn: options.ai)
            let text = l("文本处理","Text provider")
            SettingsRow(title: text, detail: modelName(model.voiceOptions.textProvider, text: true)) {
                SettingsSelector(title: text, selection: options.textProvider, choices: CloudProvider.allCases) { $0.title }
            }
            SettingsSwitch(title: l("在本机使用光标附近正文检查位置和重复内容","Check cursor position and repeated text locally"), isOn: options.context)
            Text(l("翻译和修改始终使用文本服务。录音结束后统一写入。","Translation and editing always use the text provider. Text is inserted after recording.")).settingsNote()
        }
    }

    private var languages: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(l("第一项是默认翻译语言，可拖动或使用箭头排序。", "The first language is the default. Drag or use the arrows to reorder.")).settingsNote()
            ForEach(model.voiceOptions.languages, id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Button { move(name, -1) } label: { Image(systemName: "arrow.up") }
                    Button { move(name, 1) } label: { Image(systemName: "arrow.down") }
                    Button { model.voiceOptions.languages.removeAll { $0 == name } } label: { Image(systemName: "minus.circle") }
                        .disabled(model.voiceOptions.languages.count == 1)
                }
                .draggable(name)
                .dropDestination(for: String.self) { items, _ in
                    guard let item = items.first, let i = model.voiceOptions.languages.firstIndex(of: item),
                          let j = model.voiceOptions.languages.firstIndex(of: name) else { return false }
                    move(item, j-i)
                    return true
                }
            }
            HStack {
                TextField(l("语言名称","Language name"), text: $newLanguage).textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 30).fieldBorder()
                Button(l("添加","Add")) {
                    let value = newLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty && !model.voiceOptions.languages.contains(value) {
                        model.voiceOptions.languages.append(value)
                        newLanguage = ""
                    }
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

    private var styles: some View {
        Group {
            Text(l("默认自动识别写作场景。选择应用可单独指定场景与语气。","Writing styles are detected automatically. Choose an app to set a style and tone.")).settingsNote()
            ForEach(model.voiceOptions.styles.keys.sorted(), id: \.self) { id in
                HStack {
                    Text(id).lineLimit(1).truncationMode(.middle).help(id)
                    Spacer()
                    SettingsSelector(title: l("场景","Style"), selection: Binding(get: { model.voiceOptions.styles[id] ?? .general },
                                                  set: { model.voiceOptions.styles[id] = $0 }), choices: WritingContext.allCases) { style in
                        l(["通用","聊天","邮件","AI 对话","开发","文档","笔记","终端"][WritingContext.allCases.firstIndex(of: style)!], style.rawValue.capitalized)
                    }
                    SettingsSelector(title: l("语气","Tone"), selection: Binding(get: { model.voiceOptions.tones?[id] ?? .automatic },
                        set: { tone in
                            var tones = model.voiceOptions.tones ?? [:]
                            tones[id] = tone == .automatic ? nil : tone
                            model.voiceOptions.tones = tones
                        }), choices: VoiceTone.allCases) { tone in
                        switch tone {
                        case .automatic: l("自动语气","Automatic")
                        case .concise: l("简洁","Concise")
                        case .formal: l("正式","Formal")
                        case .conversational: l("口语化","Conversational")
                        }
                    }
                    Button {
                        model.voiceOptions.tones?[id] = nil
                        model.voiceOptions.styles[id] = nil
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(SettingsAction(kind: .icon)).accessibilityLabel(l("移除","Remove"))
                }
            }
            Button(l("选择应用…","Choose application…")) {
                if let app = model.chooseProfileApplication(), model.voiceOptions.styles[app.identifier] == nil {
                    model.voiceOptions.styles[app.identifier] = .general
                }
            }
        }
    }

    private var dictionary: some View {
        Group {
            SettingsSwitch(title: l("使用个人词典","Use personal dictionary"), isOn: options.dictionary)
            ForEach(options.words) { $item in
                HStack {
                    Toggle(l("启用","Enabled"), isOn: $item.enabled).labelsHidden()
                    TextField(l("标准拼写","Term"), text: $item.term).textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 30).fieldBorder()
                    TextField(l("常见误识别","Aliases"), text: $item.aliases).textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 30).fieldBorder()
                    Button { model.voiceOptions.words.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(SettingsAction(kind: .icon)).accessibilityLabel(l("移除","Remove"))
                }
            }
            Button(l("添加词条","Add term")) { model.voiceOptions.words.append(DictionaryEntry()) }
        }
    }
}
