import AppKit
import Testing
import SriVibeCore
@testable import SriVibe

@MainActor
final class TestDestination: VoiceDestination {
    var isForeground = true
    var returnAppName: String?
    var backgroundOutcome: InsertionOutcome?
    var backgroundAttempts = 0
    func insertInBackground(_ text: String) -> InsertionOutcome? {
        backgroundAttempts += 1
        if backgroundOutcome == .verified { writes.append(text) }
        return backgroundOutcome
    }
    var editable = true
    var terminalPaste = false
    var tui = false
    var checked = false
    func beginTerminalCheck() { checked = true }
    func canPasteTerminal(requiresTUI: Bool) async -> Bool { !requiresTUI || (checked && tui) }
    var secure = false
    let subject = false
    var selected = "existing text"
    var verifiedContext = false
    func sharedContext() -> [String: String]? {
        verifiedContext ? VoicePolicy.context(before, after) : nil
    }
    var before = "preceding"
    var after = "following"
    var scene = WritingContext.email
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
    var preview: (@MainActor (String) -> Void)?
    func startPreview(_ publish: @escaping @MainActor (String) -> Void) { preview = publish }
    func start() async throws { started = true }
    func finish() async throws -> VoiceTranscript { VoiceTranscript(text: spoken) }
    func cancel() {}
}

private actor TestProcessor: VoiceTextProcessor {
    private(set) var requests: [TextProcessingRequest] = []
    func process(_ request: TextProcessingRequest) async throws -> String {
        requests.append(request)
        if request.mode == .dictate && request.transcript == "please shorten" { return "Please shorten." }
        if request.mode == .code { return "```sql\nSELECT id\n  FROM users WHERE status = 'active';\n```\n" }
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
            #expect(document.writes.last == (mode == .dictate ? "Please shorten" : "final " + mode.rawValue))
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
    var allowsRetry = true
    var canRetry: Bool { allowsRetry && submissions == 1 }
    func start() async throws { starts += 1 }
    func finish() async throws -> VoiceTranscript {
        submissions += 1
        guard submissions > 1 else { throw CloudModelError.transport(.timedOut, "timeout") }
        return VoiceTranscript(text: "recovered")
    }
    func cancel() {}
}

@Test @MainActor func explicitRetryReusesRecordingAndWritesOnce() async throws {
    let capture = InterruptedRecognition()
    var usage = [UsageEvent]()
    var cues: [VoiceSound] = []
    let field = TestDestination()
    var config = configuration()
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(makeRecognizer: { _ in capture }, destination: { _ in field })
    controller.onSound = { cues.append($0) }
    controller.onUsage = { usage.append($0) }
    defer { controller.stop() }
    controller.handle(.start(.dictate), configuration: config, remote: true)
    controller.handle(.finish, configuration: config, remote: false)
    try await waitUntil { controller.session?.state == .failed }
    #expect(field.writes.isEmpty)
    controller.handle(.confirm, configuration: config, remote: true)
    try await waitUntil { !controller.active }
    #expect(capture.starts == 1)
    #expect(capture.submissions == 2)
    #expect(usage.count == 1 && usage.first?.retried == true)
    #expect(field.writes == ["recovered"])
    #expect(cues == [.recognitionFailed, .inserted])
}

@Test @MainActor func transcriptionFailureStaysInCapsuleAndRetriesOriginalAudio() async throws {
    for retryable in [true, false] {
        let capture = InterruptedRecognition(), hud = VoiceOverlayController(), field = TestDestination()
        capture.allowsRetry = retryable
        var config = configuration()
        config.interfaceLanguage = .chinese
        config.smartVoice?.ai = false
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in capture }, destination: { _ in field })
        defer { controller.stop() }
        hud.send = { [weak controller] in controller?.handle($0, configuration: config, remote: false) }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .failed }
        #expect(hud.title == "转录失败" && hud.indicator == .error && !hud.showsResultCard)
        #expect(hud.failureDetail == (retryable ? "网络请求超时，两分钟内可重试" : "网络请求超时"))
        #expect(!hud.panel.ignoresMouseEvents && hud.panel.frame.height == 66)
        #expect(hud.actionWidth == (retryable ? 64 : 32))
        #expect((hud.retry != nil) == retryable)
        if retryable {
            let retry = try #require(hud.retry)
            retry()
            retry()
            try await waitUntil { !controller.active }
            #expect(capture.starts == 1 && capture.submissions == 2 && field.writes == ["recovered"])
        } else {
            hud.send?(.cancel)
            #expect(!controller.active && field.writes.isEmpty)
        }
        #expect(hud.failureDetail == nil && hud.retry == nil)
    }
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
        #expect(saved.last?.text == (mode == .dictate ? "Please shorten." : "final " + mode.rawValue))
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
    #expect(VoiceFormattingResult.resolve("錄音測試", for: request) == "录音测试")
    #expect(VoiceFormattingResult.resolve(structured, for: request) == structured)
    for mode in [VoiceMode.edit, .translate] {
        request = TextProcessingRequest(mode: mode, transcript: outlineSpeech, targetLanguage: nil,
                                        selectedText: nil, style: .assistant, subject: false, dictionary: [])
        #expect(VoiceFormattingResult.resolve("錄音測試", for: request) == "錄音測試")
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
    field.after = "" // Full question at the end of the field.
    controller.handle(.start(.dictate),configuration:config,remote:false)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish,configuration:config,remote:false)
    try await waitUntil { !controller.active }
    #expect(field.writes == ["风速如何？"])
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
    var cues: [VoiceSound] = []
    controller.onSound = { cues.append($0) }
    for blank in [false, true] {
        cues.removeAll()
        audio.blank = blank
        audio.cancelled = false
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        let y = hud.panel.frame.minY
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        #expect(!controller.active && !controller.preview && audio.cancelled)
        #expect(hud.state == .noSpeech && hud.title == "未识别到内容")
        #expect(cues == [.noSpeech])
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
    try await waitUntil { !hud.copied }
    #expect(controller.hasAssistantAnswer && !hud.copied)
    controller.cancel()
    #expect(!controller.active)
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
        #expect(hud.state == (cancel ? .idle : .noSpeech))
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

@Test @MainActor func voiceSoundResourcesAndDeliveryCues() async throws {
    for cue in VoiceSound.allCases {
        #expect(NSSound(named: NSSound.Name(cue.rawValue)) != nil)
    }
    for enabled in [true, false] {
        for outcome in [InsertionOutcome.verified, .pasteSent, .unsafe] {
            var config = configuration()
            config.smartVoice?.preferences.sound = enabled
            let field = TestDestination()
            field.outcome = outcome
            field.selected = ""
            field.terminalPaste = outcome == .pasteSent
            let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
                destination: { _ in field }, processor: { _,_ in TestProcessor() })
            defer { controller.stop() }
            var cues: [VoiceSound] = []
            controller.onSound = { cues.append($0) }
            controller.handle(.start(.dictate), configuration: config, remote: false)
            controller.handle(.finish, configuration: config, remote: false)
            try await waitUntil { !controller.active || controller.preview }
            let expected: [VoiceSound] = outcome == .unsafe ? [] : [.inserted]
            #expect(cues == (enabled ? expected : []))
        }
    }
}

