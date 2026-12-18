import Foundation
import Testing
@testable import verbemo

struct BackfillWebhookTests {
    let root = Home.sandbox().url
    let hook = Webhook(url: "https://example.invalid", summary: true)

    @Test func pendingConsentDoesNotExpand() {
        var action = EventAction(name: "demo", script: "", events: ["summary.ready"], enabled: true, webhook: hook)
        let original = action.backfillSections
        action.webhook?.details = true
        action.webhook?.calendar = true
        action.webhook?.participants = true
        #expect(action.backfillSections.subtracting(original) == ["details", "calendar", "participants"])
        #expect(action.limited(to: original).backfillSections == original)
        #expect(action.limited(to: ["calendar"]).backfillSections == ["calendar"])
        action.webhook?.metadata = false
        #expect(!action.backfillSections.contains("details"))
    }

    @Test func retryAfter() {
        #expect(Webhook.retryAfter("120") == 120)
        #expect(Webhook.retryAfter("Thu, 01 Jan 1970 00:02:00 GMT", now: Date(timeIntervalSince1970: 0)) == 120)
    }

    @Test func liveReplay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = WebhookQueue(root: root.appendingPathComponent("webhooks"))
        let now = Date()
        var action = EventAction(name: "demo", script: "", events: ["summary.ready"], enabled: true, webhook: hook)
        let key = BackfillKey(action: action, meeting: root.path, event: "summary.ready", revision: "first")
        let row = WebhookDelivery(id: UUID(), handler: action.id, meeting: root.path, event: key.event,
                                  created: now, next: now, captured: key)
        try queue.enqueue(row, body: Data("first".utf8))
        action.webhook?.url = "https://new.invalid"
        action.webhook?.summary = false
        await queue.attempt(row.id, now: now, actions: [action]) { _, body in
            #expect(body == Data("first".utf8))
            return 202
        }
        let ledger = BackfillLedger(root: root)
        #expect(try !ledger.contains(key))
        action.webhook?.summary = true
        #expect(try ledger.contains(BackfillKey(action: action, meeting: root.path, event: key.event, revision: "first")))
        try queue.change(row.id, cancel: false)
        #expect(queue.pending.first?.id == row.id)
    }

    @Test(arguments: ["live", "url", "scope", "queue"])
    func beforePost(change: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date()
        let runner = BackfillRunner(root: root)
        let queue = WebhookQueue(root: root.appendingPathComponent("webhooks"))
        let action = EventAction(name: "demo", script: "", events: ["meeting.created"], enabled: true, webhook: hook)
        let meeting = BackfillMeeting(id: root.path, title: "", recordedAt: now, revisions: ["meeting.created": "created"])
        let preview = BackfillSelection.preview(action: action, meetings: [meeting], now: now) { _ in false }
        let id = try runner.start(action: action, preview: preview, rate: 0)
        let sent = try await queue.step(id, action: action, runner: runner, load: {
            let row = try #require(try runner.runs().first?.items.first)
            #expect(row.state == .sending)
            var current = action
            if change == "live" { try BackfillLedger(root: root).mark(row.key) }
            if change == "url" { current.webhook?.url = "https://new.invalid" }
            if change == "scope" { current.webhook?.summary = false }
            if change == "queue" {
                try queue.enqueue(WebhookDelivery(id: UUID(), handler: action.id, meeting: root.path,
                                                  event: row.key.event, created: now, next: now), body: Data())
            }
            return [current]
        }) { _, _ in
            Issue.record("Unexpected POST")
            return (200, 0)
        }
        #expect(!sent)
        #expect(try runner.runs().first?.items.first?.state == (change == "live" ? .skipped : .pending))
    }

    @Test(arguments: [0, 408, 429, 503, 401, 403])
    func archive(code: Int) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("summary.md")
        try Data("first".utf8).write(to: file)
        var now = Date(timeIntervalSince1970: 0)
        let runner = BackfillRunner(root: root, clock: { now })
        let action = EventAction(name: "demo", script: "", events: ["summary.ready"], enabled: true, webhook: hook)
        let queue = WebhookQueue(root: root.appendingPathComponent("webhooks"))
        let meeting = try BackfillMeeting.current(directory: root, title: "", recordedAt: now, audioAccessible: false,
                                                  historyUnknown: false, subscriptions: action.events)
        let preview = BackfillSelection.preview(action: action, meetings: [meeting], now: now) { _ in false }
        let id = try runner.start(action: action, preview: preview, rate: 0)
        var bodies = [Data]()
        @discardableResult
        func send(_ status: Int, _ target: EventAction, run: UUID? = nil) async throws -> Bool {
            try await queue.step(run ?? id, action: target, runner: runner, load: { [target] }) { used, body in
                #expect(used == target.webhook)
                bodies.append(body)
                if status == 0 { throw URLError(.networkConnectionLost) }
                return (status, 120)
            }
        }
        try await send(code, action)
        let row = try #require(try runner.runs().first?.items.first)
        let first = try #require(bodies.first)
        let data = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(data["backfill"] as? Bool == true)
        #expect(data["backfill_id"] as? String == id.uuidString.lowercased())
        #expect(data["delivery_id"] as? String == row.deliveryID.uuidString.lowercased())
        #expect(data["event_id"] as? String == row.eventID.uuidString.lowercased())
        #expect(data["occurred_at"] as? String == "1970-01-01T00:00:00Z")
        #expect(data["meeting_recorded_at"] as? String == "1970-01-01T00:00:00Z")
        #expect((data["data"] as? [String: Any])?["audio"] == nil)
        if [401, 403].contains(code) {
            #expect(try runner.runs().first?.pauses.contains(.authorization) == true)
            try runner.transition(id, .resume)
            var reduced = action
            reduced.webhook?.summary = false
            try await send(200, reduced)
            #expect(try runner.runs().first?.pauses.contains(.review) == true)
            try runner.transition(id, .resume)
            var other = action
            other.webhook?.url = "https://other.invalid"
            try await send(200, other)
            #expect(try runner.runs().first?.pauses.contains(.recipient) == true)
            #expect(bodies.count == 1)
            try runner.transition(id, .redirect(other))
            try await send(400, other)
            #expect(try runner.runs().first?.items.first?.state == .failed)
            try runner.transition(id, .retryFailed)
            try await send(429, other)
            try #require(bodies.count == 3)
            #expect(bodies[1] == bodies[2])
            now.addTimeInterval(86400)
            try await send(200, other)
            #expect(try runner.runs().first?.items.first?.reason == "expired")
            #expect(bodies.count == 3)
            try runner.transition(id, .retryFailed)
            try runner.transition(id, .cancel)
            try await send(200, other)
            #expect(bodies.count == 3)
        } else {
            let ready = try #require(row.readyAt)
            #expect(ready.timeIntervalSince(now) >= (code == 0 ? 10 : 120))
            now = ready
            queue.purge(now: .distantFuture)
            try Data("second".utf8).write(to: file)
            var rotated = action
            rotated.webhook?.credential = UUID()
            try await send(204, rotated)
            try #require(bodies.count == 2)
            #expect(bodies[0] == bodies[1])
            #expect(try BackfillLedger(root: root).contains(row.key))
            try Data("first".utf8).write(to: file)
            let repeatID = try runner.start(action: action, preview: preview, rate: 0, repeatSent: true)
            try await send(200, action, run: repeatID)
            #expect(try runner.runs().first { $0.id == repeatID }?.items.first?.deliveryID != row.deliveryID)
        }
    }
}
