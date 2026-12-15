import Foundation
import Testing

@testable import MercuryKit

/// `session.control.read` / `session.control` goal state, `session.control.update`,
/// and the v1.0.4 `message.complete.unsaved` field.
@Suite("session control")
struct SessionControlTests {
    static let budgetSpent = #"""
        {"goal":{"title":"Ship the release","status":"paused","turns_used":250,"max_turns":250,
                 "contract":{"outcome":""},"subgoals":["tests pass","notes written"],"gates":[],
                 "paused_reason":"turn budget exhausted (250/250)","last_verdict":"continue"},
         "loop":null,"heartbeat":null,"revision":"abc123","updated_at":1765200000}
        """#

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test func decodesABudgetSpentGoal() throws {
        let state = SessionControlState(control: try json(Self.budgetSpent))
        let goal = try #require(state.goal)
        #expect(goal.title == "Ship the release")
        #expect(goal.status == .paused)
        #expect(goal.turnsUsed == 250)
        #expect(goal.maxTurns == 250)
        #expect(goal.subgoals == ["tests pass", "notes written"])
        #expect(goal.isBudgetSpent)
        #expect(state.revision == "abc123")
    }

    @Test func aPauseForAnotherReasonOrAWaitIsNotBudgetSpent() throws {
        let userPaused = try json(#"{"goal":{"title":"G","status":"paused","turns_used":3,"max_turns":250,"paused_reason":"paused by user"},"revision":"r"}"#)
        #expect(SessionControlState(control: userPaused).goal?.isBudgetSpent == false)

        let waiting = try json(#"""
            {"goal":{"title":"G","status":"paused","turns_used":250,"max_turns":250,
                     "paused_reason":"turn budget exhausted","wait_barrier":{"type":"pid","target":42}},"revision":"r"}
            """#)
        let goal = try #require(SessionControlState(control: waiting).goal)
        #expect(goal.isWaiting)
        #expect(!goal.isBudgetSpent)

        let active = try json(#"{"goal":{"title":"G","status":"active","turns_used":1,"max_turns":250},"revision":"r"}"#)
        #expect(SessionControlState(control: active).goal?.isBudgetSpent == false)
    }

    @Test func noGoalDecodesAsNil() throws {
        #expect(SessionControlState(control: try json(#"{"goal":null,"loop":null,"heartbeat":null,"revision":"","updated_at":0}"#)).goal == nil)
        #expect(SessionControlState(control: nil).goal == nil)
        #expect(SessionControlState(control: try json(#"{"goal":{"title":""}}"#)).goal == nil)
    }

    @Test func updateEventDecodes() throws {
        let event = GatewayEvent(
            type: GatewayEvent.Kind.sessionControlUpdate, sessionID: "s1",
            payload: .object(["control": try json(Self.budgetSpent)]))
        #expect(SessionControlState(event: event)?.goal?.title == "Ship the release")
        let other = GatewayEvent(type: GatewayEvent.Kind.sessionInfo, sessionID: "s1", payload: .object([:]))
        #expect(SessionControlState(event: other) == nil)
    }

    @Test func outcomePrefersOutputThenMessage() throws {
        let result = try json(#"""
            {"control":\#(Self.budgetSpent),
             "dispatch":{"type":"exec","output":"▶ Goal resumed: Ship\n250 more turns","notice":null,"message":null,"display":"/goal resume"}}
            """#)
        let outcome = SessionControlOutcome(result: result)
        #expect(outcome.message == "▶ Goal resumed: Ship\n250 more turns")
        #expect(outcome.state.goal?.maxTurns == 250)

        let fallback = SessionControlOutcome(result: try json(#"{"control":{},"dispatch":{"output":"","message":"done"}}"#))
        #expect(fallback.message == "done")
        #expect(SessionControlOutcome(result: try json(#"{"control":{}}"#)).message == nil)
    }

    @Test func unsavedCompletion() throws {
        let unsaved = GatewayEvent(
            type: GatewayEvent.Kind.messageComplete, sessionID: "s1",
            payload: try json(#"{"text":"hi","status":"complete","unsaved":"disk","warning":"This reply was not saved: the disk is full."}"#))
        #expect(unsaved.unsavedCause == "disk")
        #expect(unsaved.completionWarning == "This reply was not saved: the disk is full.")

        let saved = GatewayEvent(
            type: GatewayEvent.Kind.messageComplete, sessionID: "s1", payload: try json(#"{"text":"hi","unsaved":""}"#))
        #expect(saved.unsavedCause == nil)
        #expect(saved.completionWarning == nil)
    }

    // MARK: Wire

    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [JSONValue] = []
        func add(_ frame: JSONValue) { lock.withLock { all.append(frame) } }
        func params(_ method: String) -> [JSONValue] {
            lock.withLock { all.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] } }
        }
    }

    @Test func readAndActSendTheContractParams() async throws {
        let frames = Frames()
        let reply = #"{"control":\#(Self.budgetSpent),"dispatch":{"type":"exec","output":"resumed","notice":null,"message":null,"display":null}}"#
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in server.sendEvent(type: "gateway.ready", payload: "{}") },
            onRequest: { frame in
                frames.add(frame)
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body = method == "session.control.read" ? #"{"control":\#(Self.budgetSpent)}"#
                    : method == "session.control" ? reply : "{}"
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        defer { server.stop() }
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })

        let state = try await connection.sessionControl(sessionID: "s1")
        #expect(state.goal?.isBudgetSpent == true)
        #expect(frames.params("session.control.read").first?["session_id"]?.stringValue == "s1")

        let outcome = try await connection.performGoalAction(.resume, sessionID: "s1")
        #expect(outcome.message == "resumed")
        let sent = try #require(frames.params("session.control").first)
        #expect(sent["session_id"]?.stringValue == "s1")
        #expect(sent["action"]?.stringValue == "goal.resume")
        #expect(sent["args"] == nil)
    }
}
