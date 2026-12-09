import Foundation
import Testing

@testable import MercuryKit

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// The agent's todo list: `todo_list` / `todo` tool results
/// (`tools/todo_tool.py:213-231`), `todo.updated` (`events.py:513-520`) and
/// the resume's `todo_state` (`gateway/session_controls.py:147-163`).
@Suite("todo state")
struct TodoStateTests {
    private static let snapshot = #"{"todos":[{"id":"1","content":"Read the spec","status":"completed"},{"id":"2","content":"Write tests","status":"in_progress","parent":"1"},{"id":"3","content":"Ship","status":"blocked"}],"revision":3}"#

    @Test func decodesATodoUpdatedPayload() throws {
        let state = try #require(TodoState(json: json(Self.snapshot)))
        #expect(state.revision == 3)
        #expect(state.items.map(\.status) == [.completed, .inProgress, .unknown("blocked")])
        #expect(state.items[1].parent == "1")
        #expect(state.items[0].parent == nil)
    }

    @Test func decodesATodoToolCompletePayload() throws {
        // The gateway merges the snapshot into the payload's top level; the
        // `result` copy is not the one to read.
        let payload = json(
            #"{"tool_id":"call_7","name":"todo_list","duration_s":0.01,"result":{"todos":[],"revision":9},"todos":[{"id":"1","content":"Read","status":"pending"}],"revision":3}"#)
        #expect(TodoState.isTodoTool(payload["name"]?.stringValue))
        #expect(TodoState.isTodoTool("todo"))
        #expect(!TodoState.isTodoTool("terminal"))
        #expect(!TodoState.isTodoTool(nil))
        let state = try #require(TodoState(json: payload))
        #expect(state.revision == 3)
        #expect(state.items.map(\.content) == ["Read"])
    }

    @Test func aResumeTodoStateOfNullMeansNone() throws {
        let none = try #require(SessionHandle(result: json(#"{"session_id":"rt","todo_state":null}"#)))
        #expect(none.reportsTodoState)
        #expect(none.todoState == nil)
        let absent = try #require(SessionHandle(result: json(#"{"session_id":"rt"}"#)))
        #expect(!absent.reportsTodoState)
        #expect(absent.todoState == nil)
        let some = try #require(SessionHandle(result: json(#"{"session_id":"rt","todo_state":\#(Self.snapshot)}"#)))
        #expect(some.reportsTodoState)
        #expect(some.todoState?.revision == 3)
    }

    @Test func malformedItemsAreDropped() throws {
        let state = try #require(TodoState(json: json(
            #"{"todos":[{"id":"","content":"x","status":"pending"},{"id":"a","content":"  ","status":"pending"},{"id":7,"content":"numbered","status":"pending"},{"id":"b","content":"self","status":"pending","parent":"b"}],"revision":1}"#)))
        #expect(state.items.map(\.id) == ["7", "b"])
        #expect(state.items[1].parent == nil)
        #expect(TodoState(json: json(#"{"revision":1}"#)) == nil)
        #expect(TodoState(json: nil) == nil)
    }

    @Test func revisionRule() {
        let three = TodoState(items: [TodoItem(id: "1", content: "a", status: .pending)], revision: 3)
        let older = TodoState(items: [], revision: 2)
        let same = TodoState(items: [TodoItem(id: "1", content: "a", status: .completed)], revision: 3)
        let clear = TodoState(items: [], revision: 4)
        #expect(three.applying(older) == three)
        #expect(three.applying(same) == three)
        #expect(three.applying(clear) == clear)
        // The unused store's {todos: [], revision: 0} is "none"; empty at ≥ 1 is a real clear.
        #expect(TodoState(json: json(#"{"todos":[],"revision":0}"#)) == nil)
        #expect(TodoState(json: json(#"{"todos":[],"revision":1}"#))?.items.isEmpty == true)
    }

    @Test func settledStatuses() {
        #expect(TodoStatus.completed.isSettled)
        #expect(TodoStatus.cancelled.isSettled)
        #expect(!TodoStatus.inProgress.isSettled)
        #expect(!TodoStatus.pending.isSettled)
        #expect(!TodoStatus.unknown("blocked").isSettled)
        #expect(TodoStatus(wire: "in_progress") == .inProgress)
    }

    @Test func eventKinds() {
        #expect(GatewayEvent.Kind.todoUpdated == "todo.updated")
        #expect(GatewayEvent.Kind.reviewSummary == "review.summary")
        #expect(GatewayEvent.Kind.pluginCard == "plugin.card")
    }
}
