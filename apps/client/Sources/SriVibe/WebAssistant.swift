import Foundation
import KeymoteASR
import SriVibeCore

enum AssistantProblem: LocalizedError {
    case tooLong, disabled, privateQuery, noSources, missingProvider, missingQuery, openFailed
    var errorDescription: String? { message(chinese: AppLanguage.system.resolved() == .chinese) }
    func message(chinese: Bool) -> String {
        switch self {
        case .tooLong: chinese ? "内容过长，请缩小修改范围" : "Content too long. Please narrow the edit."
        case .disabled: chinese ? "联网查询已关闭" : "Web search is off"
        case .privateQuery: chinese ? "内容可能敏感或过长，未检索" : "Sensitive or oversized query"
        case .noSources: chinese ? "未找到可核实的来源" : "No verified sources"
        case .missingProvider: chinese ? "联网回答需要配置 OpenAI 文本模型" : "Configure OpenAI for web answers"
        case .missingQuery: chinese ? "请说明要搜索的内容" : "Missing search query"
        case .openFailed: chinese ? "无法打开浏览器" : "Could not open browser"
        }
    }
}

enum AssistantIntent: Equatable, Sendable {
    case browse(URL)
    case repositories(String)
    case timeZone(verifyOnline: Bool)
    case web, answer, localTime, invalid, blocked

    var isClockQuery: Bool {
        switch self {
        case .localTime, .timeZone: true
        default: false
        }
    }
    var requiresSearch: Bool { self != .answer && self != .localTime && self != .timeZone(verifyOnline: false) }

