import AppKit
import Testing
import SriVibeCore
@testable import SriVibe

@MainActor private func physicalMediaEvent(_ keyCode: Int, state: Int = 0xA) throws -> CGEvent {
    let native = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                   modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: 0, context: nil, subtype: 8,
                                   data1: (keyCode << 16) | (state << 8), data2: -1)
    let event = try #require(native?.cgEvent)
    #expect(event.getIntegerValueField(.eventSourceUserData) != NativeMediaEventSuppressor.injectedEventMarker)
    return event
}

@Test @MainActor func playPauseActionEmitsOneUnmodifiedPressAndRelease() throws {
    var posted: [CGEvent] = []
    let executor = ActionExecutor(mediaEventPoster: { posted.append($0) })
    let result = executor.execute(.togglePlayPause, for: .default, tvApplicationBundleIdentifier: nil)
    #expect(result == "Play/Pause")
    #expect(posted.count == 2)
    for (event, state) in zip(posted, [0xA, 0xB]) {
        let native = try #require(NSEvent(cgEvent: event))
        #expect(native.type == .systemDefined)
        #expect(native.subtype.rawValue == 8)
        #expect(native.data1 == (16 << 16) | (state << 8))
        #expect(native.data2 == -1)
        #expect(native.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty)
        #expect(event.getIntegerValueField(.eventSourceUserData) == NativeMediaEventSuppressor.injectedEventMarker)
    }
}

@Test(arguments: [0, 1, 7, 16]) @MainActor func mediaKeyPairUsesCorrectKeyAndState(keyCode: Int) throws {
    let events = try #require(ActionExecutor.mediaKeyEvents(keyCode))
    #expect(events.count == 2)
    for (event, state) in zip(events, [0xA, 0xB]) {
        let native = try #require(NSEvent(cgEvent: event))
        #expect((native.data1 >> 16) & 0xFFFF == keyCode)
        #expect(native.data1 & 0xFFFF == state << 8)
        #expect(event.flags.rawValue & UInt64(NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue) == 0)
    }
}

@Test @MainActor func physicalMediaSuppressionDoesNotSwallowInjectedPlayPause() throws {
    let suppressor = NativeMediaEventSuppressor()
    suppressor.suppressNextPlayPauseEvent()
    let events = try #require(ActionExecutor.mediaKeyEvents(16))
    for (event, state) in zip(events, [0xA, 0xB]) {
        #expect(!suppressor.shouldSuppress(event))
        let physical = try physicalMediaEvent(16, state: state)
        #expect(suppressor.shouldSuppress(physical))
        suppressor.reset()
        #expect(!suppressor.shouldSuppress(physical))
        suppressor.suppressNextPlayPauseEvent()
    }
}

@Test @MainActor func volumeSuppressionAlsoPassesInjectedEvents() throws {
    let suppressor = NativeMediaEventSuppressor()
    suppressor.beginSuppressingVolume(up: true)
    let event = try #require(ActionExecutor.mediaKeyEvents(0)?.first)
    #expect(!suppressor.shouldSuppress(event))
    let physicalVolume = try physicalMediaEvent(0)
    #expect(suppressor.shouldSuppress(physicalVolume))
    let mute = try physicalMediaEvent(7)
    #expect(!suppressor.shouldSuppress(mute))
}
