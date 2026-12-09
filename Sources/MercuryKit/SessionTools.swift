import Foundation

// MARK: - Branching

/// The result of a canonical branch (`session.mutate {operation: "branch"}`):
/// `{session_id, operation, revision, branched_session_id, copied_messages}`.
public struct BranchResult: Sendable, Equatable {
    /// The session that was branched (`session_id`).
    public var parentSessionID: String
    /// The new session (`branched_session_id`). The gateway subscribes the
    /// requesting socket to it.
    public var branchedSessionID: String
    public var copiedMessages: Int?
    /// The parent's revision after the commit.
    public var revision: Int?

    public init?(result: JSONValue) {
        guard let child = result["branched_session_id"]?.stringValue, !child.isEmpty else { return nil }
        branchedSessionID = child
        parentSessionID = result["session_id"]?.stringValue ?? ""
        copiedMessages = result["copied_messages"]?.intValue
        revision = result["revision"]?.intValue
    }
}

/// The key `branchSession` coalesces overlapping calls by.
struct BranchPoint: Hashable, Sendable {
    var sessionID: String
    var throughRowID: Int?
}

extension HermesConnection {
    /// Branch `sessionID` into a new session (Desktop "Branch in new chat").
    ///
    /// - `throughRowID`: the boundary row; the server copies it and the tool
    ///   rows that follow it. Nil branches the whole chat. No title is sent,
    ///   so the server names the branch ("<title> #2").
    /// - `profile`: the session's profile, for the fence lookup of a session
    ///   this socket never opened.
    ///
    /// Canonical only: throws -32601 (`isMethodNotFound`) on the legacy wire.
    /// Refusals map to `.sessionBusy` and `.branchPointInvalid`; revision and
    /// generation conflicts are retried once by `mutateSession`.
    ///
    /// A call that overlaps another for the same `(sessionID, throughRowID)`
    /// (a double tap, Retry while the first is in flight) sends nothing: it
    /// returns the first call's result or throws its error.
    public func branchSession(
        sessionID: String, throughRowID: Int?, profile: String? = nil
    ) async throws -> BranchResult {
        try requireAuthority("session.mutate")
        if let throughRowID, throughRowID <= 0 { throw HermesError.branchPointInvalid }
        let key = BranchPoint(sessionID: sessionID, throughRowID: throughRowID)
        if let running = branchesInFlight[key] { return try await running.value }
        let task = Task {
            try await self.performBranch(sessionID: sessionID, throughRowID: throughRowID, profile: profile)
        }
        branchesInFlight[key] = task
        defer { branchesInFlight[key] = nil }
        return try await task.value
    }

    private func performBranch(
        sessionID: String, throughRowID: Int?, profile: String?
    ) async throws -> BranchResult {
        var payload: [String: JSONValue] = [:]
        if let throughRowID {
            payload["through_message_id"] = .number(Double(throughRowID))
        }
        if sessionRevisions[sessionID] == nil {
            try await seedMutationFences(sessionID: sessionID, profile: profile)
        }
        do {
            // `expected_generation` is optional for non-policy operations
            // (gateway/session_mutations.py:153-157): fence on it whenever one
            // is known, which is always the case for an open session.
            let result = try await mutateSession(
                sessionID: sessionID, operation: "branch", payload: payload,
                fenced: executionGenerations[sessionID] != nil)
            guard var branch = BranchResult(result: result) else {
                throw HermesError.malformedResponse("session.mutate branch returned no branched_session_id")
            }
            branch.parentSessionID = sessionID
            // The gateway resumes this socket into the child
            // (session_controls.py), in the parent's profile.
            if let parentProfile = sessionProfiles[sessionID] {
                noteSessionProfile(parentProfile, for: branch.branchedSessionID)
            }
            return branch
        } catch let HermesError.rpcError(_, message, data) where data?["reason"]?.stringValue == "session_busy" {
            throw HermesError.sessionBusy(message: message, field: data?["field"]?.stringValue)
        } catch let error as HermesError where error.rpcReason == "invalid_params" && throughRowID != nil {
            // Only a boundary row can be invalid. Without one, invalid_params
            // is param-set drift (a contract bug): surface it as is.
            throw HermesError.branchPointInvalid
        }
    }