@Test func distinctRecordingSoundsPrioritizeDeviceInterruption() {
    #expect(VoiceSound.allCases.count == 7)
    #expect(VoiceSound.captureEnded(discard: false, interrupted: false, metering: false) == .stopped)
    #expect(VoiceSound.captureEnded(discard: true, interrupted: false, metering: false) == .cancelled)
    #expect(VoiceSound.captureEnded(discard: true, interrupted: false, metering: true) == .stopped)
    for discard in [true, false] {
        #expect(VoiceSound.captureEnded(discard: discard, interrupted: true, metering: false) == .interrupted)
    }
}

@Test func writtenDictationUsesTheDestinationRegisterOnlyForOrdinarySpeech() {
    let general = PromptBuilder.instructions(.dictate)
    #expect(general.contains("moderately formal written prose"))
    #expect(general.contains("Keep questions as questions"))
    #expect(general.contains("without inferring causes"))
    #expect(general.contains("explicit verbatim dictation"))
    #expect(PromptBuilder.instructions(.dictate, style: .email).contains("courteous email prose"))
    #expect(PromptBuilder.instructions(.dictate, style: .chat).contains("natural, compact chat"))
    for style in [WritingContext.coding, .development, .terminal] {
        #expect(PromptBuilder.instructions(.dictate, style: style).contains("precise technical prose"))
    }
    for rules in [PromptBuilder.instructions(.translate), PromptBuilder.instructions(.edit),
                  PromptBuilder.instructions(.dictate, replacingSelection: true)] {
        #expect(!rules.contains("restructure sentences"))
    }
}

@Test @MainActor func spokenCrossAppQuestionPreservesIntentAndRawDictation() async throws {
    let voice = SampleRecognition()
    voice.spoken = "现在有个问题，比如说我在 A 应用的输入框中激活了转录，然后呢，在转录完成之前，我切换到了 B 应用，B 应用这时就不知道要插入到哪里，然后就会弹出提示，说不知道要插入哪里，这个怎么处理？"
    let expected = "在 A 应用的输入框中启动语音转录后，若在转录完成前切换至 B 应用，系统将无法确定文本的插入位置，并弹出提示。如何解决这一问题？"
    let field = TestDestination()
    field.after = "" // Dictate the full question at the end of the field.
    field.scene = .coding
    field.selected = ""
    actor Fixture: VoiceTextProcessor {
        let result: String
        var requests = [TextProcessingRequest]()
        init(_ result: String) { self.result = result }
        func process(_ request: TextProcessingRequest) async throws -> String {
            requests.append(request)
            return result
        }
    }
    let model = Fixture(expected)
    let controller = VoiceSessionController(makeRecognizer: { _ in voice }, destination: { _ in field },
        processor: { _,_ in model })
    defer { controller.stop() }
    for enabled in [true, false] {
        var config = configuration()
        config.smartVoice?.ai = enabled
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
    }
    let requests = await model.requests
    #expect(requests.count == 1)
    let request = try #require(requests.first)
    #expect(request.transcript == voice.spoken && request.style == .coding && !request.assistant)
    #expect(field.writes == [expected, voice.spoken])
}

@Test @MainActor func switchingAppsKeepsResultAvailableWithoutWritingToEitherApp() async throws {
    for (enabled, saved) in [(true, true), (true, false), (false, false)] {
        let field = TestDestination(), hud = VoiceOverlayController(), audio = SampleRecognition()
        field.selected = ""
        field.terminalPaste = true
        audio.spoken = "第一行\n第二行"
        var config = configuration()
        config.interfaceLanguage = .chinese
        config.smartVoice?.saveHistory = enabled
        config.smartVoice?.ai = false
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
        defer { controller.stop() }
        var entries = [VoiceHistory.Entry]()
        var copied = ""
        controller.onResult = { entries.append($0) }
        controller.resultSaved = { id in saved && entries.first?.id == id }
        controller.copyResult = { copied = $0; return true }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        field.isForeground = false
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { hud.state == .preview }
        #expect(field.writes.isEmpty && copied.isEmpty)
        #expect(hud.result == audio.spoken && hud.title.contains("已切换应用"))
        #expect(hud.title.contains("按回车复制"))
        #expect(hud.title.contains("语音输入 → 历史记录") == saved)
        #expect(hud.title.contains("未保存") == !saved)
        #expect(entries.count == (enabled ? 1 : 0))
        controller.handle(.confirm, configuration: config, remote: false)
        #expect(!controller.active && copied == audio.spoken)
    }
}

@Test @MainActor func backgroundWritingDoesNotRetryUnconfirmedOrChangedFields() async throws {
    for outcome in [InsertionOutcome.verified, .unsafe, .attempted] {
        let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
        field.selected = ""
        field.returnAppName = "Editor A"
        field.backgroundOutcome = outcome
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
        defer { controller.stop() }
        var config = configuration()
        config.smartVoice?.ai = false
        var copies = 0
        controller.copyResult = { _ in copies += 1; return true }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        field.isForeground = false
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
        #expect(field.backgroundAttempts == 1 && copies == 0 && !field.isForeground)
        field.isForeground = true
        if outcome == .verified {
            #expect(field.writes == [audio.spoken] && !controller.active)
            #expect(hud.title.contains("Editor A"))
        } else {
            #expect(field.writes.isEmpty && hud.result == audio.spoken)
        }
    }
}

