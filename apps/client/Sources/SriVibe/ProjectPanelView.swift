import SwiftUI

struct ProjectPanelView: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let panel: ProjectPanel

    var body: some View {
        Group {
            switch panel {
            case .project(let p):
                ProjectEditor(hub: hub, chinese: chinese, original: p)
            case .team(let initial):
                TeamCreator(hub: hub, chinese: chinese, initial: initial)
            case .editTeam(let team):
                RoleEditor(hub: hub, chinese: chinese, team: team, template: nil)
            case .template(let item):
                RoleEditor(hub: hub, chinese: chinese, team: nil, template: item)
            case .asset(let item):
                AssetEditor(hub: hub, chinese: chinese, item: item)
            case .binding(let current, let selected):
                BindingEditor(hub: hub, chinese: chinese, current: current, selected: selected)
            case .grant(let binding, let team):
                GrantEditor(hub: hub, chinese: chinese, binding: binding, team: team)
            case .preview(let team):
                AssetPreview(hub: hub, chinese: chinese, team: team)
            case .note:
                NoteEditor(hub: hub, chinese: chinese)
            case .channel(let binding):
                ChannelEditor(hub: hub, chinese: chinese, current: binding)
            case .audit:
                ProjectAuditView(hub: hub, chinese: chinese)
            case .deliverable(let task, let operationID):
                DraftHandoffEditor(hub: hub, chinese: chinese, task: task, operationID: operationID)
            }
        }.settingsControls()
    }
}

