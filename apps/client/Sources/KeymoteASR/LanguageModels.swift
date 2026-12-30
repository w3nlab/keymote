import KeymoteDownloads
import Foundation

public enum LanguageModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case qwen8 = "Qwen3-8B"
    case qwen14 = "Qwen3-14B"
    case gemma4 = "Gemma 4 E2B"

    public var id: String { rawValue }
    public var repository: String {
        switch self {
        case .qwen8, .qwen14: "Qwen/\(rawValue)-GGUF"
        case .gemma4: "unsloth/gemma-4-E2B-it-GGUF"
        }
    }
    public var source: URL { URL(string: "https://huggingface.co/" + repository)! }
    public var revision: String {
        switch self {
        case .gemma4: "0314792d7f1f7e229411f620751375812bb9faf2"
        case .qwen8: "7c41481f57cb95916b40956ab2f0b139b296d974"
        case .qwen14: "530227a7d994db8eca5ab5ced2fb692b614357fd"
        }
    }
    public var file: ModelFile {
        let name = String(source.lastPathComponent.dropLast("-GGUF".count)) + "-Q4_K_M.gguf"
        let url = source.appending(path: "resolve/" + revision + "/" + name).absoluteString
        switch self {
        case .gemma4:
            return ModelFile(name, 3_106_738_272, "740185b21d22ceb83a11c3aa62ad5842ef32c70f6096d756bbee85a1e4ec34b8", url)
        case .qwen8:
            return ModelFile(name, 5_027_783_488, "d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785", url)
        case .qwen14:
            return ModelFile(name, 9_001_752_960, "500a8806e85ee9c83f3ae08420295592451379b4f8cf2d0f41c15dffeb6b81f0", url)
        }
    }
}

public struct LanguageModelStore: Sendable {
    public static let shared = LanguageModelStore(root: URL.applicationSupportDirectory.appending(path: "Keymote/Models/Language"))
    public let root: URL

    public init(root: URL) { self.root = root }
    public func path(_ model: LanguageModel) -> URL {
        root.appending(path: model.rawValue.lowercased()).appending(path: model.file.name)
    }
    public func partial(_ model: LanguageModel) -> URL {
        root.deletingLastPathComponent().appending(path: "Downloads/\(model.file.digest).part")
    }
    public func download(_ model: LanguageModel) -> DownloadFile {
        let file = model.file
        return DownloadFile(url: file.url, destination: partial(model), size: file.size, sha256: file.digest)
    }
    public func downloaded(_ model: LanguageModel) -> Int64 { download(model).received }
    private func digest(_ model: LanguageModel) -> String? {
        var bytes = [UInt8](repeating: 0, count: 64)
        guard getxattr(path(model).path, "app.keymote.sha256", &bytes, 64, 0, XATTR_NOFOLLOW) == 64 else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
    public func installed(_ model: LanguageModel) -> Bool {
        model.file.matchesSize(path(model)) && digest(model) == model.file.digest
    }
    public func updateAvailable(_ model: LanguageModel) -> Bool {
        guard let existing = digest(model) else { return false }
        return existing != model.file.digest
    }
    public func prepare(_ model: LanguageModel, importing: Bool = false) throws {
        let fm = FileManager.default
        for dir in [root, path(model).deletingLastPathComponent(), partial(model).deletingLastPathComponent()] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard try fm.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType == .typeDirectory else { throw ASRError.integrity }
        }
        let space = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let required = model.file.size - (importing ? 0 : downloaded(model))
        if let bytes = space.volumeAvailableCapacityForImportantUsage, bytes < required {
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }
    public func install(_ model: LanguageModel, importing source: URL? = nil) throws {
        let fm = FileManager.default
        let work = source == nil ? partial(model) : root.appending(path: UUID().uuidString)
        defer { if source != nil { try? fm.removeItem(at: work) } }
        if let source {
            guard model.file.matchesSize(source) else { throw ASRError.integrity }
            try fm.copyItem(at: source, to: work)
        }
        try commit(model.file, work: work, destination: path(model))
    }
    func commit(_ file: ModelFile, work: URL, destination: URL) throws {
        try file.validate(work)
        let handle = try FileHandle(forReadingFrom: work)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 4) == Data("GGUF".utf8) else { throw ASRError.integrity }
        try Task.checkCancellation()
        guard file.digest.withCString({ fsetxattr(handle.fileDescriptor, "app.keymote.sha256", $0, 64, 0, 0) }) == 0,
              rename(work.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    public func remove(_ model: LanguageModel) throws {
        let url = path(model)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        guard try fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.type] as? FileAttributeType == .typeDirectory,
              try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw ASRError.integrity }
        try fm.removeItem(at: url)
    }
}
