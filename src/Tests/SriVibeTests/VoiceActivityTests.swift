import AVFoundation
import SriVibeCore
import Testing
@testable import SriVibe

@Test func legacyAudioPreferencesEnableProcessingAndRespectOptOut() throws {
    let decoder = JSONDecoder(), encoder = JSONEncoder()
    var old = try decoder.decode(AdvancedVoice.self, from: encoder.encode(AdvancedVoice()))
    #expect(old.localVoiceProcessing == nil && old.usesLocalVoiceProcessing)
    old.localVoiceProcessing = false
    let restored = try decoder.decode(AdvancedVoice.self, from: encoder.encode(old))
    #expect(!restored.usesLocalVoiceProcessing)
}

@Test @MainActor func processingFallbackRetriesOnlyOnSetupFailure() throws {
    var attempts = [Bool]()
    let active = try VoiceTranscriptionService.startWithFallback(enabled: true) { enhanced in
        attempts.append(enhanced)
        if enhanced { throw VoiceTranscriptionError.noInput }
    }
    #expect(!active && attempts == [true, false])
    attempts.removeAll()
    let disabled = try VoiceTranscriptionService.startWithFallback(enabled: false) { attempts.append($0) }
    #expect(!disabled && attempts == [false])
    attempts.removeAll()
    #expect(throws: CancellationError.self) {
        try VoiceTranscriptionService.startWithFallback(enabled: true) {
            attempts.append($0)
            throw CancellationError()
        }
    }
    #expect(attempts == [true])
}

func recording(rate: Int, count: Int, sample: (Int) -> Float) throws -> Data {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData?[0])
    for i in 0..<count { channel[i] = sample(i) }
    let sink = try AudioCaptureSink(format: format)
    sink.append(buffer)
    return try sink.close()
}

private func chord(_ i: Int, rate: Int) -> Float {
    let t = Double(i) * 2 * Double.pi / Double(rate)
    return Float(sin(t * 220) + sin(t * 329.63) + sin(t * 440)) * 0.02
}

@Test func noUploadForSilenceAndTonalBackground() async throws {
    #expect(throws: VoiceTranscriptionError.emptyRecording) {
        try recording(rate: 48000, count: 48000) { _ in 0 }
    }
    for rate in [16000, 44100, 48000] {
        let audio = try recording(rate: rate, count: rate * 3) { chord($0, rate: rate) }
        let result = try await VoiceActivity.detect(audio)
        #expect(result == .background)
    }
    let short = try recording(rate: 16000, count: 3200) { chord($0, rate: 16000) }
    #expect(try await VoiceActivity.detect(short) == .uncertain)
    #expect(try await VoiceActivity.detect(Data()) == .uncertain)
}

@Test func quietAndMixedSyntheticSpeechPassLocalGate() async throws {
    // Local macOS synthesis only. Never read the microphone or contact a provider.
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: file) }
    try await VoiceModelCheck.sample().write(to: file)
    let audio = try AVAudioFile(forReading: file)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
    try audio.read(into: buffer)
    let samples = try #require(buffer.floatChannelData?[0])
    let rate = Int(audio.processingFormat.sampleRate)
    let quiet = try recording(rate: rate, count: Int(buffer.frameLength)) { samples[$0] * 0.01 }
    let mixed = try recording(rate: rate, count: Int(buffer.frameLength)) { samples[$0] + chord($0, rate: rate) }
    #expect(try await VoiceActivity.detect(quiet) == .speech)
    #expect(try await VoiceActivity.detect(mixed) == .speech)
    #expect(try await VoiceActivity.verifiedLocalText("嗯。", audio: quiet) == "嗯。")
    let lateSpeech = try recording(rate: rate, count: Int(buffer.frameLength) + rate) { i in
        i < rate ? (i == rate / 10 ? 0.08 : 0) : samples[i - rate]
    }
    #expect(try await VoiceActivity.detect(lateSpeech) == .speech)
    #expect(try await VoiceActivity.verifiedLocalText("嗯。OK，再试一下。", audio: lateSpeech) == "OK，再试一下。")
    #expect(try await VoiceActivity.verifiedLocalText("嗯。", audio: lateSpeech) == "嗯。")
}

@Test func startupClickCannotSupplyAnUnspokenFiller() async throws {
    for rate in [16000, 24000, 48000] {
        let clip = try recording(rate: rate, count: rate / 3) { $0 == rate / 10 ? 0.1 : 0 }
        #expect(try await VoiceActivity.detect(clip) == .uncertain)
        for text in ["嗯", " 嗯。\n", "嗯，嗯。", "。"] {
            #expect(try await VoiceActivity.verifiedLocalText(text, audio: clip) == nil)
        }
        #expect(try await VoiceActivity.verifiedLocalText("嗯，开始", audio: clip) == "开始")
        #expect(try await VoiceActivity.verifiedLocalText("嗯，开始", audio: clip, includesStart: false) == "嗯，开始")
    }
}

