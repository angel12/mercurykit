import Foundation

// The dashboard's cron routes (`hermes_cli/web_routers/cron.py`), which do
// what `cron.manage` can't: run now, run history, full prompts and edits.
// Every call takes the profile whose store holds the job.

/// A stored schedule (`parse_schedule` in upstream's `cron/jobs.py`).
public enum CronSchedule: Sendable, Equatable {
    /// A cron expression, read in the job's or profile's time zone.
    case cron(String)
    case interval(minutes: Int)
    /// One run. The ISO instant as stored, offset included.
    case once(String)

    init?(json: JSONValue) {
        switch json["kind"]?.stringValue {
        case "cron":
            guard let expression = json["expr"]?.stringValue else { return nil }
            self = .cron(expression)
        case "interval":
            guard let minutes = json["minutes"]?.intValue, minutes > 0 else { return nil }
            self = .interval(minutes: minutes)
        case "once":
            guard let runAt = json["run_at"]?.stringValue else { return nil }
            self = .once(runAt)
        default:
            return nil
        }
    }
}

/// One past or current run of a cron job.
public struct CronRun: Sendable, Equatable, Identifiable {
    public enum Outcome: Sendable, Equatable {
        case running
        case succeeded
        case failed
        /// It ran, but its result didn't reach where it was sent.
        case notDelivered
        case stopped
        case missed
    }

    public var id: String
    public var title: String?
    public var preview: String?
    public var startedAt: Date?
    public var endedAt: Date?
    /// nil when the backend doesn't say; never guess one.
    public var outcome: Outcome?
    /// Why it failed or was stopped, when the backend gives a reason.
    public var reason: String?
    /// The run's stored session. nil for a script-only run, which has none.
    public var sessionID: String?

    public init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        let source = json["source"]?.stringValue
        sessionID = source == "cron_output" || id.hasPrefix("cron_output:") ? nil : id
        title = json["title"]?.stringValue
        preview = json["preview"]?.stringValue
        startedAt = Self.date(json["started_at"])
        endedAt = Self.date(json["ended_at"])

        let titled = Self.titledOutcome(title)
        reason = titled?.reason
        if sessionID != nil, endedAt == nil,
            json["scheduler_owned"]?.boolValue ?? json["is_active"]?.truthy ?? false
        {
            outcome = .running
        } else if let verdict = json["execution_outcome"], let status = verdict["status"]?.stringValue {
            outcome =
                status == "completed" && verdict["delivery_outcome"]?.stringValue == "failed"
                ? .notDelivered : Self.outcome(status: status)
        } else {
            outcome = titled?.outcome
        }
    }

    private static func date(_ value: JSONValue?) -> Date? {
        value?.doubleValue.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }

    private static func outcome(status: String) -> Outcome? {
        switch status.lowercased() {
        case "claimed", "running": .running
        case "completed", "succeeded", "ok": .succeeded
        case "failed", "error": .failed
        case "delivery failed": .notDelivered
        case "cancelled": .stopped
        case "missed": .missed
        default: nil
        }
    }

    /// A run with no session is titled `<STATUS> · <reason>`
    /// (`_execution_status_title`). Any other title isn't a verdict.
    private static func titledOutcome(_ title: String?) -> (outcome: Outcome, reason: String?)? {
        guard let title, let separator = title.range(of: " · ") else { return nil }
        let label = String(title[..<separator.lowerBound])
        guard label == label.uppercased(), let outcome = outcome(status: label) else { return nil }
        let reason = title[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (outcome, reason.isEmpty ? nil : reason)
    }
}

/// Where a job can send its results (`cron_delivery_targets`).
public struct CronDeliveryTarget: Sendable, Equatable, Identifiable {
    /// The `deliver` value: `local`, a platform, or `bot-chat:<profile>`.
    public var id: String
    public var name: String
    /// False when the platform is connected but has no home channel, so a
    /// delivery to it would fail.
    public var isReady: Bool

    public init(id: String, name: String, isReady: Bool = true) {
        self.id = id
        self.name = name
        self.isReady = isReady
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
        self.init(
            id: id, name: json["name"]?.stringValue ?? id,
            isReady: json["home_target_set"]?.boolValue ?? true)
    }
}

