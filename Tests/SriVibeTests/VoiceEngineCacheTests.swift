import AVFoundation
import Testing
@testable import SriVibe

private let route = VoiceEngineKey(microphone: "", processing: true, duck: true,
                                   input: 10, output: 12, sampleRate: 48000)
private final class StubEngine: Sendable {}

@Test func voiceEngineReusesOnlyMatchingRoutes() {
    let cache = VoiceEngineCache<StubEngine>()
    let hardware = StubEngine()
    cache.preload(key: { route }, make: { hardware })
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
    cache.preload(key: { route }, make: { fixture })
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
