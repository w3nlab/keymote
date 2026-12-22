import SwiftUI

struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let compact: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                if !compact { Text(title).lineLimit(1) }
            }
            .font(.system(size: 14, weight: selected ? .semibold : .regular))
            .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.76))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: 37)
            .background(Color.primary.opacity(selected ? 0.09 : hovered ? 0.045 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(title)
    }
}
