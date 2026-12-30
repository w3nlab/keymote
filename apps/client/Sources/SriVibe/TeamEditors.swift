import SwiftUI

struct RoleEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let team: ProjectTeam?
    let template: TeamTemplate?
    @State private var name = ""
    @State private var roles: [ProjectRole] = []
    @State private var workflow = "plan"
    @State private var model = "server"
    @State private var enabled = true
    @State private var upgrade = false

    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var latest: TeamTemplate? { hub.workspace.templates.first { $0.id == team?.templateId } }
    private var title: String {
        if team != nil { return l("团队配置", "Team settings") }
        if template != nil { return l("发布模板新版本", "Publish a new version") }
        return l("新建团队模板", "New team template")
    }
    private var path: String {
        if let team { return "projects/\(team.projectId)/teams/\(team.id)" }
        if let template { return "team-templates/\(template.id)/versions" }
        return "team-templates"
    }
    private var payload: ProjectWrite.Definition {
        if upgrade {
            return ProjectWrite.Definition(expectedVersion: team?.version, templateVersion: latest?.version)
        }
        return ProjectWrite.Definition(
            name: template == nil ? name : nil, workflow: workflow, model: model, roles: roles,
            expectedVersion: team?.version ?? template?.version, enabled: team == nil ? nil : enabled)
    }
    private var valid: Bool {
        !name.projectTrimmed.isEmpty && name.count <= 64 && !roles.isEmpty
            && roles.allSatisfy {
                !$0.name.projectTrimmed.isEmpty && $0.name.count <= 64 && $0.instructions.count <= 1000
            }
            && Set(roles.map { $0.name.projectTrimmed.lowercased() }).count == roles.count
    }

    private var preview: (@MainActor () async throws -> PolicyImpact)? {
        guard team != nil else { return nil }
        return { try await hub.checkImpact(path, body: payload) }
    }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese, title: title, disabled: !valid && !upgrade, height: 516, review: preview,
            save: {
                _ = try await hub.mutate(path, method: team != nil ? "PATCH" : "POST", body: payload)
            }
        ) {
            if let team, let latest, latest.version > (team.templateVersion ?? 0) {
                SettingsSwitch(
                    title: l("采用模板 v\(latest.version)", "Adopt template v\(latest.version)"),
                    detail: l(
                        "更新角色与流程。新增和替换的角色需要单独授权。",
                        "Update roles and workflow. New or replaced roles need new grants."), isOn: $upgrade)
                if upgrade {
                    Text(l("当前", "Current") + " · " + team.roles.map(\.name).joined(separator: " / "))
                        .settingsNote()
                    Text(
                        "v\(latest.version) · " + l.title(latest.workflow) + " · "
                            + latest.roles.map(\.name).joined(separator: " / ")
                    ).notice()
                }
            }
            if !upgrade {
                if template == nil {
                    ProjectField(
                        title: team == nil ? l("模板名称", "Template name") : l("团队名称", "Team name"), text: $name)
                } else if let template {
                    Text(template.name + " · v\(template.version) → v\(template.version+1)").fontWeight(.medium)
                }
                if team != nil {
                    SettingsSwitch(
                        title: l("启用团队", "Enable team"),
                        detail: l("停用后须重新分配资产权限。", "Disabling clears assigned asset permissions."), isOn: $enabled
                    )
                }
                SettingsRow(title: l("工作流", "Workflow")) {
                    SettingsSelector(
                        title: l("工作流", "Workflow"), selection: $workflow,
                        choices: ["plan", "coding", "rehearsal"], name: l.title)
                }
                SettingsRow(title: l("规划模型", "Model")) {
                    SettingsSelector(title: l("模型", "Model"), selection: $model, choices: ["server", "offline"]) {
                        key in
                        key == "server" ? l("服务端配置", "Server default") : l("离线联调", "Offline test")
                    }
                }
                SettingsSection(title: l("角色与职责", "Roles and responsibilities"), symbol: "person.2") {
                    ForEach(roles.indices, id: \.self) { index in
                        role(index)
                    }
                    Button {
                        roles.append(ProjectRole(name: "", instructions: "", tools: ["read"]))
                    } label: {
                        Label(l("添加角色", "Add role"), systemImage: "plus")
                    }.disabled(roles.count >= 8)
                }
                Text(
                    team != nil
                        ? l(
                            "新增角色默认无授权。工具仍受项目和团队权限限制。",
                            "New roles start without grants. Team and project limits apply.")
                        : l(
                            "模板不保存项目资料和授权。其他团队可选择采纳新版本。",
                            "Templates exclude notes and grants. Teams opt in to new versions.")
                ).settingsNote().notice()
            }
        }
        .onAppear {
            name = team?.name ?? template?.name ?? ""
            roles = team?.roles ?? template?.roles ?? [ProjectRole(name: "", instructions: "", tools: ["read"])]
            workflow = team?.workflow ?? template?.workflow ?? "plan"
            model = team?.model ?? template?.model ?? "server"
            enabled = team?.enabled ?? true
        }
    }

    private func role(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField(
                    l("角色名", "Role"),
                    text: Binding(
                        get: { roles.indices.contains(i) ? roles[i].name : "" },
                        set: {
                            if roles.indices.contains(i) { roles[i].name = $0 }
                        })
                ).textFieldStyle(.plain).padding(8).fieldBorder()
                ForEach(["read", "write"], id: \.self) { tool in
                    Toggle(
                        tool == "read" ? l("读取", "Read") : l("写入", "Write"),
                        isOn: Binding(
                            get: {
                                roles.indices.contains(i) && roles[i].tools.contains(tool)
                            },
                            set: { on in
                                guard roles.indices.contains(i) else { return }
                                roles[i].tools.removeAll { $0 == tool }
                                if on { roles[i].tools.append(tool) }
                            })
                    ).toggleStyle(.checkbox)
                }
                Button {
                    if roles.indices.contains(i) { roles.remove(at: i) }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(SettingsAction(kind: .icon)).disabled(roles.count == 1).accessibilityLabel(
                    l("移除角色", "Remove role"))
            }
            TextField(
                l("职责与交付要求", "Responsibilities and deliverables"),
                text: Binding(
                    get: {
                        roles.indices.contains(i) ? roles[i].instructions : ""
                    }, set: { if roles.indices.contains(i) { roles[i].instructions = $0 } }), axis: .vertical
            )
            .lineLimit(1...5).textFieldStyle(.plain).padding(8).fieldBorder()
        }
    }
}

