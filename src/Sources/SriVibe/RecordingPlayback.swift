import AppKit
import CoreAudio
import OSLog

/// Serialize media commands off the audio and UI threads. A short recording can
/// end before the pause finishes, so its restore must be queued behind it.
final class RecordingPlayback: @unchecked Sendable {
    static let shared = RecordingPlayback(resumeDelay: .milliseconds(350), pause: SystemPlayback.pause)
    typealias Restore = () -> Void
    private let queue = DispatchQueue(label: "app.keymote.recording.playback", qos: .userInitiated)
    private let pause: (SystemPlayback.OutputSnapshot?) -> Restore?
    private var owners = Set<UUID>()
    private var restore: Restore?

    private let resumeDelay: DispatchTimeInterval
    private var pendingResume: UUID?

    init(resumeDelay: DispatchTimeInterval = .nanoseconds(0),
         pause: @escaping (SystemPlayback.OutputSnapshot?) -> Restore?) {
        self.resumeDelay = resumeDelay
        self.pause = pause
    }

    final class Lease: Sendable {
        private let controller: RecordingPlayback
        private let id: UUID

        init(_ controller: RecordingPlayback = .shared, beforeInput: SystemPlayback.OutputSnapshot? = nil) {
            self.controller = controller
            id = controller.begin(beforeInput: beforeInput)
        }

        func inputReady() { controller.inputReady(id) }

        deinit { controller.end(id) }
    }

    func begin(beforeInput: SystemPlayback.OutputSnapshot? = nil) -> UUID {
        let id = UUID()
        queue.async { [self] in
            owners.insert(id)
            pendingResume = nil
            guard restore == nil, owners.count == 1 else { return }
            restore = pause(beforeInput)
            if restore == nil { retryIfEmpty(id, after: .milliseconds(240)) }
        }
        return id
    }

    // Bluetooth can take over a second to switch from playback to capture.
    // Recheck on the actual engine handoff, independent of the warmup duration.
    func inputReady(_ id: UUID) {
        queue.async { [self] in
            guard owners.contains(id), restore == nil else { return }
            restore = pause(nil)
            if restore == nil { retryIfEmpty(id, after: .milliseconds(400)) }
        }
    }

    private func retryIfEmpty(_ id: UUID, after delay: DispatchTimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard owners.contains(id), restore == nil else { return }
            restore = pause(nil)
        }
    }

    func end(_ id: UUID) {
        queue.async { [self] in
            guard owners.remove(id) != nil, owners.isEmpty else { return }
            // Let Bluetooth leave capture mode before playing. A new recording
            // during this grace period inherits the original pause.
            if resumeDelay == .nanoseconds(0) { resume(); return }
            pendingResume = id
            queue.asyncAfter(deadline: .now() + resumeDelay) { [self] in
                guard pendingResume == id, owners.isEmpty else { return }
                resume()
            }
        }
    }

    private func resume() {
        pendingResume = nil
        restore?()
        restore = nil
    }

    func shutdown() {
        queue.sync {
            owners.removeAll()
            resume()
        }
    }
}

enum SystemPlayback {
    // Chromium exposes the browser to Now Playing but runs its audio in a child
    // process. Never mute the hardware for an output that we already paused.
    static func belongs(_ output: pid_t, to player: pid_t, parent: (pid_t) -> pid_t?) -> Bool {
        var pid = output
        for _ in 0..<8 {
            if pid == player { return true }
            guard let next = parent(pid), next > 1, next != pid else { return false }
            pid = next
        }
        return false
    }

    private static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static let log = Logger(subsystem: "app.keymote.remote", category: "RecordingPlayback")

    // MediaRemote can report no PID to a signed app even when Chrome is
    // playing. Only use the global transport if one browser owns every stream.
    static func exclusiveBrowser(outputs: Set<pid_t>, browsers: [pid_t],
                                 parent: (pid_t) -> pid_t?) -> pid_t? {
        guard !outputs.isEmpty else { return nil }
        return browsers.first { browser in
            outputs.allSatisfy { belongs($0, to: browser, parent: parent) }
        }
    }

