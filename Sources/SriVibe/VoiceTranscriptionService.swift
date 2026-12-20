import AppKit
import AVFoundation
import Foundation
import SriVibeCore

enum VoiceTranscriptionError: LocalizedError {
    case busy, deviceChanged, microphoneDenied, noInput, notRecording, emptyRecording, unexpectedLanguage

    var errorDescription: String? { L10n.error(self, .system) }
}

// Build signed, mono PCM in memory. No plaintext WAV is written during capture.
final class AudioCaptureSink: @unchecked Sendable {
    private let lock = NSLock()
    private let rate: UInt32
    private let channels: AVAudioChannelCount
    private var pcm = Data()
    private var closed = false
    private var failure: Error?
    private var hasSound = false
    private var firstBuffer: ContinuousClock.Instant?
    var firstBufferTime: ContinuousClock.Instant? { lock.withLock { firstBuffer } }
    private var recent = 0.0
    var level: Double { lock.withLock { recent } }

    init(format: AVAudioFormat) throws {
        guard format.commonFormat == .pcmFormatFloat32, format.sampleRate.isFinite,
              (1...768000).contains(format.sampleRate), format.channelCount > 0 else {
            throw VoiceTranscriptionError.noInput
        }
        rate = UInt32(format.sampleRate)
        channels = format.channelCount
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !closed, failure == nil else { return }
            guard let channel = buffer.floatChannelData?[0], buffer.format.channelCount == channels,
                  buffer.format.sampleRate == Double(rate) else { failure = VoiceTranscriptionError.deviceChanged; return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            if firstBuffer == nil { firstBuffer = .now }
            guard pcm.count + count*2 < 128*1024*1024 else { failure = CloudModelError.http(413); return }
            var sum = 0.0
            let offset = pcm.count
            pcm.count += count*2
            pcm.withUnsafeMutableBytes { bytes in
                let samples = bytes.bindMemory(to:Int16.self)
                for index in 0..<count {
                    let input = channel[index*buffer.stride]
                    let sample = input.isFinite ? min(1,max(-1,input)) : 0
                    sum += Double(sample*sample)
                    samples[offset/2+index] = Int16(sample*32767).littleEndian
                }
            }
            recent = min(1,sqrt(sum/Double(count))*16)
            hasSound = hasSound || recent > 0.0001
        }
    }

    func close() throws -> Data {
        try lock.withLock {
            closed = true
            if let failure { throw failure }
            guard hasSound else { throw VoiceTranscriptionError.emptyRecording }
            var data = Data("RIFF".utf8)
            func append<T:FixedWidthInteger>(_ value:T) {
                withUnsafeBytes(of:value.littleEndian) { data.append(contentsOf:$0) }
            }
            append(UInt32(36+pcm.count))
            data.append(contentsOf:"WAVEfmt ".utf8)
            append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
            append(rate); append(rate*2); append(UInt16(2)); append(UInt16(16))
            data.append(contentsOf:"data".utf8)
            append(UInt32(pcm.count)); data.append(pcm)
            return data
        }
    }
}

