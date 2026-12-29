import Foundation

/// A server-push event from `/api/ws`: a JSON-RPC notification with
/// `method == "event"` whose real name is `params.type`.
public struct GatewayEvent: Sendable, Equatable {
    public var type: String
    public var sessionID: String?
    public var payload: JSONValue
    /// Per-session monotonic sequence stamp (v0.20.5+; nil from older
    /// backends). Sibling of `type` in the frame's params, NOT in `payload`.
    /// Basis of the reconnect replay contract (`session.events.since`).
    public var seq: Int?
    /// Session-authority frames only (v0.23 `hermes-gateway-v1`): the
    /// execution generation the frame belongs to, stamped beside `seq` at the
    /// top level of `params`. The authority fences `session.interrupt` by it.
    public var executionGeneration: Int?
    /// Session-authority frames only (v0.23 `hermes-gateway-v1`): the
    /// admission (queued prompt) the frame belongs to, the same id
    /// `prompt.submit` returned and `QueuedPrompt.admissionID` lists. Stamped
    /// beside `seq` at the top level of `params` (never in `payload`) on every
    /// frame the authority publishes while an admission is claimed — its
    /// `message.start` through `message.complete` and everything in between,
    /// `session.info` queue fanouts included. Cancelling a still-queued
    /// admission also publishes a `message.complete` stamped with *that*
    /// admission's id (and no `executionGeneration`), possibly while another
    /// admission is running, so attribute turn ends by this id, not by order.
    /// Nil on frames published while the session is idle, on session-less
    /// frames, and from a legacy socket. `session.events.since` replays keep it.
    public var admissionID: String?
    /// Canonical session authority only: the session's own replay epoch,
    /// stamped beside `seq` at the top level of `params`. `seq` counts within
    /// it; a different value means the session's numbering restarted. Nil
    /// from a legacy socket, whose numbering is the `gateway.ready` epoch.
    public var replayEpoch: String?

    public init(
        type: String, sessionID: String?, payload: JSONValue, seq: Int? = nil,
        executionGeneration: Int? = nil, admissionID: String? = nil, replayEpoch: String? = nil
    ) {
        self.type = type
        self.sessionID = sessionID
        self.payload = payload
        self.seq = seq
        self.executionGeneration = executionGeneration
        self.admissionID = admissionID
        self.replayEpoch = replayEpoch
    }

