import AVFoundation
import KeymoteASR
import SriVibeCore
import SwiftUI

// Apply the same 150 Hz Butterworth low-pass to both recognizer inputs.
// This is a band level, not an estimate of noise or speech accuracy.
struct LowBandReading: Sendable {
    let before: Double
    let after: Double

    static func measure(_ original: Data, _ processed: Data) async throws -> Self? {
        guard let rate = VoiceActivity.captureRate(original), original.count == processed.count,
              VoiceActivity.captureRate(processed) == rate else { return nil }
        let k = tan(Double.pi * 150 / Double(rate))
        let norm = 1 / (1 + sqrt(2.0) * k + k*k)
        let b = k*k * norm
        let a1 = 2 * (k*k - 1) * norm
        let a2 = (1 - sqrt(2.0) * k + k*k) * norm
        func level(_ wav: Data) throws -> Double {
            try wav.withUnsafeBytes { bytes in
                let pcm = bytes.bindMemory(to: Int16.self).dropFirst(22)
                var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0, energy = 0.0
                for (index, sample) in pcm.enumerated() {
                    if index.isMultiple(of: 16384) { try Task.checkCancellation() }
                    let x = Double(Int16(littleEndian: sample)) / 32768
                    let y = b * (x + 2*x1 + x2) - a1*y1 - a2*y2
                    energy += y*y
                    x2 = x1; x1 = x; y2 = y1; y1 = y
                }
                return 10 * log10(max(1e-12, energy / Double(pcm.count)))
            }
        }
        return try Self(before: level(original), after: level(processed))
    }
}

struct UnchangedTestAudio: Error {}

// One clip, one recognizer and one set of hints. A scenario always starts
// from the same raw samples, even after switching between several filters.
@MainActor @Observable
final class NoiseComparison {
    let audio: Data
    private let engine: any RecognitionEngine
    private let language: String?
    private let keywords: [String]
    private(set) var transcripts: [RecordingEnvironment: String] = [:]
    private(set) var readings: [RecordingEnvironment: LowBandReading] = [:]
    private var detected: RecordingEnvironment?
    private(set) var selected: RecordingEnvironment?
    var original: String { transcripts[.standard] ?? "" }
    var filtered: String {
        guard let selected, selected != .standard else { return "" }
        return transcripts[selected] ?? ""
    }

    func compare(_ choice: RecordingEnvironment) async throws {
        selected = nil
        if transcripts[.standard] == nil {
            if try await VoiceActivity.detect(audio) == .background {
                throw VoiceTranscriptionError.emptyRecording
            }
            _ = try await transcript(.standard)
        }
        let profile = try await resolve(choice)
        try Task.checkCancellation()
        selected = profile
        if profile != .standard { _ = try await transcript(profile) }
    }

    func playbackAudio(_ profile: RecordingEnvironment) async throws -> Data {
        try await profile.filtered(audio)
    }

    init(audio: Data, configuration: AppConfiguration, engine: any RecognitionEngine) {
        self.audio = audio
        self.engine = engine
        language = configuration.speechRecognitionLanguage?.languageCode
        let voice = configuration.smartVoice?.snapshot("")
        keywords = configuration.recognition.local ? voice?.localTerms ?? [] : voice?.terms.map(\.term) ?? []
    }

    func resolve(_ choice: RecordingEnvironment) async throws -> RecordingEnvironment {
        guard choice == .automatic else { return choice }
        if let detected { return detected }
        let result = try await VoiceActivity.environment(audio)
        try Task.checkCancellation()
        detected = result
        return result
    }

    func transcript(_ profile: RecordingEnvironment) async throws -> String {
        try Task.checkCancellation()
        let resolved = try await resolve(profile)
        if let cached = transcripts[resolved] { return cached }
        let samples = try await resolved.filtered(audio)
        try Task.checkCancellation()
        if resolved != .standard {
            guard samples != audio else { throw UnchangedTestAudio() }
            readings[resolved] = try await LowBandReading.measure(audio, samples)
        }
        let result = try await engine.transcribe(.init(audio: samples, language: language, keywords: keywords))
        try Task.checkCancellation()
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VoiceTranscriptionError.emptyRecording }
        transcripts[resolved] = text
        return text
    }
}

