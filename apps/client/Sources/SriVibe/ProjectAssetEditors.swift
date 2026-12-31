import SwiftUI

struct AssetEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let item: TeamAsset?
    @State private var kind = "document"
    @State private var adapter = "inline"
    @State private var name = ""
    @State private var reference = ""
    @State private var content = ""
    @State private var enabled = true
    @State private var replace = false
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    private var adapters: [String] {
        switch kind {
        case "document", "report": ["inline", "file", "none"]
        case "folder": ["file", "none"]
        case "repository": ["git", "sample", "none"]
        default: ["simulation", "none"]
        }
    }

    private var usesPath: Bool { ["file", "git"].contains(adapter) }
    private var provide: Bool { item == nil || replace }
    private var path: String { item.map { "assets/" + $0.id } ?? "assets" }
    private var payload: ProjectWrite.Asset {
        ProjectWrite.Asset(
            name: name, kind: item == nil ? kind : nil, adapter: item == nil ? adapter : nil,
            reference: provide && usesPath ? reference : nil,
            content: provide && adapter == "inline" ? content : nil,
            enabled: item == nil ? nil : enabled, expectedVersion: item?.version)
    }
    private var valid: Bool {
        if name.projectTrimmed.isEmpty || name.count > 64 { return false }
        if !provide { return item?.name != name || item?.enabled != enabled }
        if usesPath { return !reference.projectTrimmed.isEmpty && reference.count <= 256 }
        if adapter == "inline" {
            return !content.projectTrimmed.isEmpty && content.count <= 16000 && content.utf8.count <= 32000
        }
        return true
    }
    private var review: (@MainActor () async throws -> PolicyImpact)? {
        guard item != nil else { return nil }
        return { try await hub.checkImpact(path, body: payload) }
    }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese,
            title: item == nil ? l("登记全局资产", "Register asset") : l("管理全局资产", "Manage asset"),
            disabled: !valid, height: 496, review: review,
            save: {
                _ = try await hub.mutate(path, method: item == nil ? "POST" : "PATCH", body: payload)
                if item == nil { hub.section = .library }
            }
        ) {
            SettingsFormField(
                title: l("资产名称", "Asset name"), text: $name, placeholder: l("例如，品牌手册", "e.g. Brand guide"))
            if item != nil {
                SettingsRow(title: l.title(kind), detail: l.title(adapter)) {
                    Toggle(l("启用", "Enabled"), isOn: $enabled).toggleStyle(.switch)
                }
                if !enabled {
                    SettingsNotice(text: l("停用将清除各项目中此资产的团队授权。",
                                           "Disabling clears team grants in every project."), tone: .warning)
                }
                if usesPath || adapter == "inline" {
                    SettingsSwitch(
                        title: l("替换来源", "Replace source"),
                        detail: l(
                            "更换来源将清除所有项目中这项资产的团队授权。", "Changing the source clears team grants across projects."),
                        isOn: $replace)
                }
            } else {
                SettingsRow(title: l("类型", "Type")) {
                    SettingsSelector(
                        title: l("类型", "Type"), selection: $kind,
                        choices: [
                            "document", "folder", "report", "repository", "server", "database", "application",
                        ], name: l.title)
                }
                SettingsRow(title: l("接入方式", "Adapter")) {
                    SettingsSelector(
                        title: l("接入方式", "Adapter"), selection: $adapter, choices: adapters, name: l.title)
                }
            }
            if provide && usesPath {
                SettingsFormField(
                    title: l("服务端资产目录内的相对路径", "Path relative to the server asset directory"),
                    text: $reference,
                    placeholder: kind == "repository"
                        ? "test-repo" : kind == "folder" ? "briefs" : "briefs/guide.md")
                Text(
                    l(
                        "仅使用管理员预先准备的本机文件。请勿填写绝对路径、网址或访问凭据。",
                        "Use pre-approved local files. Do not enter absolute paths, URLs or credentials.")
                ).settingsNote()
            } else if provide && adapter == "inline" {
                SettingsFormField(title: l("脱敏文本", "Sanitized text"), text: $content, kind: .multiline(height: 72))
                Text(
                    l(
                        "团队读取时可见全部正文。请勿填入密码、令牌或个人敏感信息。",
                        "Readers see the whole text. Omit credentials and personal data.")
                ).settingsNote()
            } else if adapter == "none" {
                Text(l("只登记名称与权限，暂时无法在任务中调用。", "Registered for planning. Unavailable to tasks.")).settingsNote()
            } else if ["simulation", "sample"].contains(adapter) {
                Text(l("仅在本机演练，不连接外部服务。", "Runs locally without contacting external services.")).settingsNote()
            }
            if item == nil {
                SettingsNotice(
                    text: l("登记后，在全局资产库点「加入当前项目」设置范围。", "After saving, choose Add to project in the library."),
                    symbol: "lock.shield"
                )
            }
        }
        .onAppear {
            guard let item else { return }
            name = item.name
            kind = item.kind
            adapter = item.adapter
            enabled = item.enabled
        }
        .onChange(of: kind) { _, _ in
            if item == nil {
                adapter = adapters[0]
                reference = ""
                content = ""
            }
        }
    }
}

