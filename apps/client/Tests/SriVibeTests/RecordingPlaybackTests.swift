import Foundation
import Testing
import SriVibeCore
@testable import SriVibe

@Test func recordingInterruptionOwnsOnlyOnePause() {
    var events = [String]()
    let control = RecordingPlayback { _ in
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
    let control = RecordingPlayback { _ in { count += 1 } }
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
    let control = RecordingPlayback { _ in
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

@Test func browserAudioHelperIsCoveredByBrowserPause() {
    let parents: [pid_t:pid_t] = [4454:1335, 1335:1, 5555:4454, 6000:1]
    #expect(SystemPlayback.belongs(1335, to: 1335) { parents[$0] })
    #expect(SystemPlayback.belongs(4454, to: 1335) { parents[$0] })
    #expect(SystemPlayback.belongs(5555, to: 1335) { parents[$0] })
    #expect(!SystemPlayback.belongs(6000, to: 1335) { parents[$0] })
    #expect(!SystemPlayback.belongs(1234, to: 1335) { parents[$0] })
}

@Test func rapidCaptureRestartDoesNotTogglePlayback() {
    var events = [String]()
    let control = RecordingPlayback(resumeDelay: .seconds(1)) { _ in
        events.append("pause")
        return { events.append("resume") }
    }
    for _ in 0..<10 {
        let id = control.begin()
        control.end(id)
    }
    control.shutdown()
    #expect(events == ["pause", "resume"])
}

@Test func browserFallbackRequiresExclusiveOutputAndRespectsChangedPlayer() {
    let parents: [pid_t:pid_t] = [4454:1335, 4455:1335, 6000:5500]
    func browser(_ outputs: Set<pid_t>) -> pid_t? {
        SystemPlayback.exclusiveBrowser(outputs: outputs, browsers: [5500,1335]) { parents[$0] }
    }
    #expect(browser([4454,4455]) == 1335)
    #expect(browser([4454,6000]) == nil)
    #expect(browser([]) == nil)
    #expect(browser([9876]) == nil)
    func resume(_ state: (pid_t, Bool)?, _ outputs: Set<pid_t>) -> Bool {
        SystemPlayback.mayResumeBrowser(pid: 1335, current: state, outputs: outputs) { parents[$0] }
    }
    #expect(resume(nil, [4454]))
    #expect(resume(nil, []))
    #expect(!resume(nil, [6000]))
    #expect(!resume((5500, false), []))
    #expect(!resume((1335, true), [4454]))
    #expect(resume((1335, false), []))
}

@Test func transientEmptyRouteRetriesOnlyWhileCapturing() async throws {
    var attempts = 0
    var restores = 0
    let control = RecordingPlayback { _ in
        attempts += 1
        guard attempts == 2 else { return nil }
        return { restores += 1 }
    }
    let id = control.begin()
    try await Task.sleep(for: .milliseconds(500))
    control.end(id)
    control.shutdown()
    #expect(attempts == 2 && restores == 1)
    let cancelled = control.begin()
    control.end(cancelled)
    try await Task.sleep(for: .milliseconds(350))
    control.shutdown()
    #expect(attempts == 3 && restores == 1)
}

@Test func browserSnapshotBridgesOnlyAnEmptyRouteDuringWarmup() {
    let time = ContinuousClock.now
    let snapshot = SystemPlayback.OutputSnapshot(outputs: [4454], time: time)
    #expect(snapshot.candidates(live: [], now: time + .milliseconds(1200)) == [4454])
    #expect(snapshot.candidates(live: [7000], now: time + .milliseconds(100)) == [7000])
    #expect(snapshot.candidates(live: [], now: time + .seconds(3)).isEmpty)
}

@Test func secondCaptureRechecksEmptyRouteAfterBluetoothHandoff() async throws {
    var checks = 0
    var events = [String]()
    let control = RecordingPlayback { snapshot in
        checks += 1
        if checks == 2 || checks == 3 { return nil }
        events.append("pause")
        return { events.append("resume") }
    }
    let first = control.begin()
    control.inputReady(first)
    control.end(first)
    let second = control.begin()
    try await Task.sleep(for: .milliseconds(1150))
    control.inputReady(second)
    control.inputReady(second)
    control.end(second)
    control.inputReady(second)
    control.shutdown()
    #expect(checks == 4)
    #expect(events == ["pause", "resume", "pause", "resume"])
}
