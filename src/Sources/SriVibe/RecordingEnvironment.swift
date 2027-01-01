import Foundation
import SriVibeCore

extension RecordingEnvironment {
    func title(_ chinese: Bool) -> String {
        switch self {
        case .automatic: chinese ? "自动检测" : "Automatic"
        case .standard: chinese ? "标准 · 安静环境" : "Standard · Quiet"
        case .office: chinese ? "办公室 · 空调" : "Office · HVAC"
        case .road: chinese ? "汽车 · 道路" : "Car · Road"
        case .rail: chinese ? "火车 · 地铁" : "Train · Metro"
        case .wind: chinese ? "户外 · 风噪" : "Outdoor · Wind"
        }
    }

    // Extra low-cut stage after capture. Never change a running audio route.
    var cutoff: Double {
        switch self {
        case .automatic, .standard: 0
        case .office: 70
        case .road: 90
        case .rail: 110
        case .wind: 140
        }
    }

    // Second-order Butterworth high-pass on the capture sink's mono PCM16 WAV.
    // Preserve timing and the header. Work on a copy, outside the microphone tap.
    func filtered(_ wav: Data) async throws -> Data {
        try Task.checkCancellation()
        guard cutoff > 0, let rate = VoiceActivity.captureRate(wav) else { return wav }
        let k = tan(Double.pi * cutoff / Double(rate))
        let norm = 1 / (1 + sqrt(2.0) * k + k*k)
        let a1 = 2 * (k*k - 1) * norm
        let a2 = (1 - sqrt(2.0) * k + k*k) * norm
        var result = wav
        try result.withUnsafeMutableBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for index in 22..<samples.count {
                if index.isMultiple(of: 16384) { try Task.checkCancellation() }
                let x = Double(Int16(littleEndian: samples[index]))
                let y = norm * (x - 2*x1 + x2) - a1*y1 - a2*y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                samples[index] = Int16(clamping: Int(y.rounded())).littleEndian
            }
        }
        return result
    }
}

struct EnvironmentVotes {
    private var scores: [RecordingEnvironment: [Double]] = [:]
    private static let classes: [(RecordingEnvironment, [String])] = [
        (.rail, ["train", "rail_transport", "railroad_car", "subway_metro", "train_wheels_squealing"]),
        (.road, ["traffic_noise", "engine", "engine_idling", "engine_accelerating_revving", "bus"]),
        (.wind, ["wind", "wind_noise_microphone"]),
        (.office, ["air_conditioner", "mechanical_fan"])
    ]

    mutating func addWindow(_ confidence: (String) -> Double) {
        // Related labels in one window count as a single vote.
        for (profile, labels) in Self.classes {
            let score = labels.map(confidence).max() ?? 0
            if score >= 0.40 { scores[profile, default: []].append(score) }
        }
    }

    var match: RecordingEnvironment {
        let ranked = scores.filter { $0.value.count >= 2 }
            .mapValues { $0.reduce(0,+) }.sorted { $0.value > $1.value }
        guard let best = ranked.first, ranked.count == 1 || best.value - ranked[1].value >= 0.15 else {
            return .standard
        }
        return best.key
    }
}
