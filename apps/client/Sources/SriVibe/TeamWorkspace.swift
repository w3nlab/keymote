import Foundation

struct TeamWorkspace {
    var projects: [TeamProject] = []
    var projectID: String?
    var teamID: String?
    var details: ProjectDetails?
    var templates: [TeamTemplate] = []
    var assets: [TeamAsset] = []
    var editing = false
    var serverID: String?
}

@MainActor
extension TeamHub {
    var supportsProjects: Bool { info?.supportsProjects == true }
    var project: TeamProject? { workspace.projects.first { $0.id == workspace.projectID } }
    var activeTeam: ProjectTeam? { project?.enabledTeams.first { $0.id == workspace.teamID } }

    func resetProjects() {
        panel = nil
        routeReview = nil
        voiceContext = UUID()
        projectLoader?.cancel()
        projectLoader = nil
        workspace = TeamWorkspace()
        projectCache = ProjectCache(serverId: "", sessions: [:], pages: [:], cursor: 0)
        projectRequests = [:]
        taskAssets = []
        taskSearch = ""
        taskFilter = "all"
        teamFilter = ""
        viewGeneration = UUID()
        accessGeneration = UUID()
        indexGeneration = UUID()
        detailGeneration = UUID()
        defaults.removeObject(forKey: Key.projectRequests)
        if section != .tasks && section != .approvals && section != .settings { section = .overview }
    }

    func taskAnywhere(_ id: String) -> TeamTask? {
        if let task = items.first(where: { $0.id == id }) { return task }
        return projectCache.pages.values.lazy.compactMap { $0.items.first(where: { $0.id == id }) }.first
    }

    func suspendProjects(unauthorized: Bool) {
        saveCurrentView()
        accessGeneration = UUID()
        voiceContext = UUID()
        detailGeneration = UUID()
        workspace.details = nil
        taskAssets = []
        projectCache.pages.removeAll()
        items = items.filter { $0.legacy == true && !unauthorized }
        next = nil
        statistics = nil
        panel = nil
        if unauthorized {
            // A retry may get a different set of projects. Wait for the new
            // bootstrap before showing any project information or team draft.
            workspace = TeamWorkspace()
            selection = nil
            draft = ""
            taskSearch = ""
            routeReview = nil
            composing = false
        }
    }

    func saveCurrentView() {
        guard let pid = workspace.projectID else { return }
        var state = projectCache.sessions[pid] ?? ProjectSession()
        state.selectedTask = selection
        state.selectedTeam = workspace.teamID
        if let tid = workspace.teamID { state.drafts[tid] = draft }
        state.search = taskSearch
        state.status = taskFilter
        state.filterTeam = teamFilter
        projectCache.sessions[pid] = state
        projectCache.pages[pid] = TeamPage(items: items, cursor: cursor, next: next)
        projectCache.projectId = pid
    }

    func saveProjects() {
        guard !projectCache.serverId.isEmpty else { return }
        saveCurrentView()
        projectCache.cursor = cursor
        var stored = projectCache
        stored.pages = stored.pages.mapValues { page in
            // V2 task data can become restricted while the Mac is offline. Refresh
            // it from the server first. Only the pre-existing v1 cache is reusable.
            let legacy = page.items.filter { $0.legacy == true }
            let keep = Array(legacy.prefix(50)) + legacy.dropFirst(50).filter { !$0.finished }
            return TeamPage(items: keep, cursor: page.cursor, next: page.next)
        }
        guard let data = try? JSONEncoder().encode(stored),
            let encrypted = try? keys.encrypt(String(decoding: data, as: UTF8.self))
        else { return }
        defaults.set(encrypted, forKey: Key.cache)
    }

