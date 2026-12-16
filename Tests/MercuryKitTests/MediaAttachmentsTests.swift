import Foundation
import Testing

@testable import MercuryKit

@Suite("Media attachments", .timeLimit(.minutes(1)))
struct MediaAttachmentsTests {
    private final class FrameBox: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [JSONValue] = []
        func record(_ frame: JSONValue) { lock.withLock { frames.append(frame) } }
        var last: JSONValue? { lock.withLock { frames.last } }
    }

    private func readyConnection(port: UInt16) async throws -> HermesConnection {
        let endpoint = try ServerEndpoint.parse("http://127.0.0.1:\(port)").endpoint
        let connection = HermesConnection(endpoint: endpoint, token: "test-token")
        await connection.start()
        for await update in await connection.updates() {
            if case .phase(.ready) = update { break }
        }
        return connection
    }

    private func client(port: UInt16) throws -> HermesRESTClient {
        HermesRESTClient(
            endpoint: try ServerEndpoint.parse("http://127.0.0.1:\(port)").endpoint,
            token: "tok")
    }

    @Test(arguments: [
        ("memo.M4A", MediaKind.audio), ("a/b/song.mp3", .audio), ("clip.mov", .video),
        ("x.webm", .video),
    ])
    func kindComesFromTheExtension(name: String, kind: MediaKind) {
        #expect(MediaKind(filename: name) == kind)
    }

    @Test func otherFilesAreNotClips() {
        #expect(MediaKind(filename: "notes.txt") == nil)
        #expect(MediaKind(filename: "photo.jpg") == nil)
        #expect(MediaKind(filename: "mp3") == nil)
    }

    @Test func attachMediaBytesSendsTheFrameAndParsesTheResult() async throws {
        let box = FrameBox()
        let server = try await LocalGatewayServer.start(onText: { text, server in
            guard let frame = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                let id = frame["id"]?.intValue
            else { return }
            box.record(frame)
            server.respond(
                id: id,
                result: #"""
                    {"attached": true, "kind": "video", "path": "/h/cache/images/clip_ab.mov",
                     "mime": "video/quicktime", "name": "clip_ab.mov", "count": 2,
                     "remainder": "", "text": "[User attached video: clip_ab.mov]", "bytes": 5}
                    """#)
        })
        defer { server.stop() }
        let connection = try await readyConnection(port: server.port)

        let clip = try await connection.attachMediaBytes(
            sessionID: "s1", base64: "aGVsbG8=", filename: "trip.mov")

        #expect(
            clip
                == MediaAttachment(
                    kind: .video, path: "/h/cache/images/clip_ab.mov", mime: "video/quicktime",
                    count: 2))
        #expect(clip.stagedUpload == StagedUpload(path: "/h/cache/images/clip_ab.mov", mime: "video/quicktime"))
        #expect(
            MediaAttachment(kind: .audio, path: "/h/clip_x.m4a").stagedUpload.mime == "audio/m4a")
        let frame = box.last
        #expect(frame?["method"]?.stringValue == "media.attach_bytes")
        #expect(frame?["params"]?["session_id"]?.stringValue == "s1")
        #expect(frame?["params"]?["content_base64"]?.stringValue == "aGVsbG8=")
        #expect(frame?["params"]?["filename"]?.stringValue == "trip.mov")
        await connection.stop()
    }

    @Test func attachMediaBytesThrowsWhenNotConfirmed() async throws {
        let server = try await LocalGatewayServer.start(onText: { text, server in
            guard let frame = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                let id = frame["id"]?.intValue
            else { return }
            server.respond(id: id, result: #"{"attached": false}"#)
        })
        defer { server.stop() }
        let connection = try await readyConnection(port: server.port)

        await #expect(throws: HermesError.self) {
            _ = try await connection.attachMediaBytes(
                sessionID: "s1", base64: "aGVsbG8=", filename: "a.wav")
        }
        await connection.stop()
    }

    @Test func mediaAttachIsProfileScoped() {
        #expect(HermesConnection.profileScopedMethods.contains("media.attach_bytes"))
    }

    @Test func downloadMediaFileWritesTheBodyWithTheTokenAndPath() async throws {
        let server = try await ScriptedHTTPServer.start { _ in
            ScriptedHTTPResponse(200, "RIFFclipbytes")
        }
        defer { server.stop() }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-test-\(UUID().uuidString)/clip.wav")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        try await client(port: server.port).downloadMediaFile(
            path: "/h/cache/a b.wav", profile: "work", to: destination)

        #expect(try String(contentsOf: destination, encoding: .utf8) == "RIFFclipbytes")
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path.hasPrefix("/api/files/stream?"))
        let items = URLComponents(string: request.path)?.queryItems ?? []
        #expect(items.first { $0.name == "path" }?.value == "/h/cache/a b.wav")
        #expect(items.first { $0.name == "profile" }?.value == "work")
        #expect(request.headers["x-hermes-session-token"] == "tok")
    }

    @Test func downloadMediaFileSurfacesAMissingClip() async throws {
        let server = try await ScriptedHTTPServer.start { _ in
            ScriptedHTTPResponse(404, #"{"detail": "Path not found"}"#)
        }
        defer { server.stop() }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-test-\(UUID().uuidString).wav")

        let client = try client(port: server.port)
        do {
            try await client.downloadMediaFile(path: "/gone.wav", profile: nil, to: destination)
            Issue.record("expected a 404")
        } catch HermesError.httpError(let status, let detail) {
            #expect(status == 404)
            #expect(detail == "Path not found")
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}
