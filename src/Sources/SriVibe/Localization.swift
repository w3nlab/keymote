import Foundation
import SriVibeCore

enum L10n {
    static func text(_ key: String, _ language: AppLanguage) -> String {
        let english: [String: String] = [
            "searchingRemotes": "Searching for paired remotes", "remoteReady": "Remote input ready", "selectRemote": "Select a remote", "remoteDisconnected": "Remote disconnected", "remoteUnavailable": "Remote unavailable or Input Monitoring permission required", "mircIsolationFailed": "Could not isolate MIRC keyboard input; reconnect and check Accessibility permission",
            "device": "Settings", "mappings": "Mappings", "permissions": "Permissions", "diagnostics": "Diagnostics",
            "supportedRemote": "Supported remote", "activeRemote": "Active remote", "noRemote": "No remote selected", "reconnect": "Reconnect selected remote",
            "application": "Application", "showInDock": "Show Keymote in the Dock", "language": "Language", "appearance": "Appearance",
            "hold": "Hold", "longPress": "Long press: %lld ms", "doubleTapInterval": "Double-tap interval: %lld ms", "doubleTap": "Double tap", "status": "Status",
            "editing": "Editing: %@", "automaticMappings": "Mappings are selected automatically from the frontmost app.", "currentlyActive": "Currently active: %@",
            "inputGranted": "Input Monitoring granted", "inputRequired": "Input Monitoring required", "inputDescription": "Allows Keymote to receive paired remote HID button events.",
            "accessibilityGranted": "Accessibility granted", "accessibilityRequired": "Accessibility required", "accessibilityDescription": "Allows Keymote to send configured keyboard actions to the frontmost application.",
            "requestPermissions": "Request permissions", "refresh": "Refresh", "runtimeStatus": "Runtime status", "currentProfile": "Current profile: %@", "noDiagnostics": "No diagnostic events yet.", "copyDiagnostics": "Copy",
            "v1Scope": "Voice uses the selected microphone and transcribes locally or with your chosen cloud provider.", "tap": "Tap", "holdAction": "Hold",
            "default": "Default", "playPause": "Play / Pause", "noAction": "No action", "up": "Up arrow", "down": "Down arrow", "left": "Left arrow", "right": "Right arrow", "return": "Return", "escape": "Escape", "delete": "Delete",
            "nextTab": "Next terminal tab", "previousTab": "Previous terminal tab", "switchApp": "Switch application", "exitSwitcher": "Exit application switcher", "activateChatGPT": "Activate ChatGPT",
            "system": "Follow System", "light": "Light", "dark": "Dark", "english": "English", "chinese": "中文",
            "openSettings": "Open Settings…", "quit": "Quit Keymote", "waiting": "Waiting for a paired remote", "diagnosticMode": "Diagnostic input mode — no actions are injected", "connected": "Connected: %@", "accessibilityNeeded": "Accessibility permission is required to perform actions", "diagnosticsCopied": "Diagnostics copied to clipboard"
        ]
        let chinese: [String: String] = [
            "searchingRemotes": "正在查找已配对的遥控器", "remoteReady": "遥控器输入已就绪", "selectRemote": "请选择遥控器", "remoteDisconnected": "遥控器已断开", "remoteUnavailable": "遥控器不可用或需要输入监控权限", "mircIsolationFailed": "无法隔离 MIRC 原生按键，请检查辅助功能权限后重新连接",
            "device": "应用设置", "mappings": "按键映射", "permissions": "权限", "diagnostics": "诊断",
            "supportedRemote": "支持的遥控器", "activeRemote": "当前遥控器", "noRemote": "未选择遥控器", "reconnect": "重新连接当前遥控器",
            "application": "应用", "showInDock": "在 Dock 中显示 Keymote", "language": "语言", "appearance": "外观",
            "hold": "长按", "longPress": "长按：%lld 毫秒", "doubleTapInterval": "双击间隔：%lld 毫秒", "doubleTap": "双击", "status": "状态",
            "editing": "正在编辑：%@", "automaticMappings": "会根据前台应用自动选择按键映射。", "currentlyActive": "当前生效：%@",
            "inputGranted": "已授予输入监控权限", "inputRequired": "需要输入监控权限", "inputDescription": "允许 Keymote 接收已配对遥控器的 HID 按键事件。",
            "accessibilityGranted": "已授予辅助功能权限", "accessibilityRequired": "需要辅助功能权限", "accessibilityDescription": "允许 Keymote 向前台应用发送已配置的按键操作。",
            "requestPermissions": "请求权限", "refresh": "刷新", "runtimeStatus": "运行状态", "currentProfile": "当前 Profile：%@", "noDiagnostics": "暂无诊断事件。", "copyDiagnostics": "复制",
            "v1Scope": "语音输入使用所选麦克风，可在本机或通过所选云端服务转写。", "tap": "轻按", "holdAction": "长按",
            "default": "默认", "playPause": "播放 / 暂停", "noAction": "无操作", "up": "上方向键", "down": "下方向键", "left": "左方向键", "right": "右方向键", "return": "回车", "escape": "退出", "delete": "删除",
            "nextTab": "下一个终端标签页", "previousTab": "上一个终端标签页", "switchApp": "切换应用", "exitSwitcher": "退出应用切换", "activateChatGPT": "激活 ChatGPT",
            "system": "跟随系统", "light": "浅色", "dark": "深色", "english": "English", "chinese": "中文",
            "openSettings": "打开设置…", "quit": "退出 Keymote", "waiting": "正在等待已配对的遥控器", "diagnosticMode": "诊断输入模式 — 不会发送任何操作", "connected": "已连接：%@", "accessibilityNeeded": "执行操作需要辅助功能权限", "diagnosticsCopied": "诊断信息已复制到剪贴板"
        ]
        return (language.resolved() == .chinese ? chinese : english)[key] ?? english[key] ?? key
    }

