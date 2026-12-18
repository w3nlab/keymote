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
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var failed = false
    private let file: URL
    private let key: () throws -> SymmetricKey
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
        save([entry] + entries.filter { $0.id != entry.id }.prefix(99))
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
    @ObservedObject var history: VoiceHistory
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
        case .edit: l("选区修改", "Edit")
        }
    }

    private var days: [Date] {
        Set(history.entries.map { Calendar.current.startOfDay(for: $0.date) }).sorted(by: >)
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return l("今天", "Today") }
        if Calendar.current.isDateInYesterday(day) { return l("昨天", "Yesterday") }
        return day.formatted(date: .abbreviated, time: .omitted)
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
        VStack(spacing: 14) {
            HStack {
                Text(l("语音历史记录", "Voice history")).font(.title2.bold())
                Spacer()
                Button(l("清空…", "Clear all…"), role: .destructive) { clearing = true }
                    .disabled(history.entries.isEmpty && !history.failed)
                Button(l("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label(l("最近 100 条文本加密保存在本机，不保存录音。", "Up to 100 results are encrypted on this Mac. Audio is never stored."), systemImage: "lock")
                .settingsNote().notice()
            if history.failed {
                Text(l("无法读写历史记录，请检查钥匙串和磁盘权限。", "Cannot read or save history. Check Keychain and disk access."))
                    .foregroundStyle(.orange)
            }
            if copyFailed { Text(l("复制失败，请重试", "Copy failed. Try again.")).foregroundStyle(.orange) }
            if history.entries.isEmpty {
                ContentUnavailableView(l("暂无记录", "No history"), systemImage: "clock")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(days, id: \.self) { day in
                            Text(dayTitle(day)).font(.headline).padding(.top, 5)
                            Divider()
                            ForEach(history.entries.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }) { item in
                                entry(item)
                            }
                        }
                    }.padding(.trailing, 10)
                }
            }
        }
        .padding(24).frame(width: 660, height: 510).settingsControls()
        .onAppear { history.load() }
        .alert(l("清空全部语音历史记录？", "Clear all voice history?"), isPresented: $clearing) {
            Button(l("取消", "Cancel"), role: .cancel) {}
            Button(l("清空", "Clear"), role: .destructive) { history.clear() }
        }
    }
}
