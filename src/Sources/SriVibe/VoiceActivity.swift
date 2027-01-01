import AVFoundation
import SoundAnalysis
import SriVibeCore

/// Local speech detection and pause compression. The input is AudioCaptureSink's
/// mono, 16-bit little-endian WAV. Unknown formats and uncertain results pass.
enum VoiceActivity {
    enum Decision: Equatable { case speech, background, uncertain }

    private enum Check {
        case recording, isolatedSound, opening, environment
    }

    private final class Observer: NSObject, SNResultsObserving {
        private let check: Check
        private let lock = NSLock()
        private var voice = false
        private var uncertain = false
        private var windows = 0
        private var completed = false
        private var votes = EnvironmentVotes()
        var environment: RecordingEnvironment {
            lock.withLock { completed && !uncertain ? votes.match : .standard }
        }

        init(_ check: Check) { self.check = check }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            lock.withLock {
                guard let result = result as? SNClassificationResult else { uncertain = true; return }
                if check == .environment {
                    votes.addWindow { result.classification(forIdentifier: $0)?.confidence ?? 0 }
                    return
                }
                guard let speech = result.classification(forIdentifier: "speech"),
                      let whisper = result.classification(forIdentifier: "whispering")
                else { uncertain = true; return }
                windows += 1
                let score = max(speech.confidence, whisper.confidence)
                // A click or quiet noise can clear the ordinary speech threshold.
                // Require stronger evidence only for an ambiguous ASR result.
                if score >= (check == .recording ? 0.32 : 0.5) { voice = true }
                else if check == .recording && score >= 0.25 { uncertain = true }
            }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            lock.withLock { uncertain = true }
        }

        func requestDidComplete(_ request: SNRequest) {
            lock.withLock { completed = true }
        }

