import AppKit
import CryptoKit
import SriVibeCore
import SwiftUI
import Testing
@testable import SriVibe

@Test func paletteDefaultsAndUnknownIDsPreserveMappings() throws {
    let config = AppConfiguration(tvApplicationBundleIdentifier: "test.launch", tvApplicationName: "Test")
    let data = try JSONEncoder().encode(config)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["paletteID"] == nil)
    object["paletteID"] = "future"
    let decoded = try JSONDecoder().decode(AppConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(decoded.palette == .midnightBlue)
    #expect(decoded.tvApplicationBundleIdentifier == "test.launch")
    #expect(decoded.mappings[.default]?.action(for: .tv, gesture: .tap) == .launchSelectedApplication)
}

@Test @MainActor func themeSwitchingKeepsAppearanceAndLaunchTarget() throws {
    let previous = KMTheme.current.palette
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = ConfigurationStore(defaults: defaults)
    let dir = URL.temporaryDirectory.appending(path: suite)
    let key = SymmetricKey(size: .bits256)
    defer {
        KMTheme.current.palette = previous
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    store.save(AppConfiguration(interfaceLanguage: .chinese, tvApplicationBundleIdentifier: "test.launch",
                                tvApplicationName: "Test"))
    let model = AppModel(defaults: defaults,
                         vault: DictionaryVault(file: dir.appending(path: "dictionary"), key: { key }),
                         history: VoiceHistory(file: dir.appending(path: "history"), key: { key }))
    let output = ProcessInfo.processInfo.environment["KEYMOTE_THEME_DIR"].map { URL(fileURLWithPath: $0) }
    if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
    for appearance in AppAppearance.allCases {
        model.setAppearance(appearance)
        let host = NSHostingView(rootView: SettingsRootView(model: model, tab: .device))
        host.frame = CGRect(x: 0, y: 0, width: 1120, height: 740)
        host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        for palette in AppPalette.allCases {
            model.setPalette(palette)
            let saved = store.load()
            #expect(saved.appearance == appearance)
            #expect(saved.palette == palette)
            #expect(saved.tvApplicationBundleIdentifier == "test.launch")
            #expect(KMTheme.current.palette == palette)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width <= 965)
            if let output, appearance != .system {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let image = try #require(rep.representation(using: .png, properties: [:]))
                try image.write(to: output.appending(path: "\(palette.rawValue)-\(appearance.rawValue).png"))
            }
        }
    }
}