    /// Decode one event-frame `params` object ({type, session_id, seq,
    /// execution_generation, admission_id, payload}) — the shape both the
    /// live socket and the `session.events.since` replay batches carry.
    public init?(eventParams params: JSONValue) {
        guard let type = params["type"]?.stringValue else { return nil }
        self.init(
            type: type,
            sessionID: params["session_id"]?.stringValue,
            payload: params["payload"] ?? .null,
            seq: params["seq"]?.intValue,
            executionGeneration: params["execution_generation"]?.intValue,
            admissionID: params["admission_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            replayEpoch: params["replay_epoch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Well-known event names (open set — unknown types must be tolerated).
    public enum Kind {
        public static let gatewayReady = "gateway.ready"
        public static let messageStart = "message.start"
        public static let messageDelta = "message.delta"
        public static let messageInterim = "message.interim"
        public static let messageComplete = "message.complete"
        public static let thinkingDelta = "thinking.delta"
        public static let reasoningDelta = "reasoning.delta"
        public static let toolGenerating = "tool.generating"
        public static let toolStart = "tool.start"
        public static let toolProgress = "tool.progress"
        public static let toolComplete = "tool.complete"
        /// `{kind, text}`; see `StatusKind` for the kinds with a defined meaning.
        public static let statusUpdate = "status.update"
        // Contract-6 prompt events. A contract ≥ 7 backend sends these
        // prompts as server→client requests instead (`serverRequest` below)
        // and never emits the events or their `.expire` companions.
        public static let approvalRequest = "approval.request"
        /// Broadcast: an interrupt, reap or teardown deny-resolved pending
        /// approvals (upstream 591e3a7ce1).
        public static let approvalCancelled = "approval.cancelled"
        public static let clarifyRequest = "clarify.request"
        public static let clarifyExpire = "clarify.expire"
        /// Session authority (v0.23): a pending approval / clarify prompt was
        /// resolved — by any viewer, an interrupt, or a timeout. Payload
        /// `{prompt_id, execution_generation}`.
        public static let approvalSettled = "approval.settled"
        public static let clarifySettled = "clarify.settled"
        public static let sudoRequest = "sudo.request"
        public static let sudoExpire = "sudo.expire"
        public static let secretRequest = "secret.request"
        public static let secretExpire = "secret.expire"
        public static let mcpSetupRequest = "mcp.setup.request"
        public static let mcpSetupExpire = "mcp.setup.expire"
        public static let sessionUsage = "session.usage"
        public static let sessionInfo = "session.info"
        public static let sessionTitle = "session.title"
        public static let sessionResumeProgress = "session.resume_progress"
        public static let sessionReclaimed = "session.reclaimed"
        public static let sessionsChanged = "sessions.changed"
        /// The gateway's cron store changed (job added/removed/paused/fired) —
        /// empty payload, refetch to see what.
        public static let cronChanged = "cron.changed"
        /// A live session's goal / loop / heartbeat state changed: `{control}`
        /// (`SessionControlState(event:)`).
        public static let sessionControlUpdate = "session.control.update"
        public static let notificationShow = "notification.show"
        /// Withdraws the notice a `notification.show` with the same `key` set.
        public static let notificationClear = "notification.clear"
        public static let error = "error"
        /// Nested agent activity arrives as `subagent.*` (open sub-set).
        public static let subagentPrefix = "subagent."
        /// A delegated child began / ended (`{goal, task_count, task_index,
        /// subagent_id?, …}`). Several may run at once (`task_count > 1`).
        public static let subagentStart = "subagent.start"
        public static let subagentComplete = "subagent.complete"
        /// Client-local: a server→client request routed onto the event
        /// stream (`GatewayEvent(serverRequest:)`). Never on the wire.
        public static let serverRequest = "mercury.server_request"
        /// Contract ≥ 7: withdraws an open server request `{id, method,
        /// reason}` (`ServerRequestCancel`). Replaces every `*.expire`.
        public static let requestCancel = "request.cancel"
        /// Contract ≥ 7: a connection operation (MCP install / enable /
        /// authorize, connector connect) opened a consent card
        /// (`ConnectionRequest`). Replaces `mcp.setup.request`.
        public static let connectionRequest = "connection.request"
        /// One target transition or the settlement of an open connection
        /// operation (full snapshot plus `owner`).
        public static let connectionUpdate = "connection.update"
        /// A `/btw` side question was answered: `{task_id, text, question}`.
        public static let btwComplete = "btw.complete"
        /// The agent's full todo snapshot `{todos, revision}` (`TodoState`).
        /// Sent even when tool progress is off.
        public static let todoUpdated = "todo.updated"
        /// A self-improvement background review finished: `{text}`, one
        /// localized line. Arrives after the turn's `message.complete`; live
        /// only, never persisted.
        public static let reviewSummary = "review.summary"
        /// A plugin posted a card (`PluginCard`): `{plugin_id, card_id,
        /// directive?, text}`. Its durable row is a `plugin_card` notice.
        public static let pluginCard = "plugin.card"
    }

    /// `status.update` kinds with a defined meaning (open set).
    public enum StatusKind {
        /// Context compression started.
        public static let compacting = "compacting"
        /// Context compression finished.
        public static let compacted = "compacted"
    }
}

/// Result of `session.events.since` — the missed-event replay a reconnecting
/// client requests with its last observed seq.
///
/// A batch is applied *instead of* a full refresh, so everything it does not
/// carry is taken to have never happened. Decoding is therefore fail-closed:
/// the gateway answers every call with `events`, `latest_seq`, `truncated`,
/// `count` and `epoch` (`tui_gateway/methods_session.py`), and a response that
/// leaves any of the gap questions unanswered is reported as unusable rather
/// than read as a reassuring default. `isLossless(under:forSession:after:)` is
/// that verdict.
public struct EventReplayBatch: Sendable, Equatable {
    public var events: [GatewayEvent]
    public var latestSeq: Int?
    /// The requested watermark predates the ring buffer — a gap exists, so
    /// the caller must fall back to a full state refresh instead of replaying.
    /// Also true when the response never answered the question: an absent or
    /// unreadable field is not a "no gap".
    public var truncated: Bool
    /// Process identity of the seq numbering; compare against the
    /// `replay_epoch` learned at `gateway.ready` — a mismatch means the
    /// backend restarted and every watermark is stale. A canonical authority
    /// echoes the session epoch here instead (see `sessionEpoch`).
    public var epoch: String?
    /// Canonical session authority only: the batch's `replay_epoch`, the
    /// session's own numbering, which then supersedes `epoch`. Nil (or
    /// empty on the wire) from a legacy backend.
    public var sessionEpoch: String?
    /// `snapshot_required` (canonical authority): the window cannot be
    /// replayed — the caller must re-snapshot. Read as `truncated` too.
    public var snapshotRequired: Bool
    /// The response could not be read as a whole batch: `events` absent or
    /// not an array, an entry that is not a decodable event frame, an
    /// unreadable `truncated`, or a `count` disagreeing with the entries
    /// decoded. The frames in hand are then a subset of what was sent — a
    /// gap, not a replay. An unreadable `open_requests` counts too.
    public var malformed: Bool
    /// `open_requests` (contract ≥ 7; always sent there): the server
    /// requests still open for the session, oldest first. `[]` when absent
    /// (contract 6) or when `malformed`. Re-deliver them after the replayed
    /// events, deduplicated by `id`; they take priority over any
    /// `pending_*` snapshot (see `LiveSessionSnapshot.openRequests`).
    public var openRequests: [ServerRequest]

    public init(result: JSONValue) {
        let entries = result["events"]?.arrayValue
        // Replay needs structural evidence; the ordinary live decoder remains permissive.
        let decoded =
            entries?.compactMap { entry -> GatewayEvent? in
                guard let type = entry["type"]?.stringValue,
                    !type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    entry["payload"]?.objectValue != nil
                else { return nil }
                return GatewayEvent(eventParams: entry)
            } ?? []
        self.events = decoded
        self.latestSeq = result["latest_seq"]?.intValue
        let gap = result["truncated"]?.boolValue
        let snapshotRequired = result["snapshot_required"]?.boolValue == true
        self.snapshotRequired = snapshotRequired
        self.truncated = (gap ?? true) || snapshotRequired
        self.epoch = result["epoch"]?.stringValue
        self.sessionEpoch = result["replay_epoch"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        // `count` is the gateway's own tally of what it put in `events`
        // (`len(frames)`), so it is the one field that can contradict an
        // entry dropped on the way in. A backend that omits it says nothing,
        // and the per-entry check already covers the drop.
        let countField = result["count"]
        let openRequests = ServerRequest.openRequests(in: result)
        self.openRequests = openRequests ?? []
        self.malformed =
            gap == nil
            || openRequests == nil
            || entries == nil
            || entries?.count != decoded.count
            || (countField != nil && countField?.intValue != decoded.count)
    }

    /// Whether these frames are provably every event after `watermark`, for
    /// `sessionID`, under the epoch `expected` — the identity and numbering
    /// the watermark was taken with: the session's own epoch on a canonical
    /// authority (compared with `sessionEpoch`), else the process epoch from
    /// `gateway.ready` (compared with `epoch`). False is not "an error occurred": it is
    /// "this answer is not evidence that nothing was missed", and the caller
    /// must refresh instead of replaying.
    ///
    /// Required evidence, based on `tui_gateway/event_replay.py` and
    /// `methods_session.py`. The backend reads frames and metadata separately;
    /// requiring complete coverage may conservatively reject a racing answer:
    ///
    /// - The epoch is present and equal. It has been echoed here since the
    ///   same gateway commit that first advertised `replay_epoch` at
    ///   `gateway.ready`, so a caller holding an epoch is by construction
    ///   talking to a gateway that returns one; an older backend leaves the
    ///   caller with no epoch at all and never reaches this check.
    /// - `latest_seq` is the session's current highest stamp, read straight
    ///   after the frames, so it is never below the watermark the client
    ///   reached. Backends before upstream 12c3d5c968 dropped the counter
    ///   with an evicted ring (`_replay_next_seq.pop`), restarting the
    ///   session at 1 while `truncated` read False; a `latest_seq` below the
    ///   watermark, or one absent or unreadable, is the trace that leaves, so
    ///   it is refused. Since 12c3d5c968 eviction keeps the counter and
    ///   raises the truncation watermark instead, so an old watermark gets
    ///   `truncated: true` and never reaches this check.
    /// - Every replayed frame is stamped with an integer `seq` and carries
    ///   the session id it was requested for (`_stamp_event` only records
    ///   frames with a session id, and `events_since` reads that session's
    ///   ring), the ring ascends by exactly one, and `truncated == false`
    ///   means the first frame returned is `watermark + 1`. So the frames
    ///   must be the contiguous run `watermark + 1 … latest_seq`: a hole, a
    ///   repeat, a reordering, an unstamped or fractional seq, or a frame
    ///   from another session invalidates the batch as a whole rather than
    ///   the frame alone — the caller applies all of it or none of it.
    ///
    /// Numeric validation operates on JSONValue's Double representation, not
    /// lexical JSON numbers: rounded fractions and large counters cannot be
    /// recovered here. Int(exactly:) checks the represented value only.
    ///
    /// Residual, on backends before 12c3d5c968 only: an evicted session whose
    /// restarted counter catches up to `watermark` can answer exactly like a
    /// real continuation. Current backends keep seq monotonic across eviction
    /// and report the lost ring as `truncated`, which closes it.
    public func isLossless(
        under expected: String, forSession sessionID: String, after watermark: Int
    ) -> Bool {
        guard !truncated, !malformed, (sessionEpoch ?? epoch) == expected else { return false }
        // Seqs start at 1, so a watermark below 0 was never stamped by this
        // contract, and `latest` must still be at or past where we got to.
        guard watermark >= 0, let latest = latestSeq, latest >= watermark else { return false }
        var previous = watermark
        for event in events {
            guard event.sessionID == sessionID, let seq = event.seq else { return false }
            // A canonical frame stamped under another numbering is not part
            // of this run, however its seq lines up.
            if let sessionEpoch, let frameEpoch = event.replayEpoch, frameEpoch != sessionEpoch {
                return false
            }
            // `previous + 1` unchecked would trap on a watermark at Int.max.
            let (next, overflowed) = previous.addingReportingOverflow(1)
            guard !overflowed, seq == next else { return false }
            previous = next
        }
        // Separate backend reads can race with stamping. An absent tail is
        // still unproven coverage, even if it might arrive on the live socket.
        return previous == latest
    }
}

// MARK: - Typed payloads

/// What an approval asks permission for (`ApprovalKind` in
/// `tui_gateway/contracts/server_requests.py`). An absent `kind` is a command.
public enum ApprovalKind: Sendable, Equatable {
    case command
    case access(path: String, readWrite: Bool)
    case network(host: String, label: String?)
    /// The agent creates scheduled jobs (hermes v1.1.0): `description` is the
    /// job as the user will see it, or `ApprovalRequest.jobs` lists several.
    /// `command` is a synthetic string that means nothing to the user.
    case schedule
    /// The agent changes an existing job; `description` lists each change.
    case scheduleEdit
    /// One paid job, such as a video (after hermes v1.1.2): `description` is
    /// its price and what it buys. A yes covers this job only.
    case spend
}

/// One job of a batched `schedule` approval. `index` (1-based) is what the
/// answer's `include` names.
public struct ApprovalJob: Sendable, Equatable, Identifiable {
    public var index: Int
    public var name: String
    public var summary: String
    public var id: Int { index }

    public init(index: Int, name: String, summary: String) {
        self.index = index
        self.name = name
        self.summary = summary
    }

    init?(json: JSONValue) {
        guard let index = json["index"]?.intValue, index >= 1 else { return nil }
        self.init(
            index: index, name: json["name"]?.stringValue ?? "",
            summary: json["summary"]?.stringValue ?? "")
    }
}

extension GatewayEvent {
    /// A `message.complete` that paused the turn rather than ending it: the
    /// wire sends `paused: true` on a completion whose `status` is
    /// `interrupted` (there is no `paused` status).
    public var isPausedCompletion: Bool {
        type == Kind.messageComplete && payload["paused"]?.boolValue == true
    }
}

/// `approval.request` — session-keyed: at most one is SHOWN per session;
/// answer with `approval.respond {session_id, choice, request_id?}`. The
/// server queues approvals and resolves the oldest when no `request_id` is
/// given, so pass one when the payload carries it — a queue of several must
/// not resolve a different entry than the card the user saw.
public struct ApprovalRequest: Sendable, Equatable, Identifiable {
    /// Decode the matching pending-prompt snapshot with the full live vocabulary.
    public init?(payload: JSONValue, sessionID: String?) {
        self.init(event: GatewayEvent(type: GatewayEvent.Kind.approvalRequest, sessionID: sessionID, payload: payload))
    }

    public var sessionID: String
    /// Present on current backends (approvals are queued server-side);
    /// absent on older ones, where session-keyed respond is exact. On a
    /// session authority this is the prompt's `prompt_id`, which also
    /// addresses the response.
    public var requestID: String?
    /// Session authority only: the generation the prompt was raised in, which
    /// `approval.respond` must echo. Nil on the legacy wire and for server
    /// requests.
    public var executionGeneration: Int? = nil
    public var command: String?
    public var description: String?
    /// Server-derived subset of once/session/always/deny.
    public var choices: [String]
    /// Command (default), filesystem access, or network host.
    public var kind: ApprovalKind = .command
    /// Optional server-supplied risk blurb.
    public var risk: String?
    /// The jobs of a batched `schedule` card, else empty. When it isn't, an
    /// allow answer must name the ones to keep (`include`): a session
    /// authority refuses an allow without it.
    public var jobs: [ApprovalJob] = []
    /// Which policy asked, and what saved approvals already cover (hermes
    /// v1.1.0+). Saved rules are quoted in backticks.
    public var why: String?
    /// Command cards: the terminal backend it runs under (`local`, `docker`,
    /// `ssh`, a plugin's name…); `device` is the user's own computer.
    public var runsOn: String?
    /// What is known about `runsOn`; nil when not reported or not readable.
    public var boundary: ApprovalBoundary?
    /// Command cards for a connector call: whom it reaches, and as whom.
    public var effect: ApprovalEffect?
    /// Command cards for a file write: the change. `command` holds the same
    /// change as shortened text.
    public var fileDiff: ApprovalFileDiff?

    /// The `srq-<hex>` id of the server→client request this came from
    /// (contract ≥ 7): answer it with `answerServerRequest(id:result:)` and
    /// `ServerRequestResult.approval(choice:)`. Nil for the contract-6
    /// `approval.request` event and `pending_approval` snapshot, which are
    /// answered with `respondApproval`.
    public var serverRequestID: String? = nil

    public var id: String { requestID ?? sessionID }

    /// Contract ≥ 7: an `approval` server request. Same field names as the
    /// contract-6 payload, but fail-closed: the contract requires
    /// `session_id` and `request_id`, and a present `command`,
    /// `description` or `choices` of the wrong type refuses the request
    /// rather than showing a card with guessed content.
    public init?(serverRequest request: ServerRequest) {
        let params = request.params
        guard request.method == ServerRequest.Method.approval,
            let sessionID = request.sessionID, !sessionID.isEmpty,
            params.objectValue != nil,
            let requestID = params["request_id"]?.stringValue, !requestID.isEmpty,
            promptField(params["command"], isA: \.stringValue),
            promptField(params["description"], isA: \.stringValue),
            promptStrings(params["choices"]) != .malformed,
            params["kind"]?.stringValue != "approval",
            var decoded = ApprovalRequest(payload: params, sessionID: sessionID)
        else { return nil }
        decoded.serverRequestID = request.id
        decoded.executionGeneration = nil
        self = decoded
    }

    public init?(event: GatewayEvent) {
        guard event.type == GatewayEvent.Kind.approvalRequest,
            let sessionID = event.sessionID
        else { return nil }
        self.sessionID = sessionID
        self.requestID =
            event.payload["request_id"]?.stringValue ?? event.payload["prompt_id"]?.stringValue
        self.executionGeneration = event.payload["execution_generation"]?.intValue
        self.command = event.payload["command"]?.stringValue
        self.description = event.payload["description"]?.stringValue
        self.risk = event.payload["risk"]?.stringValue
        self.why = event.payload["why"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }

        // A session authority uses `kind` for the prompt type and puts the
        // card's own kind in `approval_kind`. Only the kinds whose body
        // is their description are read from it: its access and network
        // prompts carry no `path` or `host`, so they stay command cards.
        var kind = event.payload["kind"]?.stringValue
        if kind == "approval",
            let own = event.payload["approval_kind"]?.stringValue,
            ["schedule", "schedule_edit", "spend"].contains(own)
        {
            kind = own
        }
        // Fail closed: an incomplete or unknown kind is not shown.
        switch kind {
        case nil, "command", "approval":
            // "approval" is the session-authority prompt discriminator, not
            // an ApprovalKind; `init(serverRequest:)` rejects it.
            self.kind = .command
            // Extra context only: an unreadable part is left out, and the
            // command and description still show.
            self.runsOn = ApprovalText.name(event.payload["runs_on"])
            self.boundary = runsOn == nil ? nil : ApprovalBoundary(json: event.payload["boundary"])
            self.effect = ApprovalEffect(json: event.payload["effect"])
            self.fileDiff = ApprovalFileDiff(json: event.payload["file_diff"])
        case "access":
            guard let path = event.payload["path"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty
            else { return nil }
            self.kind = .access(
                path: path, readWrite: event.payload["access"]?.stringValue == "read_write")
        case "network":
            guard let host = event.payload["host"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty
            else { return nil }
            self.kind = .network(host: host, label: event.payload["label"]?.stringValue)
        case "schedule":
            self.kind = .schedule
            // Every job must be readable: a dropped row would be saved, or
            // left out, without the user seeing it.
            if let listed = event.payload["jobs"], listed != .null {
                guard let rows = listed.arrayValue else { return nil }
                let jobs = rows.compactMap(ApprovalJob.init(json:))
                guard jobs.count == rows.count, Set(jobs.map(\.index)).count == jobs.count
                else { return nil }
                self.jobs = jobs
            }
        case "schedule_edit":
            self.kind = .scheduleEdit
        case "spend":
            self.kind = .spend
        default:
            return nil
        }

        if let listed = event.payload["choices"]?.arrayValue?.compactMap(\.stringValue),
            !listed.isEmpty
        {
            self.choices = listed
        } else {
            // Derive like the server does when choices is absent:
            // allow_permanent/allow_session absent mean *allowed* (!= false).
            var derived = ["once"]
            if event.payload["smart_denied"]?.truthy != true {
                if event.payload["allow_session"]?.boolValue != false { derived.append("session") }
                if event.payload["allow_permanent"]?.boolValue != false { derived.append("always") }
            }
            derived.append("deny")
            self.choices = derived
        }
    }
}

/// `clarify.request` — correlated by `request_id`; may be cleared by a
/// matching `clarify.expire`. Empty answer = skip.
///
/// Two wire shapes: the historical single question (`question`/`choices` at
/// the top level), and the batch shape (v0.20.5+) — `questions: [{qid,
/// question, choices, multi_select}]` with NO top-level question. Batch
/// answers go per question via `clarify.respond {request_id, question_id,
/// answer}` (each returns the still-unanswered `remaining` qids; the batch
/// resolves when it empties); a respond with no question_id cancels the
/// whole batch.
public struct ClarifyRequest: Sendable, Equatable, Identifiable {
    /// Decode the matching pending-prompt snapshot with the full live vocabulary.
    public init?(payload: JSONValue, sessionID: String?) {
        self.init(event: GatewayEvent(type: GatewayEvent.Kind.clarifyRequest, sessionID: sessionID, payload: payload))
    }

    public struct Question: Sendable, Equatable, Identifiable {
        public var qid: String
        public var question: String
        public var choices: [String]
        public var multiSelect: Bool

        public var id: String { qid }

        public init(qid: String, question: String, choices: [String] = [], multiSelect: Bool = false) {
            self.qid = qid
            self.question = question
            self.choices = choices
            self.multiSelect = multiSelect
        }

        /// One `params.questions` entry of a contract ≥ 7 batch
        /// (`ClarifyQuestion` in the contract): non-empty `qid` and a
        /// `question` string are required; `choices` and `multi_select`
        /// must have their declared types when present.
        init?(serverRequestEntry entry: JSONValue) {
            guard entry.objectValue != nil,
                let qid = entry["qid"]?.stringValue, !qid.isEmpty,
                let question = entry["question"]?.stringValue,
                promptStrings(entry["choices"]) != .malformed,
                promptField(entry["multi_select"], isA: \.boolValue)
            else { return nil }
            self.init(
                qid: qid, question: question,
                choices: ClarifyRequest.cleanChoices(entry["choices"]),
                multiSelect: entry["multi_select"]?.boolValue ?? false)
        }
    }

    public var requestID: String
    public var sessionID: String?
    /// Session authority only: the generation the prompt was raised in, which
    /// `clarify.respond` must echo (its `prompt_id` is `requestID`). Nil on
    /// the legacy wire and for server requests.
    public var executionGeneration: Int? = nil
    public var question: String
    /// nil/empty = free-text question.
    public var choices: [String]
    public var multiSelect: Bool
    /// Non-empty = batch shape; `question`/`choices` above are then empty.
    public var questions: [Question]
    /// Batch answers already locked server-side (qid → answer) — present on
    /// the resume payload's `pending_clarify` snapshot after a reconnect,
    /// and on a replayed contract ≥ 7 request (`params.answers`).
    /// A skipped lock (`null` on the wire) is `""`, which the server also
    /// reads as skipped — it is locked, never asked again.
    public var lockedAnswers: [String: String]
    /// The `srq-<hex>` id of the server→client request this came from
    /// (contract ≥ 7; equal to `requestID`). Answer it with
    /// `answerServerRequest(id:result:)` — one `ServerRequestResult.clarify`
    /// for the whole request, batch or not — and lock batch answers early
    /// with `lockClarifyAnswer`. Nil for the contract-6 `clarify.request`
    /// event and `pending_clarify` snapshot, answered with `respondClarify`.
    public var serverRequestID: String? = nil

    public var id: String { requestID }
    public var isBatch: Bool { !questions.isEmpty }

    /// Contract ≥ 7: a `clarify` server request. `requestID` is the request
    /// id, which is also the correlation id for `clarify.lock`.
    ///
    /// Present `params.questions` makes it a batch, and then the top-level
    /// `question`/`choices` stay empty. Decoding is fail-closed where the
    /// contract-6 path is lenient: a request without `session_id`, a batch
    /// with no questions, with an entry that does not decode or with a
    /// repeated qid, a single request without a `question` string, or a
    /// locked answer that is not a string refuses the whole request. A
    /// dropped question would let the app submit `{answers}` for the rest,
    /// so the batch would look complete to the backend while one question
    /// was never asked.
    public init?(serverRequest request: ServerRequest) {
        let params = request.params
        guard request.method == ServerRequest.Method.clarify,
            let sessionID = request.sessionID, !sessionID.isEmpty,
            params.objectValue != nil
        else { return nil }

        var locked: [String: String] = [:]
        if let answers = promptValue(params["answers"]) {
            guard let object = answers.objectValue else { return nil }
            for (qid, value) in object {
                if case .null = value {
                    locked[qid] = ""
                    continue
                }
                guard let answer = value.stringValue else { return nil }
                locked[qid] = answer
            }
        }

        if let rawQuestions = promptValue(params["questions"]) {
            guard let entries = rawQuestions.arrayValue, !entries.isEmpty else { return nil }
            var decoded: [Question] = []
            for entry in entries {
                guard let question = Question(serverRequestEntry: entry),
                    !decoded.contains(where: { $0.qid == question.qid })
                else { return nil }
                decoded.append(question)
            }
            self.question = ""
            self.choices = []
            self.multiSelect = false
            self.questions = decoded
        } else {
            guard let question = params["question"]?.stringValue,
                promptStrings(params["choices"]) != .malformed,
                promptField(params["multi_select"], isA: \.boolValue)
            else { return nil }
            self.question = question
            self.choices = Self.cleanChoices(params["choices"])
            self.multiSelect = params["multi_select"]?.boolValue ?? false
            self.questions = []
        }
        self.requestID = request.id
        self.serverRequestID = request.id
        self.sessionID = sessionID
        self.lockedAnswers = locked
    }

    public init?(event: GatewayEvent) {
        // A session authority's `clarify.request` carries `prompt_id` instead
        // of `request_id`; it is used the same way.
        guard event.type == GatewayEvent.Kind.clarifyRequest,
            let requestID = event.payload["request_id"]?.stringValue
                ?? event.payload["prompt_id"]?.stringValue
        else { return nil }
        self.requestID = requestID
        self.sessionID = event.sessionID
        self.executionGeneration = event.payload["execution_generation"]?.intValue
        self.question = event.payload["question"]?.stringValue ?? ""
        self.choices = Self.cleanChoices(event.payload["choices"])
        self.multiSelect = event.payload["multi_select"]?.truthy ?? false
        self.questions =
            event.payload["questions"]?.arrayValue?.compactMap { entry -> Question? in
                guard let qid = entry["qid"]?.stringValue, !qid.isEmpty else { return nil }
                return Question(
                    qid: qid,
                    question: entry["question"]?.stringValue ?? "",
                    choices: Self.cleanChoices(entry["choices"]),
                    multiSelect: entry["multi_select"]?.truthy ?? false)
            } ?? []
        var locked: [String: String] = [:]
        if let answers = event.payload["answers"]?.objectValue {
            for (qid, value) in answers { locked[qid] = value.stringValue ?? "" }
        }
        self.lockedAnswers = locked
    }

    fileprivate static func cleanChoices(_ json: JSONValue?) -> [String] {
        json?.arrayValue?
            .compactMap(\.stringValue)
            .filter { !$0.isEmpty && $0.count <= 200 && !$0.contains("\n") } ?? []
    }
}

/// `sudo.request` — the agent needs the user's sudo password. Correlated by
/// `request_id`; answer with `sudo.respond {request_id, password}`. The value
/// must never be logged or persisted. Empty answer = decline.
public struct SudoRequest: Sendable, Equatable, Identifiable {
    public var requestID: String
    public var sessionID: String?
    /// The command needing the password, redacted server-side (contract
    /// ≥ 7 only; nil on the contract-6 event).
    public var command: String? = nil
    /// The `srq-<hex>` id of the server→client request this came from
    /// (contract ≥ 7; equal to `requestID`). Answer with
    /// `answerServerRequest(id:result:)` and `ServerRequestResult.value(_:)`.
    /// Nil for the contract-6 `sudo.request` event (`respondSudo`).
    public var serverRequestID: String? = nil

    public var id: String { requestID }

    /// Contract ≥ 7: a `sudo` server request (`SudoRequestParams`).
    public init?(serverRequest request: ServerRequest) {
        guard request.method == ServerRequest.Method.sudo,
            let sessionID = request.sessionID, !sessionID.isEmpty,
            request.params.objectValue != nil,
            promptField(request.params["command"], isA: \.stringValue)
        else { return nil }
        self.requestID = request.id
        self.sessionID = sessionID
        self.command = request.params["command"]?.stringValue
        self.serverRequestID = request.id
    }

    public init?(event: GatewayEvent) {
        guard event.type == GatewayEvent.Kind.sudoRequest,
            let requestID = event.payload["request_id"]?.stringValue
        else { return nil }
        self.requestID = requestID
        self.sessionID = event.sessionID
    }
}

/// `secret.request` — a skill wants a credential captured into `env_var`.
/// Correlated by `request_id`; answer with `secret.respond {request_id,
/// value}`. The value must never be logged or persisted. Empty answer = skip.
public struct SecretRequest: Sendable, Equatable, Identifiable {
    public var requestID: String
    public var sessionID: String?
    public var prompt: String
    public var envVar: String?
    /// `metadata` of a contract ≥ 7 request (skill-specific context), when
    /// present.
    public var metadata: JSONValue? = nil
    /// The `srq-<hex>` id of the server→client request this came from
    /// (contract ≥ 7; equal to `requestID`). Answer with
    /// `answerServerRequest(id:result:)` and `ServerRequestResult.value(_:)`.
    /// Nil for the contract-6 `secret.request` event (`respondSecret`).
    public var serverRequestID: String? = nil

    public var id: String { requestID }

    /// Contract ≥ 7: a `secret` server request (`SecretRequestParams`):
    /// `env_var` and `prompt` are required, `metadata` must be an object
    /// when present.
    public init?(serverRequest request: ServerRequest) {
        let params = request.params
        guard request.method == ServerRequest.Method.secret,
            let sessionID = request.sessionID, !sessionID.isEmpty,
            params.objectValue != nil,
            let envVar = params["env_var"]?.stringValue, !envVar.isEmpty,
            let prompt = params["prompt"]?.stringValue,
            promptField(params["metadata"], isA: \.objectValue)
        else { return nil }
        self.requestID = request.id
        self.sessionID = sessionID
        self.prompt = prompt
        self.envVar = envVar
        self.metadata = promptValue(params["metadata"])
        self.serverRequestID = request.id
    }

    public init?(event: GatewayEvent) {
        guard event.type == GatewayEvent.Kind.secretRequest,
            let requestID = event.payload["request_id"]?.stringValue
        else { return nil }
        self.requestID = requestID
        self.sessionID = event.sessionID
        self.prompt = event.payload["prompt"]?.stringValue ?? ""
        self.envVar = event.payload["env_var"]?.stringValue
    }
}

/// `mcp.setup.request` — the agent's `setup_mcp` tool proposes installing,
/// enabling, or authorizing an MCP server and blocks (up to 10 minutes) on
/// the user's consent. Correlated by `request_id`; may be cleared by a
/// matching `mcp.setup.expire`. Answer with `mcp.setup.respond {request_id,
/// result}` where `result` is a JSON string `{status, server, detail?}` and
/// status ∈ installed|enabled|authorized|declined|error.
public struct McpSetupRequest: Sendable, Equatable, Identifiable {
    public var requestID: String
    public var sessionID: String?
    /// Catalog or config name of the MCP server.
    public var server: String
    /// One of install/enable/authorize.
    public var action: String
    /// The agent's one-line rationale, for display on the card.
    public var reason: String

    public var id: String { requestID }

    public init?(event: GatewayEvent) {
        guard event.type == GatewayEvent.Kind.mcpSetupRequest,
            let requestID = event.payload["request_id"]?.stringValue
        else { return nil }
        self.requestID = requestID
        self.sessionID = event.sessionID
        self.server = event.payload["server"]?.stringValue ?? ""
        self.action = event.payload["action"]?.stringValue ?? "install"
        self.reason = event.payload["reason"]?.stringValue ?? ""
    }
}

// MARK: - Strict field checks for server-request decoding

/// A present, non-null value; `null` reads as absent, the way the contract's
/// optional fields (`X | None = None`) treat it.
private func promptValue(_ value: JSONValue?) -> JSONValue? {
    guard let value, value != .null else { return nil }
    return value
}

/// True when the field is absent/null, or present with the declared type.
private func promptField<T>(_ value: JSONValue?, isA read: (JSONValue) -> T?) -> Bool {
    guard let value = promptValue(value) else { return true }
    return read(value) != nil
}

private enum PromptStrings { case absent, strings, malformed }

/// A `list[str]` field: absent/null, an array of strings, or malformed.
private func promptStrings(_ value: JSONValue?) -> PromptStrings {
    guard let value = promptValue(value) else { return .absent }
    guard let entries = value.arrayValue, entries.allSatisfy({ $0.stringValue != nil }) else {
        return .malformed
    }
    return .strings
}

/// Usage counters from `message.complete` / `session.usage`. These are
/// SESSION-CUMULATIVE snapshots (the server reports the agent's lifetime
/// counters, not per-turn deltas) — the latest snapshot replaces the
/// previous one; never sum them.
public struct TurnUsage: Sendable, Equatable {
    public var calls: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalTokens: Int
    /// Current context-window occupancy gauge. Only present when the
    /// backend's compressor reports real per-window numbers.
    public var contextUsed: Int?
    public var contextMax: Int?
    public var contextPercent: Int?
    /// `cache_warm_until` (epoch seconds): until when the session's prompt
    /// cache stays warm (`agent/prompt_cache_clock.py`). `0` decodes as the
    /// epoch, which is always past: the next request rewrites the prefix.
    /// Nil when absent (no known window).
    public var cacheWarmUntil: Date?
    /// `cache_hit_pct`, 0–100: the share of prompt tokens read from cache.
    public var cacheHitPercent: Int?

    public init?(json: JSONValue?) {
        guard let json, json.objectValue != nil else { return nil }
        self.calls = json["calls"]?.intValue ?? 0
        self.inputTokens = json["input"]?.intValue ?? 0
        self.outputTokens = json["output"]?.intValue ?? 0
        self.totalTokens = json["total"]?.intValue
            ?? (self.inputTokens + self.outputTokens)
        self.contextUsed = json["context_used"]?.intValue
        self.contextMax = json["context_max"]?.intValue
        self.contextPercent = json["context_percent"]?.intValue
        self.cacheWarmUntil = json["cache_warm_until"]?.doubleValue
            .map(Date.init(timeIntervalSince1970:))
        self.cacheHitPercent = json["cache_hit_pct"]?.intValue
    }
}
