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
/// server after its child is gone. v1.0's canonical `subagent.list` never
/// sends any (its `delegations` is always empty).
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

/// Note: v1.0's canonical `subagent.list` always returns an empty
/// `delegations`, so `failedDelegations` is empty there in practice. The
/// field is still decoded for servers that fill it.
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
    /// delegations (always empty on v1.0's canonical wire). Canonical only:
    /// -32601 (`isMethodNotFound`) on the legacy wire.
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

// MARK: - Checkpoints

public struct Checkpoint: Sendable, Equatable, Identifiable {
    public var hash: String
    public var timestamp: Date?
    /// The checkpoint's reason (`message` on the wire).
    public var label: String
    public var id: String { hash }
    public var shortHash: String { String(hash.prefix(8)) }

    public init(hash: String, timestamp: Date? = nil, label: String = "") {
        self.hash = hash
        self.timestamp = timestamp
        self.label = label
    }

    public init?(json: JSONValue) {
        guard let hash = json["hash"]?.stringValue, !hash.isEmpty else { return nil }
        self.hash = hash
        timestamp = json["timestamp"]?.stringValue.flatMap(Checkpoint.parseDate)
        label = json["message"]?.stringValue ?? ""
    }

    /// ISO 8601 with or without fractional seconds (Python's isoformat).
    /// Sendable format styles, built once rather than per row.
    private static let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainStyle = Date.ISO8601FormatStyle()

    static func parseDate(_ text: String) -> Date? {
        if let date = try? fractionalStyle.parse(text) { return date }
        return try? plainStyle.parse(text)
    }
}

public struct CheckpointList: Sendable, Equatable {
    /// False when the session's checkpoint policy is off (`checkpoints.enabled`).
    public var enabled: Bool
    public var checkpoints: [Checkpoint]

    public init(enabled: Bool, checkpoints: [Checkpoint] = []) {
        self.enabled = enabled
        self.checkpoints = checkpoints
    }

    public init(result: JSONValue) {
        enabled = result["enabled"]?.boolValue == true
        checkpoints = (result["checkpoints"]?.arrayValue ?? []).compactMap(Checkpoint.init(json:))
    }
}

/// A checkpoint against the current tree. The server cuts `diff` to 4000
/// code points (Python `str` length, so Unicode scalars, not Swift
/// `Character`s) without saying so; `stat` is whole.
public struct CheckpointDiff: Sendable, Equatable {
    public static let serverDiffLimit = 4000
    public var stat: String
    public var diff: String
    public var isEmpty: Bool {
        stat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Counts Unicode scalars, as the server does: "\r\n" is one Swift
    /// `Character` but two code points.
    public var mayBeTruncated: Bool { diff.unicodeScalars.count >= Self.serverDiffLimit }

    public init(stat: String, diff: String) {
        self.stat = stat
        self.diff = diff
    }

    public init(result: JSONValue) {
        stat = result["stat"]?.stringValue ?? ""
        diff = result["diff"]?.stringValue ?? ""
    }
}

/// A whole-tree, safe-mode restore's outcome.
public struct CheckpointRestore: Sendable, Equatable {
    public var restoredTo: String?
    public var reason: String?
    /// The files put back, or nil when the result has no `restored_files`
    /// key. Nil means the whole folder was restored with no per-file list:
    /// the server's fallback when its agent-write ledger is empty. That path
    /// is a plain checkout of the whole tree, so the safe-mode promise (files
    /// the user edited are kept) does not apply to it. `[]` means nothing
    /// needed restoring.
    public var restoredFiles: [String]?
    /// Files the user edited after Hermes last wrote them: kept as they are.
    public var skippedUserEdits: [String]
    public var skippedOversize: [String]
    public var failedDeletes: [String]
    /// Transcript rows the server removed (the newest turn and after).
    public var historyRemoved: Int

    public init(
        restoredTo: String? = nil, reason: String? = nil, restoredFiles: [String]? = nil,
        skippedUserEdits: [String] = [], skippedOversize: [String] = [], failedDeletes: [String] = [],
        historyRemoved: Int = 0
    ) {
        self.restoredTo = restoredTo
        self.reason = reason
        self.restoredFiles = restoredFiles
        self.skippedUserEdits = skippedUserEdits
        self.skippedOversize = skippedOversize
        self.failedDeletes = failedDeletes
        self.historyRemoved = historyRemoved
    }

    public init(result: JSONValue) {
        func strings(_ key: String) -> [String] { (result[key]?.arrayValue ?? []).compactMap(\.stringValue) }
        restoredTo = result["restored_to"]?.stringValue.nonEmpty
        reason = result["reason"]?.stringValue.nonEmpty
        restoredFiles = result["restored_files"]?.arrayValue.map { $0.compactMap(\.stringValue) }
        skippedUserEdits = strings("skipped_user_edits")
        skippedOversize = strings("skipped_oversize")
        failedDeletes = strings("failed_deletes")
        historyRemoved = result["history_removed"]?.intValue ?? 0
    }
}

extension HermesConnection {
    public func listCheckpoints(sessionID: String) async throws -> CheckpointList {
        try requireAuthority("rollback.list")
        return CheckpointList(result: try await request("rollback.list", params: ["session_id": .string(sessionID)]))
    }

    public func checkpointDiff(sessionID: String, hash: String) async throws -> CheckpointDiff {
        try requireAuthority("rollback.diff")
        do {
            return CheckpointDiff(result: try await request(
                "rollback.diff", params: ["session_id": .string(sessionID), "hash": .string(hash)]))
        } catch let error as HermesError where error.rpcReason == "invalid_checkpoint" {
            throw HermesError.checkpointNotFound
        } catch let error as HermesError where error.rpcReason == "unsupported_terminal_backend" {
            throw HermesError.checkpointsUnsupported
        }
    }

    /// Whole tree, safe mode: the user's own edits are kept. Also rewinds
    /// the newest turn when it made or followed the checkpoint.
    ///
    /// `.sessionBusy` here is ambiguous: the server re-raises the chat
    /// rewind's refusal as `session_busy` after the files were already
    /// restored and the pre-rollback snapshot taken. A client can't tell
    /// that apart from a refusal before any change, so it should reload the
    /// checkpoint list (the pre-rollback snapshot shows whether files moved)
    /// before offering a retry.
    public func restoreCheckpoint(sessionID: String, hash: String) async throws -> CheckpointRestore {
        try requireAuthority("rollback.restore")
        let result: JSONValue
        do {
            result = try await request(
                "rollback.restore", params: ["session_id": .string(sessionID), "hash": .string(hash)])
        } catch let HermesError.rpcError(_, message, data) where data?["reason"]?.stringValue == "session_busy" {
            throw HermesError.sessionBusy(message: message, field: data?["field"]?.stringValue)
        }
        guard result["success"]?.boolValue == true else {
            throw HermesError.checkpointRestoreFailed(message: result["error"]?.stringValue ?? "")
        }
        return CheckpointRestore(result: result)
    }
}

extension Optional where Wrapped == String {
    /// Nil for nil or "".
    var nonEmpty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
