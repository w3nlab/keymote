import SwiftUI

/// Native 5×5 status patterns inspired by https://www.assistant-ui.com/design/components/dot-matrix
public enum DotMatrixState: String, CaseIterable, Sendable {
    case idle, loading, thinking, streaming, searching, syncing, connecting, waiting
    case uploading, downloading, listening, speaking, recording
    case success, error, warning, info, paused, stopped, offline

    public var animates: Bool {
        switch self {
        case .idle, .success, .info, .paused, .stopped, .offline: false
        default: true
        }
    }

    public var tint: Color {
        let rgb: Int = switch self {
        case .connecting, .info: 0x64B5FF
        case .listening, .recording: 0x42E8C0
        case .loading, .downloading: 0x52B8FF
        case .thinking, .syncing: 0xA78BFA
        case .searching, .warning: 0xFFB347
        case .streaming, .speaking, .uploading: 0x38D9FF
        case .waiting, .paused: 0xFAD46B
        case .success: 0x4ADE80
        case .error: 0xFF625F
        case .idle, .stopped, .offline: 0xCFD9E8
        }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    static func highlight(_ intensity: Double) -> Double {
        let peak = max(0, (intensity - 0.76) / 0.24)
        return peak * peak
    }

    // Row-major cells. Time is supplied by the caller to keep every dot on one clock.
    func brightness(_ index: Int, at time: Double, levels: [Double], reduced: Bool) -> Double {
        let row = index / 5, col = index % 5
        let y = Double(row), x = Double(col)
        func pulse(_ period: Double, _ offset: Double, _ low: Double) -> Double {
            if reduced { return 1 }
            let wave = cos(2 * .pi * ((time + offset) / period))
            return low + (1 - low) * (1 + wave) * 0.5
        }
        func glyph(_ on: Bool) -> Double { on ? 1 : 0.15 }
        switch self {
        case .idle: return 0.3
        case .offline: return 0.15
        case .loading:
            guard max(abs(x - 2), abs(y - 2)) == 2 else { return 0.15 }
            let wave = pulse(1.25, -1.25 * atan2(y - 2, x - 2) / (2 * .pi), 0)
            return 0.15 + 0.85 * pow(wave, 5)
        case .thinking: return pulse(1.2, 0.09 * (x + y), 0.2)
        case .streaming: return pulse(0.9, sin(x * 2.7) - y * 0.12, 0.15)
        case .searching: return pulse(1.1, -0.12 * x, 0.2)
        case .syncing: return pulse(1.3, -1.3 * atan2(y - 2, x - 2) / (2 * .pi), 0.2)
        case .connecting: return pulse(1.4, -0.18 * max(abs(x - 2), abs(y - 2)), 0.15)
        case .waiting: return row == 2 && col.isMultiple(of: 2) ? pulse(1.2, -x * 0.09, 0.2) : 0.15
        case .uploading: return pulse(1, y * 0.12, 0.2)
        case .downloading: return pulse(1, -y * 0.12, 0.2)
        case .listening, .speaking:
            if levels.count == 5 && !reduced {
                // Keep a quiet baseline. Each column grows from the middle with real audio.
                let level = levels[col].isFinite ? min(1, max(0, levels[col])) : 0
                let height = sqrt(level) * (2.7 - 0.28 * abs(x - 2))
                if row == 2 { return 0.52 + level * 0.48 }
                return 0.13 + 0.87 * min(1, max(0, height - abs(y - 2) + 0.75))
            }
            if reduced { return glyph(abs(y - 2) <= [0, 1, 2, 1, 0][col]) }
            let fast = self == .speaking
            return pulse((fast ? 0.58 : 0.95) + (fast ? 0.17 : 0.25) * sin(x * 4), cos(x * 1.7), fast ? 0.2 : 0.25)
        case .recording: return abs(row - 2) + abs(col - 2) <= 1 ? pulse(1.4, 0, 0.3) : 0.12
        case .success: return glyph((row + col == 5 && col > 0) || index == 15)
        case .error: return row == col || row + col == 4 ? pulse(1.1, 0, 0.4) : 0.15
        case .warning: return col == 2 && row != 3 ? pulse(1.6, 0, 0.45) : 0.15
        case .info: return glyph(col == 2 && row != 1)
        case .paused: return glyph((1...3).contains(row) && (col == 1 || col == 3))
        case .stopped: return glyph((1...3).contains(row) && (1...3).contains(col))
        }
    }
}

/// Pass five normalized microphone levels for metered listening or speaking.
/// Otherwise these two states play a built-in loop. Decorative when label is nil.
public struct DotMatrix: View {
    public let state: DotMatrixState
    private let size: CGFloat
    private let levels: [Double]
    private let label: String?
    private let tintOverride: Color?
    @Environment(\.accessibilityReduceMotion) private var reduced

    public init(_ state: DotMatrixState, size: CGFloat = 20, levels: [Double] = [], label: String? = nil, tint: Color? = nil) {
        self.state = state
        self.size = size
        self.levels = levels
        self.label = label
        tintOverride = tint
    }

    func frame(at time: TimeInterval, reduced: Bool) -> some View {
        Canvas { context, bounds in
            let step = bounds.width / 5
            let diameter = step * 0.65
            let tint = tintOverride ?? state.tint
            for i in 0..<25 {
                let x = (CGFloat(i % 5) + 0.5) * step
                let y = (CGFloat(i / 5) + 0.5) * step
                let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
                let intensity = state.brightness(i, at: time, levels: levels, reduced: reduced)
                let peak = DotMatrixState.highlight(intensity)
                if peak > 0 {
                    let halo = rect.insetBy(dx: -diameter, dy: -diameter)
                    context.fill(Path(ellipseIn: halo), with: .radialGradient(
                        Gradient(colors: [tint.opacity(0.55 * peak), .clear]),
                        center: CGPoint(x: x, y: y), startRadius: 0, endRadius: halo.width / 2))
                }
                let dot = Path(ellipseIn: rect)
                context.fill(dot, with: .color(tint.opacity(intensity)))
                if peak > 0 {
                    context.fill(dot, with: .color(.white.opacity(peak * (state.animates && !reduced ? 0.82 : 0.25))))
                }
            }
        }
        .frame(width: size, height: size)
    }

    public var body: some View {
        let metered = levels.count == 5 && (state == .listening || state == .speaking)
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || !state.animates || metered)) { tick in
                frame(at: tick.date.timeIntervalSinceReferenceDate, reduced: reduced)
            }
            .id(state)
            .transition(.opacity)
        }
        .frame(width: size, height: size)
        .animation(reduced ? nil : .easeInOut(duration: 0.3), value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label ?? state.rawValue))
        .accessibilityHidden(label == nil)
    }
}
