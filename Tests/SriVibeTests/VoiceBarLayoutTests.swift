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
