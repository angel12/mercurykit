import Foundation

// `/undo`, `/stop` and `/compress` on a session authority, which refuses them
// as slash commands: the client runs each through its own RPC, as Desktop
// does (`slash-session-commands.ts`).

/// What `rewindTurns` took out of the chat.
public struct RewoundTurns: Sendable, Equatable {
    /// How many of the user's messages went.
    public var turns: Int
    /// The oldest of them, as the transcript showed it, to put back in the
    /// composer.
    public var message: TranscriptMessage

    public init(turns: Int, message: TranscriptMessage) {
        self.turns = turns
        self.message = message
    }
}

/// A session within its profile: profiles can hold copies with the same id.
struct SessionKey: Hashable, Sendable {
    var sessionID: String
    var profile: String?

    init(_ sessionID: String, profile: String?) {
        self.sessionID = sessionID
        self.profile = profile
    }
}

/// A rewind that was sent and never answered: the exact request, which the
/// server answers with the original receipt if it did commit.
struct UnansweredRewind: Sendable {
    var params: JSONValue
    var revision: Int
    var generation: Int
    var removes: RewoundTurns
}

/// What `/compress` did.
public struct CompressionReport: Sendable, Equatable {
    /// "compressed", "noop" (nothing to remove), "preview", or a value this
    /// client doesn't know.
    public var status: String
    /// The server's report, one line each; may be empty.
    public var lines: [String]

    init(result: JSONValue) {
        status = result["status"]?.stringValue ?? "compressed"
        let summary = result["summary"]
        lines =
            result["lines"]?.arrayValue?.compactMap(\.stringValue)
            ?? ["headline", "token_line", "note"].compactMap { summary?[$0]?.stringValue }
        lines.removeAll { $0.isEmpty }
    }
}

/// What `/stop` ended besides the turn.
public struct StoppedBackgroundWork: Sendable, Equatable {
    public var processes: Int
    public var subagents: Int

    public init(processes: Int, subagents: Int) {
        self.processes = processes
        self.subagents = subagents
    }
}

extension TranscriptMessage {
    /// A message the user typed that a rewind may start at: a row the chat
    /// shows as theirs. The server marks the rows it wrote in the user's name
    /// with another `display_kind` (a bare compression summary is `hidden`),
    /// or with an empty display text.
    var isRewindTarget: Bool {
        guard role == "user", rowID != nil, ["", "steer", "content_refused"].contains(displayKind ?? "")
        else { return false }
        if raw["display_content"]?.stringValue == "" { return false }
        func flag(_ key: String) -> Bool? {
            raw[key]?.boolValue ?? raw[key]?.intValue.map { $0 != 0 }
        }
        return flag("archived") != true && !(flag("compacted") == true && flag("active") != true)
    }
}

