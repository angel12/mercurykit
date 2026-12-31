# Standalone MercuryKit verification

Released as `0.1.0` (`58d303f`), `0.2.0` (`b165d20`), `0.3.0` (`478b021`), `0.3.1` (`4eda260`), `0.4.0` (`bd43e91`), `0.4.1` (`c49cfc8`), `0.5.0` (`21d6afa`), `0.5.1` (`5e81deb`), `0.6.0` (`01b2906`), `0.6.1` (`c243c32`) and `0.7.0` (`705fbee`); `0.11.0` through `0.26.0` are recorded below. Mercury Chat adopted `0.1.0` in angel12/mercurychat#81 and #82, `0.2.0` in #85, `0.3.0` in #87, `0.3.1` in #115, `0.4.0` in #141 and `0.4.1` in #142, and its app-level and live checks are recorded there and in angel12/mercurychat#27. Mercury Voice hasn't migrated.

## 0.26.0 — routines

The dashboard's `/api/cron` routes. Additive.

- `cronJobs`, `cronJobRuns`, `createCronJob`, `updateCronJob`, `runCronJob`, `stopCronJobRun` and `cronDeliveryTargets`, with `CronRun`, `CronSchedule`, `CronJobFields` and `CronDeliveryTarget`. `CronJob` also reads the dashboard's fuller rows.
- `swift test`: 873 MercuryKit and 338 MercuryVoiceEngine tests passed. `scripts/check-api-constraints.py` passed.
- The routines screen built on it (angel12/mercurychat#258) was tried on an iPhone against a live Hermes v1.1.2 server.

## 0.25.0 — Live Activity pushes

The app side of mercury-push 0.4.0. Additive.

- `PushLiveActivity`, `registerPushLiveActivity` and `removePushLiveActivity` (`PUT` and `DELETE …/devices/:id/live-activities/:activity_id`), and `PushDevice.supportsLiveActivities`.
- A plugin without the routes (404 or 405) and a plugin whose relay is too old (501) both throw `.featureUnsupported`.
- `swift test`: 863 MercuryKit tests passed, and 338 MercuryVoiceEngine tests passed with `--no-parallel`. On a machine loaded by other work (load average about 100 on 10 cores), changing sets of voice and transport tests ran out of their waiting time; the unchanged `118d4f0` did too. `scripts/check-api-constraints.py` passed.
- Not run against a live plugin, a relay or APNs.

## 0.24.0 — encrypted push previews

The app side of mercury-push 0.3.0. Additive.

- The key is 32 random bytes made on the device, one per pairing, and goes only to the user's Hermes server (`PATCH /devices/:id`). Previews are AES-256-GCM, bound to the event, kind and device, so the relay can't alter one or attach it to another notification.
- The preview names the approval's request id, and `PushApprovalPreview.match(in:)` finds only that one. `respondApproval` now says when nothing was waiting any more (`.expired`).

### Verified

- `swift test`: **MercuryKit 859 tests / 106 suites**, all passing. A fixed vector is shared with the plugin's tests.
- Live through Mercury Chat's own code against a throwaway Hermes, the mercury-push 0.3.0 plugin and its relay with a stand-in for Apple: approve once ran the command, deny blocked it, answering again was refused, as was an old notification once the same command was asked again, a reply started a turn that finished after its connection closed, and the relay's payloads held no command or reply text. Not yet tried through APNs on an iPhone.

## 0.23.0 — commands the gateway leaves to the client

Follows Hermes `17b02973db5` (`gateway/session_commands.py`, `tui_gateway/command_discovery.py`, Desktop's `slash-session-commands.ts`). Additive, session authority only.

- `slash.exec` refuses `/undo`, `/stop`, `/compress`, `/steer`, `/queue` and others with `unsupported_command`, although `complete.slash` suggests them. `refusedSlashCommands` lists them from `commands.catalog` (`slash_exec: false`). The error text now carries the server's hint.
- `rewindTurns` is `/undo [N]`: `session.mutate rewind` at the Nth newest message the user typed. It reads the fences before the messages and never retries a conflict, as a retry with fresh fences could also remove a turn added in between. After a lost reply, the next call repeats the same request, unless the session is unchanged (it never arrived) or a later prompt was accepted.
- `stopBackgroundWork` is `process.stop`, which on an authority ends only this session's processes and subagents. The legacy socket's ends every session's, so it is never sent there.
- `compress(sessionID:arg:)` passes on what follows `/compress` and returns the server's report.

### Verified

- `swift test`: **MercuryKit 846 tests / 105 suites**, all passing.
- Live against a throwaway Hermes `17b02973db5` (`hermes serve`): undo of one and of two messages, too many, an empty chat and a running turn; steer, stop, and compress with and without an argument (a chat too short to compress).

## 0.22.0 — paid jobs

- After v1.1.2 (`17b02973db5`), Hermes asks before it starts a video that costs $1 or more, or whose price it can't find. The kit refused the unknown `spend` kind with `-32602`, which settled the request for every client. It now decodes as `ApprovalKind.spend`; a session authority names it in `approval_kind`. `description` holds the price, and the server offers only `once` and `deny`.
- A new enum case: an app that switches over `ApprovalKind` without a default must add it.

### Verified

- `swift test`: **MercuryKit 832 tests / 104 suites**, all passing. Read from the source; not run against a live server.

## 0.21.1 — the command list of a chat's own profile

- `commands.catalog` carries the session's profile on a session authority. Without it, `userSlashCommands` for a chat in another profile asked the launch profile, which answers `not_found`.
- `commandsTakeFiles()` says whether the backend gives files to commands (`slash-exec-attachments-v1`, hermes v1.0.7). An older authority accepts `prompt.btw` with an `@file:` ref and passes it to a model with no tools.
- `prompt.btw` on the legacy wire accepts attachments but isn't fit for them (v1.1.2): `image.attach_bytes` names no type there, so the picture goes unnamed and stays staged for the next prompt, and `@file:` refs reach a model with no tools. Don't send files with it there.

### Verified

- `swift test`: **MercuryKit 831 tests / 104 suites**, all passing; the profile routing test now covers `commands.catalog`.
- Live against a throwaway Hermes v1.1.2: a chat in a second profile lists that profile's commands, and its alias of `/review` took a picture.

## 0.21.0 — files with commands

Follows Hermes v1.1.2 (`gateway/session_commands.py`, `tui_gateway/side_attachments.py`). Additive.

- `askSideQuestion(…, attachments:)` names staged uploads on `prompt.btw`, on both wires.
- `runSlash(…, attachments:)` names them on `slash.exec`, session authority only. The authority gives them to `/review` and `/refine`, under any alias, and `AttachedSlashResult.usedAttachments` says whether they were used. There is no `command.dispatch` fallback, which would drop the files.
- `HermesError.commandRefusingAttachments` is the command an authority refused files for. It refuses before running anything and names what an alias stands for.
- `userSlashCommands` lists the user's own commands from `commands.catalog`, the only ones worth asking about.

### Verified

- `swift test`: **MercuryKit 830 tests / 104 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.
- Live against a throwaway Hermes v1.1.2 with a fake model, session authority only: `/btw`, `/review` and an alias of `/review` took a picture; an alias of `/loop`, an exec quick command and `/status` were refused and not run. The legacy wire's `prompt.btw` was not checked live.

## 0.20.0 — quote replies

Follows Hermes v1.0.8 (`agent/reply_quote.py`), read at v1.1.2. Additive; both wires take the same field.

- `ReplyTarget` is `prompt.submit`'s `reply_to`: who wrote the message, one line of it (240 characters, as Desktop), and the client's or the stored id. `TranscriptMessage.replyTo` reads it back from the user row.
- `submit(…, replyTo:)`. A backend before v1.0.8 refuses the key before it takes the prompt, so the prompt goes once more without it, under the same submission id, and the receipt has `droppedReply`.

### Verified

- `swift test`: **MercuryKit 826 tests / 104 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.19.0 — push while away, computer presence

Follows angel12/mercury-push#33 and #34, and Hermes v1.0.6 (`gateway/session_presence.py`), read at `a6a705983d`.

- `PushSessionScope.ownedOrAway` (`owned_or_away`), `PushPreferences.inputNeeded` (`input_needed`) and `PushPayload.Kind.inputNeeded`.
- `PushPreferences` decodes a stored value that lacks a kind, with that kind on. Before, any new kind would have made an app's saved push settings unreadable.
- `HermesConnection.reportActivity(idleSeconds:canAlert:)` sends a connection-level `client.activity`. A Mac app announces `ClientIdentity(kind: "desktop")` for it to count.
- Source-breaking only for an exhaustive `switch` over `PushSessionScope` or `PushPayload.Kind`.
- Not run live from a Mac app. The reports were checked against Hermes' own presence code and mercury-push's away rule.

### Verified

- `swift test`: **MercuryKit 821 tests / 103 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.18.0 — approval context

Follows Hermes v1.1.0 (file diffs v1.1.2), read at `c24c0f5d0c`. Additive; both wires send the same fields.

- `ApprovalRequest.why`, and on command cards `runsOn`, `boundary` (`ApprovalBoundary`), `effect` (`ApprovalEffect`) and `fileDiff` (`ApprovalFileDiff`).
- Context never decides whether a card shows. A boundary or effect that can't be read whole is left out, so it can't look more contained, or reach fewer people, than it does.
- Hidden and text-reordering characters in paths, addresses and accounts are shown as escapes.
- Not run live against a v1.1 backend.

### Verified

- `swift test`: **MercuryKit 819 tests / 103 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.17.0 — schedule approvals, a person's Stop, native logout

The release follows Hermes v1.1.0 (desktop contract still 8), read at `c24c0f5d0c`.

- **Schedule approvals.** v1.1.0 asks before the agent creates or changes a scheduled job. The kit refused the unknown `schedule` and `schedule_edit` kinds with `-32602`, which settled the request for every client. They now decode as `ApprovalKind.schedule` and `.scheduleEdit`; a session authority names them in `approval_kind`. A batched card lists `jobs`, and an allow must carry `include`, which the authority requires. A batch with an unreadable job is still refused.
- **Stop.** `interruptSession(holdQueue:)` is now `Bool?`. The owner pauses the running goal only when `hold_queue` is present, so `false` is sent too; nil omits it.
- **Native logout.** `PasswordSession.loginID` is read from `X-Hermes-Login-Id` (v1.1.1+) or the body's `login_id` (v1.1.0) at sign-in and refresh. `HermesAuthenticator.logOut` sends `POST /auth/native/logout`.

Source-breaking: `ApprovalKind` has two new cases, so an exhaustive `switch` needs them. Not run live against a v1.1 backend.

### Verified

- `swift test`: **MercuryKit 815 tests / 103 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.16.0 — audio and video clips, explicit attachments

The release follows Hermes v1.0.4 (desktop contract still 8, all additive). `attachMediaBytes(sessionID:base64:filename:)` sends `media.attach_bytes` and returns `MediaAttachment` (kind, staged path, mime, count). The staged path is the `image.detach` key, as for an image; the next `prompt.submit` takes the clip. The file name's extension decides the kind on the server, so `MediaKind(filename:)` uses the same lists (`AUDIO_EXTENSIONS` / `VIDEO_EXTENSIONS` in `agent/media_input.py`). The server caps one clip at 64 MiB (`MediaKind.maxUploadBytes`). A backend before v1.0.4 answers -32601. `media.attach_bytes` joins the profile-scoped methods. `HermesRESTClient.downloadMediaFile(path:profile:to:)` downloads `GET /api/files/stream?path=&profile=` with the usual auth (one 401 refresh) to a file; a missing clip throws `httpError(status: 404, …)`.

Probed against a throwaway v1.0.4 `hermes serve`: `media.attach_bytes` staged a WAV as `kind: audio`; `/api/files/stream` served both the staged path and the path the stored row names (under `cache/documents/native-inputs/`) with the session-token header, with and without `session_id`, and answered 404 `Path not found` for a missing path.

Explicit attachments fix a leak on the session authority. There a `mobile` client is a plain-submit client: staged uploads queue for the next `prompt.submit`, and `image.detach` answers 4001 on the relayed socket, so an image or clip staged by a send that then failed rode on the user's next message (reproduced on v1.0.4: a later text-only submit stored `plain text` plus the orphan's `@image:` line). A session-authority socket now sends `runtime.describe` after `gateway.ready`, which makes it an explicit-attachments client (`explicit_attachments_client`): staged uploads no longer queue, and only a submit's `attachments: [{path, mime}]` attaches. `submit(…, attachments:)` sends that list when it is non-empty (the authority refuses an empty one); `ImageAttachment.mime`/`stagedUpload` and `MediaAttachment.stagedUpload` build the entries. The legacy wire is unchanged: no `runtime.describe`, no list. Probed on v1.0.4: after `runtime.describe` the same text-only submit stored only `plain text`, and a clip named in `attachments` was stored with its note.

`Fixtures/ExternalConsumer.swift` gains `adoptMediaAttachments`. `SessionAuthorityWireTests` gains 3 tests (the describe on an authority socket, none on a legacy one, and the list on submit). `MediaAttachmentsTests` (7 tests) covers the kind lists, the wire params and result, an unconfirmed attach, the profile scoping, and the download's path, token, body and 404.

### Verified

- `swift test`: **MercuryKit 804 tests / 102 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.15.0 — goal control and unsaved replies

The release follows Hermes v1.0.4 (desktop contract still 8, all additive). Goal control works on both the legacy and the canonical wire, which take the same params: `sessionControl(sessionID:)` reads `session.control.read`; `performGoalAction(_:sessionID:)` sends `session.control` with a `GoalAction` (`goal.pause`, `goal.resume`, `goal.clear`, `goal.unwait`) and returns `SessionControlOutcome` (the resulting state, plus the command's line from `dispatch`); `SessionControlState(event:)` decodes `session.control.update`. `GoalSnapshot` keeps the goal's title, status, turn counts, subgoals and pause reason. `isBudgetSpent` is Desktop's `goalBudgetSpent`: a goal that is paused, not waiting, and whose `paused_reason` starts with `turn budget exhausted`. On v1.0.4 a `goal.resume` then starts a fresh round of `max_turns`. Loop and heartbeat state ride the same snapshot but are not decoded yet. `GatewayEvent.unsavedCause` and `completionWarning` read `message.complete`'s `unsaved` and `warning`, which both wires send when the session store did not take the reply.

`Fixtures/ExternalConsumer.swift` gains `adoptSessionControl`. `SessionControlTests` (7 tests) covers decoding, the budget rule, the update event, the dispatch line and the wire params on a loopback gateway. Not run live against a backend.

### Verified

- `swift test`: **MercuryKit 794 tests / 101 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: pass.

## 0.14.0 — agent control

The release adds agent control for Hermes v1.0 (desktop contract 8), canonical wire only: subagent control (`listSubagents` roster with `SubagentRoster.subagents` and `failedDelegations`, `subagentTail`, `steerSubagent` returning `SteerOutcome` `.queued`/`.rejected`, `interruptSubagent`, with `SubagentStatus`) and checkpoints (`listCheckpoints`, `checkpointDiff` with `CheckpointDiff.serverDiffLimit`, `restoreCheckpoint` with `CheckpointRestore`). `CheckpointRestore.restoredFiles` is optional (`[String]?`): nil when the result has no `restored_files` key, which means the whole folder was restored with no per-file list; `[]` means nothing needed restoring. `CheckpointDiff.mayBeTruncated` counts Unicode scalars, as the server's 4000 code point cut does. `Checkpoint`, `CheckpointList`, `CheckpointDiff` and `CheckpointRestore` have public memberwise inits, so previews and tests can build them without JSON. Their failures are typed on `HermesError` (`emptySteer`, `checkpointRestoreFailed(message:)`, `checkpointNotFound`, `checkpointsUnsupported`).

`Fixtures/ExternalConsumer.swift` gains `adoptAgentControl`, which uses this API without `@testable`, so `scripts/check-api-constraints.py` compiles it as an external consumer.

### Live results

Run on 2026-12-08 through Mercury Chat on the iOS simulator against a throwaway `hermes serve` (Hermes v1.0, desktop contract 8): its own `HERMES_HOME` with `checkpoints.enabled: true`, a fake OpenAI-compatible model on loopback (`127.0.0.1`), and a scratch git repo as the working folder. The user's own gateway and `~/.hermes` were not touched. Loopback tests in `SubagentControlTests` (7 tests) and `CheckpointTests` (11 tests) cover the wire shapes and the error mapping.

| Check | Result |
| - | - |
| `rollback.list` | Pass: "before write_file" listed after a turn wrote a file; after a restore, the server's "pre-rollback snapshot" listed too |
| `rollback.diff` | Pass: stat and patch for the written file; after the restore, an empty diff |
| `rollback.restore` | Pass: the file was removed from the working folder; `history_removed` 4 matched the rewound turn |
| `subagent.list` | Pass: a `delegate_task` child listed as running with goal, model, tool count and last tool; an empty roster once it ended |
| `subagent.tail` | Pass: the child's append-only log streamed while it ran |
| `subagent.steer` | Pass: `.queued`; the server log showed the steer delivered after the child's current tool call |
| `subagent.interrupt` | Pass: returned `true`; the child's running terminal call was interrupted (`exit_code` 130) and its turn ended `interrupted_by_user` |
| Finished child's tail | Note: once the child ends, `subagent.tail` comes back unavailable, so a client that wants to keep the last output has to hold on to it. Mercury Chat keeps the last available tail and stops polling once the child finishes |
| Ledger-empty restore | Note (from the server source, not run live): when the agent-write ledger is empty, the server falls back to a plain checkout of the whole tree, and the result has only `restored_to`, `reason` and `directory`. It lists no files, so `restoredFiles` is nil, and the safe-mode promise doesn't apply on that path. `CheckpointTests` covers the shape |
| Failed delegations | Note: v1.0's canonical `subagent.list` always returns an empty `delegations`, so `failedDelegations` is empty there. The decoding stays for servers that fill it |
| Restore `session_busy` | Note: the server can raise `session_busy` from the chat rewind after the files were already restored. The kit doc on `restoreCheckpoint` says so; Mercury Chat reloads the checkpoint list and says files may already be restored |

### Verified

- `swift test`: **MercuryKit 787 tests / 100 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: PASS: VoiceClientConfig rejects Encodable; PASS: VoiceClientConfig rejects Decodable; PASS: external consumer imports and required helper API.

### Not run or pending

- macOS app pass (the live check ran on iOS only).
- Tag after the user merges.

## Session tools (`feat/v1-session-tools`, `0.13.0`)

Run on 2026-12-08 against a throwaway `hermes serve` (Hermes v1.0, desktop contract 8): its own `HERMES_HOME` and a fake OpenAI-compatible model on loopback (`127.0.0.1`). The user's own gateway and `~/.hermes` were not touched.

The release adds session tools for Hermes v1.0 (desktop contract 8): canonical branching (`branchSession`, with `sessionBusy`/`branchPointInvalid`), branch lineage on session rows (`parentSessionID`, `branchedFrom`, `forkAfterRowID`, `firstBranchMessage`, `titleSource`, ...), `persisted_turn` on `message.complete`, plan usage on `model.options` providers (`ProviderUsage`, `ProviderLimit`) with `session.account_usage`, and `session.worktrees`.

`HermesError.sessionBusy(message: String?, field: String? = nil)` carries the server's message and the refusal's `data.field`. A held compression lease (`field == "compression"`) gets its own copy ("This chat is compressing its history. Try again in a moment."), because stopping the turn doesn't end it. Match it as `.sessionBusy` or `.sessionBusy(let message, let field)`.

### Live results

| Check | Result |
| - | - |
| Branch from a just-finished reply (`persisted_turn` row IDs) | Pass: offered on the reply that just streamed with no reload; the branch held the chat through that reply |
| Branch from an older reply | Pass: branching the 2nd of 6 replies (loaded from history) gave a chat with exactly the first 4 messages |
| Whole-chat branch of a session the socket never opened (mutation-snapshot fences) | Pass: after an app relaunch, the first attempt succeeded; the server row carries the right `parent_session_id`. The snapshot request itself isn't visible live (no HTTP access log); loopback tests in `SessionBranchTests` cover it: the `mutation-snapshot?profile=` GET, the seeded `expected_revision`/`expected_generation`/`profile` on `session.mutate`, the `exists:false` 404 and a backend without the route |
| `session_busy` refusal | Pass: refused while a turn ran; surfaced as `sessionBusy`; the case now carries the server's message and `field` |
| `session.worktrees` from a terminal `workdir` | Pass: a turn ran `terminal` in a repo and its linked worktree; both came back with branch, owner and path |
| `session.account_usage` with no plan provider | Pass: empty result; no provider on `model.options` carried usage |

### Verified

- `swift test`: **MercuryKit 769 tests / 98 suites** and **MercuryVoiceEngine 338 / 49**, all passing (after the final-review fixes: the `remainingPercent` clamp, cold-session branch tests, coalesced overlapping branches, `invalid_params` only for a boundary row, `sessionBusy(message:field:)`, the requested parent id and the child's profile).
- `scripts/check-api-constraints.py`: PASS: VoiceClientConfig rejects Encodable; PASS: VoiceClientConfig rejects Decodable; PASS: external consumer imports and required helper API.

### Not run or pending

- Real plan windows (no plan provider on the throwaway home).
- Tag after the user merges.

## Transcript polish (`feat/v1-transcript-polish`, `0.12.0`)

Run on 2026-12-08 against a throwaway `hermes serve` (Hermes v1.0, desktop contract 8): its own `HERMES_HOME` and a fake OpenAI-compatible model on loopback (`127.0.0.1`; no real provider). The user's own gateway and `~/.hermes` were not touched.

The release adds the prompt-cache deadline on usage (`cacheWarmUntil`, `UsageTick` with Desktop's merge rule, `session.stats`, the resume's `info.usage`), the agent's todo list (`TodoState` from todo tool results, `todo.updated` and the resume's `todo_state`), and backend notices (`TranscriptMessage.displayMetadata`/`noticeText`, `PluginCard`, the `review.summary` and `plugin.card` event kinds).

### Live results

| Check | Result |
| - | - |
| `plugin.card` payload and `plugin_card` row | Not triggered live. Ruling: unit tests built from the contract shapes cover them. |
| `review.summary` and its replay | Not triggered live. Ruling: unit tests built from the contract shapes cover them. |
| `session.usage` nested and flat frames, cold frame, `session.stats` | No cache deadline on loopback, by design. Ruling: unit tests cover the deadline. |
| `todo_state` and `todo.updated` order | PASS (CONFIRMED) |
| `turn_started_at` and tool row timestamps | Row timestamps PASS (CONFIRMED). `turn_started_at` was not observed. |

### Verified

- `swift test`: **MercuryKit 741 tests / 95 suites** and **MercuryVoiceEngine 338 / 49**, all passing.
- `scripts/check-api-constraints.py`: PASS: VoiceClientConfig rejects Encodable; PASS: VoiceClientConfig rejects Decodable; PASS: external consumer imports and required helper API.

### Not run or pending

- `plugin.card` and `review.summary` live (not triggered; unit-tested only).
- A live prompt-cache deadline (the loopback fake model produces none).
- `turn_started_at` (not observed live).
- Tag after the user merges.

## Hermes v1.0 adoption (`feat/v1-protocol-adoption`, `0.11.0`)

Run on 2026-12-08 by the Mercury Chat app against a throwaway `hermes serve` (Hermes v1.0, desktop contract 8): its own `HERMES_HOME` and a fake OpenAI-compatible model on loopback (`127.0.0.1`; no real provider). The user's own gateway and `~/.hermes` were not touched.

The release adds `queue` hidden rows / Stop holds the queue / `prompt.resume_queue`, `inbox.list` / `inbox.read`, access and network approval kinds with a deny reason, paused completions (`paused: true` on a `message.complete` whose `status` is `interrupted`), relay close codes 4513/4514, `before_cursor` transcript paging, `client.hello` one-round-trip reconnect with client identity, and replay under each session's own `replay_epoch` (`session_epochs` in hello, `replay_epoch` on `session.events.since`, `snapshot_required`, a per-frame epoch check in `isLossless`). The live table below lists what was exercised live; the approval kinds, the deny reason, paused completions and the client identity are unit-tested only.

### Live results

| Check | Result |
| - | - |
| Inbox (`inbox.list`, `inbox.read`) | PASS |
| Queue hold and resume (`prompt.resume_queue`) | PASS |
| `before_cursor` transcript paging | PASS |
| Reconnect replay after a `serve` restart mid-turn | PASS, after the per-session epoch fix. Before it, every canonical window answered `snapshot_required`. |
| Relay close codes 4513/4514 | Not reproducible live: `serve`'s relay starts a sessions-only gateway on demand. The unit tests cover the mapping. |

### Verified

- `swift test`: **MercuryKit 717 tests / 91 suites** and **MercuryVoiceEngine 338 / 49**, all passing.

### Known gap

- The Voice engine doesn't pass the session epoch yet, so its replay falls back to a full refresh. Chat is unaffected.

### Not run or pending

- 4513/4514 against a live relay (see above).
- No release (push, PR, tag) from this task.

## Background processes (`feat/process-api`)

Run on 2026-12-03 on macOS 26.7.1 (arm64), against hermes-agent v0.23.5 (`a428f5344f77`, `hermes --version`: "Hermes Agent v0.23.5 (2026.9.24)"), live on a throwaway multiplex gateway: its own `HERMES_HOME` (and `HOME`) under `/private/tmp`, `gateway.multiplex_profiles: true` with the default profile plus a second profile `p2`, the Webapp listener on loopback (`127.0.0.1:8791`), and a fake OpenAI-compatible model on `127.0.0.1:8792` (a stdlib Python server; no real provider). The user's own gateway and `~/.hermes` were not touched.

The question: does the session authority need `params.profile` on `process.list` / `process.kill` for a non-default-profile session? Both are `live_session=True` handlers in `tui_gateway/methods_tools.py`.

Method: a raw dial of `ws://127.0.0.1:8791/api/ws?token=<webapp/session-token>` (host-scoped, launch-profile bound, like the earlier probes; `gateway.ready` socket on the session authority). For each profile: `session.create {profile, source: "gui"}`, then `prompt.submit {session_id, text, profile, submission_id}`. The fake model's reply to a prompt containing `BGPROBE` is a `terminal` tool call `{"command": "sleep 600", "background": true}`, so the agent registered a real background process under the session's key. After `message.complete`, the four calls below were sent. Responses are verbatim (the `session_id` is the runtime id, shortened here as `<p2 sid>`).

### `p2` session (non-default profile)

| # | Request params | Response |
| - | - | - |
| 1 | `process.list {session_id}` (no `profile`) | `{"error": {"code": 4001, "message": "not_found", "data": {"reason": "not_found"}}}` |
| 2 | `process.list {session_id, profile: "p2"}` | `{"result": {"processes": [{"session_id": "proc_dac725744dd1", "command": "sleep 600", "status": "running", "exit_code": null, "started_epoch": 1796325566.95617, "exited_at": null, "completion_reason": null, "output_tail": ""}]}}` |
| 3 | `process.kill {session_id, process_id: "proc_dac725744dd1", profile: "p2"}` | `{"result": {"status": "killed", "session_id": "proc_dac725744dd1", "completion_reason": "killed", "termination_source": "process.kill", "output": ""}}` |
| 4 | `process.kill {session_id, process_id: "proc_nope", profile: "p2"}` | `{"error": {"code": 4001, "message": "process_not_found", "data": {"reason": "process_not_found"}}}` |

A `process.list {session_id, profile: "p2"}` after #3 shows the same row with `"status": "exited", "exit_code": -15, "completion_reason": "killed"` and an `exited_at` timestamp. Exited rows stay in the list.

Not probed: `process.kill` on a `p2` session without `profile`. It runs through the same authority lookup as #1, so it would be expected to fail the same way. Not run, not asserted.

### `default` session

| # | Request params | Response |
| - | - | - |
| 1 | `process.list {session_id}` (no `profile`) | `{"result": {"processes": [{"session_id": "proc_82d1c81d68c3", "command": "sleep 600", "status": "running", "exit_code": null, "started_epoch": 1796325587.527301, "exited_at": null, "completion_reason": null, "output_tail": ""}]}}` |
| 2 | `process.list {session_id, profile: "default"}` | the same `processes` list |

### Findings

- A process row's id is the `session_id` field (`proc_...`), and `process.kill` takes it as `process_id`. The `session_id` param on both calls is the chat session's runtime id.
- `process.kill` with an unknown id answers `4001 process_not_found`, not a success.
- `process.list` rows carry `session_id, command, status, exit_code, started_epoch, exited_at, completion_reason, output_tail`. `exited_at` and `completion_reason` are null while running.
- Without `profile`, a non-default-profile session is not found on the socket's launch-profile authority (`4001 not_found`). With `profile`, the sibling authority answers. A default-profile session works either way.

Conclusion: session authority needs params.profile on process.list/process.kill for a non-default-profile session: YES

So `process.list` and `process.kill` join `HermesConnection.profileScopedMethods`, which stamps the profile the session was opened in.

### Cleanup

The throwaway gateway and the fake model server were stopped, the backgrounded `sleep 600` processes died with the gateway (none left), and the throwaway `HERMES_HOME` was deleted. The user's gateway kept running.

### Verified

- `swift test`: **MercuryKit 674 tests / 87 suites** and **MercuryVoiceEngine 338 / 49**, all passing. `ProcessAPITests` covers the wire shape of `process.list` / `process.kill`, the `4044` and authority `4001 process_not_found` mapping to `.alreadyGone` (`4001 not_found` and other codes still throw), and non-trapping uptime for huge or non-finite epochs. `SessionProfileRoutingTests` now drives both verbs and asserts they carry the session's profile. `check-api-constraints.py` passed.

### Not run or pending

- A backend older than `process.list`: expected to answer `-32601`, which `listProcesses` rethrows unchanged. Not run.
- `process.kill` on a non-default-profile session without `profile`: not probed live (see above); the routing is covered by the unit test only.
- No release (push, PR, tag) from this task.

## Session source exclusion (`feat/profile-sessions-exclude-sources`)

Run on 2026-12-01 on macOS 26.7.1 (arm64), against hermes-agent v0.23.5 (`a428f5344f77`, the installed backend), read from source.

The bug: Mercury's "Hide scheduled sessions" still showed cron runs in Recents. The app recognized them by the `cron_<job>_<ts>` id, but a cron run that compresses continues under a fresh id. That continuation keeps `source = cron` (`run_agent.py` creates the row from the agent's platform, and cron runs with `platform="cron"`), so the prefix check missed it. Filtering after the fetch also let cron rows take slots in the page.

`GET /api/profiles/sessions` already takes `exclude_sources` (comma-separated; `hermes_cli/web_routers/profiles.py`). Hermes's own sidebar uses it to keep cron out of recents.

The change: `HermesRESTClient.profileSessions` gains `excludeSources: [String] = []`. When it isn't empty, the request sends `exclude_sources=<a,b>`. The default leaves the request unchanged.

### Verified

- `swift test`: **MercuryKit 659 tests / 86 suites** and **MercuryVoiceEngine 338 / 49**, all passing. Two new `HermesRESTClientTests` cover the joined query item and that an empty exclusion is left out. `check-api-constraints.py` passed.
- Mercury Chat built against this branch through a local path override and ran on an iPhone against the user's own gateway. With "Hide scheduled sessions" on, Recents showed no cron runs.

### Not run or pending

- A backend that predates `exclude_sources`. FastAPI ignores unknown query parameters, so it should return the unfiltered list, but that wasn't tested.

## Profile routing gaps (`claude/profile-routing-gaps`)

Run on 2026-11-06 on macOS 26.7.1 (arm64), against hermes-agent v0.23.0 (`2bd378ed1b`, the installed backend), live on a throwaway multiplex gateway: its own `HERMES_HOME` with a second profile `p2`, the Webapp listener on loopback, and a fake OpenAI-compatible model.

0.10.1's routing left four session calls Mercury makes unrouted. Each was probed raw on a host-scoped `/api/ws` socket, with a `p2` session:
- `file.attach` without `profile` → `4001 permission_denied`; with it, staged in `p2`'s `attachments/`. This broke attachments in every non-default profile.
- `model.options {session_id}` without `profile` → `4001 not_found`; with it, the providers.
- `connection.respond` names its session as `owner.session_id` (contract 8), which the stamp never read. Its handler (`gateway/session_connections.py`) looks the session up on the socket's own authority; its params are `ProfileParams`.
- `clarify.lock` names no session on the wire, and unlike response frames it is NOT resolved across siblings: `may_settle` runs against the socket's own authority only. Its contract declares `profile` and refuses `session_id`.

The fix:
- `file.attach`, `model.options` and `connection.respond` join `profileScopedMethods`.
- The stamp reads the session from `owner.session_id` when there is no top-level `session_id`.
- `lockClarifyAnswer` takes an optional `sessionID` and, on an authority socket, sends that session's profile, never the id.

### Verified

- `swift test`: **MercuryKit 657 tests / 86 suites** and **MercuryVoiceEngine 338 / 49**, all passing. `SessionProfileRoutingTests` drives the four calls; before the fix, `file.attach`, `model.options` and `connection.respond` failed it. `check-api-constraints.py` passed.
- Live, with a session-token dial on the Webapp listener (host-scoped, bound to the launch profile, like a signed-in `/api/auth/ws-ticket` dial): for `p2` and for `default`, create → `file.attach` → submit → receipt → `message.complete` → `model.options` → rename (`session.mutate`) → `clarify.lock` → `events.since` → second submit → interrupt → resume → activate all succeeded.
- This also closes 0.10.1's open item: the live `p2` turn ran end to end. Before 0.10.1, the same raw probe got `permission_denied` on `prompt.submit`.

### Not run or pending

- `clarify.lock` live with a real batch clarify. The live call was accepted with `profile`, but an unknown request reads `expired` either way, so that doesn't prove the routing.
- `connection.respond` live with a real connector operation.
- The user's own gateway (8 profiles, signed-in Nous ticket).

## Session profile routing (`claude/session-profile-routing`)

Run on 2026-11-06 on macOS 26.7.1 (arm64), against hermes-agent v0.23.0 (`2bd378ed1b`, the installed backend), read from source.

The bug: on a gateway's Webapp listener, every prompt in a non-default profile failed with `4001 permission_denied`. `hermes serve` was fine.

The cause, in `gateway/session_controls.py`: `AuthorityConnection.dispatch` hands a frame to a sibling profile's authority only when `params.profile` names it (`_sibling_for`). Without `profile`, the socket's launch-profile authority answers with `SessionRef(launch_profile, session_id)` and refuses another profile's session. MercuryKit sent `profile` on create and resume only. Activate's resume on the authority sent none at all.

The fix: `HermesConnection` remembers the profile each session was opened in (create/resume, by runtime id). Unlike the per-socket maps, this survives reconnects. On an authority socket, `request` stamps that profile on profile-scoped methods that don't already name one. The method list comes from the v0.23 registry, read with `tui_gateway.contracts.registry`:
- `_PROFILE_IMPLICIT` verbs naming a session. Hermes strips `profile` before the closed canonical check, so this is safe even where the contract omits it (`prompt.cancel`, `prompt.receipt`, `prompt.resolve_unknown`, `session.mutate`, `session.detach`, `session.info`, `session.stats`, `clarify.respond`).
- Canonical contracts declaring `profile`: `session.steer`, `session.redirect`, `config.set`, `config.get`, `image.attach_bytes`, `session.export`, `shell.exec`, `command.observe`, `rollback.session_diff`.
- Non-canonical handlers whose legacy contract declares `profile`: `slash.exec`, `command.dispatch`, `complete.slash`, `prompt.btw`.

Not stamped:
- `request.answer`, `clarify.lock` and bare server-request responses. They name no session, and `_resolve_response` already resolves across sibling connections.
- Anything sent on a legacy socket.

### Verified

- `swift test`: **MercuryKit 657 tests / 86 suites** (8 new in `SessionProfileRoutingTests`) and **MercuryVoiceEngine 338 / 49**, all passing. `check-api-constraints.py` passed.
- The new tests cover these cases:
  - A session created or resumed in a profile carries it on submit (both entry points), steer, redirect, cancel, steer_queued, receipt, events.since, mutate, approval and clarify responses, activate's resume, interrupt and detach.
  - A session with no profile sends none.
  - `default` is carried as opened.
  - An explicit `profile` isn't overwritten.
  - `request.answer` and unlisted methods are untouched.
  - A legacy socket is unchanged.
  - The profile survives a reconnect.
- With stamping disabled, 4 of those tests fail.

### Not run or pending

- No live multi-profile gateway check. A host-scoped shared socket needs the Desktop or dashboard grant.
- Not tagged.

## Event admission id (`claude/event-admission-id`)

Run on 2026-11-06 on macOS 26.7.1 (arm64), against hermes-agent v0.23.0 (`2bd378ed1b`, the installed backend), read from source.

Where hermes puts it:
- `gateway/session_events.py` `SessionEvents.publish` spreads the session's execution stamp into the frame's `params`, beside `type`, `session_id`, `seq` and `replay_epoch`. It is never in `payload`.
- `gateway/session_authority.py` `_stamp_claim` sets that stamp to `{authority_epoch, execution_generation, admission_id}` when an admission is claimed. The stamp is `{}` while the session is idle.
- `_settle_cancelled` stamps a cancelled *queued* admission's `message.complete` with `{authority_epoch, admission_id}` and no generation, while the running turn's stamp is set aside. So a `message.complete` can name an admission other than the running one.
- `session.events.since` returns the same `params` objects. `tui_gateway/contracts/canonical_sessions.py` `CanonicalReplayEvent` declares `admission_id: str | None`, and `catch_up` writes replayed frames as ordinary live frames.
- A resume snapshot (`CanonicalSnapshot`) carries no event frames. Its admission ids are in `pending`, which `QueuedPrompt` already decodes.

What changed: `GatewayEvent.admissionID` (optional, defaulted in the memberwise init), decoded in `init(eventParams:)`. `GatewayClient` now decodes live frames through that same initializer, so live and replayed events can't drift apart. The `adoptsSessionAuthority` doc no longer says Chat leaves it off or that `request.answer` / `events.since` / `steer` are untranslated.

### Verified

- `swift test`: **MercuryKit 649 tests / 85 suites** (7 new in `EventAdmissionIDTests`) and **MercuryVoiceEngine 338 / 49**, all passing. `check-api-constraints.py` passed.
- The new tests cover decoding with the field, without it, empty or non-string values, a payload-only `admission_id` (not the envelope), the old memberwise init, a replay batch that mixes two admissions with an idle frame, and a live loopback socket frame.

### Not run or pending

- No live gateway check. Placement is read from the hermes source above.
- Not tagged. Mercury Chat's `TurnAttribution` adopts it after a release.

## Shared queue and canonical chat (`feat/canonical-chat`)

Run on 2026-11-05 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a), against hermes-agent v0.23.0 (`2bd378ed1b`). This builds on 0.8.0's opt-in session-authority wire (#21) and closes what a chat client needs on a v0.23 gateway listener (the Webapp), where every `/api/ws` socket is canonical.

