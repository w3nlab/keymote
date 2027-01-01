import SriVibeCore
import SwiftUI
import Testing

@testable import SriVibe

@Test func waveformArtboardsFitWithoutStretching() throws {
    let presets = CapsuleWaveform.allCases
    #expect(presets.count == 38)
    for chinese in [true, false] {
        #expect(Set(presets.map { $0.title(chinese: chinese) }).count == presets.count)
    }
    for preset in presets {
        for area in [
            CGSize(width: 80, height: 24), CGSize(width: 32, height: 24), CGSize(width: 140, height: 60),
        ] {
            let size = preset.fittedSize(in: area)
            #expect(size.width <= area.width + 0.001 && size.height <= area.height + 0.001)
            #expect(abs(size.width / size.height - preset.artboard.width / preset.artboard.height) < 0.001)
        }
        var config = AppConfiguration()
        config.setWaveform(preset, for: .default)
        let saved = try JSONEncoder().encode(config)
        let restored = try JSONDecoder().decode(AppConfiguration.self, from: saved)
        #expect(restored.waveform(for: .default) == preset)
    }
}

@Test @MainActor func waveformAnalysisDistinguishesPitchesAndSilence() throws {
    var signal = WaveformSignal()
    func tone(_ hz: Double) -> ([Float], Double) {
        ((0..<1024).map { Float(sin(Double($0) * 2 * .pi * hz / 48000) * 0.1) }, 48000)
    }
    signal.update(tone(375), for: .spectrum)
    let low = try #require(signal.bands.firstIndex(of: signal.bands.max() ?? -1))
    signal.update(tone(4500), for: .spectrum)
    let high = try #require(signal.bands.firstIndex(of: signal.bands.max() ?? -1))
    #expect(low < high)
    signal.update(tone(0), for: .peakHold)
    #expect(signal.bands.allSatisfy { $0 == 0 })
    #expect(signal.peaks[high] > 0)
    signal.update(tone(375), for: .oscilloscope)
    #expect(signal.samples.contains { $0 < 0 })
    #expect(signal.samples.contains { $0 > 0 })
}

@Test @MainActor func waveformGalleryCanReopenAtEitherEnd() async {
    #expect(WaveformGallery.columns == 6)
    #expect(WaveformGallery.items.count == CapsuleWaveform.allCases.count)
    #expect(WaveformGallery.items[0] == .equalizer)
    #expect(WaveformGallery.items[35] == .nowPlaying)
    let host = NSHostingView(rootView: WaveformGallery(preset: .bars, chinese: true) { _ in })
    host.frame = CGRect(x: 0, y: 0, width: 720, height: 580)
    for preset in [CapsuleWaveform.bars, .nowPlaying, .ledMatrix, .line] {
        host.rootView = WaveformGallery(preset: preset, chinese: true) { _ in }
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        #expect(host.fittingSize == CGSize(width: 720, height: 580))
    }
}

@Test @MainActor func allWaveformPreviewsAnimateTogether() throws {
    func snapshot(_ angle: Double) throws -> CGImage {
        let frame = WaveformPreviewFrame(angle: angle)
        let canvas = Canvas { context, size in
            WaveformGallery.draw(frame, in: context, width: size.width)
        }.frame(width: 688, height: 510).background(.black).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: canvas)
        return try #require(renderer.cgImage)
    }
    let frames = try [0.0, 1.2, 3.35, 5.4].map(snapshot)
    for (index, preset) in WaveformGallery.items.enumerated() {
        let x = (Double(index % 6) + 0.5) * 116 - 4
        let y = Double(index / 6) * 74 + 22
        let rect = CGRect(x: x - 40, y: y - 12, width: 80, height: 24)
        let images = try frames.map { frame in
            let crop = try #require(frame.cropping(to: rect))
            return try #require(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
        }
        #expect(Set(images).count > 1, "Static preview for \(preset)")
    }
}

@Test func liveWaveformsKeepCompactMarginsAfterSecondIncrease() {
    let canvas = CGSize(width: 80, height: 24)
    for preset in CapsuleWaveform.allCases {
        let artwork = preset == .line || preset == .bars ? 72 : preset.fittedSize(in: canvas).width
        let width = RecordingLayout.width(for: preset)
        #expect(24 * RecordingLayout.liveScale == 30)
        let layout = RecordingLayout(width: width, preset: preset)
        #expect(abs((layout.gap - artwork * 1.5625) / 2 - (canvas.width - artwork) / 4) <= 0.25)
        #expect(layout.gap >= artwork * 1.5625)
        #expect(layout.progress == 1)
    }
    #expect(RecordingLayout.slotWidth(for: .pulse) == 66)
    #expect(RecordingLayout.slotWidth(for: .microphone) == 57)
}