struct BindingEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let current: ProjectBinding?
    let selected: TeamAsset?
    @State private var assetID = ""
    @State private var scope = ""
    @State private var actions = Set<String>()
    @State private var approvals = Set<String>()
    @State private var remove = false
    @State private var pid = ""
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var assets: [TeamAsset] { hub.workspace.assets.filter { $0.enabled || $0.id == current?.assetId } }
    private var asset: TeamAsset? { assets.first { $0.id == assetID } }
    private var path: String { "projects/\(pid)/assets" + (current.map { "/" + $0.id } ?? "") }
    private var payload: ProjectWrite.Binding {
        if remove { return ProjectWrite.Binding(active: false, expectedVersion: current?.version) }
        return ProjectWrite.Binding(
            assetId: current == nil ? assetID : nil, scope: scope, allowedActions: actions.sorted(),
            approvalActions: approvals.intersection(actions).sorted(), expectedVersion: current?.version)
    }
    private var review: (@MainActor () async throws -> PolicyImpact)? {
        guard current != nil else { return nil }
        return { try await hub.checkImpact(path, body: payload) }
    }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese,
            title: current == nil ? l("添加项目资产", "Add project asset") : l("项目权限上限", "Project limits"),
            disabled: pid != hub.project?.id || asset == nil
                || (!remove && (scope.projectTrimmed.isEmpty || scope.count > 256 || actions.isEmpty)),
            height: 494, review: review,
            save: {
                _ = try await hub.mutate(path, method: current == nil ? "POST" : "PATCH", body: payload)
                hub.section = .assets
            }
        ) {
            SettingsRow(title: l("项目", "Project")) { Text(hub.project?.name ?? "") }
            SettingsRow(title: l("全局资产", "Library asset")) {
                if current != nil || selected != nil {
                    Text(asset?.name ?? "")
                } else if assets.isEmpty {
                    Text(l("请先启用全局资产", "Enable an asset first")).settingsNote()
                } else {
                    SettingsSelector(
                        title: l("全局资产", "Library asset"),
                        selection: Binding(get: { assetID }, set: { configure($0) }),
                        choices: assets.map(\.id)
                    ) { id in assets.first { $0.id == id }?.name ?? "" }
                }
            }
            if let asset, !remove {
                let fileScope = asset.adapter == "git" || (asset.adapter == "file" && asset.kind == "folder")
                SettingsFormField(
                    title: fileScope ? l("允许访问的单个文件", "Allowed file") : l("范围名称", "Scope name"),
                    text: $scope, placeholder: fileScope ? "docs/guide.md" : l("例如，本期全文", "e.g. Current edition")
                )
                .disabled(asset.adapter == "sample")
                Text(
                    fileScope
                        ? l("填写相对路径，仅允许该文件。", "Enter the relative path of one file.")
                        : l(
                            "范围名称用于标识授权对象。文本资产始终按整份授权。",
                            "A scope name identifies the target. Text access covers the whole document.")
                ).settingsNote()
                ForEach(asset.actions, id: \.self) { action in
                    let required = ["server.check", "application.submit"].contains(action)
                    HStack {
                        Toggle(l.title(action), isOn: toggle(action, set: $actions)).toggleStyle(.checkbox)
                        Spacer()
                        Toggle(l("需审批", "Approval"), isOn: toggle(action, set: $approvals))
                            .toggleStyle(.checkbox).disabled(required || !actions.contains(action))
                    }
                }
                SettingsNotice(
                    text: current == nil
                        ? l("添加后仍需单独给团队授权。", "Assign access to each team after adding this asset.")
                        : l("修改范围会清除已有团队授权。", "Changing the scope clears existing team grants."),
                    tone: current == nil ? .info : .warning, symbol: "lock.shield"
                )
            }
            if current != nil {
                SettingsSwitch(
                    title: l("从项目移除", "Remove from project"),
                    detail: l(
                        "撤销本项目的绑定与授权，其他项目不受影响。", "Remove this binding and its grants only in this project."),
                    isOn: $remove)
            }
        }.onAppear {
            pid = hub.project?.id ?? ""
            configure(current?.assetId ?? selected?.id ?? assets.first?.id ?? "")
        }
    }

    private func configure(_ id: String) {
        assetID = id
        let source = assets.first { $0.id == id }
        scope = current?.scope ?? (source?.adapter == "sample" ? "index.html" : "")
        let available = source?.actions ?? []
        actions = Set(
            current?.allowedActions ?? available.filter { $0.hasSuffix(".read") || available.count == 1 })
        approvals = Set(current?.approvalActions ?? available.filter { !$0.hasSuffix(".read") })
    }

    private func toggle(_ action: String, set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(action) },
            set: { on in
                if on { set.wrappedValue.insert(action) } else { set.wrappedValue.remove(action) }
            })
    }
}