First, every JSON-RPC method MercuryKit calls was sent in its legacy shape to a throwaway canonical gateway. Most were already served (`request.answer`, `clarify.lock`, `config.set` reasoning/yolo, `slash.exec`, `complete.slash`, `model.options`, `prompt.btw`, attachments, `session.events.since`). These were not, and are now translated when `speaksSessionAuthority`:
- `session.title` and `session.compress`: `session.mutate rename {title}` / `compress {}`.
- `config.set model`: answers `use_session_mutation_model`, so it becomes `session.mutate model {model, provider}`.
- `session.steer` / `session.redirect`: gain `execution_generation`. An idle correction answers `stale_generation` there (the legacy wire says `rejected`); both read as "not taken".
- `probeDesktopContract`: returns nil without creating anything, because an authority's create is a durable `local-…` row.

What the release adds:
- **`QueueAPI.swift`:**
  - `QueuedPrompt` (from `session.info.pending` and snapshots) with `controls` (`steer`, `replace`) and status.
  - `cancelQueued`, `replaceQueued`, `steerQueued`, `promptReceipt`, `resolveUnknown`.
  - `respondClarifyPrompt` for clarifies raised as events.
  - `HermesConnection.isSessionAuthority`.
- **Mutations:** `mutateSession` presents the newest `revision` (now tracked from snapshots, `session.info`, `session.updated` and receipts, monotonic, reset on reconnect) and generation. It retries once with the fresh fences that a `revision_conflict` / `stale_generation` refusal carries.
- **Submit:** `submit(…, submissionID:)` lets a caller reuse one admission key across retries; the owner admitted a resend once in the live check.

