import SwiftUI

struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let compact: Bool
    var horizontal = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                if !compact { Text(title).lineLimit(1) }
            }
            .font(.system(size: 14, weight: selected ? .semibold : .regular))
            .foregroundStyle(horizontal ? (selected ? KMTheme.brand : KMTheme.body) : (selected ? KMTheme.sidebar : Color.white.opacity(0.88)))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: 40)
        }
        .buttonStyle(SettingsSelectionStyle(selected: selected, horizontal: horizontal, sidebar: !horizontal))
        .accessibilityLabel(title)
        .help(title)
    }
}

struct SettingsSelectionStyle: ButtonStyle {
    let selected: Bool
    var inset: CGFloat = 0
    var horizontal = false
    var sidebar = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = sidebar ? KMTheme.selection : KMTheme.raised
        let hover = sidebar ? Color.white.opacity(0.1) : KMTheme.raised.opacity(0.5)
        let shape = RoundedRectangle(cornerRadius: horizontal || sidebar ? 24 : 10, style: .continuous)
        return configuration.label
            .padding(inset)
            .background(selected ? active : hovered ? hover : Color.clear, in: shape)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
