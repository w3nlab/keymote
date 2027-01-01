import CryptoKit
import Foundation
import SriVibeCore
import SwiftUI
import Testing
@testable import SriVibe

private final class ModelListFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let valid = request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil
            && url.scheme == "https" && url.host == "api.openai.com" && url.path == "/v1/models"
        let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let status: Int, body: String
        switch request.value(forHTTPHeaderField: "Authorization") {
        case "Bearer active" where valid && cursor == nil:
            status = 200
            body = """
            {"object":"list","has_more":true,"last_id":"after:1&2","data":[
              {"id":"gpt-6.3-astra","shutdown_date":null},{"id":"gpt-transcribe"},
              {"id":"gpt-4o","shutdown_date":"2000-01-01"},{"id":"gpt-image-2.5"}]}
            """
        case "Bearer active" where valid && cursor == [.init(name: "after", value: "after:1&2")]:
            status = 200
            body = #"{"has_more":false,"data":[{"id":"gpt-6.3-astra"},{"id":"gpt-6-luna"},{"id":"whisper-1"}]}"#
        case "Bearer loop" where valid:
            status = 200
            body = #"{"has_more":true,"last_id":"same","data":[{"id":"gpt-6-luna"}]}"#
        case "Bearer invalid" where valid:
            status = 200
            body = #"{"error":"missing list"}"#
        case "Bearer denied" where valid:
            status = 403
            body = "{}"
        default:
            status = 400
            body = "{}"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func gateway() -> CloudModelGateway {
        CloudModelGateway(makeSession: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ModelListFixture.self]
            return URLSession(configuration: configuration)
        }, decrypt: { $0 })
    }
}

@Test func openAIListIsReadOnlyAndHandlesPaginationAndFailure() async throws {
    let gateway = ModelListFixture.gateway()
    let config = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "active")
    let catalog = try await gateway.openAIModels(configuration: config)
    #expect(catalog.text == ["gpt-6.3-astra", "gpt-6-luna"])
    #expect(catalog.transcription == ["gpt-transcribe", "whisper-1"])
    for key in ["invalid", "loop"] {
        do {
            _ = try await gateway.openAIModels(configuration: .init(isEnabled: true, encryptedAPIKey: key))
            Issue.record("Invalid page accepted")
        } catch CloudModelError.invalidResponse {}
    }
    do {
        _ = try await gateway.openAIModels(configuration: .init(isEnabled: true, encryptedAPIKey: "denied"))
        Issue.record("Denied request accepted")
    } catch CloudModelError.http(403) {}
    do {
        _ = try await gateway.openAIModels(configuration: .init(isEnabled: false, encryptedAPIKey: "active"))
        Issue.record("Disabled provider was queried")
    } catch CloudModelError.notConfigured(.openAI) {}
}

@Test @MainActor func openAIRefreshPreservesSelectionsAndRejectsStaleResults() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let dir = URL.temporaryDirectory.appending(path: suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let key = SymmetricKey(size: .bits256)
    let store = ConfigurationStore(defaults: defaults)
    let initial = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "active",
        transcriptionModel: "whisper-1", textModel: "gpt-5.4")
    var config = AppConfiguration(cloudProviders: [.openAI: initial])
    config.cloudTranscriptionModel = "gpt-transcribe"
    config.smartVoice = VoiceConfiguration()
    config.smartVoice?.assistantCloudModel = "unlisted"
    config.smartVoice?.polishingCloudModel = "gpt-5.4-mini"
    store.save(config)
    let model = AppModel(defaults: defaults,
        vault: DictionaryVault(file: dir.appending(path: "words"), key: { key }),
        history: VoiceHistory(file: dir.appending(path: "history"), key: { key }))
    defer { model.stop() }
    let gateway = ModelListFixture.gateway()
    try await model.refreshOpenAIModels { original in
        #expect(model.refreshingOpenAIModels)
        model.voiceOptions.polishingCloudModel = "gpt-6-luna"
        return try await gateway.openAIModels(configuration: original)
    }
    #expect(!model.refreshingOpenAIModels)
    let saved = store.load()
    let provider = try #require(saved.cloudProviders?[.openAI])
    let catalog = try #require(provider.openAIModels)
    #expect(provider.textModel == "gpt-5.4")
    #expect(saved.assistantCloudConfiguration.textModel == "unlisted")
    #expect(saved.polishingCloudConfiguration.textModel == "gpt-6-luna")
    #expect(saved.speechCloudConfiguration.transcriptionModel == "gpt-transcribe")
    #expect(provider.modelLabel("gpt-6-luna", kind: .text, language: .chinese) == "gpt-6-luna")
    #expect(provider.modelLabel("unlisted", kind: .text, language: .chinese).contains("未列出"))
    try model.saveCloudConfiguration(initial, provider: .openAI, plainAPIKey: nil)
    do {
        try await model.refreshOpenAIModels { _ in throw CloudModelError.http(401) }
        Issue.record("Failed refresh should throw")
    } catch CloudModelError.http(401) {}
    #expect(store.load().cloudProviders?[.openAI]?.openAIModels == catalog)
    do {
        try await model.refreshOpenAIModels { original in
            var replacement = original
            replacement.encryptedAPIKey = "different-account"
            try model.saveCloudConfiguration(replacement, provider: .openAI, plainAPIKey: nil)
            return catalog
        }
        Issue.record("Stale refresh should be discarded")
    } catch is CancellationError {}
    #expect(!model.refreshingOpenAIModels)
    #expect(store.load().cloudProviders?[.openAI]?.openAIModels == nil)
}

@Test @MainActor func openAIModelSearchKeepsTheDefaultAndSelectedModel() {
    let choices = (1...30).map { "gpt-6-luna-\($0)" } + ["gpt-6.3-astra"]
    var current: String? = "gpt-6-luna-1"
    let binding = Binding<String?>(get: { current }, set: { current = $0 })
    let selector = SettingsSelector(title: "助手模型", selection: binding,
        choices: choices, none: "默认", filterable: true) { $0 }.menuContent
    #expect(selector.matching("  AsTrA ") == ["gpt-6.3-astra"])
    #expect(selector.matching("missing").isEmpty)
    #expect(selector.matching("") == [nil] + choices.map(Optional.some))
    selector.chooseHighlighted(in: selector.matching("missing"))
    #expect(current == "gpt-6-luna-1")
    selector.chooseHighlighted(in: selector.matching("astra"))
    #expect(current == "gpt-6.3-astra")
    selector.chooseHighlighted(in: selector.matching("默认"))
    #expect(current == nil)
}
