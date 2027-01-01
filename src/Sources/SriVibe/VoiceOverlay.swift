import CoreText
import KeymoteDotMatrix
import SwiftUI
import SriVibeCore

// Replan from the visible characters whenever ASR revises its rolling window.
// CollectionDifference orders removals back to front, then insertions in order.
struct PreviewTyping {
    private var visible: [Character] = []
    private var target = ""
    private var edits: ArraySlice<CollectionDifference<Character>.Change> = []
    private var frames = 0

    mutating func update(_ line: String, reduceMotion: Bool = false) -> String? {
        guard line != target || (reduceMotion && !edits.isEmpty) else { return nil }
        target = line
        let characters = Array(line)
        if reduceMotion {
            edits = []
            visible = characters
            return line
        }
        edits = Array(characters.difference(from: visible))[...]
        // Catch up within about a third of a second even after a large correction.
        frames = 10
        return advance()
    }

    mutating func advance() -> String? {
        guard !edits.isEmpty else { return nil }
        let count = (edits.count + frames - 1) / frames
        frames -= 1
        for _ in 0..<count {
            switch edits.removeFirst() {
            case .remove(let index, _, _): visible.remove(at: index)
            case .insert(let index, let character, _): visible.insert(character, at: index)
            }
        }
        return String(visible)
    }
}

private struct PreviewCaption: View {
    let line: String

    var body: some View {
        Text(verbatim: line)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1).truncationMode(.head)
            .frame(maxWidth: 420)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.black.opacity(0.60), in: Capsule())
    }
}

struct VoiceOverlayPositioner {
    static func origin(frame: CGRect, visible: CGRect, size: CGSize, dockTop: CGFloat?) -> CGPoint {
        let bottom = max(visible.minY, dockTop ?? frame.minY)
        return CGPoint(x: round(frame.midX - size.width / 2),
                       y: round(bottom > frame.minY ? bottom + 20 : frame.minY + 32))
    }
}

struct RecordingLayout {
    static let waveformWidth: CGFloat = 80
    static let barCount = 24
    static let barCenter = CGFloat(barCount - 1) / 2
    static let barWidth: CGFloat = 1
    static let barPitch: CGFloat = 3
    static let buttonWidth: CGFloat = 32
    static let modeWidth: CGFloat = 24
    // Keep the slot stable across languages, with 2 pt per side around a 20 pt label.
    static let languageWidth: CGFloat = 24
    // Enlarge only the live artwork, keeping the compact margins and preview canvas.
    static let liveScale: CGFloat = 1.25
    static let liveSpacing: CGFloat = 1.25
    static func slotWidth(for preset: CapsuleWaveform) -> CGFloat {
        let canvas = CGSize(width: waveformWidth, height: 24)
        let artwork = preset == .bars || preset == .line ? 72 : preset.fittedSize(in: canvas).width
        let margins = (waveformWidth - artwork) / 2
        return (artwork * liveScale * liveSpacing + margins).rounded()
    }

    static func width(for preset: CapsuleWaveform) -> CGFloat {
        slotWidth(for: preset) + modeWidth + 2 * buttonWidth
    }

    static let width = width(for: .bars)
    // Leave two central bars visible between the buttons at the start.
    static let initialGap = 2 * barPitch
    static let initialWidth = initialGap + 2 * buttonWidth

    let languageSpace: CGFloat
    let modeSpace: CGFloat
    var waveOffset: CGFloat { (modeSpace + languageSpace) / 2 }
    let gap: CGFloat
    let progress: CGFloat
    let buttonOpacity: Double

    // Reveal mirrored pairs from the center as the capsule opens.
    func formation(at index: Int) -> CGFloat {
        let pair = (abs(CGFloat(index) - Self.barCenter) - 0.5) / (Self.barCenter - 0.5)
        let fraction = min(1, max(0, (progress - pair * 0.68) / 0.32))
        return fraction * fraction * (3 - 2 * fraction)
    }

    func height(at index: Int, live: CGFloat) -> CGFloat {
        let amount = formation(at: index)
        let pulse = 4 * amount * (1 - amount)
        return 1.5 + (live - 1.5) * amount + (1 - live / 22) * 9 * pulse
    }

