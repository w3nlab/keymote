import SwiftUI

struct TeamTaskDetail: View {
    @ObservedObject var hub: TeamHub
    let task: TeamTask
    let chinese: Bool

    @State private var pending: TeamTask?
    @State private var approve: Bool?
    @State private var expandedPrompt = false
    @State private var clippedPrompt = false

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private func label(_ status: String) -> String { TeamView.statusTitle(status, chinese: chinese) }
    private func stamp(_ date: String) -> String { teamTimestamp(date, chinese: chinese) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                summary
                if let operations = task.operations, !operations.isEmpty {
                    ProjectOperationReview(hub:hub,task:task,chinese:chinese)
                }
                if let roles = task.roleSteps, !roles.isEmpty {
                    SettingsSection(title:l("角色进度","Team progress"),symbol:"person.2") {
                        ForEach(roles,id:\.roleId) { role in
                            SettingsRow(title:role.name) {
                                Text(role.status == "running" ? l("执行中","Running") : label(role.status)).settingsNote()
                            }
                        }
                    }
                }
                if let artifact = task.artifact { release(artifact) }
                if !task.output.isEmpty {
                    SettingsSection(title: l("团队反馈", "Team response"), symbol: "text.bubble") {
                        Text(task.output).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                }
                progress
                if let reviews = task.reviews, !reviews.isEmpty { history(reviews) }
                runDetails
            }
            .textSelection(.enabled)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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

    private var prompt: some View {
        let text = Text(task.prompt).font(.system(size: 16, weight: .semibold))
        return text.lineLimit(expandedPrompt ? nil : 3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                // Measure actual wrapping for CJK, Latin and multiline prompts.
                if !expandedPrompt {
                    GeometryReader { bounds in
                        let height = bounds.size.height
                        text.fixedSize(horizontal: false, vertical: true)
                            .hidden().accessibilityHidden(true)
                            .onGeometryChange(for: Bool.self) { $0.size.height > height + 0.5 } action: {
                                clippedPrompt = $0
                            }
                    }
                }
            }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let project = hub.project, project.id == task.projectId {
                let team = task.teamName ?? project.teams.first { $0.id == task.teamId }?.name
                Text([project.name,team].compactMap { $0 }.joined(separator:"  /  ")).settingsNote()
            }
            prompt
            HStack(spacing: 10) {
                TeamTaskStatus(task: task, chinese: chinese)
                let source = ["voice": l("语音", "Voice"), "mac": "Mac", "telegram": "Telegram"][task.source]
                Text("#" + task.shortID + " · " + (source ?? task.source)).settingsNote()
                Spacer()
                if clippedPrompt {
                    Button(expandedPrompt ? l("收起", "Show less") : l("完整需求", "Full request")) {
                        expandedPrompt.toggle()
                    }
                    .buttonStyle(SettingsAction(kind: .text))
                }
                if task.canCancel || task.status == "approved" {
                    Button(task.status == "approved" ? l("撤销批准", "Revoke approval") : l("取消任务", "Cancel task"),
                           role: .destructive) {
                        approve = nil
                        pending = task
                    }
                    .buttonStyle(SettingsAction(kind: .text)).disabled(!hub.online)
                }
            }
            if let error = task.failureMessage(chinese: chinese) {
                let step = task.failedStep.map { label($0) + " · " } ?? ""
                Label(step + error, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true).notice()
            }
        }
    }

    private func release(_ artifact: TeamTask.Artifact) -> some View {
        SettingsSection(title: l("版本与审批", "Release review"), symbol: "checkmark.shield") {
            HStack {
                Text(artifact.environment == "local-rehearsal" ? l("本地演练", "Local rehearsal") : artifact.environment)
                    .fontWeight(.medium)
                Spacer()
                Text("Git · " + String(artifact.commit.prefix(12))).monospaced().settingsNote()
                    .help(artifact.commit)
            }
            if let review = task.reviews?.last, review.approved {
                result(review.notes)
            }
            if let approval = task.approval {
                SettingsRow(title: approval.decision == "approve" ? l("批准人", "Approved by") : l("拒绝人", "Rejected by")) {
                    Text(approval.actor + " · " + stamp(approval.time)).foregroundStyle(.secondary)
                }
            }
            if let revocation = task.revocation {
                SettingsRow(title: l("撤销人", "Revoked by")) {
                    Text(revocation.actor + " · " + stamp(revocation.time)).foregroundStyle(.secondary)
                }
            }
            if let deployment = task.deployment {
                if deployment.healthy {
                    result(l("发布后检查通过", "Post-release check passed"))
                } else if deployment.status == "rolled_back" {
                    result(l("已回滚本地演练版本", "Local release rolled back"), rolledBack: true)
                }
            }
            if task.awaiting { reviewActions(artifact) }
        }
    }

