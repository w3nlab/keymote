import SriVibeCore
import SwiftUI
import UniformTypeIdentifiers

struct WordEditor: View {
    @ObservedObject var model: AppModel
    @State var item: DictionaryEntry
    @Environment(\.dismiss) private var dismiss
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var clean: DictionaryEntry {
        var word = item
        word.term = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
        return word
    }
    private var conflict: Bool {
        VoiceLearning.conflict(
            clean,
            in: model.voiceOptions.words.filter {
                $0.pending || $0.term != clean.term || $0.scope != clean.scope
            })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l("确认词条", "Review term")).panelTitleStyle()
            TextField(l("标准拼写", "Spelling"), text: $item.term).settingsField()
            TextField(l("误识别别名，用逗号分隔", "Aliases separated by commas"), text: $item.aliases).settingsField()
            HStack {
                Text(item.scope ?? l("全部应用", "All apps")).foregroundStyle(.secondary)
                Button(l("选择应用", "Choose app")) {
                    if let app = model.chooseProfileApplication() { item.scope = app.identifier }
                }
                if item.scope != nil { Button(l("全部", "All")) { item.scope = nil } }
            }
            Toggle(
                l("允许识别与文本服务使用", "Allow cloud transcription and text services"),
                isOn: Binding(get: { item.cloud != false }, set: { item.cloud = $0 }))
            Text(
                l(
                    "相同范围内的同名词条将合并别名，并保留原来的云端授权。",
                    "Matching terms merge aliases and keep their existing cloud permission.")
            ).settingsNote()
            if conflict && !clean.term.isEmpty {
                Text(l("词条或别名存在冲突", "Conflicting term or alias")).foregroundStyle(KMTheme.warning)
            }
            if model.dictionaryError {
                Text(l("词典读写失败，请检查钥匙串和磁盘。", "Check Keychain and disk access.")).foregroundStyle(KMTheme.warning)
            }
            HStack {
                Spacer()
                Button(l("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("确认保存", "Save")) {
                    model.saveWord(clean)
                    if !model.dictionaryError { dismiss() }
                }.buttonStyle(SettingsAction(kind: .primary)).disabled(conflict).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 460).settingsControls()
    }
}

struct WordImport {
    var words = [DictionaryEntry]()
    var invalid = [Int]()
    init(_ text: String, existing: [DictionaryEntry]) {
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            var columns = [""]
            var quoted = false
            for c in line {
                if c == "\"" {
                    quoted.toggle()
                } else if c == "," && !quoted {
                    columns.append("")
                } else {
                    columns[columns.count - 1].append(c)
                }
            }
            if i == 0 && ["term", "标准词"].contains(columns[0]) { continue }
            var item = DictionaryEntry()
            item.term = columns[0].trimmingCharacters(in: .whitespacesAndNewlines)
            item.aliases = columns.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            item.cloud = false
            item.source = "manual"
            if quoted || columns.count > 2 || item.term.count > 100 || item.aliases.count > 500
                || VoiceLearning.conflict(item, in: existing + words)
            {
                invalid.append(i + 1)
            } else {
                words.append(item)
            }
        }
    }
}

