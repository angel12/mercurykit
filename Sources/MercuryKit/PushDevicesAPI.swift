import Foundation

/// Which event kinds a paired device receives. Every kind defaults to on.
public struct PushPreferences: Sendable, Equatable, Codable {
    public var approval: Bool
    /// Questions and password prompts. Plugins from before `input_needed` ignore it and never send one.
    public var inputNeeded: Bool
    public var responseReady: Bool
    public var turnFailed: Bool
    public var taskDone: Bool
    public var cron: Bool

    public init(
        approval: Bool = true, inputNeeded: Bool = true, responseReady: Bool = true, turnFailed: Bool = true,
        taskDone: Bool = true, cron: Bool = true
    ) {
        self.approval = approval
        self.inputNeeded = inputNeeded
        self.responseReady = responseReady
        self.turnFailed = turnFailed
        self.taskDone = taskDone
        self.cron = cron
    }

    /// Apps store this as JSON: a value saved before a kind existed must still decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) throws -> Bool { try container.decodeIfPresent(Bool.self, forKey: key) ?? true }
        self.init(
            approval: try flag(.approval), inputNeeded: try flag(.inputNeeded),
            responseReady: try flag(.responseReady), turnFailed: try flag(.turnFailed),
            taskDone: try flag(.taskDone), cron: try flag(.cron))
    }

    /// Missing or non-boolean keys default to `true`; unknown keys are dropped.
    init(json: JSONValue?) {
        func flag(_ key: String) -> Bool { json?[key]?.boolValue ?? true }
        self.init(
            approval: flag("approval"), inputNeeded: flag("input_needed"), responseReady: flag("response_ready"),
            turnFailed: flag("turn_failed"), taskDone: flag("task_done"), cron: flag("cron"))
    }

    var json: JSONValue {
        .object([
            "approval": .bool(approval), "input_needed": .bool(inputNeeded), "response_ready": .bool(responseReady),
            "turn_failed": .bool(turnFailed), "task_done": .bool(taskDone), "cron": .bool(cron),
        ])
    }
}

/// Which sessions in its profile notify a paired device.
public enum PushSessionScope: String, Sendable, Equatable, Codable {
    /// Every session in the profile (the default).
    case all
    /// Only sessions this device claimed last (`claimPushSession`), plus sessionless broadcasts and tests.
    case owned
    /// As `owned`, plus every other session while the user is away from their computer. A plugin
    /// from before this scope refuses it: `pairPushDevice` with HTTP 422, `updatePushSessionScope`
    /// with `.featureUnsupported`.
    case ownedOrAway = "owned_or_away"
}

/// An ActivityKit Live Activity that shows one session's turn, for the plugin to keep up to date.
/// Its pushes can't be encrypted: the relay and Apple can read the state and when the turn began.
public struct PushLiveActivity: Sendable, Equatable {
    /// What a running turn is doing. The plugin sends the endings itself.
    public enum State: String, Sendable, Equatable {
        case working
        /// Hermes waits for an approval.
        case approval
        /// Hermes waits for an answer or a password.
        case answer
    }

    /// The app's own id for the activity: 1 to 64 letters, digits and hyphens. Make it random.
    public let id: String
    /// The activity's push token as lowercase hex (`PushPairing.hexToken`), not the device's.
    public let token: String
    public let sessionID: String
    /// What the activity shows now, in case the plugin hasn't seen this turn.
    public let state: State
    /// When the turn began, by this device's clock.
    public let since: Date

    public init(id: String, token: String, sessionID: String, state: State, since: Date) {
        self.id = id
        self.token = token
        self.sessionID = sessionID
        self.state = state
        self.since = since
    }
}

/// A device paired with one Hermes profile, as the plugin reports it (credentials never leave Hermes).
public struct PushDevice: Sendable, Equatable {
    public let deviceID: String
    public let deviceName: String
    public let preferences: PushPreferences
    public let pairedAt: Date?
    public let lastDeliveryAt: Date?
    public let lastError: String?
    /// False once the relay has unpaired the device (for example, the app was deleted).
    public let active: Bool
    /// Nil when the plugin predates session scopes (hide the setting) or sends an unknown value.
    public let sessionScope: PushSessionScope?
    public let previews: PushDevicePreviews
    /// The plugin has the Live Activity routes. Its relay may still be too old for them.
    public let supportsLiveActivities: Bool

