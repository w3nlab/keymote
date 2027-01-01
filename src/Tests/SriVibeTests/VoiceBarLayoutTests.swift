import AppKit
import SwiftUI
import Testing
import SriVibeCore
@testable import SriVibe

@Test @MainActor func assistantCardFitsContentAndShrinksBetweenTurns() {
    guard NSScreen.main != nil else { return }
    let hud = VoiceOverlayController()
    defer { hud.hide(animated: false) }
    hud.chinese = true
    hud.pin(NSScreen.main)
    func show(_ text: String) -> CGRect {
        hud.answer = AssistantAnswer(text: text)
        hud.show(.preview, "", text: text)
        return hud.panel.frame
    }

    let short = show("本地时间是 12:00。")
    #expect(short.size == CGSize(width: 490, height: 100))
    let medium = show("第一段。\n\n第二段。\n\n第三段。")
    #expect(medium.height > short.height && medium.height < 292)
    let wrapped = show(String(repeating: "这句话需要自动换行。", count: RecordingLayout.barCount))
    #expect(wrapped.height > short.height && wrapped.height < 292)
    let long = show(String(repeating: "这是一段很长的回答。", count: 100))
    #expect(long.size == CGSize(width: 490, height: 292))
    #expect(long.minY == short.minY && medium.minY == short.minY)
    #expect(show("OK") == short)
}

