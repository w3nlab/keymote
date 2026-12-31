import Foundation
import Testing
import SriVibeCore
@testable import SriVibe

@Test func recordingInterruptionOwnsOnlyOnePause() {
    var events = [String]()
    let control = RecordingPlayback {
        events.append("pause")
        return { events.append("resume") }
    }
    let speech = control.begin()
    let sample = control.begin()
    control.end(speech)
    control.end(speech)
    control.end(sample)
    let next = control.begin()
    control.end(speech)
    control.end(next)
    control.shutdown()
    #expect(events == ["pause", "resume", "pause", "resume"])
}

@Test func quittingRestoresPlaybackAndDoesNotResumeTwice() {
    var count = 0
    let control = RecordingPlayback { { count += 1 } }
    let capture = control.begin()
    control.shutdown()
    control.end(capture)
    control.shutdown()
    #expect(count == 1)
}

@Test func pauseOverridesAttenuationWithoutChangingPreference() throws {
    var settings = AdvancedVoice()
    settings.duck = true
    let legacy = try JSONDecoder().decode(AdvancedVoice.self, from: JSONEncoder().encode(settings))
    #expect(legacy.pausesPlayback && !legacy.ducksOutput)
    settings.pausePlayback = false
    #expect(!settings.pausesPlayback && settings.ducksOutput)
}

@Test func abandonedWarmupRestoresBeforeNextSession() {
    var events = [String]()
    let control = RecordingPlayback {
        events.append("pause")
        return { events.append("resume") }
    }
    do {
        let warmup = RecordingPlayback.Lease(control)
        withExtendedLifetime(warmup) {}
    }
    do {
        let next = RecordingPlayback.Lease(control)
        withExtendedLifetime(next) {}
    }
    control.shutdown()
    #expect(events == ["pause", "resume", "pause", "resume"])
}
