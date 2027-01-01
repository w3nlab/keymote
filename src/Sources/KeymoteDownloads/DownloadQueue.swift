import Combine
import CryptoKit
import Foundation

public enum DownloadError: LocalizedError, Sendable {
    case download, integrity, conflict
    public var errorDescription: String? {
        switch self {
        case .download: "下载失败 / Download failed"
        case .integrity: "文件大小或校验值不匹配 / File verification failed"
        case .conflict: "下载目标无效或已占用 / Invalid or busy destination"
        }
    }
}

/// A verified file is published at destination only after SHA-256 succeeds.
/// Partial files use a digest-specific sibling, so changing versions never mixes bytes.
public struct DownloadFile: Sendable, Hashable {
    public let url: URL
    public let destination: URL
    public let size: Int64
    public let sha256: String
    public init(url: URL, destination: URL, size: Int64, sha256: String) {
        self.url = url
        self.destination = destination
        self.size = size
        self.sha256 = sha256.lowercased()
    }
    var partial: URL { destination.appendingPathExtension(String(sha256.prefix(16)) + ".partial") }
    public var received: Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: partial.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
    public func discardPartial() {
        let fm = FileManager.default
        if (try? fm.attributesOfItem(atPath: partial.path)[.type] as? FileAttributeType) == .typeRegular {
            try? fm.removeItem(at: partial)
        }
    }
    public func verify(_ path: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, (attrs[.size] as? NSNumber)?.int64Value == size
        else { throw DownloadError.integrity }
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw DownloadError.integrity
        }
    }
    func publish() throws {
        try verify(partial)
        try Task.checkCancellation()
        guard rename(partial.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
public final class DownloadQueue: ObservableObject {
    public static let shared = DownloadQueue()
    public init() {}

    public struct Progress: Sendable {
        public let id: String
        public let total: Int64
        public var bytes: Int64 = 0
        public var speed: Double = 0
        public var verifying = false
        public var restarted = false
        public var fraction: Double { total == 0 ? 0 : min(1, Double(bytes) / Double(total)) }
    }

    private struct Job {
        let id: String
        let files: [DownloadFile]
        let finish: @MainActor () async throws -> Void
        let failure: @MainActor (Error) -> Void
    }
    @Published public private(set) var current: Progress?
    @Published public private(set) var queued: [String] = []
    private var jobs: [Job] = []
    private var task: Task<Void,Never>?
    private var discard = false
    private var sequence = UUID()

    public func enqueue(id: String, files: [DownloadFile],
                        finish: @escaping @MainActor () async throws -> Void = {},
                        failure: @escaping @MainActor (Error) -> Void) {
        guard !jobs.contains(where: { $0.id == id }) else { return }
        let destinations = files.map { $0.destination.standardizedFileURL }
        guard Set(destinations).count == files.count,
              files.allSatisfy({ $0.url.scheme == "https" && $0.destination.isFileURL && $0.size > 0 &&
                  $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) }),
              !jobs.flatMap(\.files).contains(where: { destinations.contains($0.destination.standardizedFileURL) })
        else { failure(DownloadError.conflict); return }
        jobs.append(Job(id: id, files: files, finish: finish, failure: failure))
        queued.append(id)
        startNext()
    }

    public func cancel(_ id: String, keepingPartial: Bool = false) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if current?.id == id {
            discard = !keepingPartial
            task?.cancel()
        } else {
            let removed = jobs.remove(at: index)
            queued.removeAll { $0 == id }
            if !keepingPartial { removed.files.forEach { $0.discardPartial() } }
        }
    }

    private func startNext() {
        guard task == nil, let job = jobs.first else { return }
        queued.removeFirst()
        discard = false
        current = Progress(id: job.id, total: job.files.reduce(0) { $0 + $1.size })
        task = Task {
            defer {
                if discard { job.files.forEach { $0.discardPartial() } }
                jobs.removeFirst()
                current = nil
                task = nil
                startNext()
            }
            do {
                var offset: Int64 = 0
                for item in job.files {
                    try Task.checkCancellation()
                    let parent = item.destination.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    let free = try parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    if let space = free.volumeAvailableCapacityForImportantUsage, space < item.size - item.received {
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if FileManager.default.fileExists(atPath: item.destination.path) {
                        let cached = Task.detached(priority: .utility) { (try? item.verify(item.destination)) != nil }
                        if await cached.value {
                            offset += item.size
                            current?.bytes = offset
                            continue
                        }
                    }
                    try await fetch(item, offset: offset)
                    current?.bytes = offset + item.size
                    current?.verifying = true
                    let verify = Task.detached(priority: .utility) { try item.publish() }
                    do {
                        try await withTaskCancellationHandler { try await verify.value } onCancel: { verify.cancel() }
                    } catch DownloadError.integrity {
                        item.discardPartial()
                        throw DownloadError.integrity
                    }
                    offset += item.size
                }
                try Task.checkCancellation()
                current?.verifying = true
                try await job.finish()
            } catch {
                if !Task.isCancelled { job.failure(error) }
            }
        }
    }

    private func fetch(_ item: DownloadFile, offset: Int64) async throws {
        current?.verifying = false
        for retry in 0...3 {
            try Task.checkCancellation()
            let initial = item.received
            let start = Date()
            let token = UUID()
            sequence = token
            defer { sequence = UUID() }
            let transfer = FileTransfer(item) { [weak self] count, restart in
                Task { @MainActor in
                    guard let self, self.sequence == token else { return }
                    if restart { self.current?.restarted = true }
                    self.current?.bytes = offset + count
                    self.current?.speed = Double(max(0,count-initial)) / max(0.1, -start.timeIntervalSinceNow)
                }
            }
            do { try await transfer.run(); return }
            catch {
                try Task.checkCancellation()
                if (error as? DownloadError) == .integrity { item.discardPartial() }
                guard retry < 3, error is URLError || (error as? DownloadError) == .download else { throw error }
                try await Task.sleep(for: .seconds(1 << retry))
            }
        }
    }
}
