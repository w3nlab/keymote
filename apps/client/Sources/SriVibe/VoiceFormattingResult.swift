import Foundation
import SriVibeCore

enum VoiceFormattingResult {
    /// Some providers echo a literal, single-line enumeration despite an explicit layout cue.
    /// Only recover unambiguous numbered dictation. Never reinterpret an edit, a translation
    /// or text that the model has already structured.
    static func resolve(_ generated: String, for request: TextProcessingRequest) -> String {
        guard request.mode == .dictate, !request.subject,
              !generated.contains(where: \.isNewline),
              generated.trimmingCharacters(in: .whitespaces) == request.transcript.trimmingCharacters(in: .whitespaces),
              !generated.contains(where: { "“”「」『』\"‘’'".contains($0) }),
              !["原样输出", "原样保留", "不要整理", "不要排版", "逐字保留"].contains(where: { generated.contains($0) }),
              let cue = generated.firstMatch(of: /(?:^|[。！？])\s*(?:请)?(?:把|将)?(?:以下|下面)(?:的)?内容(?:整理|列|分)(?:为|成)(?:有序列表|编号列表|[一二两三四五六七八九十0-9]+点(?:[、，,][一二两三四五六七八九十0-9]+点)*(?:这样(?:的)?)?)\s*[：:，,]\s*/)
        else { return generated }

        let body = String(generated[cue.range.upperBound...])
        let markers = body.matches(of: /(?:^|[；;。！？,，])\s*第([一二三四五六七八九十0-9]+)点\s*[，,、：:]\s*/)
        guard markers.count >= 2, markers.first?.range.lowerBound == body.startIndex else { return generated }

        let numerals = ["一","二","三","四","五","六","七","八","九","十"]
        var lines: [String] = []
        for (index, marker) in markers.enumerated() {
            let number = String(marker.1)
            guard Int(number) == index + 1 || (index < numerals.count && number == numerals[index]) else { return generated }
            let end = index + 1 == markers.count ? body.endIndex : markers[index + 1].range.lowerBound
            let item = body[marker.range.upperBound..<end].trimmingCharacters(in: .whitespaces)
            guard !item.isEmpty, !item.contains(where: { "；;".contains($0) }) else { return generated }
            lines.append("\(index + 1). \(item)")
        }
        var intro = generated[..<cue.range.lowerBound].trimmingCharacters(in: .whitespaces)
        if let punctuation = cue.0.first, "。！？".contains(punctuation) { intro.append(punctuation) }
        return (intro.isEmpty ? "" : intro + "\n\n") + lines.joined(separator: "\n")
    }
}
