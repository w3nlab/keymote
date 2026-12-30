import SwiftUI

struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let compact: Bool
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
            .foregroundStyle(selected ? KMTheme.ink : KMTheme.body)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: 40)
        }
        .buttonStyle(SettingsSelectionStyle(selected: selected))
        .accessibilityLabel(title)
        .help(title)
    }
}

struct SettingsSelectionStyle: ButtonStyle {
    let selected: Bool
    var inset: CGFloat = 0
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(inset)
            .background(selected ? KMTheme.raised : hovered ? KMTheme.card : Color.clear)
            .overlay(alignment: .leading) {
                if selected { KMTheme.blue.frame(width: 3).allowsHitTesting(false) }
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
