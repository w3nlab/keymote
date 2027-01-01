import Foundation
import KeymoteASR
import SriVibeCore
import Testing
@testable import SriVibe

private actor ComparisonEngine: RecognitionEngine {
    private(set) var requests: [RecognitionRequest] = []
    let fixed: String?
    init(fixed: String? = nil) { self.fixed = fixed }
    var failNext = false
    func failOnce() { failNext = true }
    nonisolated func validateReadiness() throws {}
    func transcribe(_ request: RecognitionRequest) async throws -> RecognitionResult {
        requests.append(request)
        if failNext {
            failNext = false
            throw VoiceTranscriptionError.noInput
        }
        return RecognitionResult(text: fixed ?? "result \(requests.count)", device: "mock")
    }
}

@Test @MainActor func comparisonUsesOriginalAndCachesEachFilter() async throws {
    let engine = ComparisonEngine()
    let audio = try recording(rate: 16000, count: 16000) { Float(sin(Double($0) / 60) * 0.2) }
    let configuration = AppConfiguration(speechRecognitionLanguage: .englishUS)
    let clip = NoiseComparison(audio: audio, configuration: configuration, engine: engine)
    #expect(try await clip.transcript(.standard) == "result 1")
    #expect(try await clip.transcript(.rail) == "result 2")
    #expect(try await clip.transcript(.wind) == "result 3")
    #expect(try await clip.transcript(.rail) == "result 2")
    #expect(try await clip.transcript(.standard) == "result 1")
    let requests = await engine.requests
    try #require(requests.count == 3)
    #expect(requests[0].audio == audio)
    #expect(requests[1].audio != audio)
    let rail = try await RecordingEnvironment.rail.filtered(audio)
    let wind = try await RecordingEnvironment.wind.filtered(audio)
    #expect(requests[1].audio == rail)
    #expect(requests[2].audio == wind)
    #expect(requests.allSatisfy { $0.language == configuration.speechRecognitionLanguage?.languageCode && $0.keywords == requests[0].keywords })
}

@Test @MainActor func comparisonRetriesOnlyFailedSide() async throws {
    let engine = ComparisonEngine()
    let clip = NoiseComparison(audio: try recording(rate: 16000, count: 16000) { Float(sin(Double($0) / 60) * 0.2) }, configuration: .init(), engine: engine)
    _ = try await clip.transcript(.standard)
    await engine.failOnce()
    do {
        _ = try await clip.transcript(.office)
        Issue.record("Expected a failed request")
    } catch VoiceTranscriptionError.noInput {}
    #expect(clip.transcripts[.office] == nil)
    #expect(try await clip.transcript(.standard) == "result 1")
    #expect(try await clip.transcript(.office) == "result 3")
    let text = "Keymote 在火车上"
    let marked = NoiseTestView.highlight(text, comparedTo: "Keymote 在汽车上")
    #expect(String(marked.characters) == text)
    #expect(marked.runs.count == 3)
}

@Test @MainActor func matchingTextStillMeasuresActualRecognizerInputs() async throws {
    let engine = ComparisonEngine(fixed: "同一句话")
    let audio = try recording(rate: 48000, count: 48000) { Float(sin(Double($0) * 2 * .pi * 55 / 48000) * 0.2) }
    let clip = NoiseComparison(audio: audio, configuration: .init(), engine: engine)
    let baseline = try await clip.transcript(.standard)
    let filtered = try await clip.transcript(.rail)
    #expect(baseline == filtered)
    let requests = await engine.requests
    try #require(requests.count == 2)
    #expect(requests[0].audio != requests[1].audio)
    let rail = try #require(clip.readings[.rail])
    #expect(abs(rail.before + 17.07) < 0.2)
    #expect(abs(rail.before - rail.after - 12.3) < 0.2)
    _ = try await clip.transcript(.office)
    let office = try #require(clip.readings[.office])
    #expect(office.before == rail.before && office.after > rail.after)
}

@Test @MainActor func unchangedAudioSkipsDuplicateRecognition() async throws {
    let engine = ComparisonEngine()
    let clip = NoiseComparison(audio: Data([0, 1]), configuration: .init(), engine: engine)
    _ = try await clip.transcript(.standard)
    do {
        _ = try await clip.transcript(.wind)
        Issue.record("An unchanged clip should not be submitted twice")
    } catch is UnchangedTestAudio {}
    #expect(await engine.requests.count == 1)
    #expect(clip.transcripts[.wind] == nil)
}

@Test @MainActor func consecutiveRecordingsUseOnlyCurrentClipForRecognitionAndPlayback() async throws {
    let engine = ComparisonEngine()
    let first = try recording(rate: 16000, count: 4000) { Float(sin(Double($0) / 20) * 0.2) }
    let second = try recording(rate: 16000, count: 4000) { Float(sin(Double($0) / 7) * 0.1) }
    let old = NoiseComparison(audio: first, configuration: .init(), engine: engine)
    try await old.compare(.rail)
    let current = NoiseComparison(audio: second, configuration: .init(), engine: engine)
    #expect(current.original.isEmpty && current.filtered.isEmpty)
    try await current.compare(.rail)
    try await current.compare(.wind)
    try await current.compare(.rail)
    try await old.compare(.office)
    let requests = await engine.requests
    try #require(requests.count == 6)
    #expect(requests[0].audio == first)
    #expect(requests[2].audio == second)
    let rail = try await RecordingEnvironment.rail.filtered(second)
    let wind = try await RecordingEnvironment.wind.filtered(second)
    #expect(requests[3].audio == rail)
    #expect(requests[4].audio == wind)
    #expect(current.original == "result 3" && current.filtered == "result 4")
    #expect(try await current.playbackAudio(.standard) == second)
    #expect(try await current.playbackAudio(.rail) == rail)
}
