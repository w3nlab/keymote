import Foundation
import KeymoteASR
import SriVibeCore

private struct CloudRecognizer: RecognitionEngine {
    let provider: CloudProvider
    let config: CloudProviderConfiguration
    let gateway: CloudModelGateway

    func validateReadiness() throws {
        guard provider.supportsTranscription, config.isReadyForTranscription else {
            throw CloudModelError.notConfigured(provider)
        }
    }

    func transcribe(_ request: RecognitionRequest) async throws -> RecognitionResult {
        let result = try await gateway.transcribe(audio: request.audio, provider: provider, configuration: config,
                                                  languageCode: request.language, keywords: request.keywords)
        return RecognitionResult(text: result.text, device: provider.rawValue)
    }
}

extension AppConfiguration {
    var recognition: RecognitionSettings { recognitionSettings ?? .init() }

    var recognitionReady: Bool {
        if recognition.local {
            return ModelStore.shared.installed(recognition.model) && RuntimeManager.available(recognition.model)
        }
        let provider = cloudTranscriptionProvider ?? .openAI
        return provider.supportsTranscription && cloudProviders?[provider]?.isReadyForTranscription == true
    }

    func recognizer(gateway: CloudModelGateway = CloudModelGateway()) -> any RecognitionEngine {
        if recognition.local { return LocalRecognizer(recognition) }
        let provider = cloudTranscriptionProvider ?? .openAI
        return CloudRecognizer(provider: provider, config: cloudProviders?[provider] ?? .init(), gateway: gateway)
    }
}

extension VoiceConfiguration {
    var localTerms: [String] {
        guard dictionary else { return [] }
        return words.filter { !$0.pending && $0.enabled && !$0.term.isEmpty }.map(\.term)
    }
}
