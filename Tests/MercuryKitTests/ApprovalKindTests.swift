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

    @Test func aPaidJobDecodes() {
        let paid = request(#"{"session_id":"s","request_id":"r","kind":"spend","command":"veo3.1","description":"$2.58 for Veo 3.1, 8s, 1080p.","choices":["once","deny"]}"#)
        #expect(paid.isDisplayable)
        let card = ApprovalRequest(serverRequest: paid)
        #expect(card?.kind == .spend)
        #expect(card?.description == "$2.58 for Veo 3.1, 8s, 1080p.")
        #expect(card?.choices == ["once", "deny"])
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
        #expect(decode(#""approval_kind":"spend""#)?.kind == .spend)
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

    // MARK: Context (hermes v1.1.0, diffs v1.1.2)

    private static let docker = #""runs_on":"docker","boundary":{"host":"tool_host","availability":"configured","mounts":{"scope":"listed","source":"configured","paths":["/workspace"],"host_access":true},"network":{"policy":"off","source":"configured"}}"#

    @Test func commandContextDecodesOnBothWires() throws {
        let fields = #""command":"rm -rf build","why":"Asked because `x`.",\#(Self.docker)"#
        let legacy = try #require(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r",\#(fields)}"#)))
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"kind":"approval","prompt_id":"p","execution_generation":2,\#(fields)}"#.utf8))
        let authority = try #require(ApprovalRequest(payload: payload, sessionID: "s"))
        for card in [legacy, authority] {
            #expect(card.why == "Asked because `x`.")
            #expect(card.runsOn == "docker")
            #expect(card.boundary == ApprovalBoundary(
                host: .toolHost, availability: .configured, mountScope: .listed, mountSource: .configured,
                mountPaths: ["/workspace"], hostAccess: true, networkPolicy: .off, networkSource: .configured))
        }
    }

    @Test func aHalfReadBoundaryIsLeftOutButTheCardStays() throws {
        let odd = Self.docker.replacingOccurrences(of: #""policy":"off""#, with: #""policy":"mostly""#)
        let card = try #require(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","command":"x",\#(odd)}"#)))
        #expect(card.runsOn == "docker")
        #expect(card.boundary == nil)
        // An unreadable path list is unknown, not "nothing mounted".
        let paths = Self.docker.replacingOccurrences(of: #"["/workspace"]"#, with: #"["/workspace",7]"#)
        #expect(ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r",\#(paths)}"#))?.boundary?.mountPaths == nil)
    }

    @Test func connectorEffectsDecode() {
        func effect(_ json: String) -> ApprovalEffect? {
            ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","effect":\#(json)}"#))?.effect
        }
        #expect(effect(#"{"action":"send","recipients":["a@example.com"],"account":"me@example.com","reversible":false,"unreadable":["attachments"]}"#)
            == ApprovalEffect(action: .send, recipients: ["a@example.com"], account: "me@example.com", reversible: false, unreadable: ["attachments"]))
        #expect(effect(#"{"action":"delete","recipients":[],"account":null,"reversible":null,"unreadable":[]}"#) == ApprovalEffect(action: .delete))
        #expect(effect(#"{"action":"explode","recipients":[]}"#) == nil)
        #expect(effect(#"{"action":"send","recipients":["a@example.com",7]}"#) == nil)
        // A reversed-text mark can't disguise an address.
        #expect(effect(#"{"action":"send","recipients":["a\u202eb"]}"#)?.recipients == [#"a\u{202e}b"#])
    }

    @Test func fileDiffsDecode() {
        func diff(_ json: String) -> ApprovalFileDiff? {
            ApprovalRequest(serverRequest: request(#"{"session_id":"s","request_id":"r","file_diff":\#(json)}"#))?.fileDiff
        }
        #expect(diff(#"{"path":"/p/AGENTS.md","diff":"@@ -1 +1 @@\n-a\n+b","partial":true}"#)
            == ApprovalFileDiff(path: "/p/AGENTS.md", diff: "@@ -1 +1 @@\n-a\n+b", isPartial: true))
        #expect(diff(#"{"path":"","diff":"+a"}"#) == nil)
        #expect(diff(#"{"path":"/p","diff":""}"#) == nil)
    }

    @Test func pausedCompletion() {
        #expect(GatewayEvent(type: "message.complete", sessionID: "s", payload: ["paused": true]).isPausedCompletion)
        #expect(!GatewayEvent(type: "message.complete", sessionID: "s", payload: ["status": "interrupted"]).isPausedCompletion)
    }
}
