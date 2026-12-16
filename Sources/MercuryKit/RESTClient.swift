import Foundation

/// HTTP client for the Hermes REST surface (`/api/*`).
///
/// Auth comes from the shared `HermesAuthenticator`: `X-Hermes-Session-Token`
/// in loopback token mode, `Authorization: Bearer` in gated password mode
/// (where a 401 triggers one token refresh + retry). The public `/api/health`
/// + `/api/status` skip auth. Endpoints that resolve provider config take
/// `?profile=<name>` — the audio endpoints must always get the conversation's
/// profile.
public struct HermesRESTClient: Sendable {
    public var endpoint: ServerEndpoint
    public let authenticator: HermesAuthenticator
    private let urlSession: URLSession

    /// `GET /api/profiles` walks skill trees and can take tens of seconds.
    public static let profilesTimeout: TimeInterval = 60

    /// `POST /api/audio/stt-lease` blocks until the local model is warm — a
    /// cold faster-whisper download + load can take minutes (upstream's
    /// desktop allows the same 180 s).
    public static let sttLeaseTimeout: TimeInterval = 180

    /// Relay audio timeouts scale with the payload, as upstream's desktop
    /// client does (`apps/desktop/src/api/system.ts`): a 180 s floor covers
    /// a cold local model load, a 600 s cap bounds a wedged request.
    static let audioMinTimeoutMs = 180_000
    static let audioMaxTimeoutMs = 600_000

    /// `POST /api/audio/transcribe` budget: 0.1 ms per data-URL char (~2 s
    /// per second of audio), clamped to the floor and cap.
    static func transcribeTimeout(dataURLLength: Int) -> TimeInterval {
        let estimatedMs = (max(dataURLLength, 0) + 9) / 10
        return clampedAudioTimeout(ms: estimatedMs)
    }

    /// `POST /api/audio/speak` budget: 35 ms per text char, clamped to the
    /// floor and cap.
    static func speakTimeout(textLength: Int) -> TimeInterval {
        clampedAudioTimeout(ms: max(textLength, 0) * 35)
    }

    private static func clampedAudioTimeout(ms: Int) -> TimeInterval {
        TimeInterval(min(audioMaxTimeoutMs, max(audioMinTimeoutMs, ms))) / 1000
    }

    public init(endpoint: ServerEndpoint, authenticator: HermesAuthenticator) {
        self.endpoint = endpoint
        self.authenticator = authenticator
        self.urlSession = URLSession(configuration: HermesHTTP.cookieFreeConfig())
    }

    public init(endpoint: ServerEndpoint, token: String?) {
        self.init(
            endpoint: endpoint,
            authenticator: HermesAuthenticator(
                endpoint: endpoint,
                credentials: token.map { .sessionToken($0) }))
    }

    // MARK: Public probes (no token)

    public func health() async throws {
        _ = try await get("/api/health", authenticated: false)
    }

    public func status() async throws -> ServerStatus {
        ServerStatus(raw: try await get("/api/status", authenticated: false))
    }

    /// Cheap authed GET used to validate a token before opening the socket.
    public func validateToken() async throws {
        _ = try await get("/api/profiles/active")
    }

    // MARK: Profiles

    public func profiles() async throws -> [ProfileInfo] {
        let json = try await get("/api/profiles", timeout: Self.profilesTimeout)
        return json["profiles"]?.arrayValue?.compactMap(ProfileInfo.init(json:)) ?? []
    }

    public func activeProfile() async throws -> String? {
        let json = try await get("/api/profiles/active")
        return json["active"]?.stringValue ?? json["current"]?.stringValue
    }

    // MARK: Sessions

    /// Cross-profile session list; rows are tagged with their owning profile.
    /// Pass `profile: "all"` for every profile.
    ///
    /// `excludeSources` drops whole session sources (`"cron"`, `"kanban"`, …)
    /// server-side, so they never take slots in the `limit` page. A backend
    /// that predates the filter ignores it and returns them anyway.
    public func profileSessions(
        profile: String, limit: Int = 50, offset: Int = 0, minMessages: Int? = nil,
        excludeSources: [String] = []
    ) async throws -> [SessionSummary] {
        var query = [
            URLQueryItem(name: "profile", value: profile),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        if let minMessages {
            query.append(URLQueryItem(name: "min_messages", value: String(minMessages)))
        }
        if !excludeSources.isEmpty {
            query.append(
                URLQueryItem(name: "exclude_sources", value: excludeSources.joined(separator: ",")))
        }
        let json = try await get("/api/profiles/sessions", query: query)
        return json["sessions"]?.arrayValue?.compactMap(SessionSummary.init(json:)) ?? []
    }

    public func sessions(limit: Int = 50, offset: Int = 0) async throws -> [SessionSummary] {
        let json = try await get(
            "/api/sessions",
            query: [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "offset", value: String(offset)),
            ])
        return json["sessions"]?.arrayValue?.compactMap(SessionSummary.init(json:)) ?? []
    }