struct VocabularyView: View {
    @ObservedObject var model: AppModel
    @State private var edit: DictionaryEntry?
    @State private var query = ""
    @State private var filter = 0
    @State private var recording: VoiceTranscriptionService?
    @State private var task: Task<Void, Never>?
    @State private var busy = false
    @State private var error = ""
    @State private var preview: WordImport?
    @State private var batch = Set<UUID>()
    @State private var clearing = false
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var entries: [DictionaryEntry] {
        model.voiceOptions.words.filter {
            (query.isEmpty || ($0.term + " " + $0.aliases).localizedCaseInsensitiveContains(query))
                && (filter == 0 || (filter == 1 && $0.pending) || (filter == 2 && !$0.pending && $0.source != "learned")
                    || (filter == 3 && $0.source == "learned"))
        }
    }
    private func record() {
        error = ""
        var config = model.configuration
        config.smartVoice?.words = []
        let service = recording ?? VoiceTranscriptionService(config)
        let finishing = recording != nil
        busy = true
        task = Task {
            defer { busy = false }
            do {
                if finishing {
                    let result = try await service.finish()
                    try Task.checkCancellation()
                    edit = VoiceLearning.spoken(result.text)
                    recording = nil
                } else {
                    try await service.start()
                    try Task.checkCancellation()
                    recording = service
                }
            } catch {
                service.cancel()
                recording = nil
                self.error = L10n.error(error, model.language)
            }
        }
    }
    private func loadCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.utf8.count <= 65536 else {
            error = l("请选择 64 KB 以内的 UTF-8 CSV", "Choose UTF-8 CSV up to 64 KB")
            return
        }
        preview = WordImport(text.replacingOccurrences(of: "\r\n", with: "\n"), existing: model.voiceOptions.words)
    }
    private func batchEnable(_ enable: Bool) {
        model.voiceOptions.words = model.voiceOptions.words.map {
            var item = $0
            if batch.contains(item.id) { item.enabled = enable }
            return item
        }
        batch.removeAll()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(l("使用个人词典", "Use dictionary"), isOn: $model.voiceOptions.dictionary)
            if model.dictionaryError {
                Text(l("词典无法读写，原始数据保留。检查钥匙串和磁盘后重启。", "Dictionary unavailable. Check Keychain and disk, then restart."))
                    .foregroundStyle(KMTheme.warning)
            }
            HStack {
                Button(l("添加词条", "New term")) {
                    var item = DictionaryEntry()
                    item.cloud = false
                    edit = item
                }
                Button(recording == nil ? l("语音添加", "Dictate term") : l("结束并转写", "Finish"), action: record).disabled(
                    busy)
                if recording != nil {
                    Button(l("取消", "Cancel")) {
                        task?.cancel()
                        recording?.cancel()
                        recording = nil
                    }
                }
                Button(l("导入 CSV", "Import CSV"), action: loadCSV)
                Spacer()
                Button(l("清空学习…", "Clear learned…")) { clearing = true }
            }
            Text(
                l(
                    "示例  标准词是 Keymote，常被识别为 Key Mode。仅将录音发送到识别服务。",
                    "Say the term followed by ‘alias’ and its misrecognition. Audio goes to transcription only.")
            ).settingsNote()
            if !error.isEmpty { Text(error).foregroundStyle(KMTheme.warning) }
            if let preview {
                Text(l("预览 · 标准词,别名 · 仅本机", "Preview · term,aliases · local only"))
                Text(
                    l("空词、格式错误或冲突行", "Invalid or conflicting rows") + "  "
                        + preview.invalid.map(String.init).joined(separator: ", "))
                ForEach(preview.words) { item in Text(item.term + " ← " + item.aliases) }
                HStack {
                    Button(l("取消", "Cancel")) { self.preview = nil }
                    Button(l("导入有效项", "Import valid") + " (\(preview.words.count))") {
                        var words = model.voiceOptions.words
                        for word in preview.words where !VoiceLearning.conflict(word, in: words) { words.append(word) }
                        model.voiceOptions.words = words
                        self.preview = nil
                    }
                }
            }
            SettingsTabs(title: l("词条筛选", "Filter terms"), selection: $filter, options: [
                (0, l("全部", "All")), (1, l("待确认", "Pending")),
                (2, l("手动", "Manual")), (3, l("自动学习", "Learned"))
            ])
            HStack {
                SettingsSearch(title: l("搜索词条", "Search"), query: $query, clearLabel: l("清空搜索", "Clear search"))
                Button(l("全选", "All")) { batch = Set(entries.map(\.id)) }
                if !batch.isEmpty {
                    Button(l("启用", "Enable")) { batchEnable(true) }
                    Button(l("停用", "Disable")) { batchEnable(false) }
                    Button(l("取消", "Cancel")) { batch.removeAll() }
                }
            }
            if entries.isEmpty {
                Label(query.isEmpty && filter == 0 ? l("暂无词条", "No terms yet") : l("没有匹配的词条", "No matching terms"),
                      systemImage: "text.book.closed").settingsNote().notice()
            }
            ForEach(entries) { word in
                HStack {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { batch.contains(word.id) },
                            set: { if $0 { batch.insert(word.id) } else { batch.remove(word.id) } })
                    ).labelsHidden()
                    VStack(alignment: .leading) {
                        Text(word.term + "   " + word.aliases)
                        Text(
                            (word.scope ?? "*") + " · "
                                + (word.pending
                                    ? l("待确认", "Pending") + " ×\(word.hits ?? 1)"
                                    : !word.enabled
                                        ? l("停用", "Off") : word.cloud == false ? l("本机", "Local") : l("云端", "Cloud"))
                        ).settingsNote()
                    }
                    Spacer()
                    Button(word.pending ? l("审核", "Review") : l("编辑", "Edit")) { edit = word }
                    Button(word.pending ? l("拒绝", "Reject") : l("删除", "Delete"), role: .destructive) {
                        if word.pending {
                            model.reject(word)
                        } else {
                            model.voiceOptions.words.removeAll { $0.id == word.id }
                        }
                    }
                }
            }
        }.sheet(item: $edit) { WordEditor(model: model, item: $0) }
            .onAppear { model.pruneCandidates() }
            .onDisappear {
                task?.cancel()
                recording?.cancel()
            }
            .alert(l("删除候选、自动学习词条与拒绝记录？", "Remove candidates, learned terms and exclusions?"), isPresented: $clearing) {
                Button(l("清空", "Clear"), role: .destructive) { model.clearLearning() }
                Button(l("取消", "Cancel"), role: .cancel) {}
            }
    }
}
