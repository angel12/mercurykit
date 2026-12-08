import Foundation

// The profile Inbox: cron run sessions filed by `deliver=inbox`, from hermes
// `gateway/session_inbox.py` (`inbox.list` / `inbox.read`). Canonical-only: a
// legacy socket, or a backend without the verbs, answers -32601, which this
// file reports as "unavailable" (nil) rather than an error.

/// One filed run in the Inbox.
public struct InboxItem: Sendable, Equatable, Identifiable {
    public var sessionID: String
    public var jobID: String
    public var jobName: String
    public var deliveredAt: Date
    public var preview: String
    public var unread: Bool
    public var running: Bool
    public var id: String { sessionID }

    /// Nil when the row names no session.
    init?(json: JSONValue) {
        guard let sessionID = json["session_id"]?.stringValue, !sessionID.isEmpty else { return nil }
        self.sessionID = sessionID
        jobID = json["job_id"]?.stringValue ?? ""
        jobName = json["job_name"]?.stringValue ?? ""
        deliveredAt = Date(timeIntervalSince1970: json["delivered_at"]?.doubleValue ?? 0)
        preview = json["preview"]?.stringValue ?? ""
        unread = json["unread"]?.boolValue ?? false
        running = json["running"]?.boolValue ?? false
    }
}

/// `inbox.list` result: newest first, plus the profile's unread total.
public struct InboxPage: Sendable, Equatable {
    public var items: [InboxItem]
    public var unreadCount: Int
}

extension HermesConnection {
    /// `inbox.list` — nil when the backend can't serve an Inbox (not a
    /// session authority, or -32601).
    public func inboxList(profile: String? = nil, limit: Int = 200) async throws -> InboxPage? {
        guard speaksSessionAuthority else { return nil }
        var params: [String: JSONValue] = ["limit": .number(Double(min(max(limit, 1), 200)))]
        if let profile, !profile.isEmpty { params["profile"] = .string(profile) }
        do {
            let result = try await request("inbox.list", params: .object(params))
            let items = (result["items"]?.arrayValue ?? []).compactMap { InboxItem(json: $0) }
            return InboxPage(items: items, unreadCount: result["unread_count"]?.intValue ?? 0)
        } catch HermesError.rpcError(let code, _, _) where code == HermesError.RPCCode.methodNotFound {
            return nil
        }
    }

    /// `inbox.read` — mark one item read (or unread). Returns the item's
    /// resulting `unread` state.
    @discardableResult
    public func markInboxRead(sessionID: String, read: Bool = true, profile: String? = nil) async throws -> Bool {
        try requireAuthority("inbox.read")
        var params: [String: JSONValue] = ["session_id": .string(sessionID), "read": .bool(read)]
        if let profile, !profile.isEmpty { params["profile"] = .string(profile) }
        let result = try await request("inbox.read", params: .object(params))
        return result["unread"]?.boolValue ?? !read
    }
}
