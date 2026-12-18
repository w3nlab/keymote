import AppKit
import Testing
import SriVibeCore
@testable import SriVibe

@MainActor
final class TestDestination: VoiceDestination {
    var editable = true
    var terminalPaste = false
    var secure = false
    let subject = false
    var selected = "existing text"
    var before = "preceding"
    var after = "following"
    let scene = WritingContext.email
    let tone = VoiceTone.formal
    let screen: NSScreen? = nil
    var writes: [String] = []
    var outcome = InsertionOutcome.verified
    func insert(_ text: String, settings: VoiceConfiguration) async -> InsertionOutcome {
        if outcome == .verified || outcome == .pasteSent { writes.append(text) }
        return outcome
    }
}

@MainActor
private final class SampleRecognition: SpeechRecognizer {
    let level = 0.0
    var started = false
    var spoken = "please shorten"
    func start() async throws { started = true }
    func finish() async throws -> VoiceTranscript { VoiceTranscript(text: spoken) }
    func cancel() {}
}

private actor TestProcessor: VoiceTextProcessor {
    private(set) var requests: [TextProcessingRequest] = []
    func process(_ request: TextProcessingRequest) async throws -> String {
        requests.append(request)
        return "final " + request.mode.rawValue
    }
}

@MainActor private func configuration() -> AppConfiguration {
    var config = AppConfiguration()
    var voice = VoiceConfiguration()
    voice.hud = false
    voice.enabled = true
    voice.textProvider = .anthropic
    voice.languages = ["English", "中文"]
    config.smartVoice = voice
    config.cloudProviders = [.openAI: CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "test", transcriptionModel: "test"),
                             .anthropic: CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "test", textModel: "test")]
    return config
}

@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}

@Test @MainActor func allModesRespectContextAndIndependentServices() async throws {
    let document = TestDestination()
    let processor = TestProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in document }, processor: { provider, _ in
            #expect(provider == .anthropic)
            return processor
        })
    defer { controller.stop() }
    for mode in [VoiceMode.dictate, .translate, .edit] {
        document.selected = mode == .edit ? "existing text" : ""
        for provider in [CloudProvider.openAI, .openRouter] {
            var config = configuration()
            config.smartVoice?.context = mode != .translate
            config.cloudTranscriptionProvider = provider
            config.cloudProviders?[provider] = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "fake", transcriptionModel: "gpt-transcribe")
            controller.handle(.start(mode), configuration: config, remote: true)
            try await waitUntil { controller.session?.state == .recording }
            controller.handle(.nextLanguage, configuration: config, remote: false)
            controller.handle(.finish, configuration: config, remote: false)
            try await waitUntil { !controller.active }
            let request = try #require(await processor.requests.last)
            #expect(request.mode == mode)
            #expect(request.selectedText == (mode == .edit ? document.selected : nil))
            #expect(request.targetLanguage == (mode == .translate ? "中文" : nil))
            let payload = try PromptBuilder.input(request)
            #expect(!payload.contains(document.before) && !payload.contains(document.after))
            #expect(request.tone == .formal)
            #expect(document.writes.last == "final " + mode.rawValue)
        }
        let pair = await processor.requests.suffix(2)
        let inputs = try pair.map(PromptBuilder.input)
        #expect(inputs.first == inputs.last)
    }
    #expect(document.writes.count == 6)
}

@Test @MainActor func secureAndMissingSelectionNeverStartAndUncertainWritesStayVisible() async throws {
    let document = TestDestination()
    let audio = SampleRecognition()
    var config = configuration()
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in document })
    defer { controller.stop() }
    document.secure = true
    controller.handle(.start(.dictate), configuration: config, remote: false)
    #expect(controller.session?.state == .failed)
    controller.cancel()
    document.secure = false
    document.selected = ""
    controller.handle(.start(.edit), configuration: config, remote: true)
    #expect(controller.session?.state == .failed)
    #expect(!audio.started)
    controller.cancel()
    for outcome in [InsertionOutcome.unsafe, .attempted] {
        document.outcome = outcome
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: true)
        try await waitUntil { controller.session?.state == .preview }
        #expect(document.writes.isEmpty)
        controller.cancel()
    }
}

@MainActor
private final class InterruptedRecognition: SpeechRecognizer {
    let level = 0.0
    var starts = 0
    var submissions = 0
    var canRetry: Bool { submissions == 1 }
    func start() async throws { starts += 1 }
    func finish() async throws -> VoiceTranscript {
        submissions += 1
        guard submissions > 1 else { throw CloudModelError.transport(.networkConnectionLost, "lost") }
        return VoiceTranscript(text: "recovered")
    }
    func cancel() {}
}

