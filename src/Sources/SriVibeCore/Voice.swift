import KeymoteASR
import Foundation

public enum VoiceMode: String, Codable, Sendable { case dictate, translate, edit, code }
public enum VoiceIntent: Equatable, Sendable {
    case start(VoiceMode), finish, cancel, previousLanguage, nextLanguage, confirm
}
public enum VoiceSessionState: Sendable {
    case idle, preparing, recording, recognizing, processing, inserting, waitingForApp, preview, completed, failed, cancelled, noSpeech
}

public enum WritingContext: String, Codable, CaseIterable, Sendable {
    case general, chat, email, assistant, development, document, notes, terminal, coding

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
            (.notes, ["apple.notes","obsidian","typora","iawriter","macdown","marktext"]),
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
    public var source: String?
    public var scope: String?
    public var cloud: Bool?
    public var hits: Int?
    public var updated: Date?
    public var pending: Bool { source == "candidate" }
    public var variants: [String] {
        aliases.components(separatedBy: CharacterSet(charactersIn: ",，;；|")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public var enabled = true
    public init() {}
}

public enum VoiceFormatting: String, Codable, CaseIterable, Sendable {
    case automatic, markdown, plainText
}

public enum VoiceTone: String, Codable, CaseIterable, Sendable {
    case automatic, concise, formal, conversational
}

public enum PolishSource: String, Codable, Sendable { case local, cloud }
public enum LanguageLoadPolicy: String, Codable, CaseIterable, Sendable { case automatic, resident, economical }

public struct VoiceConfiguration: Codable, Hashable, Sendable {
    public var enabled = false
    public var keyboard = true
    public var remote = true
    public var overrideSiri = false
    public var ai = true
    public var polishingSource: PolishSource?
    public var localPolishingModel: LanguageModel?
    public var polishingCloudModel: String?
    public var assistantSource: PolishSource?
    public var localAssistantModel: LanguageModel?
    public var assistantProvider: CloudProvider?
    public var assistantCloudModel: String?
    public var usesLocalAssistant: Bool { assistantSource == .local }
    public var resolvedAssistantProvider: CloudProvider { assistantProvider ?? textProvider }

    public mutating func selectTextProvider(_ provider: CloudProvider) {
        guard provider != textProvider else { return }
        // Older settings followed the text provider. Preserve the current assistant
        // when the user changes the provider for polishing and editing.
        if assistantProvider == nil { assistantProvider = textProvider }
        textProvider = provider
        polishingCloudModel = nil
    }

    public mutating func selectAssistantProvider(_ provider: CloudProvider) {
        if resolvedAssistantProvider != provider { assistantCloudModel = nil }
        assistantProvider = provider
    }
    public var languageModelLoadPolicy: LanguageLoadPolicy?
    public var languageModelIdleTimeout: Int?
    public var languageModelMetal: Bool?
    public var usesLocalPolish: Bool {
        polishingSource == .local && ai && preferences.quality != "quick"
    }
    // Absent in configurations saved before smart formatting.
    public var formatting: VoiceFormatting?
    public var textProvider = CloudProvider.openAI
    public var context = true
    public var dictionary = true
    public var words: [DictionaryEntry] = []
    public var languages = ["English", "简体中文", "日本語", "한국어", "العربية"]
    public var tones: [String: VoiceTone]?
    public var styles: [String: WritingContext] = [:]
    public var saveHistory: Bool?
    public var advanced: AdvancedVoice?
    public var preferences: AdvancedVoice {
        get { advanced ?? AdvancedVoice() }
        set { advanced = newValue }
    }
    public func snapshot(_ bundle: String) -> Self {
        var copy = self
        copy.words = words.filter { $0.scope == nil || $0.scope == bundle }.sorted {
            if ($0.scope == nil) != ($1.scope == nil) { return $0.scope != nil }
            if ($0.source == "learned") != ($1.source == "learned") { return $1.source == "learned" }
            return ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast)
        }
        return copy
    }
    public init() {}
    public var terms: [DictionaryEntry] {
        dictionary ? Array(words.filter { !$0.pending && $0.cloud != false && $0.enabled && !$0.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(100)) : []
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
    private enum Chord { case none, shiftDown, shiftUp, other }
    private var current = Chord.none
    public init() {}
    public mutating func fn(down: Bool, leftShift: Bool, blocked: Bool) -> VoiceMode? {
        guard down != held else { return nil }
        held = down
        if down {
            current = blocked ? .other : (leftShift ? .shiftDown : .none)
            return current == .shiftDown ? .translate : nil
        }
        defer { current = .none }
        return current == .none && !blocked ? .dictate : nil
    }
    public mutating func chord(_ mode: VoiceMode?) -> VoiceMode? {
        guard held else { return nil }
        let first = current == .none
        current = first && mode == .translate ? .shiftDown : .other
        return first ? mode : nil
    }

    // Only a release followed by a new press can advance the language.
    // Remember the chord even before the asynchronous session has started.
    public mutating func leftShift(down: Bool, blocked: Bool) -> VoiceIntent? {
        guard held else { return nil }
        if blocked { current = .other; return nil }
        switch (current, down) {
        case (.none, true): current = .shiftDown; return .start(.translate)
        case (.shiftDown, false): current = .shiftUp
        case (.shiftUp, true): current = .shiftDown; return .nextLanguage
        case (.none, false): current = .other
        default: break
        }
        return nil
    }
}

public enum RecordingEnvironment: String, CaseIterable, Codable, Sendable {
    case automatic, standard, office, road, rail, wind
}

public struct AdvancedVoice: Codable, Hashable, Sendable {
    public var original = true
    public var audio = true
    public var limit = 100
    public var days = 0
    public var statistics = true
    public var learn = true
    public var apps = Set<String>()
    // Missing in older configurations. Switching scopes retains the user's list.
    public var learnAllApps: Bool?
    public func allowsCorrection(in bundle: String) -> Bool {
        guard learn, !bundle.isEmpty, WritingContext.detect(bundle) != .terminal else { return false }
        return learnAllApps != false || apps.contains(bundle)
    }

    public var defaultsVersion: Int? = 2

    mutating func upgradeDefaults(previouslyMigrated: Bool) {
        guard (defaultsVersion ?? 0) < 2 else { return }
        let needsOriginalDefaults = defaultsVersion == nil && !previouslyMigrated
        defaultsVersion = 2
        duck = false
        guard needsOriginalDefaults else { return }
        original = true
        audio = true
        statistics = true
        learn = true
        suggest = true
        assistant = true
        search = true
        sound = true
        if quality == "standard" { quality = "auto" }
    }
    public var suggest = true
    public var preferences = [String: VoiceStyleEvidence]()
    public var assistant = true
    public var search = true
    public var browserEngine: String?
    public var quality = "auto"
    public var enhanced = [CloudProvider: String]()
    public var microphone = ""
    public var sound = true
    public var pausePlayback: Bool?
    public var pausesPlayback: Bool { pausePlayback ?? true }
    public var duck = false
    public var ducksOutput: Bool { duck && !pausesPlayback }
    public var recordingEnvironment: RecordingEnvironment?
    public var environment: RecordingEnvironment {
        usesLocalVoiceProcessing ? recordingEnvironment ?? .automatic : .standard
    }
    public var localVoiceProcessing: Bool?
    public var usesLocalVoiceProcessing: Bool { localVoiceProcessing ?? true }
    public var bindings = [String: VoiceMode]()
    public init() {}
}

public struct VoiceStyleEvidence: Codable, Hashable, Sendable {
    public var samples = 0
    public var periods = 0
    public var lists = 0
    public var short = 0
    public var pinned: String?
    public var suggestion: String? {
        guard samples >= 10 else { return nil }
        return [periods * 5 >= samples * 4 ? "final punctuation" : periods * 5 <= samples ? "omit final period" : "",
                lists * 5 >= samples * 3 ? "prefer lists" : "",
                short * 5 >= samples * 4 ? "short paragraphs" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    public init() {}
    public mutating func add(_ text: String) {
        samples += 1
        if let last = text.last, "。.!！?？".contains(last) { periods += 1 }
        if text.contains("\n- ") || text.contains("\n2. ") { lists += 1 }
        if text.count < 80 { short += 1 }
    }
}
