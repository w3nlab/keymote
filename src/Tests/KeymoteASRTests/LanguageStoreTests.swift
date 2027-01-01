import XCTest
import CryptoKit
@testable import KeymoteASR

final class LanguageStoreTests: XCTestCase {
    func testIntegrityAndReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LanguageModelStore(root: root.appending(path: "Language"))
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = Data("GGUF-test".utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x",$0) }.joined()
        let file = ModelFile("model", Int64(data.count), hash, "https://example.org/test")
        let dest = root.appending(path: "model"), temp = root.appending(path: "partial")
        try Data("old".utf8).write(to: dest)
        try Data("GGUF-fail".utf8).write(to: temp)
        XCTAssertThrowsError(try store.commit(file, work: temp, destination: dest))
        XCTAssertEqual(try Data(contentsOf: dest), Data("old".utf8))
        try data.write(to: temp)
        try store.commit(file, work: temp, destination: dest)
        XCTAssertEqual(try Data(contentsOf: dest), data)
        XCTAssertFalse(store.installed(.qwen8))
        XCTAssertEqual(LanguageModel.allCases.map { $0.file.size }, [5027783488,9001752960,3106738272])
        XCTAssertEqual(LanguageModel.gemma4.file.name, "gemma-4-E2B-it-Q4_K_M.gguf")
        XCTAssertEqual(Set(LanguageModel.allCases.map(store.partial)).count, LanguageModel.allCases.count)
        XCTAssertNotEqual(store.partial(.qwen8),store.partial(.qwen14))
    }
}