@Test @MainActor func deferredDeliveryChecksOriginalSessionBeforeInserting() async throws {
    for terminal in [true, false] {
        for changed in [true, false] {
            let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
            field.selected = ""
            field.returnAppName = terminal ? "Rex" : "Editor A"
            field.terminalPaste = terminal
            field.tui = !changed
            field.outcome = terminal ? .pasteSent : (changed ? .unsafe : .verified)
            audio.spoken = "single line"
            let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
            defer { controller.stop() }
            var config = configuration()
            config.smartVoice?.ai = false
            var entries = [VoiceHistory.Entry]()
            controller.onResult = { entries.append($0) }
            controller.resultSaved = { entries.first?.id == $0 }
            controller.updateDelivery = { id, status in
                #expect(entries.first?.id == id)
                entries[0].delivery = status
            }
            controller.handle(.start(.dictate), configuration: config, remote: false)
            try await waitUntil { hud.state == .recording }
            field.isForeground = false
            controller.handle(.finish, configuration: config, remote: false)
            try await waitUntil { hud.state == .waitingForApp }
            #expect(hud.title.contains(field.returnAppName!))
            #expect(field.writes.isEmpty && field.backgroundAttempts == (terminal ? 0 : 1))
            #expect(entries.first?.delivery == "pending")
            if terminal && !changed {
                let waitingTitle = hud.title
                try await Task.sleep(for: .milliseconds(2600))
                #expect(hud.state == .waitingForApp && hud.title == waitingTitle)
                #expect(hud.panel.isVisible && hud.panel.ignoresMouseEvents)
                #expect(field.writes.isEmpty)
            }
            field.isForeground = true
            try await waitUntil { !controller.active || controller.preview }
            #expect(entries.count == 1)
            #expect(entries.last?.delivery != "pending")
            if changed {
                #expect(field.writes.isEmpty && hud.result == audio.spoken)
            } else {
                #expect(field.writes == [audio.spoken] && !controller.active)
            }
        }
    }
}

@Test @MainActor func pendingInsertionCanExpireOrBeReviewedAndCancelled() async throws {
    for event in ["quit", "timeout", "review", "cancel"] {
        let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
        field.returnAppName = "Rex"
        field.terminalPaste = true
        field.tui = true
        var config = configuration()
        config.smartVoice?.ai = false
        config.smartVoice?.saveHistory = false
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
        defer { controller.stop() }
        controller.onResult = { _ in Issue.record("Disabled history must remain empty") }
        if event == "timeout" { controller.returnTimeout = .milliseconds(110) }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        field.isForeground = false
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { hud.state == .waitingForApp }
        switch event {
        case "quit": field.returnAppName = nil
        case "review": controller.handle(.finish, configuration: config, remote: false)
        case "cancel": controller.cancel()
        default: break
        }
        if event == "cancel" { #expect(!controller.active) }
        else {
            try await waitUntil { controller.preview }
            #expect(hud.result == audio.spoken)
        }
        field.isForeground = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(field.writes.isEmpty)
    }
}

@Test @MainActor func assistantRollbackCopyRetryAndFreshSession() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    let processor = TestProcessor()
    let config = configuration()
    field.selected = "最初的邮件"
    let controller = VoiceSessionController(hud:hud,makeRecognizer:{ _ in audio },destination:{ _ in field },processor:{ _,_ in processor })
    defer { controller.stop() }
    controller.copyResult = { _ in true }
    func start() async throws {
        controller.handle(.start(.edit), configuration:config, remote:false)
        try await waitUntil { controller.session?.state == .recording }
    }
    func finish(_ q: String) async throws {
        audio.spoken = q
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { controller.preview || controller.session?.state == .noSpeech }
    }
    try await start()
    try await finish("帮我回复邮件")
    let id = try #require(controller.session?.id)
    controller.handle(.confirm,configuration:config,remote:true)
    #expect(controller.hasAssistantAnswer)
    try await start()
    controller.handle(.cancel,configuration:config,remote:true)
    #expect(controller.hasAssistantAnswer && controller.session?.id == id)
    try await start()
    try await finish("  ")
    #expect(controller.session?.state == .noSpeech)
    try await Task.sleep(for:.milliseconds(1550))
    try await waitUntil { controller.hasAssistantAnswer }
    field.selected = "另一应用的内容"
    try await start()
    try await finish("对照原文，正式一点")
    let request = try #require(await processor.requests.last)
    #expect(request.previousAnswer?.contains("最初的邮件") == true)
    #expect(request.selectedText == nil && request.previousAnswer?.contains("另一应用") == false)
    #expect(await processor.requests.count == 2)
    controller.cancel()
    field.selected = ""
    try await start()
    try await finish("帮我写文章")
    #expect(controller.session?.id != id)
    #expect(await processor.requests.last?.previousAnswer == nil)
    #expect(field.writes.isEmpty)
}

private actor LateAssistantProcessor: VoiceTextProcessor {
    var pending: CheckedContinuation<String,Never>?
    func process(_ request: TextProcessingRequest) async throws -> String {
        if request.transcript == "迟到的回答" { return await withCheckedContinuation { pending = $0 } }
        return request.transcript
    }
    func release() { pending?.resume(returning:"过期回答"); pending = nil }
}

@Test @MainActor func lateTurnCannotReplaceRestoredAnswer() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    field.selected = ""
    let processor = LateAssistantProcessor()
    let config = configuration()
    let controller = VoiceSessionController(hud:hud,makeRecognizer:{ _ in audio },destination:{ _ in field },processor:{ _,_ in processor })
    defer { controller.stop() }
    func ask(_ text: String) async throws {
        audio.spoken = text
        controller.handle(.start(.edit), configuration:config, remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration:config, remote:false)
    }
    try await ask("帮我写一封信")
    try await waitUntil { controller.hasAssistantAnswer }
    try await ask("迟到的回答")
    for _ in 0..<100 {
        if await processor.pending != nil { break }
        try await Task.sleep(for:.milliseconds(5))
    }
    #expect(await processor.pending != nil)
    controller.cancel()
    #expect(hud.answer?.text == "帮我写一封信")
    #expect(!hud.showsResultTitle && hud.title.isEmpty)
    try await ask("正式一点")
    try await waitUntil { controller.hasAssistantAnswer }
    await processor.release()
    try await Task.sleep(for:.milliseconds(50))
    #expect(hud.answer?.text == "正式一点")
    #expect(!hud.showsResultTitle && hud.title.isEmpty)
    try await ask("继续")
    controller.endSession()
    #expect(!controller.active && hud.answer == nil)
}

private struct NoSourceProcessor: VoiceTextProcessor {
    func process(_ request: TextProcessingRequest) async throws -> String {
        throw AssistantProblem.noSources
    }
}

