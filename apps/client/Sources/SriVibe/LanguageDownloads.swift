import Foundation
import KeymoteASR
import KeymoteDownloads
import SwiftUI

@MainActor
final class LanguageDownloads: ObservableObject {
    static let shared = LanguageDownloads()
    private let store = LanguageModelStore.shared
    private let queue = DownloadQueue.shared
    @Published private(set) var installed = Set(LanguageModel.allCases.filter(LanguageModelStore.shared.installed))
    @Published var message = ""

    func cancel(_ model: LanguageModel, keep: Bool = false) {
        queue.cancel(model.downloadID, keepingPartial: keep)
        if !keep && queue.current?.id != model.downloadID { store.download(model).discardPartial() }
    }

    func remove(_ model: LanguageModel) {
        guard queue.current?.id != model.downloadID, !LanguageRuntime.shared.busy else { return }
        LanguageRuntime.shared.unload(model)
        do {
            try store.remove(model)
            cancel(model)
            installed.remove(model)
        } catch { message = error.localizedDescription }
    }

    func start(_ model: LanguageModel, source: URL? = nil) {
        do { try store.prepare(model, importing: source != nil) }
        catch { message = error.localizedDescription; return }
        message = ""
        queue.enqueue(id: model.downloadID, files: source == nil ? [store.download(model)] : []) { [self] in
            let job = Task.detached(priority: .utility) { [store] in
                try store.install(model, importing: source)
            }
            try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            LanguageRuntime.shared.unload(model)
            installed.insert(model)
        } failure: { [weak self] in self?.message = $0.localizedDescription }
    }
}

struct ModelTransferView: View {
    let progress: DownloadQueue.Progress
    let chinese: Bool
    let pause: () -> Void
    let cancel: () -> Void
    private func size(_ n: Int64) -> String {
        n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    var body: some View {
        if progress.verifying {
            HStack {
                ProgressView().controlSize(.small)
                Text(chinese ? "正在校验并安装…" : "Verifying and installing…")
                Button(chinese ? "取消" : "Cancel", action: cancel)
            }
        } else {
            ProgressView(value: progress.fraction)
            HStack {
                Text(progress.fraction.formatted(.percent.precision(.fractionLength(1))))
                Text(size(progress.bytes) + " / " + size(progress.total))
                if progress.speed > 0 {
                    Text(size(Int64(progress.speed)) + "/s · " + String(Int(Double(progress.total - progress.bytes) / progress.speed)) + "s")
                }
                Spacer()
                Button(chinese ? "暂停" : "Pause", action: pause)
                Button(chinese ? "取消" : "Cancel", action: cancel)
            }.monospacedDigit()
            if progress.restarted {
                Text(chinese ? "服务器不支持续传，已重新下载。" : "Server did not support resume. Restarted download.").settingsNote()
            }
        }
    }
}
