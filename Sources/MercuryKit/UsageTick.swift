import Foundation

/// One usage frame reduced to what a client tracks between frames: the
/// nested `usage` view when the frame carries one, and the prompt-cache
/// deadline with the rule for merging it. Mirrors Desktop's `usageFromTick`
/// and `mergeUsage` (`apps/shared/src/usage-tick.ts:109-166`).
///
/// Sources: a `session.usage` payload (canonical frames carry both the
/// nested `usage` view and the flat counters; cold frames carry only
/// `{"prompt_cache_warm_until": 0.0}`), `message.complete.usage` and
/// `info.usage` (nested objects, `init(usage:)`), and the `session.stats`
/// reply (flat).
public struct UsageTick: Sendable, Equatable {
    /// The nested `usage` view; nil for a flat frame, which must not replace
    /// a usage snapshot it only partly describes.
    public var usage: TurnUsage?
    /// The frame's deadline. The epoch (`0.0` on the wire) means cold; nil
    /// means this frame said nothing about it.
    public var cacheWarmUntil: Date?
    public var cacheHitPercent: Int?
    /// The frame is a complete usage payload: it carries `calls` (nested) or
    /// `api_calls` (flat). Both builders always send those and send the
    /// deadline only while the window is known, so a complete frame without
    /// a deadline clears it.
    public var isComplete: Bool

    public init(
        usage: TurnUsage? = nil, cacheWarmUntil: Date?, cacheHitPercent: Int? = nil,
        isComplete: Bool
    ) {
        self.usage = usage
        self.cacheWarmUntil = cacheWarmUntil
        self.cacheHitPercent = cacheHitPercent
        self.isComplete = isComplete
    }

    /// A `session.usage` payload or a `session.stats` reply. The nested
    /// `usage` object wins when present; otherwise the flat counters are
    /// read (`prompt_cache_warm_until`, `api_calls`, the hit rate from
    /// `cache_read_tokens / prompt_tokens`). Nil unless an object.
    public init?(payload: JSONValue) {
        guard payload.objectValue != nil else { return nil }
        if let nested = payload["usage"], nested.objectValue != nil {
            guard let tick = UsageTick(usage: nested) else { return nil }
            self = tick
            return
        }
        self.usage = nil
        self.cacheWarmUntil = payload["prompt_cache_warm_until"]?.doubleValue
            .map(Date.init(timeIntervalSince1970:))
        self.cacheHitPercent = Self.hitPercent(
            prompt: payload["prompt_tokens"]?.doubleValue,
            cacheRead: payload["cache_read_tokens"]?.doubleValue)
        self.isComplete = payload["api_calls"] != nil
    }

    /// A nested usage object (`message.complete.usage`, `info.usage`, a
    /// frame's `usage`). Nil unless an object.
    public init?(usage json: JSONValue?) {
        guard let usage = TurnUsage(json: json) else { return nil }
        self.usage = usage
        self.cacheWarmUntil = usage.cacheWarmUntil
        self.cacheHitPercent = usage.cacheHitPercent
        self.isComplete = json?["calls"] != nil
    }

    /// The deadline after this frame: its own when it carries one, none
    /// after a complete frame without one, else `previous` unchanged.
    public func merged(into previous: Date?) -> Date? {
        if let cacheWarmUntil { return cacheWarmUntil }
        return isComplete ? nil : previous
    }

    private static func hitPercent(prompt: Double?, cacheRead: Double?) -> Int? {
        guard let prompt, let cacheRead, prompt > 0, cacheRead > 0 else { return nil }
        return max(0, min(100, Int((cacheRead / prompt * 100).rounded(.toNearestOrEven))))
    }
}

extension HermesConnection {
    /// `session.stats {session_id}`: the session's flat usage counters, the
    /// same dict `session.usage` carries (`gateway/session_usage.py:414-428`).
    /// Read it on reconnect and on return to the foreground: keep-alive
    /// frames sent while the socket was down or the app suspended were never
    /// seen. Canonical authority only, so nil on a legacy socket or when the
    /// method is missing. Profile routing comes from `profileScopedMethods`.
    public func sessionStats(sessionID: String) async throws -> UsageTick? {
        guard speaksSessionAuthority else { return nil }
        let result: JSONValue
        do {
            result = try await request("session.stats", params: ["session_id": .string(sessionID)])
        } catch HermesError.rpcError(let code, _, _) where code == HermesError.RPCCode.methodNotFound {
            return nil
        }
        return UsageTick(payload: result)
    }
}
