import SwiftUI

struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KMTheme.pageGap, content: content)
                .settingsColumn()
                .padding(.vertical, KMTheme.inset)
        }
        .settingsControls()
    }
}

extension View {
    // Keep pinned headers and split views aligned with scrolling settings pages.
    func settingsColumn() -> some View {
        frame(maxWidth: KMTheme.column, alignment: .leading)
            .padding(.horizontal, KMTheme.inset)
            .frame(maxWidth: .infinity)
    }

    func settingsControls() -> some View {
        font(.system(size: 13))
            .buttonStyle(SettingsAction())
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(KMTheme.accent)
            .background(KMTheme.canvas)
    }

    func fieldBorder(focused: Bool = false) -> some View {
        overlay {
            KMTheme.fieldShape
                .strokeBorder(focused ? KMTheme.focus : KMTheme.outline, lineWidth: focused ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    func settingsTitle() -> some View {
        font(KMTheme.title).tracking(-0.2).foregroundStyle(KMTheme.brand).accessibilityAddTraits(.isHeader)
    }

    func settingsNote() -> some View {
        font(KMTheme.note).foregroundStyle(KMTheme.body)
            .fixedSize(horizontal: false, vertical: true)
    }

    func notice() -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(KMTheme.raised.opacity(0.65), in: KMTheme.cardShape)
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
                Text(title)
            }
            .sectionHeading()
            content()
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSurface()
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(KMTheme.control)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let primary = kind == .primary && !destructive
        let active = enabled && hover
        let tint = destructive ? KMTheme.danger : KMTheme.link
        let fill = primary ? (active ? KMTheme.accentHover : KMTheme.accent) :
            active ? tint.opacity(0.09) : Color.clear
        let shape = RoundedRectangle(cornerRadius: kind == .row ? 8 : 50, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: kind == .row ? .medium : .semibold))
            .foregroundStyle(primary ? Color.white : kind == .row && !destructive ? KMTheme.ink : tint)
            .underline(kind == .text && active)
            .padding(.horizontal, kind == .row ? 0 : kind == .icon ? 8 : 13)
            .frame(minHeight: KMTheme.controlHeight)
            .background(fill, in: shape)
            .overlay {
                if kind == .secondary || (kind == .primary && destructive) {
                    shape.strokeBorder(tint).allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion && kind != .row ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: configuration.isPressed)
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
    @Environment(\.locale) private var locale

    private var displayedName: String {
        let label = name(selection)
        guard label.isEmpty else { return label }
        let chinese = locale.language.languageCode?.identifier == "zh"
        if choices.isEmpty { return chinese ? "暂无选项" : "No options" }
        return chinese ? "请选择" : "Select…"
    }

    var body: some View {
        Button { highlighted = selection; showing = true } label: {
            HStack(spacing: 16) {
                Text(verbatim: displayedName).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).frame(height: KMTheme.controlHeight)
            .background(hovered || showing ? KMTheme.raised : KMTheme.card, in: KMTheme.fieldShape)
            .fieldBorder(focused: showing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .disabled(choices.isEmpty)
        .accessibilityLabel(title).accessibilityValue(displayedName)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            Group {
                if choices.count > 10 {
                    ScrollViewReader { proxy in
                        ScrollView {
                            rows
                        }
                        .frame(width: 320, height: 300)
                        .onAppear { proxy.scrollTo(selection, anchor: .center) }
                        .onChange(of: highlighted) { _, value in
                            if let value { proxy.scrollTo(value) }
                        }
                    }
                } else {
                    rows.frame(minWidth: 132, maxWidth: 420).fixedSize()
                }
            }
            .font(.system(size: 13)).padding(4).background(KMTheme.rail)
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

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(choices, id: \.self) { value in
                Button { choose(value) } label: {
                    HStack(spacing: 16) {
                        Text(verbatim: name(value)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark").font(.caption.bold())
                            .opacity(selection == value ? 1 : 0).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 9).frame(height: 28)
                    .background(highlighted == value ? KMTheme.raised : Color.clear, in: KMTheme.fieldShape)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable().focusEffectDisabled()
                .accessibilityAddTraits(value == selection ? .isSelected : [])
                .onHover { if $0 { highlighted = value } }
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
        self.init(title: title, color: active ? KMTheme.success : KMTheme.outline)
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
    var leadingInset: CGFloat = 0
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
            .padding(.leading, leadingInset)
        }.buttonStyle(SettingsAction(kind: .row))
    }
}