### Verified

- `swift test`: **MercuryKit 642 tests / 84 suites** (631 on `main`, 11 new in `AuthorityQueueTests`) and **MercuryVoiceEngine 338 / 49**, all passing. `check-api-constraints.py` passed.
- Every new request shape was checked against the v0.23.0 canonical registry (`CANONICAL_METHODS`).
- **Live, throwaway gateway** (`webapp.enabled` on loopback, a fresh `HERMES_HOME` with a `model:` block), with a probe built on this branch. Passed:
  - translated create;
  - two submits, with the same `submission_id` admitted once;
  - `prompt.receipt`, `prompt.replace_queued` and `prompt.cancel` (`terminal/cancelled`);
  - 11 `pending` snapshots decoded, with `controls` `["replace","steer"]`;
  - rename and model through `session.mutate`;
  - reasoning through `config.set`;
  - idle steer and redirect reading as false;
  - compress, a fenced interrupt, and detach.
- **Event order observed** (a slow fake OpenAI-compatible model kept turns running): a cancelled queued admission's row leaves `pending` *before* its `message.complete {outcome: "cancelled"}` arrives. Clients must not assume the reverse.
- **Upstream quirk:** renaming to a title another session already has fails with a generic `-32603` (a `ValueError` in `hermes_state_titles`), not a named refusal.