@Test @MainActor func assistantNoSourcesClosesWithoutInsertingText() async throws {
    let audio = SampleRecognition(), field = TestDestination(), hud = VoiceOverlayController()
    var config = configuration()
    config.interfaceLanguage = .chinese
    field.selected = ""
    audio.spoken = "帮我写一封信"
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field },
        processor: { _, _ in NoSourceProcessor() })
    defer { controller.stop() }
    controller.onIntent = { [weak controller] in controller?.handle($0, configuration: config, remote: false) }
    controller.handle(.start(.edit), configuration: config, remote: false)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish, configuration: config, remote: false)
    try await waitUntil { controller.session?.state == .failed }
    #expect(hud.title == "未找到可核实的来源")
    #expect(hud.showsAssistantError && hud.retry == nil && hud.actionWidth == 32)
    hud.send?(.cancel)
    #expect(!controller.active && field.writes.isEmpty)
}

private actor RetryingAssistant: VoiceTextProcessor {
    private(set) var requests = [TextProcessingRequest]()
    func process(_ request: TextProcessingRequest) async throws -> String {
        requests.append(request)
        if requests.count == 2 { throw CloudModelError.http(503) }
        return "成功第\(requests.count)次"
    }
}

@Test @MainActor func retryOnlyCommitsSuccessfulAssistantTurns() async throws {
    let audio = SampleRecognition(), field = TestDestination(), processor = RetryingAssistant()
    let hud = VoiceOverlayController()
    let config = configuration()
    field.selected = ""
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field },
        processor: { _,_ in processor })
    defer { controller.stop() }
    func ask(_ question: String) async throws {
        audio.spoken = question
        controller.handle(.start(.edit), configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { controller.preview }
    }
    try await ask("帮我写一封信")
    #expect(hud.showsResultCard && hud.panel.frame.size == CGSize(width: 490, height: 100))
    try await ask("正式一点")
    #expect(controller.session?.state == .failed)
    #expect(hud.showsAssistantError && hud.actionWidth == 64)
    controller.retry()
    controller.retry()
    try await waitUntil { controller.hasAssistantAnswer }
    try await ask("简短一点")
    let requests = await processor.requests
    try #require(requests.count == 4)
    #expect(requests[1].previousAnswer == requests[2].previousAnswer)
    let history = try #require(requests.last?.previousAnswer)
    #expect(history.components(separatedBy: "正式一点").count == 2)
    #expect(history.contains("成功第3次") && !history.contains("503"))
}

@Test @MainActor func dictationAndAssistantShareSpeechButUseIndependentTextModels() async throws {
    let field = TestDestination(), audio = SampleRecognition(), processor = TestProcessor()
    let hud = VoiceOverlayController()
    field.selected = ""
    field.before = ""
    field.after = ""
    var config = configuration()
    config.cloudProviders?[.openAI]?.textModel = "default-text"
    config.cloudTranscriptionModel = "shared-speech"
    config.smartVoice?.textProvider = .openAI
    config.smartVoice?.polishingCloudModel = "dictation-text"
    config.smartVoice?.assistantCloudModel = "assistant-text"
    config.smartVoice?.preferences.search = false
    var speech = [String](), models = [String](), providers = [CloudProvider]()
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { settings in
        speech.append(settings.speechCloudConfiguration.transcriptionModel)
        return audio
    }, destination: { _ in field }, processor: { provider, settings in
        providers.append(provider)
        models.append(settings.textModel)
        return processor
    })
    defer { controller.stop() }
    func speak(_ mode: VoiceMode, _ question: String) async throws {
        audio.spoken = question
        controller.handle(.start(mode), configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
    }
    try await speak(.dictate, "please shorten")
    config.smartVoice?.preferences.enhanced[.openAI] = "enhanced-editing"
    try await speak(.edit, "帮我写一封信")
    try await speak(.edit, "正式一点")
    #expect(speech == Array(repeating: "shared-speech", count: 3))
    #expect(models == ["dictation-text", "assistant-text", "assistant-text"])
    #expect(await processor.requests.map(\.assistant) == [false, true, true])
    #expect(field.writes == ["Please shorten."] && hud.answer?.text == "final edit")

    // A different assistant provider must work without a configured polishing model.
    controller.cancel()
    config.smartVoice?.ai = false
    config.smartVoice?.polishingCloudModel = nil
    config.cloudProviders?[.openAI]?.textModel = ""
    config.smartVoice?.selectAssistantProvider(.anthropic)
    config.smartVoice?.assistantCloudModel = "separate-provider"
    try await speak(.edit, "帮我写个邀请函")
    #expect(providers == [.openAI, .openAI, .openAI, .anthropic])
    #expect(models.last == "separate-provider" && hud.answer?.text == "final edit")
    #expect(speech.last == "shared-speech" && field.writes.count == 1)
}

@Test @MainActor func timeQuestionOnlyAnswersInAssistantMode() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    field.selected = ""
    field.before = ""
    field.after = ""
    audio.spoken = "现在几点了？"
    var config = configuration()
    config.smartVoice?.preferences.search = false
    config.smartVoice?.ai = false
    config.cloudProviders?[.anthropic] = nil
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    func speak(_ mode: VoiceMode) async throws {
        controller.handle(.start(mode), configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active || controller.preview }
    }

    try await speak(.dictate)
    #expect(field.writes == [audio.spoken])
    try await speak(.edit)
    let answer = try #require(hud.answer)
    #expect(answer.text.wholeMatch(of: /本地时间是 \d{2}:\d{2}。/) != nil)
    #expect(hud.showsResultCard && !hud.isWebResult && !hud.isSearching)
    #expect(field.writes == [audio.spoken])
    audio.spoken = "那时区呢？"
    try await speak(.edit)
    #expect(hud.answer?.text.contains(TimeZone.current.identifier) == true)
    #expect(!hud.isWebResult && !hud.isSearching && field.writes == ["现在几点了？"])
}

@Test @MainActor func localAssistantActionsDoNotRequireSearchOrTextModel() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    field.selected = ""
    var config = configuration()
    config.smartVoice?.preferences.search = false
    config.smartVoice?.ai = false
    config.cloudProviders?[.anthropic] = nil
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    var executed = [AssistantCommand]()
    controller.executeCommand = { command, _, _, _ in
        executed.append(command)
        return ActionFeedback("OK")
    }
    func speak(_ mode: VoiceMode) async throws {
        audio.spoken = "打开 Telegram"
        controller.handle(.start(mode),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { !controller.active || controller.preview }
    }
    try await speak(.dictate)
    #expect(executed.isEmpty && field.writes == ["打开 Telegram"])
    try await speak(.edit)
    #expect(executed == [.application("telegram")] && !controller.active)
    field.selected = "文本"
    try await speak(.edit)
    #expect(hud.commandChoice && executed.count == 1)
    controller.cancel()
    #expect(executed.count == 1 && field.writes.count == 1)
    #expect(AssistantIntent.parse("打开 GitHub").localCommand("打开 GitHub") == nil)
}

