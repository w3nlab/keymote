import os
import AppKit
import Foundation
import Testing
import SriVibeCore
@testable import SriVibe

@Test func hudAvoidsDockOnSecondaryDisplay() {
    let screen = CGRect(x: -1920, y: 120, width: 1920, height: 1080)
    let size = CGSize(width: 128, height: 32)
    let dock = VoiceOverlayPositioner.origin(frame: screen, visible: screen.insetBy(dx: 0, dy: 80), size: size, dockTop: nil)
    #expect(dock == CGPoint(x: -1024, y: 220))
    #expect(VoiceOverlayPositioner.origin(frame: screen, visible: screen, size: size, dockTop: nil).y == 152)
    #expect(VoiceOverlayPositioner.origin(frame: screen, visible: screen, size: size, dockTop: 230).y == 250)
}

@Test(arguments: [VoiceMode.dictate, .translate, .edit])
func promptContainsOnlyModeInputs(_ mode: VoiceMode) throws {
    let request = TextProcessingRequest(mode: mode, transcript: "周五发布 Keymote",
        targetLanguage: mode == .translate ? "English" : nil, selectedText: mode == .edit ? "original" : nil,
        style: .development, subject: false, dictionary: [])
    let prompt = try PromptBuilder.input(request)
    #expect(!prompt.contains("\"before\"") && !prompt.contains("\"after\""))
    #expect(prompt.contains("周五发布 Keymote"))
    #expect(prompt.contains("original") == (mode == .edit))
    #expect(prompt.contains("English") == (mode == .translate))
    #expect(!prompt.contains("gpt-transcribe"))
}

private final class ModelFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.path.hasSuffix("transcriptions") {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var bytes = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    if n <= 0 { break }
                    data.append(contentsOf: bytes.prefix(n))
                }
                stream.close()
            }
            let payload = String(decoding: data, as: UTF8.self)
            let valid = payload.contains("简体中文听写") && payload.contains("keywords[]") && payload.contains("languages[]")
                && !payload.contains("name=\"language\"") && payload.contains("Keymote")
            if payload.contains("RIFF") && payload.contains("WAVE") && data.count > 3200 {
                body = #"{"text":"test phrase"}"#
            } else {
                body = valid ? #"{"text":"测试"}"# : "{}"
            }
        } else {
            let reason = request.value(forHTTPHeaderField: "Authorization") == "Bearer cutoff" ? "length" : "stop"
            body = #"{"choices":[{"finish_reason":"\#(reason)","message":{"content":"output"}}]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func mockGPTMultipartAndTruncatedText() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ModelFixture.self]
    let gateway = CloudModelGateway(makeSession: { URLSession(configuration: configuration) }, decrypt: { $0 })
    var config = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "mock", transcriptionModel: "gpt-transcribe", textModel: "mock")
    let check = try await VoiceModelCheck.run(provider: .openAI, configuration: config, audio: true, gateway: gateway)
    #expect(check == "test phrase")
    let result = try await gateway.transcribe(audio: Data([1]), provider: .openAI, configuration: config, languageCode: "zh", keywords: ["Keymote"])
    #expect(result.text == "测试")
    let output = try await gateway.generateText("prompt", provider: .openAI, configuration: config)
    #expect(output == "output")
    config.encryptedAPIKey = "cutoff"
    await #expect(throws: CloudModelError.self) {
        try await gateway.generateText("prompt", provider: .openAI, configuration: config)
    }
}

@MainActor private final class FakeAudio: SpeechRecognizer {
    var level: Double = 0
    var starts = 0
    var finishes = 0
    var cancelled = 0
    func start() async throws { starts += 1 }
    func finish() async throws -> VoiceTranscript {
        finishes += 1
        try? await Task.sleep(for: .milliseconds(5))
        throw CancellationError()
    }
    func cancel() { cancelled += 1 }
}

