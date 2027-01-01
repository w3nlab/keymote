import SriVibeCore
import SwiftUI

extension CapsuleWaveform {
    func title(chinese: Bool) -> String {
        switch self {
        case .bars: chinese ? "条形" : "Bars"
        case .line: chinese ? "线条" : "Line"
        case .equalizer: chinese ? "均衡器" : "Equalizer"
        case .oscilloscope: chinese ? "示波器" : "Oscilloscope"
        case .pulse: chinese ? "脉冲" : "Pulse"
        case .voiceMemo: chinese ? "语音备忘" : "Voice Memo"
        case .sunburst: chinese ? "日芒" : "Sunburst"
        case .vuMeter: chinese ? "指针表" : "VU Meter"
        case .spectrum: chinese ? "频谱" : "Spectrum"
        case .vinyl: chinese ? "黑胶" : "Vinyl"
        case .ledMatrix: chinese ? "LED点阵" : "LED Matrix"
        case .sineStack: chinese ? "叠浪" : "Sine Stack"
        case .speaker: chinese ? "音箱" : "Speaker"
        case .dotRing: chinese ? "星环" : "Dot Ring"
        case .volume: chinese ? "扩音器" : "Volume"
        case .stepLine: chinese ? "阶梯" : "Step Line"
        case .microphone: chinese ? "麦克风" : "Microphone"
        case .blob: chinese ? "流体" : "Blob"
        case .peakHold: chinese ? "峰值保持" : "Peak Hold"
        case .cassette: chinese ? "磁带" : "Cassette"
        case .mountain: chinese ? "山峦" : "Mountain"
        case .stereo: chinese ? "双轨" : "Stereo"
        case .arcs: chinese ? "同心弧" : "Arcs"
        case .piano: chinese ? "钢琴" : "Piano"
        case .spectrogram: chinese ? "声谱图" : "Spectrogram"
        case .knob: chinese ? "旋钮" : "Knob"
        case .voiceMessage: chinese ? "语音气泡" : "Voice Message"
        case .ringWave: chinese ? "环形波" : "Ring Wave"
        case .metronome: chinese ? "节拍器" : "Metronome"
        case .bubbles: chinese ? "气泡" : "Bubbles"
        case .faders: chinese ? "推子" : "Faders"
        case .strings: chinese ? "琴弦" : "Strings"
        case .broadcast: chinese ? "广播塔" : "Broadcast"
        case .jumpingDots: chinese ? "跳点" : "Jumping Dots"
        case .drum: chinese ? "鼓点" : "Drum"
        case .headphones: chinese ? "耳机" : "Headphones"
        case .helix: chinese ? "双螺旋" : "Helix"
        case .nowPlaying: chinese ? "正在播放" : "Now Playing"
        }
    }
}

struct WaveformPicker: View {
    let preset: CapsuleWaveform
    let chinese: Bool
    let select: (CapsuleWaveform) -> Void
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack {
                WaveformPreview(preset: preset, playing: !open)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chinese ? "选择胶囊波形" : "Choose capsule waveform")
        .accessibilityValue(preset.title(chinese: chinese))
        .help(preset.title(chinese: chinese))
        .popover(isPresented: $open) {
            WaveformGallery(preset: preset, chinese: chinese) { item in
                open = false
                select(item)
            }
        }
    }
}

struct WaveformGallery: View {
    static let columns = 6
    static let items = CapsuleWaveform.allCases.filter { $0 != .bars && $0 != .line } + [.bars, .line]

