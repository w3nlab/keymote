import AppKit
import CryptoKit
import SriVibeCore
import SwiftUI

@MainActor
final class VoiceHistory: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let date: Date
        let mode: VoiceMode
        let language: String?
        var text: String
        var version: Int?
        var raw: String?
        var app: String?
        var scene: WritingContext?
        var models: String?
        var format: VoiceFormatting?
        var delivery: String?
        var previous: String?
        var audio: Data?
        var feedback: Bool?
        var recognitionMS: Int?
        var polishingMS: Int?
        var previousModels: String?
        var previousPolishingMS: Int?
        var source: String { mode == .dictate ? raw ?? text : text }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var audioSkipped = false
    @Published private(set) var failed = false
    private let file: URL
    private let key: () throws -> SymmetricKey
    var preferences = AdvancedVoice()
    var audioBytes: Int { entries.reduce(0) { $0 + ($1.audio?.count ?? 0) } }
    func trim() {
        load()
        guard loaded else { return }
        let next = limited(entries)
        if entries != next { save(next) }
    }
    private func limited(_ items: [Entry]) -> [Entry] {
        var bytes = 0
        return items.filter { preferences.days == 0 || $0.date.timeIntervalSinceNow > -Double(preferences.days)*86400 }
            .prefix(max(1,preferences.limit)).map { item in
                var entry = item
                if let data = entry.audio {
                    if bytes + data.count > 16_777_216 || entry.date.timeIntervalSinceNow < -7*86400 { entry.audio = nil }
                    else { bytes += data.count }
                }
                return entry
            }
    }
    func replace(_ item: Entry) {
        guard let index = entries.firstIndex(where: { $0.id == item.id }) else { return }
        var next = entries
        next[index] = item
        save(limited(next))
    }
    private var loaded = false

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Keymote/VoiceHistory.enc"),
         key: @escaping () throws -> SymmetricKey = {
             try InstallationKeyStore(account: "voice-history-key").symmetricKey()
         }) {
        self.file = file
        self.key = key
    }

    func load() {
        guard !loaded else { return }
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
                let plain = try AES.GCM.open(box, using: key())
                entries = try JSONDecoder().decode([Entry].self, from: plain)
            }
            loaded = true
            failed = false
        } catch { failed = true }
    }

    func add(_ entry: Entry) {
        load()
        guard loaded, !entry.text.isEmpty else { return }
        let next = limited([entry] + entries.filter { $0.id != entry.id })
        audioSkipped = entry.audio != nil && next.first?.audio == nil
        save(next)
    }

    func remove(_ id: UUID) {
        guard loaded else { return }
        save(entries.filter { $0.id != id })
    }

    func clear() { save([]) }

    private func save(_ next: [Entry]) {
        do {
            if next.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
            } else {
                let box = try AES.GCM.seal(JSONEncoder().encode(next), using: key())
                guard let data = box.combined else { throw SecretStoreError.encryptionFailed }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            entries = next
            loaded = true
            failed = false
        } catch { failed = true }
    }

    static func copy(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }
}