    func restoreView(_ pid: String) {
        viewGeneration = UUID()
        voiceContext = UUID()
        workspace.projectID = pid
        workspace.details = nil
        let state = projectCache.sessions[pid] ?? ProjectSession()
        let teams = project?.enabledTeams ?? []
        workspace.teamID = teams.first { $0.id == state.selectedTeam }?.id ?? teams.first?.id
        taskAssets = []
        selection = state.selectedTask
        taskSearch = state.search
        teamFilter = teams.contains(where: { $0.id == state.filterTeam }) ? state.filterTeam : ""
        taskFilter = state.status
        draft = state.drafts[workspace.teamID ?? ""] ?? ""
        statistics = nil
        items = projectCache.pages[pid]?.items ?? []
        next = projectCache.pages[pid]?.next
        projectCache.projectId = pid
        cache()
    }

    func selectProject(_ pid: String) {
        guard pid != workspace.projectID, let api, workspace.projects.contains(where: { $0.id == pid }) else {
            return
        }
        saveCurrentView()
        composing = false
        panel = nil
        error = nil
        if section.global { section = .overview }
        restoreView(pid)
        let current = generation
        projectLoader?.cancel()
        projectLoader = Task { [weak self] in
            guard let self else { return }
            do { try await self.loadSelectedProject(api, current: current) } catch {
                if self.generation == current && self.workspace.projectID == pid && !Task.isCancelled {
                    self.error = self.describe(error)
                }
            }
        }
    }

    func selectTeam(_ tid: String) {
        guard let pid = project?.id, tid != workspace.teamID,
            project?.enabledTeams.contains(where: { $0.id == tid }) == true
        else { return }
        saveCurrentView()
        workspace.teamID = tid
        voiceContext = UUID()
        draft = projectCache.sessions[pid]?.drafts[tid] ?? ""
        taskAssets = []
        cache()
    }