    private static func browser(for outputs: Set<pid_t>) -> NSRunningApplication? {
        let apps = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser"]
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        guard let pid = exclusiveBrowser(outputs: outputs, browsers: apps.map(\.processIdentifier),
                                         parent: parentPID) else { return nil }
        return apps.first { $0.processIdentifier == pid }
    }

    static func mayResumeBrowser(pid: pid_t, current: (pid: pid_t, playing: Bool)?,
                                 outputs: Set<pid_t>, parent: (pid_t) -> pid_t?) -> Bool {
        if let current { return current.pid == pid && !current.playing }
        return outputs.allSatisfy { belongs($0, to: pid, parent: parent) }
    }

    // Read only process IDs on Fn-down. No player command is issued until the
    // shortcut is confirmed and the destination passes the secure-field check.
    struct OutputSnapshot: Sendable {
        let outputs: Set<pid_t>
        let time: ContinuousClock.Instant

        init(outputs: Set<pid_t> = activeOutputs(), time: ContinuousClock.Instant = .now) {
            self.outputs = outputs
            self.time = time
        }

        func candidates(live: Set<pid_t>, now: ContinuousClock.Instant = .now) -> Set<pid_t> {
            guard live.isEmpty, now - time < .seconds(2) else { return live }
            return outputs
        }
    }

    static func pause(beforeInput: OutputSnapshot?) -> RecordingPlayback.Restore? {
        var players: [RecordingPlayback.Restore] = []
        var unhandled = activeOutputs()
        let candidates = beforeInput?.candidates(live: unhandled) ?? unhandled
        let session = NowPlaying.current()
        if let media = session, media.playing, media.send(pause: true) {
            log.info("Pause accepted via system player")
            unhandled = unhandled.filter { !belongs($0, to: media.pid, parent: parentPID) }
            players.append {
                guard let current = NowPlaying.current(), !current.playing,
                      current.pid == media.pid, !media.app.isTerminated else { return }
                _ = current.send(pause: false)
            }
        } else if session == nil, let app = browser(for: candidates),
                  NowPlaying.sendToSystem(pause: true) {
            // Explicit Pause/Play only. A paused browser may hold its output
            // stream open for seconds, so polling it and toggling would oscillate.
            log.notice("Browser pause sent; pre-capture snapshot: \(unhandled.isEmpty)")
            return {
                guard !app.isTerminated else { return }
                let current = NowPlaying.current().map { (pid: $0.pid, playing: $0.playing) }
                guard mayResumeBrowser(pid: app.processIdentifier, current: current,
                                       outputs: activeOutputs(), parent: parentPID) else {
                    log.info("Skipped browser resume after player change")
                    return
                }
                let accepted = NowPlaying.sendToSystem(pause: false)
                log.info("Browser resume accepted: \(accepted)")
            }
        }
        for pid in unhandled {
            guard let player = PlayerMenu(pid: pid), player.press(pausing: true) else { continue }
            unhandled.remove(pid)
            players.append { _ = player.press(pausing: false) }
        }
        guard !players.isEmpty || !unhandled.isEmpty else {
            log.notice("No active audio output at pause check")
            return nil
        }
        let mute = unhandled.isEmpty ? nil : OutputMute.acquire()
        if !unhandled.isEmpty { log.info("Fallback output mute acquired: \(mute != nil)") }
        guard !players.isEmpty || mute != nil else { return nil }
        return {
            mute?.restore()
            for resume in players { resume() }
        }
    }

    fileprivate static func activeOutputs() -> Set<pid_t> {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Set(objects.compactMap { object -> pid_t? in
            guard VoiceAudio.read(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1,
                  let pid = VoiceAudio.read(object, kAudioProcessPropertyPID, pid_t(0)),
                  pid > 0, pid != getpid() else { return nil }
            return pid
        })
    }
}

/// Use explicit Pause/Resume menu actions, never a blind play/pause keystroke.
private struct PlayerMenu {
    let app: NSRunningApplication
    let root: AXUIElement
    let window: AXUIElement?
    let title: String?

