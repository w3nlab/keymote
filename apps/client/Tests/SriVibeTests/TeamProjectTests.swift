import Foundation
import SwiftUI
import Testing

@testable import SriVibe

@MainActor
private func eventually(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(40))
    }
    Issue.record("Timed out: \(label)")
    throw TeamError.disconnected
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYMOTE_PROJECT_TEST_URL"] != nil))
func teamDemoLoopback() async throws {
    let env = ProcessInfo.processInfo.environment
    let address = try #require(env["KEYMOTE_PROJECT_TEST_URL"])
    let token = try #require(env["KEYMOTE_PROJECT_TEST_TOKEN"])
    let suite = "team-demo-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hub = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { hub.stop() }
    try #require(await hub.configure(address: address, token: token))
    try await eventually("demo") { hub.online && hub.workspace.details?.bindings.count == 4 }
    let project = try #require(hub.project)
    #expect(project.name == "demo" && !project.legacy && project.total == 0)
    #expect(project.enabledTeams.map(\.name) == ["开发团队", "运营团队", "运维团队"])
    #expect(project.teams.allSatisfy { !$0.legacy && $0.model == "offline" })
    let dev = try #require(hub.activeTeam)
    #expect(dev.name == "开发团队" && dev.workflow == "rehearsal")
    let assets = try await hub.permitted(dev)
    let repo = try #require(assets.first { $0.kind == "repository" })
    #expect(repo.adapter == "sample" && repo.scope == "index.html" && repo.actions == ["code.read", "code.write"])
    #expect(repo.permission(for: "code.write", writingCode: true)?.roleName == "开发工程师")
    let editor = try #require(project.teams.first { $0.name == "运营团队" })
    let editorial = try await hub.permitted(editor)
    #expect(Set(editorial.map(\.kind)) == Set(["document", "report"]))
    let report = try #require(editorial.first { $0.kind == "report" })
    #expect(!report.permissions.isEmpty && report.permissions.allSatisfy { $0.approval })
    if let output = env["KEYMOTE_PROJECT_RENDER"] {
        hub.section = .assets
        try await renderTeam(hub, path: output + "-assets.png", dark: false)
        try await renderSheet(
            TeamTaskComposer(hub: hub, chinese: true, onSubmitted: {}), path: output + "-composer.png")
    }
    let id = try await hub.submit(
        "在版本页显示构建版本 1.0", assets: [TeamTaskAsset(bindingId: repo.id, actions: repo.actions)])
    try await eventually("candidate approval") { hub.approvals.contains { $0.id == id && $0.artifact != nil } }
    let job = try #require(hub.taskAnywhere(id))
    #expect(job.mode == "rehearsal" && job.diff?.contains("Build version: 1.0") == true)
    await hub.projectAction(job, pid: project.id, approve: true)
    try await eventually("isolated deployment") { hub.taskAnywhere(id)?.status == "succeeded" }
    hub.selectTeam(editor.id)
    let review = try await hub.submit(
        "汇总本周数据", assets: [TeamTaskAsset(bindingId: report.id, actions: ["report.read"])])
    try await eventually("report approval") { hub.approvals.contains { $0.id == review } }
    let pending = try #require(hub.taskAnywhere(review))
    let operation = try #require(pending.operations?.first)
    await hub.projectAction(pending, pid: project.id, approve: true, operation: operation)
    try await eventually("report read") { hub.taskAnywhere(review)?.status == "succeeded" }
    #expect(hub.taskAnywhere(review)?.operations?.first?.state == "consumed")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYMOTE_PROJECT_TEST_URL"] != nil))
func teamProjectLoopback() async throws {
    let env = ProcessInfo.processInfo.environment
    let address = try #require(env["KEYMOTE_PROJECT_TEST_URL"])
    let token = try #require(env["KEYMOTE_PROJECT_TEST_TOKEN"])
    let suite = "team-projects-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hub = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { hub.stop() }
    try #require(await hub.configure(address: address, token: token))
    try await eventually("connection") { hub.online }
    try #require(hub.project?.name == "既有项目" && hub.activeTeam?.legacy == true)
    let stream = hub.generation
    let a = try #require(
        try await hub.mutate("projects", body: ProjectWrite.Project(name: "电商系统", description: "网上商城")))
    let b = try #require(
        try await hub.mutate("projects", body: ProjectWrite.Project(name: "品牌运营", description: "渠道复盘")))
    try await eventually("projects") { hub.workspace.projects.count == 3 }
    hub.selectProject(a)
    try await eventually("empty project") { hub.workspace.details?.id == a }
    #expect(hub.activeTeam == nil)
    if let output = env["KEYMOTE_PROJECT_RENDER"] {
        try await renderTeam(hub, path: output + "-empty.png", dark: false, width: 734)
    }
    let develop = try #require(hub.workspace.templates.first { $0.name == "全栈开发" })
    let content = try #require(hub.workspace.templates.first { $0.name == "内容运营" })
    let ops = try #require(hub.workspace.templates.first { $0.name == "系统运维" })
    func createTeam(_ project: String, _ name: String, _ template: TeamTemplate) async throws -> String {
        let result = try await hub.mutate(
            "projects/\(project)/teams",
            body:
                ProjectWrite.Team(name: name, templateId: template.id, templateVersion: template.version))
        return try #require(result)
    }
    let devID = try await createTeam(a, "开发团队", develop)
    let opsID = try await createTeam(a, "运营团队", content)
    let maintenance = try await createTeam(a, "运维团队", ops)
    let brand = try await createTeam(b, "内容团队", content)
    try await eventually("instances") { hub.project?.teams.count == 3 }
    let dev = try #require(hub.project?.teams.first { $0.id == devID })
    let editor = try #require(hub.project?.teams.first { $0.id == opsID })
    let path = "projects/\(a)"
    func attach(
        _ name: String, _ kind: String, _ adapter: String, _ scope: String, _ actions: [String],
        _ gated: [String] = []
    ) async throws -> String {
        let assetID = try #require(
            try await hub.mutate(
                "assets",
                body: ProjectWrite.Asset(
                    name: name, kind: kind, adapter: adapter, content: adapter == "inline" ? "本周访问量 2468" : nil)))
        return try #require(
            try await hub.mutate(
                path + "/assets",
                body: ProjectWrite.Binding(
                    assetId: assetID, scope: scope, allowedActions: actions, approvalActions: gated)))
    }
    let report = try await attach("经营报表", "report", "inline", "脱敏数据视图", ["report.read"], ["report.read"])
    let contentID = try await attach("商品素材", "document", "inline", "商品文案", ["document.read", "document.write"])
    let code = try await attach("商城源码", "repository", "sample", "index.html", ["code.read", "code.write"])
    let server = try await attach("线上服务器", "server", "simulation", "VPS-01 · /srv/shop", ["server.check"])
    let api = try #require(hub.api)
    let details: ProjectDetails = try await api.read(path)
    let admin = try #require(hub.project?.teams.first { $0.id == maintenance })
    func grant(_ asset: String, _ team: ProjectTeam, _ allow: [String], deny: [String] = []) -> TeamGrant {
        let roles = team.roles.compactMap { r in
            r.id.map {
                RolePolicy(roleId: $0, allow: allow, deny: [], approval: [])
            }
        }
        return TeamGrant(bindingId: asset, teamId: team.id, allow: allow, deny: deny, approval: [], roles: roles)
    }
    let grants = ProjectWrite.Grants(
        expectedVersion: details.version,
        grants: [
            grant(report, editor, ["report.read"]),
            grant(contentID, editor, ["document.read", "document.write"]),
            grant(contentID, dev, ["document.read"]), grant(code, dev, ["code.read", "code.write"]),
            grant(code, editor, [], deny: ["code.read", "code.write"]),
            grant(server, admin, ["server.check"]), grant(server, dev, [], deny: ["server.check"]),
            grant(server, editor, [], deny: ["server.check"]),
        ])
    let impact = try await hub.checkImpact(path + "/grants", body: grants)
    #expect(impact.affected.isEmpty && impact.changes?.count == 8)
    _ = try await hub.mutate(path + "/grants", method: "PUT", body: grants)
    try await eventually("grants") { hub.workspace.details?.grants.count == 8 }
    let available = try await hub.permitted(editor)
    #expect(Set(available.map(\.id)) == Set([report, contentID]))
    let fresh = try #require(hub.workspace.details)
    let document = try #require(fresh.bindings.first { $0.id == contentID })
    var narrowed = GrantDraft(binding: document, team: editor, details: fresh)
    let reviewer = try #require(editor.roles.last?.id)
    narrowed.roleModes[reviewer, default: [:]]["document.read"] = .denied
    let preview = try await hub.checkImpact(
        path + "/grants", body: narrowed.payload(binding: document, team: editor))
    #expect(
        preview.changes?.first?.effective.contains { $0.roleId == reviewer && $0.action == "document.read" }
            == false)
    #expect(preview.changes?.first?.effective.contains { $0.action == "document.read" } == true)
    hub.selectTeam(opsID)
    hub.draft = "仅运营"
    hub.taskAssets = [TeamTaskAsset(bindingId: report, actions: ["report.read"])]
    hub.selectTeam(devID)
    #expect(hub.draft.isEmpty && hub.taskAssets.isEmpty)
    hub.draft = "仅开发"
    hub.selectTeam(opsID)
    #expect(hub.draft == "仅运营")
    let selected = [TeamTaskAsset(bindingId: report, actions: ["report.read"])]
    await #expect(throws: TeamError.http(503)) { try await hub.submit("汇总本周经营指标", assets: selected) }
    try await eventually("committed task despite lost acknowledgement") { hub.approvals.count == 1 }
    let firstID = try #require(hub.approvals.first?.id)
    let sameTeam = try await hub.submit("起草明天的检查清单")
    try await eventually("independent request on same team") {
        hub.taskAnywhere(sameTeam)?.status == "succeeded" && hub.projectRequests.count == 1
    }
    hub.taskSearch = "指标"
    hub.selection = firstID
    hub.selectProject(b)
    #expect(hub.activeTeam?.id == brand && hub.draft.isEmpty && hub.items.isEmpty && hub.taskSearch.isEmpty)
    hub.draft = "仅品牌"
    let secondID = try await hub.submit("品牌活动复盘")
    try await eventually("no-code result") {
        hub.items.contains { $0.id == secondID && $0.status == "succeeded" }
    }
    #expect(!hub.items.contains { $0.id == firstID })
    #expect(hub.workspace.projects.first { $0.id == a }?.pending == 1)
    hub.selectProject(a)
    try await eventually("return to project") { hub.workspace.details?.id == a && hub.approvals.count == 1 }
    #expect(hub.selection == firstID && hub.draft == "仅运营" && hub.taskSearch == "指标")
    #expect(hub.generation == stream && hub.online)
    if let output = env["KEYMOTE_PROJECT_RENDER"] {
        for section in [
            TeamHub.Section.assets, .teams, .project, .approvals, .overview, .tasks, .library, .templates,
            .settings,
        ] {
            hub.section = section
            try await renderTeam(hub, path: output + "-\(section).png", dark: false)
            try await renderTeam(hub, path: output + "-\(section)-en.png", chinese: false)
        }
        try await renderSheet(
            TeamTaskComposer(hub: hub, chinese: true, onSubmitted: {}), path: output + "-composer.png")
        for panel in [
            ProjectPanel.grant(document, editor), .preview(editor), .asset(nil), .binding(document, nil),
            .editTeam(dev), .team(nil), .project(nil),
        ] {
            try await renderSheet(
                ProjectPanelView(hub: hub, chinese: true, panel: panel), path: output + "-" + panel.id + ".png")
        }
        hub.section = .assets
        try await renderTeam(hub, path: output + "-compact.png", chinese: false, width: 734)
        hub.selectProject(b)
        try await eventually("brand view") { hub.workspace.details?.id == b }
        hub.section = .overview
        try await renderTeam(hub, path: output + "-brand.png", dark: false, width: 734)
        hub.selectProject(a)
        try await eventually("return to A") { hub.workspace.details?.id == a && hub.approvals.count == 1 }
    }
    hub.stop()
    try await Task.sleep(for: .milliseconds(150))
    let restored = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { restored.disable() }
    restored.start()
    try await eventually("recovery") { restored.online && restored.approvals.count == 1 }
    #expect(restored.project?.id == a && restored.activeTeam?.id == opsID && restored.draft == "仅运营")
    let original = try await restored.submit("汇总本周经营指标", assets: selected)
    #expect(original == firstID && restored.items.count == 2)
    let pending = try #require(restored.approvals.first)
    let op = try #require(pending.operations?.first)
    await restored.projectAction(pending, pid: a, approve: true, operation: op)
    try await eventually("approval consumed") { restored.taskAnywhere(firstID)?.status == "succeeded" }
    #expect(restored.taskAnywhere(firstID)?.operations?.first?.state == "consumed")
    restored.selectProject(b)
    try await eventually("second project restored") { restored.items.first?.id == secondID }
    #expect(restored.draft == "仅品牌")
    #expect(defaults.string(forKey: "team.cache")?.contains("仅品牌") != true)
    #expect(defaults.object(forKey: "team.projectRequests") == nil)
    try await submitTeamFromTestRemote(restored, switchTo: a)
    restored.routeReview = nil
    restored.composing = false
    for command in ["让团队整理会议", "让未知项目的运营团队写周报", "让电商系统的运营团队整理本周经营报表"] {
        _ = await restored.route(command, source: "voice")
        let review = try #require(restored.routeReview)
        if command.contains("未知项目") { #expect(review.projectID == nil && review.teamID == nil) }
        if command.contains("经营报表") { #expect(review.projectID == a && review.teamID == opsID) }
        #expect(restored.composing)
        restored.routeReview = nil
        restored.composing = false
    }
    #expect(restored.workspace.projects.first { $0.id == a }?.total == 2)
    let feedback = try #require(await restored.route("让品牌运营的内容团队整理活动计划", source: "voice"))
    #expect(feedback.contains("品牌运营 / 内容团队") && restored.project?.id == b && restored.activeTeam?.id == brand)
    let voiceID = try #require(restored.selection)
    try await eventually("scoped voice task") { restored.taskAnywhere(voiceID)?.status == "succeeded" }
    #expect(restored.taskAnywhere(voiceID)?.source == "voice")
    #expect(restored.draft == "仅品牌")
    restored.open(firstID)
    #expect(restored.project?.id == a && restored.selection == firstID && restored.draft == "仅运营")
    let draftID = try await restored.submit(
        "准备交接的文档", assets: [TeamTaskAsset(bindingId: contentID, actions: ["document.read", "document.write"])])
    try await eventually("draft written") { restored.taskAnywhere(draftID)?.status == "succeeded" }
    let source = try #require(restored.taskAnywhere(draftID))
    let receipt = try #require(source.toolReceipts?.first { $0.result == "draft" })
    let draft = try await restored.deliverable(source, operationID: receipt.id)
    #expect(draft.recipients.map(\.id) == [devID])
    restored.selectTeam(devID)
    let reference = DraftReference(taskId: draftID, operationId: receipt.id, digest: draft.digest)
    let handed = try await restored.submit("复核成品", handoff: reference)
    try await eventually("handoff") { restored.taskAnywhere(handed)?.status == "succeeded" }
    #expect(restored.taskAnywhere(handed)?.handoff == reference)
    #expect(restored.draft == "仅开发")
    let active = try #require(restored.workspace.details)
    let withdrawn = ProjectWrite.Grants(expectedVersion: active.version, grants: [grant(contentID, editor, [])])
    _ = try await restored.mutate(path + "/grants", method: "PUT", body: withdrawn)
    try await eventually("withdrawn source and draft") {
        restored.taskAnywhere(handed)?.restricted == true && restored.taskAnywhere(draftID)?.restricted == true
    }
    #expect(restored.taskAnywhere(handed)?.output == "")
    #expect(restored.taskAnywhere(draftID)?.toolReceipts == nil)
    // Close the stream, then write to both projects while the Mac is disconnected.
    let remote = try #require(restored.api)
    let beforeGap = restored.cursor
    let _: ProjectWrite.Response = try await remote.write("fixture/drop", body: [String: String]())
    try await eventually("dropped SSE") { restored.connection == .retrying }
    let offlineA: TeamTask = try await remote.write(
        path + "/tasks", body: ProjectRequest(teamId: devID, source: "mac", prompt: "断线期间的开发任务", assets: []),
        key: "same-key")
    let offlineB: TeamTask = try await remote.write(
        "projects/\(b)/tasks",
        body: ProjectRequest(teamId: brand, source: "mac", prompt: "断线期间的运营任务", assets: []), key: "same-key")
    try await eventually("SSE replay") {
        restored.online && restored.cursor > beforeGap
            && restored.taskAnywhere(offlineA.id)?.status == "succeeded"
            && restored.workspace.projects.first { $0.id == b }?.total == 3
    }
    #expect(restored.draft == "仅开发" && restored.activeTeam?.id == devID)
    for _ in 0..<4 {
        restored.selectProject(b)
        restored.selectProject(a)
    }
    restored.selectProject(b)
    try await eventually("background task restored") {
        restored.items.contains { $0.id == offlineB.id && $0.status == "succeeded" }
    }
    #expect(!restored.items.contains { $0.id == offlineA.id } && restored.draft == "仅品牌")
    if let output = env["KEYMOTE_PROJECT_RENDER"] {
        let longName = String(repeating: "品牌运营与渠道数据复盘", count: 5)
        let uid = try #require(
            try await restored.mutate("projects", body: ProjectWrite.Project(name: longName, description: "")))
        restored.selectProject(uid)
        for n in 1...4 {
            _ = try await restored.mutate(
                "projects/\(uid)/teams",
                body: ProjectWrite.Team(
                    name: longName + String(n), templateId: content.id, templateVersion: content.version))
        }
        let item = try #require(restored.workspace.assets.first { $0.kind == "document" })
        _ = try await restored.mutate(
            "projects/\(uid)/assets",
            body: ProjectWrite.Binding(assetId: item.id, scope: "活动方案", allowedActions: ["document.read"]))
        try await eventually("long labels") {
            restored.workspace.details?.bindings.count == 1 && restored.project?.teams.count == 4
        }
        restored.section = .assets
        try await renderTeam(restored, path: output + "-long.png", chinese: false, width: 734)
    }
}