    /// Fences for a stored session this socket never opened, from
    /// `GET /api/sessions/{id}/mutation-snapshot`. The server mutates a
    /// session that isn't loaded without attaching it. A backend without the
    /// route leaves the fences unknown, and `mutateSession` says so.
    func seedMutationFences(sessionID: String, profile: String?) async throws {
        guard let identity = try await rest.sessionMutationIdentity(storedID: sessionID, profile: profile)
        else { return }
        noteRevision(identity.expectedRevision, for: sessionID)
        if let generation = identity.expectedGeneration {
            noteExecutionGeneration(generation, for: sessionID)
        }
        if sessionProfiles[sessionID] == nil { noteSessionProfile(profile, for: sessionID) }
    }
}

// MARK: - Persisted turn

/// `message.complete`'s `persisted_turn` (gateway/run_turn_runner.py:1624):
/// the durable rows the turn wrote.
public struct PersistedTurn: Sendable, Equatable {
    public var rowIDs: [Int]
    /// False for a paused or partial turn; more rows may follow.
    public var complete: Bool
    public var userRowID: Int?
    public var finalAssistantRowID: Int?
    public var userRowIDs: [Int]?
    public var submissionID: String?

    public init?(json: JSONValue?) {
        guard let json, case .object(_) = json else { return nil }
        rowIDs = (json["row_ids"]?.arrayValue ?? []).compactMap(\.intValue)
        complete = json["complete"]?.boolValue ?? false
        userRowID = json["user_row_id"]?.intValue
        finalAssistantRowID = json["final_assistant_row_id"]?.intValue
        userRowIDs = json["user_row_ids"]?.arrayValue.map { $0.compactMap(\.intValue) }
        submissionID = json["submission_id"]?.stringValue
    }
}

extension GatewayEvent {
    /// `persisted_turn` on a `message.complete`; nil on every other event.
    public var persistedTurn: PersistedTurn? {
        guard type == Kind.messageComplete else { return nil }
        return PersistedTurn(json: payload["persisted_turn"])
    }
}

// MARK: - Account usage

/// `session.account_usage`: the provider's plan-usage report as display
/// lines. Nous fields (`nous_lines`, `nous_usage`) are out of scope.
public struct AccountUsage: Sendable, Equatable {
    public var lines: [String]

    public init(result: JSONValue) {
        lines = (result["lines"]?.arrayValue ?? []).compactMap(\.stringValue)
    }
}

extension HermesConnection {
    /// Canonical only: throws -32601 (`isMethodNotFound`) on the legacy wire.
    public func accountUsage(sessionID: String) async throws -> AccountUsage {
        try requireAuthority("session.account_usage")
        let result = try await request(
            "session.account_usage", params: ["session_id": .string(sessionID)])
        return AccountUsage(result: result)
    }
}

// MARK: - Worktrees

/// One git checkout a session touched (`session.worktrees`), recorded from
/// terminal calls on the local backend.
public struct SessionWorktree: Sendable, Equatable, Identifiable {
    public var path: String
    /// Nil for a detached HEAD.
    public var branch: String?
    /// The main repository the checkout belongs to.
    public var repo: String
    /// Nil for the main chat; set for a subagent's lane.
    public var subagentID: String?
    public var goal: String?

    /// A path can appear once per lane.
    public var id: String { path + "|" + (subagentID ?? "") }

    public init?(json: JSONValue) {
        guard let path = json["path"]?.stringValue, !path.isEmpty else { return nil }
        self.path = path
        branch = json["branch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        repo = json["repo"]?.stringValue ?? path
        subagentID = json["subagent_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        goal = json["goal"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension HermesConnection {
    /// Canonical only: throws -32601 (`isMethodNotFound`) on the legacy wire.
    public func sessionWorktrees(sessionID: String) async throws -> [SessionWorktree] {
        try requireAuthority("session.worktrees")
        let result = try await request("session.worktrees", params: ["session_id": .string(sessionID)])
        return (result["worktrees"]?.arrayValue ?? []).compactMap(SessionWorktree.init(json:))
    }
}
