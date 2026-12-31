import SwiftUI

enum ProjectPanel: Identifiable {
    case project(TeamProject?)
    case team(TeamTemplate?)
    case editTeam(ProjectTeam)
    case template(TeamTemplate?)
    case asset(TeamAsset?)
    case binding(ProjectBinding?, TeamAsset?)
    case grant(ProjectBinding, ProjectTeam)
    case preview(ProjectTeam)
    case note
    case channel(ProjectChannel?)
    case audit
    case deliverable(TeamTask, String)

    var id: String {
        switch self {
        case .project: "project"
        case .team: "team"
        case .editTeam: "edit-team"
        case .template: "template"
        case .asset: "asset"
        case .binding: "binding"
        case .grant: "grant"
        case .preview: "preview"
        case .note: "note"
        case .channel: "channel"
        case .audit: "audit"
        case .deliverable: "deliverable"
        }
    }
}

struct ProjectLabels {
    let chinese: Bool
    func callAsFunction(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    func title(_ key: String) -> String {
        switch key {
        case "document": self("文档", "Document")
        case "folder": self("文件目录", "Folder")
        case "report": self("脱敏报表", "Report")
        case "repository": self("代码仓库", "Repository")
        case "server": self("服务器", "Server")
        case "application": self("应用平台", "Application")
        case "database": self("数据库", "Database")
        case "inline": self("内置文本", "Managed text")
        case "file": self("受控文件", "Approved file")
        case "git": self("本地测试仓库", "Local test repository")
        case "sample": self("版本页演练", "Sample rehearsal")
        case "simulation": self("本地模拟", "Local simulation")
        case "none": self("只登记", "Register only")
        case "plan": self("协作规划", "Collaboration")
        case "coding": self("代码候选版本", "Code candidate")
        case "rehearsal": self("本地版本演练", "Local rehearsal")
        case "document.read": self("读取文档", "Read document")
        case "document.write": self("生成独立草稿", "Create a draft")
        case "report.read": self("读取脱敏报表", "Read report")
        case "data.read": self("查询指定视图", "Read data view")
        case "code.read": self("读取指定文件", "Read file")
        case "code.write": self("创建候选提交", "Create candidate")
        case "server.check": self("检查服务状态", "Check service")
        case "application.submit": self("提交指定内容", "Submit content")
        case "denied": self("禁止访问", "Denied")
        case "unassigned": self("未授权", "No access")
        case "approval": self("需审批", "Approval")
        case "read": self("只读", "Read")
        case "write": self("读写", "Read/write")
        case "custom": self("按操作配置", "Custom")
        case "disabled": self("已停用", "Disabled")
        default: key
        }
    }

    func scope(_ value: String, adapter: String?) -> String {
        guard let adapter, adapter == "simulation" || adapter == "sample" else { return value }
        return title(adapter) + " · " + value
    }

    func icon(_ kind: String) -> String {
        switch kind {
        case "folder": "folder"
        case "report": "chart.bar"
        case "repository": "chevron.left.forwardslash.chevron.right"
        case "database": "cylinder"
        case "server": "server.rack"
        case "application": "macwindow"
        default: "doc.text"
        }
    }

    func actionList(_ values: [String]) -> String { values.map(title).joined(separator: chinese ? "、" : ", ") }

    func level(_ rule: TeamGrant?, binding: ProjectBinding, team: ProjectTeam) -> String {
        guard team.enabled, binding.enabled else { return "disabled" }
        guard let rule else { return "unassigned" }
        let ceiling = Set(rule.allow).intersection(binding.allowedActions).subtracting(rule.deny)
        var allowed = Set<String>()
        var conditions = Set<Bool>()
        for role in rule.roles {
            guard let live = team.roles.first(where: { $0.id == role.roleId }) else { continue }
            for action in ceiling.intersection(role.allow).subtracting(role.deny) {
                guard live.tools.contains(action.hasSuffix(".read") ? "read" : "write") else { continue }
                allowed.insert(action)
                conditions.insert((rule.approval + binding.approvalActions + role.approval).contains(action))
            }
        }
        if allowed.isEmpty {
            return rule.deny.isEmpty && rule.roles.allSatisfy { $0.deny.isEmpty } ? "unassigned" : "denied"
        }
        if conditions == [true] { return "approval" }
        if conditions.count > 1 || !rule.deny.isEmpty { return "custom" }
        if allowed.allSatisfy({ $0.hasSuffix(".read") }) { return "read" }
        if allowed.contains(where: { $0.hasSuffix(".read") }) { return "write" }
        return "custom"
    }
}

struct TeamProjectPicker: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        Menu {
            ForEach(hub.workspace.projects.filter { !$0.archived }) { project in
                Button {
                    hub.selectProject(project.id)
                } label: {
                    let counts =
                        project.pending > 0
                        ? l(" · \(project.pending) 待审批", " · \(project.pending) pending")
                        : project.active > 0 ? l(" · \(project.active) 进行中", " · \(project.active) active") : ""
                    Label(
                        project.name + counts, systemImage: hub.project?.id == project.id ? "checkmark" : "folder"
                    )
                }
            }
            if hub.workspace.projects.contains(where: \.archived) {
                Menu(l("已归档", "Archived")) {
                    ForEach(hub.workspace.projects.filter(\.archived)) { p in
                        Button(p.name) {
                            hub.selectProject(p.id)
                            hub.section = .project
                        }
                    }
                }
            }
            Divider()
            Button {
                hub.panel = .project(nil)
            } label: {
                Label(l("新建项目", "New project"), systemImage: "plus")
            }.disabled(!hub.online)
        } label: {
            HStack(spacing: 6) {
                Text(hub.project?.name ?? l("选择项目", "Choose project")).font(.system(size: 16, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(
                    .secondary)
                let count = hub.workspace.projects.filter { $0.id != hub.workspace.projectID }.reduce(0) {
                    $0 + $1.pending
                }
                if count > 0 {
                    Text(String(count)).font(.caption.weight(.semibold)).foregroundStyle(KMTheme.warning)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(
                            KMTheme.warning.opacity(0.12), in: Capsule()
                        )
                        .help(l("其他项目有待审批操作", "Pending approvals in other projects"))
                }
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(KMTheme.ink)
        .frame(maxWidth: 210, alignment: .leading)
        .accessibilityLabel(l("切换项目", "Switch project")).help(hub.project?.name ?? l("选择项目", "Select project"))
    }
}

struct TeamProjectOverview: View {
    @ObservedObject var hub: TeamHub
    let project: TeamProject
    let chinese: Bool
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        if project.archived {
            SettingsNotice(text: l("项目已归档，任务记录只读。", "Archived project. Task history is read-only."),
                           symbol: "archivebox")
        } else if project.teams.isEmpty {
            SettingsSection(title: l("组建第一个团队", "Add your first team"), symbol: "person.2") {
                Text(
                    l(
                        "从模板创建独立团队。可以先处理文字任务，再按工作需要添加资产。",
                        "Create a team from a template. Start with text and add assets as needed.")
                ).settingsNote()
                HStack {
                    Button(l("选择团队模板", "Choose template")) { hub.panel = .team(nil) }
                        .buttonStyle(SettingsAction(kind: .primary))
                    Button(l("添加项目资产", "Add project asset")) { hub.section = .assets }
                }.disabled(!hub.online)
            }
        } else {
            SettingsSection(title: l("项目工作范围", "Project scope"), symbol: "folder") {
                if !project.description.isEmpty { Text(project.description).lineLimit(3).textSelection(.enabled) }
                SettingsList {
                    SettingsLink(title: l("项目团队", "Teams"), value: project.teams.map(\.name).joined(separator: " · "))
                    { hub.section = .teams }
                    SettingsLink(
                        title: l("项目授权资产", "Project assets"),
                        value: l(
                            "\(hub.workspace.details?.bindings.count ?? 0) 项",
                            "\(hub.workspace.details?.bindings.count ?? 0) assets")
                    ) { hub.section = .assets }
                }
            }
        }
        let others = hub.workspace.projects.filter { $0.id != project.id && $0.pending > 0 }
        if !others.isEmpty {
            SettingsSection(title: l("其他项目待审批", "Other pending approvals"), symbol: "bell") {
                SettingsList {
                    ForEach(others) { p in
                        SettingsLink(title: p.name, value: String(p.pending)) {
                            hub.selectProject(p.id)
                            hub.section = .approvals
                            hub.taskSearch = ""
                        }
                    }
                }
            }
        }
    }
}

struct TeamProjectPages: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var matrixTeam: String = ""
    @State private var narrow = false
    @State private var removing: ProjectKnowledge?
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var canEdit: Bool { hub.online && hub.project?.archived == false && !hub.workspace.editing }
    private var teams: [ProjectTeam] { hub.project?.teams.filter { !$0.legacy } ?? [] }

    @ViewBuilder var body: some View {
        switch hub.section {
        case .teams: teamList
        case .project: settings
        case .library: library
        case .templates: templates
        case .assets:
            if let details = hub.workspace.details {
                matrix(details)
                    .onGeometryChange(for: Bool.self) {
                        $0.size.width < 680
                    } action: {
                        narrow = $0
                    }
            } else {
                SettingsLoading()
            }
        default: EmptyView()
        }
    }

    private var teamList: some View {
        SettingsSection(title: l("项目团队", "Project teams"), symbol: "person.2", actions: {
            Button {
                hub.panel = .team(nil)
            } label: {
                Label(l("添加团队", "Add team"), systemImage: "plus")
            }
            .fixedSize().disabled(!canEdit)
        }) {
            Text(l("团队实例拥有独立的角色、资料与会话。", "Each team has its own roles, material and sessions."))
                .settingsNote()
            if hub.project?.teams.isEmpty == true {
                SettingsEmptyState(l("还没有团队", "No teams yet"), symbol: "person.2")
            }
            ForEach(hub.project?.teams ?? []) { team in
                let source = hub.workspace.templates.first { $0.id == team.templateId }
                let detail =
                    team.legacy
                    ? l("兼容团队 · 使用原服务端配置", "Legacy team · server configuration")
                    : (source?.name ?? "") + " v\(team.templateVersion ?? 1) · " + l.title(team.workflow)
                VStack(alignment: .leading, spacing: 7) {
                    SettingsRow(title: team.name, detail: team.enabled ? detail : l("已停用", "Disabled")) {
                        if !team.legacy {
                            if (source?.version ?? 0) > (team.templateVersion ?? 0) {
                                SettingsBadge(title: l("模板可更新", "Update available"), tone: .warning)
                            }
                            Button(l("团队视角", "Team view")) { hub.panel = .preview(team) }
                                .buttonStyle(SettingsAction(kind: .text)).disabled(!canEdit || !team.enabled)
                            Button(l("配置", "Configure")) { hub.panel = .editTeam(team) }.disabled(!canEdit)
                        }
                    }
                    if !team.legacy {
                        Text(team.roles.map(\.name).joined(separator: "  ·  ")).settingsNote()
                    }
                }
            }
        }
    }

    @ViewBuilder private func matrix(_ details: ProjectDetails) -> some View {
        let selected = teams.first { $0.id == matrixTeam } ?? teams.first
        let singleTeam = teams.count > 3 || (narrow && teams.count > 1)
        SettingsSection(title: l("项目授权资产", "Project assets"), symbol: "lock.shield", actions: {
            if let team = teams.first(where: \.enabled) {
                Button {
                    hub.panel = .preview(selected?.enabled == true ? (selected ?? team) : team)
                } label: {
                    Label(l("团队视角", "Team view"), systemImage: "eye")
                }.buttonStyle(SettingsAction(kind: .text)).disabled(!canEdit)
            }
            Button {
                hub.panel = hub.workspace.assets.isEmpty ? .asset(nil) : .binding(nil, nil)
            } label: {
                Label(l("添加资产", "Add asset"), systemImage: "plus")
            }.disabled(!canEdit)
        }) {
            if singleTeam {
                SettingsSelector(
                    title: l("团队", "Team"),
                    selection: Binding(get: { selected?.id ?? "" }, set: { matrixTeam = $0 }),
                    choices: teams.map(\.id)
                ) { id in
                    teams.first { $0.id == id }?.name ?? ""
                }.frame(maxWidth: 210, alignment: .leading)
            }
            if details.bindings.isEmpty {
                SettingsEmptyState(l("项目尚未添加资产", "No project assets"), symbol: "folder",
                    detail: l("可从全局资产库选择，也可以先登记新资产。",
                              "Select an asset from the library or register one."))
            }
            if teams.isEmpty {
                SettingsRow(
                    title: l("尚无可分配的团队", "No teams to assign"),
                    detail: l("添加独立团队后即可按角色授权。", "Create a team to assign access by role.")
                ) {
                    Button(l("创建团队", "Create team")) { hub.panel = .team(nil) }.disabled(!canEdit)
                }.notice()
            }
            if !details.bindings.isEmpty {
                let columns = singleTeam ? [selected].compactMap { $0 } : teams
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                    GridRow {
                        Text(l("资产 / 范围", "Asset / scope")).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(columns) { team in
                            Text(team.name).lineLimit(2).multilineTextAlignment(.center)
                                .frame(minWidth: 92, maxWidth: 138).help(team.name)
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                    ForEach(details.bindings) { asset in
                        GridRow {
                            SettingsListRow(action: { hub.panel = .binding(asset, nil) }) {
                                HStack(spacing: 10) {
                                    Image(systemName: l.icon(asset.kind)).foregroundStyle(.secondary).frame(
                                        width: 20)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(asset.name).fontWeight(.medium).lineLimit(2).multilineTextAlignment(
                                            .leading)
                                        Text(
                                            l.scope(asset.scope, adapter: asset.adapter)
                                                + (asset.available ? "" : l(" · 未接入", " · Unavailable"))
                                        )
                                        .lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }.disabled(!canEdit).help(asset.scope)
                            ForEach(columns) { team in
                                let level = l.level(details.grant(asset, team), binding: asset, team: team)
                                Button {
                                    hub.panel = .grant(asset, team)
                                } label: {
                                    permissionBadge(level)
                                        .frame(minWidth: 92, maxWidth: 138, minHeight: 30)
                                }.buttonStyle(SettingsAction(kind: .row)).disabled(
                                    !canEdit || !team.enabled || !asset.enabled
                                )
                                .accessibilityLabel(team.name + " · " + asset.name + " · " + l.title(level))
                            }
                        }
                    }
                }
            }
            SettingsNotice(text: l("默认不授权。点资产名称调整项目上限，点团队权限配置角色。",
                                   "Access starts off. Select an asset to set limits or a permission to edit roles."))
        }
    }

    private func permissionBadge(_ level: String) -> some View {
        let tone: SettingsTone = switch level {
        case "approval": .warning
        case "read", "write", "custom": .info
        default: .neutral
        }
        return SettingsBadge(title: l.title(level), tone: tone,
                             symbol: level == "denied" ? "lock" : level == "approval" ? "clock" : nil)
    }

    private var library: some View {
        SettingsSection(title: l("全局资产库", "Asset library"), symbol: "square.stack.3d.up", actions: {
            Button {
                hub.panel = .asset(nil)
            } label: {
                Label(l("登记资产", "Register asset"), systemImage: "plus")
            }
            .fixedSize().disabled(!hub.online)
        }) {
            Text(l("资产只登记一次，使用范围由各项目分别配置。", "Register once and set each project’s scope independently."))
                .settingsNote()
            if hub.workspace.assets.isEmpty {
                SettingsEmptyState(l("还没有资产", "No assets yet"), symbol: "square.stack.3d.up")
            }
            ForEach(hub.workspace.assets) { asset in
                SettingsRow(title: asset.name, detail: l.title(asset.kind) + " · " + l.title(asset.adapter)) {
                    if !asset.enabled {
                        SettingsBadge(title: l("已停用", "Disabled"))
                    } else if !asset.available {
                        SettingsBadge(title: l("未接入", "Unavailable"), tone: .warning)
                    }
                    if asset.enabled {
                        Button(l("加入当前项目", "Add to project")) { hub.panel = .binding(nil, asset) }
                            .buttonStyle(SettingsAction(kind: .text)).disabled(!canEdit)
                    }
                    Button(l("管理", "Manage")) { hub.panel = .asset(asset) }.disabled(!hub.online)
                }
            }
        }
    }

    private var templates: some View {
        SettingsSection(title: l("团队模板", "Team templates"), symbol: "square.grid.3x2", actions: {
            Button {
                hub.panel = .template(nil)
            } label: {
                Label(l("新建模板", "New template"), systemImage: "plus")
            }
            .fixedSize().disabled(!hub.online)
        }) {
            Text(l("复制角色和流程，资产权限在项目内单独设置。", "Copies roles and workflow. Grant access inside each project."))
                .settingsNote()
            ForEach(hub.workspace.templates) { item in
                SettingsRow(
                    title: item.name,
                    detail: item.roles.map(\.name).joined(separator: " · ")
                ) {
                    SettingsBadge(title: "v\(item.version)", tone: .info)
                    Button(l("新版本", "New version")) { hub.panel = .template(item) }
                        .buttonStyle(SettingsAction(kind: .text)).disabled(!hub.online)
                    Button(l("创建团队", "Create team")) { hub.panel = .team(item) }.disabled(!canEdit)
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        if let p = hub.project {
            SettingsSection(title: l("项目信息", "Project"), symbol: "folder") {
                SettingsRow(
                    title: p.name, detail: p.description.isEmpty ? l("暂无工作说明", "No project brief") : p.description
                ) {
                    Button(l("管理项目", "Manage project")) { hub.panel = .project(p) }.disabled(!hub.online)
                }
                SettingsList {
                    SettingsLink(title: l("授权记录", "Access history"), value: l("查看审计", "View audit")) {
                        hub.panel = .audit
                    }
                    SettingsLink(
                        title: l("项目授权资产", "Assets"), value: String(hub.workspace.details?.bindings.count ?? 0)
                    ) { hub.section = .assets }
                }
            }
            SettingsSection(title: l("工作资料", "Working notes"), symbol: "doc.text", actions: {
                Button { hub.panel = .note } label: {
                    Label(l("添加资料", "Add note"), systemImage: "plus")
                }.disabled(!canEdit)
            }) {
                if hub.workspace.details?.knowledge.isEmpty == true {
                    SettingsEmptyState(l("暂无工作资料", "No working notes"), symbol: "doc.text")
                }
                ForEach(hub.workspace.details?.knowledge ?? []) { note in
                    SettingsRow(
                        title: note.restricted == true ? l("已隔离的资料", "Restricted note") : note.title,
                        detail: p.teams.first { $0.id == note.teamId }?.name ?? l("项目共享", "Project-wide")
                    ) {
                        Button(l("移除", "Remove"), role: .destructive) { removing = note }.disabled(!canEdit)
                    }
                    if note.restricted == true {
                        Text(
                            l(
                                "来源已变化或不可用，请核实后重新添加。",
                                "Source changed or unavailable. Check it before adding the note again.")
                        )
                        .settingsNote()
                    } else {
                        Text(note.content).lineLimit(4).textSelection(.enabled).settingsNote()
                    }
                }
            }.alert(
                l("移除此资料并停止相关任务？", "Remove note and stop affected tasks?"),
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { note in
                Button(l("取消", "Cancel"), role: .cancel) {}
                Button(l("移除", "Remove"), role: .destructive) {
                    Task {
                        do {
                            _ = try await hub.mutate(
                                "projects/\(p.id)/knowledge/\(note.id)", method: "DELETE",
                                body: [String: String]())
                        } catch { hub.error = hub.describe(error) }
                    }
                }
            }
            SettingsSection(title: l("Telegram 入口", "Telegram channels"), symbol: "paperplane", actions: {
                Button { hub.panel = .channel(nil) } label: {
                    Label(l("绑定群和话题", "Bind chat and topic"), systemImage: "plus")
                }.disabled(!canEdit || teams.isEmpty)
            }) {
                if hub.workspace.details?.channels.isEmpty == true {
                    SettingsEmptyState(l("尚未绑定群和话题", "No chats or topics linked"), symbol: "paperplane")
                }
                SettingsList {
                    ForEach(hub.workspace.details?.channels ?? []) { item in
                        SettingsLink(
                            title: "\(item.chat) · \(item.topic)",
                            value: teams.first { $0.id == item.teamId }?.name ?? ""
                        ) {
                            hub.panel = .channel(item)
                        }.disabled(!canEdit)
                    }
                }
            }
        }
    }
}
