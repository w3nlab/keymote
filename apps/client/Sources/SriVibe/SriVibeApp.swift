import AppKit
import SwiftUI
import SriVibeCore

@main
struct KeymoteApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    private lazy var model = AppModel()
    #if DEBUG
    private var preview: ProjectPreviewSession?
    #endif
    private var statusController: StatusBarController?
    private var windowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--preview-projects") {
            let session = ProjectPreviewSession()
            preview = session
            Task { await session.open() }
            return
        }
        #endif
        applyDockVisibility(model.showsInDock)
        model.onDockVisibilityChanged = { [weak self] visible in self?.applyDockVisibility(visible) }
        applyAppearance(model.appearance)
        model.onAppearanceChanged = { [weak self] appearance in self?.applyAppearance(appearance) }
        windowController = SettingsWindowController(model: model)
        model.team.showWindow = { [weak self] in self?.showMainWindow() }
        statusController = StatusBarController(
            model: model,
            showWindow: { [weak self] in self?.showMainWindow() },
            reconnect: { [weak self] in self?.model.reconnect() }
        )
        VoiceTranscriptionService.clearAbandonedRecordings()
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        if let preview { preview.stop(); return }
        #endif
        model.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        if let preview { preview.show(); return true }
        #endif
        showMainWindow()
        return true
    }

    private func showMainWindow() {
        windowController?.showCentered()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applyDockVisibility(_ visible: Bool) {
        NSApp.setActivationPolicy(visible ? .regular : .accessory)
    }

    private func applyAppearance(_ appearance: AppAppearance) {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