    func mergeBackground(_ task: TeamTask, project pid: String) {
        guard workspace.projects.contains(where: { $0.id == pid }) else { return }
        let page = projectCache.pages[pid]
        var tasks = page?.items ?? []
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            if tasks[i].seq <= task.seq { tasks[i] = task }
        } else {
            tasks.insert(task, at: 0)
        }
        projectCache.pages[pid] = TeamPage(items: tasks, cursor: cursor, next: page?.next)
    }

    func beginProjects(_ client: TeamAPI, remote: TeamInfo, current: UUID) async throws -> [TeamBootstrap
        .DeviceTask]
    {
        let initial: TeamBootstrap = try await client.read("bootstrap")
        guard initial.version == 2, initial.serverId == remote.serverId, current == generation else {
            throw TeamError.protocolMismatch
        }
        let same = projectCache.serverId == initial.serverId
        if same {
            saveCurrentView()
        } else {
            if !projectCache.serverId.isEmpty {
                resetProjects()
                defaults.removeObject(forKey: Key.shown)
                defaults.removeObject(forKey: Key.pending)
            }
            projectCache = ProjectCache(
                serverId: initial.serverId, sessions: [:], pages: [:], cursor: initial.cursor)
        }
        projectRequests = projectRequests.filter { $0.value.serverId == initial.serverId }
        workspace.serverID = initial.serverId
        workspace.projects = initial.projects
        let known = Set(initial.projects.map(\.id))
        projectCache.sessions = projectCache.sessions.filter { known.contains($0.key) }
        projectRequests = projectRequests.filter { known.contains($0.value.projectId) }
        try persistRequests()
        projectCache.pages.removeAll()
        items = []
        next = nil
        accessGeneration = UUID()
        cursor = same && projectCache.cursor <= initial.cursor ? projectCache.cursor : initial.cursor
        let selected =
            initial.projects.first { $0.id == projectCache.projectId }
            ?? initial.projects.first { !$0.archived } ?? initial.projects.first
        if let selected { restoreView(selected.id) }
        try await loadCatalog(client, current: current)
        try await loadSelectedProject(client, current: current)
        cache()
        return initial.deviceTasks ?? []
    }

    func loadCatalog(_ client: TeamAPI, current: UUID) async throws {
        let marker = accessGeneration
        async let templates: [TeamTemplate] = client.read("team-templates")
        async let assets: [TeamAsset] = client.read("assets")
        let results = try await (templates, assets)
        guard current == generation, marker == accessGeneration else { return }
        workspace.templates = results.0
        workspace.assets = results.1
    }

    func loadSelectedProject(_ client: TeamAPI, current: UUID) async throws {
        guard let pid = workspace.projectID else { return }
        async let details: Void = loadDetails(client, project: pid, current: current)
        async let page: Void = loadProjectPage(client, project: pid, current: current)
        _ = try await (details, page)
    }

    func loadDetails(_ client: TeamAPI, project pid: String, current: UUID) async throws {
        let marker = UUID()
        detailGeneration = marker
        let details: ProjectDetails = try await client.read("projects/\(pid)")
        guard current == generation, pid == workspace.projectID, marker == detailGeneration,
            details.id == pid, details.version >= (workspace.details?.version ?? 0)
        else { return }
        workspace.details = details
    }

    func loadProjectPage(_ client: TeamAPI, project pid: String, current: UUID, before: Int? = nil) async throws {
        let access = accessGeneration
        let marker = viewGeneration
        let page = try await client.page(pid, before: before)
        var combined = page.items
        if before == nil {
            var nextActive = page.next
            while let number = nextActive {
                let active = try await client.page(pid, before: number, active: true)
                combined.append(contentsOf: active.items)
                nextActive = active.next
            }
            if let selected = selection, !combined.contains(where: { $0.id == selected }),
                current == generation, pid == workspace.projectID, marker == viewGeneration,
                let chosen: TeamTask = try? await client.read("projects/\(pid)/tasks/\(selected)"),
                chosen.projectId == pid, chosen.id == selected
            {
                combined.append(chosen)
            }
        }
        guard current == generation, pid == workspace.projectID, access == accessGeneration,
            viewGeneration == marker, !Task.isCancelled
        else { return }
        for task in combined { merge(task) }
        next = page.next
        cache()
    }

    func refreshIndex(_ client: TeamAPI, current: UUID) async throws {
        let marker = UUID()
        indexGeneration = marker
        let index: TeamBootstrap = try await client.read("bootstrap")
        guard current == generation else { return }
        guard index.serverId == workspace.serverID && index.version == 2 else { throw TeamError.changed }
        guard indexGeneration == marker else { return }
        workspace.projects = index.projects
        let authorized = Set(index.projects.map(\.id))
        projectCache.sessions = projectCache.sessions.filter { authorized.contains($0.key) }
        projectCache.pages = projectCache.pages.filter { authorized.contains($0.key) }
        if let pid = workspace.projectID, project == nil {
            projectCache.sessions.removeValue(forKey: pid)
            projectCache.pages.removeValue(forKey: pid)
            workspace.projectID = nil
            workspace.teamID = nil
            workspace.details = nil
            draft = ""
            taskAssets = []
            selection = nil
            items = []
            composing = false
            if let nextProject = index.projects.first { selectProject(nextProject.id) }
        } else if activeTeam == nil {
            if let first = project?.enabledTeams.first {
                selectTeam(first.id)
            } else {
                workspace.teamID = nil
                taskAssets = []
                draft = ""
            }
        }
    }

    func syncProjects(_ client: TeamAPI, current: UUID, clear pid: String? = nil, invalidate: Bool = false)
        async throws
    {
        if invalidate {
            accessGeneration = UUID()
            voiceContext = UUID()
            if let pid { projectCache.pages.removeValue(forKey: pid) } else { projectCache.pages.removeAll() }
            if pid == nil || pid == workspace.projectID {
                items = []
                next = nil
                taskAssets = []
                workspace.details = nil
            }
        }
        try await refreshIndex(client, current: current)
        guard current == generation else { return }
        try await loadCatalog(client, current: current)
        if pid == nil || pid == workspace.projectID {
            if invalidate {
                try await loadSelectedProject(client, current: current)
            } else if let id = workspace.projectID {
                try await loadDetails(client, project: id, current: current)
            }
        }
        cache()
    }

    func receiveProject(_ event: ProjectEvent, client: TeamAPI, current: UUID) async throws {
        guard generation == current, event.id > cursor else { return }
        if let tid = event.taskId, let pid = event.projectId, let team = event.teamId, let seq = event.seq {
            let access = accessGeneration
            let existing = taskAnywhere(tid)
            if let existing, existing.projectId != pid || existing.teamId != team { throw TeamError.invalidEvent }
            if seq > (existing?.seq ?? -1) {
                if event.event.type == "TEXT_MESSAGE_CONTENT", let delta = event.event.delta,
                    var task = existing, task.seq + 1 == seq
                {
                    task.output += delta
                    task.updatedAt = event.time
                    task.seq = seq
                    merge(task)
                } else if workspace.projectID == pid || existing != nil || event.status == "awaiting_device" {
                    let task: TeamTask = try await client.read("projects/\(pid)/tasks/\(tid)")
                    guard current == generation else { return }
                    guard task.projectId == pid, task.teamId == team, task.id == tid else {
                        throw TeamError.invalidEvent
                    }
                    if access == accessGeneration {
                        merge(task)
                        if task.status == "awaiting_device" { try await handleTool(task, client, current) }
                    }
                }
            }
            if ["RUN_STARTED", "RUN_FINISHED", "RUN_ERROR"].contains(event.event.type)
                || event.event.name == "task.status"
            {
                try await refreshIndex(client, current: current)
            }
        } else {
            guard event.taskId == nil else { throw TeamError.invalidEvent }
            try await syncProjects(
                client, current: current, clear: event.projectId, invalidate: event.event.name == "access.changed"
            )
        }
        guard generation == current else { return }
        cursor = event.id
        cache()
    }
}

