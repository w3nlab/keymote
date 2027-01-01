import AppKit
import SwiftUI
import Foundation
import SriVibeCore
import Testing

@testable import SriVibe

@Test func assistantReadsTheLocalClockWithoutSourcesOrAModel() async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 5 * 3600))
    let now = Date(timeIntervalSince1970: 19 * 3600 + 5 * 60)
    for (question, expected) in [
        ("现在几点了？", "本地时间是 00:05。"),
        ("请问，现在是几点钟了？", "本地时间是 00:05。"),
        ("現在幾點了？", "本地时间是 00:05。"),
        ("帮我查一下现在几点。", "本地时间是 00:05。"),
        ("What time is it right now?", "The local time is 00:05."),
    ] {
        let plan = AssistantTurnPlan(question, now: now, calendar: calendar)
        #expect(plan.policy == .never, "\(question)")
        let request = TextProcessingRequest(mode: .edit, transcript: question, targetLanguage: nil,
            selectedText: nil, style: .general, subject: false, dictionary: [], assistant: true)
        let answer = try await WebAssistant().respond(request, intent: plan.intent, enabled: true,
            openAI: nil, processor: nil, autoSearch: true, engine: "google", plan: plan)
        #expect(answer.text == expected)
        #expect(answer.sources.isEmpty && answer.browser == nil && answer.date == nil)
    }
}

@Test func assistantReadsSystemTimeZoneOffline() async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Samarkand"))
    var settings = VoiceConfiguration()
    settings.assistantSource = .local
    for question in ["现在是什么时区？", "我现在在哪个时区", "當前是什麼時區？", "本机时区是什么？",
                     "我现在所在的时区是什么？", "不用联网，查一下我的时区。", "不要联网搜索我的时区",
                     "What time zone am I in?", "What's my current timezone?"] {
        let plan = AssistantTurnPlan(question, material: "unrelated selection", calendar: calendar)
        #expect(plan.policy == .never && !plan.intent.requiresSearch, "\(question)")
        let request = TextProcessingRequest(mode: .edit, transcript: question, targetLanguage: nil,
            selectedText: nil, style: .general, subject: false, dictionary: [], assistant: true)
        let answer = try await WebAssistant().respond(request, intent: plan.intent, enabled: false,
            openAI: nil, processor: LocalAssistantProcessor(settings: settings), autoSearch: false,
            engine: "google", plan: plan)
        #expect(answer.text.contains("Asia/Samarkand") && answer.text.contains("UTC+05:00"))
        #expect(answer.sources.isEmpty && answer.browser == nil && plan.context.material == nil)
    }
}

@Test func deviceTimeZoneIsDistinctFromLocationsAndDefinitions() throws {
    #expect(WebAssistant.reportedOffset("**UTC−03:30** [1]") == "UTC-03:30")
    for text in ["无法确认是否为 UTC+05:00", "UTC+01:00 或 UTC+02:00", "UTC+00:60", "UTC+20:00"] {
        #expect(WebAssistant.reportedOffset(text) == nil)
    }
    for q in ["什么是时区？", "时区是什么意思", "伦敦现在是什么时区？", "把现在是什么时区翻译成英文",
              "What is a timezone?", "What time zone is Tokyo in?", "帮我把系统时区改成北京"] {
        #expect(!AssistantIntent.parse(q).isClockQuery, "\(q)")
    }
    for q in ["联网核实我现在的时区", "上网查一下现在是什么时区？", "Verify my time zone online"] {
        #expect(AssistantIntent.parse(q) == .timeZone(verifyOnline: true), "\(q)")
    }
    let winter = Date(timeIntervalSince1970: 1736942400)
    let summer = Date(timeIntervalSince1970: 1752580800)
    for (id, date, offset) in [("America/New_York", winter, "UTC-05:00"),
                               ("America/New_York", summer, "UTC-04:00"),
                               ("Asia/Kathmandu", summer, "UTC+05:45"),
                               ("America/St_Johns", winter, "UTC-03:30")] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: id))
        let plan = AssistantTurnPlan("我现在的时区是什么？", now: date, calendar: calendar)
        #expect(plan.clockAnswer.text.contains(offset))
    }
}