    func clockFollowUp(_ text: String) -> Self? {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "。？！.?!"))).lowercased()
        if q.wholeMatch(of: /(?:那?时区呢|什么时区|哪个时区|时区|(?:and )?(?:what )?time ?zone)/) != nil {
            return .timeZone(verifyOnline: false)
        }
        if case .timeZone = self,
           q.wholeMatch(of: /(?:(?:请|帮我)?(?:联网|上网|网上)(?:核实|查|核对|确认|验证)(?:一下|下)?|(?:verify|check)(?: it| that)? online)/) != nil {
            return .timeZone(verifyOnline: true)
        }
        return nil
    }

    // Only a complete clock question can bypass search. A city, event, or quoted
    // question needs the normal assistant route even when it contains "现在".
    private static func clockIntent(_ command: String) -> Self? {
        let question = command.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "？?.")))
            .lowercased()
        if question.contains("time") {
            if let match = question.wholeMatch(of: #/
                (?:(?:can|could)\s+you\s+)? (?:tell\s+me\s+)?
                (?:(search\s+(?:the\s+)?web\s+for|check\s+online|verify\s+online|look\s+up)\s+|(?:check|verify)\s+)?
                (?: (?:what|which)\s+time\s*zone\s+(?:am\s+i|are\s+we|is\s+my\s+mac)\s+in
                  | (?:what(?:['’]s|\s+is)\s+)? (?:my|our|the|my\s+mac['’]s)\s+ (?:current\s+|local\s+|system\s+)?time\s*zone
                  | (?:current|local|system)\s+time\s*zone )
                (?:\s+(?:right\s+)?now)? (\s+online)?
                /#) {
                return .timeZone(verifyOnline: match.1 != nil || match.2 != nil)
            }
            return question.wholeMatch(of: #/
                (?:(?:can|could)\s+you\s+)? (?:tell\s+me\s+)?
                (?: what\s+time\s+(?:is\s+it|it\s+is)
                  | (?:what(?:['’]s|\s+is)\s+)?the\s+(?:(?:current|local)\s+)?time
                  | (?:current|local)\s+time )
                (?:\s+(?:right\s+)?now)?
                /#) != nil ? .localTime : nil
        }
        guard question.contains("点") || question.contains("點") || question.contains("时") || question.contains("時")
        else { return nil }
        let compact = question.filter { !$0.isWhitespace && $0 != "，" && $0 != "," }
        let simplified = compact.contains("點") || compact.contains("時") ? ChineseTranscript.simplified(compact) : compact
        if let match = simplified.wholeMatch(of: #/
            (?:请?问(?:一下)?|我想知道|告诉我)?
            ((?:不要|不用|无需|不)(?:联网|上网|搜索))?
            (联网|上网|在网上|网上|搜索|搜一下)?
            (?:查询|查一查|查查|查|搜索|搜|核实|核对|确认|验证|看看|看)? (?:一下|下)?
            (?:我(?:的(?:电脑|mac))?|我们|这里|这台电脑|电脑|本机|系统|mac|现在|当前|目前|本地)
            (?:现在|目前|当前)? (?:系统|所在|使用|用)? 的?
            (?: (?:是|在|处于|处在|属于)? (?:什么|哪一?个|啥) 时区
              | 时区 (?:是(?:什么|哪一?个|多少))? )
            (?:啊|呀|呢|吗)?
            /#) {
            return .timeZone(verifyOnline: match.1 == nil && match.2 != nil)
        }
        return simplified.wholeMatch(of: #/
            (?:请?问(?:一下)?|我想知道|告诉我|查一下|查下|查查|看一下|看看|报一下)?
            (?: (?:现在|当前|此刻|本地|这会儿)? 是?几点 (?:钟|几分)? 了?
              | (?:现在|当前|本地) (?:的?时间(?:是(?:多少|几点))?|是?什么时间) )
            (?:啊|呀|呢|吗)?
            /#) != nil ? .localTime : nil
    }

    static func parse(_ speech: String, engine: String = "google") -> Self {
        let text = speech.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "。！!，,、")))
        let command = text.replacingOccurrences(
            of: #"(?i)^(?:(?:请|帮我|麻烦|给我|可以帮我|能不能帮我|please\s+)\s*)+"#, with: "", options: .regularExpression)
        if let clock = clockIntent(command) { return clock }
        let site = #"(google|谷歌|bing|必应|you\s*tube|油管|git\s*hub|github\.com)"#
        func match(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                let result = re.firstMatch(in: command, range: NSRange(command.startIndex..., in: command))
            else { return nil }
            return (1..<result.numberOfRanges).map {
                Range(result.range(at: $0), in: command).map { String(command[$0]) } ?? ""
            }
        }
        func service(_ label: String) -> String {
            switch label.lowercased().replacingOccurrences(of: " ", with: "") {
            case "谷歌", "google": "google"
            case "必应", "bing": "bing"
            case "youtube", "油管": "youtube"
            default: "github"
            }
        }
        func route(_ name: String, _ raw: String) -> Self {
            let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return .invalid }
            if name == "github" { return .repositories(query) }
            return browserURL(query, engine: name).map(Self.browse) ?? .blocked
        }
        if let parts = match(#"^(?:打开|访问|open\s+)(?:一下)?\s*"# + site + #"(?:首页|网站|官网)?$"#) {
            return browserURL("", engine: service(parts[0])).map(Self.browse) ?? .invalid
        }
        if let p = match(
            #"^(?:在|用|使用|打开|去|通过)?\s*"# + site
                + #"\s*(?:上|里)?\s*(?:搜索|搜|查找|找|查询|查|search\b)(?:一下|一搜|一查)?[\s，,：:]*(.*)$"#)
        {
            return route(service(p[0]), p[1])
        }
        if let p = match(#"^(?:search|find)\s+(?:on\s+)?"# + site + #"\s+(?:for\s+)?(.+)$"#) {
            return route(service(p[0]), p[1])
        }
        if let p = match(#"^(?:谷歌一下|google一下|谷歌搜一搜|google\s+)\s*(.+)$"#) { return route("google", p[0]) }
        if let p = match(#"^(?:search for |find )(.+?) on "# + site + #"$"#) {
            return route(service(p[1]), p[0])
        }
        if let p = match(#"^(?:用浏览器搜(?:索)?|打开浏览器搜(?:索)?|浏览器搜索|搜索引擎搜索|search in browser)(?:一下)?[\s，,：:]*(.*)$"#) {
            return route(engine, p[0])
        }
        if let p = match(#"^(?:搜索|搜一下|帮我找)\s*(?:Git\s*Hub|GitHub 上的)\s*(?:上的|上)?\s*(.+)$"#) {
            return route("github", p[0])
        }
        if text.range(
            of:
                #"(?i)联网|上网|搜索|搜一下|查一下|查询|查一查|最新|实时|天气|气温|汇率|新闻|股价|今日|今天|明天|目前|现在|近况|最近|多少钱|行情|现价|(?:美元|欧元|人民币|日元|英镑).*(?:等于|换|多少)|\b(search|look up|latest|weather|forecast|exchange rate|current|today|news|recent|live|price|convert|now)\b"#,
            options: .regularExpression) != nil
        {
            if !VoicePolicy.draft(text) || text.contains("联网") || text.contains("搜索") { return .web }
        }
        return .answer
    }

    static func browserURL(_ query: String, engine: String) -> URL? {
        let route: (String, String, String)
        switch engine {
        case "google": route = ("www.google.com", "/search", "q")
        case "bing": route = ("www.bing.com", "/search", "q")
        case "youtube": route = ("www.youtube.com", "/results", "search_query")
        case "github": route = ("github.com", "/search", "q")
        default: return nil
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = route.0
        if !query.isEmpty {
            guard query.count <= 512, !VoiceLearning.sensitive(query), !query.contains(where: \.isNewline) else {
                return nil
            }
            parts.path = route.1
            parts.queryItems = [.init(name: route.2, value: query)]
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return parts.url
    }
}

struct AssistantSource: Equatable, Sendable {
    let title: String
    let url: URL
    static func valid(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", let host = url.host, host.contains("."),
            url.user == nil, url.password == nil, url.port == nil, !host.hasSuffix(".local"),
            host.contains(where: \.isLetter), !host.contains(":")
        else { return nil }
        return url
    }
}

struct AssistantAnswer: Sendable {
    let text: String
    var sources: [AssistantSource] = []
    var date: Date?
    var browser: URL?
    var rendered: String?  // Markdown with verified source links.
    var showHourly = false
}

struct WebAssistant: Sendable {
    var gateway = CloudModelGateway()

    func respond(
        _ request: TextProcessingRequest, intent: AssistantIntent, enabled: Bool,
        openAI: CloudProviderConfiguration?, processor: (any VoiceTextProcessor)?,
        autoSearch: Bool, engine: String, plan: AssistantTurnPlan? = nil
    ) async throws -> AssistantAnswer {
        try Task.checkCancellation()
        var request = request
        let plan = plan ?? AssistantTurnPlan(request.transcript, material: request.selectedText, parsed: intent)
        let intent = plan.intent
        let local = processor as? LocalAssistantProcessor
        let canSearch = enabled && local == nil
        if intent.requiresSearch && !intent.isClockQuery && !canSearch { throw AssistantProblem.disabled }
        let query = request.transcript
        switch intent {
        case .localTime, .timeZone(verifyOnline: false): return plan.clockAnswer
        case .timeZone(verifyOnline: true):
            return try await verifyTimeZone(plan, enabled: canSearch, openAI: openAI, engine: engine)
        case .invalid: throw AssistantProblem.missingQuery
        case .blocked: throw AssistantProblem.privateQuery
        case .browse: throw AssistantProblem.openFailed  // Only a local, explicit gesture can open a URL.
        case .repositories(let keywords):
            guard !VoiceLearning.sensitive(keywords), keywords.count <= 256 else { throw AssistantProblem.privateQuery }
            return try await gateway.repositories(keywords)
        case .web, .answer: break
        }
        request.previousAnswer = try plan.history(selected: request.selectedText)
        if let local {
            // A local model never goes through automatic web search.
            return AssistantAnswer(text: try await local.process(request), sources: plan.sources)
        }
        let explicit = intent == .web
        let privateData = plan.context.restricted || [query, request.selectedText ?? "", request.previousAnswer ?? ""].contains {
            $0.count > 6000 || VoiceLearning.sensitive($0)
        }
        if explicit && privateData { throw AssistantProblem.privateQuery }
        if explicit || (enabled && plan.policy != .never && autoSearch && !privateData && !VoicePolicy.draft(query)) {
            guard let openAI, openAI.isEnabled, openAI.encryptedAPIKey?.isEmpty == false,
                !openAI.textModel.isEmpty
            else { throw AssistantProblem.missingProvider }
            var input = ["question": query]
            if let selected = request.selectedText, !selected.isEmpty { input["selectedText"] = selected }
            if let previous = request.previousAnswer { input["previousAnswer"] = previous }
            let payload = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
            var answer = try await gateway.webAnswer(payload, configuration: openAI, required: explicit)
            answer.browser = AssistantIntent.browserURL(query, engine: engine)
            answer.showHourly = query.range(of: #"(?i)逐时|逐小时|每小时|按小时|小时预报|hourly|hour.by.hour"#,
                                            options: .regularExpression) != nil
            return answer
        }
        guard let processor else { throw CloudModelError.invalidResponse }
        let text = try await processor.process(request)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CloudModelError.invalidResponse }
        return AssistantAnswer(text: text, sources: plan.sources)
    }

    // Verify the public zone's offset, never the user's physical location. Keep
    // unrelated selections, conversation history and other device data out.
    private func verifyTimeZone(_ plan: AssistantTurnPlan, enabled: Bool,
                                openAI: CloudProviderConfiguration?, engine: String) async throws -> AssistantAnswer {
        let local = plan.clockAnswer.text
        let zh = plan.clockChinese
        let zone = plan.timeZoneIdentifier
        let query = zh ? "\(zone) 当前的 UTC 偏移是多少？" : "What is the current UTC offset for \(zone)?"
        do {
            guard enabled else { throw AssistantProblem.disabled }
            guard let openAI else { throw AssistantProblem.missingProvider }
            let format = zh ? "请只给出 UTC±HH:MM 和来源引用。" : "Return only UTC±HH:MM and citations."
            let input = try JSONEncoder().encode(["question": query + " " + format])
            let result = try await gateway.webAnswer(String(decoding: input, as: UTF8.self),
                configuration: openAI, required: true, timeZone: zone)
            try Task.checkCancellation()
            let offset = Self.reportedOffset(result.text)
            let note: String
            if offset == plan.utcOffset {
                note = zh ? "联网资料与本机偏移一致。" : "The online offset matches the system setting."
            } else if let offset {
                note = zh ? "联网资料显示 \(offset)，与本机设置不同。" : "Online sources report \(offset), which differs from the system setting."
            } else {
                note = zh ? "联网资料未能确认当前偏移。" : "Online sources did not confirm the current offset."
            }
            return AssistantAnswer(text: local + "\n\n" + note, sources: result.sources, date: result.date,
                                   browser: AssistantIntent.browserURL(query, engine: engine))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            let reason = L10n.error(error, zh ? .chinese : .english)
            let note = zh ? "未能联网核实（\(reason)）。" : "Online verification unavailable (\(reason))."
            return AssistantAnswer(text: local + "\n\n" + note)
        }
    }

    // Only accept an unambiguous, leading UTC offset. A reference to an offset
    // in a disclaimer or a seasonal comparison does not verify it.
    static func reportedOffset(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "*_")))
            .replacingOccurrences(of: "−", with: "-")
        guard let result = value.prefixMatch(of: /UTC[+\-](?:(?:0\d|1[0-3]):[0-5]\d|14:00)(?!\d)/),
              value.matches(of: /UTC[+\-]\d/).count == 1 else { return nil }
        return String(result.output)
    }
}

extension AssistantAnswer {
    static func decode(_ data: Data, required: Bool) throws -> Self {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            response["status"] as? String == "completed",
            let output = response["output"] as? [[String: Any]]
        else { throw CloudModelError.invalidResponse }
        let calls = output.filter { $0["type"] as? String == "web_search_call" }
        if (required && calls.isEmpty) || calls.contains(where: { $0["status"] as? String != "completed" }) {
            throw AssistantProblem.noSources
        }
        var sources = [AssistantSource]()
        var paragraphs = [String]()
        var display = [String]()
        for message in output where message["type"] as? String == "message" {
            guard let content = message["content"] as? [[String: Any]] else { continue }
            for part in content where part["type"] as? String == "output_text" {
                guard let body = part["text"] as? String, !body.isEmpty else { continue }
                var rendered = body
                var citations = [(Int, Int, Int)]()
                for item in part["annotations"] as? [[String: Any]] ?? [] {
                    guard item["type"] as? String == "url_citation", let raw = item["url"] as? String,
                        let url = AssistantSource.valid(raw), let host = url.host,
                        let start = item["start_index"] as? Int, let end = item["end_index"] as? Int,
                        start >= 0, end >= start, !calls.isEmpty
                    else { continue }
                    if !sources.contains(where: { $0.url == url }) {
                        sources.append(.init(title: item["title"] as? String ?? host, url: url))
                    }
                    if let index = sources.firstIndex(where: { $0.url == url }) {
                        citations.append((start, end, index))
                    }
                }
                // Offsets may refer to text before a provider inserted a widget. Never
                // splice arbitrary Markdown or prose. Only replace complete opaque tokens.
                let scalars = body.unicodeScalars
                var upper = scalars.count
                for (start, end, index) in citations.sorted(by: { $0.0 > $1.0 }) {
                    guard end <= upper, end > start, end - start <= 256 else { continue }
                    let lo = scalars.index(scalars.startIndex, offsetBy: start)
                    let hi = scalars.index(lo, offsetBy: end - start)
                    let token = String(scalars[lo..<hi])
                    guard token.wholeMatch(of: /(?:【[^【】\n]*†[^【】\n]*】|cite[^\n]+)/) != nil else { continue }
                    let marker = "[〔\(index + 1)〕](keymote-source://citation/\(index))"
                    let view = rendered.unicodeScalars
                    let a = view.index(view.startIndex, offsetBy: start)
                    let b = view.index(a, offsetBy: end - start)
                    rendered.unicodeScalars.replaceSubrange(a..<b, with: marker.unicodeScalars)
                    upper = start
                }
                paragraphs.append(body)
                display.append(rendered)
            }
        }
        guard !paragraphs.isEmpty else { throw CloudModelError.invalidResponse }
        guard calls.isEmpty || !sources.isEmpty else { throw AssistantProblem.noSources }
        let text = paragraphs.joined(separator: "\n\n")
        return Self(
            text: text, sources: sources, date: calls.isEmpty ? nil : Date(),
            rendered: display.joined(separator: "\n\n"))
    }

    static func github(_ data: Data, query: String) throws -> Self {
        struct Feed: Decodable {
            struct Repo: Decodable {
                let full_name: String
                let html_url: String
                let description: String?
                let stargazers_count: Int
            }
            let items: [Repo]
        }
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        var sources = [AssistantSource]()
        var lines = [String]()
        var display = [String]()
        for repo in feed.items.prefix(5) {
            guard let url = AssistantSource.valid(repo.html_url), url.host == "github.com",
                url.path == "/" + repo.full_name
            else { continue }
            let id = sources.count
            let desc = String((repo.description ?? "").prefix(220))
            sources.append(.init(title: repo.full_name, url: url))
            lines.append("\(repo.full_name)  ★ \(repo.stargazers_count)\n\(desc)\n\(url.absoluteString)")
            display.append(
                "[**\(repo.full_name)**](keymote-source://citation/\(id))  ★ \(repo.stargazers_count)\n\(desc)")
        }
        guard !sources.isEmpty else { throw AssistantProblem.noSources }
        return Self(
            text: lines.joined(separator: "\n\n"), sources: sources, date: Date(),
            browser: AssistantIntent.browserURL(query, engine: "github"), rendered: display.joined(separator: "\n"))
    }
}

// Kept only for the open conversation. Preserve the initial subject and two recent exchanges.