struct NoteEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var title = ""
    @State private var text = ""
    @State private var tid = ""
    @State private var sources = Set<String>()
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        let teams = hub.project?.teams.filter { !$0.legacy } ?? []
        ProjectForm(
            hub: hub, chinese: chinese, title: l("添加工作资料", "Add working note"),
            disabled: title.projectTrimmed.isEmpty || text.projectTrimmed.isEmpty || text.count > 4000
                || sources.count > 8,
            height: 480,
            save: {
                guard let pid = hub.project?.id else { throw TeamError.changed }
                _ = try await hub.mutate(
                    "projects/\(pid)/knowledge",
                    body: ProjectWrite.Knowledge(
                        title: title, content: text, teamId: tid.isEmpty ? nil : tid, sources: sources.sorted()))
            }
        ) {
            SettingsRow(title: l("可见范围", "Visibility")) {
                SettingsSelector(title: l("团队", "Team"), selection: $tid, choices: [""] + teams.map(\.id)) { id in
                    teams.first { $0.id == id }?.name ?? l("整个项目", "Entire project")
                }
            }
            ProjectField(title: l("标题", "Title"), text: $title)
            ProjectField(title: l("工作资料", "Note"), text: $text, multiline: true)
            Text(
                l(
                    "只有同时获准读取全部来源且本次任务选中了它们的角色，才能获得资料。未标来源的资料按上方范围共享。",
                    "Roles must have read access to every selected source in this task. Notes without sources use the visibility above."
                )
            ).settingsNote()
            ForEach(hub.workspace.details?.bindings.filter { $0.available } ?? []) { binding in
                Toggle(
                    binding.name + " · " + binding.scope,
                    isOn: Binding(
                        get: { sources.contains(binding.id) },
                        set: { on in
                            if on { sources.insert(binding.id) } else { sources.remove(binding.id) }
                        })
                ).toggleStyle(.checkbox)
            }
        }
    }
}

struct ChannelEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let current: ProjectChannel?
    @State private var chat = ""
    @State private var topic = "0"
    @State private var tid = ""
    @State private var users = ""
    @State private var approvers = ""
    @State private var remove = false
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var teams: [ProjectTeam] { hub.project?.enabledTeams.filter { !$0.legacy } ?? [] }
    private func ids(_ raw: String) -> [String] { raw.split { ",，、 \n".contains($0) }.map(String.init) }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese, title: l("Telegram 群与话题", "Telegram routing"),
            disabled: (Int(chat) ?? 0) >= 0 || (Int(topic) ?? -1) < 0 || tid.isEmpty || ids(users).isEmpty,
            height: 515,
            save: {
                guard let pid = hub.project?.id, let number = Int(chat), let thread = Int(topic) else {
                    throw TeamError.changed
                }
                let doc = ProjectWrite.Channel(
                    chat: number, topic: thread, teamId: tid, users: ids(users), approvers: ids(approvers),
                    expectedVersion: current?.version ?? 0)
                _ = try await hub.mutate(
                    "projects/\(pid)/channels" + (remove ? "/remove" : ""), method: remove ? "POST" : "PUT",
                    body: doc)
            }
        ) {
            Text(
                l(
                    "仅保存路由，须在服务端配置允许的用户和审批人。变更路由会停止相关未完成的群任务。",
                    "Only updates routing. Users and approvers must be allowed on the server. Changes stop unfinished tasks from this chat."
                )
            ).settingsNote().notice()
            HStack {
                ProjectField(title: l("群 ID", "Chat ID"), text: $chat)
                ProjectField(title: l("话题 ID（无则为 0）", "Topic ID (0 if none)"), text: $topic)
            }.disabled(current != nil)
            SettingsRow(title: l("执行团队", "Team")) {
                SettingsSelector(title: l("团队", "Team"), selection: $tid, choices: teams.map(\.id)) { id in
                    teams.first { $0.id == id }?.name ?? ""
                }
            }
            ProjectField(title: l("成员 ID（逗号分隔）", "User IDs (comma-separated)"), text: $users)
            ProjectField(title: l("审批人 ID", "Approver IDs"), text: $approvers)
            if current != nil { SettingsSwitch(title: l("解除绑定", "Remove binding"), isOn: $remove) }
        }
        .onAppear {
            tid = current?.teamId ?? teams.first?.id ?? ""
            if let current {
                chat = String(current.chat)
                topic = String(current.topic)
                users = current.users.joined(separator: ",")
                approvers = current.approvers.joined(separator: ",")
            }
        }
    }
}

