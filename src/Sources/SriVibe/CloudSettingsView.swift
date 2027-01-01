import SwiftUI
import SriVibeCore

extension CloudProvider {
    var symbol: String {
        switch self {
        case .anthropic: "sparkle"
        case .openAI: "waveform"
        case .openRouter: "arrow.triangle.branch"
        }
    }

    var title: String {
        switch self {
        case .anthropic: "Claude (Anthropic API)"
        case .openAI: "OpenAI API"
        case .openRouter: "OpenRouter"
        }
    }
}

extension CloudProviderConfiguration {
    func modelLabel(_ id: String, kind: ModelKind, language: AppLanguage) -> String {
        guard !id.isEmpty, let openAIModels, !openAIModels[kind].contains(id) else { return id }
        return id + (language == .chinese ? " · 未列出" : " · Not listed")
    }
}

struct OpenAIModelRefresh: View {
    @ObservedObject var model: AppModel
    var compact = false
    var pendingChanges = false
    @State private var failure: String?

    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var saved: CloudProviderConfiguration { model.cloudConfiguration(for: .openAI) }
    private var ready: Bool { !pendingChanges && saved.isEnabled && saved.encryptedAPIKey?.isEmpty == false }
    private var detail: String {
        guard ready else {
            return l("请先启用 OpenAI 并保存 API 密钥。", "Enable OpenAI and save your API key first.")
        }
        guard let catalog = saved.openAIModels else {
            return l("当前为内置预设。刷新仅查询模型列表。", "Showing presets. Refresh only requests the model list.")
        }
        let date = catalog.fetchedAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(model.language.locale))
        return l("文本 \(catalog.text.count) 个，转写 \(catalog.transcription.count) 个 · \(date)",
                 "\(catalog.text.count) text, \(catalog.transcription.count) speech · \(date)")
    }

    private func refresh() {
        Task {
            do { try await model.refreshOpenAIModels() }
            catch is CancellationError { return }
            catch CloudModelError.http(401) { failure = l("密钥无效，请检查 OpenAI API 密钥。", "Check your OpenAI API key.") }
            catch CloudModelError.http(403) { failure = l("当前密钥没有读取模型列表的权限。", "This key lacks permission to list models.") }
            catch { failure = L10n.error(error, model.language) }
        }
    }

    private var button: some View {
        let title = l("刷新账号模型", "Refresh models")
        return Button(action: refresh) {
            if model.refreshingOpenAIModels {
                SettingsLoading()
            } else if compact {
                Image(systemName: "arrow.clockwise")
            } else {
                Label(title, systemImage: "arrow.clockwise")
            }
        }
        .buttonStyle(SettingsAction(kind: compact ? .icon : .secondary))
        .accessibilityLabel(title)
        .help(title + " · " + detail)
        .disabled(!ready || model.refreshingOpenAIModels)
        .alert(l("无法刷新 OpenAI 模型", "Could not refresh OpenAI models"), isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button(l("好", "OK")) { failure = nil }
        } message: {
            Text((failure ?? "") + l(" 已保留原列表和选择。", " Your previous list and selections were kept."))
        }
    }

    var body: some View {
        if compact { button }
        else {
            SettingsRow(title: l("账号模型", "Account models"), detail: detail) { button }
        }
    }
}

struct CloudProviderCard: View {
    @ObservedObject var model: AppModel
    let provider: CloudProvider
    @State private var enabled = false
    @State private var apiKey = ""
    @State private var transcriptionModel = ""
    @State private var textModel = ""
    @State private var loaded = false
    @State private var testing = false
    @State private var report = ""
    @FocusState private var focused: Bool
    @State private var expanded = false
    @State private var clearing = false

