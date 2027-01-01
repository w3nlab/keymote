import Foundation
import IOKit.hid
import SriVibeCore

struct RemoteDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let vendorID: Int
    let productID: Int
    let layoutID: String
}

/// Discovery is independent of exclusive ownership: only the selected remote
/// is seized, so a second remote can continue serving other applications.
final class HIDRemoteMonitor {
    var onDevicesChanged: (([RemoteDevice]) -> Void)?
    var onButtonEvent: ((String, RemoteButton, Bool) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onDeviceDisconnected: (() -> Void)?
    var onMIRCCalibration: ((String, HIDUsage) -> Void)?
    var onListeningChanged: ((Bool) -> Void)?
    var captureRawInput = false
    var mircMappings: [HIDButtonMapping] = []
    var learningMIRC = false

    private let keyboardIsolation = MIRCKeyboardIsolation()
    private var manager: IOHIDManager?
    private var selectedID: String?
    private var interfaces: [String: IOHIDDevice] = [:]
    private var opened: Set<String> = []
    private var reportSubscriptions: [String: HIDInputReportSubscription] = [:]
    private var buttonState = HIDButtonState()
    private var diagnosedUnknownUsages: Set<HIDUsage> = []
    private var rawElementCount = 0
    private var rawReportCount = 0
    private let rawReportLimit = 500
    // A learned press and its release must never leak into configured actions.
    private var calibrationDrain = false

    func start(selectedID: String?) {
        stop()
        self.selectedID = selectedID
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let matches = RemoteAdapterRegistry.adapters.flatMap { adapter in
            // Preserve Apple's verified collection boundary; include keyboard
            // collections for the MIRC rather than opening Apple sensor pages.
            let pages = adapter.identifier == RemoteAdapterRegistry.appleID
                ? [0x0C, 0x0D, 0xFF00, 0x01] : [0x01, 0x07, 0x0C, 0xFF00]
            return pages.map { page in
                [kIOHIDVendorIDKey as String: adapter.vendorID,
                 kIOHIDProductIDKey as String: adapter.productID,
                 kIOHIDPrimaryUsagePageKey as String: page] as [String: Any]
            }
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceMatched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.deviceRemoved, context)
        // Prevent IOHIDManager from opening all discovered devices implicitly.
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            onStatus?("Could not discover remote HID devices (\(result))")
            return
        }
        self.manager = manager
        onStatus?("Searching for paired remotes")
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    func stop() {
        for key in Array(opened) { closeInterface(key) }
        keyboardIsolation.release()
        interfaces.removeAll()
        resetInput()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        onListeningChanged?(false)
    }

    func selectDevice(_ id: String?) {
        for key in Array(opened) { closeInterface(key) }
        keyboardIsolation.release()
        resetInput()
        onListeningChanged?(false)
        selectedID = id
        for (key, device) in interfaces where descriptor(for: device)?.id == id { openInterface(key) }
        onStatus?(id == nil ? "Select a remote" : (opened.isEmpty ? "Remote unavailable or Input Monitoring permission required" : "Selected remote"))
    }

    func reconnect() { start(selectedID: selectedID) }

    func cancelLearning() {
        learningMIRC = false
        // Keep draining if the physical calibration button is still held.
    }

    private func resetInput() {
        buttonState.reset()
        diagnosedUnknownUsages.removeAll()
        rawElementCount = 0
        rawReportCount = 0
        learningMIRC = false
        calibrationDrain = false
    }

    private func adapter(for device: IOHIDDevice) -> (any RemoteAdapter)? {
        RemoteAdapterRegistry.adapter(
            vendorID: numberProperty(device, key: kIOHIDVendorIDKey) ?? -1,
            productID: numberProperty(device, key: kIOHIDProductIDKey) ?? -1)
    }

    private func matched(_ device: IOHIDDevice) {
        guard adapter(for: device) != nil else { return }
        let key = interfaceKey(for: device)
        guard interfaces[key] == nil else { return }
        interfaces[key] = device
        if descriptor(for: device)?.id == selectedID { openInterface(key) }
        refreshDevices()
    }

    private func openInterface(_ key: String) {
        guard !opened.contains(key), let device = interfaces[key] else { return }
        var result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        if result == kIOReturnNotPrivileged, adapter(for: device)?.identifier == RemoteAdapterRegistry.mircID {
            result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            if result == kIOReturnSuccess {
                guard keyboardIsolation.acquire(serial: stringProperty(device, key: kIOHIDSerialNumberKey), locationID: numberProperty(device, key: kIOHIDLocationIDKey).map { UInt32(truncatingIfNeeded: $0) }) else {
                    IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
                    onStatus?("Could not isolate MIRC keyboard input; reconnect and check Accessibility permission")
                    onDiagnostic?("MIRC raw input opened, but device-specific native keyboard suppression failed")
                    return
                }
                onDiagnostic?("MIRC using raw reports with device-specific keyboard suppression")
            }
        }
        guard result == kIOReturnSuccess else {
            onDiagnostic?("Could not exclusively open \(key): \(result)")
            onStatus?("Remote unavailable or Input Monitoring permission required")
            return
        }
        opened.insert(key)
        onListeningChanged?(true)
        IOHIDDeviceRegisterInputValueCallback(device, Self.inputValue, Unmanaged.passUnretained(self).toOpaque())
        // MIRC keyboard array reports are decoded as complete snapshots; this
        // also handles firmware that doesn't emit individual array elements.
        if captureRawInput || adapter(for: device)?.identifier == RemoteAdapterRegistry.mircID {
            let subscription = HIDInputReportSubscription(register: { buffer, capacity, callback, context in
                IOHIDDeviceRegisterInputReportCallback(device, buffer, capacity, callback, context)
            }, onReport: { [weak self] reportID, bytes in
                self?.receiveReport(reportID: reportID, bytes: bytes, key: key)
            })
            reportSubscriptions[key] = subscription
            subscription.start()
        }
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        onDiagnostic?("Opened \(key)")
        onStatus?("Remote input ready")
    }

    private func closeInterface(_ key: String) {
        guard opened.remove(key) != nil, let device = interfaces[key] else { return }
        // Removal must use the original context. Passing nil leaves the old
        // registration in IOKit's callback set, pointing at released memory.
        IOHIDDeviceRegisterInputValueCallback(device, nil, Unmanaged.passUnretained(self).toOpaque())
        let closeDevice = {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let subscription = reportSubscriptions.removeValue(forKey: key) {
            subscription.stop(closeDevice: closeDevice)
        } else {
            closeDevice()
        }
    }

    private func removed(_ device: IOHIDDevice) {
        let key = interfaceKey(for: device)
        guard interfaces[key] != nil else { return }
        let wasSelected = descriptor(for: device)?.id == selectedID
        closeInterface(key)
        interfaces.removeValue(forKey: key)
        if wasSelected {
            if opened.isEmpty { keyboardIsolation.release() }
            onListeningChanged?(!opened.isEmpty)
            resetInput()
            onDeviceDisconnected?()
            if !interfaces.values.contains(where: { descriptor(for: $0)?.id == selectedID }) {
                onStatus?("Remote disconnected")
            }
        }
        refreshDevices()
    }

    private func refreshDevices() {
        let grouped = Dictionary(grouping: interfaces.values.compactMap(descriptor(for:)), by: \.id)
        onDevicesChanged?(grouped.values.compactMap(\.first).sorted { $0.id < $1.id })
    }

    private func descriptor(for device: IOHIDDevice) -> RemoteDevice? {
        guard let adapter = adapter(for: device) else { return nil }
        let serial = stringProperty(device, key: kIOHIDSerialNumberKey)
            ?? stringProperty(device, key: kIOHIDLocationIDKey) ?? "unknown"
        let product = stringProperty(device, key: kIOHIDProductKey) ?? adapter.displayName
        return RemoteDevice(id: "\(adapter.identifier)-\(serial)", name: product,
                            vendorID: adapter.vendorID, productID: adapter.productID, layoutID: adapter.layoutID)
    }

    private func interfaceKey(for device: IOHIDDevice) -> String {
        // Registry identity distinguishes collections with identical usage pairs.
        let identity = "\(Unmanaged.passUnretained(device).toOpaque())"
        return "\(descriptor(for: device)?.id ?? "unknown")-\(usageLabel(for: device))-\(identity)"
    }

    private func usageLabel(for device: IOHIDDevice) -> String {
        String(format: "0x%X/0x%X", numberProperty(device, key: kIOHIDPrimaryUsagePageKey) ?? -1,
               numberProperty(device, key: kIOHIDPrimaryUsageKey) ?? -1)
    }

    private func stringProperty(_ device: IOHIDDevice, key: String) -> String? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) else { return nil }
        let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func numberProperty(_ device: IOHIDDevice, key: String) -> Int? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }

