import SwiftUI
import KeymoteDotMatrix
import SriVibeCore

// Capsule cancellation scales the current frame uniformly around its center. Keep
// the glow outside the capsule clip so the line can bloom into the panel.
struct CapsuleShutdown {
    static let duration = 0.480
    let scale: CGFloat
    let brightness: CGFloat
    let contraction: CGFloat
    let extinction: CGFloat

    init(elapsed: Double) {
        func ramp(_ start: Double, _ duration: Double) -> CGFloat {
            let t = min(1, max(0, (elapsed - start) / duration))
            return t * t * (3 - 2 * t)
        }
        scale = 1 - ramp(0, 0.100)
        brightness = ramp(0.065, 0.055)
        // Hold the fully lit line for 160 ms before drawing its ends inward.
        contraction = ramp(0.280, 0.120)
        extinction = ramp(0.400, 0.080)
    }
}

struct ShutdownLight: View {
    let frame: CapsuleShutdown
    let width: CGFloat

    var body: some View {
        let ice = Color(red: 0.12, green: 0.76, blue: 1)
        let dot = 5.0 * (1 - frame.extinction)
        let line = max(64, width) * 0.75 * (1 - frame.contraction) + dot * frame.contraction
        ZStack {
            Capsule()
                .fill(ice)
                .frame(width: line, height: 0.75 + 0.75 * frame.brightness)
                .overlay {
                    Capsule().fill(Color(red: 0.78, green: 0.96, blue: 1))
                        .frame(width: 1, height: 12 * frame.brightness * (1 - frame.contraction))
                        .opacity(1 - frame.contraction)
                }
                .opacity(1 - frame.contraction * frame.contraction)
            Circle().fill(.white).frame(width: dot, height: dot)
                .opacity(frame.contraction)
        }
        .shadow(color: ice, radius: 2)
        .shadow(color: ice, radius: 6)
        .shadow(color: .black.opacity(0.65), radius: 3)
        .opacity((0.45 * (1 - frame.scale) + 0.55 * frame.brightness) * (1 - frame.extinction))
    }
}

// All distances are relative to the capsule center, including during a resize.
struct CapsulePose {
    var width: CGFloat
    var height: CGFloat = 32
    var wave: CGFloat = 0
    var iconX: CGFloat = 0
    var content: CGFloat = 1
    var label: CGFloat = 1
    var sweep: CGFloat = 1
    var opacity: CGFloat = 1
    var decode: StatusDecode.Frame?
    var shutdown: CapsuleShutdown?

    static let seed = CapsulePose(width: 6, height: 6, content: 0, label: 0, opacity: 0)

    static func target(_ phase: VoiceSessionState, title: String) -> Self {
        if phase == .recording { return Self(width: RecordingLayout.width, wave: 1, label: 0) }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let width = min(271, ceil((title as NSString).size(withAttributes: [.font: font]).width))
        let extra = title.isEmpty ? 0 : width + 5
        return Self(width: 44 + extra, iconX: -extra / 2, label: title.isEmpty ? 0 : 1)
    }

    static func duration(_ phase: VoiceSessionState) -> Double {
        switch phase {
        case .recording: 0.36
        case .recognizing: 0.26
        case .processing: 0.20
        case .inserting: 0.18
        case .completed: 0.25
        case .idle: 0.24
        default: 0.22
        }
    }

    // Form the center first, then reveal the live waveform symmetrically.
    // The controls follow the capsule edges, so this move must not overshoot.
    func openRecording(progress t: CGFloat) -> Self {
        let center = Self(width: RecordingLayout.initialWidth, wave: 1, label: 0)
        let lead: CGFloat = 0.20
        if t < lead {
            let fraction = max(0, t / lead)
            var frame = toward(center, progress: fraction)
            frame.width = width + (center.width - width) * Self.ease(fraction)
            frame.sweep = 1
            return frame
        }
        var frame = center
        frame.width += (RecordingLayout.width - center.width) * Self.ease((t - lead) / (1 - lead))
        return frame
    }

    private static func ease(_ x: CGFloat) -> CGFloat {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }

    func toward(_ end: Self, progress t: CGFloat) -> Self {
        if t <= 0 { return self }
        if t >= 1 { return end }
        func mix(_ a: CGFloat, _ b: CGFloat, _ fraction: CGFloat) -> CGFloat {
            a + (b - a) * fraction
        }
        let closing = end.content == 0
        let travel = Self.ease(t)
        // A small damped overshoot on width only. Keep the light point round.
        let spring = closing ? Self.ease(t / 0.82) : 1 - exp(-6 * t) * (cos(6 * t) + sin(6 * t))
        let changingWave = abs(wave - end.wave) > 0.01
        let shift = changingWave && end.wave == 0 ? Self.ease((t - 0.38) / 0.44) : travel
        return Self(width: mix(width, end.width, spring),
                    height: mix(height, end.height, closing ? Self.ease(t / 0.82) : Self.ease(t / 0.55)),
                    wave: mix(wave, end.wave, Self.ease(t / 0.8)),
                    iconX: mix(iconX, end.iconX, shift),
                    content: mix(content, end.content, closing ? Self.ease(t / 0.5) : Self.ease(t / 0.65)),
                    label: mix(label, end.label, end.label == 0 ? Self.ease(t / 0.35) : (changingWave ? Self.ease((t - 0.58) / 0.42) : shift)),
                    sweep: closing ? 1 : t,
                    opacity: mix(opacity, end.opacity, closing ? Self.ease((t - 0.8) / 0.2) : Self.ease(t / 0.15)))
    }
}

