import AppKit
import SriVibeCore

@MainActor
final class GlobalVoiceShortcutMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var fn = VoiceShortcut()
    private var swallowed = Set<Int>()
    var send: ((VoiceIntent) -> Void)?
    var bindings = [String:VoiceMode]()
    var active = false
    var translating = false
    var preview = false
    var canFollowUp = false

    func start() -> Bool {
        if tap != nil { return true }
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp, .otherMouseDown, .otherMouseUp].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        // Consume Globe before session-level shortcut handlers see the release.
        let callback: CGEventTapCallBack = { _, type, event, pointer in
            let monitor = Unmanaged<GlobalVoiceShortcutMonitor>.fromOpaque(pointer!).takeUnretainedValue()
            let suppressed = MainActor.assumeIsolated { monitor.handle(type, event) }
            return suppressed ? nil : Unmanaged.passUnretained(event)
        }
        func install(_ location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        }
        guard let port = install(.cghidEventTap) ?? install(.cgSessionEventTap) else { return false }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }
    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil; tap = nil; fn = VoiceShortcut(); swallowed.removeAll()
    }

    private func fire(_ mode: VoiceMode?) {
        guard let mode else { return }
        if active {
            if mode == .dictate { send?(.finish) }
            else if mode == .edit && canFollowUp { send?(.start(.edit)) }
        } else { send?(.start(mode)) }
    }
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            fn = VoiceShortcut(); swallowed.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) { return false }
        if type == .otherMouseDown || type == .otherMouseUp {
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
        if code == 63 {
            let down = type == .flagsChanged ? flags.contains(.maskSecondaryFn) : type == .keyDown
            if type == .keyDown && repeating { return true }
            let left = flags.contains(.maskShift) && CGEventSource.keyState(.hidSystemState, key: 56)
            fire(fn.fn(down: down, leftShift: left, blocked: blocked || (flags.contains(.maskShift) && !left)))
            return true
        }
        if type == .flagsChanged {
            if fn.held {
                let mode = fn.chord(code == 56 && flags.contains(.maskShift) && !blocked ? .translate : nil)
                fire(mode)
            }
            return false
        }
        if type == .keyUp { return swallowed.remove(code) != nil }
        if repeating { return swallowed.contains(code) }
        if fn.held {
            guard let mode = fn.chord(code == 49 && !blocked ? .edit : nil) else { return false }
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