    public init(
        deviceID: String, deviceName: String, preferences: PushPreferences, pairedAt: Date?,
        lastDeliveryAt: Date?, lastError: String?, active: Bool,
        sessionScope: PushSessionScope? = nil, previews: PushDevicePreviews = .unsupported,
        supportsLiveActivities: Bool = false
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.preferences = preferences
        self.pairedAt = pairedAt
        self.lastDeliveryAt = lastDeliveryAt
        self.lastError = lastError
        self.active = active
        self.sessionScope = sessionScope
        self.previews = previews
        self.supportsLiveActivities = supportsLiveActivities
    }

    init?(json: JSONValue) {
        guard let id = json["device_id"]?.stringValue, let name = json["device_name"]?.stringValue else { return nil }
        let previews: PushDevicePreviews =
            switch json["encryption"] {
            case nil: .unsupported
            case .null?: .off
            case let value?:
                // A cipher this version can't open would show only generic alerts.
                if value["cipher"]?.stringValue == PushPayload.previewCipher, let id = value["key_id"]?.stringValue {
                    .on(keyID: id)
                } else {
                    .off
                }
            }
        self.init(
            deviceID: id, deviceName: name, preferences: PushPreferences(json: json["preferences"]),
            pairedAt: json["paired_at"]?.stringValue.flatMap(PushDate.parse),
            lastDeliveryAt: json["last_delivery_at"]?.stringValue.flatMap(PushDate.parse),
            lastError: json["last_error"]?.stringValue, active: json["active"]?.boolValue ?? true,
            sessionScope: json["session_scope"]?.stringValue.flatMap(PushSessionScope.init(rawValue:)),
            previews: previews, supportsLiveActivities: json["live_activities"]?.boolValue ?? false)
    }
}

/// The plugin's answer to a successful pairing.
public struct PushDevicePairing: Sendable, Equatable {
    public let deviceID: String
    public let profile: String

    public init(deviceID: String, profile: String) {
        self.deviceID = deviceID
        self.profile = profile
    }
}

/// Errors from the `mercury_push` plugin routes. Descriptions never include credentials or bodies.
public enum PushDevicesError: Error, Sendable, Equatable, LocalizedError {
    /// 502: Hermes reached the relay and the relay refused (e.g. `pairing_code_invalid`).
    case relayError(code: String)
    /// 503: the plugin's `relay_url` setting is invalid.
    case relayURLInvalid
    /// 404 `device_not_found`.
    case deviceNotFound
    /// 404 `profile_not_found`.
    case profileNotFound
    /// 400 `invalid_profile`.
    case invalidProfile
    /// 409: the plugin is disabled in this profile, so its hooks would never fire.
    case pluginNotEnabled(profile: String)
    /// 404 with no plugin error code, or 405: the plugin isn't installed or its routes aren't mounted
    /// (Hermes' SPA catch-all answers 405 to POST, PUT, PATCH and DELETE on unmounted routes).
    case pluginUnavailable
    /// The plugin, or for Live Activities (501) its relay, predates this feature; update mercury-push.
    case featureUnsupported
    /// Hermes rejected the credentials, even after one refresh.
    case unauthorized
    /// Any other non-2xx status, with the `error` code when the body had one.
    case http(status: Int, code: String?)
    /// The request never completed.
    case transport(String)
    /// A 2xx response without the documented fields.
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .relayError(let code): return "Hermes couldn't reach the push relay (\(code))."
        case .relayURLInvalid: return "Mercury Push on this server has an invalid relay URL."
        case .deviceNotFound: return "This device isn't paired with that profile."
        case .profileNotFound: return "That Hermes profile doesn't exist."
        case .invalidProfile: return "That isn't a valid Hermes profile name."
        case .pluginNotEnabled(let profile): return "Mercury Push isn't enabled for profile \(profile)."
        case .pluginUnavailable: return "Mercury Push isn't installed on this server."
        case .featureUnsupported: return "Mercury Push on this server doesn't support this yet."
        case .unauthorized: return "Hermes didn't accept the saved sign-in."
        case .http(let status, let code): return "Hermes returned HTTP \(status)\(code.map { " (\($0))" } ?? "")."
        case .transport(let detail): return "Couldn't reach Hermes (\(detail))."
        case .malformedResponse: return "Hermes sent an unexpected response."
        }
    }

    init(status: Int, json: JSONValue?) {
        let code = json?["error"]?.stringValue
        switch (status, code) {
        case (502, "relay_error"): self = .relayError(code: json?["relay_error"]?.stringValue ?? "unknown")
        case (503, "relay_url_invalid"): self = .relayURLInvalid
        case (404, "device_not_found"): self = .deviceNotFound
        case (404, "profile_not_found"): self = .profileNotFound
        case (404, _), (405, _): self = .pluginUnavailable
        case (501, "live_activities_unsupported"): self = .featureUnsupported
        case (400, "invalid_profile"): self = .invalidProfile
        case (409, "plugin_not_enabled"): self = .pluginNotEnabled(profile: json?["profile"]?.stringValue ?? "")
        default: self = .http(status: status, code: code)
        }
    }
}

