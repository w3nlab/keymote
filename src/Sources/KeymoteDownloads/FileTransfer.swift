import Foundation


// All file access is serialized by the delegate queue. Cancellation closes
// the task first so a resumed request never races a write from its predecessor.
final class FileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let item: DownloadFile
    private let report: @Sendable (Int64, Bool) -> Void
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var failure: Error?
    private var completion: CheckedContinuation<Void, Error>?

    init(_ item: DownloadFile,
         report: @escaping @Sendable (Int64, Bool) -> Void) {
        self.item = item
        self.report = report
    }

    func run() async throws {
        received = item.received
        if received == item.size { return }
        if received > item.size { throw DownloadError.integrity }
        var request = URLRequest(url: item.url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: { task.cancel() }
    }

    static func offset(_ response: HTTPURLResponse, existing: Int64, total: Int64) throws -> Int64 {
        if response.statusCode == 200 { return 0 }
        guard response.statusCode == 206,
              response.value(forHTTPHeaderField: "Content-Range") == "bytes \(existing)-\(total-1)/\(total)"
        else { throw DownloadError.download }
        return existing
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw DownloadError.download }
            let start = try Self.offset(http, existing: received, total: item.size)
            let fd = open(item.partial.path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            handle = file
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw DownloadError.integrity
            }
            guard try file.seekToEnd() == UInt64(received) else { throw DownloadError.integrity }
            try file.truncate(atOffset: UInt64(start))
            report(start, start != received)
            received = start
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    private var last = Date.distantPast
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            guard let handle, received + Int64(data.count) <= item.size else { throw DownloadError.integrity }
            try handle.write(contentsOf: data)
            received += Int64(data.count)
            if Date().timeIntervalSince(last) >= 0.25 {
                report(received, false)
                last = Date()
            }
        } catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        do { try handle?.close() } catch { failure = error }
        if let error = failure ?? error { completion?.resume(throwing: error) }
        else if received != item.size { completion?.resume(throwing: DownloadError.download) }
        else { completion?.resume() }
        completion = nil
    }
}
