import Foundation
import Testing

@testable import MercuryKit

/// `inbox.list` / `inbox.read` (gateway/session_inbox.py): canonical-only, so
/// a legacy socket or a -32601 means "unavailable", never an error.
@Suite("inbox API")
struct InboxAPITests {
    private func connect(
        authority: Bool = true,
        reply: @escaping @Sendable (String, Int) -> String
    ) async throws -> (TransportUnionLoopbackGatewayServer, HermesConnection) {
        let server = try await TransportUnionLoopbackGatewayServer.start(
            onOpen: { server in
                server.sendEvent(
                    type: "gateway.ready",
                    payload: authority ? #"{"session_authority":true}"# : "{}")
            },
            onRequest: { frame in
                let method = frame["method"]?.stringValue ?? ""
                let id = frame["id"]?.intValue ?? 0
                let body = reply(method, 0)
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

    private func frames(_ server: TransportUnionLoopbackGatewayServer, _ method: String) -> [JSONValue] {
        server.receivedFrames.filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
    }

    @Test func listDecodesAndRoutesByProfile() async throws {
        let (server, connection) = try await connect { method, _ in
            method == "inbox.list" ? #"{"items":[{"session_id":"s1","job_id":"j1","job_name":"Daily","delivered_at":1765200000.5,"preview":"done","unread":true,"running":false}],"unread_count":1}"# : "{}"
        }
        defer { server.stop() }
        let page = try await connection.inboxList(profile: "work")
        #expect(page?.unreadCount == 1)
        #expect(page?.items.first?.jobName == "Daily")
        #expect(page?.items.first?.deliveredAt == Date(timeIntervalSince1970: 1765200000.5))
        #expect(frames(server, "inbox.list").last == ["limit": 200, "profile": "work"])
    }

    @Test func missingMethodMeansUnavailable() async throws {
        let (server, connection) = try await connect { _, _ in #"!{"code":-32601,"message":"Method not found"}"# }
        defer { server.stop() }
        #expect(try await connection.inboxList() == nil)
    }

    @Test func markReadSendsFlagAndReturnsUnread() async throws {
        let (server, connection) = try await connect { _, _ in #"{"session_id":"s1","unread":true}"# }
        defer { server.stop() }
        let unread = try await connection.markInboxRead(sessionID: "s1", read: false)
        #expect(unread == true)
        #expect(frames(server, "inbox.read").last == ["session_id": "s1", "read": false])
    }

    @Test func inboxNeedsTheAuthority() async throws {
        let (server, connection) = try await connect(authority: false) { _, _ in "{}" }
        defer { server.stop() }
        #expect(try await connection.inboxList() == nil)
        #expect(frames(server, "inbox.list").isEmpty)
    }
}
