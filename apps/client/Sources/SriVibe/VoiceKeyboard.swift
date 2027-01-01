import AppKit
import SriVibeCore

@MainActor
final class GlobalVoiceShortcutMonitor {
    private struct Hook {
        let port: CFMachPort
        let source: CFRunLoopSource
    }
    private var hooks: [Hook] = []
    private static let systemDefined = CGEventType(rawValue: 14)!
    private var fn = VoiceShortcut()
    private static func isGlobe(_ code: Int) -> Bool { code == 63 || code == 179 }
    private var lastRelease: (code: Int, time: TimeInterval)?
    private var swallowed = Set<Int>()
    var send: ((VoiceIntent) -> Void)?
    var prepareInput: ((Bool) -> Void)?
    var bindings = [String:VoiceMode]()
    var active = false
    var translating = false
    var preview = false
    var canFollowUp = false

    func start() -> Bool {
        if !hooks.isEmpty { return true }
        let keys: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let all = keys + [Self.systemDefined, .otherMouseDown, .otherMouseUp]
        func install(_ location: CGEventTapLocation, _ events: [CGEventType], _ callback: CGEventTapCallBack) {
            let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            guard let port = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
                CFMachPortInvalidate(port)
                return
            }
            hooks.append(Hook(port: port, source: source))
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
        }
        let primary: CGEventTapCallBack = { _, type, event, pointer in
            let monitor = Unmanaged<GlobalVoiceShortcutMonitor>.fromOpaque(pointer!).takeUnretainedValue()
            let suppressed = MainActor.assumeIsolated { monitor.handle(type, event) }
            return suppressed ? nil : Unmanaged.passUnretained(event)
        }
        install(.cghidEventTap, all, primary)
        if hooks.isEmpty {
            install(.cgSessionEventTap, all, primary)
        } else {
            // A consumed HID edge cannot propagate. Catch Fn events originating later
            // in the session without running ordinary shortcuts a second time.
            install(.cgSessionEventTap, keys) { _, type, event, pointer in
                let monitor = Unmanaged<GlobalVoiceShortcutMonitor>.fromOpaque(pointer!).takeUnretainedValue()
                let suppressed = MainActor.assumeIsolated { monitor.handle(type, event, fnOnly: true) }
                return suppressed ? nil : Unmanaged.passUnretained(event)
            }
        }
        return !hooks.isEmpty
    }

    func stop() {
        for hook in hooks {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), hook.source, .commonModes)
            CFMachPortInvalidate(hook.port)
        }
        hooks.removeAll()
        prepareInput?(false)
        fn = VoiceShortcut()
        lastRelease = nil
        swallowed.removeAll()
    }

    private func fire(_ mode: VoiceMode?) {
        guard let mode else { return }
        if active {
            if canFollowUp && (mode == .edit || mode == .dictate) { send?(.start(.edit)) }
            else if mode == .translate && translating { send?(.nextLanguage) }
            else if mode == .dictate { send?(.finish) }
        } else { send?(.start(mode)) }
    }
    func handle(_ type: CGEventType, _ event: CGEvent, fnOnly: Bool = false) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            prepareInput?(false)
            fn = VoiceShortcut(); lastRelease = nil; swallowed.removeAll()
            for hook in hooks where !CGEvent.tapIsEnabled(tap: hook.port) {
                CGEvent.tapEnable(tap: hook.port, enable: true)
            }
            return false
        }
        if type == .flagsChanged || type == .keyDown || type == .keyUp {
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if Self.isGlobe(code) {
                return consume(type, code: code, flags: event.flags,
                    repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            }
        }
        if fnOnly { return false }
        // Media keys arrive as NX_SUBTYPE_AUX_CONTROL_BUTTONS, not ordinary keyDown.
        if type == Self.systemDefined {
            if fn.held, event.getIntegerValueField(.eventSourceUserData) != NativeMediaEventSuppressor.injectedEventMarker,
               NSEvent(cgEvent: event)?.subtype.rawValue == 8 {
                _ = fn.chord(nil)
            }
            return false
        }
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) { return false }
        if type == .otherMouseDown || type == .otherMouseUp {
            _ = fn.chord(nil)
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            let id = 1000 + button
            if type == .otherMouseUp { return swallowed.remove(id) != nil }
            guard let mode = bindings["mouse.\(button)"] else { return false }
            if swallowed.insert(id).inserted { send?(active ? .finish : .start(mode)) }
            return true
        }
        return consume(type, code: Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags,
                       repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    }

    func consume(_ type: CGEventType, code: Int, flags: CGEventFlags, repeating: Bool = false) -> Bool {
        let blocked = !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        // Some keyboards report Fn as an ordinary key. Never infer it from
        // maskSecondaryFn alone, which also accompanies arrows and function keys.
        if Self.isGlobe(code) {
            let down = type == .flagsChanged ? flags.contains(.maskSecondaryFn) : type == .keyDown
            if type == .keyDown && repeating { return true }
            // macOS can deliver a separate Globe (179) pair after the Fn (63)
            // release, or vice versa. Swallow the alias even for a consumed chord.
            let now = ProcessInfo.processInfo.systemUptime
            if down && !fn.held, let lastRelease, lastRelease.code != code,
               now - lastRelease.time < 0.1 { return true }
            if !down && fn.held { lastRelease = (code, now) }
            let left = flags.contains(.maskShift) && CGEventSource.keyState(.hidSystemState, key: 56)
            let forbidden = blocked || (flags.contains(.maskShift) && !left)
            let edge = down != fn.held
            if edge && down && !active && !forbidden { prepareInput?(true) }
            let mode = fn.fn(down: down, leftShift: left, blocked: forbidden)
            fire(mode)
            if edge && !down && mode == nil { prepareInput?(false) }
            return true
        }
        if code == 56 && fn.held {
            let down = type == .flagsChanged ? flags.contains(.maskShift) : type == .keyDown
            if !repeating, let intent = fn.leftShift(down: down, blocked: blocked) {
                if case .start(let mode) = intent { fire(mode) }
                else if !active || translating { send?(intent) }
            }
            return false
        }
        if type == .flagsChanged {
            _ = fn.chord(nil)
            return false
        }
        if type == .keyUp || repeating { _ = fn.chord(nil) }
        if type == .keyUp { return swallowed.remove(code) != nil }
        if repeating { return swallowed.contains(code) }
        if fn.held {
            let shortcut: VoiceMode? = switch code {
            case 49: .edit
            case 50 where !flags.contains(.maskShift): .code // ANSI grave
            default: nil
            }
            guard let mode = fn.chord(blocked ? nil : shortcut) else { return false }
            swallowed.insert(code); fire(mode); return true
        }
        let modifiers = flags.intersection([.maskControl,.maskAlternate,.maskCommand,.maskShift])
        if let mode = bindings["\(modifiers.rawValue).\(code)"] {
            swallowed.insert(code); send?(active ? .finish : .start(mode)); return true
        }
        guard active, !blocked else { return false }
        let intent: VoiceIntent
        switch code {
        case 53: intent = .cancel
        case 36 where preview: intent = .confirm
        case 123, 126: guard translating else { return false }; intent = .previousLanguage
        case 124, 125: guard translating else { return false }; intent = .nextLanguage
        default: return false
        }
        swallowed.insert(code); send?(intent); return true
    }
}
