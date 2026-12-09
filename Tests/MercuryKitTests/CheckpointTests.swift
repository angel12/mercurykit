import Foundation
import Testing

@testable import MercuryKit

/// `rollback.list/diff/restore` (canonical, profile-scoped).
@Suite("checkpoints")
struct CheckpointTests {
    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [JSONValue] = []
        private var replies: [String: String] = [:]
        private var errors: [String: String] = [:]
        func add(_ frame: JSONValue) { lock.withLock { all.append(frame) } }
        func reply(_ method: String, _ json: String) { lock.withLock { replies[method] = json; errors[method] = nil } }
        /// Answers `method` with a 4001 RPC error carrying `data.reason`.
        func fail(_ method: String, reason: String, message: String = "x") {
            lock.withLock { errors[method] = #"{"code":4001,"message":"\#(message)","data":{"reason":"\#(reason)"}}"# }
        }
        func reply(for method: String) -> String? { lock.withLock { replies[method] } }
        func error(for method: String) -> String? { lock.withLock { errors[method] } }
        func params(_ method: String) -> [JSONValue] {
            lock.withLock { all.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] } }
        }
        var rollbackFrames: Int {
            lock.withLock { all.filter { $0["method"]?.stringValue?.hasPrefix("rollback.") == true }.count }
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
                if let error = frames.error(for: method) {
                    return #"{"jsonrpc":"2.0","id":\#(id),"error":\#(error)}"#
                }
                let body = method == "session.create" ? snapshot : frames.reply(for: method) ?? "{}"
                return #"{"jsonrpc":"2.0","id":\#(id),"result":\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    @Test func listDecodes() async throws {
        let frames = Frames()
        frames.reply(
            "rollback.list",
            #"""
            {"enabled":true,"checkpoints":[
              {"hash":"0123456789abcdef0123456789abcdef01234567","timestamp":"2026-12-08T10:15:30.123456+00:00","message":"before write_file"},
              {"hash":"fedcba9876543210fedcba9876543210fedcba98","timestamp":"2026-12-08T09:00:00+00:00","message":""},
              {"hash":"","timestamp":"x"}]}
            """#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let list = try await connection.listCheckpoints(sessionID: handle.runtimeID)

        #expect(list.enabled)
        #expect(list.checkpoints.count == 2)
        let first = list.checkpoints[0]
        #expect(first.shortHash == "01234567")
        #expect(first.label == "before write_file")
        #expect(first.id == first.hash)
        let expected = ISO8601DateFormatter().date(from: "2026-12-08T10:15:30Z")!.addingTimeInterval(0.123)
        #expect(abs(try #require(first.timestamp).timeIntervalSince(expected)) < 0.001)
        let second = list.checkpoints[1]
        #expect(second.label == "")
        #expect(second.timestamp == ISO8601DateFormatter().date(from: "2026-12-08T09:00:00Z"))
        let sent = try #require(frames.params("rollback.list").last)
        #expect(sent == ["session_id": "local-abc", "profile": "work"])
    }

    @Test func disabledList() async throws {
        let frames = Frames()
        frames.reply("rollback.list", #"{"enabled":false,"checkpoints":[]}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let off = try await connection.listCheckpoints(sessionID: handle.runtimeID)
        #expect(!off.enabled && off.checkpoints.isEmpty)
        frames.reply("rollback.list", "{}")
        let bare = try await connection.listCheckpoints(sessionID: handle.runtimeID)
        #expect(!bare.enabled && bare.checkpoints.isEmpty)
    }

    @Test func diffDecodesAndFlagsTheCap() async throws {
        let frames = Frames()
        frames.reply("rollback.diff", #"{"stat":" a.txt | 2 +-","diff":"--- a\n+++ b\n","rendered":"\u001b[31m"}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let diff = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
        #expect(diff.stat == " a.txt | 2 +-")
        #expect(diff.diff == "--- a\n+++ b\n")
        #expect(!diff.isEmpty && !diff.mayBeTruncated)
        let sent = try #require(frames.params("rollback.diff").last)
        #expect(sent == ["session_id": "local-abc", "hash": "abc", "profile": "work"])

        frames.reply("rollback.diff", #"{"stat":"","diff":"\#(String(repeating: "x", count: 4000))"}"#)
        let capped = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
        #expect(capped.mayBeTruncated)

        // The server cuts at 4000 code points. CRLF is one Character but two
        // scalars, so 2000 "\r\n" pairs are 2000 Characters yet hit the cap.
        frames.reply("rollback.diff", #"{"stat":"","diff":"\#(String(repeating: "\\r\\n", count: 2000))"}"#)
        let crlf = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
        #expect(crlf.diff.count == 2000 && crlf.diff.unicodeScalars.count == 4000)
        #expect(crlf.mayBeTruncated)

        frames.reply("rollback.diff", #"{"stat":"","diff":"  \n"}"#)
        let blank = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
        #expect(blank.isEmpty)
    }

    @Test func diffRefusalsMap() async throws {
        let frames = Frames()
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        frames.fail("rollback.diff", reason: "invalid_checkpoint")
        do {
            _ = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected checkpointNotFound")
        } catch {
            guard case .checkpointNotFound? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
        }
        frames.fail("rollback.diff", reason: "unsupported_terminal_backend")
        do {
            _ = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected checkpointsUnsupported")
        } catch {
            guard case .checkpointsUnsupported? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
        }
        frames.fail("rollback.diff", reason: "something_else")
        do {
            _ = try await connection.checkpointDiff(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected the rpc error")
        } catch {
            #expect((error as? HermesError)?.rpcReason == "something_else")
        }
    }

    @Test func restoreDecodes() async throws {
        let frames = Frames()
        frames.reply(
            "rollback.restore",
            #"""
            {"success":true,"restored_to":"01234567","reason":"before write_file","directory":"/w",
             "restored_files":["a.txt"],"skipped_user_edits":["b.txt"],"skipped_oversize":[],"history_removed":3}
            """#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let restore = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
        #expect(restore.restoredTo == "01234567")
        #expect(restore.reason == "before write_file")
        #expect(restore.restoredFiles == ["a.txt"])
        #expect(restore.skippedUserEdits == ["b.txt"])
        #expect(restore.skippedOversize == [])
        #expect(restore.failedDeletes == [])
        #expect(restore.historyRemoved == 3)
        let sent = try #require(frames.params("rollback.restore").last)
        #expect(sent == ["session_id": "local-abc", "hash": "abc", "profile": "work"])
    }

    @Test func restoreWithoutAFileListRestoredTheWholeFolder() async throws {
        // The server's ledger-empty fallback: a whole-tree checkout whose
        // result carries no per-file lists at all.
        let frames = Frames()
        frames.reply(
            "rollback.restore",
            #"{"success":true,"restored_to":"01234567","reason":"before terminal","directory":"/w"}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        let whole = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
        #expect(whole.restoredFiles == nil)
        #expect(whole.restoredTo == "01234567")
        #expect(whole.skippedUserEdits == [] && whole.skippedOversize == [] && whole.failedDeletes == [])
        #expect(whole.historyRemoved == 0)

        frames.reply(
            "rollback.restore",
            #"{"success":true,"restored_to":"01234567","reason":"nothing to restore (all changed files were user-edited)","restored_files":[],"skipped_user_edits":["b.txt"]}"#)
        let none = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
        #expect(none.restoredFiles == [])
        #expect(none.skippedUserEdits == ["b.txt"])
    }

    @Test func valueTypesBuildWithoutJSON() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let checkpoint = Checkpoint(hash: "0123456789abcdef", timestamp: date, label: "before write_file")
        #expect(checkpoint.shortHash == "01234567" && checkpoint.timestamp == date)
        let list = CheckpointList(enabled: true, checkpoints: [checkpoint])
        #expect(list.enabled && list.checkpoints == [checkpoint])
        #expect(CheckpointDiff(stat: "", diff: " ").isEmpty)
        let restore = CheckpointRestore(restoredFiles: ["a.txt"], historyRemoved: 2)
        #expect(restore.restoredFiles == ["a.txt"] && restore.historyRemoved == 2 && restore.reason == nil)
        #expect(CheckpointRestore().restoredFiles == nil)
    }

    @Test func restoreFailureIsTyped() async throws {
        let frames = Frames()
        frames.reply("rollback.restore", #"{"success":false,"error":"Invalid checkpoint number"}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        do {
            _ = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected checkpointRestoreFailed")
        } catch {
            guard case .checkpointRestoreFailed(let message)? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(message == "Invalid checkpoint number")
        }
        frames.reply("rollback.restore", #"{"success":false}"#)
        do {
            _ = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected checkpointRestoreFailed")
        } catch {
            guard case .checkpointRestoreFailed(let message)? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(message == "")
        }
    }

    @Test func restoreBusyMapsToSessionBusy() async throws {
        let frames = Frames()
        frames.fail("rollback.restore", reason: "session_busy", message: "busy")
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        do {
            _ = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
            Issue.record("expected sessionBusy")
        } catch {
            guard case .sessionBusy(let message, let field)? = error as? HermesError else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(message == "busy")
            #expect(field == nil)
        }
    }

    @Test func restoreRewindMovesTheRevision() async throws {
        let frames = Frames()
        frames.reply("rollback.restore", #"{"success":true,"restored_to":"01234567","history_removed":1}"#)
        let (server, connection) = try await connect(authority: true, frames: frames)
        defer { server.stop() }
        let handle = try await connection.createSession(profile: "work")

        _ = try await connection.restoreCheckpoint(sessionID: handle.runtimeID, hash: "abc")
        server.send(#"{"jsonrpc":"2.0","method":"event","params":{"type":"session.updated","session_id":"local-abc","payload":{"revision":9}}}"#)
        #expect(await transportEventually { await connection.sessionRevisions[handle.runtimeID] == 9 })
    }

    @Test func legacyWireRefuses() async throws {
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
        await expectRefused { _ = try await connection.listCheckpoints(sessionID: "local-abc") }
        await expectRefused { _ = try await connection.checkpointDiff(sessionID: "local-abc", hash: "abc") }
        await expectRefused { _ = try await connection.restoreCheckpoint(sessionID: "local-abc", hash: "abc") }
        #expect(frames.rollbackFrames == 0)
    }
}
