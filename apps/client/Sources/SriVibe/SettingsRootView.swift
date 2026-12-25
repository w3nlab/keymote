import SwiftUI
import SriVibeCore

struct SettingsRootView: View {
    @ObservedObject var model: AppModel
    @State private var selectedProfile: AppProfile = .default
    @State private var selectedButton: RemoteButton = .center
    @State private var showsCreateProfile = false
    @State private var profileToDelete: AppProfile?
    @State private var profileLinkError: String?
    @State private var selectedTab: SettingsTab = .device

    private enum SettingsTab: String, CaseIterable {
        case device, mappings, voice, cloud, team, permissions, diagnostics

        // Preserve the six existing shortcuts even though Teams is displayed before Permissions.
        var shortcut: KeyEquivalent {
            switch self {
            case .device: "1"
            case .mappings: "2"
            case .voice: "3"
            case .cloud: "4"
            case .permissions: "5"
            case .diagnostics: "6"
            case .team: "7"
            }
        }

        var symbol: String {
            switch self {
            case .voice: "waveform"
            case .device: "dot.radiowaves.left.and.right"
            case .mappings: "rectangle.3.group"
            case .cloud: "cloud"
            case .team: "person.2"
            case .permissions: "lock.shield"
            case .diagnostics: "stethoscope"
            }
        }
    }

