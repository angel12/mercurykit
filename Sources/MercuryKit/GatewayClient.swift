import Foundation
import os

/// Injectable transport used by the connection supervisor.
public protocol GatewayDialing: Actor {
    var state: GatewayClient.State { get }
    var replayEpoch: String? { get }
    var sessionAuthority: Bool { get }
    var resumedHandshake: Bool { get }
    func setBackendCountsDeclines(_ counts: Bool)
    var closeCause: GatewayClient.CloseCause { get }
    func connect(timeout: TimeInterval) async throws
    func request(_ method: String, params: JSONValue?, timeout: TimeInterval) async throws -> JSONValue
    func events() -> AsyncStream<GatewayEvent>
    func close(reason: String?)
}

// Older injected dialers may omit replay metadata; absent typed information
// must never turn a reason string into an authentication decision.
public extension GatewayDialing {
    var replayEpoch: String? { nil }
    var sessionAuthority: Bool { false }
    var resumedHandshake: Bool { false }
    var closeCause: GatewayClient.CloseCause { .other }
    func setBackendCountsDeclines(_ counts: Bool) {}
}


/// The socket surface `GatewayClient` drives. `URLSessionWebSocketTask` is the
/// only production conformer; tests script one so a reply, a close, a write
/// completion and a caller's cancellation can be ordered against each other
/// exactly instead of hoped for.
protocol GatewaySocket: AnyObject, Sendable {
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    /// The HTTP response to the upgrade handshake, when there was one. A
    /// server that refuses the upgrade answers 401/403 here and no WebSocket
    /// close code is ever produced, so this is the only signal that
    /// distinguishes a refusal from a dropped dial (see `closeOutcome`).
    var upgradeResponse: HTTPURLResponse? { get }
    func resume()
    func receiveFrame() async throws -> URLSessionWebSocketTask.Message
    func sendText(_ text: String, completion: @escaping @Sendable (Error?) -> Void)
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: GatewaySocket {
    func receiveFrame() async throws -> Message { try await receive() }

    var upgradeResponse: HTTPURLResponse? { response as? HTTPURLResponse }

    func sendText(_ text: String, completion: @escaping @Sendable (Error?) -> Void) {
        send(.string(text), completionHandler: completion)
    }
}

/// One live JSON-RPC 2.0 connection to `/api/ws`.
///
/// Single-connection lifetime: dial once, use until it drops, then discard.
/// Reconnection (with a fresh instance) is `HermesConnection`'s job.
///
/// Keepalive expectation: the server disables WS pings on loopback binds and
/// a busy agent turn can legitimately go minutes without a frame — quiet is
/// NOT dead here, so no read timeout is applied.
public actor GatewayClient: GatewayDialing {
    private static let logger = Logger(subsystem: "MercuryKit", category: "GatewayClient")

    public enum State: Sendable, Equatable {
        case idle
        case connecting
        case ready
        case closed(reason: String?)
    }

    /// Why the socket closed, for callers that must react differently. Two
    /// cases are terminal, for different reasons:
    ///
    /// - `unauthorized` (WS 4401 / HTTP 401 on the upgrade): the server
    ///   rejected these credentials, so redialing with them can only fail
    ///   the same way — fresh credentials are the fix.
    /// - `forbidden` (WS 4403 / HTTP 403 on the upgrade): the server refused
    ///   this client's access. The credentials are not the problem, so a
    ///   re-login fixes nothing; every redial is refused identically.
    /// - `other`: transport failure or an ordinary close — retryable.
    public enum CloseCause: Sendable, Equatable {
        case unauthorized
        case forbidden
        case frameTooLarge
        case other
    }

    private let endpoint: ServerEndpoint
    private let authenticator: HermesAuthenticator
    private let urlSession: URLSession
    private let makeSocket: @Sendable (URL) -> any GatewaySocket
    /// Which server→client requests this app answers (contract ≥ 7).
    public nonisolated let serverRequestPolicy: ServerRequestPolicy
    private var task: (any GatewaySocket)?
    private var receiveLoop: Task<Void, Never>?

    private var nextRequestID = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var subscribers: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]

    public private(set) var state: State = .idle
    public private(set) var closeCause: CloseCause = .other
    /// `replay_epoch` from this socket's `gateway.ready` (nil on old backends).
    public private(set) var replayEpoch: String?
    /// This socket's `gateway.ready` said `session_authority: true` (v0.23+):
    /// it landed on the gateway's own listener, whose session verbs speak the
    /// canonical `hermes-gateway-v1` wire (`AuthorityWire`). Always false
    /// against standalone `hermes serve`.
    public private(set) var sessionAuthority = false
    /// This socket's `gateway.ready` said `resumed_handshake: true` (hermes
    /// v1.0): it serves `client.hello`, the post-upgrade handshake folded
    /// into one round trip (`tui_gateway/contracts/canonical_hello.py`).
    public private(set) var resumedHandshake = false

