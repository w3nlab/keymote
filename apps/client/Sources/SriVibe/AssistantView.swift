import KeymoteASR
import SriVibeCore
import SwiftUI

enum SearchProvider {
    static func url(_ query: String, host: String, api: Bool) -> URL? {
        guard ["zh.wikipedia.org", "en.wikipedia.org", "www.google.com", "www.bing.com"].contains(host),
            !query.isEmpty, query.count <= 256, !VoiceLearning.sensitive(query)
        else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = api ? "/w/api.php" : "/search"
        parts.queryItems =
            api
            ? [
                .init(name: "action", value: "opensearch"), .init(name: "format", value: "json"),
                .init(name: "limit", value: "5"), .init(name: "search", value: query),
            ] : [.init(name: "q", value: query)]
        return parts.url
    }
    static func links(_ data: Data, host: String) throws -> [URL] {
        guard let array = try JSONSerialization.jsonObject(with: data) as? [Any], array.count == 4,
            let urls = array.last as? [String]
        else { throw CloudModelError.invalidResponse }
        return urls.compactMap(URL.init(string:)).filter {
            $0.scheme == "https" && $0.host == host && $0.user == nil && $0.password == nil && $0.port == nil
                && $0.path.hasPrefix("/wiki/")
        }
    }
    static func search(_ url: URL) async throws -> [URL] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Keymote/1.0 (macOS desktop search)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == url.host else {
            throw CloudModelError.invalidResponse
        }
        return try links(data, host: url.host ?? "")
    }
}

struct AssistantView: View {
    @ObservedObject var model: AppModel
    @State private var question = ""
    @State private var material = ""
    @State private var response: AssistantAnswer?
    @State private var continuing = false
    @State private var lastContext: AssistantContext?
    @State private var query = ""
    private var engine: String { model.voiceOptions.preferences.browserEngine ?? "google" }
    @ObservedObject private var downloads = LanguageDownloads.shared
    private var local: Bool { model.voiceOptions.usesLocalAssistant }
    private var enabled: Bool { !local && model.voiceOptions.preferences.search }
    @State private var results = [URL]()
    @State private var date: Date?
    @State private var actionResult = ""
    @State private var teamTaskID: String?
    @State private var error = ""
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var wiki: String { l("zh.wikipedia.org", "en.wikipedia.org") }
    private var provider: CloudProvider { model.voiceOptions.resolvedAssistantProvider }
    private var assistantConfig: CloudProviderConfiguration {
        var config = model.cloudConfiguration(for: provider)
        if model.voiceOptions.assistantProvider != nil, let name = model.voiceOptions.assistantCloudModel, !name.isEmpty {
            config.textModel = name
        }
        return config
    }