    /// `GET /api/sessions/{id}/messages` — transcript hydration by **stored**
    /// id. Always paged server-side (≤500 rows). The latest-page default
    /// applies ONLY when `limit` is omitted; an explicit `limit` with no
    /// `order` anchors at the *oldest* rows. Chat views must pass
    /// `order: "latest"` explicitly and page older history with growing
    /// offsets (latest-relative, chronological within each page), or follow
    /// `TranscriptPage.nextCursor` via `beforeCursor` (latest order only; the
    /// offset is then omitted). Pass the
    /// session's owning `profile` so cross-profile rows resolve against the
    /// right state DB.
    public func sessionMessages(
        storedID: String,
        limit: Int? = nil,
        offset: Int = 0,
        order: String? = nil,
        beforeCursor: String? = nil,
        profile: String? = nil
    ) async throws -> TranscriptPage {
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        // The server 400s on `before_cursor` combined with offset > 0, so a
        // cursor replaces the offset rather than adding to it.
        if let beforeCursor {
            query.append(URLQueryItem(name: "before_cursor", value: beforeCursor))
        } else if offset > 0 {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if let order { query.append(URLQueryItem(name: "order", value: order)) }
        query.append(contentsOf: profileQuery(profile))
        let json = try await get(
            "/api/sessions/\(encodePathComponent(storedID))/messages", query: query)
        return TranscriptPage(json: json)
    }

    /// `PATCH /api/sessions/{id}` — rename (`title`), soft-hide (`archived`),
    /// or pin a **stored** session; works without resuming it. Empty title
    /// clears the custom name. The edit is fenced (see `mutateSession`).
    public func updateSession(
        storedID: String,
        title: String? = nil,
        archived: Bool? = nil,
        pinned: Bool? = nil,
        profile: String? = nil
    ) async throws {
        var body: [String: JSONValue] = [:]
        if let title { body["title"] = .string(title) }
        if let archived { body["archived"] = .bool(archived) }
        if let pinned { body["pinned"] = .bool(pinned) }
        if let profile, !profile.isEmpty { body["profile"] = .string(profile) }
        let path = "/api/sessions/\(encodePathComponent(storedID))"
        try await mutateSession(storedID: storedID, profile: profile) { identity in
            var fenced = body
            for (key, value) in identity?.fields ?? [] { fenced[key] = value }
            _ = try await send("PATCH", path, body: .object(fenced))
        }
    }

    /// `DELETE /api/sessions/{id}` — remove a stored session and its
    /// transcript files. A 409 `session_busy` means a live turn or
    /// compression still owns the row; it wasn't deleted. A session that is
    /// already gone counts as deleted. The delete is fenced (see
    /// `mutateSession`).
    public func deleteSession(storedID: String, profile: String? = nil) async throws {
        let path = "/api/sessions/\(encodePathComponent(storedID))"
        do {
            try await mutateSession(storedID: storedID, profile: profile) { identity in
                let query = profileQuery(profile) + (identity?.queryItems ?? [])
                _ = try await send("DELETE", path, query: query)
            }
        } catch HermesError.httpError(status: 404, detail: "not_found") {
            // The snapshot found no such row, or it vanished before the write.
        }
    }

    /// Identity a fenced session edit carries: a fresh `request_id` plus the
    /// revision (and generation) the client last saw.
    struct SessionMutationIdentity: Sendable {
        var requestID: String
        var expectedRevision: Int
        var expectedGeneration: Int?

        var fields: [(String, JSONValue)] {
            var fields: [(String, JSONValue)] = [
                ("request_id", .string(requestID)),
                ("expected_revision", .number(Double(expectedRevision))),
            ]
            if let expectedGeneration {
                fields.append(("expected_generation", .number(Double(expectedGeneration))))
            }
            return fields
        }

        var queryItems: [URLQueryItem] {
            var items = [
                URLQueryItem(name: "request_id", value: requestID),
                URLQueryItem(name: "expected_revision", value: String(expectedRevision)),
            ]
            if let expectedGeneration {
                items.append(
                    URLQueryItem(name: "expected_generation", value: String(expectedGeneration)))
            }
            return items
        }
    }

    /// Run one fenced session edit (hermes-agent `eb329d21ba`, v0.22.2+).
    /// Newer backends refuse an edit without `request_id` and
    /// `expected_revision` (409 `client_upgrade_required`), so read them from
    /// `GET /api/sessions/{id}/mutation-snapshot` first. A backend with no
    /// snapshot route predates fencing: `write` gets `nil` and sends the plain
    /// edit. A `revision_conflict` or `stale_generation` refusal means another
    /// writer got there first and nothing was written, so re-read and retry
    /// once with a new `request_id`. A row the snapshot can't find throws
    /// 404 `not_found`, as the write itself would.
    func mutateSession(
        storedID: String,
        profile: String?,
        write: (SessionMutationIdentity?) async throws -> Void
    ) async throws {
        var attempt = 0
        while true {
            let identity = try await sessionMutationIdentity(storedID: storedID, profile: profile)
            do {
                try await write(identity)
                return
            } catch HermesError.httpError(status: 409, let detail)
                where identity != nil && attempt == 0
                && (detail == "revision_conflict" || detail == "stale_generation")
            {
                attempt += 1
            }
        }
    }

    /// The fences for `storedID` from the mutation snapshot, or nil on a
    /// backend without the route. Also seeds `HermesConnection.branchSession`
    /// for a session this socket never opened.
    func sessionMutationIdentity(
        storedID: String, profile: String?
    ) async throws -> SessionMutationIdentity? {
        let snapshot: JSONValue
        do {
            snapshot = try await get(
                "/api/sessions/\(encodePathComponent(storedID))/mutation-snapshot",
                query: profileQuery(profile))
        } catch HermesError.httpError(status: 404, let detail?)
            where Self.isUnroutedPath(detail)
        {
            return nil
        }
        guard snapshot["exists"]?.boolValue == true else {
            throw HermesError.httpError(status: 404, detail: "not_found")
        }
        guard let revision = snapshot["runtime_revision"]?.intValue, revision >= 0 else {
            throw HermesError.malformedResponse("mutation-snapshot returned no runtime_revision")
        }
        let generation = snapshot["runtime_generation"]?.intValue
        return SessionMutationIdentity(
            requestID: UUID().uuidString.lowercased(),
            expectedRevision: revision,
            expectedGeneration: generation.flatMap { $0 >= 0 ? $0 : nil })
    }

    /// The dashboard's catch-all answer for a route this backend doesn't
    /// have, as opposed to a 404 from a route that exists.
    static func isUnroutedPath(_ detail: String) -> Bool {
        let lowered = detail.lowercased()
        return lowered.contains("no such api endpoint")
            || lowered.contains("endpoint is likely missing")
            || lowered.contains("web ui disabled")
    }

    /// Percent-encode a single path segment against the RFC 3986 unreserved
    /// set (ASCII only — `.urlPathAllowed` leaves `/ ; = : @ & + ,` raw, so a
    /// `/` in an id would splice extra path segments into the route). This is
    /// the only permitted source of `%` in a path handed to
    /// `ServerEndpoint.restURL`, whose `percentEncodedPath` takes it as-is.
    private func encodePathComponent(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: Self.unreservedCharacters) ?? raw
    }

    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    // MARK: Audio

