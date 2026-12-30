import SwiftUI

struct TeamRouteReview {
    let projectID, teamID: String?
    let prompt, message: String
}

@MainActor
extension TeamHub {
    func routeProject(_ intent: TeamIntent, source: String, forceReview: Bool, onSubmitted: ((String) -> Void)?)
        async -> String
    {
        let projectName: String?
        let teamName: String?
        let request: String
        var confirm = forceReview
        var compatibility = false
        switch intent {
        case .show:
            open()
            return l("已打开 AI 团队", "Opened AI Teams")
        case .submit(let prompt):
            (projectName, teamName, request) = (nil, "开发团队", prompt)
            compatibility = true
        case .draft(let prompt):
            (projectName, teamName, request) = (nil, nil, prompt)
            confirm = true
        case .scoped(let name, let target, let prompt):
            (projectName, teamName, request) = (name, target, prompt)
        }
        guard !composing, panel == nil, !sending else {
            showWindow?()
            return l("请先完成当前编辑，任务未发送。", "Finish the current edit first. No task submitted.")
        }

        // A named project is authoritative. A failed lookup must never use the selected project.
        let targets = workspace.projects.filter { p in
            guard !p.archived else { return false }
            if let projectName { return p.name.caseInsensitiveCompare(projectName) == .orderedSame }
            return !forceReview && p.id == workspace.projectID
        }
        let target = targets.count == 1 ? targets[0] : nil
        let teams = target?.enabledTeams ?? []
        let options = teams.filter { team in
            guard let teamName else { return true }
            if compatibility && teams.count == 1 && team.legacy { return true }
            return team.name.caseInsensitiveCompare(teamName) == .orderedSame
        }
        let match = options.count == 1 ? options[0] : nil
        let prompt = request.projectTrimmed
        // These checks only guide the UI. Voice cannot grant access, choose assets or approve actions.
        let guarded = [
            "发布", "删除", "部署", "回滚", "重启", "服务器", "生产环境", "报表", "源码", "仓库", "数据库",
            "写入", "发送", "提交到", "审批", "授权", "密码", "密钥", "转账", "deploy", "delete", "restart",
            "publish", "server", "report", "database", "release", "approve", "rollback", "password", "token",
        ]
        confirm = confirm || prompt.isEmpty || guarded.contains { prompt.localizedCaseInsensitiveContains($0) }
        if let match, !match.legacy, match.workflow != "plan" { confirm = true }

        guard !confirm, let target, let match, online else {
            let message: String
            if forceReview {
                message = l(
                    "识别期间项目或团队已变化，请核对归属。", "The selection changed during recognition. Confirm the destination.")
            } else if target == nil {
                message = l("未找到唯一可用的项目，请选择项目。", "Choose a project. The name was unavailable or ambiguous.")
            } else if match == nil {
                message = l("请确认执行团队。", "Choose the team for this request.")
            } else {
                message = l("请确认任务内容及所需资产。", "Review the task and choose any required assets.")
            }
            routeReview = TeamRouteReview(
                projectID: target?.id, teamID: match?.id, prompt: prompt, message: message)
            open()
            composing = true
            return message
        }

        selectProject(target.id)
        selectTeam(match.id)
        guard project?.id == target.id, activeTeam?.id == match.id else { return describe(TeamError.changed) }
        let marker = voiceContext
        do {
            let id = try await submit(prompt, source: source, assets: [])
            if let onSubmitted { onSubmitted(id) } else if marker == voiceContext { open(id) }
            return target.name + " / " + match.name + l(" · 已提交 #", " · Submitted #") + id.prefix(8)
        } catch { return describe(error) }
    }

    func prepareDraft(_ text: String, project pid: String, team tid: String) {
        guard let destination = workspace.projects.first(where: { !$0.archived && $0.id == pid }),
            destination.enabledTeams.contains(where: { $0.id == tid })
        else { return }
        selectProject(pid)
        selectTeam(tid)
        guard project?.id == pid, activeTeam?.id == tid else { return }
        if draft.projectTrimmed.isEmpty {
            draft = text
        } else if !text.isEmpty && draft != text {
            draft += "\n" + text
        }
        taskAssets = []
        routeReview = nil
        composing = true
    }
}

struct ReviewTeamRoute: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    let review: TeamRouteReview
    @State private var pid = ""
    @State private var tid = ""
    @State private var prompt = ""
    private var l: ProjectLabels { ProjectLabels(chinese: chinese) }
    private var projects: [TeamProject] { hub.workspace.projects.filter { !$0.archived } }
    private var teams: [ProjectTeam] { projects.first { $0.id == pid }?.enabledTeams ?? [] }
    private var existing: String {
        if pid == hub.workspace.projectID && tid == hub.workspace.teamID { return hub.draft }
        return hub.projectCache.sessions[pid]?.drafts[tid] ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(l("确认任务归属", "Confirm task destination")).font(.title2.weight(.semibold))
            Text(review.message).settingsNote()
            SettingsRow(title: l("项目", "Project")) {
                SettingsSelector(
                    title: l("项目", "Project"),
                    selection: Binding(
                        get: { pid },
                        set: {
                            pid = $0
                            tid = ""
                        }),
                    choices: [""] + projects.map(\.id)
                ) { id in
                    projects.first { $0.id == id }?.name ?? l("选择项目", "Select project")
                }
            }
            SettingsRow(title: l("团队", "Team")) {
                SettingsSelector(title: l("团队", "Team"), selection: $tid, choices: [""] + teams.map(\.id)) { id in
                    teams.first { $0.id == id }?.name ?? l("选择团队", "Select team")
                }.disabled(teams.isEmpty)
            }
            ProjectField(title: l("任务内容", "Request"), text: $prompt, multiline: true)
            if !existing.isEmpty && existing != prompt {
                Text(
                    l(
                        "新内容将追加到此团队的现有草稿，提交前可以编辑。",
                        "This will append to the existing team draft. Edit it before submitting.")
                ).settingsNote()
            }
            HStack {
                Spacer()
                Button(l("取消", "Cancel")) { hub.composing = false }.keyboardShortcut(.cancelAction)
                Button(l("继续编辑", "Continue editing")) {
                    hub.prepareDraft(prompt, project: pid, team: tid)
                }.buttonStyle(SettingsAction(kind: .primary)).disabled(!teams.contains { $0.id == tid })
            }
        }.frame(width: 490).padding(24).settingsControls()
            .onAppear {
                pid = review.projectID ?? ""
                tid = review.teamID ?? ""
                prompt = review.prompt
            }
    }
}