@MainActor private func renderSheet<V: View>(_ root: V, path: String) async throws {
    let view = NSHostingView(rootView: root.background(Color(nsColor: .textBackgroundColor)))
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(250))
    let size = view.fittingSize
    #expect(size.width <= 730 && size.height <= 620)
    window.setContentSize(size)
    try await capture(view, path: path)
}

@Test func teamIntentProjectSyntax() {
    #expect(TeamIntent.parse("让电商系统的运营团队整理活动计划") == .scoped(project: "电商系统", team: "运营团队", prompt: "整理活动计划"))
    #expect(
        TeamIntent.parse("Ask Brand / Writers to draft a plan")
            == .scoped(project: "Brand", team: "Writers", prompt: "draft a plan"))
    #expect(TeamIntent.parse("让团队，开个会") == .scoped(project: nil, team: nil, prompt: "开个会"))
    #expect(TeamIntent.parse("帮我问问团队") == nil)
    #expect(TeamIntent.parse("Ask someone to plan") == nil)
}

@Test func projectContractExamplesDecode() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "docs/contracts/v2")
    func read<T: Decodable>(_ filename: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appending(path: filename + ".json")))
    }
    let bootstrap: TeamBootstrap = try read("bootstrap")
    let details: ProjectDetails = try read("project")
    let effective: [GrantedAsset] = try read("effective-assets")
    let create: ProjectRequest = try read("create-task")
    let pending: TeamTask = try read("awaiting-operation")
    let restricted: TeamTask = try read("restricted")
    let impact: PolicyImpact = try read("revoke-preview")
    #expect(bootstrap.projects.contains { $0.id == details.id })
    #expect(effective.first?.permissions.first?.approval == true)
    #expect(create.teamId == pending.teamId && pending.projectId == details.id)
    #expect(pending.operations?.first?.bindingId == create.assets.first?.bindingId)
    #expect(impact.affected.first?.taskId == restricted.id && restricted.restricted == true)
    #expect(impact.accessChanges?.first?.before.first?.roleName == effective.first?.permissions.first?.roleName)
    #expect(impact.accessChanges?.first?.after.isEmpty == true)
    #expect(impact.changes?.first?.after?.deny == ["report.read"])
    let stream = try Data(contentsOf: root.appending(path: "interleaved.sse"))
    var parser = TeamEventParser()
    var events = [ProjectEvent]()
    for byte in stream {
        if let raw = try parser.feed(byte) {
            events.append(try JSONDecoder().decode(ProjectEvent.self, from: raw))
        }
    }
    #expect(events.map(\.id) == events.map(\.id).sorted())
    #expect(Set(events.compactMap(\.projectId)).count == 2)
    #expect((events.first?.id ?? 0) > bootstrap.cursor)
}

@Test func codeChangesNeedOneRoleWithBothPermissions() {
    let reviewer = GrantedAsset.Permission(
        roleId: "review", roleName: "审核", action: "code.read", approval: false)
    let reader = GrantedAsset.Permission(
        roleId: "dev", roleName: "开发", action: "code.read", approval: true)
    let writer = GrantedAsset.Permission(
        roleId: "dev", roleName: "开发", action: "code.write", approval: false)
    func repository(_ permissions: [GrantedAsset.Permission]) -> GrantedAsset {
        GrantedAsset(
            id: "bind", name: "Test", kind: "repository", adapter: "git", scope: "example.txt",
            permissions: permissions)
    }
    let split = repository([reviewer, writer])
    #expect(split.permission(for: "code.write", writingCode: true) == nil)
    let shared = repository([reviewer, reader, writer])
    #expect(shared.permission(for: "code.read", writingCode: true)?.approval == true)
    #expect(shared.permission(for: "code.read", writingCode: false)?.roleId == "review")
    #expect(shared.permission(for: "code.write", writingCode: true)?.roleId == "dev")
}
