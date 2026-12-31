import Foundation
import MercuryKit

func loadVoiceResponse(_ request: URLRequest, session: URLSession) async throws -> Data {
    let (data, _) = try await HTTPErrorDetail.load(request, on: session)
    return data
}

func displayVoiceError(_ text: String) -> String {
    HTTPErrorDetail.displayed(text)
}

// Contract-7 API an app uses without @testable: every symbol below must be public.
func adoptContract7(endpoint: ServerEndpoint, authenticator: HermesAuthenticator) async throws {
    let connection = HermesConnection(
        endpoint: endpoint, authenticator: authenticator,
        reconnectPolicy: .chat, serverRequestPolicy: .chat)
    let custom = ServerRequestPolicy(answerableMethods: ["approval"], unanswerable: .refuse)
    _ = GatewayClient(endpoint: endpoint, authenticator: authenticator, serverRequestPolicy: custom)
    _ = await connection.serverRequestMethods

    let request = ServerRequest(id: "srq-1", method: ServerRequest.Method.approval, params: [:])
    let event = GatewayEvent(serverRequest: request)
    _ = ServerRequest(event: event)?.isDisplayable
    _ = ApprovalRequest(serverRequest: request)?.serverRequestID
    _ = ClarifyRequest(serverRequest: request)?.questions.first?.qid
    _ = ClarifyRequest.Question(qid: "q1", question: "Which?", choices: ["a"], multiSelect: false)
    _ = SudoRequest(serverRequest: request)?.command
    _ = SecretRequest(serverRequest: request)?.metadata
    _ = ServerRequestCancel(event: event)?.reason
    _ = ServerRequest.openRequests(in: [:])

    let status: PromptResponseStatus = try await connection.answerServerRequest(
        id: request.id, result: ServerRequestResult.approval(choice: "once"))
    switch status {
    case .accepted, .expired: break
    }
    _ = ServerRequestResult.clarify(answer: "")
    _ = ServerRequestResult.clarify(answers: ["q1": "a"])
    _ = ServerRequestResult.clarifyCancelAll
    _ = ServerRequestResult.value("")
    _ = try await connection.lockClarifyAnswer(requestID: request.id, questionID: "q1", answer: "a")

    let answer = ConnectionAnswer(targets: [.init(name: "github", status: .approved)])
    _ = try await connection.respondConnection(
        sessionID: "rt", opID: "op", answer: answer, desktopContract: 8)
    _ = ConnectionRequest(event: event)?.targets.first?.requiredEnv

    _ = DesktopContractRequirement.serverRequests.assess(8)
    let error = HermesError.rpcError(code: 5035, message: "retiring")
    _ = error.isBackendRetiring || error.isSessionNotLive || error.isInterruptSettling
        || error.isUnknownParameter || error.isProfileUnavailable
    await connection.rest.ttsLease(name: "mercury", active: true)
}