@Test func localClockRequiresAStandaloneQuestion() {
    for question in ["几点了？", "现在是几点几分", "当前时间", "现在几点了呀", "What's the time?", "Tell me the current time."] {
        #expect(AssistantIntent.parse(question) == .localTime, "\(question)")
    }
    for question in ["北京现在几点了？", "明天的会议几点？", "翻译成英文：现在几点了？",
                     "现在几点了，天气怎么样？", "What time is it in Tokyo?", "What time is the meeting?"] {
        #expect(AssistantIntent.parse(question) != .localTime, "\(question)")
    }
    #expect(AssistantTurnPlan("现在天气怎么样？").policy == .required)
    #expect(AssistantTurnPlan("联网搜索现在几点了").intent == .web)
    guard case .browse = AssistantIntent.parse("用谷歌搜索现在几点了") else {
        Issue.record("Explicit browser search should still open the browser")
        return
    }
}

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
        let search = (json?["tools"] as? [[String: Any]])?.first
        let tool = search?["type"] as? String
        let location = search?["user_location"] as? [String: String]
        let fields = (try? JSONDecoder().decode([String:String].self, from: Data(input.utf8))) ?? [:]
        let prior = fields["previousAnswer"] ?? ""
        let question = fields["question"] ?? ""
        let weather = question == "风速如何？" || question == "湿度呢？"
        let zone = location?["timezone"]
        let validZone = zone.map {
            location == ["type": "approximate", "timezone": $0] && fields.count == 1 && question.contains($0)
                && question.contains("UTC") && !question.contains("PRIVATE")
        } ?? (search?["user_location"] == nil)
        let valid = validZone &&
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
            .replacingOccurrences(of: "晴天。", with: zone == nil ? "晴天。安曼2026-12-21，风速 10 km/h。" : "UTC+05:00")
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

@Test func timeZoneVerificationNeedsExplicitSearchAndKeepsTheDeviceValue() async throws {
    let service = AssistantFixture.service()
    let cloud = CloudProviderConfiguration(isEnabled: true, encryptedAPIKey: "mock", textModel: "test")
    let question = "联网核实一下"
    let request = TextProcessingRequest(mode: .edit, transcript: question, targetLanguage: nil,
        selectedText: "PRIVATE", style: .general, subject: false, dictionary: [], assistant: true)
    for (zone, offset, note) in [("Asia/Samarkand", "UTC+05:00", "一致"), ("Asia/Tokyo", "UTC+09:00", "不同")] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let time = AssistantTurnPlan("几点了？", calendar: calendar)
        let zonePlan = AssistantTurnPlan("那时区呢？", prior: time.committing(time.clockAnswer), calendar: calendar)
        #expect(zonePlan.intent == .timeZone(verifyOnline: false))
        let plan = AssistantTurnPlan(question, prior: zonePlan.committing(zonePlan.clockAnswer), calendar: calendar)
        #expect(plan.intent == .timeZone(verifyOnline: true))
        for enabled in [false, true] {
            let answer = try await service.respond(request, intent: plan.intent, enabled: enabled,
                openAI: cloud, processor: nil, autoSearch: true, engine: "google", plan: plan)
            #expect(answer.text.contains(zone) && answer.text.contains(offset))
            #expect(answer.text.contains(enabled ? note : "已关闭"))
            #expect(answer.sources.isEmpty == !enabled)
            let committed = plan.committing(answer)
            #expect(committed.last?.text == answer.text && !committed.restricted)
            let next = AssistantTurnPlan("帮我写一封信", prior: committed, calendar: calendar)
            #expect(try next.history(selected: nil) == nil)
            #expect(next.sources.isEmpty)
        }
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
    hud.show(.preview, "", text: hud.answer?.text ?? "")
    #expect(!hud.showsResultTitle && hud.panel.frame.height > 100 && hud.panel.frame.height < 350)
    #expect(hud.answer?.sources.count == 1)
    #expect(!hud.panel.ignoresMouseEvents && NSApplication.shared.keyWindow === previous)
    let long = String(repeating: "A long forecast with sources. ", count: 100)
    hud.answer = AssistantAnswer(text: long, sources: hud.answer?.sources ?? [], date: Date())
    hud.show(.preview, "", text: long)
    #expect(hud.panel.frame.size == CGSize(width: 490, height: 350))
    hud.answer = nil
    hud.show(.preview, "", text: "plain text")
    #expect(hud.panel.frame.height == 176)
}