    init(width: CGFloat, translating: Bool = false, preset: CapsuleWaveform = .bars) {
        let extra = translating ? Self.languageWidth : 0
        progress = min(1, max(0, (width - Self.initialWidth) / (Self.width(for: preset) + extra - Self.initialWidth)))
        languageSpace = extra * progress
        modeSpace = Self.modeWidth * progress
        gap = Self.initialGap + (Self.slotWidth(for: preset) - Self.initialGap) * progress
        // Hide the controls until both circles fit inside the forming capsule.
        let reveal = min(1, max(0, (width - 2 * Self.buttonWidth) / Self.initialGap))
        buttonOpacity = Double(reveal) * (0.45 + 0.55 * Double(progress))
    }
}

private final class OverlayHostingView: NSHostingView<VoiceOverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class VoiceOverlayController: ObservableObject {
    @Published var state: VoiceSessionState = .idle
    @Published var title = ""
    @Published var result = ""
    @Published private(set) var failureDetail: String?
    static let assistantErrorMaxWidth: CGFloat = 380
    var showsAssistantError: Bool {
        state == .failed && asking && result.isEmpty && failureDetail == nil &&
            suggestedApp == nil && chooseAction == nil && answer == nil && insertRaw == nil && insertDraft == nil
    }
    var showsResultCard: Bool {
        state == .preview || (state == .failed && failureDetail == nil && !showsAssistantError)
    }
    var actionWidth: CGFloat {
        guard failureDetail != nil || showsAssistantError else { return 0 }
        return retry == nil ? 32 : 64
    }
    var recordingWidth: CGFloat {
        RecordingLayout.width(for: waveform) + (mode == .translate ? RecordingLayout.languageWidth : 0)
    }
    var capsuleTarget: CapsulePose {
        let width = showsAssistantError ? Self.assistantErrorMaxWidth - actionWidth : 320
        var target = CapsulePose.target(state, title: title, maxWidth: width)
        if state == .recording { target.width = recordingWidth }
        target.width += actionWidth
        target.iconX -= actionWidth / 2
        return target
    }
    @Published private(set) var pose: CapsulePose?
    private var motion: Task<Void, Never>?
    @Published var seconds = 0
    @Published var waveform: CapsuleWaveform = .bars {
        didSet {
            guard oldValue != waveform else { return }
            signal = WaveformSignal()
            guard state == .recording, tick != nil else { return }
            motion?.cancel()
            motion = nil
            size.width = recordingWidth
            pose = capsuleTarget
            position()
        }
    }
    private(set) var waveformPhase = 0.0
    @Published var levels = Array(repeating: 0.0, count: RecordingLayout.barCount)
    @Published private(set) var searching = false

    var isTextResult: Bool { state == .preview && answer == nil && chooseAction == nil && !result.isEmpty }

    fileprivate static let answerWidth: CGFloat = 490
    fileprivate var showsAssistantAnswer: Bool { state == .preview && answer != nil }
    var isWebResult: Bool { state == .preview && answer?.sources.isEmpty == false }
    var showsResultTitle: Bool { showsResultCard && !isTextResult && !showsAssistantAnswer }
    var closeHint: String {
        (settings.keyboard ? " · Esc" : "") + (settings.remote ? (chinese ? " · 返回键" : " · Back") : "")
    }

    var indicatorTint: Color {
        switch indicator {
        case .success, .error, .warning, .waiting: indicator.tint
        default: KMTheme.colors.signal
        }
    }

    var indicator: DotMatrixState {
        switch state {
        case .idle: .idle
        case .preparing: .connecting
        case .recording: .listening
        case .recognizing: .loading
        case .processing: searching ? .searching : .thinking
        case .inserting: .streaming
        case .waitingForApp: .waiting
        case .preview: chooseAction != nil ? .waiting : (answer != nil ? .success : .info)
        case .completed: .success
        case .failed, .cancelled: .error
        case .noSpeech: .warning
        }
    }

