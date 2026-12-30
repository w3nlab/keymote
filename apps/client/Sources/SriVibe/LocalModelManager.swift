import Foundation
import SwiftUI
import KeymoteASR

@MainActor
final class LocalModelManager: ObservableObject {
    static let shared = LocalModelManager()
    @Published private(set) var installed = Set(ASRModel.allCases.filter(ModelStore.shared.installed))
    @Published private(set) var active: ASRModel?
    @Published private(set) var paused = false
    @Published private(set) var progress = 0.0
    @Published private(set) var verifying = false
    @Published var error: String?
    private var task: URLSessionDownloadTask?
    private var operation: Task<Void, Never>?
    private var observer: NSKeyValueObservation?
    private let session = URLSession(configuration: .ephemeral)
    private var resume: [URL: Data] = [:]

    func togglePause() {
        guard let task else { return }
        if paused { task.resume() } else { task.suspend() }
        paused.toggle()
    }

    func cancel() {
        operation?.cancel()
        task?.cancel()
    }

    private func fetch(_ part: ModelFile, into dest: URL, offset: Int64, total: Int64) async throws {
        defer { observer = nil; task = nil; paused = false }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
            let finish: @Sendable (URL?, URLResponse?, Error?) -> Void = { file,response,error in
                do {
                    if let error { throw error }
                    guard let file, let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
                    else { throw ASRError.download }
                    try FileManager.default.moveItem(at: file, to: dest)
                    continuation.resume()
                } catch { continuation.resume(throwing:error) }
            }
            let download: URLSessionDownloadTask
            if let saved = resume.removeValue(forKey: part.url) {
                download = session.downloadTask(withResumeData:saved, completionHandler:finish)
            } else {
                download = session.downloadTask(with:part.url, completionHandler:finish)
            }
            task = download
            observer = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self, weak download] p,_ in
                let value = Double(offset + max(0,p.completedUnitCount)) / Double(total)
                Task { @MainActor [weak self,weak download] in
                    if let self, let download, self.task === download { self.progress = min(value,1) }
                }
            }
            download.resume()
        }
    }

    func install(_ model: ASRModel, source: URL? = nil, app: AppModel) {
        guard active == nil else { return }
        active = model
        error = nil
        progress = 0
        operation = Task {
            let work = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString,directoryHint:.isDirectory)
            defer {
                try? FileManager.default.removeItem(at:work)
                active = nil
                operation = nil
                verifying = false
            }
            do {
                if source == nil {
                    try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
                    var offset: Int64 = 0
                    for part in model.files {
                        try Task.checkCancellation()
                        do {
                            try await fetch(part,into:work.appending(path:part.name),offset:offset,total:model.size)
                        } catch {
                            if !Task.isCancelled, let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                                resume[part.url] = data
                            }
                            throw error
                        }
                        offset += part.size
                    }
                }
                try Task.checkCancellation()
                verifying = true
                let job = Task.detached(priority:.utility) {
                    try ModelStore.shared.install(model,from:source ?? work)
                }
                try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                installed.insert(model)
                if app.configuration.recognition.local && app.configuration.recognition.model == model {
                    await RuntimeManager.shared.unload(resetGPU:true)
                    app.prepareVoiceEngine()
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func replacement(for model: ASRModel) -> ASRModel? {
        ASRModel.allCases.first { $0 != model && installed.contains($0) && ModelStore.shared.installed($0) }
    }

    func remove(_ model: ASRModel, app: AppModel) {
        guard active != model else { return }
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
            for file in model.files { resume[file.url] = nil }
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