### Not run or pending

- Not tagged. Mercury Chat adopts this in a stacked PR.

## Session controls and slash commands (`feat/session-controls-slash`)

Run on 2026-11-05 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a), against hermes-agent v0.23.0 (`2bd378ed1b`, desktop contract 8). These are the per-chat controls Desktop drives over the same desktop-contract socket. Every method is a regular `methods` entry in `apps/shared/src/gateway-contract.openrpc.json`; none needs the canonical `hermes-gateway-v1` protocol, which a remote client can't reach.
- `SessionControlsAPI.swift`:
  - `setConfig` plus `setSessionModel` (`config.set {key: "model", value: "<model> --provider <p> --session"}`, as Desktop sends for a chat that isn't its primary tile), `setSessionReasoning`, `setSessionYolo`, `setApprovalMode`, `approvalMode` and `loadModelOptions`. They return a `ConfigSetResult` that carries `confirm_required` for an expensive model.
  - `slashCompletions` (`complete.slash`) and `runSlash`, which tries `slash.exec` and falls back to `command.dispatch`, like `apps/desktop/src/app/session/hooks/use-prompt-actions/slash.ts`. When both fail, the `slash.exec` error is the one thrown, not the fallback's "not a quick/plugin/skill command". Results parse into `SlashOutcome` (`output`, `alias`, `send`, `prefill`), mirroring `apps/shared/src/slash.ts::parseCommandDispatch`. A skill's expanded body is `send.message`; `display` is what a bubble shows.
  - `askSideQuestion` (`prompt.btw`), whose answer arrives as `GatewayEvent.Kind.btwComplete`.
- `submit(sessionID:text:)` returns `PromptSubmission` with `admission_id` and `forwarded`. Since v0.22.0 one gateway owns each session, and a prompt sent while that owner runs a turn joins its queue (`tui_gateway/methods_prompt.py::_submit_to_ledger_owner`). `submitPrompt` is unchanged.
- `HermesError.RefusalReason.sessionOwnerBusy` and `.sessionOwnerUnconfirmed` (4090). An unconfirmed forward may already be queued, so a client must not offer a retry.
- Additive only, hence a minor bump.

### Verified

- `swift test`: **575 tests / 72 suites passed** (559 on `main`). 16 new tests cover:
  - every new request's method and exact params, and the expensive-model confirm resend;
  - parsing of model options, completions and every dispatch type, plus `SlashCommand` rejecting paths like `/usr/bin`;
  - the `command.dispatch` fallback, and the routing-noise case surfacing the `slash.exec` error;
  - the forwarded receipt and both owner refusal reasons.
- Every new request shape passed `tui_gateway.contracts.registry.validate_params` at v0.23.0; an undeclared key was refused, as a control.
- `python3 scripts/check-api-constraints.py`: passed.
- Live, against `hermes serve` v0.23.0 in token mode, a probe built on this branch got these results:
  - `model.options` listed 2 providers;
  - `complete.slash` turned `/rea` into `/reasoning `;
  - reasoning `high` and YOLO on and off were accepted;
  - `approvalMode` read `manual`;
  - `/help` came back as output, and so did `/goal status` (typed `exec`) and an unknown command;
  - a same-model switch on a live agent needed no confirmation;
  - `prompt.btw` was answered by a `btw.complete` with its task id.
- Probe findings that shape client behavior:
  - `slash.exec` times out on `/new` (5030), so clients open a new chat themselves.
  - `/btw` through `slash.exec` only prints a notice, so clients use `prompt.btw`.
  - `config.set yolo` reads back `"1"`/`"0"`; `session.info.yolo` carries the boolean.

### Not run or pending

- A real owner-forwarded prompt (a bot, cron or the CLI holding the turn) was not reproduced live; the scripted tests cover the receipt and both refusals.
- Released as `0.7.0`; Mercury Chat adopts it in angel12/mercurychat#149.

## Fenced session edits (`fix/fenced-session-edits`, `0.6.1`)

Run on 2026-10-30 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a). Since hermes-agent `eb329d21ba` (named error `3cdcd412d4`, shipped in v0.22.2), `PATCH` and `DELETE /api/sessions/{id}` refuse an edit without `request_id` and `expected_revision`: 409 `client_upgrade_required` when both are missing (`hermes_cli/web_server_sessions.py:269-275` at v0.22.5 `bf0203a794`). Rename, pin, archive and delete from `HermesRESTClient` all failed on those backends. Both calls now read `GET /api/sessions/{id}/mutation-snapshot` first and send a fresh `request_id` with the snapshot's `runtime_revision` and `runtime_generation` (body for `PATCH`, query for `DELETE`), as upstream Desktop does (`apps/shared/src/session-http-mutations.ts`). `origin/main` `6bb377a51d` (2026-10-30) has the same guard.
- A backend with no snapshot route (the dashboard's catch-all 404 `No such API endpoint`) predates fencing and gets the plain edit.
- `revision_conflict` and `stale_generation` mean nothing was written: the kit re-reads and retries once with a new `request_id`. Any other refusal (`session_busy`, a second conflict) surfaces.
- A snapshot with `exists: false` throws 404 `not_found` for an edit and counts as success for a delete. A `DELETE` answering 404 `not_found` also counts as success.
- No public API change.

### Verified

- `swift test`: **559 tests / 71 suites passed** (551 on `main`). The two existing encoding tests now script the snapshot; eight new tests cover the identity in body and query, `StrictInt`-safe integer encoding, the legacy fallback, the one retry with a new `request_id`, a second conflict surfacing, `session_busy` not retried, and absent sessions.
- `python3 scripts/check-api-constraints.py`: passed.
- Live, against `hermes serve` v0.22.5 (`bf0203a794`, contract 8) in token mode with two throwaway imported sessions: the pre-fix wire shape (`PATCH {"title": …}`) answered 409 `client_upgrade_required`. A probe built on this branch then renamed, pinned, unpinned, archived, unarchived and deleted the session; deleting it again succeeded; renaming it afterwards threw 404 `not_found`. A hand-sent stale revision answered 409 `revision_conflict` and a stale generation 409 `stale_generation`, the exact strings the retry matches. Both sessions were deleted afterwards.

### Not run or pending

- The retry was not raced live against a second writer; the scripted tests cover it.
- Released as `0.6.1`; Mercury Chat adopted it in angel12/mercurychat#147.

## Push session scope (`feat/push-session-scope`, `0.6.0`)

Run on 2026-10-14 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a). This release wraps the plugin's per-device session scope (angel12/mercury-push#11, `b167d79`, released as mercury-push `v0.2.0`, `5a8d626`):
- `PushSessionScope` (`.all`, `.owned`) and `PushDevice.sessionScope`, which is nil when the plugin predates scopes or sends an unknown value.
- `HermesRESTClient.updatePushSessionScope` (PATCH with only `session_scope`), `claimPushSession` (`PUT …/devices/:id/sessions/:session_id`, both segments percent-encoded) and an optional `sessionScope:` on `pairPushDevice`.
- `PushPairing.pair(…, sessionScope:)` and `PushPairing.claimSession(server:profile:sessionID:)`. `claimSession` uses the stored pairing's device id, sends nothing when the server and profile aren't paired, and is not serialised with the mutating calls, because it changes no local state.
- Against an older plugin, `updatePushSessionScope` throws the new `PushDevicesError.featureUnsupported` (old `DevicePatch` answers 422, or the response has no `session_scope`), and `claimPushSession` throws `.pluginUnavailable`.

