import KeymoteASR
import Foundation
import SriVibeCore

enum VoiceFormattingResult {
    // Only discard isolated hesitation sounds. Keep quoted speech, code,
    // deliberate verbatim input and meaningful uses of words like “这种”.
    private static func cleanSpeech(_ text: String) -> String {
        guard !text.contains(/原样|逐字|语气词|口头禅|[“”「」『』"\x60]/) else { return text }
        let clean = text.replacingOccurrences(
            of: #"(?m)(^|[，,。！？、 \t])(?:[ \t]*(?:呃+|额+|嗯+|唔+)[ \t]*[，,、][ \t]*)+"#,
            with: "$1", options: .regularExpression)
        // Collapse a false start only if the speaker repeats its topic.
        return clean.replacingOccurrences(
            of: #"^像这种([^，,。！？\n]{2,16})[，,]\s*([^，,。！？\n]{2,40}?)\s*这种[，,]\s*\1"#,
            with: "$2 $1", options: .regularExpression)
    }

    // Treat spoken questions and requests as content even when a model takes
    // the role of the recipient. Apply the same check to local and cloud edits.
    static func preserveIntent(_ output: String, transcript: String) -> String {
        let source = cleanSpeech(transcript).trimmingCharacters(in: .whitespacesAndNewlines)
        let output = cleanSpeech(output)
        let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return output }
        let end = CharacterSet(charactersIn: "。？！?! .\n")
        let spoken = source.trimmingCharacters(in: end)
        let edited = result.trimmingCharacters(in: end)
        func asksDuration(_ text: String) -> Bool {
            text.contains(/(?:要|等|需|过|隔|还得)多久|多久(?:才|后|之后|能|会)|多长时间/) &&
                !text.contains(/没多久|不久|不知道|不清楚|无论|不管|没过多久/)
        }
        func question(_ text: String) -> Bool {
            asksDuration(text) || text.hasSuffix("?") || text.hasSuffix("？") ||
            text.trimmingCharacters(in: end).contains(/(?:吗|呢|什么|什么意思|怎么回事|怎么办|如何|多少|哪[里个种]|谁|为什么|怎么做|怎么用|能不能|好不好)$/) ||
            text.contains(/(?:^|[，。！？,\s])(?:请问|为什么|怎么|如何|什么是|哪个|哪些|谁能|有没有|能否|是否可以|可不可以)/) ||
            text.contains(/(?i)^(?:what|why|how|when|where|who|which|can you|could you|would you)\b/)
        }
        func request(_ text: String) -> Bool {
            text.contains(/(?:^|[，。！？,\s])(?:请|麻烦|帮我|帮忙|给我|告诉我|解释|说明|分析|总结|写一|生成|列出|整理|介绍|查一下|翻译|做一|提供|设计|制定|推荐|比较|对比|检查|修改|创建|搜索|查询)/) ||
            text.contains(/(?i)^(?:please|help me|explain|write|generate|create|summarize|list|describe|translate|give me)\b/)
        }
        let asking = question(source)
        let directing = request(source)
        let needsMark = asksDuration(spoken) || spoken.contains(/(?:吗|呢|什么意思)$/)
        let fallback = needsMark ? spoken + "？" : source
        if source == result { return needsMark ? fallback : output }
        if asking && (!question(result) || (spoken.hasSuffix("吗") && !edited.hasSuffix("吗"))) {
            return fallback
        }
        if (asking || directing) && !source.contains(/[？?].+/) && result.contains(/[？?]\s*[^？?\s]/) &&
            !result.contains(/[？?]$/) { return fallback }
        if directing && !request(result) && !question(result) &&
            !source.contains(/排版|列表|分[为成]|第一|换行|编号/) { return fallback }
        // Catch answers appended to an echoed prompt, and substantial invention
        // even when the source has neither a question mark nor a request verb.
        let reply = /(?i)(?:^|[。！？?!\n])\s*(?:当然可以|好的[，,！!]|以下是|下面是|答案[是：:]|答[：:]|你可以|您可以|建议你|建议您|作为AI|sure[,!]|here(?:'s| is| are) |you (?:can|should) )/
        if result.contains(reply) && !source.contains(reply) { return fallback }
        let length = spoken.filter { $0.isLetter || $0.isNumber }.count
        let limit = (asking || directing) ? length + max(6, length / 3) : length + max(16, length / 2)
        if edited.filter({ $0.isLetter || $0.isNumber }).count > limit { return fallback }
        if asking && !result.hasSuffix("?") && !result.hasSuffix("？") && needsMark {
            return edited + "？"
        }
        return output
    }

    /// Some providers echo a literal, single-line enumeration despite an explicit layout cue.
    /// Only recover unambiguous numbered dictation. Never reinterpret an edit, a translation
    /// or text that the model has already structured.
    static func resolve(_ generated: String, for request: TextProcessingRequest) -> String {
        guard request.mode == .dictate, !request.assistant else { return generated }
        let generated = preserveIntent(ChineseTranscript.simplified(generated),
                                       transcript: ChineseTranscript.simplified(request.transcript))
        guard !request.subject,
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
