import Foundation
import Security
import Testing

@testable import MercuryKit

@Suite("Push previews", .timeLimit(.minutes(1)))
struct PushPreviewTests {
    static let key = PushPreviewKey(encoded: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")!
    /// Sealed by mercury-push itself; tests/plugin/test_preview.py opens this exact ciphertext.
    static let vector = "AAECAwQFBgcICQoLPCClfraWq3TjHv7vk9NaHrL0qxaTFDIRWQmBpydLct8hPdyaj6Nn8RjAXcGq401LjSsJ_S6_zLQdrQhdfY-QmpVP5hy6vUMSPniIDYDifoRd_qxATBchHZjRvK0Wg87ouZk7isFj8m7saVvPirrzSXHcrVbUigMIUdylzg"

    private func payload(
        event: String = "11111111-2222-3333-4444-555555555555", kind: String = "approval", device: String? = "dev_1",
        enc: String? = "A256GCM", ciphertext: String? = vector
    ) throws -> PushPayload {
        var block: [String: Any] = ["v": 1, "kind": kind, "event_id": event, "profile": "default"]
        block["device_id"] = device
        block["enc"] = enc
        block["ciphertext"] = ciphertext
        return try #require(PushPayload(userInfo: ["mercury": block]))
    }

    private func approval(
        _ command: String, id: String = "r1", _ extra: [String: JSONValue] = [:]
    ) throws -> ApprovalRequest {
        try #require(ApprovalRequest(
            payload: .object(["command": .string(command), "request_id": .string(id)].merging(extra) { $1 }),
            sessionID: "s1"))
    }

    private func preview(_ command: String, complete: Bool = true, answerable: Bool = true, session: String? = "s1")
        -> PushApprovalPreview
    {
        PushApprovalPreview(
            sessionTitle: nil, sessionID: session, command: command, detail: "", isComplete: complete,
            isAnswerable: answerable)
    }

    @Test func opensWhatThePluginSealed() throws {
        let opened = try payload().preview(using: Self.key)
        #expect(opened == .approval(PushApprovalPreview(
            sessionTitle: nil, sessionID: "s1", command: "rm -rf build", detail: "Deletes files", isComplete: true,
            isAnswerable: true)))
    }

    @Test func aPreviewMovedToAnotherNotificationDoesNotOpen() throws {
        #expect(throws: PushPreviewError.notAuthentic) {
            try payload(event: "11111111-2222-3333-4444-555555555556").preview(using: Self.key)
        }
        #expect(throws: PushPreviewError.notAuthentic) { try payload(kind: "test").preview(using: Self.key) }
        #expect(throws: PushPreviewError.notAuthentic) { try payload(device: "dev_2").preview(using: Self.key) }
        #expect(throws: PushPreviewError.notAuthentic) { try payload().preview(using: PushPreviewKey()) }
        #expect(throws: PushPreviewError.notAuthentic) {
            try payload(ciphertext: "B" + Self.vector.dropFirst()).preview(using: Self.key)
        }
    }

    @Test func aNotificationWithoutAReadablePreviewSaysSo() throws {
        #expect(throws: PushPreviewError.notReadable) {
            try payload(enc: nil, ciphertext: nil).preview(using: Self.key)
        }
        #expect(throws: PushPreviewError.notReadable) { try payload(enc: "A512").preview(using: Self.key) }
        #expect(throws: PushPreviewError.notReadable) { try payload(device: nil).preview(using: Self.key) }
        #expect(throws: PushPreviewError.malformed) { try payload(ciphertext: "a b").preview(using: Self.key) }
        #expect(throws: PushPreviewError.malformed) { try payload(ciphertext: "AAEC").preview(using: Self.key) }
    }

    @Test func keysRoundTripAndNeverPrint() {
        let key = PushPreviewKey()
        #expect(PushPreviewKey(encoded: key.encoded) == key)
        #expect(key != PushPreviewKey())
        #expect(Self.key.id == "630dcd2966c43366")  // mercury-push's key_id for the same key
        #expect(!"\(key) \(String(reflecting: key))".contains(key.encoded))
        for bad in ["", "abc", Self.key.encoded + "=", String(Self.key.encoded.dropLast()) + "+"] {
            #expect(PushPreviewKey(encoded: bad) == nil)
        }
    }

    // MARK: Deciding from a notification

    @Test func onlyAWholeCommandHermesCanBeAnsweredAboutCanBeApproved() {
        #expect(preview("ls").canApprove)
        #expect(!preview("ls", complete: false).canApprove && preview("ls", complete: false).canDeny)
        #expect(!preview("ls", answerable: false).canDeny)
        #expect(!preview("ls", session: nil).canDeny)
        #expect(!preview("").canDeny)
    }

    @Test func theApprovalIsFoundByItsExactCommand() throws {
        let open = [try approval("ls -l", id: "a"), try approval(" ls\n", id: "b")]
        #expect(preview("ls").match(in: open)?.requestID == "b")
        #expect(preview("ls -").match(in: open) == nil)
        #expect(preview("").match(in: [try approval("")]) == nil)
        #expect(preview("rm caf\u{e9}").match(in: [try approval("rm cafe\u{301}")]) == nil)
        #expect(preview("ls").match(in: [try approval("ls", id: "a"), try approval("ls", id: "b")]) == nil)
    }

    @Test func aCutCommandMatchesOnlyWhenItIsUnambiguous() throws {
        let cut = preview("deploy pro…", complete: false)
        #expect(cut.match(in: [try approval("deploy prod now"), try approval("ls")])?.command == "deploy prod now")
        #expect(cut.match(in: [try approval("deploy prod"), try approval("deploy process")]) == nil)
        #expect(cut.match(in: [try approval("  deploy prod")]) != nil)
        // Incomplete only because its description was cut.
        #expect(preview("git push", complete: false).match(in: [try approval("git push --force")]) == nil)
    }

    @Test func anApprovalWithMoreToReadIsNotCoveredByItsPreview() throws {
        #expect(PushApprovalPreview.showsEverything(about: try approval("ls")))
        #expect(PushApprovalPreview.showsEverything(about: try approval("ls", ["runs_on": "docker"])))
        let more: [[String: JSONValue]] = [
            ["runs_on": "device"], ["kind": "spend"], ["kind": "schedule"], ["choices": ["deny"]],
            ["kind": "network", "host": "x.com"],
        ]
        for extra in more { #expect(!PushApprovalPreview.showsEverything(about: try approval("ls", extra))) }
    }

    // MARK: Open approvals of a resumed session

    private func handle(_ fields: [String: JSONValue]) throws -> SessionHandle {
        try #require(SessionHandle(result: .object(["session_id": "s1"].merging(fields) { $1 })))
    }

    @Test func openApprovalsAreReadFromEitherWireOnce() throws {
        let request: JSONValue = [
            "id": "srq-1", "method": "approval", "params": ["session_id": "s1", "request_id": "r1", "command": "ls"],
        ]
        let both = try handle([
            "open_requests": [request], "pending_approval": ["request_id": "r1", "command": "ls"],
        ])
        #expect(both.openApprovals.map(\.serverRequestID) == ["srq-1"])
        let legacy = try handle(["pending_approval": ["request_id": "r2", "command": "pwd"]])
        #expect(legacy.openApprovals.map(\.requestID) == ["r2"])
        let authority = try handle([
            "pending_approval": ["prompt_id": "p1", "command": "a"],
            "prompts": [
                ["kind": "approval", "prompt_id": "p1", "command": "a", "execution_generation": 4],
                ["kind": "clarify", "prompt_id": "p2"], ["kind": "approval", "prompt_id": "p3", "command": "b"],
            ],
        ])
        #expect(authority.openApprovals.map(\.requestID) == ["p1", "p3"])
        #expect(authority.openApprovals.first?.executionGeneration == 4)
        #expect(try handle([:]).openApprovals.isEmpty)
    }

    // MARK: Key store

    @Test func keysAreStoredPerDeviceInTheSharedGroup() throws {
        let keychain = InMemoryKeychain()
        let store = PushPreviewKeyStore(service: "svc", accessGroup: "TEAM.shared", calls: keychain.calls, read: keychain.read)
        #expect(try store.key(forDeviceID: "a") == nil)
        let (a, b) = (PushPreviewKey(), PushPreviewKey())
        try store.set(a, forDeviceID: "a")
        #expect(keychain.lastAddAttributes[kSecAttrAccessGroup as String] as? String == "TEAM.shared")
        #expect(keychain.lastAddAttributes[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        try store.set(b, forDeviceID: "b")
        #expect(try store.key(forDeviceID: "a") == a && store.key(forDeviceID: "b") == b)
        try store.removeAll(except: ["b"])
        #expect(try store.key(forDeviceID: "a") == nil && store.key(forDeviceID: "b") == b)
        try store.set(nil, forDeviceID: "b")
        #expect(keychain.storedValue(service: "svc", account: "mercury-push-previews") == nil)
    }

    @Test func anUnreadableKeychainIsNeverOverwritten() throws {
        let keychain = InMemoryKeychain()
        let store = PushPreviewKeyStore(service: "svc", accessGroup: nil, calls: keychain.calls, read: keychain.read)
        let key = PushPreviewKey()
        try store.set(key, forDeviceID: "a")
        keychain.failReads = errSecInteractionNotAllowed
        #expect(throws: PushPairingStoreError.self) { try store.set(PushPreviewKey(), forDeviceID: "b") }
        keychain.failReads = nil
        #expect(try store.key(forDeviceID: "a") == key)
    }

    // MARK: Plugin API

    private static func device(_ encryption: String) -> String {
        #"{"device_id":"dev_1","device_name":"iPhone","preferences":{},"active":true\#(encryption)}"#
    }

    private func client(_ server: RoutedHTTPServer) throws -> HermesRESTClient {
        HermesRESTClient(endpoint: try ServerEndpoint.parse("http://127.0.0.1:\(server.port)").endpoint, token: "tok")
    }

    @Test func theDeviceReportsItsPreviewKey() async throws {
        let rows = ["", #","encryption":null"#, #","encryption":{"cipher":"A256GCM","key_id":"ab"}"#,
            #","encryption":{"cipher":"NEW","key_id":"ab"}"#].map(Self.device).joined(separator: ",")
        let server = try await RoutedHTTPServer.start { _ in .init(200, "[\(rows)]") }
        defer { server.stop() }
        let devices = try await client(server).pushDevices(profile: nil)
        #expect(devices.map(\.previews) == [.unsupported, .off, .on(keyID: "ab"), .off])
    }

    @Test func settingAndClearingTheKeyPatchesOnlyThat() async throws {
        let server = try await RoutedHTTPServer.start { _ in .init(200, Self.device(#","encryption":null"#)) }
        defer { server.stop() }
        _ = try await client(server).updatePushPreviewKey(profile: "coder", deviceID: "dev_1", Self.key)
        _ = try await client(server).updatePushPreviewKey(profile: "coder", deviceID: "dev_1", nil)
        #expect(server.requests.map(\.method) == ["PATCH", "PATCH"])
        #expect(server.requests.map { String(decoding: $0.body, as: UTF8.self) } == [
            #"{"encryption_key":"\#(Self.key.encoded)"}"#, #"{"encryption_key":null}"#,
        ])
    }

    @Test func anOlderPluginIsReportedAsUnsupported() async throws {
        let server = try await RoutedHTTPServer.start { _ in .init(422, #"{"detail":[]}"#) }
        defer { server.stop() }
        await #expect(throws: PushDevicesError.featureUnsupported) {
            try await client(server).updatePushPreviewKey(profile: nil, deviceID: "dev_1", Self.key)
        }
    }
}
