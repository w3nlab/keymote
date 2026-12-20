import AppKit
import Foundation
import SriVibeCore
import Testing

@testable import SriVibe

@Test func spokenSearchCommandsAndNetworkGuards() throws {
    for (speech, host, query) in [
        ("谷歌搜索 SwiftUI 开发教程。", "www.google.com", "SwiftUI 开发教程"),
        ("帮我用 Google 搜一下 C++ & Swift", "www.google.com", "C++ & Swift"),
        ("请在 YouTube 搜索 Blender 教程", "www.youtube.com", "Blender 教程"),
        ("用必应查一下天气", "www.bing.com", "天气"),
        ("浏览器搜索 Swift", "www.bing.com", "Swift"),
        ("search Google for Swift", "www.google.com", "Swift"),
    ] {
        guard case .browse(let url) = AssistantIntent.parse(speech, engine: "bing") else {
            Issue.record("Unexpected route for \(speech)")
            continue
        }
        #expect(url.scheme == "https" && url.host == host)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == query)
        if speech.contains("C++") { #expect(url.absoluteString.contains("C%2B%2B")) }
    }
    #expect(AssistantIntent.parse("打开 GitHub。") == .browse(URL(string: "https://github.com")!))
    #expect(AssistantIntent.parse("帮我在 GitHub 找蓝牙遥控器项目") == .repositories("蓝牙遥控器项目"))
    #expect(AssistantIntent.parse("帮我写一封明天的会议通知") == .answer)
    #expect(AssistantIntent.parse("谷歌搜索 sk-123456") == .blocked)
    #expect(AssistantIntent.parse("请解释“打开 GitHub”是什么意思") == .answer)
    #expect(AssistantIntent.parse("打开 file:///tmp/a") == .answer)
    for question in ["今天安曼天气怎么样？", "100 美元等于多少人民币？", "查询最新的 Swift 版本", "what is the latest version?"] {
        #expect(AssistantIntent.parse(question) == .web)
    }
    #expect(VoicePolicy.explicitEdit("把日期改成今天"))
}

private let answerData = Data(
    #"""
    {"status":"completed","output":[{"type":"web_search_call","status":"completed"},
    {"type":"message","content":[{"type":"output_text","text":"晴天。[示例](https://example.org/sky)\n[恶意](file:///tmp/run)",
    "annotations":[{"type":"url_citation","title":"Forecast","url":"https://example.org/sky","start_index":3,"end_index":32}]}]}]}
    """#.utf8)

@Test @MainActor func verifiedCitationsAreClickableAndUntrustedLinksAreNot() throws {
    let answer = try AssistantAnswer.decode(answerData, required: true)
    #expect(answer.sources.count == 1 && answer.date != nil)
    let links = AssistantAnswerView.formatted(answer).runs.compactMap(\.link)
    #expect(links == [URL(string: "https://example.org/sky")!])
    #expect(AssistantSource.valid("file:///secret") == nil)
    #expect(AssistantSource.valid("https://user@host.com") == nil)
    #expect(AssistantSource.valid("http://127.0.0.1") == nil)
    let none = Data(
        #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"uncited"}]}]}"#
            .utf8)
    #expect(throws: AssistantProblem.noSources) { try AssistantAnswer.decode(none, required: true) }
    #expect(try AssistantAnswer.decode(none, required: false).date == nil)
    let failed = Data(#"{"status":"completed","output":[{"type":"web_search_call","status":"failed"}]}"#.utf8)
    #expect(throws: AssistantProblem.noSources) { try AssistantAnswer.decode(failed, required: false) }
    let github = Data(
        #"{"items":[{"full_name":"test/project","html_url":"https://github.com/test/project","description":"Test project","stargazers_count":9},{"full_name":"fake/repo","html_url":"https://other.org/fake/repo","stargazers_count":1}]}"#
            .utf8)
    let repos = try AssistantAnswer.github(github, query: "project")
    #expect(repos.sources.count == 1 && repos.text.contains("★ 9"))
}

final class AssistantFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes, maxLength: bytes.count)
                if n <= 0 { break }
                data.append(contentsOf: bytes.prefix(n))
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let input = json?["input"] as? String ?? ""
        let tool = (json?["tools"] as? [[String: String]])?.first?["type"]
        let fields = (try? JSONDecoder().decode([String:String].self, from: Data(input.utf8))) ?? [:]
        let prior = fields["previousAnswer"] ?? ""
        let question = fields["question"] ?? ""
        let weather = question == "风速如何？" || question == "湿度呢？"
        let valid =
            (!weather || (prior.contains("查询明天安曼的天气") && prior.contains("晴天")
                && !prior.contains("://") && (question != "湿度呢？" || prior.contains("风速如何？")))) &&
            request.url?.absoluteString == "https://api.openai.com/v1/responses"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic"
            && tool == "web_search" && json?["store"] as? Bool == false && input.contains("question")
            && !input.contains("PRIVATE") && !input.contains("dictionary") && !input.contains("context")
            && (input.contains("追问")
                ? input.contains("previousAnswer") && input.contains("晴天")
                : json?["tool_choice"] as? String == "required")
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!, statusCode: valid ? 200 : 400, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        let response = String(decoding: answerData, as: UTF8.self)
            .replacingOccurrences(of: "晴天。", with: "晴天。安曼2026-12-21，风速 10 km/h。")
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func service() -> WebAssistant {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AssistantFixture.self]
        return WebAssistant(
            gateway: CloudModelGateway(
                makeSession: { URLSession(configuration: config) }, decrypt: { _ in "synthetic" }))
    }
}

@Test func webToolSendsOnlyQuestionAndRelevantSelection() async throws {
    var request = TextProcessingRequest(
        mode: .edit, transcript: "查询天气", targetLanguage: nil, selectedText: nil, style: .chat, subject: false,
        dictionary: [], assistant: true)
    request.context = ["before": "PRIVATE"]
    let cloud = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "mock", textModel: "test")
    let service = AssistantFixture.service()
    let answer = try await service.respond(
        request, intent: .web, enabled: true, openAI: cloud, processor: nil, autoSearch: true, engine: "google")
    #expect(answer.sources.count == 1)
    await #expect(throws: AssistantProblem.disabled) {
        try await service.respond(
            request, intent: .web, enabled: false, openAI: cloud, processor: nil, autoSearch: true, engine: "google")
    }
    let sensitive = TextProcessingRequest(
        mode: .edit, transcript: "查询天气", targetLanguage: nil, selectedText: "password: PRIVATE", style: .chat,
        subject: false, dictionary: [], assistant: true)
    await #expect(throws: AssistantProblem.privateQuery) {
        try await service.respond(
            sensitive, intent: .web, enabled: true, openAI: cloud, processor: nil, autoSearch: true, engine: "google")
    }
}

@Test @MainActor func assistantFollowUpUsesOnlyActiveAnswerShortcut() {
    let monitor = GlobalVoiceShortcutMonitor()
    monitor.active = true
    monitor.preview = true
    var sent = [VoiceIntent]()
    monitor.send = { sent.append($0) }
    for available in [false, true] {
        monitor.canFollowUp = available
        _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
        _ = monitor.consume(.keyDown, code: 49, flags: .maskSecondaryFn)
        _ = monitor.consume(.keyUp, code: 49, flags: .maskSecondaryFn)
        _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    }
    #expect(sent == [.start(.edit)])
    _ = monitor.consume(.flagsChanged, code: 63, flags: .maskSecondaryFn)
    _ = monitor.consume(.flagsChanged, code: 63, flags: [])
    #expect(sent == [.start(.edit), .start(.edit)])
}

@Test @MainActor func answerCardDoesNotStealFocusOrKeepStaleLinks() throws {
    let hud = VoiceOverlayController()
    let previous = NSApplication.shared.keyWindow
    guard NSScreen.main != nil else { return }
    defer { hud.hide() }
    hud.answer = try AssistantAnswer.decode(answerData, required: true)
    hud.show(.preview, "联网回答", text: hud.answer?.text ?? "")
    #expect(hud.panel.frame.height == 376)
    #expect(!hud.panel.ignoresMouseEvents && NSApplication.shared.keyWindow === previous)
    hud.answer = nil
    hud.show(.preview, "", text: "plain text")
    #expect(hud.panel.frame.height == 176)
}

@Test @MainActor func assistantListsAreCompactWithoutChangingClipboardOrCitations() throws {
    let input = "概述\n\n- **第一项**\n \n- 第二项\n\n  * 子项\n  补充说明\n\n• 第三项\n\n结尾"
    let answer = AssistantAnswer(text: input)
    let displayed = String(AssistantAnswerView.formatted(answer).characters)
    #expect(displayed == "概述\n\n- 第一项\n- 第二项\n  * 子项\n  补充说明\n• 第三项\n\n结尾")
    #expect(answer.text == input)
    #expect(AssistantAnswerView.compact("1. One\r\n\r\n2. Two\n\n\n\nNext") == "1. One\n2. Two\n\nNext")
    let code = "~~~swift\n- one\n\n- two\n~~~"
    #expect(AssistantAnswerView.compact(code) == code)
    var cited = try AssistantAnswer.decode(answerData, required: true)
    cited.rendered = "- One\n\n- Two [**1**](keymote-source://citation/0)"
    let formatted = AssistantAnswerView.formatted(cited)
    #expect(String(formatted.characters) == "- One\n- Two 1")
    #expect(formatted.runs.compactMap(\.link) == [cited.sources[0].url])
}

@Test func conversationKeepsFirstAndTwoRecentTurnsWithoutOverridingCommands() throws {
    let answer = try AssistantAnswer.decode(answerData, required: true)
    var context: AssistantContext?
    for question in ["查询明天安曼的天气", "适合散步吗", "风速如何", "湿度呢"] {
        context = AssistantContext(question: question, answer: answer, prior: context)
    }
    let history = try #require(context)
    #expect(history.text.contains("查询明天安曼的天气"))
    #expect(!history.text.contains("适合散步吗"))
    #expect(history.text.contains("风速如何") && history.text.contains("湿度呢"))
    #expect(history.resolve(.answer, question: "那晚上呢") == .web)
    #expect(history.resolve(.answer, question: "帮我写一封邮件") == .answer)
    #expect(history.resolve(.blocked, question: "谷歌搜索 sk-123456") == .blocked)
}
