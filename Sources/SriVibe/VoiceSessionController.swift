import AppKit
import AVFoundation
import SriVibeCore

@MainActor
final class VoiceSessionController {
    private let hud = VoiceOverlayController()
    private let keyboard = GlobalVoiceShortcutMonitor()
    private var task: Task<Void, Never>?
    private var expireRecording: Task<Void, Never>?
    private var dismiss: Task<Void, Never>?
    private var recognizer: (any SpeechRecognizer)?
    private var target: (any VoiceDestination)?
    private var processor: (any VoiceTextProcessor)?
    private(set) var session: VoiceSession?
    private let destination: (VoiceConfiguration) -> any VoiceDestination
    private let makeProcessor: (CloudProvider, CloudProviderConfiguration) -> any VoiceTextProcessor
    private let makeRecognizer: (AppConfiguration) -> any SpeechRecognizer
    private var pendingStart: Task<Void, Error>?
    private var sleepObserver: NSObjectProtocol?
    private var primed: (audio: any SpeechRecognizer, task: Task<Void, Error>, input: any VoiceDestination, configuration: AppConfiguration)?
    private var finishPending = false
    private var began = Date()
    private(set) var fromRemote = false
    var active: Bool { session != nil }
    var translating: Bool { keyboard.translating }
    var preview: Bool { keyboard.preview }
    var hasResult: Bool { session?.state == .preview && !hud.result.isEmpty }
    var onResult: ((VoiceHistory.Entry) -> Void)?
    var copyResult: @MainActor (String) -> Bool = VoiceHistory.copy
    private var startedInField = false
    var onSleep: (() -> Void)?
    var onIntent: ((VoiceIntent) -> Void)?
    var log: ((String) -> Void)?

