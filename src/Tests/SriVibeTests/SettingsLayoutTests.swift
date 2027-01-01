import AppKit
import CryptoKit
import KeymoteASR
import SriVibeCore
import SwiftUI
import Testing
@testable import SriVibe

// Export only on request. The model never starts the remote monitor.
@Test @MainActor func settingsPageLayouts() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let dir = URL.temporaryDirectory.appending(path: suite)
    let output = ProcessInfo.processInfo.environment["KEYMOTE_LAYOUT_DIR"].map { URL(fileURLWithPath: $0) }
    if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let key = SymmetricKey(size: .bits256)
    for chinese in [true, false] {
        var config = AppConfiguration(interfaceLanguage: chinese ? .chinese : .english,
                                      appearance: chinese ? .light : .dark)
        var voice = VoiceConfiguration()
        voice.enabled = true
        voice.polishingCloudModel = "gpt-6-luna"
        voice.assistantCloudModel = "gpt-6.2-sol"
        config.cloudProviders = [.openAI: .init(isEnabled: true, encryptedAPIKey: "fixture",
                                                transcriptionModel: "whisper-1", textModel: "gpt-5.4-mini")]
        config.cloudProviders?[.openAI]?.openAIModels = OpenAIModelCatalog(identifiers: [
            "gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-5.4-mini",
            "gpt-5.4", "gpt-4.1-mini", "gpt-4.1", "gpt-4o-mini", "gpt-4o", "o4-mini",
            "gpt-transcribe", "gpt-4o-transcribe", "whisper-1"
        ])
        config.cloudTranscriptionModel = "gpt-transcribe"
        config.smartVoice = voice
        ConfigurationStore(defaults: defaults).save(config)
        let model = AppModel(defaults: defaults,
                             vault: DictionaryVault(file: dir.appending(path: "dictionary"), key: { key }),
                             history: VoiceHistory(file: dir.appending(path: "history"), key: { key }))
        defer { model.stop() }
        let windowSize = chinese ? CGSize(width: 1161, height: 780) : CGSize(width: 965, height: 640)
        @MainActor func check<V: View>(_ view: V, _ name: String, window: Bool = false) async throws {
            // Let AppKit process timers and other tests between individual pages.
            await Task.yield()
            let host = NSHostingView(rootView: view.environment(\.colorScheme, chinese ? .light : .dark)
                .environment(\.locale, model.language.locale))
            host.appearance = NSAppearance(named: chinese ? .aqua : .darkAqua)
            let fitted = host.fittingSize
            if window {
                #expect(fitted.width <= windowSize.width && fitted.height <= windowSize.height, "\(name) \(fitted)")
            }
            let size = window ? windowSize : fitted
            #expect(size.width > 250 && size.width <= 1161 && size.height > 60, "\(name) \(size)")
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.size == size)
            guard let output else { return }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appending(path: "\(chinese ? "zh" : "en")-\(name).png"))
        }
        for tab in SettingsRootView.SettingsTab.allCases {
            try await check(SettingsRootView(model: model, tab: tab), tab.rawValue, window: true)
        }
        try await check(SettingsRootView(model: model, tab: .cloud, localModels: false), "providers", window: true)
        @MainActor func checkOverview(_ name: String) async throws {
            try await check(OverviewView(metrics: model.metrics, chinese: chinese, enabled: true, learned: 3, openVoice: {})
                .frame(width: chinese ? 900 : 777, height: 1940), name)
        }
        try await checkOverview("charts-empty")
        for (offset, count) in [12, 7, 16, 8, 4, 10, 6].enumerated() {
            for i in 0..<count {
                let mode: VoiceMode = [.translate, .code, .edit, .translate, .dictate, .dictate, .dictate, .dictate][i % 8]
                let app = ["Editor", "Browser", "Mail", "Notes", "Editor", "Browser", "Editor"][i % 7]
                let sample = VoiceSample(recording: 7200, asr: 370 + i * 50, ai: 410 + i * 80, write: 110, total: 890 + i * 130)
                let event = UsageEvent(id: UUID(), mode: mode, characters: 42, outcome: i == 1 ? "pasteSent" : "verified",
                                       sample: sample, app: "org.example." + app, model: "Local/Example",
                                       retried: i == 3, polishChanged: i == 4, dictionaryChanged: i == 5)
                let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date())!
                model.metrics.record(event, at: Calendar.current.date(bySettingHour: i+6, minute: 0, second: 0, of: date)!)
                if i != 6 { model.metrics.observed(event.id, corrected: i == 5) }
            }
        }
        try await check(SettingsRootView(model: model), "overview-active", window: true)
        try await checkOverview("charts-active")
        model.metrics.clear()
        let openAI = model.cloudConfiguration(for: .openAI)
        for (name, provider) in [("presets", CloudProviderConfiguration()), ("account", openAI)] {
            let choices = CloudProvider.openAI.modelChoices(.text, saved: provider)
            let menu = SettingsSelector(title: "OpenAI", selection: .constant("gpt-6.2-sol"),
                choices: choices, filterable: true) {
                provider.modelLabel($0, kind: .text, language: model.language)
            }.menuContent
            try await check(menu.frame(minWidth: 260).padding(8).settingsControls(), "openai-" + name)
        }

        // Explicitly test both the icon-only rail at desktop width and the
        // expanded rail at the minimum window size. Preferences stay in this suite.
        let preferences = ConfigurationStore(defaults: defaults)
        #expect(model.configuration.sidebarCollapsed == nil)
        model.setSidebarCollapsed(chinese)
        #expect(preferences.load().sidebarCollapsed == chinese)
        let mode = chinese ? "collapsed" : "expanded"
        for tab in SettingsRootView.SettingsTab.allCases {
            try await check(SettingsRootView(model: model, tab: tab), "\(tab.rawValue)-\(mode)", window: true)
        }
        model.setSidebarCollapsed(nil)
        #expect(preferences.load().sidebarCollapsed == nil)
        try await check(CreateProfileSheet(model: model, source: .default) { _ in }, "profile")
        try await check(ModelTestView(model: model, selection: []), "compare")
        try await check(TextModelTestView(model: model, initial: nil), "compare-text")
        try await check(LanguageModelsView(model: model).frame(width: 720).settingsControls(), "language-models")
        let settings = VoiceSettingsView(model: model, showCloud: {}, showLocal: {}, showLanguage: {}, showPermissions: {})
        try await check(VStack(spacing: 16) {
            settings.recognition
            settings.polishing
            settings.assistant
        }.frame(width: 720).padding(16).settingsControls(), "voice-models")
        try await check(NoiseTestView(configuration: model.configuration, language: model.language), "noise-test")
        try await check(settings.assistant.frame(width: 560).padding(16).settingsControls(), "assistant-cloud")
        if let installed = LanguageModel.allCases.first(where: LanguageDownloads.shared.installed.contains) {
            model.useAssistantLanguage(installed)
            #expect(preferences.load().smartVoice?.localAssistantModel == installed)
        } else {
            model.voiceOptions.assistantSource = .local
        }
        #expect(preferences.load().smartVoice?.usesLocalAssistant == true)
        try await check(settings.assistant.frame(width: 560).padding(16).settingsControls(), "assistant-local")
        model.voiceOptions.assistantSource = .cloud
        let saved = preferences.load()
        #expect(saved.speechCloudConfiguration.transcriptionModel == "gpt-transcribe")
        #expect(saved.polishingCloudConfiguration.textModel == "gpt-6-luna")
        #expect(saved.assistantCloudConfiguration.textModel == "gpt-6.2-sol")
        #expect(saved.smartVoice?.usesLocalPolish == false && saved.smartVoice?.usesLocalAssistant == false)
        for panel in [VoiceSettingsView.Panel.languages, .dictionary, .styles, .history, .advanced, .assistant] {
            try await check(settings.panelContent(panel), panel.rawValue)
        }
        try await check(HistoryDetail(model: model, history: model.voiceHistory,
                                item: .init(id: UUID(), date: .now, mode: .dictate, language: nil, text: "Keymote")), "detail")
        try await check(WordEditor(model: model, item: .init()), "term")
        let hud = VoiceOverlayController()
        hud.chinese = chinese
        hud.state = .preview
        hud.result = chinese ? "语音输入预览" : "Voice preview"
        try await check(VoiceOverlayView(hud: hud).frame(width: 380, height: 176), "result")
    }
}

@Test @MainActor func builtInProfileIconsAreDecodable() throws {
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Resources/ProfileIcons")
    for profile in AppProfile.allCases where profile != .default {
        let url = directory.appending(path: profile.rawValue + ".png")
        let icon = try #require(NSImage(contentsOf: url))
        #expect(icon.isValid && icon.size.width == icon.size.height)
    }
}

@Test @MainActor func developerToolIconsLinkToIndependentProfiles() throws {
    var config = AppConfiguration()
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Resources/ProfileIcons")
    for tool in DeveloperTool.tools {
        let icon = try #require(NSImage(contentsOf: directory.appending(path: tool.id + ".png")))
        #expect(icon.isValid && icon.size.width == icon.size.height)
        let created = config.createProfile(name: tool.name, copying: .default, bundleIdentifier: tool.id, applicationName: tool.name)
        let profile = try #require(created)
        #expect(config.profile(forBundleIdentifier: tool.id) == profile)
        #expect(config.bundleIdentifier(for: profile) == tool.id)
    }
}
