import Foundation

struct TeamBootstrap: Codable, Sendable {
    let serverId: String
    let version, cursor: Int
    let projects: [TeamProject]
    let deviceTasks: [DeviceTask]?

    struct DeviceTask: Codable, Sendable {
        let projectId, taskId: String
    }
}

struct TeamProject: Codable, Identifiable, Sendable {
    let id, name, description: String
    let version, active, pending, total: Int
    let archived, legacy: Bool
    let teams: [ProjectTeam]
    var enabledTeams: [ProjectTeam] { teams.filter(\.enabled) }
}

struct ProjectRole: Codable, Identifiable, Equatable, Sendable {
    var id: String?
    var name, instructions: String
    var tools: [String]
}

struct ProjectTeam: Codable, Identifiable, Sendable {
    let id, projectId, name: String
    let version: Int
    let templateId: String?
    let templateVersion: Int?
    let workflow, model: String
    let roles: [ProjectRole]
    let legacy, enabled: Bool
}

struct TeamTemplate: Codable, Identifiable, Sendable {
    let id, name, workflow, model: String
    let version: Int
    let roles: [ProjectRole]
}

struct TeamAsset: Codable, Identifiable, Sendable {
    let id, name, kind, adapter: String
    let actions: [String]
    let version: Int
    let enabled, available: Bool
}

struct ProjectBinding: Codable, Identifiable, Sendable {
    let id, projectId, assetId, name, kind, adapter, scope: String
    let allowedActions, approvalActions: [String]
    let available, enabled, active: Bool
    let version, assetVersion: Int
}

struct RolePolicy: Codable, Equatable, Sendable {
    let roleId: String
    var allow, deny, approval: [String]
}

struct TeamGrant: Codable, Equatable, Sendable {
    let bindingId, teamId: String
    var allow, deny, approval: [String]
    var roles: [RolePolicy]
}

struct ProjectKnowledge: Codable, Identifiable, Sendable {
    let id, projectId, title, content: String
    let teamId: String?
    let restricted: Bool?
    let sources: [Source]
    struct Source: Codable, Sendable { let id: String }
}

struct ProjectChannel: Codable, Identifiable, Sendable {
    var id: String { "\(chat)/\(topic)" }
    let chat, topic, version: Int
    let teamId, projectId: String
    let users, approvers: [String]
}

struct ProjectDetails: Decodable, Sendable {
    let id: String
    let version: Int
    let bindings: [ProjectBinding]
    let grants: [TeamGrant]
    let knowledge: [ProjectKnowledge]
    let channels: [ProjectChannel]

    func grant(_ binding: ProjectBinding, _ team: ProjectTeam) -> TeamGrant? {
        grants.first { $0.bindingId == binding.id && $0.teamId == team.id }
    }
}

struct GrantedAsset: Codable, Identifiable, Sendable {
    let id, name, kind, adapter, scope: String
    let permissions: [Permission]
    var actions: [String] { Array(Set(permissions.map(\.action))).sorted() }

    // A code change must be read and written by the same authorised role.
    func permission(for action: String, writingCode: Bool) -> Permission? {
        let candidates = permissions.filter { $0.action == action }
        guard action == "code.write" || (action == "code.read" && writingCode) else {
            return candidates.first
        }
        let other = action == "code.write" ? "code.read" : "code.write"
        let eligible = Set(permissions.filter { $0.action == other }.map(\.roleId))
        return candidates.first { eligible.contains($0.roleId) }
    }

    struct Permission: Codable, Equatable, Sendable {
        let roleId, roleName, action: String
        let approval: Bool
    }
}

struct TeamTaskAsset: Codable, Equatable, Sendable {
    let bindingId: String
    var actions: [String]
    var candidate: String? = nil
}

struct TeamOperation: Codable, Identifiable, Sendable {
    let id, name, bindingId, scope, action, state, digest, roleId, roleName, policyVersion: String
    let adapter: String?
    let expiresAt: Int?
    let approval: Bool
}

