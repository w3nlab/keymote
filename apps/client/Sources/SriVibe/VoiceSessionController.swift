import KeymoteASR
import AppKit
import AVFoundation
import SriVibeCore

@MainActor
final class VoiceSessionController {
    private let hud: VoiceOverlayController
    var assistantService = WebAssistant()
    var teamEnabled: () -> Bool = { false }
    var teamRoute: (@MainActor (String) async -> String?)?
    var teamContextID: () -> UUID? = { nil }
    private(set) var capturedTeamID: UUID?
    var executeCommand = AssistantActions.run
    var readPage: @MainActor (any VoiceDestination) async -> PageSnapshot? = { destination in
        guard let target = destination as? VoiceTarget else { return nil }
        return await PageReader.read(target)
    }
    private var outputDevice: AudioDeviceID?
    private var page: PageSnapshot?
    var openBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    private var assistantConfig: AppConfiguration?
    private var conversation: AssistantContext?
    // A single VoiceSession spans many turns. Invalidate stale callbacks even within that session.
    private var attempt = UUID()
    private var followingUp = false
    private func nextAttempt() -> UUID {
        attempt = UUID()
        return attempt
    }
    var hasAssistantAnswer: Bool { hud.answer != nil }
    var assistantSources: [AssistantSource] { hud.answer?.sources ?? [] }
    private let keyboard = GlobalVoiceShortcutMonitor()
    private var task: Task<Void, Never>?
    private var expireRecording: Task<Void, Never>?
    private var dismiss: Task<Void, Never>?
    private var recognizer: (any SpeechRecognizer)?
    private var target: (any VoiceDestination)?
    private var processor: (any VoiceTextProcessor)?
    private(set) var session: VoiceSession?
    private let customDestination: ((VoiceConfiguration) -> any VoiceDestination)?
    var shortcutAudioOptions: (() -> AdvancedVoice?)?
    private var keyWarmup: VoiceTranscriptionService.Warmup?
    private var warmupExpiry: Task<Void, Never>?

