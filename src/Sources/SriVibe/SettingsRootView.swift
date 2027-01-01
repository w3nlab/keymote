import SwiftUI
import SriVibeCore

struct SettingsRootView: View {
    @ObservedObject var model: AppModel
    @State private var selectedProfile: AppProfile = .default
    @State private var selectedButton: RemoteButton = .center
    @State private var showsCreateProfile = false
    @State private var profileToDelete: AppProfile?
    @State private var profileLinkError: String?
    private enum ModelTab { case speech, language, cloud }
    @State private var modelTab = ModelTab.speech
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var selectedTab: SettingsTab = .overview

    init(model: AppModel, tab: SettingsTab = .overview, localModels: Bool = true) {
        self.model = model
        _selectedTab = State(initialValue: tab)
        _modelTab = State(initialValue: localModels ? .speech : .cloud)
    }

    enum SettingsTab: String, CaseIterable {
        case overview, device, mappings, voice, cloud, permissions, diagnostics

        var shortcut: KeyEquivalent {
            switch self {
            case .overview: "0"
            case .device: "1"
            case .mappings: "2"
            case .voice: "3"
            case .cloud: "4"
            case .permissions: "5"
            case .diagnostics: "6"
            }
        }

        var symbol: String {
            switch self {
            case .voice: "waveform"
            case .overview: "chart.bar.xaxis"
            case .device: "gearshape"
            case .mappings: "rectangle.3.group"
            case .cloud: "square.stack.3d.up"
            case .permissions: "lock.shield"
            case .diagnostics: "stethoscope"
            }
        }
    }

    private func title(for tab: SettingsTab) -> String {
        switch tab {
        case .overview: localized("数据总览", "Overview")
        case .voice: localized("语音输入", "Voice")
        case .cloud: localized("模型管理", "Models")
        default: t(tab.rawValue)
        }
    }