        var decision: Decision {
            lock.withLock {
                if voice { return .speech }
                return completed && windows > 0 && !uncertain ? .background : .uncertain
            }
        }
    }

    static func captureRate(_ wav: Data) -> Int? {
        guard wav.startIndex == 0, wav.count > 44, wav.count.isMultiple(of: 2),
              wav.prefix(4) == Data("RIFF".utf8), wav[8..<16] == Data("WAVEfmt ".utf8),
              wav[36..<40] == Data("data".utf8), wav[20..<24] == Data([1, 0, 1, 0]),
              wav[32..<36] == Data([2, 0, 16, 0]) else { return nil }
        return wav.withUnsafeBytes { bytes in
            let rate = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self)))
            let size = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 40, as: UInt32.self)))
            return (8000...192000).contains(rate) && size == wav.count - 44 ? rate : nil
        }
    }

    // Scan the original PCM only after manual stop. The classifier's half-second
    // windows cannot distinguish a five-second pause from a slightly longer one.
    static func compressPauses(_ wav: Data) async throws -> Data {
        try Task.checkCancellation()
        guard let rate = captureRate(wav) else { return wav }
        let frames = (wav.count - 44) / 2
        let threshold = 5 * rate
        guard frames > threshold else { return wav }

        var result = Data()
        var copyFrom = 0
        func cutPause(_ start: Int, _ end: Int) {
            guard end - start > threshold else { return }
            // Leave a wholly quiet file to the existing no-speech check.
            if start == 0 && end == frames { return }
            let edge = rate * 3 / 10
            let left = start == 0 ? 0 : (end == frames ? edge : rate / 2)
            let right = end == frames ? 0 : (start == 0 ? edge : rate - rate / 2)
            result.append(wav[copyFrom..<(44 + (start + left) * 2)])
            copyFrom = 44 + (end - right) * 2
        }
        try wav.withUnsafeBytes { bytes in
            var start = 0
            for frame in 0..<frames {
                if frame.isMultiple(of: 65536) { try Task.checkCancellation() }
                let value = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: 44 + frame * 2, as: Int16.self))
                // Conservative peak threshold near -60 dBFS. Even one louder
                // sample splits the pause, so separate short gaps never add up.
                if value.magnitude > 32 {
                    if frame - start > threshold { cutPause(start, frame) }
                    start = frame + 1
                }
            }
            cutPause(start, frames)
        }
        guard copyFrom > 0 else { return wav }
        result.append(wav[copyFrom...])
        var riffSize = UInt32(result.count - 8).littleEndian
        var dataSize = UInt32(result.count - 44).littleEndian
        withUnsafeBytes(of: &riffSize) { result.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: &dataSize) { result.replaceSubrange(40..<44, with: $0) }
        return result
    }

    // Qwen can decode silence and the start cue as “嗯。”. Verify the sound
    // behind this specific hypothesis without cutting any microphone samples.
    static func verifiedLocalText(_ text: String, audio: Data, includesStart: Bool = true) async throws -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        let remainder: Substring
        if let prefix = line.prefixMatch(of: /(?:嗯+(?:[，,、。.!！?？…\s]+|$))+/) {
            remainder = line[prefix.range.upperBound...]
        } else if line.allSatisfy({ "。.…，,、！!？?".contains($0) }) {
            remainder = ""
        } else {
            return text
        }
        // Later rolling preview windows can start in the middle of a sentence.
        guard remainder.isEmpty || includesStart else { return text }
        let check: Check = remainder.isEmpty ? .isolatedSound : .opening
        guard try await detect(audio, check: check) == .background else { return text }
        return remainder.isEmpty ? nil : String(remainder)
    }

    // Runs off the main actor. The microphone tap only captures audio.
    static func detect(_ wav: Data) async throws -> Decision {
        try await detect(wav, check: .recording)
    }

    static func environment(_ wav: Data) async throws -> RecordingEnvironment {
        let observer = Observer(.environment)
        _ = try await analyze(wav, check: .environment, observer: observer)
        return observer.environment
    }

    private static func detect(_ wav: Data, check: Check) async throws -> Decision {
        try await analyze(wav, check: check, observer: Observer(check))
    }

    private static func analyze(_ wav: Data, check: Check, observer: Observer) async throws -> Decision {
        try Task.checkCancellation()
        let available = (wav.count - 44) / 2
        guard let rate = captureRate(wav), check != .recording || available >= rate / 2,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)
        else { return .uncertain }

        // Speech later in the recording cannot validate a spurious leading word.
        let frames = switch check {
        case .opening: min(available, rate / 2)
        case .environment: min(available, rate)
        default: available
        }
        let analyzer = SNAudioStreamAnalyzer(format: format)
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(value: 1, timescale: 2)
            request.overlapFactor = 0.5
            try analyzer.add(request, withObserver: observer)
        } catch { return .uncertain }
        defer { analyzer.removeAllRequests() }

        // Pad only the analysis copy so the final partial window is evaluated.
        let deadline = ContinuousClock.now + .seconds(2)
        var position = 0
        while position < frames {
            try Task.checkCancellation()
            if observer.decision == .speech { return .speech }
            guard ContinuousClock.now < deadline else { return .uncertain }
            let count = min(rate * 2, frames - position)
            let extra = position + count == frames ? rate / 4 + max(0, rate / 2 - frames) : 0
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count + extra)),
                  let samples = buffer.floatChannelData?[0] else { return .uncertain }
            buffer.frameLength = AVAudioFrameCount(count + extra)
            wav.withUnsafeBytes { bytes in
                for i in 0..<count {
                    let value = bytes.loadUnaligned(fromByteOffset: 44 + 2 * (position + i), as: Int16.self)
                    samples[i] = Float(Int16(littleEndian: value)) / 32768
                }
            }
            if check == .opening || check == .isolatedSound {
                // Give a quietly spoken reply a chance to pass the stricter check.
                // Gain applies only to this temporary analysis buffer.
                var peak: Float = 0
                for i in 0..<count { peak = max(peak, abs(samples[i])) }
                if peak > 0 && peak < 0.1 {
                    let gain = min(40, 0.1 / peak)
                    for i in 0..<count { samples[i] *= gain }
                }
            }
            if extra > 0 { samples.advanced(by: count).update(repeating: 0, count: extra) }
            analyzer.analyze(buffer, atAudioFramePosition: AVAudioFramePosition(position))
            position += count
        }
        analyzer.completeAnalysis()
        try Task.checkCancellation()
        return observer.decision
    }
}
