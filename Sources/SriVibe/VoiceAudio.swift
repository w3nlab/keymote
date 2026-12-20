import AVFoundation
import AppKit
import CoreAudio

enum VoiceSound: String, CaseIterable {
    case recording = "Pop"
    case stopped = "Tink"
    case cancelled = "Purr"
    case interrupted = "Sosumi"
    case inserted = "Glass"
    case recognitionFailed = "Basso"
    case noSpeech = "Bottle"

    static func captureEnded(discard: Bool, interrupted: Bool, metering: Bool) -> Self {
        if interrupted { return .interrupted }
        return discard && !metering ? .cancelled : .stopped
    }

    @MainActor private static var current: NSSound?

    @MainActor func play() {
        guard let sound = NSSound(named: NSSound.Name(rawValue)) else { return }
        // A fast local silence check can finish while the stop cue is playing.
        Self.current?.stop()
        Self.current = sound
        sound.play()
    }
}

enum VoiceAudio {
    struct Input: Identifiable {
        let id: String
        let name: String
        let device: AudioDeviceID
    }
    static func read<T>(
        _ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var size = UInt32(MemoryLayout<T>.size)
        var result = initial
        let status = withUnsafeMutablePointer(to: &result) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        return status == noErr ? result : nil
    }
    static var inputs: [Input] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: 0)
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                let uid = read(id, kAudioDevicePropertyDeviceUID, Unmanaged<CFString>?.none) ?? nil,
                let name = read(id, kAudioObjectPropertyName, Unmanaged<CFString>?.none) ?? nil
            else { return nil }
            return Input(id: uid.takeRetainedValue() as String, name: name.takeRetainedValue() as String, device: id)
        }
    }
    static func select(_ uid: String, input: AVAudioInputNode) -> Bool {
        if uid.isEmpty { return true }
        guard var device = inputs.first(where: { $0.id == uid })?.device, let unit = input.audioUnit else {
            return false
        }
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4)
            == noErr
    }
    static func matches(_ uid: String, input: AVAudioInputNode) -> Bool {
        guard !uid.isEmpty else { return true }
        guard let unit = input.audioUnit else { return false }
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &device, &size) == noErr else { return false }
        return inputs.contains { $0.device == device && $0.id == uid }
    }
    struct Attenuation {
        let device: AudioDeviceID
        let initial: Float32
        let applied: Float32
        static func volume(_ id: AudioDeviceID) -> Float32? {
            VoiceAudio.read(id, kAudioDevicePropertyVolumeScalar, Float32(0), scope: kAudioDevicePropertyScopeOutput)
        }
        static func set(_ id: AudioDeviceID, _ amount: Float32) -> Bool {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
            var value = amount
            return AudioObjectSetPropertyData(id, &address, 0, nil, 4, &value) == noErr
        }
        static func start() -> Self? {
            guard
                let id = VoiceAudio.read(
                    AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)
                ),
                let initial = volume(id), initial > 0.1, set(id, initial * 0.35)
            else { return nil }
            return Self(device: id, initial: initial, applied: volume(id) ?? initial * 0.35)
        }
        func restore() {
            guard let current = Self.volume(device), abs(current - applied) < 0.001 else { return }
            _ = Self.set(device, initial)
        }
    }
}
