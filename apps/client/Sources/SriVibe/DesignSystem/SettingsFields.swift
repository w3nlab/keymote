import SwiftUI

extension View {
    func panelTitleStyle() -> some View {
        font(.system(size: 21, weight: .semibold, design: .rounded))
            .foregroundStyle(KMTheme.brand)
            .accessibilityAddTraits(.isHeader)
    }

    func settingsField() -> some View {
        modifier(SettingsField())
    }

    // For forms that already manage focus (e.g. return moves to the next field).
    func settingsField(focused: Bool) -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minHeight: KMTheme.controlHeight)
            .background(KMTheme.card, in: KMTheme.fieldShape).fieldBorder(focused: focused)
    }
}

private struct SettingsField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).settingsField(focused: focused)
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

struct SettingsTabs<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    @FocusState private var focused: Value?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { selection = value } label: {
                    Text(name).font(KMTheme.control)
                        .foregroundStyle(selection == value ? KMTheme.brand : KMTheme.body)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: KMTheme.controlHeight)
                }
                .buttonStyle(SettingsSelectionStyle(selected: selection == value, horizontal: true))
                .focused($focused, equals: value)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard let index = options.firstIndex(where: { $0.0 == value }) else { return .ignored }
                    let next = (index + (key.key == .leftArrow ? -1 : 1) + options.count) % options.count
                    selection = options[next].0
                    focused = selection
                    return .handled
                }
            }
        }
        .padding(4).background(KMTheme.card, in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