Every new parameter is defaulted. The new error case breaks exhaustive `switch`es over `PushDevicesError`, hence the minor bump.

### Verified

- `swift test`: **551 tests / 71 suites passed** (538 before the branch), with no warnings. The new tests cover:
  - decoding `session_scope` when present, absent or unknown;
  - the request method, path, query and body for the scope PATCH, the claim PUT (including percent-encoding) and pairing with and without a scope;
  - `featureUnsupported` for an older plugin's 422 and for a response without the field, and `.pluginUnavailable` for an unmounted claim route (404 or 405);
  - `claimSession` using the stored device id, sending nothing when unpaired, wrapping plugin errors, and throwing `storageUnavailable` before any request while the Keychain is unreadable;
  - `pair` forwarding the scope.
- `python3 scripts/check-api-constraints.py`: all three checks passed. `Fixtures/ExternalConsumer.swift` uses every new public symbol.
- `actionlint .github/workflows/*.yml`: clean.
- Hosted CI passed on the pull request (run `37659270742`, `b8c5f49`) and on `main` after the merge (run `38677130610`, `01b2906`).
- Published: merged as angel12/mercurykit#18 (`01b2906`) and tagged `0.6.0` (annotated) after `main` CI passed. A throwaway package pinned `exact: "0.6.0"` resolves to `01b2906`, builds, and calls `updatePushSessionScope`, `claimPushSession`, `PushPairing.pair(…, sessionScope:)` and `PushPairing.claimSession`.
- The client was checked against the plugin source at `b167d79`: request shapes, status codes and older-plugin behaviour all match.

### Not run or pending

- No live run with a real device or a Hermes host running mercury-push `v0.2.0`. That comes with Mercury Chat's adoption.
- Mercury Chat and Mercury Voice haven't adopted `0.6.0`.

## Push `device_id` routing (`feat/push-device-id`, `0.5.1`)

