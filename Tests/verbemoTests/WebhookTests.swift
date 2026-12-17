import AppKit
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

extension WebhookTests {
    @Test func pausedRemovedAndExpired() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = WebhookQueue(root: dir)
        let now = Date()
        let hook = Webhook(url: "https://example.invalid")
        var action = EventAction(name: "same", script: "", events: ["meeting.created"], enabled: false, webhook: hook)
        let row = WebhookDelivery(id: UUID(), handler: hook.id, meeting: dir.path, event: "meeting.created", created: now, next: now)
        try queue.enqueue(row, body: Data())
        await queue.attempt(row.id, now: now, actions: [action]) { _, _ in Issue.record("Disabled"); return 200 }
        #expect(queue.history.first == row)
        action.enabled = true
        action.webhook = Webhook(url: "https://example.invalid")
        await queue.attempt(row.id, now: now, actions: [action]) { _, _ in Issue.record("Reused name"); return 200 }
        #expect(queue.history.first?.state == .failed)
        action.webhook = hook
        try queue.change(row.id, cancel: false)
        await queue.attempt(row.id, now: now.addingTimeInterval(90000), actions: [action]) { _, _ in 204 }
        #expect(queue.history.first?.state == .delivered)
    }
}

extension WebhookTests {
    @Test func retryPolicy() {
        let now = Date()
        var row = WebhookDelivery(id: UUID(), handler: UUID(), meeting: "demo", event: "meeting.created", created: now, next: now)
        for (code, seconds) in [(0, 10), (408, 60), (429, 300), (500, 1800), (503, 3600)] {
            row.attempts += 1
            row.finish(code, at: now)
            #expect(row.state == .waiting && row.next == now.addingTimeInterval(Double(seconds)))
        }
        row.finish(503, at: now.addingTimeInterval(86400))
        #expect(row.state == .failed)
        for code in [302, 400, 401, 403, 404] {
            row.state = .waiting
            row.finish(code, at: now)
            #expect(row.state == .failed)
        }
    }
}

@Suite(.serialized) @MainActor
struct WebhookAppearanceTests {
    @Test(.freshHome) func actionSheetSwitchesTypeInBothThemes() throws {
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                            styleMask: [.titled], backing: .buffered, defer: false)
        let appearance = AppearanceController(window: host)
        let editor = EventActionsControl(frame: host.contentView?.bounds ?? .zero)
        host.contentView = editor
        host.orderFront(nil)
        defer {
            if let sheet = host.attachedSheet { host.endSheet(sheet) }
            host.orderOut(nil)
            Config.update(path: ["interface_theme"], value: nil)
            withExtendedLifetime(appearance) {}
        }
        try #require(editor.allDescendants.compactMap { $0 as? NSButton }.first { $0.tag == -1 }).performClick(nil)
        let sheet = try #require(host.attachedSheet)
        for theme in ["light", "dark"] {
            Config.update(path: ["interface_theme"], value: theme)
            #expect(sheet.backgroundColor == JournalStyle.paper)
            #expect(sheet.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (theme == "light" ? .aqua : .darkAqua))

            let content = try #require(sheet.contentView)
            content.layoutSubtreeIfNeeded()
            for segment in [1, 0, 1, 0] {
                let picker = try #require(content.allDescendants.compactMap { $0 as? NSSegmentedControl }.first)
                picker.selectedSegment = segment
                try #require(picker.sendAction(picker.action, to: picker.target))
                content.layoutSubtreeIfNeeded()
                let fields = content.allDescendants.compactMap { $0 as? NSTextField }
                #expect(fields.contains { $0.placeholderString == "URL" } == (segment == 1))
            }
        }
    }
}