    private func sidebar(windowWidth: CGFloat) -> some View {
        SettingsSidebar(windowWidth: windowWidth, collapsed: Binding(
            get: { model.configuration.sidebarCollapsed }, set: model.setSidebarCollapsed
        )) { compact in
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                if tab == .permissions {
                    Color.white.opacity(0.16).frame(height: 1).padding(10)
                }
                SidebarItem(title: title(for: tab), symbol: tab.symbol,
                            selected: selectedTab == tab, compact: compact, namespace: selection) {
                    selectedTab = tab
                }
                .keyboardShortcut(tab.shortcut, modifiers: .command)
            }
            .animation(reduced ? nil : .smooth(duration: 0.24), value: selectedTab)
        } footer: { compact in
            HStack(spacing: 8) {
                Image(systemName: model.statusSymbol).font(.system(size: 19))
                    .foregroundStyle(model.remoteIsListening ? KMTheme.sidebarSuccess : Color.white.opacity(0.72))
                if !compact {
                    Text(model.remoteIsListening ? model.selectedDevice?.name ?? model.statusText : localized("遥控器未连接", "Remote offline")).font(.callout).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.statusText)
            .help(model.statusText)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                sidebar(windowWidth: geometry.size.width)
                pages
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 965, minHeight: 640)
        .background(KMTheme.canvas)
        .tint(KMTheme.accent)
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
            tabPage(.overview) {
                OverviewView(metrics: model.metrics, chinese: model.language == .chinese,
                             enabled: model.voiceOptions.preferences.statistics,
                             learned: model.voiceOptions.words.filter { $0.source == "learned" && !$0.pending }.count) { selectedTab = .voice }
            }
            tabPage(.device) { deviceView }
            tabPage(.mappings) {
                mappingsView.padding(.top, 32)
                    .background(KMTheme.canvas)
            }
            tabPage(.cloud) { cloudView }
            tabPage(.permissions) { permissionsView }
            tabPage(.diagnostics) { diagnosticsView }
            tabPage(.voice) {
                VoiceSettingsView(model: model, showCloud: { modelTab = .cloud; selectedTab = .cloud }, showLocal: { modelTab = .speech; selectedTab = .cloud }, showLanguage: { modelTab = .language; selectedTab = .cloud }, showPermissions: { selectedTab = .permissions })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tabPage<Content: View>(_ tab: SettingsTab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(selectedTab == tab ? 1 : 0)
            .offset(y: reduced || selectedTab == tab ? 0 : 8)
            .animation(reduced ? nil : .easeOut(duration: selectedTab == tab ? 0.24 : 0.12), value: selectedTab == tab)
            .allowsHitTesting(selectedTab == tab)
            .disabled(selectedTab != tab)
            .accessibilityHidden(selectedTab != tab)
    }

    private var deviceView: some View {
        SettingsPage {
            SettingsPageHeader(t("device"))
            applicationSettings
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
                KMTheme.line.frame(height: 1)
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
                    .foregroundStyle(KMTheme.danger).textSelection(.enabled)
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
            waveformRow
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: model.configuration.tvApplicationBundleIdentifier ?? "com.openai.chat")
            SettingsLink(title: localized("启动目标应用", "Launch target app"), value: model.tvApplicationName,
                         icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) }) { model.chooseTVApplication() }
        }
    }

    private var waveformRow: some View {
        let title = localized("胶囊波形", "Capsule waveform")
        let preset = model.configuration.waveform(for: .default)
        return SettingsRow(title: title) {
            WaveformPreview(preset: preset)
            SettingsSelector(title: title, selection: Binding(
                get: { preset },
                set: { model.setWaveform($0, for: .default) }
            ), choices: CapsuleWaveform.allCases) { choice in
                switch choice {
                case .bars: localized("条形", "Bars")
                case .line: localized("线条", "Line")
                }
            }
        }
    }

    private var mappingsView: some View {
        SettingsSplitView(sidebarWidth: 210, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(localized("应用配置", "App profiles")).sectionHeading()
                    Text(localized("按前台应用自动切换", "Switches with the active app"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.profiles, id: \.self) { profile in
                            SettingsSelectableRow(selected: selectedProfile == profile) { selectedProfile = profile } label: {
                                HStack(spacing: 10) {
                                    ProfileIcon(bundleID: model.configuration.bundleIdentifier(for: profile),
                                                fallback: profile.symbol)
                                    Text(model.profileName(profile))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if model.currentProfile == profile {
                                        Circle().fill(KMTheme.success).frame(width: 6, height: 6)
                                            .accessibilityLabel(localized("当前生效", "Currently active"))
                                    }
                                }
                            }
                            .help(model.profileName(profile))
                        }
                    }
                    .padding(4)
                }

                KMTheme.line.frame(height: 1)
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
                .buttonStyle(SettingsAction())
                .padding(.horizontal, 8)

                Label(localized("绿点表示当前生效配置", "Green dot marks the active profile"), systemImage: "circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(KMTheme.rail)
        } detail: {
            VStack(spacing: 0) {
                HStack {
                    Text(model.profileName(selectedProfile)).panelTitleStyle()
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
                        .buttonStyle(SettingsAction())
                    }
                }
                .padding([.horizontal, .top])
                layoutEditor
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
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
                Text(L10n.format("editing", model.language, model.profileName(selectedProfile))).font(KMTheme.heading)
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
            SettingsPageHeader(t("permissions"), actions: {
                Button {
                    model.refreshPermissions()
                    model.refreshMicrophonePermission()
                } label: { Label(t("refresh"), systemImage: "arrow.clockwise") }
                .buttonStyle(SettingsAction(kind: .primary))
            })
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
        SettingsRow(title: title, detail: description, symbol: symbol) {
            if granted {
                StatusLine(title: localized("已授权", "Granted"), active: true)
            } else {
                Button(localized("请求权限", "Request access"), action: request)
                    .accessibilityLabel(localized("请求权限", "Request access") + " · " + title)
            }
        }.padding(.vertical, 6)
    }

    private var cloudView: some View {
        SettingsPage {
            SettingsPageHeader(localized("模型管理", "Models"))
            SettingsTabs(title: localized("模型类型", "Model type"), selection: $modelTab, options: [
                (.speech, localized("语音识别模型", "Speech recognition")),
                (.language, localized("内容处理模型", "Text processing")),
                (.cloud, localized("云端模型供应商", "Cloud providers"))
            ])
            if modelTab == .language {
                LanguageModelsView(model: model)
            } else if modelTab == .speech {
                LocalModelsView(model: model)
            } else {
                SettingsNotice(text: localized("凭据加密保存在本机，解密密钥由 macOS 钥匙串保管。",
                                               "Credentials are encrypted locally. The decryption key is stored in macOS Keychain."),
                               symbol: "lock")
                ForEach([CloudProvider.openAI, .openRouter, .anthropic], id: \.self) { provider in
                    CloudProviderCard(model: model, provider: provider)
                }
            }
        }
    }

    @State private var rexStatus: String?
    @State private var checkingRex = false

    private var diagnosticsView: some View {
        SettingsPage {
            SettingsPageHeader(t("diagnostics"), actions: {
                Button { model.copyDiagnostics() } label: { Label(t("copyDiagnostics"), systemImage: "doc.on.doc") }
                    .buttonStyle(SettingsAction(kind: .primary))
            })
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
                    SettingsEmptyState(t("noDiagnostics"), symbol: "tray")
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
                    .padding(12).background(KMTheme.rail, in: KMTheme.fieldShape)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                }
            }
            SettingsNotice(text: t("v1Scope"))
        }
    }

    private func localized(_ chinese: String, _ english: String) -> String {
        model.language == .chinese ? chinese : english
    }

    private func t(_ key: String) -> String { L10n.text(key, model.language) }
}

