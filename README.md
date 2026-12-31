# MercuryKit

Shared Swift protocol client for Mercury Chat and Mercury Voice, connecting to Hermes Agent.

**Status:** latest release `0.26.0`, which adds the dashboard's routine calls: `cronJobs`, `cronJobRuns`, `createCronJob`, `updateCronJob`, `runCronJob`, `stopCronJobRun` and `cronDeliveryTargets`. `0.25.0` adds Live Activity pushes: `PushLiveActivity`, `registerPushLiveActivity`, `removePushLiveActivity` and `PushDevice.supportsLiveActivities`. `0.24.0` adds encrypted push previews: `PushPreviewKey`, `updatePushPreviewKey`, `PushPayload.preview(using:)`, `PushPreviewKeyStore` and `SessionHandle.openApprovals`. `0.23.0` adds what a session authority leaves to the client: `rewindTurns` (`/undo`), `stopBackgroundWork` (`/stop`), `compress` with an argument, and `refusedSlashCommands`, the commands not to suggest. `0.22.0` adds `ApprovalKind.spend`, the "Start this paid video?" question. `0.21.1` reads `userSlashCommands` from the chat's own profile. `0.21.0` adds files with commands: `askSideQuestion(…, attachments:)`, `runSlash(…, attachments:)` with `AttachedSlashResult`, `HermesError.commandRefusingAttachments` and `userSlashCommands`. `0.20.0` adds quote replies: `submit(…, replyTo:)` with `ReplyTarget`, `TranscriptMessage.replyTo`, and `PromptSubmission.droppedReply` when the server is too old for them. `0.19.0` adds the push scope `PushSessionScope.ownedOrAway`, the preference `PushPreferences.inputNeeded` and `HermesConnection.reportActivity` for a client on a computer. `0.18.0` adds what an approval says about itself: `ApprovalRequest.why`, `runsOn` with `ApprovalBoundary`, `ApprovalEffect` for connector calls and `ApprovalFileDiff` for file writes. `0.17.0` adds Hermes v1.1's schedule approvals (`ApprovalKind.schedule`/`.scheduleEdit`, `ApprovalRequest.jobs`, and `include` on the answer), a Stop that always tells the owner it is a person's (`interruptSession(holdQueue: false)`), so a running goal pauses, and `HermesAuthenticator.logOut` with `PasswordSession.loginID`. `0.16.0` adds audio and video clips for Hermes v1.0.4 (desktop contract 8): `attachMediaBytes` (`media.attach_bytes`, -32601 on older backends), `MediaKind` with the gateway's extension lists, and `HermesRESTClient.downloadMediaFile` (`GET /api/files/stream`) to fetch a clip a transcript row names; plus explicit attachments on a session authority (`runtime.describe` on connect, `submit(…, attachments:)` with `StagedUpload`), so an upload staged by a failed send no longer rides on the next prompt. `0.15.0` adds goal control for Hermes v1.0 (desktop contract 8) on both wires: `sessionControl` (`session.control.read`), `performGoalAction` (`session.control`), the `session.control.update` event (`SessionControlState(event:)`), and `GoalSnapshot.isBudgetSpent` for v1.0.4's "continue an out-of-turns goal"; plus `GatewayEvent.unsavedCause`/`completionWarning` for v1.0.4's unsaved replies. `0.14.0` adds subagent control and checkpoints for Hermes v1.0 (desktop contract 8), canonical wire only: `listSubagents`, `subagentTail`, `steerSubagent`, `interruptSubagent`, `listCheckpoints`, `checkpointDiff` and `restoreCheckpoint` (`CheckpointRestore.restoredFiles` is nil when the server restored the whole folder without a file list). `0.13.0` adds session tools for Hermes v1.0 (desktop contract 8): canonical branching (`branchSession`, with `sessionBusy`/`branchPointInvalid`), branch lineage on session rows (`parentSessionID`, `branchedFrom`, `forkAfterRowID`, `firstBranchMessage`, `titleSource`, …), `persisted_turn` on `message.complete`, plan usage on `model.options` providers (`ProviderUsage`, `ProviderLimit`) with `session.account_usage`, and `session.worktrees`. `0.12.0` adds transcript polish for Hermes v1.0 (desktop contract 8): the prompt-cache deadline on usage (`cacheWarmUntil`, `UsageTick` with Desktop's merge rule, `session.stats`, the resume's `info.usage`), the agent's todo list (`TodoState` from todo tool results, `todo.updated` and the resume's `todo_state`), and backend notices (`TranscriptMessage.displayMetadata`/`noticeText`, `PluginCard`, the `review.summary` and `plugin.card` event kinds). `0.11.0` adopts Hermes v1.0 (desktop contract 8): `client.hello` one-round-trip reconnect with a client identity (name and kind), replay under each session's own `replay_epoch` on a canonical session authority (`session_epochs`, `snapshot_required`), `inbox.list`/`inbox.read`, hidden queue rows with `prompt.resume_queue`, access and network approval kinds with a deny reason, paused completions (`paused: true` on `message.complete`), `before_cursor` transcript paging and relay close codes 4513/4514. `0.10.x` adds profile routing on a shared authority socket, `listProcesses`/`killProcess` and server-side session source exclusion; `0.8.0` adds the `MercuryVoiceEngine` product (see `docs/voice-reconciliation-0.8.0.md`); `0.7.0` adds per-chat controls and slash commands; earlier releases are recorded in `VERIFICATION.md`. Mercury Chat has been checked live against a local backend (see angel12/mercurychat#27); Mercury Voice hasn't migrated yet, and its engine doesn't pass the session epoch yet, so its replay falls back to a full refresh.

## Platforms

Swift 6; iOS 17+, macOS 14+, visionOS 2+. Apple networking and Keychain APIs require an Apple SDK; Linux is not a supported build target. No third-party SDK dependencies.

## Local verification

```sh
swift test
```

The GitHub Actions workflow runs this suite and `scripts/check-api-constraints.py` on GitHub-hosted macOS (`macos-15`) for every pull request to `main` and every push to it. VERIFICATION.md records the runs.

## Boundaries

The package contains transport, authentication, credential storage mechanisms, wire models, session RPC and REST. App UI, audio engines, transcript reducers and network-path monitoring remain in consumers.

Endpoint inference is caller-owned: `ServerEndpoint.parse(_:)` defaults to `.httpsExceptLoopback`; Voice uses `.voiceLANDefaults` at schemeless input boundaries. Explicit schemes are authoritative. Keychain service identifiers are injected by each app, never shared by default.

The package and module are named `MercuryKit`; protocol-facing `Hermes*` type names intentionally remain unchanged.

Bot Mode (from Mercury Chat #78/#79) is in the kit as wire calls and decoders, plus the rules hermes-agent defines: the `"Bot Chat"` canonical title, the `hermes-bots` `ui_meta` key and the `[bot:<name>]` routine prefix. `BotChatPolicy.isCompactCommand` is not: turning `/new`, `/reset` and `/compact` into compression in the composer is a UI decision. Chat keeps it in ChatCore as `extension BotChatPolicy { public static func isCompactCommand(_:) }`. `BotChatPolicy` stays a public enum so consumers can extend it.

The profile editor (mercurychat#27 Phase 3) adds three protocol-only calls: `describeProfile(name:)` (`profiles.describe`) returns the editor snapshot — soul, model pin, skills, toolsets and MCP servers; `configureProfile(name:changes:)` (`profiles.configure`) saves any subset of those sections independently via `ProfileChanges`, reporting `failedSections` and a pending `confirmationRequired` for a guarded model pick; and `modelInventory(profile:)` (`model.options`, scoped to the profile) lists the models and providers that profile can pin. No UI strings or policy: which sections to show, and how to render a confirmation prompt, remain in consumers.

Routines have two surfaces. `listCronJobs`, `setCronJobEnabled` and `removeCronJob` use the socket's `cron.manage`, which can't run a job and may cut its prompt. The `HermesRESTClient` calls in `RoutinesAPI.swift` (`cronJobs`, `cronJobRuns`, `createCronJob`, `updateCronJob`, `runCronJob`, `stopCronJobRun`, `cronDeliveryTargets`) use the dashboard's `/api/cron` routes: edit only the rows `cronJobs` returns, and fall back to the socket list on a 404. `runCronJob` may not return until the run ends, so follow it with `cronJobs` (`CronJob.isRunning`).

## Hermes desktop contract 7

Since contract 7, blocking prompts are JSON-RPC requests from the server (`ServerRequest`, ids `srq-<hex>`), and a socket must advertise `client.capabilities {server_requests: true}` or they are cancelled server-side. This is a per-app switch, `ServerRequestPolicy`, passed to `HermesConnection`. It defaults to `.disabled`, which behaves exactly like the contract-6 client: nothing is advertised and request frames are ignored.

- `.chat` answers approval, clarify, sudo and secret; `.voice` answers approval and clarify. Answerable requests arrive on the event stream as `GatewayEvent.Kind.serverRequest`, in wire order. They are answered with `answerServerRequest(id:result:)` and `ServerRequestResult`, and withdrawn by `request.cancel` (`ServerRequestCancel`). After a reconnect they are restored from `openRequests`, which takes priority over `pending_*`.
- A request the app can't answer (for example `vault.*`, `terminal.read` or `tour`, or `sudo` for Voice) is left for another attached client by default. `.refuse` is an opt-in; see below.
- An answerable request that can't be decoded is always refused with `-32602`, whatever the unanswerable setting, so the agent never waits on a card nobody will show.
- Each app states the backend contract it needs with `DesktopContractRequirement`. `GatewayClient.builtAgainstDesktopContract` stays at 6 and is deprecated.
- Retry orchestration for 4007 and 4009 (resubmit after reconnect) stays in the apps. `HermesError` only classifies the codes.

### Unanswerable requests: `.leaveForOtherClients` or `.refuse`

The backend sends every request frame to all clients attached to the session, and the first response settles it for all of them, even an error response. So the choice for methods the app doesn't answer is a trade-off:

| `unanswerable` | Another client (e.g. the desktop) is attached | The app is the only client |
|---|---|---|
| `.leaveForOtherClients` (default) | That client answers it normally. | The agent blocks until the server-side deadline (300 s for most prompts), then continues as if skipped. |
| `.refuse` | The prompt is taken away from that client before the user can answer it there. | The agent continues at once as if skipped. |

With `.refuse`, the kit replies on the same socket with JSON-RPC error `-32601` and the message `"<method> is not handled by this client"`. The message names the method, never the app. Choose it only when the app knows it is the sole client of its sessions:

```swift
let policy = ServerRequestPolicy(
    answerableMethods: ServerRequestPolicy.voice.answerableMethods,
    unanswerable: .refuse)
let connection = HermesConnection(
    endpoint: endpoint, authenticator: authenticator,
    reconnectPolicy: .voice, serverRequestPolicy: policy)
```

"As if skipped" means a one-string prompt (`vault.*`, GUI reads, `tour`, `sudo`, `secret`) resolves to an empty value, a clarify to an empty answer, and an approval is withdrawn (its command is cancelled, not denied).

The setting has no effect when the policy is `.disabled` (nothing is ever refused), on malformed answerable requests (always refused), or on `open_requests` replayed after a reconnect (the app decides).

## Push (Mercury Push)

The kit implements the app side of [Mercury Push](https://github.com/angel12/mercury-push): relay registration, per-profile pairing through the Hermes `mercury_push` plugin, and payload decoding. It is protocol-only.

- **The apps own:** notification permission, `registerForRemoteNotifications`, the `aps-environment` entitlement, the notification delegate, when to pair, the settings UI, and mapping `PushRoute` to a screen.
- **`PushPairing`** is an actor that sequences everything; mutating calls are serialised in FIFO order. Call `updateDeviceToken(PushPairing.hexToken(data))` on every launch and whenever APNs issues a token. The PUT refreshes the relay's 90-day idle clock. Then call `pair(server:profile:deviceName:)` per Hermes profile.
- **Recovery rules (kit-owned):**
  - A relay `401` re-registers once and clears every pairing record, because they belonged to the dead installation. The app should offer to re-pair.
  - An expired pairing code is retried once with a fresh code.
  - `syncPairing` drops pairings that Hermes no longer lists, or marks inactive.
  - `unpair` always removes the local record. Any error other than `deviceNotFound` (including `.unauthorized` and cancellation) yields `.unpairedLocallyOnly`.
  - `unpairAll` revokes the relay installation without contacting any Hermes server.
- **Storage:** everything lives in one Keychain item (account `mercury-push`, service injected by the app), device-only and never synchronised. The kit never uses UserDefaults. `PushPairing` reads the item lazily; if it can't be read (for example before first unlock) calls throw `PushPairingError.storageUnavailable` without touching the network, and retry the read next time. A corrupt item reads as empty and is overwritten.
- **One instance:** use one `PushPairing` per process and Keychain service. Pass profiles consistently: `nil` and `"default"` are different local records.
- **Profiles:** the plugin scopes pairing per profile through `?profile=`, which requires angel12/mercury-push#2 or later. `PushDevicesError.pluginNotEnabled` means the plugin is disabled in that profile.
- **Environment:** the app passes `.sandbox` for Xcode builds and `.production` for TestFlight and App Store builds. The kit never guesses.
- **Routing a tap to its server:** mercury-push stamps each delivery with `device_id` (angel12/mercury-push#3 or later, `dea1936`). `PushPayload.deviceID` → `PushPairing.pairing(forDeviceID:)` gives the `server` (`ServerEndpoint.key`) and `profile`. It is nil for notifications from older plugins.
- **Previews:** with mercury-push 0.3.0 or later the plugin can encrypt an approval's command or a reply's first lines for one device. `syncPairing` shows support: `PushDevice.previews` is `.unsupported` on an older plugin. Make a `PushPreviewKey` per pairing, save it in a `PushPreviewKeyStore` whose access group the app shares with its notification service extension, then send it with `updatePushPreviewKey` (nil turns previews off). The extension calls `PushPayload.preview(using:)`, which throws unless the preview was sealed for this device, event and kind. The relay writes the alert itself and can keep the extension from running, so act only on what the preview names, and only when the alert the user saw says the same. Before answering an approval, resume its session and use `PushApprovalPreview.match(in:)` on `openApprovals`; approve only if `canApprove` and `showsEverything(about:)`.
- **Live Activities:** with mercury-push 0.4.0 or later (`PushDevice.supportsLiveActivities`) the plugin can keep an ActivityKit activity up to date while the app is suspended. The app starts the activity and sends its push token with `registerPushLiveActivity`, again whenever ActivityKit replaces the token; it calls `removePushLiveActivity` when it ends the activity itself. `.featureUnsupported` means the plugin or its relay is too old, so update the activity from the app alone. Nothing can decrypt these pushes on the phone: they hold only one of six states (`working`, `approval`, `answer`, `finished`, `failed`, `stopped`) and when the turn began, in a `content-state` of `{"state", "since"}` that the app's own `ContentState` must decode.
- **Session scope:** each paired device chooses `PushSessionScope.all` (every session in the profile, the default) or `.owned` (only sessions this device was the last to claim, plus cron broadcasts and test pushes). Set it with `HermesRESTClient.updatePushSessionScope` or `pair(…, sessionScope:)`. Session scopes need angel12/mercury-push#11 or later (`b167d79`, released as mercury-push `v0.2.0`); before that `PushDevice.sessionScope` is nil, so hide the setting. Older plugins silently ignore `pair(…, sessionScope:)`, so learn support from `syncPairing`: a non-nil `sessionScope` on the returned device means this plugin supports it. Claim with `PushPairing.claimSession(server:profile:sessionID:)` only once `syncPairing` has shown a non-nil `sessionScope` for this pairing; then claim when the user creates a session and when they send a message in one, whatever this device's own scope, so using a session elsewhere takes it over. Claims are best effort: log failures, don't show them. Re-pairing gives the device a new `device_id`, drops its claims, and resets its scope to `.all` unless you pass `sessionScope:`, so pass the user's current choice to `pair` and claim the active sessions again afterwards. Ownership follows Hermes compression continuations, so there is no need to re-claim when a long conversation is compressed. `.ownedOrAway` adds every other session while the user is away from their computer. It needs angel12/mercury-push#34 or later (`4c77db2`); an older plugin, or a gateway not restarted since the update, answers 422 to `pair` and `updatePushSessionScope`, so pair with `.owned` and then change the scope. Against an older plugin, `updatePushSessionScope` throws `PushDevicesError.featureUnsupported` and `claimPushSession` throws `.pluginUnavailable`. The new error case makes this `0.6.0`.

## Voice engine (`MercuryVoiceEngine`)

A second library product: Mercury Voice's hands-free conversation engine
(listen → transcribe → submit → speak → re-arm, barge-in, stop words,
client-direct STT/TTS, live transcription) running on MercuryKit's
`HermesRESTClient` and `GatewayEvent`. iOS 17, macOS 14 and visionOS 2; the
audio session is configured on iOS and visionOS and is a no-op on macOS.
The engine target ships its own `PrivacyInfo.xcprivacy` (UserDefaults, reason CA92.1) because the engine stores preferences in UserDefaults.
It carries no UI and no session logic: the app owns the connection, the
session, and the conversation controller.

## Source provenance

- Mercury Chat: `f94bfafb9e6f90b8ff7fb12562a8216083433632` (angel12/mercurychat `main`; adds Bot Mode Phase 1 and 2 from PRs #78 and #79 over `44abd62bfe93c26e07c1d7e7ef2b9e1a6fd6865d`, which added `ToolCallRef` from issue #76 over the original `70633d3af7630cff96589a17adbea1f196ffc487` reconciliation)
- Mercury Voice: `b403c5e19dbfbefdc8109ad403864413571d9c32` (angel12/mercury-voice `main`, PR #126 contract 7, over the original `3792ac146e0299c17295f928661b7339bb625510` reconciliation), then `b0be0c1` (this release, the 0.8.0 voice-engine reconciliation, over `b403c5e`)
- hermes-agent: checked against upstream `main` at `9a0a162536` (desktop contract 8): since `59004a6235` the only changes to contracts the kit uses are additive, and `session.create` now sends a `cwd` as an explicit pick (`cwd_explicit`), falling back for older backends. `59004a6235` added the commentary projection on history rows. Bot Mode parity was checked at `9fe737aef2` and the contract-7/8 parity work at `d3b25b52ad`.

Consumer cutovers are separate changes after standalone verification. No migration exports or personal service credentials belong in this repository.
