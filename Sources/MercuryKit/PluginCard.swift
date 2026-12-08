import Foundation

/// A card a plugin posted into a conversation (`PluginContext.post_card`,
/// `gateway/plugin_cards.py`). The card's body is drawn by a desktop JS
/// plugin; other clients show `text`, its plain fallback. Arrives live as
/// `plugin.card` and persists as a `user` row with `display_kind:
/// "plugin_card"`; `key` matches the two.
public struct PluginCard: Sendable, Equatable {
    public var pluginID: String
    /// Plugin-chosen, unique per plugin and conversation.
    public var cardID: String
    public var text: String
    /// The desktop directive that would draw the card's body.
    public var directiveName: String?

    public init(pluginID: String, cardID: String, text: String, directiveName: String? = nil) {
        self.pluginID = pluginID
        self.cardID = cardID
        self.text = text
        self.directiveName = directiveName
    }

    /// The dedupe identity. `#` appears in neither a registry plugin id nor
    /// a card id, so two cards never share a key.
    public var key: String { "\(pluginID)#\(cardID)" }

    /// A `plugin.card` payload `{plugin_id, card_id, directive?, text}`.
    public init?(payload: JSONValue) {
        guard let pluginID = Self.nonEmpty(payload["plugin_id"]),
            let cardID = Self.nonEmpty(payload["card_id"]),
            let text = Self.nonEmpty(payload["text"])
        else { return nil }
        self.init(
            pluginID: pluginID, cardID: cardID, text: text,
            directiveName: payload["directive"]?["name"]?.stringValue)
    }

    /// A `plugin_card` history row: identity from
    /// `display_metadata.plugin_card`, text from `display_text` (the row's
    /// `content` is the line the model sees, not the card).
    public init?(message: TranscriptMessage) {
        guard message.displayKind == "plugin_card",
            let card = message.displayMetadata?["plugin_card"],
            let pluginID = Self.nonEmpty(card["plugin_id"]),
            let cardID = Self.nonEmpty(card["card_id"])
        else { return nil }
        let text = message.noticeText ?? message.text
        guard !text.isEmpty else { return nil }
        self.init(
            pluginID: pluginID, cardID: cardID, text: text,
            directiveName: card["directive"]?["name"]?.stringValue)
    }

    private static func nonEmpty(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue, !text.isEmpty else { return nil }
        return text
    }
}