// Chat's Bot Mode API (mercurychat #78/#79) an app uses without @testable.
func adoptBotMode(connection: HermesConnection, row: JSONValue) async throws {
    let bots: [BotSummary] = try await connection.listBots(timeout: 60)
    if let bot = bots.first ?? BotSummary(json: row) {
        _ = (bot.id, bot.name, bot.isDefault, bot.model, bot.provider, bot.profileDescription)
        _ = (bot.displayName, bot.skillCount, bot.hasAvatar, bot.metaTitle, bot.metaDescription)
        _ = (bot.shape, bot.colorHex, bot.hidden, bot.pinned, bot.workerLastActive)
        _ = (bot.title, bot.preview, bot.lastActivity, bot.uiMetaRaw, bot.uiMetaRevision)
        if let stub = bot.canonicalSession ?? bot.lastSession {
            _ = (stub.storedID, stub.resolvedID, stub.title, stub.preview, stub.lastActive, stub.messageCount)
        }
        let outcome = try await connection.configureBotMeta(
            name: bot.name, meta: bot.uiMetaRaw ?? [:], expectedRevision: bot.uiMetaRevision)
        switch outcome {
        case .persisted, .conflict, .failed: break
        }
        _ = HermesConnection.metaWriteOutcome(from: [:])
    }
    _ = BotSessionStub(json: row)
    let canonical: BotSessionStub? = try await connection.findCanonicalBotChat(profile: "p")
    _ = canonical
    _ = BotChatPolicy.isCanonicalRow(rootTitle: nil, title: BotChatPolicy.canonicalTitle)
    _ = BotChatPolicy.isCompactCommand("/new")
    let status: String = try await connection.compressSession(sessionID: "rt")
    _ = status

    if let asset = try await connection.profileAvatar(name: "p") ?? ProfileAsset(json: row) {
        _ = (asset.mime, asset.data)
    }
    try await connection.setProfileAvatar(name: "p", dataURL: nil)

    let list: CronJobList = try await connection.listCronJobs(profile: "p")
    for job in list.jobs where list.scopedToProfile || job.belongsToBot(named: "p") {
        _ = (job.id, job.jobID, job.name, job.displayName, job.schedule, job.prompt, job.enabled)
        _ = (job.state, job.lastStatus, job.lastRunAt, job.nextRunAt, job.lastFireError, job.deliver)
        try await connection.setCronJobEnabled(jobID: job.jobID, enabled: !job.enabled, profile: "p")
        try await connection.removeCronJob(jobID: job.jobID, profile: "p")
    }
    _ = CronJob(json: row)
    let failure = CronManageError(action: "pause", message: nil)
    _ = (failure.action, failure.message, failure.errorDescription)
    _ = GatewayEvent.Kind.cronChanged
}

// The composer rule the kit leaves to Chat: ChatCore re-adds it this way, so
// BotChatPolicy must stay a public enum an external module can extend.
extension BotChatPolicy {
    public static func isCompactCommand(_ text: String) -> Bool {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1).first.map(String.init)
        return ["/new", "/reset", "/compact"].contains(command?.lowercased() ?? "")
    }
}

// Profile creation (#27 Phase 3, create-bot quick path) without @testable.
func adoptProfileCreate(connection: HermesConnection, row: JSONValue) async throws {
    let options = ProfileCreateOptions(
        description: "d", cloneFrom: nil, cloneAll: nil, cloneChannels: nil, noSkills: nil,
        noAlias: nil, soul: nil, model: nil, provider: nil, shareAuth: nil, mirrorCredentials: true)
    _ = (options.description, options.cloneFrom, options.cloneAll, options.cloneChannels, options.noSkills)
    _ = (options.noAlias, options.soul, options.model, options.provider, options.shareAuth, options.mirrorCredentials)
    let created: CreatedProfile = try await connection.createProfile(name: "scout", options: options, timeout: 60)
    _ = try await connection.createProfile(name: "scout")
    _ = (created.name, created.path, created.soulWritten, created.modelSet)
    let mirrored: CreatedProfile.Mirrored = created.mirrored
    _ = (mirrored.env, mirrored.modelInherited, mirrored.voice)
    switch mirrored.auth {
    case .none, .copied, .shared: break
    }
    _ = CreatedProfile.Mirrored(env: true, auth: .shared, modelInherited: false, voice: false)
    _ = CreatedProfile(json: row)
    _ = HermesError.RPCCode.profileNameRequired + HermesError.RPCCode.profileCreateRejected
}

