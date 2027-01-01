import SwiftUI

/// Both pinned and scrolling page content use the same column, including split panes.
struct SettingsPage<Header: View, Content: View>: View {
    private let header: Header
    private let content: Content
    private let scrolls: Bool
    private let scrollID: String?

    init(scrolls: Bool = true, scrollID: String? = nil,
         @ViewBuilder header: () -> Header = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.scrolls = scrolls
        self.scrollID = scrollID
        self.header = header()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            if Header.self != EmptyView.self {
                VStack(alignment: .leading, spacing: KMTheme.sectionSpacing) { header }
                    .settingsColumn()
                    .padding(.top, KMTheme.inset)
                    .padding(.bottom, KMTheme.pageGap)
            }
            if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: KMTheme.pageGap) { content }
                        .settingsColumn()
                        .padding(.top, Header.self == EmptyView.self ? KMTheme.inset : 0)
                        .padding(.bottom, KMTheme.inset)
                }
                .id(scrollID)
            } else {
                content.settingsColumn().padding(.bottom, KMTheme.panelInset)
            }
        }
        .settingsControls()
    }
}

struct SettingsPageHeader<Context: View, Actions: View>: View {
    private let title: String
    private let context: Context
    private let actions: Actions

    init(_ title: String, @ViewBuilder context: () -> Context = { EmptyView() },
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.context = context()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).settingsTitle().fixedSize()
            context
            Spacer(minLength: 2)
            actions
        }
    }
}

struct SettingsSection<Actions: View, Content: View>: View {
    private let title: String
    private let symbol: String
    private let actions: Actions
    private let content: Content

    init(title: String, symbol: String, @ViewBuilder actions: () -> Actions = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KMTheme.sectionSpacing) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
                    Text(title)
                }.sectionHeading()
                if Actions.self != EmptyView.self {
                    Spacer(minLength: 0)
                    actions
                }
            }
            content
        }
        .settingsCard()
    }
}

struct SettingsSplitView<Sidebar: View, Detail: View>: View {
    let sidebarWidth: CGFloat
    var spacing: CGFloat = KMTheme.pageGap
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            sidebar().frame(width: sidebarWidth)
            KMTheme.line.frame(width: 1)
            detail().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The caller owns validation, confirmation, keyboard shortcuts and dismissal.
/// Use scrolls for a long form in a fixed-height sheet. Lists with their own
/// scroll view and editors with an intrinsic height keep their native scrolling.
struct SettingsSheet<Actions: View, Content: View, Footer: View>: View {
    private let title: String
    private let scrolls: Bool
    private let actions: Actions
    private let content: Content
    private let footer: Footer

    init(_ title: String, scrolls: Bool = false,
         @ViewBuilder actions: () -> Actions = { EmptyView() },
         @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.title = title
        self.scrolls = scrolls
        self.actions = actions()
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(title).panelTitleStyle().lineLimit(2).layoutPriority(1)
                Spacer(minLength: 0)
                actions
            }
            KMTheme.line.frame(height: 1)
            if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: KMTheme.sectionSpacing) { content }
                        .padding(3).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                content
            }
            if Footer.self != EmptyView.self {
                KMTheme.line.frame(height: 1)
                footer
            }
        }
        .padding(KMTheme.panelInset)
        .settingsControls()
    }
}
