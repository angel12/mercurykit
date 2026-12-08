import Foundation

/// Which client this connection is, declared to the backend as its own
/// `client.capabilities {client: {name, version?, kind?}}` call after each
/// socket's handshake (`tui_gateway/contracts/liveness.py`). A self-declared
/// label for attribution only: it grants nothing, and a backend older than
/// the field refuses only that call, which is ignored. `kind: "mobile"` keeps
/// the backend's staged-image auto-attach (`session_controls.py`).
public struct ClientIdentity: Sendable, Equatable {
    public var name: String
    public var version: String?
    public var kind: String

    public init(name: String, version: String? = nil, kind: String = "mobile") {
        self.name = name
        self.version = version
        self.kind = kind
    }

    /// `{"name", "version"?, "kind"}` — `version` only when known.
    var wire: JSONValue {
        var object: [String: JSONValue] = ["name": .string(name), "kind": .string(kind)]
        if let version { object["version"] = .string(version) }
        return .object(object)
    }
}