    init(makeRecognizer: @escaping (AppConfiguration) -> any SpeechRecognizer = { VoiceTranscriptionService($0) },
         destination: @escaping (VoiceConfiguration) -> any VoiceDestination = { VoiceTarget(settings: $0) },
         processor: @escaping (CloudProvider, CloudProviderConfiguration) -> any VoiceTextProcessor = {
             CloudTextProcessor(provider: $0, configuration: $1)
         }) {
        self.destination = destination
        self.makeProcessor = processor
        self.makeRecognizer = makeRecognizer
        keyboard.send = { [weak self] intent in
            Task { @MainActor in self?.onIntent?(intent) }
        }
        hud.send = { [weak self] intent in self?.onIntent?(intent) }
        hud.selectLanguage = { [weak self] index in
            guard let self, let current = self.session, current.mode == .translate,
                  current.state == .recording, current.settings.languages.indices.contains(index) else { return }
            self.session?.move(index - current.index)
            self.recording()
        }
        hud.volume = { [weak self] in self?.recognizer?.level ?? 0 }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.onSleep?(); self?.clearIndicator(); self?.cancel() } }
    }

    func listen(_ enabled: Bool) -> Bool {
        if enabled { return keyboard.start() }
        keyboard.stop()
        return false
    }

    func stop() {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        keyboard.stop(); clearIndicator(); cancel(); dismiss?.cancel(); hud.hide()
    }

    private func message(_ zh: String, _ en: String) -> String { hud.chinese ? zh : en }
    private func update(_ state: VoiceSessionState, _ title: String, text: String = "") {
        session?.state = state
        keyboard.preview = state == .preview || state == .failed
        keyboard.translating = state == .recording && session?.mode == .translate
        hud.show(state, title, text: text)
    }

    private func prepareIndicator(_ configuration: AppConfiguration) {
        guard !active else { return }
        dismiss?.cancel()
        hud.settings = configuration.smartVoice ?? VoiceConfiguration()
        hud.chinese = configuration.interfaceLanguage == .chinese
        hud.mode = .dictate
        hud.pin(nil)
        hud.show(.preparing, message("准备中…","Preparing…"))
    }
    // Capture the initial syllable while the HID engine distinguishes single, double and hold.
    // Never request permissions speculatively or send data before the mode is resolved.
    func primeRemote(_ configuration: AppConfiguration) {
        prepareIndicator(configuration)
        guard let settings = configuration.smartVoice,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              configuration.cloudProviders?[configuration.cloudTranscriptionProvider ?? .openAI]?.isReadyForTranscription == true else { return }
        let input = destination(settings)
        guard !input.secure else { return }
        hud.pin(input.screen)
        let audio = makeRecognizer(configuration)
        primed = (audio, Task { try await audio.start() }, input, configuration)
    }

    func clearIndicator() {
        primed?.task.cancel()
        primed?.audio.cancel()
        primed = nil
        if !active { hud.hide() }
    }

    func handle(_ intent: VoiceIntent, configuration: AppConfiguration, remote: Bool) {
        switch intent {
        case .start(let mode):
            guard !active, let settings = configuration.smartVoice, settings.enabled else { return }
            if let primed, primed.configuration != configuration { clearIndicator() }
            if primed == nil { prepareIndicator(configuration) }
            let current = VoiceSession(mode: mode, settings: settings)
            session = current
            keyboard.active = true
            hud.mode = mode
            fromRemote = remote
            finishPending = false
            let input = primed?.input ?? destination(settings)
            target = input
            hud.pin(input.screen)
            guard !input.secure else { fail(message("无法在密码框输入","Secure field")); return }
            startedInField = input.editable || input.terminalPaste
            if mode == .edit && (!input.editable || input.selected.isEmpty) {
                fail(message("请先选中可编辑的文字","Select editable text first")); return
            }
            if mode == .translate && current.language.isEmpty {
                fail(message("请添加翻译语言","Add a language first")); return
            }
            let provider = configuration.cloudTranscriptionProvider ?? .openAI
            guard provider.supportsTranscription, configuration.cloudProviders?[provider]?.isReadyForTranscription == true else {
                fail(message("请在云端模型中配置识别服务","Configure transcription in Cloud models")); return
            }
            if settings.ai || mode != .dictate {
                guard let cloud = configuration.cloudProviders?[settings.textProvider], cloud.isEnabled,
                      cloud.encryptedAPIKey != nil, !cloud.textModel.isEmpty else {
                    fail(message("请在云端模型中配置文本服务","Configure a text model in Cloud models")); return
                }
                processor = makeProcessor(settings.textProvider, cloud)
            }
            let pending = primed
            primed = nil
            pendingStart = pending?.task
            let audio = pending?.audio ?? makeRecognizer(configuration)
            recognizer = audio
            task = Task {
                do {
                    if let pending { try await pending.task.value }
                    else { try await audio.start() }
                    guard session?.id == current.id else { audio.cancel(); return }
                    recording()
                    if finishPending { finish() }
                } catch {
                    guard session?.id == current.id else { return }
                    audio.cancel(); fail(explain(error))
                }
            }
        case .finish:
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
            if copyResult(hud.result) {
                done(message("已复制","Copied"))
            } else {
                hud.title = message("复制失败，请重试", "Copy failed. Try again.")
            }
        }
    }

    private func recording() {
        let title = session?.mode == .translate ? session?.language ?? "" : message("正在听","Listening")
        update(.recording, title)
    }
    private func finish() {
        guard let recognizer, let id = session?.id else { return }
        expireRecording?.cancel()
        hud.retry = nil
        began = Date()
        update(.recognizing, message("正在识别…","Transcribing…"))
        task = Task {
            do {
                let transcript = try await recognizer.finish()
                guard session?.id == id else { return }
                self.recognizer = nil
                elapsed("ASR")
                process(transcript.text)
            } catch {
                guard session?.id == id else { return }
                let reason = failure(error, stage: "ASR", label: message("语音转写", "Transcription"))
                if recognizer.canRetry {
                    offerRecognitionRetry()
                    fail(reason + message(" · 两分钟内按回车重试", " · Return to retry within two minutes"))
                } else { fail(reason) }
            }
        }
    }
    private func offerRecognitionRetry() {
        hud.retry = { [weak self] in self?.finish() }
        expireRecording = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.cancel()
        }
    }
    func retry() {
        guard preview else { return }
        hud.retry?()
    }
    private func elapsed(_ phase: String) {
        log?("Voice \(phase) \(Int(Date().timeIntervalSince(began)*1000)) ms")
        began = Date()
    }
    private func process(_ text: String) {
        guard let current = session, let target else { return }
        hud.retry = nil
        guard let processor else { insert(text); return }
        // Keep surrounding text locally for focus validation, never as replacement material.
        let replacing = startedInField && !target.selected.isEmpty
        let request = TextProcessingRequest(mode: current.mode, transcript: text,
            targetLanguage: current.mode == .translate ? current.language : nil,
            selectedText: current.mode == .edit ? target.selected : nil,
            style: target.scene, subject: target.subject,
            dictionary: current.settings.terms, tone: target.tone, replacingSelection: replacing)
        let title = switch current.mode {
        case .dictate: message("正在整理…","Polishing…")
        case .edit: message("正在修改…","Editing…")
        case .translate: message("正在翻译…","Translating…")
        }
        update(.processing, title)
        task = Task {
            do {
                let output = try await processor.process(request)
                guard session?.id == current.id else { return }
                elapsed("AI")
                let fragment: String?
                if replacing {
                    fragment = VoiceInsertion.replacingSelection(output, transcript: text,
                        selected: target.selected, before: target.before, after: target.after)
                } else if startedInField && current.settings.context {
                    fragment = VoiceInsertion.atCursor(output, transcript: text,
                        before: target.before, after: target.after)
                } else {
                    fragment = output
                }
                if let fragment {
                    insert(fragment)
                } else {
                    update(.preview, message("结果可能包含原文，请检查后复制",
                        "Result may include original text. Review before copying."), text: output)
                }
            } catch {
                guard session?.id == current.id else { return }
                setRetry(text)
                let label = switch current.mode {
                case .dictate: message("AI 整理", "Polishing")
                case .translate: message("翻译", "Translation")
                case .edit: message("选区修改", "Editing")
                }
                let reason = failure(error, stage: "AI", label: label)
                update(.failed, reason + message(" · 原始转写", " · Raw transcript"), text: text)
            }
        }
    }

    private func setRetry(_ text: String) {
        hud.retry = { [weak self] in self?.process(text) }
    }

    private func remember(_ text: String, for current: VoiceSession) {
        guard current.settings.saveHistory != false else { return }
        onResult?(.init(id: current.id, date: Date(), mode: current.mode,
                        language: current.mode == .translate ? current.language : nil, text: text))
    }

    private func insert(_ text: String) {
        guard let target, let current = session else { return }
        hud.retry = nil
        guard startedInField else {
            let title = current.mode == .translate ? message("翻译完成", "Translation ready") : message("听写完成", "Dictation ready")
            update(.preview, title, text: text)
            remember(text, for: current)
            return
        }
        if target.terminalPaste && !TerminalPaste.safeLine(text) {
            update(.preview, message("包含换行或控制字符，请检查后复制", "Review line breaks or control characters before copying"), text: text)
            remember(text, for: current)
            return
        }
        update(.inserting, message("正在输入…","Inserting…"))
        task = Task {
            guard !Task.isCancelled, session?.id == current.id else { return }
            let outcome = await target.insert(text, settings: current.settings)
            guard session?.id == current.id else { return }
            elapsed("Insertion")
            switch outcome {
            case .pasteSent: done(message("已发出粘贴操作","Paste sent"))
            case .verified: done(message("已输入","Inserted"))
            case .attempted:
                // Retrying automatically could duplicate a successful but unreadable paste.
                update(.preview, message("无法确认写入，请检查后按回车复制","Insertion unconfirmed. Check before copying with Return."), text: text)
            case .unsafe: update(.preview, message("输入位置已变化或无法写入", "Destination changed or unavailable"), text: text)
            }
            // Keychain access must never move focus before the insertion check.
            remember(text, for: current)
        }
    }

    private func failure(_ error: Error, stage: String, label: String) -> String {
        var code = ""
        if let cloud = error as? CloudModelError {
            switch cloud {
            case .transport(let value, _): code = " URL \(value.rawValue)"
            case .http(let status): code = " HTTP \(status)"
            default: break
            }
        }
        log?("Voice \(stage) failed\(code) \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        return label + " · " + explain(error)
    }

    private func explain(_ error: Error) -> String {
        if let cloud = error as? CloudModelError {
            switch cloud {
            case .http(401), .http(403): return message("请检查密钥和模型访问权限", "Check key and model access")
            case .http(429): return message("已达速率或额度限制", "Rate or quota limit reached")
            case .http(413): return message("录音过长，请缩短后重试", "Audio too large. Try a shorter recording.")
            case .http(let status): return message("模型请求失败", "Model request failed") + " (HTTP \(status))"
            case .invalidResponse: return message("模型结果为空或不完整", "Empty or incomplete output")
            case .transport(.networkConnectionLost, _): return message("网络连接中断", "Connection lost")
            case .transport(.timedOut, _): return message("网络请求超时", "Request timed out")
            case .transport(_, let detail): return detail
            default: break
            }
        }
        return error.localizedDescription
    }

    private func fail(_ reason: String) {
        clearIndicator()
        update(.failed, reason)
    }
    func cancel() {
        guard active else { return }
        pendingStart?.cancel()
        task?.cancel()
        recognizer?.cancel()
        if hasResult {
            done(message("已关闭","Closed"), cancelled: true)
            hud.hide()
        } else { done(message("已取消","Cancelled"), cancelled: true) }
    }
    private func done(_ title: String, cancelled: Bool = false) {
        expireRecording?.cancel(); expireRecording = nil
        hud.retry = nil
        update(cancelled ? .cancelled : .completed, title)
        session = nil; task = nil; pendingStart = nil; processor = nil; target = nil; recognizer = nil
        fromRemote = false
        keyboard.active = false
        dismiss = Task {
            try? await Task.sleep(for: .milliseconds(cancelled ? 400 : 600))
            if !Task.isCancelled { hud.hide() }
        }
    }
}
