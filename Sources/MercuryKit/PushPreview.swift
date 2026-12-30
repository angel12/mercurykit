import CryptoKit
import Foundation
import Security

/// The key a device gives one Hermes profile's `mercury_push` plugin so notifications can carry a
/// preview only this device can read. Never log it. The relay and Apple never see it.
public struct PushPreviewKey: Sendable, Equatable {
    static let byteCount = 32
    let data: Data

    /// A new random key.
    public init() {
        data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Nil unless `encoded` is 32 bytes of unpadded base64url.
    public init?(encoded: String) {
        guard let data = Data(base64URL: encoded), data.count == Self.byteCount else { return nil }
        self.data = data
    }

    /// Unpadded base64url, as the plugin takes it.
    public var encoded: String { data.base64URL }

    /// Matches `PushDevicePreviews.on(keyID:)` when the plugin holds this key.
    public var id: String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension PushPreviewKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PushPreviewKey(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Whether a paired device's notifications carry encrypted previews.
public enum PushDevicePreviews: Sendable, Equatable {
    /// The plugin predates previews, or its server has no crypto library.
    case unsupported
    case off
    /// Encrypted with the key whose `PushPreviewKey.id` this is.
    case on(keyID: String)
}

/// What a notification is about, from its encrypted preview.
public enum PushPreview: Sendable, Equatable {
    case approval(PushApprovalPreview)
    /// The start of a finished reply (`response_ready`), or a test notification's text.
    case message(PushMessagePreview)
}

public struct PushApprovalPreview: Sendable, Equatable {
    public let sessionTitle: String?
    public let sessionID: String?
    public let command: String
    public let detail: String
    /// `command` and `detail` are whole. When false they were cut to fit.
    public let isComplete: Bool
    /// Hermes asked through its gateway, so an app can answer.
    public let isAnswerable: Bool

    public init(
        sessionTitle: String?, sessionID: String?, command: String, detail: String, isComplete: Bool,
        isAnswerable: Bool
    ) {
        self.sessionTitle = sessionTitle
        self.sessionID = sessionID
        self.command = command
        self.detail = detail
        self.isComplete = isComplete
        self.isAnswerable = isAnswerable
    }

    public var canDeny: Bool { isAnswerable && sessionID != nil && !command.isEmpty }
    /// Approving needs the whole command to have been on screen.
    public var canApprove: Bool { canDeny && isComplete }

    /// The open approval this notification asked about, or nil when none is, or when it can't be
    /// told apart. The notification carries no request id, so its command identifies it.
    public func match(in open: [ApprovalRequest]) -> ApprovalRequest? {
        let shown = Self.trimmed(command)
        guard !shown.isEmpty else { return nil }
        // A long description alone also makes a preview incomplete; its command is still whole.
        let isCut = !isComplete && shown.hasSuffix("…")
        // Compared as bytes: Swift calls two spellings of "é" equal, the shell doesn't.
        let bytes = Array((isCut ? String(shown.dropLast()) : shown).utf8)
        let matches = open.filter {
            let waiting = Self.trimmed($0.command ?? "").utf8
            return isCut ? waiting.starts(with: bytes) : waiting.elementsEqual(bytes)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Whether `request` has nothing to decide on beyond what the notification showed: no price, list
    /// of jobs, recipient, file change, or run on the user's own computer.
    public static func showsEverything(about request: ApprovalRequest) -> Bool {
        request.kind == .command && request.jobs.isEmpty && request.effect == nil && request.fileDiff == nil
            && request.runsOn != "device" && request.choices.contains("once")
    }

    /// The plugin trims the command it sends.
    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct PushMessagePreview: Sendable, Equatable {
    public let sessionTitle: String?
    public let sessionID: String?
    public let text: String

    public init(sessionTitle: String?, sessionID: String?, text: String) {
        self.sessionTitle = sessionTitle
        self.sessionID = sessionID
        self.text = text
    }
}

/// Why a notification's preview can't be shown. The generic alert still can.
public enum PushPreviewError: Error, Sendable, Equatable {
    /// It has no preview, or one under a cipher this version doesn't know.
    case notReadable
    /// Wrong key, or not the preview sealed for this notification.
    case notAuthentic
    case malformed
}

extension PushPayload {
    static let previewCipher = "A256GCM"

    /// Opens the encrypted preview. - Throws: `PushPreviewError`.
    public func preview(using key: PushPreviewKey) throws -> PushPreview {
        guard cipher == Self.previewCipher, let ciphertext, let deviceID else { throw PushPreviewError.notReadable }
        guard let sealed = Data(base64URL: ciphertext), let box = try? AES.GCM.SealedBox(combined: sealed) else {
            throw PushPreviewError.malformed
        }
        // Ties the preview to this notification: one moved from another won't open.
        let bound = Data("mercury-push.preview.1|\(eventID)|\(kindName)|\(deviceID)".utf8)
        guard let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key.data), authenticating: bound)
        else { throw PushPreviewError.notAuthentic }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: plain) else {
            throw PushPreviewError.malformed
        }
        func text(_ name: String) -> String? { json[name]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        switch kind {
        case .approval:
            let command = text("command") ?? ""
            let detail = text("description") ?? ""
            guard !command.isEmpty || !detail.isEmpty else { throw PushPreviewError.malformed }
            return .approval(PushApprovalPreview(
                sessionTitle: text("title"), sessionID: text("session_id"), command: command, detail: detail,
                isComplete: json["complete"]?.boolValue ?? false,
                isAnswerable: json["answerable"]?.boolValue ?? false))
        case .responseReady, .test:
            guard let body = text("text") else { throw PushPreviewError.malformed }
            return .message(PushMessagePreview(
                sessionTitle: text("title"), sessionID: text("session_id"), text: body))
        default:
            throw PushPreviewError.notReadable
        }
    }
}

/// The preview keys of this installation's pairings, by plugin device id: ONE Keychain item,
/// device-only and never iCloud-synchronised. The app writes it; its notification service extension
/// reads it, so both must name an `accessGroup` they share.
public struct PushPreviewKeyStore: Sendable {
    static let account = "mercury-push-previews"

    private let service: String
    private let accessGroup: String?
    private let calls: KeychainCalls
    private let read: PushPairingStore.Read

    public init(
        service: String, accessGroup: String?, calls: KeychainCalls = .live,
        read: @escaping PushPairingStore.Read = PushPairingStore.liveRead
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.calls = calls
        self.read = read
    }

    /// Nil when there is no key for `deviceID`. - Throws: `PushPairingStoreError.readFailed`.
    public func key(forDeviceID deviceID: String) throws -> PushPreviewKey? {
        try load()[deviceID].flatMap(PushPreviewKey.init(encoded:))
    }

    /// Saves `key`, or removes it when nil. - Throws: `PushPairingStoreError` or `KeychainError`.
    public func set(_ key: PushPreviewKey?, forDeviceID deviceID: String) throws {
        var keys = try load()
        guard keys[deviceID] != key?.encoded else { return }
        keys[deviceID] = key?.encoded
        try save(keys)
    }

    /// Forgets the keys of every device but these. - Throws: `PushPairingStoreError` or `KeychainError`.
    public func removeAll(except deviceIDs: some Sequence<String>) throws {
        let kept = Set(deviceIDs)
        let keys = try load()
        let remaining = keys.filter { kept.contains($0.key) }
        if remaining.count != keys.count { try save(remaining) }
    }

    /// An unreadable item throws: it must not be mistaken for an empty one and overwritten.
    private func load() throws -> [String: String] {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = read(query as CFDictionary)
        switch status {
        case errSecSuccess:
            return data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        case errSecItemNotFound: return [:]
        default: throw PushPairingStoreError.readFailed(status)
        }
    }

    private func save(_ keys: [String: String]) throws {
        guard !keys.isEmpty else {
            let status = calls.delete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError.deleteFailed(status)
            }
            return
        }
        guard let data = try? JSONEncoder().encode(keys) else { throw KeychainError.encodingFailed }
        // After first unlock: a notification that arrives while the phone is locked is decrypted then.
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = calls.update(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = calls.add(baseQuery.merging(attributes) { $1 } as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeychainError.writeFailed(status) }
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.account,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}

extension Data {
    /// Unpadded base64url. Nil for anything else, padding included.
    init?(base64URL text: String) {
        guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4))
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
