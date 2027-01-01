import SriVibeCore
import SwiftUI

extension CapsuleWaveform {
    // Fixed artboards include the full excursion and stroke width. Measuring
    // the animated path each frame would make the entire glyph pulse in size.
    var artboard: CGSize {
        let bounds: (Double, Double)
        switch self {
        case .equalizer: bounds = (50, 22)
        case .oscilloscope, .stepLine, .sineStack: bounds = (74, 22)
        case .strings: bounds = (56, 22)
        case .pulse, .sunburst, .dotRing, .blob, .arcs, .knob, .ringWave: bounds = (24, 24)
        case .voiceMemo: bounds = (66, 23)
        case .vuMeter, .cassette: bounds = (34, 23)
        case .spectrum, .bars, .line: bounds = (72, 24)
        case .vinyl: bounds = (33, 24)
        case .ledMatrix: bounds = (28, 22)
        case .speaker, .microphone: bounds = (16, 24)
        case .volume: bounds = (26, 21)
        case .peakHold: bounds = (54, 24)
        case .mountain: bounds = (61, 24)
        case .stereo: bounds = (48, 20)
        case .piano: bounds = (42, 22)
        case .spectrogram: bounds = (42, 22)
        case .voiceMessage: bounds = (78, 23)
        case .metronome: bounds = (20, 23)
        case .bubbles: bounds = (42, 22)
        case .faders: bounds = (33, 23)
        case .broadcast: bounds = (36, 24)
        case .jumpingDots: bounds = (53, 23)
        case .drum: bounds = (33, 23)
        case .headphones: bounds = (34, 23)
        case .helix: bounds = (54, 22)
        case .nowPlaying: bounds = (50, 18)
        }
        return CGSize(width: bounds.0, height: bounds.1)
    }

    func fittedSize(in size: CGSize) -> CGSize {
        let design = artboard
        let scale = min(size.width / design.width, size.height / design.height)
        return CGSize(width: design.width * scale, height: design.height * scale)
    }
}

