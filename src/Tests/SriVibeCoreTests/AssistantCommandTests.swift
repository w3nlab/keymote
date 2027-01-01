import Testing

@testable import SriVibeCore

@Test func assistantCommandsMatchOnlyDirectRequests() {
    let commands: [(String, AssistantCommand)] = [
        ("请帮我打开 Telegram。", .application("telegram")), ("Open Safari", .application("safari")),
        ("切换到 Rex", .application("rex")), ("打开下载目录", .folder(.downloadsDirectory)),
        ("打开文稿文件夹", .folder(.documentDirectory)), ("打开桌面", .folder(.desktopDirectory)),
        ("把系统音量调到百分之三十。", .volume(30)), ("音量调到 ０％", .volume(0)),
        ("音量设置为百分之一百", .volume(100)), ("Set volume to 52 percent", .volume(52)),
        ("音量调到123%", .invalidVolume), ("音量调低百分之十", .adjust(-10)),
        ("调高 10 个百分点", .adjust(10)), ("取消静音", .mute(false)), ("静音", .mute(true)),
        ("下一个标签页", .tab(next: true)), ("切换到上一个标签页", .tab(next: false)),
        ("总结一下当前页面的内容。", .summarizePage), ("帮我概括这篇文章", .summarizePage),
        ("Summarize the current page", .summarizePage),
    ]
    for (q, expected) in commands {
        #expect(AssistantCommand.parse(q) == expected, "Failed: \(q)")
    }
    for q in [
        "别打开 Telegram", "把它改成打开 Telegram", "怎么打开 Telegram？", "打开 Telegram？",
        "打开 /tmp/Unknown.app", "open https://example.org", "总结选文", "静音，然后打开文稿", "设置为 30%",
    ] {
        #expect(AssistantCommand.parse(q) == nil)
    }
}
