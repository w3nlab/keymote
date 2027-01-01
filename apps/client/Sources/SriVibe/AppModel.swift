import KeymoteASR
import AppKit
import AVFoundation
import Combine
import os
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
    @Published private(set) var remoteIsListening = false
    @Published private(set) var learningButton: RemoteButton?
    private var learningTimeout: Timer?
    @Published private(set) var microphoneGranted = false
    @Published private(set) var loginItemStatus = SMAppService.mainApp.status
    @Published private(set) var loginItemError: String?
    var onDockVisibilityChanged: ((Bool) -> Void)?
    var onAppearanceChanged: ((AppAppearance) -> Void)?

    private let store: ConfigurationStore
    private let preferencesStore: UserDefaults
    private var retentionTask: Task<Void,Never>?
    private let monitor = HIDRemoteMonitor()
    private let executor = ActionExecutor()
    let corrections = CorrectionObserver()
    private let rejectedKey = "voice.rejected.v1"
    func reject(_ item: DictionaryEntry) {
        do {
            var rejected = preferencesStore.stringArray(forKey:rejectedKey) ?? []
            rejected.append(try vault.digest(item))
            preferencesStore.set(Array(rejected.suffix(1000)),forKey:rejectedKey)
            voiceOptions.words.removeAll { $0.id == item.id }
            if !dictionaryError && voiceOptions.preferences.statistics { metrics.decision(false) }
        } catch { dictionaryError = true }
    }
    func clearLearning() {
        corrections.stop()
        voiceOptions.words.removeAll { $0.pending || $0.source == "learned" }
        preferencesStore.removeObject(forKey:rejectedKey)
    }
    func propose(_ item: DictionaryEntry) {
        guard voiceOptions.preferences.allowsCorrection(in: item.scope ?? ""),
              let hash = try? vault.digest(item),
              !(preferencesStore.stringArray(forKey:rejectedKey) ?? []).contains(hash) else { return }
        pruneCandidates()
        var words = voiceOptions.words
        if let i = words.firstIndex(where: { $0.pending && $0.scope == item.scope && $0.term == item.term && $0.aliases == item.aliases }) {
            words[i].hits = (words[i].hits ?? 1)+1
            words[i].updated = Date()
        } else if !VoiceLearning.conflict(item,in:words) { words.append(item) }
        voiceOptions.words = words
    }
    let team: TeamHub
    let metrics: VoiceMetrics
    let vault: DictionaryVault
    @Published var dictionaryError = false
    private var migrated = false
    let voiceHistory: VoiceHistory
    private let smart = VoiceSessionController()
    var voiceSessionActive: Bool { smart.active }
    private var voiceGestures = ButtonGestureEngine()
    private var capturedButtons = Set<RemoteButton>()
    private var decidingSiri = false
    @Published private(set) var shortcutReady = false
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

    init(defaults: UserDefaults = .standard, vault: DictionaryVault = .init(), history: VoiceHistory = .init()) {
        team = TeamHub(defaults: defaults)
        metrics = VoiceMetrics(defaults)
        self.vault = vault
        self.voiceHistory = history
        preferencesStore = defaults
        store = ConfigurationStore(defaults:defaults)
        let loaded = store.load()
        configuration = loaded
        gestureEngine = ButtonGestureEngine(holdThresholdMilliseconds: loaded.holdThresholdMilliseconds, doubleTapIntervalMilliseconds: loaded.doubleTapIntervalMilliseconds ?? 200)
        do {
            let old = voiceOptions.words
            let stored = try vault.load(old)
            migrated = true
            if !stored.isEmpty {
                var options = voiceOptions
                options.words = stored
                configuration.smartVoice = options
            }
            if !old.isEmpty { persist() }
            pruneCandidates()
        } catch { dictionaryError = true }
        voiceHistory.preferences = voiceOptions.preferences
        if voiceOptions.preferences.days > 0 || voiceOptions.preferences.audio || preferencesStore.bool(forKey:"voice.audio.retained") {
            voiceHistory.trim()
        }
        smart.teamEnabled = { [weak self] in self?.team.enabled == true }
        smart.teamContextID = { [weak self] in self?.team.voiceContext }
        smart.teamRoute = { [weak self] text in
            guard let self else { return nil }
            self.team.chinese = self.language == .chinese
            return await self.team.route(text, source: "voice", forceReview: self.smart.capturedTeamID != self.team.voiceContext)
        }
        smart.onSound = { $0.play() }
        smart.onSample = { [weak self] sample in
            if let self, self.voiceOptions.preferences.statistics { self.metrics.add(sample) }
        }
        smart.bindings = voiceOptions.preferences.bindings
        smart.stopObservation = { [weak self] in self?.corrections.stop() }
        smart.onUsage = { [weak self] event in
            guard let self, self.voiceOptions.preferences.statistics else { return }
            self.metrics.record(event)
        }
        smart.onVerified = { [weak self] field,text,id in
            guard let self, self.voiceOptions.preferences.allowsCorrection(in: field.bundle) else { return }
            self.corrections.start(field, text: text, observed: { [weak self] corrected in
                guard let self, self.voiceOptions.preferences.statistics else { return }
                self.metrics.observed(id, corrected: corrected)
            }) { [weak self] in self?.propose($0) }
        }
        smart.onSleep = { [weak self] in
            VoiceTranscriptionService.cancelActive()
            VoiceEngine.cache.clear()
            self?.corrections.stop()
            self?.cancelRemoteInput()
        }
        smart.shortcutAudioOptions = { [weak self] in
            guard let self, !self.diagnosticInputMode, self.voiceOptions.enabled, self.voiceOptions.keyboard,
                  self.configuration.recognitionReady
            else { return nil }
            return self.voiceOptions.preferences
        }
        smart.onIntent = { [weak self] intent in
            guard let self else { return }
            if self.decidingSiri { self.resetVoiceGestures() }
            self.smart.handle(intent, configuration: self.configuration, remote: false)
        }
        smart.resultSaved = { [weak self] id in
            guard let self, !self.voiceHistory.failed else { return false }
            return self.voiceHistory.entries.first?.id == id
        }
        smart.updateDelivery = { [weak self] id, outcome in
            guard let self, self.voiceOptions.saveHistory != false,
                  var entry = self.voiceHistory.entries.first(where: { $0.id == id }) else { return }
            entry.delivery = outcome
            self.voiceHistory.replace(entry)
            if self.voiceHistory.failed { self.recordDiagnostic("Voice historyWriteFailed") }
        }
        smart.onResult = { [weak self] entry in
            guard let self, self.voiceOptions.saveHistory != false else { return }
            var result = entry
            if !self.voiceOptions.preferences.audio { result.audio = nil }
            if !self.voiceOptions.preferences.original { result.raw = nil }
            if result.audio != nil { self.preferencesStore.set(true,forKey:"voice.audio.retained") }
            self.voiceHistory.add(result)
            if self.voiceHistory.failed { self.recordDiagnostic("Voice historyWriteFailed") }
            if result.audio != nil && self.voiceHistory.entries.first?.audio == nil { self.recordDiagnostic("Voice audioNotRetained") }
        }
        smart.log = { [weak self] in self?.recordDiagnostic($0) }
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
        resetVoiceGestures()
        capturedButtons.removeAll()
        if smart.fromRemote { smart.endSession() }
        cancelLearning()
        executor.stopVolumeAdjustment()
        executor.cancelApplicationSwitcher()
        nativeMediaEventSuppressor.reset()
    }

    var showsInDock: Bool { configuration.showsInDock ?? true }
    var languagePreference: AppLanguage { configuration.interfaceLanguage ?? .system }
    var language: AppLanguage { languagePreference.resolved() }
    private var localeObserver: AnyCancellable?
    var appearance: AppAppearance { configuration.appearance ?? .system }
    var speechRecognitionLanguage: SpeechRecognitionLanguage { configuration.speechRecognitionLanguage ?? .automatic }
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
        team.chinese = language == .chinese
        team.start()
        retentionTask?.cancel()
        retentionTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(3600)) } catch { return }
                guard let self else { return }
                self.pruneCandidates()
                if self.voiceOptions.preferences.days > 0 || self.voiceHistory.audioBytes > 0 { self.voiceHistory.trim() }
            }
        }
        localeObserver = NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.languagePreference == .system else { return }
                self.statusRevision += 1
            }
        refreshPermissions(request: true)
        refreshMicrophonePermission()
        prepareVoiceEngine()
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
        LanguageRuntime.shared.unload()
        preparation?.cancel()
        Task { await RuntimeManager.shared.unload() }
        team.stop()
        retentionTask?.cancel()
        VoiceTranscriptionService.cancelActive()
        RecordingPlayback.shared.shutdown()
        corrections.stop()
        smart.stop()
        VoiceEngine.cache.clear()
        holdTimer?.invalidate()
        cancelRemoteInput()
        monitor.stop()
        nativeMediaEventSuppressor.stop()
        touchpadEventDiagnostics.stop()
        executor.cancelApplicationSwitcher()
        executor.stopVolumeAdjustment()
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }

    func refreshPermissions(request: Bool = false) {
        inputMonitoringGranted = PermissionManager.inputMonitoring(request: request)
        accessibilityGranted = PermissionManager.accessibility(request: request)
        refreshShortcuts()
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

    func refreshMicrophonePermission() {
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        statusRevision += 1
    }

    func requestMicrophonePermission() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refreshMicrophonePermission()
            prepareVoiceEngine()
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

    func setSidebarCollapsed(_ collapsed: Bool?) {
        guard configuration.sidebarCollapsed != collapsed else { return }
        configuration.sidebarCollapsed = collapsed
        persist()
    }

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

    func setWaveform(_ preset: CapsuleWaveform?, for profile: AppProfile) {
        configuration.setWaveform(preset, for: profile)
        persist()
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

    func setSpeechRecognitionLanguage(_ language: SpeechRecognitionLanguage) {
        configuration.speechRecognitionLanguage = language
        prepareVoiceEngine()
        persist()
    }

    func setCloudTranscriptionProvider(_ provider: CloudProvider) {
        guard provider.supportsTranscription, provider != cloudTranscriptionProvider else { return }
        configuration.cloudTranscriptionProvider = provider
        configuration.cloudTranscriptionModel = nil
        prepareVoiceEngine()
        persist()
    }

    func setCloudTranscriptionModel(_ name: String?) {
        configuration.cloudTranscriptionModel = name
        prepareVoiceEngine()
        persist()
    }

    func cloudConfiguration(for provider: CloudProvider) -> CloudProviderConfiguration {
        configuration.cloudProviders?[provider] ?? CloudProviderConfiguration()
    }

    @Published private(set) var refreshingOpenAIModels = false

    func refreshOpenAIModels(
        fetch: (CloudProviderConfiguration) async throws -> OpenAIModelCatalog = {
            try await CloudModelGateway().openAIModels(configuration: $0)
        }
    ) async throws {
        guard !refreshingOpenAIModels else { throw CancellationError() }
        let original = cloudConfiguration(for: .openAI)
        refreshingOpenAIModels = true
        defer { refreshingOpenAIModels = false }
        let catalog = try await fetch(original)
        try Task.checkCancellation()
        let current = cloudConfiguration(for: .openAI)
        // The user may have changed providers, credentials or models during the request.
        guard current.isEnabled, current.encryptedAPIKey == original.encryptedAPIKey
        else { throw CancellationError() }
        configuration.cloudProviders?[.openAI]?.openAIModels = catalog
        persist()
    }

    func saveCloudConfiguration(_ value: CloudProviderConfiguration, provider: CloudProvider, plainAPIKey: String?) throws {
        var copy = value
        if let plainAPIKey, !plainAPIKey.isEmpty {
            copy.encryptedAPIKey = try credentialStore.encrypt(plainAPIKey)
        }
        copy.textModel = copy.textModel.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.transcriptionModel = copy.transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var providers = configuration.cloudProviders ?? [:]
        if provider == .openAI {
            let saved = providers[provider]
            copy.openAIModels = copy.encryptedAPIKey != nil && copy.encryptedAPIKey == saved?.encryptedAPIKey
                ? saved?.openAIModels : nil
        }
        let wasReady = configuration.speechCloudConfiguration.isReadyForTranscription
        providers[provider] = copy
        configuration.cloudProviders = providers
        if wasReady != configuration.speechCloudConfiguration.isReadyForTranscription {
            prepareVoiceEngine()
        }
        persist()
    }

    var profiles: [AppProfile] { configuration.profiles }

    func profileName(_ profile: AppProfile) -> String {
        if let custom = configuration.customProfiles?.first(where: { $0.id == profile }) { return custom.name }
        switch profile {
        case .default: return L10n.text("default", language)
        case .terminal: return "Terminal"
        case .ghostty: return "Ghostty"
        case .otty: return "Otty"
        case .rex: return "Rex"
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
        statusRevision += 1
    }

    var voiceOptions: VoiceConfiguration {
        get { configuration.smartVoice ?? VoiceConfiguration() }
        set {
            let old = voiceOptions
            if old.words != newValue.words {
                guard migrated else { dictionaryError = true; return }
                do { try vault.write(newValue.words); dictionaryError = false }
                catch { dictionaryError = true; return }
            }
            voiceHistory.preferences = newValue.preferences
            if old.preferences.days != newValue.preferences.days || old.preferences.limit != newValue.preferences.limit {
                voiceHistory.trim()
            }
            if old.dictionary != newValue.dictionary || old.words != newValue.words {
                resetVoiceGestures()
                smart.endSession()
            }
            if old.remote != newValue.remote { resetVoiceGestures() }
            if (smart.fromRemote && !newValue.remote) || (!smart.fromRemote && !newValue.keyboard) {
                smart.endSession()
            }
            if smart.session?.mode == .edit,
                old.assistantSource != newValue.assistantSource || old.localAssistantModel != newValue.localAssistantModel ||
                old.resolvedAssistantProvider != newValue.resolvedAssistantProvider || old.assistantCloudModel != newValue.assistantCloudModel ||
                old.preferences.search != newValue.preferences.search || old.preferences.assistant != newValue.preferences.assistant {
                smart.endSession()
            }
            if old.enabled != newValue.enabled {
                resetVoiceGestures()
                smart.endSession()
            }
            if old.preferences != newValue.preferences || !newValue.enabled {
                corrections.stop()
                if old.preferences.original != newValue.preferences.original || old.preferences.audio != newValue.preferences.audio {
                    resetVoiceGestures(); smart.endSession()
                }
            }
            smart.bindings = newValue.preferences.bindings
            configuration.smartVoice = newValue
            if old.usesLocalPolish != newValue.usesLocalPolish || old.localPolishingModel != newValue.localPolishingModel ||
                old.languageModelLoadPolicy != newValue.languageModelLoadPolicy || old.languageModelMetal != newValue.languageModelMetal {
                LanguageRuntime.shared.configure(newValue)
            }
            if old.keyboard != newValue.keyboard || old.enabled != newValue.enabled { refreshShortcuts() }
            if old.enabled != newValue.enabled || old.preferences.microphone != newValue.preferences.microphone ||
               old.preferences.usesLocalVoiceProcessing != newValue.preferences.usesLocalVoiceProcessing ||
               old.preferences.duck != newValue.preferences.duck {
                prepareVoiceEngine()
            }
            persist()
        }
    }

    private var preparation: Task<Void, Never>?
    @Published private(set) var localDevice: String?

    func setRecognition(_ settings: RecognitionSettings) {
        configuration.recognitionSettings = settings
        prepareVoiceEngine()
        persist()
    }

    func prepareVoiceEngine() {
        LanguageRuntime.shared.configure(voiceOptions)
        let ready = voiceOptions.enabled && configuration.recognitionReady
        let settings = configuration.recognition
        let lang = configuration.speechRecognitionLanguage?.languageCode
        preparation?.cancel()
        localDevice = nil
        preparation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            if ready && settings.local && settings.preload {
                do {
                    let state = try await RuntimeManager.shared.run(settings, language: lang)
                    if !Task.isCancelled { self?.localDevice = state.device }
                } catch {
                    if !Task.isCancelled { self?.localDevice = error.localizedDescription }
                }
            } else {
                await RuntimeManager.shared.unload(resetGPU: true)
            }
        }
        VoiceEngine.cache.clear()
    }

    func refreshShortcuts() {
        shortcutReady = smart.listen(!diagnosticInputMode && voiceOptions.enabled && voiceOptions.keyboard)
    }

    private func resetVoiceGestures() {
        voiceGestures.cancelAll()
        if decidingSiri { smart.clearIndicator() }
        decidingSiri = false
    }

    var siriMappingConflict: Bool {
        let id = RemoteAdapterRegistry.appleID
        let profile = currentProfile
        return configuration.resolvedAction(for: .siri, gesture: .tap, profile: profile, modelID: id) != .toggleVoiceTranscription
            || [.doubleTap, .hold].contains { configuration.resolvedAction(for: .siri, gesture: $0, profile: profile, modelID: id) != .none }
    }

    private func voiceOutput(_ outputs: [GestureOutput]) {
        guard decidingSiri, case .perform(_, let gesture)? = outputs.first else { return }
        decidingSiri = false
        voiceGestures.cancelAll()
        let mode: VoiceMode = gesture == .tap ? .dictate : gesture == .hold ? .translate : .edit
        smart.handle(.start(mode), configuration: configuration, remote: true)
    }

    private func handleVoiceButton(_ button: RemoteButton, pressed: Bool) -> Bool {
        if !pressed, capturedButtons.remove(button) != nil {
            if button == .siri && decidingSiri { voiceOutput(voiceGestures.release(.siri, at: Date())) }
            return true
        }
        guard pressed, !diagnosticInputMode, !isMIRC, voiceOptions.enabled,
              voiceOptions.remote else { return false }
        if capturedButtons.contains(button) { return true }
        if smart.active || decidingSiri {
            let intent: VoiceIntent?
            switch button {
            case .back: intent = .cancel
            case .siri where smart.active: intent = smart.hasResult ? .confirm : .finish
            case .left, .up: intent = smart.translating ? .previousLanguage : nil
            case .right where smart.hasAssistantAnswer: intent = .start(.edit)
            case .right, .down: intent = smart.translating ? .nextLanguage : nil
            case .center: intent = smart.preview ? .confirm : nil
            default: intent = nil
            }
            if let intent {
                capturedButtons.insert(button)
                resetVoiceGestures()
                smart.handle(intent, configuration: configuration, remote: true)
                return true
            }
        }
        guard button == .siri, !smart.active else { return false }
        if !decidingSiri {
            updateProfile()
            guard voiceOptions.overrideSiri || !siriMappingConflict else { return false }
            decidingSiri = true
            voiceGestures = ButtonGestureEngine(holdThresholdMilliseconds: configuration.holdThresholdMilliseconds,
                                                 doubleTapIntervalMilliseconds: configuration.doubleTapIntervalMilliseconds ?? 200)
            smart.primeRemote(configuration)
        }
        capturedButtons.insert(button)
        voiceGestures.press(button, at: Date())
        return true
    }

    private func handle(_ button: RemoteButton, isPressed: Bool) {
        guard learningButton == nil else { return }
        if handleVoiceButton(button, pressed: isPressed) { return }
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

    private func flushHolds() {
        if decidingSiri { voiceOutput(voiceGestures.advance(to: Date())) }
        perform(gestureEngine.advance(to: Date()))
    }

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
                guard voiceOptions.enabled, isMIRC || voiceOptions.remote else {
                    lastMessage = language == .chinese ? "请先在语音输入中启用听写" : "Enable dictation in Voice first"
                    continue
                }
                smart.handle(smart.active ? .finish : .start(.dictate), configuration: configuration, remote: true)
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

    private func persist() {
        var copy = configuration
        if migrated { copy.smartVoice?.words = [] }
        store.save(copy)
    }
    func pruneCandidates() {
        let remaining = voiceOptions.words.filter { !$0.pending || ($0.updated ?? .distantPast).timeIntervalSinceNow > -2592000 }
        if remaining != voiceOptions.words { voiceOptions.words = remaining }
    }
    func saveWord(_ word: DictionaryEntry) {
        var item = word
        var words = voiceOptions.words
        words.removeAll { $0.id == item.id }
        if let index = words.firstIndex(where: { $0.term == item.term && $0.scope == item.scope && !$0.pending }) {
            let existing = words.remove(at:index)
            item.id = existing.id
            item.aliases = Set(existing.variants + item.variants).sorted().joined(separator:", ")
            item.cloud = existing.cloud
        }
        guard !VoiceLearning.conflict(item,in:words) else { return }
        item.updated = Date()
        item.source = item.pending ? "learned" : item.source ?? "manual"
        voiceOptions.words = [item] + words
        if word.pending && !dictionaryError && voiceOptions.preferences.statistics { metrics.decision(true) }
    }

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