Run on 2026-09-29 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a). This release lets an app tell which Hermes server and profile a tapped notification belongs to:
- `PushPayload.deviceID` reads `mercury.device_id`, which the plugin stamps on each delivery (angel12/mercury-push#3, `dea1936`). It is nil for an empty value or a notification from an older plugin.
- `PushPairing.pairing(forDeviceID:)` returns the matching `PushPairingRecord`. It is an unsynchronised read, like `pairings()`, and returns nil when nothing matches or the Keychain can't be read yet.

It is additive: no existing public signature changed.

### Verified

- `swift test`: **538 tests / 71 suites passed** (534 before the branch), with no warnings. The 4 new tests cover:
  - decoding a stamped payload fixture in the shape the relay produces;
  - an absent or empty `device_id` becoming nil;
  - finding the server and profile for both a named profile and the launch profile, and nil for an unknown id;
  - nil while the Keychain is unreadable, then the record once it's readable again.
- `python3 scripts/check-api-constraints.py`: all three checks passed. `Fixtures/ExternalConsumer.swift` uses both new symbols.
- `actionlint .github/workflows/*.yml`: clean.
- Hosted CI passed on the pull request (run `36639343616`, `1d46809`) and on `main` after the merge (run `36639483382`, `5e81deb`).
- Published: merged as angel12/mercurykit#16 (`5e81deb`) and tagged `0.5.1` (annotated) after `main` CI passed. A throwaway package pinned `exact: "0.5.1"` resolves to `5e81deb`, builds, and calls `PushPayload.deviceID` and `PushPairing.pairing(forDeviceID:)`.
- The deployed relay at `https://mpns.angelsolutionsnm.com` runs `dea1936` and accepts a stamped event: a bogus credential gets `401`, not `422`. The plugin is installed on a Hermes host and reports the relay as reachable.

### Not run or pending

- No live run with a real device: no app has paired yet. That comes with Mercury Chat's adoption.
- Mercury Chat and Mercury Voice haven't adopted `0.5.1`.

## Mercury Push pairing (`feat/push-pairing`, `0.5.0`)

Run on 2026-09-29 on macOS 26.7.1 (arm64), Swift 6.4 / Xcode 27.0 (27A266a). This release adds protocol-only Mercury Push support:
- `PushPayload` / `PushRoute`
- `PushRelayClient`
- `HermesRESTClient` methods for the `mercury_push` plugin's `/devices` routes
- `PushPairingStore`
- the `PushPairing` actor

It is additive: no existing public signature changed. The new internal helpers are `HermesHTTP.load` and `HermesRESTClient.performAuthenticatedRaw`. The wire contracts are checked against angel12/mercury-push `main` at `67e6f8f`, which includes angel12/mercury-push#2 (`?profile=` scoping).

### Verified

- `swift test`: **534 tests / 71 suites passed** (477 / 66 on `main` before the branch), with no warnings. The 57 new push tests use a stateful fake relay and plugin on `RoutedHTTPServer`, plus an in-memory Keychain (no network, no real Keychain):
  - The payload fixtures are generated by the relay's own `apns_request()`.
  - They cover every recovery rule in the design:
    - a relay `401` clears the installation and pairings and then registers again, including the case where registration then fails;
    - an expired pairing code gets one retry;
    - an installation the relay has pruned is re-registered;
    - `syncPairing` drops pairings that are missing or inactive;
    - `unpair` removes the record locally when Hermes can't be reached;
    - `unpairAll` keeps the device token.
  - Concurrency: two concurrent `updateDeviceToken` calls register exactly once. This test fails without the FIFO gate.
  - An unreadable Keychain (`errSecInteractionNotAllowed`) makes no `POST /v1/installations` and leaves the stored item unchanged. The next call PUTs to the existing installation.
  - A password-mode `401` refreshes once and retries with the rotated token, and a second `401` gives `.unauthorized`.
  - Secrets and pairing codes are absent from `description`, `debugDescription`, `dump` and `Mirror`.
- Every plugin error body the kit maps was read from mercury-push's `plugin/api.py`: 502 `relay_error`, 503 `relay_url_invalid`, 404 `device_not_found` / `profile_not_found`, 400 `invalid_profile` and 409 `plugin_not_enabled`. Hermes' own plugin gate and SPA fallback were read too: a 404 or 405 without a plugin code means `.pluginUnavailable`. The relay's error bodies and `isoformat()` timestamps were read from `relay/app.py`.
- `python3 scripts/check-api-constraints.py`: all three checks passed. `Fixtures/ExternalConsumer.swift` compiles against every new public symbol.
- `actionlint .github/workflows/*.yml`: clean.
- Hosted CI passed on the pull request (run `36627787616`, `cd336a6`) and on `main` after the merge (run `36628001964`, `21d6afa`).
- Published: merged as angel12/mercurykit#14 (`21d6afa`) and tagged `0.5.0` (annotated) after `main` CI passed. A throwaway package pinned `exact: "0.5.0"` resolves to `21d6afa`, builds, and constructs `PushPairingStore`, `PushPairing` and `PushRelayClient`.
- The relay itself was checked live on 2026-09-29, before this release, at `https://mpns.angelsolutionsnm.com`:
  - APNs accepted the provider key for both bundle IDs in sandbox and production. A fake token got `BadDeviceToken`, not `InvalidProviderToken`.
  - A 16-step API walk over HTTPS through Nginx Proxy Manager passed.

### Not run or pending

- No live run of the kit against the deployed relay and a real Hermes host. That, and a real device token, come with Mercury Chat's adoption.
- Mercury Chat and Mercury Voice haven't adopted `0.5.0`.

## Upstream parity branch (`fix/upstream-parity-9a0a162536`)

Run on 2026-09-27 on macOS (arm64); the toolchain wasn't recorded then. `swift test` and the API constraints were re-run on 2026-09-29 against the tagged code on macOS 26.7.1, Swift 6.4 / Xcode 27.0 (27A266a). Upstream hermes-agent audited from `59004a6235` to `origin/main` head `9a0a162536` (1,672 commits, fetched fresh, read through `git show`/`git diff`/`git archive` against the ref, never a checkout). `DESKTOP_BACKEND_CONTRACT` is still 8. The newest release tag, `v2026.9.24` (`f97608f178`), predates the changes below; they ship only in the `v0.21.4+canary.20260926*`/`20260927*` canaries.

### Verified

- `apps/shared/src/gateway-contract.openrpc.json` diffed with `$ref`s resolved: no method, server request or notification removed. Added: `session.archive` and `projects.changed`. Of the 59 methods and notifications the kit names, only `session.create`, `session.resume`, `projects.tree` and `projects.project_sessions` changed, all additively (`cwd_explicit`, `inline_images`, `ProjectTreeLane.isGit`, `StoredSessionRow.continuation_kind`). `subagent.list`, `plugins.manage` and `preview.act` changed too; the kit doesn't use them. The REST routers the kit calls (`audio`, `sessions`, `profiles`, `status`, `chat_ws`, `dashboard_auth`) and `tui_gateway/session_history.py` diffed too.
- `session.create` sends `cwd_explicit: true` with every `cwd`. Since hermes-agent `a9972dc3f9` a named profile's `terminal.cwd` replaces a `cwd` sent without it, which would move Mercury Chat's "New Session" in a project into the profile's directory. Backends from before `66bc259712` refuse the key with 4000 (and don't override the cwd), so the kit resends without it, only when the 4000 names `cwd_explicit`. `aCwdIsSentAsAnExplicitPick` and `anOlderBackendGetsTheCwdWithoutTheFlag` failed before the change; `noCwdSendsNoFlag` and `anotherUnknownKeyIsNotRetried` pin the edges.
- Param-key audit with `tui_gateway.contracts.registry.validate_params`: `session.create` `{cols, source, cwd, cwd_explicit, profile, title}` passes at `9a0a162536` and is refused at `59004a6235` with the message the fallback matches; the same params without `cwd_explicit` pass at both.
- Docs only: `session.delete` answers 4023 and `DELETE /api/sessions/{id}` answers 409 while a live turn or compression owns the row (hermes-agent `40523600b0`). The kit already surfaces both as errors.
- `swift test`: **477 tests / 66 suites passed** (473 / 65 on `main`).
- `python3 scripts/check-api-constraints.py`: passed on 2026-09-27. On Swift 6.4 the script can't find the module: SwiftPM's new build system puts `MercuryKit.swiftmodule` directly in `--show-bin-path` (`.build/out/Products/Debug`), not in its `Modules/` subfolder. With the path corrected (a scratch copy, not committed), all three checks passed on 2026-09-29. Hosted CI's Swift 6.1 isn't affected.
- Hosted CI: passed on the pull request (run `36452065056`, `1942b50`) and on `main` after the merge (run `36489713027`, `c49cfc8`).
- Published: merged as angel12/mercurykit#11 (`c49cfc8`) and tagged `0.4.1` (annotated) after `main` CI passed. A throwaway package pinned `exact: "0.4.1"` resolves to `c49cfc8`.
- Live check on 2026-09-29, Xcode 27.0 (27A266a), against `hermes serve` at hermes-agent `5eb1381f39` (contract 8; `9a0a162536..5eb1381f39` leaves the `cwd_explicit` handling alone and changes only `session.set_hidden` and `session.undo` among the kit-adjacent contracts, neither of which the kit calls). With a throwaway named profile whose `terminal.cwd` was a scratch folder, a MercuryKit `0.4.1` probe got: `createSession(cwd: project, profile:)` → the project folder; the pre-`0.4.1` wire shape (no `cwd_explicit`) → the profile's folder, reproducing the bug; `createSession(profile:)` with no cwd → the profile's folder. The profile was deleted and its identity purged afterwards.
- Mercury Chat adopted `0.4.1` in angel12/mercurychat#142 (`beab44e`): ChatCore 178 tests and `MercuryTests` 169 tests passed, `Mercury` built for generic macOS, iOS Simulator and visionOS Simulator against `c49cfc8`, and it launched on the iPhone 17 Pro simulator (iOS 26.5).

### Not run or pending

- The Chat app itself wasn't connected to the live server (the session token has to be entered by hand); the live check above drove the kit directly.
- Not wrapped (optional, no compatibility impact): `session.archive` (the kit archives through `PATCH /api/sessions/{id}`), `session.resume`/`GET /api/sessions/{id}/messages` `inline_images=false`, `projects.changed`, and the sidebar route's new `failed`/`profiles_failed` slices (the kit reads `/api/profiles/sessions`, not `/sidebar`).

## Upstream parity branch (`fix/upstream-parity-59004a6235`)

Run on 2026-09-25, macOS 26.7 (arm64), Swift 6.3.3 / Xcode 26.6 (17F113). Upstream hermes-agent audited from `67f7e1d6b3` to `upstream/main` head `59004a6235` (2,655 commits, fetched fresh, read through `git show`/`git diff` against the ref, never a checkout). `DESKTOP_BACKEND_CONTRACT` is still 8.

### Verified

- `apps/shared/src/gateway-contract.openrpc.json` diffed between the two commits: no method, server request or notification removed or changed. Added: `session.branch_stored`, `session.branch_whole`, `MessageCompletePayload.response_transformed`, and `TranscriptMessage.content` / `tool_call_id`. The REST routers the kit calls (`audio`, `sessions`, `profiles`, `status`, `chat_ws`, `dashboard_auth`) and `tui_gateway/session_history.py` diffed too.
- `TranscriptMessage` reads the Codex commentary projection (hermes-agent `b066034eaf`): `reasoning` prefers `display_reasoning` (empty included), and `commentary` holds `display_commentary`. `prefersDisplayReasoningProjection`, `emptyDisplayReasoningHidesRawReasoning` and `readsDisplayCommentary` failed before the change. `gatewayEditToolRowKeepsItsResult` passed before it: it pins the existing behaviour for the edit-tool `content` the gateway now ships.
- `session.steer` doc: an idle session now answers `"rejected"` (hermes-agent `0641ee1dcd`), which the kit already returns as false. No code change.
- `swift test`: **473 tests / 65 suites passed** (469 / 65 on `main`).
- `python3 scripts/check-api-constraints.py`: passed.
- Hosted CI: passed on the pull request (run `36151599489`, `e97f1da`) and on `main` after the merge (run `36153370980`, `bd43e91`).
- Published: merged as angel12/mercurykit#9 (`bd43e91`) and tagged `0.4.0` after `main` CI passed.

### Not run or pending

- No live backend check. Mercury Chat adopted `0.4.0` later, in angel12/mercurychat#141.
- Not wrapped (optional, no compatibility impact): `session.branch_whole` / `session.branch_stored`, `/api/health` `displayVersion`, `/api/status` `shared_profile_warning`. `response_transformed` and `display_kind: "failed_turn"` are reducer rules for the apps.

## Privacy manifest branch (`feat/privacy-manifest`)

Run on 2026-09-24, macOS 26.7 (arm64), Swift 6.3.3 / Xcode 26.6 (17F113). For angel12/mercurychat#100: Apple requires an SDK to declare its own required-reason API use in a privacy manifest it ships, and the consuming app's manifest doesn't cover it.

### Verified

- Audit of `Sources/` against Apple's required-reason list (UserDefaults, file timestamps, system boot time, disk space, active keyboards): the only use is `ProcessInfo.processInfo.systemUptime`, `HermesConnection`'s default `now` clock, which only measures how long a connection has been failing. `KeychainTokenStore` mentions UserDefaults only in a doc comment.
- `Sources/MercuryKit/PrivacyInfo.xcprivacy` declares `NSPrivacyAccessedAPICategorySystemBootTime` with reason `35F9.1` (elapsed time between in-app events), no tracking, no tracking domains and no collected data. It ships through `resources: [.copy("PrivacyInfo.xcprivacy")]`. `plutil -lint` passed.
- `swift test`: **469 tests / 65 suites passed** (466 / 64 before the branch). The new `PrivacyManifestTests` checks the declared reasons, the no-tracking and no-collection keys, and that the built `MercuryKit_MercuryKit.bundle` contains the manifest and matches the source. All three failed before the manifest existed.
- `python3 scripts/check-api-constraints.py`: passed.
- Mercury Chat built against the branch through a local path override, then against the tagged `0.3.1`, for iOS Simulator, macOS and visionOS Simulator: each `Mercury.app` contains `MercuryKit_MercuryKit.bundle/PrivacyInfo.xcprivacy` (under `Contents/Resources/…/Contents/Resources/` on macOS) next to the app's own manifest.
- Hosted CI on GitHub's `macos-15-arm64` image (version `20260907.0337.1`) with Xcode 16.4 / Swift 6.1.2: **469 tests passed**, and `check-api-constraints.py` passed. That was on the pull request (run `35954702813`, `e99690f`) and on `main` after the merge (run `35954852790`, `4eda260`).
- Published: merged as angel12/mercurykit#7 (`4eda260`) and tagged `0.3.1` after `main` CI passed.

