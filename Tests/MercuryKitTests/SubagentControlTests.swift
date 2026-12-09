import Foundation
import Testing

@testable import MercuryKit

/// `subagent.list/tail/steer/interrupt` (canonical, profile-scoped).
@Suite("subagent control")
struct SubagentControlTests {
    static let list = #"""
        {"subagents":[
          {"subagent_id":"sa2","goal":"Write docs","status":"queued","started_at":1765200100.5,"accepting_steer":false},
          {"subagent_id":"sa1","parent_id":null,"depth":0,"goal":"Fix the tests","delegation_id":"d1",
           "model":"gpt-5.6-sol","started_at":1765200000,"status":"running","tool_count":4,
           "last_tool":"terminal","accepting_steer":true,"child_session_id":"child-1"},
          {"subagent_id":"sa3","status":"paused_somehow"},
          {"goal":"no id"}],
         "delegations":[
          {"delegation_id":"d9","task_index":1,"status":"failed","goal":"Lint","error":"boom",
           "dispatched_at":1765199000,"completed_at":1765199050},
          {"status":"failed"}]}
        """#

    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [JSONValue] = []
        private var replies: [String: String] = [:]
        func add(_ frame: JSONValue) { lock.withLock { all.append(frame) } }
        func reply(_ method: String, _ json: String) { lock.withLock { replies[method] = json } }
        func reply(for method: String) -> String? { lock.withLock { replies[method] } }
        func params(_ method: String) -> [JSONValue] {
            lock.withLock { all.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] } }
        }
        var subagentFrames: Int {
            lock.withLock { all.filter { $0["method"]?.stringValue?.hasPrefix("subagent.") == true }.count }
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
                let body = method == "session.create" ? snapshot : frames.reply(for: method) ?? "{}"
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    @Test func listDecodesSnapshotsAndFailedDelegations() async throws {
        let frames = Frames()
        frames.reply("subagent.list", Self.list)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let roster = try await connection.listSubagents(sessionID: handle.runtimeID)

        #expect(roster.subagents.map(\.id) == ["sa2", "sa1", "sa3"])
        let sa1 = roster.subagents[1]
        #expect(sa1.goal == "Fix the tests")
        #expect(sa1.model == "gpt-5.6-sol")
        #expect(sa1.toolCount == 4)
        #expect(sa1.lastTool == "terminal")
        #expect(sa1.acceptsSteer)
        #expect(sa1.childSessionID == "child-1")
        #expect(sa1.delegationID == "d1")
        #expect(sa1.parentID == nil)
        #expect(sa1.depth == 0)
        #expect(sa1.startedAt == Date(timeIntervalSince1970: 1765200000))
        #expect(sa1.status == .running)
        let sa2 = roster.subagents[0]
        #expect(sa2.status == .queued)
        #expect(!sa2.acceptsSteer)
        #expect(sa2.startedAt == Date(timeIntervalSince1970: 1765200100.5))
        let sa3 = roster.subagents[2]
        #expect(sa3.status.rawValue == "paused_somehow")
        #expect(!sa3.status.isTerminal)
        #expect(roster.failedDelegations.map(\.id) == ["d9:1"])
        let failed = try #require(roster.failedDelegations.first)
        #expect(failed.error == "boom")
        #expect(failed.goal == "Lint")
        #expect(failed.completedAt == Date(timeIntervalSince1970: 1765199050))
        #expect(failed.dispatchedAt == Date(timeIntervalSince1970: 1765199000))
        #expect(!roster.isEmpty)
        let sent = try #require(frames.params("subagent.list").last)
        #expect(sent == ["session_id": "local-abc", "profile": "work"])
    }

    @Test func statusTerminality() {
        #expect(!SubagentStatus.queued.isTerminal && !SubagentStatus.running.isTerminal)
        for s in [SubagentStatus.completed, .failed, .error, .timeout, .interrupted] { #expect(s.isTerminal) }
        #expect(SubagentStatus(rawValue: "weird").isTerminal == false)
        #expect(SubagentSnapshot(json: ["subagent_id": "x"])?.status == .running)  // missing status
    }

    @Test func tailDecodes() async throws {
        let frames = Frames()
        frames.reply(
            "subagent.tail",
            #"{"subagent_id":"sa1","available":true,"text":"line1\nline2","truncated":true}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let tail = try await connection.subagentTail(sessionID: handle.runtimeID, subagentID: "sa1")
        #expect(tail == SubagentTail(available: true, text: "line1\nline2", truncated: true))
        let sent = try #require(frames.params("subagent.tail").last)
        #expect(sent == ["session_id": "local-abc", "subagent_id": "sa1", "profile": "work"])

        frames.reply("subagent.tail", #"{"subagent_id":"sa1"}"#)
        let bare = try await connection.subagentTail(sessionID: handle.runtimeID, subagentID: "sa1")
        #expect(bare == SubagentTail(available: false, text: "", truncated: false))
    }

    @Test func steerTrimsAndMapsStatus() async throws {
        let frames = Frames()
        frames.reply("subagent.steer", #"{"status":"queued","subagent_id":"sa1","text":"go left"}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let queued = try await connection.steerSubagent(
            sessionID: handle.runtimeID, subagentID: "sa1", text: "  go left \n")
        #expect(queued == .queued)
        let sent = try #require(frames.params("subagent.steer").last)
        #expect(sent["text"] == "go left")
        #expect(sent.objectValue.map { Set($0.keys) } == ["session_id", "subagent_id", "text", "profile"])

        frames.reply("subagent.steer", #"{"status":"rejected","subagent_id":"sa1","text":"go left"}"#)
        let rejected = try await connection.steerSubagent(
            sessionID: handle.runtimeID, subagentID: "sa1", text: "go left")
        #expect(rejected == .rejected)

        frames.reply("subagent.steer", #"{"status":"later"}"#)
        let unknown = try await connection.steerSubagent(
            sessionID: handle.runtimeID, subagentID: "sa1", text: "go left")
        #expect(unknown == .rejected)
    }

    @Test func emptySteerSendsNothing() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")
        do {
            _ = try await connection.steerSubagent(sessionID: handle.runtimeID, subagentID: "sa1", text: "   ")
            Issue.record("expected emptySteer")
        } catch {
            guard case .emptySteer? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
        }
        #expect(frames.params("subagent.steer").isEmpty)
    }

    @Test func interruptReportsFound() async throws {
        let frames = Frames()
        frames.reply("subagent.interrupt", #"{"found":true,"subagent_id":"sa1"}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        #expect(try await connection.interruptSubagent(sessionID: handle.runtimeID, subagentID: "sa1"))
        let sent = try #require(frames.params("subagent.interrupt").last)
        #expect(sent == ["session_id": "local-abc", "subagent_id": "sa1", "profile": "work"])

        frames.reply("subagent.interrupt", #"{"found":false,"subagent_id":"sa1"}"#)
        #expect(try await connection.interruptSubagent(sessionID: handle.runtimeID, subagentID: "sa1") == false)
    }

    @Test func legacyWireRefusesWithoutSending() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: false, frames: frames)
        defer { server.stop() }

        func expectRefused(_ call: () async throws -> Void) async {
            do {
                try await call()
                Issue.record("expected -32601")
            } catch {
                #expect((error as? HermesError)?.isMethodNotFound == true)
            }
        }
        await expectRefused { _ = try await connection.listSubagents(sessionID: "local-abc") }
        await expectRefused { _ = try await connection.subagentTail(sessionID: "local-abc", subagentID: "sa1") }
        await expectRefused {
            _ = try await connection.steerSubagent(sessionID: "local-abc", subagentID: "sa1", text: "go")
        }
        await expectRefused { _ = try await connection.interruptSubagent(sessionID: "local-abc", subagentID: "sa1") }
        #expect(frames.subagentFrames == 0)
    }
}
