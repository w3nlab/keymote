import SwiftUI

enum SettingsTone {
    case neutral, info, success, warning, error

    @MainActor var color: Color {
        switch self {
        case .neutral: KMTheme.body
        case .info: KMTheme.link
        case .success: KMTheme.success
        case .warning: KMTheme.warning
        case .error: KMTheme.danger
        }
    }

    var symbol: String {
        switch self {
        case .neutral, .info: "info.circle"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "exclamationmark.circle"
        }
    }

    @MainActor var background: Color {
        self == .info ? KMTheme.raised.opacity(0.65) : color.opacity(0.11)
    }
}

struct SettingsBadge: View {
    let title: String
    var tone: SettingsTone = .neutral
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(KMTheme.badge)
        .foregroundStyle(tone.color)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(tone.background, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

struct SettingsNotice: View {
    let text: String
    var tone: SettingsTone = .info
    var symbol: String? = nil
    var dismiss: (() -> Void)? = nil
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol ?? tone.symbol).foregroundStyle(tone.color)
                .accessibilityHidden(true)
            Text(text).font(KMTheme.note)
                .foregroundStyle(tone == .info ? KMTheme.body : tone.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(SettingsAction(kind: .icon))
                    .accessibilityLabel(locale.language.languageCode?.identifier == "zh" ? "关闭提示" : "Dismiss")
            }
        }
        .notice(tone: tone)
    }
}

struct SettingsLoading: View {
    var title: String? = nil
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if let title { Text(title).settingsNote() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title ?? (locale.language.languageCode?.identifier == "zh" ? "处理中" : "Working"))
    }
}

struct SettingsMetadataRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(KMTheme.control).foregroundStyle(KMTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().settingsNote().multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
