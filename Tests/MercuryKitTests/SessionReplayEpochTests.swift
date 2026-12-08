import Foundation
import Testing

@testable import MercuryKit

/// A canonical session authority (`gateway/session_events.py`) numbers each
/// session's frames in that session's own `replay_epoch`, not the process
/// epoch `gateway.ready` advertises, and answers a replay request without it
/// with `snapshot_required`. The reference client
/// (`apps/shared/src/json-rpc-gateway.ts`) holds the epoch per session and
/// sends it beside the cursor.
@Suite("Per-session replay epoch")
struct SessionReplayEpochTests {
    private static let helloReady = #"{"session_authority":true,"resumed_handshake":true,"replay_epoch":"P1"}"#
    private static let emptyHello =
        #"{"capabilities_result":{"server_requests":[]},"per_session_replay":[],"open_requests":[]}"#
    private static let since =
        #"{"events":[],"latest_seq":5,"last_sequence":5,"epoch":"S1","replay_epoch":"S1","truncated":false,"snapshot_required":false,"count":0,"open_requests":[]}"#

    private static let snapshotRequired =
        #"{"events":[],"latest_seq":96,"last_sequence":96,"epoch":"S1","replay_epoch":"S1","truncated":true,"snapshot_required":true,"count":0,"open_requests":[]}"#

