import Foundation
import Testing
@testable import MercuryKit

/// `X-Hermes-Login-Id` and `POST /auth/native/logout` (hermes v1.1.0+).
@Suite("Native logout", .serialized)
struct NativeLogoutTests {
    private static let tokens = #"{"access_token":"at","refresh_token":"rt"}"#

    private func endpoint(_ server: RoutedHTTPServer) throws -> ServerEndpoint {
        try ServerEndpoint.parse("http://127.0.0.1:\(server.port)").endpoint
    }

    private func session(loginID: String?) -> PasswordSession {
        PasswordSession(provider: "nous", username: "u", accessToken: "at", refreshToken: "rt", loginID: loginID)
    }

    @Test func signInKeepsTheLoginIDFromHeaderOrBody() async throws {
        let replies: [(RoutedHTTPServer.Response, String?)] = [
            (.init(200, Self.tokens, headers: ["X-Hermes-Login-Id": "native:1"]), "native:1"),
            (.init(200, #"{"access_token":"at","refresh_token":"rt","login_id":"native:2"}"#), "native:2"),
            (.init(200, Self.tokens), nil),
        ]
        for (reply, expected) in replies {
            let server = try await RoutedHTTPServer.start { _ in reply }
            defer { server.stop() }
            let signedIn = try await HermesAuthenticator.exchangeNativeCode(
                endpoint: try endpoint(server), code: "c", verifier: "v")
            #expect(signedIn.loginID == expected)
        }
    }

    @Test func refreshAdoptsTheLoginIDAndNeverDropsIt() async throws {
        for (headers, expected) in [(["X-Hermes-Login-Id": "native:new"], "native:new"), ([:], "native:old")] {
            let server = try await RoutedHTTPServer.start { _ in .init(200, Self.tokens, headers: headers) }
            defer { server.stop() }
            let authenticator = HermesAuthenticator(
                endpoint: try endpoint(server), credentials: .password(session(loginID: "native:old")))
            _ = try await authenticator.recoverFromUnauthorized(sentAccessToken: nil)
            guard case .password(let rotated)? = await authenticator.credentials else {
                Issue.record("no session")
                return
            }
            #expect(rotated.loginID == expected)
        }
    }

    @Test func logOutNamesTheLoginAndBothTokens() async throws {
        let server = try await RoutedHTTPServer.start { _ in .init(200, #"{"revoked":true}"#) }
        defer { server.stop() }
        #expect(try await HermesAuthenticator.logOut(endpoint: try endpoint(server), session: session(loginID: "native:1")))
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/auth/native/logout")
        #expect(try JSONDecoder().decode(JSONValue.self, from: request.body)
            == ["login_id": "native:1", "token": "rt", "access_token": "at"])
    }

    @Test func logOutWithoutALoginIDSendsNothing() async throws {
        let server = try await RoutedHTTPServer.start { _ in .init(200, #"{"revoked":true}"#) }
        defer { server.stop() }
        #expect(try await !HermesAuthenticator.logOut(endpoint: try endpoint(server), session: session(loginID: nil)))
        #expect(server.requests.isEmpty)
    }

    @Test func aSessionSavedBeforeLoginIDsStillDecodes() throws {
        let saved = #"{"provider":"nous","username":"u","accessToken":"at","refreshToken":"rt","expiresAt":0}"#
        #expect(try JSONDecoder().decode(PasswordSession.self, from: Data(saved.utf8)) == session(loginID: nil))
    }
}