struct GrantDraft {
    enum Mode: String, CaseIterable {
        case unassigned, allow, approval, denied
        var allowed: Bool { self == .allow || self == .approval }
    }

    var version = 0
    var teamModes = [String: Mode]()
    var roleModes = [String: [String: Mode]]()

    init() {}

    init(binding: ProjectBinding, team: ProjectTeam, details: ProjectDetails) {
        version = details.version
        guard let current = details.grant(binding, team) else { return }
        func mode(_ a: String, _ allow: [String], _ deny: [String], _ approval: [String]) -> Mode {
            if deny.contains(a) { return .denied }
            if !allow.contains(a) { return .unassigned }
            return approval.contains(a) ? .approval : .allow
        }
        for action in binding.allowedActions {
            teamModes[action] = mode(action, current.allow, current.deny, current.approval)
            for role in current.roles {
                roleModes[role.roleId, default: [:]][action] = mode(action, role.allow, role.deny, role.approval)
            }
        }
    }

    func payload(binding: ProjectBinding, team: ProjectTeam) -> ProjectWrite.Grants {
        let actions = binding.allowedActions
        let allow = actions.filter { teamModes[$0]?.allowed == true }
        let roles = team.roles.compactMap { role -> RolePolicy? in
            guard let id = role.id else { return nil }
            let modes = roleModes[id] ?? [:]
            let permitted = allow.filter {
                role.tools.contains($0.hasSuffix(".read") ? "read" : "write") && modes[$0]?.allowed == true
            }
            return RolePolicy(
                roleId: id, allow: permitted, deny: actions.filter { modes[$0] == .denied },
                approval: permitted.filter { modes[$0] == .approval })
        }
        let grant = TeamGrant(
            bindingId: binding.id, teamId: team.id, allow: allow,
            deny: actions.filter { teamModes[$0] == .denied },
            approval: allow.filter { teamModes[$0] == .approval }, roles: roles)
        return ProjectWrite.Grants(expectedVersion: version, grants: [grant])
    }
}

