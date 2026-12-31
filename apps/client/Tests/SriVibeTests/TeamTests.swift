import CryptoKit
import Foundation
import SriVibeCore
import SwiftUI
import Testing

@testable import SriVibe

@Test func teamIntentOnlyAcceptsExplicitTeamRequests() {
    #expect(TeamIntent.parse("打开 Telegram") == nil)
    #expect(TeamIntent.parse("搜索 CrewAI") == nil)
    #expect(TeamIntent.parse("我想让开发团队修改代码") == nil)
    #expect(TeamIntent.parse("让开发团队，增加版本页") == .submit("增加版本页"))
    #expect(TeamIntent.parse("提交开发任务：检查构建") == .submit("检查构建"))
    #expect(TeamIntent.parse("Ask the dev team to check the build") == .submit("to check the build"))
    #expect(TeamIntent.parse("查看团队任务。") == .show)
    #expect(TeamIntent.parse("开发团队能做什么") == .draft("开发团队能做什么"))
}

@Test func teamTransportRejectsInsecureAddresses() throws {
    for address in ["http://127.0.0.1:8765", "https://example.org/"] {
        _ = try TeamAPI(address: address, token: "test")
    }
    for address in [
        "http://example.org", "https://u:p@example.org", "file:///tmp/x",
        "http://localhost.example.org", "https://example.org/?q=1", "https://example.org/path",
    ] {
        #expect(throws: TeamError.address) { try TeamAPI(address: address, token: "test") }
    }
    #expect(throws: TeamError.token) { try TeamAPI(address: "https://example.org", token: "a\nb") }
}

@Test func teamEventStreamingContract() throws {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    let data = try Data(contentsOf: url.appendingPathComponent("docs/contracts/task.sse"))
    var parser = TeamEventParser()
    var events = [TeamEvent]()
    for byte in data {
        if let payload = try parser.feed(byte) {
            events.append(try JSONDecoder().decode(TeamEvent.self, from: payload))
        }
    }
    #expect(events.map(\.seq) == Array(1...7))
    #expect(events.compactMap(\.event.delta).joined() == "检查版本 ✅")
    #expect(events.last?.status == "succeeded")
    #expect(events.first?.event.type == "CUSTOM")
}

@Test func teamStreamingHandlesSplitLinesAndComments() throws {
    var parser = TeamEventParser()
    let text = ":ping\r\n\r\nevent: extra\r\nunknown: field\r\ndata: 第一行\r\ndata:第二行✅\r\n\r\n"
    let blocks = try text.utf8.compactMap { try parser.feed($0) }
    #expect(blocks == [Data("第一行\n第二行✅".utf8)])
    _ = try parser.feed(0xff)
    #expect(throws: TeamError.invalidEvent) { try parser.feed(10) }
}

@Test func teamDecodesRecordedFailureAndToolEvents() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    for (fixture, last) in [("failure", "RUN_ERROR"), ("tool", "RUN_FINISHED")] {
        let data = try Data(contentsOf: root.appendingPathComponent("docs/contracts/\(fixture).sse"))
        var parser = TeamEventParser()
        let events = try data.compactMap { try parser.feed($0) }
            .map { try JSONDecoder().decode(TeamEvent.self, from: $0) }
        #expect(events.last?.event.type == last)
        #expect(events.map(\.seq) == Array(1...events.count))
        if fixture == "tool" {
            #expect(events.map(\.event.type).filter { $0.hasPrefix("TOOL_CALL_") } == [
                "TOOL_CALL_START", "TOOL_CALL_ARGS", "TOOL_CALL_END", "TOOL_CALL_RESULT",
            ])
        }
    }
}

