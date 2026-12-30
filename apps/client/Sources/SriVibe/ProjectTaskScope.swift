import SwiftUI

struct ProjectTaskScope: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var available: [GrantedAsset] = []
    @State private var loading = false
    @State private var failed = false
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let project = hub.project {
                SettingsRow(title: l("执行团队", "Team")) {
                    if project.enabledTeams.count > 1 {
                        SettingsSelector(
                            title: l("执行团队", "Team"),
                            selection: Binding(get: { hub.workspace.teamID ?? "" }, set: { hub.selectTeam($0) }),
                            choices: project.enabledTeams.map(\.id)
                        ) { tid in project.teams.first { $0.id == tid }?.name ?? "" }
                        .frame(maxWidth: 280, alignment: .trailing)
                    } else {
                        Text(hub.activeTeam?.name ?? "—").foregroundStyle(.secondary)
                    }
                }
                if let team = hub.activeTeam, !team.legacy {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if failed {
                        Text(l("无法获取授权范围，只能提交文字。", "Unable to verify scope. Text only.")).settingsNote()
                    } else if available.isEmpty {
                        Label(
                            l("当前团队只使用任务文字和获准的工作资料。", "Only task text and authorized notes will be used."),
                            systemImage: "text.alignleft"
                        ).settingsNote()
                    } else {
                        assetList
                    }
                }
            }
        }
        .disabled(hub.sending)
        .task(id: (hub.activeTeam?.id ?? "") + "/\(hub.project?.version ?? 0)") {
            available = []
            loading = true
            failed = false
            guard let team = hub.activeTeam else {
                loading = false
                return
            }
            do {
                let result = try await hub.permitted(team)
                guard !Task.isCancelled, hub.activeTeam?.id == team.id else { return }
                available = result
                hub.taskAssets.removeAll { selection in
                    !available.contains {
                        $0.id == selection.bindingId && Set(selection.actions).isSubset(of: $0.actions)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                hub.taskAssets = []
            }
            loading = false
        }
    }

    private var assetList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(l("本次使用的资产", "Task assets")).fontWeight(.medium)
                Spacer()
                Text(l("已选 \(hub.taskAssets.count) 项", "\(hub.taskAssets.count) selected")).settingsNote()
            }
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(available) { asset in assetRow(asset) }
                }.padding(.horizontal, 3)
            }
            .frame(
                height: min(
                    156,
                    CGFloat(available.count) * 50 + (hub.taskAssets.contains { $0.candidate != nil } ? 90 : 0)))
            Text(l("默认不选资产。需审批的操作将先进入审批列表。", "No assets by default. Restricted operations wait for approval."))
                .settingsNote()
        }
    }

    private func assetRow(_ asset: GrantedAsset) -> some View {
        let entry = hub.taskAssets.first { $0.bindingId == asset.id }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: l.icon(asset.kind)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(asset.name).lineLimit(1)
                    Text(l.scope(asset.scope, adapter: asset.adapter)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    Button(l("不使用", "None")) { hub.taskAssets.removeAll { $0.bindingId == asset.id } }
                    Divider()
                    ForEach(asset.actions, id: \.self) { action in
                        let writing = action == "code.write" || entry?.actions.contains("code.write") == true
                        let gated = asset.permission(for: action, writingCode: writing)?.approval == true
                        Toggle(
                            l.title(action) + (gated ? l(" · 需审批", " · Approval") : ""),
                            isOn: Binding(
                                get: { entry?.actions.contains(action) == true },
                                set: { update(asset, action, $0) })
                        )
                        .disabled(!canUse(asset, action) || (entry == nil && hub.taskAssets.count >= 8))
                    }
                } label: {
                    Text(entry.map { l.actionList($0.actions) } ?? l("不使用", "None")).lineLimit(1)
                }.frame(width: 214)
                    .accessibilityLabel(l("选择操作", "Choose actions") + " · " + asset.name)
            }.frame(minHeight: 40)
            if entry?.candidate != nil {
                Text(l("候选文件全文 · 仅在隔离副本生成提交", "Full candidate file · isolated copy only")).settingsNote()
                TextEditor(
                    text: Binding(
                        get: { entry?.candidate ?? "" },
                        set: { value in
                            if let i = hub.taskAssets.firstIndex(where: { $0.bindingId == asset.id }) {
                                hub.taskAssets[i].candidate = value
                            }
                        })
                ).font(.system(.body, design: .monospaced)).scrollContentBackground(.hidden).frame(height: 50).settingsField()
            }
        }
    }

    private func canUse(_ asset: GrantedAsset, _ action: String) -> Bool {
        if action != "code.write" { return true }
        return asset.permission(for: action, writingCode: true) != nil
            && ((asset.adapter == "sample" && hub.activeTeam?.workflow == "rehearsal")
                || (asset.adapter == "git" && hub.activeTeam?.workflow == "coding"))
    }

    private func update(_ asset: GrantedAsset, _ action: String, _ selected: Bool) {
        var entry =
            hub.taskAssets.first { $0.bindingId == asset.id } ?? TeamTaskAsset(bindingId: asset.id, actions: [])
        var list = Set(entry.actions)
        if selected {
            list.insert(action)
            if action == "code.write" {
                list.insert("code.read")
                if asset.adapter == "git" { entry.candidate = "" }
            }
        } else {
            list.remove(action)
            if action == "code.read" { list.remove("code.write") }
            if !list.contains("code.write") { entry.candidate = nil }
        }
        entry.actions = list.sorted()
        hub.taskAssets.removeAll { $0.bindingId == asset.id }
        if !list.isEmpty { hub.taskAssets.append(entry) }
    }
}