@Test @MainActor func repeatedCancellationIgnoresStaleAudioTasks() async throws {
    let fake = FakeAudio()
    let controller = VoiceSessionController(makeRecognizer: { _ in fake }, destination: { _ in TestDestination() })
    defer { controller.stop() }
    var settings = VoiceConfiguration()
    settings.enabled = true
    settings.ai = false
    settings.context = false
    var config = AppConfiguration()
    config.smartVoice = settings
    config.cloudProviders = [.openAI: CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "fake", transcriptionModel: "test")]
    for _ in 0..<50 {
        controller.handle(.start(.dictate), configuration: config, remote: false)
        let id = controller.session?.id
        controller.handle(.start(.edit), configuration: config, remote: true)
        #expect(controller.session?.id == id)
        controller.handle(.finish, configuration: config, remote: true)
        for _ in 0..<100 where controller.session?.state != .recognizing { await Task.yield() }
        #expect(controller.session?.state == .recognizing)
        controller.cancel()
        #expect(!controller.active)
    }
    try await Task.sleep(for: .milliseconds(15))
    #expect(!controller.active)
    #expect(fake.starts == 50)
    #expect(fake.cancelled == 50)
}

@Test @MainActor func nonActivatingVoicePanelLayout() async throws {
    let app = NSApplication.shared
    guard let screen = NSScreen.main else { return }
    let hud = VoiceOverlayController()
    hud.pin(screen)
    let previous = app.keyWindow
    hud.show(.recording, "Listening")
    defer { hud.hide() }
    let panel = hud.panel
    for _ in 0..<100 {
        if panel.alphaValue > 0.9 && panel.isVisible { break }
        try await Task.sleep(for: .milliseconds(15))
    }
    #expect(panel.isVisible)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.level == .floating)
    #expect(app.keyWindow === previous)
    #expect(!panel.ignoresMouseEvents)
    #expect(panel.frame.size == CGSize(width: 168, height: 32))
    #expect(abs(panel.frame.midX - screen.frame.midX) <= 1)
    #expect(panel.frame.minY >= screen.visibleFrame.minY + 20)
    #expect(panel.alphaValue > 0.9)
    hud.mode = .translate
    hud.show(.recording, "English")
    #expect(panel.frame.size == CGSize(width: 192, height: 32))
    let base = panel.frame.minY
    hud.show(.recording, "Português (Brasil)")
    #expect(panel.frame.width <= 320)
    #expect(panel.frame.minY == base)
    hud.show(.processing, "Translating…")
    #expect(panel.ignoresMouseEvents)
    #expect(panel.frame.height == 32)
    hud.show(.preview, "", text: "Result")
    #expect(panel.frame.height == 176)
    #expect(!panel.ignoresMouseEvents)
    #expect(app.keyWindow === previous)
    hud.hide()
    for _ in 0..<100 {
        if !panel.isVisible { break }
        try await Task.sleep(for:.milliseconds(15))
    }
    #expect(!panel.isVisible)
}

@MainActor @Test func fnConsumesBothEdgesAndFiresOnce() {
    let monitor = GlobalVoiceShortcutMonitor()
    var intents: [VoiceIntent] = []
    monitor.send = { intents.append($0) }
    #expect(monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn))
    #expect(monitor.consume(.keyDown, code: 63, flags: []))
    #expect(monitor.consume(.keyDown, code: 63, flags: [], repeating: true))
    #expect(intents.isEmpty)
    #expect(monitor.consume(.flagsChanged, code: 63, flags: []))
    #expect(monitor.consume(.keyUp, code: 63, flags: []))
    monitor.active = true
    #expect(monitor.consume(.keyDown, code: 63, flags: []))
    #expect(monitor.consume(.keyUp, code: 63, flags: []))
    #expect(intents == [.start(.dictate), .finish])
}

@MainActor @Test func fnChordsDoNotTriggerDictationOnRelease() {
    let monitor = GlobalVoiceShortcutMonitor()
    var intents: [VoiceIntent] = []
    monitor.send = { intents.append($0) }
    for code in [56, 49, 123, 14] {
        #expect(monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn))
        if code == 56 {
            #expect(!monitor.consume(.flagsChanged, code: code, flags: [.maskShift, .maskSecondaryFn]))
        } else {
            #expect(monitor.consume(.keyDown, code: code, flags: .maskSecondaryFn) == (code == 49))
            #expect(monitor.consume(.keyUp, code: code, flags: .maskSecondaryFn) == (code == 49))
        }
        #expect(monitor.consume(.flagsChanged, code: 63, flags: []))
    }
    #expect(intents == [.start(.translate), .start(.edit)])
    #expect(!monitor.consume(.keyDown, code: 49, flags: [.maskCommand, .maskControl]))
}