/// The fields to write. nil fields are left off the wire, so an edit never
/// rewrites what the user didn't touch.
public struct CronJobFields: Sendable, Equatable {
    public var name: String?
    public var prompt: String?
    /// Any form upstream's `parse_schedule` takes: a cron expression, "every
    /// 2h", or an ISO local time for a single run.
    public var schedule: String?
    public var deliver: String?

    public init(
        name: String? = nil, prompt: String? = nil, schedule: String? = nil, deliver: String? = nil
    ) {
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.deliver = deliver
    }

    public var isEmpty: Bool { self == CronJobFields() }

    var json: JSONValue {
        let fields = [
            ("name", name), ("prompt", prompt), ("schedule", schedule), ("deliver", deliver),
        ]
        return .object(
            fields.reduce(into: [:]) { object, field in
                if let value = field.1 { object[field.0] = .string(value) }
            })
    }
}

extension HermesRESTClient {
    /// `POST …/trigger` can hold its response until the run ends, and agent
    /// runs can take hours. Upstream's desktop allows the same day.
    public static let cronTriggerTimeout: TimeInterval = 24 * 60 * 60

    /// Every job in the profile's store, paused ones included, with full
    /// prompts and whether each is running.
    public func cronJobs(profile: String) async throws -> [CronJob] {
        let json = try await get("/api/cron/jobs", query: profileQuery(profile))
        guard let rows = json.arrayValue else {
            throw HermesError.malformedResponse("cron jobs returned no list")
        }
        return rows.compactMap(CronJob.init(json:))
    }

    /// A job's runs, newest first. The backend caps `limit` at 100.
    public func cronJobRuns(jobID: String, profile: String, limit: Int = 20) async throws -> [CronRun] {
        let json = try await get(
            cronPath(jobID, "/runs"),
            query: profileQuery(profile) + [URLQueryItem(name: "limit", value: String(limit))])
        return json["runs"]?.arrayValue?.compactMap(CronRun.init(json:)) ?? []
    }

    public func createCronJob(_ fields: CronJobFields, profile: String) async throws -> CronJob {
        try cronJob(
            await post("/api/cron/jobs", query: profileQuery(profile), body: fields.json))
    }

    public func updateCronJob(
        jobID: String, fields: CronJobFields, profile: String
    ) async throws -> CronJob {
        try cronJob(
            await send(
                "PUT", cronPath(jobID), query: profileQuery(profile),
                body: ["updates": fields.json]))
    }

    /// Run the job now, leaving its schedule alone. A paused job is resumed
    /// by it. Depending on the backend this returns once the run is claimed
    /// or only when it ends, so follow progress with `cronJobs` instead of
    /// waiting, and don't read a dropped connection as a failed run. A 409
    /// means it was already running.
    public func runCronJob(jobID: String, profile: String) async throws {
        _ = try await send(
            "POST", cronPath(jobID, "/trigger"), query: profileQuery(profile),
            timeout: Self.cronTriggerTimeout)
    }

    /// Ask the job's current run to stop; it ends a moment later. False when
    /// nothing was running.
    public func stopCronJobRun(jobID: String, profile: String) async throws -> Bool {
        let json = try await send(
            "POST", cronPath(jobID, "/cancel"), query: profileQuery(profile))
        return json["cancelled"]?.boolValue ?? false
    }

    /// Always includes `local` (keep the result in the run history only).
    public func cronDeliveryTargets(profile: String) async throws -> [CronDeliveryTarget] {
        let json = try await get("/api/cron/delivery-targets", query: profileQuery(profile))
        return json["targets"]?.arrayValue?.compactMap(CronDeliveryTarget.init(json:)) ?? []
    }

    private func cronPath(_ jobID: String, _ suffix: String = "") -> String {
        "/api/cron/jobs/\(encodePathComponent(jobID))\(suffix)"
    }

    private func cronJob(_ json: JSONValue) throws -> CronJob {
        guard let job = CronJob(json: json) else {
            throw HermesError.malformedResponse("cron route returned no job")
        }
        return job
    }
}
