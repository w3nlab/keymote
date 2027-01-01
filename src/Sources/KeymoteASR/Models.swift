import Foundation
import CryptoKit

public struct RecognitionSettings: Codable, Hashable, Sendable {
    public var local = false
    public var model = ASRModel.q5
    public var metal = true
    public var preload = true
    public var previewIntervalMS: Int?
    public var beam = 4
    public init() {}
}

public struct ModelFile: Sendable {
    public let name: String
    public let size: Int64
    public let digest: String
    public let url: URL

    init(_ name: String, _ size: Int64, _ digest: String, _ url: String) {
        self.name = name
        self.size = size
        self.digest = digest
        self.url = URL(string: url)!
    }

    func matchesSize(_ file: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else { return false }
        return attrs[.type] as? FileAttributeType == .typeRegular && (attrs[.size] as? NSNumber)?.int64Value == size
    }

    func validate(_ file: URL) throws {
        guard matchesSize(file) else { throw ASRError.integrity }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard hash.finalize().map({String(format: "%02x", $0)}).joined() == digest else { throw ASRError.integrity }
    }
}

public enum ASRModel: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case q5, sense, tiny

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let id = try container.decode(String.self)
        // Preserve the rest of the user's settings when upgrading from Q4_K.
        if id == "q4" { self = .q5; return }
        guard let model = Self(rawValue: id) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown speech model")
        }
        self = model
    }

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .q5: "Qwen3-ASR 0.6B Q5_K"
        case .sense: "SenseVoice Small INT8"
        case .tiny: "TinyASR 中文 INT4"
        }
    }
    public var supportsMetal: Bool { self == .q5 }
    public var helper: String { supportsMetal ? "qwen" : rawValue }
    public var files: [ModelFile] {
        let q = "https://huggingface.co/sakasegawa/Qwen3-ASR-0.6B-GGUF/resolve/main/Qwen3-ASR-0.6B-"
        let s = "https://huggingface.co/nocmt/SenseVoiceSmall-INT8-ONNX/resolve/main/"
        let t = "https://dkaraush.github.io/tinyasr/models/"
        switch self {
        case .q5: return [.init("Q5_K.gguf",593751680,"bb75c2612468e1940753a605ab81655d2a139e1a926a9ca721e7f3079787ca90",q+"Q5_K.gguf")]
        case .sense: return [
            .init("model.int8.onnx",239233841,"c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51",s+"model.int8.onnx"),
            .init("tokens.txt",315894,"f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc",s+"tokens.txt")]
        case .tiny: return [
            .init("zh.tzf.gz",37248441,"5c381dab6ed388ac485c957835e3fe0d67edaebf00c98163b0666dabab478eea",t+"zh.tzf.gz"),
            .init("silero_vad.onnx.gz",1936861,"4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",t+"silero_vad.onnx.gz")]
        }
    }
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
    public func language(_ code: String?) -> String {
        if self == .tiny { return "zh-Hans" }
        return code?.split(separator: "-").first.map(String.init) ?? "auto"
    }
}

public struct ModelStore: Sendable {
    public static let shared = ModelStore(root: URL.applicationSupportDirectory.appending(path: "Keymote/Models/ASR"))
    public let root: URL
    public init(root: URL) { self.root = root }
    public func directory(_ model: ASRModel) -> URL { root.appending(path: model.rawValue) }
    public func installed(_ model: ASRModel) -> Bool {
        model.files.allSatisfy { $0.matchesSize(directory(model).appending(path: $0.name)) }
    }
    public func remove(_ model: ASRModel) throws {
        let fm = FileManager.default
        let folder = directory(model)
        guard fm.fileExists(atPath: folder.path) else { return }
        // A user can open this folder in Finder. Never recursively remove unrelated files.
        let attrs = try fm.attributesOfItem(atPath: folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw ASRError.integrity }
        let contents = try fm.contentsOfDirectory(atPath: folder.path)
        for part in model.files where contents.contains(part.name) {
            let url = folder.appending(path: part.name)
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ASRError.integrity }
            try fm.removeItem(at: url)
        }
        // rmdir succeeds only when empty, even if a new file arrived during deletion.
        _ = rmdir(folder.path)
    }

    // Commit the entire package at once, including sidecar files. The live
    // directory remains usable while a replacement is being verified.
    public func install(_ model: ASRModel, from source: URL) throws {
        let fm = FileManager.default
        let staging = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for part in model.files {
            let file = source.hasDirectoryPath ? source.appending(path: part.name) : source
            let dest = staging.appending(path: part.name)
            guard part.matchesSize(file) else { throw ASRError.integrity }
            try fm.copyItem(at: file, to: dest)
            try part.validate(dest)
        }
        try Task.checkCancellation()
        let dest = directory(model)
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: dest)
        }
    }
}

public enum ASRError: LocalizedError, Sendable {
    case integrity, missing, runtime, audio, failed, download
    public var errorDescription: String? {
        switch self {
        case .integrity: "模型文件不完整或版本不匹配 / Model verification failed"
        case .missing: "请先安装识别模型 / Install the selected model"
        case .runtime: "本地推理引擎不可用 / Local engine unavailable"
        case .audio: "无法读取音频 / Invalid audio"
        case .failed: "本地转录失败，请重试 / Local transcription failed"
        case .download: "模型下载失败 / Download failed"
        }
    }
}
