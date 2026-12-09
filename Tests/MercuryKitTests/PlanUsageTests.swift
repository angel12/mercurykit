import Foundation
import Testing

@testable import MercuryKit

/// Plan usage on `model.options` provider rows (Desktop provider-limit.ts)
/// and `session.account_usage`. Dates are Python `isoformat()` with
/// `+00:00`.
@Suite("plan usage")
struct PlanUsageTests {
    private static let options: JSONValue = [
        "model": "gpt-5", "provider": "codex",
        "providers": [
            [
                "slug": "codex", "name": "Codex", "models": ["gpt-5"],
                "usage": [
                    "windows": [
                        ["label": "5h", "used_percent": 62.4, "resets_at": "2026-12-08T16:30:00+00:00", "scope": "account"],
                        ["label": "Weekly", "used_percent": 91.0, "resets_at": "2026-12-12T00:00:00.250000+00:00", "scope": "account"],
                        ["label": "Old", "used_percent": 99.0, "resets_at": "2026-12-08T09:00:00+00:00", "scope": "model"],
                    ],
                    "accounts": [
                        ["id": "a1", "label": "Work", "state": "limited", "resets_at": "2026-12-08T18:00:00+00:00",
                         "windows": [["label": "5h", "used_percent": 100, "resets_at": .null, "scope": "account"]]],
                        ["id": "a2", "label": "Home", "state": "brand_new_state", "windows": []],
                    ],
                ],
                "limit": ["scope": "account", "resets_at": "2026-12-08T16:30:00+00:00",
                          "models": ["gpt-5": "2026-12-08T17:00:00+00:00"]],
            ],
            ["slug": "local", "name": "Local", "models": ["llama"]],
        ],
    ]

    private static func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    @Test func providerRowsDecodeUsageAndLimit() throws {
        let options = ModelOptions(result: Self.options)
        let codex = try #require(options.providers.first)
        let usage = try #require(codex.usage)
        #expect(usage.windows.map(\.label) == ["5h", "Weekly", "Old"])
        #expect(usage.windows[0].usedPercent == 62.4)
        #expect(usage.windows[0].remainingPercent == 38)
        #expect(usage.windows[0].resetsAt == Self.date("2026-12-08T16:30:00Z"))
        #expect(usage.windows[1].resetsAt == Self.date("2026-12-12T00:00:00Z").addingTimeInterval(0.25))
        #expect(usage.windows[0].scope == "account")
        let accounts = try #require(usage.accounts)
        #expect(accounts.map(\.state) == [.limited, .unknown])
        #expect(accounts[0].windows.first?.resetsAt == nil)
        #expect(accounts[0].resetsAt == Self.date("2026-12-08T18:00:00Z"))
        let limit = try #require(codex.limit)
        #expect(limit.isAccountWide)
        #expect(limit.resetsAt == Self.date("2026-12-08T16:30:00Z"))
        #expect(limit.models?["gpt-5"] == Self.date("2026-12-08T17:00:00Z"))

        let local = options.providers[1]
        #expect(local.usage == nil && local.limit == nil)
    }

    @Test func tightestWindowIsTheMostUsed() throws {
        let usage = try #require(ModelOptions(result: Self.options).providers.first?.usage)
        #expect(usage.tightestWindow?.label == "Old")
        // Desktop drops windows that already rolled over.
        #expect(usage.tightestWindow(activeAt: Self.date("2026-12-08T12:00:00Z"))?.label == "Weekly")
        #expect(usage.tightestWindow(activeAt: Self.date("2026-12-13T00:00:00Z")) == nil)
    }

    @Test func remainingPercentRoundsAndClamps() throws {
        let over = try #require(UsageWindow(json: ["label": "x", "used_percent": 104.2]))
        #expect(over.remainingPercent == 0)
        let half = try #require(UsageWindow(json: ["label": "x", "used_percent": 49.5]))
        #expect(half.remainingPercent == 51)
        #expect(UsageWindow(json: ["label": "x"]) == nil)
    }

    /// Server numbers must never trap (JSONValue.intValue's rule): clamp in
    /// `Double`, then convert.
    @Test func remainingPercentNeverTrapsOnHugeOrNonFiniteValues() throws {
        let huge = try JSONDecoder().decode(
            JSONValue.self, from: Data(#"{"label":"x","used_percent":1e300}"#.utf8))
        #expect(try #require(UsageWindow(json: huge)).remainingPercent == 0)
        let negative = try JSONDecoder().decode(
            JSONValue.self, from: Data(#"{"label":"x","used_percent":-1e300}"#.utf8))
        #expect(try #require(UsageWindow(json: negative)).remainingPercent == 100)
        var window = try #require(UsageWindow(json: ["label": "x", "used_percent": 1e19]))
        #expect(window.remainingPercent == 0)
        window.usedPercent = .infinity
        #expect(window.remainingPercent == 0)
        window.usedPercent = -.infinity
        #expect(window.remainingPercent == 100)
        window.usedPercent = .nan
        #expect(window.remainingPercent == 0)
    }

    @Test func emptyUsageDecodesAsNil() {
        #expect(ProviderUsage(json: nil) == nil)
        #expect(ProviderUsage(json: .null) == nil)
        #expect(ProviderLimit(json: ["resets_at": "2026-12-08T16:30:00+00:00"]) == nil)
    }

    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [JSONValue] = []
        func add(_ frame: JSONValue) { lock.withLock { all.append(frame) } }
        func params(_ method: String) -> [JSONValue] {
            lock.withLock { all.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] } }
        }
    }

    private func connect(authority: Bool, frames: Frames) async throws
        -> (TransportUnionLoopbackGatewayServer, HermesConnection)
    {
        let snapshot = #"""
            {"session_id":"local-abc","stored_session_id":"local-abc","messages":[],"running":false,
             "authority_epoch":1,"replay_epoch":"ep","last_sequence":0,"subscription_id":"sub-1",
             "revision":1,"execution_generation":1,"pending":[],"prompts":[]}
            """#
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in
                server.sendEvent(
                    type: "gateway.ready", payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                frames.add(frame)
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body: String
                switch method {
                case "session.create": body = snapshot
                case "session.account_usage":
                    body = #"{"lines":["Codex plan: Pro","5h window: 38% left"],"nous_lines":[],"nous_route":false}"#
                default: body = "{}"
                }
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    @Test func accountUsageReturnsItsLinesAndCarriesTheProfile() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let usage = try await connection.accountUsage(sessionID: handle.runtimeID)

        #expect(usage.lines == ["Codex plan: Pro", "5h window: 38% left"])
        let sent = try #require(frames.params("session.account_usage").last)
        #expect(sent["session_id"] == "local-abc")
        #expect(sent["profile"] == "work")
    }

    @Test func accountUsageNeedsTheSessionAuthority() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: false, frames: frames)
        defer { server.stop() }
        do {
            _ = try await connection.accountUsage(sessionID: "local-abc")
            Issue.record("expected -32601")
        } catch {
            #expect((error as? HermesError)?.isMethodNotFound == true)
        }
        #expect(frames.params("session.account_usage").isEmpty)
    }
}