/// Local coordinates share a single scale about the center of each artboard.
struct SoundGlyph: View {
    let preset: CapsuleWaveform
    let levels: [Double]
    let phase: Double
    let signal: WaveformSignal
    var spacing: CGFloat = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            render(in: context, size: size, contrast: scheme == .dark ? .black : .white)
        }
    }

    func render(in context: GraphicsContext, size: CGSize, contrast: Color) {
        var context = context
        let canvas = CGSize(width: size.width / spacing, height: size.height)
        let scale = preset.fittedSize(in: canvas).width / preset.artboard.width
        context.scaleBy(x: scale, y: scale)
        // Spread samples horizontally without stretching dots or circular instruments.
        let spread: CGFloat
        switch preset {
        case .equalizer, .oscilloscope, .voiceMemo, .spectrum, .ledMatrix, .sineStack,
             .stepLine, .peakHold, .mountain, .stereo, .piano, .spectrogram, .voiceMessage,
             .bubbles, .faders, .strings, .jumpingDots, .helix, .nowPlaying:
            spread = spacing
        default: spread = 1
        }
        draw(GlyphInk(context: context, contrast: contrast, spread: spread))
    }

    private var energy: Double { RecordingWaveform.lineAmplitude(levels) / 10 }

    private func level(_ i: Int, _ count: Int) -> Double {
        guard !levels.isEmpty else { return 0 }
        let index = i * (levels.count - 1) / (count - 1)
        return sqrt(max(0, min(1, levels[index])))
    }

    private func band(_ i: Int, _ count: Int) -> Double {
        guard !signal.bands.isEmpty else { return level(i, count) }
        return grouped(signal.bands, i, count)
    }

    private func grouped(_ values: [Double], _ i: Int, _ count: Int) -> Double {
        let start = i * values.count / count
        let end = (i + 1) * values.count / count
        return values[start..<end].max() ?? 0
    }

    private func draw(_ g: GlyphInk) {
        let a = energy
        let p = phase
        let hot = KMTheme.colors.signal
        let dim = Color.primary.opacity(0.22)
        switch preset {
        case .bars, .line: break  // Rendered by RecordingWaveform.
        case .equalizer:
            for i in 0..<7 {
                g.bar(Double(i - 3) * 7.3, 0, 4.1, 3 + 17 * band(i, 7), i == 3 ? hot : .primary)
            }
        case .oscilloscope:
            let points = signal.samples
            g.trace(72) { t in
                let y =
                    points.isEmpty ? a * sin(.pi * t) * sin(t * 29 + p) * cos(t * 9) : points[Int(t * 72)]
                return (72 * t - 36, -10 * y)
            }
        case .pulse:
            for i in 0...1 {
                let t = (p / 18 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
                g.ring(0, 0, 4 + 7 * t, .primary.opacity((1 - t) * a))
            }
            g.dot(0, 0, 2 + 3 * a, hot)
        case .voiceMemo, .voiceMessage:
            let message = preset == .voiceMessage
            if message {
                g.bar(0, 0, 76, 21, .primary, radius: 10.5)
                g.polygon([(-30, -4), (-30, 4), (-24, 0)], hot)
            } else {
                g.dot(31, 0, 1.7, hot)
            }
            for i in 0..<21 {
                let x = Double(i) * (message ? 2.45 : 2.9) - (message ? 18 : 31)
                g.bar(x, 0, 1.5, 2 + (message ? 13 : 19) * level(i, 21), message ? g.contrast : .primary)
            }
        case .sunburst, .dotRing:
            for i in 0..<24 {
                let t = Double(i) * Double.pi / 12
                let v = preset == .sunburst ? band(i < 12 ? i : 23 - i, 12) : level(i, 24)
                if preset == .sunburst {
                    g.line(g.polar(5, t), g.polar(6 + 5 * v, t), .primary, 1.1)
                } else {
                    let (x, y) = g.polar(9, t)
                    g.dot(x, y, 0.55 + v * 0.95, i % 5 == 0 ? hot : .primary)
                }
            }
            if preset == .sunburst { g.dot(0, 0, 2 + a, hot) }
        case .vuMeter:
            g.box(0, 0, 32, 21, 4)
            g.arc(0, 7, 13, -2.4, -1.2, dim)
            g.arc(0, 7, 13, -1.2, -0.74, hot)
            let (x, y) = g.polar(12, -2.4 + a * 1.65)
            g.line((0, 7), (x, 7 + y))
            g.dot(0, 7, 1.8)
        case .spectrum, .peakHold:
            let hold = preset == .peakHold
            let count = hold ? 8 : 16
            let values = (0..<count).map { band($0, count) }
            let peak = values.max()
            for (i, v) in values.enumerated() {
                let x = (Double(i) - Double(count - 1) / 2) * (hold ? 6.6 : 4.3)
                let h = 2 + v * (hold ? 15 : 19)
                g.bar(
                    x, 10 - h / 2, hold ? 5 : 2.6, h, !hold && v > 0 && v == peak ? hot : .primary, radius: 1)
                if hold {
                    let held = signal.peaks.isEmpty ? max(v, level(i, 8)) : grouped(signal.peaks, i, 8)
                    g.bar(x, 5 - 15 * held, 5, 1.5, hot)
                }
            }
        case .vinyl:
            g.dot(-3, 0, 11)
            for r in [5.0, 7, 9] {
                g.ring(-3, 0, r, g.contrast.opacity(0.35), 0.65)
                g.arc(-3, 0, r, p / 5, p / 5 + 0.7, g.contrast, 0.8)
            }
            g.dot(-3, 0, 3 + a, hot)
            g.dot(-3, 0, 0.85, g.contrast)
            g.stroke([(14, -8), (13, 4), (8, 8)])
            g.dot(14, -8, 1.7)
        case .ledMatrix, .spectrogram:
            let matrix = preset == .ledMatrix
            let cols = matrix ? 7 : 11
            for i in 0..<cols {
                for j in 0..<6 {
                    let x = (Double(i) - Double(cols - 1) / 2) * 3.6
                    let y = 9 - Double(j) * 3.6
                    if matrix {
                        let n = Int((6 * band(i, cols)).rounded())
                        g.dot(x, y, 1.36, j >= n ? dim : j == n - 1 && n >= 4 ? hot : .primary)
                    } else {
                        let index = i + signal.history.count - cols
                        let v =
                            index >= 0
                            ? grouped(signal.history[index], j, 6)
                            : (signal.history.isEmpty ? level((i + 3 * j) % cols, cols) * 0.9 : 0)
                        g.bar(x, y, 3, 3, v > 0.8 ? hot : .primary.opacity(0.1 + 0.85 * v), radius: 0.4)
                    }
                }
            }
        case .sineStack, .strings:
            let strings = preset == .strings
            for i in 0..<(strings ? 4 : 3) {
                let offset = strings ? Double(i) * 5.5 - 8.25 : 0
                let color: Color = i == 1 ? hot : .primary.opacity(!strings && i == 0 ? 0.28 : 1)
                g.trace(64, color, 1.25) { t in
                    let cycle = t * (strings ? 3 : 10) + p * (1 + Double(i) * 0.12) + Double(i) * 2
                    return (
                        (strings ? 52 : 70) * (t - 0.5),
                        offset + a * sin(.pi * t) * sin(cycle) * (strings ? 2 : 8)
                    )
                }
                if strings { for x in [-26.0, 26] { g.dot(x, offset, 1.3) } }
            }
        case .speaker:
            g.bar(0, 0, 15, 22, .primary, radius: 3)
            for (y, r) in [(-5.0, 2.5), (4.0, 4.0)] {
                g.dot(0, y, r + a, g.contrast)
                g.dot(0, y, r * 0.45 + a, y > 0 ? hot : .primary)
            }
        case .volume:
            g.polygon([(-12, -3), (-8, -3), (-3, -8), (-3, 8), (-8, 3), (-12, 3)], .primary)
            for i in 0..<3 {
                g.arc(
                    -4, 0, 6 + Double(i) * 4, -0.72, 0.72,
                    Double(i) < a * 3 ? (i == 2 ? hot : .primary) : dim, 2)
            }
        case .stepLine:
            var last = 0.0
            for i in 0..<12 {
                let x = Double(i) * 6 - 36
                let y = (0.5 - level(i, 12)) * 18
                g.stroke([(x, last), (x, y), (x + 6, y)])
                last = y
            }
        case .microphone:
            g.box(0, -4, 9, 13, 4.5)
            let h = 10 * a
            g.bar(0, 1 - h / 2, 6, h, hot, radius: 2)
            g.arc(0, -3, 8, 0, .pi, .primary)
            g.line((0, 5), (0, 10))
            g.line((-5, 10), (5, 10))
        case .blob, .ringWave:
            for k in 0..<(preset == .blob ? 1 : 2) {
                let points = (0...80).map { i in
                    let t = Double(i) * Double.pi / 40
                    let ripple = sin(t * (k == 0 ? 5 : 7) + p) + cos(3 * t - p)
                    let base = preset == .blob ? 4 + 4 * a : 8.5
                    return g.polar(base + 1.2 * a * ripple, t)
                }
                if preset == .blob {
                    g.polygon(points, hot)
                } else {
                    g.stroke(points, k == 0 ? hot : .primary, 1.2)
                }
            }
        default: drawInstrument(g)
        }
    }

    private func drawInstrument(_ g: GlyphInk) {
        let a = energy
        let p = phase
        let hot = KMTheme.colors.signal
        let dim = Color.primary.opacity(0.22)
        switch preset {
        case .cassette:
            g.box(0, 0, 32, 21, 3)
            g.box(0, -2, 22, 7, 3.5)
            for x in [-7.0, 7] {
                for i in 0..<3 {
                    let t = p / 4 + a + Double(i) * 2.094
                    g.dot(x + 1.9 * cos(t), -2 + 1.9 * sin(t), 0.75, hot)
                }
            }
            g.stroke([(-10, 10), (-7, 6), (7, 6), (10, 10)])
        case .mountain:
            let ridge = (0..<24).map { i in (Double(i) * 2.5 - 28.75, 6 - 16 * level(i, 24)) }
            let base = [(-29.0, 6.0)] + ridge + [(29.0, 6.0)]
            g.polygon(base.map { ($0.0, 6 + (6 - $0.1) * 0.3) }, dim)
            g.polygon(base, .primary)
            g.line((-29, 6), (29, 6), hot)
        case .stereo:
            for row in 0..<2 {
                let y = row == 0 ? -5.0 : 5.0
                let power = (0..<8).map { band($0 + 8 * row, 16) }.max() ?? 0
                for i in 0..<12 {
                    let active = Double(i) < power * 12
                    g.bar(
                        Double(i) * 3.6 - 19.8, y, 2.6, 7, active ? (i > 8 ? hot : .primary) : dim, radius: 0.6)
                }
            }
        case .arcs:
            for i in 0..<3 {
                let r = 5.0 + Double(i) * 2.8
                g.ring(0, 0, r, dim, 1.7)
                g.arc(0, 0, r, -1.57, -1.56 + 6 * level(23 - i * 3, 24), i == 1 ? hot : .primary, 1.7)
            }
        case .piano:
            let keys = (0..<7).map { band($0, 7) }
            for i in 0..<7 {
                let x = Double(i - 3) * 5.6
                if keys[i] == keys.max() && keys[i] > 0.05 { g.bar(x, 0, 5, 19, hot) }
                g.box(x, 0, 5.6, 20, 0.8, 1)
                if [0, 1, 3, 4, 5].contains(i) { g.bar(x + 2.8, -4, 2.6, 12, .primary, radius: 0.5) }
            }
        case .knob:
            g.dot(0, 0, 7.5)
            for i in 0...16 {
                let t = -3.8 + Double(i) * 0.28
                g.line(g.polar(9, t), g.polar(11, t), Double(i) < a * 16 ? hot : dim, 1.2)
            }
            g.line(g.polar(3, -3.8 + a * 4.48), g.polar(6, -3.8 + a * 4.48), g.contrast)
        case .metronome:
            g.stroke([(-8, 10), (-4, -10), (4, -10), (8, 10), (-8, 10)])
            g.line((-7, 5), (7, 5))
            let x = 9 * sin(p / 4) * a
            g.line((0, 5), (x, -10))
            g.bar(x * 0.75, -6, 4, 3, hot, radius: 0.7)
        case .bubbles:
            for (i, (x, y)) in [(-14.0, 3.0), (-9, -7), (0, -4), (3, 7), (13, 1), (16, -7)].enumerated() {
                g.dot(
                    x, y, (i % 2 == 0 ? 1.8 : 0.7) + level(i, 6) * (i % 2 == 0 ? 4 : 1),
                    i == 2 ? hot : .primary)
            }
        case .faders:
            for i in 0..<5 {
                let x = Double(i - 2) * 6.5
                let y = 8 - 16 * band(i, 5)
                g.line((x, -10), (x, 10), dim)
                g.line((x, y), (x, 10))
                g.bar(x, y, 5, 3.2, i == 2 ? hot : .primary, radius: 1)
            }
        case .broadcast, .headphones:
            let headphones = preset == .headphones
            if headphones {
                g.arc(0, 0, 9, .pi, 2 * .pi, .primary, 1.8)
            } else {
                g.stroke([(-5, 10), (0, -4), (5, 10)])
                g.line((-3, 5), (3, 5))
                g.dot(0, -4, 2.2, hot)
            }
            for side in [-1.0, 1] {
                if headphones { g.bar(9 * side, 4, 4, 9, hot) }
                let t = side > 0 ? 0.0 : Double.pi
                for i in 0..<(headphones ? 2 : 3) {
                    let r = (headphones ? 5.0 : 8.0) + Double(i) * 3
                    g.arc(
                        headphones ? side * 8 : 0, headphones ? 4 : -3, r, t - 0.59, t + 0.59,
                        .primary.opacity(0.12 + max(0, a - Double(i) * 0.25)), 1.2)
                }
            }
        case .jumpingDots:
            g.line((-25, 9), (25, 9), dim)
            for i in 0..<8 {
                let x = Double(i) * 6.5 - 22.75
                let y = 6 - 14 * level(i, 8) * abs(sin(p / 2 + Double(i) * 0.42))
                g.dot(x, y, 2.3, y < -5 ? hot : .primary)
            }
        case .drum:
            g.bar(0, 4, 22, 11, .primary, radius: 3)
            g.box(0, -1, 22, 5, 2.5)
            g.bar(0, -1, 19, 3, g.contrast)
            for side in [-1.0, 1] {
                let y = -7 + 5 * a
                g.line((side * 15, -10), (side * 3, y))
                g.dot(side * 3, y, 1.5, hot)
            }
        case .helix:
            for i in 0...14 {
                let x = Double(i - 7) * (3.5 + (1 - 1 / g.spread) * 2 / 7)
                let t = Double(i) * 0.45 + p / 3
                let y = (3 + 5 * a) * sin(t)
                g.line((x, y), (x, -y), dim, 0.8)
                for side in [-1.0, 1] {
                    g.dot(x, y * side, 1.55 + 0.45 * side * cos(t), side > 0 ? hot : .primary)
                }
            }
        case .nowPlaying:
            g.bar(-18, 0, 15, 15, hot, radius: 3)
            for i in 0..<3 { g.bar(-21 + Double(i) * 3, 0, 1.5, 2 + 8 * level(21 + i, 24), .white) }
            g.bar(8, -5, 25, 2.8)
            g.bar(4, 0, 17, 2.4, dim)
            g.line((-4, 6), (21, 6), dim)
            g.line((-4, 6), (-4 + 25 * a, 6))
        default: break
        }
    }
}

