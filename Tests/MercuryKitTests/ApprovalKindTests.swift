import Foundation
import Testing
@testable import MercuryKit

@Suite("approval kinds and paused completions")
struct ApprovalKindTests {
    private func request(_ params: String) -> ServerRequest {
        let frame = try! JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"jsonrpc":"2.0","id":"srq-1","method":"approval","params":\#(params)}"#.utf8))
        return ServerRequest(frame: frame)!
    }

    @Test func absentKindIsCommand() {
        let r = ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","command":"rm -rf /tmp/x"}"#))
        #expect(r?.kind == .command)
    }

    @Test func accessAndNetworkDecode() {
        let a = ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"access","path":"/Users/me/Docs","access":"read_write","risk":"Can change files"}"#))
        #expect(a?.kind == .access(path: "/Users/me/Docs", readWrite: true))
        #expect(a?.risk == "Can change files")
        let n = ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"network","host":"api.example.com","label":"Example"}"#))
        #expect(n?.kind == .network(host: "api.example.com", label: "Example"))
    }

    @Test func incompleteOrUnknownKindsAreRefused() {
        #expect(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"access"}"#)) == nil)
        #expect(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"network","host":" "}"#)) == nil)
        #expect(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"teleport"}"#)) == nil)
        #expect(!request(#"{"session_id":"s","request_id":"r","kind":"teleport"}"#).isDisplayable)
        #expect(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"approval"}"#)) == nil)
    }

    @Test func denyReasonIsEncoded() {
        #expect(ServerRequestResult.approval(choice: "deny", reason: "not that folder")
            == ["choice": "deny", "reason": "not that folder"])
        #expect(ServerRequestResult.approval(choice: "deny", reason: "") == ["choice": "deny"])
        #expect(ServerRequestResult.approval(choice: "once") == ["choice": "once"])
    }

    // MARK: Schedule cards (hermes v1.1.0)

    private static let jobs = #""jobs":[{"index":1,"name":"News","summary":"daily 8am"},{"index":2,"name":"Report","summary":"Mondays"}]"#

    @Test func scheduleCardsDecode() {
        let one = request(#"{"session_id":"s","request_id":"r","kind":"schedule","command":"<cronjob_manage> create","description":"News, daily 8am"}"#)
        #expect(one.isDisplayable)
        #expect(ApprovalRequest(serverRequest: one)?.kind == .schedule)
        #expect(ApprovalRequest(serverRequest: one)?.jobs == [])
        let batch = ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"schedule",\#(Self.jobs)}"#))
        #expect(batch?.jobs == [
            ApprovalJob(index: 1, name: "News", summary: "daily 8am"),
            ApprovalJob(index: 2, name: "Report", summary: "Mondays"),
        ])
        let edit = ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","kind":"schedule_edit","description":"8am → 9am"}"#))
        #expect(edit?.kind == .scheduleEdit)
    }

    @Test func aBatchWithAnUnreadableJobIsRefused() {
        for jobs in [#"{"index":1}"#, #"[{"index":1},{"name":"no index"}]"#, #"[{"index":0}]"#, #"[{"index":1},{"index":1}]"#] {
            #expect(!request(#"{"session_id":"s","request_id":"r","kind":"schedule","jobs":\#(jobs)}"#).isDisplayable)
        }
    }

    @Test func aSessionAuthorityNamesTheScheduleInApprovalKind() {
        func decode(_ fields: String) -> ApprovalRequest? {
            let payload = try! JSONDecoder().decode(JSONValue.self, from: Data(
                #"{"kind":"approval","prompt_id":"p","execution_generation":2,\#(fields)}"#.utf8))
            return ApprovalRequest(payload: payload, sessionID: "s")
        }
        let batch = decode(#""approval_kind":"schedule",\#(Self.jobs)"#)
        #expect(batch?.kind == .schedule)
        #expect(batch?.jobs.map(\.index) == [1, 2])
        #expect(decode(#""approval_kind":"schedule_edit""#)?.kind == .scheduleEdit)
        // These carry no path or host there, so they stay visible as commands.
        #expect(decode(#""approval_kind":"access","command":"x""#)?.kind == .command)
        #expect(decode(#""command":"x""#)?.kind == .command)
    }

    @Test func includeIsSentOnlyWithAnAllow() {
        #expect(ServerRequestResult.approval(choice: "once", include: [2]) == ["choice": "once", "include": [2]])
        #expect(ServerRequestResult.approval(choice: "deny", include: [2]) == ["choice": "deny"])
        #expect(AuthorityWire.approvalParams(sessionID: "s", generation: 2, promptID: "p", choice: "once", include: [1, 2])
            == ["session_id": "s", "execution_generation": 2, "prompt_id": "p", "choice": "once", "include": [1, 2]])
        // The authority refuses any other key set.
        for include in [nil, [1]] as [[Int]?] {
            #expect(AuthorityWire.approvalParams(sessionID: "s", generation: 2, promptID: "p", choice: "deny", include: include)
                == ["session_id": "s", "execution_generation": 2, "prompt_id": "p", "choice": "deny"])
        }
    }

    @Test func pausedCompletion() {
        #expect(GatewayEvent(type: "message.complete", sessionID: "s", payload: ["paused": true]).isPausedCompletion)
        #expect(!GatewayEvent(type: "message.complete", sessionID: "s", payload: ["status": "interrupted"]).isPausedCompletion)
    }
}