struct NoiseTestView: View {
    let configuration: AppConfiguration
    let language: AppLanguage
    @Environment(\.dismiss) private var dismiss
    @State private var scene: RecordingEnvironment
    @State private var round = 0
    @State private var capture: VoiceTranscriptionService?
    @State private var clip: NoiseComparison?
    @State private var job: Task<Void, Never>?
    @State private var recording = false
    @State private var seconds = 0
    private var resolved: RecordingEnvironment? { clip?.selected }
    private var reading: LowBandReading? { resolved.flatMap { clip?.readings[$0] } }
    private var original: String { clip?.original ?? "" }
    private var filtered: String { clip?.filtered ?? "" }
    @State private var error = ""
    @State private var player: AVAudioPlayer?
    @State private var playbackTask: Task<Void, Never>?
    @State private var playing: RecordingEnvironment?
    private var chinese: Bool { language == .chinese }
    private var local: Bool { configuration.recognition.local }
    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    init(configuration: AppConfiguration, language: AppLanguage) {
        self.configuration = configuration
        self.language = language
        // Start with a real filter so the first comparison has two distinct inputs.
        let preferred = configuration.smartVoice?.preferences.recordingEnvironment ?? .automatic
        _scene = State(initialValue: preferred.cutoff > 0 ? preferred : .rail)
    }

    private var modelName: String {
        if local { return l("本地","Local") + " · " + configuration.recognition.model.title }
        return (configuration.cloudTranscriptionProvider ?? .openAI).title + " · " + configuration.speechCloudConfiguration.transcriptionModel
    }

