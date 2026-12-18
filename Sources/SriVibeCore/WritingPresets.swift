import Foundation

/// Display order in the app picker. Presets never grant input or terminal access.
public struct WritingPreset: Sendable {
    public let bundle: String
    public let style: WritingContext

    private init(_ bundle: String, _ style: WritingContext) {
        self.bundle = bundle
        self.style = style
    }

    public static let common: [Self] = [
        .init("com.superlogical.rex", .coding),
        .init("io.appmakes.otty", .coding),
        .init("com.openai.codex", .coding),
        .init("com.todesktop.230313mzl4w4u92", .coding),
        .init("com.microsoft.VSCode", .development),
        .init("com.apple.dt.Xcode", .development),
        .init("dev.zed.Zed", .development),
        .init("com.openai.chat", .assistant),
        .init("com.anthropic.claudefordesktop", .assistant),
        .init("ru.keepcoder.Telegram", .chat),
        .init("org.telegram.desktop", .chat),
        .init("com.tencent.xinWeChat", .chat),
        .init("net.whatsapp.WhatsApp", .chat),
        .init("com.apple.MobileSMS", .chat),
        .init("com.apple.iChat", .chat),
        .init("com.tinyspeck.slackmacgap", .chat),
        .init("com.microsoft.teams2", .chat),
        .init("com.hnc.Discord", .chat),
        .init("com.electron.lark", .chat),
        .init("com.apple.mail", .email),
        .init("com.microsoft.Outlook", .email),
        .init("com.apple.Notes", .notes),
        .init("md.obsidian", .notes),
        .init("abnerworks.Typora", .notes),
        .init("notion.id", .document),
        .init("com.apple.TextEdit", .document),
        .init("com.apple.iWork.Pages", .document),
        .init("com.apple.Pages", .document),
        .init("com.microsoft.Word", .document),
        .init("com.apple.Terminal", .terminal),
        .init("com.googlecode.iterm2", .terminal),
        .init("com.mitchellh.ghostty", .terminal),
        .init("org.wezfurlong.wezterm", .terminal),
        .init("com.apple.Safari", .general),
        .init("com.google.Chrome", .general),
        .init("com.microsoft.edgemac", .general),
        .init("org.mozilla.firefox", .general),
        .init("company.thebrowser.Browser", .general)
    ]

    private static let lookup = Dictionary(uniqueKeysWithValues: common.map { ($0.bundle.lowercased(), $0.style) })

    public static func style(for bundle: String) -> WritingContext? {
        lookup[bundle.lowercased()]
    }
}

extension VoiceConfiguration {
    public func writingStyle(for bundle: String, host: String? = nil) -> WritingContext {
        if let manual = styles[bundle] { return manual }
        if let preset = WritingPreset.style(for: bundle), preset != .general { return preset }
        return WritingContext.detect(bundle, host: host)
    }
}
