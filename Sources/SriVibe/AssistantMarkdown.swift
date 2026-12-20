import SwiftUI

/// Foundation parses Markdown into runs. A presentation intent groups inline
/// spans that belong to one paragraph, heading, code block or table cell.
struct AssistantMarkdown: View {
    struct Block {
        var text: AttributedString
        var heading: Int?
        var marker: String?
        var depth = 0
        var quote = false
        var code = false
        var divider = false
        var tableID: Int?
        var rows: [[AttributedString]] = []
        var spacing: CGFloat = 0
    }

    let document: AttributedString
    let showHourly: Bool
    @State private var expanded = false

    static func hourlyRange(_ blocks: [Block]) -> Range<Int>? {
        for (i, block) in blocks.enumerated() where !block.code && block.depth == 0 {
            let label = String(block.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.wholeMatch(of: /(?i:逐小时预报|逐时预报|小时预报|hourly forecast)[:：]?/) != nil else { continue }
            var end = i + 1
            while end < blocks.count, blocks[end].depth == 1,
                  String(blocks[end].text.characters).starts(with: /[0-9]{1,2}:[0-9]{2}/) {
                end += 1
            }
            if end - i > 6 { return i..<end }
        }
        return nil
    }

    static func blocks(_ document: AttributedString) -> [Block] {
        var result: [Block] = []
        var lastItem: Int?
        for (intent, range) in document.runs[\.presentationIntent] {
            var text = AttributedString(document[range])
            text.presentationIntent = nil
            // Preserve intentional line breaks in short answers and Chinese prose.
            for run in Array(text.runs).reversed() where run.inlinePresentationIntent?.contains(.softBreak) == true {
                text.replaceSubrange(run.range, with: AttributedString("\n"))
            }
            var block = Block(text: text)
            var item: Int?
            var ordered = false
            var ordinal = 1
            var newRow = false
            for part in intent?.components ?? [] {
                switch part.kind {
                case .header(let level): block.heading = level
                case .blockQuote: block.quote = true
                case .codeBlock: block.code = true
                case .thematicBreak: block.divider = true
                case .listItem(let number):
                    block.depth += 1
                    if item == nil { item = part.identity; ordinal = number }
                case .orderedList where block.depth == 1: ordered = true
                case .table: block.tableID = part.identity
                case .tableCell(let column): newRow = column == 0
                default: break
                }
            }
            if let tableID = block.tableID {
                if result.last?.tableID != tableID {
                    block.spacing = result.isEmpty ? 0 : 6
                    result.append(block)
                }
                let index = result.count - 1
                if newRow || result[index].rows.isEmpty { result[index].rows.append([]) }
                let row = result[index].rows.count - 1
                result[index].rows[row].append(text)
                continue
            }
            if let item, item != lastItem { block.marker = ordered ? "\(ordinal)." : "•" }
            lastItem = item
            if !result.isEmpty {
                if block.depth > 0 { block.spacing = 2 }
                else if block.heading != nil { block.spacing = 9 }
                else { block.spacing = result.last?.heading == nil ? 6 : 3 }
            }
            result.append(block)
        }
        return result
    }

    var body: some View {
        let blocks = Self.blocks(document)
        let hourly = showHourly ? nil : Self.hourlyRange(blocks)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                if let hourly, index == hourly.lowerBound {
                    DisclosureGroup(isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(hourly.dropFirst(), id: \.self) { row in
                                line(blocks[row])
                            }
                        }
                    } label: {
                        Text(blocks[index].text).fontWeight(.medium)
                    }
                    .padding(.top, 6)
                } else if hourly?.contains(index) != true {
                    line(blocks[index])
                }
            }
        }
        .font(.body)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ block: Block) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if block.depth > 0 {
                Text(verbatim: block.marker ?? "").monospacedDigit()
                    .foregroundStyle(.secondary).frame(minWidth: 12, alignment: .trailing)
            }
            content(block)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(max(0, block.depth - 1)) * 14 + (block.quote ? 10 : 0))
        .overlay(alignment: .leading) {
            if block.quote { Capsule().fill(.secondary.opacity(0.5)).frame(width: 3) }
        }
        .padding(.top, block.spacing)
    }

    @ViewBuilder private func content(_ block: Block) -> some View {
        if block.divider {
            Divider()
        } else if !block.rows.isEmpty {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    ForEach(block.rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(block.rows[row].indices, id: \.self) { column in
                                Text(block.rows[row][column]).fontWeight(row == 0 ? .semibold : .regular)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }.padding(8)
            }.background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        } else if block.code {
            ScrollView(.horizontal) {
                Text(verbatim: String(block.text.characters).trimmingCharacters(in: .newlines))
                    .font(.system(.callout, design: .monospaced)).padding(8)
            }.background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        } else if let level = block.heading {
            Text(block.text)
                .font(.system(size: level == 1 ? 19 : level == 2 ? 16 : 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        } else {
            Text(block.text).lineSpacing(1)
        }
    }
}
