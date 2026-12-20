import AppKit
import Testing
import SriVibeCore
@testable import SriVibe

@MainActor
final class TestDestination: VoiceDestination {
    var editable = true
    var terminalPaste = false
    var tui = false
    var checked = false
    func beginTerminalCheck() { checked = true }
    func canPasteMultiline() async -> Bool { checked && tui }
    var secure = false
    let subject = false
    var selected = "existing text"
    var verifiedContext = false
    func sharedContext() -> [String: String]? {
        verifiedContext ? VoicePolicy.context(before, after) : nil
    }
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
    config.smartVoice?.preferences.assistant = false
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
    let hud = VoiceOverlayController()
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in SampleRecognition() },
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
        #expect(hud.isTextResult && hud.title.isEmpty && hud.panel.frame.height == 176)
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

private let outlineSpeech = "我们现在测试一下转写。以下内容整理为一点、两点、三点这样的：第一点，我要写测试用例；第二点，代码审核；第三点，集成测试。"
private let outlineResult = "我们现在测试一下转写。\n\n1. 我要写测试用例\n2. 代码审核\n3. 集成测试。"

private actor EchoFormattingProcessor: VoiceTextProcessor {
    private(set) var requests: [TextProcessingRequest] = []
    func process(_ request: TextProcessingRequest) async throws -> String {
        requests.append(request)
        return request.transcript
    }
}

@Test @MainActor func spokenOutlineAtCursorAndTerminalReview() async throws {
    let destination = TestDestination()
    destination.selected = ""
    let audio = SampleRecognition()
    audio.spoken = outlineSpeech
    let processor = EchoFormattingProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in destination },
                                            processor: { _, _ in processor })
    defer { controller.stop() }
    var config = configuration()
    var copied = ""
    controller.copyResult = { copied = $0; return true }
    for (terminal, ai, format) in [(false, true, nil as VoiceFormatting?), (true, true, .markdown), (false, false, .markdown)] {
        destination.terminalPaste = terminal
        destination.editable = !terminal
        config.smartVoice?.ai = ai
        config.smartVoice?.formatting = format
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        if terminal {
            #expect(controller.hasResult)
            #expect(destination.writes == [outlineResult])
            controller.handle(.confirm, configuration: config, remote: false)
            #expect(copied == outlineResult)
        }
    }
    #expect(destination.writes == [outlineResult, outlineSpeech])
    let requests = await processor.requests
    #expect(requests.map(\.formatting) == [.automatic, .markdown])
    #expect(try PromptBuilder.input(requests[1]).contains(#""formatting":"markdown""#))
}

@Test func formattingDoesNotReinterpretOtherTasks() throws {
    var request = TextProcessingRequest(mode: .dictate, transcript: outlineSpeech, targetLanguage: nil,
                                        selectedText: nil, style: .assistant, subject: false, dictionary: [])
    let structured = "## 任务\n\n- [ ] 测试\n- [ ] 代码审核"
    #expect(VoiceFormattingResult.resolve(structured, for: request) == structured)
    for mode in [VoiceMode.edit, .translate] {
        request = TextProcessingRequest(mode: mode, transcript: outlineSpeech, targetLanguage: nil,
                                        selectedText: nil, style: .assistant, subject: false, dictionary: [])
        #expect(VoiceFormattingResult.resolve(outlineSpeech, for: request) == outlineSpeech)
    }
    for speech in ["原样输出。" + outlineSpeech, "帮我分析项目并用 Markdown 输出开发计划。", "以下内容整理成有序列表：第一点，写测试；第三点，代码审核。",
                   "原样输出“以下内容整理成有序列表：第一点，测试；第二点，发布。”", "价格是第一点五倍。"] {
        let input = TextProcessingRequest(mode: .dictate, transcript: speech, targetLanguage: nil, selectedText: nil,
                                          style: .terminal, subject: false, dictionary: [])
        #expect(VoiceFormattingResult.resolve(speech, for: input) == speech)
    }
}