    /// `POST /api/audio/transcribe` — an empty transcript is success
    /// (silence), not an error; callers must quietly re-listen.
    public func transcribe(
        audio: Data, mimeType: String, profile: String?
    ) async throws -> TranscriptionResult {
        let dataURL = "data:\(mimeType);base64,\(audio.base64EncodedString())"
        let body: JSONValue = [
            "data_url": .string(dataURL),
            "mime_type": .string(mimeType),
        ]
        let json = try await post(
            "/api/audio/transcribe",
            query: profileQuery(profile),
            body: body,
            timeout: Self.transcribeTimeout(dataURLLength: dataURL.count))
        return TranscriptionResult(
            transcript: json["transcript"]?.stringValue ?? "",
            provider: json["provider"]?.stringValue)
    }

    /// `POST /api/audio/speak` — whole-clip TTS fallback for providers with
    /// no chunked API.
    public func speak(text: String, profile: String?) async throws -> SpokenClip {
        let json = try await post(
            "/api/audio/speak",
            query: profileQuery(profile),
            body: ["text": .string(text)],
            timeout: Self.speakTimeout(textLength: text.count))
        guard let dataURL = json["data_url"]?.stringValue else {
            throw HermesError.malformedResponse("speak returned no data_url")
        }
        return SpokenClip(dataURL: dataURL, mimeType: json["mime_type"]?.stringValue)
    }

