import Foundation
import SriVibeCore
import Testing

@testable import SriVibe

private func weatherThread() -> AssistantContext {
    let answer = AssistantAnswer(
        text: "晴天 10°C",
        sources: [
            AssistantSource(title: "Forecast", url: URL(string: "https://example.org/today")!)
        ])
    return AssistantTurnPlan("查询明天安曼的天气").committing(answer)
}

@Test func clockFollowUpKeepsWeatherLocationWithoutReusingCitations() async throws {
    let thread = weatherThread()
    let question = "现在几点呢？"
    let plan = AssistantTurnPlan(question, prior: thread, material: "unrelated selection")
    #expect(plan.context.place == thread.place && plan.context.material == nil)
    #expect(plan.sources.isEmpty && !plan.useOriginal)
    let request = TextProcessingRequest(mode: .edit, transcript: question, targetLanguage: nil,
        selectedText: nil, style: .general, subject: false, dictionary: [], assistant: true)
    var settings = VoiceConfiguration()
    settings.assistantSource = .local
    let answer = try await WebAssistant().respond(request, intent: plan.intent, enabled: false, openAI: nil,
        processor: LocalAssistantProcessor(settings: settings), autoSearch: false, engine: "google", plan: plan)
    #expect(answer.sources.isEmpty && answer.text.hasPrefix("本地时间是"))
    let next = AssistantTurnPlan("那风速呢？", prior: plan.committing(answer))
    #expect(next.policy == .required && next.context.place == thread.place)
}

@Test func locationAndDateFollowUpsAcrossMidnight() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Amman"))
    let now = try #require(
        calendar.date(from: .init(year: 2026, month: 12, day: 20, hour: 23, minute: 59)))
    let first = AssistantTurnPlan("明天安曼的天气", prior: nil, now: now, calendar: calendar)
    let initial = first.committing(.init(text: "晴"))
    #expect(initial.place == "安曼")
    let later = now.addingTimeInterval(120)
    let second = AssistantTurnPlan("佩特拉呢？", prior: initial, now: later, calendar: calendar)
    #expect(second.policy == .required)
    #expect(second.context.place == "佩特拉")
    let third = AssistantTurnPlan(
        "风速如何？", prior: second.committing(.init(text: "多云")), now: later, calendar: calendar)
    #expect(third.context.date == "2026年12月21日")
    #expect(third.policy == .required)
    let fourth = AssistantTurnPlan(
        "后天呢？", prior: third.committing(.init(text: "风速 5 km/h")), now: later, calendar: calendar)
    #expect(fourth.context.place == "佩特拉")
    #expect(fourth.context.date == "2026年12月23日")
    let compare = AssistantTurnPlan("两个城市对比一下", prior: fourth.committing(.init(text: "风速 7 km/h")))
    let history = try #require(try compare.history(selected: nil))
    #expect(history.contains("安曼") && history.contains("佩特拉") && history.contains("7 km/h"))
    #expect(compare.policy == .never)
}

@Test func recentTurnsAndSummaryStayBounded() throws {
    var thread = weatherThread()
    for index in 1...14 {
        let plan = AssistantTurnPlan(index == 1 ? "接下来都用英文" : "第\(index)次追问", prior: thread)
        thread = plan.committing(.init(text: "答案 \(index)" + String(repeating: "长", count: 900)))
    }
    #expect(thread.recent.count == 6)
    #expect(!thread.summary.isEmpty && thread.summary.count <= 1000)
    let plan = AssistantTurnPlan("改成表格", prior: thread)
    let history = try #require(try plan.history(selected: nil))
    #expect(history.contains("查询明天安曼的天气") && history.contains("language: 英文"))
    #expect(history.contains("答案 14") && history.count <= 12000)
    let unrelated = AssistantTurnPlan("Swift 怎么定义结构体？", prior: thread)
    #expect(try unrelated.history(selected: nil) == nil)
    #expect(unrelated.context.place.isEmpty && unrelated.sources.isEmpty)
}

@Test func originalAndLatestDraftAreDistinct() throws {
    let draft = String(repeating: "正文", count: 1000) + "\n末尾不能丢"
    let first = AssistantTurnPlan("帮我回复邮件", prior: nil, material: "初始邮件").committing(
        .init(text: draft))
    let edit = AssistantTurnPlan("正式一点", prior: first)
    let input = try #require(try edit.history(selected: nil))
    #expect(input.contains("末尾不能丢") && !input.contains("初始邮件"))
    let second = edit.committing(.init(text: "更新后的草稿"))
    let explain = AssistantTurnPlan("为什么这样写？", prior: second).committing(.init(text: "解释用词"))
    let shorten = AssistantTurnPlan("缩短第二段", prior: explain)
    let next = try #require(try shorten.history(selected: nil))
    #expect(next.contains("Current draft:\n更新后的草稿"))
    let reference = AssistantTurnPlan("对照原文", prior: explain)
    #expect(try reference.history(selected: nil)?.contains("初始邮件") == true)
    let large = edit.committing(.init(text: String(repeating: "a", count: 12001)))
    #expect(throws: AssistantProblem.tooLong) {
        try AssistantTurnPlan("精简一下", prior: large).history(selected: nil)
    }
}