    /// This socket's backend counts a 4404 as one client abstaining rather
    /// than as the answer (`client.capabilities` → `declines_not_shown`,
    /// upstream e33f1a0faf). Only then is a window-owned bridge declined.
    public private(set) var backendCountsDeclines = false

    /// Desktop GUI bridges answered only by a window showing the session.
    /// Neither Mercury app has such a window.
    static let windowOwnedMethods: Set<String> = [
        "preview.read", "preview.act", "terminal.read", "window.read", "tour",
    ]
    /// `tui_gateway/server_requests.py::NOT_SHOWN_CODE`.
    static let notShownCode = 4404

    public func setBackendCountsDeclines(_ counts: Bool) {
        backendCountsDeclines = counts
    }
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []

    /// Request-lifecycle probes for tests: whatever ends a request — reply,
    /// error, close, timeout, caller cancellation — must leave behind neither
    /// a suspended continuation nor a running timeout timer.
    var pendingRequestCount: Int { pending.count }
    private(set) var liveRequestTimeouts = 0

    /// Backend contract version reported in gateway payloads (session.info's
    /// `desktop_contract`); the app warns when older than what it was built
    /// against. Frozen at 6, the reconciliation baseline, so an app still
    /// comparing against it sees no change; each app now states its own
    /// minimum with `DesktopContractRequirement`.
    @available(*, deprecated, message: "Supply your app's minimum with DesktopContractRequirement (.promptEvents is 6, .serverRequests is 7).")
    public static let builtAgainstDesktopContract = 6
    public static let maximumInboundMessageSize = 8 * 1024 * 1024

    public init(
        endpoint: ServerEndpoint, authenticator: HermesAuthenticator,
        serverRequestPolicy: ServerRequestPolicy = .disabled
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        // Long agent turns stall frames for minutes; never let URLSession
        // kill the socket for resource-timeout reasons under us.
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7 * 24 * 3600
        let session = URLSession(configuration: config)

        self.init(
            endpoint: endpoint, authenticator: authenticator, urlSession: session,
            serverRequestPolicy: serverRequestPolicy
        ) { url in
            let task = session.webSocketTask(with: url)
            // Bound gateway snapshots; bulk history travels over REST.
            task.maximumMessageSize = Self.maximumInboundMessageSize
            return task
        }
    }

    /// Socket-injecting initializer (tests). Everything else — connect,
    /// receive loop, request bookkeeping — is the production path.
    init(
        endpoint: ServerEndpoint,
        authenticator: HermesAuthenticator,
        urlSession: URLSession = URLSession(configuration: .ephemeral),
        serverRequestPolicy: ServerRequestPolicy = .disabled,
        makeSocket: @escaping @Sendable (URL) -> any GatewaySocket
    ) {
        self.endpoint = endpoint
        self.authenticator = authenticator
        self.urlSession = urlSession
        self.serverRequestPolicy = serverRequestPolicy
        self.makeSocket = makeSocket
    }

    public init(
        endpoint: ServerEndpoint, token: String?,
        serverRequestPolicy: ServerRequestPolicy = .disabled
    ) {
        self.init(
            endpoint: endpoint,
            authenticator: HermesAuthenticator(
                endpoint: endpoint,
                credentials: token.map { .sessionToken($0) }),
            serverRequestPolicy: serverRequestPolicy)
    }

    deinit {
        urlSession.invalidateAndCancel()
    }

    // MARK: Connect

