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
        case device, mappings, cloud, permissions, diagnostics

        var symbol: String {
            switch self {
            case .device: "dot.radiowaves.left.and.right"
            case .mappings: "rectangle.3.group"
            case .cloud: "cloud"
            case .permissions: "lock.shield"
            case .diagnostics: "stethoscope"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element) { index, tab in
                    Button { selectedTab = tab } label: {
                        Label(tab == .cloud ? (model.language == .chinese ? "云端模型" : "Cloud models") : t(tab.rawValue),
                              systemImage: tab.symbol)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SettingsTabButtonStyle(isSelected: selectedTab == tab))
                    .accessibilityAddTraits(selectedTab == tab ? [.isSelected] : [])
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
            .padding(5)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: 820)
            .padding(.horizontal, 28)
            .padding(.vertical, 18)

            Divider().overlay(Color.primary.opacity(0.025))

            // Retain each page's local edits and scroll position when switching tabs.
            ZStack {
                tabPage(.device) { deviceView }
                tabPage(.mappings) { mappingsView }
                tabPage(.cloud) { cloudView }
                tabPage(.permissions) { permissionsView }
                tabPage(.diagnostics) { diagnosticsView }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(model.preferredColorScheme)
        .onAppear { model.refreshLoginItemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLoginItemStatus()
        }
        .onChange(of: model.selectedModelID) { _, _ in
            if !model.supportedButtons.contains(selectedButton) { selectedButton = .center }
        }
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pageHeading(t("device"), subtitle: localized("连接遥控器，调整你的操作与语音偏好。", "Connect your remote and personalize controls and voice input."))
                remoteSettings
                applicationSettings
                voiceSettings
                timingSettings
            }
            .frame(maxWidth: 820)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private var remoteSettings: some View {
        deviceSection(localized("遥控器连接", "Remote connection"), subtitle: "Apple Siri Remote · Xiaomi MIRC", symbol: "dot.radiowaves.left.and.right") {
            deviceRow(t("activeRemote")) {
                Picker(t("activeRemote"), selection: Binding(
                    get: { model.configuration.selectedDeviceID ?? "" },
                    set: { model.selectDevice($0.isEmpty ? nil : $0) }
                )) {
                    Text(t("noRemote")).tag("")
                    ForEach(model.devices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .labelsHidden()
                .frame(width: 260)
            }
            HStack(spacing: 12) {
                Label(model.statusText, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                Button { model.reconnect() } label: {
                    Label(t("reconnect"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(18)
            .background(Color.primary.opacity(0.025))
        }
    }

    private var applicationSettings: some View {
        deviceSection(t("application"), subtitle: localized("显示方式、界面语言与启动应用", "Display, language and launch preferences"), symbol: "app.badge") {
            deviceRow(localized("登录时启动", "Launch at login"), detail: localized("登录 Mac 后自动运行 Keymote", "Automatically run Keymote when you log in to your Mac")) {
                Toggle(localized("登录时启动", "Launch at login"), isOn: Binding(
                    get: { model.launchesAtLogin },
                    set: { model.setLaunchesAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            if model.loginItemStatus == .requiresApproval {
                deviceRow(localized("等待系统批准", "System approval required"), detail: localized("请在系统设置中允许 Keymote 登录时运行。", "Allow Keymote to run at login in System Settings.")) {
                    Button(localized("打开登录项设置…", "Open Login Items…")) { model.openLoginItemSettings() }
                        .buttonStyle(.bordered)
                }
            }
            if let error = model.loginItemError {
                Text(localized("无法更改登录时启动：", "Could not change launch at login: ") + error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }
            deviceDivider
            deviceRow(t("showInDock")) {
                Toggle(t("showInDock"), isOn: Binding(
                    get: { model.showsInDock },
                    set: { model.setShowsInDock($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            deviceDivider
            deviceRow(t("language")) {
                Picker(t("language"), selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                    ForEach(AppLanguage.allCases, id: \.self) { Text($0.title(model.language)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 220)
            }
            deviceDivider
            deviceRow(t("appearance")) {
                Picker(t("appearance"), selection: Binding(get: { model.appearance }, set: { model.setAppearance($0) })) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title(model.language)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }
            deviceDivider
            deviceRow(localized("启动目标应用", "Launch target app"), detail: model.tvApplicationName) {
                Button(localized("选择应用…", "Choose app…")) { model.chooseTVApplication() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var voiceSettings: some View {
        deviceSection(localized("语音转写", "Voice transcription"), subtitle: localized("选择音频输入与识别方式", "Choose audio input and recognition options"), symbol: "waveform") {
            deviceRow(localized("输入模式", "Input mode")) {
                Picker(localized("输入模式", "Input mode"), selection: Binding(get: { model.voiceInputMode }, set: { model.setVoiceInputMode($0) })) {
                    Text(localized("关闭", "Off")).tag(VoiceInputMode.disabled)
                    Text(localized("Mac 麦克风转写", "Mac microphone transcription")).tag(VoiceInputMode.macMicrophone)
                    Text(localized("遥控器麦克风（尚未实现）", "Remote microphone (not implemented)"))
                        .tag(VoiceInputMode.remoteMicrophoneExperimental)
                        .disabled(true)
                }
                .labelsHidden()
                .frame(width: 260)
            }
            if model.voiceInputMode == .macMicrophone {
                deviceDivider
                deviceRow(localized("识别来源", "Recognition source")) {
                    Picker(localized("识别来源", "Recognition source"), selection: Binding(get: { model.transcriptionSource }, set: { model.setTranscriptionSource($0) })) {
                        Text(localized("macOS 本地 Speech", "macOS local Speech")).tag(TranscriptionSource.localSpeech)
                        Text(localized("云端模型", "Cloud model")).tag(TranscriptionSource.cloud)
                    }
                    .labelsHidden()
                    .frame(width: 260)
                }
                deviceDivider
                deviceRow(localized("语音识别语言", "Speech recognition language")) {
                    Picker(localized("语音识别语言", "Speech recognition language"), selection: Binding(get: { model.speechRecognitionLanguage }, set: { model.setSpeechRecognitionLanguage($0) })) {
                        Text(localized("跟随 macOS", "Follow macOS")).tag(SpeechRecognitionLanguage.automatic)
                        Text("English (United States)").tag(SpeechRecognitionLanguage.englishUS)
                        Text("中文（简体，中国大陆）").tag(SpeechRecognitionLanguage.chineseSimplified)
                    }
                    .labelsHidden()
                    .frame(width: 260)
                }
                deviceDivider
                deviceRow(localized("转写时机", "Transcription timing")) {
                    Picker(localized("转写时机", "Transcription timing"), selection: Binding(get: { model.voiceTranscriptionTiming }, set: { model.setVoiceTranscriptionTiming($0) })) {
                        Text(localized("录音结束后", "After recording")).tag(VoiceTranscriptionTiming.afterRecording)
                        Text(localized("实时转写", "Realtime")).tag(VoiceTranscriptionTiming.realtime)
                    }
                    .labelsHidden()
                    .frame(width: 260)
                }
                if model.transcriptionSource == .cloud {
                    deviceDivider
                    deviceRow(localized("云端转写提供者", "Cloud transcription provider")) {
                        Picker(localized("云端转写提供者", "Cloud transcription provider"), selection: Binding(get: { model.cloudTranscriptionProvider }, set: { model.setCloudTranscriptionProvider($0) })) {
                            ForEach(CloudProvider.allCases.filter(\.supportsTranscription), id: \.self) { provider in
                                Text(provider.title).tag(provider)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 260)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    if model.transcriptionSource == .cloud && model.voiceTranscriptionTiming == .realtime {
                        Label(localized("云端模式会在停止录音后统一提交；实时转写目前仅适用于 macOS 本地 Speech。", "Cloud audio is submitted after recording; realtime transcription currently applies only to macOS local Speech."), systemImage: "info.circle")
                    }
                    if model.voiceTranscriptionTiming == .realtime, !model.liveTranscript.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(localized("实时转写", "Live transcription"), systemImage: "waveform")
                            Text(model.liveTranscript).foregroundStyle(.primary).textSelection(.enabled)
                        }
                    }
                    Label(localized("将语音键轻按设为“语音转写”；非默认 Profile 可设为“默认”以继承默认 Profile。", "Set voice button tap to Voice transcription; non-default profiles can use Default to inherit the Default profile."), systemImage: "mic")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(Color.primary.opacity(0.025))
            }
        }
    }

    private var timingSettings: some View {
        deviceSection(localized("按键时序", "Button timing"), subtitle: localized("调整长按与双击的识别灵敏度", "Fine-tune hold and double-tap recognition"), symbol: "timer") {
            deviceRow(localized("长按阈值", "Long-press threshold"), detail: localized("按住多久触发长按操作", "How long to hold before the action triggers")) {
                Stepper(
                    value: Binding(
                        get: { model.configuration.holdThresholdMilliseconds },
                        set: { model.updateHoldThreshold($0) }
                    ),
                    in: 300...1_500,
                    step: 50
                ) {
                    Text("\(model.configuration.holdThresholdMilliseconds) ms").monospacedDigit()
                }
                .accessibilityLabel(localized("长按阈值", "Long-press threshold"))
                .frame(width: 150)
            }
            deviceDivider
            deviceRow(localized("双击间隔", "Double-tap interval"), detail: localized("已配置双击的按键才会等待此间隔", "Only buttons with a double-tap action wait for this interval")) {
                Stepper(
                    value: Binding(
                        get: { model.configuration.doubleTapIntervalMilliseconds ?? 200 },
                        set: { model.updateDoubleTapInterval($0) }
                    ),
                    in: 150...800,
                    step: 25
                ) {
                    Text("\(model.configuration.doubleTapIntervalMilliseconds ?? 200) ms").monospacedDigit()
                }
                .accessibilityLabel(localized("双击间隔", "Double-tap interval"))
                .frame(width: 150)
            }
        }
    }

    private var deviceDivider: some View {
        Divider().padding(.horizontal, 20)
    }

    private func deviceSection<Content: View>(_ title: String, subtitle: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            deviceDivider
            content()
        }
        .pickerStyle(.menu)
        .settingsSurface()
    }

    private func deviceRow<Content: View>(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            content()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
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
            .background(Color.primary.opacity(0.025))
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    pageHeading(t("permissions"), subtitle: localized("管理遥控器操作与语音转写所需的系统权限。", "Manage system access for remote control and voice transcription."))
                    Spacer()
                    Button { model.refreshPermissions() } label: {
                        Label(t("refresh"), systemImage: "arrow.clockwise")
                    }
                    .controlSize(.large)
                }

                VStack(alignment: .leading, spacing: 0) {
                    permissionRow(localized("输入监控", "Input Monitoring"), description: t("inputDescription"), symbol: "keyboard", granted: model.inputMonitoringGranted)
                    Divider().padding(.leading, 78)
                    permissionRow(localized("辅助功能", "Accessibility"), description: t("accessibilityDescription"), symbol: "accessibility", granted: model.accessibilityGranted)
                    permissionAction(localized("遥控器操作", "Remote control"), button: t("requestPermissions")) {
                        model.refreshPermissions(request: true)
                    }
                }
                .settingsSurface()

                VStack(alignment: .leading, spacing: 0) {
                    permissionRow(localized("麦克风", "Microphone"), description: localized("使用 Mac 麦克风录制语音。", "Record voice using your Mac microphone."), symbol: "mic", granted: model.microphoneGranted)
                    Divider().padding(.leading, 78)
                    permissionRow(localized("语音识别", "Speech Recognition"), description: localized("使用 macOS 本地 Speech 进行语音转写。", "Transcribe speech with macOS local Speech."), symbol: "waveform", granted: model.speechRecognitionGranted)
                    permissionAction(localized("语音转写", "Voice transcription"), button: localized("请求语音权限", "Request voice permissions")) {
                        model.requestVoicePermissions()
                    }
                }
                .settingsSurface()
            }
            .frame(maxWidth: 820)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private func permissionRow(_ title: String, description: String, symbol: String, granted: Bool) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(description).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            Label(granted ? localized("已授权", "Granted") : localized("待授权", "Not granted"),
                  systemImage: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(granted ? Color.teal : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background((granted ? Color.teal : Color.secondary).opacity(0.08), in: Capsule())
                .fixedSize()
        }
        .padding(20)
    }

    private func permissionAction(_ title: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(button, action: action).buttonStyle(.bordered).controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.025))
    }

    private var cloudView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.language == .chinese ? "云端模型" : "Cloud models")
                        .font(.system(size: 26, weight: .bold))
                    Text(model.language == .chinese ? "连接模型服务，为语音转写与文本生成配置专属模型。" : "Connect your providers for voice transcription and text generation.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 4)
                ForEach(CloudProvider.allCases, id: \.self) { provider in
                    CloudProviderCard(model: model, provider: provider)
                }
                Label(model.language == .chinese ? "凭据加密保存在本机配置中，解密密钥由 macOS 钥匙串保管。" : "Credentials are encrypted locally. The decryption key is stored in macOS Keychain.", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .frame(maxWidth: 820)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var diagnosticsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pageHeading(t("diagnostics"), subtitle: localized("查看运行状态与最近事件，快速定位连接和按键问题。", "Inspect runtime status and recent events to troubleshoot connection and button issues."))

                HStack(alignment: .top, spacing: 16) {
                    diagnosticSummary(t("runtimeStatus"), value: model.statusText, symbol: "waveform.path.ecg")
                    diagnosticSummary(localized("当前应用配置", "Active profile"), value: model.profileName(model.currentProfile), symbol: model.currentProfile.symbol)
                }

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Label(localized("事件日志", "Event log"), systemImage: "text.alignleft")
                            .font(.headline)
                        Text(localized("最近 20 条", "Last 20 events"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.copyDiagnostics() } label: {
                            Label(t("copyDiagnostics"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(18)
                    Divider()
                    Group {
                        if model.diagnostics.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "doc.text").font(.system(size: 30, weight: .light))
                                Text(t("noDiagnostics")).font(.callout)
                            }
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 230)
                        } else {
                            ScrollView([.horizontal, .vertical]) {
                                Text(model.diagnostics.suffix(20).joined(separator: "\n"))
                                    .font(.system(size: 12, design: .monospaced))
                                    .lineSpacing(7)
                                    .textSelection(.enabled)
                                    .padding(20)
                            }
                            .frame(height: 250)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.025))
                }
                .settingsSurface()

                Label(t("v1Scope"), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 820)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private func diagnosticSummary(_ title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .medium))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
        .padding(20)
        .settingsSurface()
    }

    private func pageHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.bottom, 4)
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
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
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

private extension CloudProvider {
    var accent: Color {
        switch self {
        case .anthropic: .orange
        case .openAI: .teal
        case .openRouter: .indigo
        }
    }

    var symbol: String {
        switch self {
        case .anthropic: "sparkle"
        case .openAI: "waveform"
        case .openRouter: "arrow.triangle.branch"
        }
    }

    var title: String {
        switch self {
        case .anthropic: "Claude (Anthropic API)"
        case .openAI: "OpenAI API"
        case .openRouter: "OpenRouter"
        }
    }
}

private struct CloudProviderCard: View {
    @ObservedObject var model: AppModel
    let provider: CloudProvider
    @State private var enabled = false
    @State private var apiKey = ""
    @State private var transcriptionModel = ""
    @State private var textModel = ""
    @State private var loaded = false
    @FocusState private var focusedField: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: provider.symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(provider.accent)
                    .frame(width: 46, height: 46)
                    .background(provider.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(provider.title).font(.system(size: 16, weight: .semibold))
                    Text(provider.supportsTranscription
                         ? localized("语音转写 · 文本生成", "Transcription · Text generation")
                         : localized("文本生成", "Text generation"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(localized("启用", "Enabled"), isOn: $enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(provider.accent)
            }
            .padding(20)

            Divider().padding(.horizontal, 20)

            VStack(alignment: .leading, spacing: 18) {
                field(localized("API 密钥", "API key")) {
                    SecureField(hasStoredKey
                                ? localized("输入新密钥以替换现有密钥", "Enter a new key to replace the saved key")
                                : localized("输入 API 密钥", "Enter your API key"), text: $apiKey)
                }
                HStack(spacing: 5) {
                    Image(systemName: hasStoredKey ? "checkmark.circle.fill" : "key")
                        .foregroundStyle(hasStoredKey ? Color.teal : Color.secondary)
                    Text(hasStoredKey
                         ? localized("已保存密钥，留空即可保留", "Key saved. Leave blank to keep it.")
                         : localized("密钥将在保存时加密", "Your key is encrypted when saved."))
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.top, -10)

                HStack(alignment: .top, spacing: 16) {
                    if provider.supportsTranscription {
                        field(localized("转写模型", "Transcription model")) {
                            TextField(localized("转写模型 ID", "Transcription model ID"), text: $transcriptionModel)
                        }
                    }
                    field(localized("文本模型", "Text model")) {
                        TextField(localized("文本模型 ID", "Text model ID"), text: $textModel)
                    }
                }
            }
            .padding(20)

            HStack(spacing: 10) {
                Label(enabled ? localized("已启用", "Enabled") : localized("未启用", "Disabled"),
                      systemImage: enabled ? "checkmark.circle" : "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(localized("测试连接", "Test connection")) { save(); model.testCloudProvider(provider) }
                    .buttonStyle(.bordered)
                Button(localized("保存配置", "Save changes")) { save() }
                    .buttonStyle(.borderedProminent)
                    .tint(provider.accent)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Color.primary.opacity(0.025))
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .onAppear { load() }
    }

    private var hasStoredKey: Bool {
        model.cloudConfiguration(for: provider).encryptedAPIKey?.isEmpty == false
    }

    private func localized(_ chinese: String, _ english: String) -> String {
        model.language == .chinese ? chinese : english
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            content()
                .textFieldStyle(.plain)
                .focused($focusedField, equals: title)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(focusedField == title ? provider.accent : Color.primary.opacity(0.09),
                                      lineWidth: focusedField == title ? 2 : 1)
                }
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func load() {
        guard !loaded else { return }
        let config = model.cloudConfiguration(for: provider)
        enabled = config.isEnabled
        transcriptionModel = config.transcriptionModel
        textModel = config.textModel
        loaded = true
    }

    private func save() {
        model.saveCloudConfiguration(
            CloudProviderConfiguration(isEnabled: enabled, encryptedAPIKey: model.cloudConfiguration(for: provider).encryptedAPIKey, transcriptionModel: transcriptionModel, textModel: textModel),
            provider: provider,
            plainAPIKey: apiKey.isEmpty ? nil : apiKey
        )
        apiKey = ""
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
        case .terminal, .ghostty, .otty, .kitty: "terminal"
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
    func title(_ language: AppLanguage) -> String { L10n.text(self == .english ? "english" : "chinese", language) }
}

private extension AppAppearance {
    func title(_ language: AppLanguage) -> String { L10n.text(rawValue, language) }
}