    private func title(for tab: SettingsTab) -> String {
        switch tab {
        case .voice: localized("语音输入", "Voice")
        case .cloud: localized("云端模型", "Cloud models")
        case .team: localized("AI 团队", "AI Teams")
        default: t(tab.rawValue)
        }
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 32, height: 32)
                if !compact {
                    Text("Keymote").font(.system(size: 18, weight: .semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .padding(.horizontal, 6)
            .padding(.bottom, 21)
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                if tab == .permissions {
                    Divider().padding(10)
                }
                SidebarItem(title: title(for: tab), symbol: tab.symbol,
                            selected: selectedTab == tab, compact: compact) {
                    selectedTab = tab
                }
                .keyboardShortcut(tab.shortcut, modifiers: .command)
            }
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: model.statusSymbol).font(.system(size: 19))
                    .foregroundStyle(model.remoteIsListening ? Color.green : Color.secondary)
                if !compact {
                    Text(model.remoteIsListening ? model.selectedDevice?.name ?? model.statusText : localized("遥控器未连接", "Remote offline")).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .padding(10)
            .help(model.statusText)
        }
        .padding(.horizontal, compact ? 8 : 12)
        .padding(.top, 45)
        .padding(.bottom, 12)
        .frame(width: compact ? 64 : 188)
        .background(Color.primary.opacity(0.035))
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                sidebar(compact: geometry.size.width < 1089)
                Divider()
                pages
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 965, minHeight: 640)
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.locale, model.language.locale)
        .preferredColorScheme(model.preferredColorScheme)
        .onAppear { model.refreshLoginItemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLoginItemStatus()
            model.refreshPermissions()
            model.refreshMicrophonePermission()
        }
        .onChange(of: model.selectedModelID) { _, _ in
            if !model.supportedButtons.contains(selectedButton) { selectedButton = .center }
        }
    }

    // Retain local edits and scroll position across navigation.
    private var pages: some View {
        ZStack {
            tabPage(.device) { deviceView }
            tabPage(.mappings) {
                mappingsView.padding(.top, 32)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            tabPage(.cloud) { cloudView }
            tabPage(.team) {
                TeamView(hub: model.team, chinese: model.language == .chinese)
                    .onReceive(model.team.$navigation.dropFirst()) { _ in selectedTab = .team }
            }
            tabPage(.permissions) { permissionsView }
            tabPage(.diagnostics) { diagnosticsView }
            tabPage(.voice) {
                VoiceSettingsView(model: model, showCloud: { selectedTab = .cloud }, showPermissions: { selectedTab = .permissions })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tabPage<Content: View>(_ tab: SettingsTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(selectedTab == tab ? 1 : 0)
            .allowsHitTesting(selectedTab == tab)
            .disabled(selectedTab != tab)
            .accessibilityHidden(selectedTab != tab)
    }

    private var deviceView: some View {
        SettingsPage {
            Text(t("device")).settingsTitle()
            SettingsSection(title: localized("遥控器", "Remote"), symbol: "dot.radiowaves.left.and.right") {
                SettingsRow(title: t("activeRemote"), detail: "Apple Siri Remote · Xiaomi MIRC") {
                    SettingsSelector(title: t("activeRemote"), selection: Binding(
                        get: { model.configuration.selectedDeviceID ?? "" },
                        set: { model.selectDevice($0.isEmpty ? nil : $0) }
                    ), choices: remoteIDs) { id in
                        id.isEmpty ? t("noRemote") : model.devices.first { $0.id == id }?.name ?? localized("未连接", "Disconnected")
                    }
                }
                SettingsRow(title: localized("连接状态", "Connection")) {
                    StatusLine(title: model.statusText, active: model.remoteIsListening)
                    Button { model.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(SettingsAction(kind: .icon))
                        .accessibilityLabel(t("reconnect")).help(t("reconnect"))
                }
            }
            applicationSettings
            SettingsSection(title: localized("按键时序", "Button timing"), symbol: "timer") {
                let hold = localized("长按阈值", "Long-press threshold")
                let double = localized("双击间隔", "Double-tap interval")
                SettingsRow(title: hold, detail: localized("按住多久触发长按操作", "How long to hold before the action triggers")) {
                    TimingControl(title: hold, value: Binding(get: { model.configuration.holdThresholdMilliseconds },
                                                            set: model.updateHoldThreshold), range: 300...1500, step: 50)
                }
                SettingsRow(title: double, detail: localized("已配置双击的按键才会等待此间隔", "Only buttons with a double-tap action wait for this interval")) {
                    TimingControl(title: double, value: Binding(get: { model.configuration.doubleTapIntervalMilliseconds ?? 200 },
                                                              set: model.updateDoubleTapInterval), range: 150...800, step: 25)
                }
            }
        }
    }

    private var remoteIDs: [String] {
        var ids = [""] + model.devices.map(\.id)
        if let id = model.configuration.selectedDeviceID, !ids.contains(id) { ids.insert(id, at: 1) }
        return ids
    }

    private var applicationSettings: some View {
        SettingsSection(title: localized("通用", "General"), symbol: "laptopcomputer") {
            SettingsSwitch(title: localized("登录时启动", "Launch at login"),
                           detail: localized("登录 Mac 后自动运行 Keymote", "Automatically run Keymote when you log in to your Mac"),
                           isOn: Binding(get: { model.launchesAtLogin }, set: model.setLaunchesAtLogin))
            if model.loginItemStatus == .requiresApproval {
                SettingsRow(title: localized("等待系统批准", "System approval required")) {
                    Button(localized("打开登录项设置…", "Open Login Items…")) { model.openLoginItemSettings() }
                }
            }
            if let error = model.loginItemError {
                Text(localized("无法更改登录时启动：", "Could not change launch at login: ") + error)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            SettingsSwitch(title: t("showInDock"), isOn: Binding(get: { model.showsInDock }, set: model.setShowsInDock))
            SettingsRow(title: t("language")) {
                SettingsSelector(title: t("language"), selection: Binding(get: { model.languagePreference }, set: model.setLanguage),
                                 choices: AppLanguage.allCases) { $0.title(model.language) }
            }
            SettingsRow(title: t("appearance")) {
                SettingsSelector(title: t("appearance"), selection: Binding(get: { model.appearance }, set: model.setAppearance),
                                 choices: AppAppearance.allCases) { $0.title(model.language) }
            }
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: model.configuration.tvApplicationBundleIdentifier ?? "com.openai.chat")
            SettingsLink(title: localized("启动目标应用", "Launch target app"), value: model.tvApplicationName,
                         icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) }) { model.chooseTVApplication() }
        }
    }

    private var mappingsView: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(localized("应用配置", "App profiles")).font(.headline)
                    Text(localized("按前台应用自动切换", "Switches with the active app"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.profiles, id: \.self) { profile in
                            Button { selectedProfile = profile } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: profile.symbol)
                                        .font(.system(size: 15))
                                        .frame(width: 22)
                                    Text(model.profileName(profile))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if model.currentProfile == profile {
                                        Circle().fill(.teal).frame(width: 6, height: 6)
                                            .accessibilityLabel(localized("当前生效", "Currently active"))
                                    }
                                }
                            }
                            .buttonStyle(SettingsTabButtonStyle(isSelected: selectedProfile == profile))
                            .accessibilityAddTraits(selectedProfile == profile ? [.isSelected] : [])
                            .help(model.profileName(profile))
                        }
                    }
                    .padding(4)
                }

                Divider()
                HStack(spacing: 8) {
                    Button {
                        showsCreateProfile = true
                    } label: {
                        Image(systemName: "plus").frame(maxWidth: .infinity, minHeight: 22)
                    }
                    .help(localized("创建 Profile", "Create profile"))
                    .accessibilityLabel(localized("创建 Profile", "Create profile"))
                    Button {
                        profileToDelete = selectedProfile
                    } label: {
                        Image(systemName: "minus").frame(maxWidth: .infinity, minHeight: 22)
                    }
                    .disabled(selectedProfile == .default)
                    .help(localized("删除选中的 Profile", "Delete selected profile"))
                    .accessibilityLabel(localized("删除选中的 Profile", "Delete selected profile"))
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 8)

                Label(localized("绿点表示当前生效配置", "Green dot marks the active profile"), systemImage: "circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .padding(12)
            .frame(width: 210)
            .frame(maxHeight: .infinity)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(model.profileName(selectedProfile)).font(.headline)
                        .lineLimit(1)
                        .help(model.profileName(selectedProfile))
                    Spacer()
                    if selectedProfile.isCustom {
                        Text(model.configuration.customProfiles?.first(where: { $0.id == selectedProfile })?.applicationName
                             ?? localized("尚未关联应用", "No app linked"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Button(localized("关联应用…", "Link app…")) {
                            profileLinkError = model.chooseProfileApplication(for: selectedProfile)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding([.horizontal, .top])
                layoutEditor
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showsCreateProfile) {
            CreateProfileSheet(model: model, source: selectedProfile) { profile in
                selectedProfile = profile
            }
        }
        .alert(localized("删除 Profile？", "Delete profile?"), isPresented: Binding(
            get: { profileToDelete != nil },
            set: { if !$0 { profileToDelete = nil } }
        ), presenting: profileToDelete) { profile in
            Button(localized("取消", "Cancel"), role: .cancel) { profileToDelete = nil }
            Button(localized("删除", "Delete"), role: .destructive) {
                selectedProfile = .default
                model.deleteProfile(profile)
                profileToDelete = nil
            }
        } message: { profile in
            Text(localized("将删除“\(model.profileName(profile))”及其在所有遥控器中的按键配置。此操作无法撤销。", "Delete “\(model.profileName(profile))” and its mappings for all remotes? This cannot be undone."))
        }
        .alert(localized("无法关联应用", "Cannot link app"), isPresented: Binding(
            get: { profileLinkError != nil },
            set: { if !$0 { profileLinkError = nil } }
        )) {
            Button(localized("好", "OK")) { profileLinkError = nil }
        } message: {
            Text(profileLinkError ?? "")
        }
    }

    @ViewBuilder
    private var layoutEditor: some View {
        if RemoteLayoutRegistry.supports(model.selectedDevice?.layoutID) || model.selectedDevice == nil {
            ScrollView(.vertical) {
                InteractiveRemoteLayout(model: model, profile: selectedProfile, selectedButton: $selectedButton)
                    .frame(maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView(
                model.language == .chinese ? "该设备暂无互动布局" : "No interactive layout for this device",
                systemImage: "rectangle.dashed",
                description: Text(model.language == .chinese ? "请选择支持互动布局的遥控器。" : "Select a remote with an interactive layout.")
            )
        }
    }

    // Temporarily kept out of the view hierarchy; retained for future restoration.
    private var listEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.format("editing", model.language, model.profileName(selectedProfile))).font(.headline)
                Text(t("automaticMappings")).foregroundStyle(.secondary)
                Text(L10n.format("currentlyActive", model.language, model.profileName(model.currentProfile))).foregroundStyle(.secondary)
                ForEach(model.supportedButtons, id: \.self) { button in
                    MappingRow(model: model, profile: selectedProfile, button: button)
                }
            }.padding()
        }
    }

    private var permissionsView: some View {
        SettingsPage {
            HStack {
                Text(t("permissions")).settingsTitle()
                Spacer()
                Button {
                    model.refreshPermissions()
                    model.refreshMicrophonePermission()
                } label: { Label(t("refresh"), systemImage: "arrow.clockwise") }
            }
            SettingsSection(title: localized("系统权限", "System permissions"), symbol: "lock.shield") {
                permissionRow(localized("输入监控", "Input Monitoring"), description: t("inputDescription"),
                              symbol: "keyboard", granted: model.inputMonitoringGranted) {
                    _ = PermissionManager.inputMonitoring(request: true)
                    model.refreshPermissions()
                }
                permissionRow(localized("辅助功能", "Accessibility"), description: t("accessibilityDescription"),
                              symbol: "accessibility", granted: model.accessibilityGranted) {
                    _ = PermissionManager.accessibility(request: true)
                    model.refreshPermissions()
                }
                permissionRow(localized("麦克风", "Microphone"), description: localized("使用所选麦克风录制语音。", "Record voice using the selected microphone."),
                              symbol: "mic", granted: model.microphoneGranted) { model.requestMicrophonePermission() }
            }
        }
    }

    private func permissionRow(_ title: String, description: String, symbol: String, granted: Bool,
                               request: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
            SettingsRow(title: title, detail: description) {
                if granted {
                    StatusLine(title: localized("已授权", "Granted"), active: true)
                } else {
                    Button(localized("请求权限", "Request access"), action: request)
                        .accessibilityLabel(localized("请求权限", "Request access") + " · " + title)
                }
            }
        }.padding(.vertical, 5)
    }

    private var cloudView: some View {
        SettingsPage {
            Text(localized("云端模型", "Cloud models")).settingsTitle()
            Label(localized("凭据加密保存在本机，解密密钥由 macOS 钥匙串保管。", "Credentials are encrypted locally. The decryption key is stored in macOS Keychain."), systemImage: "lock")
                .settingsNote().notice()
            ForEach([CloudProvider.openAI, .openRouter, .anthropic], id: \.self) { provider in
                CloudProviderCard(model: model, provider: provider)
            }
        }
    }

    @State private var rexStatus: String?
    @State private var checkingRex = false

    private var diagnosticsView: some View {
        SettingsPage {
            HStack {
                Text(t("diagnostics")).settingsTitle()
                Spacer()
                Button { model.copyDiagnostics() } label: { Label(t("copyDiagnostics"), systemImage: "doc.on.doc") }
            }
            SettingsSection(title: t("runtimeStatus"), symbol: "waveform.path.ecg") {
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.superlogical.rex").isEmpty {
                    SettingsRow(title: localized("Rex 多行输入", "Rex multiline input"), detail: rexStatus) {
                        Button(localized("检查当前会话", "Check current session")) {
                            checkingRex = true
                            Task {
                                defer { checkingRex = false }
                                if let input = await TerminalInput.inspect(bundle: "com.superlogical.rex") {
                                    rexStatus = input.program + localized(" · 支持多行粘贴", " · Multiline paste available")
                                } else {
                                    rexStatus = localized("无法确认当前会话的 TUI 粘贴状态", "Unable to verify TUI paste in this session")
                                }
                            }
                        }.disabled(checkingRex)
                    }
                }
                SettingsRow(title: localized("遥控器状态", "Remote status")) {
                    StatusLine(title: model.statusText, active: model.remoteIsListening).textSelection(.enabled)
                }
                SettingsRow(title: localized("当前应用配置", "Active profile")) {
                    Label(model.profileName(model.currentProfile), systemImage: model.currentProfile.symbol).textSelection(.enabled)
                }
            }
            SettingsSection(title: localized("事件日志 · 最近 20 条", "Event log · Last 20 events"), symbol: "text.alignleft") {
                if model.diagnostics.isEmpty {
                    Text(t("noDiagnostics")).settingsNote()
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(model.diagnostics.suffix(20).enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top, spacing: 18) {
                                let parts = line.split(separator: " ", maxSplits: 1)
                                if parts.count == 2, let date = try? Date(String(parts[0]), strategy: .iso8601) {
                                    Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                                        .foregroundStyle(.secondary).fixedSize().help(String(parts[0]))
                                    Text(verbatim: String(parts[1]))
                                } else {
                                    Text(verbatim: line)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                }
            }
            Label(t("v1Scope"), systemImage: "info.circle").settingsNote()
        }
    }

    private func localized(_ chinese: String, _ english: String) -> String {
        model.language == .chinese ? chinese : english
    }

    private func t(_ key: String) -> String { L10n.text(key, model.language) }
}