    /// Dial and wait for the server's `gateway.ready` event (sent immediately
    /// after accept; no client hello is required).
    public func connect(timeout: TimeInterval = 10) async throws {
        guard state == .idle else { return }
        state = .connecting

        // The auth query is minted per dial: gated mode uses a single-use
        // 30s `?ticket=`, so the URL from a previous attempt is never valid.
        let query: [URLQueryItem]
        do {
            query = try await authenticator.webSocketAuthQuery()
        } catch {
            if case HermesError.httpError(status: 403, detail: _) = error {
                // Password-mode ticket minting (including its refresh) can
                // refuse access before a socket exists. Carry that known
                // refusal to the supervisor, just like an upgrade 403. The
                // authenticator has already bounded and redacted the detail.
                close(reason: (error as? HermesError)?.errorDescription, cause: .forbidden)
            } else {
                state = .idle
            }
            throw error
        }
        let url = endpoint.webSocketURL("/api/ws", query: query)

        let task = makeSocket(url)
        self.task = task
        task.resume()

        receiveLoop = Task { await self.runReceiveLoop(task) }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeout))
            self.failReady(with: HermesError.timeout("gateway.ready"))
        }
        defer { timeoutTask.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            switch state {
            case .ready: cont.resume()
            case .closed(let reason):
                cont.resume(throwing: HermesError.connectionClosed(reason))
            default: readyWaiters.append(cont)
            }
        }
    }

    private func failReady(with error: Error) {
        guard state == .connecting else { return }
        close(reason: (error as? HermesError)?.errorDescription ?? "\(error)")
    }

    // MARK: Requests

    /// Send a JSON-RPC request and await its response.
    ///
    /// Cancellation is local and immediate: a cancelled caller stops waiting
    /// with `CancellationError` and its continuation is dropped, rather than
    /// staying suspended until a reply, a close, or the timeout — which for
    /// `prompt.submit` is 1,800 seconds. Two things it deliberately does NOT
    /// do:
    ///
    /// - It never interrupts the backend. A frame already handed to the
    ///   socket cannot be unsent, so the turn it started keeps running;
    ///   whoever wants it stopped must say so with `session.interrupt`.
    /// - It never closes the socket. Other requests and the event stream
    ///   share it.
    ///
    /// A request whose cancellation is seen *before* the frame reaches the
    /// socket is never sent at all — the actor step that registers the
    /// continuation and hands the text to the socket is the linearization
    /// point, and cancellation observed before it wins.
    public func request(
        _ method: String,
        params: JSONValue? = nil,
        timeout: TimeInterval = 60
    ) async throws -> JSONValue {
        // Before anything else: an abandoned call must not reach the wire.
        // A `prompt.submit` nobody is waiting for still starts a turn.
        try Task.checkCancellation()
        guard state == .ready, let task else { throw HermesError.notConnected }

        nextRequestID += 1
        let id = nextRequestID

        var frame: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "id": .number(Double(id)),
            "method": .string(method),
        ]
        if let params { frame["params"] = params }
        let data = try JSONEncoder().encode(JSONValue.object(frame))
        guard let text = String(data: data, encoding: .utf8) else {
            throw HermesError.malformedResponse("could not encode request")
        }

        liveRequestTimeouts += 1
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeout))
            self.timeOutRequest(id: id, method: method)
        }
        defer {
            timeoutTask.cancel()
            liveRequestTimeouts -= 1
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                // This closure runs synchronously on the actor as part of the
                // calling task, so registering the continuation and handing
                // the frame to the socket are one indivisible step, and
                // `Task.isCancelled` here is this caller's own flag.
                if Task.isCancelled {
                    // Cancelled while this call waited its turn on the actor
                    // (or during the hop into the handler above): nothing has
                    // been sent yet, so nothing needs unsending.
                    cont.resume(throwing: CancellationError())
                    return
                }
                if case .closed(let reason) = state {
                    // The socket went away while we hopped; answer exactly as
                    // close()'s sweep would have, instead of registering a
                    // continuation nobody will ever resume.
                    cont.resume(throwing: HermesError.connectionClosed(reason))
                    return
                }
                pending[id] = cont
                task.sendText(text) { [weak self] error in
                    guard let error else { return }
                    Task { await self?.writeFailed(error) }
                }
            }
        } onCancel: {
            // The handler cannot touch actor state directly; it hops. If a
            // reply, a close or the timeout got there first the entry is
            // already gone and this is a no-op — whoever removes the
            // continuation is the one that resumes it, exactly once.
            Task { await self.cancelRequest(id: id) }
        }
    }

    /// Cancellation seen after the request registered: forget it and release
    /// the caller. The frame stays sent — see `request(_:params:timeout:)`.
    private func cancelRequest(id: Int) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: CancellationError())
        }
    }

    private func timeOutRequest(id: Int, method: String) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: HermesError.timeout(method))
        }
    }

    /// How long a failed write waits for the receive loop to close the
    /// client before closing it itself.
    static let writeFailureGrace: Duration = .seconds(1)

    /// A failed write ends a `URLSessionWebSocketTask` (`NSURLSession.h:647`):
    /// the receive fails with it, and the receive loop's close classifies the
    /// cause from the close code (4401, 4403…) and settles every request,
    /// this one included. So the write's own failure settles nothing. It
    /// used to fail just this request, but URLSession reports the write and
    /// the receive on its own queues and the write can land first: its caller
    /// then saw an error while `state` still read `.ready`, and the
    /// supervisor published a dead socket ready and reset its dial budget.
    /// The receive loop normally closes at once; if it hasn't within
    /// `writeFailureGrace`, close here so no caller waits out its timeout.
    private func writeFailed(_ error: Error) {
        guard task != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.writeFailureGrace)
            await self?.closeAfterWriteFailure(error)
        }
    }

    private func closeAfterWriteFailure(_ error: Error) {
        guard let task else { return }  // the receive loop already closed
        let outcome = Self.closeOutcome(
            closeCode: task.closeCode, upgradeStatus: task.upgradeResponse?.statusCode, error: error)
        close(reason: outcome.reason, cause: outcome.cause)
    }

    // MARK: Events

    /// Subscribe to server-push events. The stream finishes when the
    /// connection closes — a finished stream is the disconnect signal.
    public func events() -> AsyncStream<GatewayEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            if case .closed = state {
                continuation.finish()
                return
            }
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    // MARK: Close

    public func close(reason: String? = nil) {
        close(reason: reason, cause: .other)
    }

    public func close(reason: String? = nil, cause: CloseCause) {
        if case .closed = state { return }
        state = .closed(reason: reason)
        closeCause = cause

        receiveLoop?.cancel()
        receiveLoop = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil

        let closeError = HermesError.connectionClosed(reason)
        for cont in pending.values { cont.resume(throwing: closeError) }
        pending.removeAll()
        for cont in readyWaiters { cont.resume(throwing: closeError) }
        readyWaiters.removeAll()
        for sub in subscribers.values { sub.finish() }
        subscribers.removeAll()
    }

    // MARK: Receive loop

    private func runReceiveLoop(_ task: any GatewaySocket) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receiveFrame()
                guard !Task.isCancelled else { return }
                if case .closed = state { return }
                let byteCount: Int
                switch message {
                case .string(let text): byteCount = text.utf8.count
                case .data(let data): byteCount = data.count
                @unknown default: byteCount = 0
                }
                if byteCount > Self.maximumInboundMessageSize {
                    close(reason: "frame exceeded the 8MB inbound message bound", cause: .frameTooLarge)
                    return
                }
                switch message {
                case .string(let text):
                    handleFrame(text)
                case .data:
                    break  // /api/ws is text-only; ignore stray binary frames
                @unknown default:
                    break
                }
            } catch {
                let outcome = Self.closeOutcome(
                    closeCode: task.closeCode,
                    upgradeStatus: task.upgradeResponse?.statusCode,
                    error: error)
                close(reason: outcome.reason, cause: outcome.cause)
                return
            }
        }
    }

    /// Close code + upgrade status → user-facing reason and the cause the
    /// supervisor branches on. Pure so it can be tested without standing up
    /// a server; `GatewayRefusalTests` pins the inputs to what Apple's
    /// transport actually reports.
    ///
    /// A refused upgrade never reaches WebSocket close codes: the server
    /// answers the HTTP handshake with 401 (credentials) or 403 (access) and
    /// URLSession surfaces `.invalid` plus a generic "bad response", so the
    /// handshake response's status is the only signal. A dial that died
    /// before any response carries neither, and stays retryable — guessing
    /// would strand the app on a transient failure.
    static func closeOutcome(
        closeCode: URLSessionWebSocketTask.CloseCode,
        upgradeStatus: Int?,
        error: Error
    ) -> (reason: String, cause: CloseCause) {
        let refusedUpgrade = closeCode == .invalid ? upgradeStatus : nil
        if closeCode.rawValue == 4401 || refusedUpgrade == 401 {
            return ("unauthorized (4401) — the server rejected the credentials", .unauthorized)
        }
        if closeCode.rawValue == 4403 || refusedUpgrade == 403 {
            return (
                "refused (4403) — the server refused this connection; dial it by exactly the address it bound to, or check its access rules",
                .forbidden
            )
        }
        if closeCode == .messageTooBig
            || ((error as NSError).domain == NSPOSIXErrorDomain
                && (error as NSError).code == Int(EMSGSIZE)) {
            return ("frame exceeded the 8MB inbound message bound", .frameTooLarge)
        }
        // The relay's own close codes. The server's close-frame reason string
        // isn't visible here (callers pass only the code), so the text is fixed.
        if closeCode.rawValue == 4513 {
            return ("the server's gateway isn't running (4513) — start it with `hermes gateway`, or set dashboard.sessions: legacy", .other)
        }
        if closeCode.rawValue == 4514 {
            return ("Lost the connection between the server and its gateway (4514)", .other)
        }
        if closeCode == .invalid {
            // No close frame and no refusal — a transport error (unreachable,
            // reset, TLS, a handshake that died before any response).
            return (error.localizedDescription, .other)
        }
        return ("socket closed (code \(closeCode.rawValue))", .other)
    }

    private func handleFrame(_ text: String) {
        guard let data = text.data(using: .utf8),
            let frame = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return }

        // Only frames with method == "event" and params.type are events; a
        // frame with another method and a string id is a server request;
        // everything else is a response.
        if frame["method"]?.stringValue == "event",
            let params = frame["params"], let event = GatewayEvent(eventParams: params)
        {
            if event.type == GatewayEvent.Kind.gatewayReady {
                // Seq numbering identity for the WS replay contract; a later
                // mismatch on session.events.since means the backend restarted.
                replayEpoch = event.payload["replay_epoch"]?.stringValue
                sessionAuthority = event.payload["session_authority"]?.boolValue == true
                resumedHandshake = event.payload["resumed_handshake"]?.boolValue == true
                if state == .connecting {
                    state = .ready
                    for cont in readyWaiters { cont.resume() }
                    readyWaiters.removeAll()
                }
            }
            for sub in subscribers.values { sub.yield(event) }
            return
        }

        if let request = ServerRequest(frame: frame) {
            routeServerRequest(request)
            return
        }

        guard let id = frame["id"]?.intValue, let cont = pending.removeValue(forKey: id) else {
            return
        }
        if let error = frame["error"] {
            cont.resume(
                throwing: HermesError.rpcError(
                    code: error["code"]?.intValue ?? -1,
                    message: error["message"]?.stringValue ?? "unknown error",
                    data: error["data"]))
        } else {
            cont.resume(returning: frame["result"] ?? .null)
        }
    }

    // MARK: Server requests

    /// See `ServerRequestPolicy` for the three outcomes. Runs inline in the
    /// receive loop, so a routed request is yielded in wire order with the
    /// events around it.
    private func routeServerRequest(_ request: ServerRequest) {
        // Disabled: ignored, exactly as a contract-6 client always did (the
        // frame used to fall through to the integer-id response lookup).
        guard serverRequestPolicy.isEnabled else { return }
        if serverRequestPolicy.answerableMethods.contains(request.method) {
            guard request.isDisplayable else {
                // Routed but impossible to show: refuse at once so the agent
                // gets a skip/decline instead of waiting out its deadline.
                replyError(
                    to: request, code: -32602,
                    message: "\(request.method) request could not be decoded by this client")
                return
            }
            let event = GatewayEvent(serverRequest: request)
            for sub in subscribers.values { sub.yield(event) }
            return
        }
        // Not answerable by this app. The one deliberate exception to "only
        // `.refuse` replies" is this decline: a 4404 is counted as
        // abstaining, not as the answer, so it cannot settle the request
        // for another client.
        if backendCountsDeclines, Self.windowOwnedMethods.contains(request.method) {
            // A window-owned bridge against a backend that counts declines:
            // abstain at once. The request stays open for a desktop window
            // showing the session and settles with a refusal only once every
            // attached client declined, so the agent is told now instead of
            // after its deadline.
            replyError(
                to: request, code: Self.notShownCode,
                message: "This client has no window that shows this session.")
            return
        }
        // Any response settles the request for every attached client, so
        // only `.refuse` (an app that is sure it is alone) replies; see
        // `ServerRequestPolicy.Unanswerable`.
        switch serverRequestPolicy.unanswerable {
        case .leaveForOtherClients:
            Self.logger.debug(
                "left server request \(request.method, privacy: .public) for another client")
        case .refuse:
            replyError(
                to: request, code: HermesError.RPCCode.methodNotFound,
                message: "\(request.method) is not handled by this client")
        }
    }

    /// A JSON-RPC error response to a server request. It has no `method`
    /// member: upstream reads only method-less frames as responses
    /// (`server_requests.is_response_frame`).
    private func replyError(to request: ServerRequest, code: Int, message: String) {
        guard state == .ready, let task else { return }
        let frame: JSONValue = .object([
            "jsonrpc": "2.0",
            "id": .string(request.id),
            "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ])
        guard let data = try? JSONEncoder().encode(frame),
            let text = String(data: data, encoding: .utf8)
        else { return }
        let method = request.method
        Self.logger.info("refused server request \(method, privacy: .public) (\(code))")
        task.sendText(text) { error in
            guard error != nil else { return }
            // The socket is going away; its close tells the agent the same.
            Self.logger.debug("refusal for \(method, privacy: .public) was not written")
        }
    }
}
