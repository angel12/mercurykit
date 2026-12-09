import Foundation

/// One rate-limit window on a `model.options` provider row's `usage`:
/// `{label, used_percent, resets_at, scope}`.
public struct UsageWindow: Sendable, Equatable {
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?
    /// `account` or `model`; nil when absent.
    public var scope: String?

    /// Desktop provider-limit.ts: `round(100 - used)`, clamped to 0...100.
    /// Clamped as a `Double` before the `Int` conversion, so a huge or
    /// infinite server value can't trap (NaN reads as 0).
    public var remainingPercent: Int {
        let remaining = (100 - usedPercent).rounded()
        guard !remaining.isNaN else { return 0 }
        return Int(min(100, max(0, remaining)))
    }

    public init?(json: JSONValue) {
        guard let used = json["used_percent"]?.doubleValue else { return nil }
        label = json["label"]?.stringValue ?? ""
        usedPercent = used
        resetsAt = PlanUsageDate.parse(json["resets_at"])
        scope = json["scope"]?.stringValue
    }
}

/// One account of a provider's credential pool.
public struct UsageAccount: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable, Equatable {
        case ready, limited, unknown, unavailable
    }

    public var id: String
    public var label: String
    public var windows: [UsageWindow]
    /// An unrecognized state decodes as `.unknown`.
    public var state: State
    public var resetsAt: Date?

    public init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        label = json["label"]?.stringValue ?? id
        windows = (json["windows"]?.arrayValue ?? []).compactMap(UsageWindow.init(json:))
        state = json["state"]?.stringValue.flatMap(State.init(rawValue:)) ?? .unknown
        resetsAt = PlanUsageDate.parse(json["resets_at"])
    }
}

/// A provider row's `usage`: `{windows, accounts?}`.
public struct ProviderUsage: Sendable, Equatable {
    public var windows: [UsageWindow]
    /// Present for credential pools.
    public var accounts: [UsageAccount]?

    public init?(json: JSONValue?) {
        guard let json, case .object(_) = json else { return nil }
        windows = (json["windows"]?.arrayValue ?? []).compactMap(UsageWindow.init(json:))
        accounts = json["accounts"]?.arrayValue.map { $0.compactMap(UsageAccount.init(json:)) }
    }

    /// The window with the highest `usedPercent` (Desktop provider-limit.ts).
    public var tightestWindow: UsageWindow? {
        windows.max { $0.usedPercent < $1.usedPercent }
    }

    /// `tightestWindow` among the windows that haven't rolled over at `now`
    /// (Desktop drops a window whose reset has passed).
    public func tightestWindow(activeAt now: Date) -> UsageWindow? {
        windows.filter { window in window.resetsAt.map { $0 > now } ?? true }
            .max { $0.usedPercent < $1.usedPercent }
    }
}

/// A provider row's `limit`: `{scope, resets_at?, models?}`.
public struct ProviderLimit: Sendable, Equatable {
    /// `account` (the whole provider) or `models` (only `models`).
    public var scope: String
    public var resetsAt: Date?
    /// Per-model reset times for a `models` limit.
    public var models: [String: Date]?

    public var isAccountWide: Bool { scope == "account" }

    public init?(json: JSONValue?) {
        guard let json, let scope = json["scope"]?.stringValue, !scope.isEmpty else { return nil }
        self.scope = scope
        resetsAt = PlanUsageDate.parse(json["resets_at"])
        if case .object(let object)? = json["models"] {
            models = object.compactMapValues { PlanUsageDate.parse($0) }
        } else {
            models = nil
        }
    }
}

/// Python `isoformat()` timestamps (`+00:00`, optional fraction).
enum PlanUsageDate {
    static func parse(_ value: JSONValue?) -> Date? {
        value?.stringValue.flatMap(PushDate.parse)
    }
}