struct ProjectForm<Content: View>: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let title: String
    var action: String? = nil
    var disabled = false
    var height: CGFloat = 446
    var review: (@MainActor () async throws -> PolicyImpact)? = nil
    var save: (@MainActor () async throws -> Void)? = nil
    @ViewBuilder let content: () -> Content

    @State private var busy = false
    @State private var error: String?
    @State private var impact: PolicyImpact?
    @Environment(\.dismiss) private var dismiss
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(impact == nil ? title : l("确认变更", "Review changes"))
                .font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let impact { reviewImpact(impact) } else { content().disabled(busy) }
                }.padding(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").settingsNote().notice().accessibilityLabel(
                    error)
            }
            Divider()
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(impact != nil ? l("返回", "Back") : save == nil ? l("关闭", "Close") : l("取消", "Cancel")) {
                    if impact != nil {
                        impact = nil
                        error = nil
                    } else {
                        dismiss()
                    }
                }.keyboardShortcut(.cancelAction).disabled(busy)
                if let save {
                    Button(
                        impact != nil
                            ? l("确认变更", "Confirm")
                            : review != nil ? l("检查影响", "Review changes") : action ?? l("保存", "Save")
                    ) {
                        busy = true
                        error = nil
                        Task {
                            defer { busy = false }
                            do {
                                if let review {
                                    let latest = try await review()
                                    if latest != impact {
                                        if impact != nil {
                                            error = l("影响范围已变化，请重新核对。", "The impact changed. Review it again.")
                                        }
                                        impact = latest
                                        return
                                    }
                                }
                                try await save()
                                dismiss()
                            } catch {
                                if error as? TeamError == .http(409) {
                                    self.error = l(
                                        "名称重复、仍有活动任务或配置已更新。请核对后重新打开。",
                                        "Name conflict, active tasks or new configuration. Check and reopen.")
                                } else {
                                    self.error = hub.describe(error)
                                }
                            }
                        }
                    }.buttonStyle(SettingsAction(kind: .primary)).disabled(disabled || busy || !hub.online)
                }
            }
        }
        .frame(width: 520, height: height).padding(24).interactiveDismissDisabled(busy)
    }

    private func ruleSummary(_ grant: TeamGrant?) -> String {
        guard let grant else { return l.title("unassigned") }
        let parts = [
            (l("允许", "Allow"), grant.allow.filter { !grant.approval.contains($0) && !grant.deny.contains($0) }),
            (l.title("approval"), grant.approval.filter { !grant.deny.contains($0) }),
            (l("禁止", "Deny"), grant.deny),
        ].compactMap { label, actions in actions.isEmpty ? nil : label + " " + l.actionList(actions) }
        return parts.isEmpty ? l.title("unassigned") : parts.joined(separator: " · ")
    }

    private func actions(_ entries: [GrantedAsset.Permission], role: String) -> String {
        let parts = entries.filter { $0.roleId == role }.map {
            l.title($0.action) + ($0.approval ? l("（需审批）", " (approval)") : "")
        }
        return parts.isEmpty ? l("无权限", "No access") : parts.joined(separator: " / ")
    }

    @ViewBuilder private func reviewImpact(_ impact: PolicyImpact) -> some View {
        Text(title).fontWeight(.medium)
        if let change = impact.changes?.first {
            Text(ruleSummary(change.before) + " → " + ruleSummary(change.after)).settingsNote()
            if change.effective.isEmpty {
                Text(l("团队将无法访问这项资产。", "This team will have no access.")).settingsNote()
            }
        }
        ForEach(Array((impact.accessChanges ?? []).enumerated()), id: \.offset) { _, change in
            let project = hub.workspace.projects.first { $0.id == change.projectId }
            let team = project?.teams.first { $0.id == change.teamId }
            SettingsSection(
                title: [project?.name, team?.name, change.asset].compactMap { $0 }.joined(separator: " · "),
                symbol: "lock.shield"
            ) {
                Text(change.scope).settingsNote()
                ForEach(change.roles, id: \.roleId) { role in
                    let old = actions(change.before, role: role.roleId)
                    let new = actions(change.after, role: role.roleId)
                    Text(role.roleName).fontWeight(.medium)
                    Text(old == new ? new : old + " → " + new).settingsNote()
                }
            }
        }
        if let projects = impact.projects, !projects.isEmpty {
            Text(
                projects.compactMap { id in hub.workspace.projects.first { $0.id == id }?.name }.joined(
                    separator: " · ")
            ).settingsNote()
        }
        SettingsSection(
            title: l("受影响的任务", "Affected tasks") + " · \(impact.affected.count)", symbol: "list.bullet"
        ) {
            if impact.affected.isEmpty {
                Text(l("没有执行中或待审批的任务受影响。", "No active or pending tasks are affected.")).settingsNote()
            }
            ForEach(impact.affected, id: \.taskId) { item in
                let name = hub.workspace.projects.first { $0.id == item.projectId }?.name ?? ""
                SettingsRow(
                    title: name + " · #" + item.taskId.prefix(8),
                    detail: hub.taskAnywhere(item.taskId)?.displayTitle
                ) {
                    Text(TeamView.statusTitle(item.status, chinese: chinese)).settingsNote()
                }
            }
        }
        if !impact.affected.isEmpty {
            Label(
                l(
                    "确认后将停止这些任务的后续访问，并使旧批准失效。已完成的外部操作无法自动撤回。",
                    "This stops further access and invalidates pending approvals. Completed actions cannot be undone automatically."
                ),
                systemImage: "exclamationmark.triangle"
            ).settingsNote().notice()
        }
    }
}

struct ProjectField: View {
    let title: String
    @Binding var text: String
    var placeholder: String = ""
    var multiline = false
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.medium)
            if multiline {
                TextEditor(text: $text).scrollContentBackground(.hidden).focused($focused)
                    .padding(7).frame(height: 84).fieldBorder(focused: focused).accessibilityLabel(title)
            } else {
                TextField(placeholder, text: $text).textFieldStyle(.plain).focused($focused)
                    .padding(.horizontal, 10).frame(height: 31).fieldBorder(focused: focused).accessibilityLabel(
                        title)
            }
        }
    }
}

