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
    let started = ContinuousClock.now
    hud.show(.preparing, "Preparing…")
    #expect(hud.title.isEmpty && hud.indicator == .connecting)
    // The 30 Hz refresh timer and this test share the main run loop. Under
    // parallel load the test can resume before an already-due timer fires.
    let deadline = ContinuousClock.now + .seconds(2)
    while hud.title.isEmpty && .now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(ContinuousClock.now - started >= .milliseconds(500))
    #expect(hud.title == "Preparing…")
    hud.show(.preparing, "准备中…")
    hud.show(.recording, "正在听")
    try await Task.sleep(for: .milliseconds(600))
    #expect(hud.title == "正在听")
}

@Test @MainActor func transcriptionFailureCapsuleLayout() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    for chinese in [true, false] {
        hud.chinese = chinese
        hud.retry = {}
        let detail = chinese ? "网络请求超时，两分钟内可重试" : "Request timed out · Retry within two minutes"
        hud.show(.failed, chinese ? "转录失败" : "Transcription failed", failureDetail: detail)
        try await Task.sleep(for: .milliseconds(300))
        let size = hud.panel.frame.size
        #expect(size.height == 66 && size.width >= hud.capsuleTarget.width)
        let view = VoiceOverlayView(hud: hud).frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(bitmap.pixelsHigh == 198)
        // Both action glyphs must fit inside the trailing 64 points of the capsule.
        for offset in [16, 48] {
            let center = Int((size.width / 2 + hud.capsuleTarget.width / 2 - CGFloat(offset)) * 3)
            let pixels = (center - 21 ... center + 21).contains { x in
                (135 ... 167).contains { y in
                    (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.redComponent ?? 0) > 0.8
                }
            }
            #expect(pixels)
        }
    }
    hud.show(.failed, "Text processing failed", text: "Raw transcript")
    #expect(hud.showsResultCard && hud.failureDetail == nil)
}
