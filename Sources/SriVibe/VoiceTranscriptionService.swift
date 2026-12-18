import AVFoundation
import Foundation
import SriVibeCore

enum VoiceTranscriptionError: LocalizedError {
    case microphoneDenied, noInput, notRecording, emptyRecording

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Microphone permission is required"
        case .noInput: "No microphone is available"
        case .notRecording: "No recording is in progress"
        case .emptyRecording: "No sound was recorded"
        }
    }
}

// The tap and main actor share this sink. Finalize the WAV before uploading
// even if AVAudioEngine has not released its tap closure yet.
private final class AudioCaptureSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var failure: Error?
    private var hasSound = false
    private var recent = 0.0
    var level: Double { lock.withLock { recent } }

    init(url: URL, format: AVAudioFormat) throws {
        file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        var peak: Float = 0
        var sum = 0.0
        let count = Int(buffer.frameLength)
        for index in 0..<count {
            let sample = channel[index]
            peak = max(peak, abs(sample))
            sum += Double(sample * sample)
        }
        lock.withLock {
            guard let file, failure == nil else { return }
            recent = min(1, sqrt(sum / Double(max(1, count))) * 16)
            hasSound = hasSound || peak > 0.0001
            do { try file.write(from: buffer) } catch { failure = error }
        }
    }

    func close() throws {
        try lock.withLock {
            file = nil
            if let failure { throw failure }
            guard hasSound else { throw VoiceTranscriptionError.emptyRecording }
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

    private let engine = AVAudioEngine()
    private let gateway: CloudModelGateway
    private let provider: CloudProvider
    private let cloud: CloudProviderConfiguration
    private let language: String?
    private let keywords: [String]
    private var fileURL: URL?
    private var sink: AudioCaptureSink?
    private var pendingAudio: Data?
    var level: Double { sink?.level ?? 0 }
    var canRetry: Bool { pendingAudio != nil }

    init(_ configuration: AppConfiguration, gateway: CloudModelGateway = CloudModelGateway()) {
        self.gateway = gateway
        provider = configuration.cloudTranscriptionProvider ?? .openAI
        cloud = configuration.cloudProviders?[provider] ?? CloudProviderConfiguration()
        language = configuration.speechRecognitionLanguage?.languageCode
        keywords = configuration.smartVoice?.terms.map(\.term) ?? []
    }

    func start() async throws {
        try Task.checkCancellation()
        guard sink == nil else { return }
        guard provider.supportsTranscription, cloud.isReadyForTranscription else {
            throw CloudModelError.notConfigured(provider)
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw VoiceTranscriptionError.microphoneDenied
        }
        try Task.checkCancellation()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceTranscriptionError.noInput }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Keymote-\(UUID().uuidString).wav")
        fileURL = url
        do {
            let capture = try AudioCaptureSink(url: url, format: format)
            sink = capture
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                capture.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            cancel()
            throw error
        }
    }

    private func endCapture() throws {
        guard let capture = sink else { return }
        sink = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try capture.close()
    }

    private func discardFile() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }

    func finish() async throws -> VoiceTranscript {
        try Task.checkCancellation()
        if let url = fileURL {
            defer { discardFile() }
            try endCapture()
            pendingAudio = try Data(contentsOf: url)
        }
        guard let audio = pendingAudio else { throw VoiceTranscriptionError.notRecording }
        let transcript = try await gateway.transcribe(audio: audio, provider: provider, configuration: cloud,
                                                       languageCode: language, keywords: keywords)
        pendingAudio = nil
        return VoiceTranscript(text: transcript.text)
    }

    func cancel() {
        try? endCapture()
        discardFile()
        pendingAudio = nil
    }
}
