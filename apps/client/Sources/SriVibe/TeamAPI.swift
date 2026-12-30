import Foundation

struct TeamInfo: Codable, Sendable {
    let version: Int
    let project, engine, workflow: String
    let offline: Bool
    let onDevice: Bool?
    let serverId: String?
    let capabilities: [String]?
    var supportsProjects: Bool { serverId != nil && capabilities?.contains("projects.v2") == true }
}

struct TeamMetrics: Decodable, Sendable {
    let tasks, queued, awaitingApproval, reworks, cliCalls: Int
    let meanQueueMs, failureRate: Double?
    let diskFreeBytes: Int64
    let eventsAfterCursor, oldestApprovalSeconds: Int?
    let knownCLIInputTokens, knownCLIOutputTokens, unmeteredCalls: Int?
}

struct TeamTask: Codable, Identifiable, Sendable {
    struct Step: Codable, Sendable {
        let status, time: String
        let durationMs: Int?
    }
    struct Session: Codable, Sendable {
        let tool, role, directory: String
        let attempt: Int
        let uid: Int?
        let sessionId, resumedFrom: String?
        let exitCode, durationMs: Int?
        let tokens: [String: Int]?
    }
    struct Deployment: Codable, Sendable {
        let status, releaseId: String
        let healthy: Bool
        let previous: String?
    }
    struct Build: Codable, Sendable {
        let command: String
        let bytes, exitCode: Int
    }
    struct Validation: Codable, Sendable {
        let command, evidenceDigest: String
        let exitCode, durationMs: Int
    }
    struct Review: Codable, Sendable {
        let attempt: Int
        let approved: Bool
        let notes, commit: String
        let validation: Validation?
    }
    struct Approval: Codable, Sendable {
        let actor, decision, time: String
    }
    struct Tool: Codable, Sendable { let id, name, target: String }
    struct Artifact: Codable, Sendable {
        let approvalId, commit, digest, environment, preview: String
    }
    let id, runId, project, prompt, source, mode, createdAt: String
    var status, output, updatedAt: String
    var seq: Int
    var steps: [Step]
    let error: String?
    let reviews: [Review]?
    let approval: Approval?
    let revocation: Approval?
    let deployment: Deployment?
    let sessions: [Session]?
    let build: Build?
    let failedStep: String?
    let acceptance, allowedTools: [String]?
    let releaseId, flowId, toolName: String?
    let tool: Tool?
    let expiresAt: Int?
    let artifact: Artifact?
    let branch, baseline, commit, review, diff, sessionId: String?
    let projectId, teamId, teamName: String?
    let teamVersion: Int?
    let legacy, restricted: Bool?
    let operations: [TeamOperation]?
    let roleSteps: [RoleStep]?
    let toolReceipts: [Receipt]?
    let handoff: DraftReference?
    struct RoleStep: Codable, Sendable {
        let roleId, name, status: String
    }
    struct Receipt: Codable, Sendable {
        let id, action, result: String
    }

    var awaiting: Bool { status == "awaiting_approval" }
    var finished: Bool {
        ["succeeded", "cancelled", "rejected", "revoked", "failed", "needs_attention", "expired"].contains(
            status)
    }
    var canCancel: Bool { !finished && !["approved", "deploying", "cancelling"].contains(status) }
    var shortID: String { String(id.prefix(8)) }
    var displayTitle: String { restricted == true ? "#" + shortID : String(prompt.prefix(120)) }