// Only the startup worker touches the engine until its task returns. After
// that handoff the main actor owns it and the tap only writes to the locked sink.
fileprivate final class PreparedInput: @unchecked Sendable {
    let engine = AVAudioEngine()
    let capture: AudioCaptureSink
    let fallback: Bool
    let enhanced: Bool

    init(options: AdvancedVoice, enhanced: Bool) throws {
        self.enhanced = enhanced
        try Task.checkCancellation()
        let input = engine.inputNode
        if enhanced {
            try input.setVoiceProcessingEnabled(true)
            guard input.isVoiceProcessingEnabled else { throw VoiceTranscriptionError.noInput }
            input.isVoiceProcessingBypassed = false
            input.isVoiceProcessingAGCEnabled = true
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: options.duck ? .mid : .min)
        }
        let fallback = !VoiceAudio.select(options.microphone, input: input)
        if enhanced && fallback { throw VoiceTranscriptionError.noInput }
        let format = input.outputFormat(forBus: 0)
        let capture = try AudioCaptureSink(format: format)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            capture.append(buffer)
        }
        self.capture = capture
        self.fallback = fallback
        try Task.checkCancellation()
        engine.prepare()
    }

    // A rejected session can drop its startup task before adopting the engine.
    deinit {
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    func start(microphone: String) throws {
        let input = engine.inputNode
        do {
            try Task.checkCancellation()
            try engine.start()
            try Task.checkCancellation()
            if enhanced && (!input.isVoiceProcessingEnabled || !VoiceAudio.matches(microphone, input: input)) {
                throw VoiceTranscriptionError.noInput
            }
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }
}

/// One instance per recording. Cancelling a stale session never stops its successor.
@MainActor
final class VoiceTranscriptionService: SpeechRecognizer {
    static func clearAbandonedRecordings() {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let urls = (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: Array(keys))) ?? []
        for url in urls where url.pathExtension == "wav" && url.lastPathComponent.hasPrefix("Keymote-") {
            guard UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.dropFirst(8))) != nil,
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let date = values.contentModificationDate, date.timeIntervalSinceNow < -3600 else { continue }
            try? files.removeItem(at: url)
        }
    }

    // Fn-down prepares hardware only. A confirmed shortcut and a non-secure
    // target are required before starting the tap while context is gathered.
    @MainActor final class Warmup {
        let options: AdvancedVoice
        fileprivate let task: Task<PreparedInput, Error>
        fileprivate private(set) var worker: Task<PreparedInput, Error>?
        fileprivate init(_ options: AdvancedVoice) {
            self.options = options
            task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try PreparedInput(options: options, enhanced: options.usesLocalVoiceProcessing)
            }
        }

        func beginCapture() {
            guard worker == nil, VoiceTranscriptionService.recording == nil else { return }
            worker = VoiceTranscriptionService.launch(options, prepared: task)
        }
        deinit { task.cancel(); worker?.cancel() }
    }

    private static func launch(_ options: AdvancedVoice, prepared: Task<PreparedInput, Error>?) -> Task<PreparedInput, Error> {
        Task.detached(priority: .userInitiated) {
            let ready = await prepared?.result
            var started: PreparedInput?
            try Task.checkCancellation()
            _ = try Self.startWithFallback(enabled: options.usesLocalVoiceProcessing) { enhanced in
                let input: PreparedInput
                if let ready, enhanced == options.usesLocalVoiceProcessing {
                    input = try ready.get()
                } else {
                    input = try PreparedInput(options: options, enhanced: enhanced)
                }
                try input.start(microphone: options.microphone)
                started = input
            }
            guard let started else { throw VoiceTranscriptionError.noInput }
            return started
        }
    }

    static func prewarm(_ options: AdvancedVoice) -> Warmup? {
        guard recording == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return nil }
        return Warmup(options)
    }

    private var warmup: Warmup?
    private var startup: Task<PreparedInput, Error>?
    private let options: AdvancedVoice
    private var attenuation: VoiceAudio.Attenuation?
    private(set) var fallback = false
    private var runningInput: PreparedInput?
    private(set) var processingActive = false
    private let gateway: CloudModelGateway
    private let provider: CloudProvider
    private let cloud: CloudProviderConfiguration
    private let language: String?
    private let retainAudio: Bool
    private let keywords: [String]
    private let metering: Bool
    private static weak var recording: VoiceTranscriptionService?
    private var deviceObserver: NSObjectProtocol?
    private var interrupted = false
    var onInterruption: (() -> Void)?
    static func cancelActive() { recording?.cancel() }
    private var sink: AudioCaptureSink?
    private var pendingAudio: Data?
    private var preparedForUpload = false
    var level: Double { sink?.level ?? 0 }
    var firstBufferTime: ContinuousClock.Instant? { sink?.firstBufferTime }
    var canRetry: Bool { pendingAudio != nil }

    init(_ configuration: AppConfiguration, metering:Bool = false, warmup: Warmup? = nil, gateway: CloudModelGateway = CloudModelGateway()) {
        self.warmup = warmup
        self.metering = metering
        options = configuration.smartVoice?.preferences ?? .init()
        self.gateway = gateway
        provider = configuration.cloudTranscriptionProvider ?? .openAI
        cloud = configuration.cloudProviders?[provider] ?? CloudProviderConfiguration()
        language = configuration.speechRecognitionLanguage?.languageCode
        retainAudio = configuration.smartVoice?.preferences.audio == true && configuration.smartVoice?.saveHistory != false
        keywords = configuration.smartVoice?.terms.map(\.term) ?? []
    }

    func start() async throws {
        try Task.checkCancellation()
        guard sink == nil else { return }
        guard metering || (provider.supportsTranscription && cloud.isReadyForTranscription) else {
            throw CloudModelError.notConfigured(provider)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized,
           !(await AVCaptureDevice.requestAccess(for: .audio)) {
            throw VoiceTranscriptionError.microphoneDenied
        }
        try Task.checkCancellation()
        guard Self.recording == nil else { throw VoiceTranscriptionError.busy }
        Self.recording = self
        defer {
            startup = nil
            warmup = nil
            if sink == nil && Self.recording === self { Self.recording = nil }
        }
        let worker = warmup?.worker ?? Self.launch(options, prepared: warmup?.task)
        startup = worker
        let input = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        guard !Task.isCancelled, !worker.isCancelled, Self.recording === self else {
            input.engine.inputNode.removeTap(onBus: 0)
            input.engine.stop()
            throw CancellationError()
        }
        runningInput = input
        sink = input.capture
        processingActive = input.enhanced
        fallback = input.fallback
        if options.sound { NSSound(named:"Pop")?.play() }
        if options.duck && !processingActive { attenuation = VoiceAudio.Attenuation.start() }
        deviceObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: input.engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sink != nil else { return }
                self.interrupted = true
                self.cancel()
                self.onInterruption?()
            }
        }
    }

    nonisolated static func startWithFallback(enabled: Bool, start: (Bool) throws -> Void) throws -> Bool {
        if enabled {
            do { try start(true); return true }
            catch is CancellationError { throw CancellationError() }
            catch { /* A fresh standard engine will retry the same microphone. */ }
        }
        try Task.checkCancellation()
        try start(false)
        return false
    }

    private func endCapture(discard:Bool) throws {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver); self.deviceObserver = nil }
        attenuation?.restore(); attenuation = nil
        guard let capture = sink, let input = runningInput else { return }
        let engine = input.engine
        sink = nil
        if Self.recording === self { Self.recording = nil }
        let running = engine.isRunning
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        runningInput = nil
        if options.sound { NSSound(named:"Tink")?.play() }
        if discard { return }
        guard running else { throw VoiceTranscriptionError.deviceChanged }
        try finalizeRecording(capture)
    }

    func finalizeRecording(_ capture: AudioCaptureSink) throws {
        preparedForUpload = false
        pendingAudio = try capture.close()
    }

    func finish() async throws -> VoiceTranscript {
        try Task.checkCancellation()
        guard !interrupted else { throw VoiceTranscriptionError.deviceChanged }
        guard !metering else { cancel(); throw VoiceTranscriptionError.notRecording }
        try endCapture(discard:false)
        if !preparedForUpload, let original = pendingAudio {
            let compact = try await VoiceActivity.compressPauses(original)
            try Task.checkCancellation()
            guard pendingAudio != nil else { throw CancellationError() }
            if options.usesLocalVoiceProcessing {
                let decision = try await VoiceActivity.detect(compact)
                try Task.checkCancellation()
                guard pendingAudio != nil else { throw CancellationError() }
                if decision == .background {
                    pendingAudio = nil
                    throw VoiceTranscriptionError.emptyRecording
                }
            }
            pendingAudio = compact
            preparedForUpload = true
        }
        guard let audio = pendingAudio else { throw VoiceTranscriptionError.notRecording }
        let transcript = try await gateway.transcribe(audio: audio, provider: provider, configuration: cloud,
                                                       languageCode: language, keywords: keywords)
        if VoiceLanguageGuard.mismatchedTranscript(transcript.text, language: language) {
            throw VoiceTranscriptionError.unexpectedLanguage
        }
        pendingAudio = nil
        return VoiceTranscript(text: transcript.text, audio: retainAudio ? audio : nil)
    }

    func cancel() {
        warmup?.task.cancel()
        warmup?.worker?.cancel()
        warmup = nil
        startup?.cancel()
        if Self.recording === self { Self.recording = nil }
        try? endCapture(discard:true)
        pendingAudio = nil
    }
}
