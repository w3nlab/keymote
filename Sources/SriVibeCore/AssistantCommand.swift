import Foundation

/// Only match a complete, user-authored utterance. No model output is executable.
public enum AssistantCommand: Equatable, Sendable {
    case application(String)
    case folder(FileManager.SearchPathDirectory)
    case volume(Int)
    case adjust(Int)
    case mute(Bool)
    case tab(next: Bool)
    case summarizePage
    case invalidVolume

    public static func parse(_ input: String) -> Self? {
        let s = input.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "。.!！，,")))
            .lowercased()
            .replacingOccurrences(
                of: #"^(?:(?:请|麻烦|帮我|给我|please\s+)\s*)+"#, with: "", options: .regularExpression)
        guard !s.contains("\n"), s.count < 90 else { return nil }
        let zh = s.replacingOccurrences(of: " ", with: "")
        switch zh {
        case "静音", "开启静音", "打开静音", "系统静音", "mute", "mutesound": return .mute(true)
        case "取消静音", "关闭静音", "解除静音", "unmute": return .mute(false)
        case "下一个标签", "下一个标签页", "切换到下一个标签页", "切换到下一个标签", "下一标签页", "nexttab", "switchtothenexttab":
            return .tab(next: true)
        case "上一个标签", "上一个标签页", "切换到上一个标签页", "切换到上一个标签", "上一标签页", "previoustab",
            "switchtotheprevioustab":
            return .tab(next: false)
        case "调高音量", "调大音量", "音量调高", "音量调大", "音量调大一点", "调大一点", "大声一点", "volumeup": return .adjust(5)
        case "调低音量", "调小音量", "音量调低", "音量调小", "音量调小一点", "调小一点", "小声一点", "volumedown": return .adjust(-5)
        default: break
        }
        if zh.range(
            of: #"^(?:把|将)?(?:当前的?|这个|这篇|本)(?:网页|页面|文章|页)(?:的内容)?(?:总结|概括|归纳)(?:一下|下)?$"#, options: .regularExpression)
            != nil
            || zh.range(
                of: #"^(?:总结|概括|摘要|归纳)(?:一下|下)?(?:当前的?|这个|这篇|本|这一)(?:网页|页面|文章|页)(?:上的?|的)?(?:主要)?(?:内容)?$"#,
                options: .regularExpression) != nil
            || s.range(
                of: #"^summari[sz]e (?:this|the current) (?:page|web ?page|article)$"#,
                options: .regularExpression) != nil
        {
            return .summarizePage
        }
        if let m = zh.wholeMatch(
            of:
                /(?:把|将)?(?:系统)?(?:音量|声音)?(?:调节|调整|调|设置|设)(到|为|成|高|大|小|低)(?:百分之)?([0-9零一二三四五六七八九十百两]+)(?:%|个百分点)?/
        ) {
            guard let n = percent(String(m.2)) else { return .invalidVolume }
            switch m.1 {
            case "高", "大": return .adjust(n)
            case "低", "小": return .adjust(-n)
            default:
                guard zh.contains("音量") || zh.contains("声音") else { return nil }
                return .volume(n)
            }
        }
        if let m = s.wholeMatch(of: /(?:set )?(?:the )?volume (?:to )?([0-9]+)(?:%| percent)?/) {
            return percent(String(m.1)).map(Self.volume) ?? .invalidVolume
        }
        guard
            let m = s.wholeMatch(
                of:
                    /(?:打开(?:一下)?|启动|切换到|切到|open |launch |switch to )\s*([\p{L}\p{N}][\p{L}\p{N} +.\p{Pd}]{0,58})/
            )
        else { return nil }
        let name = String(m.1).trimmingCharacters(in: .whitespaces)
        guard
            name.range(of: #"怎么|如何|为什么|然后|之后|并且|是否|能否|可以吗|\b(?:and|then|after)\b"#, options: .regularExpression) == nil
        else { return nil }
        switch name.replacingOccurrences(of: " ", with: "") {
        case "下载", "下载目录", "下载文件夹", "downloads", "downloadsfolder": return .folder(.downloadsDirectory)
        case "桌面", "桌面目录", "桌面文件夹", "desktop", "desktopfolder": return .folder(.desktopDirectory)
        case "文稿", "文档", "文稿目录", "文档目录", "文稿文件夹", "文档文件夹", "documents", "documentsfolder":
            return .folder(.documentDirectory)
        default: return .application(name)
        }
    }

    private static func percent(_ text: String) -> Int? {
        if let n = Int(text) { return (0...100).contains(n) ? n : nil }
        if text == "一百" || text == "百" { return 100 }
        let digits = Array("零一二三四五六七八九")
        let normalized = text.replacingOccurrences(of: "两", with: "二")
        if normalized.count == 1, let c = normalized.first, let n = digits.firstIndex(of: c) {
            return n
        }
        let parts = normalized.components(separatedBy: "十")
        guard parts.count == 2 else { return nil }
        func digit(_ part: String, fallback: Int) -> Int? {
            if part.isEmpty { return fallback }
            guard part.count == 1, let c = part.first, let n = digits.firstIndex(of: c), n > 0 else {
                return nil
            }
            return n
        }
        guard let tens = digit(parts[0], fallback: 1), let ones = digit(parts[1], fallback: 0) else {
            return nil
        }
        return tens * 10 + ones
    }
}
