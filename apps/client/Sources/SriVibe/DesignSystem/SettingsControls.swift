import SwiftUI

struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28, content: content)
                .settingsColumn()
                .padding(.vertical, 38)
        }
        .settingsControls()
    }
}

extension View {
    // Keep pinned headers and split views aligned with scrolling settings pages.
    func settingsColumn() -> some View {
        frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 44)
            .frame(maxWidth: .infinity)
    }

    func settingsControls() -> some View {
        font(.system(size: 13))
            .buttonStyle(SettingsAction())
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(.blue)
    }

    func fieldBorder(focused: Bool = false) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused ? Color.blue : Color.primary.opacity(0.16))
                .allowsHitTesting(false)
        }
    }

    func settingsTitle() -> some View {
        font(.system(size: 24, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    func settingsNote() -> some View {
        font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    func notice() -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).frame(width: 16)
                    Text(title)
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                Divider()
            }
            content()
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { Text(detail).settingsNote() }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            content()
        }
        .frame(minHeight: 28)
    }
}

struct SettingsSwitch: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn).labelsHidden()
        }
    }
}

struct SettingsAction: ButtonStyle {
    enum Kind { case primary, secondary, text, icon, row }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var theme
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let primary = kind == .primary
        let ink: Color = theme == .dark ? .white : .black
        return configuration.label
            .font(.system(size: 13, weight: primary ? .medium : .regular))
            .foregroundStyle(configuration.role == .destructive ? Color.red :
                                primary ? (theme == .dark ? Color.black : .white) :
                                kind == .text ? Color.blue : Color.primary)
            .padding(.horizontal, kind == .row ? 0 : kind == .icon ? 7 : 12)
            .frame(minHeight: 29)
            .background(primary ? ink : ink.opacity(hover && enabled ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 7))
            .overlay { if kind == .secondary { RoundedRectangle(cornerRadius: 7).strokeBorder(ink.opacity(0.15)) } }
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.6 : primary && hover ? 0.85 : 1)
            .onHover { hover = $0 }
    }
}

struct SettingsSelector<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let name: (Value) -> String
    @State private var hovered = false

    @State private var showing = false
    @State private var highlighted: Value?

    var body: some View {
        Button { highlighted = selection; showing = true } label: {
            HStack(spacing: 15) {
                Text(verbatim: name(selection)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
            }
            .padding(.horizontal, 11).frame(height: 30)
            .background(Color.primary.opacity(hovered || showing ? 0.05 : 0.001), in: RoundedRectangle(cornerRadius: 7))
            .fieldBorder(focused: showing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title).accessibilityValue(name(selection))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(choices, id: \.self) { value in
                    Button { choose(value) } label: {
                        HStack(spacing: 15) {
                            Text(verbatim: name(value)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Image(systemName: "checkmark").font(.caption.bold())
                                .opacity(selection == value ? 1 : 0).accessibilityHidden(true)
                        }
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Color.primary.opacity(highlighted == value ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable().focusEffectDisabled()
                    .accessibilityAddTraits(value == selection ? .isSelected : [])
                    .onHover { if $0 { highlighted = value } }
                }
            }
            .font(.system(size: 13))
            .frame(minWidth: 132, maxWidth: 420).fixedSize().padding(6)
            .onExitCommand { showing = false }
            .onKeyPress(keys: [.upArrow, .downArrow, .return], phases: [.down, .repeat]) { key in
                guard !choices.isEmpty else { return .ignored }
                if key.key == .return {
                    choose(highlighted ?? selection)
                } else {
                    let index = choices.firstIndex(of: highlighted ?? selection) ?? 0
                    highlighted = choices[(index + (key.key == .upArrow ? -1 : 1) + choices.count) % choices.count]
                }
                return .handled
            }
        }
    }

    private func choose(_ value: Value) {
        showing = false
        selection = value
    }
}

struct TimingControl: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    var body: some View {
        HStack(spacing: 0) {
            Button { decrease() } label: { Image(systemName: "minus").frame(width: 17) }
                .disabled(value <= range.lowerBound)
            Text("\(value) ms").monospacedDigit().frame(width: 72)
            Button { increase() } label: { Image(systemName: "plus").frame(width: 17) }
                .disabled(value >= range.upperBound)
        }
        .buttonStyle(SettingsAction(kind: .icon))
        .buttonRepeatBehavior(.enabled)
        .fieldBorder()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue("\(value) ms")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { increase() } else { decrease() }
        }
    }

    private func increase() { value = min(value + step, range.upperBound) }
    private func decrease() { value = max(value - step, range.lowerBound) }
}

struct StatusLine: View {
    let title: String
    let color: Color

    init(title: String, active: Bool) {
        self.init(title: title, color: active ? .green : .secondary)
    }

    init(title: String, color: Color) {
        self.title = title
        self.color = color
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).settingsNote()
        }
    }
}

struct SettingsLink: View {
    let title: String
    let value: String
    var icon: NSImage? = nil
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            SettingsRow(title: title) {
                HStack(spacing: 8) {
                    if let icon { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
                    Text(value).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }.padding(.trailing, 6)
            }
        }.buttonStyle(SettingsAction(kind: .row))
    }
}
