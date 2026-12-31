import AppKit
import CoreAudio

/// Serialize media commands off the audio and UI threads. A short recording can
/// end before the pause finishes, so its restore must be queued behind it.
final class RecordingPlayback: @unchecked Sendable {
    static let shared = RecordingPlayback(pause: SystemPlayback.pause)
    typealias Restore = () -> Void
    private let queue = DispatchQueue(label: "app.keymote.recording.playback", qos: .userInitiated)
    private let pause: () -> Restore
    private var owners = Set<UUID>()
    private var restore: Restore?

    init(pause: @escaping () -> Restore) { self.pause = pause }

    final class Lease: Sendable {
        private let controller: RecordingPlayback
        private let id: UUID

        init(_ controller: RecordingPlayback = .shared) {
            self.controller = controller
            id = controller.begin()
        }

        deinit { controller.end(id) }
    }

    func begin() -> UUID {
        let id = UUID()
        queue.async { [self] in
            owners.insert(id)
            if owners.count == 1 { restore = pause() }
        }
        return id
    }

    func end(_ id: UUID) {
        queue.async { [self] in
            guard owners.remove(id) != nil, owners.isEmpty else { return }
            restore?()
            restore = nil
        }
    }

    func shutdown() {
        queue.sync {
            owners.removeAll()
            restore?()
            restore = nil
        }
    }
}

private enum SystemPlayback {
    static func pause() -> RecordingPlayback.Restore {
        var players: [RecordingPlayback.Restore] = []
        var unhandled = activeOutputs()
        guard !unhandled.isEmpty else { return {} }
        for pid in unhandled {
            guard let player = PlayerMenu(pid: pid), player.press(pausing: true) else { continue }
            unhandled.remove(pid)
            players.append { _ = player.press(pausing: false) }
        }
        if !unhandled.isEmpty, let media = NowPlaying.current(), media.playing,
           unhandled.contains(media.pid), media.send(pause: true) {
            unhandled.remove(media.pid)
            players.append {
                guard let current = NowPlaying.current(), !current.playing,
                      current.pid == media.pid, !media.app.isTerminated else { return }
                _ = current.send(pause: false)
            }
        }
        // A stream without a transport (e.g. a live webcast) can only be silenced.
        let mute = unhandled.isEmpty ? nil : OutputMute.acquire()
        return {
            mute?.restore()
            for resume in players { resume() }
        }
    }

    private static func activeOutputs() -> Set<pid_t> {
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
        guard !app.isTerminated, let command = Self.symbol("MRMediaRemoteSendCommand", as: Command.self) else { return false }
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
