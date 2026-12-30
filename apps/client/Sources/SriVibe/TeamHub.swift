import Combine
import Foundation

enum TeamIntent: Equatable {
    case show
    case submit(String)
    case draft(String)
    case scoped(project: String?, team: String?, prompt: String)

    static func parse(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "。.!！"))
        if ["查看团队任务", "查看开发进度", "show team tasks"].contains(plain) { return .show }
        let prefixes = ["让开发团队", "交给开发团队", "提交开发任务", "ask the dev team ", "create dev task "]
        for prefix in prefixes where text.lowercased().hasPrefix(prefix) {
            let prompt = String(text.dropFirst(prefix.count)).trimmingCharacters(
                in: .whitespacesAndNewlines.union(
                    CharacterSet(charactersIn: "，,：:")))
            return prompt.isEmpty ? .show : .submit(prompt)
        }
        if plain.hasPrefix("开发团队") || plain.hasPrefix("ai 团队") { return .draft(text) }
        if let opening = ["让", "交给"].first(where: { text.hasPrefix($0) }) {
            let body = String(text.dropFirst(opening.count)).projectTrimmed
            if let end = body.range(of: "团队"), body.distance(from: body.startIndex, to: end.lowerBound) <= 130 {
                let target = String(body[..<end.upperBound])
                let parts = target.components(separatedBy: "的")
                let team = (parts.last ?? "").projectTrimmed
                let project = parts.count == 1 ? nil : parts.dropLast().joined(separator: "的").projectTrimmed
                let prompt = String(body[end.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ，,：:"))
                return .scoped(project: project, team: team == "团队" ? nil : team, prompt: prompt)
            }
        }
        if plain.hasPrefix("ask "), let boundary = text.range(of: " to ", options: .caseInsensitive) {
            let target = text[..<boundary.lowerBound].dropFirst(4).split(separator: "/", omittingEmptySubsequences: false)
            if target.count == 2 {
                return .scoped(project: String(target[0]).projectTrimmed, team: String(target[1]).projectTrimmed,
                               prompt: String(text[boundary.upperBound...]).projectTrimmed)
            }
        }
        return nil
    }
}

protocol TeamSecrets {
    func encrypt(_ value: String) throws -> String
    func decrypt(_ value: String) throws -> String
}

extension InstallationKeyStore: TeamSecrets {}

@MainActor
final class TeamHub: ObservableObject {
    enum Section: CaseIterable { case overview, tasks, approvals, teams, assets, project, library, templates, settings
        var global: Bool { self == .library || self == .templates || self == .settings }
    }
    enum Connection { case off, connecting, online, retrying }
    enum Key {
        static let enabled = "team.enabled"
        static let address = "team.address"
        static let credential = "team.credential"
        static let cache = "team.cache"
        static let shown = "team.shown"
        static let pending = "team.pending"
        static let projectRequests = "team.projectRequests"
    }
    let defaults: UserDefaults
    let keys: any TeamSecrets
    private(set) var api: TeamAPI?
    private var subscription: Task<Void, Never>?
    private(set) var generation = UUID()
    var cursor = 0
    @Published var workspace = TeamWorkspace()
    @Published var panel: ProjectPanel?
    var projectCache = ProjectCache(serverId: "", sessions: [:], pages: [:], cursor: 0)
    var projectRequests = [String:PendingProjectRequest]()
    var accessGeneration = UUID()
    var viewGeneration = UUID()
    var indexGeneration = UUID()
    var detailGeneration = UUID()
    var projectLoader: Task<Void,Never>?
    @Published var taskSearch = ""
    @Published var taskFilter = "all"
    @Published var teamFilter = ""
    @Published var taskAssets = [TeamTaskAsset]()
    private struct Pending: Codable {
        let prompt, source, project, workflow, id: String
    }
    private var retryKey: Pending?
    private var saving: Task<Void, Never>?
    private(set) var info: TeamInfo?
    @Published private(set) var enabled: Bool
    @Published private(set) var address: String
    @Published private(set) var connection = Connection.off
    @Published var items = [TeamTask]()
    @Published var next: Int?
    @Published private(set) var sending = false
    @Published var statistics: TeamMetrics?
    @Published var error: String?
    @Published var selection: String?
    @Published var section = Section.overview
    @Published var draft = "" { didSet { if draft != oldValue && enabled && supportsProjects { cache() } } }
    @Published var composing = false
    @Published var routeReview: TeamRouteReview?
    var voiceContext = UUID()
    @Published var navigation = UUID()
    var showWindow: (() -> Void)?
    var chinese = true
    var approvals: [TeamTask] { items.filter(\.awaiting) }
    var running: [TeamTask] { items.filter { !$0.finished && !$0.awaiting } }
    var online: Bool { connection == .online }
    func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    init(defaults: UserDefaults, keys: any TeamSecrets = InstallationKeyStore(account: "team-server-key")) {
        self.keys = keys
        self.defaults = defaults
        enabled = defaults.bool(forKey: Key.enabled)
        address = defaults.string(forKey: Key.address) ?? "http://127.0.0.1:8765"
    }

