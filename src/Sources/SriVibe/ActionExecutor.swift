import AppKit
import SriVibeCore

final class ActionExecutor {
    private var applicationSwitcherActive = false
    private var volumeTimer: Timer?
    private let mediaEventPoster: (CGEvent) -> Void
    var isApplicationSwitcherActive: Bool { applicationSwitcherActive }

    init(mediaEventPoster: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.mediaEventPoster = mediaEventPoster
    }

    deinit { cancelApplicationSwitcher() }

    func execute(_ action: RemoteAction, for profile: AppProfile, tvApplicationBundleIdentifier: String?) -> String {
        switch action {
        case .none: return "No action assigned"
        case .useDefault: return "Default action unavailable"
        case .toggleVoiceTranscription: return "Voice transcription is handled by Keymote"
        case .arrowUp: key(126); return "Up"
        case .arrowDown: key(125); return "Down"
        case .arrowLeft: key(123); return "Left"
        case .arrowRight: key(124); return "Right"
        case .confirm: key(36); return "Return"
        case .escape: key(53); return "Escape"
        case .delete: key(51); return "Delete"
        case .nextTerminalTab:
            _ = Self.sendTab(next: true, profile: profile)
            return "Next terminal tab"
        case .previousTerminalTab:
            _ = Self.sendTab(next: false, profile: profile)
            return "Previous terminal tab"
        case .togglePlayPause: return postMediaKey(16) ? "Play/Pause" : "Could not create media key events"
        case .toggleMute: return postMediaKey(7) ? "Toggle mute" : "Could not create media key events"
        case .quitApplication: key(12, flags: [.maskCommand]); return "Quit current application"
        case .switchApplication: return beginApplicationSwitcher()
        case .exitApplicationSwitcher: return cancelApplicationSwitcher()
        case .adjustVolumeUp: beginVolumeAdjustment(up: true); return "Increasing system volume"
        case .adjustVolumeDown: beginVolumeAdjustment(up: false); return "Decreasing system volume"
        case .launchSelectedApplication: return activateApplication(bundleIdentifier: tvApplicationBundleIdentifier ?? "com.openai.chat")
        case .activateChatGPT: return "Legacy action unavailable"
        }
    }

    func moveApplicationSwitcherSelection(forward: Bool) -> String {
        guard applicationSwitcherActive else { return "Application switcher is not active" }
        key(48, flags: forward ? [.maskCommand] : [.maskCommand, .maskShift])
        return forward ? "Next application" : "Previous application"
    }

    func confirmApplicationSwitcher() -> String {
        guard applicationSwitcherActive else { return "Application switcher is not active" }
        releaseCommandKey()
        applicationSwitcherActive = false
        return "Selected application"
    }

    func stopVolumeAdjustment() { volumeTimer?.invalidate(); volumeTimer = nil }

    func pasteFromClipboard(targetPID: pid_t? = nil) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
        down.flags = [.maskCommand]
        up.flags = [.maskCommand]
        if let targetPID {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return false }
            down.postToPid(targetPID)
            up.postToPid(targetPID)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    @discardableResult
    func cancelApplicationSwitcher() -> String {
        guard applicationSwitcherActive else { return "Application switcher is not active" }
        key(53, flags: [.maskCommand])
        releaseCommandKey()
        applicationSwitcherActive = false
        return "Cancelled application switch"
    }

    private func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func beginApplicationSwitcher() -> String {
        guard !applicationSwitcherActive else { return "Application switcher is already active" }
        postKey(55, isDown: true, flags: [.maskCommand]) // Left Command
        key(48, flags: [.maskCommand]) // Tab
        applicationSwitcherActive = true
        return "Application switcher: use left/right, centre to select, Back to cancel"
    }

    private func releaseCommandKey() {
        postKey(55, isDown: false) // Left Command
    }

    private func postKey(_ code: CGKeyCode, isDown: Bool, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    private func beginVolumeAdjustment(up: Bool) {
        stopVolumeAdjustment()
        postMediaKey(up ? 0 : 1)
        volumeTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.postMediaKey(up ? 0 : 1) }
    }

    @discardableResult
    private func postMediaKey(_ keyCode: Int) -> Bool {
        guard let events = Self.mediaKeyEvents(keyCode) else { return false }
        for event in events { mediaEventPoster(event) }
        return true
    }

    static func mediaKeyEvents(_ keyCode: Int) -> [CGEvent]? {
        var events: [CGEvent] = []
        for state in [0xA, 0xB] {
            // NX_SYSDEFINED auxiliary keys use 0xA00/0xB00 for down/up.
            // deviceIndependentFlagsMask is a filtering mask, not an event
            // value: using it here incorrectly sets Command/Option/etc.
            guard let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (keyCode << 16) | (state << 8), data2: -1
            )?.cgEvent else { return nil }
            event.setIntegerValueField(.eventSourceUserData, value: NativeMediaEventSuppressor.injectedEventMarker)
            events.append(event)
        }
        return events
    }

    static func sendTab(next: Bool, profile: AppProfile, pid: pid_t? = nil) -> Bool {
        let code: CGKeyCode
        let flags: CGEventFlags
        if profile == .chrome || profile == .edge {
            code = next ? 124 : 123
            flags = [.maskCommand, .maskAlternate]
        } else if profile == .ghostty || profile == .otty || profile == .rex {
            code = next ? 30 : 33
            flags = [.maskCommand, .maskShift]
        } else {
            code = 48
            flags = next ? [.maskControl] : [.maskControl, .maskShift]
        }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = flags
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
        return true
    }

    private func activateApplication(bundleIdentifier: String) -> String {
        let bundleID = bundleIdentifier
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return "Selected application is not installed"
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        return "Opening and activating application"
    }
}
