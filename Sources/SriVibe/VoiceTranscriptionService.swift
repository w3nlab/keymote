import AppKit
import AVFoundation
import Foundation
import SriVibeCore

enum VoiceTranscriptionError: LocalizedError {
    case busy, deviceChanged, microphoneDenied, noInput, notRecording, emptyRecording, unexpectedLanguage

    var errorDescription: String? {
        switch self {
        case .busy: "Recording in progress / 已有录音正在进行"
        case .deviceChanged: "Audio device changed. Please record again. / 音频设备发生变化，请重新录音。"
        case .microphoneDenied: "Microphone permission is required"
        case .noInput: "No microphone is available"
        case .notRecording: "No recording is in progress"
        case .unexpectedLanguage: "Transcription language mismatch"
        case .emptyRecording: "No sound was recorded"
        }
    }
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

    private let options: AdvancedVoice
    private var attenuation: VoiceAudio.Attenuation?
    private(set) var fallback = false
    private let engine = AVAudioEngine()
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
    var level: Double { sink?.level ?? 0 }
    var canRetry: Bool { pendingAudio != nil }

    init(_ configuration: AppConfiguration, metering:Bool = false, gateway: CloudModelGateway = CloudModelGateway()) {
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
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw VoiceTranscriptionError.microphoneDenied
        }
        try Task.checkCancellation()
        guard Self.recording == nil else { throw VoiceTranscriptionError.busy }
        let input = engine.inputNode
        fallback = !VoiceAudio.select(options.microphone,input:input)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceTranscriptionError.noInput }
        do {
            let capture = try AudioCaptureSink(format:format)
            Self.recording = self
            sink = capture
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                capture.append(buffer)
            }
            if options.sound { NSSound(named:"Pop")?.play() }
            if options.duck { attenuation = VoiceAudio.Attenuation.start() }
            engine.prepare()
            try engine.start()
            deviceObserver = NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,
                object:engine,queue:.main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.sink != nil else { return }
                    self.interrupted = true
                    self.cancel()
                    self.onInterruption?()
                }
            }
        } catch {
            cancel()
            throw error
        }
    }

    private func endCapture(discard:Bool) throws {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver); self.deviceObserver = nil }
        attenuation?.restore(); attenuation = nil
        guard let capture = sink else { return }
        sink = nil
        if Self.recording === self { Self.recording = nil }
        let running = engine.isRunning
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if options.sound { NSSound(named:"Tink")?.play() }
        if discard { return }
        guard running else { throw VoiceTranscriptionError.deviceChanged }
        pendingAudio = try capture.close()
    }

    func finish() async throws -> VoiceTranscript {
        try Task.checkCancellation()
        guard !interrupted else { throw VoiceTranscriptionError.deviceChanged }
        guard !metering else { cancel(); throw VoiceTranscriptionError.notRecording }
        try endCapture(discard:false)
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
        try? endCapture(discard:true)
        pendingAudio = nil
    }
}