@Test func startupCheckLeavesOtherShortAnswersQuotesAndInteriorWordsAlone() async throws {
    let clip = try recording(rate: 24000, count: 7200) { $0 == 120 ? 0.05 : 0 }
    for text in ["好。", "是", "OK", "嗯哼", "嗯这个字怎么写？", "“嗯。”", "他说了一声嗯。", "代码里写 `嗯`。"] {
        #expect(try await VoiceActivity.verifiedLocalText(text, audio: clip) == text)
    }
    #expect(try await VoiceActivity.verifiedLocalText("嗯。", audio: Data()) == "嗯。")
}

@Test @MainActor func localBackgroundIsDiscardedBeforeGatewayOrRetry() async throws {
    var config = AppConfiguration()
    config.cloudTranscriptionProvider = .openAI
    config.cloudProviders = [.openAI: .init(isEnabled: true, encryptedAPIKey: "mock", transcriptionModel: "test")]
    let gateway = CloudModelGateway(decrypt: { _ in
        Issue.record("Non-speech must never reach the cloud gateway")
        throw CloudModelError.invalidResponse
    })
    let service = VoiceTranscriptionService(config, gateway: gateway)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let capture = try AudioCaptureSink(format: format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96000))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData?[0])
    for i in 0..<Int(buffer.frameLength) { channel[i] = chord(i, rate: 48000) }
    capture.append(buffer)
    try service.finalizeRecording(capture)
    do {
        _ = try await service.finish()
        Issue.record("Expected the local no-speech path")
    } catch VoiceTranscriptionError.emptyRecording {
        #expect(!service.canRetry)
    }
}

private func pauseFixture(_ rate: Int, _ gaps: [Int], floor: Float = 0) throws -> Data {
    // Distinct positive/negative speech stand-ins between the specified gaps.
    let burst = rate / 10
    let count = gaps.reduce(0, +) + burst * (gaps.count - 1)
    var boundary = gaps[0], index = 0
    return try recording(rate: rate, count: count) { frame in
        if frame < boundary { return floor }
        if frame < boundary + burst { return index.isMultiple(of: 2) ? 0.3 : -0.25 }
        index += 1
        boundary += burst + gaps[index]
        return floor
    }
}

@Test(arguments: [16000, 44100, 48000])
func compressOnlyStrictlyOverFiveSeconds(rate: Int) async throws {
    let five = rate * 5
    let unchanged = try pauseFixture(rate, [five, five - 1, five, five])
    #expect(try await VoiceActivity.compressPauses(unchanged) == unchanged)
    let longer = try pauseFixture(rate, [0, five + 1, 0])
    let expected = try pauseFixture(rate, [0, rate, 0])
    #expect(try await VoiceActivity.compressPauses(longer) == expected)
}

@Test func longPausesKeepSpeechAndShortPausesByteExact() async throws {
    let rate = 16000
    let raw = try pauseFixture(rate, [6, 5, 30, 1, 8, 7].map { $0 * rate }, floor: 0.0002)
    let expected = try pauseFixture(rate, [4800, 80000, 16000, 16000, 16000, 4800], floor: 0.0002)
    let result = try await VoiceActivity.compressPauses(raw)
    #expect(result == expected)
    #expect(try await VoiceActivity.compressPauses(result) == result)
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: file) }
    try result.write(to: file)
    let audio = try AVAudioFile(forReading: file)
    #expect(audio.length == (expected.count - 44) / 2)
    #expect(audio.fileFormat.sampleRate == Double(rate))
}

@Test func separateGapsAndLowSpeechAreNotMerged() async throws {
    let rate = 16000
    let raw = try recording(rate: rate, count: rate * 9) { frame in
        (frame == 0 || frame == rate * 9 - 1) ? -1 : (frame == rate * 4 ? 0.002 : 0)
    }
    #expect(try await VoiceActivity.compressPauses(raw) == raw)
    let unknown = Data(repeating: 0, count: rate * 12)
    #expect(try await VoiceActivity.compressPauses(unknown) == unknown)
}

