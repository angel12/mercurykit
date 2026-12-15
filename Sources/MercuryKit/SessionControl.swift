import Foundation

// Persisted goal state for one live session, from hermes `session.control.read`
// / `session.control` (`tui_gateway/methods_session_control.py`, and the
// session authority's `gateway/session_control_actions.py`), plus the
// `session.control.update` event either one sends after a change. Both sockets
// take the same params. Loop and heartbeat state ride the same snapshot; the
// kit decodes only the goal for now.

/// A goal's lifecycle status (`hermes_cli/goals/manager.py`). Open: an
/// unknown value decodes as-is.
public struct GoalStatus: RawRepresentable, Sendable, Hashable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let active = Self(rawValue: "active")
    public static let paused = Self(rawValue: "paused")
    public static let done = Self(rawValue: "done")
}

/// The frontend-safe goal fields (`GoalSnapshot`, contracts/config_free_tier_control.py).
public struct GoalSnapshot: Sendable, Equatable {
    public var title: String
    public var status: GoalStatus
    public var turnsUsed: Int
    public var maxTurns: Int
    public var subgoals: [String]
    public var pausedReason: String?
    public var lastVerdict: String?
    public var lastReason: String?
    /// The goal waits on something (a time, another session, a process):
    /// resuming then is `goal.unwait`, not `goal.resume`.
    public var isWaiting: Bool

    /// `hermes_cli/goals/manager.py::BUDGET_PAUSE_PREFIX`.
    static let budgetPausePrefix = "turn budget exhausted"

    public init(
        title: String, status: GoalStatus, turnsUsed: Int = 0, maxTurns: Int = 0, subgoals: [String] = [],
        pausedReason: String? = nil, lastVerdict: String? = nil, lastReason: String? = nil,
        isWaiting: Bool = false
    ) {
        self.title = title
        self.status = status
        self.turnsUsed = turnsUsed
        self.maxTurns = maxTurns
        self.subgoals = subgoals
        self.pausedReason = pausedReason
        self.lastVerdict = lastVerdict
        self.lastReason = lastReason
        self.isWaiting = isWaiting
    }

    init?(json: JSONValue?) {
        guard let json, let title = json["title"]?.stringValue, !title.isEmpty else { return nil }
        self.init(
            title: title,
            status: GoalStatus(rawValue: json["status"]?.stringValue ?? "active"),
            turnsUsed: max(0, json["turns_used"]?.intValue ?? 0),
            maxTurns: max(0, json["max_turns"]?.intValue ?? 0),
            subgoals: (json["subgoals"]?.arrayValue ?? []).compactMap(\.stringValue),
            pausedReason: json["paused_reason"]?.stringValue.nonEmpty,
            lastVerdict: json["last_verdict"]?.stringValue.nonEmpty,
            lastReason: json["last_reason"]?.stringValue.nonEmpty,
            isWaiting: json["wait_barrier"]?.objectValue != nil)
    }

    /// Paused only because it used every turn of its round. `goal.resume`
    /// then starts a fresh round of `maxTurns` (hermes ≥ v1.0.4), which
    /// Desktop offers as "Continue".
    public var isBudgetSpent: Bool {
        status == .paused && !isWaiting && pausedReason?.hasPrefix(Self.budgetPausePrefix) == true
    }
}

/// One session's control state at a revision (`SessionControlSnapshot`).
public struct SessionControlState: Sendable, Equatable {
    /// Nil when the session has no goal (none set, or cleared).
    public var goal: GoalSnapshot?
    /// A hash of the visible state, `""` when empty. Compare to skip a no-op repaint.
    public var revision: String

    public init(goal: GoalSnapshot? = nil, revision: String = "") {
        self.goal = goal
        self.revision = revision
    }

    /// Decodes a `control` object: `session.control.read`'s and
    /// `session.control`'s `result.control`, or the `session.control.update`
    /// event's `payload.control`.
    public init(control: JSONValue?) {
        goal = GoalSnapshot(json: control?["goal"])
        revision = control?["revision"]?.stringValue ?? ""
    }

    /// The `session.control.update` payload, or nil for any other event.
    public init?(event: GatewayEvent) {
        guard event.type == GatewayEvent.Kind.sessionControlUpdate, let control = event.payload["control"],
            control.objectValue != nil
        else { return nil }
        self.init(control: control)
    }
}

/// The goal actions `session.control` accepts (`SessionControlAction`).
public enum GoalAction: String, Sendable, CaseIterable {
    case pause = "goal.pause"
    /// Also how an out-of-turns goal continues (`GoalSnapshot.isBudgetSpent`).
    case resume = "goal.resume"
    case clear = "goal.clear"
    /// Releases a goal's wait barrier.
    case unwait = "goal.unwait"
}

/// `session.control`'s reply: the resulting state and the command's one line.
public struct SessionControlOutcome: Sendable, Equatable {
    public var state: SessionControlState
    /// The command's user-facing text (`output`, else `message`/`notice`), if any.
    public var message: String?

    init(result: JSONValue) {
        state = SessionControlState(control: result["control"])
        let dispatch = result["dispatch"]
        message = dispatch?["output"]?.stringValue.nonEmpty
            ?? dispatch?["message"]?.stringValue.nonEmpty
            ?? dispatch?["notice"]?.stringValue.nonEmpty
    }
}

extension HermesConnection {
    /// `session.control.read` — the live session's goal state.
    public func sessionControl(sessionID: String) async throws -> SessionControlState {
        let result = try await request("session.control.read", params: ["session_id": .string(sessionID)])
        return SessionControlState(control: result["control"])
    }

    /// `session.control` — run one goal action and return the state it left.
    public func performGoalAction(_ action: GoalAction, sessionID: String) async throws -> SessionControlOutcome {
        SessionControlOutcome(result: try await request(
            "session.control", params: ["session_id": .string(sessionID), "action": .string(action.rawValue)]))
    }
}

extension GatewayEvent {
    /// `message.complete.unsaved` (hermes ≥ v1.0.4): the session store did
    /// not take this turn's reply, so it is gone after a reload. The value is
    /// the storage cause (e.g. `disk`); nil when the reply was saved.
    public var unsavedCause: String? {
        guard type == Kind.messageComplete else { return nil }
        return payload["unsaved"]?.stringValue.nonEmpty
    }

    /// `message.complete.warning`: the server's one-line notice for the turn
    /// (for an unsaved reply, what happened and what to do).
    public var completionWarning: String? {
        guard type == Kind.messageComplete else { return nil }
        return payload["warning"]?.stringValue.nonEmpty
    }
}
