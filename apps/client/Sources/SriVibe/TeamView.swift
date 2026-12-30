import SwiftUI

struct TeamView: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @FocusState private var searching: Bool
    private var search: String {
        get { hub.taskSearch }
        nonmutating set { hub.taskSearch = newValue }
    }
    private var filter: Filter {
        get { Filter(rawValue: hub.taskFilter) ?? .all }
        nonmutating set { hub.taskFilter = newValue.rawValue }
    }

    private enum Filter: String, CaseIterable { case all, active, completed }

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    private var sections: [(name: String, symbol: String, page: TeamHub.Section)] {
        let count = hub.approvals.count
        let settings = (l("服务端", "Server"), "server.rack", TeamHub.Section.settings)
        if hub.supportsProjects && hub.section.global {
            return [
                (l("全局资产库", "Asset library"), "square.stack.3d.up", .library),
                (l("团队模板", "Team templates"), "square.grid.3x2", .templates),
                settings,
            ]
        }
        var result: [(String, String, TeamHub.Section)] = [
            (l("工作台", "Overview"), "square.grid.2x2", .overview),
            (l("任务", "Tasks"), "list.bullet", .tasks),
            (l("审批", "Approvals") + (count > 0 ? " (\(count))" : ""), "checkmark.seal", .approvals),
        ]
        if hub.supportsProjects {
            result += [
                (l("团队","Teams"),"person.2",.teams),
                (l("资产权限","Assets"),"lock.shield",.assets),
                (l("项目设置","Project"),"gearshape",.project),
            ]
        } else { result.append(settings) }
        return result
    }

    private var connection: String {
        switch hub.connection {
        case .off: l("未连接", "Disconnected")
        case .online: l("在线", "Online")
        case .connecting: l("连接中", "Connecting")
        case .retrying: l("正在重连", "Reconnecting")
        }
    }

    static func statusTitle(_ state: String, chinese: Bool) -> String {
        let titles = [
            "queued": "排队中", "planning": "规划中", "coding": "编码中", "reviewing": "审核中",
            "building": "构建中", "awaiting_approval": "待审批", "awaiting_device": "等待 Mac",
            "approved": "已批准", "deploying": "部署中", "succeeded": "已完成", "failed": "执行失败",
            "needs_attention": "需人工处理", "cancelled": "已取消", "cancelling": "正在取消",
            "rejected": "已拒绝", "revoked": "已撤销", "expired": "已过期", "finishing": "正在完成",
        ]
        return chinese ? titles[state] ?? state : state.replacingOccurrences(of: "_", with: " ").capitalized
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                header
                if hub.enabled { navigation }
                if let error = hub.error, !hub.composing {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled)
                        Spacer()
                        Button { hub.error = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(SettingsAction(kind: .icon))
                            .accessibilityLabel(l("关闭提示", "Dismiss"))
                    }
                    .settingsNote().notice()
                }
            }
            .settingsColumn().padding(.top, KMTheme.inset).padding(.bottom, KMTheme.pageGap)

            if hub.enabled && (hub.section == .tasks || hub.section == .approvals) {
                taskBrowser.settingsColumn().padding(.bottom, 24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: KMTheme.pageGap) {
                        if !hub.enabled || hub.section == .settings {
                            TeamServerSettings(hub: hub, chinese: chinese)
                        } else if hub.supportsProjects && hub.section != .overview {
                            TeamProjectPages(hub: hub, chinese: chinese)
                        } else {
                            overview
                        }
                    }
                    .settingsColumn().padding(.bottom, 38)
                }
                .id("\(hub.workspace.projectID ?? "")/\(hub.section)")
            }
        }
        .settingsControls()
        .background(KMTheme.canvas)
        .onAppear { hub.chinese = chinese }
        .onChange(of: chinese) { _, value in hub.chinese = value }
        .onChange(of: hub.navigation) { resetFilters() }
        .onChange(of: hub.section) { _, section in
            if !hub.supportsProjects {
                search = ""
                if section != .tasks { filter = .all }
            }
        }
        .sheet(item: $hub.panel) { panel in
            ProjectPanelView(hub: hub, chinese: chinese, panel: panel)
        }
        .sheet(isPresented: $hub.composing, onDismiss: { hub.routeReview = nil }) {
            if let review = hub.routeReview {
                ReviewTeamRoute(hub: hub, chinese: chinese, review: review)
            } else {
                TeamTaskComposer(hub: hub, chinese: chinese, onSubmitted: resetFilters)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            let global = hub.supportsProjects && hub.section.global
            Text(global ? l("全局管理","Manage") : l("AI 团队", "AI Teams")).settingsTitle().fixedSize()
            if hub.supportsProjects && !global {
                Text("/").font(.title2.weight(.light)).foregroundStyle(.tertiary)
                TeamProjectPicker(hub:hub, chinese:chinese)
            }
            Spacer(minLength: 2)
            StatusLine(title: connection, active: hub.online)
            if hub.enabled {
                Button { hub.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(SettingsAction(kind: .icon))
                    .accessibilityLabel(l("刷新", "Refresh")).help(l("刷新", "Refresh"))
                if hub.supportsProjects {
                    Button { hub.section = global ? .overview : .library } label: {
                        Label(global ? l("返回项目","Back") : l("全局管理","Manage"),
                              systemImage:global ? "chevron.left" : "gearshape")
                    }.fixedSize()
                }
                if !global {
                    let needsTeam = hub.supportsProjects && hub.activeTeam == nil
                    Button {
                        if needsTeam { hub.panel = .team(nil) }
                        else { hub.composing = true }
                    } label: {
                        Label(needsTeam ? l("添加团队","Add team") : l("新建任务", "New task"), systemImage: "plus")
                    }
                    .fixedSize().buttonStyle(SettingsAction(kind: .primary))
                    .disabled(!hub.online || hub.project?.archived == true)
                }
            }
        }
    }

    private var navigation: some View {
        ViewThatFits(in: .horizontal) {
            navigationRow(icons:true)
            navigationRow(icons:false)
        }
    }

    private func navigationRow(icons:Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(sections, id: \.page) { entry in
                if icons {
                    SidebarItem(title: entry.name, symbol: entry.symbol, selected: entry.page == hub.section,
                                compact: false) { hub.section = entry.page }
                    .fixedSize()
                } else {
                    Button { hub.section = entry.page } label: {
                        Text(entry.name).lineLimit(1).padding(.horizontal,10).frame(height:34)
                    }.buttonStyle(SettingsSelectionStyle(selected: entry.page == hub.section))
                }
            }
            Spacer(minLength: 8)
            if let info = hub.info, !hub.supportsProjects {
                let detail = info.project + " · " + info.engineTitle(chinese: chinese)
                Text(detail).lineLimit(1).truncationMode(.middle).settingsNote().help(detail)
            }
        }
    }

    @ViewBuilder private var overview: some View {
        if let project = hub.project {
            TeamProjectOverview(hub:hub, project:project, chinese:chinese)
        }
        SettingsSection(title: l("任务概览", "Task summary"), symbol: "list.bullet") {
            SettingsLink(title: l("执行中", "Active"), value: String(hub.running.count)) {
                filter = .active
                hub.section = .tasks
            }
            SettingsLink(title: l("待审批", "Pending approval"), value: String(hub.approvals.count)) {
                hub.section = .approvals
            }
            SettingsLink(title: l("已完成", "Completed"), value: String(completed.count)) {
                filter = .completed
                hub.section = .tasks
            }
            if hub.next != nil {
                Text(l("仅统计已加载的任务。", "Counts cover loaded tasks.")).settingsNote()
            }
            if let note = workflowNote {
                Label(note, systemImage: "info.circle").settingsNote().notice()
            }
        }
        SettingsSection(title: l("最近任务", "Recent tasks"), symbol: "clock.arrow.circlepath") {
            if hub.items.isEmpty {
                Text(noTasks).settingsNote()
            }
            ForEach(hub.items.prefix(8)) { task in
                Button {
                    resetFilters()
                    hub.selection = task.id
                    hub.section = .tasks
                } label: {
                    HStack(spacing: 12) {
                        Text(task.displayTitle).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 0)
                        if let team = task.teamName { Text(team).settingsNote().lineLimit(1) }
                        TeamTaskStatus(task: task, chinese: chinese)
                        Text(teamTimestamp(task.updatedAt, chinese: chinese))
                            .monospacedDigit().settingsNote()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 6)
                }
                .buttonStyle(SettingsAction(kind: .row))
            }
        }
    }

    private var workflowNote: String? {
        guard let info = hub.info else { return nil }
        if hub.supportsProjects && hub.activeTeam?.legacy != true {
            return info.engine == "demo" || hub.activeTeam?.model == "offline"
              ? l("当前使用离线联调模型。","Using an offline test model.") : nil
        }
        if info.onDevice == true && info.workflow == "plan" {
            return l("使用 Mac 本机模型生成方案，不会修改项目。", "Plans run on this Mac. Project files stay unchanged.")
        }
        if info.workflow == "rehearsal" {
            return l("本地演练使用示例版本页，审批只影响隔离目录。",
                     "This rehearsal uses a sample version page. Approval only changes the isolated directory.")
        }
        if info.offline {
            return l("离线联调仅演示工作流，不会发布到生产环境。", "Offline test. No production release will be made.")
        }
        return nil
    }

    private var noTasks: String {
        hub.online
            ? l("还没有任务。点击右上角的「新建任务」开始。", "No tasks yet. Use New task to get started.")
            : l("连接服务端后将同步任务。", "Tasks will sync when the server connects.")
    }

    private func resetFilters() {
        search = ""
        filter = .all
        hub.teamFilter = ""
    }

    private var completed: [TeamTask] { hub.items.filter { $0.status == "succeeded" } }

    private var visibleTasks: [TeamTask] {
        let candidates: [TeamTask]
        if hub.section == .approvals {
            candidates = hub.approvals
        } else {
            candidates = switch filter {
            case .all: hub.items
            case .active: hub.running
            case .completed: completed
            }
        }
        let scoped = hub.teamFilter.isEmpty || hub.section == .approvals
            ? candidates : candidates.filter { $0.teamId == hub.teamFilter }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return scoped }
        return scoped.filter {
            $0.prompt.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
                || Self.statusTitle($0.status, chinese: chinese).localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder private var taskBrowser: some View {
        let approvals = hub.section == .approvals
        let visible = visibleTasks
        let active = visible.first { $0.id == hub.selection } ?? visible.first
        let isEmpty = approvals ? hub.approvals.isEmpty : hub.items.isEmpty && hub.next == nil
        if isEmpty {
            SettingsSection(title: approvals ? l("待审批操作", "Approvals") : l("全部任务", "All tasks"),
                            symbol: approvals ? "checkmark.seal" : "list.bullet") {
                Text(approvals ? l("暂无待审批操作。", "No pending approvals.") : noTasks)
                    .settingsNote()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        searchField
                        if !approvals {
                            SettingsSelector(title: l("状态", "Status"), selection: Binding(get:{filter},set:{filter=$0}), choices: Filter.allCases) {
                                switch $0 {
                                case .all: l("全部", "All")
                                case .active: l("执行中", "Active")
                                case .completed: l("已完成", "Done")
                                }
                            }
                            .fixedSize()
                        }
                    }
                    if !approvals, let teams = hub.project?.teams, teams.count > 1 {
                        SettingsSelector(title:l("团队","Team"),selection:$hub.teamFilter,choices:[""]+teams.map(\.id)) { id in
                            teams.first { $0.id == id }?.name ?? l("全部团队","All teams")
                        }
                    }
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(visible) { task in
                                taskRow(task, selected: task.id == active?.id)
                            }
                            if !approvals, hub.next != nil {
                                Button(l("加载更多", "Load more")) { Task { await hub.loadMore() } }
                                    .buttonStyle(SettingsAction(kind: .text))
                                    .disabled(!hub.online)
                            }
                        }
                    }
                }
                .frame(width: 236)
                Divider()
                if let task = active {
                    TeamTaskDetail(hub: hub, task: task, chinese: chinese).id(task.id)
                } else {
                    SettingsSection(title: l("没有匹配的任务", "No matching tasks"), symbol: "magnifyingglass") {
                        Button(l("清除筛选", "Clear filters"), action: resetFilters)
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(l("搜索任务", "Search tasks"), text: $hub.taskSearch)
                .textFieldStyle(.plain).focused($searching)
                .help(l("在已加载的任务中搜索", "Search loaded tasks"))
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel(l("清除搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 9).frame(height: 30).fieldBorder(focused: searching)
    }

    private func taskRow(_ task: TeamTask, selected: Bool) -> some View {
        Button { hub.selection = task.id } label: {
            VStack(alignment: .leading, spacing: 7) {
                Text(task.displayTitle).fontWeight(selected ? .semibold : .medium)
                    .lineLimit(2).multilineTextAlignment(.leading)
                if let team = task.teamName { Text(team).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 5) {
                    TeamTaskStatus(task: task, chinese: chinese)
                    Spacer(minLength: 0)
                    Text("#" + task.shortID).monospaced().font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(SettingsSelectionStyle(selected: selected))
    }
}

extension TeamInfo {
    func engineTitle(chinese: Bool) -> String {
        if workflow == "coding" { return chinese ? "编码模式" : "Coding" }
        if workflow == "rehearsal" { return chinese ? "本地演练" : "Local rehearsal" }
        if onDevice == true { return chinese ? "Mac 本机模型" : "On-device model" }
        return offline ? (chinese ? "离线联调" : "Offline test") : engine
    }
}

struct TeamTaskStatus: View {
    let task: TeamTask
    let chinese: Bool

    var body: some View {
        StatusLine(title: TeamView.statusTitle(task.status, chinese: chinese), color: task.statusColor)
            .fixedSize()
    }
}

extension TeamTask {
    var statusColor: Color {
        if awaiting || status == "needs_attention" { return .orange }
        if status == "succeeded" { return .green }
        if status == "failed" { return .red }
        return finished ? .secondary : KMTheme.blue
    }
}

func teamTimestamp(_ date: String, chinese: Bool, timeOnly: Bool = false) -> String {
    guard let value = (try? Date(date, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(date, strategy: .iso8601)) else { return date }
    let locale = Locale(identifier: chinese ? "zh_CN" : "en_US")
    if timeOnly { return value.formatted(.dateTime.hour().minute().second().locale(locale)) }
    return value.formatted(.dateTime.month().day().hour().minute().locale(locale))
}

struct TeamTaskComposer: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let onSubmitted: () -> Void
    @FocusState private var editing: Bool

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(l("新建任务", "New task")).font(.title2.weight(.semibold)).fixedSize()
                Spacer()
                if let project = hub.project {
                    Text(project.name).lineLimit(1).truncationMode(.middle).settingsNote()
                } else if let info = hub.info {
                    Text(info.project + " · " + info.engineTitle(chinese: chinese))
                        .lineLimit(1).truncationMode(.middle).settingsNote()
                }
            }
            if hub.supportsProjects {
                ProjectTaskScope(hub:hub,chinese:chinese)
            }
            if hub.info?.workflow == "rehearsal" && (!hub.supportsProjects || hub.activeTeam?.legacy == true) {
                Text(l("本次只演练示例版本页，不会修改实际项目。", "This rehearses the example version page only."))
                    .settingsNote()
            } else if hub.info?.workflow == "coding" && (!hub.supportsProjects || hub.activeTeam?.legacy == true) {
                Text(l("将调用编码工具并在独立分支提交改动，可能产生模型费用。",
                       "Coding tools will commit to a separate branch. Model fees may apply.")).settingsNote()
            }
            let prompt = l("描述你希望团队完成的任务", "Describe the task for your team")
            TextEditor(text: $hub.draft)
                .scrollContentBackground(.hidden)
                .focused($editing).disabled(hub.sending)
                .accessibilityLabel(prompt)
                .overlay(alignment: .topLeading) {
                    if hub.draft.isEmpty {
                        Text(prompt).foregroundStyle(.tertiary).padding(.horizontal, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(10).frame(height: 140).fieldBorder(focused: editing)
            if let error = hub.error {
                Label(error, systemImage: "exclamationmark.triangle").settingsNote().notice()
            }
            HStack(spacing: 10) {
                Text("\(hub.draft.count) / 8000").font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(hub.draft.count > 8000 ? Color.red : .secondary)
                Spacer()
                if hub.sending { ProgressView().controlSize(.small) }
                Button(l("取消", "Cancel")) { hub.taskAssets = []; hub.composing = false }
                    .keyboardShortcut(.cancelAction).disabled(hub.sending)
                Button(l("提交任务", "Submit")) {
                    let pid = hub.workspace.projectID
                    let tid = hub.workspace.teamID
                    let text = hub.draft
                    let assets = hub.taskAssets
                    Task {
                        do {
                            guard pid == hub.workspace.projectID && tid == hub.workspace.teamID else { return }
                            _ = try await hub.submit(text, assets: assets)
                            guard pid == hub.workspace.projectID && tid == hub.workspace.teamID else { return }
                            hub.draft = ""
                            hub.composing = false
                            onSubmitted()
                        } catch { hub.error = hub.describe(error) }
                    }
                }
                .buttonStyle(SettingsAction(kind: .primary))
                .disabled(!hub.online || hub.sending || hub.draft.count > 8000
                            || (hub.supportsProjects && (hub.activeTeam == nil || hub.project?.archived == true))
                            || hub.taskAssets.contains { $0.candidate?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == true }
                            || hub.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: hub.supportsProjects ? 540 : 460).padding(24)
        .settingsControls().interactiveDismissDisabled(hub.sending)
        .onAppear { editing = true }
    }
}
