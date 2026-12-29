import Foundation
import Testing

@testable import MercuryKit

/// `/undo`, `/stop` and `/compress` on a session authority. Undo removes
/// messages, so these pin what it may take: never more than asked, never
/// after a conflict, never twice for one lost reply.
@Suite("session rewind", .timeLimit(.minutes(1)))
struct SessionRewindTests {
    /// What the loopback server holds, and answers `session.mutate` with.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var _mutate = SessionRewindTests.receipt
        private var _pages = [#"{"messages":[]}"#]
        private var _order: [String] = []
        private var _revision = 9
        var mutate: String {
            get { lock.withLock { _mutate } }
            set { lock.withLock { _mutate = newValue } }
        }
        /// The latest page first; `offset=` picks the next.
        var pages: [String] {
            get { lock.withLock { _pages } }
            set { lock.withLock { _pages = newValue } }
        }
        var revision: Int {
            get { lock.withLock { _revision } }
            set { lock.withLock { _revision = newValue } }
        }
        var order: [String] { lock.withLock { _order } }
        func note(_ step: String) { lock.withLock { _order.append(step) } }
    }

    private static let receipt =
        #"{"session_id":"s1","revision":10,"execution_generation":4,"rewound_count":2,"target_message":{"id":5,"role":"user","content":"third"},"new_head_id":4,"replacement_message_id":null}"#

    private static func page(_ rows: [String], hasMore: Bool = false) -> String {
        #"{"messages":[\#(rows.joined(separator: ","))],"pagination":{"limit":500,"returned":\#(rows.count),"has_more":\#(hasMore)}}"#
    }

    private static let threeTurns = page([
        #"{"id":1,"role":"user","content":"first"}"#, #"{"id":2,"role":"assistant","content":"a"}"#,
        #"{"id":3,"role":"user","content":"second"}"#, #"{"id":4,"role":"assistant","content":"b"}"#,
        #"{"id":5,"role":"user","content":"third"}"#, #"{"id":6,"role":"assistant","content":"c"}"#,
    ])

    private func connect(_ script: Script, authority: Bool = true) async throws
        -> (RoutedHTTPServer, TransportUnionLoopbackGatewayServer, HermesConnection)
    {
        let rest = try await RoutedHTTPServer.start { request in
            if request.path.contains("/mutation-snapshot") {
                script.note("fences")
                return .init(200, #"{"session_id":"s1","exists":true,"runtime_revision":\#(script.revision),"runtime_generation":3}"#)
            }
            guard request.path.contains("/messages") else { return .init(404) }
            script.note("messages")
            let pages = script.pages
            return .init(200, request.path.contains("offset=") ? pages[1] : pages[0])
        }
        let gateway = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: {
                $0.sendEvent(type: "gateway.ready", payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                let id = frame["id"]?.intValue ?? 0
                let body = frame["method"]?.stringValue == "session.mutate" ? script.mutate : "{}"
                if body == "LOST" { return nil }
                if body.hasPrefix("!") { return #"{"jsonrpc":"2.0","id":\#(id),"error":\#(body.dropFirst())}"# }
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let restEndpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(rest.port)")!)
        let gatewayEndpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(gateway.port)")!)
        let connection = HermesConnection(
            endpoint: restEndpoint,
            authenticator: HermesAuthenticator(endpoint: restEndpoint, credentials: nil),
            adoptsSessionAuthority: true, supervisorCheckpoint: nil,
            makeClient: { _, authenticator in
                GatewayClient(endpoint: gatewayEndpoint, authenticator: authenticator)
            })
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (rest, gateway, connection)
    }

    private func sent(_ server: TransportUnionLoopbackGatewayServer) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == "session.mutate" }.compactMap { $0["params"] }
    }

    @Test(arguments: [(1, 5, "third"), (2, 3, "second"), (3, 1, "first")])
    func undoCutsAtTheNthNewestMessage(turns: Int, row: Int, text: String) async throws {
        let script = Script()
        script.pages = [Self.threeTurns]
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        let undone = try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: turns)

        #expect(undone?.turns == turns)
        #expect(undone?.message.text == text)
        let params = try #require(sent(gateway).last)
        #expect(params["operation"] == "rewind")
        #expect(params["payload"] == ["target_message_id": .number(Double(row))])
        #expect(params["expected_revision"] == 9)
        #expect(params["expected_generation"] == 3)
        // A message added after the fences were read must conflict.
        #expect(script.order == ["fences", "messages"])
    }

    @Test func rowsNobodyTypedAreSkipped() async throws {
        let script = Script()
        script.pages = [
            Self.page([
                #"{"id":1,"role":"user","content":"typed"}"#,
                #"{"id":2,"role":"user","content":"steered","display_kind":"steer"}"#,
                #"{"id":3,"role":"user","content":"job done","display_kind":"process_complete"}"#,
                #"{"id":4,"role":"user","content":"old","compacted":1,"active":0}"#,
                #"{"id":5,"role":"user","content":"[CONTEXT COMPACTION] x","display_kind":"hidden"}"#,
                #"{"id":6,"role":"user","content":"restated","display_content":"","display_metadata":{"model_only":true}}"#,
                #"{"role":"user","content":"not stored yet"}"#,
            ])
        ]
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: 2)
        #expect(sent(gateway).map { $0["payload"]?["target_message_id"] } == [2, 1])

        #expect(try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: 3) == nil)
        #expect(sent(gateway).count == 2)
    }

