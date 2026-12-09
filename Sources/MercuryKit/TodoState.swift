import Foundation

/// A todo item's status (`tools/todo_tool.py`). Unknown wire values are kept,
/// so a newer backend's status still shows.
public enum TodoStatus: Sendable, Equatable, Hashable {
    case pending
    case inProgress
    case completed
    case cancelled
    case unknown(String)

    public init(wire: String) {
        switch wire {
        case "pending": self = .pending
        case "in_progress": self = .inProgress
        case "completed": self = .completed
        case "cancelled": self = .cancelled
        default: self = .unknown(wire)
        }
    }

    /// Completed or cancelled: nothing is left to do on it.
    public var isSettled: Bool { self == .completed || self == .cancelled }
}

/// One entry of the agent's todo list. `parent` nests it under another item.
public struct TodoItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var content: String
    public var status: TodoStatus
    public var parent: String?

    public init(id: String, content: String, status: TodoStatus, parent: String? = nil) {
        self.id = id
        self.content = content
        self.status = status
        self.parent = parent
    }

    /// Follows Desktop's `parseArray` (`apps/desktop/src/lib/todos.ts:28-41`):
    /// an item needs a non-empty id (a string, or an integer) and content; a
    /// parent naming the item itself is dropped. Unlike `parseArray`, which
    /// drops an item with an unknown status, the kit intentionally keeps it
    /// as `.unknown(wire)`.
    init?(json: JSONValue) {
        let rawID = json["id"]?.stringValue ?? json["id"]?.intValue.map(String.init)
        guard let id = rawID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
            let content = json["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            !content.isEmpty,
            let status = json["status"]?.stringValue
        else { return nil }
        let parent = json["parent"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: id, content: content, status: TodoStatus(wire: status),
            parent: parent.flatMap { $0.isEmpty || $0 == id ? nil : $0 })
    }
}

/// The agent's whole todo list at one revision.
public struct TodoState: Sendable, Equatable {
    public var items: [TodoItem]
    /// Monotonic per session. Apply only a strictly newer one (`applying`).
    public var revision: Int

    /// `todo_list`, and `todo`, its legacy alias in stored transcripts and
    /// older backends (`tools/todo_tool.py:300-305`).
    public static let toolNames: Set<String> = ["todo_list", "todo"]

    public static func isTodoTool(_ name: String?) -> Bool {
        name.map(toolNames.contains) ?? false
    }

    public init(items: [TodoItem], revision: Int) {
        self.items = items
        self.revision = revision
    }

    /// The one decoder for every source, which all carry `{todos, revision}`:
    /// a `todo.updated` payload, a todo tool's `tool.complete` payload (the
    /// gateway merges the snapshot into its top level; check the tool name
    /// with `isTodoTool` first), or a resume result's `todo_state` value
    /// (`null` decodes as nil: no list). `{todos: [], revision: 0}` is the
    /// unused store's snapshot and decodes as nil too
    /// (`tui_gateway/tool_progress.py:119-132`); an empty list at revision 1
    /// or higher is a real clear.
    public init?(json: JSONValue?) {
        guard let json, let todos = json["todos"]?.arrayValue else { return nil }
        let revision = max(0, json["revision"]?.intValue ?? 0)
        if todos.isEmpty, revision == 0 { return nil }
        self.init(items: todos.compactMap(TodoItem.init(json:)), revision: revision)
    }

    /// `newer` when its revision is strictly greater, else this state.
    public func applying(_ newer: TodoState) -> TodoState {
        newer.revision > revision ? newer : self
    }
}