@Test @MainActor func assistantListsAreCompactWithoutChangingClipboardOrCitations() throws {
    let input = "概述\n\n- **第一项**\n \n- 第二项\n\n  * 子项\n  补充说明\n\n• 第三项\n\n结尾"
    let answer = AssistantAnswer(text: input)
    let blocks = AssistantMarkdown.blocks(AssistantAnswerView.formatted(answer))
    #expect(blocks.map(\.depth) == [0, 1, 1, 2, 0, 0])
    #expect(blocks[1].marker == "•" && blocks[2].spacing == 2)
    #expect(String(blocks[1].text.characters) == "第一项")
    #expect(blocks[1].text.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
    #expect(String(blocks[3].text.characters) == "子项\n补充说明")
    #expect(answer.text == input)
    let ordered = AssistantMarkdown.blocks(AssistantAnswerView.formatted(.init(text: "1. One\r\n\r\n2. Two\n\n\n\nNext")))
    #expect(ordered.compactMap(\.marker) == ["1.", "2."])
    let code = "~~~swift\n- one\n\n- two\n~~~"
    let snippet = try #require(AssistantMarkdown.blocks(AssistantAnswerView.formatted(.init(text: code))).first)
    #expect(snippet.code && String(snippet.text.characters) == "- one\n\n- two\n")
    var cited = try AssistantAnswer.decode(answerData, required: true)
    cited.rendered = "- One\n\n- Two [**1**](keymote-source://citation/0)"
    let formatted = AssistantAnswerView.formatted(cited)
    #expect(AssistantMarkdown.blocks(formatted).map { String($0.text.characters) } == ["One", "Two 1"])
    #expect(formatted.runs.compactMap(\.link) == [cited.sources[0].url])
}

@Test func conversationKeepsRecentTurnsWithoutOverridingCommands() throws {
    let answer = try AssistantAnswer.decode(answerData, required: true)
    var context: AssistantContext?
    for question in ["查询明天安曼的天气", "适合散步吗", "风速如何", "湿度呢"] {
        context = AssistantTurnPlan(question, prior: context).committing(answer)
    }
    let history = try #require(try AssistantTurnPlan("那晚上呢",prior:context).history(selected:nil))
    #expect(history.contains("查询明天安曼的天气"))
    #expect(history.contains("适合散步吗"))
    #expect(history.contains("风速如何") && history.contains("湿度呢"))
    #expect(AssistantTurnPlan("那晚上呢",prior:context).intent == .web)
    #expect(AssistantTurnPlan("帮我写一封邮件",prior:context).intent == .answer)
    #expect(AssistantTurnPlan("谷歌搜索 sk-123456",prior:context).intent == .blocked)
}

@Test @MainActor func weatherMarkdownRendersLinkedHeadingsAndHourlyList() throws {
    let url = "https://www.google.com/maps/search/%E4%BD%A9%E7%89%B9%E6%8B%89%EF%BC%8C%E7%BA%A6%E6%97%A6?utm_source=openai"
    let hours = """
    * 11:00：44°F (6°C)，晴
    * 12:00：47°F (9°C)，晴
    * 13:00：48°F (9°C)，晴
    * 14:00：50°F (10°C)，晴
    * 15:00：49°F (9°C)，晴
    * 16:00：49°F (9°C)，晴
    * 17:00：47°F (9°C)，晴
    * 18:00：45°F (7°C)，晴
    * 19:00：45°F (7°C)，晴
    * 20:00：44°F (7°C)，晴
    * 21:00：44°F (6°C)，晴
    * 22:00：43°F (6°C)，晴
    * 23:00：43°F (6°C)，大部晴朗
    """
    let raw = """
    ## [佩特拉，约旦](\(url))


    今天（2026年12月20日），佩特拉（约旦）的天气预报如下：

    ## 佩特拉, 约旦 的天气：
    当前状况：晴，40°F (4°C)

    逐小时预报：
    \(hours)


    请注意，天气情况可能会有所变化，建议您在出行前查看最新的天气预报。
    """
    let answer = AssistantAnswer(text: raw)
    let blocks = AssistantMarkdown.blocks(AssistantAnswerView.formatted(answer))
    #expect(blocks.compactMap(\.heading) == [2, 2])
    #expect(String(blocks[0].text.characters) == "佩特拉，约旦")
    #expect(blocks[0].text.runs.first?.link?.absoluteString == url)
    #expect(blocks.filter { $0.marker == "•" }.count == 13)
    #expect(answer.text == raw)
    let view = NSHostingView(rootView: AssistantAnswerView(answer: answer, chinese: true).frame(width: 446))
    let render = ImageRenderer(content: AssistantAnswerView(answer: answer, chinese: true)
        .frame(width: 446).padding(12).foregroundStyle(.white).background(Color(white: 0.14)).environment(\.colorScheme, .dark))
    render.scale = 2
    #expect(render.cgImage != nil)
    #expect(AssistantMarkdown.hourlyRange(blocks)?.count == 14)
    var detailed = answer
    detailed.showHourly = true
    let full = NSHostingView(rootView: AssistantAnswerView(answer: detailed, chinese: true).frame(width: 446))
    #expect(full.fittingSize.height > 250 && full.fittingSize.height < 550)
    #expect(view.fittingSize.height < full.fittingSize.height - 150)
}

