import Foundation

/// Which client this connection is, declared to the backend as its own
/// `client.capabilities {client: {name, version?, kind?}}` call after each
/// socket's handshake (`tui_gateway/contracts/liveness.py`). A self-declared
/// label for attribution only: it grants nothing. A backend older than the
/// field ignores it, and a refusal is ignored too. When the connection's
/// `ServerRequestPolicy` is enabled the call also carries
/// `server_requests: true`: hermes v0.22.0–v0.22.4 reset the socket's
/// advertisement on any `client.capabilities` that omits it, which would
/// cancel every approval, clarify, sudo and secret prompt. `kind: "mobile"`
/// keeps the backend's staged-image auto-attach (`session_controls.py`).
///
/// The backend requires `name` to match `[a-z0-9][a-z0-9._-]{0,63}` and
/// `version` to contain no spaces; anything else is refused (4001).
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
