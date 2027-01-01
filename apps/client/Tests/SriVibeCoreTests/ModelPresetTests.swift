import Foundation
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

@Test func openAIPresetsAndAccountModelsStayInTheirOwnMenus() throws {
    let latest = ["gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.3-astra"]
    let presets = CloudProvider.openAI.modelChoices(.text, saved: .init())
    #expect(presets == latest + ["gpt-5.4-mini", "gpt-5.4"])
    let speech = ["gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"]
    let chat = latest + ["gpt-6.2-astra", "gpt-5.4-mini", "gpt-4o-mini", "o4-mini"]
    let incompatible = ["gpt-live-transcribe", "gpt-realtime-2.1", "gpt-4o-transcribe-diarize",
                        "gpt-4o-audio-preview", "gpt-4o-mini-tts", "gpt-image-2.5", "gpt-5-codex",
                        "gpt-5-pro", "gpt-5-search-api", "o3-deep-research", "text-embedding-3-large",
                        "gpt-6.2-cyber", "omni-moderation-latest", "gpt-6\nbad", ""]
    var saved = CloudProviderConfiguration(transcriptionModel: "old-speech", textModel: "saved-chat")
    saved.openAIModels = OpenAIModelCatalog(identifiers: speech + chat + incompatible + speech + chat)
    let restored = try JSONDecoder().decode(CloudProviderConfiguration.self, from: JSONEncoder().encode(saved))
    #expect(restored.openAIModels?.text == chat)
    #expect(restored.openAIModels?.transcription == speech)
    #expect(CloudProvider.openAI.modelChoices(.text, saved: restored) == ["saved-chat"] + chat + ["gpt-5.4"])
    #expect(CloudProvider.openAI.modelChoices(.transcription, saved: restored) == ["old-speech"] + speech)
    for other in [CloudProvider.anthropic, .openRouter] {
        let result = other.modelChoices(.text, saved: restored)
        #expect(Set(result).isDisjoint(with: chat))
    }
}
