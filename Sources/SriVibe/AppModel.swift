import AppKit
import AVFoundation
import Combine
import os
import Speech
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import SriVibeCore

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var devices: [RemoteDevice] = []
    @Published var configuration: AppConfiguration
    @Published private(set) var currentProfile: AppProfile = .default
    @Published private(set) var lastMessage = "Waiting for a paired remote" {
        didSet { statusRevision += 1 }
    }
    @Published private(set) var inputMonitoringGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var statusRevision = 0
    @Published private(set) var diagnostics: [String] = []
    @Published private(set) var voiceState: VoiceTranscriptionState = .idle
    @Published private(set) var remoteIsListening = false
    @Published private(set) var learningButton: RemoteButton?
    private var learningTimeout: Timer?
    @Published private(set) var liveTranscript = ""
    @Published private(set) var microphoneGranted = false
    @Published private(set) var speechRecognitionGranted = false
    @Published private(set) var loginItemStatus = SMAppService.mainApp.status
    @Published private(set) var loginItemError: String?
    var onDockVisibilityChanged: ((Bool) -> Void)?
    var onAppearanceChanged: ((AppAppearance) -> Void)?

    private let store = ConfigurationStore()
    private let monitor = HIDRemoteMonitor()
    private let executor = ActionExecutor()
    private let voiceService = VoiceTranscriptionService()
    private let credentialStore = InstallationKeyStore()
    private let nativeMediaEventSuppressor = NativeMediaEventSuppressor()
    private let touchpadEventDiagnostics = TouchpadEventDiagnostics()
    private let logger = Logger(subsystem: "app.keymote.remote", category: "runtime")
    private let diagnosticInputMode = CommandLine.arguments.contains("--diagnose-input")
        || CommandLine.arguments.contains("--diagnose-touchpad")
    private let touchpadDiagnosticMode = CommandLine.arguments.contains("--diagnose-touchpad")
    private var gestureEngine: ButtonGestureEngine
    private var holdTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?
    private var injectedLiveTranscript = ""
    private var liveSpeechSegment = ""

    init() {
        let loaded = ConfigurationStore().load()
        configuration = loaded
        gestureEngine = ButtonGestureEngine(holdThresholdMilliseconds: loaded.holdThresholdMilliseconds, doubleTapIntervalMilliseconds: loaded.doubleTapIntervalMilliseconds ?? 200)
        monitor.captureRawInput = diagnosticInputMode
        monitor.mircMappings = loaded.mircHIDMappings ?? []
        monitor.onDevicesChanged = { [weak self] devices in Task { @MainActor in self?.setDevices(devices) } }
        monitor.onButtonEvent = { [weak self] id, button, isPressed in
            Task { @MainActor in
                guard let self, self.configuration.selectedDeviceID == id else { return }
                self.handle(button, isPressed: isPressed)
            }
        }
        monitor.onListeningChanged = { [weak self] listening in Task { @MainActor in self?.remoteIsListening = listening } }
        monitor.onStatus = { [weak self] message in Task { @MainActor in self?.lastMessage = message } }
        monitor.onDiagnostic = { [weak self] line in Task { @MainActor in self?.recordDiagnostic(line) } }
        monitor.onDeviceDisconnected = { [weak self] in Task { @MainActor in self?.cancelRemoteInput() } }
        monitor.onMIRCCalibration = { [weak self] id, input in
            Task { @MainActor in
                guard let self, self.configuration.selectedDeviceID == id else { return }
                self.finishLearning(input)
            }
        }
        touchpadEventDiagnostics.onDiagnostic = { [weak self] line in Task { @MainActor in self?.recordDiagnostic(line) } }
        voiceService.onDiagnostic = { [weak self] line in self?.recordDiagnostic(line) }
        voiceService.onPartialTranscript = { [weak self] text in
            Task { @MainActor in self?.receivePartialTranscript(text) }
        }
    }

    var selectedDevice: RemoteDevice? { devices.first { $0.id == configuration.selectedDeviceID } }
    var selectedModelID: String {
        selectedDevice?.layoutID ?? (configuration.selectedDeviceID?.hasPrefix("xiaomi-mirc-") == true
                                    ? RemoteAdapterRegistry.mircID : RemoteAdapterRegistry.appleID)
    }
    var supportedButtons: [RemoteButton] {
        RemoteAdapterRegistry.adapter(identifier: selectedModelID)?.supportedButtons ?? []
    }
    var isMIRC: Bool { selectedModelID == RemoteAdapterRegistry.mircID }

    func isCalibrated(_ button: RemoteButton) -> Bool {
        XiaomiMIRCAdapter(learnedMappings: configuration.mircHIDMappings ?? [])
            .effectiveMappings.contains { $0.button == button }
    }

    func learnButton(_ button: RemoteButton) {
        guard isMIRC, selectedDevice != nil, remoteIsListening else { return }
        cancelRemoteInput()
        learningButton = button
        monitor.learningMIRC = true
        lastMessage = language == .chinese ? "请按一下遥控器上的“\(button.title(language))”键" : "Press \(button.title(language)) on the remote"
        learningTimeout = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.learningButton != nil else { return }
                self.cancelLearning()
                self.lastMessage = self.language == .chinese ? "未收到按键；请确认蓝牙连接与输入监控权限。部分按钮可能不发送蓝牙事件。" : "No key received. Check Bluetooth and Input Monitoring; some buttons may not send Bluetooth events."
            }
        }
    }

    func cancelLearning() {
        learningTimeout?.invalidate()
        learningTimeout = nil
        learningButton = nil
        monitor.cancelLearning()
    }

    private func finishLearning(_ input: HIDUsage) {
        guard let button = learningButton, isMIRC else { return }
        var mappings = configuration.mircHIDMappings ?? []
        // One physical code has exactly one label; relearning replaces aliases.
        mappings.removeAll { $0.button == button || $0.input == input }
        mappings.append(HIDButtonMapping(input: input, button: button))
        configuration.mircHIDMappings = mappings
        monitor.mircMappings = mappings
        cancelLearning()
        persist()
        recordDiagnostic("MIRC learned \(button.rawValue): page=0x\(String(input.page, radix: 16)) usage=0x\(String(input.usage, radix: 16))")
        lastMessage = language == .chinese ? "已学习“\(button.title(language))”，请松开按键" : "Learned \(button.title(language)); release the button"
    }

    private func cancelRemoteInput() {
        gestureEngine.cancelAll()
        cancelLearning()
        executor.stopVolumeAdjustment()
        executor.cancelApplicationSwitcher()
        nativeMediaEventSuppressor.reset()
    }

    var showsInDock: Bool { configuration.showsInDock ?? true }
    var language: AppLanguage { configuration.interfaceLanguage ?? .english }
    var appearance: AppAppearance { configuration.appearance ?? .system }
    var voiceInputMode: VoiceInputMode { configuration.voiceInputMode ?? .disabled }
    var transcriptionSource: TranscriptionSource { configuration.transcriptionSource ?? .localSpeech }
    var speechRecognitionLanguage: SpeechRecognitionLanguage { configuration.speechRecognitionLanguage ?? .automatic }
    var voiceTranscriptionTiming: VoiceTranscriptionTiming { configuration.voiceTranscriptionTiming ?? .afterRecording }
    var cloudTranscriptionProvider: CloudProvider { configuration.cloudTranscriptionProvider ?? .openAI }
    var tvApplicationName: String { configuration.tvApplicationName ?? "ChatGPT" }
    var preferredColorScheme: ColorScheme? {
        switch appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    var runtimeMessage: String { localizedStatus(lastMessage) }
    var statusText: String {
        if diagnosticInputMode { return L10n.text("diagnosticMode", language) }
        if let selectedDevice, remoteIsListening { return L10n.format("connected", language, selectedDevice.name) }
        return localizedStatus(lastMessage)
    }
    var statusSymbol: String { remoteIsListening ? "appletvremote.gen4.fill" : "appletvremote.gen4" }

    func start() {
        refreshPermissions(request: true)
        refreshVoicePermissions()
        nativeMediaEventSuppressor.start()
        if touchpadDiagnosticMode { touchpadEventDiagnostics.start() }
        observeFrontmostApplication()
        monitor.start(selectedID: configuration.selectedDeviceID)
        let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushHolds() }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    func stop() {
        holdTimer?.invalidate()
        cancelRemoteInput()
        monitor.stop()
        nativeMediaEventSuppressor.stop()
        touchpadEventDiagnostics.stop()
        executor.cancelApplicationSwitcher()
        executor.stopVolumeAdjustment()
        voiceService.cancel()
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }

    func refreshPermissions(request: Bool = false) {
        inputMonitoringGranted = PermissionManager.inputMonitoring(request: request)
        accessibilityGranted = PermissionManager.accessibility(request: request)
        statusRevision += 1
    }

    var launchesAtLogin: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval
    }

    func refreshLoginItemStatus() {
        loginItemStatus = SMAppService.mainApp.status
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            if enabled {
                guard Bundle.main.bundleURL.pathExtension == "app" else {
                    loginItemError = language == .chinese
                        ? "请将 Keymote.app 放入“应用程序”文件夹并从那里启动，再开启登录时启动。"
                        : "Move Keymote.app to Applications and launch it there before enabling launch at login."
                    return
                }
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginItemError = error.localizedDescription
        }
        refreshLoginItemStatus()
    }

    func openLoginItemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func refreshVoicePermissions() {
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechRecognitionGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
        statusRevision += 1
    }

    func requestVoicePermissions() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
            }
            refreshVoicePermissions()
        }
    }

    func selectDevice(_ id: String?) {
        cancelRemoteInput()
        configuration.selectedDeviceID = id
        persist()
        monitor.selectDevice(id)
        statusRevision += 1
    }

    func reconnect() { cancelRemoteInput(); monitor.reconnect() }

    func setShowsInDock(_ show: Bool) {
        configuration.showsInDock = show
        persist()
        onDockVisibilityChanged?(show)
    }

    func setLanguage(_ language: AppLanguage) {
        configuration.interfaceLanguage = language
        persist()
        statusRevision += 1
    }

    func setAppearance(_ appearance: AppAppearance) {
        configuration.appearance = appearance
        persist()
        onAppearanceChanged?(appearance)
    }

    func chooseTVApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { return }
        configuration.tvApplicationBundleIdentifier = identifier
        configuration.tvApplicationName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        persist()
        statusRevision += 1
    }

    func updateHoldThreshold(_ milliseconds: Int) {
        configuration.holdThresholdMilliseconds = milliseconds
        gestureEngine = ButtonGestureEngine(holdThresholdMilliseconds: milliseconds, doubleTapIntervalMilliseconds: configuration.doubleTapIntervalMilliseconds ?? 200)
        persist()
    }

    func updateDoubleTapInterval(_ milliseconds: Int) {
        configuration.doubleTapIntervalMilliseconds = milliseconds
        gestureEngine = ButtonGestureEngine(holdThresholdMilliseconds: configuration.holdThresholdMilliseconds, doubleTapIntervalMilliseconds: milliseconds)
        persist()
    }

    func setVoiceInputMode(_ mode: VoiceInputMode) {
        guard mode != .remoteMicrophoneExperimental else {
            lastMessage = language == .chinese ? "遥控器麦克风方案尚未实现" : "Siri Remote microphone is not implemented"
            return
        }
        if voiceState != .idle { voiceService.cancel(); voiceState = .idle }
        configuration.voiceInputMode = mode
        persist()
    }

    func setTranscriptionSource(_ source: TranscriptionSource) {
        configuration.transcriptionSource = source
        persist()
    }

    func setSpeechRecognitionLanguage(_ language: SpeechRecognitionLanguage) {
        configuration.speechRecognitionLanguage = language
        persist()
    }

    func setVoiceTranscriptionTiming(_ timing: VoiceTranscriptionTiming) {
        configuration.voiceTranscriptionTiming = timing
        persist()
    }

    func setCloudTranscriptionProvider(_ provider: CloudProvider) {
        guard provider.supportsTranscription else { return }
        configuration.cloudTranscriptionProvider = provider
        persist()
    }

    func cloudConfiguration(for provider: CloudProvider) -> CloudProviderConfiguration {
        configuration.cloudProviders?[provider] ?? CloudProviderConfiguration()
    }

    func saveCloudConfiguration(_ value: CloudProviderConfiguration, provider: CloudProvider, plainAPIKey: String?) {
        var copy = value
        if let plainAPIKey, !plainAPIKey.isEmpty {
            do { copy.encryptedAPIKey = try credentialStore.encrypt(plainAPIKey) }
            catch { lastMessage = error.localizedDescription; return }
        }
        var providers = configuration.cloudProviders ?? [:]
        providers[provider] = copy
        configuration.cloudProviders = providers
        persist()
    }

    func testCloudProvider(_ provider: CloudProvider) {
        let configuration = cloudConfiguration(for: provider)
        lastMessage = language == .chinese ? "正在测试 \(provider.rawValue)…" : "Testing \(provider.rawValue)…"
        Task {
            do {
                _ = try await CloudModelGateway().generateText("Reply only with OK.", provider: provider, configuration: configuration)
                lastMessage = language == .chinese ? "\(provider.rawValue) 连接成功" : "\(provider.rawValue) connection succeeded"
            } catch { lastMessage = error.localizedDescription }
        }
    }

    var profiles: [AppProfile] { configuration.profiles }

    func profileName(_ profile: AppProfile) -> String {
        if let custom = configuration.customProfiles?.first(where: { $0.id == profile }) { return custom.name }
        switch profile {
        case .default: return L10n.text("default", language)
        case .terminal: return "Terminal"
        case .ghostty: return "Ghostty"
        case .otty: return "Otty"
        case .kitty: return "Kitty"
        case .chrome: return "Chrome"
        case .edge: return "Edge"
        case .chatGPT: return "ChatGPT"
        default: return profile.rawValue
        }
    }

    func canCreateProfile(named name: String, bundleIdentifier: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && !profiles.contains { profileName($0).caseInsensitiveCompare(trimmed) == .orderedSame }
            && (bundleIdentifier == nil || !(configuration.customProfiles ?? []).contains { $0.bundleIdentifier == bundleIdentifier })
    }

    func createProfile(named name: String, copying source: AppProfile, bundleIdentifier: String?, applicationName: String?) -> AppProfile? {
        guard canCreateProfile(named: name, bundleIdentifier: bundleIdentifier),
              let id = configuration.createProfile(name: name, copying: source, bundleIdentifier: bundleIdentifier, applicationName: applicationName)
        else { return nil }
        persist()
        updateProfile()
        return id
    }

    func deleteProfile(_ profile: AppProfile) {
        guard configuration.deleteProfile(profile) else { return }
        cancelRemoteInput()
        persist()
        updateProfile()
    }

    func chooseProfileApplication(for profile: AppProfile) -> String? {
        guard let index = configuration.customProfiles?.firstIndex(where: { $0.id == profile }),
              let application = chooseProfileApplication() else { return nil }
        guard !(configuration.customProfiles ?? []).contains(where: { $0.id != profile && $0.bundleIdentifier == application.identifier }) else {
            return language == .chinese ? "该应用已关联其他 Profile，请选择其他应用。" : "This app already has a custom profile. Choose another app."
        }
        configuration.customProfiles?[index].bundleIdentifier = application.identifier
        configuration.customProfiles?[index].applicationName = application.name
        cancelRemoteInput()
        persist()
        updateProfile()
        return nil
    }

    func chooseProfileApplication() -> (identifier: String, name: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return (identifier, name)
    }

    func action(for button: RemoteButton, gesture: ButtonGesture, profile: AppProfile) -> RemoteAction {
        configuration.resolvedAction(for: button, gesture: gesture, profile: profile, modelID: selectedModelID)
    }

    func configuredAction(for button: RemoteButton, gesture: ButtonGesture, profile: AppProfile) -> RemoteAction {
        configuration.mappings(for: selectedModelID)[profile]?.action(for: button, gesture: gesture) ?? .none
    }

    func setAction(_ action: RemoteAction, for button: RemoteButton, gesture: ButtonGesture, profile: AppProfile) {
        guard AppConfiguration.allowedActions(for: profile).contains(action) else { return }
        configuration.setAction(action, for: button, gesture: gesture, profile: profile, modelID: selectedModelID)
        persist()
        if action == .launchSelectedApplication { chooseTVApplication() }
    }

    private func setDevices(_ next: [RemoteDevice]) {
        devices = next
        statusRevision += 1
        if configuration.selectedDeviceID == nil, let first = next.first {
            selectDevice(first.id)
        }
    }

    private func observeFrontmostApplication() {
        updateProfile()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.updateProfile() } }
    }

    private func updateProfile() {
        let next = configuration.profile(forBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        guard currentProfile != next else { return }
        currentProfile = next
        if voiceState != .idle {
            voiceService.cancel()
            voiceState = .idle
            lastMessage = language == .chinese ? "因切换应用已取消录音" : "Recording cancelled because the active profile changed"
        }
        statusRevision += 1
    }

    private func handle(_ button: RemoteButton, isPressed: Bool) {
        guard learningButton == nil else { return }
        if button == .playPause, isPressed {
            nativeMediaEventSuppressor.suppressNextPlayPauseEvent()
        }
        if !isMIRC, button == .volumeUp || button == .volumeDown {
            let hasVolumeTapMapping = action(for: button, gesture: .tap, profile: currentProfile) != .none
                || action(for: button, gesture: .doubleTap, profile: currentProfile) != .none
            if hasVolumeTapMapping {
                if isPressed { nativeMediaEventSuppressor.beginSuppressingVolume(up: button == .volumeUp) }
                else { nativeMediaEventSuppressor.endSuppressingVolume(up: button == .volumeUp) }
            }
        }
        if isPressed {
            updateProfile()
            let profile: AppProfile = button == .tv && !isMIRC && !currentProfile.isCustom ? .default : currentProfile
            let detectsDoubleTap = diagnosticInputMode
                || action(for: button, gesture: .doubleTap, profile: profile) != .none
            gestureEngine.press(button, at: Date(), detectsDoubleTap: detectsDoubleTap)
        } else {
            perform(gestureEngine.release(button, at: Date()))
            // A delayed timer may recognize a hold during release. Stop any
            // volume repeat after processing that final output as well.
            if button == .volumeUp || button == .volumeDown { executor.stopVolumeAdjustment() }
        }
    }

    private func flushHolds() { perform(gestureEngine.advance(to: Date())) }

    private func perform(_ outputs: [GestureOutput]) {
        guard !outputs.isEmpty else { return }
        updateProfile()
        for case let .perform(button, gesture) in outputs {
            if diagnosticInputMode {
                lastMessage = "Captured \(button.rawValue) \(gesture.rawValue)"
                recordDiagnostic("Captured \(selectedModelID): \(button.rawValue) \(gesture.rawValue)")
                continue
            }
            if let switcherResult = performApplicationSwitcherAction(for: button) {
                lastMessage = switcherResult
                recordDiagnostic("Application switcher: \(switcherResult)")
                continue
            }
            let actionProfile: AppProfile = button == .tv && !isMIRC && !currentProfile.isCustom ? .default : currentProfile
            let action = self.action(for: button, gesture: gesture, profile: actionProfile)
            recordDiagnostic("\(currentProfile.rawValue): \(button.rawValue) \(gesture.rawValue) → \(action.rawValue)")
            if action == .toggleVoiceTranscription {
                guard voiceInputMode == .macMicrophone else {
                    lastMessage = language == .chinese ? "请先在设备设置中启用 Mac 麦克风转写" : "Enable Mac microphone transcription in Device settings first"
                    continue
                }
                toggleVoiceTranscription()
                continue
            }
            guard accessibilityGranted else {
                lastMessage = "Accessibility permission is required to perform actions"
                continue
            }
            if action != .none {
                let result = executor.execute(action, for: configuration.executionProfile(for: currentProfile), tvApplicationBundleIdentifier: configuration.tvApplicationBundleIdentifier)
                if gesture != .hold, action == .adjustVolumeUp || action == .adjustVolumeDown {
                    executor.stopVolumeAdjustment()
                }
                lastMessage = result
                recordDiagnostic("Action result: \(result)")
            }
        }
    }

    private func toggleVoiceTranscription() {
        recordDiagnostic("Voice: voice button received state=\(voiceState) mode=\(voiceInputMode.rawValue) profile=\(currentProfile.rawValue)")
        if voiceState == .idle {
            let source = transcriptionSource
            let recognitionLanguage = speechRecognitionLanguage
            let timing = voiceTranscriptionTiming
            if source == .cloud {
                let provider = cloudTranscriptionProvider
                guard provider.supportsTranscription else {
                    lastMessage = language == .chinese ? "Claude 当前不支持云端语音转写" : "Claude does not support cloud transcription"
                    return
                }
                let cloud = cloudConfiguration(for: provider)
                guard cloud.isEnabled, cloud.encryptedAPIKey != nil, !cloud.transcriptionModel.isEmpty else {
                    lastMessage = language == .chinese ? "请先配置云端转写提供者和模型" : "Configure a cloud transcription provider and model first"
                    return
                }
            }
            // Reserve the toggle immediately so repeated HID events cannot
            // launch multiple concurrent audio/Speech initialization tasks.
            voiceState = .transcribing
            liveTranscript = ""
            injectedLiveTranscript = ""
            liveSpeechSegment = ""
            lastMessage = language == .chinese ? "正在启动录音…" : "Starting recording…"
            Task {
                do {
                    try await voiceService.start(source: source, localeIdentifier: recognitionLanguage.localeIdentifier, timing: timing)
                    voiceState = .recording
                    lastMessage = language == .chinese ? "正在录音，再次轻按语音键结束" : "Recording — tap the voice button again to stop"
                } catch {
                    voiceState = .idle
                    lastMessage = error.localizedDescription
                    recordDiagnostic("Voice: start failed: \(error.localizedDescription)")
                    refreshVoicePermissions()
                }
            }
        } else if voiceState == .recording {
            voiceState = .transcribing
            lastMessage = language == .chinese ? "正在转写…" : "Transcribing…"
            let source = transcriptionSource
            let provider = cloudTranscriptionProvider
            let cloud = cloudConfiguration(for: provider)
            let languageCode = speechRecognitionLanguage.languageCode ?? Locale.autoupdatingCurrent.language.languageCode?.identifier
            Task {
                do {
                    let text = try await voiceService.stop(source: source, cloudProvider: provider, cloudConfiguration: cloud, languageCode: languageCode)
                    recordDiagnostic("Voice: transcription returned length=\(text.count)")
                    let copied: Bool
                    let pasted: Bool
                    if accessibilityGranted {
                        let hasLiveText = voiceTranscriptionTiming == .realtime && !injectedLiveTranscript.isEmpty
                        if hasLiveText, text == injectedLiveTranscript {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(text, forType: .string)
                            pasted = copied // The final text is already at the cursor.
                        } else if hasLiveText {
                            pasted = executor.replaceTransientTextAtCursor(previous: injectedLiveTranscript, with: text)
                            copied = pasted
                        } else {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(text, forType: .string)
                            pasted = copied && executor.pasteFromClipboard()
                        }
                        if pasted { injectedLiveTranscript = text }
                    } else {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(text, forType: .string)
                        pasted = false
                    }
                    liveTranscript = text
                    liveSpeechSegment = ""
                    recordDiagnostic("Voice: clipboard write=\(copied)")
                    recordDiagnostic("Voice: paste attempted=\(accessibilityGranted) result=\(pasted)")
                    lastMessage = accessibilityGranted
                        ? (language == .chinese ? "已转写并粘贴" : "Transcribed and pasted")
                        : (language == .chinese ? "已转写并复制到剪贴板（需要辅助功能权限以自动粘贴）" : "Transcribed and copied; Accessibility is required to paste")
                    recordDiagnostic("Voice transcription completed using \(source.rawValue)")
                } catch {
                    lastMessage = error.localizedDescription
                    recordDiagnostic("Voice transcription failed: \(error.localizedDescription)")
                }
                voiceState = .idle
            }
        }
    }

    private func receivePartialTranscript(_ text: String) {
        guard voiceTranscriptionTiming == .realtime, voiceState == .recording else { return }
        liveTranscript = text
        guard accessibilityGranted else { return }
        applyLiveSpeechCandidate(text)
    }

    /// Speech may restart its partial hypothesis after a short pause. Keep the
    /// text that was already committed to the target app and only revise the
    /// current trailing hypothesis.
    private func applyLiveSpeechCandidate(_ candidate: String) {
        guard !candidate.isEmpty else { return }
        guard candidate != liveSpeechSegment else { return }

        if liveSpeechSegment.isEmpty {
            replaceLiveSuffix(previous: "", with: candidate)
            return
        }

        let prefixLength = commonPrefixLength(liveSpeechSegment, candidate)
        // A meaningful shared prefix means Speech is revising the same phrase.
        // Otherwise it has begun a new utterance after a pause: append it.
        if prefixLength >= 2 {
            let previousSuffix = String(liveSpeechSegment.dropFirst(prefixLength))
            let replacementSuffix = String(candidate.dropFirst(prefixLength))
            replaceLiveSuffix(previous: previousSuffix, with: replacementSuffix, replacingSegmentWith: candidate)
        } else {
            let separator = injectedLiveTranscript.isEmpty || injectedLiveTranscript.hasSuffix(" ") || injectedLiveTranscript.hasSuffix("\n") ? "" : " "
            replaceLiveSuffix(previous: "", with: separator + candidate, replacingSegmentWith: candidate)
        }
    }

    private func replaceLiveSuffix(previous: String, with replacement: String, replacingSegmentWith segment: String? = nil) {
        guard executor.replaceTransientTextAtCursor(previous: previous, with: replacement) else {
            recordDiagnostic("Voice: live text update failed")
            return
        }
        if !previous.isEmpty { injectedLiveTranscript.removeLast(previous.count) }
        injectedLiveTranscript += replacement
        liveSpeechSegment = segment ?? replacement
        liveTranscript = injectedLiveTranscript
        recordDiagnostic("Voice: live text updated length=\(injectedLiveTranscript.count)")
    }

    private func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        zip(lhs, rhs).prefix { $0 == $1 }.count
    }


    private func performApplicationSwitcherAction(for button: RemoteButton) -> String? {
        guard executor.isApplicationSwitcherActive else { return nil }
        switch button {
        case .left: return executor.moveApplicationSwitcherSelection(forward: false)
        case .right: return executor.moveApplicationSwitcherSelection(forward: true)
        case .center: return executor.confirmApplicationSwitcher()
        case .back: return executor.cancelApplicationSwitcher()
        default: return nil
        }
    }

    private func persist() { store.save(configuration) }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnostics.joined(separator: "\n"), forType: .string)
        lastMessage = "Diagnostics copied to clipboard"
    }

    private func recordDiagnostic(_ line: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        diagnostics.append("\(timestamp) \(line)")
        if diagnostics.count > 200 { diagnostics.removeFirst(diagnostics.count - 200) }
        logger.notice("\(line, privacy: .public)")
    }

    private func localizedStatus(_ status: String) -> String {
        let keys: [String: String] = [
            "Waiting for a paired remote": "waiting",
            "Searching for paired remotes": "searchingRemotes",
            "Remote input ready": "remoteReady",
            "Select a remote": "selectRemote",
            "Selected remote": "remoteReady",
            "Remote disconnected": "remoteDisconnected",
            "Remote unavailable or Input Monitoring permission required": "remoteUnavailable",
            "Could not isolate MIRC keyboard input; reconnect and check Accessibility permission": "mircIsolationFailed",
            "Accessibility permission is required to perform actions": "accessibilityNeeded",
            "Diagnostics copied to clipboard": "diagnosticsCopied"
        ]
        return keys[status].map { L10n.text($0, language) } ?? status
    }
}