struct VoiceHistoryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: VoiceHistory
    @State private var detail: VoiceHistory.Entry?
    @State private var query = ""
    @State private var mode = ""
    @State private var day = Date()
    @State private var byDay = false
    private var filtered: [VoiceHistory.Entry] {
        history.entries.filter { item in
            (mode.isEmpty || item.mode.rawValue == mode) &&
            (!byDay || Calendar.current.isDate(day,inSameDayAs:item.date)) &&
            (query.isEmpty || (item.text + (item.raw ?? "")).localizedCaseInsensitiveContains(query))
        }
    }
    let chinese: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var clearing = false
    @State private var copied: UUID?
    @State private var copyFailed = false

    private func l(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private func title(_ item: VoiceHistory.Entry) -> String {
        switch item.mode {
        case .dictate: l("听写", "Dictation")
        case .translate: l("翻译", "Translation") + " · " + (item.language ?? "")
        case .code: l("代码输入", "Code input")
        case .edit: l("选区修改", "Edit")
        }
    }

    private var days: [Date] {
        Set(filtered.map { Calendar.current.startOfDay(for: $0.date) }).sorted(by: >)
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return l("今天", "Today") }
        if Calendar.current.isDateInYesterday(day) { return l("昨天", "Yesterday") }
        return day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(model.language.locale))
    }

    private func entry(_ item: VoiceHistory.Entry) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(title(item)).settingsNote()
                Text(item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack(spacing: 4) {
                Button(l("详情","Details")) { detail = item }.buttonStyle(SettingsAction(kind: .text))
                Button {
                    copyFailed = !VoiceHistory.copy(item.text)
                    copied = copyFailed ? nil : item.id
                } label: { Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc") }
                .help(l("复制", "Copy")).accessibilityLabel(l("复制", "Copy"))
                Button(role: .destructive) { history.remove(item.id) } label: { Image(systemName: "trash") }
                    .help(l("删除", "Delete")).accessibilityLabel(l("删除", "Delete"))
            }.buttonStyle(SettingsAction(kind: .icon))
        }
    }

    var body: some View {
        SettingsSheet(l("语音历史记录", "Voice history"), actions: {
            Button(l("清空…", "Clear all…"), role: .destructive) { clearing = true }
                .disabled(history.entries.isEmpty && !history.failed)
            Button(l("完成", "Done")) { dismiss() }.buttonStyle(SettingsAction(kind: .primary)).keyboardShortcut(.cancelAction)
        }) {
            SettingsFilterBar(title: l("搜索", "Search"), query: $query, clearLabel: l("清空搜索", "Clear search")) {
                SettingsSelector(title: l("模式", "Mode"), selection: $mode,
                                 choices: ["", "dictate", "translate", "edit", "code"]) { value in
                    switch value {
                    case "dictate": l("听写", "Dictation")
                    case "translate": l("翻译", "Translation")
                    case "code": l("代码输入", "Code input")
                    case "edit": l("修改", "Edit")
                    default: l("全部", "All")
                    }
                }.fixedSize()
                Toggle(l("日期","Date"),isOn:$byDay)
                if byDay { DatePicker("",selection:$day,displayedComponents:.date).labelsHidden() }
            }
            Text(l("本机加密 · 录音占用 ","Local encrypted audio · ") + ByteCountFormatter.string(fromByteCount:Int64(history.audioBytes), countStyle:.file)).settingsNote()
            if history.failed {
                Text(l("无法读写历史记录，请检查钥匙串和磁盘权限。", "Cannot read or save history. Check Keychain and disk access."))
                    .foregroundStyle(KMTheme.warning)
            }
            if history.audioSkipped { Text(l("最近一次录音超过空间上限，仅保存文字。","Latest recording exceeded the storage limit. Text only.")).foregroundStyle(KMTheme.warning) }
            if copyFailed { Text(l("复制失败，请重试", "Copy failed. Try again.")).foregroundStyle(KMTheme.warning) }
            if history.entries.isEmpty {
                SettingsEmptyState(l("暂无记录", "No history"), symbol: "clock").frame(maxHeight: .infinity)
            } else if filtered.isEmpty {
                SettingsEmptyState(l("没有匹配的记录", "No matching records"), symbol: "magnifyingglass")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(days, id: \.self) { day in
                            Text(dayTitle(day)).sectionHeading().padding(.top, 5)
                            KMTheme.line.frame(height: 1)
                            ForEach(filtered.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }) { item in
                                entry(item)
                            }
                        }
                    }.padding(.trailing, 10)
                }
            }
        }
        .frame(width: 660, height: 510)
        .onAppear { history.trim() }
        .sheet(item:$detail) { HistoryDetail(model:model,history:history,item:$0) }
        .alert(l("清空全部语音历史记录？", "Clear all voice history?"), isPresented: $clearing) {
            Button(l("取消", "Cancel"), role: .cancel) {}
            Button(l("仅清空历史", "Clear history only"), role: .destructive) { history.clear() }
            Button(l("清空历史和统计", "Clear history and metrics"), role: .destructive) {
                history.clear()
                model.metrics.clear()
            }
        }
    }
}