struct ProjectOperationReview: View {
    @ObservedObject var hub: TeamHub
    let task: TeamTask
    let chinese: Bool
    @State private var confirming: TeamOperation?
    @State private var approve: Bool?
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    var body: some View {
        SettingsSection(title: l("本次资产操作", "Task operations"), symbol: "lock.shield") {
            if task.handoff != nil {
                Text(
                    l(
                        "本次仅接收获准的成品，以下操作用于核验来源权限。",
                        "Only the approved draft is shared. These checks confirm access to its sources.")
                ).settingsNote().notice()
            }
            ForEach(task.operations ?? []) { op in
                VStack(alignment: .leading, spacing: 7) {
                    SettingsRow(
                        title: op.name + " · " + l.title(op.action),
                        detail: l.scope(op.scope, adapter: op.adapter) + " · " + op.roleName
                    ) {
                        Text(state(op.state)).font(.callout).foregroundStyle(
                            op.state == "pending" ? KMTheme.warning : KMTheme.body)
                    }
                    if let expires = op.expiresAt, ["pending", "approved"].contains(op.state) {
                        Text(
                            l("有效期至 ", "Expires ")
                                + Date(timeIntervalSince1970: Double(expires)).formatted(
                                    date: .abbreviated, time: .standard)
                        ).settingsNote()
                    }
                    if let receipt = task.toolReceipts?.first(where: { $0.id == op.id }) {
                        if receipt.result == "draft" && task.status == "succeeded" {
                            Button(l("查看或交接草稿", "View or hand off draft")) {
                                hub.panel = .deliverable(task, op.id)
                            }
                            .buttonStyle(SettingsAction(kind: .text)).disabled(!hub.online)
                        } else if receipt.result == "simulated" {
                            Text(l("本机模拟完成，未访问外部服务。", "Local simulation completed. No external access."))
                                .settingsNote()
                        }
                    }
                    if op.state == "pending"
                        || (op.state == "approved" && ["queued", "awaiting_approval"].contains(task.status))
                    {
                        HStack {
                            Spacer()
                            if op.state == "pending" {
                                Button(l("拒绝", "Reject"), role: .destructive) {
                                    approve = false
                                    confirming = op
                                }.buttonStyle(SettingsAction(kind: .text))
                                Button(l("批准本次操作", "Approve once")) {
                                    approve = true
                                    confirming = op
                                }.buttonStyle(SettingsAction(kind: .primary))
                            } else {
                                Button(l("撤销本次批准", "Revoke approval"), role: .destructive) {
                                    approve = nil
                                    confirming = op
                                }
                            }
                        }.disabled(!hub.online)
                    }
                }
            }
        }
        .alert(
            approve == true
                ? l("仅批准本次操作？", "Approve this operation once?")
                : approve == false ? l("拒绝本次操作？", "Reject this operation?") : l("撤销批准？", "Revoke approval?"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { op in
            Button(l("取消", "Cancel"), role: .cancel) {}
            Button(l("确认", "Confirm")) {
                let choice = approve
                if let pid = task.projectId {
                    Task { await hub.projectAction(task, pid: pid, approve: choice, operation: op) }
                }
            }
        } message: { op in
            Text(
                [
                    hub.project?.name, task.teamName, op.roleName, op.name,
                    l.scope(op.scope, adapter: op.adapter), l.title(op.action),
                    "#" + task.shortID,
                ].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func state(_ value: String) -> String {
        switch value {
        case "pending": l("待审批", "Pending")
        case "approved": l("已批准", "Approved")
        case "ready": l("已授权", "Allowed")
        case "consumed": l("已使用", "Consumed")
        default: TeamView.statusTitle(value, chinese: chinese)
        }
    }
}
