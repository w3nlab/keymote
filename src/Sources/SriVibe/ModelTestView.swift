import SwiftUI
import AVFoundation
import KeymoteASR
import SriVibeCore
import UniformTypeIdentifiers

struct ModelTestView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var manager = LocalModelManager.shared
    @Environment(\.dismiss) private var dismiss
    @State var selection: Set<ASRModel>
    @State private var player: AVAudioPlayer?
    @State private var recorder: AVAudioRecorder?
    @State private var recording = false
    @State private var playback: RecordingPlayback.Lease?
    @State private var pcm: Data?
    @State private var label = ""
    @State private var language = "auto"
    @State private var metal = true
    @State private var hints = false
    @State private var beam = 4
    @State private var report: [ASRModel:Result<RecognitionResult,Error>] = [:]
    @State private var job: Task<Void,Never>?
    @State private var running: ASRModel?
    @State private var error = ""
    private func l(_ zh:String,_ en:String) -> String { model.language == .chinese ? zh : en }
    private var ordered: [ASRModel] { ASRModel.allCases.filter(manager.installed.contains) }
    private var seconds: Double { Double(pcm?.count ?? 0) / 64000 }

    var body: some View {
        SettingsSheet(l("本地识别对比","Local transcription test"), actions: {
            Button(l("完成","Done")) { dismiss() }.buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
        }) {
            Text(l("同一段音频逐个测试，不上传、不写入历史或光标。","One recording, sequential tests. No upload, history or insertion.")).foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:12) {
                LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)]) {
                    ForEach(ordered) { item in
                        Toggle(item.title,isOn:Binding(get:{ selection.contains(item) },set:{ on in
                            if on { selection.insert(item) } else { selection.remove(item) }
                        })).toggleStyle(.checkbox)
                    }
                }
                audioControls
                HStack {
                    Text(l("语言", "Language"))
                    SettingsSelector(title: l("语言", "Language"), selection: $language,
                                     choices: ["auto", "zh", "en"]) {
                        $0 == "zh" ? l("中文", "Chinese") : $0 == "en" ? "English" : l("自动", "Auto")
                    }
                    Toggle("Metal",isOn:$metal)
                    Toggle(l("个人词典","Dictionary"),isOn:$hints)
                    if selection.contains(.tiny) {
                        Text("Beam")
                        SettingsSelector(title: "Beam", selection: $beam, choices: [1, 4]) { String($0) }
                    }
                }.disabled(recording)
                Text(l("Metal 和词典提示仅适用于 Qwen。TinyASR 固定为中文。","Metal and hints apply to Qwen only. TinyASR uses Chinese.")).font(.caption).foregroundStyle(.secondary)
            }.disabled(job != nil)
            HStack {
                if job != nil {
                    SettingsLoading()
                    Text(running?.title ?? l("准备音频…","Preparing…"))
                    Button(l("取消","Cancel")) { job?.cancel() }
                } else {
                    Button(l("开始测试","Run test")) { compare() }
                        .buttonStyle(SettingsAction(kind: .primary)).disabled(selection.isEmpty || pcm == nil || recording)
                    if !report.isEmpty { Text(l("上次测试结果","Last results")).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            if !error.isEmpty { Text(error).foregroundStyle(KMTheme.danger) }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    ForEach(ordered) { item in
                        if let entry = report[item] { result(item,entry) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .frame(width: 700, height: 580)
        .onAppear {
            metal = model.configuration.recognition.metal
            beam = model.configuration.recognition.beam
            language = model.speechRecognitionLanguage.languageCode ?? "auto"
        }
        .onDisappear {
            job?.cancel()
            player?.stop()
            recorder?.stop()
            playback = nil
            recorder?.deleteRecording()
        }
    }

    private var audioControls: some View {
        HStack {
            Button(recording ? l("停止录音","Stop") : l("录音","Record")) { record() }
            Button(l("导入音频","Import audio")) {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.audio]
                if panel.runModal() == .OK, let url = panel.url {
                    prepare(label:url.lastPathComponent) { try Data(contentsOf:url) }
                }
            }.disabled(recording)
            Button(l("中英示例","Sample")) {
                prepare(label:l("中英示例","Sample")) { try await VoiceModelCheck.sample(mixed:true) }
            }.disabled(recording)
            if let player, !recording {
                Button { player.currentTime = 0; player.play() } label: { Image(systemName:"play.fill") }
                Text(label).lineLimit(1).truncationMode(.middle)
                Text(String(format:"%.1f s",seconds)).monospacedDigit()
            }
        }
    }

    private func prepare(label:String, read: @escaping @Sendable () async throws -> Data) {
        player?.stop()
        player = nil
        pcm = nil
        report = [:]
        error = ""
        job = Task {
            defer { job = nil }
            do {
                let data = try await read()
                try Task.checkCancellation()
                let converted = try await Task.detached { try AudioConverter.pcm(data) }.value
                try Task.checkCancellation()
                player = try AVAudioPlayer(data:data)
                pcm = converted
                self.label = label
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func record() {
        if let recorder, recording {
            recorder.stop()
            playback = nil
            recording = false
            let url = recorder.url
            self.recorder = nil
            prepare(label:l("录音","Recording")) {
                defer { try? FileManager.default.removeItem(at:url) }
                return try Data(contentsOf:url)
            }
            return
        }
        player?.stop()
        job = Task {
            defer { job = nil }
            guard await AVCaptureDevice.requestAccess(for:.audio), !Task.isCancelled else {
                error = l("需要麦克风权限","Microphone permission required")
                return
            }
            do {
                let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
                let beforeInput = model.voiceOptions.preferences.pausesPlayback ? SystemPlayback.OutputSnapshot() : nil
                let r = try AVAudioRecorder(url:url,settings:[
                    AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:16000,
                    AVNumberOfChannelsKey:1, AVLinearPCMBitDepthKey:16
                ])
                guard r.record() else { r.deleteRecording(); throw ASRError.audio }
                if let beforeInput {
                    playback = RecordingPlayback.Lease(beforeInput: beforeInput)
                    playback?.inputReady()
                }
                recorder = r
                recording = true
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func compare() {
        guard let pcm else { return }
        player?.stop()
        report = [:]
        error = ""
        job = Task {
            defer {
                job = nil
                running = nil
                model.prepareVoiceEngine()
            }
            for item in ordered where selection.contains(item) {
                running = item
                do {
                    while model.voiceSessionActive { try await Task.sleep(for:.milliseconds(150)) }
                    try Task.checkCancellation()
                    var settings = RecognitionSettings()
                    settings.local = true
                    settings.model = item
                    settings.metal = metal
                    settings.beam = beam
                    let terms = hints ? model.voiceOptions.snapshot("").localTerms : []
                    let value = try await RuntimeManager.shared.run(settings,language:language,pcm:pcm,keywords:terms)
                    report[item] = .success(value)
                } catch {
                    if Task.isCancelled { break }
                    report[item] = .failure(error)
                }
            }
        }
    }

    private func result(_ item:ASRModel,_ entry:Result<RecognitionResult,Error>) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(item.title).font(KMTheme.heading)
            switch entry {
            case .failure(let failure):
                Text(failure.localizedDescription).foregroundStyle(KMTheme.danger)
            case .success(let value):
                Text(value.text.isEmpty ? l("未识别到内容","No speech") : value.text).textSelection(.enabled)
                Text(value.device + String(format:l(" · 加载 %.0f ms · 预热 %.0f ms · 推理 %.0f ms · %.1f×"," · Load %.0f ms · Warmup %.0f ms · Inference %.0f ms · %.1f×"),
                    value.load*1000,value.warmup*1000,value.inference*1000,seconds/max(0.000001,value.inference)))
                    .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(l("复制","Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value.text,forType:.string)
                    }.disabled(value.text.isEmpty)
                    Button(l("设为默认","Use by default")) {
                        model.useLocalModel(item)
                        dismiss()
                    }.disabled(job != nil)
                }
            }
            Divider()
        }
    }
}
