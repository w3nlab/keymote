import Foundation
import IOKit.hidsystem

/// Keyboard-class HID devices may reject seizing for an ordinary user. Disable
/// native keyboard output on the selected MIRC service while retaining raw HID
/// reports. UserKeyMapping is scoped to that service, never the global keyboard.
/// See Apple's TN2450. Saved mappings are restored on release and next launch
/// after an interrupted session; another application's later changes take priority.
final class MIRCKeyboardIsolation {
    private let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private let defaults = UserDefaults.standard
    private let recoveryKey = "Keymote.MIRC.keyboardRecovery.v1"
    private var owned: [String: IOHIDServiceClient] = [:]
    private var recovery: [String: [[String: UInt64]]] = [:]
    private let property = "UserKeyMapping" as CFString
    private let blocked: [[String: UInt64]] = (4...254).map {
        ["HIDKeyboardModifierMappingSrc": UInt64(0x700000000) | UInt64($0),
         "HIDKeyboardModifierMappingDst": UInt64(0x700000000)]
    }

    init() {
        if let data = defaults.data(forKey: recoveryKey),
           let saved = try? JSONDecoder().decode([String: [[String: UInt64]]].self, from: data) {
            recovery = saved
        }
        recoverInterruptedSession()
    }

    func acquire(serial: String?, locationID: UInt32?) -> Bool {
        recoverInterruptedSession()
        let matching = services().filter { service in
            guard number(service, "VendorID") == 0x2717, number(service, "ProductID") == 0x32B8,
                  IOHIDServiceClientConformsTo(service, 1, 6) != 0 else { return false }
            if let serviceSerial = IOHIDServiceClientCopyProperty(service, "SerialNumber" as CFString) as? String,
               let serial { return serial == serviceSerial }
            // BLE's event service omits SerialNumber and sign-extends LocationID.
            guard let locationID, let serviceLocation = number(service, "LocationID") else { return false }
            return UInt32(truncatingIfNeeded: serviceLocation) == locationID
        }
        guard !matching.isEmpty else { return false }
        for service in matching {
            let id = String(describing: IOHIDServiceClientGetRegistryID(service))
            if owned[id] != nil { continue }
            let value = IOHIDServiceClientCopyProperty(service, property)
            let previous = value as? [[String: UInt64]] ?? []
            // Do not replace an unfamiliar or un-restorable mapping format.
            guard value == nil || value is NSNull || value is [[String: UInt64]] else { release(); return false }
            recovery[id] = previous
            saveRecovery()
            owned[id] = service
            guard IOHIDServiceClientSetProperty(service, property, blocked as CFArray),
                  current(service) == blocked else {
                // A driver may canonicalize or partially accept a mapping. Undo
                // our attempted write before giving up, even if readback differs.
                if IOHIDServiceClientSetProperty(service, property, previous as CFArray) {
                    recovery.removeValue(forKey: id)
                    owned.removeValue(forKey: id)
                }
                release()
                return false
            }
        }
        return true
    }

    func release() {
        for (id, service) in owned {
            if current(service) == blocked {
                guard IOHIDServiceClientSetProperty(service, property, (recovery[id] ?? []) as CFArray) else { continue }
            }
            recovery.removeValue(forKey: id)
        }
        owned.removeAll()
        saveRecovery()
    }

    private func recoverInterruptedSession() {
        for service in services() {
            let id = String(describing: IOHIDServiceClientGetRegistryID(service))
            guard owned[id] == nil, let previous = recovery[id] else { continue }
            if current(service) == blocked,
               !IOHIDServiceClientSetProperty(service, property, previous as CFArray) { continue }
            recovery.removeValue(forKey: id)
        }
        saveRecovery()
    }

    private func services() -> [IOHIDServiceClient] {
        IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
    }

    private func number(_ service: IOHIDServiceClient, _ key: String) -> Int? {
        (IOHIDServiceClientCopyProperty(service, key as CFString) as? NSNumber)?.intValue
    }

    private func current(_ service: IOHIDServiceClient) -> [[String: UInt64]]? {
        IOHIDServiceClientCopyProperty(service, property) as? [[String: UInt64]]
    }

    private func saveRecovery() {
        if recovery.isEmpty { defaults.removeObject(forKey: recoveryKey) }
        else if let data = try? JSONEncoder().encode(recovery) { defaults.set(data, forKey: recoveryKey) }
    }
}