    private var assistantSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRow(title: l("助手模型", "Assistant model")) {
                SettingsSelector(title: l("来源","Source"), selection: Binding(
                    get: { model.voiceOptions.assistantSource ?? .cloud },
                    set: { clearSession(); model.voiceOptions.assistantSource = $0 }
                ), choices: [PolishSource.cloud, .local]) { $0 == .local ? l("本地","Local") : l("云端","Cloud") }
            }
            if local {
                let title = l("本地助手模型", "Local assistant model")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: Binding(
                        get: { model.voiceOptions.localAssistantModel },
                        set: { clearSession(); model.voiceOptions.localAssistantModel = $0 }
                    ), choices: LanguageModel.allCases.filter(downloads.installed.contains),
                       none: l("请选择已安装的模型", "Select installed model")) { $0.rawValue }
                }
                Text(l("在「模型管理 → 内容处理模型」下载。助手在本机处理选文、网页正文和对话，不联网搜索。语音识别来源单独设置。",
                       "Download under Models → Text processing. Selections, page text and conversation stay local. Web search is off. Speech recognition is configured separately.")).settingsNote()
            } else {
                let title = l("云端模型供应商", "Cloud provider")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: Binding(
                        get: { model.voiceOptions.assistantProvider },
                        set: { value in
                            clearSession()
                            var settings = model.voiceOptions
                            settings.assistantProvider = value
                            settings.assistantCloudModel = nil
                            model.voiceOptions = settings
                        }
                    ), choices: CloudProvider.allCases,
                       none: l("跟随云端文本设置", "Follow cloud text settings")) { $0.title }
                }
                if model.voiceOptions.assistantProvider != nil {
                    let label = l("助手文本模型", "Assistant text model")
                    let options = provider.modelChoices(.text, saved: model.cloudConfiguration(for: provider))
                    SettingsRow(title: label) {
                        SettingsSelector(title: label, selection: Binding(
                            get: { model.voiceOptions.assistantCloudModel },
                            set: { clearSession(); model.voiceOptions.assistantCloudModel = $0 }
                        ), choices: options, none: l("供应商默认模型", "Provider default")) { $0 }
                    }
                }
            }
        }.disabled(busy)
    }
    private func clearSession() {
        task?.cancel()
        teamTaskID = nil
        response = nil
        continuing = false
        lastContext = nil
        results = []
        date = nil
        question = ""
        material = ""
        query = ""
        error = ""
        actionResult = ""
    }
    private func run(_ search: URL? = nil) {
        busy = true
        teamTaskID = nil
        error = ""
        actionResult = ""
        task = Task {
            defer { busy = false }
            do {
                try Task.checkCancellation()
                if let search {
                    results = []
                    date = nil
                    let links = try await SearchProvider.search(search)
                    try Task.checkCancellation()
                    results = links
                    date = Date()
                    if links.isEmpty { error = l("未找到来源", "No sources found") }
                } else {
                    let parsed = AssistantIntent.parse(question, engine: engine)
                    if model.voiceOptions.preferences.assistant, material.isEmpty,
                       let command = parsed.localCommand(question) {
                        let result = await AssistantActions.run(command, target:nil, device:AssistantActions.output,
                                                                chinese:model.language == .chinese)
                        try Task.checkCancellation()
                        if result.succeeded { actionResult = result.text }
                        else if let name = result.suggestion {
                            error = result.text + l("，你是指 ", ". Did you mean ") + name + l("？", "?")
                        } else { error = result.text }
                        return
                    }
                    if !local, model.voiceOptions.preferences.assistant, material.isEmpty, !continuing,
                       let feedback = await model.team.route(question, source: "mac", onSubmitted: { id in
                           if !Task.isCancelled { teamTaskID = id }
                       }) {
                        try Task.checkCancellation()
                        response = nil
                        lastContext = nil
                        if teamTaskID == nil { actionResult = feedback }
                        return
                    }
                    let plan = AssistantTurnPlan(question, prior: continuing ? lastContext : nil, material: material, parsed: parsed)
                    let intent = plan.intent
                    if case .browse(let url) = intent {
                        guard enabled else { throw AssistantProblem.disabled }
                        guard NSWorkspace.shared.open(url) else { throw AssistantProblem.openFailed }
                        return
                    }
                    let request = TextProcessingRequest(
                        mode: .edit, transcript: question, targetLanguage: nil,
                        selectedText: material.isEmpty ? nil : material, style: .general, subject: false,
                        dictionary: [], assistant: true)
                    let processor: any VoiceTextProcessor
                    if local { processor = LocalAssistantProcessor(settings: model.voiceOptions) }
                    else { processor = CloudTextProcessor(provider: provider, configuration: assistantConfig) }
                    let result = try await WebAssistant().respond(
                        request, intent: intent, enabled: enabled,
                        openAI: local ? nil : (provider == .openAI ? assistantConfig : model.cloudConfiguration(for: .openAI)),
                        processor: processor, autoSearch: !local && provider == .openAI, engine: engine, plan: plan)
                    try Task.checkCancellation()
                    lastContext = plan.committing(result)
                    continuing = false
                    response = result
                }
            } catch { if !Task.isCancelled { self.error = (error as? LanguageFailure)?.localizedDescription ?? L10n.error(error, model.language) } }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            assistantSettings
            Toggle(
                l("用 Fn + Space 或双击 Siri 提问和写作", "Ask or draft with Fn + Space or double Siri"),
                isOn: $model.voiceOptions.preferences.assistant)
            Text(
                l(
                    "启用后，无选区或选中只读文字时进入助手。选区提问使用选文，回答仅展示。普通听写仍输入原指令。",
                    "When enabled, missing or read-only selections use the assistant. Selection questions use the selection and show answers only. Dictation stays unchanged."
                )
            ).settingsNote()
            if model.voiceOptions.preferences.assistant {
                Text(l("试试“打开 Telegram”“音量调到 30%”。在浏览器按 Fn + 空格说“总结当前页面”，会将可读取的网页正文发给文本模型，不截屏。",
                       "Try “Open Telegram” or “Set volume to 30%”. In a browser, press Fn + Space and say “Summarize this page” to send accessible page text to your text model without screenshots.")).settingsNote()
            }
            if !local { Toggle(l("助手联网搜索", "Assistant web search"), isOn: $model.voiceOptions.preferences.search) }
            if enabled {
                Text(
                    l(
                        "实时问答使用 OpenAI 联网搜索，可能产生额外费用。选区提问会附带选文。明确指定 Google、Bing 或 YouTube 时直接打开浏览器。GitHub 仓库查询仅发送检索词。",
                        "Live answers use OpenAI web search and may cost extra. Selection questions include selected text. Named searches open in your browser. GitHub receives only repository keywords."
                    )
                ).settingsNote()
                let title = l("默认搜索引擎", "Default search engine")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: Binding(
                        get: { engine }, set: { model.voiceOptions.preferences.browserEngine = $0 }),
                        choices: ["google", "bing"]) { $0.capitalized }
                }
            }
            SettingsField(
                title: !continuing ? l("输入问题或写作要求", "Question or writing instructions") : l("继续追问", "Follow up"),
                text: $question
            ).disabled(busy)
            SettingsField(title: l("可选材料，手动粘贴", "Optional pasted material"),
                          text: $material, kind: .expanding(lines: 2...5))
                .disabled(busy)
            HStack {
                Button(l("提问", "Ask")) { run() }.buttonStyle(SettingsAction(kind: .primary)).disabled(
                    busy || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if busy { Button(l("停止", "Stop")) { task?.cancel() } }
                if let response {
                    Button(l("复制", "Copy")) { _ = VoiceHistory.copy(response.text) }
                    Button(l("追问", "Follow up")) {
                        continuing = true
                        question = ""
                        material = ""
                    }.disabled(busy)
                    if let url = response.browser { Link(l("浏览器打开", "Browser"), destination: url) }
                    Button(l("清空", "Clear")) {
                        clearSession()
                    }.disabled(busy)
                }
            }
            if continuing {
                Text(l("追问会按需引用本次会话的材料、草稿和近期问答。清空后即忘记。", "Follow-ups use relevant material, drafts and recent turns until cleared.")).settingsNote()
            }
            if let response { AssistantAnswerView(answer: response, chinese: model.language == .chinese) }
            if let id = teamTaskID {
                AssistantTeamProgress(hub: model.team, id: id, chinese: model.language == .chinese)
            }
            if !actionResult.isEmpty { Text(actionResult).settingsNote() }
            if !error.isEmpty { Text(error).foregroundStyle(KMTheme.warning) }
            if enabled {
                KMTheme.line.frame(height: 1)
                SettingsField(title: l("仅发送此检索词", "Only this query will be sent"), text: $query)
                HStack {
                    Button(l("查询 ", "Search ") + wiki) {
                        if let url = SearchProvider.url(query, host: wiki, api: true) { run(url) }
                    }.disabled(busy || SearchProvider.url(query, host: wiki, api: true) == nil)
                    if !query.isEmpty, let url = AssistantIntent.browserURL(query, engine: engine) {
                        Link(l("打开搜索页", "Open search"), destination: url)
                    }
                }
                if let date { Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(model.language.locale))).settingsNote() }
                ForEach(results, id: \.self) { url in
                    Link(url.lastPathComponent, destination: url)
                        .buttonStyle(.plain)
                        .foregroundStyle(KMTheme.link)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.onDisappear { clearSession() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in clearSession() }
            .onChange(of: model.voiceOptions.preferences.assistant) { clearSession() }
            .onChange(of: model.voiceOptions.preferences.search) {
                clearSession()
            }
    }
}

private struct AssistantTeamProgress: View {
    @ObservedObject var hub: TeamHub
    let id: String
    let chinese: Bool

    var body: some View {
        if hub.enabled, let task = hub.taskAnywhere(id) {
            VStack(alignment: .leading, spacing: 8) {
                if let project = hub.workspace.projects.first(where: { $0.id == task.projectId }),
                   let team = project.teams.first(where: { $0.id == task.teamId }) {
                    Text(project.name + " / " + team.name).settingsNote()
                }
                HStack {
                    Label("AI " + (chinese ? "团队" : "Teams") + " · #" + task.shortID,
                          systemImage: "person.2")
                    Text(TeamView.statusTitle(task.status, chinese: chinese)).foregroundStyle(.secondary)
                    Spacer()
                    Button(chinese ? "查看任务" : "View task") { hub.open(id) }
                }
                if !task.output.isEmpty { Text(task.output).lineLimit(8).textSelection(.enabled) }
                if let error = task.failureMessage(chinese: chinese) { Text(error).foregroundStyle(KMTheme.warning) }
                if !hub.online { Text(chinese ? "等待重新连接" : "Reconnecting").settingsNote() }
            }.padding(12).settingsSurface()
        }
    }
}
