import SriVibeCore
import SwiftUI

struct AdvancedSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var metrics: VoiceMetrics
    @State private var confirmClear = false
    @State private var inputs = VoiceAudio.inputs
    @State private var test: VoiceTranscriptionService?
    @State private var task: Task<Void, Never>?
    @State private var meter = 0.0
    @State private var meterStatus = ""
    @State private var error = ""
    @State private var mode = VoiceMode.dictate
    @State private var trigger = "mouse.2"
    private var prefs: Binding<AdvancedVoice> { $model.voiceOptions.preferences }
    private var values: AdvancedVoice { model.voiceOptions.preferences }
    private var provider: CloudProvider { model.voiceOptions.textProvider }
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var keys: [String] {
        ["mouse.2", "mouse.3", "mouse.4"]
            + [
                CGEventFlags([.maskControl, .maskAlternate]), CGEventFlags([.maskCommand, .maskShift, .maskAlternate]),
            ].flatMap { flags in
                [2, 9, 17, 14, 1, 38, 40, 46].map { "\(flags.rawValue).\($0)" }
            }
    }
    private func keyLabel(_ key: String) -> String {
        if key.hasPrefix("mouse.") { return l("鼠标键 ", "Mouse button ") + String((Int(key.suffix(1)) ?? 2) + 1) }
        let codes = [2: "D", 9: "V", 17: "T", 14: "E", 1: "S", 38: "J", 40: "K", 46: "M"]
        let text = key.hasPrefix("\(CGEventFlags([.maskControl,.maskAlternate]).rawValue).") ? "⌃⌥" : "⌥⇧⌘"
        return text + (codes[Int(key.split(separator: ".").last ?? "") ?? -1] ?? key)
    }
    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l("附加快捷键", "Additional shortcuts")).sectionHeading()
            HStack {
                SettingsSelector(title: l("模式", "Mode"), selection: $mode, choices: [.dictate, .translate, .edit]) {
                    $0.title(model.language)
                }
                SettingsSelector(title: l("快捷键", "Shortcut"), selection: $trigger, choices: keys, name: keyLabel)
                Button(values.bindings[trigger] == nil ? l("添加", "Add") : l("已占用", "Bound")) {
                    model.voiceOptions.preferences.bindings[trigger] = mode
                }.disabled(values.bindings[trigger] != nil)
                Button(l("恢复默认", "Reset")) { model.voiceOptions.preferences.bindings = [:] }
            }
            ForEach(values.bindings.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(keyLabel(key) + "   " + (values.bindings[key]?.title(model.language) ?? ""))
                    Spacer()
                    Button(l("移除", "Remove")) { model.voiceOptions.preferences.bindings[key] = nil }
                }
            }
            Text(
                l(
                    "沿用 Fn 组合键。附加键再次按下结束录音。请避开其他应用的快捷键。",
                    "Fn gestures stay active. Press again to stop. Avoid other apps’ shortcuts.")
            ).settingsNote()
        }
    }
    private func stopTest() {
        task?.cancel()
        task = nil
        test?.onInterruption = nil
        test?.cancel()
        test = nil
        meter = 0
        meterStatus = ""
    }
    private func toggleTest() {
        if test != nil {
            stopTest()
            return
        }
        error = ""
        let service = VoiceTranscriptionService(model.configuration, metering: true)
        test = service
        service.onInterruption = {
            error = L10n.error(VoiceTranscriptionError.noInput, model.language)
            stopTest()
        }
        task = Task {
            do {
                try await service.start()
                try Task.checkCancellation()
                for _ in 0..<150 {
                    if values.usesLocalVoiceProcessing {
                        if service.bluetoothInput {
                            meterStatus = l("蓝牙麦克风 · 跳过系统降噪", "Bluetooth microphone · system noise suppression skipped")
                        } else {
                            meterStatus = service.processingActive ? l("本地降噪已启用", "Noise suppression active")
                                : l("设备不支持降噪，已回退到普通录音", "Standard capture · noise suppression unavailable")
                        }
                    }
                    try await Task.sleep(for: .milliseconds(100))
                    meter = service.level
                }
            } catch { if !Task.isCancelled { self.error = L10n.error(error, model.language) } }
            service.cancel()
            if test === service { stopTest() }
        }
    }
    private var audio: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let ids = inputs.map(\.id)
                let offline = !values.microphone.isEmpty && !ids.contains(values.microphone)
                SettingsSelector(title: l("麦克风", "Microphone"), selection: prefs.microphone,
                                 choices: [""] + ids + (offline ? [values.microphone] : [])) { id in
                    id.isEmpty ? l("系统默认", "System default") :
                        inputs.first { $0.id == id }?.name ?? l("离线，回退为默认设备", "Offline · default fallback")
                }.disabled(test != nil)
                Button(l("刷新", "Refresh")) { inputs = VoiceAudio.inputs }
                Button(test == nil ? l("测试电平", "Test level") : l("停止", "Stop"), action: toggleTest)
            }
            if test != nil {
                ProgressView(value: meter)
                if !meterStatus.isEmpty { Text(meterStatus).settingsNote() }
            }
            if !error.isEmpty { Text(error).foregroundStyle(KMTheme.warning) }
            Toggle(l("本地降噪与人声检测", "Local noise suppression and voice detection"), isOn: Binding(
                get: { values.usesLocalVoiceProcessing },
                set: { model.voiceOptions.preferences.localVoiceProcessing = $0 }
            )).disabled(test != nil)
            Text(l("录音时抑制回声和背景噪声，整段无人声时不上传。蓝牙麦克风跳过系统降噪以加快启动，仍会检测人声。",
                   "Reduce echo and noise and skip uploads without speech. Bluetooth microphones skip system noise suppression for faster startup. Speech detection still runs.")).settingsNote()
            Toggle(l("语音输入提示音", "Voice input sounds"), isOn: prefs.sound)
            Text(l("开始、结束、取消和设备中断各有不同提示音。输入完成、识别失败和未识别到内容时也会提示。终端在发出粘贴操作时提示。",
                   "Distinct sounds for start, stop, cancellation, device interruption, insertion, transcription errors and no speech. In terminals, the insertion sound plays when paste is sent.")).settingsNote()
            Toggle(l("录音时暂停播放", "Pause playback while recording"), isOn: Binding(
                get: { values.pausesPlayback },
                set: { model.voiceOptions.preferences.pausePlayback = $0 }
            ))
            if values.pausesPlayback {
                Text(l("停止或取消后恢复播放。无法暂停的音源会尝试临时静音默认输出设备，播放进度仍会继续。",
                       "Resume when recording stops or is cancelled. If playback cannot be paused, Keymote tries to mute the default output temporarily. Playback continues while muted.")).settingsNote()
            } else {
                Toggle(l("录音时降低支持的输出设备音量", "Lower supported output volume during recording"), isOn: prefs.duck)
            }
        }.onDisappear { stopTest() }
    }
    private var quality: some View {
        let config = model.configuration.polishingCloudConfiguration
        let enhanced = values.enhanced[provider] ?? config.textModel
        let local = model.voiceOptions.usesLocalPolish
        let selectedName = local ? model.voiceOptions.localPolishingModel?.rawValue ?? "" :
            (values.quality == "enhanced" ? enhanced : config.textModel)
        let quick = !model.voiceOptions.ai || values.quality == "quick"
        return VStack(alignment: .leading, spacing: 10) {
            Text(l("质量", "Quality")).sectionHeading()
            SettingsTabs(title: l("质量", "Quality"), selection: prefs.quality, options: [
                ("quick", l("快速", "Quick")), ("standard", l("标准", "Standard")),
                ("enhanced", l("增强", "Enhanced")), ("auto", l("自动", "Automatic"))
            ])
            if ["enhanced", "auto"].contains(values.quality) {
                let title = l("增强模型", "Enhanced model")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: Binding(
                        get: { enhanced }, set: { model.voiceOptions.preferences.enhanced[provider] = $0 }),
                        choices: provider.modelChoices(.text, saved: config), filterable: provider == .openAI) {
                            config.modelLabel($0, kind: .text, language: model.language)
                        }
                }
            }
            if local {
                Text(l("普通听写固定使用本地模型，增强模型仅用于修改和翻译。","Dictation uses the local model. Enhanced cloud models apply to edits and translation.") + " " + selectedName).settingsNote()
            } else {
                Text(
                    l("听写预计 ", "Dictation requests ")
                        + (quick ? "1" : "2 · " + (selectedName.isEmpty ? l("未配置模型", "No model configured") : selectedName))
                        + l(
                            "，修改和翻译 2 次。自动档对 120 字以上听写、修改和翻译使用增强模型。",
                            " · Edit and translation use 2. Auto enhances dictation of 120+ characters, edits and translations."
                        )
                ).settingsNote()
            }
        }
    }
    private func allowlist(_ list: Binding<Set<String>>) -> some View {
        VStack(alignment: .leading) {
            ForEach(list.wrappedValue.sorted(), id: \.self) { id in
                HStack {
                    Text(id)
                    Spacer()
                    Button(l("移除", "Remove")) { list.wrappedValue.remove(id) }
                }
            }
            Button(l("允许应用…", "Allow app…")) {
                if let app = model.chooseProfileApplication(), WritingContext.detect(app.identifier) != .terminal {
                    list.wrappedValue.insert(app.identifier)
                }
            }
        }
    }
    private var learning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(l("本机纠错学习", "Local correction suggestions"), isOn: prefs.learn)
            Text(
                l(
                    "仅在本机观察已核验的听写片段，最长 30 秒。跳过密码框和终端。候选词保留 30 天，需人工确认。",
                    "Observe verified dictation locally for up to 30 seconds. Excludes secure fields and terminals. Review candidates within 30 days.")
            ).settingsNote()
            if values.learn {
                let title = l("学习范围", "Learning scope")
                SettingsRow(title: title) {
                    SettingsSelector(title: title, selection: Binding(
                        get: { values.learnAllApps != false },
                        set: { model.voiceOptions.preferences.learnAllApps = $0 }
                    ), choices: [true, false]) { $0 ? l("全部应用", "All apps") : l("指定应用", "Selected apps") }
                }
                if values.learnAllApps == false { allowlist(prefs.apps) }
            }
            KMTheme.line.frame(height: 1)
            Toggle(l("从确认保存的历史修订学习风格", "Suggest style from confirmed history revisions"), isOn: prefs.suggest)
            ForEach(values.preferences.keys.sorted(), id: \.self) { id in
                if let evidence = values.preferences[id] {
                    HStack {
                        Text(id + " ×\(evidence.samples)")
                        if let hint = evidence.suggestion, !hint.isEmpty {
                            Text(hint)
                            Button(evidence.pinned == nil ? l("固定", "Pin") : l("撤销", "Undo")) {
                                model.voiceOptions.preferences.preferences[id]?.pinned =
                                    evidence.pinned == nil ? hint : nil
                            }
                        }
                        Spacer()
                        Button(l("重置", "Reset")) { model.voiceOptions.preferences.preferences[id] = nil }
                    }
                }
            }
        }
    }
    private var stats: some View {
        let items = metrics.samples
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(l("本机统计与数据总览", "Local metrics and overview"), isOn: prefs.statistics)
                Spacer()
                Button(l("清空统计", "Clear metrics")) { confirmClear = true }
                    .confirmationDialog(l("清空累计统计和性能样本？", "Clear all usage and performance data?"),
                                        isPresented: $confirmClear, titleVisibility: .visible) {
                        Button(l("清空统计", "Clear metrics"), role: .destructive) { metrics.clear() }
                    }
            }
            Text(l("本机按日保存使用量、模型和耗时。开启历史记录时还统计应用分布。以下为最近 500 次性能样本。",
                   "Daily usage, models and timings stay on this Mac. App counts require history. Performance samples below cover the last 500 attempts.")).settingsNote()
            if !items.isEmpty {
                Text(
                    "\(items.count) · \(items.reduce(0) { $0+$1.recording }/1000)s · " + l("失败", "Failed")
                        + " \(items.filter(\.failed).count*100/items.count)%")
                Text(l("耗时 P50 / P95 毫秒 · 识别、整理、写入、总计", "P50 / P95 ms · ASR, AI, insertion, total")).settingsNote()
                ForEach(["field", "rex", "otty"], id: \.self) { group in
                    let subset = items.filter { $0.category == group }
                    Text(
                        (group == "field" ? l("输入框", "Text field") : group.capitalized) + "    "
                            + [\VoiceSample.asr, \.ai, \.write, \.total].map { VoiceMetrics.times(subset, $0) }.joined(
                                separator: "    ")
                    ).monospacedDigit()
                }
            }
            if metrics.reviewed > 0 {
                Text(
                    l("纠错采用率", "Correction acceptance")
                        + " \(metrics.approved*100/metrics.reviewed)% · \(metrics.approved) / \(metrics.reviewed)")
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            quality
            KMTheme.line.frame(height: 1)
            Text(l("录音", "Recording")).sectionHeading()
            audio
            KMTheme.line.frame(height: 1)
            shortcuts
            KMTheme.line.frame(height: 1)
            Text(l("纠正学习", "Correction learning")).sectionHeading()
            learning
            KMTheme.line.frame(height: 1)
            stats
        }
    }
}
