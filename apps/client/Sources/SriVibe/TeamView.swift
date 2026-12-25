import SwiftUI

struct TeamView: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var address = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var search = ""
    private enum Filter { case all, active, completed }
    @State private var filter = Filter.all
    @State private var pending: TeamTask?
    @State private var approve: Bool?
    @State private var showingDisconnect = false

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private var sectionTitle: [(String, TeamHub.Section)] {
        [
            (l("工作台", "Overview"), .overview), (l("任务", "Tasks"), .tasks),
            (l("审批", "Approvals"), .approvals), (l("服务端", "Server"), .settings),
        ]
    }
    private var connection: String {
        switch hub.connection {
        case .off: l("未连接", "Disconnected")
        case .online: l("在线", "Online")
        case .connecting: l("连接中", "Connecting")
        case .retrying: l("正在重连", "Reconnecting")
        }
    }
    private func label(_ state: String) -> String { Self.statusTitle(state, chinese: chinese) }
    static func statusTitle(_ state: String, chinese: Bool) -> String {
        let titles = [
            "queued": "排队中", "planning": "规划中", "coding": "编码中", "reviewing": "审核中",
            "building": "构建中", "awaiting_approval": "待审批", "awaiting_device": "等待 Mac",
            "approved": "已批准", "deploying": "部署中", "succeeded": "已完成", "failed": "执行失败",
            "needs_attention": "需人工处理", "cancelled": "已取消", "cancelling": "正在取消",
            "rejected": "已拒绝", "revoked": "已撤销批准", "expired": "已过期", "finishing": "正在完成",
        ]
        return chinese ? titles[state] ?? state : state.replacingOccurrences(of: "_", with: " ").capitalized
    }
    private func engineTitle(_ info: TeamInfo) -> String {
        if info.workflow == "coding" { return l("编码模式", "Coding") }
        if info.workflow == "rehearsal" { return l("本地演练", "Local rehearsal") }
        if info.onDevice == true { return l("Mac 本机模型", "On-device model") }
        return info.offline ? l("离线联调", "Offline test") : info.engine
    }
    private func color(_ task: TeamTask) -> Color {
        if task.awaiting || task.status == "needs_attention" { return .orange }
        if task.status == "succeeded" { return .green }
        if task.status == "failed" { return .red }
        return task.finished ? .secondary : .blue
    }
    private func stamp(_ date: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let value = parser.date(from: date) else {
            return date
        }
        return value.formatted(
            .dateTime.month().day().hour().minute().second().locale(
                Locale(identifier: chinese ? "zh_CN" : "en_US")))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(l("AI 团队", "AI Teams")).settingsTitle()
                Circle().fill(hub.online ? Color.green : .secondary).frame(width: 7, height: 7)
                Text(connection).foregroundStyle(.secondary)
                Spacer()
                if hub.enabled {
                    Button {
                        hub.reconnect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(SettingsAction(kind: .icon)).help(l("刷新", "Refresh"))
                }
                Button {
                    hub.composing = true
                } label: {
                    Label(l("新建任务", "New task"), systemImage: "plus")
                }.buttonStyle(SettingsAction(kind: .primary)).disabled(!hub.online)
            }.padding(.bottom, 18)
            HStack {
                Picker("", selection: $hub.section) {
                    ForEach(sectionTitle, id: \.1) { name, section in
                        Text(
                            name
                                + (section == .approvals && !hub.approvals.isEmpty
                                    ? " (\(hub.approvals.count))" : "")
                        ).tag(section)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 430)
                Spacer()
                if let info = hub.info {
                    Text(info.project + " · " + engineTitle(info))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }.padding(.bottom, 18)
            if let error = hub.error, !hub.composing {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button {
                        hub.error = nil
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.plain)
                }.padding(.bottom, 12)
            }
            Divider()
            switch hub.section {
            case .settings: settings
            case .overview: overview
            case .tasks, .approvals: tasks
            }
        }
        .padding(.top, 38).padding(.horizontal, 32)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            address = hub.address
            hub.chinese = chinese
        }
        .onChange(of: chinese) { _, value in hub.chinese = value }
        .onChange(of: hub.navigation) { _, _ in
            search = ""
            filter = .all
        }
        .onChange(of: hub.section) { _, _ in
            search = ""
            if hub.section != .tasks { filter = .all }
            secret = ""
        }
        .sheet(isPresented: $hub.composing) { composer }
        .alert(
            approve == nil
                ? (pending?.status == "approved"
                    ? l("撤销版本批准？", "Revoke release approval?") : l("取消这个任务？", "Cancel task?"))
                : (approve == true
                    ? l("批准此版本？", "Approve this version?") : l("拒绝此版本？", "Reject this version?")),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { task in
            Button(l("返回", "Back"), role: .cancel) {}
            Button(
                approve == true ? l("已核对预览，批准演练", "Verified preview, approve rehearsal") : l("确认", "Confirm"),
                role: approve == true ? nil : .destructive
            ) {
                let decision = approve
                Task { await hub.action(task, approve: decision) }
            }
        } message: { task in
            Text(
                "#" + task.shortID + " · " + task.displayTitle + "\n"
                    + (approve != nil
                        ? [task.artifact?.environment, task.artifact?.commit, task.artifact?.digest]
                            .compactMap { $0 }.joined(separator: "\n") : ""))
        }
    }

    private var settings: some View {
        SettingsPage {
            SettingsSection(title: l("连接 Agent Server", "Connect to Agent Server"), symbol: "server.rack") {
                TextField(l("服务地址", "Server URL"), text: $address)
                SecureField(l("访问令牌", "Access token"), text: $secret)
                Text(
                    l(
                        "仅本机允许 HTTP。令牌用钥匙串中的密钥加密保存，切换地址时请重新输入。",
                        "HTTP is limited to loopback. Tokens are encrypted with a Keychain key. Re-enter the token to change servers."
                    )
                ).settingsNote()
                HStack {
                    if hub.enabled {
                        Button(l("停用并清除连接", "Disconnect and forget"), role: .destructive) {
                            showingDisconnect = true
                        }
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button(l("测试并连接", "Test & connect")) {
                        busy = true
                        Task {
                            if await hub.configure(address: address, token: secret) {
                                secret = ""
                                hub.section = .overview
                            }
                            busy = false
                        }
                    }.buttonStyle(SettingsAction(kind: .primary)).disabled(
                        busy || secret.isEmpty || address.isEmpty)
                }
            }.disabled(busy).alert(
                l("清除本机令牌和任务缓存？", "Forget token and local cache?"), isPresented: $showingDisconnect
            ) {
                Button(l("取消", "Cancel"), role: .cancel) {}
                Button(l("停用", "Disconnect"), role: .destructive) {
                    hub.disable()
                    secret = ""
                }
            } message: {
                Text(l("服务端的任务将继续执行。", "Tasks will continue on the server."))
            }
            if hub.enabled {
                SettingsSection(title: l("当前连接", "Current connection"), symbol: "network") {
                    LabeledContent(l("地址", "Address"), value: hub.address)
                    LabeledContent(l("项目", "Project"), value: hub.info?.project ?? "—")
                    LabeledContent(l("执行方式", "Workflow"), value: hub.info.map(engineTitle) ?? "—")
                    if let stats = hub.statistics, hub.online {
                        DisclosureGroup(l("服务端统计", "Server statistics")) {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent(l("全部任务", "Total tasks"), value: String(stats.tasks))
                                LabeledContent(l("排队中", "Queued"), value: String(stats.queued))
                                LabeledContent(
                                    l("待审批", "Pending approval"), value: String(stats.awaitingApproval))
                                LabeledContent(
                                    l("最长待审批时间", "Oldest pending approval"),
                                    value: stats.oldestApprovalSeconds.map {
                                        Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond))
                                    } ?? "—")
                                LabeledContent(
                                    l("平均排队时间", "Mean queue time"),
                                    value: stats.meanQueueMs.map { "\(Int($0)) ms" } ?? "—")
                                LabeledContent(l("返工次数", "Rework rounds"), value: String(stats.reworks))
                                LabeledContent(l("工具调用次数", "CLI calls"), value: String(stats.cliCalls))
                                if stats.cliCalls > 0 {
                                    LabeledContent(
                                        l("已记录的输入 Token", "Known CLI input tokens"),
                                        value: stats.knownCLIInputTokens.map(String.init) ?? "—")
                                    LabeledContent(
                                        l("已记录的输出 Token", "Known CLI output tokens"),
                                        value: stats.knownCLIOutputTokens.map(String.init) ?? "—")
                                    LabeledContent(
                                        l("用量不完整的调用", "Calls with incomplete usage"),
                                        value: stats.unmeteredCalls.map(String.init) ?? "—")
                                }
                                LabeledContent(
                                    l("失败率", "Failure rate"),
                                    value: stats.failureRate?.formatted(
                                        .percent.precision(.fractionLength(1))) ?? "—")
                                LabeledContent(
                                    l("待同步事件", "Events pending sync"),
                                    value: stats.eventsAfterCursor.map(String.init) ?? "—")
                                LabeledContent(
                                    l("可用磁盘空间", "Free disk space"),
                                    value: ByteCountFormatter.string(
                                        fromByteCount: stats.diskFreeBytes, countStyle: .file))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .task(id: hub.online) { await hub.refreshStatistics() }
            }
            Text(
                l(
                    "助手模式下说“让开发团队检查版本页面”提交任务，或说“查看团队任务”打开工作台。",
                    "In Assistant mode, say “Ask the dev team to check the version page” or “Show team tasks”."
                )
            ).settingsNote()
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !hub.enabled {
                    ContentUnavailableView {
                        Label(l("连接你的 AI 团队", "Connect your AI team"), systemImage: "person.2")
                    } description: {
                        Text(
                            l(
                                "连接后，在这里提交需求、查看执行进度和审批版本。",
                                "Submit requests, follow progress and review releases here."))
                    } actions: {
                        Button(l("设置服务端", "Set up server")) { hub.section = .settings }.buttonStyle(
                            SettingsAction(kind: .primary))
                    }.frame(minHeight: 340)
                } else {
                    HStack(spacing: 16) {
                        metric("clock", l("执行中", "Active"), hub.running.count, .blue, .tasks)
                        metric(
                            "checkmark.seal", l("待审批", "Pending approval"), hub.approvals.count, .orange,
                            .approvals)
                        metric(
                            "checkmark.circle", l("已完成", "Completed"),
                            hub.items.filter { $0.status == "succeeded" }.count, .green, .tasks)
                    }
                    if hub.next != nil { Text(l("统计范围为已加载任务。", "Counts cover loaded tasks.")).settingsNote() }
                    if hub.info?.onDevice == true && hub.info?.workflow == "plan" {
                        Text(
                            l(
                                "使用 Mac 本机模型生成方案，不会修改项目。",
                                "Plans run on this Mac. Project files stay unchanged.")
                        ).settingsNote()
                    } else if hub.info?.workflow == "rehearsal" {
                        Text(
                            l(
                                "本地演练使用固定的版本页示例。审批只影响隔离目录。",
                                "This rehearsal uses a sample version page. Approval only changes the isolated directory."
                            )
                        ).settingsNote()
                    } else if hub.info?.offline == true {
                        Text(
                            l(
                                "当前为离线联调。仅演示工作流，不会发布到生产环境。",
                                "Offline test. No production release will be made.")
                        ).settingsNote()
                    }
                    SettingsSection(title: l("最近任务", "Recent tasks"), symbol: "clock.arrow.circlepath") {
                        if hub.items.isEmpty {
                            Text(l("还没有任务。点击右上角新建任务。", "No tasks yet. Use New task to get started."))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(hub.items.prefix(8)) { task in
                            Button {
                                hub.selection = task.id
                                hub.section = .tasks
                            } label: {
                                HStack(spacing: 12) {
                                    Circle().fill(color(task)).frame(width: 8, height: 8)
                                    Text(task.displayTitle).lineLimit(1)
                                    Spacer()
                                    Text(label(task.status)).foregroundStyle(color(task))
                                    Text(stamp(task.updatedAt)).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(.vertical, 24)
        }
    }

    private func metric(
        _ symbol: String, _ title: String, _ count: Int, _ tint: Color, _ section: TeamHub.Section
    ) -> some View {
        Button {
            filter = section == .approvals ? .all : (symbol == "clock" ? .active : .completed)
            hub.section = section
        } label: {
            HStack {
                Label(title, systemImage: symbol).foregroundStyle(tint)
                Spacer()
                Text("\(count)").font(.title2.weight(.semibold)).monospacedDigit()
            }.padding(16).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private var tasks: some View {
        let approvals = hub.section == .approvals
        let filtered =
            switch filter {
            case .all: hub.items
            case .active: hub.running
            case .completed: hub.items.filter { $0.status == "succeeded" }
            }
        let visible = (approvals ? hub.approvals : filtered).filter {
            search.isEmpty || $0.prompt.localizedCaseInsensitiveContains(search) || $0.id.contains(search)
                || label($0.status).localizedCaseInsensitiveContains(search)
        }
        let active = visible.first(where: { $0.id == hub.selection }) ?? visible.first
        return HStack(spacing: 0) {
            VStack(spacing: 12) {
                if !approvals {
                    Picker(l("状态", "Status"), selection: $filter) {
                        Text(l("全部", "All")).tag(Filter.all)
                        Text(l("执行中", "Active")).tag(Filter.active)
                        Text(l("已完成", "Done")).tag(Filter.completed)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
                }
                TextField(l("搜索已加载的任务", "Search loaded tasks"), text: $search)
                    .textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(visible) { task in
                            let selected = task.id == active?.id
                            Button {
                                hub.selection = task.id
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(task.displayTitle).font(.body.weight(.medium)).lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    HStack {
                                        Text(label(task.status)).foregroundStyle(color(task))
                                        Spacer()
                                        Text("#" + task.shortID).monospaced().foregroundStyle(.secondary)
                                    }.font(.caption)
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8)
                                    )
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if !approvals, hub.next != nil {
                            Button(l("加载更多", "Load more")) { Task { await hub.loadMore() } }
                                .disabled(!hub.online)
                        }
                    }
                }
            }.padding(.vertical, 16).padding(.trailing, 14).frame(width: 248)
            Divider()
            if let task = active {
                detail(task).id(task.id)
            } else {
                ContentUnavailableView(
                    approvals ? l("暂无待审批版本", "No approvals pending") : l("没有匹配的任务", "No matching tasks"),
                    systemImage: approvals ? "checkmark.seal" : "list.bullet")
            }
        }
    }

    private func detail(_ task: TeamTask) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(task.prompt).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(label(task.status)).foregroundStyle(color(task))
                    let source =
                        ["voice": l("语音", "Voice"), "mac": "Mac", "telegram": "Telegram"][task.source]
                        ?? task.source
                    Text("#" + task.shortID + " · " + source).foregroundStyle(.secondary)
                    Spacer()
                    if task.canCancel || task.status == "approved" {
                        Button(
                            task.status == "approved"
                                ? l("撤销批准", "Revoke approval") : l("取消任务", "Cancel task"), role: .destructive
                        ) {
                            approve = nil
                            pending = task
                        }
                        .disabled(!hub.online)
                    }
                }
                if let error = task.failureMessage(chinese: chinese) {
                    let step = task.failedStep.map { label($0) + " · " } ?? ""
                    Label(step + error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let artifact = task.artifact {
                    SettingsSection(title: l("版本与审批", "Release review"), symbol: "checkmark.shield") {
                        HStack {
                            Text(
                                artifact.environment == "local-rehearsal"
                                    ? l("本地演练", "Local rehearsal") : artifact.environment)
                            Spacer()
                            Text("Git · " + String(artifact.commit.prefix(12))).font(.callout.monospaced())
                        }
                        if let review = task.reviews?.last, review.approved {
                            Label(review.notes, systemImage: "checkmark.circle").foregroundStyle(.green)
                        }
                        if let approval = task.approval {
                            LabeledContent(
                                approval.decision == "approve"
                                    ? l("批准人", "Approved by") : l("拒绝人", "Rejected by"),
                                value: approval.actor + " · " + stamp(approval.time))
                        }
                        if let revocation = task.revocation {
                            LabeledContent(
                                l("撤销人", "Revoked by"),
                                value: revocation.actor + " · " + stamp(revocation.time))
                        }
                        if let deployment = task.deployment {
                            if deployment.healthy {
                                Label(
                                    l("发布后检查通过", "Post-release check passed"), systemImage: "checkmark.circle"
                                ).foregroundStyle(.green)
                            } else if deployment.status == "rolled_back" {
                                Label(
                                    l("已回滚本地演练版本", "Local release rolled back"),
                                    systemImage: "arrow.uturn.backward.circle"
                                ).foregroundStyle(.orange)
                            }
                        }
                        if task.awaiting {
                            Text(l("核对以下预览和版本后再批准。", "Verify the preview and version before approval."))
                                .settingsNote()
                            if let url = hub.previewURL(task) {
                                Link(destination: url) {
                                    Label(l("在浏览器中预览", "Preview in browser"), systemImage: "safari")
                                }
                            }
                            DisclosureGroup(l("产物摘要与源码", "Digest and source")) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("SHA-256 · " + artifact.digest)
                                    Text(artifact.preview)
                                }.font(.caption.monospaced()).notice()
                            }
                            HStack {
                                if let expires = task.expiresAt {
                                    Text(
                                        l("截止 ", "Expires ")
                                            + Date(timeIntervalSince1970: Double(expires)).formatted(
                                                .dateTime.month().day().hour().minute().locale(
                                                    Locale(identifier: chinese ? "zh_CN" : "en_US")))
                                    )
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(l("拒绝", "Reject"), role: .destructive) {
                                    approve = false
                                    pending = task
                                }
                                Button(l("批准版本", "Approve")) {
                                    approve = true
                                    pending = task
                                }
                                .buttonStyle(SettingsAction(kind: .primary))
                                .disabled(hub.previewURL(task) == nil)
                            }.disabled(!hub.online)
                        }
                    }
                }
                SettingsSection(title: l("执行进度", "Progress"), symbol: "list.bullet") {
                    ForEach(Array(task.steps.enumerated()), id: \.offset) { index, step in
                        HStack {
                            Circle().fill(
                                index == task.steps.count - 1 ? color(task) : Color.secondary.opacity(0.4)
                            ).frame(width: 7, height: 7)
                            Text(label(step.status))
                            Spacer()
                            if let duration = step.durationMs {
                                Text("\(duration) ms").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(stamp(step.time)).foregroundStyle(.secondary)
                        }
                    }
                    if task.steps.isEmpty { Text(label(task.status)) }
                }
                if !task.output.isEmpty {
                    SettingsSection(title: l("团队反馈", "Team response"), symbol: "text.bubble") {
                        Text(task.output).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let reviews = task.reviews, !reviews.isEmpty {
                    SettingsSection(title: l("审核记录", "Review history"), symbol: "checklist") {
                        ForEach(reviews, id: \.attempt) { review in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(l("第 \(review.attempt) 轮", "Round \(review.attempt)"))
                                    Text(review.approved ? l("通过", "Passed") : l("返工", "Changes requested"))
                                        .foregroundStyle(review.approved ? Color.green : .orange)
                                    Spacer()
                                    Text(String(review.commit.prefix(8))).monospaced().foregroundStyle(
                                        .secondary)
                                }
                                Text(review.notes).textSelection(.enabled)
                                if let check = review.validation {
                                    Text(
                                        "\(check.command) · " + l("退出码", "Exit")
                                            + " \(check.exitCode) · \(check.durationMs) ms"
                                    ).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        .help("SHA-256 · " + check.evidenceDigest)
                                }
                            }
                        }
                    }
                }
                if let diff = task.diff {
                    DisclosureGroup(l("代码变更", "Changes")) { Text(diff).font(.caption.monospaced()) }
                }
                if let sessions = task.sessions, !sessions.isEmpty {
                    DisclosureGroup(l("工具会话", "Tool sessions")) {
                        ForEach(Array(sessions.enumerated()), id: \.offset) { _, session in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(session.tool) · \(session.role) · #\(session.attempt)")
                                if let id = session.sessionId { Text(id) }
                                if let uid = session.uid { Text("UID · " + String(uid)) }
                                Text(session.directory)
                                if let origin = session.resumedFrom {
                                    Text(l("续接自 · ", "Resumed from · ") + origin)
                                }
                                if let exit = session.exitCode, let ms = session.durationMs {
                                    Text(l("退出码 ", "Exit ") + "\(exit) · \(ms) ms")
                                }
                                if let usage = session.tokens, let input = usage["input_tokens"],
                                    let output = usage["output_tokens"]
                                {
                                    Text("Tokens · ↑ \(input) ↓ \(output)")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).font(.caption.monospaced())
                        }
                    }
                }
                DisclosureGroup(l("运行信息", "Run details")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Task · " + task.id)
                        Text("Run · " + task.runId)
                        if let id = task.flowId { Text("Flow · " + id) }
                        if let name = task.toolName { Text(l("工具 · ", "Tool · ") + name) }
                        if let id = task.releaseId { Text("Release · " + id) }
                        if let digest = task.artifact?.digest { Text("SHA-256 · " + digest) }
                        if let baseline = task.baseline { Text("Base · " + baseline) }
                        if let commit = task.commit { Text("Commit · " + commit) }
                        if let branch = task.branch { Text("Git · " + branch) }
                        if let session = task.sessionId { Text("Session · " + session) }
                        if let build = task.build { Text("\(build.command) · \(build.bytes) B") }
                        if let tools = task.allowedTools, !tools.isEmpty {
                            Text(tools.joined(separator: " · "))
                        }
                        if let criteria = task.acceptance { Text(criteria.joined(separator: "\n")) }
                    }.font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.textSelection(.enabled).padding(.leading, 22).padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.settingsControls()
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(l("新建任务", "New task")).font(.title2.weight(.semibold))
            if let info = hub.info {
                Text(
                    info.project + " · " + engineTitle(info)
                )
                .foregroundStyle(.secondary)
                if info.workflow == "rehearsal" {
                    Text(l("本次只演练示例版本页，不会修改实际项目。", "This rehearses the example version page only."))
                        .settingsNote()
                } else if info.workflow == "coding" {
                    Text(
                        l(
                            "将调用编码工具并在独立分支提交改动，可能产生模型费用。",
                            "Coding tools will commit to a separate branch. Model fees may apply.")
                    ).settingsNote()
                }
            }
            TextEditor(text: $hub.draft).font(.body).padding(8).fieldBorder().frame(height: 130)
            if let error = hub.error { Text(error).foregroundStyle(.orange) }
            HStack {
                Text("\(hub.draft.count) / 8000").foregroundStyle(.secondary)
                Spacer()
                Button(l("取消", "Cancel")) { hub.composing = false }.keyboardShortcut(.cancelAction).disabled(
                    hub.sending)
                Button(l("提交任务", "Submit")) {
                    Task {
                        do {
                            _ = try await hub.submit(hub.draft)
                            hub.draft = ""
                            hub.composing = false
                            search = ""
                            filter = .all
                        } catch { hub.error = hub.describe(error) }
                    }
                }.buttonStyle(SettingsAction(kind: .primary))
                    .disabled(
                        !hub.online || hub.sending
                            || hub.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || hub.draft.count > 8000)
            }
        }.frame(width: 460).padding(24).interactiveDismissDisabled(hub.sending)
    }
}