private struct GlyphInk {
    typealias Point = (Double, Double)
    let context: GraphicsContext
    let contrast: Color
    let spread: Double

    func polar(_ r: Double, _ t: Double) -> Point { (r * cos(t), r * sin(t)) }
    func dot(_ x: Double, _ y: Double, _ r: Double, _ color: Color = .primary) {
        context.fill(
            Path(ellipseIn: CGRect(x: x * spread - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(color))
    }
    func bar(
        _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color = .primary,
        radius: Double = 2
    ) {
        let rect = CGRect(x: (x - w / 2) * spread, y: y - h / 2, width: w * spread, height: h)
        context.fill(
            Path(roundedRect: rect, cornerRadius: min(radius, w / 2, h / 2)), with: .color(color))
    }
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ width: Double = 1.5) {
        let rect = CGRect(x: (x - w / 2) * spread, y: y - h / 2, width: w * spread, height: h)
        context.stroke(
            Path(roundedRect: rect, cornerRadius: r), with: .color(.primary), lineWidth: width)
    }
    func arc(
        _ x: Double, _ y: Double, _ r: Double, _ start: Double, _ end: Double, _ color: Color,
        _ width: Double = 1.5
    ) {
        var path = Path()
        path.addArc(
            center: CGPoint(x: x, y: y), radius: r, startAngle: .radians(start), endAngle: .radians(end),
            clockwise: false)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
    func ring(_ x: Double, _ y: Double, _ r: Double, _ color: Color, _ width: Double = 1) {
        context.stroke(
            Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(color),
            lineWidth: width)
    }
    func line(_ a: Point, _ b: Point, _ color: Color = .primary, _ width: Double = 1.5) {
        stroke([a, b], color, width)
    }
    func path(_ points: [Point]) -> Path {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0 * spread, y: $0.1) })
        return path
    }
    func polygon(_ points: [Point], _ color: Color) {
        context.fill(path(points), with: .color(color))
    }
    func stroke(_ points: [Point], _ color: Color = .primary, _ width: Double = 1.5) {
        context.stroke(
            path(points), with: .color(color),
            style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    func trace(_ n: Int, _ color: Color = .primary, _ width: Double = 1.5, _ point: (Double) -> Point) {
        stroke((0...n).map { point(Double($0) / Double(n)) }, color, width)
    }
}