@Test @MainActor func assistantMarkdownTableQuoteAndUnsafeLinks() {
    let markdown = """
    > A quote

    |Time|Temp|
    |---|---|
    |11|6°C|

    ---

    [bad](file:///tmp/test) [bad](https://www.google.com/url?q=example) [bad](https://www.google.com.evil.org/maps/search/foo)
    """
    let formatted = AssistantAnswerView.formatted(.init(text: markdown))
    let blocks = AssistantMarkdown.blocks(formatted)
    #expect(blocks.first?.quote == true)
    #expect(blocks.contains { $0.divider })
    #expect(blocks.flatMap(\.rows).map(\.count) == [2, 2])
    #expect(formatted.runs.compactMap(\.link).isEmpty)
}

@Test @MainActor func shiftedWeatherCitationsCannotReplaceLocationOrLeaveDanglingNumbers() throws {
    let first = "https://www.qweather.com/weather30d/at-tayyibah-745B1.html?type=6&utm_source=openai"
    let second = "https://www.jordandiscover.com/zh/guides/jordan-in-december?utm_source=openai"
    let body = """
    ## [佩特拉，约旦](https://www.google.com/maps/search/Petra?utm_source=openai)

    今天（2026年12月20日），佩特拉的天气晴朗，白天气温约为14°C，夜间降至3°C。 ([qweather.com](\(first)))

    建议携带保暖衣物。 ([jordandiscover.com](\(second)))

    1) 正常列表
    2) 保留编号
    """
    let annotations: [[String: Any]] = [
        ["type":"url_citation", "url":first, "start_index":3, "end_index":69],
        ["type":"url_citation", "url":second, "start_index":170, "end_index":999]
    ]
    let part: [String:Any] = ["type":"output_text","text":body,"annotations":annotations]
    let output: [[String:Any]] = [
        ["type":"web_search_call","status":"completed"], ["type":"message","content":[part]]
    ]
    let data = try JSONSerialization.data(withJSONObject: ["status":"completed","output":output])
    let answer = try AssistantAnswer.decode(data, required: true)
    let displayed = AssistantAnswerView.formatted(answer)
    let blocks = AssistantMarkdown.blocks(displayed)
    #expect(answer.text == body)
    #expect(String(blocks.first!.text.characters) == "佩特拉，约旦")
    #expect(String(displayed.characters).contains("夜间降至3°C。 〔1〕"))
    #expect(String(displayed.characters).contains("建议携带保暖衣物。 〔2〕"))
    #expect(!String(displayed.characters).contains("1)"))
    #expect(blocks.compactMap(\.marker) == ["1.", "2."])
    #expect(displayed.runs.compactMap(\.link).suffix(2).map(\.absoluteString) == [first, second])
}

@Test @MainActor func assistantToolbarFitsCompactPanelWithAllActions() throws {
    let hud = VoiceOverlayController()
    hud.chinese = true
    hud.settings.keyboard = true
    hud.answer = AssistantAnswer(text: "示例", browser: URL(string: "https://www.google.com/search?q=test"))
    hud.result = "示例"
    hud.insertDraft = {}
    let toolbar = ResultToolbar(hud: hud)
    let size = NSHostingView(rootView: toolbar).fittingSize
    #expect(size.height == 36 && size.width <= 356)
    let render = ImageRenderer(content: toolbar.frame(width: 466).padding(8)
        .background(Color(white: 0.13)).environment(\.colorScheme, .dark))
    render.scale = 2
    #expect(render.cgImage != nil)
}
