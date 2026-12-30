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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: provider.symbol).foregroundStyle(.secondary).frame(width: 18)
                        Text(provider.title).font(.system(size: 15, weight: .semibold))
                        Spacer()
                        StatusLine(title: hasStoredKey ? localized("已保存密钥", "Key saved") : localized("未配置", "Not configured"),
                                   active: hasStoredKey)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 16)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 13))
                    .frame(minHeight: KMTheme.controlHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsAction(kind: .row))
                .accessibilityValue(expanded ? localized("已展开", "Expanded") : localized("已折叠", "Collapsed"))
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
                    SecureField(localized("输入 API 密钥", "Enter API key"), text: $apiKey)
                        .focused($focused)
                        .settingsField(focused: focused).frame(width: 308).disabled(testing)
                        .onChange(of: apiKey) { if !apiKey.isEmpty { report = "" } }
                }
                SettingsRow(title: localized("API 地址", "API endpoint")) {
                    Text(verbatim: endpoint).settingsNote().textSelection(.enabled)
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
                    if testing { ProgressView().controlSize(.small) }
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
                if !report.isEmpty { Text(report).textSelection(.enabled).settingsNote().notice() }
            }
        }
        .padding(16).settingsSurface()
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
            SettingsSelector(title: title, selection: selection, choices: choices) {
                $0.isEmpty ? localized("选择模型", "Select model") : $0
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
