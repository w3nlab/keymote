import Testing
import IOKit.hid
@testable import SriVibe

/// Models IOKit's context-keyed callback set. Removing with nil context would
/// leave the old callback behind, reproducing the stale-pointer crash.
private final class HIDReportDriver {
    struct Registration {
        let buffer: UnsafeMutablePointer<UInt8>
        let capacity: Int
        let callback: IOHIDReportCallback
    }
    var callbacks: [UnsafeMutableRawPointer: Registration] = [:]
    var removedContexts: [UnsafeMutableRawPointer] = []
    var lastContext: UnsafeMutableRawPointer?

    func register(_ buffer: UnsafeMutablePointer<UInt8>, _ capacity: Int,
                  _ callback: IOHIDReportCallback?, _ context: UnsafeMutableRawPointer) {
        lastContext = context
        if let callback {
            callbacks[context] = Registration(buffer: buffer, capacity: capacity, callback: callback)
        } else {
            removedContexts.append(context)
            callbacks.removeValue(forKey: context)
        }
    }

    func send(_ bytes: [UInt8]) {
        for (context, registration) in callbacks {
            for (offset, byte) in bytes.enumerated() { registration.buffer[offset] = byte }
            registration.callback(context, kIOReturnSuccess, nil, kIOHIDReportTypeInput, 1,
                                  registration.buffer, bytes.count)
        }
    }
}

@Test func repeatedDeviceSelectionDoesNotLeaveStaleCallbacks() {
    let driver = HIDReportDriver()
    var deliveries = 0
    for _ in 0..<100 {
        var subscription: HIDInputReportSubscription? = HIDInputReportSubscription(register: driver.register) { id, bytes in
            #expect(id == 1)
            #expect(bytes == [1, 0, 0, 0x52, 0, 0, 0])
            deliveries += 1
        }
        weak var weakSubscription = subscription
        subscription?.start()
        subscription?.start() // Starting twice must not register twice.
        let context = driver.lastContext
        #expect(driver.callbacks.count == 1)
        driver.send([1, 0, 0, 0x52, 0, 0, 0])
        var closed = false
        subscription?.stop {
            #expect(weakSubscription != nil)
            #expect(driver.callbacks.isEmpty)
            #expect(driver.removedContexts.last == context)
            closed = true
        }
        #expect(closed)
        subscription = nil
        #expect(weakSubscription == nil)
        // Reports after close must not call a released context.
        driver.send([1, 0, 0, 0, 0, 0, 0])
    }
    #expect(deliveries == 100)
    #expect(driver.callbacks.isEmpty)
    #expect(driver.removedContexts.count == 100)
}

@Test func reportQueuedBeforeStopIsIgnoredDuringDeviceClose() {
    let driver = HIDReportDriver()
    var deliveries = 0
    let subscription = HIDInputReportSubscription(register: driver.register) { _, _ in deliveries += 1 }
    subscription.start()
    let context = driver.lastContext!
    let queued = driver.callbacks[context]!
    subscription.stop {
        // The buffer and context must remain valid while IOHID is unscheduling,
        // even if a previously queued callback is delivered during that step.
        queued.callback(context, kIOReturnSuccess, nil, kIOHIDReportTypeInput, 1, queued.buffer, 7)
    }
    #expect(deliveries == 0)
    #expect(driver.callbacks.isEmpty)
}
