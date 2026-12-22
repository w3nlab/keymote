import AppKit

/// An on-demand snapshot of one document, never a display or the whole app.
struct PageSnapshot: Sendable {
    let text: String
    let partial: Bool
}

enum PageReader {
    static let limit = 8_000

    struct Body {
        var lines: [String] = []
        var length = 0
        var partial = false

        mutating func append(_ value: String) {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, lines.last != text else { return }
            let remaining = PageReader.limit - length - (lines.isEmpty ? 0 : 1)
            if text.count > remaining { partial = true }
            guard remaining > 0 else { return }
            let excerpt = String(text.prefix(remaining))
            length += excerpt.count + (lines.isEmpty ? 0 : 1)
            lines.append(excerpt)
        }
    }

    // Prefer the focused document. If focus is in browser chrome, require one
    // unambiguous web area in the original window, not the first sidebar/frame.
    @MainActor private static func webArea(
        in window: AXUIElement, focused: AXUIElement?,
        deadline: ContinuousClock.Instant
    ) async -> AXUIElement? {
        var current = focused
        for _ in 0..<24 {
            guard let node = current, !Task.isCancelled, ContinuousClock.now < deadline else { break }
            if node.attribute(kAXRoleAttribute) as? String == "AXWebArea",
                let owner = node.element(kAXWindowAttribute), CFEqual(owner, window)
            {
                return node
            }
            current = node.element(kAXParentAttribute)
        }
        var stack = [window]
        var found: AXUIElement?
        var remaining = 500
        while let node = stack.popLast() {
            guard !Task.isCancelled, remaining > 0, ContinuousClock.now < deadline else { return nil }
            remaining -= 1
            if remaining % 12 == 0 { await Task.yield() }
            AXUIElementSetMessagingTimeout(node, 0.1)
            guard let role = node.attribute(kAXRoleAttribute) as? String else { continue }
            if role == "AXWebArea" {
                guard found == nil else { return nil }
                found = node
                continue
            }
            if ["AXToolbar", "AXMenu", "AXButton", "AXTextField", "AXStaticText", "AXOutline", "AXTable"].contains(role)
            {
                continue
            }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, remaining + 1, &children)
                == .success,
                let items = children as? [AXUIElement]
            {
                stack.append(contentsOf: items.reversed())
            }
        }
        return found
    }

    @MainActor static func read(_ target: VoiceTarget) async -> PageSnapshot? {
        guard !target.terminal, target.matchesOriginalWindow, let window = target.window,
            AXIsProcessTrusted()
        else { return nil }
        let deadline = ContinuousClock.now + .seconds(4)
        guard let document = await webArea(in: window, focused: target.field, deadline: deadline),
            target.matchesOriginalWindow
        else { return nil }
        let url = document.attribute(kAXURLAttribute) as? URL
        var stack = [document]
        var body = Body()
        var visited = 0
        while let node = stack.popLast() {
            if visited >= 1600 || ContinuousClock.now >= deadline {
                body.partial = true
                break
            }
            if visited % 12 == 0 {
                await Task.yield()
                guard !Task.isCancelled, target.isForeground else { return nil }
            }
            visited += 1
            AXUIElementSetMessagingTimeout(node, 0.1)
            guard let role = node.attribute(kAXRoleAttribute) as? String else { continue }
            if [
                "AXToolbar", "AXTabGroupList", "AXMenu", "AXButton", "AXTextField", "AXComboBox",
                "AXSearchField", "AXTextArea", "AXSecureTextField", "AXPasswordField",
            ].contains(role) {
                continue
            }
            guard node.attribute("AXProtectedContent") as? Bool != true,
                node.attribute("AXEditable") as? Bool != true
            else { continue }
            if role == "AXWebArea" && !CFEqual(document, node) { continue }
            if role == "AXStaticText" {
                if let value = node.attribute(kAXValueAttribute) as? String {
                    body.append(value)
                    if body.partial { break }
                }
                continue
            }
            let count = 1600 - visited
            var children: CFArray?
            if count > 0,
                AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, count, &children)
                    == .success,
                let items = children as? [AXUIElement]
            {
                stack.append(contentsOf: items.reversed())
            }
        }
        guard !Task.isCancelled, target.matchesOriginalWindow,
            (document.attribute(kAXURLAttribute) as? URL) == url,
            document.attribute(kAXRoleAttribute) as? String == "AXWebArea",
            body.length >= 20
        else { return nil }
        return PageSnapshot(text: body.lines.joined(separator: "\n"), partial: body.partial)
    }
}
