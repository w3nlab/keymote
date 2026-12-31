import AppKit
import CryptoKit
import SriVibeCore
import SwiftUI
import Testing
@testable import SriVibe

// Export only on request. The model never starts the remote monitor or a team connection.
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
        }.frame(width: 720).padding(16).settingsControls(), "voice-models")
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
        try await check(TeamTaskComposer(hub: model.team, chinese: chinese) {}, "compose")
        for panel in [ProjectPanel.project(nil), .team(nil), .asset(nil), .template(nil), .note, .channel(nil)] {
            try await check(ProjectPanelView(hub: model.team, chinese: chinese, panel: panel), "panel-" + panel.id)
        }
    }
}
