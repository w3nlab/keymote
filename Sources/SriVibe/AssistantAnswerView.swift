import SwiftUI

struct AssistantAnswerView: View {
    let answer: AssistantAnswer
    let chinese: Bool

    // Normalize display spacing only, after citation offsets have been resolved.
    static func compact(_ markdown: String) -> String {
        var lines: [String] = []
        var fence: String?
        var pendingBlank = false
        var inList = false
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let delimiter = fence {
                lines.append(line)
                if trimmed.hasPrefix(delimiter), trimmed.allSatisfy({ $0 == delimiter.first }) {
                    fence = nil
                }
                continue
            }
            if trimmed.isEmpty {
                pendingBlank = true
                continue
            }
            let isItem = trimmed.starts(with: /(?:[-*+•‣◦▪–]|\d{1,9}[.)、])[ \t]+/)
            let continuation = inList && line.first?.isWhitespace == true
            if pendingBlank && !lines.isEmpty && !(inList && isItem) {
                lines.append("")
            }
            pendingBlank = false
            if let match = trimmed.prefixMatch(of: /`{3,}|~{3,}/) {
                fence = String(match.0)
            }
            inList = isItem || continuation
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // Untrusted Markdown may style text, but only response annotations may create links.
    static func formatted(_ answer: AssistantAnswer) -> AttributedString {
        let markdown = compact(answer.rendered ?? answer.text)
        var result =
            (try? AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(markdown)
        for run in Array(result.runs) {
            guard let link = run.link else { continue }
            result[run.range].link = nil
            if link.scheme == "keymote-source", link.host == "citation",
                let index = Int(link.lastPathComponent), answer.sources.indices.contains(index)
            {
                result[run.range].link = answer.sources[index].url
                result[run.range].underlineStyle = .single
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.formatted(answer)).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let date = answer.date {
                Divider()
                Label(
                    (chinese ? "来源 · " : "Sources · ") + date.formatted(date: .abbreviated, time: .shortened),
                    systemImage: "globe"
                ).font(.caption).foregroundStyle(.secondary)
                ForEach(Array(answer.sources.enumerated()), id: \.offset) { index, source in
                    Link(destination: source.url) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(index + 1).").monospacedDigit()
                                .frame(width: answer.sources.count > 9 ? 24 : 16, alignment: .leading)
                            Text(verbatim: source.title)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: source.url.host ?? "").font(.caption).lineLimit(1)
                                .frame(maxWidth: 140, alignment: .trailing)
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help(source.url.absoluteString)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(
            \.openURL,
            OpenURLAction { url in
                answer.sources.contains(where: { $0.url == url }) ? .systemAction : .discarded
            })
    }
}