@Test func earlyAudioSurvivesContextSetupAndPauseCompression() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let sink = try AudioCaptureSink(format: format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
    buffer.frameLength = 1600
    let samples = try #require(buffer.floatChannelData?[0])
    #expect(sink.firstBufferTime == nil)
    for i in 0..<1600 { samples[i] = 0.5 }
    sink.append(buffer)
    let first = try #require(sink.firstBufferTime)
    for i in 0..<1600 { samples[i] = 0 }
    for _ in 0..<60 { sink.append(buffer) }
    for i in 0..<1600 { samples[i] = -0.5 }
    sink.append(buffer)
    #expect(sink.firstBufferTime == first)
    let wav = try await VoiceActivity.compressPauses(sink.close())
    let total = 44 + 2 * (1600 + 16000 + 1600)
    #expect(wav.count == total)
    let prefix = Data(Array(repeating: [UInt8(255), 63], count: 1600).joined())
    #expect(wav[44..<3244] == prefix)
}

@Test func previewUsesRecentAudioWithoutConsumingRecording() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData?[0])
    let sink = try AudioCaptureSink(format: format)
    for second in 1...8 {
        for index in 0..<16000 { channel[index] = Float(second) / 10 }
        sink.append(buffer)
        if second == 1 || second == 6 {
            let clip = try #require(sink.previewAudio())
            #expect(clip.includesStart)
            #expect(clip.wav.count == 44 + second * 32000)
        }
    }
    let draft = try #require(sink.previewAudio())
    #expect(!draft.includesStart)
    #expect(draft.wav.count == 44 + 6 * 32000)
    #expect(sink.previewAudio() == nil)
    let final = try sink.close()
    #expect(final.count == 44 + 8 * 32000)
    #expect(draft.wav.dropFirst(44) == final.suffix(6 * 32000))
    #expect(sink.previewAudio() == nil)
}

@Test func environmentChoicePersistsAndRespectsProcessingSwitch() throws {
    var prefs = AdvancedVoice()
    #expect(prefs.environment == .automatic)
    prefs.recordingEnvironment = .rail
    let data = try JSONEncoder().encode(prefs)
    var restored = try JSONDecoder().decode(AdvancedVoice.self, from: data)
    #expect(restored.environment == .rail)
    restored.localVoiceProcessing = false
    #expect(restored.environment == .standard)
    restored.localVoiceProcessing = true
    #expect(restored.environment == .rail)
}

@Test func environmentNeedsRepeatedUnambiguousEvidence() {
    var votes = EnvironmentVotes()
    votes.addWindow { ["train": 0.9, "rail_transport": 0.88][$0] ?? 0 }
    #expect(votes.match == .standard)
    votes.addWindow { $0 == "subway_metro" ? 0.8 : 0 }
    #expect(votes.match == .rail)
    for _ in 0..<2 { votes.addWindow { $0 == "engine" ? 0.85 : 0 } }
    #expect(votes.match == .standard)
    for (label, expected) in [("mechanical_fan", RecordingEnvironment.office),
                              ("wind_noise_microphone", .wind), ("traffic_noise", .road), ("speech", .standard)] {
        var sample = EnvironmentVotes()
        for _ in 0..<3 { sample.addWindow { $0 == label ? 0.7 : 0 } }
        #expect(sample.match == expected)
    }
}

@Test(arguments: [16000, 44100, 48000])
func railFilterSuppressesRumbleAndPreservesMidrange(rate: Int) async throws {
    func tone(_ hz: Double) throws -> Data {
        try recording(rate: rate, count: rate) { Float(0.2 * sin(2 * Double.pi * hz * Double($0) / Double(rate))) }
    }
    func energy(_ wav: Data) -> Double {
        wav.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).suffix(rate/2).reduce(0.0) { $0 + Double($1) * Double($1) }
        }
    }
    let low = try tone(40)
    let mid = try tone(1000)
    let quiet = try await RecordingEnvironment.standard.filtered(low)
    let filtered = try await RecordingEnvironment.rail.filtered(low)
    let speechBand = try await RecordingEnvironment.rail.filtered(mid)
    #expect(quiet == low)
    #expect(filtered.count == low.count && filtered.prefix(44) == low.prefix(44))
    #expect(energy(filtered) < energy(low) * 0.03)
    #expect(abs(energy(speechBand) / energy(mid) - 1) < 0.01)
}

@Test func environmentProbeDoesNotConsumePreviewOrFinalFrames() async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let sink = try AudioCaptureSink(format: format)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData?[0])
    for i in 0..<8000 { channel[i] = i == 100 ? 0.1 : 0 }
    sink.append(buffer)
    #expect(sink.environmentSample(from: 0) == nil)
    let offset = sink.environmentStart
    sink.append(buffer)
    let probe = try #require(sink.environmentSample(from: 0))
    #expect(sink.environmentSample(from: offset) == nil)
    #expect(sink.previewAudio()?.wav == probe)
    #expect(try await VoiceActivity.environment(probe) == .standard)
    #expect(try sink.close() == probe)
}
