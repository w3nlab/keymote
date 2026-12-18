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
        if mode != .translate { #expect(size.width == 112) }
    }
}
