import Foundation
import SriVibeCore
import Testing

@Test func oldVoiceConfigUsesAdvancedDefaultsAndKeepsAppScopes() throws {
    var old = VoiceConfiguration()
    var word = DictionaryEntry()
    word.term = "SwiftUI"
    old.words = [word]
    let data = try JSONEncoder().encode(old)
    let voice = try JSONDecoder().decode(VoiceConfiguration.self, from: data)
    #expect(voice.terms == [word])
    #expect(voice.preferences.learn && voice.preferences.original && voice.preferences.audio)
    #expect(voice.preferences.assistant && voice.preferences.search)
    #expect(voice.preferences.quality == "auto" && voice.preferences.limit == 100)
    var style = VoiceStyleEvidence()
    for _ in 1...9 { style.add("好。") }
    #expect(style.suggestion == nil)
    style.add("好。")
    #expect(style.suggestion?.contains("final punctuation") == true && style.pinned == nil)
}

@Test func advancedDefaultsMigrateOnlyOnce() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var app = AppConfiguration()
    var options = VoiceConfiguration()
    var old = AdvancedVoice()
    old.defaultsVersion = nil
    old.quality = "standard"
    old.original = false
    old.audio = false
    old.assistant = false
    old.search = false
    old.statistics = false
    old.learn = false
    old.suggest = false
    old.sound = false
    old.duck = false
    old.apps = ["com.apple.TextEdit"]
    old.bindings = ["mouse.3": .edit]
    options.advanced = old
    app.smartVoice = options
    store.save(app)
    var loaded = store.load()
    let upgraded = try #require(loaded.smartVoice?.advanced)
    #expect(upgraded.learn && upgraded.suggest && upgraded.assistant && upgraded.search)
    #expect(upgraded.statistics && upgraded.audio && upgraded.original && upgraded.sound && !upgraded.duck)
    #expect(upgraded.bindings == old.bindings && upgraded.apps == old.apps && upgraded.quality == "auto")
    loaded.smartVoice?.preferences.audio = false
    loaded.smartVoice?.preferences.assistant = false
    loaded.smartVoice?.preferences.quality = "standard"
    store.save(loaded)
    let restored = try #require(store.load().smartVoice?.preferences)
    #expect(!restored.audio && !restored.assistant && restored.quality == "standard")
}

@Test func correctionScopeRetainsApplicationList() throws {
    var prefs = AdvancedVoice()
    prefs.apps = ["com.apple.TextEdit"]
    #expect(prefs.allowsCorrection(in: "com.apple.TextEdit"))
    #expect(prefs.allowsCorrection(in: "org.telegram.desktop"))
    for id in ["", "com.apple.Terminal", "com.superlogical.rex", "io.appmakes.otty"] {
        #expect(!prefs.allowsCorrection(in: id))
    }
    prefs.learnAllApps = false
    let stored = try JSONDecoder().decode(AdvancedVoice.self, from: JSONEncoder().encode(prefs))
    #expect(stored.allowsCorrection(in: "com.apple.TextEdit"))
    #expect(!stored.allowsCorrection(in: "org.telegram.desktop"))
    prefs.learnAllApps = true
    prefs.learn = false
    #expect(!prefs.allowsCorrection(in: "com.apple.TextEdit"))
    #expect(prefs.apps == ["com.apple.TextEdit"])
}

@Test func retiredContextOptionsAreRemovedWithoutResettingOtherChoices() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var app = AppConfiguration()
    var options = VoiceConfiguration()
    options.preferences.audio = false
    options.preferences.learnAllApps = false
    options.preferences.quality = "standard"
    app.smartVoice = options
    let key = "Keymote.configuration.v1"
    var payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(app)) as? [String: Any])
    var voice = try #require(payload["smartVoice"] as? [String: Any])
    var advanced = try #require(voice["advanced"] as? [String: Any])
    advanced["defaultsVersion"] = nil
    advanced["sharingEnabled"] = false
    advanced["share"] = ["old.application"]
    voice["advanced"] = advanced
    payload["smartVoice"] = voice
    defaults.set(try JSONSerialization.data(withJSONObject: payload), forKey: key)
    let settings = try #require(ConfigurationStore(defaults: defaults).load().smartVoice?.preferences)
    #expect(!settings.audio && settings.learnAllApps == false && settings.quality == "standard")
    let migrated = String(decoding: try #require(defaults.data(forKey: key)), as: UTF8.self)
    #expect(!migrated.contains("sharingEnabled") && !migrated.contains("old.application"))
}

@Test func writingPresetsApplyWithoutRegistrationAndRespectManualOverrides() {
    var options = VoiceConfiguration()
    let rex = "com.superlogical.rex"
    #expect(options.styles.isEmpty)
    for app in [rex, "io.appmakes.otty", "com.openai.codex", "com.todesktop.230313mzl4w4u92"] {
        #expect(options.writingStyle(for: app) == .coding)
    }
    #expect(WritingContext.detect(rex) == .terminal)
    #expect(!options.preferences.allowsCorrection(in: rex))
    #expect(options.writingStyle(for: "ru.keepcoder.Telegram") == .chat)
    #expect(options.writingStyle(for: "com.apple.MobileSMS") == .chat)
    #expect(options.writingStyle(for: "com.apple.mail") == .email)
    #expect(options.writingStyle(for: "com.apple.Notes") == .notes)
    #expect(options.writingStyle(for: "com.apple.TextEdit") == .document)
    #expect(options.writingStyle(for: "com.google.Chrome", host: "mail.google.com") == .email)
    #expect(options.writingStyle(for: "com.example.unknown") == .general)
    options.styles[rex] = .general
    options.tones = [rex: .concise]
    #expect(options.writingStyle(for: rex) == .general)
    options.styles[rex] = nil
    #expect(options.writingStyle(for: rex) == .coding)
    #expect(options.tones?[rex] == .concise)
}

@Test func outputDuckingIsOptInAfterUpgrade() throws {
    #expect(!AdvancedVoice().duck)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var app = AppConfiguration()
    var voice = VoiceConfiguration()
    voice.preferences.defaultsVersion = 1
    voice.preferences.duck = true
    voice.preferences.sound = false
    voice.preferences.localVoiceProcessing = true
    app.smartVoice = voice
    store.save(app)
    var upgraded = store.load()
    let prefs = try #require(upgraded.smartVoice?.preferences)
    #expect(!prefs.duck && !prefs.sound && prefs.usesLocalVoiceProcessing)
    upgraded.smartVoice?.preferences.duck = true
    store.save(upgraded)
    #expect(store.load().smartVoice?.preferences.duck == true)
}