// Profile editor (#27 Phase 3) without @testable.
func adoptProfileEditor(connection: HermesConnection, row: JSONValue) async throws {
    let described: ProfileDescription = try await connection.describeProfile(name: "scout", timeout: 60)
    _ = try await connection.describeProfile(name: "scout")
    _ = (described.name, described.description, described.soul, described.toolsetsPinned)
    _ = described.model?.provider
    _ = described.skills.first?.enabled
    _ = described.toolsets.first?.label
    _ = described.mcpServers.first?.transport
    _ = ProfileDescription.Capability(name: "c", enabled: true)
    _ = ProfileDescription.Toolset(name: "t", label: "L", description: "D", toolCount: 1, enabled: true)
    _ = ProfileDescription.MCPServer(name: "s", enabled: true, transport: "stdio")
    _ = ProfileDescription.ModelPin(provider: "p", model: "m")
    _ = ProfileDescription(json: row)
    _ = HermesError.RPCCode.profileUnavailable
    let changes = ProfileChanges(soul: "s", description: "d", model: .init(provider: "p", model: "m"), confirmExpensiveModel: true, disabledSkills: [], enabledToolsets: [], enabledMCPServers: [])
    let outcome = try await connection.configureProfile(name: "scout", changes: changes, timeout: 60)
    _ = (outcome.failedSections, outcome.confirmationRequired)
    let inventory: ModelInventory = try await connection.modelInventory(profile: "scout", timeout: 120)
    _ = (inventory.currentModel, inventory.currentProvider, inventory.providers)
    _ = ModelInventory.Provider(slug: "s", name: "n", models: [], isCurrent: true, authenticated: nil, warning: nil, unavailableModels: [])
    _ = ModelInventory(json: row)
}

// Mercury Push API an app uses without @testable: every symbol below must be public.
func adoptMercuryPush(endpoint: ServerEndpoint, rest: HermesRESTClient, deviceToken: Data) async throws {
    let store = PushPairingStore(service: "com.example.push")
    let pairing = PushPairing(
        relay: PushRelayClient(baseURL: PushRelayClient.defaultBaseURL), store: store,
        bundleID: "com.example.app", environment: .sandbox)
    try await pairing.updateDeviceToken(PushPairing.hexToken(deviceToken))
    let record: PushPairingRecord = try await pairing.pair(
        server: rest, profile: "coder", deviceName: "iPhone", preferences: PushPreferences(cron: false))
    _ = record.deviceID
    _ = try await pairing.pair(server: rest, profile: "coder", deviceName: "iPhone", sessionScope: .owned)
    try await pairing.claimSession(server: rest, profile: "coder", sessionID: "s1")
    switch try await pairing.syncPairing(server: rest, profile: "coder") {
    case .paired(let device): _ = (device.active, device.preferences.approval, device.lastDeliveryAt, device.sessionScope)
    case .notPaired: break
    }
    let result: PushUnpairResult = try await pairing.unpair(server: rest, profile: "coder")
    _ = result == .unpairedLocallyOnly
    _ = await pairing.isPaired(server: endpoint, profile: nil)
    _ = await pairing.pairings()
    _ = await pairing.pairing(forDeviceID: "dev_1")?.server
    try await pairing.unpairAll()
    let state: PushPairingState = try store.load()
    _ = (state.installationID, state.pairings.first?.profile)

    _ = try await rest.pushDevices(profile: nil)
    _ = try await rest.sendTestPush(profile: nil, deviceID: "dev_1")
    _ = try await rest.updatePushPreferences(profile: nil, deviceID: "dev_1", PushPreferences())
    let scoped: PushDevice = try await rest.updatePushSessionScope(profile: nil, deviceID: "dev_1", .owned)
    _ = scoped.sessionScope == PushSessionScope.all || scoped.sessionScope == .ownedOrAway
    try await rest.claimPushSession(profile: nil, deviceID: "dev_1", sessionID: "s1")
    try await rest.registerPushLiveActivity(
        profile: nil, deviceID: "dev_1",
        PushLiveActivity(id: "A-1", token: "ab", sessionID: "s1", state: .working, since: Date()))
    try await rest.removePushLiveActivity(profile: nil, deviceID: "dev_1", activityID: "A-1")
    _ = try await rest.pairPushDevice(
        profile: nil, installationID: "i", pairingCode: "c", deviceName: "n", preferences: nil, sessionScope: .all)
    try await rest.unpairPushDevice(profile: nil, deviceID: "dev_1")

    if let payload = PushPayload(userInfo: [:]) {
        switch payload.route {
        case .session(let id, let profile): _ = (id, profile)
        case .sessionKey(let key, let profile): _ = (key, profile)
        case .none: break
        }
        _ = (payload.kind == .approval, payload.deviceID)
    }
    let errors: [Error] = [
        PushPairingError.noDeviceToken, PushRelayError.rateLimited(retryAfter: 1),
        PushDevicesError.pluginNotEnabled(profile: "coder"), PushDevicesError.featureUnsupported,
        PushPairingError.storageUnavailable(0),
        PushPairingStoreError.readFailed(0),
    ]
    _ = errors.map(\.localizedDescription)
}

