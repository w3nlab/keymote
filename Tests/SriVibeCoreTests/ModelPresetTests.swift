import Testing
@testable import SriVibeCore

@Test func cloudMenusOfferOnlySupportedModelKinds() {
    #expect(CloudProvider.allCases.first == .openAI)
    for provider in CloudProvider.allCases {
        let empty = CloudProviderConfiguration()
        let audio = provider.modelChoices(.transcription, saved: empty)
        let text = provider.modelChoices(.text, saved: empty)
        #expect(!audio.isEmpty == provider.supportsTranscription)
        #expect(text.count >= 2)
        #expect(Set(audio).isDisjoint(with: text))
        #expect(Set(audio).count == audio.count)
        #expect(Set(text).count == text.count)
        if provider == .openRouter {
            #expect((audio + text).allSatisfy { $0.contains("/") })
        }
    }
}

@Test func modelChoicesPreserveSavedIdentifiersWithoutDuplicates() {
    let saved = CloudProviderConfiguration(transcriptionModel: "gpt-transcribe", textModel: "gpt-4.1-mini")
    let audio = CloudProvider.openAI.modelChoices(.transcription, saved: saved)
    let text = CloudProvider.openAI.modelChoices(.text, saved: saved)
    #expect(audio.first == saved.transcriptionModel)
    #expect(audio.filter { $0 == saved.transcriptionModel }.count == 1)
    #expect(text.first == saved.textModel)
    #expect(text.contains("gpt-5.4-mini"))
    #expect(!audio.contains(saved.textModel))
}
