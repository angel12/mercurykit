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
}
