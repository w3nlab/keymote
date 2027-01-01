import Foundation
import SriVibeCore
import Testing
@testable import SriVibe

@Test @MainActor func dailyUsageSurvivesRelaunchAndClear() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let metrics = VoiceMetrics(defaults)
    let now = Date()
    let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
    let sample = VoiceSample(recording: 6000, asr: 661, ai: 246, write: 50, total: 1000)
    let event = UsageEvent(id: UUID(), mode: .dictate, characters: 60, outcome: "verified", sample: sample,
                           app: "com.example.app", model: "Local/Example", retried: true, polishChanged: true)
    metrics.record(event, at: yesterday)
    metrics.record(event, at: now)
    metrics.observed(UUID(), corrected: true)
    metrics.observed(event.id, corrected: true)
    metrics.observed(event.id, corrected: false)
    metrics.typingSpeed = 120
    metrics.record(UsageEvent(id: UUID(), mode: .translate, characters: 500, outcome: "pasteSent", sample: sample), at: now)
    let restored = VoiceMetrics(defaults)
    #expect(restored.days.count == 2)
    let day = try #require(restored.days[VoiceUsage.day(yesterday)])
    #expect(day.count.calls == 1 && day.retries == 1)
    #expect(day.quality.observed == 1 && day.quality.corrected == 1)
    #expect(day.models["Local/Example"]?.corrected == 1)
    #expect(day.quality.latency.percentile(0.5) == 700)
    #expect(day.savedSeconds(speed: restored.typingSpeed) == 23)
    let today = try #require(restored.days[VoiceUsage.day(now)])
    #expect(today.quality.verified == 0 && today.sent == 1)
    #expect(today.savedSeconds(speed: 60) == 0)
    var total = day
    total.merge(today)
    #expect(total.count.characters == 560 && total.count.ms == 12000)
    #expect(total.quality.attempted == 2 && total.quality.verified == 1)
    restored.clear()
    #expect(VoiceMetrics(defaults).days.isEmpty)
}

@Test @MainActor func interruptedObservationAndResetCannotProduceCorrections() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let metrics = VoiceMetrics(defaults)
    let id = UUID()
    metrics.record(UsageEvent(id: id, mode: .dictate, characters: 10, outcome: "verified", sample: VoiceSample()))
    metrics.record(UsageEvent(id: UUID(), mode: .dictate, characters: 1, outcome: "noField", sample: VoiceSample()))
    metrics.observed(id, corrected: true)
    let day = try #require(metrics.days.values.first)
    #expect(day.quality.observed == 0 && day.quality.attempted == 1)
    metrics.clear()
    metrics.observed(id, corrected: true)
    #expect(metrics.days.isEmpty)
}