### Not run or pending

- No archive, Xcode privacy report (Organizer only) or App Store upload.
- Not run for this branch: `actionlint` (the workflows are unchanged), the clean-`.build` warning check, and standalone generic iOS / visionOS package builds. The Chat builds above compiled the kit for those platforms.

## Profile editor branch (`feat/profile-editor`)

Run on 2026-09-23, macOS 26.7 (arm64), Swift 6.3.3 / Xcode 26.6 (17F113). Upstream hermes-agent audited at `520fead094`, then extended the same day to `upstream/main` head `67f7e1d6b3` (fetched fresh; `git log --oneline 520fead094..67f7e1d6b3` is a single `fmt(js)` commit), both read from exported trees (`git archive`), never a checkout.

### Verified

- `swift test`, from a clean `.build`: **466 tests / 64 suites passed** (453 / 63 on `main`).
- `swift build` and `swift build --build-tests`, from a clean `.build`: no warnings.
- `python3 scripts/check-api-constraints.py`: passed.
- `actionlint .github/workflows/*.yml`: passed with no findings.
- Generic iOS Simulator and generic visionOS Simulator `xcodebuild` package builds, unsigned: both succeeded.
- Param-key audit: `profiles.describe {name}`; `profiles.configure` with `{name, soul}`, the maximal shape (`name`, `soul`, `description`, `model`, `provider`, `confirm_expensive_model`, `disabled_skills`, `enabled_toolsets`, `enabled_mcp_servers`), `{name, enabled_mcp_servers: []}` and `{name, soul, disabled_skills: []}`; and `model.options {profile}` all pass `tui_gateway.contracts.registry.validate_params` at `520fead094` **and again at `67f7e1d6b3`**, unchanged.
- Result-shape audit: the test fixtures `described`, `appliedAll`, the confirm reply (`aGuardedModelAsksForConfirmation`) and the `{"ok": false, ...}` reply (`aFailedSectionIsReported`) validate against `ProfilesDescribeResult` / `ProfilesConfigureResult`. `inventory`, with its one deliberately invalid provider row (`{"name": "no slug, skipped"}`) removed, validates against `ModelOptionsResult`. That row exists in the test fixture to prove the kit skips provider rows without a `slug`, by design: `ModelOptionsResult.providers[].slug` is required by the contract (confirmed by re-validating the fixture with the row left in, which fails with `providers.2.slug: Field required`), so a row without one is not a valid provider and the kit is right to drop it rather than surface it. Re-run at `67f7e1d6b3` with identical results.
- Upstream drift `16fe260aab..520fead094` (8 commits, all `fix(desktop)`/`fix(agent)`) **and extended to `16fe260aab..67f7e1d6b3`** (9 commits total, the 9th being a `fmt(js)` merge-formatting commit; none touch `tui_gateway/contracts`): the JSON schemas of all 62 contracts the kit uses (every method, event and server request named in `Sources/`, now including `profiles.describe` and `model.options`) are unchanged at both `520fead094` and at head `67f7e1d6b3`. `METHODS`/`EVENTS`/`SERVER_REQUESTS` totals are identical (235 / 73 / 13) at `16fe260aab`, `520fead094` and `67f7e1d6b3`, and no method, event or server request was added or removed upstream across the whole range, so there is nothing new the kit doesn't use to report.
- Mutation check, by hand and then reverted: dropping empty-array handling in `ProfileChanges.params(name:)` fails `anEmptyListIsSent` and `everySectionMapsToItsDeclaredKey`; returning an empty `failedSections` fails `aFailedSectionIsReported`. Both mutations were reverted and the suite re-passed.
- Hosted CI on GitHub's `macos-15-arm64` image (version `20260828.587`) with Xcode 16.4 / Swift 6.1.2: **466 tests passed** with no compiler warnings, and `check-api-constraints.py` passed. That was on the pull request (run `35917919465`, `d5ead82`) and on `main` after the merge (run `35918121542`, `478b021`).
- Published: merged as angel12/mercurykit#5 (`478b021`) and tagged `0.3.0`.
- Live, through Mercury Chat's Advanced editor (angel12/mercurychat#87) against `hermes serve` 0.21.4 on test profiles that were then deleted: `describeProfile`, `modelInventory(profile:)`, and `configureProfile` with `soul`, `disabled_skills` and a `model` + `provider` pin. Each change reached disk and read back through `describeProfile`.
- That check found an upstream bug: once any named profile exists, the multiplexing gateway makes `profiles.describe` report every toolset `enabled: false`. It reads `XAI_API_KEY` inside `_get_platform_tools` without a secret scope, and `_describe_toolsets` swallows the resulting `UnscopedSecretError` as an empty set. The kit decodes what the server sends, so `ProfileDescription.toolsets` all read disabled in that state; Chat keeps toolsets read-only while every one reads disabled. The same code is on upstream `main` at `36d2229e38`.

### Not run or pending

- Not exercised live: `enabled_toolsets`, `enabled_mcp_servers` and the `confirm_expensive_model` handshake (no guarded model or MCP servers on the test machine). They're covered by request-capture tests.

## Profile creation branch (`feat/profiles-create`)

Run on 2026-09-23, macOS 26.7 (arm64), Swift 6.3.3 / Xcode 26.6 (17F113). Upstream hermes-agent `main` at `16fe260aab`, read from an exported tree (`git archive`), never a checkout.

### Verified

- `swift test`: **453 tests / 63 suites passed** (445 / 62 before the branch).
- `swift build` and `swift build --build-tests`, from a clean `.build`: no warnings.
- `python3 scripts/check-api-constraints.py`: passed. `Fixtures/ExternalConsumer.swift` calls `createProfile`, `ProfileCreateOptions`, `CreatedProfile` and the new error codes without `@testable`.
- `actionlint .github/workflows/*.yml`: passed with no findings.
- Generic iOS Simulator and generic visionOS Simulator `xcodebuild` package builds, unsigned: both succeeded with no warnings.
- Mutation check, by hand and then reverted: dropping explicit `false` options fails `anExplicitFalseIsSent` and `everyOptionMapsToItsDeclaredKey`.
- Param-key audit: `profiles.create {name}`, `{name, mirror_credentials: false}` and the maximal set (`name`, `description`, `clone_from`, `clone_all`, `clone_channels`, `no_skills`, `no_alias`, `soul`, `model`, `provider`, `share_auth`, `mirror_credentials`) all pass `validate_params`. Results with `mirrored.auth` `true`, `false` and `"shared"` validate against `ProfilesCreateResult`, and the contract rejects any other `auth`, as the decoder does.
- Error codes, from `tui_gateway/methods_profiles.py`: 4061 name required, 4062 invalid or taken name or missing `clone_from` (the message says which), 5062 anything else.
- Upstream drift `9fe737aef2..16fe260aab` (661 commits): the JSON schemas of all 62 contracts the kit uses (every method, event and server request named in `Sources/`, plus `profiles.create`) are unchanged. Upstream added a `display.*` method family and a `display.install.sudo` server request, which the kit doesn't use; it leaves that request for other clients.

- Hosted CI on GitHub's `macos-15-arm64` image (version `20260828.587`) with Xcode 16.4 / Swift 6.1.2: **453 tests passed** with no compiler warnings, and `check-api-constraints.py` passed. That was on the pull request (run `35908340797`, `3156736`) and on `main` after the merge (run `35908733305`, `b165d20`).
- Published: merged as angel12/mercurykit#4 (`b165d20`) and tagged `0.2.0`.
- Live, through Mercury Chat's New Bot flow (angel12/mercurychat#85) against `hermes serve` 0.21.4: `createProfile` created a profile with a composed SOUL, a description, `clone_from: "default"` and `share_auth: true`, all confirmed on disk. The test profile was then deleted.

### Not run or pending

- Nothing outstanding for this release.

## Bot Mode parity branch (`feat/bot-mode-parity`)