extension String {
    var projectTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct ProjectEditor: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let original: TeamProject?
    @State private var name = ""
    @State private var brief = ""
    @State private var archived = false
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese,
            title: original == nil ? l("新建项目", "New project") : l("管理项目", "Project settings"),
            action: original == nil ? l("创建项目", "Create project") : nil,
            disabled: name.projectTrimmed.isEmpty || name.count > 64 || brief.count > 3000
                || (archived && (original?.active ?? 0) > 0),
            height: original == nil ? 374 : 448,
            save: {
                let record = ProjectWrite.Project(
                    name: name, description: brief, expectedVersion: original?.version,
                    archived: original == nil ? nil : archived)
                let id = try await hub.mutate(
                    original.map { "projects/" + $0.id } ?? "projects",
                    method: original == nil ? "POST" : "PATCH", body: record)
                if let id, original == nil {
                    hub.selectProject(id)
                    hub.section = .overview
                }
            }
        ) {
            ProjectField(
                title: l("项目名称", "Name"), text: $name, placeholder: l("例如，品牌运营", "e.g. Brand operations"))
            ProjectField(title: l("工作说明（选填）", "Brief (optional)"), text: $brief, multiline: true)
            if let original {
                SettingsSwitch(
                    title: l("归档项目", "Archive project"),
                    detail: l("归档后只保留历史查看。", "Keep history available in read-only mode."), isOn: $archived
                )
                .disabled(original.active > 0)
                if original.active > 0 {
                    Text(l("请先处理进行中的任务和待审批请求。", "Resolve active tasks and approvals before archiving."))
                        .settingsNote()
                }
            } else {
                Label(
                    l("创建项目无需绑定代码仓库，团队和资产稍后添加。", "No repository required. Add teams and assets later."),
                    systemImage: "folder"
                ).settingsNote().notice()
            }
        }.onAppear {
            name = original?.name ?? ""
            brief = original?.description ?? ""
            archived = original?.archived ?? false
        }
    }
}

private struct TeamCreator: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let initial: TeamTemplate?
    @State private var templateID = ""
    @State private var name = ""
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var template: TeamTemplate? { hub.workspace.templates.first { $0.id == templateID } }

    var body: some View {
        ProjectForm(
            hub: hub, chinese: chinese, title: l("添加团队", "Add team"), action: l("创建团队", "Create team"),
            disabled: template == nil || name.projectTrimmed.isEmpty || name.count > 64, height: 424,
            save: {
                guard let pid = hub.project?.id, let source = template else { throw TeamError.changed }
                if let id = try await hub.mutate(
                    "projects/\(pid)/teams",
                    body: ProjectWrite.Team(name: name, templateId: source.id, templateVersion: source.version))
                {
                    hub.selectTeam(id)
                    hub.section = .teams
                }
            }
        ) {
            SettingsRow(title: l("当前项目", "Project")) { Text(hub.project?.name ?? "").foregroundStyle(.secondary) }
            SettingsRow(title: l("团队模板", "Template")) {
                SettingsSelector(
                    title: l("模板", "Template"), selection: $templateID, choices: hub.workspace.templates.map(\.id)
                ) { id in
                    hub.workspace.templates.first { $0.id == id }.map { $0.name + " · v\($0.version)" } ?? ""
                }
            }
            ProjectField(
                title: l("团队名称", "Team name"), text: $name, placeholder: l("例如，运营团队", "e.g. Content team"))
            if let template {
                SettingsRow(
                    title: l.title(template.workflow), detail: template.roles.map(\.name).joined(separator: " · ")
                ) { EmptyView() }
            }
            Label(
                l(
                    "仅复制当前模板版本。新团队默认没有资产访问权限。",
                    "Copies this template version. New teams start with no asset access."),
                systemImage: "lock.shield"
            ).settingsNote().notice()
        }.onAppear { templateID = initial?.id ?? hub.workspace.templates.first?.id ?? "" }
    }
}