    private func result(_ text: String, rolledBack: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: rolledBack ? "arrow.uturn.backward.circle" : "checkmark.circle")
                .foregroundStyle(rolledBack ? KMTheme.warning : KMTheme.positiveText)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func reviewActions(_ artifact: TeamTask.Artifact) -> some View {
        let preview = hub.previewURL(task)
        HStack {
            Text(l("批准前请核对预览和版本。", "Verify the preview and version before approval.")).settingsNote()
            Spacer()
            if let preview {
                Link(destination: preview) {
                    Label(l("在浏览器中预览", "Preview in browser"), systemImage: "safari")
                }
                .buttonStyle(SettingsAction(kind: .text)).fixedSize()
            }
        }
        if task.legacy == false {
            Text(artifact.preview).font(.caption.monospaced()).notice()
        }
        DisclosureGroup(l("产物摘要与源码", "Digest and source")) {
            VStack(alignment: .leading, spacing: 8) {
                Text("SHA-256 · " + artifact.digest)
                Text(artifact.preview)
            }
            .font(.caption.monospaced()).notice()
        }
        HStack(spacing: 8) {
            if let expires = task.expiresAt {
                Text(l("截止 ", "Expires ") + Date(timeIntervalSince1970: Double(expires)).formatted(
                    .dateTime.month().day().hour().minute().locale(Locale(identifier: chinese ? "zh_CN" : "en_US"))))
                    .settingsNote()
            }
            Spacer()
            Button(l("拒绝", "Reject"), role: .destructive) {
                approve = false
                pending = task
            }
            .buttonStyle(SettingsAction(kind: .text))
            Button(l("批准版本", "Approve")) {
                approve = true
                pending = task
            }
            .buttonStyle(SettingsAction(kind: .primary))
            .disabled(preview == nil && !(task.legacy == false && task.projectId == hub.project?.id
                    && artifact.environment == "local-rehearsal" && !artifact.preview.isEmpty
                    && Double(task.expiresAt ?? 0) > Date().timeIntervalSince1970))
        }
        .disabled(!hub.online)
    }

    private var progress: some View {
        SettingsSection(title: l("执行进度", "Progress"), symbol: "list.bullet") {
            if task.steps.isEmpty { TeamTaskStatus(task: task, chinese: chinese) }
            VStack(spacing: 0) {
                ForEach(Array(task.steps.enumerated()), id: \.offset) { index, step in
                    let last = index == task.steps.count - 1
                    HStack(spacing: 10) {
                        VStack(spacing: 3) {
                            Rectangle().opacity(index == 0 ? 0 : 1)
                            Circle().fill(last ? task.statusColor : Color.secondary.opacity(0.55))
                                .frame(width: 7, height: 7)
                            Rectangle().opacity(last ? 0 : 1)
                        }
                        .frame(width: 1, height: 30).foregroundStyle(.quaternary).padding(.horizontal, 4)
                        Text(label(step.status))
                        Spacer()
                        if let ms = step.durationMs { Text("\(ms) ms").monospacedDigit().settingsNote() }
                        Text(teamTimestamp(step.time, chinese: chinese, timeOnly: true))
                            .monospacedDigit().settingsNote().help(stamp(step.time))
                    }
                }
            }
        }
    }

    private func history(_ reviews: [TeamTask.Review]) -> some View {
        SettingsSection(title: l("审核记录", "Review history"), symbol: "checklist") {
            ForEach(reviews, id: \.attempt) { review in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(l("第 \(review.attempt) 轮", "Round \(review.attempt)"))
                        Text(review.approved ? l("通过", "Passed") : l("返工", "Changes requested"))
                            .foregroundStyle(review.approved ? KMTheme.positiveText : KMTheme.warning)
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

    private var runDetails: some View {
        VStack(alignment: .leading, spacing: 15) {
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
        }
    }
}