    private var endpoint: String {
        switch provider {
        case .openAI: "https://api.openai.com/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KMTheme.sectionSpacing) {
            HStack(spacing: 16) {
                SettingsDisclosureRow(expanded: $expanded) {
                    Image(systemName: provider.symbol).foregroundStyle(.secondary).frame(width: 18)
                    Text(provider.title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    StatusLine(title: hasStoredKey ? localized("已保存密钥", "Key saved") : localized("未配置", "Not configured"),
                               active: hasStoredKey)
                }
                Toggle(localized("启用", "Enabled") + " " + provider.title, isOn: $enabled)
                    .labelsHidden().disabled(testing)
                    .onChange(of: enabled) {
                        if loaded && enabled != model.cloudConfiguration(for: provider).isEnabled {
                            expanded = true
                            report = localized("保存后生效", "Save to apply changes")
                        }
                    }
            }
            if expanded {
                KMTheme.line.frame(height: 1)
                SettingsRow(title: localized("API 密钥", "API key"),
                            detail: hasStoredKey ? localized("留空保留已保存的密钥", "Leave blank to keep the saved key") : nil) {
                    SettingsField(title: localized("输入 API 密钥", "Enter API key"), text: $apiKey,
                                  kind: .secure, focus: $focused)
                        .frame(width: 308).disabled(testing)
                        .onChange(of: apiKey) { if !apiKey.isEmpty { report = "" } }
                }
                SettingsRow(title: localized("API 地址", "API endpoint")) {
                    Text(verbatim: endpoint).settingsNote().textSelection(.enabled)
                }
                if provider == .openAI {
                    OpenAIModelRefresh(model: model, pendingChanges: !apiKey.isEmpty || !enabled)
                        .disabled(testing)
                }
                if provider.supportsTranscription {
                    modelPicker(localized("转写模型", "Transcription model"), kind: .transcription, selection: $transcriptionModel)
                }
                modelPicker(localized("文本模型", "Text model"), kind: .text, selection: $textModel)
                HStack(spacing: 10) {
                    if hasStoredKey {
                        Button(localized("清除密钥", "Remove key"), role: .destructive) { clearing = true }
                            .buttonStyle(SettingsAction(kind: .text))
                    }
                    Spacer()
                    if testing { SettingsLoading() }
                    if provider.supportsTranscription {
                        Button(localized("测试转写", "Test speech")) { check(audio: true) }
                            .disabled(!enabled || transcriptionModel.isEmpty)
                            .help(localized("仅上传系统合成的测试音频", "Uploads only a synthetic test phrase"))
                    }
                    Button(localized("测试文本", "Test text")) { check(audio: false) }
                        .disabled(!enabled || textModel.isEmpty)
                    Button(localized("保存配置", "Save changes")) {
                        do { try save(); report = localized("配置已保存", "Configuration saved") }
                        catch { report = L10n.error(error, model.language) }
                    }.buttonStyle(SettingsAction(kind: .primary))
                }.disabled(testing)
                if !report.isEmpty { SettingsNotice(text: report) }
            }
        }
        .settingsCard()
        .onAppear { load() }
        .alert(localized("清除已保存的密钥并停用服务？", "Remove the saved key and disable this provider?"), isPresented: $clearing) {
            Button(localized("取消", "Cancel"), role: .cancel) {}
            Button(localized("清除", "Remove"), role: .destructive) {
                var config = model.cloudConfiguration(for: provider)
                config.encryptedAPIKey = nil
                config.isEnabled = false
                do {
                    try model.saveCloudConfiguration(config, provider: provider, plainAPIKey: nil)
                    enabled = false
                    apiKey = ""
                    report = localized("密钥已清除", "Key removed")
                } catch { report = L10n.error(error, model.language) }
            }
        } message: { Text(provider.title) }
    }

    private var hasStoredKey: Bool {
        model.cloudConfiguration(for: provider).encryptedAPIKey?.isEmpty == false
    }

    private func localized(_ chinese: String, _ english: String) -> String {
        model.language == .chinese ? chinese : english
    }

    private func modelPicker(_ title: String, kind: ModelKind, selection: Binding<String>) -> some View {
        let saved = model.cloudConfiguration(for: provider)
        let choices = provider.modelChoices(kind, saved: saved)
        return SettingsRow(title: title) {
            SettingsSelector(title: title, selection: selection, choices: choices, filterable: provider == .openAI) {
                $0.isEmpty ? localized("选择模型", "Select model") : saved.modelLabel($0, kind: kind, language: model.language)
            }
            .disabled(testing)
            .onChange(of: selection.wrappedValue) { report = "" }
        }
    }

    private func load() {
        guard !loaded else { return }
        let config = model.cloudConfiguration(for: provider)
        expanded = provider == .openAI
        enabled = config.isEnabled
        transcriptionModel = provider.modelChoices(.transcription, saved: config).first ?? ""
        textModel = provider.modelChoices(.text, saved: config).first ?? ""
        loaded = true
    }

    private func check(audio: Bool) {
        do { try save() } catch { report = L10n.error(error, model.language); return }
        testing = true
        report = audio ? localized("正在发送合成测试语音，不使用麦克风。", "Testing with synthetic speech. No microphone used.") : localized("正在测试文本模型…", "Testing text model…")
        let config = model.cloudConfiguration(for: provider)
        Task {
            defer { testing = false }
            do {
                let result = try await VoiceModelCheck.run(provider: provider, configuration: config, audio: audio)
                report = (audio ? localized("识别结果 · ", "Transcript · ") : localized("文本响应 · ", "Text response · ")) + String(result.prefix(200))
            } catch { report = L10n.error(error, model.language) }
        }
    }

    private func save() throws {
        try model.saveCloudConfiguration(
            CloudProviderConfiguration(isEnabled: enabled, encryptedAPIKey: model.cloudConfiguration(for: provider).encryptedAPIKey, transcriptionModel: transcriptionModel, textModel: textModel),
            provider: provider,
            plainAPIKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        apiKey = ""
    }
}