    private func emit(_ transitions: [(RemoteButton, Bool)]) {
        guard let selectedID else { return }
        for (button, pressed) in transitions { onButtonEvent?(selectedID, button, pressed) }
    }

    private func receive(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let device = IOHIDElementGetDevice(element)
        guard let selectedID, descriptor(for: device)?.id == selectedID,
              opened.contains(interfaceKey(for: device)), let adapter = adapter(for: device) else { return }
        let input = HIDUsage(page: IOHIDElementGetUsagePage(element), usage: IOHIDElementGetUsage(element))
        // Vendor reports can be much larger than an integer; their bytes are
        // captured by the report callback instead of IOHIDValueGetIntegerValue.
        guard IOHIDValueGetLength(value) <= MemoryLayout<Int>.size else { return }
        let integerValue = IOHIDValueGetIntegerValue(value)
        if captureRawInput, rawElementCount < 1_000 {
            rawElementCount += 1
            onDiagnostic?(String(format: "HID device=%@ interface=%@ page=0x%X usage=0x%X report=0x%X value=%lld timestamp=%llu",
                                 selectedID, usageLabel(for: device), input.page, input.usage,
                                 IOHIDElementGetReportID(element), Int64(integerValue), IOHIDValueGetTimeStamp(value)))
        }
        // MIRC uses the report callback exclusively, avoiding duplicate edges.
        guard adapter.identifier != RemoteAdapterRegistry.mircID else { return }
        guard let button = adapter.button(for: input) else {
            if diagnosedUnknownUsages.insert(input).inserted {
                onDiagnostic?("Ignored HID usage page=0x\(String(input.page, radix: 16)) usage=0x\(String(input.usage, radix: 16))")
            }
            return
        }
        let source = "\(Unmanaged.passUnretained(element).toOpaque())"
        emit(buttonState.update(source: source, pressed: integerValue == 0 ? [] : [button]))
    }

