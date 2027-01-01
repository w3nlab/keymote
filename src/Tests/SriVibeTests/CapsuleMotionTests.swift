import AppKit
import SwiftUI
import Testing
import SriVibeCore
@testable import SriVibe

@Test @MainActor func capsuleMorphTracksWaveAndLabel() {
    let bar = CapsulePose.target(.recording, title: "Listening")
    let status = CapsulePose.target(.recognizing, title: "正在识别…")
    #expect(bar.width == 205 && bar.height == 32 && bar.wave == 1)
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
    #expect(hud.panel.frame.size == CGSize(width: 205, height: 32))
}

@Test func statusDecodeKeepsPrefixAndFinishesWithoutBlinking() throws {
    let effect = try #require(StatusDecode(from: "正在识别…", to: "正在整理…", phase: .processing))
    let start = try #require(effect.frame(at: 0))
    #expect(start.visible == "正在" && start.oldOpacity == 1 && start.cursor == 0)
    let middle = try #require(effect.frame(at: 0.15))
    #expect(middle.visible == "正在整" && middle.oldOpacity == 0 && middle.cursor == 1)
    let tail = try #require(effect.frame(at: effect.duration - 0.02))
    #expect(tail.visible == "正在整理…" && tail.cursor < 0.5)
    #expect(effect.frame(at: effect.duration) == nil)
    #expect(StatusDecode(from: "已输入", to: "已输入", phase: .completed) == nil)
    #expect(StatusDecode(from: "", to: "正在听", phase: .recording) == nil)
    #expect(StatusDecode(from: "正在听", to: "", phase: .preparing) == nil)
}

@Test func statusDecodeBoundsTimingAndRespectsGraphemes() throws {
    for text in ["Transcribing…", "正在联网查询…", "Return to My Long Application Name", "输入完成", "👩🏽‍💻 e\u{301}"] {
        for phase in [VoiceSessionState.recognizing, .processing, .completed, .cancelled, .inserting, .failed] {
            let effect = try #require(StatusDecode(from: "", to: text, phase: phase, afterWave: phase == .recognizing))
            #expect(effect.duration >= 0.259 && effect.duration <= 0.401)
            var visible = ""
            for tick in 0..<41 {
                guard let frame = effect.frame(at: Double(tick) * 0.01) else { continue }
                #expect(text.hasPrefix(frame.visible) && frame.visible.hasPrefix(visible))
                #expect(frame.edge >= frame.revealedWidth)
                visible = frame.visible
            }
            #expect(visible == text)
        }
    }
}

@Test @MainActor func interruptedStatusRevealUsesOnlyCurrentTitle() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.recognizing, "正在识别…")
    hud.show(.processing, "正在联网查询…", searching: true)
    hud.show(.inserting, "正在输入…")
    hud.show(.completed, "已输入")
    try await Task.sleep(for: .milliseconds(420))
    #expect(hud.pose?.decode == nil && hud.title == "已输入")
    #expect(hud.pose?.width == hud.capsuleTarget.width)
    hud.show(.recording, "正在听")
    #expect(hud.pose?.decode == nil)
}

@Test @MainActor func decodingKeepsFinalLineWidth() throws {
    let text = "正在整理…"
    let effect = try #require(StatusDecode(from: "正在识别…", to: text, phase: .processing))
    let finalSize = NSHostingView(rootView: StatusLabel(text: text)).fittingSize
    for tick in [0, 3, 6, 9, 12, 15, 18, 24, 26, 30, 34, 40] {
        let frame = effect.frame(at: Double(tick) / 100)
        let label = DecodingStatusLabel(text: text, frame: frame, tint: .purple, reduced: false)
        #expect(NSHostingView(rootView: label).fittingSize == finalSize)
        let renderer = ImageRenderer(content: label.foregroundStyle(.white)
            .frame(width: 100, height: 32).background(.black))
        renderer.scale = 4
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let hasTint = (0..<bitmap.pixelsWide).contains { x in
            guard let color = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
                return false
            }
            return color.blueComponent - color.greenComponent > 0.10
        }
        #expect(hasTint == (tick >= 6 && tick <= 30), "cursor at \(tick * 10)ms")
    }
}

