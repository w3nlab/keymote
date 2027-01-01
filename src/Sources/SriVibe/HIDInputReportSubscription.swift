import Foundation
import IOKit.hid

/// Owns a report buffer and the exact context used to register its callback.
/// IOKit identifies callbacks by context, including when removing a callback.
final class HIDInputReportSubscription {
    typealias Registration = (UnsafeMutablePointer<UInt8>, Int, IOHIDReportCallback?, UnsafeMutableRawPointer) -> Void
    private let register: Registration
    private let buffer: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    private var onReport: ((UInt32, [UInt8]) -> Void)?
    private var started = false

    init(capacity: Int = 1_024, register: @escaping Registration,
         onReport: @escaping (UInt32, [UInt8]) -> Void) {
        self.capacity = capacity
        self.register = register
        self.onReport = onReport
        buffer = .allocate(capacity: capacity)
    }

    deinit {
        // Call stop before destroying the owner, while its context is valid.
        assert(!started, "Stop the HID report subscription before releasing it")
        buffer.deallocate()
    }

    func start() {
        guard !started else { return }
        started = true
        register(buffer, capacity, Self.callback, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Keep self/buffer alive until the device has been unscheduled and closed.
    func stop(closeDevice: () -> Void) {
        guard started else { return }
        started = false
        onReport = nil
        register(buffer, capacity, nil, Unmanaged.passUnretained(self).toOpaque())
        withExtendedLifetime(self) { closeDevice() }
    }

    private static let callback: IOHIDReportCallback = { context, result, _, type, reportID, report, length in
        guard let context, result == kIOReturnSuccess, type == kIOHIDReportTypeInput else { return }
        let subscription = Unmanaged<HIDInputReportSubscription>.fromOpaque(context).takeUnretainedValue()
        guard subscription.started, length > 0, length <= subscription.capacity else { return }
        subscription.onReport?(reportID, Array(UnsafeBufferPointer(start: report, count: length)))
    }
}