    private func connect(
        since: String = since
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in server.sendEvent(type: "gateway.ready", payload: Self.helloReady) },
            onRequest: { frame in
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body: String
                switch method {
                case "client.hello": body = Self.emptyHello
                case "session.events.since": body = since
                default: body = "{}"
                }
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(
            endpoint: endpoint, token: nil, serverRequestPolicy: .chat, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    private func frames(_ server: TransportUnionLoopbackGatewayServer, _ method: String) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
    }

    private func frame(seq: Int, epoch: String? = nil) -> String {
        let stamp = epoch.map { #","replay_epoch":"\#($0)""# } ?? ""
        return #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s1","seq":\#(seq)\#(stamp),"payload":{}}}"#
    }

    private func canonicalBatch(
        sessionEpoch: String = "S1", truncated: Bool = false, snapshotRequired: Bool = false
    ) -> EventReplayBatch {
        EventReplayBatch(result: [
            "events": [
                ["type": "message.delta", "session_id": "s1", "seq": 5, "replay_epoch": .string(sessionEpoch), "payload": [:]],
                ["type": "message.delta", "session_id": "s1", "seq": 6, "replay_epoch": .string(sessionEpoch), "payload": [:]],
            ],
            "latest_seq": 6, "last_sequence": 6, "epoch": .string(sessionEpoch),
            "replay_epoch": .string(sessionEpoch), "truncated": .bool(truncated),
            "snapshot_required": .bool(snapshotRequired), "count": 2, "open_requests": [],
        ])
    }

    // MARK: EventReplayBatch

    @Test func canonicalBatchIsLosslessUnderItsSessionEpoch() {
        let batch = canonicalBatch()
        #expect(batch.sessionEpoch == "S1")
        #expect(batch.events.map(\.replayEpoch) == ["S1", "S1"])
        #expect(batch.isLossless(under: "S1", forSession: "s1", after: 4))
        #expect(!batch.isLossless(under: "S0", forSession: "s1", after: 4))
        // The process epoch is not this window's numbering.
        #expect(!batch.isLossless(under: "P1", forSession: "s1", after: 4))
    }

    @Test func snapshotRequiredIsNeverLossless() {
        let batch = canonicalBatch(snapshotRequired: true)
        #expect(batch.snapshotRequired)
        #expect(batch.truncated)
        #expect(!batch.isLossless(under: "S1", forSession: "s1", after: 4))
    }

    @Test func legacyBatchComparesTheProcessEpoch() {
        let batch = EventReplayBatch(result: [
            "events": [["type": "message.delta", "session_id": "s1", "seq": 5, "payload": [:]]],
            "latest_seq": 5, "epoch": "P1", "truncated": false, "count": 1,
        ])
        #expect(batch.sessionEpoch == nil)
        #expect(!batch.snapshotRequired)
        #expect(batch.isLossless(under: "P1", forSession: "s1", after: 4))
        #expect(!batch.isLossless(under: "P2", forSession: "s1", after: 4))
    }

    @Test func emptyReplayEpochReadsLegacy() {
        // A refused hello window answers `replay_epoch: ""`.
        let batch = EventReplayBatch(result: [
            "events": [], "latest_seq": 0, "epoch": "", "replay_epoch": "", "truncated": false, "count": 0,
        ])
        #expect(batch.sessionEpoch == nil)
    }

    @Test func aFrameFromAnotherNumberingIsNotLossless() {
        let batch = EventReplayBatch(result: [
            "events": [
                ["type": "message.delta", "session_id": "s1", "seq": 5, "replay_epoch": "S1", "payload": [:]],
                ["type": "message.delta", "session_id": "s1", "seq": 6, "replay_epoch": "S0", "payload": [:]],
            ],
            "latest_seq": 6, "epoch": "S1", "replay_epoch": "S1", "truncated": false,
            "snapshot_required": false, "count": 2, "open_requests": [],
        ])
        #expect(!batch.isLossless(under: "S1", forSession: "s1", after: 4))
        // Unstamped frames inside a canonical window stay acceptable.
        let unstamped = EventReplayBatch(result: [
            "events": [["type": "message.delta", "session_id": "s1", "seq": 5, "payload": [:]]],
            "latest_seq": 5, "epoch": "S1", "replay_epoch": "S1", "truncated": false, "count": 1,
        ])
        #expect(unstamped.isLossless(under: "S1", forSession: "s1", after: 4))
    }

    @Test func handleDecodesReplayEpoch() throws {
        let handle = try #require(SessionHandle(result: [
            "session_id": "r1", "replay_epoch": "S1", "last_sequence": 12,
        ]))
        #expect(handle.replayEpoch == "S1")
        #expect(handle.lastSequence == 12)
        #expect(SessionHandle(result: ["session_id": "r1"])?.replayEpoch == nil)
    }

    // MARK: HermesConnection

    @Test func eventsSinceSendsTheHeldSessionEpoch() async throws {
        let (server, connection) = try await connect()
        defer { server.stop() }
        _ = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 0)
        #expect(frames(server, "session.events.since").last?["replay_epoch"] == nil)

        server.send(frame(seq: 5, epoch: "S1"))
        #expect(await transportEventually { await connection.replaySessionEpochs["s1"] == "S1" })
        let batch = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5)
        #expect(frames(server, "session.events.since").last?["replay_epoch"] == "S1")
        #expect(batch.isLossless(under: "S1", forSession: "s1", after: 5))

        // An explicit epoch overrides the held one.
        _ = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 5, replayEpoch: "S9")
        #expect(frames(server, "session.events.since").last?["replay_epoch"] == "S9")
        await connection.stop()
    }

    @Test func helloSendsSessionEpochs() async throws {
        let (server, connection) = try await connect()
        defer { server.stop() }
        server.send(frame(seq: 5, epoch: "S1"))
        server.send(#"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s2","seq":3,"payload":{}}}"#)
        #expect(await transportEventually { await connection.replayWatermarks == ["s1": 5, "s2": 3] })
        server.dropConnections()
        #expect(await transportEventually(timeout: 15) { await connection.phase == .ready(isReconnect: true) })
        let hello = try #require(frames(server, "client.hello").last)
        #expect(hello["watermarks"] == ["s1": 5, "s2": 3])
        #expect(hello["session_epochs"] == ["s1": "S1"])
        await connection.stop()
    }

    @Test func changedSessionEpochResetsTheWatermark() async {
        let connection = HermesConnection(
            endpoint: ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!), token: nil)
        await connection.noteReplayWatermark(80, epoch: "S1", for: "s1")
        await connection.noteReplayWatermark(81, epoch: "S1", for: "s1")
        #expect(await connection.replayWatermarks["s1"] == 81)
        await connection.noteReplayWatermark(3, epoch: "S2", for: "s1")
        #expect(await connection.replayWatermarks["s1"] == 3)
        #expect(await connection.replaySessionEpochs["s1"] == "S2")
        // A frame without an epoch keeps the held one.
        await connection.noteReplayWatermark(4, for: "s1")
        #expect(await connection.replaySessionEpochs["s1"] == "S2")
        #expect(await connection.replayWatermarks["s1"] == 4)
    }

    @Test func snapshotRequiredForgetsTheCursorAndEpoch() async throws {
        let (server, connection) = try await connect(since: Self.snapshotRequired)
        defer { server.stop() }
        server.send(frame(seq: 80, epoch: "S1"))
        #expect(await transportEventually { await connection.replayWatermarks["s1"] == 80 })
        let batch = try await connection.sessionEventsSince(sessionID: "s1", lastSeen: 80)
        #expect(batch.snapshotRequired)
        #expect(await connection.replayWatermarks["s1"] == nil)
        #expect(await connection.replaySessionEpochs["s1"] == nil)
        await connection.stop()
    }

    @Test func helloWindowUnderAnotherEpochIsNotCached() async {
        let connection = HermesConnection(
            endpoint: ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!), token: nil)
        func window(_ id: String, epoch: String) -> JSONValue {
            ["session_id": .string(id), "events": [], "latest_seq": 5, "truncated": false,
             "epoch": .string(epoch), "replay_epoch": .string(epoch), "count": 0,
             "open_requests": nil, "error": nil]
        }
        await connection.noteReplayWatermark(5, epoch: "S1", for: "s1")
        await connection.noteReplayWatermark(5, epoch: "T1", for: "s2")
        await connection.absorbHelloReplay(
            ["per_session_replay": [window("s1", epoch: "S2"), window("s2", epoch: "T1")], "open_requests": []],
            asked: ["s1": 5, "s2": 5])
        let replays = await connection.helloReplays
        #expect(replays["s1"] == nil)
        #expect(replays["s2"]?.lastSeen == 5)
    }

    @Test func forgettingTheCursorForgetsTheEpoch() async {
        let connection = HermesConnection(
            endpoint: ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!), token: nil)
        await connection.noteReplayWatermark(5, epoch: "S1", for: "s1")
        await connection.closeSession(sessionID: "s1")
        #expect(await connection.replaySessionEpochs["s1"] == nil)
    }
}