    func failureMessage(chinese: Bool) -> String? {
        guard let error else { return nil }
        let message: (String, String) =
            switch error {
            case "ACCESS_REVOKED":
                ("访问权限已变更，相关内容已隐藏。","Access changed. Restricted content is hidden.")
            case "APPROVAL_EXPIRED": ("本次操作批准已过期。","This operation approval expired.")
            case "ASSET_UNAVAILABLE": ("资产不可用，请检查授权与访问范围。","Asset unavailable. Check permissions and scope.")
            case "CONTEXT_LIMIT": ("输入资料过长，请缩小范围。","Reduce the selected inputs.")
            case "EMPTY_CHANGE": ("候选文件没有变化。","The candidate file is unchanged.")
            case "TIMEOUT": ("执行超时，后续步骤已停止。", "Execution timed out. Further steps stopped.")
            case "INTERRUPTED": ("服务重启中断了执行，请核对现场。", "Service interrupted. Inspect the run before retrying.")
            case "CONFIG_CHANGED":
                ("任务的项目或工作流已变更，请核对服务配置。", "Project or workflow has changed. Check the server configuration.")
            case "REWORK_LIMIT": ("已达到返工上限，请查看审核记录。", "Retry limit reached. Check review history.")
            case "CLI_BUDGET": ("已达到工具调用上限，请检查运行信息。", "Tool call limit reached. Check run details.")
            case "RELEASE_UNCONFIRMED", "UNKNOWN_RELEASE", "ROLLBACK_UNSAFE":
                ("发布状态不确定，请核对发布目录和回执。", "Unknown release state. Check the release directory and receipt.")
            case "SESSION_MISMATCH", "CLI_INCOMPLETE":
                ("编码会话无法确认，请核对会话记录。", "Unable to verify the coding session.")
            case "ARTIFACT_CHANGED", "COMMIT_CHANGED", "WORKSPACE_CHANGED":
                ("待验证的版本已更改，请重新审核。", "The candidate has changed. Review it again.")
            case "HEALTH_CHECK_FAILED":
                ("健康检查未通过，请检查回滚结果。", "Health check failed. Check the rollback result.")
            case "PATH_DENIED", "FILE_LIMIT", "INVALID_EDITS":
                ("文件或改动超出允许范围。", "File or change is outside the allowed scope.")
            case "MODEL_FAILED": ("规划模型未能返回结果，请检查模型配置。", "Planner unavailable. Check model settings.")
            case "RELEASE_NOT_AUTHORIZED": ("版本审批已失效。", "Release approval is no longer valid.")
            default: ("执行失败，请核对当前步骤和运行信息。", "Execution failed. Check the current step and run details.")
            }
        return (chinese ? message.0 : message.1) + " (" + error + ")"
    }
}

struct TeamPage: Codable, Sendable {
    let items: [TeamTask]
    let cursor: Int
    let next: Int?
}

struct TeamEvent: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        let type: String
        let delta: String?
    }
    let id, version, seq: Int
    let taskId, runId, time, status, project: String
    let event: Payload
}

enum TeamError: Error, Equatable {
    case address, token, protocolMismatch, disconnected, invalidEvent, changed
    case http(Int)
}

// TCP boundaries can fall inside a Unicode scalar. Decode only complete lines.
struct TeamEventParser {
    private var line = Data()
    private var fields: [String] = []
    private var size = 0
    private var sawCR = false

