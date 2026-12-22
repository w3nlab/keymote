import AppKit
import Testing
@testable import SriVibe

@Test @MainActor func chatGPTDesktopPasteRouting() {
    #expect(VoicePaste.isChatGPT(bundle: "com.openai.chat", executable: "ChatGPT"))
    #expect(VoicePaste.isChatGPT(bundle: "com.openai.codex", executable: "ChatGPT"))
    #expect(!VoicePaste.isChatGPT(bundle: "com.openai.codex", executable: "Codex"))
    #expect(!VoicePaste.isChatGPT(bundle: "com.openai.codex", executable: nil))
    #expect(!VoicePaste.isChatGPT(bundle: "com.google.Chrome", executable: "ChatGPT"))
}

@Test @MainActor func chatGPTDelayedReadbackPostsOnceAndRestoresClipboard() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    let rich = NSPasteboard.PasteboardType("app.keymote.test.payload")
    item.setString("existing", forType: .string)
    item.setData(Data([1,2,3]), forType: rich)
    try #require(board.writeObjects([item]))
    var posts = 0, checks = 0
    let text = "第一段\n\n- 第二段"
    let result = await VoicePaste.perform(text, board: board, terminal: false, chatGPT: true,
        validate: { true }, post: {
            posts += 1
            return board.string(forType: .string) == text
        }, verify: {
            checks += 1
            return checks == 4
        })
    #expect(result == .verified && posts == 1 && checks == 4)
    #expect(board.string(forType: .string) == "existing")
    #expect(board.data(forType: rich) == Data([1,2,3]))
}

@Test @MainActor func chatGPTRefusesChangedTargetAndDoesNotClobberNewCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.setString("before", forType: .string))
    let original = board.changeCount
    var posts = 0
    let unsafe = await VoicePaste.perform("first", board: board, terminal: false, chatGPT: true,
        validate: { false }, post: { posts += 1; return true }, verify: { true })
    #expect(unsafe == .unsafe && posts == 0 && board.changeCount == original)
    let result = await VoicePaste.perform("second", board: board, terminal: false, chatGPT: true,
        validate: { true }, post: { posts += 1; return true }, verify: {
            if board.string(forType: .string) == "second" {
                board.clearContents()
                board.setString("user copy", forType: .string)
            }
            return false
        })
    #expect(result == .attempted && posts == 1)
    #expect(board.string(forType: .string) == "user copy")
}
