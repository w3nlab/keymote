import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SriVibeCore

extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value
    }
    func element(_ name: String) -> AXUIElement? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    // Chromium exposes the site on the containing web area for many editable fields.
    var site: String? {
        var current: AXUIElement? = self
        for _ in 0..<12 {
            guard let element = current else { break }
            if element.attribute(kAXRoleAttribute) as? String == "AXWebArea" {
                let url = element.attribute(kAXURLAttribute)
                if let value = url as? URL { return value.host }
                return (url as? String).flatMap { URL(string: $0)?.host }
            }
            current = element.element(kAXParentAttribute)
        }
        return nil
    }

    func settable(_ name: String) -> Bool {
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, name as CFString, &flag) == .success && flag.boolValue
    }
    var selection: CFRange? {
        guard let raw = attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0, range.location < Int.max - range.length else { return nil }
        return range
    }
    func string(at offset: Int, length: Int) -> String? {
        guard length > 0 else { return "" }
        var range = CFRange(location: offset, length: length)
        guard let param = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(self, kAXStringForRangeParameterizedAttribute as CFString, param, &value)
        return value as? String
    }
}

enum InsertionOutcome { case verified, pasteSent, attempted, unsafe, reviewTerminal }

enum TerminalPaste {
    // Writing style overrides alone must never grant terminal paste behavior.
    static let bundles: Set<String> = [
        "com.superlogical.rex", "com.apple.terminal", "com.googlecode.iterm2",
        "com.mitchellh.ghostty", "io.appmakes.otty", "net.kovidgoyal.kitty",
        "org.alacritty", "org.wezfurlong.wezterm", "dev.warp.warp-stable"
    ]

    static func accepts(bundle: String, role: String?, secure: Bool, selectionLength: Int) -> Bool {
        guard !secure, selectionLength == 0, bundles.contains(bundle.lowercased()) else { return false }
        switch role {
        case "AXTextArea", "AXTextField", "AXGroup", "AXScrollArea", "AXWebArea", "AXUnknown", "AXLayoutArea": return true
        case "AXWindow", nil: return bundle.lowercased() == "com.superlogical.rex"
        default: return false
        }
    }

    static func validMultiline(_ text: String) -> Bool {
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
            .subtracting(CharacterSet(charactersIn: "\n"))
        return text.contains("\n") && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.rangeOfCharacter(from: forbidden) == nil
    }

    static func safeLine(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}

@MainActor
protocol VoiceDestination {
    var isForeground: Bool { get }
    var returnAppName: String? { get }
    // nil means no write was attempted and waiting for focus is safe.
    func insertInBackground(_ text: String) -> InsertionOutcome?
    var selected: String { get }
    var editable: Bool { get }
    var terminalPaste: Bool { get }
    func beginTerminalCheck()
    func canPasteTerminal(requiresTUI: Bool) async -> Bool
    var secure: Bool { get }
    var scene: WritingContext { get }
    var tone: VoiceTone { get }
    var subject: Bool { get }
    var screen: NSScreen? { get }
    func sharedContext() -> [String: String]?
    var before: String { get }
    var after: String { get }
    func insert(_ text: String, settings: VoiceConfiguration) async -> InsertionOutcome
}

@MainActor
extension VoiceDestination {
    func checkedInsert(_ text: String, settings: VoiceConfiguration, returning: Bool = false) async -> InsertionOutcome {
        guard isForeground else { return .unsafe }
        guard terminalPaste else { return await insert(text, settings: settings) }
        let payload = text.replacingOccurrences(of: "\r\n", with: "\n")
        let single = TerminalPaste.safeLine(payload)
        guard single || TerminalPaste.validMultiline(payload) else { return .reviewTerminal }
        guard await canPasteTerminal(requiresTUI: returning || !single) else { return .reviewTerminal }
        guard !Task.isCancelled, isForeground else { return .unsafe }
        return await insert(payload, settings: settings)
    }
}

@MainActor
final class VoiceTarget: VoiceDestination {
    private(set) var terminalReason = "terminalUnconfirmed"
    private var initialInput: Task<TerminalInput?, Never>?

    func beginTerminalCheck() {
        guard terminalPaste, initialInput == nil else { return }
        initialInput = Task { [bundle, pid] in
            await TerminalInput.capture(bundle: bundle.lowercased(), pid: pid)
        }
    }

    func canPasteTerminal(requiresTUI: Bool) async -> Bool {
        guard terminalPaste, !Task.isCancelled else { return false }
        // A confirmed Rex TUI must stay on the same pane even for a single line.
        if !requiresTUI && !rexSurface { return true }
        guard let initial = await initialInput?.value else { return !requiresTUI }
        guard let current = await TerminalInput.capture(bundle:bundle.lowercased(),pid:pid) else {
            terminalReason = "terminalProbeUnavailable"
            return false
        }
        if current != initial { terminalReason = "terminalSessionChanged"; return false }
        return true
    }

