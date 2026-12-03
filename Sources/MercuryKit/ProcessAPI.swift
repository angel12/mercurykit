import Foundation

// Background processes a session started (terminal tool `background: true`),
// from hermes tui_gateway `process.list` / `process.kill`
// (`tui_gateway/methods_tools.py`, entries from
// `tools/process_registry.list_sessions` plus `output_tail`). Both are
// `live_session` methods: the session must be open on this gateway.

/// One background process owned by a session.
public struct BackgroundProcessEntry: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        case running
        case exited
        /// A status this client doesn't know yet, shown rather than dropped.
        case unknown(String)

        init(_ raw: String?) {
            switch raw {
            case "running": self = .running
            case "exited": self = .exited
            default: self = .unknown(raw ?? "")
            }
        }
    }

    /// The registry's process id (the wire calls it `session_id`).
    public let id: String
    public let command: String
    public let cwd: String?
    public let pid: Int?
    /// Backend-local time without a zone; display only, never parsed.
    public let startedAt: String?
    /// Seconds running when the list was produced.
    public let uptimeSeconds: Int
    public let status: Status
    public let exitCode: Int?
    /// Up to the last 4000 characters of output.
    public let outputTail: String
    public let notifyOnComplete: Bool
    /// Session authority only: why it ended (`killed`, `exited`, ...).
    public let completionReason: String?

    public init(
        id: String, command: String, cwd: String? = nil, pid: Int? = nil, startedAt: String? = nil,
        uptimeSeconds: Int = 0, status: Status, exitCode: Int? = nil, outputTail: String = "",
        notifyOnComplete: Bool = false, completionReason: String? = nil
    ) {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.pid = pid
        self.startedAt = startedAt
        self.uptimeSeconds = uptimeSeconds
        self.status = status
        self.exitCode = exitCode
        self.outputTail = outputTail
        self.notifyOnComplete = notifyOnComplete
        self.completionReason = completionReason
    }

    /// Nil when the entry has no process id (nothing to address it by).
    /// `now` only matters for a session-authority row still running: its
    /// uptime is counted from `started_epoch`.
    public init?(json: JSONValue, now: Date = Date()) {
        guard let id = json["session_id"]?.stringValue, !id.isEmpty else { return nil }
        let started = json["started_epoch"]?.doubleValue
        let ended = json["exited_at"]?.doubleValue
        let uptime =
            json["uptime_seconds"]?.intValue
            ?? started.map { Int(max(0, (ended ?? now.timeIntervalSince1970) - $0)) }
            ?? 0
        self.init(
            id: id,
            command: json["command"]?.stringValue ?? "",
            cwd: json["cwd"]?.stringValue,
            pid: json["pid"]?.intValue,
            startedAt: json["started_at"]?.stringValue,
            uptimeSeconds: uptime,
            status: Status(json["status"]?.stringValue),
            exitCode: json["exit_code"]?.intValue,
            outputTail: json["output_tail"]?.stringValue ?? json["output_preview"]?.stringValue ?? "",
            notifyOnComplete: json["notify_on_complete"]?.boolValue ?? false,
            completionReason: json["completion_reason"]?.stringValue)
    }
}
