import Foundation

public struct HIDUsage: Hashable, Codable, Sendable {
    public let page: UInt32
    public let usage: UInt32

    public init(page: UInt32, usage: UInt32) {
        self.page = page
        self.usage = usage
    }
}

public protocol RemoteAdapter: Sendable {
    var identifier: String { get }
    var layoutID: String { get }
    var displayName: String { get }
    var vendorID: Int { get }
    var productID: Int { get }
    var supportedButtons: [RemoteButton] { get }
    func button(for input: HIDUsage) -> RemoteButton?
}

/// The public HID input surface used by the USB-C Siri Remote (A2854).
/// Unknown usages are intentionally not treated as system commands until they
/// have been verified with a physical remote.
public struct AppleSiriRemoteA2854Adapter: RemoteAdapter {
    public let identifier = "apple-siri-remote-a2854"
    public let layoutID = "apple-siri-remote-a2854"
    public let displayName = "Apple Siri Remote (3rd generation)"
    public let vendorID = 0x004C
    public let productID = 0x0315

    public var supportedButtons: [RemoteButton] { RemoteButton.allCases.filter { ![.home, .menu, .voice].contains($0) } }

    public init() {}

    public func button(for input: HIDUsage) -> RemoteButton? {
        if input.page == 0x0C {
            switch input.usage {
            case 0x30: .power
            case 0x42: .up
            case 0x43: .down
            case 0x44: .left
            case 0x45: .right
            case 0x80: .center
            case 0xCD: .playPause
            case 0xE2: .mute
            case 0xE9: .volumeUp
            case 0xEA: .volumeDown
            case 0x60, 0x223: .tv
            case 0x04: .siri
            default: nil
            }
        } else if input.page == 0x01 && (input.usage == 0x86 || input.usage == 0x40) {
            .back
        } else {
            nil
        }
    }
}

public struct HIDButtonMapping: Codable, Hashable, Sendable {
    public let input: HIDUsage
    public let button: RemoteButton

    public init(input: HIDUsage, button: RemoteButton) {
        self.input = input
        self.button = button
    }
}

/// MIRC 2717:32B8 exposes report 1 as three little-endian 16-bit keyboard
/// array entries. The default assignments below were verified with all thirteen
/// physical buttons on 2026-10-15. Learned assignments override those defaults.
public struct XiaomiMIRCAdapter: RemoteAdapter {
    public let identifier = "xiaomi-mirc"
    public let layoutID = "xiaomi-mirc"
    public let displayName = "Xiaomi MIRC"
    public let vendorID = 0x2717
    public let productID = 0x32B8
    public let supportedButtons: [RemoteButton] = [
        .power, .voice, .up, .down, .left, .right, .center,
        .back, .home, .menu, .volumeUp, .volumeDown, .tv
    ]
    public var learnedMappings: [HIDButtonMapping]

    public init(learnedMappings: [HIDButtonMapping] = []) {
        self.learnedMappings = learnedMappings
    }

    /// Report 1, keyboard usage page 0x07; firmware 2671, VID/PID 2717:32B8.
    public static let verifiedMappings: [HIDButtonMapping] = [
        (0x52, RemoteButton.up), (0x51, .down), (0x50, .left), (0x4F, .right),
        (0x28, .center), (0xF1, .back), (0x4A, .home), (0x65, .menu),
        (0x80, .volumeUp), (0x81, .volumeDown), (0x3E, .voice), (0x66, .power),
        (0x35, .tv)
    ].map { HIDButtonMapping(input: HIDUsage(page: 0x07, usage: $0.0), button: $0.1) }

    public var effectiveMappings: [HIDButtonMapping] {
        let learned = learnedMappings.filter { supportedButtons.contains($0.button) }
        return learned + Self.verifiedMappings.filter { original in
            !learned.contains { $0.button == original.button || $0.input == original.input }
        }
    }

    public func button(for input: HIDUsage) -> RemoteButton? {
        effectiveMappings.first { $0.input == input }?.button
    }

    public static func keyboardUsages(reportID: UInt32, bytes: [UInt8]) -> Set<HIDUsage>? {
        guard reportID == 1 else { return nil }
        let payload: ArraySlice<UInt8>
        if bytes.count == 7, bytes.first == 1 { payload = bytes.dropFirst() }
        else if bytes.count == 6 { payload = bytes[...] }
        else { return nil }
        let values = Array(payload)
        var result: Set<HIDUsage> = []
        for index in stride(from: 0, to: 6, by: 2) {
            let usage = UInt32(values[index]) | UInt32(values[index + 1]) << 8
            // Keyboard error/rollover entries are not button transitions.
            guard usage == 0 || (usage > 3 && usage <= 0xFE) else { return nil }
            if usage != 0 { result.insert(HIDUsage(page: 0x07, usage: usage)) }
        }
        return result
    }
}

public enum RemoteAdapterRegistry {
    public static let appleID = "apple-siri-remote-a2854"
    public static let mircID = "xiaomi-mirc"
    public static let adapters: [any RemoteAdapter] = [AppleSiriRemoteA2854Adapter(), XiaomiMIRCAdapter()]

    public static func adapter(vendorID: Int, productID: Int) -> (any RemoteAdapter)? {
        adapters.first { $0.vendorID == vendorID && $0.productID == productID }
    }

    public static func adapter(identifier: String) -> (any RemoteAdapter)? {
        adapters.first { $0.identifier == identifier }
    }
}

/// Combines duplicate interfaces and repeated reports into logical edges.
public struct HIDButtonState: Sendable {
    private var sources: [String: Set<RemoteButton>] = [:]
    public init() {}

    public mutating func update(source: String, pressed: Set<RemoteButton>) -> [(RemoteButton, Bool)] {
        let before = Set(sources.values.flatMap { $0 })
        sources[source] = pressed
        let after = Set(sources.values.flatMap { $0 })
        return before.subtracting(after).sorted { $0.rawValue < $1.rawValue }.map { ($0, false) }
            + after.subtracting(before).sorted { $0.rawValue < $1.rawValue }.map { ($0, true) }
    }

    public mutating func reset() { sources.removeAll() }
}
