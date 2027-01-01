import CoreText
import SwiftUI
import SriVibeCore

/// Reveal the already typeset line. Character boundaries are measured once per
/// transition so kerning and the capsule's target width stay constant.
struct StatusDecode {
    struct Frame {
        let visible: String
        let outgoing: String
        let oldOpacity: Double
        let prefixWidth: CGFloat
        let revealedWidth: CGFloat
        let edge: CGFloat
        let cursor: Double
        let pattern: Int
    }

    private let text: String
    private let outgoing: String
    private let prefix: Int
    private let stops: [CGFloat]
    private let delay: Double
    private let step: Double
    private let settle: Double
    private let trail: Double
    private let revealEnd: Double
    var duration: Double { revealEnd + trail }

    init?(from old: String, to text: String, phase: VoiceSessionState, afterWave: Bool = false) {
        guard phase != .idle, phase != .recording, !text.isEmpty, old != text else { return nil }
        self.text = text
        outgoing = old
        prefix = zip(old, text).prefix { $0 == $1 }.count
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]))
        var offset = 0
        var positions: [CGFloat] = [0]
        for character in text {
            offset += character.utf16.count
            positions.append(CTLineGetOffsetForStringIndex(line, offset, nil))
        }
        stops = positions
        let quick = phase == .completed || phase == .cancelled || phase == .inserting
        let fade = old.isEmpty ? 0.0 : (quick ? 0.035 : 0.060)
        // Wait for the waveform to clear the text lane.
        delay = afterWave ? CapsulePose.duration(phase) * 0.58 : fade
        trail = quick ? 0.055 : 0.080
        let intervals = Double(max(0, text.count - prefix - 1))
        // Keep the fade and cursor tail short. Spend the extra 80 ms on the
        // first glyph and distribute the remainder across the changed suffix.
        let firstGlyph = quick ? 0.030 : 0.050
        let cadence = quick ? 0.020 : 0.035
        let minimum = delay + firstGlyph + trail
        let natural = min(quick ? 0.190 : 0.320, minimum + intervals * cadence)
        let total = max(0.180, minimum, natural) + 0.080
        revealEnd = total - trail
        settle = intervals == 0 ? revealEnd - delay : firstGlyph + 0.015
        step = intervals == 0 ? 0 : (revealEnd - delay - settle) / intervals
    }

    func frame(at seconds: Double) -> Frame? {
        guard seconds < duration else { return nil }
        let elapsed = max(0, seconds - delay)
        let fade = delay > 0 ? max(0, 1 - seconds / delay) : 0
        let count = stops.count - 1
        let progress: Double
        if seconds >= revealEnd { progress = Double(count - prefix) }
        else if elapsed <= settle || step == 0 { progress = elapsed / settle }
        else { progress = 1 + (elapsed - settle) / step }
        let index = min(count, prefix + Int(progress))
        let next = min(count, index + 1)
        let fraction = progress - floor(progress)
        let edge = stops[index] + (stops[next] - stops[index]) * fraction
        let pulse = min(1, max(0, (seconds - revealEnd) / trail))
        return Frame(visible: String(text.prefix(index)), outgoing: outgoing, oldOpacity: fade,
                     prefixWidth: stops[prefix], revealedWidth: stops[index], edge: edge,
                     cursor: seconds < delay ? 0 : 1 - pulse * pulse, pattern: Int(seconds * 60))
    }
}

struct DecodingStatusLabel: View {
    let text: String
    let frame: StatusDecode.Frame?
    let tint: Color
    let reduced: Bool
    var shimmer = false

    var body: some View {
        if let frame, !reduced {
            StatusLabel(text: text)
                .mask(alignment: .leading) {
                    Rectangle().frame(width: frame.revealedWidth)
                }
                .overlay(alignment: .leading) {
                    if frame.oldOpacity > 0 && !frame.outgoing.isEmpty {
                        StatusLabel(text: frame.outgoing)
                            .fixedSize()
                            .blur(radius: 1.4 * (1 - frame.oldOpacity))
                            .opacity(frame.oldOpacity)
                            .mask { Rectangle().padding(.leading, frame.prefixWidth) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .clipped()
                    }
                }
                .overlay {
                    Canvas { context, size in
                        let x = min(size.width - 9, frame.edge)
                        let y = size.height * 0.5
                        context.opacity = frame.cursor
                        if frame.visible != text {
                            for column in 0..<3 {
                                for row in 0..<5 where (row * 7 + column * 3 + frame.pattern) % 5 < 2 {
                                    let point = CGRect(x: x + CGFloat(column) * 2.2 + 2,
                                                       y: y + CGFloat(row - 2) * 2.3 - 0.75,
                                                       width: 1.5, height: 1.5)
                                    context.fill(Path(point), with: .color(tint.opacity(0.8)))
                                }
                            }
                        }
                        let bar = CGRect(x: x + 0.3, y: y - 5.5, width: 1.2, height: 11)
                        context.fill(Path(bar), with: .color(tint))
                    }
                    // Reserve drawing space past the final glyph without moving the label.
                    .padding(.trailing, -9)
                    .shadow(color: tint.opacity(0.85), radius: 2)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        } else if shimmer && !reduced {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                let x = phase * 1.8 - 0.4
                let base = Color.white.opacity(0.74)
                StatusLabel(text: text)
                    .foregroundStyle(LinearGradient(colors: [base, tint, .white, tint, base],
                        startPoint: UnitPoint(x: x - 0.4, y: 0.5), endPoint: UnitPoint(x: x + 0.4, y: 0.5)))
            }
        } else {
            StatusLabel(text: text)
        }
    }
}
