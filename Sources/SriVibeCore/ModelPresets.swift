import Foundation

public enum ModelKind: Sendable { case transcription, text }

extension CloudProvider {
    /// The first entry initializes the picker. Keep an existing identifier selectable
    /// even if it predates the preset list or is available only on this account.
    public func modelChoices(_ kind: ModelKind, saved: CloudProviderConfiguration) -> [String] {
        let presets: [String]
        switch (self, kind) {
        case (.openAI, .transcription):
            presets = ["gpt-transcribe", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1"]
        case (.openAI, .text):
            presets = ["gpt-5.4-mini", "gpt-5.4"]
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
        guard !current.isEmpty else { return presets }
        return [current] + presets.filter { $0 != current }
    }
}