extension HermesRESTClient {
    static let pushDevicesPath = "/api/plugins/mercury_push/devices"

    /// The plugin limits `device_name` to 64 code points; longer names are cut to their first 64 Unicode scalars.
    static let maxDeviceNameScalars = 64

    /// `POST …/devices?profile=`: pair this relay installation with `profile`. `deviceName` is
    /// clamped to its first 64 Unicode scalars. `sessionScope` is sent only when non-nil.
    /// Throws `PushDevicesError`.
    public func pairPushDevice(
        profile: String?, installationID: String, pairingCode: String, deviceName: String,
        preferences: PushPreferences?, sessionScope: PushSessionScope? = nil
    ) async throws -> PushDevicePairing {
        var body: [String: JSONValue] = [
            "installation_id": .string(installationID), "pairing_code": .string(pairingCode),
            "device_name": .string(String(deviceName.unicodeScalars.prefix(Self.maxDeviceNameScalars))),
        ]
        if let preferences { body["preferences"] = preferences.json }
        if let sessionScope { body["session_scope"] = .string(sessionScope.rawValue) }
        let json = try await pushRequest("POST", Self.pushDevicesPath, profile: profile, body: .object(body))
        guard let id = json["device_id"]?.stringValue, let paired = json["profile"]?.stringValue else {
            throw PushDevicesError.malformedResponse
        }
        return PushDevicePairing(deviceID: id, profile: paired)
    }

    /// `GET …/devices?profile=`: every device paired with `profile`. Throws `PushDevicesError`.
    public func pushDevices(profile: String?) async throws -> [PushDevice] {
        let json = try await pushRequest("GET", Self.pushDevicesPath, profile: profile, body: nil)
        guard let items = json.arrayValue else { throw PushDevicesError.malformedResponse }
        return items.compactMap(PushDevice.init(json:))
    }

    /// `PATCH …/devices/:id?profile=`. Throws `PushDevicesError`.
    public func updatePushPreferences(
        profile: String?, deviceID: String, _ preferences: PushPreferences
    ) async throws -> PushDevice {
        let json = try await pushRequest(
            "PATCH", Self.pushDevicePath(deviceID), profile: profile, body: .object(["preferences": preferences.json]))
        guard let device = PushDevice(json: json) else { throw PushDevicesError.malformedResponse }
        return device
    }

    /// `PATCH …/devices/:id?profile=` with only `session_scope`. Throws `PushDevicesError`;
    /// `.featureUnsupported` when the plugin predates session scopes.
    public func updatePushSessionScope(
        profile: String?, deviceID: String, _ scope: PushSessionScope
    ) async throws -> PushDevice {
        let json: JSONValue
        do {
            json = try await pushRequest(
                "PATCH", Self.pushDevicePath(deviceID), profile: profile,
                body: .object(["session_scope": .string(scope.rawValue)]))
        } catch PushDevicesError.http(status: 422, code: _) {
            throw PushDevicesError.featureUnsupported  // older plugins require `preferences` in a PATCH
        }
        guard let device = PushDevice(json: json) else { throw PushDevicesError.malformedResponse }
        guard device.sessionScope != nil else { throw PushDevicesError.featureUnsupported }
        return device
    }

    /// `PATCH …/devices/:id?profile=` with only `encryption_key`: encrypt this device's previews with
    /// `key` from now on, or stop sending them when nil. Save the key first: a preview sent before it
    /// is saved can't be read. Throws `PushDevicesError`; `.featureUnsupported` when the plugin can't.
    public func updatePushPreviewKey(
        profile: String?, deviceID: String, _ key: PushPreviewKey?
    ) async throws -> PushDevice {
        let json: JSONValue
        do {
            json = try await pushRequest(
                "PATCH", Self.pushDevicePath(deviceID), profile: profile,
                body: .object(["encryption_key": key.map { .string($0.encoded) } ?? .null]))
        } catch PushDevicesError.http(status: 422, code: _) {
            throw PushDevicesError.featureUnsupported  // older plugins require another field in a PATCH
        }
        guard let device = PushDevice(json: json) else { throw PushDevicesError.malformedResponse }
        return device
    }

