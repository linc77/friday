import Foundation

@main
enum MobileChatDeliveryTests {
    static func main() {
        var delivery = MobileChatDelivery()
        precondition(delivery.begin(text: "  \n") == nil)
        let first = delivery.begin(text: " hello ")!
        precondition(delivery.progressLabel == "发送中")
        precondition(first.text == "hello" && first.role == "user" && first.at != nil)
        precondition(delivery.entries.map(\.message) == [first] && delivery.isSending)
        precondition(delivery.begin(text: "hello") == nil, "Double taps must not start a second request")

        // The stream may confirm before the POST completes.
        delivery.reconcile(with: [first])
        precondition(delivery.entries.isEmpty && !delivery.isSending)
        func main(_ status: String, request: String) -> WorkItem {
            WorkItem(id: "friday-main", title: "", prompt: "", projectId: nil, cwd: "", agent: "friday",
                     mode: "auto", status: status, createdAt: "", updatedAt: "", durableId: nil,
                     threadId: nil, turnId: nil, result: "", error: nil, events: [], approvals: [],
                     lastRequestId: request)
        }
        for status in ["queued", "running"] {
            let task = main(status, request: first.id)
            precondition(!delivery.needsRefresh(id: first.id, main: task, receiptOnly: true))
            precondition(delivery.needsRefresh(id: first.id, main: task, receiptOnly: false),
                         "A confirmed user message still needs a fallback for the reply")
        }
        for status in ["completed", "failed", "cancelled", "waiting"] {
            precondition(!delivery.needsRefresh(id: first.id, main: main(status, request: first.id), receiptOnly: false))
        }
        precondition(!delivery.needsRefresh(id: first.id, main: main("running", request: "next"), receiptOnly: false))
        let second = delivery.begin(text: "hello")!
        precondition(second.id != first.id)
        precondition(!delivery.finish(id: first.id, error: "late timeout"))
        delivery.reconcile(with: [first])
        precondition(delivery.isSending, "An earlier message with the same text is not an acknowledgement")

        // A POST acknowledgement can also arrive before the stream or snapshot.
        precondition(delivery.finish(id: second.id))
        precondition(delivery.isSending && delivery.progressLabel == "努力工作中")
        precondition(delivery.begin(text: "next") == nil, "Do not switch to idle before the task arrives")
        precondition(delivery.retry(id: second.id) == nil)
        delivery.reconcile(with: [first, second])
        precondition(delivery.entries.isEmpty)

        let delayed = delivery.begin(text: "slow snapshot")!
        delivery.finish(id: delayed.id)
        precondition(delivery.needsRefresh(id: delayed.id, main: nil, receiptOnly: true))
        delivery.syncDelayed(id: delayed.id)
        precondition(delivery.needsRefresh(id: delayed.id, main: nil, receiptOnly: false))
        precondition(!delivery.isSending && delivery.retry(id: delayed.id) == nil)
        delivery.reconcile(with: [delayed])
        precondition(delivery.entries.isEmpty)

        let projected = delivery.begin(text: "hello")!
        delivery.finish(id: projected.id)
        let durable = ChatMessage(id: "123", role: "user", text: projected.text)
        delivery.reconcile(with: [durable], lastRequestId: projected.id)
        precondition(delivery.entries.isEmpty, "A Durable transcript may use an entry ID instead of the request ID")

        let failed = delivery.begin(text: "retry me")!
        delivery.finish(id: failed.id, error: "timeout")
        precondition(delivery.entries.first?.status == .failed("timeout") && delivery.progressLabel == nil)
        let next = delivery.begin(text: "different draft")!
        precondition(delivery.retry(id: failed.id) == nil)
        delivery.reconcile(with: [next])
        precondition(delivery.retry(id: failed.id) == failed, "Retry must reuse the original request ID")
        precondition(delivery.retry(id: failed.id) == nil)
        delivery.finish(id: failed.id, error: "timeout")
        delivery.reconcile(with: [failed])
        precondition(delivery.entries.isEmpty, "Late confirmation must remove the failure and retry action")

        let dismissed = delivery.begin(text: "dismiss")!
        delivery.dismissFailure(id: dismissed.id)
        precondition(delivery.isSending)
        delivery.finish(id: dismissed.id, error: "invalid")
        delivery.dismissFailure(id: dismissed.id)
        precondition(delivery.entries.isEmpty)
        print("MobileChatDeliveryTests passed")
    }
}
