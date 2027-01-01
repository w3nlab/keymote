import Foundation
import Testing
@testable import SriVibe

@Test func rexPasteTargetsExactBlockAndPreservesText() throws {
    let session = "session:" + UUID().uuidString.lowercased()
    let block = "block:" + UUID().uuidString.lowercased()
    let pane = UUID().uuidString + "/" + session + "/" + block
    let input = TerminalInput(pane: pane, pid: 42, program: "codex")
    let text = "中文 \"hello\"\n第二行"
    let request = try #require(input.rexEvent(text))
    #expect(request.session == session)
    let object = try #require(JSONSerialization.jsonObject(with: request.data) as? [String: Any])
    #expect(object["session_id"] as? String == session)
    #expect(object["block_id"] as? String == block)
    let event = try #require(object["event"] as? [String: Any])
    #expect(event["type"] as? String == "paste")
    #expect((event["payload"] as? [String: String]) == ["text": text])
    #expect(input.rexEvent("a\n\u{1B}[201~") == nil)
    #expect(TerminalInput(pane: session + "/bad", pid: 42, program: "codex").rexEvent(text) == nil)
}
