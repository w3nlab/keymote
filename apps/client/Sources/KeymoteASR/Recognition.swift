import Foundation
import AVFoundation
import Metal

public struct RecognitionRequest: Sendable {
    public let audio: Data
    public let language: String?
    public let keywords: [String]
    public init(audio: Data, language: String?, keywords: [String] = []) {
        self.audio = audio
        self.language = language
        self.keywords = keywords
    }
}

public enum ChineseTranscript {
    // Leave literal code and URLs intact. Only transform Han runs, never Latin text.
    private static let tokens = try! NSRegularExpression(
        pattern: #"(?is)\x60{3}.*?\x60{3}|\x60[^\x60]*\x60|(?:https?://|www\.)[^\s，。！？]+|(\p{sc=Han}+)"#)

    public static func simplified(_ text: String) -> String {
        guard !text.utf8.allSatisfy({ $0 < 128 }),
              text.range(of: #"[\p{sc=Hira}\p{sc=Kana}\p{sc=Hang}]"#, options: .regularExpression) == nil else { return text }
        let result = NSMutableString(string: text)
        for match in tokens.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let range = match.range(at: 1)
            guard range.location != NSNotFound else { continue }
            let run = result.substring(with: range)
            if let converted = run.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false), converted != run {
                result.replaceCharacters(in: range, with: converted)
            }
        }
        return result as String
    }
}

public struct RecognitionResult: Sendable {
    public let text: String
    public let device: String
    public let load: Double
    public let warmup: Double
    public let inference: Double
    public init(text: String, device: String, load: Double = 0, warmup: Double = 0, inference: Double = 0) {
        self.text = ChineseTranscript.simplified(text)
        self.device = device
        self.load = load
        self.warmup = warmup
        self.inference = inference
    }
}

public protocol RecognitionEngine: Sendable {
    func validateReadiness() throws
    func transcribe(_ request: RecognitionRequest) async throws -> RecognitionResult
}

public enum AudioConverter {
    // Use the same decoder for recorded WAV and imported audio.
    public static func pcm(_ data: Data) throws -> Data {
        let bytes = data as NSData
        defer { withExtendedLifetime(bytes) {} }
        var file: AudioFileID?
        let status = AudioFileOpenWithCallbacks(Unmanaged.passUnretained(bytes).toOpaque(), { ctx,offset,count,dest,actual in
            let source = Unmanaged<NSData>.fromOpaque(ctx).takeUnretainedValue()
            guard offset >= 0, offset <= source.length else { return kAudioFilePositionError }
            let n = min(Int(count), source.length - Int(offset))
            source.getBytes(dest, range:NSRange(location:Int(offset), length:n))
            actual.pointee = UInt32(n)
            return noErr
        },nil,{ ctx in
            Int64(Unmanaged<NSData>.fromOpaque(ctx).takeUnretainedValue().length)
        },nil,0,&file)
        guard status == noErr, let file else { throw ASRError.audio }
        defer { AudioFileClose(file) }
        var handle: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file,false,&handle) == noErr, let handle else { throw ASRError.audio }
        defer { ExtAudioFileDispose(handle) }
        var format = AudioStreamBasicDescription(mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout.size(ofValue: format)), &format) == noErr else { throw ASRError.audio }
        var result = Data()
        var buffer = Data(count: 32768)
        while true {
            try Task.checkCancellation()
            var frames: UInt32 = 8192
            let status = buffer.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                return ExtAudioFileRead(handle, &frames, &list)
            }
            guard status == noErr, result.count < 512*1024*1024 else { throw ASRError.audio }
            if frames == 0 { break }
            result.append(buffer.prefix(Int(frames) * 4))
        }
        guard !result.isEmpty else { throw ASRError.audio }
        return result
    }
}

public struct LocalRecognizer: RecognitionEngine {
    public let settings: RecognitionSettings
    public init(_ settings: RecognitionSettings) { self.settings = settings }
    public func validateReadiness() throws {
        guard ModelStore.shared.installed(settings.model) else { throw ASRError.missing }
        guard RuntimeManager.available(settings.model) else { throw ASRError.runtime }
    }
    public func transcribe(_ request: RecognitionRequest) async throws -> RecognitionResult {
        try validateReadiness()
        return try await RuntimeManager.shared.run(settings, language: request.language,
            pcm: AudioConverter.pcm(request.audio), keywords: request.keywords)
    }
}

