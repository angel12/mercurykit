import Foundation

// MARK: - Subagents

/// A delegated child's status (`SubagentStatus`, contracts/common.py:192).
/// Open: an unknown value decodes and counts as live.
public struct SubagentStatus: RawRepresentable, Sendable, Hashable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let queued = Self(rawValue: "queued")
    public static let running = Self(rawValue: "running")
    public static let completed = Self(rawValue: "completed")
    public static let failed = Self(rawValue: "failed")
    public static let error = Self(rawValue: "error")
    public static let timeout = Self(rawValue: "timeout")
    public static let interrupted = Self(rawValue: "interrupted")

    private static let terminal: Set<String> = ["completed", "failed", "error", "timeout", "interrupted"]
    public var isTerminal: Bool { Self.terminal.contains(rawValue) }
}

/// One live child in `subagent.list` (`SubagentSnapshot`).
public struct SubagentSnapshot: Sendable, Equatable, Identifiable {
    public var id: String
    public var parentID: String?
    public var depth: Int?
    public var goal: String?
    public var delegationID: String?
    public var model: String?
    public var startedAt: Date?
    public var status: SubagentStatus
    public var toolCount: Int?
    public var lastTool: String?
    /// Steering is offered only when the server says the child takes it.
    public var acceptsSteer: Bool
    public var childSessionID: String?

    public init?(json: JSONValue) {
        guard let id = json["subagent_id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        parentID = json["parent_id"]?.stringValue.nonEmpty
        depth = json["depth"]?.intValue
        goal = json["goal"]?.stringValue.nonEmpty
        delegationID = json["delegation_id"]?.stringValue.nonEmpty
        model = json["model"]?.stringValue.nonEmpty
        startedAt = json["started_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
        status = json["status"]?.stringValue.nonEmpty.map(SubagentStatus.init(rawValue:)) ?? .running
        toolCount = json["tool_count"]?.intValue
        lastTool = json["last_tool"]?.stringValue.nonEmpty
        acceptsSteer = json["accepting_steer"]?.boolValue == true
        childSessionID = json["child_session_id"]?.stringValue.nonEmpty
    }
}

/// A recently failed background delegation (`FailedDelegation`), kept by the
/// server after its child is gone.
public struct FailedDelegation: Sendable, Equatable, Identifiable {
    public var delegationID: String
    public var taskIndex: Int
    public var status: String
    public var goal: String
    public var error: String?
    public var dispatchedAt: Date?
    public var completedAt: Date?
    public var id: String { "\(delegationID):\(taskIndex)" }

    public init?(json: JSONValue) {
        guard let id = json["delegation_id"]?.stringValue, !id.isEmpty else { return nil }
        delegationID = id
        taskIndex = json["task_index"]?.intValue ?? 0
        status = json["status"]?.stringValue ?? "failed"
        goal = json["goal"]?.stringValue ?? ""
        error = json["error"]?.stringValue.nonEmpty
        dispatchedAt = json["dispatched_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
        completedAt = json["completed_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
    }
}

public struct SubagentRoster: Sendable, Equatable {
    public var subagents: [SubagentSnapshot]
    public var failedDelegations: [FailedDelegation]
    public var isEmpty: Bool { subagents.isEmpty && failedDelegations.isEmpty }

    public init(subagents: [SubagentSnapshot] = [], failedDelegations: [FailedDelegation] = []) {
        self.subagents = subagents
        self.failedDelegations = failedDelegations
    }

    public init(result: JSONValue) {
        subagents = (result["subagents"]?.arrayValue ?? []).compactMap(SubagentSnapshot.init(json:))
        failedDelegations = (result["delegations"]?.arrayValue ?? []).compactMap(FailedDelegation.init(json:))
    }
}

/// The last 16 KB of a child's live log (`subagent.tail`).
public struct SubagentTail: Sendable, Equatable {
    public var available: Bool
    public var text: String
    public var truncated: Bool

    public init(available: Bool, text: String, truncated: Bool) {
        self.available = available
        self.text = text
        self.truncated = truncated
    }

    public init(result: JSONValue) {
        available = result["available"]?.boolValue == true
        text = result["text"]?.stringValue ?? ""
        truncated = result["truncated"]?.boolValue == true
    }
}

/// `subagent.steer`'s status. Queued is not delivered: the child reads it
/// after its current step.
public enum SteerOutcome: Sendable, Equatable { case queued, rejected }

extension HermesConnection {
    /// Live children of this session plus recently failed background
    /// delegations. Canonical only: -32601 (`isMethodNotFound`) on the legacy wire.
    public func listSubagents(sessionID: String) async throws -> SubagentRoster {
        try requireAuthority("subagent.list")
        return SubagentRoster(result: try await request("subagent.list", params: ["session_id": .string(sessionID)]))
    }

    public func subagentTail(sessionID: String, subagentID: String) async throws -> SubagentTail {
        try requireAuthority("subagent.tail")
        return SubagentTail(result: try await request(
            "subagent.tail", params: ["session_id": .string(sessionID), "subagent_id": .string(subagentID)]))
    }

    /// Throws `.emptySteer` without sending when `text` is blank.
    public func steerSubagent(sessionID: String, subagentID: String, text: String) async throws -> SteerOutcome {
        try requireAuthority("subagent.steer")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HermesError.emptySteer }
        let result = try await request("subagent.steer", params: [
            "session_id": .string(sessionID), "subagent_id": .string(subagentID), "text": .string(trimmed),
        ])
        return result["status"]?.stringValue == "queued" ? .queued : .rejected
    }

    /// Hard-interrupts one child. False when it had already finished.
    public func interruptSubagent(sessionID: String, subagentID: String) async throws -> Bool {
        try requireAuthority("subagent.interrupt")
        let result = try await request(
            "subagent.interrupt", params: ["session_id": .string(sessionID), "subagent_id": .string(subagentID)])
        return result["found"]?.boolValue == true
    }
}

extension Optional where Wrapped == String {
    /// Nil for nil or "".
    var nonEmpty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