@Test @MainActor func assistantPageSummaryReadsOnceAndDoesNotSearchOrWrite() async throws {
    let field = TestDestination(), audio = SampleRecognition(), processor = TestProcessor()
    let hud = VoiceOverlayController()
    let config = configuration()
    field.selected = ""
    var reads = 0
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio },
        destination: { _ in field }, processor: { _,_ in processor })
    defer { controller.stop() }
    controller.readPage = { _ in
        reads += 1
        return PageSnapshot(text:"UniquePageBody. 打开 Telegram",partial:true)
    }
    controller.executeCommand = { _,_,_,_ in
        Issue.record("Page text must never execute")
        return ActionFeedback("unexpected")
    }
    func ask(_ q: String) async throws {
        audio.spoken = q
        controller.handle(.start(.edit),configuration:config,remote:true)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:true)
        try await waitUntil { controller.preview }
    }
    try await ask("Summarize the current page")
    #expect(controller.hasAssistantAnswer && hud.result.contains("final edit"))
    let first = try #require(await processor.requests.first)
    #expect(first.assistant && first.selectedText?.contains("UniquePageBody") == true && first.context == nil)
    field.isForeground = false
    try await ask("作者的论据是什么？")
    #expect(await processor.requests.last?.previousAnswer?.contains("UniquePageBody") == true)
    #expect(reads == 1 && field.writes.isEmpty)
    controller.cancel()
    try await ask("总结当前页面")
    #expect(controller.session?.state == .failed)
    #expect(await processor.requests.count == 2)
}

@Test func assistantPageBodyBoundsAndDeduplication() {
    var body = PageReader.Body()
    body.append("  段落 ")
    body.append("段落")
    body.append(String(repeating:"a", count:10_000))
    #expect(body.lines.count == 2 && body.partial)
    #expect(body.lines.joined(separator:"\n").count == PageReader.limit)
}

@Test @MainActor func assistantResolvesSpokenBrowserNames() throws {
    for phrase in ["打开Chrome浏览器", "请打开 Chrome 浏览器。", "打开 Google Chrome 浏览器", "打开谷歌浏览器", "Open Chrome browser"] {
        let command = AssistantIntent.parse(phrase).localCommand(phrase)
        guard case .application(let name) = command else {
            Issue.record("Unexpected route for \(phrase)")
            continue
        }
        #expect(AssistantActions.applicationKey(name) == "googlechrome")
    }
    #expect(AssistantActions.applicationKey("Edge 浏览器") == "microsoftedge")
    #expect(AssistantActions.applicationKey("Safari浏览器") == "safari")
    #expect(AssistantActions.applicationKey("Telegram浏览器") == "telegram浏览器")
    let path = "/Applications/Google Chrome.app"
    if FileManager.default.fileExists(atPath: path) {
        let matches = AssistantActions.applications(named: "chrome浏览器")
        #expect(matches.map(\.path) == [path])
    }
}

@Test @MainActor func assistantAppLookupAndMissingTargetsFailClosed() async throws {
    let telegram = URL(fileURLWithPath: "/Applications/Telegram.app", isDirectory: true)
    if FileManager.default.fileExists(atPath: telegram.path) {
        #expect(AssistantActions.applications(named:"telegram").contains { $0.path == telegram.path })
    }
    #expect(AssistantActions.applications(named:"/tmp/Telegram.app").isEmpty)
    for command in [AssistantCommand.tab(next:true), .mute(true), .volume(40), .invalidVolume, .summarizePage] {
        let feedback = await AssistantActions.run(command,target:nil,device:nil,chinese:true)
        #expect(!feedback.succeeded)
    }
}

@Test @MainActor func assistantLocalCommandChoiceExecutesOnceOrEdits() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    let config = configuration(), processor = TestProcessor()
    let controller = VoiceSessionController(hud:hud, makeRecognizer:{ _ in audio },
        destination:{ _ in field },processor:{ _,_ in processor })
    defer { controller.stop() }
    var calls = 0
    controller.executeCommand = { _,_,_,_ in calls += 1; return ActionFeedback("OK") }
    for execute in [true,false] {
        audio.spoken = "打开 Telegram"
        controller.handle(.start(.edit),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { hud.commandChoice }
        let choose = try #require(hud.chooseAction)
        choose(execute)
        choose(execute)
        try await waitUntil { !controller.active }
        #expect(calls == 1)
    }
    #expect(field.writes == ["final edit"])
    #expect(await processor.requests.count == 1)
}