    func open(_ id: String? = nil) {
        if let id, let pid = taskAnywhere(id)?.projectId, supportsProjects, pid != workspace.projectID {
            selectProject(pid)
        }
        section = id == nil ? .overview : .tasks
        selection = id
        navigation = UUID()
        showWindow?()
    }

    func start() {
        guard enabled else { return }
        if let value = defaults.string(forKey: Key.pending), let text = try? keys.decrypt(value) {
            retryKey = try? JSONDecoder().decode(Pending.self, from: Data(text.utf8))
        }
        if let value = defaults.string(forKey: Key.projectRequests), let text = try? keys.decrypt(value) {
            projectRequests = (try? JSONDecoder().decode([String:PendingProjectRequest].self, from: Data(text.utf8))) ?? [:]
        }
        if let value = defaults.string(forKey: Key.cache), let text = try? keys.decrypt(value) {
            if let cache = try? JSONDecoder().decode(ProjectCache.self, from: Data(text.utf8)) {
                projectCache = cache
                if let pid = cache.projectId, let page = cache.pages[pid] {
                    items = page.items
                    next = page.next
                }
                cursor = cache.cursor
            } else if let page = try? JSONDecoder().decode(TeamPage.self, from: Data(text.utf8)) {
                items = page.items
                cursor = page.cursor
                next = page.next
            }
        }
        reconnect()
    }

    func stop() {
        generation = UUID()
        voiceContext = UUID()
        routeReview = nil
        subscription?.cancel()
        workspace.editing = false
        projectLoader?.cancel()
        projectLoader = nil
        saving?.cancel()
        if (saving != nil || supportsProjects) && enabled { savePage() }
        saving = nil
        subscription = nil
        api = nil
        statistics = nil
        connection = .off
        sending = false
    }

    func disable() {
        stop()
        enabled = false
        defaults.set(false, forKey: Key.enabled)
        defaults.removeObject(forKey: Key.credential)
        clear()
    }

    private func clear() {
        resetProjects()
        items = []
        selection = nil
        info = nil
        draft = ""
        composing = false
        retryKey = nil
        cursor = 0
        next = nil
        error = nil
        defaults.removeObject(forKey: Key.cache)
        defaults.removeObject(forKey: Key.shown)
        defaults.removeObject(forKey: Key.pending)
        defaults.removeObject(forKey: Key.projectRequests)
    }

    func configure(address raw: String, token: String) async -> Bool {
        let location = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = generation
        do {
            let client = try TeamAPI(address: location, token: token)
            _ = try await client.info()
            guard generation == expected else { return false }
            let encrypted = try keys.encrypt(location + "\n" + token)
            stop()
            clear()
            defaults.set(encrypted, forKey: Key.credential)
            address = location
            defaults.set(location, forKey: Key.address)
            enabled = true
            defaults.set(true, forKey: Key.enabled)
            reconnect()
            return true
        } catch {
            if expected == generation { self.error = describe(error) }
            return false
        }
    }