@Test @MainActor func reducedMotionShowsCompleteStatusImmediately() throws {
    let effect = try #require(StatusDecode(from: "Transcribing…", to: "Polishing…", phase: .processing))
    func pixels(_ frame: StatusDecode.Frame?) throws -> Data {
        let label = DecodingStatusLabel(text: "Polishing…", frame: frame, tint: .purple, reduced: true)
            .foregroundStyle(.white).frame(width: 120, height: 32).background(.black)
        let renderer = ImageRenderer(content: label)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
    #expect(try pixels(effect.frame(at: 0.08)) == pixels(nil))
}

@Test func statusDecodeExtendsTypingWithoutExtendingCursorTail() throws {
    let effect = try #require(StatusDecode(from: "正在识别…", to: "正在整理…", phase: .processing))
    #expect(abs(effect.duration - 0.340) < 0.0001)
    #expect(effect.frame(at: 0.120)?.visible == "正在")
    #expect(effect.frame(at: 0.180)?.visible == "正在整")
    #expect(effect.frame(at: 0.230)?.visible == "正在整理")
    #expect(effect.frame(at: 0.261)?.visible == "正在整理…")
    #expect(effect.frame(at: 0.340) == nil)
    let long = try #require(StatusDecode(from: "Transcribing…", to: "Searching the web…", phase: .processing))
    #expect(abs(long.duration - 0.400) < 0.0001)
    let quick = try #require(StatusDecode(from: "正在输入…", to: "已输入", phase: .completed))
    #expect(abs(quick.duration - 0.260) < 0.0001)
}

@Test @MainActor func recordingUnfoldsFromWaveformWithSymmetricControls() {
    for start in [CapsulePose.seed, .target(.preparing, title: ""), .target(.preparing, title: "Preparing…")] {
        var previous = start
        for step in 1...100 {
            let pose = start.openRecording(progress: CGFloat(step) / 100)
            let layout = RecordingLayout(width: pose.width)
            #expect(pose.sweep == 1)
            #expect(pose.width > previous.width && pose.width <= RecordingLayout.width)
            if pose.width >= RecordingLayout.initialWidth {
                #expect(abs(layout.gap + layout.modeSpace + 2 * RecordingLayout.buttonWidth - pose.width) < 0.001)
                #expect(layout.buttonOpacity > RecordingLayout(width: previous.width).buttonOpacity)
            }
            #expect(pose.wave >= previous.wave && pose.label <= previous.label)
            previous = pose
        }
        #expect(previous.iconX == 0 && previous.label == 0 && previous.wave == 1)
        let final = RecordingLayout(width: previous.width)
        #expect(final.gap == 117 && final.buttonOpacity == 1)
    }
}

@Test @MainActor func recordingLanguageChangesDoNotRestartExpansion() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.mode = .translate
    hud.show(.preparing, "Preparing…")
    hud.show(.recording, "English")
    try await Task.sleep(for: .milliseconds(180))
    let initial = hud.pose?.width
    hud.show(.recording, "中文")
    let changedWidth = hud.panel.frame.width
    #expect(hud.pose?.width == initial)
    try await Task.sleep(for: .milliseconds(260))
    #expect(hud.pose?.width == RecordingLayout.width + RecordingLayout.languageWidth)
    #expect(hud.pose?.wave == 1 && hud.title == "中文")
    #expect(hud.panel.frame.width == changedWidth)
}

@Test func recordingFormsPairedBarsFromTheCenter() {
    let initial = RecordingLayout(width: RecordingLayout.initialWidth)
    let middle = RecordingLayout(width: (RecordingLayout.initialWidth + RecordingLayout.width) / 2)
    let final = RecordingLayout(width: RecordingLayout.width)
    for index in 0..<RecordingLayout.barCount {
        #expect(initial.formation(at: index) == 0)
        #expect(middle.formation(at: index) == middle.formation(at: RecordingLayout.barCount - 1 - index))
        #expect(final.formation(at: index) == 1)
        for live: CGFloat in [2, 8, 22] {
            #expect(final.height(at: index, live: live) == live)
        }
    }
    #expect(middle.formation(at: RecordingLayout.barCount / 2) == 1)
    #expect(middle.formation(at: 5) > 0 && middle.formation(at: 5) < 1)
    #expect(middle.formation(at: 0) == 0)
    #expect(middle.height(at: 5, live: 2) > 2)
}

@Test @MainActor func cancellationImmediatelyDismissesNonRecordingCapsules() {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    for phase in [VoiceSessionState.recognizing, .processing, .waitingForApp] {
        hud.show(phase, "…")
        #expect(hud.panel.hasShadow)
        hud.show(.cancelled, "")
        #expect(hud.pose == nil && hud.state == .idle)
        #expect(!hud.panel.isVisible)
        #expect(hud.panel.ignoresMouseEvents)
    }
}

