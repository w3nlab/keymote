import Foundation
import NaturalLanguage
import SriVibeCore

enum VoiceLanguageGuard {
    // Short technical names and code fragments are poor language samples.
    private static func confidentLanguage(_ text: String) -> NLLanguage? {
        guard text.unicodeScalars.lazy.filter(CharacterSet.letters.contains).prefix(12).count >= 12 else { return nil }
        let detector = NLLanguageRecognizer()
        detector.processString(text)
        return detector.languageHypotheses(withMaximum: 1).first(where: { $0.value >= 0.95 })?.key
    }

    private static func hasHan(_ text: String) -> Bool {
        text.contains(/\p{Han}/)
    }

    static func mismatchedTranscript(_ text: String, language: String?) -> Bool {
        guard language == "zh", !hasHan(text), let detected = confidentLanguage(text) else { return false }
        // Chinese dictation often includes entire English phrases, product names and code.
        return detected != .english && detected != .simplifiedChinese && detected != .traditionalChinese
    }

    static func changedLanguage(_ output: String, request: TextProcessingRequest) -> Bool {
        guard request.mode == .dictate, hasHan(request.transcript), !hasHan(output),
              let detected = confidentLanguage(output) else { return false }
        if detected == .english && request.transcript.contains(/[A-Za-z]/) { return false }
        return detected != .simplifiedChinese && detected != .traditionalChinese
    }
}