    func reconnect() {
        guard enabled else { return }
        stop()
        do {
            let saved = try keys.decrypt(defaults.string(forKey: Key.credential) ?? "")
            guard saved.hasPrefix(address + "\n") else { throw TeamError.token }
            let token = String(saved.dropFirst(address.count + 1))
            let client = try TeamAPI(address: address, token: token)
            api = client
            connection = .connecting
            let current = generation
            subscription = Task { [weak self] in
                await self?.subscribe(client, current)
            }
        } catch { self.error = describe(error) }
    }

    private func subscribe(_ client: TeamAPI, _ current: UUID) async {
        var backoff = 1
        while current == generation && !Task.isCancelled {
            do {
                let remote = try await client.info()
                guard current == generation else { return }
                if remote.supportsProjects {
                    info = remote
                    let devices = try await beginProjects(client, remote: remote, current: current)
                    guard current == generation else { return }
                    error = nil
                    connection = .online
                    backoff = 1
                    for device in devices {
                        let task: TeamTask = try await client.read("projects/\(device.projectId)/tasks/\(device.taskId)")
                        guard current == generation else { return }
                        if task.status == "awaiting_device" { try await handleTool(task,client,current) }
                    }
                    try await client.followProjects(after: cursor) { [weak self] event in
                        try await self?.receiveProject(event, client: client, current: current)
                    }
                    continue
                }
                if supportsProjects || !projectCache.serverId.isEmpty { resetProjects() }
                let page = try await client.list()
                var pending = [TeamTask]()
                if page.next != nil {
                    // A long-running task or front-end tool can be older than the latest page.
                    var before = page.next
                    while let value = before {
                        let active = try await client.list(before: value, active: true)
                        pending.append(contentsOf: active.items)
                        before = active.next
                    }
                }
                guard current == generation else { return }
                info = remote
                items = page.items
                for task in pending { merge(task) }
                next = page.next
                cursor = page.cursor
                error = nil
                connection = .online
                backoff = 1
                cache()
                for task in items where task.status == "awaiting_device" {
                    try await handleTool(task, client, current)
                }
                try await client.follow(after: cursor) { [weak self] event in
                    try await self?.receive(event, client: client, current: current)
                }
            } catch {
                guard current == generation && !Task.isCancelled else { return }
                connection = .retrying
                if supportsProjects {
                    let denied = (error as? TeamError == .http(401) || error as? TeamError == .http(403))
                    suspendProjects(unauthorized: denied)
                }
                self.error = describe(error)
                do { try await Task.sleep(for: .seconds(backoff)) } catch { return }
                backoff = min(30, backoff * 2)
            }
        }
    }