    private func prepareKeyInput(_ pressed: Bool) {
        warmupExpiry?.cancel()
        keyWarmup = nil
        guard pressed, !active, primed == nil, customRecognizer == nil,
              let options = shortcutAudioOptions?() else { return }
        keyWarmup = VoiceTranscriptionService.prewarm(options)
        warmupExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.keyWarmup = nil
        }
    }
    private let makeProcessor: (CloudProvider, CloudProviderConfiguration) -> any VoiceTextProcessor
    private let customRecognizer: ((AppConfiguration) -> any SpeechRecognizer)?
    private func makeRecognizer(_ config: AppConfiguration, warmup: VoiceTranscriptionService.Warmup? = nil) -> any SpeechRecognizer {
        customRecognizer?(config) ?? VoiceTranscriptionService(config, warmup: warmup)
    }
    private var pendingStart: Task<Void, Error>?
    private var sleepObserver: NSObjectProtocol?
    private var primed: (audio: any SpeechRecognizer, task: Task<Void, Error>, input: any VoiceDestination, configuration: AppConfiguration)?
    private var finishPending = false
    private var reviewPending = false
    private var savedPendingID: UUID?
    var returnTimeout: Duration = .seconds(120)
    private var began = Date()
    private var captureRequested: ContinuousClock.Instant?
    private var started = Date()
    private var processingStart = Date()
    private var sample = VoiceSample()
    var onSample: ((VoiceSample) -> Void)?
    var onUsage: ((UsageEvent) -> Void)?
    private var retried = false
    private var polishChanged: Bool?
    private var dictionaryChanged = false
    private var usageModel = ""
    var onVerified: ((VoiceTarget,String,UUID) -> Void)?
    var stopObservation: (() -> Void)?
    var bindings: [String:VoiceMode] {
        get { keyboard.bindings }
        set { keyboard.bindings = newValue }
    }
    private var original: String?
    private var audioData: Data?
    private var models = ""
    private var enhancedProcessor: (any VoiceTextProcessor)?
    private var enhancedModels = ""
    private var textModel = ""
    private var route = ""
    private func trace(_ code: String) { log?("Voice \(route) \(code)") }
    private func report(_ outcome: String, failed: Bool = false) {
        trace(outcome)
        sample.failed = failed
        sample.total = max(0, Int(Date().timeIntervalSince(processingStart)*1000))
        trace("total \(sample.total) ms")
        if session?.settings.preferences.statistics == true { onSample?(sample) }
    }
    private func scoped(_ config: AppConfiguration, _ target: any VoiceDestination) -> AppConfiguration {
        var copy = config
        copy.smartVoice = config.smartVoice?.snapshot((target as? VoiceTarget)?.bundle ?? "")
        return copy
    }
    private(set) var fromRemote = false
    var active: Bool { session != nil }
    var translating: Bool { keyboard.translating }
    var preview: Bool { keyboard.preview }
    var hasResult: Bool { session?.state == .preview && !hud.result.isEmpty }
    var onResult: ((VoiceHistory.Entry) -> Void)?
    var resultSaved: ((UUID) -> Bool)?
    var updateDelivery: ((UUID, String) -> Void)?
    var copyResult: @MainActor (String) -> Bool = VoiceHistory.copy
    private var startedInField = false
    var onSleep: (() -> Void)?
    var onSound: ((VoiceSound) -> Void)?

    private func cue(_ sound: VoiceSound) {
        guard session?.settings.preferences.sound == true else { return }
        onSound?(sound)
    }

    var onIntent: ((VoiceIntent) -> Void)?
    var log: ((String) -> Void)?

    init(hud: VoiceOverlayController = VoiceOverlayController(),
         makeRecognizer: ((AppConfiguration) -> any SpeechRecognizer)? = nil,
         destination: ((VoiceConfiguration) -> any VoiceDestination)? = nil,
         processor: @escaping (CloudProvider, CloudProviderConfiguration) -> any VoiceTextProcessor = {
             CloudTextProcessor(provider: $0, configuration: $1)
         }) {
        self.hud = hud
        self.customDestination = destination
        self.makeProcessor = processor
        self.customRecognizer = makeRecognizer
        keyboard.prepareInput = { [weak self] pressed in
            Task { @MainActor in self?.prepareKeyInput(pressed) }
        }
        keyboard.send = { [weak self] intent in
            Task { @MainActor in self?.onIntent?(intent) }
        }
        hud.copyFromToolbar = { [weak self] in self?.copyPreview(feedback: true) }
        hud.followUp = { [weak self] in self?.followUp() }
        hud.send = { [weak self] intent in self?.onIntent?(intent) }
        hud.selectLanguage = { [weak self] index in
            guard let self, let current = self.session, current.mode == .translate,
                  current.state == .recording, current.settings.languages.indices.contains(index) else { return }
            self.session?.move(index - current.index)
            self.recording()
        }
        hud.volume = { [weak self] in self?.recognizer?.level ?? 0 }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.onSleep?(); self?.clearIndicator(); self?.endSession() } }
    }

    func listen(_ enabled: Bool) -> Bool {
        if enabled { return keyboard.start() }
        keyboard.stop()
        return false
    }

    func stop() {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        keyboard.stop(); clearIndicator(); endSession(); dismiss?.cancel(); hud.hide()
    }

    private func message(_ zh: String, _ en: String) -> String { hud.chinese ? zh : en }
    private func update(_ state: VoiceSessionState, _ title: String, text: String = "", searching: Bool = false, failureDetail: String? = nil) {
        session?.state = state
        keyboard.preview = state == .preview || state == .failed
        keyboard.canFollowUp = state == .preview && hud.answer != nil
        keyboard.translating = state == .recording && session?.mode == .translate
        hud.show(state, title, text: text, searching: searching, failureDetail: failureDetail)
    }

    private func prepareIndicator(_ configuration: AppConfiguration) {
        guard !active else { return }
        dismiss?.cancel()
        hud.settings = configuration.smartVoice ?? VoiceConfiguration()
        hud.settings.words = []
        hud.asking = false
        hud.chinese = (configuration.interfaceLanguage ?? .system).resolved() == .chinese
        hud.mode = .dictate
        hud.pin(nil)
        hud.show(.preparing, message("准备中…","Preparing…"))
    }
    // Capture the initial syllable while the HID engine distinguishes single, double and hold.
    // Never request permissions speculatively or send data before the mode is resolved.
    func primeRemote(_ configuration: AppConfiguration) {
        stopObservation?()
        prepareIndicator(configuration)
        guard let settings = configuration.smartVoice,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              configuration.recognitionReady else { return }
        let input = customDestination?(settings) ?? VoiceTarget(settings: settings)
        guard !input.secure else { return }
        hud.pin(input.screen)
        let audio = makeRecognizer(scoped(configuration,input))
        primed = (audio, Task { try await audio.start() }, input, configuration)
    }

    func clearIndicator() {
        prepareKeyInput(false)
        primed?.task.cancel()
        primed?.audio.cancel()
        primed = nil
        if !active { hud.hide() }
    }

    func handle(_ intent: VoiceIntent, configuration: AppConfiguration, remote: Bool) {
        switch intent {
        case .start(let mode):
            if mode == .edit && keyboard.canFollowUp { followUp(); return }
            guard !active, let settings = configuration.smartVoice, settings.enabled else { return }
            if let primed, primed.configuration != configuration { clearIndicator() }
            let requestTime = ContinuousClock.now
            captureRequested = remote ? nil : requestTime
            let warmup: VoiceTranscriptionService.Warmup?
            if customRecognizer == nil && primed == nil && !remote {
                warmup = keyWarmup?.options == settings.preferences
                    ? keyWarmup : VoiceTranscriptionService.prewarm(settings.preferences)
            } else { warmup = nil }
            prepareKeyInput(false)
            if primed == nil { prepareIndicator(configuration) }
            stopObservation?()
            let provider = configuration.cloudTranscriptionProvider ?? .openAI
            let asrReady = configuration.recognitionReady
            let canAct = mode == .edit && settings.preferences.assistant
            let configuredText = mode == .dictate ? configuration.polishingCloudConfiguration
                : configuration.cloudProviders?[settings.textProvider] ?? .init()
            let textReady = configuredText.isReadyForText
            let localPolish = mode == .dictate && settings.usesLocalPolish
            let rawLocal = !localPolish && configuration.recognition.local && !textReady && mode == .dictate
            let needsText = !localPolish && !rawLocal && ((settings.ai && settings.preferences.quality != "quick") || mode != .dictate) && (textReady || !canAct)
            let input = primed?.input ?? customDestination?(settings) ?? VoiceTarget(settings: settings) {
                // Start before site, selection and surrounding text lookups. Edits
                // still wait for selection validation when assistant mode is off.
                guard asrReady, !needsText || textReady,
                      mode != .translate || settings.languages.first?.isEmpty == false,
                      mode != .edit || settings.preferences.assistant else { return }
                warmup?.beginCapture()
            }
            var config = scoped(configuration,input)
            if rawLocal { config.smartVoice?.ai = false }
            if mode == .edit && settings.preferences.assistant {
                outputDevice = AssistantActions.output
                assistantConfig = config
                assistantConfig?.smartVoice?.words = []
            }
            let current = VoiceSession(mode: mode, settings: config.smartVoice ?? settings)
            started = Date(); processingStart = started; sample = VoiceSample()
            retried = false; polishChanged = nil; dictionaryChanged = false
            original = nil; audioData = nil; enhancedProcessor = nil; models = ""
            let bundle = (input as? VoiceTarget)?.bundle.lowercased()
            sample.category = bundle == "com.superlogical.rex" ? "rex" : bundle == "io.appmakes.otty" ? "otty" : "field"
            route = String(current.id.uuidString.prefix(8)) + " " + mode.rawValue + " " + sample.category
            trace("focus \(Int((ContinuousClock.now - requestTime) / .milliseconds(1))) ms")
            session = current
            capturedTeamID = teamContextID()
            keyboard.active = true
            keyboard.translating = mode == .translate
            let profile = configuration.profile(forBundleIdentifier: (input as? VoiceTarget)?.bundle)
            hud.waveform = configuration.waveform(for: profile)
            hud.mode = mode
            fromRemote = remote
            finishPending = false
            target = input
            hud.pin(input.screen)
            guard !input.secure else { trace("secure"); fail(message("无法在密码框输入","Secure field")); return }
            startedInField = input.editable || input.terminalPaste
            hud.asking = mode == .edit && settings.preferences.assistant && (!input.editable || input.selected.isEmpty)
            if mode == .edit && !settings.preferences.assistant && (!input.editable || input.selected.isEmpty) {
                trace("missingSelection"); fail(message("请先选中可编辑的文字","Select editable text first")); return
            }
            if mode == .translate && current.language.isEmpty {
                fail(message("请添加翻译语言","Add a language first")); return
            }
            guard asrReady else {
                fail(configuration.recognition.local
                    ? message("请检查本地模型和推理引擎","Check the local model and engine")
                    : message("请在云端模型供应商中配置识别服务","Configure transcription in Cloud providers")); return
            }
            let asr = configuration.speechCloudConfiguration.transcriptionModel
            if configuration.recognition.local {
                models = "Local/" + configuration.recognition.model.title
                trace("ASR " + models)
            } else {
                models = provider.rawValue + "/" + asr
                trace("ASR " + VoicePolicy.safeModel(asr,provider:provider,kind:.transcription))
            }
            usageModel = configuration.recognition.local ? models :
                provider.rawValue + "/" + VoicePolicy.safeModel(asr, provider: provider, kind: .transcription)
            if localPolish {
                textModel = settings.localPolishingModel?.rawValue ?? "—"
                models += " · Local/" + textModel
                processor = LocalTextProcessor(settings: current.settings)
                LanguageRuntime.shared.warm(current.settings)
            } else if needsText && !(canAct && input.selected.isEmpty) {
                guard textReady else {
                    fail(message("请在云端模型供应商中配置文本服务","Configure a text model in Cloud providers")); return
                }
                let cloud = configuredText
                let prefix = models + " · " + settings.textProvider.rawValue + "/"
                textModel = cloud.textModel
                models = prefix + textModel
                processor = makeProcessor(settings.textProvider, cloud)
                if let name = settings.preferences.enhanced[settings.textProvider], !name.isEmpty {
                    var other = cloud; other.textModel = name
                    enhancedProcessor = makeProcessor(settings.textProvider,other)
                    enhancedModels = prefix + name
                }
            }
            if input.terminalPaste { input.beginTerminalCheck() }
            let pending = primed
            primed = nil
            pendingStart = pending?.task
            let audio = pending?.audio ?? makeRecognizer(config, warmup: warmup)
            recognizer = audio
            let capture = nextAttempt()
            (audio as? VoiceTranscriptionService)?.onInterruption = { [weak self] in
                guard let self, self.session?.id == current.id, self.attempt == capture else { return }
                self.attempt = UUID()
                self.trace("deviceChanged")
                self.fail(self.explain(VoiceTranscriptionError.noInput))
            }
            task = Task {
                do {
                    if let pending { try await pending.task.value }
                    else { try await audio.start() }
                    guard session?.id == current.id, attempt == capture else { return }
                    if let timing = (audio as? VoiceTranscriptionService)?.startupTiming { trace(timing) }
                    trace("captureReady \(Int((ContinuousClock.now - requestTime) / .milliseconds(1))) ms")
                    recording()
                    if finishPending { finish() }
                } catch {
                    guard session?.id == current.id, attempt == capture else { return }
                    audio.cancel(); fail(explain(error))
                }
            }
        case .finish:
            if session?.state == .waitingForApp { reviewPending = true; return }
            if session?.state == .preparing { finishPending = true }
            else if session?.state == .recording { finish() }
        case .previousLanguage, .nextLanguage:
            guard session?.mode == .translate, session?.state == .recording || session?.state == .preparing else { return }
            session?.move(intent == .previousLanguage ? -1 : 1)
            if session?.state == .recording { recording() }
        case .cancel: cancel()
        case .confirm:
            guard preview else { return }
            if hud.result.isEmpty {
                if hud.retry != nil { retry() } else { cancel() }
                return
            }
            copyPreview(feedback: false)
        }
    }

    private func copyPreview(feedback: Bool) {
        guard preview, let id = session?.id, !hud.result.isEmpty, !hud.copied else { return }
        guard copyResult(hud.result) else {
            hud.title = message("复制失败，请重试", "Copy failed. Try again.")
            return
        }
        if hud.answer != nil {
            hud.copied = true
            dismiss?.cancel()
            let token = attempt
            dismiss = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                guard let self, session?.id == id, attempt == token else { return }
                hud.copied = false
            }
            return
        }
        guard feedback else { done(message("已复制","Copied")); return }
        hud.copied = true
        dismiss?.cancel()
        dismiss = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard let self, session?.id == id, preview, hud.copied else { return }
            done(message("已复制","Copied"))
            hud.hide()
        }
    }

    private func recording() {
        let title = session?.mode == .translate ? session?.language ?? "" : message("正在听","Listening")
        if let audio = recognizer as? VoiceTranscriptionService {
            trace(audio.processingActive ? "audio voiceProcessing" : "audio standard")
        }
        let starting = session?.state != .recording
        update(.recording, title)
        guard starting, !finishPending else { return }
        let token = attempt
        recognizer?.startPreview { [weak self] text in
            guard let self, self.attempt == token, self.session?.state == .recording else { return }
            self.hud.showLivePreview(text)
        }
    }
    private func finish() {
        guard let recognizer, let id = session?.id else { return }
        expireRecording?.cancel()
        if let requested = captureRequested, let first = (recognizer as? VoiceTranscriptionService)?.firstBufferTime {
            trace("firstBuffer \(Int((first - requested) / .milliseconds(1))) ms")
        }
        captureRequested = nil
        hud.retry = nil; hud.insertRaw = nil
        if sample.recording == 0 { sample.recording = Int(Date().timeIntervalSince(started)*1000) }
        began = Date(); processingStart = began
        update(.recognizing, message("正在识别…","Transcribing…"))
        let token = nextAttempt()
        task = Task {
            do {
                let transcript = try await recognizer.finish()
                guard session?.id == id, attempt == token else { return }
                guard !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw VoiceTranscriptionError.emptyRecording
                }
                self.recognizer = nil
                elapsed("ASR")
                if let runtime = transcript.runtime {
                    models += " · " + runtime
                    if enhancedProcessor != nil { enhancedModels += " · " + runtime }
                }
                original = transcript.text; audioData = transcript.audio
                process(transcript.text)
            } catch VoiceTranscriptionError.emptyRecording {
                guard session?.id == id, attempt == token else { return }
                recognizer.cancel()
                elapsed("ASR")
                trace("noSpeech")
                cue(.noSpeech)
                let title = message("未识别到内容", "No speech detected")
                if followingUp {
                    self.recognizer = nil
                    update(.noSpeech, title)
                    dismiss = Task {
                        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                        guard attempt == token else { return }
                        restoreAnswer()
                    }
                } else { done(title, phase: .noSpeech) }
            } catch {
                guard session?.id == id, attempt == token else { return }
                // Device loss already played its own cue while detaching the input.
                if (error as? VoiceTranscriptionError) != .deviceChanged { cue(.recognitionFailed) }
                var reason = failure(error, stage: "ASR")
                if recognizer.canRetry {
                    offerRecognitionRetry()
                    reason += message("，两分钟内可重试", " · Retry within two minutes")
                }
                clearIndicator()
                update(.failed, message("转录失败", "Transcription failed"), failureDetail: reason)
            }
        }
    }
    private func offerRecognitionRetry() {
        let token = attempt
        hud.retry = { [weak self] in
            guard let self, attempt == token, session?.state == .failed else { return }
            retried = true
            finish()
        }
        expireRecording = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            guard self?.attempt == token else { return }
            self?.cancel()
        }
    }
    func retry() {
        guard preview else { return }
        hud.retry?()
    }
    private func elapsed(_ phase: String) {
        let ms = Int(Date().timeIntervalSince(began)*1000)
        if phase == "ASR" { sample.asr = ms } else if phase == "AI" { sample.ai = ms } else { sample.write = ms }
        trace("\(phase) \(ms) ms")
        began = Date()
    }
    private func runCommand(_ command: AssistantCommand, text: String, current: VoiceSession, target: any VoiceDestination) {
        hud.asking = true
        let token = nextAttempt()
        let reading = command == .summarizePage
        update(.processing, reading ? message("正在读取网页…","Reading page…") : message("正在执行…","Working…"))
        task = Task { [self] in
            guard !Task.isCancelled, attempt == token else { return }
            if reading {
                guard current.settings.usesLocalAssistant || assistantConfig?.assistantCloudConfiguration.isReadyForText == true
                else { fail(message("请配置助手模型","Configure an assistant model")); return }
                guard conversation == nil else {
                    fail(message("请先关闭助手，再对新页面提问","Close the assistant before reading a new page"))
                    return
                }
                let snapshot = await readPage(target)
                guard !Task.isCancelled, attempt == token, session?.id == current.id else { return }
                guard let snapshot, target.isForeground else {
                    fail(message("无法读取原网页，请回到网页或选中正文后说“总结选文”",
                                 "Page unavailable. Return to it or select text and ask for a summary."))
                    return
                }
                page = snapshot
                process(text, choice: true)
                return
            }
            let feedback = await executeCommand(command, target as? VoiceTarget, outputDevice, hud.chinese)
            guard !Task.isCancelled, attempt == token, session?.id == current.id else { return }
            guard feedback.succeeded else {
                if let name = feedback.suggestion {
                    hud.suggestedApp = (name, { [weak self] in
                        guard let self, self.attempt == token, self.session?.state == .failed else { return }
                        self.hud.suggestedApp = nil
                        self.runCommand(.application(name), text: text, current: current, target: target)
                    })
                }
                fail(feedback.text)
                return
            }
            report("localAction")
            if followingUp {
                update(.completed, feedback.text)
                dismiss = Task {
                    do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                    guard attempt == token else { return }
                    restoreAnswer()
                }
            } else {
                done(feedback.text, duration: 1100)
            }
        }
    }

    private func process(_ text: String, choice:Bool? = nil) {
        guard let current = session, let target else { return }
        hud.retry = nil; hud.insertRaw = nil
        let prefs = current.settings.preferences
        if let enhancedProcessor, prefs.quality == "enhanced" || (prefs.quality == "auto" && (current.mode != .dictate || text.count >= 120)) {
            self.processor = enhancedProcessor; models = enhancedModels
            textModel = prefs.enhanced[current.settings.textProvider] ?? textModel
        }
        if self.processor == nil && current.mode == .dictate { insert(text); return }
        // Only ordinary cursor dictation can receive bounded, revalidated context.
        let replacing = startedInField && !target.selected.isEmpty
        let canAsk = current.mode == .edit && prefs.assistant
        let engine = prefs.browserEngine ?? "google"
        let parsed = canAsk ? AssistantIntent.parse(text,engine:engine) : .answer
        let command = canAsk && choice != false ? parsed.localCommand(text) : nil
        let pageRequest = page != nil && conversation == nil
        if let command, !pageRequest {
            if replacing && conversation == nil && choice == nil {
                hud.commandChoice = true
                hud.chooseAction = { [weak self] execute in
                    guard let self, self.hud.commandChoice, self.session?.id == current.id else { return }
                    self.hud.chooseAction = nil
                    self.hud.commandChoice = false
                    self.process(text, choice: execute)
                }
                update(.preview, message("执行指令或修改选区？","Run command or edit selection?"),text:text)
            } else {
                runCommand(command, text:text, current:current, target:target)
            }
            return
        }
        if canAsk, !current.settings.usesLocalAssistant, teamEnabled(), !pageRequest, !replacing, target.selected.isEmpty, !target.secure,
           conversation == nil, TeamIntent.parse(text) != nil, let teamRoute, choice == nil {
            let token = nextAttempt()
            update(.processing, message("正在处理团队任务…", "Checking team task…"))
            task = Task {
                let feedback = await teamRoute(text)
                guard !Task.isCancelled, session?.id == current.id, attempt == token else { return }
                if let feedback {
                    report("teamTask")
                    done(feedback, duration: 1800)
                } else {
                    process(text, choice: true)
                }
            }
            return
        }
        let includeSelection = current.mode == .edit || (current.mode == .code && target.editable && replacing)
        let selected = pageRequest ? page?.text : (includeSelection && conversation == nil && !target.terminalPaste ? target.selected : nil)
        let explicitEdit = replacing && conversation == nil && (VoicePolicy.explicitEdit(text)
            || ["今天","明天","现在","最近","今天下午","明天上午","今日","目前"].contains(
                text.trimmingCharacters(in:CharacterSet(charactersIn:" 。."))))
        if canAsk && replacing && choice == nil && conversation == nil && VoicePolicy.ambiguous(text) {
            hud.chooseAction = { [weak self] answer in
                self?.hud.chooseAction = nil
                self?.process(text,choice:answer)
            }
            update(.preview,message("请选择操作","Choose an action"),text:text)
            return
        }
        let asking = canAsk && (choice ?? (conversation != nil || (!explicitEdit &&
            (parsed != .answer || VoicePolicy.assistant(text,editableSelection:replacing)))))
        hud.asking = asking
        let plan = asking ? AssistantTurnPlan(text, prior: conversation, material: selected, parsed: parsed, pageSession: page != nil) : nil
        let intent = plan?.intent ?? parsed
        if asking, case .browse(let url) = intent {
            guard !current.settings.usesLocalAssistant, prefs.search else { fail(explain(AssistantProblem.disabled)); return }
            guard !Task.isCancelled, openBrowser(url) else { fail(explain(AssistantProblem.openFailed)); return }
            report("browserOpened")
            if followingUp { restoreAnswer() }
            else { done(message("已打开浏览器","Browser opened")) }
            return
        }
        var request = TextProcessingRequest(mode: current.mode, transcript: text,
            targetLanguage: current.mode == .translate ? current.language : nil,
            selectedText: selected,
            style: target.scene, subject: target.subject,
            dictionary: asking ? [] : current.settings.terms, tone: target.tone, replacingSelection: replacing,
            formatting: current.settings.formatting ?? .automatic)
        request.assistant = asking
        if current.mode == .dictate && !replacing {
            if prefs.suggest, let field = target as? VoiceTarget {
                request.preference = prefs.preferences[field.bundle]?.pinned
            }
            if target.editable && !target.terminalPaste && !target.secure {
                request.context = target.sharedContext()
                if let before = request.context?["before"] {
                    request.nextNumber = VoicePolicy.number(before)
                }
            }
        }
        if let plan {
            let provider = current.settings.resolvedAssistantProvider
            if plan.intent.isClockQuery { trace("Assistant clock") }
            else if current.settings.usesLocalAssistant { trace("Assistant local") }
            else { trace("Assistant " + VoicePolicy.safeModel(assistantConfig?.assistantCloudConfiguration.textModel ?? "", provider: provider, kind: .text)) }
        } else if current.mode == .dictate && current.settings.usesLocalPolish { trace("AI local") }
        else { trace("AI " + VoicePolicy.safeModel(textModel,provider:current.settings.textProvider,kind:.text)) }
        let title = switch current.mode {
        case .dictate:
            current.settings.usesLocalPolish && LanguageRuntime.shared.loaded == nil
                ? message("正在加载模型并整理…", "Loading and polishing…") : message("正在整理…","Polishing…")
        case .code: message("正在生成代码…", "Generating code…")
        case .edit: asking ? message("助手处理中…","Thinking…") : message("正在修改…","Editing…")
        case .translate: message("正在翻译…","Translating…")
        }
        let searching = asking && prefs.search && !current.settings.usesLocalAssistant && intent.requiresSearch
        update(.processing, searching ? message("正在联网查询…","Searching…") : title, searching: searching)
        let processor = self.processor
        let token = nextAttempt()
        task = Task {
            do {
                if let plan {
                    let settings = current.settings
                    let provider = settings.resolvedAssistantProvider
                    var cloud = assistantConfig?.cloudProviders?[.openAI]
                    let assistant: (any VoiceTextProcessor)?
                    if settings.usesLocalAssistant {
                        assistant = LocalAssistantProcessor(settings: settings)
                        cloud = nil
                    } else {
                        let selected = assistantConfig?.assistantCloudConfiguration ?? .init()
                        assistant = intent.isClockQuery ? nil : makeProcessor(provider, selected)
                        if provider == .openAI { cloud = selected }
                    }
                    var answer = try await assistantService.respond(request, intent: intent,
                        enabled: prefs.search && !settings.usesLocalAssistant, openAI: cloud, processor: assistant,
                        autoSearch: !settings.usesLocalAssistant && provider == .openAI, engine: engine, plan: plan)
                    try Task.checkCancellation()
                    guard session?.id == current.id, attempt == token else { return }
                    if pageRequest && page?.partial == true {
                        answer = AssistantAnswer(text: message("仅总结已读取的部分正文。","Summary covers only the extracted excerpt.") + "\n\n" + answer.text)
                    }
                    conversation = plan.committing(answer)
                    followingUp = false
                    audioData = nil
                    elapsed("AI")
                    hud.answer = answer
                    if target.editable && !replacing && !target.terminalPaste {
                        offerDraft(answer.text,sessionID:current.id)
                    }
                    update(.preview, "", text: answer.text)
                    report(answer.sources.isEmpty ? "assistantCard" : "webAnswer")
                    return
                }
                guard let processor else { throw CloudModelError.notConfigured(current.settings.textProvider) }
                let generated = try await processor.process(request)
                guard !Task.isCancelled, attempt == token, session?.id == current.id else { return }
                if current.mode == .code {
                    let code = try CodeOutput.insertion(generated)
                    elapsed("AI")
                    insert(code)
                    return
                }
                let changedLanguage = VoiceLanguageGuard.changedLanguage(generated, request: request)
                if changedLanguage { trace("AI languageFallback") }
                var output = VoiceFormattingResult.resolve(changedLanguage ? text : generated, for: request)
                elapsed("AI")
                if current.mode == .dictate {
                    polishChanged = output != text
                    let before = output
                    output = VoiceLearning.apply(output,settings:current.settings)
                    dictionaryChanged = before != output
                }
                let fragment: String?
                if VoicePolicy.echoes(output,transcript:text,context:request.context) {
                    fragment = nil
                } else if replacing {
                    fragment = VoiceInsertion.replacingSelection(output, transcript: text,
                        selected: target.selected, before: target.before, after: target.after)
                } else if startedInField && (current.settings.context || request.context != nil) {
                    fragment = VoiceInsertion.atCursor(output, transcript: text,
                        before: target.before, after: target.after)
                } else {
                    fragment = output
                }
                if let fragment {
                    insert(fragment)
                } else {
                    report("echoBlocked")
                    update(.preview, message("结果可能包含原文，请检查后复制",
                        "Result may include original text. Review before copying."), text: output)
                }
            } catch {
                guard session?.id == current.id, attempt == token else { return }
                if asking {
                    let reason = failure(error, stage: "Assistant")
                    if !(error is AssistantProblem) { setRetry(text,choice:choice) }
                    update(.failed,reason)
                    return
                }
                setRetry(text,choice:choice)
                let label = switch current.mode {
                case .dictate: message("AI 整理", "Polishing")
                case .translate: message("翻译", "Translation")
                case .code: message("代码输入", "Code input")
                case .edit: message("选区修改", "Editing")
                }
                let reason = failure(error, stage: "AI", label: label)
                if current.mode == .dictate && current.settings.usesLocalPolish {
                    offerRaw(text, sessionID: current.id, token: token)
                }
                update(.failed, ((error as? LanguageFailure)?.localizedDescription ?? reason) + message(" · 原始转写", " · Raw transcript"), text: text)
            }
        }
    }

    // Follow-ups reuse the original verified target. They never recapture a later selection.
    func followUp() {
        guard let config = assistantConfig, hud.answer != nil, conversation != nil,
              let current = session, current.state == .preview else { return }
        dismiss?.cancel()
        followingUp = true
        outputDevice = AssistantActions.output
        let capture = nextAttempt()
        hud.answer = nil; hud.insertDraft = nil; hud.asking = true
        captureRequested = .now
        original = nil; audioData = nil; finishPending = false
        sample = VoiceSample(category:sample.category)
        started = Date(); processingStart = started
        let audio = makeRecognizer(config)
        recognizer = audio
        update(.preparing,message("准备追问…","Follow up…"))
        (audio as? VoiceTranscriptionService)?.onInterruption = { [weak self] in
            guard let self, self.session?.id == current.id, self.attempt == capture else { return }
            self.attempt = UUID()
            self.fail(self.explain(VoiceTranscriptionError.noInput))
        }
        task = Task {
            do {
                try await audio.start()
                guard !Task.isCancelled, session?.id == current.id, attempt == capture else { return }
                recording()
                if finishPending { finish() }
            } catch {
                guard session?.id == current.id, attempt == capture else { return }
                audio.cancel(); fail(explain(error))
            }
        }
    }

    private func offerDraft(_ text: String, sessionID: UUID) {
        hud.insertDraft = { [weak self] in
            guard let self, self.session?.id == sessionID, self.session?.state == .preview,
                  self.hud.insertDraft != nil else { return }
            self.hud.insertDraft = nil; self.hud.answer = nil
            self.began = Date()
            self.insert(text)
        }
    }

    private func offerRaw(_ text: String, sessionID: UUID, token: UUID) {
        hud.insertRaw = { [weak self] in
            guard let self, self.session?.id == sessionID, self.attempt == token else { return }
            self.models = String(self.models.components(separatedBy: " · Local/").first ?? self.models)
            self.insert(text)
        }
    }

    private func setRetry(_ text: String,choice:Bool?) {
        hud.retry = { [weak self] in self?.retried = true; self?.began = Date(); self?.process(text,choice:choice) }
    }

    private func remember(_ text: String, for current: VoiceSession, outcome: String) {
        report(outcome,failed:outcome == "attempted" || outcome == "unsafe")
        if current.settings.preferences.statistics {
            let field = target as? VoiceTarget
            let app = current.settings.saveHistory != false && field?.secure == false ? field?.bundle : nil
            onUsage?(UsageEvent(id: current.id, mode: current.mode, characters: text.count,
                outcome: outcome, sample: sample, app: app, model: usageModel, retried: retried,
                polishChanged: polishChanged, dictionaryChanged: dictionaryChanged))
        }
        if savedPendingID == current.id, let updateDelivery {
            updateDelivery(current.id, outcome)
            savedPendingID = nil
        } else {
            saveResult(text, for: current, outcome: outcome)
        }
    }

    private func saveResult(_ text: String, for current: VoiceSession, outcome: String) {
        guard current.settings.saveHistory != false else { return }
        onResult?(.init(id: current.id, date: Date(), mode: current.mode,
                        language: current.mode == .translate ? current.language : nil, text: text,
                        version: 2, raw: current.settings.preferences.original ? original : nil,
                        app: (target as? VoiceTarget)?.bundle, scene: target?.scene, models: models,
                        format: current.settings.formatting ?? .automatic, delivery: outcome,
                        audio: current.settings.preferences.audio ? audioData : nil,
                        recognitionMS: sample.asr, polishingMS: sample.ai))
    }

    private func deliver(_ text: String, to target: any VoiceDestination, session current: VoiceSession) async -> InsertionOutcome {
        if target.isForeground {
            return await target.checkedInsert(text, settings: current.settings)
        }
        hud.pin(NSScreen.main)
        guard let name = target.returnAppName, !target.secure else { return .unsafe }
        if !target.terminalPaste, let outcome = target.insertInBackground(text) {
            trace("background \(outcome)")
            return outcome
        }

        // Keep a recoverable copy while waiting. Final delivery updates the same
        // history ID. Only inspect the original app's liveness until it returns.
        saveResult(text, for: current, outcome: "pending")
        if resultSaved?(current.id) == true { savedPendingID = current.id }
        reviewPending = false
        let hint = current.settings.keyboard ? "Fn" : (current.settings.remote ? "Siri" : "")
        let title = message("等待返回 \(name)", "Return to \(name)")
        update(.waitingForApp, hint.isEmpty ? title : title + message(" · \(hint) 查看", " · \(hint) to review"))
        trace("waitingForApp")
        let deadline = ContinuousClock.now + returnTimeout
        while !Task.isCancelled, session?.id == current.id, !reviewPending,
              ContinuousClock.now < deadline, target.returnAppName != nil {
            if target.isForeground {
                // Activation notifications may precede restoration of the field.
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return .unsafe }
                guard !reviewPending, !Task.isCancelled, session?.id == current.id, target.isForeground,
                      target.returnAppName != nil, ContinuousClock.now < deadline else { return .unsafe }
                hud.pin(target.screen)
                update(.inserting, message("正在输入…", "Inserting…"))
                began = Date()
                return await target.checkedInsert(text, settings: current.settings, returning: true)
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return .unsafe }
        }
        return .unsafe
    }

    private func insert(_ text: String) {
        guard let target, let current = session else { return }
        hud.retry = nil; hud.insertRaw = nil
        guard startedInField else {
            update(.preview, "", text: text)
            remember(text, for: current, outcome:"noField")
            return
        }
        let text = current.mode == .dictate && !target.terminalPaste
            ? VoiceInsertion.inlineDictation(text, before: target.before, after: target.after)
            : text
        update(.inserting, message("正在输入…","Inserting…"))
        task = Task {
            guard !Task.isCancelled, session?.id == current.id else { return }
            let outcome = await deliver(text, to: target, session: current)
            guard !Task.isCancelled, session?.id == current.id else { return }
            elapsed("Insertion")
            if case .reviewTerminal = outcome, let field = target as? VoiceTarget { trace(field.terminalReason) }
            if case .unsafe = outcome { trace("destinationChangedOrUnavailable") }
            remember(text, for: current, outcome:String(describing:outcome))
            if case .verified = outcome, target.isForeground, current.mode == .dictate,
               let field = target as? VoiceTarget, current.settings.preferences.allowsCorrection(in: field.bundle) {
                onVerified?(field,text,current.id)
            }
            switch outcome {
            case .reviewTerminal:
                update(.preview, message("未能确认 TUI 输入区，请检查后复制", "TUI input not confirmed. Review before copying."), text: text)
            case .pasteSent:
                cue(.inserted)
                done(message("已发出粘贴操作","Paste sent"))
            case .verified:
                cue(.inserted)
                if !target.isForeground, let app = target.returnAppName {
                    done(message("已输入到 \(app)", "Inserted in \(app)"))
                } else { done(message("已输入 \(text.count) 字","Inserted \(text.count) characters")) }
            case .attempted:
                // Retrying automatically could duplicate a successful but unreadable paste.
                update(.preview, message("无法确认写入，请检查后按回车复制","Insertion unconfirmed. Check before copying with Return."), text: text)
            case .unsafe:
                let switched = !target.isForeground
                if switched { hud.pin(NSScreen.main) }
                let reason = switched
                    ? message("已切换应用，未自动输入。", "App changed. Text was not inserted.")
                    : message("无法写入原位置。", "Couldn’t insert at the original position.")
                let copy = current.settings.keyboard
                    ? message("按回车复制。", " Press Return to copy.")
                    : message("点击复制按钮。", " Use the Copy button.")
                let saved = current.settings.saveHistory != false && resultSaved?(current.id) == true
                let history = saved
                    ? message("已保存至 Keymote → 语音输入 → 历史记录。", "Saved in Keymote → Voice → History.")
                    : message("未保存到历史记录，关闭后将无法找回。", "Not saved to history. Closing discards this result.")
                update(.preview, reason + copy + "\n" + history, text: text)
            }
            // Keychain access must never move focus before the insertion check.
        }
    }

    private func failure(_ error: Error, stage: String, label: String? = nil) -> String {
        var code = ""
        if let cloud = error as? CloudModelError {
            switch cloud {
            case .transport(let value, _): code = " URL \(value.rawValue)"
            case .http(let status): code = " HTTP \(status)"
            default: break
            }
        }
        if case VoiceTranscriptionError.unexpectedLanguage = error { code = " language mismatch" }
        let duration = Int(Date().timeIntervalSince(began)*1000)
        if stage == "ASR" { sample.asr = duration } else { sample.ai = duration }
        report(stage + "Failed", failed:true)
        trace("\(stage) failed\(code) \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        return (label.map { $0 + " · " } ?? "") + explain(error)
    }

    private func explain(_ error: Error) -> String {
        if let local = error as? LanguageFailure { return local.localizedDescription }
        if case VoiceTranscriptionError.unexpectedLanguage = error {
            return message("识别语言与中文设置不符", "Transcription does not match Chinese input")
        }
        if let cloud = error as? CloudModelError {
            switch cloud {
            case .http(401), .http(403): return message("请检查密钥和模型访问权限", "Check key and model access")
            case .http(429): return message("已达速率或额度限制", "Rate or quota limit reached")
            case .http(413): return message("录音过长，请缩短后重试", "Audio too large. Try a shorter recording.")
            case .http(let status): return message("模型请求失败", "Model request failed") + " (HTTP \(status))"
            case .invalidResponse: return message("模型结果为空或不完整", "Empty or incomplete output")
            case .transport(.networkConnectionLost, _): return message("网络连接中断", "Connection lost")
            case .transport(.timedOut, _): return message("网络请求超时", "Request timed out")
            case .transport: break
            default: break
            }
        }
        return L10n.error(error, hud.chinese ? .chinese : .english)
    }

    private func fail(_ reason: String) {
        if !sample.failed { report("preflightFailed", failed:true) }
        clearIndicator()
        update(.failed, reason)
    }
    private func restoreAnswer() {
        hud.suggestedApp = nil
        guard followingUp, let answer = conversation?.last, let current = session else { return }
        attempt = UUID()
        followingUp = false
        dismiss?.cancel()
        expireRecording?.cancel()
        task?.cancel()
        task = nil
        recognizer?.cancel()
        recognizer = nil
        original = nil
        audioData = nil
        finishPending = false
        hud.retry = nil; hud.insertRaw = nil
        if hud.isSearching {
            let token = attempt
            hud.hide { [weak self] in
                guard let self, attempt == token, session?.id == current.id else { return }
                showRestoredAnswer(answer, sessionID: current.id)
            }
        } else {
            showRestoredAnswer(answer, sessionID: current.id)
        }
    }

    private func showRestoredAnswer(_ answer: AssistantAnswer, sessionID: UUID) {
        hud.answer = answer
        if let target, target.editable, target.selected.isEmpty, !target.terminalPaste {
            offerDraft(answer.text, sessionID: sessionID)
        }
        update(.preview, "", text: answer.text)
    }

    func cancel() {
        // Before finish() closes the tap, the capture service plays this cue itself.
        if session?.state == .recognizing, (recognizer as? VoiceTranscriptionService)?.isCapturing != true {
            cue(.cancelled)
        }
        if followingUp { restoreAnswer() }
        else { endSession() }
    }

    func endSession() {
        guard active else { return }
        attempt = UUID()
        dismiss?.cancel()
        pendingStart?.cancel()
        task?.cancel()
        recognizer?.cancel()
        done("", phase: .cancelled)
    }
    private func done(_ title: String, phase: VoiceSessionState = .completed, duration: Int = 600) {
        attempt = UUID()
        followingUp = false
        savedPendingID = nil
        expireRecording?.cancel(); expireRecording = nil
        page = nil; outputDevice = nil; hud.commandChoice = false; hud.suggestedApp = nil
        hud.answer = nil; conversation = nil; assistantConfig = nil; textModel = ""
        original = nil; audioData = nil; enhancedProcessor = nil; hud.insertDraft = nil; hud.chooseAction = nil
        hud.retry = nil; hud.insertRaw = nil
        update(phase, title)
        session = nil; task = nil; pendingStart = nil; processor = nil; target = nil; recognizer = nil
        fromRemote = false
        keyboard.active = false
        guard phase != .cancelled else { return }
        dismiss = Task {
            try? await Task.sleep(for: .milliseconds(phase == .noSpeech ? 1500 : duration))
            if !Task.isCancelled { hud.hide() }
        }
    }
}
