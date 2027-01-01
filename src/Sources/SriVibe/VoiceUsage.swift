import Foundation
import SriVibeCore

// A delivery result, never a transcript. Retried attempts and pending history writes
// aren't deliveries. Only one result per session reaches the daily counters.
struct UsageEvent {
    let id: UUID
    let mode: VoiceMode
    let characters: Int
    let outcome: String
    let sample: VoiceSample
    var app: String?
    var model = ""
    var retried = false
    var polishChanged: Bool?
    var dictionaryChanged = false
}

struct UsageCount: Codable {
    var calls = 0, characters = 0, ms = 0
    mutating func merge(_ other: Self) {
        calls += other.calls
        characters += other.characters
        ms += other.ms
    }
}

// Sparse 50 ms bins bound storage independently of the number of sessions.
struct Latency: Codable {
    var bins = [Int: Int]()
    mutating func add(_ ms: Int) {
        if ms > 0 { bins[min(120000, ((ms + 49) / 50) * 50), default: 0] += 1 }
    }
    func percentile(_ p: Double) -> Int? {
        var remaining = Int(ceil(Double(bins.values.reduce(0,+)) * p))
        for key in bins.keys.sorted() {
            remaining -= bins[key] ?? 0
            if remaining <= 0 { return key }
        }
        return nil
    }
}

struct ModelUsage: Codable {
    var eligible = 0
    var calls = 0, attempted = 0, verified = 0, observed = 0, corrected = 0
    var latency = Latency()
    mutating func merge(_ other: Self) {
        calls += other.calls
        eligible += other.eligible
        attempted += other.attempted
        verified += other.verified
        observed += other.observed
        corrected += other.corrected
        latency.bins.merge(other.latency.bins, uniquingKeysWith: +)
    }
}

struct VoiceUsage: Codable {
    var count = UsageCount()
    var hours = [Int: UsageCount]()
    var apps = [String: Int]()
    var modes = [String: Int]()
    var models = [String: ModelUsage]()
    var quality = ModelUsage()
    var ai = Latency(), write = Latency(), total = Latency()
    var dictationCharacters = 0, dictationMS = 0, dictationWait = 0
    var retries = 0, polished = 0, changed = 0, substitutions = 0, sent = 0
    var eligible: Int { quality.eligible }

    static func day(_ date: Date) -> Int {
        // Local calendar days, independent of DST and the user's calendar system.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.ordinality(of: .day, in: .era, for: date)!
    }

    func savedSeconds(speed: Int) -> Int {
        max(0, dictationCharacters * 60 / max(1, speed) - (dictationMS + dictationWait) / 1000)
    }

    mutating func add(_ event: UsageEvent, hour: Int) {
        let sample = event.sample
        let delta = UsageCount(calls: 1, characters: event.characters, ms: sample.recording)
        count.merge(delta)
        hours[hour, default: .init()].merge(delta)
        modes[event.mode.rawValue, default: 0] += 1
        if let app = event.app, !app.isEmpty { apps[app, default: 0] += 1 }
        let verified = event.outcome == "verified"
        var result = ModelUsage(calls: 1, attempted: event.outcome == "noField" ? 0 : 1, verified: verified ? 1 : 0)
        result.eligible = verified && event.mode == .dictate ? 1 : 0
        result.latency.add(sample.asr)
        models[event.model, default: .init()].merge(result)
        quality.merge(result)
        ai.add(sample.ai)
        write.add(sample.write)
        total.add(sample.total)
        if event.outcome == "pasteSent" { sent += 1 }
        if event.retried { retries += 1 }
        if event.mode == .dictate {
            dictationCharacters += event.characters
            dictationMS += sample.recording
            dictationWait += sample.total
            if let modified = event.polishChanged {
                polished += 1
                if modified { changed += 1 }
            }
            if event.dictionaryChanged { substitutions += 1 }
        }
    }

    mutating func merge(_ other: Self) {
        count.merge(other.count)
        for (hour, value) in other.hours { hours[hour, default: .init()].merge(value) }
        apps.merge(other.apps, uniquingKeysWith: +)
        modes.merge(other.modes, uniquingKeysWith: +)
        for (name, value) in other.models { models[name, default: .init()].merge(value) }
        quality.merge(other.quality)
        ai.bins.merge(other.ai.bins, uniquingKeysWith: +)
        write.bins.merge(other.write.bins, uniquingKeysWith: +)
        total.bins.merge(other.total.bins, uniquingKeysWith: +)
        dictationCharacters += other.dictationCharacters
        dictationMS += other.dictationMS
        dictationWait += other.dictationWait
        retries += other.retries
        polished += other.polished
        changed += other.changed
        substitutions += other.substitutions
        sent += other.sent
    }
}
