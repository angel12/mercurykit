import Foundation

/// Where an approved command runs, and what it can reach there (hermes
/// v1.1.0+). Each fact says how the backend knows it. Decoding is all or
/// nothing: a half-read boundary must never look more certain, or more
/// contained, than it is.
public struct ApprovalBoundary: Sendable, Equatable {
    /// The machine the agent's tools run on, or the user's own computer.
    public enum Host: String, Sendable { case toolHost = "tool_host", device }
    /// `.verified` was checked for this call; `.configured` was not. When
    /// `.unavailable` the command won't run, there or anywhere else.
    public enum Availability: String, Sendable { case verified, configured, unavailable, unknown }
    /// Everything on the host or the user's computer, or only `mountPaths`.
    public enum MountScope: String, Sendable { case host, device, listed, unknown }
    public enum NetworkPolicy: String, Sendable { case unrestricted, on, off, unknown }
    public enum Source: String, Sendable { case verified, configured, unknown }

    public var host: Host
    public var availability: Availability
    public var mountScope: MountScope
    public var mountSource: Source
    /// The container-side paths of a `.listed` scope: empty when nothing is
    /// mounted, nil when the backend sent no readable list.
    public var mountPaths: [String]?
    /// The sandbox can also reach its host.
    public var hostAccess: Bool
    public var networkPolicy: NetworkPolicy
    public var networkSource: Source

    public init(
        host: Host, availability: Availability, mountScope: MountScope, mountSource: Source,
        mountPaths: [String]? = nil, hostAccess: Bool = false, networkPolicy: NetworkPolicy,
        networkSource: Source
    ) {
        self.host = host
        self.availability = availability
        self.mountScope = mountScope
        self.mountSource = mountSource
        self.mountPaths = mountPaths
        self.hostAccess = hostAccess
        self.networkPolicy = networkPolicy
        self.networkSource = networkSource
    }

    init?(json: JSONValue?) {
        func read<T: RawRepresentable>(_ value: JSONValue?) -> T? where T.RawValue == String {
            value?.stringValue.flatMap(T.init(rawValue:))
        }
        let mounts = json?["mounts"]
        let network = json?["network"]
        guard let host: Host = read(json?["host"]),
            let availability: Availability = read(json?["availability"]),
            let mountScope: MountScope = read(mounts?["scope"]),
            let mountSource: Source = read(mounts?["source"]),
            let networkPolicy: NetworkPolicy = read(network?["policy"]),
            let networkSource: Source = read(network?["source"])
        else { return nil }
        self.init(
            host: host, availability: availability, mountScope: mountScope, mountSource: mountSource,
            mountPaths: ApprovalText.names(mounts?["paths"]),
            hostAccess: mounts?["host_access"]?.boolValue == true,
            networkPolicy: networkPolicy, networkSource: networkSource)
    }
}

/// What a connector call will do, read by the backend from the call's own
/// arguments (hermes v1.1.0+).
public struct ApprovalEffect: Sendable, Equatable {
    public enum Action: String, Sendable { case send, draft, delete }

    public var action: Action
    /// Empty when the backend read none, which is not the same as nobody.
    public var recipients: [String]
    /// The signed-in account that acts; nil when not known yet.
    public var account: String?
    /// Nil when the backend can't tell.
    public var reversible: Bool?
    /// Parts of the call the backend did not read.
    public var unreadable: [String]

    public init(
        action: Action, recipients: [String] = [], account: String? = nil, reversible: Bool? = nil,
        unreadable: [String] = []
    ) {
        self.action = action
        self.recipients = recipients
        self.account = account
        self.reversible = reversible
        self.unreadable = unreadable
    }

    /// Nil for an unknown action, and for a list with an unreadable entry: it
    /// would leave out someone the call reaches.
    init?(json: JSONValue?) {
        func list(_ value: JSONValue?) -> [String]? {
            value == nil || value == .null ? [] : ApprovalText.names(value)
        }
        guard let action = json?["action"]?.stringValue.flatMap(Action.init(rawValue:)),
            let recipients = list(json?["recipients"]), let unreadable = list(json?["unreadable"])
        else { return nil }
        self.init(
            action: action, recipients: recipients, account: ApprovalText.name(json?["account"]),
            reversible: json?["reversible"]?.boolValue, unreadable: unreadable)
    }
}

/// The change a file write would make (hermes v1.1.2+).
public struct ApprovalFileDiff: Sendable, Equatable {
    /// The target, or several of them.
    public var path: String
    /// A unified diff WITHOUT `---`/`+++` file headers, secrets masked: a line
    /// that starts that way is a removed or added line, not a header.
    public var diff: String
    /// The change was too long to send whole; its middle is left out.
    public var isPartial: Bool

    public init(path: String, diff: String, isPartial: Bool = false) {
        self.path = path
        self.diff = diff
        self.isPartial = isPartial
    }

    init?(json: JSONValue?) {
        guard let path = ApprovalText.name(json?["path"]),
            let diff = json?["diff"]?.stringValue, !diff.isEmpty
        else { return nil }
        self.init(path: path, diff: diff, isPartial: json?["partial"]?.boolValue == true)
    }
}

/// Names on an approval card (paths, addresses, accounts), as the user has to
/// be able to tell them apart.
enum ApprovalText {
    /// Nil when it isn't text or is blank. Characters that draw nothing or
    /// reorder the text around them are shown as escapes, as Desktop does.
    static func name(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text.unicodeScalars.reduce(into: "") { shown, scalar in
            if isHidden(scalar) {
                shown += "\\u{" + String(scalar.value, radix: 16) + "}"
            } else {
                shown.unicodeScalars.append(scalar)
            }
        }
    }

    /// Nil when it isn't a list, or any entry can't be read.
    static func names(_ value: JSONValue?) -> [String]? {
        guard let entries = value?.arrayValue else { return nil }
        let names = entries.compactMap { name($0) }
        return names.count == entries.count ? names : nil
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
            return true
        default: return false
        }
    }
}
