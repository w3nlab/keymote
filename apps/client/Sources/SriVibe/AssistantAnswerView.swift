import SwiftUI

struct AssistantAnswerView: View {
    let answer: AssistantAnswer
    let chinese: Bool

    static func allows(_ url: URL, in answer: AssistantAnswer) -> Bool {
        if answer.sources.contains(where: { $0.url == url }) { return true }
        // Weather results often include a Maps heading outside the citation list.
        guard AssistantSource.valid(url.absoluteString) != nil, url.host == "www.google.com",
              url.standardized.path.hasPrefix("/maps/search/") else { return false }
        return true
    }

    static func formatted(_ answer: AssistantAnswer) -> AttributedString {
        let source = answer.rendered ?? answer.text
        var value = (try? AttributedString(markdown: source, options: .init(
            interpretedSyntax: .full, failurePolicy: .throwError))) ?? AttributedString(source)
        for run in Array(value.runs) {
            guard let url = run.link else { continue }
            let destination: URL?
            if url.scheme == "keymote-source", url.host == "citation",
               let index = Int(url.lastPathComponent), answer.sources.indices.contains(index) {
                destination = answer.sources[index].url
            } else {
                destination = allows(url, in: answer) ? url : nil
            }
            value[run.range].link = destination
            if destination != nil { value[run.range].underlineStyle = .single }
        }
        // Match the parsed hyperlink, never the provider's character offsets.
        // Keep descriptive titles, including linked place names, intact.
        var result = AttributedString()
        var cursor = value.startIndex
        let chars = value.characters
        for (link, range) in value.runs[\.link] {
            guard let link, let index = answer.sources.firstIndex(where: { $0.url == link }),
                  range.lowerBound > cursor, range.upperBound < value.endIndex else { continue }
            let before = chars.index(before: range.lowerBound)
            let pair = (chars[before], chars[range.upperBound])
            guard pair == ("(", ")") || pair == ("（", "）"),
                  value.runs[before].presentationIntent == value.runs[range.lowerBound].presentationIntent,
                  value.runs[range.upperBound].presentationIntent == value.runs[range.lowerBound].presentationIntent
            else { continue }
            let label = String(chars[range]).lowercased()
            let host = link.host?.lowercased() ?? ""
            guard label == host || host == "www." + label || label == String(index + 1) else { continue }
            result.append(AttributedString(value[cursor..<before]))
            var marker = AttributedString("〔\(index + 1)〕")
            marker.presentationIntent = value.runs[range.lowerBound].presentationIntent
            marker.link = link
            marker.font = .caption
            result.append(marker)
            cursor = chars.index(after: range.upperBound)
        }
        if cursor == value.startIndex { return value }
        result.append(AttributedString(value[cursor..<value.endIndex]))
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AssistantMarkdown(document: Self.formatted(answer), showHourly: answer.showHourly)
                .id(answer.text)
                .textSelection(.enabled)
            if let date = answer.date {
                Divider()
                Label(
                    (chinese ? "来源 · " : "Sources · ") + date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: chinese ? "zh-Hans" : "en"))),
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
                Self.allows(url, in: answer) ? .systemAction : .discarded
            })
    }
}
