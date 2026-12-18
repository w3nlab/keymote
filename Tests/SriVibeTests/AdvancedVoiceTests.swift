import AVFoundation
import AppKit
import CryptoKit
import SriVibeCore
import SwiftUI
import Testing

@testable import SriVibe

@Test func localCorrectionRejectsSensitiveOrAmbiguousEdits() throws {
    let word = try #require(VoiceLearning.correction("我用 Key Mode。", "我用 Keymote。"))
    #expect(word.pending && word.cloud == false)
    #expect(word.aliases == "Key Mode" && word.term == "Keymote")
    #expect(VoiceLearning.correction("I use Key Mode today", "I use Keymote today")?.term == "Keymote")
    #expect(VoiceLearning.correction("Swift UI", "SwiftUI") != nil)
    for pair in [
        ("张三", "李四"), ("撤销", "删除"), ("明天", "后天"), ("100", "200"), ("💬", "😀"),
        ("https://Swift UI", "https://SwiftUI"), ("sk-12345 Key Mode", "sk-12345 Keymote"),
        ("a@b.com Swift UI", "a@b.com SwiftUI"), ("Swift UI 和 Key Mode", "SwiftUI 和 Keymote"),
    ] {
        #expect(VoiceLearning.correction(pair.0, pair.1) == nil)
    }
    #expect(VoiceLearning.correction(String(repeating: "😀", count: 256) + "Swift UI", "SwiftUI") == nil)
}

@Test func activeLearningAndCloudIsolation() throws {
    let spoken = VoiceLearning.spoken("标准词是 Keymote，常被识别为 Key Mode。")
    #expect(spoken.term == "Keymote" && spoken.aliases == "Key Mode")
    var cloud = DictionaryEntry()
    cloud.term = "SwiftUI"
    cloud.scope = "editor"
    var candidate = DictionaryEntry()
    candidate.term = "CANDIDATE"
    candidate.source = "candidate"
    var inactive = DictionaryEntry()
    inactive.term = "INACTIVE"
    inactive.enabled = false
    var settings = VoiceConfiguration()
    settings.words = [spoken, cloud, candidate, inactive]
    #expect(settings.snapshot("editor").terms == [cloud])
    #expect(settings.snapshot("other").terms.isEmpty)
    let request = TextProcessingRequest(
        mode: .dictate, transcript: "hello", targetLanguage: nil, selectedText: nil, style: .coding, subject: false,
        dictionary: settings.words)
    let data = try PromptBuilder.input(request)
    #expect(data.contains("SwiftUI"))
    for marker in ["Keymote", "Key Mode", "CANDIDATE", "INACTIVE", "editor", "scope", "updated"] {
        #expect(!data.contains(marker))
    }
    #expect(VoiceLearning.apply("用 Key Mode。", settings: settings) == "用 Keymote。")
    for line in [
        "Key Mode/path", "https://Key Mode", "Key Mode.swift", "aKey Mode", "Key Mode2", "用Key Mode继续", "Key Mode = 3",
    ] {
        #expect(VoiceLearning.apply(line, settings: settings) == line)
    }
    let preview = WordImport(
        "term,aliases\nKeymote,test\nSwiftUI,\"Swift UI,swift you\"\n,key\nOther,Swift UI\nbad,row,extra",
        existing: [spoken])
    #expect(preview.words.count == 1)
    #expect(preview.invalid == [2, 4, 5, 6])
}

@Test func vaultMigrationAndLostKeyNeverOverwrite() throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let key = SymmetricKey(size: .bits256)
    var vault = DictionaryVault(file: directory.appending(path: "words"), key: { key })
    var item = DictionaryEntry()
    item.term = "NEVER-PLAINTEXT"
    item.enabled = false
    #expect(try vault.load([item]) == [item])
    #expect(try vault.load([item]) == [item])
    #expect(try vault.load([]) == [item])
    let data = try Data(contentsOf: vault.file)
    #expect(data.range(of: Data(item.term.utf8)) == nil)
    vault.key = { SymmetricKey(size: .bits256) }
    #expect(throws: (any Error).self) { try vault.load([]) }
    #expect(try Data(contentsOf: vault.file) == data)
}

@Test @MainActor func historyVersionsAudioAndExpiry() throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let key = SymmetricKey(size: .bits256)
    let file = directory.appending(path: "test")
    let history = VoiceHistory(file: file, key: { key })
    let audio = Data("NEVER-PLAINTEXT".utf8)
    var entry = VoiceHistory.Entry(
        id: UUID(), date: .now, mode: .edit, language: nil, text: "final", raw: "edit instruction", audio: audio)
    #expect(entry.source == "final")
    history.add(entry)
    entry.previous = entry.text
    entry.text = "updated"
    history.replace(entry)
    #expect(try Data(contentsOf: file).range(of: audio) == nil)
    let reopened = VoiceHistory(file: file, key: { key })
    reopened.load()
    #expect(reopened.entries == [entry])
    reopened.add(
        .init(
            id: UUID(), date: Date(timeIntervalSinceNow: -8 * 86400), mode: .dictate, language: nil, text: "old",
            audio: audio))
    #expect(reopened.audioBytes == audio.count)
    reopened.preferences.days = 7
    reopened.trim()
    #expect(reopened.entries == [entry])
    reopened.remove(entry.id)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func contextAndAssistantBoundaries() throws {
    let context = try #require(
        VoicePolicy.context(String(repeating: "a。😀", count: 90), String(repeating: "😀", count: 100)))
    #expect(context["before"]?.utf16.count == 200 && context["after"]?.utf16.count == 80)
    #expect(VoicePolicy.number("1. 审核\n2. 回归\n") == 3)
    #expect(VoicePolicy.context("password: secret", "") == nil)
    #expect(VoicePolicy.echoes("原文出现一次，新内容", transcript: "新内容", context: ["before": "原文出现一次"]))
    #expect(VoicePolicy.assistant("解释这个错误", editableSelection: true))
    #expect(!VoicePolicy.assistant("改成周五", editableSelection: true))
    #expect(SearchProvider.url("secret", host: "www.google.com", api: false) == nil)
    #expect(SearchProvider.url("safe", host: "unsafe.invalid", api: false) == nil)
    let result = try SearchProvider.links(
        Data(#"["q",[],[],["javascript:evil","https://evil.net","https://en.wikipedia.org/wiki/Swift"]]"#.utf8),
        host: "en.wikipedia.org")
    #expect(result.count == 1)
    let rules = PromptBuilder.instructions(.dictate)
    #expect(rules.contains("先别改代码") && rules.contains("研发参加") && rules.contains("style=coding"))
}

