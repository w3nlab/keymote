import AppKit
import SwiftUI
import Testing
import SriVibeCore
@testable import SriVibe

@Test @MainActor func capsuleMorphTracksWaveAndLabel() {
    let bar = CapsulePose.target(.recording, title: "Listening")
    let status = CapsulePose.target(.recognizing, title: "正在识别…")
    #expect(bar.width == 128 && bar.height == 32 && bar.wave == 1)
    let early = bar.toward(status, progress: 0.35)
    #expect(early.iconX == 0 && early.label == 0 && early.wave > 0 && early.wave < 1)
    let late = bar.toward(status, progress: 0.85)
    #expect(late.wave == 0 && late.iconX < 0 && late.label > 0.5)
    let interrupted = early.toward(.seed, progress: 0)
    #expect(interrupted.width == early.width && interrupted.wave == early.wave)
    let closed = late.toward(.seed, progress: 1)
    #expect(closed.width == closed.height && closed.opacity == 0)
}

@Test @MainActor func reopeningCapsuleInterruptsDismissal() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.preparing, "Preparing…")
    hud.show(.recording, "Listening")
    hud.show(.recognizing, "Transcribing…")
    hud.show(.cancelled, "Cancelled")
    hud.hide()
    hud.show(.preparing, "Preparing…")
    hud.show(.recording, "Listening")
    try await Task.sleep(for: .milliseconds(400))
    #expect(hud.panel.isVisible && !hud.panel.ignoresMouseEvents)
    #expect(hud.state == .recording && hud.pose?.wave == 1)
    #expect(hud.panel.frame.size == CGSize(width: 128, height: 32))
}