@Test @MainActor func spokenApplicationNamesResolveInstalledBundles() throws {
    let editors = ["Visual Studio Code", "Xcode", "Visual Studio Code - Insiders"].map {
        URL(fileURLWithPath: "/Applications/" + $0 + ".app")
    }
    for phrase in ["打开 VS Code", "打开VSCode。", "打开 V S Code", "打开 VS Code 编辑器", "Open VS Code app"] {
        guard case .application(let name) = AssistantIntent.parse(phrase).localCommand(phrase) else {
            Issue.record("Unexpected route for \(phrase)")
            continue
        }
        #expect(AssistantActions.applications(named: name, in: editors) == [editors[0]])
        if FileManager.default.fileExists(atPath: editors[0].path) {
            let matches = AssistantActions.applications(named: name)
            #expect(matches.map(\.path) == [editors[0].path])
        }
    }
    for (phrase, app) in [("打开Cindy", "Cindy"), ("打开辛迪", "Cindy"), ("打开 Tail Scale", "Tailscale"), ("打开Shadowrocket", "Shadowrocket"),
                          ("请打开 Tail-Scale 应用。", "Tailscale"), ("打开小火箭", "Shadowrocket"),
                          ("打开 Shadow Rocket App", "Shadowrocket"), ("打开 Tailscale.app", "Tailscale")] {
        guard case .application(let name) = AssistantIntent.parse(phrase).localCommand(phrase) else {
            Issue.record("Unexpected route for \(phrase)")
            continue
        }
        let path = "/Applications/\(app).app"
        if FileManager.default.fileExists(atPath: path) {
            let matches = AssistantActions.applications(named: name)
            #expect(matches.map(\.path) == [path], "Failed: \(phrase)")
            if let url = matches.first { #expect(Bundle(url: url)?.bundleIdentifier != nil) }
        }
    }
}

@Test @MainActor func spokenAppSuggestionNeedsUniqueMatchAndExplicitConfirmation() async throws {
    let urls = ["Cindy","Tailscale","Shadowrocket"].map { URL(fileURLWithPath:"/Applications/" + $0 + ".app") }
    #expect(AssistantActions.applications(named:"Sindy", in: urls).isEmpty)
    #expect(AssistantActions.closestName(to:"Sindy", in:urls) == "Cindy")
    #expect(AssistantActions.closestName(to:"Tail Scail", in:urls) == "Tailscale")
    #expect(AssistantActions.closestName(to:"Shadow Rockit", in:urls) == "Shadowrocket")
    #expect(AssistantActions.closestName(to:"Sindy", in:urls + [URL(fileURLWithPath:"/Applications/Mindy.app")]) == nil)
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    field.selected = ""
    let config = configuration()
    let controller = VoiceSessionController(hud:hud,makeRecognizer:{ _ in audio },destination:{ _ in field })
    defer { controller.stop() }
    var opened = [String]()
    controller.executeCommand = { command, _, _, _ in
        guard case .application(let name) = command else { Issue.record("Wrong route"); return ActionFeedback("error",succeeded:false) }
        if let match = AssistantActions.applications(named:name, in:urls).first {
            opened.append(match.lastPathComponent)
            return ActionFeedback("OK")
        }
        return ActionFeedback(name,succeeded:false,suggestion:AssistantActions.closestName(to:name,in:urls))
    }
    func say(_ text:String) async throws {
        audio.spoken = text
        controller.handle(.start(.edit),configuration:config,remote:false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish,configuration:config,remote:false)
        try await waitUntil { !controller.active || controller.preview }
    }
    try await say("打开 Sindy")
    let stale = try #require(hud.suggestedApp)
    #expect(hud.showsResultCard && !hud.showsAssistantError)
    #expect(stale.name == "Cindy" && opened.isEmpty)
    controller.cancel()
    stale.open()
    try await say("打开 Sindy")
    let fresh = try #require(hud.suggestedApp)
    #expect(opened.isEmpty)
    fresh.open()
    fresh.open()
    try await waitUntil { !controller.active }
    try await say("打开 Tail Scale")
    try await say("打开Shadowrocket")
    try await say("打开Cindy")
    #expect(opened == ["Cindy.app","Tailscale.app","Shadowrocket.app","Cindy.app"])
    #expect(field.writes.isEmpty)
}

@Test @MainActor func vendorAndCapabilityResolveInstalledApplications() throws {
    for phrase in ["打开微软的编辑器", "请打开微软开发的代码编辑器。", "Open Microsoft editor"] {
        guard case .application(let name) = AssistantIntent.parse(phrase).localCommand(phrase) else {
            Issue.record("Unexpected route for \(phrase)")
            continue
        }
        let description = try #require(AppDescription(name))
        #expect(description.matchesVendor("com.microsoft.AnyNewName"))
        #expect(!description.matchesVendor("com.example.microsoft.Editor"))
        #expect(description.matchesRole(["CFBundleDocumentTypes": [
            ["CFBundleTypeRole": "Editor", "CFBundleTypeExtensions": ["swift"]]]]))
        #expect(!description.matchesRole(["CFBundleDocumentTypes": [
            ["CFBundleTypeRole": "Viewer", "CFBundleTypeExtensions": ["swift"]]]]))
        let urls = ["Visual Studio Code", "Microsoft Edge", "Windows App", "Cursor"].map {
            URL(fileURLWithPath: "/Applications/" + $0 + ".app")
        }
        if FileManager.default.fileExists(atPath: urls[0].path) {
            #expect(AssistantActions.applications(named: name, in: urls) == [urls[0]])
        }
    }
    let browser = try #require(AppDescription("微软的浏览器"))
    #expect(browser.matchesRole(["CFBundleURLTypes": [["CFBundleURLSchemes": ["https", "http"]]]]))
    #expect(!browser.matchesRole(["CFBundleURLTypes": [["CFBundleURLSchemes": ["myapp"]]]]))
    #expect(AppDescription("编辑器") == nil)
    #expect(AppDescription("微软的编辑器并打开文件") == nil)
}

@Test @MainActor func teamVoiceUsesOnlyExplicitAssistantRequests() async throws {
    let field = TestDestination(), audio = SampleRecognition()
    field.selected = ""
    var config = configuration()
    config.smartVoice?.preferences.assistant = true
    config.smartVoice?.preferences.search = false
    config.smartVoice?.ai = false
    config.cloudProviders?[.anthropic] = nil
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    var remote = [String]()
    var local = [AssistantCommand]()
    controller.teamEnabled = { true }
    controller.teamRoute = { text in remote.append(text); return "OK" }
    controller.executeCommand = { command, _, _, _ in local.append(command); return ActionFeedback("OK") }
    func speak(_ mode: VoiceMode, _ text: String) async throws {
        audio.spoken = text
        controller.handle(.start(mode), configuration: config, remote: true)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: true)
        try await waitUntil { !controller.active || controller.preview }
    }
    let request = "让开发团队检查版本页"
    try await speak(.dictate, request)
    #expect(remote.isEmpty && field.writes == [request])
    try await speak(.edit, "打开 Telegram")
    #expect(local == [.application("telegram")] && remote.isEmpty)
    try await speak(.edit, request)
    #expect(remote == [request] && field.writes == [request])
}

// Loopback tests start at the same remote press/release boundary as the live
// controller. Only the destination, microphone and recognition are replaced.
@MainActor func submitTeamFromTestRemote(_ hub: TeamHub, switchTo projectID: String? = nil) async throws {
    let field = TestDestination(), audio = SampleRecognition()
    field.selected = ""
    audio.spoken = "让开发团队检查版本页面"
    var config = configuration()
    config.smartVoice?.preferences.assistant = true
    config.smartVoice?.preferences.search = false
    config.smartVoice?.ai = false
    config.cloudProviders?[.anthropic] = nil
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    controller.teamEnabled = { hub.enabled }
    controller.teamContextID = { hub.voiceContext }
    controller.teamRoute = { [weak controller] in
        await hub.route($0, source: "voice", forceReview: controller?.capturedTeamID != hub.voiceContext)
    }
    controller.handle(.start(.edit), configuration: config, remote: true)
    try await waitUntil { controller.session?.state == .recording }
    if let projectID {
        #expect(controller.capturedTeamID == hub.voiceContext)
        hub.selectProject(projectID)
        #expect(controller.capturedTeamID != hub.voiceContext)
    }
    controller.handle(.finish, configuration: config, remote: true)
    if let projectID {
        try await waitUntil { hub.routeReview != nil }
        #expect(hub.project?.id == projectID && hub.composing && field.writes.isEmpty)
        #expect(hub.routeReview?.projectID == nil && hub.routeReview?.teamID == nil)
        return
    }
    for _ in 0..<100 where hub.selection == nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(hub.selection != nil && field.writes.isEmpty)
}