@MainActor
extension TeamHub {
    private func persistRequests() throws {
        if projectRequests.isEmpty {
            defaults.removeObject(forKey: Key.projectRequests)
        } else {
            let data = try JSONEncoder().encode(projectRequests)
            defaults.set(try keys.encrypt(String(decoding: data, as: UTF8.self)), forKey: Key.projectRequests)
        }
    }

    func submitProject(
        _ client: TeamAPI, team: ProjectTeam, prompt: String, source: String, assets: [TeamTaskAsset],
        handoff: DraftReference? = nil
    ) async throws -> String {
        guard let server = workspace.serverID, let pid = project?.id, team.projectId == pid else {
            throw TeamError.changed
        }
        let request = ProjectRequest(
            teamId: team.id, source: source, prompt: prompt,
            assets: assets.sorted { $0.bindingId < $1.bindingId }, handoff: handoff)
        // A second request to this same team must not displace the first
        // request's retry key while its acknowledgement is missing.
        let outstanding = projectRequests.first {
            $0.value.serverId == server && $0.value.projectId == pid && $0.value.request == request
        }
        let key = outstanding?.key ?? UUID().uuidString
        let pending =
            outstanding?.value
            ?? PendingProjectRequest(key: key, serverId: server, projectId: pid, request: request)
        projectRequests[key] = pending
        try persistRequests()
        let current = generation
        let access = accessGeneration
        let task: TeamTask
        do {
            task = try await client.write("projects/\(pid)/tasks", body: request, key: pending.key)
        } catch {
            if current == generation, case TeamError.http(let code) = error,
                [400, 401, 403, 404, 409, 422].contains(code)
            {
                projectRequests.removeValue(forKey: key)
                try persistRequests()
            }
            throw error
        }
        guard current == generation, task.projectId == pid, task.teamId == team.id else {
            throw TeamError.changed
        }
        projectRequests.removeValue(forKey: key)
        try persistRequests()
        if access == accessGeneration { merge(task) }
        if pid == workspace.projectID && team.id == workspace.teamID {
            selection = task.id
            section = .tasks
            taskAssets = []
            error = nil
        }
        cache()
        return task.id
    }