    func cache() {
        saving?.cancel()
        saving = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, self.enabled else { return }
            self.savePage()
            self.saving = nil
        }
    }

    private func savePage() {
        if supportsProjects {
            saveProjects()
            return
        }
        let keep = Array(items.prefix(50)) + items.dropFirst(50).filter { !$0.finished }
        let page = TeamPage(items: keep, cursor: cursor, next: next)
        if let data = try? JSONEncoder().encode(page),
            let value = try? keys.encrypt(String(decoding: data, as: UTF8.self))
        {
            defaults.set(value, forKey: Key.cache)
        }
    }

    func merge(_ task: TeamTask) {
        if supportsProjects, let pid = task.projectId, pid != workspace.projectID {
            mergeBackground(task, project: pid)
            return
        }
        if let index = items.firstIndex(where: { $0.id == task.id }) {
            if task.seq >= items[index].seq { items[index] = task }
        } else {
            items.append(task)
            items.sort { $0.createdAt > $1.createdAt }
        }
    }

    private func receive(_ event: TeamEvent, client: TeamAPI, current: UUID) async throws {
        guard current == generation, event.id > cursor, event.project == info?.project else { return }
        if let idx = items.firstIndex(where: { $0.id == event.taskId }), event.seq <= items[idx].seq {
            cursor = event.id
            return
        }
        if event.event.type == "TEXT_MESSAGE_CONTENT", let delta = event.event.delta,
            let index = items.firstIndex(where: { $0.id == event.taskId && $0.seq + 1 == event.seq })
        {
            items[index].output += delta
            items[index].seq = event.seq
            items[index].updatedAt = event.time
        } else {
            let task = try await client.task(event.taskId)
            guard current == generation else { return }
            merge(task)
            if task.status == "awaiting_device" { try await handleTool(task, client, current) }
        }
        guard current == generation else { return }
        cursor = event.id
        cache()
    }

    func handleTool(_ task: TeamTask, _ client: TeamAPI, _ current: UUID) async throws {
        guard current == generation, let tool = task.tool, tool.target == "mac",
            tool.name == "show_task",
            let expires = task.expiresAt, Double(expires) > Date().timeIntervalSince1970
        else { return }
        var shown = defaults.stringArray(forKey: Key.shown) ?? []
        let key = [info?.serverId, task.projectId, task.teamId, tool.id].compactMap { $0 }.joined(separator: "/")
        if !shown.contains(key) && !shown.contains(tool.id) {
            if supportsProjects, let pid = task.projectId {
                if workspace.projectID != pid { selectProject(pid) }
                merge(task)
            }
            open(task.id)
            shown.append(key)
            defaults.set(Array(shown.suffix(100)), forKey: Key.shown)
        }
        let updated: TeamTask
        if supportsProjects, let pid = task.projectId {
            updated = try await client.write("projects/\(pid)/tasks/\(task.id)/tool-results", body: ["callId":tool.id,"result":"shown"])
        } else {
            updated = try await client.shown(task.id, call: tool.id)
        }
        if generation == current { merge(updated) }
    }

    func loadMore() async {
        guard let api, let next else { return }
        if supportsProjects, let pid = workspace.projectID {
            do { try await loadProjectPage(api, project: pid, current: generation, before: next) }
            catch { if pid == workspace.projectID { self.error = describe(error) } }
            return
        }
        let current = generation
        do {
            let page = try await api.list(before: next)
            guard current == generation else { return }
            for task in page.items { merge(task) }
            self.next = page.next
        } catch { if current == generation { self.error = describe(error) } }
    }

    func refreshStatistics() async {
        guard online, let api else { return }
        let current = generation
        let pid = workspace.projectID
        let snapshot: TeamMetrics?
        if supportsProjects, let pid {
            snapshot = try? await api.read("projects/\(pid)/metrics?after=\(cursor)")
        } else { snapshot = try? await api.metrics(after: cursor) }
        if current == generation && pid == workspace.projectID && !Task.isCancelled { statistics = snapshot }
    }

    func submit(_ raw: String, source: String = "mac", assets: [TeamTaskAsset] = [], handoff: DraftReference? = nil) async throws -> String {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, online, let info, !sending, !prompt.isEmpty else { throw TeamError.disconnected }
        let current = generation
        sending = true
        defer { if current == generation { sending = false } }
        let submittedProject = workspace.projectID
        if supportsProjects {
            guard let team = activeTeam, project?.archived == false else { throw TeamError.changed }
            if !team.legacy {
                return try await submitProject(api, team: team, prompt: prompt, source: source, assets: assets, handoff: handoff)
            }
        }
        guard assets.isEmpty, handoff == nil else { throw TeamError.changed }
        if retryKey?.prompt != prompt || retryKey?.source != source
            || retryKey?.project != info.project || retryKey?.workflow != info.workflow
        {
            // Persist before sending. A lost HTTP response may follow a committed task.
            let pending = Pending(
                prompt: prompt, source: source, project: info.project,
                workflow: info.workflow, id: UUID().uuidString)
            let data = try JSONEncoder().encode(pending)
            defaults.set(try keys.encrypt(String(decoding: data, as: UTF8.self)), forKey: Key.pending)
            retryKey = pending
        }
        guard let key = retryKey?.id else { throw TeamError.changed }
        let task = try await api.submit(prompt, project: info.project, source: source, key: key)
        guard current == generation else { throw TeamError.changed }
        retryKey = nil
        defaults.removeObject(forKey: Key.pending)
        merge(task)
        guard submittedProject == workspace.projectID else { cache(); return task.id }
        selection = task.id
        section = .tasks
        error = nil
        cache()
        return task.id
    }

    func route(_ text: String, source: String, forceReview: Bool = false, onSubmitted: ((String) -> Void)? = nil) async -> String? {
        guard enabled, let intent = TeamIntent.parse(text) else { return nil }
        if intent != .show, supportsProjects {
            return await routeProject(intent, source: source, forceReview: forceReview, onSubmitted: onSubmitted)
        }
        switch intent {
        case .show:
            open()
            return l("已打开 AI 团队", "Opened AI Teams")
        case .scoped:
            return l("请连接支持多项目的服务端，任务未发送。", "Connect to a multi-project server. No task submitted.")
        case .draft(let prompt):
            open()
            draft = prompt
            composing = true
            return l("请确认任务内容", "Confirm the task in AI Teams")
        case .submit(let prompt):
            if forceReview {
                open()
                draft = prompt
                composing = true
                return l("请确认任务内容", "Confirm the task in AI Teams")
            }
            do {
                let id = try await submit(prompt, source: source)
                if let onSubmitted { onSubmitted(id) } else { open(id) }
                return l("已提交任务", "Task submitted") + " #" + id.prefix(8)
            } catch { return describe(error) }
        }
    }

    func previewURL(_ task: TeamTask) -> URL? {
        guard online, task.legacy != false, task.awaiting, info?.workflow == "rehearsal", info?.project == task.project,
            task.mode == "rehearsal", let artifact = task.artifact,
            artifact.environment == "local-rehearsal", let expires = task.expiresAt,
            Double(expires) > Date().timeIntervalSince1970,
            [task.id, artifact.approvalId].allSatisfy({ $0.count == 32 && $0.allSatisfy(\.isHexDigit) }),
            let base = URL(string: address)
        else { return nil }
        return base.appending(components: "v1", "previews", task.id, artifact.approvalId)
    }

    func action(_ task: TeamTask, approve: Bool? = nil) async {
        guard let api, online else { return }
        if supportsProjects, let pid = task.projectId {
            await projectAction(task, pid: pid, approve: approve)
            return
        }
        let current = generation
        do {
            let updated: TeamTask
            if let approve, let artifact = task.artifact {
                updated = try await api.decide(
                    task.id, artifact: artifact, decision: approve ? .approve : .reject)
            } else if approve == nil, task.status == "approved", let artifact = task.artifact {
                updated = try await api.decide(task.id, artifact: artifact, decision: .revoke)
            } else if approve == nil {
                updated = try await api.cancel(task.id)
            } else {
                return
            }
            guard current == generation else { return }
            merge(updated)
            error = nil
            cache()
        } catch { if current == generation { self.error = describe(error) } }
    }

    func describe(_ error: Error) -> String {
        switch error as? TeamError {
        case .address:
            l(
                "使用 HTTPS 地址。本机可使用 http://127.0.0.1:8765。",
                "Use HTTPS or a loopback address without a path.")
        case .token, .http(401), .http(403):
            l("请检查访问令牌与权限。", "Check your token and access permissions.")
        case .http(409), .changed: l("任务状态已改变，请刷新。", "Task changed. Refresh to see its status.")
        case .http(404): l("项目或资源不可用，请刷新后重新选择。","Project or resource unavailable. Refresh and select again.")
        case .http(422): l("请检查任务内容及长度。", "Check the task content and length.")
        case .http(507): l("服务端存储空间不足，任务未能保存。", "Server storage is full. The task could not be saved.")
        case .http(503): l("服务端暂时不可用，请稍后重试。", "Server temporarily unavailable. Try again later.")
        case .protocolMismatch, .invalidEvent: l("服务端协议不兼容。", "Incompatible server protocol.")
        default:
            l("无法连接 AI 团队服务，请检查地址和网络。", "Cannot connect to AI Teams. Check the address and network.")
        }
    }
}
