import CryptoKit
import Foundation
import Testing
@testable import SriVibe

@Test @MainActor func encryptedHistoryRetainsNewestAndProtectsUnreadableFiles() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "history")
    let key = SymmetricKey(size: .bits256)
    let store = VoiceHistory(file: file, key: { key })
    for i in 0...100 {
        store.add(.init(id: UUID(), date: Date(), mode: .dictate, language: nil, text: "测试记录-\(i)"))
    }
    let newest = try #require(store.entries.first)
    store.add(newest)
    #expect(store.entries.count == 100)
    #expect(newest.text == "测试记录-100")
    #expect(store.entries.last?.text == "测试记录-1")
    let encrypted = try Data(contentsOf: file)
    #expect(encrypted.range(of: Data("测试记录".utf8)) == nil)
    let wrong = VoiceHistory(file: file, key: { SymmetricKey(size: .bits256) })
    wrong.add(newest)
    #expect(wrong.failed && wrong.entries.isEmpty)
    #expect(try Data(contentsOf: file) == encrypted)
    let reloaded = VoiceHistory(file: file, key: { key })
    reloaded.load()
    #expect(reloaded.entries == store.entries)
    reloaded.remove(newest.id)
    let afterDelete = VoiceHistory(file: file, key: { key })
    afterDelete.load()
    #expect(afterDelete.entries.count == 99)
    #expect(!afterDelete.entries.contains(newest))
    afterDelete.clear()
    #expect(afterDelete.entries.isEmpty && !FileManager.default.fileExists(atPath: file.path))
}