private struct CreateProfileSheet: View {
    @ObservedObject var model: AppModel
    @State var source: AppProfile
    var onCreate: (AppProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bundleIdentifier: String?
    @State private var applicationName: String?
    @FocusState private var nameIsFocused: Bool

    private func text(_ chinese: String, _ english: String) -> String {
        model.language == .chinese ? chinese : english
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text("创建 Profile", "Create profile")).font(.system(size: 22, weight: .bold))
                Text(text("复制现有配置作为起点，之后可独立编辑。", "Start with a copy of an existing profile, then edit it independently."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(text("名称", "Name")).font(.headline)
                TextField(text("例如：客厅浏览器", "e.g. Living room browser"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($nameIsFocused)
                if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   model.profiles.contains(where: { model.profileName($0).caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) {
                    Text(text("此名称已存在，请使用其他名称。", "This name already exists. Choose another name."))
                        .font(.caption).foregroundStyle(.red)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Picker(text("复制配置自", "Copy mappings from"), selection: $source) {
                    ForEach(model.profiles, id: \.self) { profile in
                        Text(model.profileName(profile)).tag(profile)
                    }
                }
                Text(text("将复制所有遥控器的当前有效动作，修改新配置不会影响来源。", "Copies effective actions for all remotes. Changes to this copy will not affect its source."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(text("关联应用（可选）", "Linked app (optional)"), systemImage: "app")
                        .font(.headline)
                    Spacer()
                    Button(text("选择应用…", "Choose app…")) {
                        if let app = model.chooseProfileApplication() {
                            bundleIdentifier = app.identifier
                            applicationName = app.name
                        }
                    }
                }
                if let applicationName {
                    HStack {
                        Text(applicationName)
                        Spacer()
                        Button(text("移除", "Remove")) {
                            self.applicationName = nil
                            bundleIdentifier = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    if !model.canCreateProfile(named: name, bundleIdentifier: bundleIdentifier),
                       (model.configuration.customProfiles ?? []).contains(where: { $0.bundleIdentifier == bundleIdentifier }) {
                        Text(text("此应用已关联其他自定义 Profile。", "This app already has a custom profile."))
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                Text(text("关联后按前台应用自动切换；也可创建后再关联。", "Switches automatically with the frontmost app. You can also link an app after creation."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .settingsSurface()
            Divider()
            HStack {
                Spacer()
                Button(text("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(text("创建", "Create")) {
                    if let profile = model.createProfile(named: name, copying: source, bundleIdentifier: bundleIdentifier, applicationName: applicationName) {
                        onCreate(profile)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCreateProfile(named: name, bundleIdentifier: bundleIdentifier))
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 480)
        .onAppear { nameIsFocused = true }
    }
}

private extension View {
    func settingsSurface() -> some View {
        background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
    }
}

private struct SettingsTabButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TabLabel(isSelected: isSelected, isPressed: configuration.isPressed, label: configuration.label)
    }

    private struct TabLabel: View {
        let isSelected: Bool
        let isPressed: Bool
        let label: ButtonStyleConfiguration.Label
        @State private var isHovered = false

        var body: some View {
            label
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isSelected ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(isHovered ? 0.05 : 0))
                        .shadow(color: .black.opacity(isSelected ? 0.07 : 0), radius: 3, y: 1)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(isSelected ? 0.06 : 0), lineWidth: 1)
                }
                .opacity(isPressed ? 0.7 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.16), value: isSelected)
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
    }
}

private struct MappingRow: View {
    @ObservedObject var model: AppModel
    let profile: AppProfile
    let button: RemoteButton

    var body: some View {
        VStack(alignment: .leading) {
            Text(button.title(model.language)).font(.headline)
            MappingPickerRow(model: model, profile: profile, button: button)
        }
    }
}

private extension AppProfile {
    var symbol: String {
        switch self {
        case .default: "slider.horizontal.3"
        case .terminal, .ghostty, .otty, .rex, .kitty: "terminal"
        case .chrome, .edge: "globe"
        case .chatGPT: "bubble.left.and.bubble.right"
        default: "person.crop.square"
        }
    }


}

extension RemoteButton {
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .playPause: L10n.text("playPause", language)
        case .mute: language == .chinese ? "静音" : "Mute"
        case .tv: "TV"
        case .home: language == .chinese ? "主页" : "Home"
        case .menu: language == .chinese ? "菜单" : "Menu"
        case .power: language == .chinese ? "电源" : "Power"
        case .voice: language == .chinese ? "语音" : "Voice"
        case .up: language == .chinese ? "上" : "Up"
        case .down: language == .chinese ? "下" : "Down"
        case .left: language == .chinese ? "左" : "Left"
        case .right: language == .chinese ? "右" : "Right"
        case .center: language == .chinese ? "确认" : "OK"
        case .back: language == .chinese ? "返回" : "Back"
        case .volumeUp: language == .chinese ? "音量加" : "Volume up"
        case .volumeDown: language == .chinese ? "音量减" : "Volume down"
        default: rawValue.capitalized
        }
    }
}

extension RemoteAction {
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .none: L10n.text("noAction", language)
        case .useDefault: language == .chinese ? "默认" : "Default"
        case .toggleVoiceTranscription: language == .chinese ? "语音转写" : "Voice transcription"
        case .arrowUp: L10n.text("up", language)
        case .arrowDown: L10n.text("down", language)
        case .arrowLeft: L10n.text("left", language)
        case .arrowRight: L10n.text("right", language)
        case .confirm: L10n.text("return", language)
        case .escape: L10n.text("escape", language)
        case .delete: L10n.text("delete", language)
        case .nextTerminalTab: L10n.text("nextTab", language)
        case .previousTerminalTab: L10n.text("previousTab", language)
        case .togglePlayPause: language == .chinese ? "播放 / 暂停" : "Play / Pause"
        case .toggleMute: language == .chinese ? "切换静音" : "Toggle mute"
        case .quitApplication: language == .chinese ? "退出当前应用" : "Quit current application"
        case .adjustVolumeUp: language == .chinese ? "调高系统音量" : "Increase system volume"
        case .adjustVolumeDown: language == .chinese ? "调低系统音量" : "Decrease system volume"
        case .switchApplication: L10n.text("switchApp", language)
        case .exitApplicationSwitcher: L10n.text("exitSwitcher", language)
        case .launchSelectedApplication: language == .chinese ? "选择并启动应用…" : "Choose and launch application…"
        case .activateChatGPT: L10n.text("noAction", language)
        }
    }
}

private extension AppLanguage {
    func title(_ language: AppLanguage) -> String { L10n.text(rawValue, language) }
}

private extension AppAppearance {
    func title(_ language: AppLanguage) -> String { L10n.text(rawValue, language) }
}
