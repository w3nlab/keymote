import AppKit
import Carbon.HIToolbox
import SriVibeCore

/// The observer owns no document snapshot. Only the inserted range is read back.
@MainActor final class CorrectionObserver {
    private var observer: AXObserver?
    private var deadline: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var read: (() -> String?)?
    private var original = ""
    private var deliver: ((DictionaryEntry) -> Void)?
    private var token = UUID()
    private var activation: NSObjectProtocol?
    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        observer = nil
        token = UUID()
        deadline?.cancel()
        debounce?.cancel()
        deadline = nil
        debounce = nil
        read = nil
        deliver = nil
        original = ""
    }

    func start(_ target: VoiceTarget, text: String, observed: @escaping (Bool) -> Void = { _ in }, receive: @escaping (DictionaryEntry) -> Void) {
        stop()
        guard target.editable, !target.secure, !target.terminal, !target.bundle.isEmpty,
            let window = target.window, let field = target.field, let count = target.count,
            let range = target.range, range.length == 0, range.location <= count,
            (4...512).contains(text.utf16.count), !VoiceLearning.sensitive(text)
        else { return }
        let pid = target.pid
        let root = AXUIElementCreateApplication(pid)
        let app = target.bundle
        AXUIElementSetMessagingTimeout(root, 0.1)
        let paste = NSPasteboard.general.changeCount
        let inspect: () -> String? = {
            guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                let current = root.element(kAXFocusedWindowAttribute), CFEqual(window, current),
                let focus = root.element(kAXFocusedUIElementAttribute), CFEqual(field, focus),
                field.attribute(kAXSubroleAttribute) as? String != "AXSecureTextField",
                field.attribute("AXProtectedContent") as? Bool != true,
                field.attribute("AXMarkedTextRange") == nil,
                NSPasteboard.general.changeCount == paste,
                let size = field.attribute(kAXNumberOfCharactersAttribute) as? Int, size > count,
                size - count <= 512, abs(size - count - text.utf16.count) <= 24,
                let selection = field.selection, selection.location >= range.location,
                selection.location + selection.length <= range.location + (size - count),
                let value = field.string(at: range.location, length: size - count),
                value.utf16.count == size - count
            else { return nil }
            return value
        }
        guard inspect() == text else { return }
        var ref: AXObserver?
        let callback: AXObserverCallback = { observer, _, notification, pointer in
            guard let pointer else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<CorrectionObserver>.fromOpaque(pointer).takeUnretainedValue()
                guard owner.observer === observer else { return }
                let event = notification as String
                if event == kAXSelectedTextChangedNotification || event == kAXValueChangedNotification {
                    owner.changed()
                } else {
                    owner.stop()
                }
            }
        }
        guard AXObserverCreate(pid, callback, &ref) == .success, let ref else { return }
        for (element, name) in [
            (field, kAXValueChangedNotification), (field, kAXSelectedTextChangedNotification),
            (root, kAXFocusedWindowChangedNotification), (root, kAXFocusedUIElementChangedNotification),
        ] {
            guard
                AXObserverAddNotification(ref, element, name as CFString, Unmanaged.passUnretained(self).toOpaque())
                    == .success
            else { return }
        }
        observer = ref
        original = text
        read = inspect
        deliver = { item in
            var word = item
            word.scope = app
            observed(true)
            receive(word)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(ref), .commonModes)
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if let self, self.read?() == self.original { observed(false) }
            self?.stop()
        }
    }
    private func changed() {
        debounce?.cancel()
        let session = token
        debounce = Task { [weak self] in
            guard let self, session == token, !Task.isCancelled else { return }
            guard let value = read?() else {
                stop()
                return
            }
            guard value != original else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled, session == token, read?() == value else { return }
            let base = original
            let result = await Task.detached { VoiceLearning.correction(base, value) }.value
            guard !Task.isCancelled, session == token, read?() == value else { return }
            let callback = deliver
            if let result {
                stop()
                callback?(result)
            }
        }
    }
}