@Test @MainActor func explicitRetryReusesRecordingAndWritesOnce() async throws {
    let capture = InterruptedRecognition()
    let field = TestDestination()
    var config = configuration()
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(makeRecognizer: { _ in capture }, destination: { _ in field })
    defer { controller.stop() }
    controller.handle(.start(.dictate), configuration: config, remote: true)
    controller.handle(.finish, configuration: config, remote: false)
    try await waitUntil { controller.session?.state == .failed }
    #expect(field.writes.isEmpty)
    controller.handle(.confirm, configuration: config, remote: true)
    try await waitUntil { !controller.active }
    #expect(capture.starts == 1)
    #expect(capture.submissions == 2)
    #expect(field.writes == ["recovered"])
}

private actor TransientProcessingFailure: VoiceTextProcessor {
    var attempts = 0
    func process(_ request: TextProcessingRequest) throws -> String {
        attempts += 1
        if attempts == 1 { throw CloudModelError.http(429) }
        return "shorter"
    }
}

@Test @MainActor func editRetryDoesNotReplaceSelectionWithInstruction() async throws {
    let field = TestDestination()
    let processor = TransientProcessingFailure()
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in field }, processor: { _,_ in processor })
    defer { controller.stop() }
    let config = configuration()
    var history: [VoiceHistory.Entry] = []
    controller.onResult = { history.append($0) }
    controller.handle(.start(.edit), configuration: config, remote: false)
    controller.handle(.finish, configuration: config, remote: true)
    try await waitUntil { controller.session?.state == .failed }
    #expect(field.writes.isEmpty)
    controller.retry()
    try await waitUntil { !controller.active }
    #expect(field.writes == ["shorter"])
    #expect(history.map(\.text) == ["shorter"])
}

@Test @MainActor func missingCloudASRStopsBeforeMicrophoneEvenWithPolishingOff() {
    let capture = SampleRecognition()
    let field = TestDestination()
    let controller = VoiceSessionController(makeRecognizer: { _ in capture }, destination: { _ in field })
    defer { controller.stop() }
    var config = configuration()
    config.smartVoice?.ai = false
    config.cloudProviders?[.openAI] = nil
    for mode in [VoiceMode.dictate, .translate, .edit] {
        controller.handle(.start(mode), configuration: config, remote: false)
        #expect(controller.session?.state == .failed)
        #expect(!capture.started)
        #expect(field.writes.isEmpty)
        controller.cancel()
    }
}

@Test @MainActor func noFieldNeverPastesIntoLaterFocus() async throws {
    let field = TestDestination()
    let processor = TestProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in field }, processor: { _, _ in processor })
    defer { controller.stop() }
    var saved: [VoiceHistory.Entry] = []
    var copied: [String] = []
    controller.onResult = { saved.append($0) }
    controller.copyResult = { copied.append($0); return true }
    let config = configuration()
    for mode in [VoiceMode.dictate, .translate] {
        field.editable = false
        controller.handle(.start(mode), configuration: config, remote: false)
        field.editable = true
        controller.handle(.finish, configuration: config, remote: true)
        try await waitUntil { controller.hasResult }
        let request = try #require(await processor.requests.last)
        #expect(request.selectedText == nil)
        #expect(field.writes.isEmpty && copied.isEmpty)
        #expect(saved.last?.text == "final " + mode.rawValue)
        #expect(saved.last?.language == (mode == .translate ? "English" : nil))
        controller.handle(mode == .translate ? .confirm : .cancel, configuration: config, remote: true)
        #expect(!controller.active)
    }
    #expect(saved.count == 2)
    #expect(copied == ["final translate"])
}

@Test @MainActor func historyCanBeDisabledAndFailedCopyKeepsResult() async throws {
    let field = TestDestination()
    field.outcome = .unsafe
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() }, destination: { _ in field })
    defer { controller.stop() }
    var config = configuration()
    config.smartVoice?.saveHistory = false
    config.smartVoice?.ai = false
    controller.onResult = { _ in Issue.record("History disabled") }
    controller.copyResult = { _ in false }
    controller.handle(.start(.dictate), configuration: config, remote: true)
    controller.handle(.finish, configuration: config, remote: false)
    try await waitUntil { controller.hasResult }
    controller.handle(.confirm, configuration: config, remote: false)
    #expect(controller.hasResult && field.writes.isEmpty)
    controller.handle(.cancel, configuration: config, remote: false)
    #expect(!controller.active)
}

private struct EchoedParagraph: VoiceTextProcessor {
    let output: String
    func process(_ request: TextProcessingRequest) async throws -> String {
        #expect(request.replacingSelection)
        #expect(request.selectedText == (request.mode == .edit ? "周三" : nil))
        return output
    }
}

