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

    @Test func pausedCompletion() {
        #expect(GatewayEvent(type: "message.complete", sessionID: "s", payload: ["paused": true]).isPausedCompletion)
        #expect(!GatewayEvent(type: "message.complete", sessionID: "s", payload: ["status": "interrupted"]).isPausedCompletion)
    }
}
