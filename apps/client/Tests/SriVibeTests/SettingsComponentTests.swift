import AppKit
import SwiftUI
import Testing
@testable import SriVibe

// Read actual points from AppKit instead of comparing device-dependent pixels.
private struct BoundsMarker: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
private func measure<V: View>(_ marker: NSView, in view: V, width: CGFloat) throws -> CGRect {
    let host = NSHostingView(rootView: view.frame(width: width).settingsControls())
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    try #require(marker.isDescendant(of: host))
    let frame = host.convert(marker.bounds, from: marker)
    try #require(frame.width > 0 && frame.height > 0)
    return frame
}

@Test @MainActor func settingsSidebarSizing() throws {
    let cases: [(CGFloat, Bool?, CGFloat)] = [
        (965, nil, 64), (1088, nil, 64), (1089, nil, 188), (1161, nil, 188),
        (965, false, 188), (1161, true, 64)
    ]
    for (width, preference, expected) in cases {
        let marker = NSView()
        let sidebar = SettingsSidebar(windowWidth: width, collapsed: .constant(preference)) { compact in
            SidebarItem(title: "AI 团队", symbol: "person.2", selected: true, compact: compact) {}
        } footer: { _ in
            Image(systemName: "appletvremote.gen4")
        }
        #expect(sidebar.compact == (expected == 64))
        let layout = HStack(spacing: 0) {
            sidebar.background(BoundsMarker(view: marker))
            Color.clear
        }.frame(height: 640)
        let frame = try measure(marker, in: layout, width: width)
        #expect(frame.minX == 0 && frame.width == expected)
        #expect(frame.height == 640)
    }
}

@Test @MainActor func settingsListRowInsets() throws {
    for width: CGFloat in [310, 640, 760] {
        let marker = NSView()
        let row = SettingsListRow(action: {}) {
            Color.clear.frame(height: 16).background(BoundsMarker(view: marker))
        }
        // The button style paints the hover fill over the full button label.
        let inside = try measure(marker, in: row.buttonLabel, width: width)
        #expect(inside.minX == 12)
        #expect(width - inside.maxX == 12)
        #expect(inside.minY == 8)

        let card = SettingsSection(title: "工作台", symbol: "folder") {
            SettingsList { row }
        }
        let resting = try measure(marker, in: card, width: width)
        #expect(resting.minX == 20)
        #expect(width - resting.maxX == 20)
        #expect(resting.minX - inside.minX == 8)
    }
}

@Test @MainActor func settingsSelectableRowDoesNotBleedIntoRail() throws {
    for selected in [true, false] {
        let marker = NSView()
        let row = SettingsSelectableRow(selected: selected, action: {}) {
            Color.clear.frame(height: 16).background(BoundsMarker(view: marker))
        }
        let frame = try measure(marker, in: row, width: 236)
        #expect(frame.minX == 12)
        #expect(236 - frame.maxX == 12)
        #expect(frame.minY >= 8)
    }
}

@Test @MainActor func settingsColumnsStayAligned() throws {
    for width: CGFloat in [680, 840, 974] {
        let marker = NSView()
        let content = Color.clear.frame(height: 32).background(BoundsMarker(view: marker))
        let column = try measure(marker, in: content.settingsColumn(), width: width)
        #expect(column.width == min(width - 80, 760))
        #expect(column.midX == width / 2)
        let card = try measure(marker, in: content.settingsCard().settingsColumn(), width: width)
        #expect(card.minX == column.minX + 20)
        #expect(card.maxX == column.maxX - 20)
        #expect(card.minY == 16)
    }
}

@Test @MainActor func settingsSheetKeepsActionsVisible() throws {
    for lines in [1, 60] {
        let marker = NSView()
        let sheet = SettingsSheet("新建项目", scrolls: true) {
            ForEach(0..<lines, id: \.self) { n in
                SettingsFormField(title: "名称 \(n)", text: .constant(""))
            }
        } footer: {
            Color.clear.frame(height: 32).background(BoundsMarker(view: marker))
        }
        .frame(height: 420)
        let footer = try measure(marker, in: sheet, width: 568)
        #expect(footer.minX == 24 && footer.maxX == 544)
        #expect(footer.height == 32)
        #expect(abs(footer.maxY - 396) < 0.5)
    }
}

@Test @MainActor func settingsFilterAndOptionalChoices() throws {
    let model = SettingsSelector(title: "Model", selection: .constant(String?.none),
                                 choices: ["A", "B"], none: "Follow default") { $0 }
    #expect(model.choices == [nil, "A", "B"])
    #expect(model.name(nil) == "Follow default")
    #expect(model.name("B") == "B")

    for query in ["", String(repeating: "长期项目", count: 25)] {
        let marker = NSView()
        let filter = SettingsFilterBar(title: "Search tasks", query: .constant(query), clearLabel: "Clear") {
            SettingsSelector(title: "Status", selection: .constant("Active"),
                             choices: ["All", "Active", "Done"]) { $0 }
                .fixedSize().background(BoundsMarker(view: marker))
        }
        let frame = try measure(marker, in: filter, width: 236)
        #expect(frame.maxX == 236)
        #expect(frame.height == 32)
        #expect(frame.minX >= 100)
    }
}

@Test @MainActor func settingsCardDisclosureAndLinkSizing() throws {
    let longTitle = String(repeating: "Team project ", count: 10)
    let longValue = String(repeating: "Model name ", count: 10)
    for width: CGFloat in [320, 640] {
        let row = SettingsLink(title: "Teams", value: longValue, open: {})
        let link = NSHostingView(rootView: row.frame(width: width).settingsControls())
        #expect(link.fittingSize == CGSize(width: width, height: 32))
        let expanded = SettingsDisclosureRow(expanded: .constant(true)) {
            Text(longTitle).fixedSize(horizontal: false, vertical: true)
        }
        let wrapped = NSHostingView(rootView: expanded.frame(width: width).settingsControls())
        #expect(wrapped.fittingSize.width == width)
        #expect(wrapped.fittingSize.height >= 32)
    }
}