struct VoiceCapsule: View {
    @ObservedObject var hud: VoiceOverlayController
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var tint: Color {
        switch hud.state {
        case .preparing: Color(red: 0.64, green: 0.86, blue: 1)
        case .recognizing: Color(red: 0.41, green: 0.83, blue: 1)
        case .processing where hud.searching: .cyan
        case .processing: Color(red: 0.64, green: 0.53, blue: 1)
        case .inserting: .cyan
        case .completed: .mint
        case .failed: Color(red: 1, green: 0.33, blue: 0.32)
        case .noSpeech: .orange
        default: .white
        }
    }

    var body: some View {
        let target = hud.capsuleTarget
        let pose = hud.pose ?? target
        let level = reduced || hud.state != .recording ? 0 : min(1, hud.levels.last ?? 0)
        let lighting = !reduced && ((hud.state == .preparing && hud.title.isEmpty)
            || (hud.state == .recording && (pose.wave < 1 || pose.width < RecordingLayout.width)))
        ZStack {
            Capsule().fill(.black)
            if hud.state != .cancelled {
                if !reduced && !lighting && pose.sweep < 1 {
                    LinearGradient(colors: [.clear, .cyan.opacity(0.055), .white.opacity(0.14), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 46, height: 60)
                        .rotationEffect(.degrees(22))
                        .offset(x: (pose.width + 76) * (pose.sweep - 0.5))
                }
                if lighting {
                    let layout = RecordingLayout(width: pose.wave < 1 ? 0 : pose.width)
                    recordingLight(layout)
                } else if pose.wave < 1 {
                    DotMatrix(hud.indicator, size: 18)
                        .offset(x: pose.iconX)
                        .opacity((1 - min(1, pose.wave * 3)) * pose.content)
                }
                if pose.wave > 0 && hud.state != .recording {
                    particles(pose).opacity(pose.content)
                }
                if hud.state != .recording && !hud.title.isEmpty {
                    HStack(alignment: .center, spacing: 5) {
                        Color.clear.frame(width: 18, height: 24)
                        DecodingStatusLabel(text: hud.title, frame: pose.decode, tint: tint, reduced: reduced)
                    }
                    .frame(width: max(18, target.width - hud.actionWidth - 26))
                    .offset(x: pose.iconX - target.iconX - hud.actionWidth / 2 + 6 * (1 - pose.label))
                    .opacity(pose.label * pose.content)
                }
                if !lighting { Circle().fill(.white).frame(width: 5, height: 5).opacity(1 - pose.content) }
            }
        }
        .foregroundStyle(.white)
        .frame(width: pose.width, height: pose.height)
        .clipShape(Capsule())
        .overlay {
            Capsule().strokeBorder(
                LinearGradient(colors: [tint.opacity(0.55 + level * 0.4), tint.opacity(0.12),
                                        tint.opacity(0.4 + level * 0.4)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
                .shadow(color: tint.opacity(0.28 + level * 0.35), radius: 2)
                .clipShape(Capsule())
                .animation(reduced ? nil : .easeOut(duration: 0.15), value: tint)
        }
        .opacity(pose.opacity)
        .allowsHitTesting(false)
    }

    // The bright center splits into two moving tips as the live bars take over.
    private func recordingLight(_ layout: RecordingLayout) -> some View {
        let ice = Color(red: 0.38, green: 0.87, blue: 1)
        let split = Double(min(1, layout.progress * 4))
        return Capsule()
            .fill(LinearGradient(colors: [ice, .white, .white.opacity(1 - split), .white, ice],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: layout.gap, height: 1.6)
            .shadow(color: ice, radius: 2)
            .shadow(color: ice, radius: 5)
            .opacity(Double(min(1, (1 - layout.progress) * 3)))
    }

    // Split ten waveform bars into five pairs. Each pair converges into
    // one matrix column, then the live dot animation takes over.
    private func particles(_ pose: CapsulePose) -> some View {
        let heights = hud.levels.indices.map { hud.waveformHeight(at: $0) }
        return Canvas { context, size in
            let w = pose.wave
            for i in heights.indices {
                let x = size.width / 2 + pose.iconX + (CGFloat(i) - 4.5) * RecordingLayout.barWidth * 2 * w
                    + CGFloat(i / 2 - 2) * 3.6 * (1 - w)
                let h = 2 + (heights[i] - 2) * w
                let rect = CGRect(x: x - RecordingLayout.barWidth / 2, y: (size.height - h) / 2,
                                  width: RecordingLayout.barWidth, height: h)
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