    let pid: pid_t
    private let application: NSRunningApplication?
    var isForeground: Bool {
        application?.isTerminated == false && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    var returnAppName: String? {
        guard let application, !application.isTerminated else { return nil }
        return application.localizedName ?? application.bundleIdentifier
    }
    let bundle: String
    private let chatGPT: Bool
    let window: AXUIElement?
    let field: AXUIElement?
    let range: CFRange?
    let selected: String
    let before: String
    let after: String
    let secure: Bool
    let scene: WritingContext
    let tone: VoiceTone
    let terminal: Bool
    let terminalPaste: Bool
    private let rexSurface: Bool
    private let terminalTitle: String?
    private let document: String?
    private let windowTitle: String?
    var matchesOriginalWindow: Bool {
        guard isForeground, !secure, !IsSecureEventInputEnabled(), let window,
              let focused = AXUIElementCreateApplication(pid).element(kAXFocusedWindowAttribute),
              CFEqual(window, focused) else { return false }
        return (focused.attribute(kAXDocumentAttribute) as? String) == document &&
            (focused.attribute(kAXTitleAttribute) as? String) == windowTitle
    }
    let subject: Bool
    let screen: NSScreen?
    let count: Int?
    private var reliableContext = false
    func sharedContext() -> [String:String]? {
        guard reliableContext, editable, !bundle.isEmpty, !terminal, !secure, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let window, let field, let range, range.length == 0, let count,
              let selection = field.selection, selection.length == 0, selection.location == range.location,
              field.attribute(kAXNumberOfCharactersAttribute) as? Int == count else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let active = app.element(kAXFocusedWindowAttribute), CFEqual(window,active),
              let focus = app.element(kAXFocusedUIElementAttribute), CFEqual(field,focus),
              field.attribute(kAXSubroleAttribute) as? String != "AXSecureTextField",
              field.attribute("AXProtectedContent") as? Bool != true else { return nil }
        guard field.string(at:range.location-before.utf16.count,length:before.utf16.count) == before,
              field.string(at:range.location,length:after.utf16.count) == after else { return nil }
        return VoicePolicy.context(before,after)
    }

    init(settings: VoiceConfiguration, onSafeFocus: () -> Void = {}) {
        let app = NSWorkspace.shared.frontmostApplication
        application = app
        pid = app?.processIdentifier ?? -1
        let id = app?.bundleIdentifier ?? ""
        bundle = id
        chatGPT = VoicePaste.isChatGPT(bundle: id, executable: app?.executableURL?.lastPathComponent)
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.2)
        let native = WritingContext.detect(id)
        let knownTerminal = TerminalPaste.bundles.contains(id.lowercased())
        terminal = knownTerminal || native == .terminal
        let f = root.element(kAXFocusedUIElementAttribute)
        let secret = (knownTerminal && IsSecureEventInputEnabled()) || (f?.attribute(kAXSubroleAttribute) as? String) == "AXSecureTextField"
            || (f?.attribute("AXProtectedContent") as? Bool) == true
        secure = secret
        if !secret { onSafeFocus() }
        let w = root.element(kAXFocusedWindowAttribute)
        window = w
        windowTitle = w?.attribute(kAXTitleAttribute) as? String
        field = f ?? (knownTerminal ? w : nil)
        document = w?.attribute(kAXDocumentAttribute) as? String
        let documentHost = document.flatMap { URL(string: $0)?.host }
        let host = documentHost ?? (secret || native != .general ? nil : f?.site)
        let style = settings.writingStyle(for: id, host: host)
        scene = style
        tone = settings.tones?[id] ?? .automatic
        let label = style == .email && !secret ? [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute]
            .compactMap { f?.attribute($0) as? String }.joined(separator: " ").lowercased() : ""
        subject = style == .email && (label.contains("subject") || label.contains("主题"))
        let r = secret ? nil : f?.selection
        range = r
        let role = f?.attribute(kAXRoleAttribute) as? String
        terminalPaste = w != nil && TerminalPaste.accepts(bundle: id, role: role, secure: secret, selectionLength: r?.length ?? 0)
        rexSurface = terminalPaste && id.lowercased() == "com.superlogical.rex" && role != "AXTextField"
        terminalTitle = terminalPaste && (role == nil || role == "AXWindow" || role == "AXGroup" || role == "AXUnknown") ? w?.attribute(kAXTitleAttribute) as? String : nil
        let size = secret || terminal ? nil : f?.attribute(kAXNumberOfCharactersAttribute) as? Int
        count = size
        if !terminal, let r, r.length > 0, let f {
            let reported = f.attribute(kAXSelectedTextAttribute) as? String
            if let reported, reported.utf16.count == r.length { selected = reported }
            else if let substring = f.string(at: r.location, length: r.length), substring.utf16.count == r.length { selected = substring }
            else if let value = f.attribute(kAXValueAttribute) as? NSString, r.location + r.length <= value.length {
                selected = value.substring(with: NSRange(location: r.location, length: r.length))
            } else { selected = "" }
        } else { selected = "" }
        let needsContext = settings.ai && settings.preferences.quality != "quick" && r?.length == 0
        if let r, settings.context || needsContext, !terminal, let f {
            let left = min(settings.context ? 500 : 200, r.location)
            let end = r.location + r.length
            let right = min(settings.context ? 300 : 80, max(0, (size ?? end) - end))
            let prefix = f.string(at: r.location - left, length: left)
            let suffix = f.string(at: end, length: right)
            reliableContext = size != nil && end <= (size ?? -1) && prefix?.utf16.count == left &&
                suffix?.utf16.count == right && !(prefix ?? "").contains("\u{FFFD}") && !(suffix ?? "").contains("\u{FFFD}")
            if settings.context, (prefix == nil || suffix == nil || size == nil),
               let value = f.attribute(kAXValueAttribute) as? NSString, end <= value.length {
                before = value.substring(with: NSRange(location: r.location - left, length: left))
                after = value.substring(with: NSRange(location: end, length: min(300, value.length - end)))
            } else {
                before = String((prefix ?? "").suffix(left))
                if size == nil && r.location > 0 {
                    // Some editors expose ranges but no AXNumberOfCharacters.
                    // Probe the next character locally without sharing unverified context.
                    after = f.string(at: end, length: 1) ?? ""
                } else {
                    after = String((suffix ?? "").prefix(right))
                }
            }
        } else if let r, let f, !terminal, r.location > 0, r.location + r.length < (size ?? Int.max) {
            // Local punctuation check for quick dictation. These short boundaries
            // never qualify as reliableContext for sharing with a processor.
            let end = r.location + r.length
            let left = min(8, r.location)
            before = f.string(at: r.location - left, length: left) ?? ""
            after = f.string(at: end, length: size.map { min(8, $0 - end) } ?? 1) ?? ""
        } else { before = ""; after = "" }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        if let pos = w?.attribute(kAXPositionAttribute), let dim = w?.attribute(kAXSizeAttribute),
           CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(dim) == AXValueGetTypeID(),
           AXValueGetValue(pos as! AXValue, .cgPoint, &point), AXValueGetValue(dim as! AXValue, .cgSize, &dimensions) {
            let mid = CGPoint(x: point.x + dimensions.width/2, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y - dimensions.height/2)
            screen = NSScreen.screens.first { $0.frame.contains(mid) }
        } else { screen = nil }
    }