@Test @MainActor func customShortcutsAndMetrics() {
    let monitor = GlobalVoiceShortcutMonitor()
    let flags = CGEventFlags([.maskControl, .maskAlternate])
    monitor.bindings = ["\(flags.rawValue).9": .translate]
    var events = [VoiceIntent]()
    monitor.send = { events.append($0) }
    #expect(monitor.consume(.keyDown, code: 9, flags: flags))
    #expect(monitor.consume(.keyDown, code: 9, flags: flags, repeating: true))
    #expect(monitor.consume(.keyUp, code: 9, flags: []))
    #expect(events == [.start(.translate)])
    #expect(VoiceMetrics.times((1...100).map { VoiceSample(asr: $0) }, \.asr) == "50 / 95")
    let observer = CorrectionObserver()
    for _ in 0..<100 { observer.stop() }
}

@Test func microphoneSamplesProduceValidWAVAndRejectDeviceChanges() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
    buffer.frameLength = 512
    let channel = try #require(buffer.floatChannelData?[0])
    for i in 0..<512 { channel[i] = i == 0 ? -1 : 0.25 }
    let sink = try AudioCaptureSink(format: format)
    sink.append(buffer)
    sink.append(buffer)
    let wav = try sink.close()
    #expect(wav.count == 44 + 2048)
    #expect(wav[44..<1068] == wav[1068...])
    #expect(wav[44] == 1 && wav[45] == 128)
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: file) }
    try wav.write(to: file)
    let decoded = try AVAudioFile(forReading: file)
    #expect(decoded.length == 1024 && decoded.fileFormat.sampleRate == 48000 && decoded.fileFormat.channelCount == 1)
    let changed = try AudioCaptureSink(format: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!)
    changed.append(buffer)
    #expect(throws: VoiceTranscriptionError.deviceChanged) { try changed.close() }
}

@Test @MainActor func migrationRelaunchReviewAndSettingsLayout() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let dir = URL.temporaryDirectory.appending(path: suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let key = SymmetricKey(size: .bits256)
    let vault = DictionaryVault(file: dir.appending(path: "dictionary"), key: { key })
    let history = VoiceHistory(file: dir.appending(path: "history"), key: { key })
    var config = AppConfiguration()
    var settings = VoiceConfiguration()
    var word = DictionaryEntry()
    word.term = "NOT-IN-PREFERENCES"
    settings.words = [word]
    settings.saveHistory = false
    settings.preferences.apps.insert("com.apple.TextEdit")
    settings.preferences.learn = true
    config.smartVoice = settings
    ConfigurationStore(defaults: defaults).save(config)
    let model = AppModel(defaults: defaults, vault: vault, history: history)
    defer { model.stop() }
    #expect(model.voiceOptions.terms == [word])
    let saved = try #require(defaults.data(forKey: "Keymote.configuration.v1"))
    #expect(saved.range(of: Data(word.term.utf8)) == nil)
    var candidate = try #require(VoiceLearning.correction("Key Mode", "Keymote"))
    candidate.scope = "com.apple.TextEdit"
    model.propose(candidate)
    model.propose(candidate)
    #expect(model.voiceOptions.words.last?.hits == 2)
    #expect(model.voiceOptions.terms == [word])
    model.reject(candidate)
    model.propose(candidate)
    #expect(model.voiceOptions.words == [word])
    model.clearLearning()
    model.propose(candidate)
    model.saveWord(candidate)
    #expect(model.voiceOptions.words.first?.source == "learned")
    let reopened = AppModel(defaults: defaults, vault: vault, history: history)
    defer { reopened.stop() }
    #expect(reopened.voiceOptions.words == model.voiceOptions.words)
    #expect(reopened.voiceOptions.snapshot("com.apple.TextEdit").terms == [word])
    #expect(
        VoiceLearning.apply("Key Mode", settings: reopened.voiceOptions.snapshot("com.apple.TextEdit")) == "Keymote")
    #expect(VoiceLearning.apply("Key Mode", settings: reopened.voiceOptions.snapshot("other")) == "Key Mode")
    reopened.clearLearning()
    #expect(try vault.read() == [word])
    let views = [
        AnyView(AdvancedSettings(model: reopened, metrics: reopened.metrics)),
        AnyView(VocabularyView(model: reopened)),
        AnyView(AssistantView(model: reopened)),
        AnyView(VoiceHistoryView(model: reopened, history: history, chinese: true)),
        AnyView(
            HistoryDetail(
                model: reopened, history: history,
                item: .init(id: UUID(), date: .now, mode: .dictate, language: nil, text: "测试"))),
        AnyView(WordEditor(model: reopened, item: word)),
    ]
    for view in views {
        let host = NSHostingView(rootView: view.frame(width: 700))
        let size = host.fittingSize
        #expect(size.width == 700 && size.height > 50)
    }
}
