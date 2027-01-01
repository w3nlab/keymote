import SriVibeCore
import AVFoundation
import CoreAudio
import Testing
@testable import SriVibe

private let route = VoiceEngineKey(microphone: "", processing: false, duck: true,
                                   input: 10, output: 12, sampleRate: 48000)
private final class StubEngine: Sendable {}

@Test func bluetoothMicrophonesStartStandardWithoutChangingVoiceDetection() throws {
    for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE] {
        for microphone in ["", "pinned-headset"] {
            var options = AdvancedVoice()
            options.microphone = microphone
            let key = VoiceEngineKey(microphone: options.microphone, processing: options.usesLocalVoiceProcessing,
                                     duck: false, input: 10, output: 12, sampleRate: 24000,
                                     inputTransport: transport)
            #expect(key.bluetoothInput && !key.processing && !key.reusable)
            #expect(key.microphone == microphone && key.input == 10)
            var attempts = [Bool]()
            _ = try VoiceTranscriptionService.startWithFallback(enabled: key.processing) { attempts.append($0) }
            #expect(attempts == [false])
            #expect(options.usesLocalVoiceProcessing)
        }
    }
}

@Test func microphoneChangesReevaluateProcessingAndInvalidateCachedHeadsets() {
    func key(_ transport: UInt32?, enabled: Bool = true) -> VoiceEngineKey {
        VoiceEngineKey(microphone: "", processing: enabled, duck: false, input: 10,
                       output: 12, sampleRate: 48000, inputTransport: transport)
    }
    let headset = key(kAudioDeviceTransportTypeBluetooth)
    let cache = VoiceEngineCache<StubEngine>()
    let first = cache.take(headset) { StubEngine() }
    cache.put(first)
    let second = cache.take(headset) { StubEngine() }
    #expect(!second.reused && second.hardware !== first.hardware)
    cache.put(second)
    for transport in [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, nil] {
        let normal = key(transport)
        #expect(normal.processing && !normal.bluetoothInput)
        let off = key(transport, enabled: false)
        #expect(!off.processing && !off.bluetoothInput && off.reusable)
        #expect(off != headset)
        #expect(!cache.take(off) { StubEngine() }.reused)
    }
}

@Test func bluetoothReadinessRequiresNewFramesButNotSpeech() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
    let sink = try AudioCaptureSink(format: format)
    let old = try sink.attach(format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
    buffer.frameLength = 240
    buffer.floatChannelData![0].update(repeating: 0, count: 240)
    sink.append(buffer, tap: old)
    try await sink.waitForFrames(timeout: .zero) { true }
    let originalTime = try #require(sink.firstBufferTime)
    let current = try sink.attach(format)
    sink.append(buffer, tap: old)
    buffer.frameLength = 0
    sink.append(buffer, tap: current)
    await #expect(throws: VoiceTranscriptionError.noInput) {
        try await sink.waitForFrames(timeout: .zero) { true }
    }
    await #expect(throws: VoiceTranscriptionError.deviceChanged) {
        try await sink.waitForFrames { false }
    }
    let cancelled = Task { try await sink.waitForFrames { true } }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    buffer.frameLength = 240
    sink.append(buffer, tap: current)
    try await sink.waitForFrames(timeout: .zero) { true }
    #expect(sink.firstBufferTime == originalTime)
    #expect(throws: VoiceTranscriptionError.emptyRecording) { try sink.close() }
}

@Test func inputWithoutFramesRetriesAndKeepsTheFirstValidBuffer() async throws {
    var options = AdvancedVoice()
    options.microphone = "headset"
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
    let sink = try AudioCaptureSink(format: format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
    buffer.frameLength = 240
    buffer.floatChannelData![0].update(repeating: 0.1, count: 240)
    var attempts = [String]()
    try await VoiceTranscriptionService.retryInput(options) { selected, index in
        attempts.append(selected.microphone)
        let tap = try sink.attach(format)
        if index == 1 { sink.append(buffer, tap: tap) }
        try await sink.waitForFrames(timeout: .milliseconds(15)) { true }
    }
    #expect(attempts == ["headset", "headset"])
    #expect(try sink.close().count == 44 + 240 * 2)
}

@Test func voiceEngineReusesOnlyMatchingRoutes() {
    let cache = VoiceEngineCache<StubEngine>()
    let hardware = StubEngine()
    let first = cache.take(route) { hardware }
    #expect(!first.reused && first.hardware === hardware)
    cache.put(first)
    let second = cache.take(route) { StubEngine() }
    #expect(second.hardware === hardware)
    cache.put(second)
    let fresh = cache.take(route, fresh: true) { StubEngine() }
    #expect(!fresh.reused && fresh.hardware !== hardware)
    for change in [
        VoiceEngineKey(microphone: "fixed", processing: false, duck: true, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: true, duck: true, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: false, duck: false, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: false, duck: true, input: 11, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: false, duck: true, input: 10, output: 13, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: false, duck: true, input: 10, output: 12, sampleRate: 16000)
    ] {
        let current = cache.take(route) { StubEngine() }
        cache.put(current)
        let replacement = cache.take(change) { StubEngine() }
        #expect(!replacement.reused && replacement.hardware !== current.hardware)
    }
}

@Test func staleEngineCannotReplaceActiveOrInvalidatedEngine() {
    let cache = VoiceEngineCache<StubEngine>()
    let old = cache.take(route) { StubEngine() }
    let current = cache.take(route) { StubEngine() }
    cache.put(current)
    cache.put(old)
    let next = cache.take(route) { StubEngine() }
    #expect(next.hardware === current.hardware)
    cache.clear()
    cache.put(next)
    #expect(!cache.take(route) { StubEngine() }.reused)
}

private final class OfflineEngine: @unchecked Sendable {
    let engine = AVAudioEngine()
    init() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        _ = engine.mainMixerNode
    }
}