    init?(pid: pid_t) {
        guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: pid),
              let bundle = app.bundleIdentifier,
              ["com.apple.Music", "com.apple.TV", "com.apple.QuickTimePlayerX", "com.spotify.client",
               "com.colliderli.iina", "org.videolan.vlc", "com.apple.podcasts"].contains(bundle) else { return nil }
        self.app = app
        root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        window = root.element(kAXMainWindowAttribute)
        title = window?.attribute(kAXTitleAttribute) as? String
    }

    func press(pausing: Bool) -> Bool {
        guard !app.isTerminated, let bar = root.element(kAXMenuBarAttribute) else { return false }
        if !pausing, let window {
            guard let current = root.element(kAXMainWindowAttribute), CFEqual(current, window),
                  current.attribute(kAXTitleAttribute) as? String == title else { return false }
        }
        func children(_ item: AXUIElement) -> [AXUIElement] {
            item.attribute(kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        let actions = pausing ? ["Pause", "暂停", "暫停"] : ["Play", "Resume", "播放", "继续", "继续播放", "繼續", "繼續播放"]
        for item in children(bar) {
            guard let name = item.attribute(kAXTitleAttribute) as? String,
                  ["Playback","Controls","Control","播放","控制","控制项","控制項","播放控制"].contains(name),
                  let menu = children(item).first else { continue }
            for command in children(menu) {
                guard let label = command.attribute(kAXTitleAttribute) as? String,
                      actions.contains(label), command.attribute(kAXEnabledAttribute) as? Bool == true else { continue }
                return AXUIElementPerformAction(command, kAXPressAction as CFString) == .success
            }
        }
        return false
    }
}

/// Optional system transport for browsers and players with no menu. Some macOS
/// releases restrict Now Playing reads. Never guess the active player on failure.
private struct NowPlaying {
    private typealias QueryPID = @convention(c) (DispatchQueue, @escaping @convention(block) (pid_t) -> Void) -> Void
    private typealias QueryPlaying = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias Command = @convention(c) (Int32, CFDictionary?) -> Bool
    private static let framework = Bundle(path: "/System/Library/PrivateFrameworks/MediaRemote.framework")
    let app: NSRunningApplication
    let playing: Bool
    var pid: pid_t { app.processIdentifier }

    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let framework, framework.load(), let raw = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(raw, to: T.self)
    }

    static func current() -> Self? {
        guard let queryPID = symbol("MRMediaRemoteGetNowPlayingApplicationPID", as: QueryPID.self),
              let queryPlaying = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying", as: QueryPlaying.self) else { return nil }
        let queue = DispatchQueue(label: "app.keymote.recording.transport")
        let done = DispatchSemaphore(value: 0)
        var pid: pid_t = 0
        var playing = false
        queryPID(queue) { value in
            pid = value
            queryPlaying(queue) { state in
                playing = state
                done.signal()
            }
        }
        guard done.wait(timeout: .now() + .milliseconds(150)) == .success, pid > 0,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return Self(app: app, playing: playing)
    }

    func send(pause: Bool) -> Bool {
        !app.isTerminated && Self.sendToSystem(pause: pause)
    }

    static func sendToSystem(pause: Bool) -> Bool {
        guard let command = Self.symbol("MRMediaRemoteSendCommand", as: Command.self) else { return false }
        return command(pause ? 1 : 0, nil)
    }
}

private struct OutputMute {
    let device: AudioDeviceID
    static func acquire() -> Self? {
        guard let device = VoiceAudio.read(AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)), device != 0 else { return nil }
        let mute = Self(device: device)
        guard mute.value == 0, mute.set(1) else { return nil }
        return mute
    }

    private var value: UInt32? {
        VoiceAudio.read(device, kAudioDevicePropertyMute, UInt32(0), scope: kAudioDevicePropertyScopeOutput)
    }

    private func set(_ flag: UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var flag = flag
        return AudioObjectSetPropertyData(device, &address, 0, nil, 4, &flag) == noErr
    }

    func restore() {
        if value == 1 { _ = set(0) }
    }
}