struct ProjectEvent: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        let type: String
        let name, delta: String?
    }
    let version, id: Int
    let projectId, teamId, taskId, runId, status: String?
    let time: String
    let seq: Int?
    let event: Payload
}

struct ProjectAudit: Decodable, Identifiable, Sendable {
    let id: Int
    let time, actor, action: String
    let details: Details
    struct Details: Decodable, Sendable {
        let taskId, teamId, bindingId, operation, roleId, reason: String?
    }
}

struct PolicyImpact: Decodable, Equatable, Sendable {
    let affected: [Entry]
    let projects: [String]?
    let changes: [Change]?
    let accessChanges: [Access]?
    struct Entry: Decodable, Equatable, Sendable {
        let taskId, projectId, teamId, status: String
    }
    struct Change: Decodable, Equatable, Sendable {
        let before, after: TeamGrant?
        let effective: [GrantedAsset.Permission]
    }
    struct Access: Decodable, Equatable, Sendable {
        let projectId, teamId, bindingId, asset, scope: String
        let before, after: [GrantedAsset.Permission]
        var roles: [GrantedAsset.Permission] {
            var seen = Set<String>()
            return (after + before).filter { seen.insert($0.roleId).inserted }
        }
    }
}

// Keep user state independent from server snapshots. No credentials or asset contents.
struct ProjectSession: Codable, Sendable {
    var selectedTeam: String?
    var selectedTask: String?
    var drafts = [String: String]()
    var search = ""
    var status = "all"
    var filterTeam = ""
}

struct ProjectCache: Codable, Sendable {
    let serverId: String
    var projectId: String?
    var sessions: [String: ProjectSession]
    var pages: [String: TeamPage]
    var cursor: Int
}

struct ProjectRequest: Codable, Equatable, Sendable {
    let teamId, source, prompt: String
    let assets: [TeamTaskAsset]
    var handoff: DraftReference? = nil
}

struct DraftReference: Codable, Equatable, Sendable {
    let taskId, operationId, digest: String
}

struct ProjectDeliverable: Decodable, Sendable {
    let content, digest: String
    let recipients: [Recipient]
    struct Recipient: Decodable, Sendable, Identifiable {
        let id, name: String
        let approval: Bool
    }
}

struct PendingProjectRequest: Codable, Sendable {
    let key, serverId, projectId: String
    let request: ProjectRequest
}

enum ProjectWrite {
    struct Project: Encodable, Sendable {
        var name: String
        var description: String
        var expectedVersion: Int?
        var archived: Bool?
    }

    struct Team: Encodable, Sendable {
        let name, templateId: String
        let templateVersion: Int
    }

    struct Definition: Encodable, Sendable {
        var name: String?
        var workflow: String?
        var model: String?
        var roles: [ProjectRole]?
        var expectedVersion: Int?
        var templateVersion: Int?
        var enabled: Bool?
    }

    struct Asset: Encodable, Sendable {
        var name: String?
        var kind: String?
        var adapter: String?
        var reference: String?
        var content: String?
        var enabled: Bool?
        var expectedVersion: Int?
    }

    struct Binding: Encodable, Sendable {
        var assetId: String?
        var scope: String?
        var allowedActions: [String]?
        var approvalActions: [String]?
        var active: Bool?
        var expectedVersion: Int?
    }

    struct Grants: Encodable, Sendable {
        let expectedVersion: Int
        let grants: [TeamGrant]
    }

    struct Knowledge: Encodable, Sendable {
        let title, content: String
        let teamId: String?
        let sources: [String]
    }

    struct Channel: Encodable, Sendable {
        let chat, topic: Int
        let teamId: String
        let users, approvers: [String]
        let expectedVersion: Int
    }

    struct Response: Decodable, Sendable {
        let id: String?
        let version: Int?
    }
}
