import KeymoteDotMatrix
import SwiftUI
import SriVibeCore

struct VoiceOverlayPositioner {
    static func origin(frame: CGRect, visible: CGRect, size: CGSize, dockTop: CGFloat?) -> CGPoint {
        let bottom = max(visible.minY, dockTop ?? frame.minY)
        return CGPoint(x: round(frame.midX - size.width / 2),
                       y: round(bottom > frame.minY ? bottom + 20 : frame.minY + 32))
    }
}

private enum RecordingLayout {
    static let waveformWidth: CGFloat = 64
    static let barWidth = waveformWidth / 24
    static let width = waveformWidth + 2 * 32
}

private final class OverlayHostingView: NSHostingView<VoiceOverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class VoiceOverlayController: ObservableObject {
    @Published var state: VoiceSessionState = .idle
    @Published var title = ""
    @Published var result = ""
    @Published var offset = 0.0
    @Published var seconds = 0
    @Published var levels = Array(repeating: 0.0, count: 10)
    @Published private(set) var searching = false

    var isTextResult: Bool { state == .preview && answer == nil && chooseAction == nil && !result.isEmpty }

    var indicator: DotMatrixState {
        switch state {
        case .idle: .idle
        case .preparing: .connecting
        case .recording: .listening
        case .recognizing: .loading
        case .processing: searching ? .searching : .thinking
        case .inserting: .streaming
        case .preview: chooseAction != nil ? .waiting : (answer != nil ? .success : .info)
        case .completed: .success
        case .failed, .cancelled: .error
        case .noSpeech: .warning
        }
    }