@Test @MainActor func recordingCancellationFadesWithoutChangingGeometry() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide(animated: false) }
    hud.show(.recording, "Listening")
    try await Task.sleep(for: .milliseconds(330))
    let width = hud.pose?.width
    hud.show(.cancelled, "Cancelled")
    #expect(VoiceOverlayController.cancellationDuration == 0.3)
    #expect(hud.panel.ignoresMouseEvents && hud.panel.isVisible)
    #expect(hud.pose?.decode == nil && hud.title != "Cancelled")
    try await Task.sleep(for: .milliseconds(140))
    #expect(hud.pose?.width == width)
    #expect(hud.panel.alphaValue > 0 && hud.panel.alphaValue < 1)
    try await Task.sleep(for: .milliseconds(230))
    #expect(hud.state == .idle && !hud.panel.isVisible)
}

@Test @MainActor func recordingRestartInterruptsCancellationFade() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide(animated: false) }
    hud.show(.failed, "转录失败", failureDetail: "网络请求超时")
    hud.show(.cancelled, "已取消")
    #expect(hud.title.isEmpty && hud.failureDetail == nil)
    hud.show(.recording, "正在听")
    hud.show(.cancelled, "")
    try await Task.sleep(for: .milliseconds(80))
    hud.show(.recording, "正在听")
    try await Task.sleep(for: .milliseconds(440))
    #expect(hud.panel.isVisible && hud.state == .recording)
    #expect(hud.panel.alphaValue == 1 && !hud.panel.ignoresMouseEvents)
}

@Test func capsuleShutdownSeparatesScalingLineAndDot() {
    let first = CapsuleShutdown(elapsed: 0.050)
    #expect(first.scale == 0.5 && first.contraction == 0)
    let line = CapsuleShutdown(elapsed: 0.160)
    #expect(line.scale == 0 && line.brightness == 1 && line.contraction == 0)
    let halfway = CapsuleShutdown(elapsed: 0.340)
    #expect(abs(halfway.contraction - 0.5) < 0.001 && halfway.extinction == 0)
    let dot = CapsuleShutdown(elapsed: 0.400)
    #expect(dot.contraction == 1 && dot.extinction == 0)
    #expect(CapsuleShutdown(elapsed: CapsuleShutdown.duration).extinction == 1)
}

@Test @MainActor func cancelledSearchCannotDismissNewRecording() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.processing, "正在联网查询…", searching: true)
    hud.show(.cancelled, "")
    hud.show(.recording, "正在听")
    try await Task.sleep(for: .milliseconds(480))
    #expect(hud.state == .recording && hud.pose?.shutdown == nil && hud.panel.isVisible)
    #expect(hud.panel.hasShadow)
}

@Test @MainActor func searchCollapseRestoresAnswerAfterDismissal() async throws {
    let hud = VoiceOverlayController()
    defer { hud.hide() }
    hud.show(.processing, "Searching…", searching: true)
    var restored = 0
    hud.hide {
        restored += 1
        hud.answer = AssistantAnswer(text: "Previous")
        hud.show(.preview, "", text: "Previous")
    }
    try await Task.sleep(for: .milliseconds(650))
    #expect(restored == 1 && hud.state == .preview && hud.result == "Previous")
    #expect(!hud.isSearching && hud.panel.isVisible && !hud.panel.ignoresMouseEvents)
}

@Test @MainActor func searchDismissalHighlightExtendsVerticallyAtCenter() throws {
    let view = ShutdownLight(frame: CapsuleShutdown(elapsed: 0.16), width: 128)
        .frame(width: 152, height: 32).background(Color.black)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    for y in [bitmap.pixelsHigh / 2 - 8, bitmap.pixelsHigh / 2 + 8] {
        let x = bitmap.pixelsWide / 2
        let center = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        let side = try #require(bitmap.colorAt(x: x + 6, y: y)?.usingColorSpace(.deviceRGB))
        #expect(center.redComponent > side.redComponent + 0.4)
    }
}

@Test @MainActor func searchDismissalLineRemainsBlueOnLightAndDarkBackgrounds() throws {
    for background in [Color.white, .black] {
        for time in [0.12, 0.20, 0.28] {
            let frame = CapsuleShutdown(elapsed: time)
            #expect(frame.scale == 0 && frame.brightness == 1 && frame.contraction == 0)
            let view = ShutdownLight(frame: frame, width: 128)
                .frame(width: 152, height: 32).background(background)
            let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
            let lit = (0..<bitmap.pixelsWide).filter { x in
                guard let pixel = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                else { return false }
                return pixel.blueComponent > 0.85 && pixel.blueComponent - pixel.redComponent > 0.15
            }
            // 96 pt for a 128 pt capsule, allowing for bloom and antialiasing.
            #expect((88...108).contains(lit.count))
        }
    }
}