extension HermesConnection {
    /// `/undo [turns]`: remove the newest `turns` user messages and
    /// everything after the oldest of them. Nil when the chat has fewer.
    /// Files the agent changed stay as they are.
    ///
    /// Canonical only: throws -32601 (`isMethodNotFound`) on the legacy wire,
    /// where `slash.exec` runs `/undo`. A running turn refuses with
    /// `.sessionBusy`. The fences are read before the messages, and a conflict
    /// is never retried: with fresh fences the same cut would also remove
    /// whatever was added in between.
    ///
    /// After a lost reply the next call for this session repeats that request
    /// instead of removing more, and returns what it removed. Not when the
    /// session hasn't changed since (it never arrived, and this call's `turns`
    /// count), nor once a later prompt was accepted.
    public func rewindTurns(
        sessionID: String, storedID: String, turns: Int = 1, profile: String? = nil
    ) async throws -> RewoundTurns? {
        try requireAuthority("session.mutate")
        guard turns > 0 else { return nil }
        // One at a time: a second would replace the first's request while its
        // reply can still be lost.
        guard rewinding.insert(sessionID).inserted else {
            throw HermesError.sessionBusy(message: "a rewind is running", field: nil)
        }
        defer { rewinding.remove(sessionID) }
        // Read and write the same profile's copy of the session.
        let profile = profile.flatMap { $0.isEmpty ? nil : $0 } ?? sessionProfiles[sessionID]
        var revision = sessionRevisions[sessionID]
        var generation = executionGenerations[sessionID]
        do {
            if let identity = try await rest.sessionMutationIdentity(storedID: sessionID, profile: profile) {
                revision = identity.expectedRevision
                generation = identity.expectedGeneration ?? generation
            }
        } catch HermesError.httpError(status: 404, _) where revision != nil {
            // Not stored under this id: the fences the socket reported, which
            // conflict if they are out of date.
        }
        guard let revision, let generation else {
            throw HermesError.malformedResponse("no revision known for \(sessionID); reopen the session")
        }
        if let unanswered = unansweredRewinds[SessionKey(sessionID, profile: profile)],
            unanswered.revision != revision || unanswered.generation != generation
        {
            // It committed, or something else did: then this conflicts, and
            // the user decides again on the chat as it is now.
            return try await sendRewind(unanswered, sessionID: sessionID)
        }
        guard let target = try await rewindTarget(storedID: storedID, turns: turns, profile: profile),
            let rowID = target.rowID
        else { return nil }
        var params: [String: JSONValue] = [
            "session_id": .string(sessionID), "request_id": .string(UUID().uuidString.lowercased()),
            "expected_revision": .number(Double(revision)),
            "expected_generation": .number(Double(generation)), "operation": "rewind",
            "payload": ["target_message_id": .number(Double(rowID))],
        ]
        if let profile { params["profile"] = .string(profile) }
        return try await sendRewind(
            UnansweredRewind(
                params: .object(params), revision: revision, generation: generation,
                removes: RewoundTurns(turns: turns, message: target)),
            sessionID: sessionID)
    }

    /// The `turns`-th newest message the user typed. Pages back
    /// until it is found.
    private func rewindTarget(storedID: String, turns: Int, profile: String?) async throws -> TranscriptMessage? {
        var remaining = turns
        var offset = 0
        var cursor: String?
        while true {
            let page = try await rest.sessionMessages(
                storedID: storedID, limit: 500, offset: offset, order: "latest", beforeCursor: cursor,
                profile: profile)
            let targets = page.messages.filter(\.isRewindTarget)
            if targets.count >= remaining { return targets[targets.count - remaining] }
            guard page.hasMore == true, !page.messages.isEmpty else { return nil }
            remaining -= targets.count
            offset += page.messages.count
            cursor = page.nextCursor
        }
    }

    private func sendRewind(_ rewind: UnansweredRewind, sessionID: String) async throws -> RewoundTurns? {
        let key = SessionKey(sessionID, profile: rewind.params["profile"]?.stringValue)
        unansweredRewinds[key] = rewind
        do {
            let result = try await request("session.mutate", params: rewind.params)
            unansweredRewinds[key] = nil
            if let next = result["revision"]?.intValue { noteRevision(next, for: sessionID) }
            if let next = result["execution_generation"]?.intValue {
                noteExecutionGeneration(next, for: sessionID)
            }
            return result["rewound_count"]?.intValue == 0 ? nil : rewind.removes
        } catch let HermesError.rpcError(code, message, data) {
            // A named refusal wrote nothing. An unnamed failure may have
            // struck after the commit, so it stays unanswered.
            if data?["reason"]?.stringValue != nil { unansweredRewinds[key] = nil }
            if data?["reason"]?.stringValue == "session_busy" {
                throw HermesError.sessionBusy(message: message, field: data?["field"]?.stringValue)
            }
            throw HermesError.rpcError(code: code, message: message, data: data)
        }
    }

    /// `process.stop`: end the background processes and subagents this
    /// session started. The turn itself is `interruptSession`'s. Canonical
    /// only: the legacy socket's `process.stop` ends every session's.
    public func stopBackgroundWork(sessionID: String) async throws -> StoppedBackgroundWork {
        try requireAuthority("process.stop")
        let result = try await request("process.stop", params: ["session_id": .string(sessionID)])
        return StoppedBackgroundWork(
            processes: result["killed"]?.intValue ?? 0, subagents: result["delegations"]?.intValue ?? 0)
    }
}
