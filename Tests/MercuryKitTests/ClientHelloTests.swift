import Foundation
import Testing

@testable import MercuryKit

/// `client.hello` (hermes v1.0, `tui_gateway/contracts/canonical_hello.py`):
/// the post-upgrade handshake folded into one round trip on a socket whose
/// `gateway.ready` advertised `resumed_handshake`, and the client identity
/// sent as its own `client.capabilities {client}` call.
@Suite("client.hello handshake and client identity")
struct ClientHelloTests {
    private static let helloReady = #"{"session_authority":true,"resumed_handshake":true}"#
    private static let emptyHello =
        #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[],"open_requests":[]}"#

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func next(_ method: String) -> Int {
            lock.withLock {
                counts[method, default: 0] += 1
                return counts[method]!
            }
        }
    }

    /// `reply(method, nth)` returns a full `result` JSON, `!{error}`, or nil
    /// to leave the request unanswered. `client.capabilities` is answered by
    /// the server itself.
    private func connect(
        ready: String = helloReady,
        policy: ServerRequestPolicy = .chat,
        identity: ClientIdentity? = nil,
        reply: @escaping @Sendable (String, Int) -> String? = { method, _ in
            method == "client.hello" ? emptyHello : "{}"
        }
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let counter = Counter()
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in server.sendEvent(type: "gateway.ready", payload: ready) },
            onRequest: { frame in
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                guard let body = reply(method, counter.next(method)) else { return nil }
                if body.hasPrefix("!") {
                    return #"{"jsonrpc":"2.0","id":\#(id),"error":\#(body.dropFirst())}"#
                }
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(
            endpoint: endpoint, token: nil, serverRequestPolicy: policy,
            adoptsSessionAuthority: true, clientIdentity: identity)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    private func frames(_ server: TransportUnionLoopbackGatewayServer, _ method: String) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
    }

    @Test func helloReplacesCapabilitiesWhenAdvertised() async throws {
        let (server, connection) = try await connect()
        defer { server.stop() }
        #expect(server.receivedMethods.first == "client.hello")
        let hello = try #require(frames(server, "client.hello").first)
        #expect(hello["capabilities"]?["server_requests"] == .bool(true))
        #expect(frames(server, "client.capabilities").filter { $0["client"] == nil }.isEmpty)
        #expect(await connection.serverRequestMethods == [])
        await connection.stop()
    }

    @Test func helloAppliesCapabilitiesResult() async throws {
        let (server, connection) = try await connect(reply: { method, _ in
            method == "client.hello"
                ? #"{"capabilities_result":{"server_requests":["approval","clarify"]},"per_session_replay":[],"open_requests":[]}"#
                : "{}"
        })
        defer { server.stop() }
        #expect(await connection.serverRequestMethods == ["approval", "clarify"])
        await connection.stop()
    }

    @Test func helloFallsBackOnMethodNotFound() async throws {
        let (server, connection) = try await connect(reply: { method, _ in
            method == "client.hello" ? #"!{"code":-32601,"message":"unknown method"}"# : "{}"
        })
        defer { server.stop() }
        #expect(server.receivedMethods.prefix(2) == ["client.hello", "client.capabilities"])
        #expect(frames(server, "client.capabilities").first?["server_requests"] == .bool(true))
        #expect(await connection.serverRequestMethods == ["approval", "clarify", "sudo", "secret"])
        await connection.stop()
    }

    @Test func helloFallsBackOnInvalidParams() async throws {
        let (server, connection) = try await connect(reply: { method, _ in
            method == "client.hello" ? #"!{"code":4001,"message":"invalid_params"}"# : "{}"
        })
        defer { server.stop() }
        #expect(frames(server, "client.capabilities").first?["server_requests"] == .bool(true))
        await connection.stop()
    }

    @Test func noHelloWithoutAdvertisement() async throws {
        let (server, connection) = try await connect(ready: #"{"session_authority":true}"#)
        defer { server.stop() }
        #expect(!server.receivedMethods.contains("client.hello"))
        #expect(frames(server, "client.capabilities").first?["server_requests"] == .bool(true))
        await connection.stop()
    }

    @Test func noHelloWhenServerRequestsDisabled() async throws {
        // The identity call follows ready on this branch, so once it has
        // arrived any hello would already have been sent.
        let (server, connection) = try await connect(
            policy: .disabled, identity: ClientIdentity(name: "mercury-chat"))
        defer { server.stop() }
        #expect(await transportEventually { frames(server, "client.capabilities").contains { $0["client"] != nil } })
        #expect(!server.receivedMethods.contains("client.hello"))
        await connection.stop()
    }

    @Test func cachedReplayIsServedOnce() async throws {
        let window =
            #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[{"session_id":"s1","events":[],"latest_seq":5,"truncated":false,"epoch":"ep","count":0,"open_requests":null,"error":null}],"open_requests":[]}"#
        let (server, connection) = try await connect(reply: { method, nth in
            switch method {
            case "client.hello": return nth == 1 ? Self.emptyHello : window
            case "session.events.since":
                return #"{"events":[],"latest_seq":5,"truncated":false,"epoch":"ep","count":0}"#
            default: return "{}"
            }
        })
        defer { server.stop() }
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":5,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 5 })

        server.dropConnections()
        #expect(
            await transportEventually(timeout: 15) {
                await connection.phase == .ready(isReconnect: true)
            })
        let hellos = frames(server, "client.hello")
        #expect(hellos.count == 2)
        #expect(hellos.last?["watermarks"] == ["s1": 5])

        let cached = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5)
        #expect(frames(server, "session.events.since").isEmpty)
        #expect(cached.latestSeq == 5)
        #expect(cached.isLossless(under: "ep", forSession: "s1", after: 5))

        _ = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5)
        #expect(frames(server, "session.events.since").count == 1)
        await connection.stop()
    }

    @Test func liveFramePastTheWindowRetiresIt() async throws {
        let window =
            #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[{"session_id":"s1","events":[],"latest_seq":5,"truncated":false,"epoch":"ep","count":0,"open_requests":null,"error":null}],"open_requests":[]}"#
        let (server, connection) = try await connect(reply: { method, nth in
            switch method {
            case "client.hello": return nth == 1 ? Self.emptyHello : window
            case "session.events.since":
                return #"{"events":[],"latest_seq":6,"truncated":false,"epoch":"ep","count":0}"#
            default: return "{}"
            }
        })
        defer { server.stop() }
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":5,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 5 })
        server.dropConnections()
        #expect(
            await transportEventually(timeout: 15) {
                await connection.phase == .ready(isReconnect: true)
            })
        #expect(await connection.helloReplays["s1"] != nil)
        // A duplicate at the window's tail keeps it; a frame past it retires it.
        await connection.noteReplayWatermark(5, for: "s1")
        #expect(await connection.helloReplays["s1"] != nil)
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":6,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 6 })
        let batch = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5)
        #expect(frames(server, "session.events.since").count == 1)
        #expect(batch.latestSeq == 6)
        await connection.stop()
    }

    @Test func windowAlreadyPassedIsNotCached() async {
        let connection = HermesConnection(
            endpoint: ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!), token: nil)
        let result: JSONValue = [
            "per_session_replay": [
                ["session_id": "s1", "events": [], "latest_seq": 5, "truncated": false,
                 "epoch": "ep", "count": 0, "open_requests": nil, "error": nil],
                ["session_id": "s2", "events": [], "latest_seq": 5, "truncated": false,
                 "epoch": "ep", "count": 0, "open_requests": nil, "error": nil],
            ],
            "open_requests": [],
        ]
        await connection.noteReplayWatermark(9, for: "s1")
        await connection.noteReplayWatermark(5, for: "s2")
        await connection.absorbHelloReplay(result, asked: ["s1": 5, "s2": 5])
        let replays = await connection.helloReplays
        #expect(replays["s1"] == nil)
        #expect(replays["s2"]?.lastSeen == 5)
    }

    @Test func notFoundDropsTheCursor() async throws {
        let gone =
            #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[{"session_id":"s1","events":[],"latest_seq":0,"truncated":false,"epoch":"","count":0,"open_requests":null,"error":"not_found"}],"open_requests":[]}"#
        let (server, connection) = try await connect(reply: { method, nth in
            method == "client.hello" ? (nth == 1 ? Self.emptyHello : gone) : "{}"
        })
        defer { server.stop() }
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":3,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 3 })
        server.dropConnections()
        #expect(
            await transportEventually(timeout: 15) {
                await connection.phase == .ready(isReconnect: true)
            })
        #expect(await connection.replayWatermarks["s1"] == nil)
        #expect(await connection.helloReplays["s1"] == nil)
        await connection.stop()
    }

    @Test func openRequestsAttachToTheirSessionWindow() async throws {
        let window =
            #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[{"session_id":"s1","events":[],"latest_seq":5,"truncated":false,"epoch":"ep","count":0,"open_requests":null,"error":null}],"open_requests":[{"id":"srq-1","method":"clarify","params":{"session_id":"s1","question":"q"}},{"id":"srq-2","method":"clarify","params":{"session_id":"s2","question":"q"}}]}"#
        let (server, connection) = try await connect(reply: { method, nth in
            method == "client.hello" ? (nth == 1 ? Self.emptyHello : window) : "{}"
        })
        defer { server.stop() }
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":5,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 5 })
        server.dropConnections()
        #expect(
            await transportEventually(timeout: 15) {
                await connection.phase == .ready(isReconnect: true)
            })
        let cached = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5)
        #expect(!cached.malformed)
        #expect(cached.openRequests.map(\.id) == ["srq-1"])
        await connection.stop()
    }

    @Test(arguments: [false, true])
    func identityIsItsOwnCall(serverRequests: Bool) async throws {
        let (server, connection) = try await connect(
            policy: serverRequests ? .chat : .disabled,
            identity: ClientIdentity(name: "mercury-chat", version: "2.0"))
        defer { server.stop() }
        let client: JSONValue = ["name": "mercury-chat", "version": "2.0", "kind": "mobile"]
        // With server requests on, the identity call repeats the advertisement
        // so an older backend that resets it per call keeps it.
        let expected: JSONValue =
            serverRequests ? ["client": client, "server_requests": true] : ["client": client]
        #expect(await transportEventually { frames(server, "client.capabilities").contains(expected) })
        await connection.stop()
    }

    /// hermes v0.22.0–v0.22.4 apply every `client.capabilities` as
    /// `advertise(bool(params.get("server_requests")))`: the last call on the
    /// socket decides whether it answers server→client requests. The identity
    /// call must not withdraw what the handshake advertised.
    @Test(arguments: [ClientHelloTests.helloReady, #"{"session_authority":true}"#])
    func identityKeepsTheAdvertisementOnAResettingBackend(ready: String) async throws {
        let (server, connection) = try await connect(
            ready: ready, policy: .chat, identity: ClientIdentity(name: "mercury-chat"))
        defer { server.stop() }
        #expect(await transportEventually { frames(server, "client.capabilities").contains { $0["client"] != nil } })
        // What the v0.22 handler would hold after every capabilities call,
        // with the hello's own advertisement counted first.
        var advertised = frames(server, "client.hello").last?["capabilities"]?["server_requests"] == .bool(true)
        for params in frames(server, "client.capabilities") {
            advertised = params["server_requests"] == .bool(true)
        }
        #expect(advertised)
        await connection.stop()
    }

    @Test func helloStampsSessionProfiles() async throws {
        let (server, connection) = try await connect()
        defer { server.stop() }
        await connection.noteSessionProfile("work", for: "s1")
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":3,"payload":{}}}"#
        )
        server.send(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s2","seq":4,"payload":{}}}"#
        )
        #expect(await transportEventually { await connection.replayWatermarks["s2"] == 4 })
        server.dropConnections()
        #expect(
            await transportEventually(timeout: 15) {
                await connection.phase == .ready(isReconnect: true)
            })
        let hello = try #require(frames(server, "client.hello").last)
        #expect(hello["watermarks"] == ["s1": 3, "s2": 4])
        // Only the session opened in a profile names one.
        #expect(hello["session_profiles"] == ["s1": "work"])
        await connection.stop()
    }

    @Test func closeSessionDropsTheCursor() async {
        let connection = HermesConnection(
            endpoint: ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!), token: nil)
        await connection.noteReplayWatermark(4, for: "s1")
        await connection.noteReplayWatermark(2, for: "s2")
        await connection.closeSession(sessionID: "s1")
        #expect(await connection.replayWatermarks == ["s2": 2])
    }

    @Test func identityWireOmitsAbsentVersion() {
        #expect(ClientIdentity(name: "x").wire == ["name": "x", "kind": "mobile"])
        #expect(ClientIdentity(name: "x", kind: "desktop").wire == ["name": "x", "kind": "desktop"])
    }

    /// The fields `gateway/session_presence.py` validates: `idle_seconds` >= 0 and a known `basis`.
    @Test func activityReportsTheWholeConnection() async throws {
        let (server, connection) = try await connect()
        defer { server.stop() }
        try await connection.reportActivity(idleSeconds: -0.5, canAlert: true)
        try await connection.reportActivity(idleSeconds: 42, canAlert: false)
        #expect(frames(server, "client.activity") == [
            ["sessions": .array([]), "basis": "system", "idle_seconds": 0, "can_alert": true],
            ["sessions": .array([]), "basis": "system", "idle_seconds": 42, "can_alert": false],
        ])
        await connection.stop()
    }
}