@MainActor func verifyLocalActionWhileTeamOffline(_ hub: TeamHub) async throws {
    let field = TestDestination(), audio = SampleRecognition()
    field.selected = ""
    audio.spoken = "打开 Telegram"
    var config = configuration()
    config.smartVoice?.preferences.assistant = true
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    var local = [AssistantCommand]()
    controller.teamEnabled = { hub.enabled }
    controller.teamRoute = { _ in Issue.record("Unexpected network request"); return nil }
    controller.executeCommand = { command, _, _, _ in local.append(command); return ActionFeedback("OK") }
    controller.handle(.start(.edit), configuration: config, remote: true)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish, configuration: config, remote: true)
    try await waitUntil { !controller.active || controller.preview }
    #expect(local == [.application("telegram")])
}

@Test @MainActor func cancellingTranscriptionHidesImmediatelyAndRespectsSoundPreference() async throws {
    for enabled in [true, false] {
        var config = configuration()
        config.smartVoice?.preferences.sound = enabled
        let hud = VoiceOverlayController()
        let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in SampleRecognition() },
            destination: { _ in TestDestination() })
        defer { controller.stop() }
        var cues: [VoiceSound] = []
        controller.onSound = { cues.append($0) }
        controller.handle(.start(.dictate), configuration: config, remote: false)
        try await waitUntil { hud.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        #expect(hud.state == .recognizing)
        controller.cancel()
        #expect(!hud.panel.isVisible && hud.pose == nil && hud.state == .idle)
        #expect(cues == (enabled ? [.cancelled] : []))
    }
}

@Test @MainActor func localPolishFailurePreservesTranscriptWithoutCloud() async throws {
    var config = configuration()
    config.cloudProviders?[.anthropic] = nil
    config.smartVoice?.polishingSource = .local
    let hud = VoiceOverlayController()
    let field = TestDestination()
    field.selected = ""
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in field }, processor: { _,_ in
            Issue.record("Local polishing must not create a cloud processor")
            return TestProcessor()
        })
    defer { controller.stop() }
    controller.handle(.start(.dictate), configuration: config, remote: true)
    try await waitUntil { controller.session?.state == .recording }
    controller.handle(.finish, configuration: config, remote: true)
    try await waitUntil { hud.insertRaw != nil }
    #expect(field.writes.isEmpty)
    #expect(hud.retry != nil)
    hud.insertRaw?()
    try await waitUntil { field.writes == ["please shorten"] }
}

@Test @MainActor func localPolishingDoesNotTakeOverTranslationOrEditing() async throws {
    var config = configuration()
    config.smartVoice?.polishingSource = .local
    config.smartVoice?.localPolishingModel = .qwen8
    let field = TestDestination()
    let processor = TestProcessor()
    let controller = VoiceSessionController(makeRecognizer: { _ in SampleRecognition() },
        destination: { _ in field }, processor: { provider, _ in
            #expect(provider == .anthropic)
            return processor
        })
    defer { controller.stop() }
    for mode in [VoiceMode.translate, .edit] {
        controller.handle(.start(mode), configuration: config, remote: true)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: true)
        try await waitUntil { !controller.active }
        #expect(await processor.requests.last?.mode == mode)
    }
}

