import SriVibeCore
import AVFoundation
import Testing
@testable import SriVibe

private let route = VoiceEngineKey(microphone: "", processing: true, duck: true,
                                   input: 10, output: 12, sampleRate: 48000)
private final class StubEngine: Sendable {}

@Test func voiceEngineReusesOnlyMatchingRoutes() {
    let cache = VoiceEngineCache<StubEngine>()
    let hardware = StubEngine()
    cache.preload(key: { route }, make: { _ in hardware })
    let first = cache.take(route) { StubEngine() }
    #expect(first.reused && first.hardware === hardware)
    cache.put(first)
    let second = cache.take(route) { StubEngine() }
    #expect(second.hardware === hardware)
    cache.put(second)
    let fresh = cache.take(route, fresh: true) { StubEngine() }
    #expect(!fresh.reused && fresh.hardware !== hardware)
    for change in [
        VoiceEngineKey(microphone: "fixed", processing: true, duck: true, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: false, duck: true, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: true, duck: false, input: 10, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: true, duck: true, input: 11, output: 12, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: true, duck: true, input: 10, output: 13, sampleRate: 48000),
        VoiceEngineKey(microphone: "", processing: true, duck: true, input: 10, output: 12, sampleRate: 16000)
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
    cache.preload(key: { route }, make: { _ in fixture })
    for _ in 0..<5 {
        let lease = cache.take(route) { fixture }
        #expect(lease.reused)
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

@Test func deviceNotificationsOnlyRefreshChangedIdleRoutes() {
    let cache = VoiceEngineCache<StubEngine>()
    let initial = StubEngine()
    cache.preload(key: { route }) { _ in initial }
    for _ in 0..<50 {
        cache.preload(refreshIdleOnly: true, key: { route }) { _ in
            Issue.record("Unchanged device list notification rebuilt the engine")
            return StubEngine()
        }
    }
    let active = cache.take(route) { StubEngine() }
    #expect(active.hardware === initial)
    cache.preload(refreshIdleOnly: true, key: { route }) { _ in
        Issue.record("Notification created an engine during warmup")
        return StubEngine()
    }
    cache.put(active)
    let changed = VoiceEngineKey(microphone: "", processing: true, duck: true,
                                 input: 21, output: route.output, sampleRate: 44100)
    let replacement = StubEngine()
    cache.preload(refreshIdleOnly: true, key: { changed }) { _ in replacement }
    let next = cache.take(changed) { StubEngine() }
    #expect(next.reused && next.hardware === replacement)
}
