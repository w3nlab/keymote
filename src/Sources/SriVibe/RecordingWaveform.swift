import SwiftUI
import SriVibeCore

struct RecordingWaveform: View {
    let preset: CapsuleWaveform
    let levels: [Double]
    let phase: Double
    let layout: RecordingLayout
    var signal = WaveformSignal()
    var scale: CGFloat = 1
    var spacing: CGFloat = 1
    var transition: CapsulePose?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ViewBuilder var body: some View {
        switch preset {
        case .bars:
            if let transition { particles(transition) } else { bars.scaleEffect(scale) }
        default:
            let wave = transition?.wave ?? 1
            let offset = transition.map { $0.iconX + layout.waveOffset * wave } ?? 0
            let angle = reduced ? 0 : phase
            Group {
                if preset == .line {
                    Self.linePath(amplitude: Self.lineAmplitude(levels), phase: angle)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: RecordingLayout.waveformWidth)
                        .scaleEffect(x: spacing, y: 1)
                } else {
                    SoundGlyph(preset: preset, levels: levels, phase: angle, signal: signal, spacing: spacing)
                }
            }
                .frame(width: RecordingLayout.waveformWidth * spacing, height: 24)
                .scaleEffect(wave * scale)
                .offset(x: offset)
                .opacity(Double(layout.progress * wave))
        }
    }

    // A short envelope keeps speech responsive without drawing ambient noise.
    static func lineAmplitude(_ levels: [Double]) -> Double {
        let peak = levels.suffix(4).max() ?? 0
        return sqrt(min(1, max(0, (peak - 0.02) / 0.98))) * 10
    }

    static func linePath(amplitude: Double, phase: Double) -> Path {
        let width = RecordingLayout.waveformWidth - 8
        var path = Path()
        path.move(to: CGPoint(x: 4, y: 12))
        for i in 1...144 {
            let t = Double(i) / 144
            let envelope = sin(.pi * t)
            let y = amplitude * envelope * sin(6 * .pi * t + phase)
            path.addLine(to: CGPoint(x: 4 + width * t, y: 12 + y))
        }
        return path
    }

    static func height(levels: [Double], at index: Int) -> CGFloat {
        let level = min(1, max(0, levels[index]))
        let amplitude = level * (1.35 - 0.35 * level)
        let weight = 1 - abs(Double(index) - Double(RecordingLayout.barCenter)) * 0.75 / Double(RecordingLayout.barCenter)
        return 2 + 20 * weight * amplitude
    }

    private var bars: some View {
        HStack(spacing: 0) {
            ForEach(levels.indices, id: \.self) { i in
                let amount = layout.formation(at: i)
                Capsule()
                    .frame(width: RecordingLayout.barWidth * (2 - amount),
                           height: layout.height(at: i, live: Self.height(levels: levels, at: i)))
                    .opacity(Double(min(1, amount * 2)))
                    .frame(width: RecordingLayout.barPitch * spacing)
            }
        }
    }

    // Converge the live waveform into the five columns of the status matrix.
    private func particles(_ pose: CapsulePose) -> some View {
        let heights = levels.indices.map { Self.height(levels: levels, at: $0) }
        return Canvas { context, size in
            let w = pose.wave
            for i in heights.indices {
                let barX = (CGFloat(i) - RecordingLayout.barCenter) * RecordingLayout.barPitch
                let column = (2 * i + 1) * 5 / (2 * heights.count) - 2
                let x = size.width / 2 + pose.iconX + (layout.waveOffset + barX * scale * spacing) * w
                    + CGFloat(column) * 3.6 * (1 - w)
                let h = 2 + (heights[i] * scale - 2) * w
                let width = RecordingLayout.barWidth * (1 + (scale - 1) * w)
                let rect = CGRect(x: x - width / 2, y: (size.height - h) / 2,
                                  width: width, height: h)
                context.opacity = min(1, w * 2)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white))
                for row in (i.isMultiple(of: 2) ? [-2, -1] : [1, 2]) {
                    let y = size.height / 2 + CGFloat(row) * 3.6 * (1 - w)
                    context.opacity = 0.8 * sin(.pi * w)
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.15, y: y - 1.15, width: 2.3, height: 2.3)),
                                 with: .color(.white))
                }
            }
        }
    }
}