struct CreateProfileSheet: View {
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

    private var duplicateName: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, model.profiles.contains(where: {
            model.profileName($0).caseInsensitiveCompare(trimmed) == .orderedSame
        }) else { return nil }
        return text("此名称已存在，请使用其他名称。", "This name already exists. Choose another name.")
    }

    var body: some View {
        SettingsSheet(text("创建 Profile", "Create profile")) {
            Text(text("复制现有配置作为起点，之后可独立编辑。", "Start with a copy of an existing profile, then edit it independently."))
                .settingsNote()
            SettingsFormField(title: text("名称", "Name"), text: $name,
                              placeholder: text("例如：客厅浏览器", "e.g. Living room browser"),
                              error: duplicateName, focus: $nameIsFocused)
            VStack(alignment: .leading, spacing: 8) {
                let title = text("复制配置自", "Copy mappings from")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: $source, choices: model.profiles) { model.profileName($0) }
                }
                Text(text("将复制所有遥控器的当前有效动作，修改新配置不会影响来源。", "Copies effective actions for all remotes. Changes to this copy will not affect its source."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(text("关联应用（可选）", "App (optional)"), systemImage: "app")
                        .font(KMTheme.heading)
                    Spacer()
                    Menu(text("开发工具", "Dev tools")) {
                        ForEach(DeveloperTool.tools) { tool in
                            Button {
                                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == applicationName {
                                    name = tool.name
                                }
                                bundleIdentifier = tool.id
                                applicationName = tool.name
                            } label: {
                                if let icon = ProfileIcon.bundled[tool.id] {
                                    Label { Text(tool.name) } icon: { Image(nsImage: icon) }
                                } else {
                                    Text(tool.name)
                                }
                            }
                            .disabled(model.configuration.customProfiles?.contains { $0.bundleIdentifier == tool.id } == true)
                        }
                    }
                    .fixedSize()
                    Button(text("选择应用…", "Choose app…")) {
                        if let app = model.chooseProfileApplication() {
                            bundleIdentifier = app.identifier
                            applicationName = app.name
                        }
                    }
                }
                if let applicationName {
                    HStack {
                        ProfileIcon(bundleID: bundleIdentifier, fallback: "app")
                        Text(applicationName)
                        Spacer()
                        Button(text("移除", "Remove")) {
                            self.applicationName = nil
                            bundleIdentifier = nil
                        }
                        .buttonStyle(SettingsAction(kind: .text))
                    }
                    if !model.canCreateProfile(named: name, bundleIdentifier: bundleIdentifier),
                       (model.configuration.customProfiles ?? []).contains(where: { $0.bundleIdentifier == bundleIdentifier }) {
                        Text(text("此应用已关联其他自定义 Profile。", "This app already has a custom profile."))
                            .font(.caption).foregroundStyle(KMTheme.danger)
                    }
                }
                Text(text("关联后按前台应用自动切换；也可创建后再关联。", "Switches automatically with the frontmost app. You can also link an app after creation."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .settingsSurface()
        } footer: {
            HStack {
                Spacer()
                Button(text("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(text("创建", "Create")) {
                    if let profile = model.createProfile(named: name, copying: source, bundleIdentifier: bundleIdentifier, applicationName: applicationName) {
                        onCreate(profile)
                        dismiss()
                    }
                }
                .buttonStyle(SettingsAction(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCreateProfile(named: name, bundleIdentifier: bundleIdentifier))
            }
            .controlSize(.large)
        }
        .frame(width: 480)
        .onAppear { nameIsFocused = true }
    }
}

private struct MappingRow: View {
    @ObservedObject var model: AppModel
    let profile: AppProfile
    let button: RemoteButton

    var body: some View {
        VStack(alignment: .leading) {
            Text(button.title(model.language)).font(KMTheme.heading)
            MappingPickerRow(model: model, profile: profile, button: button)
        }
    }
}

struct DeveloperTool: Identifiable {
    let id: String
    let name: String

    static let tools = [
        DeveloperTool(id: "com.microsoft.VSCode", name: "Visual Studio Code"),
        DeveloperTool(id: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        DeveloperTool(id: "dev.zed.Zed", name: "Zed"),
        DeveloperTool(id: "com.apple.dt.Xcode", name: "Xcode"),
        DeveloperTool(id: "com.google.android.studio", name: "Android Studio"),
        DeveloperTool(id: "com.googlecode.iterm2", name: "iTerm2"),
        DeveloperTool(id: "com.github.GitHubClient", name: "GitHub Desktop"),
        DeveloperTool(id: "com.tinyapp.TablePlus", name: "TablePlus"),
        DeveloperTool(id: "com.anthropic.claudefordesktop", name: "Claude")
    ]
}

private struct ProfileIcon: View {
    let bundleID: String?
    let fallback: String
    @State private var installedIcon: NSImage?

    static let bundled: [String: NSImage] = {
        var directory = Bundle.main.resourceURL?.appending(path: "ProfileIcons")
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app" {
            directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Resources/ProfileIcons")
        }
        #endif
        guard let directory else { return [:] }
        var images: [String: NSImage] = [:]
        let config = AppConfiguration()
        for profile in AppProfile.allCases {
            guard let id = config.bundleIdentifier(for: profile) else { continue }
            images[id] = NSImage(contentsOf: directory.appending(path: profile.rawValue + ".png"))
        }
        for tool in DeveloperTool.tools {
            let image = NSImage(contentsOf: directory.appending(path: tool.id + ".png"))
            image?.size = NSSize(width: 20, height: 20)
            images[tool.id] = image
        }
        return images
    }()

    private var bundledIcon: NSImage? { bundleID.flatMap { Self.bundled[$0] } }

    var body: some View {
        Group {
            if let icon = bundledIcon ?? installedIcon {
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image(systemName: fallback).font(.system(size: 15))
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
        .onChange(of: bundleID, initial: true) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        let workspace = NSWorkspace.shared
        guard bundledIcon == nil, let bundleID, !bundleID.isEmpty,
              let url = workspace.urlForApplication(withBundleIdentifier: bundleID),
              FileManager.default.fileExists(atPath: url.path) else {
            installedIcon = nil
            return
        }
        installedIcon = workspace.icon(forFile: url.path)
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