    var editable: Bool {
        guard !terminal, !secure, let field, let range, range.length == 0 || !selected.isEmpty else { return false }
        return field.settable(kAXSelectedTextAttribute) || field.settable(kAXValueAttribute)
            || (field.attribute("AXEditable") as? Bool == true)
    }

    func matches(_ other: VoiceTarget) -> Bool {
        guard let window, let field, let otherWindow = other.window, let otherField = other.field,
              pid == other.pid, bundle == other.bundle, CFEqual(window, otherWindow), CFEqual(field, otherField) else { return false }
        if terminal {
            return terminalPaste && other.terminalPaste && terminalTitle == other.terminalTitle
                && range?.location == other.range?.location
        }
        guard editable, other.editable, document == other.document, let range, let otherRange = other.range else { return false }
        return range.location == otherRange.location && range.length == otherRange.length
            && selected == other.selected && count == other.count && before == other.before && after == other.after
    }

    private func contains(_ text: String) -> Bool {
        guard let field, let range else { return false }
        if let readback = field.string(at: range.location, length: text.utf16.count), readback == text { return true }
        guard let value = field.attribute(kAXValueAttribute) as? NSString,
              range.location <= value.length, text.utf16.count <= value.length - range.location else { return false }
        return value.substring(with: NSRange(location: range.location, length: text.utf16.count)) == text
    }

