import AVFoundation
import CoreAudio
import SriVibeCore

struct VoiceEngineKey: Equatable, Sendable {
    let microphone: String
    let processing: Bool
    let duck: Bool
    let input: AudioDeviceID
    let output: AudioDeviceID
    let sampleRate: Double

    static func current(_ options: AdvancedVoice, enhanced: Bool) -> Self {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let input = options.microphone.isEmpty
            ? VoiceAudio.read(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
            : VoiceAudio.inputs.first { $0.id == options.microphone }?.device
        let output = VoiceAudio.read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        let rate = input.flatMap { VoiceAudio.read($0, kAudioDevicePropertyNominalSampleRate, 0.0) }
        return Self(microphone: options.microphone, processing: enhanced, duck: options.duck,
                    input: input ?? 0, output: output ?? 0, sampleRate: rate ?? 0)
    }

    var reusable: Bool { input != 0 && output != 0 && sampleRate > 0 }
}

// Serializes cold configuration with Fn-down. The main actor only enqueues
// returns and invalidations. A checked-out engine is never in the idle slot.
final class VoiceEngineCache<Hardware: AnyObject & Sendable>: @unchecked Sendable {
    struct Lease: Sendable {
        let hardware: Hardware
        let key: VoiceEngineKey
        let reused: Bool
        fileprivate let generation: UInt64
    }

    private let queue = DispatchQueue(label: "app.keymote.voice.engine", qos: .userInitiated)
    private var idle: (VoiceEngineKey, Hardware)?
    private var generation: UInt64 = 0

    func preload(key: @escaping @Sendable () -> VoiceEngineKey,
                 make: @escaping @Sendable () throws -> Hardware) {
        queue.async { [self] in
            let route = key()
            guard route.reusable, idle?.0 != route else { return }
            idle = nil
            if let hardware = try? make() { idle = (route, hardware) }
        }
    }

    func take(_ key: VoiceEngineKey, fresh: Bool = false, make: () throws -> Hardware) rethrows -> Lease {
        try queue.sync {
            let cached = idle
            idle = nil
            generation &+= 1
            if !fresh, key.reusable, let cached, cached.0 == key {
                return Lease(hardware: cached.1, key: key, reused: true, generation: generation)
            }
            return Lease(hardware: try make(), key: key, reused: false, generation: generation)
        }
    }

    func put(_ lease: Lease) {
        queue.async { [self] in
            guard lease.key.reusable, generation == lease.generation else { return }
            idle = (lease.key, lease.hardware)
        }
    }

    func clear() {
        queue.async { [self] in
            generation &+= 1
            idle = nil
        }
    }
}

// No tap, PCM data or running hardware is retained in the idle slot.
final class VoiceEngine: @unchecked Sendable {
    static let cache = VoiceEngineCache<VoiceEngine>()
    let engine = AVAudioEngine()
    let fallback: Bool
    let processingMS: Int

    init(options: AdvancedVoice, enhanced: Bool) throws {
        let input = engine.inputNode
        let began = ContinuousClock.now
        if enhanced {
            try input.setVoiceProcessingEnabled(true)
            guard input.isVoiceProcessingEnabled else { throw VoiceTranscriptionError.noInput }
            input.isVoiceProcessingBypassed = false
            input.isVoiceProcessingAGCEnabled = true
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: options.duck ? .mid : .min)
        }
        processingMS = Int((ContinuousClock.now - began) / .milliseconds(1))
        fallback = !VoiceAudio.select(options.microphone, input: input)
        if enhanced && fallback { throw VoiceTranscriptionError.noInput }
    }
}
