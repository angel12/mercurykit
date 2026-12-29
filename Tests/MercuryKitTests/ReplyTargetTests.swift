import Foundation
import Testing

@testable import MercuryKit

/// `prompt.submit`'s `reply_to` (hermes v1.0.8). A backend that predates it
/// refuses the key before taking the prompt: 4000 naming the key on the legacy
/// wire, 4001 `invalid_params` on a session authority.
@Suite("quote replies")
struct ReplyTargetTests {
    private static let target = ReplyTarget(author: .assistant, text: "the earlier answer", messageID: "m1", rowID: 12)!

    private func connect(
        authority: Bool, refusal: String? = nil
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in
                server.sendEvent(type: "gateway.ready", payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                let submits = frame["method"]?.stringValue == "prompt.submit"
                let refused = submits && frame["params"]?["reply_to"] != nil ? refusal : nil
                let body = refused.map { #""error":\#($0)"# } ?? #""result":{"status":"streaming"}"#
                return #"{"jsonrpc":"2.0","id":\#(frame["id"]?.intValue ?? 0),\#(body)}"#
            })
        let endpoint = ServerEndpoint(baseURL: URL(string: "http://127.0.0.1:\(server.port)")!)
        let connection = HermesConnection(endpoint: endpoint, token: nil, adoptsSessionAuthority: true)
        await connection.start()
        #expect(await transportEventually { await connection.phase == .ready(isReconnect: false) })
        return (server, connection)
    }

    private func submits(_ server: TransportUnionLoopbackGatewayServer) -> [JSONValue] {
        server.receivedFrames
            .filter { $0["method"]?.stringValue == "prompt.submit" }
            .compactMap { $0["params"] }
    }

    @Test(arguments: [false, true])
    func aReplyNamesTheMessage(authority: Bool) async throws {
        let (server, connection) = try await connect(authority: authority)
        defer { server.stop() }
        let receipt = try await connection.submit(sessionID: "s", text: "why?", replyTo: Self.target)
        _ = try await connection.submit(sessionID: "s", text: "plain")

        let sent = submits(server)
        #expect(sent.count == 2)
        #expect(
            sent[0]["reply_to"]
                == ["author": "assistant", "excerpt": "the earlier answer", "message_id": "m1", "row_id": 12])
        #expect(sent[0]["text"]?.stringValue == "why?")
        #expect(!receipt.droppedReply)
        #expect(sent[1]["reply_to"] == nil)
        await connection.stop()
    }

    @Test(arguments: [
        (false, #"{"code":4000,"message":"invalid params for prompt.submit: reply_to: Extra inputs are not permitted"}"#),
        (true, #"{"code":4001,"message":"invalid_params","data":{"reason":"invalid_params"}}"#),
    ])
    func anOlderBackendGetsThePromptWithoutIt(authority: Bool, refusal: String) async throws {
        let (server, connection) = try await connect(authority: authority, refusal: refusal)
        defer { server.stop() }
        let receipt = try await connection.submit(sessionID: "s", text: "why?", replyTo: Self.target)

        let sent = submits(server)
        #expect(receipt.droppedReply)
        #expect(sent.count == 2)
        #expect(sent[1]["reply_to"] == nil)
        #expect(sent[1]["text"]?.stringValue == "why?")
        // One send: the authority must admit it once.
        #expect(sent[0]["submission_id"] == sent[1]["submission_id"])
        #expect((sent[0]["submission_id"] != nil) == authority)
        await connection.stop()
    }

    @Test(arguments: [
        #"{"code":4000,"message":"invalid params for prompt.submit: surface: Extra inputs are not permitted"}"#,
        #"{"code":4001,"message":"session not found"}"#,
        #"{"code":4009,"message":"session busy"}"#,
    ])
    func anotherRefusalIsNotRetried(_ refusal: String) async throws {
        let (server, connection) = try await connect(authority: false, refusal: refusal)
        defer { server.stop() }
        await #expect(throws: HermesError.self) {
            try await connection.submit(sessionID: "s", text: "why?", replyTo: Self.target)
        }
        #expect(submits(server).count == 1)
        await connection.stop()
    }

    @Test func theExcerptIsOneBoundedLine() throws {
        let target = try #require(ReplyTarget(author: .user, text: "  one\n\n two\tthree ", messageID: "m"))
        #expect(target.excerpt == "one two three")
        let long = try #require(ReplyTarget(author: .user, text: String(repeating: "a", count: 500), messageID: "m"))
        #expect(long.excerpt.count == 240)
        #expect(long.excerpt.hasSuffix("…"))
        #expect(ReplyTarget(author: .user, text: " \n", messageID: "m") == nil)
    }

    @Test func aStoredRowCarriesItsReply() throws {
        func row(_ role: String, _ reply: String) throws -> TranscriptMessage {
            let json = try JSONDecoder().decode(
                JSONValue.self,
                from: Data(#"{"id":5,"role":"\#(role)","content":"why?","display_metadata":{"reply_to":\#(reply)}}"#.utf8))
            return try #require(TranscriptMessage(json: json))
        }
        let stored = #"{"author":"assistant","excerpt":"db uses WAL","row_id":12}"#
        let reply = try #require(try row("user", stored).replyTo)
        #expect(reply.author == .assistant)
        #expect(reply.excerpt == "db uses WAL")
        #expect(reply.rowID == 12)
        #expect(try row("assistant", stored).replyTo == nil)
        for bad in [#"{"author":"system","excerpt":"x","row_id":1}"#, #"{"author":"user","excerpt":" ","row_id":1}"#,
            #"{"author":"user","excerpt":"x"}"#, "null"]
        {
            #expect(try row("user", bad).replyTo == nil)
        }
    }
}
