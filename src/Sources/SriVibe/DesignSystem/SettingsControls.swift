import SwiftUI

extension View {
    // Keep pinned headers and split views aligned with scrolling settings pages.
    func settingsColumn() -> some View {
        frame(maxWidth: KMTheme.column, alignment: .leading)
            .padding(.horizontal, KMTheme.inset)
            .frame(maxWidth: .infinity)
    }

    func settingsControls() -> some View {
        font(KMTheme.text)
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

    func notice(tone: SettingsTone = .info) -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.background, in: KMTheme.cardShape)
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: KMTheme.sectionSpacing) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(KMTheme.control).foregroundStyle(KMTheme.ink)
                if let detail { Text(detail).settingsNote() }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            content()
        }
        .frame(minHeight: KMTheme.controlHeight)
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
        let fill = primary ? (active ? KMTheme.accentHover : KMTheme.primaryFill) :
            active ? tint.opacity(0.09) : Color.clear
        let shape = kind == .row ? AnyShape(KMTheme.rowShape) : AnyShape(Capsule())
        return configuration.label
            .font(kind == .row ? KMTheme.control : KMTheme.button)
            .foregroundStyle(primary ? Color.white : kind == .row && !destructive ? KMTheme.ink : tint)
            .underline(kind == .text && active)
            .padding(.horizontal, kind == .row ? 0 : kind == .icon ? 8 : 13)
            .frame(minHeight: KMTheme.controlHeight)
            .background(fill, in: shape)
            .overlay {
                if kind == .secondary || (kind == .primary && destructive) {
                    Capsule().strokeBorder(tint).clipShape(Capsule()).allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion && kind != .row ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover)
            .onHover { hover = $0 }
    }
}

struct SettingsSelector<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    var filterable = false
    let name: (Value) -> String
    @State private var hovered = false

    @State private var showing = false
    @Environment(\.locale) private var locale

    private var displayedName: String {
        let label = name(selection)
        guard label.isEmpty else { return label }
        let chinese = locale.language.languageCode?.identifier == "zh"
        if choices.isEmpty { return chinese ? "暂无选项" : "No options" }
        return chinese ? "请选择" : "Select…"
    }

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 16) {
                Text(verbatim: displayedName).font(KMTheme.text).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
            }
            .padding(.horizontal, KMTheme.fieldInset).frame(height: KMTheme.controlHeight)
            .background(hovered || showing ? KMTheme.raised : KMTheme.card, in: KMTheme.fieldShape)
            .fieldBorder(focused: showing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .disabled(choices.isEmpty)
        .accessibilityLabel(title).accessibilityValue(displayedName)
        .popover(isPresented: $showing, arrowEdge: .bottom) { menuContent }
    }

    var menuContent: SettingsChoiceMenu<Value> {
        SettingsChoiceMenu(selection: $selection, choices: choices, filterable: filterable, name: name) {
            showing = false
        }
    }
}

struct SettingsChoiceMenu<Value: Hashable>: View {
    @Binding var selection: Value
    let choices: [Value]
    let filterable: Bool
    let name: (Value) -> String
    let close: () -> Void
    @Environment(\.locale) private var locale
    @State private var highlighted: Value?
    @State private var query = ""

    func matching(_ query: String) -> [Value] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard filterable, choices.count > 10, !term.isEmpty else { return choices }
        return choices.filter { name($0).localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let chinese = locale.language.languageCode?.identifier == "zh"
        let visible = matching(query)
        return VStack(spacing: 4) {
            if choices.count > 10 {
                if filterable {
                    TextField(chinese ? "搜索模型" : "Search models", text: $query)
                        .textFieldStyle(.roundedBorder).padding(4)
                        .frame(width: 320)
                        .onChange(of: query) { highlighted = visible.first }
                        .onSubmit { chooseHighlighted(in: visible) }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        if visible.isEmpty {
                            Text(chinese ? "没有匹配的模型" : "No matching models").settingsNote().padding()
                        } else {
                            rows(visible)
                        }
                    }
                    .frame(width: 320, height: 300)
                    .onAppear { proxy.scrollTo(selection, anchor: .center) }
                    .onChange(of: highlighted) { _, value in
                        if let value { proxy.scrollTo(value) }
                    }
                }
            } else {
                rows(visible).frame(minWidth: 132, maxWidth: 420).fixedSize()
            }
        }
        .font(KMTheme.text).padding(4).background(KMTheme.rail)
        .onAppear { highlighted = selection }
        .onExitCommand(perform: close)
        .onKeyPress(keys: [.upArrow, .downArrow, .return], phases: [.down, .repeat]) { key in
            guard !visible.isEmpty else { return .ignored }
            if key.key == .return {
                chooseHighlighted(in: visible)
            } else {
                let index = visible.firstIndex(of: highlighted ?? selection) ?? 0
                highlighted = visible[(index + (key.key == .upArrow ? -1 : 1) + visible.count) % visible.count]
            }
            return .handled
        }
    }

    func chooseHighlighted(in visible: [Value]) {
        guard let first = visible.first else { return }
        let value = highlighted ?? selection
        choose(visible.contains(value) ? value : first)
    }

    private func rows(_ choices: [Value]) -> some View {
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
        close()
        selection = value
    }
}

extension SettingsSelector {
    /// A selectable nil represents following the default, not a missing choice.
    init<Option: Hashable>(title: String, selection: Binding<Option?>, choices: [Option],
                           none: String, filterable: Bool = false, name: @escaping (Option) -> String) where Value == Option? {
        self.init(title: title, selection: selection, choices: [nil] + choices.map { Optional.some($0) }, filterable: filterable) {
            $0.map(name) ?? none
        }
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
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(title).monospacedDigit().settingsNote()
        }
        .accessibilityElement(children: .combine)
    }
}
