import Foundation
import Testing

@testable import MercuryKit

/// Canonical branching (`session.mutate {operation: "branch"}`), the branch
/// and lineage cells on session rows, and `persisted_turn` on
/// `message.complete`. Shapes are hermes v1.0 (desktop contract 8):
/// gateway/session_mutations.py, hermes_cli/web_server_sessions.py
/// `_row_cells`, gateway/run_turn_runner.py:1624.
@Suite("session branching")
struct SessionBranchTests {
    private static let snapshot = #"""
        {"session_id":"local-abc","stored_session_id":"local-abc","messages":[],"message_count":0,
         "running":false,"authority_epoch":7,"replay_epoch":"ep","last_sequence":0,
         "subscription_id":"sub-1","revision":4,"execution_generation":2,"pending":[],"prompts":[],
         "info":{"desktop_protocol":"hermes-gateway-v1"}}
        """#
    private static let branched =
        #"{"session_id":"local-abc","operation":"branch","revision":5,"branched_session_id":"local-def","copied_messages":6}"#

    /// `reply(method)` returns a full `result` JSON or `!{error}`.
    private func connect(
        authority: Bool = true, reply: @escaping @Sendable (String) -> String
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in
                server.sendEvent(
                    type: "gateway.ready", payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body = method == "session.create" ? Self.snapshot : reply(method)
                if body == "HOLD" { return nil }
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

    private func mutations(_ server: TransportUnionLoopbackGatewayServer) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == "session.mutate" }
            .compactMap { $0["params"] }
    }

    @Test func aWholeChatBranchSendsAnEmptyFencedPayload() async throws {
        let (server, connection) = try await connect { _ in Self.branched }
        defer { server.stop() }
        let handle = try await connection.createSession()

        let result = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)

        #expect(result == BranchResult(result: try JSONDecoder().decode(JSONValue.self, from: Data(Self.branched.utf8))))
        #expect(result.parentSessionID == "local-abc")
        #expect(result.branchedSessionID == "local-def")
        #expect(result.copiedMessages == 6)
        #expect(result.revision == 5)
        let sent = try #require(mutations(server).last)
        #expect(sent["operation"] == "branch")
        #expect(sent["payload"] == [:])
        #expect(sent["expected_revision"] == 4)
        #expect(sent["expected_generation"] == 2)
        #expect(sent["title"] == nil)
    }

    @Test func aMessageBranchNamesItsBoundaryRow() async throws {
        let (server, connection) = try await connect { _ in Self.branched }
        defer { server.stop() }
        let handle = try await connection.createSession()

        _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: 12)

        let sent = try #require(mutations(server).last)
        #expect(sent["payload"] == ["through_message_id": 12])
    }

    @Test func aBusySessionMapsToSessionBusy() async throws {
        let (server, connection) = try await connect { _ in
            #"!{"code":4001,"message":"session_busy","data":{"reason":"session_busy"}}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: 3)
            Issue.record("expected sessionBusy")
        } catch HermesError.sessionBusy(let message, let field) {
            #expect(message == "session_busy")
            #expect(field == nil)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    /// persistence/core/errors.py `busy_refusal`: a held compression lease
    /// is named in `field`, and stopping the turn doesn't end it.
    @Test func aCompressingSessionMapsToSessionBusyWithItsField() async throws {
        let (server, connection) = try await connect { _ in
            #"!{"code":4001,"message":"session_busy","data":{"reason":"session_busy","field":"compression"}}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)
            Issue.record("expected sessionBusy")
        } catch let error as HermesError {
            guard case .sessionBusy(let message, let field) = error else {
                Issue.record("unexpected \(error)")
                return
            }
            #expect(message == "session_busy")
            #expect(field == "compression")
            #expect(error.errorDescription == "This chat is compressing its history. Try again in a moment.")
        }
    }

    @Test func aRejectedBoundaryMapsToBranchPointInvalid() async throws {
        let (server, connection) = try await connect { _ in
            #"!{"code":4001,"message":"invalid_params","data":{"reason":"invalid_params"}}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: 99)
            Issue.record("expected branchPointInvalid")
        } catch HermesError.branchPointInvalid {
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func invalidParamsOnAWholeChatBranchStaysTheRPCError() async throws {
        let (server, connection) = try await connect { _ in
            #"!{"code":4001,"message":"invalid_params","data":{"reason":"invalid_params"}}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)
            Issue.record("expected the RPC error")
        } catch HermesError.rpcError(let code, _, _) {
            #expect(code == 4001)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func theParentIsTheRequestedSessionEvenWhenTheResultOmitsIt() async throws {
        let (server, connection) = try await connect { _ in
            #"{"operation":"branch","revision":5,"branched_session_id":"local-def"}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        let result = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)

        #expect(result.parentSessionID == handle.runtimeID)
        #expect(result.branchedSessionID == "local-def")
    }

    @Test func aResultWithoutABranchedSessionIsMalformed() async throws {
        let (server, connection) = try await connect { _ in
            #"{"session_id":"local-abc","operation":"branch","revision":5}"#
        }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)
            Issue.record("expected malformedResponse")
        } catch HermesError.malformedResponse(let why) {
            #expect(why.contains("branched_session_id"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func aNonPositiveBoundaryNeverReachesTheServer() async throws {
        let (server, connection) = try await connect { _ in Self.branched }
        defer { server.stop() }
        let handle = try await connection.createSession()

        do {
            _ = try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: 0)
            Issue.record("expected branchPointInvalid")
        } catch HermesError.branchPointInvalid {
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(mutations(server).isEmpty)
    }

    @Test func theLegacyWireAnswersMethodNotFound() async throws {
        let (server, connection) = try await connect(authority: false) { _ in Self.branched }
        defer { server.stop() }

        do {
            _ = try await connection.branchSession(sessionID: "local-abc", throughRowID: nil)
            Issue.record("expected -32601")
        } catch {
            #expect((error as? HermesError)?.isMethodNotFound == true)
        }
        #expect(mutations(server).isEmpty)
    }

    // MARK: Overlapping calls

    /// Holds every `session.mutate` unanswered until the test releases it,
    /// so two calls are provably in flight together.
    private func connectHolding() async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        try await connect { method in method == "session.mutate" ? "HOLD" : "{}" }
    }

    /// Answer every held `session.mutate` with `body` (`!{error}` for an error).
    private func release(_ server: TransportUnionLoopbackGatewayServer, with body: String) {
        for id in server.receivedFrames.filter({ $0["method"]?.stringValue == "session.mutate" })
            .compactMap({ $0["id"]?.intValue })
        {
            server.send(
                body.hasPrefix("!")
                    ? #"{"jsonrpc":"2.0","id":\#(id),"error":\#(body.dropFirst())}"#
                    : #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#)
        }
    }

    @Test func overlappingBranchesOfOnePointSendOneMutateAndShareItsResult() async throws {
        let (server, connection) = try await connectHolding()
        defer { server.stop() }
        let handle = try await connection.createSession()

        async let first = connection.branchSession(sessionID: handle.runtimeID, throughRowID: 12)
        async let second = connection.branchSession(sessionID: handle.runtimeID, throughRowID: 12)
        #expect(await transportEventually { self.mutations(server).count >= 1 })
        // Without coalescing the second call's frame would arrive meanwhile.
        try await Task.sleep(for: .milliseconds(200))
        release(server, with: Self.branched)

        let (a, b) = try await (first, second)
        #expect(mutations(server).count == 1)
        #expect(a == b)
        #expect(a.branchedSessionID == "local-def")

        // Settled: a later call branches again.
        let before = mutations(server).count
        let third = Task { try await connection.branchSession(sessionID: handle.runtimeID, throughRowID: 12) }
        #expect(await transportEventually { self.mutations(server).count > before })
        release(server, with: Self.branched)
        _ = try await third.value
    }

    @Test func overlappingBranchesShareTheFirstCallsError() async throws {
        let (server, connection) = try await connectHolding()
        defer { server.stop() }
        let handle = try await connection.createSession()

        async let first: BranchResult = connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)
        async let second: BranchResult = connection.branchSession(sessionID: handle.runtimeID, throughRowID: nil)
        #expect(await transportEventually { self.mutations(server).count >= 1 })
        try await Task.sleep(for: .milliseconds(200))
        release(server, with: #"!{"code":4001,"message":"session_busy","data":{"reason":"session_busy"}}"#)

        var errors: [any Error] = []
        do { _ = try await first } catch { errors.append(error) }
        do { _ = try await second } catch { errors.append(error) }
        #expect(errors.count == 2)
        for error in errors {
            guard case HermesError.sessionBusy = error else {
                Issue.record("expected sessionBusy, got \(error)")
                continue
            }
        }
        #expect(mutations(server).count == 1)
    }

    // MARK: A session this socket never opened

    /// REST on one loopback server, the gateway socket on another: the
    /// mutation-snapshot GET goes to `rest`, `session.mutate` to `gateway`.
    private func connectCold(
        snapshot: @escaping @Sendable (RoutedHTTPServer.Request) -> RoutedHTTPServer.Response,
        reply: @escaping @Sendable (String) -> String = { _ in Self.branched }
    ) async throws -> (RoutedHTTPServer, TransportUnionLoopbackGatewayServer, HermesConnection) {
        let rest = try await RoutedHTTPServer.start(handler: snapshot)
        let gateway = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { $0.sendEvent(type: "gateway.ready", payload: #"{"session_authority":true}"#) },
            onRequest: { frame in
                let id = frame["id"]?.intValue ?? 0
                let body = reply(frame["method"]?.stringValue ?? "")
                if body.hasPrefix("!") {
                    return #"{"jsonrpc":"2.0","id":\#(id),"error":\#(body.dropFirst())}"#
                }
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

    @Test func aColdBranchSeedsItsFencesAndProfileFromTheMutationSnapshot() async throws {
        let (rest, gateway, connection) = try await connectCold { request in
            guard request.path.contains("/mutation-snapshot") else { return .init(404) }
            return .init(
                200,
                #"{"session_id":"stored-1","exists":true,"runtime_revision":9,"runtime_generation":3,"project_id":null}"#)
        }
        defer { rest.stop(); gateway.stop() }

        let result = try await connection.branchSession(
            sessionID: "stored-1", throughRowID: nil, profile: "work")

        #expect(result.branchedSessionID == "local-def")
        #expect(rest.requests.map(\.method) == ["GET"])
        #expect(rest.requests.map(\.path) == ["/api/sessions/stored-1/mutation-snapshot?profile=work"])
        let sent = try #require(mutations(gateway).last)
        #expect(mutations(gateway).count == 1)
        #expect(sent["session_id"] == "stored-1")
        #expect(sent["expected_revision"] == 9)
        #expect(sent["expected_generation"] == 3)
        #expect(sent["profile"] == "work")
        #expect(sent["payload"] == [:])
        // The child is in the parent's profile.
        #expect(await connection.sessionProfiles["local-def"] == "work")
    }

    @Test func aColdBranchOfAMissingSessionThrowsNotFound() async throws {
        let (rest, gateway, connection) = try await connectCold { _ in
            .init(
                200,
                #"{"session_id":"gone","exists":false,"runtime_revision":0,"runtime_generation":null,"project_id":null}"#)
        }
        defer { rest.stop(); gateway.stop() }

        do {
            _ = try await connection.branchSession(sessionID: "gone", throughRowID: nil)
            Issue.record("expected a 404")
        } catch HermesError.httpError(status: 404, let detail) {
            #expect(detail == "not_found")
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(rest.paths == ["/api/sessions/gone/mutation-snapshot"])
        #expect(mutations(gateway).isEmpty)
    }

    @Test func aColdBranchOnABackendWithoutTheSnapshotRouteSaysNoRevisionIsKnown() async throws {
        let (rest, gateway, connection) = try await connectCold { request in
            .init(404, #"{"detail":"No such API endpoint: \#(request.path)"}"#)
        }
        defer { rest.stop(); gateway.stop() }

        do {
            _ = try await connection.branchSession(sessionID: "stored-1", throughRowID: nil)
            Issue.record("expected malformedResponse")
        } catch HermesError.malformedResponse(let why) {
            #expect(why.contains("no revision known"))
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(rest.paths == ["/api/sessions/stored-1/mutation-snapshot"])
        #expect(mutations(gateway).isEmpty)
    }

    @Test func newErrorsHaveCopy() {
        #expect(
            HermesError.sessionBusy(message: "session_busy").errorDescription
                == "This chat is busy. Stop the current turn, then try again.")
        #expect(
            HermesError.sessionBusy(message: nil, field: "compression").errorDescription
                == "This chat is compressing its history. Try again in a moment.")
        #expect(HermesError.branchPointInvalid.errorDescription?.isEmpty == false)
        #expect(HermesError.rpcError(code: -32601, message: "x").isMethodNotFound)
        #expect(!HermesError.rpcError(code: 4001, message: "x").isMethodNotFound)
    }

    @Test func restRowsDecodeBranchAndLineageCells() throws {
        let row: JSONValue = [
            "id": "20261208_101500_c0ffee", "title": "Fix login #2", "title_source": "derived",
            "source": "desktop", "parent_session_id": "20261208_090000_abcdef",
            "_branched_from": "20261208_090000_abcdef", "fork_after_row_id": 12,
            "first_branch_message": "Try the other approach",
            "_lineage_root_id": "20261208_101500_c0ffee", "_lineage_ids": ["20261208_101500_c0ffee"],
            "last_active": 1_765_188_900.0, "profile": "default",
        ]
        let summary = try #require(SessionSummary(json: row))
        #expect(summary.parentSessionID == "20261208_090000_abcdef")
        #expect(summary.branchedFrom == "20261208_090000_abcdef")
        #expect(summary.resetFrom == nil)
        #expect(summary.forkAfterRowID == 12)
        #expect(summary.firstBranchMessage == "Try the other approach")
        #expect(summary.lineageRootID == "20261208_101500_c0ffee")
        #expect(summary.lineageIDs == ["20261208_101500_c0ffee"])
        #expect(summary.titleSource == "derived")
        #expect(summary.source == "desktop")
        #expect(summary.isInternalChild == false)
    }

    @Test func sparseAndTreeRowsDecode() throws {
        let sparse = try #require(SessionSummary(json: ["session_id": "s1", "title": "Plain"]))
        #expect(sparse.parentSessionID == nil && sparse.branchedFrom == nil && sparse.forkAfterRowID == nil)
        #expect(sparse.lineageIDs.isEmpty && sparse.titleSource == nil && !sparse.isInternalChild)

        let tree: JSONValue = [
            "id": "s2", "_reset_from": "s0", "parent_session_id": "", "source": "subagent",
            "is_internal_child": true, "title_source": "user",
        ]
        let row = try #require(SessionSummary(json: tree))
        #expect(row.resetFrom == "s0")
        #expect(row.parentSessionID == nil)  // empty means none
        #expect(row.source == "subagent" && row.isInternalChild && row.titleSource == "user")
    }

    @Test func persistedTurnDecodesOnMessageCompleteOnly() throws {
        let payload: JSONValue = [
            "text": "Done.",
            "persisted_turn": [
                "row_ids": [7, 8, 9], "complete": true, "user_row_id": 7,
                "final_assistant_row_id": 9, "user_row_ids": [7], "submission_id": "sub-1",
            ],
        ]
        let complete = GatewayEvent(type: "message.complete", sessionID: "s", payload: payload)
        let turn = try #require(complete.persistedTurn)
        #expect(turn.rowIDs == [7, 8, 9])
        #expect(turn.complete)
        #expect(turn.userRowID == 7)
        #expect(turn.finalAssistantRowID == 9)
        #expect(turn.userRowIDs == [7])
        #expect(turn.submissionID == "sub-1")

        #expect(GatewayEvent(type: "message.delta", sessionID: "s", payload: payload).persistedTurn == nil)
        #expect(GatewayEvent(type: "message.complete", sessionID: "s", payload: ["text": "x"]).persistedTurn == nil)
        let partial = PersistedTurn(json: ["row_ids": [], "complete": false])
        #expect(partial?.finalAssistantRowID == nil && partial?.complete == false)
    }
}
