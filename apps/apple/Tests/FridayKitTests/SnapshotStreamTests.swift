import Foundation

@main
struct SnapshotStreamTests {
    static func main() throws {
        let lines = [
            "event: snapshot",
            "data: {\"revision\":1,\"ideas\":[],\"projects\":[],\"memories\":[],\"tasks\":[]}",
            "id: 1",
            "event: heartbeat",
            "data: {}",
            "event: snapshot",
            "data: {\"revision\":2,\"ideas\":[{\"id\":\"i\",\"text\":\"line one\\nline two\",\"createdAt\":\"today\",\"taskId\":null}],\"projects\":[],\"memories\":[],\"tasks\":[]}",
            "id: 2",
        ]
        var decoder = SnapshotStream()
        let snapshots = try lines.compactMap { try decoder.read($0) }
        precondition(snapshots.map(\.revision) == [1, 2], "Every snapshot must arrive without blank separators")
        precondition(snapshots[1].ideas[0].text == "line one\nline two", "Embedded newlines must survive SSE transport")
        precondition(snapshots[1].ideas[0].images == nil, "Older notes without image metadata must decode")

        let pending = try JSONDecoder().decode(OutboxIdea.self, from: Data(#"{"id":"offline","text":"以前的离线想法"}"#.utf8))
        precondition(pending.note.text == "以前的离线想法" && pending.expectedUpdatedAt == nil, "Old offline captures must remain create operations")

        let imageID = String(repeating: "a", count: 64)
        let rich = OutboxIdea(
            id: "diary",
            text: "## 今天\n\n![照片](friday-image:\(imageID))\n\n[资料](https://example.com)",
            title: "日记",
            createdAt: "2026-10-07T08:56:00Z",
            images: [IdeaImage(id: imageID, name: "照片", mediaType: "image/png")],
            expectedUpdatedAt: "2026-10-07T09:00:00Z",
            editId: "edit"
        )
        let restored = try JSONDecoder().decode(OutboxIdea.self, from: JSONEncoder().encode(rich))
        precondition(restored == rich && restored.note.displayTitle == "日记", "Offline edits retain title, images, capture time and conflict version")
        precondition(!restored.note.preview.contains("friday-image:"), "Card previews must not expose attachment IDs")
        precondition(!restored.note.preview.contains("](https:") && !restored.note.editableText.contains("friday-image:"), "Previews and editing show content without internal attachment references")

        let taskPayload = #"{"id":"conv-1","title":"新对话","prompt":"你好","projectId":null,"cwd":"/tmp","agent":"friday","mode":"auto","status":"completed","createdAt":"2026-12-09T00:00:00Z","updatedAt":"2026-12-09T00:01:00Z","durableId":1,"threadId":null,"turnId":null,"result":"你好！","error":null,"events":[],"approvals":[],"messages":[{"id":"u1","role":"user","text":"你好"},{"id":"a1","role":"assistant","text":"你好！"}],"artifact":null}"#
        let item = try JSONDecoder().decode(WorkItem.self, from: Data(taskPayload.utf8))
        precondition(item.agent == "friday" && item.messages?.count == 2 && !item.active, "Core conversation WorkItem must decode cleanly")

        var truncated = try JSONDecoder().decode(WorkItem.self, from: Data(taskPayload
            .replacingOccurrences(of: #""result":"你好！""#, with: #""result":"已完成。""#).utf8))
        let hidden = ChatMessage(id: "a2", role: "assistant", text: "", thinking: "...")
        truncated.messages?.append(hidden)
        precondition(truncated.conversationError == nil, "Do not obscure a visible answer")
        truncated.messages = [ChatMessage(id: "u2", role: "user", text: "hello"), hidden]
        precondition(truncated.conversationError != nil, "Old hosts can report success without any visible reply")
        truncated.messages?.append(ChatMessage(id: "divider", role: "divider", text: "new topic"))
        precondition(truncated.conversationError == nil)

        print("Swift SSE and core model compatibility checks passed")
    }
}