    /// Typed about a marker, merged with a summary, a skill, refused: each is
    /// a message the chat shows, so skipping one would remove two.
    @Test(arguments: [
        (#""content":"what does [CONTEXT COMPACTION] mean?""#, "what does [CONTEXT COMPACTION] mean?"),
        (#""content":"[CONTEXT COMPACTION] x ask","display_content":"ask""#, "ask"),
        (#""content":"EXPANDED BODY","display_content":"/work fix it""#, "/work fix it"),
        (#""content":"no","display_kind":"content_refused""#, "no"),
        (#""content":"ship it","display_metadata":{"model_only":true}"#, "ship it"),
    ])
    func everyMessageTheChatShowsCounts(row: String, text: String) async throws {
        let script = Script()
        script.pages = [Self.page([#"{"id":1,"role":"user","content":"before"}"#, #"{"id":2,"role":"user",\#(row)}"#])]
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        #expect(try await connection.rewindTurns(sessionID: "s1", storedID: "s1")?.message.text == text)
        #expect(sent(gateway).last?["payload"] == ["target_message_id": 2])
    }

    @Test func aLongTurnIsFoundOnAnOlderPage() async throws {
        let script = Script()
        script.pages = [
            Self.page([#"{"id":8,"role":"tool","content":"t"}"#, #"{"id":9,"role":"user","content":"new"}"#], hasMore: true),
            Self.page([#"{"id":1,"role":"user","content":"old"}"#, #"{"id":2,"role":"tool","content":"t"}"#]),
        ]
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: 2)
        #expect(sent(gateway).last?["payload"] == ["target_message_id": 1])
    }

    @Test func aConflictIsNotRetried() async throws {
        let script = Script()
        script.pages = [Self.threeTurns]
        script.mutate =
            #"!{"code":4001,"message":"revision_conflict","data":{"reason":"revision_conflict","revision":12}}"#
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        await #expect(throws: HermesError.self) {
            try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        }
        #expect(sent(gateway).count == 1)
    }

    @Test func aRunningTurnRefuses() async throws {
        let script = Script()
        script.pages = [Self.threeTurns]
        script.mutate = #"!{"code":4001,"message":"session_busy","data":{"reason":"session_busy"}}"#
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }

        do {
            _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
            Issue.record("expected sessionBusy")
        } catch HermesError.sessionBusy {}
    }

    /// Sends `/undo turns` and gives up before the server answers.
    private func loseReply(
        _ connection: HermesConnection, _ gateway: TransportUnionLoopbackGatewayServer, turns: Int
    ) async {
        let lost = Task { try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: turns) }
        #expect(await transportEventually { self.sent(gateway).count == 1 })
        lost.cancel()
        _ = await lost.result
    }

    private func lostReply(turns: Int) async throws
        -> (Script, RoutedHTTPServer, TransportUnionLoopbackGatewayServer, HermesConnection)
    {
        let script = Script()
        script.pages = [Self.threeTurns]
        script.mutate = "LOST"
        let (rest, gateway, connection) = try await connect(script)
        await loseReply(connection, gateway, turns: turns)
        script.mutate = Self.receipt
        return (script, rest, gateway, connection)
    }

    /// The session changed, so it may have committed: the same request goes
    /// again and the turn before isn't taken too.
    @Test func aRepeatAfterALostReplySendsTheSameRequest() async throws {
        let (script, rest, gateway, connection) = try await lostReply(turns: 1)
        defer { rest.stop(); gateway.stop() }
        script.revision = 10

        let undone = try await connection.rewindTurns(sessionID: "s1", storedID: "s1", turns: 2)
        #expect(undone?.turns == 1)
        #expect(undone?.message.text == "third")
        #expect(sent(gateway)[0] == sent(gateway)[1])

        // Answered: the next is a new one.
        _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        #expect(sent(gateway)[2]["request_id"] != sent(gateway)[0]["request_id"])
    }

    /// Nothing changed, so it never arrived: `/undo 3` must not come back as
    /// the answer to `/undo`.
    @Test func aRequestThatNeverArrivedIsDropped() async throws {
        let (_, rest, gateway, connection) = try await lostReply(turns: 3)
        defer { rest.stop(); gateway.stop() }

        let undone = try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        #expect(undone?.turns == 1)
        #expect(sent(gateway)[1]["payload"] == ["target_message_id": 5])
    }

    /// Someone else changed the chat: the repeat conflicts, and no new target
    /// is picked for the user.
    @Test func aRepeatThatConflictsRemovesNothing() async throws {
        let (script, rest, gateway, connection) = try await lostReply(turns: 1)
        defer { rest.stop(); gateway.stop() }
        script.revision = 12
        script.mutate = #"!{"code":4001,"message":"revision_conflict","data":{"reason":"revision_conflict"}}"#

        await #expect(throws: HermesError.self) {
            try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        }
        #expect(sent(gateway).count == 2)
        #expect(sent(gateway)[0] == sent(gateway)[1])
    }

    @Test func aPromptAcceptedSinceEndsTheRepeat() async throws {
        let (script, rest, gateway, connection) = try await lostReply(turns: 1)
        defer { rest.stop(); gateway.stop() }
        script.revision = 10

        _ = try await connection.request("prompt.submit", params: ["session_id": "s1", "text": "hi"])
        _ = try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        #expect(sent(gateway)[1]["request_id"] != sent(gateway)[0]["request_id"])
    }

    @Test func compressSendsItsArgumentAndReportsWhatItDid() async throws {
        let script = Script()
        script.mutate =
            #"{"status":"noop","revision":9,"summary":{"noop":true,"headline":"No changes","token_line":"~1k tokens","note":null}}"#
        let (rest, gateway, connection) = try await connect(script)
        defer { rest.stop(); gateway.stop() }
        try await connection.seedMutationFences(sessionID: "s1", profile: nil)

        let report = try await connection.compress(sessionID: "s1", arg: "here 3")
        #expect(report.status == "noop")
        #expect(report.lines == ["No changes", "~1k tokens"])
        #expect(sent(gateway).last?["payload"] == ["focus": "here 3"])
    }

    /// The legacy socket's `process.stop` ends every session's processes.
    @Test func theLegacyWireIsNeverAsked() async throws {
        let (rest, gateway, connection) = try await connect(Script(), authority: false)
        defer { rest.stop(); gateway.stop() }
        await #expect(throws: HermesError.self) { try await connection.stopBackgroundWork(sessionID: "s1") }
        await #expect(throws: HermesError.self) {
            try await connection.rewindTurns(sessionID: "s1", storedID: "s1")
        }
        #expect(!gateway.receivedFrames.contains { ["process.stop", "session.mutate"].contains($0["method"]?.stringValue) })
    }
}
