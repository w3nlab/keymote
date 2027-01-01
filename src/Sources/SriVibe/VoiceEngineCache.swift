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
    let bluetoothInput: Bool

    init(microphone: String, processing: Bool, duck: Bool, input: AudioDeviceID,
         output: AudioDeviceID, sampleRate: Double, inputTransport: UInt32? = nil) {
        self.microphone = microphone
        self.input = input
        self.output = output
        self.sampleRate = sampleRate
        self.duck = duck
        bluetoothInput = inputTransport == kAudioDeviceTransportTypeBluetooth ||
            inputTransport == kAudioDeviceTransportTypeBluetoothLE
        // Voice Processing creates a duplex aggregate device. On a Bluetooth
        // microphone this can renegotiate the headset mode during Fn warmup.
        self.processing = processing && !bluetoothInput
    }

    static func current(_ options: AdvancedVoice, enhanced: Bool? = nil) -> Self {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let preferred = options.microphone.isEmpty ? nil : VoiceAudio.inputs.first { $0.id == options.microphone }
        let input = preferred?.device ?? VoiceAudio.read(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
        let output = VoiceAudio.read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        let rate = input.flatMap { VoiceAudio.read($0, kAudioDevicePropertyNominalSampleRate, 0.0) }
        let transport = input.flatMap { VoiceAudio.read($0, kAudioDevicePropertyTransportType, UInt32(0)) }
        return Self(microphone: preferred?.id ?? "", processing: enhanced ?? options.usesLocalVoiceProcessing,
                    duck: options.ducksOutput, input: input ?? 0, output: output ?? 0, sampleRate: rate ?? 0,
                    inputTransport: transport)
    }

    // A headset can negotiate a different nominal rate when its mic opens.
    // The tap checks the actual PCM format and signals any incompatible change.
    func acceptsInput(_ current: Self) -> Bool {
        input == current.input && input != 0 && microphone == current.microphone &&
            bluetoothInput == current.bluetoothInput && (bluetoothInput || sampleRate == current.sampleRate)
    }

    // A stopped Bluetooth device can change profiles without changing its
    // device ID or nominal rate. Its previous tap may never deliver frames.
    var reusable: Bool { !processing && !bluetoothInput && input != 0 && output != 0 && sampleRate > 0 }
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

    init(route: VoiceEngineKey) throws {
        let input = engine.inputNode
        let began = ContinuousClock.now
        if route.processing {
            try input.setVoiceProcessingEnabled(true)
            guard input.isVoiceProcessingEnabled else { throw VoiceTranscriptionError.noInput }
            input.isVoiceProcessingBypassed = false
            input.isVoiceProcessingAGCEnabled = true
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: route.duck ? .mid : .min)
        }
        processingMS = Int((ContinuousClock.now - began) / .milliseconds(1))
        fallback = !VoiceAudio.select(route.microphone, input: input)
        if (route.processing || route.bluetoothInput) && fallback { throw VoiceTranscriptionError.noInput }
    }
}