@Test func offlineEngineCanStopAndRestartWithFreshTaps() throws {
    let cache = VoiceEngineCache<OfflineEngine>()
    let fixture = try OfflineEngine()
    for index in 0..<5 {
        let lease = cache.take(route) { fixture }
        #expect(lease.reused == (index > 0))
        let engine = lease.hardware.engine
        #expect(!engine.isRunning && engine.isInManualRenderingMode)
        let format = engine.manualRenderingFormat
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable _, _ in }
        engine.prepare()
        try engine.start()
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        #expect(try engine.renderOffline(1024, to: samples) == .success)
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.stop()
        #expect(!engine.isRunning)
        cache.put(lease)
    }
}

@Test func switchingMicrophonesKeepsOneTimelineAndIgnoresRetiredTaps() throws {
    let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let first = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 480))
    let second = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 160))
    first.frameLength = 480
    second.frameLength = 160
    for i in 0..<480 { first.floatChannelData![0][i] = 1 }
    for i in 0..<160 { second.floatChannelData![0][i] = -1 }
    let sink = try AudioCaptureSink(format: stereo)
    let old = try sink.attach(stereo)
    sink.append(first, tap: old)
    let began = sink.firstBufferTime
    sink.append(second, tap: old)
    let current = try sink.attach(mono)
    sink.append(first, tap: old)
    sink.append(second, tap: current)
    let wav = try sink.close()
    #expect(sink.firstBufferTime == began)
    #expect(wav.count == 44 + 960 * 2)
    #expect(wav[44] == 255 && wav[45] == 127)
    #expect(wav.suffix(2) == Data([1, 128]))
    #expect(throws: CancellationError.self) { try sink.attach(stereo) }
}

@Test func inputRetryRebuildsThenUsesDefaultWithoutChangingPreference() async throws {
    var options = SriVibeCore.AdvancedVoice()
    options.microphone = "preferred"
    var attempts: [String] = []
    let result = try await VoiceTranscriptionService.retryInput(options) { selected, index in
        attempts.append(selected.microphone)
        guard index == 2 else { throw VoiceTranscriptionError.deviceChanged }
        return selected.microphone
    }
    #expect(result.isEmpty && options.microphone == "preferred")
    #expect(attempts == ["preferred", "preferred", ""])
    do {
        let _: Bool = try await VoiceTranscriptionService.retryInput(options) { _, index in
            #expect(index == 0)
            throw CancellationError()
        }
        Issue.record("Cancelled startup unexpectedly succeeded")
    } catch is CancellationError {}
}

@Test @MainActor func stoppingDuringFormatChangeRetainsCapturedSpeech() throws {
    let original = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let replacement = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
    let sink = try AudioCaptureSink(format: original)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: original, frameCapacity: 32))
    buffer.frameLength = 32
    for i in 0..<32 { buffer.floatChannelData![0][i] = 0.25 }
    sink.append(buffer)
    sink.append(try #require(AVAudioPCMBuffer(pcmFormat: replacement, frameCapacity: 32)))
    let service = VoiceTranscriptionService(.init())
    try service.finalizeRecording(sink)
    #expect(service.canRetry)
    #expect(throws: CancellationError.self) { try sink.attach(replacement) }
    service.cancel()
    #expect(!service.canRetry)
}

@Test func voiceProcessingHardwareNeverRemainsInIdleCache() {
    for duck in [true, false] {
        let cache = VoiceEngineCache<StubEngine>()
        let enhanced = VoiceEngineKey(microphone: "", processing: true, duck: duck,
                                      input: 10, output: 12, sampleRate: 48000)
        weak var released: StubEngine?
        do {
            let input = cache.take(enhanced) { StubEngine() }
            released = input.hardware
            cache.put(input)
        }
        let next = cache.take(enhanced) { StubEngine() }
        #expect(!next.reused)
        #expect(released == nil)
    }
}

@Test func headsetProfileChangeKeepsTheSameInputOnly() {
    func headset(_ id: AudioDeviceID, _ rate: Double) -> VoiceEngineKey {
        VoiceEngineKey(microphone: "", processing: false, duck: false, input: id, output: 12,
                       sampleRate: rate, inputTransport: kAudioDeviceTransportTypeBluetooth)
    }
    let initial = headset(10, 48000)
    #expect(initial.acceptsInput(headset(10, 24000)))
    #expect(!initial.acceptsInput(headset(11, 24000)))
    #expect(!initial.acceptsInput(route))
    #expect(!route.acceptsInput(.init(microphone: "", processing: false, duck: true,
                                     input: 10, output: 12, sampleRate: 24000)))
}

@Test func secondHeadsetRecordingWaitsForPreferredInput() async throws {
    var options = AdvancedVoice()
    options.microphone = "headset"
    for session in 0...1 {
        var attempts = [String]()
        try await VoiceTranscriptionService.retryInput(options, bluetooth: true) { selected, index in
            attempts.append(selected.microphone)
            if session == 1 && index < 2 { throw VoiceTranscriptionError.deviceChanged }
        }
        #expect(attempts == Array(repeating: "headset", count: session == 0 ? 1 : 3))
    }
}
