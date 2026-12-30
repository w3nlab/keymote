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

    static let canvas = adaptive(0x000000, 0xffffff)
    static let rail = adaptive(0x0d0d0d, 0xf5f5f5)
    static let card = adaptive(0x1a1a1a, 0xf0f0f0)
    static let raised = adaptive(0x262626, 0xe4e4e4)
    static let line = adaptive(0x3c3c3c, 0xcccccc)
    static let outline = adaptive(0x7e7e7e, 0x767676)
    static let ink = adaptive(0xffffff, 0x000000)
    static let body = adaptive(0xbbbbbb, 0x515151)
    static let blue = adaptive(0x1c69d4, 0x1c69d4)
    static let success = adaptive(0x0fa336, 0x087528)
    static let danger = adaptive(0xff786e, 0xb41e12)

    static let title = Font.system(size: 32, weight: .bold)
    static let heading = Font.system(size: 14, weight: .bold)
    static let control = Font.system(size: 13, weight: .medium)
    static let note = Font.system(size: 12)
    static let controlHeight: CGFloat = 32
    static let pageGap: CGFloat = 24
    static let inset: CGFloat = 40
    static let column: CGFloat = 760

    struct Signature: View {
        var body: some View {
            HStack(spacing: 0) {
                Color(red: 0, green: 102/255, blue: 177/255)
                KMTheme.blue
                Color(red: 226/255, green: 39/255, blue: 24/255)
            }
            .frame(width: 30, height: 18)
            .transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.4, d: 1, tx: 3.6, ty: 0))
            .frame(width: 38)
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func settingsSurface() -> some View {
        background(KMTheme.card)
            .overlay { Rectangle().strokeBorder(KMTheme.line).allowsHitTesting(false) }
    }

    func sectionHeading() -> some View {
        font(KMTheme.heading).tracking(1.5).textCase(.uppercase)
            .foregroundStyle(KMTheme.ink).accessibilityAddTraits(.isHeader)
    }
}
