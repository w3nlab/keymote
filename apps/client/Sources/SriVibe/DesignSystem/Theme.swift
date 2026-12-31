import SwiftUI

enum KMTheme {
    // Resolve at draw time so a window can switch appearance without recreating its views.
    private static func adaptive(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    // The sidebar and filled controls keep their own light-on-dark contrast in either appearance.
    static let sidebar = Color(red: 47/255, green: 63/255, blue: 82/255)
    static let selection = Color(red: 211/255, green: 228/255, blue: 243/255)
    static let accent = Color(red: 65/255, green: 103/255, blue: 144/255)
    static let accentHover = Color(red: 53/255, green: 84/255, blue: 119/255)

    static let canvas = adaptive(0x1c2531, 0xf6f3ee)
    static let rail = adaptive(0x222f3e, 0xedeae5)
    static let card = adaptive(0x293749, 0xffffff)
    static let raised = adaptive(0x3a526b, 0xd3e4f3)
    static let line = adaptive(0x46576b, 0xdcdfe2)
    static let outline = adaptive(0x90a5bb, 0x808e9c)
    static let ink = adaptive(0xf2f5f9, 0x263443)
    static let body = adaptive(0xc1cddd, 0x536376)
    static let brand = adaptive(0xd3e4f3, 0x2f3f52)
    static let focus = adaptive(0x9bc5f0, 0x416790)
    static let sidebarSuccess = Color(red: 125/255, green: 217/255, blue: 179/255)
    static let success = adaptive(0x7dd9b3, 0x217555)
    static let warning = adaptive(0xffc48a, 0x924411)
    static let link = adaptive(0xb4d7fa, 0x365e88)
    static let positiveText = success
    static let danger = adaptive(0xffaaa7, 0xb52936)

    static let title = Font.system(size: 26, weight: .semibold, design: .rounded)
    static let panelTitle = Font.system(size: 21, weight: .semibold, design: .rounded)
    static let heading = Font.system(size: 16, weight: .semibold, design: .rounded)
    static let text = Font.system(size: 13)
    static let control = Font.system(size: 13, weight: .medium)
    static let button = Font.system(size: 13, weight: .semibold)
    static let badge = Font.system(size: 12, weight: .medium)
    static func navigation(selected: Bool) -> Font {
        .system(size: 14, weight: selected ? .semibold : .regular)
    }
    static let note = Font.system(size: 12)
    static let controlHeight: CGFloat = 32
    static let listRowInset: CGFloat = 12
    static let denseRowSpacing: CGFloat = 4
    static let sectionInset: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
    static let panelInset: CGFloat = 24
    static let pageGap: CGFloat = 20
    static let inset: CGFloat = 40
    static let column: CGFloat = 760
    static let cardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    static let fieldShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    static let rowShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    static let sidebarWidth: CGFloat = 188
    static let sidebarIconWidth: CGFloat = 64
    static let sidebarBreakpoint: CGFloat = 1089
    static let navigationHeight: CGFloat = 40
    static let fieldInset: CGFloat = 12

    struct Signature: View {
        var body: some View {
            Image(systemName: "waveform")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KMTheme.sidebar)
                .frame(width: 34, height: 34)
                .background(KMTheme.selection, in: Circle())
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func settingsCard() -> some View {
        disclosureGroupStyle(SettingsDisclosureStyle())
            .padding(.horizontal, KMTheme.sectionInset)
            .padding(.vertical, KMTheme.sectionSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsSurface()
    }

    func settingsSurface() -> some View {
        background {
            KMTheme.cardShape.fill(KMTheme.card)
                .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
                .shadow(color: .black.opacity(0.04), radius: 6, y: 3)
        }
    }

    func sectionHeading() -> some View {
        font(KMTheme.heading).tracking(-0.15)
            .foregroundStyle(KMTheme.brand).accessibilityAddTraits(.isHeader)
    }
}