private final class DroppedVoiceConnection: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let audio = request.url?.path.hasSuffix("transcriptions") == true
        client?.urlProtocol(self, didFailWithError: URLError(audio ? .networkConnectionLost : .timedOut))
    }
    override func stopLoading() {}
}

@Test func failedCloudPostRequiresExplicitRetryOnFreshSession() async throws {
    let count = OSAllocatedUnfairLock(initialState: 0)
    let gateway = CloudModelGateway(makeSession: {
        let attempt = count.withLock { $0 += 1; return $0 }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = attempt == 2 ? [ModelFixture.self] : [DroppedVoiceConnection.self]
        return URLSession(configuration: config)
    }, decrypt: { $0 })
    let config = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "mock",
        transcriptionModel: "gpt-transcribe", textModel: "mock")
    func transcribe() async throws -> String {
        try await gateway.transcribe(audio: Data([1]), provider: .openAI, configuration: config,
            languageCode: "zh", keywords: ["Keymote"]).text
    }
    do {
        _ = try await transcribe()
        Issue.record("Dropped request should fail without replay")
    } catch CloudModelError.transport(let code, _) {
        #expect(code == .networkConnectionLost)
    }
    #expect(count.withLock { $0 } == 1)
    #expect(try await transcribe() == "测试")
    do {
        _ = try await gateway.generateText("test", provider: .openAI, configuration: config)
        Issue.record("Expected text timeout")
    } catch CloudModelError.transport(let code, _) {
        #expect(code == .timedOut)
    }
    #expect(count.withLock { $0 } == 3)
}

@Test func retiredIndicatorSettingsAreIgnoredAndDropped() throws {
    var current = VoiceConfiguration()
    current.enabled = true
    current.languages = ["日本語", "English"]
    let data = try JSONEncoder().encode(current)
    var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let retired = ["hud", "waveform", "timer", "success"]
    for key in retired { legacy[key] = false }
    let decoded = try JSONDecoder().decode(VoiceConfiguration.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(decoded == current)
    let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
    for key in retired { #expect(saved[key] == nil) }
}

@MainActor @Test func fnWithMediaKeysPassesThroughWithoutStartingOrStoppingVoice() throws {
    let monitor = GlobalVoiceShortcutMonitor()
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    for active in [false, true] {
        monitor.active = active
        for key in [7, 0, 1, 16] {
            _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
            for state in [0xA00, 0xB00] {
                let event = try #require(NSEvent.otherEvent(
                    with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state)),
                    timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                    data1: (key << 16) | state, data2: -1)?.cgEvent)
                #expect(!monitor.handle(event.type, event))
            }
            _ = monitor.consume(.flagsChanged, code: 63, flags: [])
        }
        _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
        #expect(!monitor.consume(.keyUp, code: 109, flags: .maskSecondaryFn))
        _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    }
    #expect(sent.isEmpty)
    monitor.active = false
    _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
    _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    #expect(sent == [.start(.dictate)])
}

@MainActor @Test func sessionGlobeFilterConsumesOnlyFnAndSharesShortcutState() throws {
    let monitor = GlobalVoiceShortcutMonitor()
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    func edge(_ down: Bool, session: Bool) throws -> Bool {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down))
        event.flags = down ? .maskSecondaryFn : []
        return monitor.handle(.flagsChanged, event, fnOnly: session)
    }
    #expect(try edge(true, session: true))
    #expect(try edge(false, session: true))
    #expect(sent == [.start(.dictate)])
    #expect(try edge(true, session: false))
    #expect(try edge(true, session: true))
    #expect(monitor.consume(.keyDown, code: 49, flags: .maskSecondaryFn))
    #expect(monitor.consume(.keyUp, code: 49, flags: .maskSecondaryFn))
    #expect(try edge(false, session: true))
    #expect(try edge(false, session: false))
    #expect(sent == [.start(.dictate), .start(.edit)])
    let arrow = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: true))
    arrow.flags = .maskSecondaryFn
    monitor.active = true
    monitor.translating = true
    #expect(!monitor.handle(.keyDown, arrow, fnOnly: true))
    #expect(sent.count == 2)
}

