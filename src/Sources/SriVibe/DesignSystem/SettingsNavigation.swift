import SwiftUI

struct SettingsTabs<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var symbols: [Value: String] = [:]
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focused: Value?

    var body: some View {
        HStack(spacing: symbols.isEmpty ? 0 : 4) {
            ForEach(options, id: \.0) { value, name in
                let selected = selection == value
                Button { selection = value } label: {
                    if let symbol = symbols[value] {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 9) {
                                Image(systemName: symbol).font(.system(size: 15)).frame(width: 20)
                                    .accessibilityHidden(true)
                                Text(name)
                            }.fixedSize()
                            Text(name).lineLimit(1)
                        }
                        .font(KMTheme.navigation(selected: selected))
                        .foregroundStyle(selected ? KMTheme.brand : KMTheme.body)
                        .padding(.horizontal, 10).frame(height: KMTheme.navigationHeight)
                    } else {
                        Text(name).font(KMTheme.control).lineLimit(1)
                            .foregroundStyle(selected ? KMTheme.brand : KMTheme.body)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: KMTheme.controlHeight)
                    }
                }
                .accessibilityLabel(name)
                .buttonStyle(SettingsSelectionStyle(selected: selection == value, horizontal: true, namespace: highlight))
                .focused($focused, equals: value)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard let index = options.firstIndex(where: { $0.0 == value }) else { return .ignored }
                    let next = (index + (key.key == .leftArrow ? -1 : 1) + options.count) % options.count
                    selection = options[next].0
                    focused = selection
                    return .handled
                }
            }
        }
        .animation(reduced ? nil : .smooth(duration: 0.22), value: selection)
        .padding(symbols.isEmpty ? 4 : 0)
        .background(symbols.isEmpty ? KMTheme.card : Color.clear, in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct SettingsSelectionStyle: ButtonStyle {
    let selected: Bool
    var horizontal = false
    var sidebar = false
    var namespace: Namespace.ID?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = sidebar ? KMTheme.selection : KMTheme.raised
        let hover = sidebar ? KMTheme.colors.sidebarInk.opacity(0.1) : KMTheme.raised.opacity(0.5)
        let shape = horizontal || sidebar ? AnyShape(Capsule()) : AnyShape(KMTheme.rowShape)
        return configuration.label
            .background(!selected && enabled && hovered ? hover : Color.clear, in: shape)
            .animation(reduced ? nil : .easeOut(duration: 0.13), value: hovered)
            .background {
                if selected {
                    if let namespace, !reduced {
                        shape.fill(active).matchedGeometryEffect(id: "selection", in: namespace)
                    } else { shape.fill(active) }
                }
            }
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The default follows window size. A manual choice takes precedence at every width.
struct SettingsSidebar<Items: View, Footer: View>: View {
    let windowWidth: CGFloat
    @Binding var collapsed: Bool?
    @ViewBuilder let items: (Bool) -> Items
    @ViewBuilder let footer: (Bool) -> Footer
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var compact: Bool { collapsed ?? (windowWidth < KMTheme.sidebarBreakpoint) }

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }
    private var toggleTitle: String {
        if compact { return chinese ? "展开侧栏" : "Expand sidebar" }
        return chinese ? "收起侧栏" : "Collapse sidebar"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KMTheme.denseRowSpacing) {
            Button { setCollapsed(!compact) } label: {
                HStack(spacing: 8) {
                    KMTheme.Signature()
                    if !compact {
                        Text("Keymote")
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .foregroundStyle(KMTheme.colors.sidebarInk).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                .padding(.horizontal, compact ? 0 : 6)
                .frame(height: KMTheme.navigationHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsSelectionStyle(selected: false, sidebar: true))
            .accessibilityLabel("Keymote · " + toggleTitle)
            .help(toggleTitle + "  ⌃⌘S")
            .accessibilityIdentifier("settings.sidebar.toggle")
            .keyboardShortcut("s", modifiers: [.command, .control])
            .contextMenu {
                Button { setCollapsed(nil) } label: {
                    let title = chinese ? "跟随窗口宽度" : "Follow window width"
                    if collapsed == nil { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
            .padding(.bottom, KMTheme.panelInset - (KMTheme.navigationHeight - KMTheme.controlHeight))

            items(compact)
            Spacer(minLength: 8)
            footer(compact)
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                .padding(.horizontal, compact ? 0 : 10)
                .frame(minHeight: KMTheme.navigationHeight)
        }
        .padding(.horizontal, 12)
        .padding(.top, 45)
        .padding(.bottom, 12)
        .frame(width: compact ? KMTheme.sidebarIconWidth : KMTheme.sidebarWidth)
        .background(KMTheme.sidebar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chinese ? "主侧栏" : "Main sidebar")
    }

    private func setCollapsed(_ value: Bool?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { collapsed = value }
    }
}

struct SidebarItem: View {
    let title: String
    let symbol: String
    let selected: Bool
    let compact: Bool
    var namespace: Namespace.ID? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selected && KMTheme.current.palette == .graphiteOrange
                        ? KMTheme.colors.signal : (selected ? KMTheme.colors.selectedInk : KMTheme.colors.sidebarInk.opacity(0.88)))
                if !compact { Text(title).lineLimit(1) }
            }
            .font(KMTheme.navigation(selected: selected))
            .foregroundStyle(selected ? KMTheme.colors.selectedInk : KMTheme.colors.sidebarInk.opacity(0.88))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: KMTheme.navigationHeight)
        }
        .buttonStyle(SettingsSelectionStyle(selected: selected, sidebar: true, namespace: namespace))
        .accessibilityLabel(title)
        .help(title)
    }
}