@Test func formattingPreferencesPreserveLegacyVoiceSettings() throws {
    var settings = VoiceConfiguration()
    settings.enabled = true
    let old = try JSONEncoder().encode(settings)
    #expect(!String(decoding: old, as: UTF8.self).contains("formatting"))
    let restored = try JSONDecoder().decode(VoiceConfiguration.self, from: old)
    #expect(restored.enabled && restored.formatting == nil)
    for format in VoiceFormatting.allCases {
        settings.formatting = format
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(VoiceConfiguration.self, from: data) == settings)
    }
}

@Test @MainActor func confirmedTUIGetsRawMarkdownInOnePaste() async throws {
    let field = TestDestination()
    field.terminalPaste = true
    field.tui = true
    field.editable = false
    field.selected = ""
    field.outcome = .pasteSent
    let audio = SampleRecognition()
    let processor = EchoFormattingProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field },
                                            processor: { _, _ in processor })
    defer { controller.stop() }
    var config = configuration()
    config.smartVoice?.formatting = .markdown
    let markdown = """
    ## 开发任务

    1. 编写测试用例
       - 保留缩进
    2. 代码审核

    ```swift
    print(123)
    ```
    """
    for speech in [outlineSpeech, markdown] {
        audio.spoken = speech
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        #expect(!controller.hasResult)
    }
    #expect(field.writes == [outlineResult, markdown])
    for value in ["1. A\n\u{1B}[201~", "a\nb\rc", "\n\n", "a\n\u{00}"] {
        let result = await field.checkedInsert(value, settings: VoiceConfiguration())
        #expect(result == .reviewTerminal)
    }
    #expect(field.writes.count == 2)
}

@Test func terminalProbeRejectsShellAndUnprotectedRex() {
    func rex(_ name: String, _ bracketed: Bool) -> TerminalInput? {
        let json = #"{"block":"b","pid":22,"name":"\#(name)","bracketed":\#(bracketed)}"#
        return TerminalInput.parse(Data(json.utf8), location: "s", rex: true)
    }
    #expect(rex("codex", true)?.pane == "s/b")
    #expect(rex("codex", false) == nil)
    #expect(rex("zsh", true) == nil)
    let tty = "/dev/ttys002"
    let foreground = Data("  32  11  11 /bin/zsh\n  32  32  32 /opt/bin/codex\n".utf8)
    let suspended = Data("  11  11  11 /bin/zsh\n  11  32  32 /opt/bin/codex\n".utf8)
    #expect(TerminalInput.parse(foreground, location: tty, rex: false)?.pid == 32)
    #expect(TerminalInput.parse(suspended, location: tty, rex: false) == nil)
}

private let wrongLanguageQuestion = "Jakie uprawnienia są teraz potrzebne dla tej nowej funkcji?"

private struct WrongLanguageProcessor: VoiceTextProcessor {
    func process(_ request: TextProcessingRequest) async throws -> String { wrongLanguageQuestion }
}

@Test func chineseTranscriptionRejectsConfidentDriftButAllowsMixedTerms() {
    #expect(VoiceLanguageGuard.mismatchedTranscript(wrongLanguageQuestion, language: "zh"))
    #expect(!VoiceLanguageGuard.mismatchedTranscript(wrongLanguageQuestion, language: nil))
    #expect(!VoiceLanguageGuard.mismatchedTranscript("新增的功能需要什么权限", language: "zh"))
    #expect(!VoiceLanguageGuard.mismatchedTranscript("Keymote 的 Markdown 输入支持 Codex TUI", language: "zh"))
    #expect(!VoiceLanguageGuard.mismatchedTranscript("What permissions does this new feature need?", language: "zh"))
    #expect(!VoiceLanguageGuard.mismatchedTranscript("SwiftUI API", language: "zh"))
}

@Test @MainActor func ordinaryChineseQuestionSurvivesAccidentalTranslation() async throws {
    let field = TestDestination()
    field.selected = ""
    let audio = SampleRecognition()
    audio.spoken = "新增的功能需要什么权限"
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field },
                                            processor: { _, _ in WrongLanguageProcessor() })
    defer { controller.stop() }
    var config = configuration()
    config.speechRecognitionLanguage = .chineseSimplified
    config.smartVoice?.languages = ["Polski"]
    for mode in [VoiceMode.dictate, .translate] {
        controller.handle(.start(mode), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
    }
    #expect(field.writes == [audio.spoken, wrongLanguageQuestion])
}

