import Foundation
import Testing

@testable import MercuryKit

/// `session.worktrees` (canonical, `CanonicalSessionParams {session_id,
/// profile?}`): the git checkouts a session's terminal calls touched.
@Suite("session worktrees")
struct SessionWorktreesTests {
    private static let result = #"""
        {"worktrees":[
          {"path":"/srv/repo-feature","branch":"feature","repo":"/srv/repo","subagent_id":null,"goal":null},
          {"path":"/srv/repo-feature","branch":"feature","repo":"/srv/repo","subagent_id":"sa1","goal":"Fix the tests"},
          {"path":"/srv/repo","branch":null,"repo":"/srv/repo","subagent_id":null,"goal":null},
          {"branch":"orphan"}]}
        """#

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
                let body = method == "session.create" ? snapshot
                    : method == "session.worktrees" ? Self.result : "{}"
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    @Test func worktreesDecodeAndCarryTheProfile() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let worktrees = try await connection.sessionWorktrees(sessionID: handle.runtimeID)

        #expect(worktrees.count == 3)  // the row without a path is dropped
        #expect(worktrees[0].path == "/srv/repo-feature")
        #expect(worktrees[0].branch == "feature")
        #expect(worktrees[0].repo == "/srv/repo")
        #expect(worktrees[0].subagentID == nil && worktrees[0].goal == nil)
        #expect(worktrees[1].subagentID == "sa1" && worktrees[1].goal == "Fix the tests")
        #expect(worktrees[2].branch == nil)
        #expect(Set(worktrees.map(\.id)).count == 3)
        let sent = try #require(frames.params("session.worktrees").last)
        #expect(sent["session_id"] == "local-abc")
        #expect(sent["profile"] == "work")
    }

    @Test func worktreesNeedTheSessionAuthority() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: false, frames: frames)
        defer { server.stop() }
        do {
            _ = try await connection.sessionWorktrees(sessionID: "local-abc")
            Issue.record("expected -32601")
        } catch {
            #expect((error as? HermesError)?.isMethodNotFound == true)
        }
        #expect(frames.params("session.worktrees").isEmpty)
    }
}
