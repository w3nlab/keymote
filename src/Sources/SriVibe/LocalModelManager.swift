import Foundation
import SwiftUI
import KeymoteASR
import KeymoteDownloads

extension ASRModel {
    var downloadID: String { "speech/" + rawValue }
    var downloads: [DownloadFile] {
        let directory = ModelStore.shared.root.deletingLastPathComponent().appending(path: "Downloads/" + downloadID)
        return files.map { DownloadFile(url: $0.url, destination: directory.appending(path: $0.name),
                                       size: $0.size, sha256: $0.digest) }
    }
}
extension LanguageModel {
    var downloadID: String { "language/" + rawValue }
}

@MainActor
final class LocalModelManager: ObservableObject {
    static let shared = LocalModelManager()
    @Published private(set) var installed = Set(ASRModel.allCases.filter(ModelStore.shared.installed))
    @Published var error: String?
    private let queue = DownloadQueue.shared

    func cancel(_ model: ASRModel, keep: Bool = false) {
        queue.cancel(model.downloadID, keepingPartial: keep)
        if !keep {
            for file in model.downloads {
                if queue.current?.id != model.downloadID { file.discardPartial() }
                if (try? file.destination.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    try? FileManager.default.removeItem(at: file.destination)
                }
            }
        }
    }

    func install(_ model: ASRModel, source: URL? = nil, app: AppModel) {
        error = nil
        let files = model.downloads
        queue.enqueue(id: model.downloadID, files: source == nil ? files : []) { [self] in
            let folder = source ?? files[0].destination.deletingLastPathComponent()
            let job = Task.detached(priority: .utility) { try ModelStore.shared.install(model, from: folder) }
            try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            if source == nil {
                for file in files { try? FileManager.default.removeItem(at: file.destination) }
            }
            installed.insert(model)
            if app.configuration.recognition.local && app.configuration.recognition.model == model {
                await RuntimeManager.shared.unload(resetGPU: true)
                app.prepareVoiceEngine()
            }
        } failure: { [weak self] in self?.error = $0.localizedDescription }
    }

    func replacement(for model: ASRModel) -> ASRModel? {
        ASRModel.allCases.first { $0 != model && installed.contains($0) && ModelStore.shared.installed($0) }
    }

    func remove(_ model: ASRModel, app: AppModel) {
        guard queue.current?.id != model.downloadID else { return }
        let settings = app.configuration.recognition
        let selected = settings.local && settings.model == model
        if selected && app.voiceSessionActive {
            error = app.language == .chinese ? "请先结束当前语音会话，再删除正在使用的模型。" : "End the current voice session before deleting its model."
            return
        }
        error = nil
        do {
            try ModelStore.shared.remove(model)
            installed.remove(model)
            cancel(model)
            guard selected else { return }
            if let next = replacement(for: model) {
                app.useLocalModel(next)
            } else {
                // Keep local mode selected so a later recording cannot silently go to the cloud.
                app.prepareVoiceEngine()
            }
        } catch { self.error = error.localizedDescription }
    }
}
