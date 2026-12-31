import SwiftUI

extension View {
    func panelTitleStyle() -> some View {
        font(KMTheme.panelTitle)
            .foregroundStyle(KMTheme.brand)
            .accessibilityAddTraits(.isHeader)
    }

    // For forms that already manage focus (e.g. return moves to the next field).
    func settingsField(focused: Bool) -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, KMTheme.fieldInset).padding(.vertical, 6)
            .frame(minHeight: KMTheme.controlHeight)
            .background(KMTheme.card, in: KMTheme.fieldShape).fieldBorder(focused: focused)
    }
}

/// A field can own its focus or share a parent's focus binding, including in sheets.
struct SettingsField: View {
    enum Kind {
        case text, secure
        case expanding(lines: ClosedRange<Int>)
        case multiline(height: CGFloat)
    }

    let title: String
    @Binding var text: String
    var placeholder: String? = nil
    var kind: Kind = .text
    var focus: FocusState<Bool>.Binding? = nil
    @FocusState private var editing: Bool

    private var inputFocus: FocusState<Bool>.Binding { focus ?? $editing }

    var body: some View {
        input.focused(inputFocus)
            .settingsField(focused: inputFocus.wrappedValue)
            .accessibilityLabel(title)
    }

    @ViewBuilder private var input: some View {
        switch kind {
        case .text:
            TextField(placeholder ?? title, text: $text)
        case .expanding(let lines):
            TextField(placeholder ?? title, text: $text, axis: .vertical).lineLimit(lines)
        case .secure:
            SecureField(placeholder ?? title, text: $text)
        case .multiline(let height):
            TextEditor(text: $text).scrollContentBackground(.hidden)
                .frame(height: height)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty, let placeholder, !placeholder.isEmpty {
                        Text(placeholder).foregroundStyle(.tertiary).padding(.horizontal, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
    }
}

struct SettingsFormField: View {
    let title: String
    @Binding var text: String
    var placeholder = ""
    var kind: SettingsField.Kind = .text
    var detail: String? = nil
    var error: String? = nil
    var focus: FocusState<Bool>.Binding? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(KMTheme.control).foregroundStyle(KMTheme.ink)
            SettingsField(title: title, text: $text, placeholder: placeholder, kind: kind, focus: focus)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(KMTheme.note).foregroundStyle(KMTheme.danger)
            } else if let detail {
                Text(detail).settingsNote()
            }
        }
    }
}

struct SettingsSearch: View {
    let title: String
    @Binding var query: String
    let clearLabel: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(KMTheme.body).accessibilityHidden(true)
            TextField(title, text: $query).focused($focused)
            if !query.isEmpty {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.plain).accessibilityLabel(clearLabel)
            }
        }.settingsField(focused: focused)
    }
}

struct SettingsFilterBar<Filters: View>: View {
    let title: String
    @Binding var query: String
    let clearLabel: String
    var searchHelp: String? = nil
    @ViewBuilder let filters: () -> Filters

    var body: some View {
        HStack(spacing: 8) {
            SettingsSearch(title: title, query: $query, clearLabel: clearLabel)
                .frame(maxWidth: .infinity)
                .help(searchHelp ?? title)
            filters()
        }
    }
}