    let preset: CapsuleWaveform
    let chinese: Bool
    let select: (CapsuleWaveform) -> Void
    @State private var hovered: CapsuleWaveform?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(chinese ? "胶囊波形" : "Capsule waveform").font(.headline)
                Spacer()
                Text(chinese ? "模拟音量 · 点击选择" : "Simulated audio · Click to select").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: Self.columns),
                    spacing: Self.gap
                ) {
                    ForEach(Self.items, id: \.self) { item in
                        Button {
                            select(item)
                        } label: {
                            VStack(spacing: 5) {
                                Capsule().fill(Color(white: 0.075)).frame(width: 96, height: 32)
                                Text(item.title(chinese: chinese)).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1).frame(height: 17)
                            }
                            .frame(maxWidth: .infinity).frame(height: Self.rowHeight)
                            .background(
                                .primary.opacity(hovered == item ? 0.11 : 0.04),
                                in: .rect(cornerRadius: 10)
                            )
                            .overlay {
                                if item == preset {
                                    RoundedRectangle(cornerRadius: 10).strokeBorder(
                                        Color.accentColor, lineWidth: 2)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(item == preset ? .isSelected : [])
                        .onHover { inside in
                            if inside { hovered = item } else if hovered == item { hovered = nil }
                        }
                    }
                }
                .overlay {
                    // Only the transparent drawing layer ticks. Buttons, names and
                    // scroll layout stay outside the animation's update cycle.
                    WaveformPreviewClock { frame in
                        Canvas { context, size in
                            Self.draw(frame, in: context, width: size.width)
                        }
                    }
                    .environment(\.colorScheme, .dark)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }.padding(16).frame(width: 720, height: 580)
    }

    private static let gap: CGFloat = 8
    private static let rowHeight: CGFloat = 66

    static func draw(_ frame: WaveformPreviewFrame, in context: GraphicsContext, width: CGFloat) {
        let pitch = (width + gap) / CGFloat(columns)
        for (index, item) in items.enumerated() {
            var cell = context
            let x = (CGFloat(index % columns) + 0.5) * pitch - gap / 2
            // The label and gap below each 32-point capsule occupy 22 points.
            let y = CGFloat(index / columns) * (rowHeight + gap) + (rowHeight - 22) / 2
            cell.translateBy(x: x, y: y)
            switch item {
            case .bars:
                for i in frame.levels.indices {
                    let h = RecordingWaveform.height(levels: frame.levels, at: i)
                    let x = (CGFloat(i) - RecordingLayout.barCenter) * RecordingLayout.barPitch
                    let rect = CGRect(x: x - 0.5, y: -h / 2, width: RecordingLayout.barWidth, height: h)
                    cell.fill(Path(roundedRect: rect, cornerRadius: 0.5), with: .color(.white))
                }
            case .line:
                cell.translateBy(x: -RecordingLayout.waveformWidth / 2, y: -12)
                let path = RecordingWaveform.linePath(
                    amplitude: RecordingWaveform.lineAmplitude(frame.levels),
                    phase: frame.angle)
                cell.stroke(path, with: .color(.white), lineWidth: 1.5)
            default:
                let glyph = SoundGlyph(preset: item, levels: frame.levels, phase: frame.angle, signal: .init())
                glyph.render(
                    in: cell, size: CGSize(width: RecordingLayout.waveformWidth, height: 24),
                    contrast: .black)
            }
        }
    }
}

struct WaveformPreviewFrame {
    let angle: Double
    let levels: [Double]

    init(angle: Double) {
        self.angle = angle
        let envelope = 0.62 + 0.35 * sin(angle * 1.4)
        levels = (0..<RecordingLayout.barCount).map { i in
            let t = Double(i)
            return envelope * (0.5 + 0.32 * sin(t * 0.63 + angle) + 0.18 * cos(t * 1.8 + angle))
        }
    }
}

private struct WaveformPreviewClock<Content: View>: View {
    var playing = true
    @State private var start = Date()
    @ViewBuilder let content: (WaveformPreviewFrame) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if playing && !reduced {
            TimelineView(.animation(minimumInterval: 1 / 20)) { time in
                content(WaveformPreviewFrame(angle: time.date.timeIntervalSince(start) * 5))
            }
        } else {
            content(WaveformPreviewFrame(angle: 1.2))
        }
    }
}

private struct WaveformPreview: View {
    let preset: CapsuleWaveform
    let playing: Bool

    var body: some View {
        WaveformPreviewClock(playing: playing) { frame in
            RecordingWaveform(
                preset: preset, levels: frame.levels, phase: frame.angle,
                layout: RecordingLayout(width: RecordingLayout.width))
        }
        .frame(width: RecordingLayout.waveformWidth, height: 24)
        .frame(width: 96, height: 32)
        .background(Color(white: 0.075), in: Capsule())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}