    var body: some View {
        SettingsSheet(l("降噪测试","Noise reduction test"), scrolls: true, actions: {
            Button(l("完成","Done")) { close(); dismiss() }.keyboardShortcut(.cancelAction)
        }) {
            Label(modelName, systemImage: local ? "desktopcomputer" : "cloud").font(KMTheme.button)
            Text(l("用同一段录音对比场景滤波前后的转写。测试时关闭系统降噪和 AI 整理，不写入历史或统计。",
                   "Compare the same recording before and after scene filtering. System voice processing and AI polishing are off. No history or statistics.")).settingsNote()
            if !local {
                Text(l("停止后将录音和授权词典发送至上方云端服务，首次最多两次识别。切换到未测试的场景会自动追加一次识别，可能产生费用。",
                       "Stopping sends audio and allowed terms to the provider above for up to two transcriptions. Each new filter automatically adds one request. Charges may apply."))
                    .foregroundStyle(KMTheme.warning).font(KMTheme.note).fixedSize(horizontal: false, vertical: true)
            }
            controls
            if !error.isEmpty {
                HStack {
                    Text(error).foregroundStyle(KMTheme.danger).fixedSize(horizontal: false, vertical: true)
                    if let clip, job == nil { Button(l("重试","Retry")) { compare(clip, scene) } }
                }
            }
            if let clip, let rate = VoiceActivity.captureRate(clip.audio) {
                Text(String(format: l("第 %d 段录音 · %.2f 秒", "Recording %d · %.2f s"),
                            round, Double(clip.audio.count - 44) / (2 * Double(rate)))).settingsNote()
            }
            if let reading {
                let delta = reading.before - reading.after
                let change = abs(delta) < 0.05 ? l("变化不足 0.1 dB", "Change under 0.1 dB") :
                    String(format: delta > 0 ? l("降低 %.1f dB", "Down %.1f dB") : l("升高 %.1f dB", "Up %.1f dB"), abs(delta))
                HStack {
                    Text(l("低频电平（150 Hz 低通）", "Low band (150 Hz low-pass)"))
                    Spacer()
                    Text(String(format: "%.1f → %.1f dBFS", reading.before, reading.after))
                    Text(change).bold()
                }.monospacedDigit()
                Text(l("低频也包含人声。电平变化不能直接说明识别是否更准确。",
                       "Low frequencies include speech. Level changes alone do not indicate accuracy.")).settingsNote()
            }
            HStack(alignment: .top, spacing: 14) {
                result(original, against: filtered, baseline: true)
                result(filtered, against: original, baseline: false)
            }
            if resolved == .standard {
                Text(l("标准环境没有额外滤波。请选择火车、道路、办公室或风噪场景，直接复用这段录音。",
                       "Standard adds no filter. Select Train, Road, Office or Wind to compare the same clip.")).settingsNote()
            } else if !filtered.isEmpty {
                Text(original == filtered ? l("音频已变化，识别文字相同。可分别试听。","Audio changed, but the transcripts match. Play both to compare.") :
                        l("已标出文字差异。请对照原话判断哪份更准确。","Differences are highlighted. Compare with what you said to judge accuracy.")).settingsNote()
            }
        }
        .frame(width: 730, height: 560)
        .onDisappear { close() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let window = note.object as? NSWindow, window.windowController is SettingsWindowController { close() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRow(title: l("测试场景","Test environment"),
                        detail: l("切换后复用本次录音，不改变日常设置。","Switch to reuse the clip. Your usual settings stay unchanged.")) {
                SettingsSelector(title: l("测试场景","Test environment"), selection: $scene,
                    choices: RecordingEnvironment.allCases.filter { $0 != .standard }) { $0.title(chinese) }
                    .disabled(job != nil)
                    .onChange(of: scene) { _, choice in if let clip { compare(clip, choice) } }
            }
            HStack {
                if recording {
                    Button(l("停止并对比","Stop & compare"), action: stopRecording)
                        .buttonStyle(SettingsAction(kind: .primary))
                    Text(String(format: "00:%02d / 00:30", seconds)).monospacedDigit()
                    Spacer()
                    Button(l("取消录音","Cancel recording"), action: cancel)
                } else if job != nil {
                    SettingsLoading()
                    Text(capture != nil ? l("准备录音…","Preparing…") :
                            original.isEmpty ? l("识别原始录音…","Transcribing original…") : l("识别降噪录音…","Transcribing filtered audio…"))
                    Spacer()
                    Button(l("取消","Cancel")) {
                        if clip != nil { error = l("对比已取消","Comparison cancelled") }
                        cancel()
                    }
                } else {
                    Button(clip == nil ? l("开始录音","Start recording") : l("重新录音","Record again"), action: start)
                        .buttonStyle(SettingsAction(kind: .primary))
                    Text(clip == nil ? l("说一句话，最长 30 秒。","Say a sentence, up to 30 seconds.") :
                            l("可切换场景或重新录制。","Switch environments or record again.")).settingsNote()
                    Spacer()
                    if clip != nil { Button(l("清除","Clear"), action: close) }
                }
            }
        }
    }

    private func result(_ text: String, against other: String, baseline: Bool) -> some View {
        let profile: RecordingEnvironment? = baseline ? .standard : resolved
        let title = baseline ? l("原始录音","Original") : l("场景滤波后","Filtered")
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(KMTheme.heading)
                Spacer()
                if let profile, clip != nil, profile != .standard || baseline {
                    Button(playing == profile ? l("停止","Stop") : l("试听","Play")) { play(profile) }
                        .buttonStyle(SettingsAction(kind: .text))
                }
            }.frame(height: 32)
            let selected = profile ?? scene
            let cutoff = selected.cutoff > 0 ? " · \(Int(selected.cutoff)) Hz" : ""
            Text(baseline ? l("未滤波","Unfiltered") : selected.title(chinese) + cutoff)
                .settingsNote()
            Divider()
            if text.isEmpty {
                Text(clip == nil ? l("录音结束后显示转写","Transcript appears after recording") : "—").settingsNote()
            } else {
                Text(Self.highlight(text, comparedTo: other)).textSelection(.enabled).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity, alignment: .topLeading).settingsCard()
    }

    static func highlight(_ text: String, comparedTo other: String) -> AttributedString {
        guard !other.isEmpty, text != other, text.count <= 1500, other.count <= 1500 else { return AttributedString(text) }
        var marked = Set<Int>()
        for change in Array(text).difference(from: Array(other)) {
            if case .insert(let offset, _, _) = change { marked.insert(offset) }
        }
        var output = AttributedString()
        for (index, character) in text.enumerated() {
            var part = AttributedString(String(character))
            if marked.contains(index) {
                part.backgroundColor = KMTheme.raised
                part.inlinePresentationIntent = .stronglyEmphasized
            }
            output.append(part)
        }
        return output
    }

