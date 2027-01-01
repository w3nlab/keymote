import Foundation
import SriVibeCore

enum VoicePolicy {
    static func context(_ before: String, _ after: String) -> [String: String]? {
        guard !VoiceLearning.sensitive(before + after), !(before + after).isEmpty else { return nil }
        var left = ""
        var right = ""
        for c in before.reversed() {
            guard left.utf16.count + c.utf16.count <= 200 else { break }
            left.insert(c, at: left.startIndex)
        }
        for c in after {
            guard right.utf16.count + c.utf16.count <= 80 else { break }
            right.append(c)
        }
        return ["before": left, "after": right]
    }
    static func number(_ before: String) -> Int? {
        let lines = before.split(separator: "\n")
        guard lines.count >= 2 else { return nil }
        let numbers = lines.suffix(2).compactMap { line -> Int? in
            guard let match = line.firstMatch(of: /^\s*(\d{1,4})[.)、]\s+/) else { return nil }
            return Int(match.1)
        }
        return numbers.count == 2 && numbers[1] == numbers[0] + 1 ? numbers[1] + 1 : nil
    }
    static func echoes(_ output: String, transcript: String, context: [String: String]?) -> Bool {
        guard let context else { return false }
        for text in context.values {
            for line in text.split(separator: "\n") {
                let fragment = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if fragment.count >= 2 && output.contains(fragment) && !transcript.contains(fragment) { return true }
            }
        }
        return false
    }
    static func draft(_ text: String) -> Bool {
        text.range(
            of: #"(?i)帮.*写|起草|拟一|写一|生成|回复|草拟|撰写|\b(write|draft|compose|reply|generate)\b"#, options: .regularExpression)
            != nil
    }
    static func explicitEdit(_ text: String) -> Bool {
        text.range(of:#"(?i)^(?:请|帮我|麻烦|给我|please\s+)*(?:(?:把|将).{0,80})?(?:修改为|改为|改成|替换|润色|重写|改写|翻译成|删除|精简|扩写|rewrite\b|replace\b|change\b|translate\b|shorten\b|polish\b)"#, options:.regularExpression) != nil
    }
    static func ambiguous(_ text: String) -> Bool {
        text.range(
            of: #"(?i)^(这个|那个|处理一下|帮忙|看看|改一下|试试|请处理|修改|这样|帮我|处理|help|this|fix it)[。.!！ ]*$"#,
            options: .regularExpression) != nil
    }
    static func assistant(_ text: String, editableSelection: Bool) -> Bool {
        !editableSelection || draft(text)
            || text.range(
                of:
                    #"(?i)解释|总结|说明一下|为什么|什么意思|怎么解决|帮我写|起草|分析|是否|如何|怎么|能否|可以吗|帮我看看|看一下|不确定|只读|了解一下|翻译一下是什么意思|[?？]|^(why|how|what|when|who|could|should|can|explain|summari[sz]e|draft|describe|review)\b"#,
                options: .regularExpression) != nil
    }
    static func safeModel(_ name: String, provider: CloudProvider, kind: ModelKind) -> String {
        provider.modelChoices(kind, saved: .init()).contains(name) ? name : "custom"
    }
}

struct VoiceSample: Codable {
    var category = "field"
    var recording = 0
    var asr = 0
    var ai = 0
    var write = 0
    var total = 0
    var failed = false
}

@MainActor final class VoiceMetrics: ObservableObject {
    private let key = "voice.metrics.v1"
    private let defaults: UserDefaults
    @Published private(set) var approved = 0
    @Published private(set) var reviewed = 0
    @Published private(set) var days = [Int: VoiceUsage]()
    private var lastID: UUID?
    private var observation: (id: UUID, day: Int, model: String)?
    private let prefix = "voice.usage.v1."
    @Published var typingSpeed = 60 {
        didSet { defaults.set(typingSpeed, forKey: "voice.typingSpeed") }
    }

    private func save(_ usage: VoiceUsage, day: Int) {
        guard let data = try? PropertyListEncoder().encode(usage) else { return }
        defaults.set(data, forKey: prefix + String(day))
        days[day] = usage
    }

    func record(_ event: UsageEvent, at date: Date = Date()) {
        guard event.id != lastID else { return }
        lastID = event.id
        let day = VoiceUsage.day(date)
        var usage = days[day] ?? VoiceUsage()
        usage.add(event, hour: Calendar.current.component(.hour, from: date))
        observation = event.outcome == "verified" && event.mode == .dictate ? (event.id, day, event.model) : nil
        save(usage, day: day)
    }

    func observed(_ id: UUID, corrected: Bool) {
        guard let item = observation, item.id == id, var usage = days[item.day] else { return }
        observation = nil
        let result = ModelUsage(observed: 1, corrected: corrected ? 1 : 0)
        usage.quality.merge(result)
        usage.models[item.model, default: .init()].merge(result)
        save(usage, day: item.day)
    }

    func decision(_ accepted: Bool) {
        reviewed += 1
        if accepted { approved += 1 }
        defaults.set(reviewed, forKey: key + ".reviewed")
        defaults.set(approved, forKey: key + ".approved")
    }
    @Published private(set) var samples: [VoiceSample] = []
    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let speed = defaults.integer(forKey: "voice.typingSpeed")
        if (10...600).contains(speed) { typingSpeed = speed }
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix(prefix) {
            if let day = Int(name.dropFirst(prefix.count)), let data = value as? Data,
               let usage = try? PropertyListDecoder().decode(VoiceUsage.self, from: data) {
                days[day] = usage
            }
        }
        reviewed = defaults.integer(forKey: key + ".reviewed")
        approved = defaults.integer(forKey: key + ".approved")
        if let data = defaults.data(forKey: key) {
            samples = (try? JSONDecoder().decode([VoiceSample].self, from: data)) ?? []
        }
    }
    func add(_ sample: VoiceSample) {
        samples = Array((samples + [sample]).suffix(500))
        defaults.set(try? JSONEncoder().encode(samples), forKey: key)
    }
    func clear() {
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(prefix) {
            defaults.removeObject(forKey: name)
        }
        days = [:]
        observation = nil
        samples = []
        reviewed = 0
        approved = 0
        for suffix in ["", ".reviewed", ".approved"] { defaults.removeObject(forKey: key + suffix) }
    }
    static func times(_ samples: [VoiceSample], _ key: KeyPath<VoiceSample, Int>) -> String {
        let sorted = samples.map { $0[keyPath: key] }.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return "–" }
        return "\(sorted[(sorted.count-1)/2]) / \(sorted[Int(ceil(Double(sorted.count)*0.95))-1])"
    }
}