struct ProjectAuditView: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var rows = [ProjectAudit]()
    @State private var failure: String?
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        ProjectForm(hub: hub, chinese: chinese, title: l("最近 100 条审计记录", "Last 100 audit entries"), height: 500) {
            if let failure { Text(failure).settingsNote() }
            ForEach(rows) { row in
                let team = hub.project?.teams.first { $0.id == row.details.teamId }?.name
                let asset = hub.workspace.details?.bindings.first { $0.id == row.details.bindingId }?.name
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(row.action).fontWeight(.medium)
                        Spacer()
                        Text(teamTimestamp(row.time, chinese: chinese)).settingsNote()
                    }
                    Text(
                        [
                            row.actor, team, asset, row.details.operation,
                            row.details.taskId.map { "#" + $0.prefix(8) }, row.details.reason,
                        ]
                        .compactMap { $0 }.joined(separator: " · ")
                    ).settingsNote()
                }
            }
        }.task {
            guard let api = hub.api, let id = hub.project?.id else { return }
            do { rows = try await api.read("projects/\(id)/audit") } catch { failure = hub.describe(error) }
        }
    }
}

struct DraftHandoffEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let task: TeamTask
    let operationID: String
    @State private var draft: ProjectDeliverable?
    @State private var recipient = ""
    @State private var prompt = ""
    @State private var error: String?
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var target: ProjectDeliverable.Recipient? { draft?.recipients.first { $0.id == recipient } }

    private var submit: (@MainActor () async throws -> Void)? {
        guard let draft, !draft.recipients.isEmpty else { return nil }
        return {
            guard let target, task.projectId == hub.workspace.projectID else { throw TeamError.changed }
            let ref = DraftReference(taskId: task.id, operationId: operationID, digest: draft.digest)
            hub.selectTeam(target.id)
            guard hub.activeTeam?.id == target.id else { throw TeamError.changed }
            let id = try await hub.submit(prompt, handoff: ref)
            if hub.workspace.projectID == task.projectId { hub.open(id) }
        }
    }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese, title: l("文档草稿", "Document draft") + " · #" + task.shortID,
            action: l("交接并创建任务", "Hand off and create task"),
            disabled: target == nil || prompt.projectTrimmed.isEmpty || prompt.count > 8000 || hub.sending,
            height: 510, save: submit
        ) {
            if let error {
                Text(error).settingsNote().notice()
            } else if let draft {
                Text(draft.content).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
                Divider()
                if draft.recipients.isEmpty {
                    Text(
                        l(
                            "没有其他团队能读取此版本及其全部来源。如需共享，请另行审核并登记脱敏版本。",
                            "No other team can read this version and all its sources. Review and register a sanitized copy to share it."
                        )
                    ).settingsNote()
                } else {
                    SettingsRow(title: l("接收团队", "Recipient team")) {
                        SettingsSelector(
                            title: l("接收团队", "Recipient team"), selection: $recipient,
                            choices: [""] + draft.recipients.map(\.id)
                        ) { id in
                            draft.recipients.first { $0.id == id }?.name ?? l("请选择", "Choose team")
                        }
                    }
                    if target?.approval == true {
                        Label(
                            l("接收团队需要审批后才能使用草稿。", "The recipient needs approval before reading this draft."),
                            systemImage: "clock"
                        ).settingsNote()
                    }
                    ProjectField(title: l("新任务要求", "New instructions"), text: $prompt, multiline: true)
                    Text(
                        l(
                            "交接只提供此版本的正文。原始文件、上游提示和会话保留在原团队。",
                            "Only this version of the text is shared. Source files, prompts and sessions stay with the original team."
                        )
                    ).settingsNote().notice()
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(hub.accessGeneration)/\(hub.online)") {
            draft = nil
            recipient = ""
            error = nil
            do {
                let item = try await hub.deliverable(task, operationID: operationID)
                guard !Task.isCancelled else { return }
                draft = item
            } catch { if !Task.isCancelled { self.error = hub.describe(error) } }
        }
    }
}
