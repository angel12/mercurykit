import Foundation
import Testing

@testable import MercuryKit

/// `process.list` / `process.kill` (ProcessAPI.swift). Shapes are hermes
/// tui_gateway `methods_tools.py` + `process_registry.list_sessions`.
@Suite("Background process API", .timeLimit(.minutes(1)))
struct ProcessAPITests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test func parsesARunningEntry() throws {
        let entry = try #require(BackgroundProcessEntry(json: json(#"""
            {"session_id":"proc_1","command":"npm run dev","cwd":"/w","pid":42,
             "started_at":"2026-12-03T10:00:00","uptime_seconds":90,"status":"running",
             "output_preview":"short","output_tail":"long tail","notify_on_complete":true}
            """#)))
        #expect(entry == BackgroundProcessEntry(
            id: "proc_1", command: "npm run dev", cwd: "/w", pid: 42,
            startedAt: "2026-12-03T10:00:00", uptimeSeconds: 90, status: .running,
            exitCode: nil, outputTail: "long tail", notifyOnComplete: true))
    }

    @Test func parsesAnExitedEntryWithCode() throws {
        let entry = try #require(BackgroundProcessEntry(json: json(
            #"{"session_id":"p","command":"make","uptime_seconds":5,"status":"exited","exit_code":2}"#)))
        #expect(entry.status == .exited)
        #expect(entry.exitCode == 2)
        #expect(entry.cwd == nil)
        #expect(entry.outputTail == "")
        #expect(entry.notifyOnComplete == false)
    }

    @Test func keepsAnUnknownStatus() throws {
        let entry = try #require(BackgroundProcessEntry(json: json(
            #"{"session_id":"p","command":"x","status":"zombie"}"#)))
        #expect(entry.status == .unknown("zombie"))
        #expect(entry.uptimeSeconds == 0)
    }

    @Test func fallsBackToThePreviewWithoutATail() throws {
        let entry = try #require(BackgroundProcessEntry(json: json(
            #"{"session_id":"p","command":"x","status":"running","output_preview":"pv"}"#)))
        #expect(entry.outputTail == "pv")
    }

    @Test func parsesASessionAuthorityEntry() throws {
        let now = Date(timeIntervalSince1970: 1_000_100)
        let running = try #require(BackgroundProcessEntry(json: json(#"""
            {"session_id":"proc_a","command":"sleep 600","status":"running","exit_code":null,
             "started_epoch":1000000.5,"exited_at":null,"completion_reason":null,"output_tail":"t"}
            """#), now: now))
        #expect(running.uptimeSeconds == 99)
        #expect(running.exitCode == nil)
        #expect(running.outputTail == "t")
        let exited = try #require(BackgroundProcessEntry(json: json(#"""
            {"session_id":"proc_b","command":"make","status":"exited","exit_code":-15,
             "started_epoch":1000000,"exited_at":1000042,"completion_reason":"killed"}
            """#), now: now))
        #expect(exited.uptimeSeconds == 42)
        #expect(exited.exitCode == -15)
        #expect(exited.completionReason == "killed")
    }

    @Test func skipsAnEntryWithoutAnID() throws {
        #expect(BackgroundProcessEntry(json: try json(#"{"command":"x","status":"running"}"#)) == nil)
        #expect(BackgroundProcessEntry(json: try json(#"{"session_id":"","command":"x"}"#)) == nil)
    }

    @Test func aHugeEpochPairDoesNotTrap() throws {
        let entry = try #require(BackgroundProcessEntry(json: json(
            #"{"session_id":"p","command":"x","status":"exited","started_epoch":-1e300,"exited_at":1e300}"#)))
        #expect(entry.uptimeSeconds == 315_360_000)
        let inf = try #require(BackgroundProcessEntry(json: .object([
            "session_id": .string("p"), "started_epoch": .number(1), "exited_at": .number(.infinity),
        ])))
        #expect(inf.uptimeSeconds == 0)
    }

    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [JSONValue] = []
        func append(_ frame: JSONValue) { lock.withLock { values.append(frame) } }
        var last: JSONValue? { lock.withLock { values.last } }
    }

    private func withGateway<T>(
        _ replies: [String: String], _ body: (HermesConnection, Frames) async throws -> T
    ) async throws -> T {
        let frames = Frames()
        let server = try await LocalGatewayServer.start(onText: { text, server in
            guard let frame = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                let id = frame["id"]?.intValue, let method = frame["method"]?.stringValue
            else { return }
            frames.append(frame)
            let reply = replies[method] ?? "{}"
            if reply.hasPrefix("!") {
                server.send(#"{"jsonrpc": "2.0", "id": \#(id), "error": \#(reply.dropFirst())}"#)
            } else {
                server.respond(id: id, result: reply)
            }
        })
        defer { server.stop() }
        let endpoint = try ServerEndpoint.parse("http://127.0.0.1:\(server.port)").endpoint
        let connection = HermesConnection(endpoint: endpoint, token: "test-token")
        await connection.start()
        for await update in await connection.updates() {
            if case .phase(.ready) = update { break }
        }
        do {
            let value = try await body(connection, frames)
            await connection.stop()
            return value
        } catch {
            await connection.stop()
            throw error
        }
    }

    @Test func listSendsTheSessionAndParsesRows() async throws {
        let (rows, frame) = try await withGateway([
            "process.list": #"{"processes":[{"session_id":"p1","command":"a","status":"running"},{"command":"no id"}]}"#
        ]) { connection, frames in
            (try await connection.listProcesses(sessionID: "s1"), frames.last)
        }
        #expect(rows.map(\.id) == ["p1"])
        #expect(frame?["method"]?.stringValue == "process.list")
        #expect(frame?["params"]?["session_id"]?.stringValue == "s1")
    }

    @Test func listToleratesAMissingArray() async throws {
        let rows = try await withGateway(["process.list": "{}"]) { connection, _ in
            try await connection.listProcesses(sessionID: "s1")
        }
        #expect(rows.isEmpty)
    }

    @Test func killSendsBothIDs() async throws {
        let (outcome, frame) = try await withGateway(["process.kill": #"{"status":"killed"}"#]) {
            connection, frames in
            (try await connection.killProcess(sessionID: "s1", processID: "p1"), frames.last)
        }
        #expect(outcome == .killed)
        #expect(frame?["params"]?["session_id"]?.stringValue == "s1")
        #expect(frame?["params"]?["process_id"]?.stringValue == "p1")
    }

    @Test func killOfAMissingProcessIsAlreadyGone() async throws {
        let outcome = try await withGateway([
            "process.kill": #"!{"code":4044,"message":"no such process: p1"}"#
        ]) { connection, _ in
            try await connection.killProcess(sessionID: "s1", processID: "p1")
        }
        #expect(outcome == .alreadyGone)
    }

    @Test func authorityProcessNotFoundIsAlreadyGone() async throws {
        let outcome = try await withGateway([
            "process.kill": #"!{"code":4001,"message":"process_not_found","data":{"reason":"process_not_found"}}"#
        ]) { connection, _ in
            try await connection.killProcess(sessionID: "s1", processID: "p1")
        }
        #expect(outcome == .alreadyGone)
    }

    @Test func authoritySessionNotFoundStillThrows() async throws {
        await #expect(throws: HermesError.self) {
            try await withGateway([
                "process.kill": #"!{"code":4001,"message":"not_found","data":{"reason":"not_found"}}"#
            ]) { connection, _ in
                try await connection.killProcess(sessionID: "s1", processID: "p1")
            }
        }
    }

    @Test func otherKillErrorsThrow() async throws {
        await #expect(throws: HermesError.self) {
            try await withGateway(["process.kill": #"!{"code":5010,"message":"boom"}"#]) { connection, _ in
                try await connection.killProcess(sessionID: "s1", processID: "p1")
            }
        }
    }

    @Test func processMethodsAreProfileScoped() {
        #expect(HermesConnection.profileScopedMethods.contains("process.list"))
        #expect(HermesConnection.profileScopedMethods.contains("process.kill"))
    }
}
