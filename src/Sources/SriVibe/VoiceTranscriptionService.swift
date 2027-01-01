import KeymoteASR
import AppKit
import CoreAudio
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
    private var channels: AVAudioChannelCount
    private var sourceRate: Double
    private var position = 0.0
    private var routeChanged: (@Sendable () -> Void)?
    private var tapID = UUID()
    private var pcm = Data()
    private var closed = false
    private var failure: Error?
    private var hasSound = false
    private var firstBuffer: ContinuousClock.Instant?
    private var tapHasFrames = false
    var firstBufferTime: ContinuousClock.Instant? { lock.withLock { firstBuffer } }
    private var recent = 0.0
    var level: Double { lock.withLock { recent } }

    func waveformSamples() -> ([Float], Double)? {
        let size = WaveformSignal.size
        let bytes = lock.withLock { Data(pcm.suffix(size * 2)) }
        guard bytes.count == size * 2 else { return nil }
        let values = bytes.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
        }
        return (values, Double(rate))
    }

    init(format: AVAudioFormat) throws {
        guard format.commonFormat == .pcmFormatFloat32, format.sampleRate.isFinite,
              (1...768000).contains(format.sampleRate), format.channelCount > 0 else {
            throw VoiceTranscriptionError.noInput
        }
        rate = UInt32(format.sampleRate)
        channels = format.channelCount
        sourceRate = format.sampleRate
    }

    // A replacement tap writes into the same timeline. Ignore late buffers
    // from retired taps and keep the original WAV sample rate across switches.
    func attach(_ format: AVAudioFormat) throws -> UUID {
        guard format.commonFormat == .pcmFormatFloat32, (1...768000).contains(format.sampleRate),
              format.channelCount > 0 else { throw VoiceTranscriptionError.noInput }
        return try lock.withLock {
            guard !closed else { throw CancellationError() }
            tapID = UUID()
            tapHasFrames = false
            channels = format.channelCount
            sourceRate = format.sampleRate
            position = 0
            routeChanged = nil
            if failure as? VoiceTranscriptionError == .deviceChanged { failure = nil }
            return tapID
        }
    }

    // Bluetooth can report a running engine before its input stream is live.
    // Accept silence, but never use a buffer from a previously attached tap.
    func waitForFrames(timeout: Duration = .milliseconds(1200), isRunning: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            guard isRunning() else { throw VoiceTranscriptionError.deviceChanged }
            let ready = try lock.withLock {
                guard !closed else { throw CancellationError() }
                if let failure { throw failure }
                return tapHasFrames
            }
            if ready { return }
            guard ContinuousClock.now < deadline else { throw VoiceTranscriptionError.noInput }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func observeFormatChange(_ callback: @escaping @Sendable () -> Void) {
        lock.withLock {
            routeChanged = callback
            if failure as? VoiceTranscriptionError == .deviceChanged { callback() }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, tap: UUID? = nil) {
        lock.withLock {
            guard !closed, failure == nil, tap == nil || tap == tapID else { return }
            guard let channel = buffer.floatChannelData?[0], buffer.format.channelCount == channels,
                  buffer.format.sampleRate == sourceRate else {
                failure = VoiceTranscriptionError.deviceChanged
                routeChanged?()
                return
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            let step = sourceRate / Double(rate)
            let count = max(0, Int(ceil((Double(frames) - position) / step)))
            let start = position
            position = max(0, start + Double(count) * step - Double(frames))
            guard count > 0 else { return }
            if firstBuffer == nil { firstBuffer = .now }
            tapHasFrames = true
            guard pcm.count + count*2 < 128*1024*1024 else { failure = CloudModelError.http(413); return }
            var sum = 0.0
            let offset = pcm.count
            pcm.count += count*2
            pcm.withUnsafeMutableBytes { bytes in
                let samples = bytes.bindMemory(to:Int16.self)
                for index in 0..<count {
                    let input: Float
                    if step == 1 {
                        input = channel[index*buffer.stride]
                    } else {
                        let x = start + Double(index) * step
                        let i = min(Int(x), frames - 1)
                        let a = channel[i * buffer.stride]
                        let b = channel[min(i + 1, frames - 1) * buffer.stride]
                        input = a + (b - a) * Float(x - Double(i))
                    }
                    let sample = input.isFinite ? min(1,max(-1,input)) : 0
                    sum += Double(sample*sample)
                    samples[offset/2+index] = Int16(sample*32767).littleEndian
                }
            }
            recent = min(1,sqrt(sum/Double(count))*16)
            if recent > 0.01 { lastSound = pcm.count }
            hasSound = hasSound || recent > 0.0001
        }
    }

    private var lastSound = 0
    private var lastPreview = 0

    // Separate cursor from live preview, including when the microphone changes.
    var environmentStart: Int { lock.withLock { pcm.count } }
    func environmentSample(from offset: Int) -> Data? {
        let sample: Data? = lock.withLock {
            let end = offset + 2 * Int(rate)
            guard !closed, failure == nil, offset >= 0, end <= pcm.count else { return nil }
            return pcm.subdata(in: offset..<end)
        }
        return sample.map(wav)
    }

    func previewAudio() -> (wav: Data, includesStart: Bool)? {
        let samples: (Data, Bool)? = lock.withLock {
            guard !closed, failure == nil, lastSound > lastPreview,
                  pcm.count - lastPreview >= Int(rate) / 2 else { return nil }
            lastPreview = pcm.count
            // Six seconds of mono signed 16-bit PCM, independent of the final recording.
            let start = max(0, pcm.count - Int(rate) * 12)
            return (pcm.subdata(in: start..<pcm.count), start == 0)
        }
        return samples.map { (wav($0.0), $0.1) }
    }

    func close(keepValidAudio: Bool = false) throws -> Data {
        try lock.withLock {
            closed = true
            if let failure, !keepValidAudio || failure as? VoiceTranscriptionError != .deviceChanged { throw failure }
            guard hasSound else { throw VoiceTranscriptionError.emptyRecording }
            return wav(pcm)
        }
    }

    private func wav(_ pcm: Data) -> Data {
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

// Only the startup worker touches the engine until its task returns. After
// that handoff the main actor owns it and the tap only writes to the locked sink.
fileprivate final class PreparedInput: @unchecked Sendable {
    private let lease: VoiceEngineCache<VoiceEngine>.Lease
    var engine: AVAudioEngine { lease.hardware.engine }
    let capture: AudioCaptureSink
    var fallback: Bool { lease.hardware.fallback }
    var enhanced: Bool { lease.key.processing }
    var route: VoiceEngineKey { lease.key }
    var reused: Bool { lease.reused }
    private var detached = false
    private let setupMS: Int
    private let checkoutMS: Int
    private let prepareMS: Int
    private var startMS = 0

    var timing: String {
        let processing = lease.hardware.processingMS
        let transport = route.bluetoothInput ? "bluetooth" : "other"
        return "engine \(reused ? "reused" : "new") setup \(setupMS) ms checkout \(checkoutMS) ms initialVP \(processing) ms prepare \(prepareMS) ms start \(startMS) ms input \(transport)"
    }

    init(route: VoiceEngineKey, fresh: Bool = false, continuing: AudioCaptureSink? = nil) throws {
        try Task.checkCancellation()
        let began = ContinuousClock.now
        lease = try VoiceEngine.cache.take(route, fresh: fresh) {
            try VoiceEngine(route: route)
        }
        checkoutMS = Int((ContinuousClock.now - began) / .milliseconds(1))
        let engine = lease.hardware.engine
        let input = engine.inputNode
        guard !engine.isRunning, input.isVoiceProcessingEnabled == route.processing else {
            throw VoiceTranscriptionError.deviceChanged
        }
        try Task.checkCancellation()
        let format = input.outputFormat(forBus: 0)
        let capture = try continuing ?? AudioCaptureSink(format: format)
        let tap = try capture.attach(format)
        self.capture = capture
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            capture.append(buffer, tap: tap)
        }
        let prepared = ContinuousClock.now
        setupMS = Int((prepared - began) / .milliseconds(1))
        engine.prepare()
        prepareMS = Int((ContinuousClock.now - prepared) / .milliseconds(1))
    }

    // Retire the tap before returning the engine. Stale task references can
    // outlive a session and must never stop the next owner's recording.
    func detach(recycle: Bool) {
        guard !detached else { return }
        detached = true
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if enhanced {
            // A stopped voice-processing unit can keep the output in ducking mode.
            // Release it even when a cancelled warmup still holds the lease.
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        } else if recycle && !fallback && !engine.isRunning {
            VoiceEngine.cache.put(lease)
        }
    }

    deinit {
        if !detached { detach(recycle: !engine.isRunning) }
    }

    func start(microphone: String) throws {
        let input = engine.inputNode
        do {
            try Task.checkCancellation()
            let began = ContinuousClock.now
            try engine.start()
            startMS = Int((ContinuousClock.now - began) / .milliseconds(1))
            try Task.checkCancellation()
            if !engine.isRunning || input.isVoiceProcessingEnabled != enhanced || (!fallback && !VoiceAudio.matches(microphone, input: input)) {
                throw VoiceTranscriptionError.deviceChanged
            }
        } catch {
            detach(recycle: false)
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
        fileprivate let beforeInput: SystemPlayback.OutputSnapshot?
        fileprivate var playback: RecordingPlayback.Lease?
        fileprivate private(set) var worker: Task<PreparedInput, Error>?
        fileprivate init(_ options: AdvancedVoice) {
            self.options = options
            beforeInput = options.pausesPlayback ? .init() : nil
            task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try PreparedInput(route: .current(options))
            }
        }

        func beginCapture() {
            guard worker == nil, VoiceTranscriptionService.recording == nil else { return }
            if options.pausesPlayback { playback = RecordingPlayback.Lease(beforeInput: beforeInput) }
            worker = VoiceTranscriptionService.launch(options, prepared: task)
        }
        deinit { task.cancel(); worker?.cancel() }
    }

    nonisolated static func retryInput<T>(_ options: AdvancedVoice, bluetooth: Bool = false,
                                           attempt: (AdvancedVoice, Int) async throws -> T) async throws -> T {
        var selected = options
        let delays = bluetooth ? [200, 450, 800, 1100] : [0, 100, 250]
        for index in 0...delays.count {
            try Task.checkCancellation()
            do { return try await attempt(selected, index) }
            catch is CancellationError { throw CancellationError() }
            catch {
                guard index < delays.count else { throw VoiceTranscriptionError.noInput }
                VoiceEngine.cache.clear()
                // Keep the preferred headset through profile negotiation.
                if index >= (bluetooth ? 3 : 1) { selected.microphone = "" }
                if delays[index] > 0 { try await Task.sleep(for: .milliseconds(delays[index])) }
            }
        }
        throw VoiceTranscriptionError.noInput
    }

    private static func launch(_ options: AdvancedVoice, prepared: Task<PreparedInput, Error>?,
                               continuing: AudioCaptureSink? = nil, fresh: Bool = false) -> Task<PreparedInput, Error> {
        Task.detached(priority: .userInitiated) {
            let ready = await prepared?.result
            let initial = VoiceEngineKey.current(options)
            return try await retryInput(options, bluetooth: initial.bluetoothInput) { selected, index in
                let route = index == 0 ? initial : VoiceEngineKey.current(selected)
                var warm = index == 0 ? ready : nil
                if case .success(let input) = warm, input.route != route {
                    input.detach(recycle: false)
                    warm = nil
                }
                var started: PreparedInput?
                _ = try Self.startWithFallback(enabled: route.processing) { enhanced in
                    let input: PreparedInput
                    if let warm, enhanced == route.processing {
                        input = try warm.get()
                    } else {
                        let actual = enhanced == route.processing ? route : .current(selected, enhanced: false)
                        input = try PreparedInput(route: actual, fresh: fresh || index > 0 || continuing != nil,
                                                  continuing: continuing)
                    }
                    let current = VoiceEngineKey.current(selected, enhanced: enhanced)
                    guard input.route == current || (input.route.bluetoothInput && input.route.acceptsInput(current)) else {
                        input.detach(recycle: false)
                        throw VoiceTranscriptionError.deviceChanged
                    }
                    try input.start(microphone: input.route.microphone)
                    started = input
                }
                guard let started else { throw VoiceTranscriptionError.noInput }
                if started.route.bluetoothInput {
                    do {
                        try await started.capture.waitForFrames(timeout: .seconds(2)) { started.engine.isRunning }
                    } catch {
                        started.detach(recycle: false)
                        throw error
                    }
                }
                return started
            }
        }
    }

    private static let monitorInputs: Void = {
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
                Task { @MainActor in
                    if let service = recording, let input = service.runningInput {
                        service.checkRoute(input, devicesChanged: selector == kAudioHardwarePropertyDevices)
                    }
                }
            }
        }
    }()

    static func prewarm(_ options: AdvancedVoice) -> Warmup? {
        guard recording == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return nil }
        return Warmup(options)
    }

    private var warmup: Warmup?
    private var startup: Task<PreparedInput, Error>?
    private let options: AdvancedVoice
    private var playback: RecordingPlayback.Lease?
    private var attenuation: VoiceAudio.Attenuation?
    private var recovery: Task<Void, Never>?
    private var runningInput: PreparedInput?
    var startupTiming: String? { runningInput?.timing }
    private(set) var processingActive = false
    private(set) var environment: RecordingEnvironment = .standard
    private var environmentTask: Task<Void, Never>?
    private static var recentEnvironment: (route: VoiceEngineKey, time: ContinuousClock.Instant, preset: RecordingEnvironment)?

    private func selectEnvironment(_ input: PreparedInput, offset: Int) {
        environmentTask?.cancel()
        environmentTask = nil
        environment = options.environment
        guard environment == .automatic else { return }
        let route = input.route
        environment = .standard
        if !input.fallback, let recent = Self.recentEnvironment, recent.route == route,
           ContinuousClock.now - recent.time < .seconds(600) {
            environment = recent.preset
        }
        // Do not wait for this work on stop. Short utterances use the most
        // recent match for this route, or standard capture on a cold start.
        environmentTask = Task { [weak self, weak input] in
            guard let input else { return }
            defer { if !Task.isCancelled { self?.environmentTask = nil } }
            do {
                try await Task.sleep(for: .milliseconds(1000))
                for _ in 0..<10 {
                    if let sample = input.capture.environmentSample(from: offset) {
                        let match = try await VoiceActivity.environment(sample)
                        guard !Task.isCancelled, let self, self.runningInput === input else { return }
                        self.environment = match
                        if !input.fallback { Self.recentEnvironment = (route, .now, match) }
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch { return }
        }
    }

    private let engine: any RecognitionEngine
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
    private var preparedForRecognition = false
    func waveformSamples() -> ([Float], Double)? { sink?.waveformSamples() }
    var level: Double { sink?.level ?? 0 }
    var firstBufferTime: ContinuousClock.Instant? { sink?.firstBufferTime }
    var canRetry: Bool { pendingAudio != nil }
    var isCapturing: Bool { sink != nil }

    init(_ configuration: AppConfiguration, metering:Bool = false, warmup: Warmup? = nil, gateway: CloudModelGateway = CloudModelGateway()) {
        self.warmup = warmup
        self.metering = metering
        options = configuration.smartVoice?.preferences ?? .init()
        environment = options.environment == .automatic ? .standard : options.environment
        engine = configuration.recognizer(gateway: gateway)
        language = configuration.speechRecognitionLanguage?.languageCode
        retainAudio = configuration.smartVoice?.preferences.audio == true && configuration.smartVoice?.saveHistory != false
        keywords = configuration.recognition.local ? (configuration.smartVoice?.localTerms ?? []) : (configuration.smartVoice?.terms.map(\.term) ?? [])
    }

    func start() async throws {
        try Task.checkCancellation()
        guard sink == nil else { return }
        if !metering { try engine.validateReadiness() }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized,
           !(await AVCaptureDevice.requestAccess(for: .audio)) {
            throw VoiceTranscriptionError.microphoneDenied
        }
        try Task.checkCancellation()
        guard Self.recording == nil else { throw VoiceTranscriptionError.busy }
        _ = Self.monitorInputs
        Self.recording = self
        if !metering && options.pausesPlayback {
            playback = warmup?.playback ?? RecordingPlayback.Lease(beforeInput: warmup?.beforeInput ?? .init())
            warmup?.playback = nil
        }
        defer {
            if sink == nil { playback = nil }
            if recovery == nil { startup = nil }
            warmup = nil
            if sink == nil && Self.recording === self { Self.recording = nil }
        }
        let worker = warmup?.worker ?? Self.launch(options, prepared: warmup?.task, fresh: metering)
        startup = worker
        let input = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        guard !Task.isCancelled, !worker.isCancelled, Self.recording === self else {
            input.detach(recycle: false)
            throw CancellationError()
        }
        install(input)
        playback?.inputReady()
        if options.sound { VoiceSound.recording.play() }
    }

    private func install(_ input: PreparedInput, offset: Int = 0) {
        selectEnvironment(input, offset: offset)
        runningInput = input
        sink = input.capture
        processingActive = input.enhanced
        if options.ducksOutput && !processingActive { attenuation = VoiceAudio.Attenuation.start() }
        deviceObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: input.engine, queue: nil) { [weak self, weak input] _ in
            Task { @MainActor in
                if let input { self?.checkRoute(input) }
            }
        }
        input.capture.observeFormatChange { [weak self, weak input] in
            Task { @MainActor in
                if let input { self?.switchInput(input) }
            }
        }
        // A device change can arrive while the startup task is handing off the engine.
        checkRoute(input)
    }

    private func checkRoute(_ input: PreparedInput, devicesChanged: Bool = false) {
        guard runningInput === input else { return }
        var selected = options
        // A connected but unusable preferred device may have failed all startup
        // attempts. Keep using the default until the next device list change.
        if input.route.microphone.isEmpty && !devicesChanged { selected.microphone = "" }
        let current = VoiceEngineKey.current(selected, enhanced: input.enhanced)
        if !input.engine.isRunning || !input.route.acceptsInput(current) {
            switchInput(input)
        }
    }

    private func removeObserver() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver); self.deviceObserver = nil }
        attenuation?.restore(); attenuation = nil
    }

    private func switchInput(_ input: PreparedInput) {
        guard runningInput === input, Self.recording === self else { return }
        removeObserver()
        runningInput = nil
        input.detach(recycle: false)
        VoiceEngine.cache.clear()
        environmentTask?.cancel()
        environmentTask = nil
        environment = options.environment == .automatic ? .standard : options.environment
        let offset = input.capture.environmentStart
        let worker = Self.launch(options, prepared: nil, continuing: input.capture)
        startup = worker
        recovery = Task { [weak self] in
            do {
                let next = try await worker.value
                guard let self, !Task.isCancelled, Self.recording === self else {
                    next.detach(recycle: false)
                    return
                }
                self.startup = nil
                self.recovery = nil
                self.install(next, offset: offset)
            } catch {
                guard let self, !Task.isCancelled, Self.recording === self else { return }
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

    private var previewTask: Task<Void, Never>?

    func startPreview(_ publish: @escaping @MainActor (String) -> Void) {
        guard !metering, let local = engine as? LocalRecognizer, let sink, previewTask == nil else { return }
        let interval = local.settings.previewIntervalMS ?? 500
        guard interval > 0 else { return }
        previewTask = Task { [weak self, language, keywords, verify = options.usesLocalVoiceProcessing] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(max(300, interval)))
                    guard let clip = sink.previewAudio() else { continue }
                    guard let environment = self?.environment else { return }
                    let audio = try await environment.filtered(clip.wav)
                    try Task.checkCancellation()
                    let request = RecognitionRequest(audio: audio, language: language, keywords: keywords)
                    // Only one preview in flight. Cancelling the worker itself would
                    // unload the warm model just before the full recording arrives.
                    let text = try await Task.detached(priority: .utility) {
                        try await local.transcribe(request).text
                    }.value
                    try Task.checkCancellation()
                    let draft = verify ? try await VoiceActivity.verifiedLocalText(
                        text, audio: audio, includesStart: clip.includesStart) : text
                    try Task.checkCancellation()
                    if let draft { publish(draft.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
            } catch {
                // Preview is optional. The full pass handles recognition errors.
            }
        }
    }

    private func endCapture(discard:Bool) throws {
        defer { playback = nil }
        environmentTask?.cancel()
        environmentTask = nil
        previewTask?.cancel()
        previewTask = nil
        removeObserver()
        recovery?.cancel()
        recovery = nil
        startup?.cancel()
        startup = nil
        guard let capture = sink else { return }
        sink = nil
        if Self.recording === self { Self.recording = nil }
        if let input = runningInput {
            input.detach(recycle: !metering && input.engine.isRunning && !interrupted)
            runningInput = nil
        }
        if options.sound {
            VoiceSound.captureEnded(discard: discard, interrupted: interrupted, metering: metering).play()
        }
        if !discard { try finalizeRecording(capture) }
    }

    // Only the explicit A/B test consumes unprocessed metering audio.
    func takeTestAudio() throws -> Data {
        guard metering, !options.usesLocalVoiceProcessing, !interrupted, sink != nil else {
            throw VoiceTranscriptionError.notRecording
        }
        defer { pendingAudio = nil }
        try endCapture(discard: false)
        guard let pendingAudio else { throw VoiceTranscriptionError.emptyRecording }
        return pendingAudio
    }

    func finalizeRecording(_ capture: AudioCaptureSink) throws {
        preparedForRecognition = false
        // Stop may race a format change before the replacement tap is installed.
        pendingAudio = try capture.close(keepValidAudio: true)
    }

    func finish() async throws -> VoiceTranscript {
        try Task.checkCancellation()
        guard !interrupted else { throw VoiceTranscriptionError.noInput }
        guard !metering else { cancel(); throw VoiceTranscriptionError.notRecording }
        try endCapture(discard:false)
        if !preparedForRecognition, let original = pendingAudio {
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
            let filtered = try await environment.filtered(compact)
            try Task.checkCancellation()
            guard pendingAudio != nil else { throw CancellationError() }
            pendingAudio = filtered
            preparedForRecognition = true
        }
        guard let audio = pendingAudio else { throw VoiceTranscriptionError.notRecording }
        let transcript = try await engine.transcribe(.init(audio: audio, language: language, keywords: keywords))
        try Task.checkCancellation()
        guard pendingAudio != nil else { throw CancellationError() }
        var text = transcript.text
        if engine is LocalRecognizer && options.usesLocalVoiceProcessing {
            let verified = try await VoiceActivity.verifiedLocalText(text, audio: audio)
            try Task.checkCancellation()
            guard pendingAudio != nil else { throw CancellationError() }
            guard let verified else {
                pendingAudio = nil
                throw VoiceTranscriptionError.emptyRecording
            }
            text = verified
        }
        if VoiceLanguageGuard.mismatchedTranscript(text, language: language) {
            throw VoiceTranscriptionError.unexpectedLanguage
        }
        pendingAudio = nil
        let runtime = engine is LocalRecognizer ? "\(transcript.device) · \(Int(transcript.inference * 1000)) ms" : nil
        return VoiceTranscript(text: text, runtime: runtime, audio: retainAudio ? audio : nil)
    }

    func cancel() {
        warmup?.task.cancel()
        warmup?.worker?.cancel()
        warmup = nil
        if Self.recording === self { Self.recording = nil }
        try? endCapture(discard:true)
        pendingAudio = nil
    }
}