@Test @MainActor func livePreviewOnlyWritesFinalTranscript() async throws {
    let field = TestDestination(), audio = SampleRecognition(), hud = VoiceOverlayController()
    field.selected = ""
    audio.spoken = "完整录音 Metal"
    var config = configuration()
    config.smartVoice?.ai = false
    let controller = VoiceSessionController(hud: hud, makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    controller.handle(.start(.dictate), configuration: config, remote: false)
    try await waitUntil { controller.session?.state == .recording }
    let preview = try #require(audio.preview)
    preview("临时预览")
    let panel = try #require(hud.previewPanel)
    #expect(panel.ignoresMouseEvents && panel.frame.minY > hud.panel.frame.maxY)
    #expect(panel.frame.height > 0 && panel.frame.width > 0)
    let height = panel.frame.height
    let shortWidth = panel.frame.width
    #expect(shortWidth < 100)
    preview(String(repeating: "这是一段连续录音，", count: 12) + "\n现在测试一下 Metal 加速的实时预览效果。")
    #expect(panel.frame.height == height && height <= 32)
    try await waitUntil { panel.frame.width == 444 }
    #expect(abs(panel.frame.midX - hud.panel.frame.midX) <= 0.5)
    preview("缩短")
    try await waitUntil { panel.frame.width < 80 }
    #expect(panel.frame.height == height)
    #expect(abs(panel.frame.midX - hud.panel.frame.midX) <= 0.5)
    #expect(field.writes.isEmpty && hud.result.isEmpty)
    controller.handle(.finish, configuration: config, remote: false)
    preview("过期结果")
    #expect(hud.previewPanel == nil)
    try await waitUntil { !controller.active }
    #expect(field.writes == [audio.spoken])
}

@Test func dictationRejectsAnswersAndCompletedTasks() {
    func polish(_ spoken: String, _ generated: String) -> String {
        let request = TextProcessingRequest(mode: .dictate, transcript: spoken, targetLanguage: nil,
                                            selectedText: nil, style: .general, subject: false, dictionary: [])
        return VoiceFormattingResult.resolve(generated, for: request)
    }
    let answer = "开放权重是指模型的参数权重对公众或研究者开放，允许他们访问、使用和进一步研究这些参数。"
    #expect(polish("开放群众是什么意思？", answer) == "开放群众是什么意思？")
    #expect(polish("开放群众是什么意思", answer) == "开放群众是什么意思？")
    #expect(polish("如何安装 Docker", "先下载安装包。") == "如何安装 Docker")
    #expect(polish("帮我写一封邮件", "尊敬的客户，您好！") == "帮我写一封邮件")
    #expect(polish("解释一下缓存", "缓存是一种临时存储。") == "解释一下缓存")
    #expect(polish("怎么配置？", "怎么配置？你可以打开设置。") == "怎么配置？")
    #expect(polish("What does ASR mean?", "ASR stands for automatic speech recognition.") == "What does ASR mean?")
    #expect(polish("嗯就是帮我写一封邮件", "帮我写一封邮件。") == "帮我写一封邮件。")
    #expect(polish("这个要怎么做？", "如何操作？") == "如何操作？")
    var assistant = TextProcessingRequest(mode: .edit, transcript: "开放群众是什么意思？", targetLanguage: nil,
                                          selectedText: nil, style: .assistant, subject: false, dictionary: [])
    assistant.assistant = true
    #expect(VoiceFormattingResult.resolve(answer, for: assistant) == answer)
    #expect(polish("明天交付", "明天交付。") == "明天交付。")
}

@Test func dictationCleansHesitationsEvenOnFallback() {
    let spoken = "像这种开放权重，呃，千问四的 ASR 这种，呃，开放权重一般等官方发布多久之后会出来。"
    let request = TextProcessingRequest(mode: .dictate, transcript: spoken, targetLanguage: nil,
                                        selectedText: nil, style: .general, subject: false, dictionary: [])
    let polished = "千问 4 ASR 正式发布后，一般要等多久才会开放权重？"
    #expect(VoiceFormattingResult.resolve(polished, for: request) == polished)
    for result in [spoken, "官方一般会在四个月后发布。"] {
        #expect(VoiceFormattingResult.resolve(result, for: request) == "千问四的 ASR 开放权重一般等官方发布多久之后会出来？")
    }
    for literal in ["逐字保留，呃，测试。", "他说“嗯，好的”。", "我需要这种效果。", "余额，金额，额度。"] {
        #expect(VoiceFormattingResult.preserveIntent(literal, transcript: literal) == literal)
    }
}

@Test func previewTypesCorrectionsWithoutReplayingUnchangedText() {
    var typing = PreviewTyping()
    #expect(typing.update("千问") == "千")
    #expect(typing.advance() == "千问")
    #expect(typing.advance() == nil)
    #expect(typing.update("开放群众测试", reduceMotion: true) == "开放群众测试")
    #expect(typing.update("开放权重测试") == "开放群测试")
    #expect(typing.advance() == "开放测试")
    #expect(typing.advance() == "开放权测试")
    #expect(typing.advance() == "开放权重测试")
    #expect(typing.update("开放权重测试中英") == "开放权重测试中")
    #expect(typing.update("开放权重测试中👩‍💻") == "开放权重测试中👩‍💻")
    #expect(typing.advance() == nil)
    let long = String(repeating: "实时转写", count: 40)
    var last = typing.update(long)
    for _ in 1..<10 { last = typing.advance() ?? last }
    #expect(last == long)
    #expect(typing.advance() == nil)
}

@Test func periodDependsOnCursorPosition() {
    func fragment(_ text: String, _ before: String, _ after: String) -> String {
        VoiceInsertion.inlineDictation(text, before: before, after: after)
    }
    #expect(fragment("权重。", "开放", "模型") == "权重")
    #expect(fragment("权重。", "开放", "。") == "权重")
    #expect(fragment("模型。", "开放权重", "") == "模型。")
    #expect(fragment("模型。", "开放权重", "\n下一行") == "模型。")
    #expect(fragment("下一句。", "上一句。", "后文") == "下一句。")
    #expect(fragment("3.5.", "version ", " beta") == "3.5")
    #expect(fragment("第一句。第二句。", "前文", "后文") == "第一句。第二句。")
    #expect(fragment("真的吗？", "他说", "然后") == "真的吗")
    #expect(fragment("三点？！", "下午", "开会") == "三点")
    #expect(fragment("三点 。", "下午", "？") == "三点")
    #expect(fragment("三点。？", "下午", "开会") == "三点")
    #expect(fragment("what?!", "test ", " now") == "what")
    #expect(fragment("几点？", "今天", "") == "几点？")
    #expect(fragment("几点？", "今天", "\n下一段") == "几点？")
    #expect(fragment("问号？", "", "") == "问号？")
    #expect(fragment("...", "Wait", " here") == "...")
    #expect(fragment("。", "测试", "后文") == "。")
}

@Test @MainActor func rawDictationRepairsWordWithoutExtraPeriod() async throws {
    let field = TestDestination(), audio = SampleRecognition()
    field.selected = ""
    field.before = "今天下午"
    field.after = "开会。"
    audio.spoken = "三点。"
    var config = configuration()
    config.smartVoice?.ai = false
    config.smartVoice?.context = false
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field })
    defer { controller.stop() }
    controller.handle(.start(.dictate), configuration: config, remote: false)
    controller.handle(.finish, configuration: config, remote: false)
    try await waitUntil { !controller.active }
    #expect(field.writes == ["三点"])
}

@Test @MainActor func inlineRepairStripsQuestionMarksWithAndWithoutPolish() async throws {
    let field = TestDestination(), audio = SampleRecognition(), processor = EchoFormattingProcessor()
    field.selected = ""
    field.before = "今天下午"
    field.after = "开会？"
    audio.spoken = "几点？"
    let controller = VoiceSessionController(makeRecognizer: { _ in audio }, destination: { _ in field },
                                            processor: { _, _ in processor })
    defer { controller.stop() }
    for enabled in [false, true] {
        var config = configuration()
        config.smartVoice?.ai = enabled
        controller.handle(.start(.dictate), configuration: config, remote: false)
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
    }
    #expect(field.writes == ["几点", "几点"])
}

@Test @MainActor func codeInputGeneratesOrReplacesWithoutAssistantRouting() async throws {
    let document = TestDestination()
    let processor = TestProcessor()
    let audio = SampleRecognition()
    audio.spoken = "查询活跃用户的 ID"
    let controller = VoiceSessionController(makeRecognizer: { _ in audio },
        destination: { _ in document }, processor: { _, _ in processor })
    defer { controller.stop() }
    var config = configuration()
    config.smartVoice?.ai = false
    for selected in ["", "SELECT * FROM users;"] {
        document.selected = selected
        controller.handle(.start(.code), configuration: config, remote: false)
        try await waitUntil { controller.session?.state == .recording }
        controller.handle(.finish, configuration: config, remote: false)
        try await waitUntil { !controller.active }
        let request = try #require(await processor.requests.last)
        #expect(request.mode == .code && !request.assistant && request.context == nil)
        #expect(request.selectedText == (selected.isEmpty ? nil : selected))
        #expect(document.writes.last == "SELECT id\n  FROM users WHERE status = 'active';")
    }
    #expect(document.writes.count == 2)
}