@Test func rexScriptingHostPrefixIsRemovedOnlyForLocalCLILookup() {
    let host = UUID().uuidString
    let uuid = UUID().uuidString.lowercased()
    let session = "session:" + uuid
    for raw in [uuid, session, host + "/" + session, host + "/" + uuid.uppercased()] {
        #expect(TerminalInput.rexSessionID(raw) == session)
    }
    for raw in ["", host + "/", "host/" + session, "/" + session, host + "//" + session,
                "session:session:" + uuid, host + "/session:not-a-uuid", session + "/extra"] {
        #expect(TerminalInput.rexSessionID(raw) == nil)
    }
}

@Test @MainActor func quickModeAssistantAndDiagnosticsEndToEnd() async throws {
    let target = TestDestination(), audio = SampleRecognition(), processor = TestProcessor()
    target.selected = ""
    audio.spoken = "NEVER-LOG-TRANSCRIPT"
    var config = configuration()
    config.smartVoice?.preferences.quality = "quick"
    config.smartVoice?.preferences.original = true
    config.smartVoice?.preferences.assistant = true
    let controller = VoiceSessionController(makeRecognizer:{ _ in audio },destination:{ _ in target },processor:{ _,_ in processor })
    defer { controller.stop() }
    var entries = [VoiceHistory.Entry](), lines = [String]()
    controller.onResult = { entries.append($0) }
    controller.log = { lines.append($0) }
    for mode in [VoiceMode.dictate,.translate,.edit] {
        controller.handle(.start(mode),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { !controller.active || controller.hasResult }
    }
    #expect(target.writes == [audio.spoken,"final translate"])
    #expect(entries.count == 2 && entries.first?.raw == audio.spoken && entries.first?.delivery == "verified")
    #expect(await processor.requests.count == 2)
    #expect(await processor.requests.last?.assistant == true)
    #expect(!lines.joined().contains(audio.spoken))
    #expect(lines.contains { $0.contains("assistantCard") })
}

@Test @MainActor func automaticContextOnlyForVerifiedCursorDictation() async throws {
    let field = TestDestination()
    let processor = TestProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in field }, processor: { _, _ in processor })
    defer { controller.stop() }
    var config = configuration()
    config.smartVoice?.context = false // Local duplicate checks are independent.
    field.verifiedContext = true
    field.before = "1. 测试\n2. 审核\n"
    field.after = "下文"
    for index in 0..<7 {
        let mode: VoiceMode = index == 1 ? .translate : index == 2 ? .edit : .dictate
        field.selected = index == 2 || index == 3 ? "选区" : ""
        field.terminalPaste = index == 4
        field.verifiedContext = index != 5
        if index == 6 { field.before = "password: secret" }
        controller.handle(.start(mode), configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
        let request = try #require(await processor.requests.last)
        if index == 0 {
            #expect(request.context == ["before":field.before, "after":field.after])
            #expect(request.nextNumber == 3)
        } else {
            #expect(request.context == nil && request.nextNumber == nil)
        }
    }
}

@Test @MainActor func webAssistantVoiceFollowUpAndBrowserAreIsolatedFromDictation() async throws {
    let field = TestDestination(), audio = SampleRecognition(), processor = TestProcessor()
    field.selected = ""
    var config = configuration()
    config.cloudProviders?[.openAI]?.textModel = "test"
    config.smartVoice?.textProvider = .openAI
    let controller = VoiceSessionController(makeRecognizer:{ _ in audio },destination:{ _ in field },processor:{ _,_ in processor })
    controller.assistantService = AssistantFixture.service()
    var opened = [URL]()
    controller.openBrowser = { opened.append($0); return true }
    defer { controller.stop() }
    func speak(_ mode:VoiceMode,_ text:String) async throws {
        audio.spoken = text
        controller.handle(.start(mode),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { !controller.active || controller.preview }
    }
    try await speak(.dictate,"谷歌搜索 SwiftUI")
    #expect(opened.isEmpty && field.writes == ["final dictate"])
    try await speak(.edit,"谷歌搜索 SwiftUI")
    #expect(opened.count == 1 && opened.first?.host == "www.google.com")
    try await speak(.edit,"今天安曼天气怎么样")
    #expect(controller.hasAssistantAnswer && controller.assistantSources.count == 1)
    audio.spoken = "追问，适合散步吗"
    controller.handle(.start(.edit),configuration:config,remote:false)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish,configuration:config,remote:false)
    try await waitUntil { controller.preview }
    #expect(controller.hasAssistantAnswer)
    controller.cancel()
    #expect(!controller.hasAssistantAnswer)
    field.selected = "周五"
    try await speak(.edit,"改成今天")
    #expect(field.writes == ["final dictate","final edit"])
    config.smartVoice?.preferences.search = false
    try await speak(.edit,"打开 GitHub")
    #expect(controller.session?.state == .failed && opened.count == 1)
    #expect(field.writes.count == 2)
}

