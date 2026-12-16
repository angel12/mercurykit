import Foundation

/// Audio and video clips (Hermes v1.0.4+): `media.attach_bytes` stages a clip
/// on the session the way `image.attach_bytes` stages an image, and the next
/// `prompt.submit` takes it. The gateway decides per model whether the clip
/// reaches the model natively or as a path note.
public enum MediaKind: String, Sendable, Equatable, CaseIterable {
    case audio
    case video

    /// Extensions the gateway accepts, mirroring `AUDIO_EXTENSIONS` /
    /// `VIDEO_EXTENSIONS` in `agent/media_input.py`. The extension is what
    /// decides the kind on the server, so it decides it here too.
    public static let audioExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac", "ogg", "oga", "opus", "flac", "weba", "aiff", "aif", "amr",
    ]
    public static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "mpeg", "mpg", "3gp", "wmv", "flv", "webm",
    ]

    /// The clip kind a file name or path names by its extension, else nil.
    public init?(filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        if Self.audioExtensions.contains(ext) {
            self = .audio
        } else if Self.videoExtensions.contains(ext) {
            self = .video
        } else {
            return nil
        }
    }

    /// Server cap on one clip upload (`_MEDIA_ATTACH_BYTES_MAX_BYTES`), 64 MiB
    /// of decoded bytes.
    public static let maxUploadBytes = 64 * 1024 * 1024
}

/// Result of `media.attach_bytes`: where the gateway staged the clip.
public struct MediaAttachment: Sendable, Equatable {
    public var kind: MediaKind
    /// Gateway-side staging path, the `image.detach` key.
    public var path: String
    public var mime: String?
    /// How many attachments are now staged on the session (images and clips
    /// share one queue).
    public var count: Int?

    public init(kind: MediaKind, path: String, mime: String? = nil, count: Int? = nil) {
        self.kind = kind
        self.path = path
        self.mime = mime
        self.count = count
    }
}

extension MediaAttachment {
    /// The entry naming this clip in a submit's `attachments`. The gateway
    /// always reports a clip's type; the kind stands in if it ever doesn't.
    public var stagedUpload: StagedUpload {
        StagedUpload(path: path, mime: mime ?? "\(kind.rawValue)/\((path as NSString).pathExtension)")
    }
}

extension HermesConnection {
    /// `media.attach_bytes`: stage an audio file or video. `filename` must
    /// carry one of `MediaKind`'s extensions; the server refuses anything
    /// else. A backend before v1.0.4 answers -32601
    /// (`HermesError.isMethodNotFound`): fall back to `attachFile`. Payloads
    /// run to 64 MiB of bytes, hence the long timeout. Never log the payload.
    public func attachMediaBytes(
        sessionID: String, base64: String, filename: String
    ) async throws -> MediaAttachment {
        let result = try await request(
            "media.attach_bytes",
            params: [
                "session_id": .string(sessionID),
                "content_base64": .string(base64),
                "filename": .string(filename),
            ],
            timeout: 600)
        guard result["attached"]?.truthy == true,
            let path = result["path"]?.stringValue,
            let kind = result["kind"]?.stringValue.flatMap(MediaKind.init(rawValue:))
                ?? MediaKind(filename: path)
        else {
            throw HermesError.malformedResponse("media.attach_bytes did not confirm attachment")
        }
        return MediaAttachment(
            kind: kind, path: path, mime: result["mime"]?.stringValue,
            count: result["count"]?.intValue)
    }
}

extension HermesRESTClient {
    /// `GET /api/files/stream`: download a clip the server holds (a path a
    /// transcript row names) to `destination`, replacing anything there. The
    /// route is the one Desktop's player reads; it takes the session token
    /// header and has no size cap. A clip the server no longer has fails with
    /// `HermesError.httpError(status: 404, …)`.
    public func downloadMediaFile(
        path: String, profile: String?, to destination: URL, timeout: TimeInterval = 600
    ) async throws {
        var query = [URLQueryItem(name: "path", value: path)]
        if let profile, !profile.isEmpty {
            query.append(URLQueryItem(name: "profile", value: profile))
        }
        var request = URLRequest(url: endpoint.restURL("/api/files/stream", query: query))
        request.timeoutInterval = timeout
        let downloaded = try await performAuthenticatedDownload(request)
        let manager = FileManager.default
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        try manager.moveItem(at: downloaded, to: destination)
    }
}