// Transcript polish (0.12.0) API an app uses without @testable.
func adoptTranscriptPolish(connection: HermesConnection, row: JSONValue, handle: SessionHandle) async throws {
    let tick = UsageTick(payload: ["prompt_cache_warm_until": 0.0])
    _ = tick?.merged(into: nil)
    _ = UsageTick(usage: row)?.usage?.cacheWarmUntil
    _ = UsageTick(cacheWarmUntil: nil, isComplete: true).cacheHitPercent
    _ = try await connection.sessionStats(sessionID: "s1")
    _ = (handle.snapshotUsage, handle.todoState, handle.reportsTodoState)
    _ = SessionUsage(json: row)?.cacheWarmUntil

    if let state = TodoState(json: row) {
        _ = state.applying(TodoState(items: [TodoItem(id: "1", content: "a", status: .pending)], revision: 1))
        for item in state.items {
            switch item.status {
            case .pending, .inProgress, .completed, .cancelled, .unknown: _ = (item.parent, item.status.isSettled)
            }
        }
    }
    _ = TodoState.isTodoTool("todo_list")
    _ = [GatewayEvent.Kind.todoUpdated, GatewayEvent.Kind.reviewSummary, GatewayEvent.Kind.pluginCard]

    if let message = TranscriptMessage(json: row) {
        _ = (message.displayMetadata, message.noticeText)
        _ = PluginCard(message: message)?.key
    }
    _ = PluginCard(payload: row)?.directiveName
}

// Session tools (0.13.0) API an app uses without @testable.
func adoptSessionTools(connection: HermesConnection, row: JSONValue, event: GatewayEvent) async throws {
    let branch = try await connection.branchSession(sessionID: "s1", throughRowID: 3, profile: nil)
    _ = (branch.parentSessionID, branch.branchedSessionID, branch.copiedMessages, branch.revision)
    _ = BranchResult(result: row)
    if let summary = SessionSummary(json: row) {
        _ = (summary.parentSessionID, summary.branchedFrom, summary.resetFrom, summary.forkAfterRowID)
        _ = (summary.firstBranchMessage, summary.lineageRootID, summary.lineageIDs, summary.titleSource)
        _ = (summary.source, summary.isInternalChild)
    }
    if let turn = event.persistedTurn {
        _ = (turn.rowIDs, turn.complete, turn.userRowID, turn.finalAssistantRowID, turn.userRowIDs, turn.submissionID)
    }
    _ = PersistedTurn(json: row)
    let errors: [HermesError] = [
        .sessionBusy(message: "session_busy"), .sessionBusy(message: nil, field: "compression"),
        .branchPointInvalid,
    ]
    _ = errors.map(\.isMethodNotFound)
    if case .sessionBusy(let message, let field)? = errors.first { _ = (message, field) }

    for provider in ModelOptions(result: row).providers {
        if let usage = provider.usage {
            _ = (usage.tightestWindow, usage.tightestWindow(activeAt: Date()), usage.accounts?.count)
            for window in usage.windows {
                _ = (window.label, window.usedPercent, window.remainingPercent, window.resetsAt, window.scope)
            }
            for account in usage.accounts ?? [] {
                switch account.state {
                case .ready, .limited, .unknown, .unavailable:
                    _ = (account.id, account.label, account.windows, account.resetsAt)
                }
            }
        }
        if let limit = provider.limit { _ = (limit.scope, limit.isAccountWide, limit.resetsAt, limit.models) }
    }
    _ = try await connection.accountUsage(sessionID: "s1").lines
    for worktree in try await connection.sessionWorktrees(sessionID: "s1") {
        _ = (worktree.path, worktree.branch, worktree.repo, worktree.subagentID, worktree.goal, worktree.id)
    }
}