private final class Worker: Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let settings: RecognitionSettings
    let language: String
    let gpu: Bool
    var device: String { gpu ? "Metal" : "CPU" }

    init(_ settings: RecognitionSettings, language: String, gpu: Bool) {
        self.settings = settings
        self.language = language
        self.gpu = gpu
    }

    func start(store: ModelStore, helpers: URL) throws {
        let model = settings.model
        process.executableURL = helpers.appending(path: "asr-" + model.helper)
        let paths = model.files.map { store.directory(model).appending(path: $0.name).path }
        process.arguments = [paths[0], paths.count > 1 ? paths[1] : "", gpu ? "gpu" : "cpu", language, settings.beam == 1 ? "1" : "4"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try Task.checkCancellation()
        guard try receive() == "ready" else { throw ASRError.failed }
    }

    func stop() { if process.isRunning { process.terminate() } }
    deinit { stop() }

    private func read(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let next = try output.fileHandleForReading.read(upToCount: count - data.count), !next.isEmpty else { throw ASRError.failed }
            data.append(next)
        }
        return data
    }
    private func receive() throws -> String {
        let length = try read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard length <= 16_777_216 else { throw ASRError.failed }
        return String(decoding: try read(Int(length)), as: UTF8.self)
    }
    func infer(_ pcm: Data, _ prompt: String) throws -> String {
        for part in [pcm, Data(prompt.utf8)] {
            let header = withUnsafeBytes(of: UInt32(part.count)) { Data($0) }
            try input.fileHandleForWriting.write(contentsOf: header)
            if !part.isEmpty { try input.fileHandleForWriting.write(contentsOf: part) }
        }
        return try receive()
    }
}

// Blocking pipe I/O stays off the main actor and Swift cooperative thread pool.
public actor RuntimeManager {
    public static let shared = RuntimeManager()
    private let queue = DispatchSerialQueue(label: "Keymote.ASR")
    nonisolated public var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let store: ModelStore
    private let helpers: URL
    private var worker: Worker?
    private var idle: Task<Void,Never>?
    private var pressure: DispatchSourceMemoryPressure?
    private var failedGPU: Set<ASRModel> = []
    public static var bundledHelpers: URL {
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app" {
            return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: ".build/asr/Helpers")
        }
        #endif
        return Bundle.main.bundleURL.appending(path: "Contents/Helpers")
    }
    public static func available(_ model: ASRModel) -> Bool {
        FileManager.default.isExecutableFile(atPath: bundledHelpers.appending(path: "asr-" + model.helper).path)
    }
    public init(store: ModelStore = .shared, helpers: URL = bundledHelpers) {
        self.store = store
        self.helpers = helpers
    }
    public func unload(resetGPU: Bool = false) {
        idle?.cancel()
        worker?.stop()
        worker = nil
        if resetGPU { failedGPU.removeAll() }
    }
    private func scheduleRelease() {
        if pressure == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning,.critical])
            source.setEventHandler { [weak self] in Task { await self?.unload() } }
            source.resume()
            pressure = source
        }
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1800)) } catch { return }
            await self?.unload()
        }
    }

    public func run(_ settings: RecognitionSettings, language: String?, pcm: Data? = nil, keywords: [String] = []) async throws -> RecognitionResult {
        let model = settings.model
        guard store.installed(model) else { throw ASRError.missing }
        let lang = model.language(language)
        let gpu = settings.metal && model.supportsMetal && !failedGPU.contains(model) && MTLCreateSystemDefaultDevice() != nil
        for useGPU in gpu ? [true,false] : [false] {
            try Task.checkCancellation()
            if worker?.settings != settings || worker?.language != lang || worker?.gpu != useGPU || worker?.process.isRunning != true {
                unload()
            }
            let session = worker ?? Worker(settings, language: lang, gpu: useGPU)
            do {
                return try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    var load = 0.0, warm = 0.0
                    if worker == nil {
                        let t = ProcessInfo.processInfo.systemUptime
                        try session.start(store: store, helpers: helpers)
                        let w = ProcessInfo.processInfo.systemUptime
                        load = w - t
                        _ = try session.infer(Data(count: 32000), "")
                        warm = ProcessInfo.processInfo.systemUptime - w
                        worker = session
                    }
                    try Task.checkCancellation()
                    let prompt = model.supportsMetal ? String(keywords.prefix(50).joined(separator: ", ").prefix(512)) : ""
                    let start = ProcessInfo.processInfo.systemUptime
                    let text = try pcm.map { try session.infer($0,prompt) } ?? ""
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    try Task.checkCancellation()
                    scheduleRelease()
                    return RecognitionResult(text: text, device: session.device, load: load, warmup: warm, inference: elapsed)
                } onCancel: { session.stop() }
            } catch {
                session.stop()
                unload()
                try Task.checkCancellation()
                if !useGPU { throw error }
                failedGPU.insert(model)
            }
        }
        throw ASRError.failed
    }
}