    private func start() {
        close()
        do { try configuration.recognizer().validateReadiness() }
        catch { self.error = L10n.error(error, language); return }
        var raw = configuration
        var voice = raw.smartVoice ?? VoiceConfiguration()
        voice.preferences.localVoiceProcessing = false
        voice.preferences.sound = false
        voice.preferences.duck = false
        raw.smartVoice = voice
        let service = VoiceTranscriptionService(raw, metering: true)
        capture = service
        service.onInterruption = { [weak service] in
            guard let service, capture === service else { return }
            cancel()
            error = L10n.error(VoiceTranscriptionError.deviceChanged, language)
        }
        job = Task {
            do {
                try await service.start()
                try Task.checkCancellation()
                guard capture === service else { return }
                recording = true
                let began = ContinuousClock.now
                while seconds < 30 {
                    try await Task.sleep(for: .milliseconds(150))
                    guard service.isCapturing else { throw VoiceTranscriptionError.notRecording }
                    seconds = min(30, Int((ContinuousClock.now - began) / .seconds(1)))
                }
                guard capture === service else { return }
                stopRecording()
            } catch {
                guard !Task.isCancelled, capture === service else { return }
                cancel()
                if error as? VoiceTranscriptionError == .noInput {
                    self.error = l("麦克风未能启动。请确认系统输入设备，或在语音识别中切换麦克风后重试。",
                                   "Microphone failed to start. Check the system input or select another microphone in Speech Recognition and retry.")
                } else {
                    self.error = L10n.error(error, language)
                }
            }
        }
    }

    private func stopRecording() {
        guard let service = capture else { return }
        job?.cancel()
        job = nil
        capture = nil
        recording = false
        service.onInterruption = nil
        defer { service.cancel() }
        do {
            let audio = try service.takeTestAudio()
            let recorded = NoiseComparison(audio: audio, configuration: configuration, engine: configuration.recognizer())
            round += 1
            clip = recorded
            compare(recorded, scene)
        } catch { self.error = L10n.error(error, language) }
    }

    private func compare(_ recorded: NoiseComparison, _ choice: RecordingEnvironment) {
        guard job == nil else { return }
        stopPlayback()
        error = ""
        job = Task {
            defer { if !Task.isCancelled && clip === recorded { job = nil } }
            do {
                try Task.checkCancellation()
                try await recorded.compare(choice)
            } catch is UnchangedTestAudio {
                if !Task.isCancelled && clip === recorded {
                    error = l("滤波前后音频完全相同，已跳过第二次识别。请切换场景或重新录音。",
                              "Audio was unchanged. Skipped the second request. Switch environments or record again.")
                }
            } catch {
                if !Task.isCancelled && clip === recorded { self.error = L10n.error(error, language) }
            }
        }
    }

    private func play(_ profile: RecordingEnvironment) {
        let stopping = playing == profile
        stopPlayback()
        guard !stopping, let clip else { return }
        playing = profile
        playbackTask = Task {
            defer { if !Task.isCancelled { playing = nil; player = nil; playbackTask = nil } }
            do {
                let audio = try await clip.playbackAudio(profile)
                try Task.checkCancellation()
                let sound = try AVAudioPlayer(data: audio)
                player = sound
                guard sound.play() else {
                    self.error = l("无法播放测试录音","Unable to play the test recording")
                    return
                }
                while sound.isPlaying { try await Task.sleep(for: .milliseconds(100)) }
            } catch { if !Task.isCancelled { self.error = L10n.error(error, language) } }
        }
    }

    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
        playing = nil
    }

    private func cancel() {
        stopPlayback()
        job?.cancel()
        job = nil
        capture?.onInterruption = nil
        capture?.cancel()
        capture = nil
        recording = false
        seconds = 0
    }

    private func close() {
        cancel()
        clip = nil
        error = ""
    }
}
