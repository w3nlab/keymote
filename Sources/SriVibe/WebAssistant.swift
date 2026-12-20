import Foundation
import SriVibeCore

enum AssistantProblem: LocalizedError {
    case disabled, privateQuery, noSources, missingProvider, missingQuery, openFailed
    var errorDescription: String? { message(chinese: AppLanguage.system.resolved() == .chinese) }
    func message(chinese: Bool) -> String {
        switch self {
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
    case web, answer, invalid, blocked

    static func parse(_ speech: String, engine: String = "google") -> Self {
        let text = speech.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "。！!，,、")))
        let command = text.replacingOccurrences(
            of: #"(?i)^(?:(?:请|帮我|麻烦|给我|可以帮我|能不能帮我|please\s+)\s*)+"#, with: "", options: .regularExpression)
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
        autoSearch: Bool, engine: String
    ) async throws -> AssistantAnswer {
        try Task.checkCancellation()
        if intent != .answer && !enabled { throw AssistantProblem.disabled }
        let query = request.transcript
        switch intent {
        case .invalid: throw AssistantProblem.missingQuery
        case .blocked: throw AssistantProblem.privateQuery
        case .browse: throw AssistantProblem.openFailed  // Only a local, explicit gesture can open a URL.
        case .repositories(let keywords):
            guard !VoiceLearning.sensitive(keywords), keywords.count <= 256 else { throw AssistantProblem.privateQuery }
            return try await gateway.repositories(keywords)
        case .web, .answer: break
        }
        let explicit = intent == .web
        let privateData = [query, request.selectedText ?? "", request.previousAnswer ?? ""].contains {
            $0.count > 6000 || VoiceLearning.sensitive($0)
        }
        if explicit && privateData { throw AssistantProblem.privateQuery }
        if explicit || (enabled && autoSearch && !privateData && !VoicePolicy.draft(query)) {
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
        return AssistantAnswer(text: try await processor.process(request))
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
struct AssistantContext: Sendable {
    private var turns: [String]
    private let searched: Bool
    var text: String { turns.joined(separator: "\n\n") }

    init(question: String, answer: AssistantAnswer, prior: AssistantContext?) {
        let plain = answer.text
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)https?://\S+"#, with: "", options: .regularExpression)
            // Normalize common dates and units before the sensitive-data check for URLs and IDs.
            .replacingOccurrences(of: #"(?<!\d)(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?!\d)"#, with: "$1年$2月$3日", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(km|m|mi|米|公里|千米)/(h|s|hr|小时|秒)(?![a-z])"#, with: "$1 per $2", options: .regularExpression)
        turns = prior?.turns ?? []
        if turns.count == 3 { turns.remove(at: 1) }
        turns.append("Q: \(question.prefix(400))\nA: \(plain.prefix(1500))")
        searched = !answer.sources.isEmpty
    }

    func resolve(_ intent: AssistantIntent, question: String) -> AssistantIntent {
        guard searched, intent == .answer, !VoicePolicy.draft(question),
              !VoicePolicy.explicitEdit(question) else { return intent }
        return .web
    }
}