    static func format(_ key: String, _ language: AppLanguage, _ arguments: CVarArg...) -> String {
        String(format: text(key, language), arguments: arguments)
    }
}

extension VoiceMode {
    func title(_ language: AppLanguage) -> String {
        let zh = language == .chinese
        switch self {
        case .dictate: return zh ? "听写" : "Dictation"
        case .translate: return zh ? "翻译" : "Translation"
        case .code: return zh ? "代码输入" : "Code input"
        case .edit: return zh ? "修改" : "Edit"
        }
    }
}

extension VoiceFormatting {
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .automatic: language == .chinese ? "自动" : "Automatic"
        case .plainText: language == .chinese ? "纯文本" : "Plain text"
        case .markdown: "Markdown"
        }
    }
}

extension L10n {
    static func delivery(_ value: String, _ language: AppLanguage) -> String {
        let zh = language == .chinese
        switch value {
        case "pending": return zh ? "暂未写入" : "Not yet inserted"
        case "noField": return zh ? "无输入框" : "No input field"
        case "verified": return zh ? "已写入" : "Inserted"
        case "reviewTerminal": return zh ? "待确认终端" : "Review terminal"
        case "pasteSent": return zh ? "已发送粘贴" : "Paste sent"
        case "attempted": return zh ? "写入待确认" : "Insertion unconfirmed"
        case "unsafe": return zh ? "无法写入" : "Unavailable"
        default: return value
        }
    }

    static func error(_ error: Error, _ language: AppLanguage) -> String {
        let zh = language.resolved() == .chinese
        if let problem = error as? AssistantProblem { return problem.message(chinese: zh) }
        if let error = error as? VoiceTranscriptionError {
            switch error {
            case .busy: return zh ? "已有录音正在进行" : "Recording in progress"
            case .deviceChanged: return zh ? "音频设备已切换，请重新录音" : "Audio device changed. Record again."
            case .microphoneDenied: return zh ? "请授予麦克风权限" : "Microphone permission is required"
            case .noInput: return zh ? "没有可用的麦克风" : "No microphone is available"
            case .notRecording: return zh ? "当前没有录音" : "No recording is in progress"
            case .unexpectedLanguage: return zh ? "识别语言与中文设置不符" : "Transcription does not match Chinese input"
            case .emptyRecording: return zh ? "未识别到内容" : "No speech detected"
            }
        }
        guard zh else { return error.localizedDescription }
        if let error = error as? CloudModelError {
            switch error {
            case .notConfigured(let service): return "尚未配置 \(service.title)"
            case .unsupportedCapability(let service): return "\(service.title) 不支持语音转写"
            case .invalidResponse: return "模型结果为空或不完整"
            case .http(let code): return "模型请求失败（HTTP \(code)）"
            case .transport(.timedOut, _): return "网络请求超时"
            case .transport(let code, _): return "网络连接失败（\(code.rawValue)）"
            }
        }
        if let error = error as? SecretStoreError {
            switch error {
            case .encryptionFailed: return "无法加密云端密钥"
            case .decryptionFailed: return "无法在此 Mac 上解密云端密钥"
            case .keychain(let code): return "钥匙串错误（\(code)）"
            }
        }
        if error is VoiceModelCheck.CheckError { return "无法合成测试语音，请检查系统是否安装了英语语音。" }
        return error.localizedDescription
    }
}
