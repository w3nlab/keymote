import AppKit
import SwiftUI
import Testing
import SriVibeCore
@testable import SriVibe

@Test @MainActor func compactVoiceBarLayout() {
    let hud = VoiceOverlayController()
    hud.chinese = true
    hud.state = .recording
    hud.levels = Array(repeating: 0.9, count: 10)
    for mode in [VoiceMode.dictate, .translate, .edit] {
        hud.mode = mode
        hud.title = "English"
        let bar = NSHostingView(rootView: VoiceOverlayView(hud: hud))
        let size = bar.fittingSize
        #expect(size.height == (mode == .dictate ? 32 : 66))
        if mode != .translate { #expect(size.width == 128) }
    }
}

@Test @MainActor func recordingWaveformBoostsSoftSpeechWithinBar() {
    let hud = VoiceOverlayController()
    #expect(hud.waveformHeight(at: 4) == 2)
    hud.levels[4] = 0.2
    let soft = hud.waveformHeight(at: 4)
    #expect(soft > 6 && soft < 7)
    hud.levels = Array(repeating: 1, count: 10)
    #expect(hud.waveformHeight(at: 4) > 20)
    #expect(hud.waveformHeight(at: 4) == hud.waveformHeight(at: 5))
    #expect(hud.levels.indices.allSatisfy { hud.waveformHeight(at: $0) <= 24 })
}

@Test @MainActor func statusCapsuleCentersVisibleGlyphs() throws {
    for text in ["正在识别…", "Transcribing…", "Preparing…", "已取消"] {
        let view = HStack(alignment: .center, spacing: 5) {
            Color.clear.frame(width: 18, height: 24)
            StatusLabel(text: text)
        }.frame(height: 32).foregroundStyle(.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var rows: [Int] = []
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                rows.append(y)
                break
            }
        }
        let top = try #require(rows.first)
        let bottom = try #require(rows.last)
        #expect(abs(top + bottom + 1 - bitmap.pixelsHigh) <= 6, "\(text) \(top)...\(bottom)")
    }
}

@Test @MainActor func preparationLabelOnlyAppearsAfterDelay() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.preparing, "Preparing…")
    #expect(hud.title.isEmpty && hud.indicator == .connecting)
    try await Task.sleep(for: .milliseconds(650))
    #expect(hud.title == "Preparing…")
    hud.show(.preparing, "准备中…")
    hud.show(.recording, "正在听")
    try await Task.sleep(for: .milliseconds(600))
    #expect(hud.title == "正在听")
}
