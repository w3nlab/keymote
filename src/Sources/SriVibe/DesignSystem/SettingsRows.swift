import SwiftUI

/// Keep the standard card rhythm. Compact spacing is for dense results only.
struct SettingsList<Content: View>: View {
    var compact = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? KMTheme.denseRowSpacing : KMTheme.sectionSpacing) { content() }
    }
}

extension View {
    /// Apply inside the button so the highlight, focus ring and hit target all
    /// enclose the same padding. A selectable row keeps its inset in the rail.
    func settingsRowContent() -> some View {
        padding(.horizontal, KMTheme.listRowInset)
            .frame(minHeight: KMTheme.controlHeight)
    }
}

/// A full-width action inside a section. Keep the label on the section's content
/// line and let the hit target and hover fill extend into the card's padding.
struct SettingsListRow<Label: View>: View {
    var showsChevron = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) { buttonLabel }
            .buttonStyle(SettingsAction(kind: .row))
            .padding(.horizontal, -KMTheme.listRowInset)
    }

    var buttonLabel: some View {
        HStack(spacing: 8) {
            label().frame(maxWidth: .infinity, alignment: .leading)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(KMTheme.body).accessibilityHidden(true)
            }
        }
        .settingsRowContent()
    }
}

struct SettingsLink: View {
    let title: String
    let value: String
    var icon: NSImage? = nil
    let open: () -> Void

    var body: some View {
        SettingsListRow(showsChevron: true, action: open) {
            SettingsRow(title: title) {
                HStack(spacing: 8) {
                    if let icon {
                        Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                    }
                    Text(value).foregroundStyle(KMTheme.body).lineLimit(1)
                        .truncationMode(.middle).help(value)
                }
            }
        }
    }
}

/// Selection lists live in their own rail. Keep the whole highlight inside its bounds.
struct SettingsSelectableRow<Label: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 9)
                .settingsRowContent()
        }
        .buttonStyle(SettingsSelectionStyle(selected: selected))
    }
}

struct SettingsDisclosureRow<Label: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Binding var expanded: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        SettingsListRow(action: { withAnimation(reduced ? nil : .smooth(duration: 0.22)) { expanded.toggle() } }) {
            HStack(spacing: 8) {
                HStack(spacing: 10) { label() }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                    .font(.caption).foregroundStyle(KMTheme.body).frame(width: 14)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(expanded ? (chinese ? "已展开" : "Expanded") : (chinese ? "已折叠" : "Collapsed"))
    }

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }
}

/// Keep the native DisclosureGroup binding, including expansion owned by a parent.
struct SettingsDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: KMTheme.sectionSpacing) {
            SettingsDisclosureRow(expanded: configuration.$isExpanded) { configuration.label }
            if configuration.isExpanded { configuration.content }
        }
    }
}

struct SettingsEmptyState<Actions: View>: View {
    let title: String
    let symbol: String
    let detail: String?
    @ViewBuilder let actions: () -> Actions

    init(_ title: String, symbol: String, detail: String? = nil,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundStyle(KMTheme.body)
                .accessibilityHidden(true)
            Text(title).font(KMTheme.control).foregroundStyle(KMTheme.ink)
            if let detail { Text(detail).settingsNote() }
            actions()
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }
}
