import Accelerate
import Foundation
import SriVibeCore

struct WaveformSignal {
    var samples: [Double] = []
    var bands: [Double] = []
    var history: [[Double]] = []
    var peaks: [Double] = []

    static let size = 1024
    private static let window = vDSP.window(
        ofType: Float.self, usingSequence: .hanningDenormalized,
        count: size, isHalfWindow: false)

    @MainActor private static let transform = try? vDSP.DiscreteFourierTransform(
        count: size, direction: .forward,
        transformType: .complexComplex, ofType: Float.self)

    @MainActor mutating func update(_ audio: ([Float], Double), for preset: CapsuleWaveform) {
        let (pcm, rate) = audio
        guard pcm.count == Self.size, rate > 0 else { return }
        if preset == .oscilloscope {
            // Align on a rising zero crossing to keep periodic sounds readable.
            let start = (1..<256).first { pcm[$0 - 1] <= 0 && pcm[$0] > 0 } ?? 0
            samples = (0..<73).map { tanh(Double(pcm[start + $0 * 5]) * 12) }
            return
        }
        guard let fft = Self.transform else { return }
        let result = fft.transform(
            real: vDSP.multiply(pcm, Self.window),
            imaginary: [Float](repeating: 0, count: Self.size))
        let upper = min(10000, rate / 2) * Double(Self.size) / rate
        bands = (0..<16).map { i in
            // Logarithmic spacing with a minimum of one bin per band.
            func edge(_ index: Int) -> Int {
                max(index + 1, Int(pow(upper, Double(index) / 16)))
            }
            var peak: Float = 0
            for j in edge(i)..<edge(i + 1) {
                peak = max(peak, hypot(result.real[j], result.imaginary[j]))
            }
            return min(1, max(0, (20 * log10(Double(peak) / 256 + 1e-6) + 65) / 55))
        }
        peaks = bands.enumerated().map { i, level in
            max(level, (peaks.indices.contains(i) ? peaks[i] : 0) - 0.025)
        }
        history = Array(history.suffix(10)) + [bands]
    }
}

extension CapsuleWaveform {
    var needsSamples: Bool {
        switch self {
        case .oscilloscope, .spectrum, .spectrogram, .equalizer, .ledMatrix, .sunburst,
            .peakHold, .stereo, .piano, .faders:
            true
        default: false
        }
    }
}