struct TemporarySecrets: TeamSecrets {
    func encrypt(_ value: String) -> String { Data(value.utf8).base64EncodedString() }
    func decrypt(_ value: String) throws -> String {
        String(decoding: try #require(Data(base64Encoded: value)), as: UTF8.self)
    }
}

// Render the real settings shell using a private preferences suite and empty stores.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYMOTE_TEST_RENDER"] != nil))
func teamSettingsAppearance() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KEYMOTE_TEST_RENDER"])
    let name = "team-layout-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let directory = URL.temporaryDirectory.appending(path: name)
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: directory)
    }
    let key = SymmetricKey(size: .bits256)
    let model = AppModel(
        defaults: defaults,
        vault: DictionaryVault(file: directory.appending(path: "words"), key: { key }),
        history: VoiceHistory(file: directory.appending(path: "history"), key: { key }))
    defer { model.stop() }
    model.setLanguage(.chinese)
    let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Keymote.icns")
    let oldIcon = NSApplication.shared.applicationIconImage
    NSApplication.shared.applicationIconImage = NSImage(contentsOf: icon)
    defer { NSApplication.shared.applicationIconImage = oldIcon }
    let window = try #require(SettingsWindowController(model: model).window)
    let view = try #require(window.contentView)
    defer { window.close() }
    model.setAppearance(.light)
    try await capture(view, path: path + "-device.png")
    model.team.open()
    try await capture(view, path: path + "-first.png")
    model.setAppearance(.dark)
    try await capture(view, path: path + "-first-dark.png")
    model.setLanguage(.english)
    window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: false)
    try await capture(view, path: path + "-compact.png")
    #expect(view.bounds.size == window.minSize)
    #expect(!model.team.enabled)

    // Exercise a populated list and long titles without connecting to a server.
    let examples = [
        ("reviewing", "检查版本页面在不同窗口尺寸下的布局，确认较长的版本说明、构建编号和更新日期都能完整显示。"
            + "请同时检查浅色和深色外观下的按钮对比度、键盘焦点，以及中英文切换后的换行与对齐，并列出需要修复的界面问题和复现步骤。"),
        ("needs_attention", "核对构建结果与版本信息"),
        ("awaiting_approval", "检查发布预览"),
        ("succeeded", "整理本次更新说明"),
        ("failed", "验证本地构建"),
    ]
    let time = "2026-12-23T08:41:49.743Z"
    let items: [[String: Any]] = examples.enumerated().map { index, sample in
        ["id": String(format: "%08x", index + 1), "runId": "test", "project": "demo",
         "mode": "plan", "prompt": sample.1, "source": "mac", "status": sample.0, "seq": 1,
         "createdAt": time, "updatedAt": time, "output": "", "steps": [
            ["status": "planning", "time": time, "durationMs": 200],
            ["status": "coding", "time": time, "durationMs": 850],
            ["status": sample.0, "time": time],
         ]]
    }
    let page = try JSONSerialization.data(withJSONObject: ["items": items, "cursor": 1])
    defaults.set(page.base64EncodedString(), forKey: "team.cache")
    defaults.set(true, forKey: "team.enabled")
    let cache = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { cache.stop() }
    cache.start()
    cache.error = nil
    try #require(!cache.online && cache.items.count == examples.count)
    cache.section = .tasks
    try await renderTeam(cache, path: path + "-list.png", dark: false)
    try await renderTeam(cache, path: path + "-list-en.png", chinese: false)
}