// Agent control (0.14.0) API an app uses without @testable.
func adoptAgentControl(connection: HermesConnection, row: JSONValue) async throws {
    let roster = try await connection.listSubagents(sessionID: "s1")
    _ = (roster.isEmpty, SubagentRoster(result: row), SubagentRoster())
    for agent in roster.subagents {
        _ = (agent.id, agent.parentID, agent.depth, agent.goal, agent.delegationID, agent.model)
        _ = (agent.startedAt, agent.status.rawValue, agent.status.isTerminal, agent.toolCount)
        _ = (agent.lastTool, agent.acceptsSteer, agent.childSessionID)
    }
    for failed in roster.failedDelegations {
        _ = (failed.id, failed.delegationID, failed.taskIndex, failed.status, failed.goal)
        _ = (failed.error, failed.dispatchedAt, failed.completedAt)
    }
    let tail = try await connection.subagentTail(sessionID: "s1", subagentID: "a")
    _ = (tail.available, tail.text, tail.truncated)
    switch try await connection.steerSubagent(sessionID: "s1", subagentID: "a", text: "go") {
    case .queued, .rejected: break
    }
    _ = try await connection.interruptSubagent(sessionID: "s1", subagentID: "a")
    _ = [SubagentStatus.queued, .running, .completed, .failed, .error, .timeout, .interrupted]

    let list = try await connection.listCheckpoints(sessionID: "s1")
    for checkpoint in list.checkpoints {
        _ = (list.enabled, checkpoint.id, checkpoint.hash, checkpoint.shortHash, checkpoint.timestamp, checkpoint.label)
    }
    let diff = try await connection.checkpointDiff(sessionID: "s1", hash: "h")
    _ = (diff.stat, diff.diff, diff.isEmpty, diff.mayBeTruncated, CheckpointDiff.serverDiffLimit)
    let restore = try await connection.restoreCheckpoint(sessionID: "s1", hash: "h")
    _ = (restore.restoredTo, restore.reason, restore.restoredFiles, restore.skippedUserEdits)
    _ = (restore.skippedOversize, restore.failedDeletes, restore.historyRemoved)
    let files: [String]? = restore.restoredFiles
    _ = files
    let checkpoint = Checkpoint(hash: "h", timestamp: nil, label: "")
    _ = (CheckpointList(enabled: true, checkpoints: [checkpoint]), CheckpointDiff(stat: "", diff: ""))
    _ = CheckpointRestore(restoredTo: "h", reason: nil, restoredFiles: nil, skippedUserEdits: [],
                          skippedOversize: [], failedDeletes: [], historyRemoved: 0)
    let errors: [HermesError] = [.emptySteer, .checkpointRestoreFailed(message: "x"), .checkpointNotFound,
                                 .checkpointsUnsupported]
    _ = errors.map(\.errorDescription)
}

func adoptSessionControl(connection: HermesConnection, event: GatewayEvent, control: JSONValue) async throws {
    let state = try await connection.sessionControl(sessionID: "s1")
    _ = (state.revision, SessionControlState(control: control), SessionControlState(event: event), SessionControlState())
    if let goal = state.goal {
        _ = (goal.title, goal.status.rawValue, goal.turnsUsed, goal.maxTurns, goal.subgoals)
        _ = (goal.pausedReason, goal.lastVerdict, goal.lastReason, goal.isWaiting, goal.isBudgetSpent)
    }
    _ = GoalSnapshot(title: "g", status: .active)
    _ = [GoalStatus.active, .paused, .done]
    for action in GoalAction.allCases {
        let outcome = try await connection.performGoalAction(action, sessionID: "s1")
        _ = (outcome.state, outcome.message)
    }
    _ = (event.unsavedCause, event.completionWarning, GatewayEvent.Kind.sessionControlUpdate)
}

