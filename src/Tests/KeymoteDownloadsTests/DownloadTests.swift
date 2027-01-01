import Foundation
import Testing
import KeymoteASR
@testable import KeymoteDownloads

@Test func validatesResumeOffset() throws {
    func response(_ code: Int, _ range: String) -> HTTPURLResponse {
        HTTPURLResponse(url: LanguageModel.qwen8.file.url, statusCode: code, httpVersion: nil,
                        headerFields: ["Content-Range": range])!
    }
    #expect(try FileTransfer.offset(response(206,"bytes 10-99/100"), existing: 10, total: 100) == 10)
    #expect(try FileTransfer.offset(response(200,""), existing: 10, total: 100) == 0)
    #expect(throws: DownloadError.download) {
        try FileTransfer.offset(response(206,"bytes 11-99/100"), existing: 10, total: 100)
    }
}

// A sparse prefix exercises redirects and Range without fetching 5 GB in CI.
@Test func huggingFaceResumeProbe() async throws {
    guard let folder = ProcessInfo.processInfo.environment["KEYMOTE_HF_PROBE"] else { return }
    let root = URL(fileURLWithPath: folder)
    let temp = root.appending(path: UUID().uuidString)
    let store = LanguageModelStore(root: temp.appending(path: "Language"))
    defer { try? FileManager.default.removeItem(at: temp) }
    let model = LanguageModel.qwen8
    try store.prepare(model)
    let offset = UInt64(model.file.size - 262144)
    let partial = store.download(model).partial
    try Data().write(to: partial)
    let file = try FileHandle(forWritingTo: partial)
    try file.truncate(atOffset: offset)
    try file.close()
    let download = FileTransfer(store.download(model)) { _,restart in
        if restart { Issue.record("Hugging Face did not honor Range") }
    }
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await download.run() }
        group.addTask { try await Task.sleep(for: .seconds(20)); throw URLError(.timedOut) }
        defer { group.cancelAll() }
        try await group.next()
    }
    func tail(_ url: URL) throws -> Data? {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        try f.seek(toOffset: offset)
        return try f.readToEnd()
    }
    #expect(try tail(partial) == tail(root.appending(path: "8.gguf")))
}

// Observe the same published value as the UI. Only use the network on request.
@Test @MainActor func liveDownloadProgress() async throws {
    guard ProcessInfo.processInfo.environment["KEYMOTE_HF_PROBE"] != nil else { return }
    let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let queue = DownloadQueue()
    let file = LanguageModelStore(root: temp.appending(path: "Language")).download(.qwen8)
    var samples = [Int64]()
    var failed = ""
    let observer = queue.$current.sink { p in
        if let bytes = p?.bytes, bytes > 0, bytes != samples.last { samples.append(bytes) }
    }
    defer { observer.cancel() }
    queue.enqueue(id: "probe", files: [file], failure: { failed = $0.localizedDescription })
    queue.enqueue(id: "waiting", files: [], failure: { failed = $0.localizedDescription })
    #expect(queue.queued == ["waiting"])
    queue.cancel("waiting")
    for _ in 0..<300 {
        if queue.current == nil || samples.count >= 6 || file.received > 96_000_000 { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    queue.cancel("probe", keepingPartial: true)
    while queue.current != nil { try await Task.sleep(for: .milliseconds(50)) }
    print("Published bytes", samples)
    #expect(failed.isEmpty)
    #expect(samples.count >= 3)
    #expect(samples == samples.sorted())
    #expect(file.received >= (samples.last ?? 0))
    #expect(file.received < file.size)
    #expect(!FileManager.default.fileExists(atPath: file.destination.path))
}

@Test func corruptTransferDoesNotReplaceExistingFile() throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    let file = DownloadFile(url: URL(string: "https://example.com/item")!, destination: temp.appending(path: "item"),
                            size: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    try Data("old".utf8).write(to: file.destination)
    try Data("bad".utf8).write(to: file.partial)
    #expect(throws: DownloadError.integrity) { try file.publish() }
    #expect(try Data(contentsOf: file.destination) == Data("old".utf8))
    try Data("abc".utf8).write(to: file.partial)
    try file.publish()
    #expect(try Data(contentsOf: file.destination) == Data("abc".utf8))
    #expect(file.received == 0)
}

@Test @MainActor func sharedQueueOrdersAndDeduplicatesJobs() async throws {
    var order: [String] = []
    let queue = DownloadQueue()
    for name in ["speech", "language", "language", "other"] {
        queue.enqueue(id: name, files: [], finish: { order.append(name) }, failure: { _ in Issue.record("Unexpected failure") })
    }
    #expect(queue.queued == ["language", "other"])
    queue.cancel("other")
    while queue.current != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(order == ["speech", "language"])
}

@Test @MainActor func multiFileSpeechDownloadProgress() async throws {
    guard ProcessInfo.processInfo.environment["KEYMOTE_ASR_DOWNLOAD_PROBE"] != nil else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let queue = DownloadQueue()
    let files = ASRModel.tiny.files.map {
        DownloadFile(url: $0.url, destination: root.appending(path: $0.name), size: $0.size, sha256: $0.digest)
    }
    var samples = [Int64]()
    let observer = queue.$current.sink { p in
        if let bytes = p?.bytes, bytes > 0, bytes != samples.last { samples.append(bytes) }
    }
    defer { observer.cancel() }
    var failure = ""
    queue.enqueue(id: "tiny", files: files, failure: { failure = $0.localizedDescription })
    for _ in 0..<900 {
        if queue.current == nil { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    if queue.current != nil { queue.cancel("tiny"); Issue.record("Transfer timed out"); return }
    print("Speech download bytes", samples)
    #expect(failure.isEmpty)
    #expect(samples.count >= 3)
    #expect(samples == samples.sorted())
    #expect(samples.last == ASRModel.tiny.size)
    for file in files { try file.verify(file.destination) }
}