    // Address the captured AX element directly. Never activate a window,
    // change the selection, replace the entire value or paste in the background.
    func insertInBackground(_ text: String) -> InsertionOutcome? {
        guard !Task.isCancelled, !secure, returnAppName != nil else { return .unsafe }
        guard !chatGPT, !terminal, !isForeground, !IsSecureEventInputEnabled(),
              let window, let field, let range, let count, reliableContext,
              field.settable(kAXSelectedTextAttribute) else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.2)
        guard let currentWindow = root.element(kAXFocusedWindowAttribute),
              let currentField = root.element(kAXFocusedUIElementAttribute) else { return nil }
        guard CFEqual(currentWindow, window), CFEqual(currentField, field),
              (currentWindow.attribute(kAXDocumentAttribute) as? String) == document,
              field.attribute(kAXSubroleAttribute) as? String != "AXSecureTextField",
              field.attribute("AXProtectedContent") as? Bool != true else { return .unsafe }
        guard let current = field.selection,
              let length = field.attribute(kAXNumberOfCharactersAttribute) as? Int else { return nil }
        guard current.location == range.location, current.length == range.length, length == count,
              field.string(at: range.location, length: range.length) == selected,
              field.string(at: range.location - before.utf16.count, length: before.utf16.count) == before,
              field.string(at: range.location + range.length, length: after.utf16.count) == after,
              !Task.isCancelled, !IsSecureEventInputEnabled(),
              let final = field.selection, final.location == range.location, final.length == range.length else {
            return .unsafe
        }
        let result = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        switch result {
        case .success:
            return contains(text) ? .verified : .attempted
        case .attributeUnsupported, .notImplemented, .actionUnsupported:
            return nil
        case .invalidUIElement:
            return .unsafe
        default:
            // A timed-out AX request may already have applied the edit.
            return .attempted
        }
    }

    func insert(_ text: String, settings: VoiceConfiguration) async -> InsertionOutcome {
        if rexSurface, let input = await initialInput?.value {
            // TUI redraws can change the AX cursor, title and accessibility element.
            // checkedInsert has already compared the session, pane and foreground PID.
            guard !Task.isCancelled, isForeground, let window else { return .unsafe }
            let current = VoiceTarget(settings: settings)
            guard current.rexSurface, current.pid == pid, let focused = current.window,
                  CFEqual(window, focused), isForeground, !IsSecureEventInputEnabled(),
                  !Task.isCancelled else { return .unsafe }
            return await input.pasteInRex(text)
        }
        guard !Task.isCancelled, isForeground, !terminal || terminalPaste,
              matches(VoiceTarget(settings: settings)), isForeground, let field else { return .unsafe }
        if !chatGPT, !terminal, field.settable(kAXSelectedTextAttribute) {
            let result = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
            if result == .success { return contains(text) ? .verified : .attempted }
            if result == .cannotComplete { return .attempted }
        }
        return await VoicePaste.perform(text, board: .general, terminal: terminal, chatGPT: chatGPT,
            validate: {
                self.isForeground && self.matches(VoiceTarget(settings: settings))
                    && (!self.chatGPT || !IsSecureEventInputEnabled())
            },
            post: { ActionExecutor().pasteFromClipboard(targetPID: self.pid) },
            verify: { self.contains(text) })
    }
}

@MainActor
enum VoicePaste {
    // Some ChatGPT releases share the Codex identifier. Keep standalone Codex
    // and browser tabs on their existing insertion paths.
    static func isChatGPT(bundle: String, executable: String?) -> Bool {
        bundle == "com.openai.chat" || (bundle == "com.openai.codex" && executable == "ChatGPT")
    }

    static func perform(_ text: String, board: NSPasteboard, terminal: Bool, chatGPT: Bool,
                        validate: () -> Bool, post: () -> Bool,
                        verify: @escaping @MainActor () -> Bool) async -> InsertionOutcome {
        let originalGeneration = board.changeCount
        var saved: [NSPasteboardItem] = []
        for item in board.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return .unsafe }
            }
            saved.append(copy)
        }
        guard !Task.isCancelled, validate(), board.changeCount == originalGeneration else { return .unsafe }
        board.clearContents()
        let written = board.setString(text, forType: .string)
        let generation = board.changeCount
        let sent = written && post()
        // Once posted, the paste cannot be recalled. Always finish restoring the
        // clipboard, even when a new session cancels the caller while awaiting it.
        let verified = await Task { @MainActor in
            defer {
                if board.changeCount == generation {
                    board.clearContents()
                    if !saved.isEmpty { board.writeObjects(saved) }
                }
            }
            guard sent else { return false }
            if terminal {
                // Terminal screens are not editable AX documents. Never read back
                // scrollback or send a second paste just because the cursor moved.
                try? await Task.sleep(for: .milliseconds(350))
                return false
            }
            // ChatGPT can acknowledge the paste before its editor publishes the
            // updated AX value. Poll the original field, never repeat the paste.
            for delay in chatGPT ? [100, 150, 250, 400] : [60, 140, 300] {
                try? await Task.sleep(for: .milliseconds(delay))
                if verify() { return true }
            }
            return false
        }.value
        if terminal && sent { return .pasteSent }
        return verified ? .verified : (sent ? .attempted : .unsafe)
    }
}