    /// `PUT …/devices/:id/sessions/:session_id?profile=`: makes this device the session's owner
    /// (last claim wins). Older plugins answer `.pluginUnavailable`. Throws `PushDevicesError`.
    public func claimPushSession(profile: String?, deviceID: String, sessionID: String) async throws {
        _ = try await pushRequest(
            "PUT", Self.pushDevicePath(deviceID) + "/sessions/" + Self.pathSegment(sessionID), profile: profile,
            body: nil)
    }

    /// `PUT …/devices/:id/live-activities/:activity_id?profile=`: the plugin sends this activity its
    /// session's states until the turn ends or `removePushLiveActivity`. Send it again with the same
    /// `id` when ActivityKit replaces the token. `now` is this device's clock, so the plugin can
    /// correct for a difference. Throws `PushDevicesError`; `.featureUnsupported` when the plugin or
    /// its relay is too old.
    public func registerPushLiveActivity(
        profile: String?, deviceID: String, _ activity: PushLiveActivity, now: Date = Date()
    ) async throws {
        let body: [String: JSONValue] = [
            "token": .string(activity.token), "session_id": .string(activity.sessionID),
            "state": .string(activity.state.rawValue), "since": .number(activity.since.timeIntervalSince1970),
            "now": .number(now.timeIntervalSince1970),
        ]
        do {
            _ = try await pushRequest(
                "PUT", Self.liveActivityPath(deviceID, activity.id), profile: profile, body: .object(body))
        } catch PushDevicesError.pluginUnavailable {
            throw PushDevicesError.featureUnsupported  // a plugin without the route
        }
    }

    /// `DELETE …/devices/:id/live-activities/:activity_id?profile=`: no more pushes for this activity,
    /// and the plugin forgets its token. Succeeds for an unknown one. Throws `PushDevicesError`.
    public func removePushLiveActivity(profile: String?, deviceID: String, activityID: String) async throws {
        _ = try await pushRequest(
            "DELETE", Self.liveActivityPath(deviceID, activityID), profile: profile, body: nil)
    }

    /// `POST …/devices/:id/test?profile=`: returns the queued event id. Throws `PushDevicesError`.
    public func sendTestPush(profile: String?, deviceID: String) async throws -> String {
        let json = try await pushRequest("POST", Self.pushDevicePath(deviceID) + "/test", profile: profile, body: nil)
        guard let eventID = json["event_id"]?.stringValue else { throw PushDevicesError.malformedResponse }
        return eventID
    }

    /// `DELETE …/devices/:id?profile=`: also revokes the relay pairing (best effort, server side).
    /// Throws `PushDevicesError`.
    public func unpairPushDevice(profile: String?, deviceID: String) async throws {
        _ = try await pushRequest("DELETE", Self.pushDevicePath(deviceID), profile: profile, body: nil)
    }

    private static func pushDevicePath(_ deviceID: String) -> String {
        pushDevicesPath + "/" + pathSegment(deviceID)
    }

    private static func liveActivityPath(_ deviceID: String, _ activityID: String) -> String {
        pushDevicePath(deviceID) + "/live-activities/" + pathSegment(activityID)
    }

    private static func pathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func pushRequest(
        _ method: String, _ path: String, profile: String?, body: JSONValue?
    ) async throws -> JSONValue {
        var query: [URLQueryItem] = []
        if let profile, !profile.isEmpty { query.append(URLQueryItem(name: "profile", value: profile)) }
        var request = URLRequest(url: endpoint.restURL(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = 30
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(body)
        }
        let status: Int
        let json: JSONValue?
        do {
            (status, json) = try await performAuthenticatedRaw(request)
        } catch HermesError.unauthorized {
            throw PushDevicesError.unauthorized
        } catch let error as URLError {
            throw PushDevicesError.transport("network error \(error.code.rawValue)")
        } catch {
            throw PushDevicesError.transport("unexpected response")
        }
        guard (200..<300).contains(status) else { throw PushDevicesError(status: status, json: json) }
        return json ?? .object([:])
    }
}
