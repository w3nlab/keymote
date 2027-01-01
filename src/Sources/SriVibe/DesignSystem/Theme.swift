import SriVibeCore
import SwiftUI

@MainActor @Observable
final class ThemeSelection {
    var palette: AppPalette = .midnightBlue
}

struct ThemeColors {
    // Resolve at draw time so a window can switch appearance without recreating its views.
    fileprivate static func adaptive(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    private static func solid(_ rgb: Int) -> Color { adaptive(rgb, rgb) }

    let sidebar, sidebarInk, selection, selectedInk, accent, accentHover: Color
    let canvas, rail, card, raised, line, outline, ink, body, brand, focus, link: Color
    let heroStart, heroEnd, heroDetail, signal: Color

    static let midnightBlue = ThemeColors(
        sidebar: solid(0x2f3f52), sidebarInk: .white, selection: solid(0xd3e4f3), selectedInk: solid(0x2f3f52),
        accent: solid(0x416790), accentHover: solid(0x355477),
        canvas: adaptive(0x1c2531, 0xf6f3ee), rail: adaptive(0x222f3e, 0xedeae5),
        card: adaptive(0x293749, 0xffffff), raised: adaptive(0x3a526b, 0xd3e4f3),
        line: adaptive(0x46576b, 0xdcdfe2), outline: adaptive(0x90a5bb, 0x808e9c),
        ink: adaptive(0xf2f5f9, 0x263443), body: adaptive(0xc1cddd, 0x536376),
        brand: adaptive(0xd3e4f3, 0x2f3f52), focus: adaptive(0x9bc5f0, 0x416790),
        link: adaptive(0xb4d7fa, 0x365e88), heroStart: solid(0x2f3f52), heroEnd: solid(0x416790),
        heroDetail: solid(0xd3e4f3), signal: solid(0x91ceff))

    static let graphiteOrange = ThemeColors(
        sidebar: adaptive(0x1c1c1c, 0xebebe8), sidebarInk: adaptive(0xf5f5f5, 0x191919),
        selection: adaptive(0x393939, 0x191919), selectedInk: .white,
        accent: adaptive(0xff7133, 0xff5c14), accentHover: solid(0x484848),
        canvas: adaptive(0x141414, 0xf5f5f3), rail: adaptive(0x1c1c1c, 0xebebe8),
        card: adaptive(0x242424, 0xffffff), raised: adaptive(0x543222, 0xffe6d9),
        line: adaptive(0x353535, 0xe5e5e3), outline: adaptive(0x969696, 0x858580),
        ink: adaptive(0xf5f5f5, 0x191919), body: adaptive(0xb7b7b7, 0x60605c),
        brand: adaptive(0xfff5ee, 0x191919), focus: adaptive(0xff8b55, 0xc74408),
        link: adaptive(0xffa278, 0xa63707), heroStart: solid(0x191919), heroEnd: solid(0x373330),
        heroDetail: solid(0xebe4de), signal: solid(0xff5c14))

    static let appleNative = ThemeColors(
        sidebar: adaptive(0x252528, 0xe8e8ed), sidebarInk: .primary,
        selection: Color(nsColor: .selectedContentBackgroundColor), selectedInk: Color(nsColor: .alternateSelectedControlTextColor),
        accent: Color(nsColor: .controlAccentColor), accentHover: Color(nsColor: .controlAccentColor).opacity(0.85),
        canvas: adaptive(0x1c1c1e, 0xf5f5f7), rail: adaptive(0x252528, 0xededf2),
        card: adaptive(0x2c2c2e, 0xffffff), raised: Color(nsColor: .controlAccentColor).opacity(0.16),
        line: Color(nsColor: .separatorColor), outline: Color(nsColor: .secondaryLabelColor),
        ink: .primary, body: Color(nsColor: .secondaryLabelColor), brand: .primary,
        focus: Color(nsColor: .controlAccentColor), link: Color(nsColor: .linkColor),
        heroStart: solid(0x1e314a), heroEnd: solid(0x175eb6), heroDetail: solid(0xe1efff),
        signal: Color(nsColor: .systemBlue))

    static func colors(for palette: AppPalette) -> ThemeColors {
        switch palette {
        case .graphiteOrange: .graphiteOrange
        case .appleNative: .appleNative
        case .midnightBlue: .midnightBlue
        }
    }
}

enum KMTheme {
    @MainActor static let current = ThemeSelection()
    @MainActor static var colors: ThemeColors { .colors(for: current.palette) }
    @MainActor static var sidebar: Color { colors.sidebar }
    @MainActor static var selection: Color { colors.selection }
    @MainActor static var accent: Color { colors.accent }
    @MainActor static var accentHover: Color { colors.accentHover }
    @MainActor static var canvas: Color { colors.canvas }
    @MainActor static var rail: Color { colors.rail }
    @MainActor static var card: Color { colors.card }
    @MainActor static var raised: Color { colors.raised }
    @MainActor static var line: Color { colors.line }
    @MainActor static var outline: Color { colors.outline }
    @MainActor static var ink: Color { colors.ink }
    @MainActor static var body: Color { colors.body }
    @MainActor static var brand: Color { colors.brand }
    @MainActor static var focus: Color { colors.focus }
    @MainActor static var link: Color { colors.link }
    @MainActor static var primaryFill: Color {
        current.palette == .graphiteOrange ? ThemeColors.adaptive(0x505050, 0x191919) : accent
    }
    @MainActor static var sidebarSuccess: Color {
        current.palette == .midnightBlue ? Color(red: 125/255, green: 217/255, blue: 179/255) : success
    }
    static let success = ThemeColors.adaptive(0x7dd9b3, 0x217555)
    static let warning = ThemeColors.adaptive(0xffc48a, 0x924411)
    static let positiveText = success
    static let danger = ThemeColors.adaptive(0xffaaa7, 0xb52936)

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
                .foregroundStyle(KMTheme.colors.selectedInk)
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
