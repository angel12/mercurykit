import Foundation
import Testing

@testable import MercuryKit

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// The prompt-cache deadline (`agent/prompt_cache_clock.py`) on usage frames,
/// mirroring Desktop's `usageFromTick` / `mergeUsage`
/// (`apps/shared/src/usage-tick.ts:109-166`).
@Suite("prompt-cache usage ticks")
struct UsageTickTests {
    @Test func usageDecodesTheCacheFields() throws {
        let usage = try #require(TurnUsage(json: json(
            #"{"calls":12,"input":5,"output":3,"cache_hit_pct":91,"cache_warm_until":1765200421.5}"#)))
        #expect(usage.cacheWarmUntil == Date(timeIntervalSince1970: 1_765_200_421.5))
        #expect(usage.cacheHitPercent == 91)
        let session = try #require(SessionUsage(json: json(
            #"{"calls":1,"cache_hit_pct":40,"cache_warm_until":0.0}"#)))
        #expect(session.cacheWarmUntil == Date(timeIntervalSince1970: 0))
        #expect(session.cacheHitPercent == 40)
        #expect(TurnUsage(json: json(#"{"calls":1}"#))?.cacheWarmUntil == nil)
    }

    @Test func nestedUsageWinsOverTheFlatCounters() throws {
        let tick = try #require(UsageTick(payload: json(
            #"{"usage":{"calls":12,"input":10,"output":2,"cache_warm_until":1765200421.5},"api_calls":12,"prompt_cache_warm_until":1765200999.0}"#)))
        #expect(tick.cacheWarmUntil == Date(timeIntervalSince1970: 1_765_200_421.5))
        #expect(tick.isComplete)
        #expect(tick.usage?.calls == 12)
    }

    @Test func aFlatColdFrameIsPartialAndCold() throws {
        let tick = try #require(UsageTick(payload: json(#"{"prompt_cache_warm_until":0.0}"#)))
        #expect(tick.usage == nil)
        #expect(!tick.isComplete)
        #expect(tick.cacheWarmUntil == Date(timeIntervalSince1970: 0))
        #expect(tick.merged(into: Date(timeIntervalSince1970: 1_765_200_421)) == Date(timeIntervalSince1970: 0))
    }

    @Test func flatCountersCarryCallsAndTheHitRate() throws {
        let tick = try #require(UsageTick(payload: json(
            #"{"api_calls":3,"prompt_tokens":200,"cache_read_tokens":150,"prompt_cache_warm_until":1765200500.0}"#)))
        #expect(tick.isComplete)
        #expect(tick.cacheHitPercent == 75)
        #expect(tick.cacheWarmUntil == Date(timeIntervalSince1970: 1_765_200_500))
    }

    @Test func mergeRule() {
        let previous = Date(timeIntervalSince1970: 1_765_200_421)
        let newer = Date(timeIntervalSince1970: 1_765_200_900)
        // A complete payload without a deadline: the window is no longer known.
        #expect(UsageTick(cacheWarmUntil: nil, isComplete: true).merged(into: previous) == nil)
        // A partial payload keeps the previous deadline.
        #expect(UsageTick(cacheWarmUntil: nil, isComplete: false).merged(into: previous) == previous)
        #expect(UsageTick(cacheWarmUntil: newer, isComplete: false).merged(into: previous) == newer)
        #expect(UsageTick(cacheWarmUntil: nil, isComplete: false).merged(into: nil) == nil)
    }

    @Test func nonObjectsAreRefused() {
        #expect(UsageTick(payload: .null) == nil)
        #expect(UsageTick(payload: .string("x")) == nil)
        #expect(UsageTick(usage: nil) == nil)
        #expect(UsageTick(usage: .array([])) == nil)
    }

    @Test func aResumeSnapshotCarriesItsUsage() throws {
        let handle = try #require(SessionHandle(result: json(
            #"{"session_id":"rt","info":{"usage":{"calls":4,"input":1,"output":1,"cache_warm_until":1765200421.0}}}"#)))
        #expect(handle.snapshotUsage?.cacheWarmUntil == Date(timeIntervalSince1970: 1_765_200_421))
        #expect(handle.snapshotUsage?.isComplete == true)
        let bare = try #require(SessionHandle(result: json(#"{"session_id":"rt","info":{}}"#)))
        #expect(bare.snapshotUsage == nil)
    }
}

/// `session.stats` (canonical authority only, `gateway/session_usage.py:414-428`):
/// the flat counters, read to refresh the deadline after a suspension.
@Suite("session.stats")
struct SessionStatsTests {
    private func connect(
        authority: Bool = true,
        reply: @escaping @Sendable (String) -> String
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in
                server.sendEvent(
                    type: "gateway.ready",
                    payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body = reply(method)
                if body.hasPrefix("!") {
                    return #"{"jsonrpc":"2.0","id":\#(id),"error":\#(body.dropFirst())}"#
                }
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    private func frames(_ server: TransportUnionLoopbackGatewayServer, _ method: String) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
    }

    /// Python's `round()` is half-to-even: 12.5 -> 12, 37.5 -> 38.
    @Test func hitRateRoundsHalfToEvenLikeTheServer() throws {
        let low = try #require(UsageTick(payload: json(
            #"{"api_calls":1,"prompt_tokens":8,"cache_read_tokens":1}"#)))
        #expect(low.cacheHitPercent == 12)
        let high = try #require(UsageTick(payload: json(
            #"{"api_calls":1,"prompt_tokens":8,"cache_read_tokens":3}"#)))
        #expect(high.cacheHitPercent == 38)
    }

    @Test func statsAreAFlatCompleteTick() async throws {
        let (server, connection) = try await connect { method in
            method == "session.stats"
                ? #"{"api_calls":2,"prompt_tokens":10,"cache_read_tokens":5,"prompt_cache_warm_until":1765200421.0,"model":"m"}"#
                : "{}"
        }
        defer { server.stop() }
        let tick = try await connection.sessionStats(sessionID: "local-abc")
        #expect(tick?.cacheWarmUntil == Date(timeIntervalSince1970: 1_765_200_421))
        #expect(tick?.isComplete == true)
        #expect(tick?.cacheHitPercent == 50)
        #expect(frames(server, "session.stats").last == ["session_id": "local-abc"])
    }

    @Test func statsNeedTheAuthority() async throws {
        let (server, connection) = try await connect(authority: false) { _ in "{}" }
        defer { server.stop() }
        #expect(try await connection.sessionStats(sessionID: "s1") == nil)
        #expect(frames(server, "session.stats").isEmpty)
    }

    @Test func aMissingMethodMeansUnknown() async throws {
        let (server, connection) = try await connect { _ in #"!{"code":-32601,"message":"Method not found"}"# }
        defer { server.stop() }
        #expect(try await connection.sessionStats(sessionID: "s1") == nil)
    }
}