@Test @MainActor func assistantCardRefitsWhenHourlyDetailsChange() async throws {
    guard NSScreen.main != nil else { return }
    let hud = VoiceOverlayController()
    defer { hud.hide(animated: false) }
    hud.pin(NSScreen.main)
    let hours = (0..<18).map { "- \($0):00 晴" }.joined(separator: "\n")
    let text = "逐小时预报：\n\n" + hours
    let source = AssistantSource(title: "预报", url: try #require(URL(string: "https://example.org/weather")))
    hud.answer = AssistantAnswer(text: text, sources: [source], date: Date())
    hud.show(.preview, "", text: text)
    let compact = hud.panel.frame
    #expect(compact.height < 350)
    for expanded in [true, false] {
        hud.answer?.showHourly = expanded
        let expected = expanded ? 350 : compact.height
        let deadline = ContinuousClock.now + .seconds(2)
        while hud.panel.frame.height != expected && .now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(hud.panel.frame.height == expected)
        #expect(hud.panel.frame.minY == compact.minY)
    }
}

@Test @MainActor func compactVoiceBarLayout() {
    let hud = VoiceOverlayController()
    hud.chinese = true
    hud.state = .recording
    hud.levels = Array(repeating: 0.9, count: RecordingLayout.barCount)
    for mode in [VoiceMode.dictate, .translate, .edit, .code] {
        hud.mode = mode
        hud.title = "English"
        let bar = NSHostingView(rootView: VoiceOverlayView(hud: hud))
        let size = bar.fittingSize
        #expect(size.height == (mode == .edit ? 66 : 32))
        #expect(size.width == (mode == .translate ? 229 : 205))
        let icon = hud.recordingIndicator
        #expect(NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil)
        #expect(icon.symbol == (mode == .dictate ? "mic.fill" : mode == .translate ? "translate" : mode == .code ? "chevron.left.forwardslash.chevron.right" : "sparkles"))
    }
}

@Test @MainActor func assistantRecordingUsesCompactBar() {
    let hud = VoiceOverlayController()
    hud.state = .recording
    hud.mode = .edit
    hud.asking = true
    hud.chinese = true
    #expect(hud.recordingIndicator.label == "助手")
    #expect(NSHostingView(rootView: VoiceOverlayView(hud: hud)).fittingSize == CGSize(width: 205, height: 32))
}

@Test @MainActor func recordingWaveformBoostsSoftSpeechWithinBar() {
    let hud = VoiceOverlayController()
    let center = RecordingLayout.barCount / 2 - 1
    #expect(hud.waveformHeight(at: center) == 2)
    hud.levels[center] = 0.2
    let soft = hud.waveformHeight(at: center)
    #expect(soft > 6 && soft < 7)
    hud.levels = Array(repeating: 1, count: RecordingLayout.barCount)
    #expect(hud.waveformHeight(at: center) > 20)
    #expect(hud.waveformHeight(at: center) == hud.waveformHeight(at: center + 1))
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

@Test @MainActor func assistantErrorFitsOneLineIncludingActions() {
    let hud = VoiceOverlayController()
    defer { hud.hide(animated: false) }
    hud.mode = .edit
    hud.asking = true
    hud.chinese = true
    let short = AssistantProblem.noSources.message(chinese: true)
    hud.show(.failed, short)
    let size = hud.panel.frame.size
    #expect(hud.showsAssistantError && !hud.showsResultCard && !hud.showsResultTitle)
    #expect(!hud.panel.ignoresMouseEvents && size.height == 32)
    #expect(size.width == hud.capsuleTarget.width && size.width < 380)

    hud.retry = {}
    hud.show(.failed, short)
    #expect(hud.panel.frame.width == size.width + 32)

    hud.chinese = false
    let long = String(repeating: "Request timed out.\nPlease try again. ", count: 4)
    hud.show(.failed, long)
    #expect(!hud.title.contains("\n"))
    #expect(hud.panel.frame.size == CGSize(width: 380, height: 32))
    #expect(hud.capsuleTarget.width == 380 && hud.actionWidth == 64)

    hud.show(.failed, "Text processing failed", text: "Raw transcript")
    #expect(hud.showsResultCard && !hud.showsAssistantError)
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

@Test @MainActor func lineWaveformRespondsToSpeechAndSettles() {
    let quiet = RecordingWaveform.lineAmplitude([1, 0, 0.01, 0, 0])
    #expect(quiet == 0)
    let flat = RecordingWaveform.linePath(amplitude: quiet, phase: 1).boundingRect
    #expect(flat.minY == 12 && flat.maxY == 12)
    let soft = RecordingWaveform.lineAmplitude([0.15])
    let loud = RecordingWaveform.lineAmplitude([1])
    #expect(soft > 0 && loud > soft)
    let active = RecordingWaveform.linePath(amplitude: loud, phase: 0).boundingRect
    #expect(active.minY < 12 && active.maxY > 12)
    #expect(active.minY > 0 && active.maxY < 24)
    let hud = VoiceOverlayController()
    hud.state = .recording
    for preset in CapsuleWaveform.allCases {
        hud.waveform = preset
        let view = NSHostingView(rootView: VoiceOverlayView(hud: hud))
        #expect(view.fittingSize == CGSize(width: RecordingLayout.width(for: preset), height: 32))
    }
}

@Test func waveformPresetsPersistAndFollowProfiles() throws {
    var config = AppConfiguration()
    #expect(config.waveform(for: .terminal) == .bars)
    config.setWaveform(.line, for: .default)
    #expect(config.waveform(for: .terminal) == .line)
    config.setWaveform(.bars, for: .terminal)
    let created = config.createProfile(name: "Wave", copying: .terminal, bundleIdentifier: "test.wave")
    let custom = try #require(created)
    let data = try JSONEncoder().encode(config)
    config = try JSONDecoder().decode(AppConfiguration.self, from: data)
    #expect(config.waveform(for: config.profile(forBundleIdentifier: "com.apple.Terminal")) == .bars)
    #expect(config.waveform(for: config.profile(forBundleIdentifier: "test.wave")) == .bars)
    config.setWaveform(nil, for: .terminal)
    #expect(config.waveform(for: .terminal) == .line)
    let deleted = config.deleteProfile(custom)
    #expect(deleted)
    #expect(config.waveformOverride(for: custom) == nil)
}

@Test @MainActor func compactTranslationLabels() {
    for (name, code) in [("English", "EN"), ("简体中文", "简中"), ("繁體中文", "繁中"),
                         ("日本語", "JA"), ("한국어", "KO"), ("العربية", "AR"), ("Português (Brasil)", "PT")] {
        #expect(TranslationPreset.shortName(name) == code)
    }
    for preset in TranslationPreset.all {
        #expect(TranslationPreset.shortName(preset.native) == preset.abbreviation)
        let label = Text(preset.abbreviation).font(.system(size: 12, weight: .semibold)).fixedSize()
        #expect(NSHostingView(rootView: label).fittingSize.width <= RecordingLayout.languageWidth)
    }
    let layout = RecordingLayout(width: 229, translating: true)
    #expect(layout.gap == 117 && layout.languageSpace == 24 && layout.waveOffset == 24)
}