@Test @MainActor func weatherFollowUpsKeepLocationDateAndWebSearchAcrossTurns() async throws {
    let field = TestDestination(), audio = SampleRecognition(), processor = TestProcessor()
    field.selected = ""
    var config = configuration()
    config.cloudProviders?[.openAI]?.textModel = "test"
    let controller = VoiceSessionController(makeRecognizer:{ _ in audio },destination:{ _ in field },processor:{ _,_ in processor })
    controller.assistantService = AssistantFixture.service()
    defer { controller.stop() }
    for question in ["查询明天安曼的天气", "风速如何？", "湿度呢？"] {
        audio.spoken = question
        controller.handle(.start(.edit),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { controller.preview }
        try #require(controller.hasAssistantAnswer && controller.assistantSources.count == 1)
        #expect(field.writes.isEmpty)
    }
    controller.cancel()
    audio.spoken = "风速如何？"
    controller.handle(.start(.dictate),configuration:config,remote:false)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish,configuration:config,remote:false)
    try await waitUntil { !controller.active }
    #expect(field.writes == ["final dictate"])
}

@Test func blankTranscriptionIsDistinctFromMalformedResponse() throws {
    for text in ["", " \n\t "] {
        let data = try JSONEncoder().encode(["text":text])
        #expect(throws: VoiceTranscriptionError.emptyRecording) {
            try CloudModelGateway.decodeTranscript(data)
        }
    }
    #expect(throws: CloudModelError.self) {
        try CloudModelGateway.decodeTranscript(Data("{}".utf8))
    }
}

@Test @MainActor func silentRecordingUsesTransientToastAndReleasesSession() async throws {
    @MainActor final class Silence: SpeechRecognizer {
        let level = 0.0
        let canRetry = true
        var blank = false
        var cancelled = false
        func start() async throws {}
        func finish() async throws -> VoiceTranscript {
            if blank { return VoiceTranscript(text: " \n ") }
            throw VoiceTranscriptionError.emptyRecording
        }
        func cancel() { cancelled = true }
    }
    let hud = VoiceOverlayController(), audio = Silence(), field = TestDestination(), processor = TestProcessor()
    var config = configuration()
    config.interfaceLanguage = .chinese
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio },
        destination: { _ in field }, processor: { _,_ in processor })
    defer { controller.stop() }
    controller.onResult = { _ in Issue.record("Empty speech must not enter history") }
    for blank in [false, true] {
        audio.blank = blank
        audio.cancelled = false
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        let y = hud.panel.frame.minY
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        #expect(!controller.active && !controller.preview && audio.cancelled)
        #expect(hud.state == .noSpeech && hud.title == "未识别到内容")
        #expect(hud.result.isEmpty && hud.retry == nil && hud.panel.ignoresMouseEvents)
        #expect(hud.panel.frame.height == 32 && hud.panel.frame.minY == y)
    }
    #expect(field.writes.isEmpty)
    #expect(await processor.requests.isEmpty)
    try await Task.sleep(for: .milliseconds(1700))
    try await waitUntil { !hud.panel.isVisible }
}

