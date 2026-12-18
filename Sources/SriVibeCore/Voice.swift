import Foundation

public enum VoiceMode: String, Codable, Sendable { case dictate, translate, edit }
public enum VoiceIntent: Equatable, Sendable {
    case start(VoiceMode), finish, cancel, previousLanguage, nextLanguage, confirm
}
public enum VoiceSessionState: Sendable {
    case idle, preparing, recording, recognizing, processing, inserting, preview, completed, failed, cancelled
}

public enum WritingContext: String, Codable, CaseIterable, Sendable {
    case general, chat, email, assistant, development, document, notes, terminal

    public static func detect(_ bundle: String, host: String? = nil) -> Self {
        switch host?.lowercased() {
        case "mail.google.com", "outlook.office.com", "outlook.live.com": return .email
        case "chatgpt.com", "claude.ai", "gemini.google.com": return .assistant
        case "docs.google.com", "www.notion.so": return .document
        default: break
        }
        let id = bundle.lowercased()
        if id == "com.superlogical.rex" || id == "org.wezfurlong.wezterm" { return .terminal }
        let patterns: [(Self, [String])] = [
            (.terminal, ["terminal","ghostty","kitty","iterm","otty","alacritty","warp-terminal"]),
            (.email, ["apple.mail","microsoft.outlook"]),
            (.assistant, ["chatgpt","codex","claude"]),
            (.development, ["xcode","vscode","cursor"]),
            (.notes, ["apple.notes","obsidian"]),
            (.document, ["notion","pages","microsoft.word"]),
            (.chat, ["wechat","telegram","whatsapp","ichat","slack"])
        ]
        return patterns.first { $0.1.contains(where: id.contains) }?.0 ?? .general
    }
}

public struct DictionaryEntry: Identifiable, Codable, Hashable, Sendable {
    public var id = UUID()
    public var term = ""
    public var aliases = ""
    public var enabled = true
    public init() {}
}

public enum VoiceTone: String, Codable, CaseIterable, Sendable {
    case automatic, concise, formal, conversational
}

public struct VoiceConfiguration: Codable, Hashable, Sendable {
    public var enabled = false
    public var keyboard = true
    public var remote = true
    public var overrideSiri = false
    public var ai = true
    public var textProvider = CloudProvider.openAI
    public var context = true
    public var dictionary = true
    public var words: [DictionaryEntry] = []
    public var languages = ["English", "简体中文", "日本語", "한국어", "العربية"]
    public var tones: [String: VoiceTone]?
    public var styles: [String: WritingContext] = [:]
    public var saveHistory: Bool?
    public var hud = true
    public var waveform = true
    public var timer = true
    public var success = true
    public init() {}
    public var terms: [DictionaryEntry] {
        dictionary ? words.filter { $0.enabled && !$0.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } : []
    }
}

public struct VoiceSession: Sendable {
    public let id = UUID()
    public var mode: VoiceMode
    public var state = VoiceSessionState.preparing
    public let settings: VoiceConfiguration
    public private(set) var index = 0
    public init(mode: VoiceMode, settings: VoiceConfiguration) {
        self.mode = mode
        self.settings = settings
    }
    public var language: String { settings.languages.indices.contains(index) ? settings.languages[index] : "" }
    public mutating func move(_ delta: Int) {
        let count = settings.languages.count
        guard mode == .translate, count > 0 else { return }
        index = (index + count + delta) % count
    }
}

/// Fn is a modifier. Dispatch a lone Fn on release only after excluding chords.
public struct VoiceShortcut {
    public private(set) var held = false
    private var consumed = false
    public init() {}
    public mutating func fn(down: Bool, leftShift: Bool, blocked: Bool) -> VoiceMode? {
        guard down != held else { return nil }
        held = down
        if down {
            consumed = blocked || leftShift
            return leftShift && !blocked ? .translate : nil
        }
        return consumed || blocked ? nil : .dictate
    }
    public mutating func chord(_ mode: VoiceMode?) -> VoiceMode? {
        guard held, !consumed else { return nil }
        consumed = true
        return mode
    }
}
