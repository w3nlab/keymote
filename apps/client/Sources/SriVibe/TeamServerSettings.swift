import SwiftUI

struct TeamServerSettings: View {
    @ObservedObject var hub: TeamHub
    let chinese: Bool
    @State private var address = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var showingDisconnect = false
    private enum Field { case address, secret }
    @FocusState private var focused: Field?

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private var ready: Bool {
        !busy && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            connectionForm
            if hub.enabled { currentConnection }
            SettingsSection(title: l("助手模式语音指令", "Assistant voice commands"), symbol: "waveform") {
                SettingsRow(title: l("提交任务", "Submit a task")) {
                    Text(hub.supportsProjects ? l("“让电商系统的运营团队整理活动计划”", "“Ask Store / Content to plan the campaign”") :
                            l("“让开发团队检查版本页面”", "“Ask the dev team to check the version page”"))
                        .foregroundStyle(.secondary)
                }
                SettingsRow(title: l("打开工作台", "Open overview")) {
                    Text(l("“查看团队任务”", "“Show team tasks”")).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { address = hub.address }
    }

    private var connectionForm: some View {
        SettingsSection(title: l("服务端连接", "Server connection"), symbol: "server.rack") {
            if !hub.enabled {
                Text(l("连接后，你可以提交开发需求、查看任务进度和审批版本。",
                       "Connect to submit requests, track progress and approve releases.")).settingsNote()
            }
            SettingsRow(title: l("服务地址", "Server URL"),
                        detail: l("远程连接使用 HTTPS，本机可使用 HTTP", "Use HTTPS for remote servers. HTTP is available locally.")) {
                TextField("https://", text: $address)
                    .accessibilityLabel(l("服务地址", "Server URL"))
                    .focused($focused, equals: .address).textFieldStyle(.plain)
                    .padding(.horizontal, 10).frame(width: 308, height: 31)
                    .fieldBorder(focused: focused == .address)
                    .onSubmit { focused = .secret }
            }
            SettingsRow(title: l("访问令牌", "Access token"),
                        detail: l("使用钥匙串中的密钥在本机加密保存", "Encrypted on this Mac with a Keychain key")) {
                SecureField(hub.enabled ? l("更改连接时重新输入令牌", "Re-enter to change the connection")
                            : l("输入访问令牌", "Enter access token"), text: $secret)
                    .accessibilityLabel(l("访问令牌", "Access token"))
                    .focused($focused, equals: .secret).textFieldStyle(.plain)
                    .padding(.horizontal, 10).frame(width: 308, height: 31)
                    .fieldBorder(focused: focused == .secret)
                    .onSubmit(connect)
            }
            HStack(spacing: 10) {
                if hub.enabled {
                    Button(l("停用并清除连接", "Disconnect and forget"), role: .destructive) {
                        showingDisconnect = true
                    }
                    .buttonStyle(SettingsAction(kind: .text))
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(l("测试并连接", "Test & connect"), action: connect)
                    .buttonStyle(SettingsAction(kind: .primary)).disabled(!ready)
            }
        }
        .disabled(busy)
        .alert(l("清除本机令牌和任务缓存？", "Forget token and local cache?"), isPresented: $showingDisconnect) {
            Button(l("取消", "Cancel"), role: .cancel) {}
            Button(l("停用", "Disconnect"), role: .destructive) {
                hub.disable()
                secret = ""
                address = hub.address
            }
        } message: {
            Text(l("服务端的任务将继续执行。", "Tasks will continue on the server."))
        }
    }

    private func connect() {
        guard ready else { return }
        busy = true
        Task {
            if await hub.configure(address: address, token: secret) {
                secret = ""
                hub.section = .overview
            }
            busy = false
        }
    }

    private var currentConnection: some View {
        SettingsSection(title: l("当前连接", "Current connection"), symbol: "network") {
            SettingsRow(title: l("地址", "Address")) {
                Text(hub.address).foregroundStyle(.secondary).textSelection(.enabled)
            }
            SettingsRow(title: l("项目", "Project")) {
                Text(hub.project?.name ?? hub.info?.project ?? "—").foregroundStyle(.secondary)
            }
            if hub.supportsProjects {
                SettingsRow(title: l("项目同步", "Project sync")) {
                    Text(l("\(hub.workspace.projects.count) 个项目 · 共用一条事件订阅", "\(hub.workspace.projects.count) projects · one event stream"))
                        .foregroundStyle(.secondary)
                }
            } else {
                SettingsRow(title: l("执行方式", "Workflow")) {
                    Text(hub.info?.engineTitle(chinese: chinese) ?? "—").foregroundStyle(.secondary)
                }
                if hub.online {
                    Text(l("当前服务端使用单项目模式。升级服务端后可管理多个项目。", "This server uses single-project mode. Upgrade to manage multiple projects.")).settingsNote()
                }
            }
            if let stats = hub.statistics, hub.online {
                DisclosureGroup(l("服务端统计", "Server statistics")) {
                    statistics(stats)
                }
            }
        }
        .task(id: "\(hub.online)/\(hub.workspace.projectID ?? "")") { await hub.refreshStatistics() }
    }

    private func statistics(_ stats: TeamMetrics) -> some View {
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
        .monospacedDigit().notice()
    }
}