@Test @MainActor func resultToolbarCopyShowsConfirmationAndPreservesFollowUp() async throws {
    let field = TestDestination(), hud = VoiceOverlayController(), audio = SampleRecognition()
    field.selected = ""
    var config = configuration()
    config.cloudProviders?[.openAI]?.textModel = "test"
    config.interfaceLanguage = .chinese
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field },
        processor: { _,_ in TestProcessor() })
    controller.assistantService = AssistantFixture.service()
    defer { controller.stop() }
    var copies: [String] = []
    controller.copyResult = { copies.append($0); return true }
    audio.spoken = "查询明天安曼的天气"
    controller.handle(.start(.edit),configuration: config,remote: false)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish,configuration: config,remote: false)
    try await waitUntil { controller.hasAssistantAnswer }
    let answer = try #require(hud.answer)
    hud.copyFromToolbar?()
    hud.copyFromToolbar?()
    #expect(hud.copied && copies == [answer.text])
    hud.followUp?()
    try await waitUntil { controller.session?.state == .recording }
    try await Task.sleep(for: .milliseconds(650))
    #expect(!hud.copied && controller.session?.state == .recording)
    audio.spoken = "风速如何？"
    controller.handle(.finish,configuration: config,remote: false)
    try await waitUntil { controller.hasAssistantAnswer }
    hud.copyFromToolbar?()
    try await Task.sleep(for: .milliseconds(600))
    try await waitUntil { !controller.active }
    #expect(copies.count == 2 && field.writes.isEmpty)
}

@MainActor private final class DelayedRecognition: SpeechRecognizer {
    let level = 0.0
    var starting = false
    var ready = false
    var finishes = 0
    var cancelled = false

    func start() async throws {
        starting = true
        while !ready { try await Task.sleep(for: .milliseconds(5)) }
    }

    func finish() async throws -> VoiceTranscript {
        finishes += 1
        return VoiceTranscript(text: "")
    }

    func cancel() { cancelled = true }
}

@Test @MainActor func shortcutDuringPreparationCanFinishOrCancel() async throws {
    for cancel in [false, true] {
        let config = configuration()
        let audio = DelayedRecognition()
        let hud = VoiceOverlayController()
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio },
            destination: { _ in TestDestination() })
        defer { controller.stop() }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { audio.starting }
        #expect(hud.state == .preparing)
        controller.handle(cancel ? .cancel : .finish, configuration: config, remote: false)
        audio.ready = true
        try await waitUntil { !controller.active }
        #expect(audio.finishes == (cancel ? 0 : 1))
        #expect(hud.state == (cancel ? .cancelled : .noSpeech))
        #expect(audio.cancelled)
    }
}

@Test @MainActor func heldFnCyclesTranslationBeforeAndDuringCapture() async throws {
    let hud = VoiceOverlayController()
    let processor = TestProcessor()
    let keyboard = GlobalVoiceShortcutMonitor()
    var config = configuration()
    config.smartVoice?.languages = ["English", "中文", "日本語"]
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in TestDestination() }, processor: { _,_ in processor })
    defer { controller.stop() }
    keyboard.send = { intent in
        controller.handle(intent, configuration: config, remote: false)
        keyboard.active = controller.active
        keyboard.translating = controller.translating
    }
    func fn(_ down: Bool) {
        _ = keyboard.consume(.flagsChanged, code: 63, flags: down ? .maskSecondaryFn : [])
    }
    func tapShift() {
        for down in [true, true, false, false] {
            _ = keyboard.consume(.flagsChanged, code: 56, flags: down ? [.maskSecondaryFn, .maskShift] : .maskSecondaryFn)
        }
    }
    fn(true)
    tapShift()
    let id = try #require(controller.session?.id)
    #expect(controller.session?.language == "English")
    tapShift()
    #expect(controller.session?.language == "中文")
    try await waitUntil { hud.state == .recording }
    #expect(hud.title == "中文")
    tapShift()
    #expect(hud.title == "日本語")
    tapShift()
    #expect(hud.title == "English")
    fn(false)
    #expect(hud.state == .recording && controller.session?.id == id)
    fn(true)
    tapShift()
    fn(false)
    #expect(hud.title == "中文" && controller.session?.id == id)
    fn(true)
    fn(false)
    try await waitUntil { !controller.active }
    let requests = await processor.requests
    #expect(requests.count == 1 && requests.first?.targetLanguage == "中文")
}
