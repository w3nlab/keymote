import Foundation
import SriVibeCore
import Testing
@testable import SriVibe

@Test func followsFirstSupportedSystemLanguage() {
    for identifier in ["zh-Hans", "zh_CN", "zh-Hant-TW", "zh-HK"] {
        #expect(AppLanguage.system.resolved(preferredLanguages: ["fr", identifier, "en"]) == .chinese)
    }
    #expect(AppLanguage.system.resolved(preferredLanguages: ["en-GB", "zh"]) == .english)
    #expect(AppLanguage.system.resolved(preferredLanguages: ["de"]) == .english)
    #expect(AppLanguage.system.resolved(preferredLanguages: []) == .english)
    #expect(AppLanguage.chinese.resolved(preferredLanguages: ["en"]) == .chinese)
    #expect(AppLanguage.english.resolved(preferredLanguages: ["zh"]) == .english)
}

@Test func interfacePreferencePersistsIndependentlyOfRecognition() throws {
    #expect(AppConfiguration().interfaceLanguage == .system)
    for language in [nil, AppLanguage.system, .chinese, .english] {
        let config = AppConfiguration(interfaceLanguage: language, speechRecognitionLanguage: .englishUS)
        let data = try JSONEncoder().encode(config)
        let saved = try JSONDecoder().decode(AppConfiguration.self, from: data)
        #expect(saved.interfaceLanguage ?? .system == (language ?? .system))
        #expect(saved.speechRecognitionLanguage == .englishUS)
    }
}

@Test func localizedVoiceLabelsAndErrors() {
    #expect(L10n.text("system", .english) == "Follow System")
    #expect(L10n.text("system", .chinese) == "跟随系统")
    #expect(L10n.delivery("verified", .chinese) == "已写入")
    #expect(VoiceMode.translate.title(.english) == "Translation")
    #expect(VoiceFormatting.plainText.title(.chinese) == "纯文本")
    #expect(L10n.error(VoiceTranscriptionError.emptyRecording, .english) == "No speech detected")
    #expect(L10n.error(VoiceTranscriptionError.emptyRecording, .chinese) == "未识别到内容")
}

@Test func translationMenuExcludesExistingAndLegacyNames() throws {
    let all = TranslationPreset.all
    let names = all.map(\.native)
    #expect(Set(names).count == all.count)
    #expect(Set(VoiceConfiguration().languages).isSubset(of: Set(names)))
    let french = try #require(all.first { $0.english == "French" })
    #expect(french.label(.chinese).contains("法语"))
    #expect(french.label(.english).contains("French"))
    for old in [" french ", "法语", "Français"] {
        #expect(!TranslationPreset.available(excluding: [old]).contains { $0.native == french.native })
    }
    #expect(TranslationPreset.available(excluding: names).isEmpty)
    #expect(TranslationPreset.available(excluding: ["Old custom entry"]).count == names.count)
}