    func projectAction(_ task: TeamTask, pid: String, approve: Bool? = nil, operation: TeamOperation? = nil) async
    {
        guard online, let api, pid == task.projectId, workspace.projectID == pid else { return }
        let current = generation
        let access = accessGeneration
        do {
            let result: TeamTask
            if let op = operation, task.operations?.contains(where: { $0.id == op.id }) == true {
                let decision = approve.map { $0 ? "approve" : "reject" } ?? "revoke"
                let body = ["taskId": task.id, "digest": op.digest, "decision": decision]
                result = try await api.write("projects/\(pid)/approvals/\(op.id)/decisions", body: body)
            } else if let version = task.artifact, approve != nil || task.status == "approved" {
                let decision = approve.map { $0 ? "approve" : "reject" } ?? "revoke"
                let body = [
                    "taskId": task.id, "digest": version.digest, "commit": version.commit,
                    "environment": version.environment, "decision": decision,
                ]
                result = try await api.write(
                    "projects/\(pid)/approvals/\(version.approvalId)/decisions", body: body)
            } else if approve == nil && operation == nil {
                result = try await api.write("projects/\(pid)/tasks/\(task.id)/cancel", body: [String: String]())
            } else {
                throw TeamError.changed
            }
            guard generation == current, access == accessGeneration, result.projectId == pid,
                result.teamId == task.teamId, result.id == task.id
            else { return }
            merge(result)
            if pid == workspace.projectID { error = nil }
            cache()
        } catch {
            if generation == current && workspace.projectID == pid { self.error = describe(error) }
        }
    }

    func mutate<Body: Encodable & Sendable>(_ path: String, method: String = "POST", body: Body) async throws
        -> String?
    {
        guard let api, supportsProjects, online, !workspace.editing else { throw TeamError.disconnected }
        let current = generation
        workspace.editing = true
        defer { if generation == current { workspace.editing = false } }
        let result: ProjectWrite.Response
        do {
            result = try await api.write(path, method: method, body: body)
        } catch {
            if current == generation, error as? TeamError == .http(409) {
                try? await syncProjects(api, current: current)
            }
            throw error
        }
        guard current == generation else { throw TeamError.changed }
        try await syncProjects(api, current: current)
        guard generation == current else { throw TeamError.changed }
        return result.id
    }

    func checkImpact<Body: Encodable & Sendable>(_ path: String, body: Body) async throws -> PolicyImpact {
        guard let api, online else { throw TeamError.disconnected }
        let current = generation
        let result: PolicyImpact = try await api.write(path + "/preview", body: body)
        guard current == generation else { throw TeamError.changed }
        return result
    }

    func deliverable(_ task: TeamTask, operationID: String) async throws -> ProjectDeliverable {
        guard let api, online, let pid = workspace.projectID, task.projectId == pid else {
            throw TeamError.changed
        }
        let current = generation
        let access = accessGeneration
        let output: ProjectDeliverable = try await api.read(
            "projects/\(pid)/tasks/\(task.id)/drafts/\(operationID)")
        guard current == generation, access == accessGeneration, workspace.projectID == pid else {
            throw TeamError.changed
        }
        return output
    }

    func permitted(_ team: ProjectTeam) async throws -> [GrantedAsset] {
        guard online, let api, team.projectId == workspace.projectID, !team.legacy else { return [] }
        let current = generation
        let access = accessGeneration
        let result: [GrantedAsset] = try await api.read(
            "projects/\(team.projectId)/teams/\(team.id)/effective-assets")
        guard current == generation, access == accessGeneration, team.projectId == workspace.projectID else {
            throw TeamError.changed
        }
        return result
    }
}
