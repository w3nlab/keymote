import KeymoteDownloads
import SwiftUI
import KeymoteASR
import SriVibeCore

extension AppModel {
    func useLanguage(_ item: LanguageModel) {
        var value = voiceOptions
        value.polishingSource = .local
        value.localPolishingModel = item
        value.ai = true
        if value.preferences.quality == "quick" { value.preferences.quality = "auto" }
        voiceOptions = value
    }

    func useAssistantLanguage(_ item: LanguageModel) {
        var value = voiceOptions
        value.assistantSource = .local
        value.localAssistantModel = item
        voiceOptions = value
    }
}

struct LanguageModelsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var downloads = LanguageDownloads.shared
    @ObservedObject private var queue = DownloadQueue.shared
    @ObservedObject private var runtime = LanguageRuntime.shared
    @State private var pending: LanguageModel?
    @State private var deleting = false
    @State private var test: LanguageModel?
    @State private var testing = false
    private let store = LanguageModelStore.shared
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private func size(_ n: Int64) -> String { n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    var body: some View {
        SettingsSection(title: l("内容处理模型","Text processing models"), symbol: "text.bubble") {
            HStack {
                Text("\(downloads.installed.count) / \(LanguageModel.allCases.count) · " + size(downloads.installed.reduce(0) { $0 + $1.file.size }))
                Spacer()
                Button(l("打开目录","Show folder")) {
                    do {
                        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(store.root)
                    } catch { downloads.message = error.localizedDescription }
                }
                Button(l("对比测试","Compare")) { test = nil; testing = true }
            }
            Text(l("可用于听写整理和助手。下载后可离线运行，在语音输入中分别选择模型。",
                   "For polishing and the assistant. Works offline after download. Select each model separately in Voice.")).settingsNote()
            if !LanguageRuntime.available {
                Text(l("需要 Apple Silicon 版完整应用。","Requires packaged Apple Silicon app.")).foregroundStyle(KMTheme.warning)
            }
            ForEach(LanguageModel.allCases) { item in
                KMTheme.line.frame(height: 1)
                row(item)
            }
            if !downloads.message.isEmpty { SettingsNotice(text: downloads.message, tone: .warning) }
        }
        .sheet(isPresented: $testing) { TextModelTestView(model: model, initial: test) }
        .alert(deleting ? l("删除内容处理模型？","Delete text model?") : l("下载内容处理模型？","Download text model?"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            if deleting {
                Button(l("删除","Delete"), role: .destructive) {
                    downloads.remove(item)
                    if !downloads.installed.contains(item), model.voiceOptions.localAssistantModel == item {
                        model.voiceOptions.localAssistantModel = nil
                    }
                    if !downloads.installed.contains(item), model.voiceOptions.localPolishingModel == item {
                        model.voiceOptions.localPolishingModel = nil
                    }
                }
            } else {
                Button(l("下载","Download")) { downloads.start(item) }
            }
            Button(l("取消","Cancel"), role: .cancel) {}
        } message: { item in
            let free = (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
            Text(item.rawValue + " · " + size(item.file.size) + "\n" + (deleting
                 ? l("不会切换到云端。删除当前模型后请重新选择。","No cloud fallback. Reselect a model if needed.")
                 : "Hugging Face · \(item.repository)\n" + l("可用空间 ","Available ") + size(free)))
        }
    }

    private func recommendation(_ item: LanguageModel) -> String {
        switch item {
        case .qwen8: l("推荐 · 建议 16 GB 内存","Recommended · 16 GB RAM")
        case .qwen14: l("建议 24 GB 内存","24 GB RAM")
        case .gemma4: l("建议 16 GB 内存","16 GB RAM")
        }
    }

    private func row(_ item: LanguageModel) -> some View {
        let installed = downloads.installed.contains(item)
        let partial = store.downloaded(item)
        let selected = model.voiceOptions.usesLocalPolish && model.voiceOptions.localPolishingModel == item
        let assistant = model.voiceOptions.usesLocalAssistant && model.voiceOptions.localAssistantModel == item
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.rawValue).font(KMTheme.heading).help(String(item.revision.prefix(8)))
                if installed {
                    SettingsBadge(title: selected ? l("整理", "Polishing") : l("已安装", "Installed"), tone: .success)
                }
                if installed && assistant {
                    SettingsBadge(title: l("助手", "Assistant"), tone: .info)
                }
                if runtime.loaded == item { Text(runtime.device) }
                Spacer()
                Text(size(item.file.size))
            }
            Text(recommendation(item) + " · Q4_K_M · GGUF").settingsNote()
            if let progress = queue.current, progress.id == item.downloadID {
                ModelTransferView(progress: progress, chinese: model.language == .chinese,
                                  pause: { downloads.cancel(item, keep: true) }, cancel: { downloads.cancel(item) })
            } else if queue.queued.contains(item.downloadID) {
                Button(l("排队中 · 取消","Queued · Cancel")) { downloads.cancel(item) }
            } else {
                HStack {
                    if installed {
                        Button(l("测试","Test")) { test = item; testing = true }
                        if !selected { Button(l("用于整理","Use for polishing")) { model.useLanguage(item) } }
                        if !assistant { Button(l("用于助手","Use for assistant")) { model.useAssistantLanguage(item) } }
                        Button(l("删除","Delete"), role: .destructive) { deleting = true; pending = item }.disabled(runtime.busy)
                    }
                    if partial > 0 {
                        Button(l("继续 ","Resume ") + size(partial)) { downloads.start(item) }
                        Button(l("取消","Cancel")) { downloads.cancel(item) }
                    } else if !installed {
                        Button(store.updateAvailable(item) ? l("更新","Update") : l("下载","Download")) { deleting = false; pending = item }.disabled(!LanguageRuntime.available)
                    }
                    Spacer()
                    Menu(l("管理","Manage")) {
                        Button(l("导入…","Import…")) {
                            let panel = NSOpenPanel()
                            panel.message = item.file.name
                            if panel.runModal() == .OK, let url = panel.url { downloads.start(item, source: url) }
                        }
                        if installed {
                            Button(l("重新下载","Reinstall")) { deleting = false; pending = item }
                        }
                        Link(l("模型来源","Source"), destination: item.source)
                        Link("Apache 2.0", destination: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
                    }.fixedSize()
                }
            }
        }.padding(.vertical, 4)
    }
}
