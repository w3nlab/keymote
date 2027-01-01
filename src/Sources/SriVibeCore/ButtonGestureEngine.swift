import Foundation

public enum GestureOutput: Equatable, Sendable {
    case perform(RemoteButton, ButtonGesture)
}

public struct ButtonGestureEngine: Sendable {
    private var pressedAt: [RemoteButton: Date] = [:]
    private var firedHold: Set<RemoteButton> = []
    private var pendingTaps: [RemoteButton: Date] = [:]
    private var immediateTapButtons: Set<RemoteButton> = []
    public var holdThreshold: TimeInterval
    public var doubleTapInterval: TimeInterval

    public init(holdThresholdMilliseconds: Int = 400, doubleTapIntervalMilliseconds: Int = 200) {
        holdThreshold = TimeInterval(min(1_500, max(300, holdThresholdMilliseconds))) / 1_000
        doubleTapInterval = TimeInterval(min(800, max(150, doubleTapIntervalMilliseconds))) / 1_000
    }

    public mutating func press(_ button: RemoteButton, at date: Date, detectsDoubleTap: Bool = true) {
        guard pressedAt[button] == nil else { return }
        pressedAt[button] = date
        if !detectsDoubleTap { immediateTapButtons.insert(button) }
    }

    public mutating func advance(to date: Date) -> [GestureOutput] {
        let eligible = pressedAt.compactMap { button, start -> RemoteButton? in
            !firedHold.contains(button) && date.timeIntervalSince(start) >= holdThreshold ? button : nil
        }
        firedHold.formUnion(eligible)
        let expiredTaps = pendingTaps.compactMap { button, releasedAt -> RemoteButton? in
            if firedHold.contains(button) { return button }
            // A second press inside the window reserves the pending tap until
            // release (double tap) or the hold threshold (tap followed by hold).
            if let secondPress = pressedAt[button],
               secondPress.timeIntervalSince(releasedAt) < doubleTapInterval,
               !firedHold.contains(button) { return nil }
            return date.timeIntervalSince(releasedAt) >= doubleTapInterval ? button : nil
        }
        for button in expiredTaps { pendingTaps.removeValue(forKey: button) }
        return expiredTaps.map { .perform($0, .tap) } + eligible.map { .perform($0, .hold) }
    }

    public mutating func release(_ button: RemoteButton, at date: Date) -> [GestureOutput] {
        guard let start = pressedAt.removeValue(forKey: button) else { return [] }
        let immediateTap = immediateTapButtons.remove(button) != nil
        if firedHold.remove(button) != nil { return [] }
        // Recognize holds even if the timer was delayed by a busy main thread.
        if date.timeIntervalSince(start) >= holdThreshold {
            let pending = pendingTaps.removeValue(forKey: button)
            return (pending == nil ? [] : [.perform(button, .tap)]) + [.perform(button, .hold)]
        }
        if immediateTap {
            let pending = pendingTaps.removeValue(forKey: button)
            return (pending == nil ? [] : [.perform(button, .tap)]) + [.perform(button, .tap)]
        }
        if let firstRelease = pendingTaps[button], start.timeIntervalSince(firstRelease) < doubleTapInterval {
            pendingTaps.removeValue(forKey: button)
            return [.perform(button, .doubleTap)]
        }
        let expiredTap = pendingTaps[button] != nil
        pendingTaps[button] = date
        return expiredTap ? [.perform(button, .tap)] : []
    }

    public mutating func cancelAll() {
        pressedAt.removeAll()
        firedHold.removeAll()
        pendingTaps.removeAll()
        immediateTapButtons.removeAll()
    }
}