    mutating func feed(_ byte: UInt8) throws -> Data? {
        if sawCR && byte == 10 {
            sawCR = false
            return nil
        }
        sawCR = byte == 13
        size += 1
        guard size <= 1_048_576 else { throw TeamError.invalidEvent }
        if byte != 10 && byte != 13 {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard let text = String(data: line, encoding: .utf8) else { throw TeamError.invalidEvent }
        if text.isEmpty {
            defer {
                size = 0
                fields.removeAll(keepingCapacity: true)
            }
            return fields.isEmpty ? nil : Data(fields.joined(separator: "\n").utf8)
        }
        if text == "data" { fields.append("") }
        if text.hasPrefix("data:") {
            fields.append(String(text.dropFirst(text.hasPrefix("data: ") ? 6 : 5)))
        }
        return nil
    }
}

private final class NoTeamRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct TeamAPI: Sendable {
    private let base: URL
    private let token: String
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoTeamRedirect(), delegateQueue: nil)
    }()

    init(address: String, token: String) throws {
        guard let parts = URLComponents(string: address), let url = parts.url,
            let host = parts.host?.lowercased(), !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            ["", "/"].contains(parts.path),
            parts.scheme == "https"
                || (parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { throw TeamError.address }
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TeamError.token
        }
        self.base = url
        self.token = token
    }

    private func request(_ path: String, version: Int = 1) throws -> URLRequest {
        guard let url = URL(string: "/v\(version)/" + path, relativeTo: base)?.absoluteURL,
            url.host == base.host, url.path.hasPrefix("/v\(version)/") else {
            throw TeamError.address
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw TeamError.protocolMismatch }
        guard (200...299).contains(http.statusCode) else { throw TeamError.http(http.statusCode) }
    }

    private func fetch<T: Decodable>(
        _ path: String, body: [String: String]? = nil, key: String? = nil
    ) async throws -> T {
        var req = try request(path)
        if let body {
            req.httpMethod = "POST"
            req.httpBody = try JSONEncoder().encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        let (data, response) = try await Self.session.data(for: req)
        try check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func info() async throws -> TeamInfo {
        let result: TeamInfo = try await fetch("info")
        guard result.version == 1 else { throw TeamError.protocolMismatch }
        return result
    }

    func metrics(after cursor: Int) async throws -> TeamMetrics {
        try await fetch("metrics?after=\(cursor)")
    }

    func list(before: Int? = nil, active: Bool = false) async throws -> TeamPage {
        var path = "tasks?limit=50"
        if let before { path += "&before=\(before)" }
        if active { path += "&status=active" }
        return try await fetch(path)
    }

    func submit(_ prompt: String, project: String, source: String, key: String) async throws
        -> TeamTask
    {
        try await fetch(
            "tasks", body: ["project": project, "prompt": prompt, "source": source], key: key)
    }

    func task(_ id: String) async throws -> TeamTask { try await fetch("tasks/\(id)") }
    func cancel(_ id: String) async throws -> TeamTask {
        try await fetch("tasks/\(id)/cancel", body: [:])
    }
    func shown(_ id: String, call: String) async throws -> TeamTask {
        try await fetch("tasks/\(id)/tool-results", body: ["callId": call, "result": "shown"])
    }

    enum Decision: String { case approve, reject, revoke }

    func decide(_ id: String, artifact: TeamTask.Artifact, decision: Decision) async throws -> TeamTask {
        try await fetch(
            "tasks/\(id)/approvals",
            body: [
                "approvalId": artifact.approvalId, "decision": decision.rawValue,
                "commit": artifact.commit, "digest": artifact.digest, "environment": artifact.environment,
            ])
    }

    func read<T: Decodable & Sendable>(_ path: String) async throws -> T {
        let req = try request(path, version: 2)
        let (data, response) = try await Self.session.data(for: req)
        try check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func write<Body: Encodable & Sendable, T: Decodable & Sendable>(
        _ path: String, method: String = "POST", body: Body, key: String? = nil
    ) async throws -> T {
        var req = try request(path, version: 2)
        req.httpMethod = method
        req.httpBody = try JSONEncoder().encode(body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        let (data, response) = try await Self.session.data(for: req)
        try check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func page(_ project: String, before: Int? = nil, active: Bool = false) async throws -> TeamPage {
        var path = "projects/\(project)/tasks?limit=50"
        if let before { path += "&before=\(before)" }
        if active { path += "&status=active" }
        let result: TeamPage = try await read(path)
        guard result.items.allSatisfy({ $0.projectId == project }) else { throw TeamError.protocolMismatch }
        return result
    }

    func follow(after: Int, onEvent: @Sendable (TeamEvent) async throws -> Void) async throws {
        try await stream(after: after, version: 1) { data in
            let event = try JSONDecoder().decode(TeamEvent.self, from: data)
            guard event.version == 1 else { throw TeamError.protocolMismatch }
            try await onEvent(event)
        }
    }

    func followProjects(after: Int, onEvent: @Sendable (ProjectEvent) async throws -> Void) async throws {
        try await stream(after: after, version: 2) { data in
            let event = try JSONDecoder().decode(ProjectEvent.self, from: data)
            guard event.version == 2 else { throw TeamError.protocolMismatch }
            try await onEvent(event)
        }
    }

    private func stream(after: Int, version: Int, receive: @Sendable (Data) async throws -> Void) async throws {
        var req = try request("events?after=\(after)", version: version)
        req.setValue(String(after), forHTTPHeaderField: "Last-Event-ID")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 45
        let (bytes, response) = try await Self.session.bytes(for: req)
        defer { bytes.task.cancel() }
        try check(response)
        guard response.mimeType == "text/event-stream" else { throw TeamError.protocolMismatch }
        var parser = TeamEventParser()
        for try await byte in bytes {
            if let data = try parser.feed(byte) {
                try Task.checkCancellation()
                try await receive(data)
            }
        }
        throw TeamError.disconnected
    }
}