Run on 2026-09-22, macOS 26.7 (arm64), Swift 6.3.3 / Xcode 26.6 (17F113). References: Chat `f94bfaf` (Bot Mode PRs #78, #79 over `44abd62`), upstream hermes-agent `main` at `9fe737aef2`, read from an exported tree (`git archive`), never a checkout.

### Verified

- `swift test`: **445 tests / 62 suites passed** (401 / 56 before the branch).
- `swift build` and `swift build --build-tests`, from a clean `.build`: no warnings.
- `python3 scripts/check-api-constraints.py`: passed. `Fixtures/ExternalConsumer.swift` calls every Bot Mode type, property and method without `@testable`, and extends `BotChatPolicy` from outside the module. Making `metaWriteOutcome` internal fails the check (run by hand, then reverted).
- `actionlint .github/workflows/*.yml`: passed with no findings. The branch does not change the workflows.
- Generic iOS Simulator and generic visionOS Simulator `xcodebuild` package builds, unsigned: both succeeded with no warnings. These are builds, not simulator execution.
- Hosted CI on GitHub's `macos-15-arm64` image (release `20260907.0337`) with Xcode 16.4 / Swift 6.1.2, an older toolchain than the local run: **445 tests passed** with no compiler warnings, and `check-api-constraints.py` passed. That was on the pull request (run `35815107162`, `ff33536`) and on `main` after the merge (run `35815259895`, `58d303f`).
- Published: merged as angel12/mercurykit#2 (`58d303f`) and tagged `0.1.0`.
- Mutation check, run by hand and then reverted: making `findCanonicalBotChat` swallow request errors into `nil` fails all three fail-closed cases in `BotModeRPCTests`.
- Cron tool failures: `cron.manage` passes the cron tool's JSON through, so a failure such as an unknown job id arrives as a successful RPC result with `success: false` and `error` (`tool_error` in `tools/cronjob_tools.py`). `listCronJobs`, `setCronJobEnabled` and `removeCronJob` throw `CronManageError` on an explicit `success: false`; a result without `success` (optional in `CronManageResult`) is not a failure. This is a deliberate change from Chat's embedded kit, which returned normally. Before the check was wired in, all four `toolLevelFailureThrows` cases failed. Chat's three call sites already catch and show `errorDescription`, so the app needs no change.
- `CronJob.displayName` strips the `[bot:<name>]` tag case-insensitively, matching `belongsToBot` and the desktop's `BOT_TAG_RE` (`/i`). Chat's embedded kit only stripped a lowercase `[bot:`, so `[Bot:x] y` belonged to bot x but displayed with its tag.
- Upstream rules, confirmed at `9fe737aef2` and cited in doc comments:
  - `"Bot Chat"` is `BOT_CHAT_TITLE` in `tools/bot_mode_probe.py`, used by `agent/system_prompt.py`, `agent/turn_context.py`, `cron/scheduler_delivery.py` and `session.list`'s title lookup.
  - `hermes-bots` is the `ui_meta` key read by `tools/bot_mode_probe.py` and `hermes_cli/profiles.py` and written by the desktop plugin (`apps/desktop/src/plugins/hermes-bots/data.ts`).
  - `[bot:<name>]` is `BOT_TAG_RE` in `apps/desktop/src/plugins/hermes-bots/cron.tsx`, documented in `website/docs/user-guide/bot-mode.md` and in the `cron.manage` handler.
- Param-key audit: every params object the Bot Mode calls send, at its maximal key set, passes `tui_gateway.contracts.registry.validate_params` on `9fe737aef2`:
  - `profiles.list {include_sessions}`
  - `session.list {profile, title, include_hidden, limit}`
  - `session.compress {session_id}`
  - `profiles.get_asset {name, asset}`
  - `profiles.set_asset {name, asset, data}` and `{name, asset, clear}`
  - `profiles.configure {name, ui_meta, ui_meta_expected_revisions}`, with and without the revisions
  - `cron.manage {action, include_disabled, profile}` and `{action, name, profile}` for pause, resume and remove

  The tests pin that the CAS revision is sent as a JSON integer, which upstream requires (`isinstance(wanted, int)`).
- Result-shape audit: these validate against the result models:
  - `profiles.list` rows with `ui_meta`, `ui_meta_revisions`, `last_session`, `canonical_session` and `worker_session`, and a bare row;
  - `profiles.configure` applied and CAS-conflict results;
  - `profiles.get_asset` found and absent;
  - `profiles.set_asset` stored and cleared;
  - `session.compress` compressed and pending;
  - `session.list` title-lookup and empty results;
  - `cron.manage` list, pause/resume and tool-failure results.

  `cron.changed` is a declared event. Fields the decoders read that upstream does not declare:
  - `session.list` rows (`SessionListRow`, closed) have no `root_title` or `last_active`. `findCanonicalBotChat` therefore matches on `title`, which on the title lookup is the root row's title, and its stub's `lastActive` is always nil.
  - `CronJobRow` (open) declares `job_id`, `prompt_preview` and ISO string timestamps. The `id`, `prompt` and epoch-second fallbacks are for older stores.
- Upstream drift `d3b25b52ad..9fe737aef2` (10 commits): no change to `tui_gateway/contracts`, `server_requests.py` or events.
  - The `gateway.standalone` topology work keeps standalone profiles servable for profile-scoped calls (`launch_profile_policy.py`).
  - Connection operations gained the `plugin` and `skill` kinds (`tools/connectors/contract.py`). `ConnectionRequest.kind` is a `String`, so they decode.
  - No kit change was needed.
- Test drift: in `70633d3..f94bfaf` only `BotRosterTests.swift` changed under Chat's `MercuryKitTests`. Every other Chat kit test name exists in MercuryKit except the five live-Keychain tests the inventory already records as replaced.
- Chat compatibility, in a throwaway clone of Chat `f94bfaf` with `Sources/MercuryKit` replaced by this branch and `extension BotChatPolicy { public static func isCompactCommand(_:) }` (Chat's code, verbatim) added to ChatCore:
  - `swift build --target ChatCore`, from clean: no errors or warnings.
  - ChatCoreTests: **95 tests / 6 suites passed**. With Chat's two `isCompactCommand` tests moved into ChatCoreTests: 97 / 7 passed. Chat's own kit-test copy was excluded. It has the 12 known errors plus 9 from its `isCompactCommand` cases, which move to ChatCore.
  - App sources (`Mercury/**/*.swift`, including `BotViews.swift`, `BotEditViews.swift`, `SidebarView.swift`, `AppModel.swift` and `ChatController.swift`) typechecked on macOS with `swiftc -typecheck` against the built modules. The branch adds **no errors and no warnings**. The final diagnostics are identical to Chat `44abd62` typechecked against MercuryKit `main` with the same shims.
  - Known errors, pre-existing adoption work, shimmed in the throwaway copies only:
    - the seven recorded below: five in `AppModel.swift` and two `rpcError` patterns in `ChatController.swift`;
    - an **eighth not previously recorded**: `StatusViews.swift` switches over `ConnectionPhase` without `.refused(reason:)`. It reproduces with Chat `44abd62` + MercuryKit `main`. The earlier check stopped before reaching that file.
  - Known warnings: eight deprecations. They are the seven recorded below, plus `builtAgainstDesktopContract` in `StatusViews.swift`, which went unrecorded for the same reason.

### Not run or pending

- No live-backend, app-build, Chat or Voice cutover, or rollback verification. The Chat migration is planned separately.
- App typecheck on iOS or visionOS SDKs (macOS only, as before).
- Independent review. The branch was merged by the maintainer.

## Contract 7/8 parity branch (`feat/contract-7-parity`)

Run on 2026-09-22, macOS 26 (arm64), Swift 6.3.3 / Xcode 17F113. References: Chat `44abd62b`, Voice `b403c5e`, upstream hermes-agent `main` at `d3b25b52ad` (desktop contract 8; `git ls-remote` confirmed nothing newer).

### Verified

- `swift test`: **401 tests / 56 suites passed** (baseline before the branch: 308 / 50). The full run takes about 1.2 s. No loopback test waits out the 5 s capabilities timeout, because the helper auto-answers by default.
- `swift build` and `swift build --build-tests`: no warnings.
- `python3 scripts/check-api-constraints.py`: passed. `Fixtures/ExternalConsumer.swift` now calls the contract-7 API without `@testable`, and VoiceClientConfig still rejects Encodable and Decodable.
- `actionlint .github/workflows/*.yml`: passed with no findings (run by the maintainer on this machine). The branch does not change the workflows.
- Generic iOS Simulator and generic visionOS Simulator `xcodebuild` package builds, unsigned: both succeeded. These are builds, not simulator execution.
- Mutation checks, run by hand and then reverted:
  - Resetting the reconnect counters before the handshake (the mercury-voice #126 ordering) fails both give-up-rule cases of `handshakeDropsCountTowardTheGiveUpRule`.
  - Broadcasting capabilities replies from the loopback helper fails `aHeldReplyReachesOnlyTheSocketThatAsked`.
- Param-key audit: every params object MercuryKit sends, at its maximal key set, validated with `tui_gateway.contracts.registry.validate_params` on `upstream/main` and on `70f5dc5f46^` (the last contract-7 tree). All keys are declared on both, and the server-request result shapes (`{choice, all?}`, `{answer}`, `{answers}`, `{}`, `{value}`) validate. The only difference is `connection.respond`: each tree accepts only its own shape (`owner` on 8, `session_id` on 7), and the kit picks the shape by `desktopContract`. The removed methods (`clarify.respond`, `sudo.respond`, `secret.respond`, `mcp.setup.respond`) have no contract, so they answer -32601.
- Chat compatibility, in a throwaway clone of Chat `44abd62b` with its `Sources/MercuryKit` replaced by this branch:
  - `swift build --target ChatCore`: clean build, no errors or warnings.
  - Chat's ChatCoreTests: **95 tests / 6 suites passed**. Chat's own kit-test copy (`MercuryKitTests`) was excluded. It fails to compile with 12 errors, and the identical 12 errors occur with Chat `70633d3` against MercuryKit `main`, so they predate this branch.
  - App sources (`Mercury/*.swift`) typechecked on macOS with `swiftc -typecheck` against the built modules. The branch adds **no errors** and 7 deprecation warnings: `builtAgainstDesktopContract` twice in `AppModel.swift`, and `respondMcpSetup`, `respondClarify`, `respondClarifyQuestion`, `respondSudo` and `respondSecret` in `ChatController.swift`. Seven errors appear with and without the branch: five in `AppModel.swift` (injected Keychain `service:`, throwing Keychain calls, the three-element `rpcError`) and two in `ChatController.swift`. They are pre-existing adoption work. They were shimmed in the throwaway copy only, to reach the later files.

### Not run or pending

- No live-backend, app-build, Chat or Voice cutover, or rollback verification. These belong to each app's adoption PR.
- Independent review. The branch was merged by the maintainer.

Since done: published as angel12/mercurykit#1 (`0f16659`). Hosted CI on `macos-15-arm64` with Xcode 16.4 / Swift 6.1.2 passed 401 tests on the pull request (run `35808872117`) and on `main` (run `35808960773`).

## Earlier candidate

### Raoden execution

- Full `swift test`: **308 tests / 50 suites passed**, exit 0. Latest full-run log: `/Users/hermes/.hermes/profiles/raoden/cache/mercurykit-codex-green.log`.
- `python3 scripts/check-api-constraints.py`: passed. Builds the module; ordinary external consumer imports and calls HTTPErrorDetail.load/displayed; separate compilation attempts reject VoiceClientConfig Encodable and Decodable for the required conformance diagnostics. CI invokes the same script.
- `actionlint .github/workflows/mercurykit-tests.yml`: passed.
- Generic iOS Simulator Xcode package build: passed, unsigned. Log: `/Users/hermes/.hermes/profiles/raoden/cache/mercurykit-ios-build.log`.
- visionOS Simulator SDK typecheck: passed. Generic visionOS Xcode build remains blocked by the missing visionOS platform component. Typechecking is not simulator execution.

### Independent reviews

**Grok:** independently passed 306 tests / 49 suites on an earlier candidate. Found missing voiceConfig and event constants; both fixed, with VoiceAPICompletenessTests. His reviewed endpoint/replay/snapshot/session/model areas were source-complete. Follow-up acceptance of corrections and inventory is pending. Report: `/Users/hermes/Projects/mercurykit-review-grok.md`.

**Codex:** independent clean run passed **308 tests / 50 suites**, actionlint, iOS and visionOS SwiftPM SDK builds, selected ChatCore/VoiceEngine source typechecks, and external consumer fixture. No unresolved source-level security/lifecycle/selected-consumer compatibility defect at fingerprint `42ddb294ab4325fa81ee086a469a85780310d609988b84f12bcce90cc65ff44a`. Report: `/Users/hermes/Projects/mercurykit-review-codex.md`. Acceptance was conditional on documentation, inventory and negative compile checks. Those artifacts are now added/updated; refreshed acceptance remains pending. The workflow/fixture additions postdate that fingerprint; do not represent the older review as unconditional acceptance of the new candidate.

### Inventory and resolved findings

`docs/test-movement-inventory.md` maps every baseline kit test/helper file to a destination or explicit consumer-retention/replacement rationale. Selected Chat `70633d3af7630cff96589a17adbea1f196ffc487`; selected Voice `3792ac146e0299c17295f928661b7339bb625510`.

- voiceConfig GET method and profile-scoped request capture added.
- Voice resume-progress/reclaimed event constants and public symbol tests added.
- HTTPErrorDetail type/load/displayed made public; other helpers remain non-public. External consumer fixture reproduced failure before the fix and passed afterward.
- VoiceClientConfig remains non-Codable, now enforced by positive-import and intended negative compilation checks in CI.

### Remaining gates

- Refreshed reviewer acceptance of corrections/documentation/test inventory.
- ~~Authorized publication and actual GitHub-hosted CI execution.~~ Done: hosted CI on `macos-15-arm64` with Xcode 16.4 / Swift 6.1.2 passed 308 tests on `main` at `c32e682` (run `34304222649`, 2026-09-09).
- Generic visionOS Xcode build when the platform component is available; SDK build/typecheck evidence is separate.
- All app cutover, app-build, live-server and rollback gates remain separate future work.
