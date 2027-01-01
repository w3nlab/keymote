import Foundation
import Testing
@testable import SriVibeCore

@Test func voiceFnSoloAndChordsDoNotDoubleTrigger() {
    var input = VoiceShortcut()
    for mode in [VoiceMode.edit, .translate] {
        #expect(input.fn(down: true, leftShift: false, blocked: false) == nil)
        #expect(input.chord(mode) == mode)
        #expect(input.chord(mode) == nil)
        #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
    }
    #expect(input.fn(down: true, leftShift: true, blocked: false) == .translate)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
    #expect(input.fn(down: true, leftShift: false, blocked: false) == nil)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == .dictate)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
    _ = input.fn(down: true, leftShift: false, blocked: false)
    _ = input.chord(nil)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
}

@Test func translationCyclesAndResets() {
    var settings = VoiceConfiguration()
    settings.languages = ["日本語", "English", "العربية"]
    var current = VoiceSession(mode: .translate, settings: settings)
    #expect(current.language == "日本語")
    current.move(-1)
    #expect(current.language == "العربية")
    current.move(1)
    current.move(1)
    #expect(current.language == "English")
    let next = VoiceSession(mode: .translate, settings: settings)
    #expect(next.language == "日本語")
    #expect(next.id != current.id)
}

@Test func independentVoiceSettingsRoundTrip() throws {
    var app = AppConfiguration()
    let old = try JSONEncoder().encode(app)
    #expect(try JSONDecoder().decode(AppConfiguration.self, from: old).smartVoice == nil)
    var voice = VoiceConfiguration()
    voice.enabled = true
    voice.textProvider = .anthropic
    var term = DictionaryEntry()
    term.term = "Keymote"
    voice.words = [term, DictionaryEntry()]
    voice.styles["com.example.app"] = .email
    app.smartVoice = voice
    app.cloudTranscriptionProvider = .openRouter
    let restored = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(app))
    #expect(restored.smartVoice == voice)
    #expect(restored.smartVoice?.terms == [term])
    #expect(restored.smartVoice?.textProvider == .anthropic)
}

@Test func voiceSceneDetection() {
    #expect(WritingContext.detect("com.google.Chrome", host: "mail.google.com") == .email)
    #expect(WritingContext.detect("com.google.Chrome") == .general)
    #expect(WritingContext.detect("com.apple.Terminal") == .terminal)
    #expect(WritingContext.detect("com.openai.codex") == .assistant)
}

@Test(arguments: ["localSpeech", "cloud"])
func retiredVoiceSettingsMigrateOnlyOnce(_ source: String) throws {
    let suite = "KeymoteMigration-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ConfigurationStore(defaults: defaults)
    var original = AppConfiguration()
    var options = VoiceConfiguration()
    options.enabled = true
    options.languages = ["English", "中文"]
    options.textProvider = .anthropic
    original.smartVoice = options
    original.cloudTranscriptionProvider = .openRouter
    original.speechRecognitionLanguage = .chineseSimplified
    original.cloudProviders = [.openRouter: CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "sealed", transcriptionModel: "existing")]
    var payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    payload["transcriptionSource"] = source
    payload["voiceTranscriptionTiming"] = "realtime"
    payload["voiceInputMode"] = "macMicrophone"
    let key = "Keymote.configuration.v1"
    defaults.set(try JSONSerialization.data(withJSONObject: payload), forKey: key)
    var upgraded = store.load()
    options.enabled = source == "cloud"
    #expect(upgraded.smartVoice == options)
    #expect(upgraded.speechRecognitionLanguage == .chineseSimplified)
    #expect(upgraded.cloudTranscriptionProvider == .openRouter)
    #expect(upgraded.cloudProviders?[.openRouter] == original.cloudProviders?[.openRouter])
    let saved = try #require(defaults.data(forKey: key))
    let json = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    for name in ["voiceInputMode", "transcriptionSource", "voiceTranscriptionTiming"] {
        #expect(json[name] == nil)
    }
    upgraded.smartVoice?.enabled = true
    store.save(upgraded)
    #expect(store.load().smartVoice?.enabled == true)
}

@Test func shiftCyclesOnlyWithinUninterruptedTranslationChord() {
    var input = VoiceShortcut()
    #expect(input.leftShift(down: true, blocked: false) == nil)
    #expect(input.fn(down: true, leftShift: true, blocked: false) == .translate)
    #expect(input.leftShift(down: true, blocked: false) == nil)
    #expect(input.leftShift(down: false, blocked: false) == nil)
    #expect(input.leftShift(down: true, blocked: false) == .nextLanguage)
    #expect(input.leftShift(down: false, blocked: false) == nil)
    _ = input.chord(nil)
    #expect(input.leftShift(down: true, blocked: false) == nil)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
    _ = input.fn(down: true, leftShift: false, blocked: false)
    #expect(input.leftShift(down: true, blocked: true) == nil)
    #expect(input.leftShift(down: false, blocked: false) == nil)
    #expect(input.leftShift(down: true, blocked: false) == nil)
    #expect(input.fn(down: false, leftShift: false, blocked: false) == nil)
}
