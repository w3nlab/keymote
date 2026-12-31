import SwiftUI
import SriVibeCore

struct WritingStylesView: View {
    @ObservedObject var model: AppModel
    @State private var apps: [AppRow] = []
    @State private var query = ""

    private struct AppRow: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
        var builtIn: Bool { WritingPreset.style(for: id) != nil }
    }

    private func l(_ zh: String, _ en: String) -> String { model.language == .chinese ? zh : en }

    private func installedURL(_ id: String) -> URL? {
        let urls = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
        // Launch Services may also list copies on other volumes with the same identifier.
        let installed = urls.filter { $0.deletingLastPathComponent().path == "/Applications" }
        if id == "com.todesktop.230313mzl4w4u92" {
            let cursor = URL.applicationDirectory.appending(path: "Cursor.app")
            if Bundle(url: cursor)?.bundleIdentifier == id { return cursor }
        }
        return installed.first ?? urls.first
    }

    private func displayName(_ url: URL) -> String {
        // Localized InfoPlist strings may use a different product name for the
        // same bundle or collapse multiple editions (e.g. both Pages versions).
        url.deletingPathExtension().lastPathComponent
    }

    private func refresh() {
        let workspace = NSWorkspace.shared
        let options = model.voiceOptions
        let custom = Set(options.styles.keys).union(options.tones?.keys.map { $0 } ?? [])
        var seen = Set<String>()
        let ids = custom.filter { WritingPreset.style(for: $0) == nil }.sorted()
            + WritingPreset.common.map(\.bundle) + custom.sorted()
        apps = ids.compactMap { bundle in
            let url = installedURL(bundle)
            guard url != nil || custom.contains(bundle) else { return nil }
            let id = url.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? bundle
            guard seen.insert(id.lowercased()).inserted else { return nil }
            let name = url.map(displayName)
            return AppRow(id: id, name: name ?? id, icon: url.map { workspace.icon(forFile: $0.path) })
        }
    }

    private func reset(_ id: String) {
        var options = model.voiceOptions
        options.styles[id] = nil
        options.tones?[id] = nil
        model.voiceOptions = options
        refresh()
    }

    private func styleSelector(_ id: String) -> some View {
        let browser = WritingPreset.style(for: id) == .general
        let choices = (browser ? ["auto"] : []) + WritingContext.allCases.map(\.rawValue)
        return SettingsSelector(title: l("场景", "Style"), selection: Binding(
            get: {
                if browser && model.voiceOptions.styles[id] == nil { return "auto" }
                return model.voiceOptions.writingStyle(for: id).rawValue
            },
            set: { model.voiceOptions.styles[id] = WritingContext(rawValue: $0) }
        ), choices: choices) { value in
            guard let style = WritingContext(rawValue: value) else { return l("按网站识别", "By website") }
            return l(style.chineseName, style == .coding ? "AI Coding" : style.rawValue.capitalized)
        }
    }

    private func row(_ app: AppRow) -> some View {
        let id = app.id
        let options = model.voiceOptions
        let modified = options.styles[id] != nil || options.tones?[id] != nil
        let action = app.builtIn ? l("恢复默认", "Reset") : l("移除", "Remove")
        return HStack(spacing: 10) {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
            } else {
                Image(systemName: "app").frame(width: 22)
            }
            Text(verbatim: app.name).lineLimit(1).truncationMode(.middle).help(id)
            Spacer()
            styleSelector(id)
            SettingsSelector(title: l("语气", "Tone"), selection: Binding(
                get: { model.voiceOptions.tones?[id] ?? .automatic },
                set: { tone in
                    var tones = model.voiceOptions.tones ?? [:]
                    tones[id] = tone == .automatic ? nil : tone
                    model.voiceOptions.tones = tones
                }
            ), choices: VoiceTone.allCases) { tone in
                switch tone {
                case .automatic: l("自动语气", "Automatic")
                case .concise: l("简洁", "Concise")
                case .formal: l("正式", "Formal")
                case .conversational: l("口语化", "Conversational")
                }
            }
            Button { reset(id) } label: {
                Image(systemName: app.builtIn ? "arrow.counterclockwise" : "minus.circle")
            }
            .buttonStyle(SettingsAction(kind: .icon)).help(action).accessibilityLabel(action)
            .disabled(app.builtIn && !modified)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l("已安装的常用应用自动生效。可调整场景和语气，或恢复默认设置。浏览器默认按网站识别。",
                   "Installed apps use presets automatically. Customize or reset each app. Browsers detect sites by default."))
                .settingsNote()
            SettingsFilterBar(title: l("搜索应用", "Search apps"), query: $query, clearLabel: l("清空搜索", "Clear search")) {
                Button(l("添加其他应用…", "Add another app…")) {
                    guard let app = model.chooseProfileApplication() else { return }
                    if WritingPreset.style(for: app.identifier) == nil && model.voiceOptions.styles[app.identifier] == nil {
                        model.voiceOptions.styles[app.identifier] = WritingContext.detect(app.identifier)
                    }
                    query = ""
                    refresh()
                }
            }
            KMTheme.line.frame(height: 1)
            let matches = apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.id.localizedCaseInsensitiveContains(query) }
            if matches.isEmpty {
                SettingsEmptyState(l("没有匹配的应用", "No matching apps"), symbol: "magnifyingglass")
            }
            ForEach(matches) { app in
                row(app)
            }
        }
        .onAppear { refresh() }
    }
}
