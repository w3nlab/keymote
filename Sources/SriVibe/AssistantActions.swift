import AppKit
import CoreAudio
import SriVibeCore

extension AssistantIntent {
    func localCommand(_ text: String) -> AssistantCommand? {
        // "current" also matches the generic web heuristic. Named searches always keep their route.
        if self == .answer { return AssistantCommand.parse(text) }
        if self == .web && AssistantCommand.parse(text) == .summarizePage { return .summarizePage }
        return nil
    }
}

struct ActionFeedback {
    let text: String
    let succeeded: Bool
    let suggestion: String?
    init(_ text: String, succeeded: Bool = true, suggestion: String? = nil) {
        self.suggestion = suggestion
        self.text = text
        self.succeeded = succeeded
    }
}

@MainActor
enum AssistantActions {
    static var output: AudioDeviceID? {
        VoiceAudio.read(
            AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
            AudioDeviceID(0))
    }

    static func run(
        _ command: AssistantCommand, target: VoiceTarget?, device: AudioDeviceID?, chinese: Bool
    ) async -> ActionFeedback {
        func result(_ zh: String, _ en: String, _ ok: Bool = true) -> ActionFeedback {
            ActionFeedback(chinese ? zh : en, succeeded: ok)
        }
        let unavailable = result("请在目标窗口按 Fn + 空格", "Use Fn + Space in the target window", false)
        guard !Task.isCancelled else { return unavailable }
        switch command {
        case .application(let name):
            let candidates = installedApplications()
            let matches = applications(named: name, in: candidates)
            if matches.isEmpty {
                let suggestion = closestName(to: name, in: candidates)
                return ActionFeedback(
                    chinese ? "未找到应用「\(name)」" : "App not found: “\(name)”",
                    succeeded: false, suggestion: suggestion)
            }
            if matches.count > 1 {
                let options = matches.map { $0.deletingPathExtension().lastPathComponent }.sorted().prefix(3)
                    .joined(separator: chinese ? "、" : ", ")
                return result("匹配到多个应用，请说完整名称：\(options)", "Use a full app name: \(options)", false)
            }
            guard let url = matches.first, let bundle = Bundle(url: url)?.bundleIdentifier else {
                return result("无法唯一确认应用「\(name)」", "Cannot uniquely identify “\(name)”", false)
            }
            guard !Task.isCancelled else { return unavailable }
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                guard app.bundleIdentifier == bundle else {
                    return result("无法确认应用", "Could not verify app", false)
                }
                let label = app.localizedName ?? name
                return app.isActive
                    ? result("已打开 " + label, "Opened " + label)
                    : result("已请求打开 " + label, "Requested " + label)
            } catch { return result("应用打开失败", "Could not open app", false) }
        case .folder(let directory):
            guard let url = FileManager.default.urls(for: directory, in: .userDomainMask).first,
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                NSWorkspace.shared.open(url)
            else { return result("无法打开目录", "Could not open folder", false) }
            return result("已请求打开目录", "Requested folder")
        case .tab(let next):
            guard let target, target.matchesOriginalWindow else { return unavailable }
            let profile = AppProfile.forBundleIdentifier(target.bundle)
            guard
                profile.supportsTabs || ["com.apple.Safari", "org.mozilla.firefox"].contains(target.bundle)
            else {
                return result("当前应用不支持切换标签页", "Tab switching unavailable", false)
            }
            guard AXIsProcessTrusted(),
                ActionExecutor.sendTab(next: next, profile: profile, pid: target.pid)
            else {
                return result("无法切换，请检查辅助功能权限", "Check Accessibility permission", false)
            }
            return next
                ? result("已请求切换到下一页", "Next tab requested") : result("已请求切换到上一页", "Previous tab requested")
        case .summarizePage: return unavailable
        case .invalidVolume: return result("音量范围为 0–100%", "Use a volume of 0–100%", false)
        case .mute, .volume, .adjust: break
        }
        guard let device, device != kAudioObjectUnknown, output == device else {
            return result("音频输出设备已改变", "Audio output changed", false)
        }
        let unsupported = result("无法调整此设备，请检查输出设置", "Output control unavailable", false)
        if case .mute(let muted) = command {
            func readMute() -> UInt32? {
                VoiceAudio.read(
                    device, kAudioDevicePropertyMute, UInt32(0), scope: kAudioDevicePropertyScopeOutput)
            }
            guard let old = readMute() else { return unsupported }
            var value: UInt32 = muted ? 1 : 0
            if old != value {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
                guard AudioObjectSetPropertyData(device, &address, 0, nil, 4, &value) == noErr,
                    readMute() == value
                else { return unsupported }
            }
            return muted ? result("已静音", "Muted") : result("已取消静音", "Unmuted")
        }
        guard let old = VoiceAudio.Attenuation.volume(device) else { return unsupported }
        let amount: Float
        switch command {
        case .volume(let n): amount = Float(n) / 100
        case .adjust(let n): amount = max(0, min(1, old + Float(n) / 100))
        default: return unsupported
        }
        guard VoiceAudio.Attenuation.set(device, amount),
            let actual = VoiceAudio.Attenuation.volume(device), actual.isFinite
        else { return unsupported }
        let percent = String(Int((actual * 100).rounded())) + "%"
        return result("音量 " + percent, "Volume " + percent)
    }

    private static func key(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace }
    }

    static func applicationKey(_ name: String) -> String {
        let normalized = key(name)
        switch normalized {
        case "电报": return "telegram"
        case "小火箭": return "shadowrocket"
        case "辛迪", "辛蒂": return "cindy"
        case "vscode", "vs-code", "vscode编辑器", "visualstudiocode编辑器": return "visualstudiocode"
        case "访达": return "finder"
        case "系统设置": return "systemsettings"
        case "谷歌浏览器", "google浏览器": return "googlechrome"
        default: break
        }
        // Only strip browser qualifiers for known browsers, never arbitrary app names.
        var browser = normalized
        if let suffix = ["浏览器", "browser"].first(where: { browser.hasSuffix($0) }) {
            browser.removeLast(suffix.count)
        }
        switch browser {
        case "chrome", "googlechrome", "谷歌chrome": return "googlechrome"
        case "edge", "microsoftedge", "微软edge": return "microsoftedge"
        case "safari": return "safari"
        case "firefox", "火狐": return "firefox"
        default: return normalized
        }
    }

    private static func installedApplications() -> [URL] {
        let fm = FileManager.default
        var candidates = NSWorkspace.shared.runningApplications.compactMap {
            $0.activationPolicy == .regular ? $0.bundleURL : nil
        }
        let roots = fm.urls(
            for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
        for root in roots + roots.map({ $0.appendingPathComponent("Utilities") }) {
            candidates +=
                (try? fm.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        return Array(
            Set(
                candidates.filter { $0.pathExtension == "app" }
                    .map { $0.resolvingSymlinksInPath().standardizedFileURL }))
    }

    private static func withoutDashes(_ text: String) -> String {
        text.filter { !$0.unicodeScalars.allSatisfy { $0.properties.isDash } }
    }

    private static func spokenKey(_ name: String) -> String {
        var spoken = name.trimmingCharacters(in: .whitespaces)
        if let suffix = [".app", " app", "这个应用", "应用程序", "应用", "软件"].first(where: {
            spoken.lowercased().hasSuffix($0) && spoken.count > $0.count
        }) {
            spoken.removeLast(suffix.count)
        }
        return withoutDashes(applicationKey(spoken))
    }

    // Prefer exact names, including apps whose real names end in "App".
    static func applications(named name: String, in urls: [URL]? = nil) -> [URL] {
        let candidates = urls ?? installedApplications()
        let wanted = applicationKey(name)
        let spoken = spokenKey(name)
        var exact = [URL]()
        var alternate = [URL]()
        for url in candidates {
            let localized = FileManager.default.displayName(atPath: url.path)
            let labels = [
                url.deletingPathExtension().lastPathComponent,
                localized.hasSuffix(".app") ? String(localized.dropLast(4)) : localized,
            ].map(key)
            if labels.contains(wanted) {
                exact.append(url)
            } else if !spoken.isEmpty && labels.contains(where: { withoutDashes($0) == spoken }) {
                alternate.append(url)
            }
        }
        if !exact.isEmpty { return exact }
        if !alternate.isEmpty { return alternate }
        guard let description = AppDescription(name) else { return [] }
        return candidates.filter { url in
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                description.matchesVendor(id), let info = bundle.infoDictionary
            else { return false }
            return description.matchesRole(info)
        }
    }

    // Near matches are only shown to the user. Never launch one without confirmation.
    static func closestName(to name: String, in urls: [URL]) -> String? {
        let query = Array(spokenKey(name))
        guard (5...60).contains(query.count) else { return nil }
        let limit = query.count >= 8 ? 2 : 1
        var best = limit + 1
        var suggestion: String?
        for url in urls {
            let label = url.deletingPathExtension().lastPathComponent
            let candidate = spokenKey(label)
            guard abs(query.count - candidate.count) <= limit else { continue }
            var row = Array(0...query.count)
            for c in candidate {
                var next = [row[0] + 1]
                for (i, q) in query.enumerated() {
                    next.append(min(next[i] + 1, row[i + 1] + 1, row[i] + (c == q ? 0 : 1)))
                }
                row = next
            }
            let distance = row[query.count]
            if distance < best {
                best = distance
                suggestion = label
            } else if distance == best {
                suggestion = nil
            }
        }
        return suggestion
    }
}

/// Match a vendor and a declared capability, independently of the app's product name.
struct AppDescription {
    private enum Role { case editor, codeEditor, browser }
    private let vendor: String
    private let role: Role

    init?(_ name: String) {
        let text = name.lowercased().filter { !$0.isWhitespace }
        let roles: [(String, Role)] = [
            ("代码编辑器", .codeEditor), ("编程编辑器", .codeEditor), ("codeeditor", .codeEditor),
            ("文本编辑器", .editor), ("文字编辑器", .editor), ("texteditor", .editor),
            ("编辑器", .editor), ("editor", .editor), ("浏览器", .browser), ("browser", .browser),
        ]
        guard let (suffix, role) = roles.first(where: { text.hasSuffix($0.0) }) else { return nil }
        var maker = String(text.dropLast(suffix.count))
        for qualifier in ["公司开发的", "开发的", "出品的", "公司的", "的"] where maker.hasSuffix(qualifier) {
            maker.removeLast(qualifier.count)
            break
        }
        let vendors = ["微软": "microsoft", "苹果": "apple", "谷歌": "google"]
        vendor = vendors[maker] ?? maker
        guard vendor.count >= 2, vendor.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        self.role = role
    }

    func matchesVendor(_ identifier: String) -> Bool {
        let parts = identifier.lowercased().split(separator: ".")
        return parts.count >= 3 && parts[1] == vendor
    }

    func matchesRole(_ info: [String: Any]) -> Bool {
        if role == .browser {
            let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
            let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
            return schemes.isSuperset(of: ["http", "https"])
        }
        let types = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let code: Set<String> = [
            "c", "cpp", "h", "swift", "js", "ts", "py", "go", "rs", "java", "cs", "public.source-code",
        ]
        let plain: Set<String> = [
            "txt", "md", "rtf", "public.text", "public.plain-text", "public.utf8-plain-text", "public.rtf",
        ]
        return types.contains { entry in
            guard entry["CFBundleTypeRole"] as? String == "Editor" else { return false }
            let extensions = entry["CFBundleTypeExtensions"] as? [String] ?? []
            let contentTypes = entry["LSItemContentTypes"] as? [String] ?? []
            return (extensions + contentTypes).contains {
                let format = $0.lowercased()
                return code.contains(format) || (role == .editor && plain.contains(format))
            }
        }
    }
}
