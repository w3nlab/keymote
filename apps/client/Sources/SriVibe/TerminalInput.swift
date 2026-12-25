import AppKit
import os

/// Local metadata only. No terminal contents or dictated text enter the probe.
struct TerminalInput: Equatable, Sendable {
    let pane: String
    let pid: Int
    let program: String

    private static let logger = Logger(subsystem: "app.keymote.remote", category: "terminal")
    private static let editors: Set<String> = ["codex", "claude", "opencode", "gemini", "aider"]

    static func parse(_ data: Data, location: String, rex: Bool) -> TerminalInput? {
        if rex {
            struct Snapshot: Decodable {
                let block: String
                let pid: Int
                let name: String
                let bracketed: Bool
            }
            guard let s = try? JSONDecoder().decode(Snapshot.self, from: data),
                  s.bracketed, !s.block.isEmpty, s.pid > 0, editors.contains(s.name) else { return nil }
            return TerminalInput(pane: location + "/" + s.block, pid: s.pid, program: s.name)
        }

        // ps reports the terminal's foreground process group in tpgid. A
        // background agent or a suspended editor must not authorize a paste.
        let processes = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> TerminalInput? in
            let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard fields.count == 4, fields[0] == fields[1], let pid = Int(fields[2]), pid > 0 else { return nil }
            let name = URL(fileURLWithPath: String(fields[3])).lastPathComponent
            return TerminalInput(pane: location, pid: pid, program: name)
        }
        guard processes.count == 1, let process = processes.first, editors.contains(process.program) else { return nil }
        return process
    }

    @MainActor static func capture(bundle: String, pid: pid_t) async -> TerminalInput? {
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return await inspect(bundle: bundle)
    }

    @MainActor static func inspect(bundle: String) async -> TerminalInput? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return nil }
        let query: String
        let rex = bundle == "com.superlogical.rex"
        switch bundle {
        case "com.superlogical.rex":
            query = """
            tell application id "com.superlogical.rex"
                set activeSession to current session
                if activeSession is missing value then return ""
                if remote of activeSession then return ""
                return id of activeSession
            end tell
            """
        case "io.appmakes.otty", "com.apple.terminal":
            query = "tell application id \"\(bundle)\" to return tty of selected tab of front window"
        case "com.googlecode.iterm2":
            query = "tell application id \"com.googlecode.iterm2\" to return tty of current session of current window"
        default: return nil
        }
        var error: NSDictionary?
        guard let location = NSAppleScript(source: "with timeout of 2 seconds\n\(query)\nend timeout")?
            .executeAndReturnError(&error).stringValue, !location.isEmpty else {
            let code = error?[NSAppleScript.errorNumber] as? Int ?? 0
            logger.notice("Terminal location unavailable, event status \(code)")
            return nil
        }
        return await Task.detached(priority: .userInitiated) { probe(location, rex: rex) }.value
    }

    // Rex's scripting bridge qualifies session IDs with the host UUID.
    // The CLI expects the local session ID. capture rejects remote sessions
    // before normalization, and pane identity keeps the original host prefix.
    static func rexSessionID(_ location: String) -> String? {
        let parts = location.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && UUID(uuidString: String(parts[0])) != nil),
              let raw = parts.last else { return nil }
        let value = raw.hasPrefix("session:") ? raw.dropFirst("session:".count) : raw
        guard let uuid = UUID(uuidString: String(value)) else { return nil }
        return "session:" + uuid.uuidString.lowercased()
    }

    private static func configureRex(_ process: Process) {
        process.executableURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
    }

    func rexEvent(_ text: String) -> (session: String, data: Data)? {
        guard let separator = pane.lastIndex(of: "/"),
              let session = Self.rexSessionID(String(pane[..<separator])),
              TerminalPaste.safeLine(text) || TerminalPaste.validMultiline(text) else { return nil }
        let block = String(pane[pane.index(after: separator)...])
        guard block.hasPrefix("block:"), UUID(uuidString: String(block.dropFirst(6))) != nil else { return nil }
        let event: [String: Any] = ["type": "paste", "payload": ["text": text]]
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "session_id": session, "block_id": block, "event": event
        ]) else { return nil }
        return (session, data)
    }

    // Send the transcript only over stdin. Never replay an ambiguous delivery.
    func pasteInRex(_ text: String) async -> InsertionOutcome {
        guard let request = rexEvent(text), !Task.isCancelled else { return .reviewTerminal }
        let process = Process()
        Self.configureRex(process)
        process.arguments = ["--autostart=false", "--timeout", "2s", "api", "call",
                             "-s", request.session, "block.event", "-"]
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return .unsafe }
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unsafe }
        let sent = await Task.detached(priority: .userInitiated) {
            defer {
                try? writer.close()
                process.waitUntilExit()
            }
            do { try writer.write(contentsOf: request.data); return true }
            catch { return false }
        }.value
        return sent && process.terminationStatus == 0 ? .pasteSent : .attempted
    }

    static func probe(_ location: String, rex: Bool) -> TerminalInput? {
        let process = Process()
        if rex {
            guard let session = rexSessionID(location) else {
                logger.notice("Unrecognized Rex session ID format")
                return nil
            }
            configureRex(process)
            process.arguments = ["--autostart=false", "--timeout", "1s", "-s", session, "do", "-e", rexProbe, "sid=" + session, "--json"]
        } else {
            guard location.wholeMatch(of: /\/dev\/ttys[0-9]+/) != nil else { return nil }
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-t", String(location.dropFirst(5)), "-o", "tpgid=,pgid=,pid=,comm="]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            logger.notice("Terminal probe launch failed: \((error as NSError).code)")
            return nil
        }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            logger.notice("Terminal probe failed: \(process.terminationStatus)")
            return nil
        }
        let result = parse(data, location: location, rex: rex)
        if rex, let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any], object["bracketed"] as? Bool == false {
            logger.notice("Terminal bracketedPasteDisabled")
        } else if result == nil { logger.notice("No supported foreground TUI with protected paste") }
        else { logger.notice("Terminal input confirmed") }
        return result
    }

    private static let rexProbe = """
    local view = rex.call("session.view", {session_id=rex.args.sid})
    for _, window in ipairs(view.windows) do
        if window.window_id == view.active_window_id then
            local args = {session_id=view.session_id, block_id=window.focused_block_id}
            local modes = rex.call("com.superlogical.terminal.modes", args)
            local proc = rex.call("com.superlogical.terminal.process", args)
            if not modes or not proc or not proc.foreground then return false end
            for _, mode in ipairs(modes.modes) do
                if mode.number == 2004 and mode.set and not mode.ansi then
                    return {block=args.block_id, pid=proc.foreground.pid, name=proc.foreground.name, bracketed=true}
                end
            end
            return {bracketed=false}
        end
    end
    return false
    """
}
