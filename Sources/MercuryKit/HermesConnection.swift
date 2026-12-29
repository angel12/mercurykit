import Foundation
import os

/// Product-owned retry behavior; only one stop rule applies at a time.
public struct ReconnectPolicy: Sendable, Equatable {
    public enum StopRule: Sendable, Equatable {
        case failureWindow(TimeInterval)
        case failedHandshakeLimit(Int)
    }
    public let stopRule: StopRule
    public let restartOnPoke: Bool
    public init(stopRule: StopRule, restartOnPoke: Bool) {
        self.stopRule = stopRule
        self.restartOnPoke = restartOnPoke
    }
    public static let chat = Self(stopRule: .failureWindow(120), restartOnPoke: true)
    public static let voice = Self(stopRule: .failedHandshakeLimit(10), restartOnPoke: false)
}


/// Owns the lifecycle of a server connection: dial, stay connected, reconnect
/// with full-jitter exponential backoff, and republish gateway events across
/// socket generations as one stable stream.
///
/// Consumers watch `updates`; a `.phase(.ready(isReconnect: true))` element is
/// the cue to re-`session.resume` by **stored** id (runtime ids are recycled
/// across backend restarts).
public actor HermesConnection {
    private static let logger = Logger(subsystem: "MercuryKit", category: "HermesConnection")
    /// How long a new socket waits for the `client.capabilities` reply
    /// before it is reported ready anyway.
    static let capabilitiesTimeout: TimeInterval = 5

    public enum Phase: Sendable, Equatable {
        case disconnected(reason: String?)
        case connecting(attempt: Int)
        case ready(isReconnect: Bool)
        case stopped
        /// The caller-selected retry budget is exhausted. Explicit start
        /// begins a fresh cycle; poke restarts only if the policy allows it.
        case unreachable(reason: String?)
        /// Password-mode refresh token is dead; redialing is pointless. The
        /// supervisor has stopped — the app must prompt for a fresh sign-in.
        case authExpired
        /// The server refused this client's access (WS 4403, or 403 on the
        /// HTTP upgrade). Terminal like `authExpired`, but *not* an auth
        /// story: the credentials were never in question, so a re-login
        /// fixes nothing and every redial is refused identically. The
        /// supervisor has stopped; the app shows `reason` and leaves the
        /// next move to the user.
        case refused(reason: String?)
    }

    public enum Update: Sendable {
        case phase(Phase)
        case event(GatewayEvent)
    }

    public nonisolated let endpoint: ServerEndpoint
    public nonisolated let authenticator: HermesAuthenticator
    public nonisolated let rest: HermesRESTClient

    public private(set) var phase: Phase = .stopped
    /// This app's contract-7 switch (see `ServerRequestPolicy`).
    public nonisolated let serverRequestPolicy: ServerRequestPolicy
    /// Whether this connection speaks the v0.23 session-authority wire when a
    /// socket's `gateway.ready` says `session_authority: true`. Off by
    /// default, so every frame stays what 0.6.1 sent. With it on, the calls
    /// the authority shapes differently are translated (session lifecycle,
    /// prompt responses, `session.mutate` controls, generation-fenced
    /// interrupt / steer / redirect, the shared queue); `request.answer` and
    /// `session.events.since` are served unchanged. Mercury Chat and Mercury
    /// Voice's engine host both turn it on. A socket whose `gateway.ready`
    /// lacks the flag stays on the legacy wire either way.
    public nonisolated let adoptsSessionAuthority: Bool
    /// Declared to the backend after every socket's handshake as its own
    /// `client.capabilities {client}` call (see `ClientIdentity`). Nil sends
    /// nothing.
    public nonisolated let clientIdentity: ClientIdentity?
    /// The server→client request methods the backend said it may send, from
    /// the current socket's `client.capabilities` reply. Nil while not
    /// ready, when the policy is disabled, or when the advertisement failed
    /// (a contract-6 backend answers -32601; a timeout or transport error is
    /// logged). On a contract ≥ 7 backend a nil here while ready means
    /// prompts on this socket may be auto-skipped server-side.
    public private(set) var serverRequestMethods: Set<String>?
    private var gateway: (any GatewayDialing)?
    private var supervisor: Task<Void, Never>?
    private var supervisorLifetime: UUID?
    private var everConnected = false
    /// `prompt.submit` may carry `voice_turn` until this backend rejects it
    /// (see `submitPrompt`); re-armed on every new gateway connection, since
    /// the backend may have been upgraded in between.
    var sendsVoiceTurn = true
    /// The current socket landed on a v0.23 session authority (its
    /// `gateway.ready` said so); session calls then go out in the canonical
    /// shapes (`AuthorityWire`). Re-read on every new gateway connection.
    var speaksSessionAuthority = false
    /// Session authority: this socket's `subscription_id` per session, from
    /// create/resume, which `session.detach` must name. Subscriptions die
    /// with the socket, so this is cleared on every new connection.
    var authoritySubscriptions: [String: String] = [:]
    /// Session authority: the newest `execution_generation` seen per session
    /// (create/resume/submit results and event frames), which
    /// `session.interrupt` is fenced by.
    var executionGenerations: [String: Int] = [:]
    /// Sessions whose owner has reported a `queue_held` key: it understands
    /// `hold_queue` on `session.interrupt`. Reset per socket.
    var queueHoldSessions: Set<String> = []
    /// Session authority: the newest `revision` seen per session (snapshots,
    /// `session.info`, `session.updated` and mutate receipts), which
    /// `session.mutate` must present as `expected_revision`. Turns bump it
    /// without a `session.updated`, so `session.info` is the main source.
    var sessionRevisions: [String: Int] = [:]
    /// The profile each session was opened in (create/resume), by runtime
    /// id. A shared multi-profile authority socket (the Webapp listener)
    /// routes a frame to a sibling profile only when its params name
    /// `profile`; without it the launch profile's authority answers and
    /// refuses another profile's session with 4001 `permission_denied`.
    /// `request` stamps it (see `profileScopedMethods`). Unlike the maps
    /// above it survives reconnects: a session's profile never changes.
    var sessionProfiles: [String: String] = [:]
    /// `branchSession` calls in flight, by `(sessionID, throughRowID)`. An
    /// overlapping call for the same branch point awaits the first instead
    /// of committing a second branch (`mutateSession`'s revision-conflict
    /// retry would otherwise turn the overlap into a duplicate chat).
    var branchesInFlight: [BranchPoint: Task<BranchResult, any Error>] = [:]
    /// Rewinds whose reply was lost, by session (`rewindTurns`). They outlive
    /// the socket: the server may have committed them.
    var unansweredRewinds: [SessionKey: UnansweredRewind] = [:]
    /// Sessions with a `rewindTurns` running.
    var rewinding: Set<String> = []
    /// The newest event `seq` seen per session (by the session id events
    /// carry), the cursors `client.hello` asks the backend to replay from.
    /// Survives reconnects; dropped when the session is closed or the
    /// backend answers `not_found` for it.
    var replayWatermarks: [String: Int] = [:]
    /// The canonical session epoch each watermark counts in (frames'
    /// `replay_epoch`), by session. Sent with the cursor (`client.hello`
    /// `session_epochs`, `session.events.since` `replay_epoch`): a canonical
    /// authority refuses to replay a cursor without it. Absent for legacy
    /// sessions, which count in the `gateway.ready` process epoch.
    var replaySessionEpochs: [String: String] = [:]
    /// When each watermark last advanced (a monotonic tick), so a hello
    /// sends the newest `ClientHelloLimits.maxSessions` cursors.
    private var replayWatermarkTicks: [String: Int] = [:]
    private var replayWatermarkClock = 0
    /// This socket's `client.hello` replay windows, by session: the
    /// `session.events.since` answer for `lastSeen`, served once by
    /// `sessionEventsSince` in place of the RPC. Cleared per socket.
    var helloReplays: [String: (lastSeen: Int, batch: EventReplayBatch)] = [:]
    private var reconnectPoke: CheckedContinuation<Void, Never>?
    private var backoffTimer: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<Update>.Continuation] = [:]

    /// Internal scheduling seam. Nil in shipping initializers; tests delay
    /// existing suspension boundaries without replacing gateway behavior.
    enum SupervisorCheckpoint: Sendable {
        case connected, connectFailed, eventsSubscribed, capabilitiesAnswered, eventReceived, eventsEnded
        case closeCauseRead, closeReasonRead, finished
    }
    private let supervisorCheckpoint: (@Sendable (SupervisorCheckpoint) async -> Void)?
    /// Tests hold retries until an explicit poke; shipping keeps full jitter.
    private let backoffDelay: TimeInterval?

    private let reconnectPolicy: ReconnectPolicy
    private let now: @Sendable () -> TimeInterval
    private let sleeper: @Sendable (TimeInterval) async -> Void
    private let makeClient: @Sendable (ServerEndpoint, HermesAuthenticator) -> any GatewayDialing

    /// `serverRequestPolicy` is the contract-7 switch: `.disabled` (the
    /// default) keeps contract-6 behaviour exactly; any other policy
    /// advertises `client.capabilities` on every socket and routes the
    /// requests it names (see `ServerRequestPolicy`). `adoptsSessionAuthority`
    /// opts into the v0.23 session-authority wire (see its property doc).
    public init(endpoint: ServerEndpoint, authenticator: HermesAuthenticator,
                reconnectPolicy: ReconnectPolicy = .chat,
                serverRequestPolicy: ServerRequestPolicy = .disabled,
                adoptsSessionAuthority: Bool = false,
                clientIdentity: ClientIdentity? = nil) {
        self.init(endpoint: endpoint, authenticator: authenticator,
                  reconnectPolicy: reconnectPolicy, serverRequestPolicy: serverRequestPolicy,
                  adoptsSessionAuthority: adoptsSessionAuthority,
                  clientIdentity: clientIdentity,
                  supervisorCheckpoint: nil)
    }

    /// `makeClient` defaults to a `GatewayClient` built with
    /// `serverRequestPolicy`; an injected dialer does its own routing.
    init(endpoint: ServerEndpoint, authenticator: HermesAuthenticator,
         reconnectPolicy: ReconnectPolicy = .chat,
         serverRequestPolicy: ServerRequestPolicy = .disabled,
         adoptsSessionAuthority: Bool = false,
         clientIdentity: ClientIdentity? = nil,
         supervisorCheckpoint: (@Sendable (SupervisorCheckpoint) async -> Void)?,
         backoffDelay: TimeInterval? = nil,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         sleeper: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
         makeClient: (@Sendable (ServerEndpoint, HermesAuthenticator) -> any GatewayDialing)? = nil) {
        self.supervisorCheckpoint = supervisorCheckpoint
        self.backoffDelay = backoffDelay
        self.reconnectPolicy = reconnectPolicy
        self.serverRequestPolicy = serverRequestPolicy
        self.adoptsSessionAuthority = adoptsSessionAuthority
        self.clientIdentity = clientIdentity
        self.now = now
        self.sleeper = sleeper
        self.makeClient = makeClient ?? {
            GatewayClient(endpoint: $0, authenticator: $1, serverRequestPolicy: serverRequestPolicy)
        }
        self.endpoint = endpoint
        self.authenticator = authenticator
        self.rest = HermesRESTClient(endpoint: endpoint, authenticator: authenticator)
    }

    // Preserve Chat's clock/dialer injection surface.
    init(endpoint: ServerEndpoint, authenticator: HermesAuthenticator,
         giveUpAfter: TimeInterval,
         now: @escaping @Sendable () -> TimeInterval,
         sleeper: @escaping @Sendable (TimeInterval) async -> Void,
         makeClient: @escaping @Sendable (ServerEndpoint, HermesAuthenticator) -> any GatewayDialing) {
        self.init(endpoint: endpoint, authenticator: authenticator,
                  reconnectPolicy: .init(stopRule: .failureWindow(giveUpAfter), restartOnPoke: true),
                  supervisorCheckpoint: nil, now: now, sleeper: sleeper, makeClient: makeClient)
    }

    public init(endpoint: ServerEndpoint, token: String?, reconnectPolicy: ReconnectPolicy = .chat,
                serverRequestPolicy: ServerRequestPolicy = .disabled,
                adoptsSessionAuthority: Bool = false,
                clientIdentity: ClientIdentity? = nil) {
        self.init(endpoint: endpoint,
                  authenticator: HermesAuthenticator(endpoint: endpoint,
                      credentials: token.map { .sessionToken($0) }),
                  reconnectPolicy: reconnectPolicy,
                  serverRequestPolicy: serverRequestPolicy,
                  adoptsSessionAuthority: adoptsSessionAuthority,
                  clientIdentity: clientIdentity)
    }

    // MARK: Subscriptions

    public func updates() -> AsyncStream<Update> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(.phase(phase))
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    private func publish(_ update: Update) {
        if case .phase(let phase) = update { self.phase = phase }
        for sub in subscribers.values { sub.yield(update) }
    }

    // MARK: Lifecycle

    public func start() {
        guard supervisor == nil else { return }
        let lifetime = UUID()
        supervisorLifetime = lifetime
        supervisor = Task {
            await runSupervisor(lifetime: lifetime)
            if let supervisorCheckpoint { await supervisorCheckpoint(.finished) }
        }
    }

    public func stop() {
        supervisorLifetime = nil
        supervisor?.cancel()
        supervisor = nil
        backoffTimer?.cancel()
        backoffTimer = nil
        reconnectPoke?.resume()
        reconnectPoke = nil
        let gateway = gateway
        self.gateway = nil
        serverRequestMethods = nil
        Task { await gateway?.close(reason: "stopped") }
        publish(.phase(.stopped))
    }

    /// Skip the current backoff delay — call on app-foreground or
    /// network-path change.
    public func pokeReconnect() {
        if case .unreachable = phase, supervisor == nil, reconnectPolicy.restartOnPoke {
            start()
            return
        }
        backoffTimer?.cancel()
        backoffTimer = nil
        reconnectPoke?.resume()
        reconnectPoke = nil
    }

    // MARK: RPC passthrough

    public func request(
        _ method: String, params: JSONValue? = nil, timeout: TimeInterval = 60
    ) async throws -> JSONValue {
        // A caller that already gave up gets its own answer: reporting the
        // socket's state instead would blame the server for a local decision
        // (and, while ready, would still put the frame on the wire).
        try Task.checkCancellation()
        guard let gateway, case .ready = phase else { throw HermesError.notConnected }
        let params = speaksSessionAuthority ? stampingProfile(method, params) : params
        let result = try await gateway.request(method, params: params, timeout: timeout)
        if method == "prompt.submit", let sessionID = params?["session_id"]?.stringValue {
            // The chat moved on: the next rewind is a new one, not a repeat.
            unansweredRewinds[SessionKey(sessionID, profile: params?["profile"]?.stringValue)] = nil
        }
        return result
    }

    /// Session-scoped methods that may carry `profile` on a session
    /// authority, from hermes v0.23 (`gateway/session_controls.py`):
    /// - `_PROFILE_IMPLICIT`: the authority strips `profile` before the
    ///   closed canonical contract check, so it is safe even where the
    ///   contract itself doesn't declare it (`prompt.cancel`, `session.mutate`…).
    /// - Canonical contracts that declare `profile`.
    /// - Non-canonical handlers checked against legacy contracts that
    ///   declare `profile`.
    ///
    /// Everything else keeps its params as given. `request.answer` and bare
    /// server-request responses name no session; the authority resolves those
    /// across sibling profiles itself. `clarify.lock` names none either but
    /// is NOT resolved across siblings, so `lockClarifyAnswer` stamps it
    /// from the session its caller names.
    static let profileScopedMethods: Set<String> = [
        // _PROFILE_IMPLICIT verbs that name a session
        "session.info", "session.resume", "session.detach", "prompt.submit", "prompt.receipt",
        "prompt.cancel", "prompt.resolve_unknown", "prompt.steer_queued", "prompt.replace_queued",
        "prompt.resume_queue",
        "session.interrupt", "session.events.since", "session.mutate", "session.stats",
        "session.account_usage",
        "approval.respond", "clarify.respond",
        // canonical contracts declaring profile
        "session.steer", "session.redirect", "config.set", "config.get", "image.attach_bytes",
        "media.attach_bytes",
        "session.export", "shell.exec", "command.observe", "rollback.session_diff", "inbox.read",
        "rollback.list", "rollback.diff", "rollback.restore",
        "session.worktrees",
        "subagent.list", "subagent.tail", "subagent.steer", "subagent.interrupt",
        // non-canonical, legacy contract declares profile
        "slash.exec", "command.dispatch", "complete.slash", "commands.catalog", "prompt.btw",
        "file.attach", "model.options",
        // ProfileParams; names its session as `owner.session_id` (contract 8)
        "connection.respond",
        // tui_gateway live_session verbs (Task 1 probe, VERIFICATION.md)
        "process.list", "process.kill", "process.stop",
    ]

    /// `params` with the session's remembered `profile` added, when `method`
    /// is profile-scoped, names a session opened in a profile, and doesn't
    /// already name one. Otherwise unchanged.
    func stampingProfile(_ method: String, _ params: JSONValue?) -> JSONValue? {
        guard Self.profileScopedMethods.contains(method),
            case .object(var object)? = params, object["profile"] == nil,
            let sessionID = object["session_id"]?.stringValue
                ?? object["owner"]?["session_id"]?.stringValue,
            let profile = sessionProfiles[sessionID]
        else { return params }
        object["profile"] = .string(profile)
        return .object(object)
    }

    /// Remember (or, for nil / empty, forget) the profile `sessionID` was
    /// opened in.
    func noteSessionProfile(_ profile: String?, for sessionID: String) {
        sessionProfiles[sessionID] = profile.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `replay_epoch` from the current socket's `gateway.ready`; nil while
    /// disconnected or against a backend without the replay contract.
    public var replayEpoch: String? {
        get async {
            let lifetime = supervisorLifetime
            let epoch = await gateway?.replayEpoch
            guard supervisorLifetime == lifetime, case .ready = phase else { return nil }
            return epoch
        }
    }

    /// Probe a seemingly-ready connection with `gateway.ping`. The app has no
    /// read timeout (quiet sockets during a busy turn are healthy), so a
    /// half-open socket — carrier NAT dropped us, the Mac slept — looks
    /// exactly like a long turn until a write fails. A failed/timed-out ping
    /// closes the socket so the supervisor redials immediately instead of
    /// waiting for the next RPC to hang. No-op when not ready (the supervisor
    /// is already redialing). A backend without the method still answers
    /// (method-not-found error), which proves liveness — only transport
    /// failures and timeouts count as dead.
    public func verifyConnection(timeout: TimeInterval = 5) async {
        guard case .ready = phase, let gateway else { return }
        do {
            _ = try await gateway.request("gateway.ping", params: nil, timeout: timeout)
        } catch is CancellationError {
            // The probe was abandoned locally; that is no evidence about the
            // socket, and dropping a healthy one would cost a reconnect.
            return
        } catch let error as HermesError {
            if case .rpcError = error { return }  // server answered — alive
            await gateway.close(reason: "heartbeat probe failed")
        } catch {
            await gateway.close(reason: "heartbeat probe failed")
        }
    }

    /// Keep the newest generation per session; frames and results can
    /// arrive out of order relative to each other.
    func noteExecutionGeneration(_ generation: Int, for sessionID: String) {
        executionGenerations[sessionID] = max(executionGenerations[sessionID] ?? generation, generation)
    }

    /// Monotonic like generations: a replayed older `session.info` never
    /// rewinds the revision a mutation must present.
    func noteRevision(_ revision: Int, for sessionID: String) {
        sessionRevisions[sessionID] = max(sessionRevisions[sessionID] ?? revision, revision)
    }

    /// Whether the current socket speaks the session-authority wire: it
    /// landed on a v0.23+ gateway listener and this connection adopts it. The
    /// shared queue (`QueuedPrompt`, `cancelQueued`, …) exists only then.
    public var isSessionAuthority: Bool { speaksSessionAuthority }

    /// Whether the session's owner reported `queue_held`, so Stop may send
    /// `hold_queue` (never sent to an owner that hasn't advertised it).
    public func supportsQueueHold(sessionID: String) -> Bool { queueHoldSessions.contains(sessionID) }

    // MARK: Supervisor

    private func ownsSupervisor(_ lifetime: UUID) -> Bool {
        supervisorLifetime == lifetime && !Task.isCancelled
    }

    private func runSupervisor(lifetime: UUID) async {
        var attempt = 0
        var failedDials = 0
        var failingSince: TimeInterval?
        while ownsSupervisor(lifetime) {
            publish(.phase(.connecting(attempt: attempt)))

            let client = makeClient(endpoint, authenticator)
            do {
                try await client.connect(timeout: 10)
                if let supervisorCheckpoint { await supervisorCheckpoint(.connected) }
            } catch {
                // Read the cause and reason before close() — close() is a
                // no-op once the socket already closed itself, but what it
                // recorded is what distinguishes a rejected credential from
                // a refused client from a dropped network.
                let cause = await client.closeCause
                let closeReason = await closeReason(of: client)
                await client.close(reason: nil)
                if let supervisorCheckpoint { await supervisorCheckpoint(.connectFailed) }
                guard ownsSupervisor(lifetime) else { return }  // stop() published .stopped
                if cause == .unauthorized {
                    // The handshake was refused with 4401, or 401 on the
                    // upgrade itself (a dead token can be rejected either
                    // mid-flight or on the next dial, depending on when the
                    // backend restarted). Terminal either way.
                    publish(.phase(.authExpired))
                    supervisor = nil
                    return
                }
                if cause == .forbidden {
                    // 4403, or 403 on the upgrade: an access refusal, not a
                    // credential failure. Stop with the explanation instead
                    // of redialing a "no" that will not change, and without
                    // asking for credentials the server never objected to.
                    publish(.phase(.refused(reason: closeReason)))
                    supervisor = nil
                    return
                }
                if case HermesError.sessionExpired = error {
                    // The refresh token is dead — every redial would fail the
                    // same way. Stop; the user must sign in again.
                    publish(.phase(.authExpired))
                    supervisor = nil
                    return
                }
                let reason = (error as? HermesError)?.errorDescription ?? error.localizedDescription
                failedDials += 1
                if giveUp(failingSince: &failingSince, failedDials: failedDials, reason: reason) { return }
                publish(.phase(.disconnected(reason: reason)))
                attempt += 1
                await backoff(attempt: attempt, lifetime: lifetime)
                continue
            }

            // Read before the ownership check below (connect() returned on
            // gateway.ready, so it is final). Reading it beside
            // `gateway = client` would add a suspension between the last
            // ownership check and publishing ready, where a stop() could be
            // followed by a stale `.ready` and writes onto a newer lifetime.
            let authority = await client.sessionAuthority

            // stop() during the handshake only sees the published `gateway`
            // (still nil here) — the local client must be closed explicitly
            // or its socket and receive loop outlive the connection.
            if !ownsSupervisor(lifetime) {
                await client.close(reason: "stopped")
                return
            }

            let events: AsyncStream<GatewayEvent>
            if serverRequestPolicy.isEnabled {
                // Contract ≥ 7: a socket that never advertises gets every
                // prompt cancelled server-side (hermes-agent f9d178f78e), and
                // the advertisement is forgotten on disconnect, so each new
                // socket sends it before anyone is told it is ready — the app
                // answers ready with session.resume, and a late advertisement
                // would race that session's first prompt. Subscribe first:
                // GatewayClient does not buffer for a subscriber that is not
                // registered yet, and the server may push while we wait.
                events = await client.events()
                if let supervisorCheckpoint { await supervisorCheckpoint(.eventsSubscribed) }
                let methods = await handshake(
                    on: client, speaksAuthority: adoptsSessionAuthority && authority, lifetime: lifetime)
                if let supervisorCheckpoint { await supervisorCheckpoint(.capabilitiesAnswered) }
                if !ownsSupervisor(lifetime) {
                    await client.close(reason: "stopped")
                    return
                }
                if await client.state != .ready {
                    // The socket died during the handshake: never report it
                    // ready. It counts as a failed dial, so a server that
                    // keeps dropping here still reaches the give-up rule
                    // (mercury-voice #126 reset the counters first and could
                    // retry forever).
                    let cause = await client.closeCause
                    let reason = await closeReason(of: client)
                    await client.close(reason: nil)
                    guard ownsSupervisor(lifetime) else { return }
                    if cause == .unauthorized {
                        publish(.phase(.authExpired))
                        supervisor = nil
                        return
                    }
                    if cause == .forbidden {
                        publish(.phase(.refused(reason: reason)))
                        supervisor = nil
                        return
                    }
                    failedDials += 1
                    if giveUp(failingSince: &failingSince, failedDials: failedDials, reason: reason) { return }
                    publish(.phase(.disconnected(reason: reason)))
                    attempt += 1
                    await backoff(attempt: attempt, lifetime: lifetime)
                    continue
                }
                gateway = client
                sendsVoiceTurn = true
                speaksSessionAuthority = adoptsSessionAuthority && authority
                authoritySubscriptions = [:]
                executionGenerations = [:]
                queueHoldSessions = []
                sessionRevisions = [:]
                serverRequestMethods = methods
                failedDials = 0
                failingSince = nil
                attempt = 0
                publish(.phase(.ready(isReconnect: everConnected)))
                everConnected = true
                announceIdentity(on: client)
                if speaksSessionAuthority { claimExplicitAttachments(on: client) }
            } else {
                gateway = client
                sendsVoiceTurn = true
                speaksSessionAuthority = adoptsSessionAuthority && authority
                authoritySubscriptions = [:]
                executionGenerations = [:]
                queueHoldSessions = []
                sessionRevisions = [:]
                helloReplays = [:]
                failedDials = 0
                failingSince = nil
                attempt = 0
                publish(.phase(.ready(isReconnect: everConnected)))
                everConnected = true
                announceIdentity(on: client)
                if speaksSessionAuthority { claimExplicitAttachments(on: client) }
                events = await client.events()
                if let supervisorCheckpoint { await supervisorCheckpoint(.eventsSubscribed) }
            }

            // Pump this socket generation's events into the stable stream;
            // the event stream finishing is the disconnect signal.
            for await event in events {
                if let supervisorCheckpoint { await supervisorCheckpoint(.eventReceived) }
                if !ownsSupervisor(lifetime) { break }
                if let sessionID = event.sessionID, let generation = event.executionGeneration {
                    noteExecutionGeneration(generation, for: sessionID)
                }
                if let sessionID = event.sessionID, let seq = event.seq {
                    noteReplayWatermark(seq, epoch: event.replayEpoch, for: sessionID)
                }
                if speaksSessionAuthority, let sessionID = event.sessionID,
                    event.type == GatewayEvent.Kind.sessionInfo || event.type == "session.updated"
                {
                    if let revision = event.payload["revision"]?.intValue {
                        noteRevision(revision, for: sessionID)
                    }
                    if let generation = event.payload["execution_generation"]?.intValue {
                        noteExecutionGeneration(generation, for: sessionID)
                    }
                    if QueuedPrompt.queueHeld(from: event.payload) != nil { queueHoldSessions.insert(sessionID) }
                }
                publish(.event(event))
            }
            if let supervisorCheckpoint { await supervisorCheckpoint(.eventsEnded) }
            // stop() makes a new lifetime possible before this task exits.
            // Retired cleanup owns only its local client, never the shared
            // gateway or the replacement supervisor's phase/task handle.
            guard ownsSupervisor(lifetime) else {
                await client.close(reason: "stopped")
                return
            }
            gateway = nil
            serverRequestMethods = nil

            let cause = await client.closeCause
            if let supervisorCheckpoint { await supervisorCheckpoint(.closeCauseRead) }
            guard ownsSupervisor(lifetime) else { return }
            if cause == .unauthorized {
                // The server rejected these credentials mid-flight (WS close
                // 4401) — in token mode that is what a backend restart looks
                // like, since the token rotates with it. Redialing can only
                // be refused the same way, so stop and let the app ask for
                // fresh credentials instead of spinning "Reconnecting…"
                // forever against a dead token.
                publish(.phase(.authExpired))
                supervisor = nil
                return
            }
            if cause == .forbidden {
                // Mid-flight 4403: the server withdrew this client's access.
                // Terminal, and never an auth prompt — same reasoning as the
                // dial-time branch above.
                let reason = await closeReason(of: client)
                guard ownsSupervisor(lifetime) else { return }
                publish(.phase(.refused(reason: reason)))
                supervisor = nil
                return
            }
            let reason = await closeReason(of: client)
            guard ownsSupervisor(lifetime) else { return }
            if giveUp(failingSince: &failingSince, failedDials: failedDials, reason: reason) { return }
            publish(.phase(.disconnected(reason: reason)))
            attempt += 1
            await backoff(attempt: attempt, lifetime: lifetime)
        }
    }

    /// The server-requests handshake of a fresh socket. A socket whose
    /// `gateway.ready` advertised `resumed_handshake` opens with
    /// `client.hello`, which advertises the same capabilities and batches
    /// every watermarked session's replay window into one answer; any other
    /// socket, or one whose hello is refused, gets the
    /// `client.capabilities` advertisement on the same socket (never a
    /// redial), as the shared TS client does. Returns what
    /// `advertiseServerRequests` returns.
    private func handshake(
        on client: any GatewayDialing, speaksAuthority: Bool, lifetime: UUID
    ) async -> Set<String>? {
        guard ownsSupervisor(lifetime) else { return nil }
        // A window belongs to the socket that answered it.
        helloReplays = [:]
        guard await client.resumedHandshake else { return await advertiseServerRequests(on: client) }
        guard ownsSupervisor(lifetime) else { return nil }
        let watermarks = helloWatermarks()
        var params: [String: JSONValue] = [
            "capabilities": .object(["server_requests": .bool(true)]),
            "watermarks": .object(watermarks.mapValues { .number(Double($0)) }),
        ]
        // As `session.events.since` is stamped (`stampingProfile`): a window
        // for a sibling profile's session on a shared socket is answered by
        // that profile's authority only when the session names it.
        if speaksAuthority {
            let profiles = watermarks.keys.reduce(into: [String: JSONValue]()) { profiles, id in
                if let profile = sessionProfiles[id] { profiles[id] = .string(profile) }
            }
            if !profiles.isEmpty { params["session_profiles"] = .object(profiles) }
        }
        let epochs = watermarks.keys.reduce(into: [String: JSONValue]()) { epochs, id in
            if let epoch = replaySessionEpochs[id] { epochs[id] = .string(epoch) }
        }
        if !epochs.isEmpty { params["session_epochs"] = .object(epochs) }
        let result: JSONValue
        do {
            result = try await client.request(
                "client.hello", params: .object(params), timeout: Self.capabilitiesTimeout)
        } catch is CancellationError {
            return nil
        } catch {
            let reason = (error as? HermesError)?.errorDescription ?? "\(error)"
            if case HermesError.rpcError = error {
                Self.logger.info(
                    "client.hello refused (\(reason, privacy: .public)); advertising with client.capabilities")
            } else {
                Self.logger.error(
                    "client.hello failed (\(reason, privacy: .public)); advertising with client.capabilities if the socket survived")
            }
            guard ownsSupervisor(lifetime), await client.state == .ready else { return nil }
            return await advertiseServerRequests(on: client)
        }
        guard ownsSupervisor(lifetime) else { return nil }
        let methods = await applyCapabilities(
            result["capabilities_result"] ?? .object([:]), on: client)
        guard ownsSupervisor(lifetime) else { return nil }
        absorbHelloReplay(result, asked: watermarks)
        return methods
    }

    /// Cache each answered window for `sessionEventsSince`, exactly as that
    /// RPC would have returned it. Upstream clears each window's own
    /// `open_requests` and carries the deduped union at the top level, so a
    /// window gets back the requests naming its session. A session the
    /// backend answered `not_found` for is gone: its cursor is dropped, as
    /// the per-session path does. Any other refusal keeps the cursor for the
    /// next reconnect and caches nothing, so the RPC asks again.
    func absorbHelloReplay(_ result: JSONValue, asked watermarks: [String: Int]) {
        let openField = result["open_requests"]
        for entry in result["per_session_replay"]?.arrayValue ?? [] {
            guard let sessionID = entry["session_id"]?.stringValue else { continue }
            if let error = entry["error"]?.stringValue {
                if error == "not_found" { forgetReplayWatermark(for: sessionID) }
                continue
            }
            guard let lastSeen = watermarks[sessionID], var window = entry.objectValue else { continue }
            if let requests = openField?.arrayValue {
                window["open_requests"] = .array(
                    requests.filter { $0["params"]?["session_id"]?.stringValue == sessionID })
            } else if let openField {
                // Unreadable: pass it through so the batch reads malformed
                // and the app refreshes instead of trusting it.
                window["open_requests"] = openField
            } else {
                window["open_requests"] = .array([])
            }
            let batch = EventReplayBatch(result: .object(window))
            // A live frame already past the window's tail (the same rule as
            // `noteReplayWatermark`) makes it stale before it is cached.
            guard (replayWatermarks[sessionID] ?? 0) <= (batch.latestSeq ?? 0) else { continue }
            // Seqs of another numbering than the held one prove nothing.
            if let held = replaySessionEpochs[sessionID], let windowEpoch = batch.sessionEpoch,
                windowEpoch != held
            {
                continue
            }
            helloReplays[sessionID] = (lastSeen, batch)
        }
    }

    /// At most `maxHelloSessions` cursors, the most recently advanced.
    private func helloWatermarks() -> [String: Int] {
        guard replayWatermarks.count > Self.maxHelloSessions else { return replayWatermarks }
        let newest = replayWatermarkTicks.sorted { $0.value > $1.value }.prefix(Self.maxHelloSessions)
        return newest.reduce(into: [:]) { kept, entry in kept[entry.key] = replayWatermarks[entry.key] }
    }

    /// `MAX_HELLO_SESSIONS` (`canonical_hello.py`): more is refused whole.
    static let maxHelloSessions = 256

    func noteReplayWatermark(_ seq: Int, epoch: String? = nil, for sessionID: String) {
        if let epoch, adoptReplaySessionEpoch(epoch, for: sessionID) {
            // A new session numbering: the old cursor counts in one that no
            // longer exists, so this frame starts the cursor afresh.
            replayWatermarks[sessionID] = seq
        } else {
            replayWatermarks[sessionID] = max(replayWatermarks[sessionID] ?? 0, seq)
        }
        // A cached window is a snapshot ending at its `latest_seq`. A live
        // frame past it means the RPC would now return more, so the window
        // would report a stale tail as lossless. Frames at or below it
        // (buffered between subscribing and the hello answer) are
        // duplicates the app dedupes, and keep it.
        if let cached = helloReplays[sessionID], seq > (cached.batch.latestSeq ?? 0) {
            helloReplays[sessionID] = nil
        }
        replayWatermarkClock += 1
        replayWatermarkTicks[sessionID] = replayWatermarkClock
    }

    func forgetReplayWatermark(for sessionID: String) {
        replayWatermarks[sessionID] = nil
        replaySessionEpochs[sessionID] = nil
        replayWatermarkTicks[sessionID] = nil
        helloReplays[sessionID] = nil
    }

    /// Hold `epoch` as `sessionID`'s replay numbering. True when it replaced
    /// a different one: the session's cursor is then void, and so is a cached
    /// hello window answered under another numbering.
    @discardableResult
    func adoptReplaySessionEpoch(_ epoch: String, for sessionID: String) -> Bool {
        let previous = replaySessionEpochs[sessionID]
        replaySessionEpochs[sessionID] = epoch
        if let cached = helloReplays[sessionID], let windowEpoch = cached.batch.sessionEpoch,
            windowEpoch != epoch
        {
            helloReplays[sessionID] = nil
        }
        return previous != nil && previous != epoch
    }

    /// The client identity as its own call once the socket is ready.
    /// Fire-and-forget; a failure is ignored.
    ///
    /// When the policy is enabled the call repeats `server_requests: true`.
    /// hermes v0.22.0–v0.22.4 apply `client.capabilities` as
    /// `advertise(bool(params.get("server_requests")))`, so an identity-only
    /// call would withdraw the socket's advertisement and every approval,
    /// clarify, sudo and secret prompt would then be cancelled server-side.
    /// v0.22.5+ update only the keys a call names, and v1.0 validates
    /// `client` before applying anything, so the repeat is idempotent there.
    private func announceIdentity(on client: any GatewayDialing) {
        guard let clientIdentity else { return }
        var object: [String: JSONValue] = ["client": clientIdentity.wire]
        if serverRequestPolicy.isEnabled { object["server_requests"] = .bool(true) }
        let params: JSONValue = .object(object)
        Task {
            _ = try? await client.request(
                "client.capabilities", params: params, timeout: Self.capabilitiesTimeout)
        }
    }

    /// `runtime.describe` on a fresh session-authority socket. Besides the
    /// runtime description, it makes this socket an explicit-attachments
    /// client: the authority then stops queueing staged uploads for the next
    /// `prompt.submit`, and only a submit's own `attachments` list attaches
    /// anything. Without it, an upload staged by a send that then failed
    /// rides on the user's next message, since `image.detach` cannot reach
    /// it on the relayed socket (4001). Fire-and-forget like the identity:
    /// a submit that names its attachments is correct either way, and an
    /// older authority that lacks the method just keeps the old behaviour.
    private func claimExplicitAttachments(on client: any GatewayDialing) {
        Task {
            _ = try? await client.request(
                "runtime.describe", params: .object([:]), timeout: Self.capabilitiesTimeout)
        }
    }

    /// Record what a `client.capabilities` result (or `client.hello`'s
    /// `capabilities_result`) says this backend may send and keeps.
    private func applyCapabilities(_ result: JSONValue, on client: any GatewayDialing) async -> Set<String> {
        await client.setBackendCountsDeclines(result["declines_not_shown"]?.boolValue == true)
        return Set(result["server_requests"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    /// `client.capabilities {server_requests: true}` on a fresh socket.
    /// Returns the methods the backend may send, or nil when it did not
    /// accept the advertisement. Never throws: a contract-6 backend answers
    /// -32601 and the socket is still usable, and a timeout or transport
    /// error leaves the caller to check whether the socket survived.
    private func advertiseServerRequests(on client: any GatewayDialing) async -> Set<String>? {
        do {
            let result = try await client.request(
                "client.capabilities", params: .object(["server_requests": .bool(true)]),
                timeout: Self.capabilitiesTimeout)
            return await applyCapabilities(result, on: client)
        } catch is CancellationError {
            // stop() cancelled the supervisor; the caller sees it next.
        } catch HermesError.rpcError(let code, _, _) where code == HermesError.RPCCode.methodNotFound {
            Self.logger.info("client.capabilities unsupported: a contract-6 backend, prompts stay events")
        } catch {
            let reason = (error as? HermesError)?.errorDescription ?? "\(error)"
            Self.logger.error(
                "client.capabilities failed (\(reason, privacy: .public)); a contract ≥ 7 backend may auto-skip prompts on this socket"
            )
        }
        return nil
    }

    private func giveUp(failingSince: inout TimeInterval?, failedDials: Int, reason: String?) -> Bool {
        let terminalReason: String?
        switch reconnectPolicy.stopRule {
        case .failureWindow(let duration):
            let start = failingSince ?? now()
            failingSince = start
            guard now() - start >= duration else { return false }
            terminalReason = reason
        case .failedHandshakeLimit(let limit):
            guard failedDials >= max(1, limit) else { return false }
            terminalReason = "Server unreachable after \(limit) failed connection attempts. "
                + "Check your network and server, then retry. " + (reason ?? "")
        }
        publish(.phase(.unreachable(reason: terminalReason)))
        supervisor = nil
        return true
    }

    private func closeReason(of client: any GatewayDialing) async -> String? {
        let state = await client.state
        if let supervisorCheckpoint { await supervisorCheckpoint(.closeReasonRead) }
        if case .closed(let reason) = state { return reason }
        return nil
    }

    /// Full-jitter exponential backoff:
    /// `delay = random() * min(15s, 300ms * 2^attempt)`, skippable via
    /// `pokeReconnect()`.
    private func backoff(attempt: Int, lifetime: UUID) async {
        guard ownsSupervisor(lifetime) else { return }
        let cap = min(15.0, 0.3 * pow(2.0, Double(attempt)))
        let delay = backoffDelay ?? Double.random(in: 0...cap)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            reconnectPoke = cont
            // The timer must die with the wait it belongs to: a stale timer
            // surviving a pokeReconnect() would resume the NEXT backoff's
            // continuation early and collapse the exponential delay.
            backoffTimer = Task {
                await sleeper(delay)
                guard ownsSupervisor(lifetime) else { return }
                self.finishBackoff()
            }
        }
    }

    private func finishBackoff() {
        backoffTimer = nil
        reconnectPoke?.resume()
        reconnectPoke = nil
    }
}