func adoptMediaAttachments(connection: HermesConnection, rest: HermesRESTClient) async throws {
    let clip = try await connection.attachMediaBytes(sessionID: "s1", base64: "AA==", filename: "a.m4a")
    _ = (clip.kind, clip.path, clip.mime, clip.count, MediaAttachment(kind: .video, path: "/p"))
    _ = (MediaKind(filename: "a.mov"), MediaKind.audioExtensions, MediaKind.videoExtensions, MediaKind.maxUploadBytes)
    _ = MediaKind.allCases.map(\.rawValue)
    let upload = StagedUpload(path: clip.path, mime: "audio/mp4")
    _ = (upload.path, upload.mime, clip.stagedUpload)
    let image = try await connection.attachImageBytes(sessionID: "s1", base64: "AA==")
    _ = (image.mime, image.stagedUpload, ImageAttachment(path: "/p", count: 1, mime: "image/png"))
    _ = try await connection.submit(sessionID: "s1", text: "t", submissionID: "x", attachments: [upload])
    try await rest.downloadMediaFile(path: "/p", profile: nil, to: URL(fileURLWithPath: "/tmp/a.m4a"))
}

/// 0.17.0: schedule approvals, a person's Stop, native logout.
func adoptHermesV11(connection: HermesConnection, endpoint: ServerEndpoint, approval: ApprovalRequest) async throws {
    switch approval.kind {
    case .schedule, .scheduleEdit: break
    case .command, .access, .network, .spend: break
    }
    let include = approval.jobs.map(\.index)
    _ = approval.jobs.map { ($0.id, $0.name, $0.summary) }
    _ = ServerRequestResult.approval(choice: "once", include: include)
    try await connection.respondApproval(sessionID: "s1", choice: "once", requestID: "r", include: include)
    try await connection.interruptSession(sessionID: "s1", holdQueue: false)
    let session = PasswordSession(provider: "nous", username: "u", accessToken: "a", refreshToken: "r", loginID: "native:1")
    _ = try await HermesAuthenticator.logOut(endpoint: endpoint, session: session)
}

/// 0.18.0: what an approval says about itself.
func adoptApprovalContext(approval: ApprovalRequest) {
    _ = (approval.why, approval.runsOn)
    if let boundary = approval.boundary {
        _ = (boundary.host == .device, boundary.availability == .unavailable, boundary.hostAccess)
        _ = (boundary.mountScope == .listed, boundary.mountSource == .configured, boundary.mountPaths)
        _ = (boundary.networkPolicy == .off, boundary.networkSource == .verified)
    }
    if let effect = approval.effect {
        _ = (effect.action == .send, effect.recipients, effect.account, effect.reversible, effect.unreadable)
    }
    _ = approval.fileDiff.map { ($0.path, $0.diff, $0.isPartial) }
    _ = ApprovalBoundary(
        host: .toolHost, availability: .verified, mountScope: .host, mountSource: .configured,
        networkPolicy: .unrestricted, networkSource: .configured)
    _ = (ApprovalEffect(action: .draft), ApprovalFileDiff(path: "/p", diff: "+a"))
}

/// 0.20.0: quote replies.
func adoptQuoteReplies(connection: HermesConnection, message: TranscriptMessage) async throws {
    let target = ReplyTarget(author: .assistant, text: message.text, messageID: message.id, rowID: message.rowID)
    let receipt = try await connection.submit(sessionID: "s1", text: "why?", replyTo: target)
    _ = receipt.droppedReply
    _ = message.replyTo.map { ($0.author == .user, $0.excerpt, $0.messageID, $0.rowID) }
    _ = ReplyTarget(json: ["author": "user", "excerpt": "x", "row_id": 1])
}

/// 0.21.0: files with commands.
func adoptCommandFiles(connection: HermesConnection, command: SlashCommand) async throws {
    let photo = StagedUpload(path: "/s/a.png", mime: "image/png")
    _ = try await connection.askSideQuestion(sessionID: "s1", text: "why?", attachments: [photo])
    _ = try await connection.userSlashCommands(sessionID: "s1").contains(command.name)
    do {
        let result = try await connection.runSlash(sessionID: "s1", command: command, attachments: [photo])
        _ = (result.output, result.usedAttachments)
    } catch let error as HermesError where error.commandRefusingAttachments != nil {
        _ = try await connection.runSlash(sessionID: "s1", command: command)
    }
}
