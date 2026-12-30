#if DEBUG
    import AppKit
    import SwiftUI

    /// Development-only launcher for the real TeamView. Bypasses device/voice
    /// startup, the normal preference domain and the installation keychain.
    @MainActor
    final class ProjectPreviewSession: NSObject, NSWindowDelegate {
        private final class EphemeralSecrets: TeamSecrets {
            private var data = [String: String]()
            func encrypt(_ value: String) throws -> String {
                let id = UUID().uuidString
                data[id] = value
                return id
            }
            func decrypt(_ value: String) throws -> String {
                guard let result = data[value] else { throw TeamError.token }
                return result
            }
        }

        private let suite = "app.keymote.preview." + UUID().uuidString
        private lazy var defaults = UserDefaults(suiteName: suite)!
        private lazy var hub = TeamHub(defaults: defaults, keys: EphemeralSecrets())
        private var window: NSWindow?

        func open() async {
            let environment = ProcessInfo.processInfo.environment
            guard let token = environment["KEYMOTE_PREVIEW_TOKEN"],
                let id = environment["KEYMOTE_PREVIEW_PROJECT"],
                let port = UInt16(environment["KEYMOTE_PREVIEW_PORT"] ?? ""),
                await hub.configure(address: "http://127.0.0.1:\(port)", token: token)
            else { fail() }
            for _ in 0..<200 where !hub.online {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard hub.online, hub.supportsProjects else { fail() }
            hub.selectProject(id)
            for _ in 0..<200 where hub.workspace.details?.id != id || hub.approvals.isEmpty {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard hub.project?.id == id, hub.workspace.details?.bindings.count == 4, hub.approvals.count == 1
            else { fail() }
            hub.section = .assets
            let view = NSHostingView(
                rootView: TeamView(hub: hub, chinese: true).environment(\.locale, Locale(identifier: "zh_CN")))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 910, height: 670),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 730, height: 610)
            window.contentView = view
            window.title = "Keymote · 本机隔离试用 · 关闭后清除示例数据"
            window.delegate = self
            self.window = window
            hub.showWindow = { [weak self] in self?.show() }
            if environment["KEYMOTE_PREVIEW_CHECK"] == "1" {
                for section in TeamHub.Section.allCases {
                    hub.section = section
                    await Task.yield()
                    view.layoutSubtreeIfNeeded()
                    guard view.bounds.width > 0, view.bounds.height > 0 else { fail() }
                    if let folder = environment["KEYMOTE_LAYOUT_DIR"] {
                        let url = URL(fileURLWithPath: folder).appending(path: "team-\(section).png")
                        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail() }
                        view.cacheDisplay(in: view.bounds, to: image)
                        guard let png = image.representation(using: .png, properties: [:]) else { fail() }
                        do {
                            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                                    withIntermediateDirectories: true)
                            try png.write(to: url)
                        } catch { fail() }
                    }
                }
                print(
                    "Temporary SwiftUI workspace loaded with \(hub.project?.teams.count ?? 0) teams and \(hub.approvals.count) approval"
                )
                NSApp.terminate(nil)
            } else {
                NSApp.setActivationPolicy(.regular)
                window.center()
                show()
            }
        }

        private func fail() -> Never {
            stop()
            print("Keymote preview could not connect to its isolated server.")
            exit(1)
        }

        func show() {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
        func stop() {
            hub.disable()
            defaults.removePersistentDomain(forName: suite)
        }
    }
#endif