    @Published var mode = VoiceMode.dictate
    var recordingIndicator: (symbol: String, color: Color, label: String) {
        switch mode {
        case .dictate: ("mic.fill", KMTheme.colors.signal, chinese ? "转录" : "Dictation")
        case .translate: ("translate", KMTheme.colors.signal, chinese ? "翻译" : "Translation")
        case .code: ("chevron.left.forwardslash.chevron.right", KMTheme.colors.signal, chinese ? "代码输入" : "Code input")
        case .edit: ("sparkles", KMTheme.colors.signal, asking ? (chinese ? "助手" : "Assistant")
                                                : (chinese ? "修改选区" : "Edit selection"))
        }
    }
    @Published var settings = VoiceConfiguration()
    var chinese = false
    var send: ((VoiceIntent) -> Void)?
    @Published var asking = false
    var suggestedApp: (name: String, open: () -> Void)?
    var commandChoice = false
    var chooseAction: ((Bool) -> Void)?
    @Published var answer: AssistantAnswer?
    var followUp: (() -> Void)?
    var copyFromToolbar: (() -> Void)?
    @Published var copied = false
    var insertDraft: (() -> Void)?
    var insertRaw: (() -> Void)?
    var retry: (() -> Void)?
    private var screenNumber: AnyHashable?
    private var preparationLabel: (deadline: ContinuousClock.Instant, text: String)?
    private var tick: Timer?
    private var start = Date()
    private var size = CGSize.zero
    private var nextMove = Date()
    var samples: (() -> ([Float], Double)?)?
    private(set) var signal = WaveformSignal()
    var volume: (() -> Double)?
    private lazy var hosting = OverlayHostingView(rootView: VoiceOverlayView(hud: self))
    private(set) lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        hosting.sizingOptions = []
        p.contentView = hosting
        return p
    }()

    private(set) var previewPanel: NSPanel?

    private var typing = PreviewTyping()
    private var captionHost: NSHostingView<PreviewCaption>?

    func showLivePreview(_ text: String) {
        guard state == .recording, tick != nil else { return }
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !line.isEmpty else { clearLivePreview(); return }
        if let frame = typing.update(line, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            displayCaption(frame)
        }
    }

    private func displayCaption(_ frame: String) {
        let caption = PreviewCaption(line: frame)
        if let captionHost {
            captionHost.rootView = caption
            positionPreview(size: captionHost.intrinsicContentSize)
            return
        }
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = panel.level
        window.collectionBehavior = panel.collectionBehavior
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.backgroundColor = .clear
        window.isOpaque = false
        previewPanel = window
        let host = NSHostingView(rootView: caption)
        host.sizingOptions = [.intrinsicContentSize]
        captionHost = host
        window.contentView = host
        positionPreview(size: host.intrinsicContentSize)
        window.orderFrontRegardless()
    }

    private func positionPreview(size: CGSize? = nil) {
        guard let previewPanel else { return }
        let size = size ?? previewPanel.frame.size
        let origin = NSPoint(x: round(panel.frame.midX - size.width / 2), y: panel.frame.maxY + 8)
        let frame = NSRect(origin: origin, size: size)
        if previewPanel.frame != frame { previewPanel.setFrame(frame, display: true) }
    }

    private func clearLivePreview() {
        typing = PreviewTyping()
        captionHost = nil
        previewPanel?.orderOut(nil)
        previewPanel = nil
    }

    private func displayID(_ screen: NSScreen) -> AnyHashable? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? AnyHashable
    }
    private var mouseScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }
    func pin(_ screen: NSScreen?) {
        screenNumber = (screen ?? mouseScreen).flatMap(displayID)
        if tick != nil { position() }
    }

    private func position() {
        // The intrinsic size includes the toolbar, Markdown and sources. It can
        // change while the card is open, for example when hourly data expands.
        if showsAssistantAnswer {
            let height = ceil(hosting.intrinsicContentSize.height)
            size = CGSize(width: Self.answerWidth, height: min(isWebResult ? 350 : 292, max(100, height)))
        }
        guard let s = NSScreen.screens.first(where: { displayID($0) == screenNumber }) ?? mouseScreen else { return }
        var dockTop: CGFloat?
        // An auto-hidden Dock may be visible without changing visibleFrame.
        if s.visibleFrame.minY == s.frame.minY,
           let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            for window in windows where window[kCGWindowOwnerName as String] as? String == "Dock" {
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      let y = bounds["Y"], let x = bounds["X"], let w = bounds["Width"], let h = bounds["Height"],
                      w > h, h < 240, x <= s.frame.midX, x+w >= s.frame.midX,
                      abs(top-y-h-s.frame.minY) < 12, top-y > s.frame.minY + 12 else { continue }
                dockTop = max(dockTop ?? s.frame.minY, top-y)
            }
        }
        let origin = VoiceOverlayPositioner.origin(frame: s.frame, visible: s.visibleFrame, size: size, dockTop: dockTop)
        let frame = CGRect(origin: origin, size: size)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            positionPreview()
        }
    }

    func show(_ phase: VoiceSessionState, _ message: String, text: String = "", searching: Bool = false, failureDetail: String? = nil) {
        if phase != .recording { clearLivePreview() }
        if phase == .cancelled {
            self.failureDetail = nil
            if state == .recording && panel.isVisible {
                fadeCancelledRecording()
            } else {
                hide(animated: false)
            }
            return
        }
        // A new recording may start before the previous fade has finished.
        if state == .recording && tick == nil {
            motion?.cancel()
            motion = nil
            pose = nil
            state = .idle
        }
        if !panel.hasShadow { panel.hasShadow = true }
        let previousTitle = title
        let previousWidth = size.width
        let visibleTitle = (state == .recording || showsResultCard || tick == nil) ? "" : (pose?.decode?.visible ?? title)
        let entering = tick == nil
        let changed = phase != state || searching != self.searching
        copied = false
        self.searching = searching
        self.failureDetail = phase == .failed ? failureDetail : nil
        if phase == .recording && state != .recording {
            start = Date(); seconds = 0
            signal = WaveformSignal()
            waveformPhase = 0
            levels = Array(repeating: 0, count: RecordingLayout.barCount)
        }
        state = phase
        preparationLabel = phase == .preparing ? (.now + .milliseconds(500), message) : nil
        result = text
        title = showsAssistantError ? message.split(whereSeparator: \.isNewline).joined(separator: " ")
            : (phase == .preparing ? "" : message)
        hosting.sizingOptions = showsAssistantAnswer ? [.intrinsicContentSize] : []
        if showsAssistantAnswer {
            // Resolve the new answer before reading its height, even on consecutive turns.
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
        } else if showsResultCard {
            size = CGSize(width: 380, height: text.isEmpty ? 108 : (isTextResult ? 176 : 202))
        } else if showsAssistantError {
            size = CGSize(width: capsuleTarget.width, height: 32)
        } else if let detail = self.failureDetail {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let width = ceil((detail as NSString).size(withAttributes: [.font: font]).width)
            size = CGSize(width: max(capsuleTarget.width, min(520, width + 28)), height: 66)
        } else if phase == .recording {
            size = CGSize(width: recordingWidth, height: mode == .edit && !asking ? 66 : 32)
        } else {
            let width = (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
            size = CGSize(width: max(152, min(320, ceil(width) + 56)), height: 32)
        }
        panel.ignoresMouseEvents = !showsResultCard && phase != .recording && actionWidth == 0
        if showsResultCard {
            motion?.cancel()
            motion = nil
            pose = nil
        } else if entering || changed || (phase != .recording && title != previousTitle)
                    || (showsAssistantError && size.width != previousWidth) {
            transition(to: phase, previousTitle: visibleTitle)
        }
        position()
        guard entering else { return }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        nextMove = Date().addingTimeInterval(0.35)
        let timer = Timer(timeInterval: 1/30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    // Boost soft speech visually while retaining headroom for louder syllables.
    func waveformHeight(at index: Int) -> CGFloat {
        RecordingWaveform.height(levels: levels, at: index)
    }

    private func refresh() {
        if let label = preparationLabel, .now >= label.deadline {
            preparationLabel = nil
            title = label.text
            transition(to: .preparing)
            position()
        }
        if Date() >= nextMove { position(); nextMove = Date().addingTimeInterval(0.35) }
        guard state == .recording else { return }
        if let frame = typing.advance() { displayCaption(frame) }
        let elapsed = Int(Date().timeIntervalSince(start))
        if seconds != elapsed { seconds = elapsed }
        let value = (levels.last ?? 0) * 0.48 + (volume?() ?? 0) * 0.52
        if waveform.needsSamples, let audio = samples?() {
            signal.update(audio, for: waveform)
        }
        waveformPhase += 0.42
        levels = Array(levels.dropFirst()) + [value]
    }

    var isSearching: Bool { state == .processing && searching }

    private func transition(to phase: VoiceSessionState, previousTitle: String = "",
                            completion: (() -> Void)? = nil) {
        motion?.cancel()
        let closing = phase == .idle
        let shutdown = closing && isSearching
        var from = pose ?? .seed
        let end = closing ? CapsulePose.seed : capsuleTarget
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            pose = end
            if closing { orderOut(); completion?() }
            return
        }
        // The panel stays full-size for the light. Its cached shadow must
        // not leave a second outline behind the shrinking capsule.
        if shutdown { panel.hasShadow = false }
        let finalSize = size
        // Reserve transparent space during a contraction so AppKit never clips
        // the previous capsule. Return the hit area to the controls at rest.
        size.width = max(size.width, from.width, end.width)
        let decode = StatusDecode(from: previousTitle, to: title, phase: phase, afterWave: from.wave > 0.01)
        from.shutdown = shutdown ? CapsuleShutdown(elapsed: 0) : nil
        if !shutdown { from.decode = decode?.frame(at: 0) }
        pose = phase == .recording ? from.openRecording(progress: 0) : from
        let began = ContinuousClock.now
        let duration = shutdown ? CapsuleShutdown.duration : CapsulePose.duration(phase)
        motion = Task { [weak self] in
            while !Task.isCancelled {
                let elapsed = (ContinuousClock.now - began) / .seconds(1)
                let t = min(1, elapsed / duration)
                var frame: CapsulePose
                if shutdown {
                    frame = from
                    frame.shutdown = CapsuleShutdown(elapsed: elapsed)
                } else if phase == .recording { frame = from.openRecording(progress: t, targetWidth: end.width) }
                else { frame = from.toward(end, progress: t) }
                frame.width = min(frame.width, max(finalSize.width, from.width))
                if !shutdown { frame.decode = decode?.frame(at: elapsed) }
                self?.pose = frame
                if (t >= 1 && (shutdown || frame.decode == nil)) || self == nil { break }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            if closing { orderOut(); completion?() }
            else {
                size = finalSize
                position()
            }
        }
    }

    static let cancellationDuration: TimeInterval = 0.3

    private func fadeCancelledRecording() {
        // Freeze the current frame and release input immediately. Only the
        // window opacity changes, so the recording never morphs into a label.
        clearLivePreview()
        preparationLabel = nil
        tick?.invalidate()
        tick = nil
        panel.ignoresMouseEvents = true
        motion?.cancel()
        let initial = panel.alphaValue
        let start = ContinuousClock.now
        motion = Task { [weak self] in
            while !Task.isCancelled, let self {
                let elapsed = (ContinuousClock.now - start) / .seconds(1)
                let progress = min(1, elapsed / Self.cancellationDuration)
                panel.alphaValue = initial * (1 - progress)
                if progress >= 1 {
                    orderOut()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    func hide(animated: Bool = true, completion: (() -> Void)? = nil) {
        clearLivePreview()
        preparationLabel = nil
        tick?.invalidate(); tick = nil
        panel.ignoresMouseEvents = true
        if !animated {
            let behavior = panel.animationBehavior
            panel.animationBehavior = .none
            orderOut()
            panel.animationBehavior = behavior
            completion?()
            return
        }
        guard size != .zero, panel.isVisible else { completion?(); return }
        if pose != nil { transition(to: .idle, completion: completion) }
        else { orderOut(); completion?() }
    }

    private func orderOut() {
        motion?.cancel()
        motion = nil
        panel.orderOut(nil)
        state = .idle
        searching = false
        title = ""
        result = ""
        pose = nil
    }
}

private struct RecordingBar: View {
    @ObservedObject var hud: VoiceOverlayController
    @State private var hovering = false

    private func action(_ intent: VoiceIntent, symbol: String, label: String) -> some View {
        let finish = intent == .finish
        return Button { hud.send?(intent) } label: {
            Image(systemName: symbol)
                .font(.system(size: finish ? 14 : 13, weight: finish ? .bold : .medium))
                .foregroundStyle(finish ? Color.black : Color.white)
                .frame(width: 23, height: 23)
                .background(finish ? Color.white : Color(white: 0.21), in: Circle())
                .frame(width: RecordingLayout.buttonWidth, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    var body: some View {
        let width = hud.pose?.width ?? hud.recordingWidth
        let layout = RecordingLayout(width: width, translating: hud.mode == .translate, preset: hud.waveform)
        let indicator = hud.recordingIndicator
        VStack(spacing: 6) {
            if hud.mode == .edit && !hud.asking {
                Label(hud.chinese ? "修改选区" : "Edit selection", systemImage: "pencil")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(KMTheme.card, in: KMTheme.fieldShape)
            }
            HStack(spacing: 0) {
                action(.cancel, symbol: "xmark", label: hud.chinese ? "取消录音" : "Cancel recording")
                    .opacity(layout.buttonOpacity)
                Image(systemName: indicator.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(indicator.color)
                    .fixedSize()
                    .frame(width: layout.modeSpace, height: 24)
                    .clipped()
                    .opacity(Double(layout.progress))
                    .accessibilityLabel(indicator.label)
                    .help(indicator.label)
                if hud.mode == .translate {
                    Text(TranslationPreset.shortName(hud.title))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: layout.languageSpace)
                        .clipped()
                        .opacity(Double(layout.progress))
                        .accessibilityLabel(hud.chinese ? "翻译为" : "Translate to")
                        .accessibilityValue(hud.title)
                        .allowsHitTesting(false)
                }
                Group {
                    if layout.progress == 1 && hovering {
                        Text(String(format: "%02d:%02d", hud.seconds/60, hud.seconds%60))
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    } else {
                        RecordingWaveform(preset: hud.waveform, levels: hud.levels,
                                          phase: hud.waveformPhase, layout: layout, signal: hud.signal, scale: RecordingLayout.liveScale, spacing: RecordingLayout.liveSpacing)
                    }
                }
                .frame(width: layout.gap, height: 24 * RecordingLayout.liveScale)
                .clipped()
                action(.finish, symbol: "checkmark", label: hud.chinese ? "结束录音" : "Finish recording")
                    .opacity(layout.buttonOpacity)
            }
            .mask {
                Capsule().frame(width: min(hud.recordingWidth, width))
            }
            .contentShape(Capsule())
            .allowsHitTesting((hud.pose?.wave ?? 1) > 0)
            .onHover { hovering = $0 }
        }
        .foregroundStyle(.white)
        .opacity(Double(hud.pose?.wave ?? 1))
    }
}

// Center the visible glyphs, since English and Chinese have different
// ascenders and descenders even at the same point size.
struct StatusLabel: View {
    let text: String

    var body: some View {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let center = bounds.isEmpty ? font.capHeight / 2 : bounds.midY
        Text(verbatim: text)
            .font(Font(font))
            .lineLimit(1)
            .alignmentGuide(VerticalAlignment.center) { dimensions in
                dimensions[.firstTextBaseline] - center
            }
    }
}

struct VoiceOverlayView: View {
    @ObservedObject var hud: VoiceOverlayController

    var body: some View {
        Group {
            if hud.showsResultCard {
                resultCard
            } else {
                ZStack(alignment: .bottom) {
                    ZStack(alignment: .bottom) {
                        VoiceCapsule(hud: hud).frame(height: 32)
                        if hud.state == .recording { RecordingBar(hud: hud) }
                    }
                    .compositingGroup()
                    .scaleEffect(hud.pose?.shutdown?.scale ?? 1, anchor: .center)
                    // Draw outside the scaled layer, independent of its opacity.
                    if let pose = hud.pose, let shutdown = pose.shutdown {
                        ShutdownLight(frame: shutdown, width: pose.width).frame(height: 32)
                    }
                    if hud.actionWidth > 0 {
                        VStack(spacing: 6) {
                            if let detail = hud.failureDetail {
                                Text(verbatim: detail)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1).truncationMode(.middle)
                                    .padding(.horizontal, 10).frame(height: 28)
                                    .background(KMTheme.card, in: KMTheme.fieldShape)
                                    .help(detail)
                            }
                            HStack(spacing: 0) {
                                if hud.showsAssistantError {
                                    Color.clear.frame(height: 32).contentShape(Rectangle()).help(hud.title)
                                }
                                if let insert = hud.insertRaw {
                                    failureButton("text.insert", hud.chinese ? "插入原文" : "Insert raw", action: insert)
                                }
                                if let retry = hud.retry {
                                    failureButton("arrow.clockwise", hud.chinese ? "重试" : "Retry", action: retry)
                                }
                                let close = hud.showsAssistantError ? (hud.chinese ? "关闭" : "Close") : (hud.chinese ? "取消" : "Cancel")
                                failureButton("xmark", close, hint: hud.showsAssistantError ? hud.closeHint : "") { hud.send?(.cancel) }
                            }
                            .frame(width: hud.capsuleTarget.width, alignment: .trailing)
                            .opacity(Double(hud.pose?.sweep ?? 1))
                        }
                        .opacity(Double(hud.pose?.opacity ?? 1))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.locale, (hud.chinese ? AppLanguage.chinese : .english).locale)
        .environment(\.colorScheme, .dark)
    }

    private func failureButton(_ symbol: String, _ label: String, hint: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 23, height: 23)
                .background(Color(white: 0.21), in: Circle())
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label + hint)
    }

    private var resultCard: some View {
        VStack(spacing: 8) {
            if hud.showsResultTitle {
                HStack(spacing: 6) {
                    DotMatrix(hud.indicator, size: 18, tint: hud.indicatorTint)
                    Text(hud.title).lineLimit(3)
                }
            }
            if !hud.result.isEmpty {
                ScrollView {
                    if let answer = hud.answer {
                        AssistantAnswerView(answer:answer,chinese:hud.chinese).padding(10)
                            .id(hud.result)
                    } else {
                        Text(hud.result).font(.body).lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                    }
                }
                .background(KMTheme.card, in: KMTheme.fieldShape)
            }
            if !hud.showsResultTitle && !hud.title.isEmpty {
                Text(hud.title).font(.caption).foregroundStyle(KMTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ResultToolbar(hud: hud)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 5)
        .frame(width: hud.showsAssistantAnswer ? VoiceOverlayController.answerWidth : nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KMTheme.canvas, in: KMTheme.cardShape)
        .overlay(KMTheme.cardShape.strokeBorder(KMTheme.line).allowsHitTesting(false))
    }
}

private struct ToolbarHover: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 28, minHeight: 28)
            .background(hovered ? KMTheme.raised : Color.clear, in: Capsule())
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct ResultToolbar: View {
    @ObservedObject var hud: VoiceOverlayController
    private func l(_ zh: String, _ en: String) -> String { hud.chinese ? zh : en }

    private func icon(_ symbol: String, _ label: String, hint: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(symbol == "checkmark" ? KMTheme.positiveText : KMTheme.ink)
                .modifier(ToolbarHover())
        }
        .accessibilityLabel(label)
        .help(label + hint)
    }

    var body: some View {
        HStack(spacing: 4) {
            if hud.answer != nil {
                Button { hud.followUp?() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "mic")
                        Text(l("追问", "Follow up")).font(.system(size: 13, weight: .medium))
                        if hud.settings.keyboard {
                            Text("Fn").font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4).frame(height: 16)
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(KMTheme.outline))
                        }
                    }
                    .padding(.horizontal, 6)
                    .modifier(ToolbarHover())
                }
                .help(l("继续追问，附带首轮和最近两轮问答片段", "Follow up with excerpts from the first and two most recent exchanges")
                      + (hud.settings.keyboard ? " · Fn / Fn + Space" : "")
                      + (hud.settings.remote ? l(" · 遥控器右键", " · Remote Right") : ""))
            } else if let suggestion = hud.suggestedApp {
                Button(l("打开 ", "Open ") + suggestion.name, action: suggestion.open)
                    .lineLimit(1).padding(.horizontal, 6).modifier(ToolbarHover())
            } else if let choice = hud.chooseAction {
                Button(hud.commandChoice ? l("执行指令", "Run") : l("提问", "Ask")) { choice(true) }
                Button(l("修改选区", "Edit")) { choice(false) }
            } else if let retry = hud.retry {
                if let insert = hud.insertRaw { Button(l("插入原文", "Insert raw"), action: insert) }
                Button { retry() } label: {
                    Label(l("重试", "Retry"), systemImage: "arrow.clockwise")
                        .padding(.horizontal, 6).modifier(ToolbarHover())
                }
            } else if hud.state == .preview && hud.settings.remote && hud.insertDraft == nil {
                Text(l("Siri 键复制 · 返回键关闭", "Siri copies · Back closes"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if !hud.result.isEmpty {
                icon(hud.copied ? "checkmark" : "doc.on.doc",
                     hud.copied ? l("已复制", "Copied") : l("复制", "Copy"),
                     hint: (hud.settings.keyboard ? " · ↵" : "") + (hud.settings.remote ? " · Siri" : "")) {
                    hud.copyFromToolbar?()
                }
            }
            if let url = hud.answer?.browser {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right.square").modifier(ToolbarHover())
                }
                .accessibilityLabel(l("浏览器打开", "Open in browser"))
                .help(l("浏览器打开", "Open in browser") + " · " + (url.host ?? ""))
            }
            if let insert = hud.insertDraft {
                icon("text.insert", l("插入", "Insert"), action: insert)
            }
            icon("xmark", l("关闭", "Close"), hint: hud.closeHint) { hud.send?(.cancel) }
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(height: 36)
        .overlay(alignment: .top) { Divider().opacity(0.55) }
    }
}
