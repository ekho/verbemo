import Foundation
import Testing
@testable import verbemo

struct WebhookTests {
    @Test func actions() throws {
        let legacy = EventAction(name: "local", script: "/tool", events: ["meeting.created"], enabled: true)
        var remote = legacy
        remote.script = ""
        remote.webhook = Webhook(url: "https://example.invalid/in")
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode([legacy, remote]))
        #expect(EventAction.decode(raw) == [legacy, remote])
        #expect(remote.webhook?.endpoint != nil)
        #expect(Webhook(url: "http://example.org").endpoint == nil)
    }
}

extension WebhookTests {
    @Test func snapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let version = root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("old".utf8).write(to: version.appendingPathComponent("summary.md"))
        let hook = Webhook(metadata: false, speakers: true, summary: true)
        for event in MeetingEvent.allCases {
            let bytes = try hook.snapshot(event.rawValue, UUID(), UUID(), Date(), root, version)
            let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let data = try #require(json["data"] as? [String: Any])
            #expect(data["summary"] as? String == "old")
            #expect(data["speakers"] is NSNull)
            #expect(data.count == 2)
            #expect(json["event"] as? String == event.rawValue)
        }
    }
}

extension WebhookTests {
    @Test func auth() throws {
        #expect(try Webhook(auth: "basic", field: "a").authorization("b")?.1 == "Basic YTpi")
        #expect(try Webhook(auth: "header", field: "X-Key").authorization("key")?.0 == "X-Key")
        #expect(!Webhook(auth: "header", field: "Host").validAuth)
        #expect(throws: URLError.self) { try Webhook(auth: "header").authorization(nil) }
    }
}

extension WebhookTests {
    @Test func testPayload() throws {
        let path = URL(fileURLWithPath: "/")
        let bytes = try Webhook(summary: true).snapshot("summary.ready", UUID(), UUID(), Date(), path, path, test: true)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["test"] as? Bool == true)
        #expect((json["data"] as? [String: Any])?["summary"] as? String == "Demo summary")
    }
}

extension WebhookTests {
    @Test func restartAndRotate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        var hook = Webhook(url: "https://a.invalid")
        let row = WebhookDelivery(id: UUID(), handler: hook.id, meeting: "demo", event: "summary.ready", created: now, next: now)
        let first = WebhookQueue(root: dir)
        try first.enqueue(row, body: Data("original".utf8))
        var action = EventAction(name: "demo", script: "", events: [row.event], enabled: true, webhook: hook)
        await first.attempt(row.id, now: now, actions: [action]) { target, _ in
            #expect(target.url == "https://a.invalid")
            return 503
        }
        let retry = WebhookQueue(root: dir)
        let pending = try #require(retry.history.first)
        #expect(pending.attempts == 1 && pending.next.timeIntervalSince(now) >= 10)
        hook.url = "https://b.invalid"
        hook.auth = "header"
        action.webhook = hook
        await retry.attempt(row.id, now: pending.next, actions: [action]) { target, bytes in
            #expect(target.url == "https://b.invalid" && target.auth == "header")
            #expect(bytes == Data("original".utf8))
            return 202
        }
        #expect(retry.history.first?.state == .delivered)
    }
}

extension WebhookTests {
    @Test func deletionAndExpiry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = WebhookQueue(root: dir)
        let now = Date()
        for event in ["meeting.updated", "meeting.before_delete"] {
            let item = WebhookDelivery(id: UUID(), handler: UUID(), meeting: dir.path, event: event, created: now, next: now)
            try queue.enqueue(item, body: Data("demo".utf8))
            try queue.change(item.id, cancel: true)
            #expect(queue.history.contains { $0.id == item.id && $0.state == .cancelled })
            try queue.change(item.id, cancel: false)
        }
        queue.purge(meeting: dir)
        #expect(WebhookQueue(root: dir).history.map(\.event) == ["meeting.before_delete"])
        try queue.setRetention(2)
        queue.purge(now: now.addingTimeInterval(172801))
        #expect(WebhookQueue(root: dir).history.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["days"])
    }
}