    /// ws(s) URL for the streaming TTS socket (`/api/audio/speak-stream`).
    /// Build one per dial — gated mode embeds a fresh single-use ticket.
    public func speakStreamURL(profile: String?) async throws -> URL {
        var query = try await authenticator.webSocketAuthQuery()
        if let profile, !profile.isEmpty {
            query.append(URLQueryItem(name: "profile", value: profile))
        }
        return endpoint.webSocketURL("/api/audio/speak-stream", query: query)
    }

    /// ws(s) URL for live transcription (`/api/audio/transcribe-stream`,
    /// upstream 00adf69d92). Build one per dial — gated mode embeds a fresh
    /// single-use ticket. Offered only when `VoiceClientConfig.sttStreaming`.
    public func transcribeStreamURL(profile: String?) async throws -> URL {
        var query = try await authenticator.webSocketAuthQuery()
        if let profile, !profile.isEmpty {
            query.append(URLQueryItem(name: "profile", value: profile))
        }
        return endpoint.webSocketURL("/api/audio/transcribe-stream", query: query)
    }

    /// `POST /api/audio/tts-lease {lease, active}` — acquire (`active:
    /// true`) or release the named surface's claim on the server-side TTS
    /// model, so the backend can warm it up and unload it once no surface
    /// holds a lease. Best-effort: it never gates speech, so every failure is
    /// swallowed (404 from a backend without the route, a transport error,
    /// any non-2xx, an auth refresh failure). `name` should be unique per
    /// surface and conversation; a lease is not re-acquired after a backend
    /// restart unless the caller does it.
    public func ttsLease(name: String, active: Bool, profile: String? = nil) async {
        do {
            _ = try await post(
                "/api/audio/tts-lease",
                query: profileQuery(profile),
                body: ["lease": .string(name), "active": .bool(active)])
        } catch {
            // Warm-up bookkeeping, not a precondition for speech.
        }
    }

    /// `POST /api/audio/stt-lease {lease, active}` — warm (or release) the
    /// backend's local STT model for the named surface. Acquire blocks until
    /// the model is loaded, hence `sttLeaseTimeout`. Best-effort: transcription
    /// works without a lease (it just pays any cold load inside its own
    /// size-scaled timeout), so every HTTP/transport failure — including
    /// 404/405 from a backend that predates the route — is swallowed.
    public func sttLease(name: String, active: Bool, profile: String? = nil) async {
        do {
            _ = try await post(
                "/api/audio/stt-lease",
                query: profileQuery(profile),
                body: ["lease": .string(name), "active": .bool(active)],
                timeout: Self.sttLeaseTimeout)
        } catch {
            // Warm-up bookkeeping, not a precondition for transcription.
        }
    }

    // MARK: Plumbing

    /// Fetch memory-only direct voice configuration for the selected profile.
    public func voiceConfig(profile: String?) async throws -> VoiceClientConfig {
        let json = try await get("/api/audio/voice-config", query: profileQuery(profile))
        return VoiceClientConfig(json: json)
    }

    private func profileQuery(_ profile: String?) -> [URLQueryItem] {
        guard let profile, !profile.isEmpty else { return [] }
        return [URLQueryItem(name: "profile", value: profile)]
    }

    private func get(
        _ path: String,
        query: [URLQueryItem] = [],
        authenticated: Bool = true,
        timeout: TimeInterval = 30
    ) async throws -> JSONValue {
        var request = URLRequest(url: endpoint.restURL(path, query: query))
        request.timeoutInterval = timeout
        if authenticated {
            return try await performAuthenticated(request)
        }
        return try await perform(request)
    }

    private func post(
        _ path: String,
        query: [URLQueryItem] = [],
        body: JSONValue,
        timeout: TimeInterval = 30
    ) async throws -> JSONValue {
        try await send("POST", path, query: query, body: body, timeout: timeout)
    }

