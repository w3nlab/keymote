import Foundation

public enum ModelKind: Sendable { case transcription, text }

/// The Models API returns IDs without endpoint capabilities. Keep only the
/// families usable by our chat and recorded-file transcription requests.
public struct OpenAIModelCatalog: Codable, Hashable, Sendable {
    public let fetchedAt: Date
    public let text: [String]
    public let transcription: [String]

    public init(identifiers: [String], fetchedAt: Date = Date()) {
        var seen = Set<String>()
        var speech = [String](), chat = [String]()
        for id in identifiers where id.utf8.count <= 160 && seen.insert(id).inserted {
            if id.wholeMatch(of: /(?:gpt(?:-4o(?:-mini)?)?-transcribe|whisper-1)(?:-\d{4}-\d{2}-\d{2})?/) != nil {
                speech.append(id)
            } else if Self.isChatModel(id) {
                chat.append(id)
            }
        }
        self.fetchedAt = fetchedAt
        self.text = chat
        self.transcription = speech
    }

    public subscript(kind: ModelKind) -> [String] {
        kind == .text ? text : transcription
    }

    private static func isChatModel(_ id: String) -> Bool {
        guard id.wholeMatch(of: /(?:gpt-[0-9]+(?:\.[0-9]+)?o?|o[0-9]+)(?:-[a-z0-9.]+)*/) != nil else { return false }
        // Exclude specialized endpoints and Responses-only variants. Keep new
        // general-purpose versions, named variants and dated snapshots.
        let unsupported: Set<Substring> = [
            "audio", "realtime", "live", "transcribe", "tts", "translate", "image", "vision",
            "embedding", "moderation", "instruct", "search", "codex", "research", "pro", "cyber"
        ]
        return !id.split(separator: "-").contains(where: unsupported.contains)
    }
}

extension CloudProvider {
    /// The first entry initializes the picker. Keep an existing identifier selectable
    /// even if it predates the preset list or is available only on this account.
    public func modelChoices(_ kind: ModelKind, saved: CloudProviderConfiguration) -> [String] {
        let presets: [String]
        switch (self, kind) {
        case (.openAI, .transcription):
            presets = ["gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1"]
        case (.openAI, .text):
            presets = ["gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.3-astra",
                       "gpt-5.4-mini", "gpt-5.4"]
        case (.anthropic, .transcription):
            return []
        case (.anthropic, .text):
            presets = ["claude-haiku-4-5", "claude-sonnet-4-6"]
        case (.openRouter, .transcription):
            presets = ["openai/whisper-large-v3-turbo", "openai/whisper-large-v3", "openai/whisper-1"]
        case (.openRouter, .text):
            presets = ["openai/gpt-5.4-mini", "anthropic/claude-sonnet-4.6"]
        }
        let current = (kind == .transcription ? saved.transcriptionModel : saved.textModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let account = self == .openAI ? saved.openAIModels?[kind] ?? [] : []
        var seen = Set<String>()
        return ([current] + account + presets).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