@Test func explicitSearchAndPrivateHistory() async throws {
    let thread = weatherThread()
    for request in [
        "整理成表格", "英文版", "简短一点", "不要联网，解释今天的天气", "Summarize the weather", "Translate to English",
    ] {
        #expect(AssistantTurnPlan(request, prior: thread).policy == .never)
    }
    for request in ["查最新数据并整理成表格", "风速如何", "What about Petra?", "后天呢"] {
        #expect(AssistantTurnPlan(request, prior: thread).policy == .required)
    }
    let plan = AssistantTurnPlan("谷歌搜索 Swift", prior: thread)
    #expect(plan.intent == AssistantIntent.parse("谷歌搜索 Swift"))
    let privateThread = AssistantTurnPlan("帮我回复", prior: nil, material: "password PRIVATE")
        .committing(.init(text: "回复"))
    let lookup = AssistantTurnPlan("联网查询", prior: privateThread)
    let request = TextProcessingRequest(
        mode: .edit, transcript: lookup.question, targetLanguage: nil, selectedText: nil,
        style: .assistant, subject: false, dictionary: [], assistant: true)
    await #expect(throws: AssistantProblem.privateQuery) {
        try await AssistantFixture.service().respond(
            request, intent: lookup.intent, enabled: true, openAI: nil, processor: nil,
            autoSearch: true, engine: "google", plan: lookup)
    }
}

private actor ConversationProcessor: VoiceTextProcessor {
    var inputs = [TextProcessingRequest]()
    func process(_ request: TextProcessingRequest) async throws -> String {
        inputs.append(request)
        return "Updated text"
    }
}

@Test func transformUsesTextProviderEvenWithAutomaticWebSearch() async throws {
    let processor = ConversationProcessor()
    var thread = weatherThread()
    for q in ["整理成表格", "英文版"] {
        let plan = AssistantTurnPlan(q, prior: thread)
        let request = TextProcessingRequest(
            mode: .edit, transcript: q, targetLanguage: nil, selectedText: nil,
            style: .assistant, subject: false, dictionary: [], assistant: true)
        let result = try await WebAssistant().respond(
            request, intent: plan.intent, enabled: true, openAI: nil,
            processor: processor, autoSearch: true, engine: "google", plan: plan)
        #expect(result.text == "Updated text" && result.sources.count == 1 && result.date == nil)
        thread = plan.committing(result)
    }
    #expect(await processor.inputs.count == 2)
}

@Test func correctedLocationAndNewTaskDoNotShareWeather() throws {
    let plan = AssistantTurnPlan("不是安曼，是佩特拉", prior: weatherThread())
    #expect(plan.context.place == "佩特拉" && plan.policy == .required)
    let updated = plan.committing(.init(text: "多云"))
    let follow = AssistantTurnPlan("那晚上呢", prior: updated)
    #expect(follow.context.place == "佩特拉" && follow.policy == .required)
    let topic = AssistantTurnPlan("帮我写一封请假邮件", prior: updated)
    #expect(try topic.history(selected: nil) == nil)
    #expect(topic.policy == .never && topic.sources.isEmpty)
    let isolated = AssistantTurnPlan("解释一下", material: "另一份文件")
    #expect(isolated.context.recent.isEmpty && updated.place == "佩特拉")
}

private final class ConversationTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let messages = json?["messages"] as? [[String: String]]
        let input = messages?.last?["content"] ?? ""
        let instructions = json?["system"] as? String ?? messages?.first?["content"] ?? ""
        let valid =
            input.contains("previousAnswer") && input.contains("晴天") && input.contains("整理成表格")
            && instructions.contains(AssistantTurnPlan.guidance) && json?["tools"] == nil
        let url = request.url!
        let response = HTTPURLResponse(
            url: url, statusCode: valid ? 200 : 400, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let host = url.host ?? ""
        let body =
            host == "api.anthropic.com"
            ? #"{"content":[{"text":"api.anthropic.com"}],"stop_reason":"end_turn"}"#
            : #"{"choices":[{"message":{"content":"\#(host)"},"finish_reason":"stop"}]}"#
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test(arguments: [CloudProvider.openAI, .openRouter, .anthropic])
func providerReceivesFollowUpAndNoSearchTool(_ provider: CloudProvider) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ConversationTransport.self]
    let gateway = CloudModelGateway(
        makeSession: { URLSession(configuration: config) }, decrypt: { _ in "synthetic" })
    let processor = CloudTextProcessor(
        provider: provider, configuration: .init(isEnabled: true, encryptedAPIKey: "mock", textModel: "test"),
        gateway: gateway)
    let plan = AssistantTurnPlan("整理成表格", prior: weatherThread())
    let request = TextProcessingRequest(
        mode: .edit, transcript: plan.question, targetLanguage: nil, selectedText: nil, style: .assistant,
        subject: false, dictionary: [], assistant: true)
    let answer = try await WebAssistant(gateway: gateway).respond(
        request, intent: plan.intent, enabled: true, openAI: nil,
        processor: processor, autoSearch: provider == .openAI, engine: "google", plan: plan)
    let expected =
        switch provider {
        case .openAI: "api.openai.com"
        case .openRouter: "openrouter.ai"
        case .anthropic: "api.anthropic.com"
        }
    #expect(answer.text == expected)
}