struct GrantEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let binding: ProjectBinding
    let team: ProjectTeam
    @State private var draft = GrantDraft()
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var path: String { "projects/\(team.projectId)/grants" }
    private var payload: ProjectWrite.Grants { draft.payload(binding: binding, team: team) }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese, title: team.name + " · " + binding.name,
            disabled: draft.version == 0 || team.projectId != hub.project?.id, height: 502,
            review: { try await hub.checkImpact(path, body: payload) },
            save: { _ = try await hub.mutate(path, method: "PUT", body: payload) }
        ) {
            SettingsNotice(text: (hub.project?.name ?? "") + "  /  " + binding.scope, symbol: "folder")
            ForEach(binding.allowedActions, id: \.self) { action in
                let required = binding.approvalActions.contains(action)
                let teamMode = draft.teamModes[action] ?? .unassigned
                SettingsSection(
                    title: l.title(action), symbol: action.hasSuffix(".read") ? "eye" : "square.and.pencil"
                ) {
                    modePicker(
                        label: l("团队权限", "Team access"), required: required,
                        mode: Binding(
                            get: {
                                draft.teamModes[action] ?? .unassigned
                            },
                            set: { value in
                                draft.teamModes[action] = value
                                if value.allowed && !teamMode.allowed {
                                    for role in team.roles {
                                        guard let id = role.id, draft.roleModes[id]?[action] == nil else {
                                            continue
                                        }
                                        draft.roleModes[id, default: [:]][action] = .allow
                                    }
                                }
                            }))
                    if teamMode.allowed {
                        ForEach(team.roles) { role in
                            if let id = role.id, role.tools.contains(action.hasSuffix(".read") ? "read" : "write")
                            {
                                modePicker(
                                    label: role.name, required: required || teamMode == .approval,
                                    mode: Binding(
                                        get: {
                                            draft.roleModes[id]?[action] ?? .unassigned
                                        }, set: { draft.roleModes[id, default: [:]][action] = $0 }))
                            } else {
                                SettingsRow(title: role.name) { Text(l("工具未启用", "Tool disabled")).settingsNote() }
                            }
                        }
                    }
                }
            }
            SettingsNotice(
                text: l(
                    "禁止优先。角色只能收紧权限，项目要求的审批始终有效。",
                    "Deny takes precedence. Roles can only restrict team access. Required approvals always apply."
                ),
                symbol: "lock.shield"
            )
        }
        .onAppear {
            if let details = hub.workspace.details, details.id == binding.projectId {
                draft = GrantDraft(binding: binding, team: team, details: details)
            }
        }
    }

    private func modePicker(label: String, required: Bool, mode: Binding<GrantDraft.Mode>) -> some View {
        SettingsRow(title: label) {
            SettingsSelector(
                title: label,
                selection: Binding(
                    get: {
                        required && mode.wrappedValue.allowed ? .approval : mode.wrappedValue
                    }, set: { mode.wrappedValue = $0 }),
                choices: GrantDraft.Mode.allCases.filter { !required || $0 != .allow }
            ) {
                $0 == .allow ? l("允许", "Allow") : l.title($0.rawValue)
            }
        }
    }
}

struct AssetPreview: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let team: ProjectTeam
    @State private var teamID = ""
    @State private var rows = [GrantedAsset]()
    @State private var error: String?
    @State private var loading = true
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var teams: [ProjectTeam] { hub.project?.enabledTeams.filter { !$0.legacy } ?? [] }
    private var selection: ProjectTeam? { teams.first { $0.id == (teamID.isEmpty ? team.id : teamID) } }
    var body: some View {
        ProjectForm(hub: hub, chinese: chinese, title: l("团队视角", "Team view"), height: 492) {
            SettingsRow(title: hub.project?.name ?? "") {
                SettingsSelector(
                    title: l("团队", "Team"),
                    selection: Binding(get: { selection?.id ?? "" }, set: { teamID = $0 }),
                    choices: teams.map(\.id)
                ) { id in teams.first { $0.id == id }?.name ?? "" }
            }
            if let error {
                SettingsNotice(text: error, tone: .error)
            } else if loading {
                SettingsLoading()
            } else if rows.isEmpty {
                SettingsEmptyState(l("此团队尚无可用资产", "No available assets"), symbol: "folder",
                                   detail: l("仍可创建纯文字任务。", "This team can still work with text."))
            } else {
                ForEach(rows) { row in
                    SettingsSection(
                        title: row.name + " · " + l.scope(row.scope, adapter: row.adapter),
                        symbol: l.icon(row.kind)
                    ) {
                        ForEach(Array(row.permissions.enumerated()), id: \.offset) { _, entry in
                            SettingsRow(title: entry.roleName) {
                                Text(l.title(entry.action) + (entry.approval ? l(" · 需审批", " · Approval") : ""))
                                    .foregroundStyle(entry.approval ? KMTheme.warning : KMTheme.ink)
                            }
                        }
                    }
                }
            }
        }
        .task(id: "\(selection?.id ?? "")/\(hub.accessGeneration)/\(hub.online)") {
            rows = []
            error = nil
            loading = true
            do {
                if let selected = selection {
                    let result = try await hub.permitted(selected)
                    guard !Task.isCancelled, selection?.id == selected.id else { return }
                    rows = result
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = hub.describe(error)
            }
            loading = false
        }
    }
}
