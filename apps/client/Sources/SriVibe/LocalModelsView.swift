import KeymoteDownloads
import SwiftUI
import KeymoteASR
import SriVibeCore

struct LocalModelsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var queue = DownloadQueue.shared
    @ObservedObject private var manager = LocalModelManager.shared
    @State private var deletion: ASRModel?
    @State private var selection = Set<ASRModel>()
    @State private var testing = false
    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }
    private var current: ASRModel? {
        let config = model.configuration.recognition
        return config.local ? config.model : nil
    }

    var body: some View {
        SettingsSection(title:l("语音识别模型","Speech recognition models"),symbol:"waveform") {
            HStack {
                let size = manager.installed.reduce(Int64(0)) { $0 + $1.size }
                Text("\(manager.installed.count) / \(ASRModel.allCases.count)  ·  " + ByteCountFormatter.string(fromByteCount:size,countStyle:.file))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(l("打开目录","Show folder")) {
                    do {
                        let url = ModelStore.shared.root
                        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
                        NSWorkspace.shared.open(url)
                    } catch { manager.error = error.localizedDescription }
                }
                Button(l("对比测试","Compare")) {
                    selection = manager.installed
                    testing = true
                }.disabled(manager.installed.isEmpty)
            }
            Text(l("模型按需下载，试用不会切换日常识别服务。选择「使用」后录音留在本机，内容整理来源单独设置。",
                   "Download models on demand. Testing leaves your provider unchanged. Use keeps audio local. Select polishing separately.")).settingsNote()
            ForEach(ASRModel.allCases) { item in
                KMTheme.line.frame(height: 1)
                row(item)
            }
            if let error = manager.error {
                Text(error).foregroundStyle(KMTheme.danger).textSelection(.enabled)
            }
        }
        .sheet(isPresented:$testing) {
            ModelTestView(model:model,selection:selection)
        }
        .alert(l("删除本地模型？","Delete local model?"), isPresented: Binding(
            get:{ deletion != nil },set:{ if !$0 { deletion = nil } }), presenting: deletion) { item in
            Button(l("删除","Delete"),role:.destructive) { manager.remove(item, app: model) }
            Button(l("取消","Cancel"),role:.cancel) {}
        } message: { Text(deletionMessage($0)) }
    }

    private func deletionMessage(_ item: ASRModel) -> String {
        let size = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        let detail = item.title + " · " + size + "\n" + l("删除后可重新下载，历史记录不受影响。", "You can download it again. History will be kept.")
        guard current == item else { return detail }
        if let next = manager.replacement(for: item) {
            return detail + "\n" + l("删除后将使用 ", "Recognition will switch to ") + next.title
        }
        return detail + "\n" + l("本地识别将暂停，直到安装并选用模型。不会自动切换到云端。",
                                  "Local recognition will pause until you install and select a model. No automatic switch to cloud.")
    }

    private func deleteButton(_ item: ASRModel) -> some View {
        Button(role: .destructive) { deletion = item } label: {
            Label(l("删除", "Delete"), systemImage: "trash")
        }
        .accessibilityLabel(l("删除 ", "Delete ") + item.title)
        .disabled(queue.current?.id == item.downloadID)
    }

    private func note(_ item: ASRModel) -> String {
        switch item {
        case .q5: l("推荐 · 高精度 · 多语言","Recommended · Accuracy · Multilingual")
        case .q4: l("均衡 · 多语言","Balanced · Multilingual")
        case .sense: l("极速 · 中英粤日韩","Fast · ZH / EN / YUE / JA / KO")
        case .tiny: l("轻量 · 中文简体输出","Compact · Chinese, simplified output")
        }
    }

    private func row(_ item: ASRModel) -> some View {
        let installed = manager.installed.contains(item)
        let available = RuntimeManager.available(item)
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(item.title).font(KMTheme.heading)
                if current == item && installed {
                    Label(model.localDevice ?? l("已选用","Selected"),systemImage:"checkmark.circle.fill")
                        .foregroundStyle(KMTheme.positiveText).lineLimit(1)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount:item.size,countStyle:.file)).monospacedDigit()
            }
            Text(note(item) + (item.supportsMetal ? " · Metal / CPU" : " · CPU")).settingsNote()
            if !available {
                if installed { deleteButton(item) }
                Text(l("本地引擎需要 Apple Silicon 版完整应用。","Requires the packaged Apple Silicon app.")).foregroundStyle(KMTheme.warning)
            } else if let progress = queue.current, progress.id == item.downloadID {
                ModelTransferView(progress: progress, chinese: model.language == .chinese,
                                  pause: { manager.cancel(item, keep: true) }, cancel: { manager.cancel(item) })
            } else if queue.queued.contains(item.downloadID) {
                Button(l("排队中 · 取消","Queued · Cancel")) { manager.cancel(item) }
            } else if item.downloads.contains(where: { $0.received > 0 }) {
                HStack {
                    Button(l("继续","Resume")) { manager.install(item, app: model) }
                    Button(l("取消","Cancel")) { manager.cancel(item) }
                }
            } else {
                HStack {
                    if installed {
                        Button(l("试用","Test")) { selection = [item]; testing = true }
                        if current != item {
                            Button(l("使用","Use")) { model.useLocalModel(item) }
                                .buttonStyle(SettingsAction(kind: .primary))
                        }
                    } else {
                        Button(l("下载","Download")) { manager.install(item,app:model) }
                    }
                    Spacer()
                    if installed { deleteButton(item) }
                    Menu(l("管理","Manage")) {
                        Button(l("导入…","Import…")) { importModel(item) }
                        if installed {
                            Button(l("重新下载","Reinstall")) { manager.install(item,app:model) }
                        }
                        Link(l("模型来源","Source"),destination: source(item))
                    }.fixedSize()
                }
            }
        }.padding(.vertical,4)
    }

    private func source(_ item: ASRModel) -> URL {
        if item == .tiny { return URL(string:"https://github.com/dkaraush/tinyasr")! }
        return item.files[0].url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func importModel(_ item: ASRModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = item.files.count == 1
        panel.message = item.files.map(\.name).joined(separator:" + ")
        if panel.runModal() == .OK, let url = panel.url { manager.install(item,source:url,app:model) }
    }
}

extension AppModel {
    func useLocalModel(_ item: ASRModel) {
        var options = configuration.recognition
        options.model = item
        options.local = true
        setRecognition(options)
    }
}