    private static let deviceMatched: IOHIDDeviceCallback = { context, _, _, device in
        Unmanaged<HIDRemoteMonitor>.fromOpaque(context!).takeUnretainedValue().matched(device)
    }
    private static let deviceRemoved: IOHIDDeviceCallback = { context, _, _, device in
        Unmanaged<HIDRemoteMonitor>.fromOpaque(context!).takeUnretainedValue().removed(device)
    }
    private static let inputValue: IOHIDValueCallback = { context, _, _, value in
        Unmanaged<HIDRemoteMonitor>.fromOpaque(context!).takeUnretainedValue().receive(value)
    }
    private func receiveReport(reportID: UInt32, bytes: [UInt8], key: String) {
        guard opened.contains(key), let device = interfaces[key],
              descriptor(for: device)?.id == selectedID else { return }
        if captureRawInput, rawReportCount < rawReportLimit {
            rawReportCount += 1
            onDiagnostic?("Raw HID device/interface=\(key) id=0x\(String(reportID, radix: 16)) bytes[\(bytes.count)]=\(bytes.map { String(format: "%02X", $0) }.joined(separator: " "))")
            if rawReportCount == rawReportLimit { onDiagnostic?("Raw report limit reached; reconnect to restart capture") }
        }
        guard adapter(for: device)?.identifier == RemoteAdapterRegistry.mircID,
              let usages = XiaomiMIRCAdapter.keyboardUsages(reportID: reportID, bytes: bytes) else { return }
        if learningMIRC || calibrationDrain {
            buttonState.reset()
            if learningMIRC, !calibrationDrain, usages.count == 1, let input = usages.first {
                learningMIRC = false
                calibrationDrain = true
                onMIRCCalibration?(selectedID ?? "", input)
            }
            if usages.isEmpty { calibrationDrain = false }
            return
        }
        let adapter = XiaomiMIRCAdapter(learnedMappings: mircMappings)
        emit(buttonState.update(source: key, pressed: Set(usages.compactMap { adapter.button(for: $0) })))
    }
}