@Test @MainActor func selectedWordsNeverReceiveSurroundingParagraph() async throws {
    let field = TestDestination()
    field.before = "我们约在"
    field.selected = "周三"
    field.after = "下午开会。"
    let audio = SampleRecognition()
    audio.spoken = "周五。"
    let config = configuration()
    for mode in [VoiceMode.dictate, .edit] {
        for output in ["周五", "我们约在周五下午开会。", "周三，周五。", "我们约在周三下午开会。改到周五。"] {
            field.writes = []
            var history: [String] = []
            let controller = VoiceSessionController(makeRecognizer: { _ in audio },
                destination: { _ in field }, processor: { _,_ in EchoedParagraph(output: output) })
            defer { controller.stop() }
            controller.onResult = { history.append($0.text) }
            controller.handle(.start(mode), configuration: config, remote: false)
            controller.handle(.finish, configuration: config, remote: false)
            try await waitUntil { !controller.active || controller.preview }
            if output.contains("改到") {
                #expect(controller.hasResult)
                #expect(field.writes.isEmpty && history.isEmpty)
            } else {
                #expect(field.writes == ["周五"])
                #expect(history == ["周五"])
                #expect(field.before + field.writes.joined() + field.after == "我们约在周五下午开会。")
            }
        }
    }
}

@Test func deliberateSelectionEditsKeepUnchangedWordsInsideSelection() {
    let result = VoiceInsertion.replacingSelection("明天下午开会", transcript: "把上午改成下午",
        selected: "明天上午开会", before: "请注意，", after: "。")
    #expect(result == "明天下午开会")
    #expect(VoiceInsertion.replacingSelection("再见", transcript: "再见", selected: "你好", before: "再", after: "") == "再见")
}

private actor CursorPolisher: VoiceTextProcessor {
    private(set) var payloads: [String] = []
    func process(_ request: TextProcessingRequest) async throws -> String {
        payloads.append(try PromptBuilder.input(request))
        return request.transcript.replacingOccurrences(of: "嗯，", with: "") + "。"
    }
}

@Test @MainActor func consecutiveDictationOnlyInsertsAndSavesLatestSpeech() async throws {
    let field = TestDestination()
    field.selected = ""
    field.before = ""
    field.after = "下周再讨论。"
    let processor = CursorPolisher()
    let audio = SampleRecognition()
    let controller = VoiceSessionController(makeRecognizer: { _ in audio },
        destination: { _ in field }, processor: { _, _ in processor })
    defer { controller.stop() }
    var history: [String] = []
    controller.onResult = { history.append($0.text) }
    var config = configuration()
    config.smartVoice?.context = true
    for speech in ["今天确认时间", "嗯，明天发通知"] {
        audio.spoken = speech
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
        field.before = field.writes.joined()
    }
    let payloads = await processor.payloads
    #expect(payloads.count == 2)
    let latest = try #require(payloads.last)
    #expect(latest.contains("明天发通知"))
    #expect(!latest.contains("今天确认时间") && !latest.contains("下周再讨论"))
    #expect(field.writes == ["今天确认时间。", "明天发通知。"])
    #expect(history == field.writes)
    #expect(field.before + field.after == "今天确认时间。明天发通知。下周再讨论。")
}

@Test func cursorChecksPreserveIntentionalRepetitionAndRejectAmbiguousEchoes() {
    func insert(_ output: String, _ spoken: String) -> String? {
        VoiceInsertion.atCursor(output, transcript: spoken, before: "上一段。", after: "下一段。")
    }
    #expect(insert("上一段。新内容。下一段。", "新内容") == "新内容。")
    #expect(insert("上一段。新内容。", "新内容") == "新内容。")
    #expect(insert("上一段。", "上一段。") == "上一段。")
    #expect(insert("上一段。还夹杂其他内容。", "新内容") == nil)
}

@Test func terminalPasteIsLimitedToKnownTargetsAndSingleLines() {
    let rex = "com.superlogical.rex"
    #expect(WritingContext.detect(rex) == .terminal)
    #expect(TerminalPaste.accepts(bundle: rex, role: "AXWindow", secure: false, selectionLength: 0))
    #expect(TerminalPaste.accepts(bundle: "com.apple.Terminal", role: "AXTextArea", secure: false, selectionLength: 0))
    #expect(!TerminalPaste.accepts(bundle: "other.terminal", role: "AXTextArea", secure: false, selectionLength: 0))
    #expect(!TerminalPaste.accepts(bundle: rex, role: "AXButton", secure: false, selectionLength: 0))
    #expect(!TerminalPaste.accepts(bundle: rex, role: "AXTextArea", secure: true, selectionLength: 0))
    #expect(!TerminalPaste.accepts(bundle: rex, role: "AXTextArea", secure: false, selectionLength: 2))
    #expect(TerminalPaste.safeLine("检查 Swift 的输出"))
    for value in ["", "a\nb", "a\rb", "a\tb", "\u{1b}[A", "a\u{2028}b"] {
        #expect(!TerminalPaste.safeLine(value))
    }
}

@Test @MainActor func terminalPasteDoesNotRequireAnEditableRangeOrReadback() async throws {
    let field = TestDestination()
    field.editable = false
    field.selected = ""
    field.terminalPaste = true
    field.outcome = .pasteSent
    let audio = SampleRecognition()
    var config = configuration()
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    for speech in ["一次输入", "多行\n输入", "切窗"] {
        audio.spoken = speech
        if speech == "切窗" { field.outcome = .unsafe }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        #expect(controller.hasResult == (speech != "一次输入"))
        #expect(field.writes == ["一次输入"])
        controller.cancel()
    }
}