@MainActor @Test func teamOffByDefaultDoesNotInterceptVoice() async throws {
    let suite = "team-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hub = TeamHub(defaults: defaults, keys: TemporarySecrets())
    hub.start()
    #expect(!hub.enabled && hub.items.isEmpty)
    #expect(await hub.route("让开发团队检查测试", source: "voice") == nil)
    #expect(await hub.configure(address: "http://example.org", token: "secret") == false)
    #expect(defaults.string(forKey: "team.credential") == nil)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYMOTE_TEST_URL"] != nil))
func teamLoopbackIntegration() async throws {
    let env = ProcessInfo.processInfo.environment
    let address = try #require(env["KEYMOTE_TEST_URL"])
    let token = try #require(env["KEYMOTE_TEST_TOKEN"])
    let suite = "team-loopback-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hub = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { hub.stop() }
    #expect(await hub.configure(address: address, token: token))
    for _ in 0..<100 where !hub.online { try await Task.sleep(for: .milliseconds(50)) }
    try #require(hub.online)
    #expect(defaults.string(forKey: "team.credential")?.contains(token) == false)
    var sawIncrementalOutput = false
    let observing = hub.$items.sink { items in
        if items.contains(where: { $0.source == "voice" && !$0.output.isEmpty && !$0.finished }) {
            sawIncrementalOutput = true
        }
    }
    defer { observing.cancel() }
    let reverse = env["KEYMOTE_TEST_REVERSE"] == "1"
    let id: String
    if reverse {
        try #require(hub.items.count == 1 && hub.approvals.count == 1)
        id = try #require(hub.approvals.first?.id)
        #expect(hub.approvals.first?.prompt == "显示构建版本")
        hub.open(id)
    } else {
        try await submitTeamFromTestRemote(hub)
        id = try #require(hub.selection)
    }
    let cross = env["KEYMOTE_TEST_CROSS"] == "1"
    if !cross, hub.info?.workflow == "rehearsal" {
        for _ in 0..<150 where hub.approvals.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let task = try #require(hub.approvals.first)
        #expect(task.reviews?.compactMap { $0.validation?.exitCode } == [1, 0])
        let link = try #require(hub.previewURL(task))
        #expect(!link.absoluteString.contains(token))
        let (data, response) = try await URLSession.shared.data(from: link)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == task.artifact?.preview)
        await hub.refreshStatistics()
        #expect(hub.statistics?.awaitingApproval == 1)
        #expect(hub.statistics?.oldestApprovalSeconds != nil)
        if let marker = env["KEYMOTE_TEST_RESTART_MARKER"], !marker.isEmpty {
            try Data().write(to: URL(fileURLWithPath: marker), options: .atomic)
            for _ in 0..<200 where hub.online { try await Task.sleep(for: .milliseconds(50)) }
            try #require(!hub.online && hub.previewURL(task) == nil)
            try await verifyLocalActionWhileTeamOffline(hub)
            for _ in 0..<800 where !hub.online { try await Task.sleep(for: .milliseconds(50)) }
            try #require(hub.online && hub.approvals.count == 1)
            let restored = try #require(hub.approvals.first)
            #expect(restored.id == task.id && restored.seq == task.seq)
            #expect(hub.previewURL(restored) == link)
            #expect(restored.artifact?.digest == task.artifact?.digest)
        }
        if let path = env["KEYMOTE_TEST_RENDER"] {
            hub.section = .approvals
            try await renderTeam(hub, path: path + "-approval.png")
            try await renderTeam(hub, path: path + "-approval-en.png", chinese: false, dark: false)
            hub.section = .overview
            try await renderTeam(hub, path: path + "-pending.png", dark: false)
            let composer = NSHostingView(rootView: TeamTaskComposer(hub: hub, chinese: true, onSubmitted: {})
                .background(Color(nsColor: .textBackgroundColor)))
            composer.frame.size = composer.fittingSize
            #expect(composer.bounds.width < 900 && composer.bounds.height < 640)
            try await capture(composer, path: path + "-composer.png")
            hub.section = .approvals
        }
        await hub.action(task, approve: true)
        #expect(hub.error == nil)
    }
    for _ in 0..<600 where !hub.items.contains(where: { $0.id == id && $0.finished }) {
        try await Task.sleep(for: .milliseconds(50))
    }
    let item = try #require(hub.items.first(where: { $0.id == id }))
    if cross {
        #expect(item.approval?.actor == "telegram:42")
        #expect(item.reviews?.count == 2)
        #expect(item.reviews?.last?.validation?.exitCode == 0)
        #expect(item.releaseId != nil)
    }
    #expect(item.source == (reverse ? "telegram" : "voice"))
    if reverse { #expect(item.approval?.actor == "mac") }
    #expect(item.status == "succeeded")
    await hub.refreshStatistics()
    #expect(hub.statistics?.awaitingApproval == 0 && hub.statistics?.failureRate == 0)
    #expect(hub.statistics?.oldestApprovalSeconds == nil)
    #expect(hub.statistics?.knownCLIInputTokens == nil && hub.statistics?.knownCLIOutputTokens == nil)
    if item.mode == "rehearsal" {
        #expect(item.baseline?.count == 40 && item.baseline != item.commit)
        #expect(hub.statistics?.reworks == 1)
        #expect(item.deployment?.healthy == true)
        #expect(item.deployment?.releaseId == item.artifact?.approvalId)
        #expect(item.build?.exitCode == 0)
    }
    #expect(!item.output.isEmpty)
    if hub.info?.onDevice == true { #expect(sawIncrementalOutput) }
    try await Task.sleep(for: .milliseconds(650))
    if let path = env["KEYMOTE_TEST_RENDER"] {
        for (name, section) in [
            ("tasks", TeamHub.Section.tasks), ("overview", .overview), ("settings", .settings),
            ("empty", .approvals),
        ] {
            hub.section = section
            try await renderTeam(hub, path: path + "-" + name + ".png")
        }
    }
    hub.stop()
    let restored = TeamHub(defaults: defaults, keys: TemporarySecrets())
    restored.start()
    #expect(restored.items.contains(where: { $0.id == id }))
    restored.disable()
    #expect(defaults.object(forKey: "team.cache") == nil && defaults.object(forKey: "team.credential") == nil)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYMOTE_TEST_FAULTS"] == "1"))
func teamRetryIntegration() async throws {
    let env = ProcessInfo.processInfo.environment
    let address = try #require(env["KEYMOTE_TEST_URL"])
    let token = try #require(env["KEYMOTE_TEST_TOKEN"])
    let suite = "team-retry-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { first.stop() }
    try #require(await first.configure(address: address, token: token))
    for _ in 0..<100 where !first.online { try await Task.sleep(for: .milliseconds(50)) }
    try #require(first.online)
    #expect(!first.supportsProjects && first.project == nil)
    let prompt = "核对重试和断线恢复"
    await #expect(throws: TeamError.http(503)) { try await first.submit(prompt) }
    #expect(defaults.string(forKey: "team.pending")?.contains(prompt) == false)
    first.stop()
    let second = TeamHub(defaults: defaults, keys: TemporarySecrets())
    defer { second.disable() }
    var opened = 0
    second.showWindow = { opened += 1 }
    second.start()
    for _ in 0..<100 where !second.online { try await Task.sleep(for: .milliseconds(50)) }
    let prior = try #require(second.items.first)
    var submitted: String?
    _ = await second.route("让开发团队" + prompt, source: "mac") { submitted = $0 }
    #expect(submitted == prior.id && second.items.count == 1)
    #expect(defaults.object(forKey: "team.pending") == nil)
    #expect(opened == 0)
    var request = URLRequest(url: try #require(URL(string: address + "/v1/tasks")))
    request.httpMethod = "POST"
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
    let projectName = try #require(second.info?.project)
    request.httpBody = try JSONSerialization.data(withJSONObject: [
        "project": projectName, "prompt": "弹出任务", "presentOnMac": true,
    ])
    let (data, _) = try await URLSession.shared.data(for: request)
    let id = try JSONDecoder().decode(TeamTask.self, from: data).id
    for _ in 0..<180 where !second.items.contains(where: { $0.id == id && $0.finished }) {
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(second.items.first(where: { $0.id == id })?.status == "succeeded")
    #expect(opened == 1 && second.selection == id && second.online)
    second.stop()
    let restored = TeamHub(defaults: defaults, keys: TemporarySecrets())
    restored.start()
    #expect(restored.items.count == 2 && restored.items.allSatisfy(\.finished))
    restored.disable()
}

@MainActor func renderTeam(
    _ hub: TeamHub, path: String, chinese: Bool = true, dark: Bool = true, width: CGFloat = 900
) async throws {
    let view = NSHostingView(rootView: TeamView(hub: hub, chinese: chinese)
        .environment(\.locale, Locale(identifier: chinese ? "zh_CN" : "en_US"))
        .environment(\.colorScheme, dark ? .dark : .light))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: 640), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.close() }
    try await capture(view, path: path)
    #expect(view.bounds.width == width && view.bounds.height == 640)
}

@MainActor func capture(_ view: NSView, path: String) async throws {
    try await Task.sleep(for: .milliseconds(150))
    view.layoutSubtreeIfNeeded()
    let data = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: data)
    try #require(data.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
}