@MainActor @Test func globe179IsSuppressedInBothTapsAndDeduplicatedWithFn63() throws {
    for session in [false, true] {
        for sequence in [[179,-179], [63,179,-179,-63], [179,63,-63,-179],
                         [63,-63,179,-179], [179,-179,63,-63]] {
            let monitor = GlobalVoiceShortcutMonitor()
            var sent = [VoiceIntent]()
            monitor.send = { sent.append($0) }
            for edge in sequence {
                let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(abs(edge)), keyDown: edge > 0))
                event.flags = edge > 0 ? .maskSecondaryFn : []
                let type: CGEventType = abs(edge) == 63 ? .flagsChanged : (edge > 0 ? .keyDown : .keyUp)
                #expect(monitor.handle(type, event, fnOnly: session))
            }
            #expect(sent == [.start(.dictate)])
        }
    }
}

@MainActor @Test func globeAliasAfterShortcutCannotTriggerDictation() {
    let monitor = GlobalVoiceShortcutMonitor()
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    for key in [74, 49] {
        #expect(monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn))
        _ = monitor.consume(.keyDown, code: key, flags: .maskSecondaryFn)
        _ = monitor.consume(.keyUp, code: key, flags: .maskSecondaryFn)
        #expect(monitor.consume(.flagsChanged, code: 63, flags: []))
        #expect(monitor.consume(.keyDown, code: 179, flags: []))
        #expect(monitor.consume(.keyUp, code: 179, flags: []))
    }
    #expect(sent == [.start(.edit)])
    #expect(!monitor.consume(.keyDown, code: 49, flags: [.maskCommand,.maskControl]))
}

@MainActor @Test func fnPreparesOnceBeforeConfirmingAndDiscardsOtherChords() {
    let monitor = GlobalVoiceShortcutMonitor()
    var sequence: [String] = []
    monitor.prepareInput = { sequence.append($0 ? "prepare" : "discard") }
    monitor.send = { sequence.append($0 == .start(.dictate) ? "start" : "other") }
    for media in [true, false] {
        sequence.removeAll()
        _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
        _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
        #expect(sequence == ["prepare"])
        if media { _ = monitor.consume(.keyDown, code: 74, flags: .maskSecondaryFn) }
        _ = monitor.consume(.flagsChanged, code: 63, flags: [])
        #expect(sequence == ["prepare", media ? "discard" : "start"])
    }
    sequence.removeAll()
    monitor.active = true
    _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
    #expect(sequence.isEmpty)
}

@MainActor @Test func fnGraveStartsCodeOnceAndFnFinishes() {
    let monitor = GlobalVoiceShortcutMonitor()
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    #expect(!monitor.consume(.keyDown, code: 50, flags: []))
    _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
    #expect(monitor.consume(.keyDown, code: 50, flags: .maskSecondaryFn))
    #expect(monitor.consume(.keyDown, code: 50, flags: .maskSecondaryFn, repeating: true))
    _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    #expect(monitor.consume(.keyUp, code: 50, flags: []))
    #expect(sent == [.start(.code)])
    monitor.active = true
    _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
    _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    #expect(sent == [.start(.code), .finish])
}

@MainActor @Test func languageArrowsOnlySwitchDuringTranslation() {
    let monitor = GlobalVoiceShortcutMonitor()
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    monitor.active = true
    for code in [123, 126, 124, 125] {
        monitor.translating = false
        #expect(!monitor.consume(.keyDown, code: code, flags: []))
        monitor.translating = true
        #expect(monitor.consume(.keyDown, code: code, flags: []))
        #expect(monitor.consume(.keyUp, code: code, flags: []))
    }
    #expect(sent == [.previousLanguage, .previousLanguage, .nextLanguage, .nextLanguage])
}
