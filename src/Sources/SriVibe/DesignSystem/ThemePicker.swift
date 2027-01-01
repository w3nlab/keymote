import SriVibeCore
import SwiftUI

struct ThemePicker: View {
    let selection: AppPalette
    let chinese: Bool
    let select: (AppPalette) -> Void

    private func name(_ palette: AppPalette) -> String {
        switch palette {
        case .graphiteOrange: chinese ? "石墨橙" : "Graphite Orange"
        case .appleNative: chinese ? "苹果原生" : "Apple Native"
        case .midnightBlue: chinese ? "午夜蓝" : "Midnight Blue"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppPalette.allCases, id: \.self) { palette in
                let colors = ThemeColors.colors(for: palette)
                let selected = selection == palette
                Button { select(palette) } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 0) {
                            colors.sidebar
                            colors.selection
                            colors.accent
                        }
                        .frame(width: 39, height: 18)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(KMTheme.ink.opacity(0.15)))
                        Text(name(palette)).font(KMTheme.control).foregroundStyle(KMTheme.ink)
                        Image(systemName: "checkmark").font(.caption.bold())
                            .foregroundStyle(KMTheme.focus).opacity(selected ? 1 : 0)
                    }
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(selected ? KMTheme.raised : KMTheme.card, in: KMTheme.fieldShape)
                    .overlay(KMTheme.fieldShape.strokeBorder(selected ? KMTheme.focus : KMTheme.line,
                                                            lineWidth: selected ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name(palette))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}