    private func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: JSONValue? = nil,
        timeout: TimeInterval = 30
    ) async throws -> JSONValue {
        var request = URLRequest(url: endpoint.restURL(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return try await performAuthenticated(request)
    }

    /// Attach the current auth headers and perform. In password mode a 401
    /// means the access token lapsed — refresh once and retry with the
    /// rotated token; a second 401 (or a dead refresh token) surfaces.
    private func performAuthenticated(_ request: URLRequest) async throws -> JSONValue {
        var attempt = request
        var headers = await authenticator.authHeaders()
        for (key, value) in headers {
            attempt.setValue(value, forHTTPHeaderField: key)
        }
        do {
            return try await perform(attempt)
        } catch HermesError.unauthorized {
            let sentToken = headers["Authorization"].map {
                String($0.dropFirst("Bearer ".count))
            }
            guard try await authenticator.recoverFromUnauthorized(sentAccessToken: sentToken)
            else { throw HermesError.unauthorized }

            var retry = request
            headers = await authenticator.authHeaders()
            for (key, value) in headers {
                retry.setValue(value, forHTTPHeaderField: key)
            }
            return try await perform(retry)
        }
    }

    /// Like `performAuthenticated`, but returns the status and parsed JSON for EVERY status,
    /// so callers can map their own error bodies (Mercury Push plugin routes use
    /// `{"error": code}`). A 401 still refreshes once; a second 401 throws `.unauthorized`.
    func performAuthenticatedRaw(_ request: URLRequest) async throws -> (status: Int, json: JSONValue?) {
        func attempt(_ base: URLRequest) async throws -> (HTTPURLResponse, Data, [String: String]) {
            var authed = base
            let headers = await authenticator.authHeaders()
            for (key, value) in headers { authed.setValue(value, forHTTPHeaderField: key) }
            let (response, data) = try await HermesHTTP.load(authed, on: urlSession)
            return (response, data, headers)
        }
        var (response, data, headers) = try await attempt(request)
        if response.statusCode == 401 {
            let sentToken = headers["Authorization"].map { String($0.dropFirst("Bearer ".count)) }
            guard try await authenticator.recoverFromUnauthorized(sentAccessToken: sentToken) else {
                throw HermesError.unauthorized
            }
            (response, data, headers) = try await attempt(request)
            if response.statusCode == 401 { throw HermesError.unauthorized }
        }
        let json = data.isEmpty ? nil : try? JSONDecoder().decode(JSONValue.self, from: data)
        return (response.statusCode, json)
    }

    /// Download a non-JSON body to a temporary file the caller must move or
    /// delete. Same auth rules as `performAuthenticated`: one 401 refresh and
    /// retry. A non-2xx status throws `.httpError` with the server's detail.
    func performAuthenticatedDownload(_ request: URLRequest) async throws -> URL {
        func attempt() async throws -> (URL, HTTPURLResponse, [String: String]) {
            var authed = request
            let headers = await authenticator.authHeaders()
            for (key, value) in headers { authed.setValue(value, forHTTPHeaderField: key) }
            let (file, response) = try await urlSession.download(for: authed)
            guard let http = response as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: file)
                throw HermesError.malformedResponse("not an HTTP response")
            }
            // The system deletes `file` when this call returns: claim it.
            let kept = FileManager.default.temporaryDirectory
                .appendingPathComponent("mercurykit-download-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: file, to: kept)
            return (kept, http, headers)
        }
        var (file, response, headers) = try await attempt()
        if response.statusCode == 401 {
            try? FileManager.default.removeItem(at: file)
            let sentToken = headers["Authorization"].map { String($0.dropFirst("Bearer ".count)) }
            guard try await authenticator.recoverFromUnauthorized(sentAccessToken: sentToken) else {
                throw HermesError.unauthorized
            }
            (file, response, headers) = try await attempt()
        }
        switch response.statusCode {
        case 200..<300:
            return file
        case 401:
            try? FileManager.default.removeItem(at: file)
            throw HermesError.unauthorized
        default:
            let data = (try? Data(contentsOf: file)) ?? Data()
            try? FileManager.default.removeItem(at: file)
            let detail =
                HTTPErrorDetail.restJSONDetail(data)
                ?? HTTPErrorDetail.displayed(String(decoding: data.prefix(4096), as: UTF8.self))
            throw HermesError.httpError(status: response.statusCode, detail: detail)
        }
    }

    private func perform(_ request: URLRequest) async throws -> JSONValue {
        try await HermesHTTP.performJSON(request, on: urlSession)
    }
}
