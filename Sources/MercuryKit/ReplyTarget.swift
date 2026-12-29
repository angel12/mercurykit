import Foundation

/// The earlier message a prompt replies to (hermes v1.0.8+): sent as
/// `prompt.submit`'s `reply_to`, stored on the user row as
/// `display_metadata.reply_to`. The server quotes the excerpt to the model; the
/// stored text stays what the user typed.
public struct ReplyTarget: Sendable, Equatable {
    public enum Author: String, Sendable {
        case assistant, user
    }

    public var author: Author
    /// One line of the message.
    public var excerpt: String
    /// The client's own id for it. The server needs this or `rowID`.
    public var messageID: String?
    /// Its stored `messages.id`, which every client can find it by.
    public var rowID: Int?

    /// Desktop's limit for the one-line quote.
    static let excerptLimit = 240

    /// Nil when `text` has nothing to quote.
    public init?(author: Author, text: String, messageID: String, rowID: Int? = nil) {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !messageID.isEmpty else { return nil }
        self.author = author
        excerpt = line.count > Self.excerptLimit ? line.prefix(Self.excerptLimit - 1) + "…" : line
        self.messageID = messageID
        self.rowID = rowID
    }

    /// A `reply_to` object. Nil when the server would refuse it.
    public init?(json: JSONValue?) {
        guard let json, let author = json["author"]?.stringValue.flatMap(Author.init),
            let excerpt = json["excerpt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !excerpt.isEmpty
        else { return nil }
        self.author = author
        self.excerpt = excerpt
        messageID = json["message_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        rowID = json["row_id"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        guard messageID != nil || rowID != nil else { return nil }
    }

    var wire: JSONValue {
        var fields: [String: JSONValue] = [
            "author": .string(author.rawValue), "excerpt": .string(excerpt),
        ]
        if let messageID { fields["message_id"] = .string(messageID) }
        if let rowID { fields["row_id"] = .number(Double(rowID)) }
        return .object(fields)
    }
}

extension TranscriptMessage {
    /// The message this user row replies to.
    public var replyTo: ReplyTarget? {
        role == "user" ? ReplyTarget(json: displayMetadata?["reply_to"]) : nil
    }
}
