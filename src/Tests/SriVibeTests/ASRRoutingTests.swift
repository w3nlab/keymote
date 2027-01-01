import Foundation
import Testing
import KeymoteASR
import SriVibeCore
@testable import SriVibe

@Test func legacyASRConfigurationAndSelection() throws {
    var old = AppConfiguration()
    old.cloudTranscriptionProvider = .openRouter
    old.cloudProviders = [.openRouter: .init(isEnabled:true,encryptedAPIKey:"opaque",transcriptionModel:"speech")]
    let data = try JSONEncoder().encode(old)
    var config = try JSONDecoder().decode(AppConfiguration.self, from:data).normalized()
    #expect(!config.recognition.local)
    #expect(config.recognition.metal)
    #expect(config.recognitionReady)
    #expect(!(config.recognizer() is LocalRecognizer))
    var options = RecognitionSettings()
    options.local = true
    for item in ASRModel.allCases {
        options.model = item
        config.recognitionSettings = options
        let saved = try JSONDecoder().decode(AppConfiguration.self,from:JSONEncoder().encode(config)).normalized()
        #expect(saved.recognition == options)
        #expect(saved.cloudTranscriptionProvider == .openRouter)
        #expect(saved.cloudProviders?[.openRouter]?.encryptedAPIKey == "opaque")
        #expect((saved.recognizer() as? LocalRecognizer)?.settings == options)
    }
}

@Test func privateHintsStayLocal() {
    var voice = VoiceConfiguration()
    var first = DictionaryEntry()
    first.term = "Keymote"
    first.cloud = false
    var second = DictionaryEntry()
    second.term = "SwiftUI"
    second.cloud = true
    var pending = DictionaryEntry()
    pending.term = "ignored"
    pending.source = "candidate"
    voice.words = [first, second, pending]
    #expect(voice.localTerms == ["Keymote", "SwiftUI"])
    #expect(voice.terms.map(\.term) == ["SwiftUI"])
    voice.dictionary = false
    #expect(voice.localTerms.isEmpty)
}