    @Published var mode = VoiceMode.dictate
    @Published var settings = VoiceConfiguration()
    var chinese = false
    var send: ((VoiceIntent) -> Void)?
    var selectLanguage: ((Int) -> Void)?
    @Published var microphoneFallback = false
    @Published var asking = false
    var chooseAction: ((Bool) -> Void)?
    @Published var answer: AssistantAnswer?
    var followUp: (() -> Void)?
    var insertDraft: (() -> Void)?
    var retry: (() -> Void)?
    private var screenNumber: AnyHashable?
    private var tick: Timer?
    private var start = Date()
    private var size = CGSize.zero
    private var nextMove = Date()
    var volume: (() -> Double)?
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
        let hosting = OverlayHostingView(rootView: VoiceOverlayView(hud: self))
        hosting.sizingOptions = []
        p.contentView = hosting
        return p
    }()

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
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func show(_ phase: VoiceSessionState, _ message: String, text: String = "", searching: Bool = false) {
        self.searching = searching
        let expanded = phase == .preview || phase == .failed
        if phase == .recording && state != .recording {
            start = Date(); seconds = 0
            levels = Array(repeating: 0, count: 10)
        }
        state = phase
        title = message
        result = text
        if expanded {
            size = answer == nil ? CGSize(width: 380, height: text.isEmpty ? 108 : (isTextResult ? 176 : 202)) :
                CGSize(width: 490, height: answer?.sources.isEmpty == false ? 376 : 292)
        } else if phase == .recording {
            if mode == .translate {
                let label = (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)])
                size = CGSize(width: min(320, max(RecordingLayout.width, ceil(label.width) + (chinese ? 92 : 124))), height: 66)
            } else if mode == .edit {
                size = CGSize(width: RecordingLayout.width, height: 66)
            } else {
                size = CGSize(width: RecordingLayout.width, height: 32)
            }
        } else {
            let width = (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
            size = CGSize(width: max(152, min(320, ceil(width) + 56)), height: 32)
        }
        panel.ignoresMouseEvents = !expanded && phase != .recording
        position()
        guard tick == nil else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        offset = animate ? 5 : 0
        panel.orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
                withAnimation(.easeOut(duration: 0.15)) { offset = 0 }
            }
        }
        nextMove = Date().addingTimeInterval(0.35)
        let timer = Timer(timeInterval: 1/30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    // Boost soft speech visually while retaining headroom for louder syllables.
    func waveformHeight(at index: Int) -> CGFloat {
        let level = min(1, max(0, levels[index]))
        let amplitude = level * (1.35 - 0.35 * level)
        let weight = 1 - abs(Double(index) - 4.5) / 6
        return 2 + 20 * weight * amplitude
    }

    private func refresh() {
        if Date() >= nextMove { position(); nextMove = Date().addingTimeInterval(0.35) }
        guard state == .recording else { return }
        let elapsed = Int(Date().timeIntervalSince(start))
        if seconds != elapsed { seconds = elapsed }
        let value = (levels.last ?? 0) * 0.48 + (volume?() ?? 0) * 0.52
        levels = Array(levels.dropFirst()) + [value]
    }

    func hide() {
        tick?.invalidate(); tick = nil
        guard size != .zero, panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.tick == nil else { return }
                self.panel.orderOut(nil)
                self.state = .idle
                self.result = ""
            }
        }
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
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    var body: some View {
        VStack(spacing: 6) {
            if hud.mode == .translate {
                HStack(spacing: 5) {
                    Text(hud.chinese ? "翻译为" : "Translate to").fixedSize().foregroundStyle(.secondary)
                    Menu {
                        ForEach(Array(hud.settings.languages.enumerated()), id: \.offset) { index, name in
                            Button { hud.selectLanguage?(index) } label: {
                                if name == hud.title { Label(name, systemImage: "checkmark") }
                                else { Text(name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(hud.title).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .frame(maxWidth: 232).help(hud.title)
                }
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).frame(height: 28)
                .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 8))
            } else if hud.mode == .edit {
                Label(hud.asking ? (hud.chinese ? "助手" : "Assistant") : (hud.chinese ? "修改选区" : "Edit selection"), systemImage: "pencil")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 0) {
                action(.cancel, symbol: "xmark", label: hud.chinese ? "取消录音" : "Cancel recording")
                Group {
                    if hud.microphoneFallback && hud.seconds < 3 {
                        Text(hud.chinese ? "默认麦" : "Default").font(.caption2).foregroundStyle(.orange)
                    } else if hovering {
                        Text(String(format: "%02d:%02d", hud.seconds/60, hud.seconds%60))
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    } else {
                        HStack(spacing: RecordingLayout.barWidth) {
                            ForEach(hud.levels.indices, id: \.self) { i in
                                Capsule().frame(width: RecordingLayout.barWidth, height: hud.waveformHeight(at: i))
                            }
                        }
                    }
                }
                .frame(width: RecordingLayout.waveformWidth, height: 24)
                action(.finish, symbol: "checkmark", label: hud.chinese ? "结束录音" : "Finish recording")
            }
            .background(Color.black, in: Capsule())
            .onHover { hovering = $0 }
        }
        .foregroundStyle(.white)
    }
}

struct VoiceOverlayView: View {
    @ObservedObject var hud: VoiceOverlayController

    var body: some View {
        Group {
            if hud.state == .recording {
                RecordingBar(hud: hud)
            } else if hud.state == .preview || hud.state == .failed {
                resultCard
            } else {
                HStack(spacing: 5) {
                    DotMatrix(hud.indicator, size: 18)
                    Text(hud.title).lineLimit(1)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(Color.black, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .offset(y: hud.offset)
        .environment(\.colorScheme, .dark)
    }

    private var resultCard: some View {
        VStack(spacing: 8) {
            if !hud.isTextResult {
                HStack(spacing: 6) {
                    DotMatrix(hud.indicator, size: 18)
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
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }
            if hud.isTextResult && !hud.title.isEmpty {
                Text(hud.title).font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if let answer = hud.answer {
                    Button(hud.chinese ? "追问" : "Follow up") { hud.followUp?() }
                        .help(hud.chinese ? "Fn、Fn + 空格或遥控器右键。附带首轮和最近两轮问答片段。" : "Fn, Fn + Space or Remote Right. Includes excerpts from the first and two most recent exchanges.")
                    if let url = answer.browser {
                        Link(hud.chinese ? "浏览器打开" : "Browser",destination:url)
                            .help(url.host ?? "")
                    }
                } else if hud.state == .preview && hud.settings.remote && hud.insertDraft == nil && hud.chooseAction == nil {
                    Text(hud.chinese ? "Siri 键复制 · 返回键关闭" : "Siri copies · Back closes")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button((hud.chinese ? "关闭" : "Close") + (hud.settings.keyboard ? " Esc" : "")) { hud.send?(.cancel) }
                if let choice = hud.chooseAction {
                    Button(hud.chinese ? "提问" : "Ask") { choice(true) }
                    Button(hud.chinese ? "修改选区" : "Edit") { choice(false) }
                }
                if let action = hud.insertDraft { Button(hud.chinese ? "插入" : "Insert",action:action) }
                if let retry = hud.retry { Button(hud.chinese ? "重试" : "Retry", action: retry) }
                if !hud.result.isEmpty {
                    Button((hud.chinese ? "复制" : "Copy") + (hud.settings.keyboard ? " ↵" : "")) { hud.send?(.confirm) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.16)))
    }
}
