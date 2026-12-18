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
        var hook = Webhook(url: "https://a.invalid", summary: true, details: true)
        let row = WebhookDelivery(id: UUID(), handler: hook.id, meeting: "demo", event: "summary.ready", created: now, next: now)
        let first = WebhookQueue(root: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let summary = dir.appendingPathComponent("summary.md")
        try Data("original".utf8).write(to: summary)
        let original = try hook.snapshot(row.event, UUID(), row.id, now, dir, dir)
        try first.enqueue(row, body: original)
        try Data("changed".utf8).write(to: summary)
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
            #expect(bytes == original)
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

extension WebhookTests {
    @Test func meetingSnapshot() throws {
        let library = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        let root = library.appendingPathComponent("call")
        defer { try? FileManager.default.removeItem(at: library) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func write(_ file: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(file))
        }
        let hook = Webhook(transcript: true, speakers: true, details: true, calendar: true, participants: true)
        func data(_ settings: Webhook) throws -> MCPJSON {
            try #require(MCPJSON.parse(settings.snapshot("transcript.ready", UUID(), UUID(), Date(), root, root))["data"])
        }
        #expect(try data(hook)["calendar"] == .null)
        try write("meta.json", """
        {"title":"Call","trigger":"manual","started":"2026-01-01T10:01:00Z","duration_seconds":10,
         "calendar":{"event_id":"local","event_id_source":"eventkit","eventkit_external_id":"series",
         "scheduled_start":"2026-01-01T10:00:00Z","occurrence_date":"2026-01-01T09:00:00Z",
         "recurring":true,"detached":true,"agenda":"hidden","link":"https://example.org/?pwd=hidden",
         "participants":[{"id":"p","name":"Alex","email":"a@example.org"}]}}
        """)
        try write("speakers.json", """
        {"speakers":{"me":{"name":"Alex","source":"manual","participantID":"p"},"them ?":{"name":"Guess","source":"model","participantID":"p"}}}
        """)
        let transcript = """
        {"engine":"a","model":"b","created_at":"2026-01-01T10:00:00Z","segments":[
        {"start_ms":0,"end_ms":4,"text":"Hi","speaker":"me"},{"start_ms":4,"end_ms":5,"text":"?","speaker":"them ?"}]}
        """
        try write("transcript.json", transcript)
        let legacy = try JSONDecoder().decode(Webhook.self, from: JSONEncoder().encode(Webhook(transcript: true, speakers: true)))
        let old = try data(legacy)
        #expect(old["calendar"] == nil && old["participants"] == nil)
        #expect(old["metadata"]?["started_at"] == nil)
        #expect(try !String(decoding: old.encoded(), as: UTF8.self).contains("Alex"))
        let value = try data(hook)
        let id = MCPContract.meetingID(root: root.deletingLastPathComponent(), relative: root.lastPathComponent)
        let meeting = try MCPLibrary.meeting(id, runtime: .init(root: root.deletingLastPathComponent()), includeArchives: false)
        #expect(value["metadata"]?["meeting_id"] == .string(id))
        let expectedVersion = try #require(meeting.current.id)
        #expect(value["metadata"]?["version_id"]?.string == expectedVersion)
        #expect(value["metadata"]?["participant_assignment"] == .string("incomplete"))
        #expect(value["calendar"]?["provider_event_id"] == .null)
        #expect(value["calendar"]?["occurrence_date"] != value["calendar"]?["scheduled_start"])
        #expect(try !String(decoding: value.encoded(), as: UTF8.self).contains("hidden"))
        let rows = try #require(value["transcript"]?.array)
        #expect(rows[0]["speaker_name"] == .string("Alex"))
        #expect(rows[0]["participant_id"] == .string("p"))
        #expect(rows[1]["participant_id"] == .null && rows[1]["speaker_name"] == .null)
        #expect(try data(hook) == value)
        try write("speakers.json", "{}")
        let changed = try data(hook)
        #expect(changed["metadata"]?["revision"] != value["metadata"]?["revision"])
        #expect(changed["metadata"]?["version_id"] == value["metadata"]?["version_id"])
        try write("transcript.json", transcript.replacingOccurrences(of: "Hi", with: "Hello"))
        #expect(try data(hook)["metadata"]?["version_id"] != value["metadata"]?["version_id"])
    }
}

extension WebhookTests {
    @Test func recurringCalendarAndIndependentConsent() throws {
        let start = Date(timeIntervalSince1970: 3600)
        let meeting = CalendarWatcher.Meeting(id: "local", title: "Call", start: start,
            end: start.addingTimeInterval(600), attendees: [], link: nil, looksLikeCall: true,
            externalID: "series", occurrence: start.addingTimeInterval(-3600), recurring: true, detached: true)
        let calendar = try #require(MeetingContext(meeting: meeting, app: nil).metaFields["calendar"] as? [String: Any])
        #expect(calendar["event_id_source"] as? String == "eventkit")
        #expect(calendar["eventkit_external_id"] as? String == "series")
        #expect(calendar["occurrence_date"] as? String == "1970-01-01T00:00:00Z")
        #expect(calendar["scheduled_start"] as? String == "1970-01-01T01:00:00Z")
        let path = URL(fileURLWithPath: "/")
        for include in [false, true] {
            let hook = Webhook(transcript: true, speakers: false, details: true, calendar: !include, participants: include)
            let body = try hook.snapshot("summary.ready", UUID(), UUID(), Date(), path, path, test: true)
            let data = try #require(MCPJSON.parse(body)["data"])
            #expect((data["calendar"] != nil) == !include)
            #expect((data["participants"] != nil) == include)
            #expect(data["transcript"]?.array?.first?["speaker_name"] == nil)
            #expect(String(decoding: body, as: UTF8.self).contains("alex@example.com") == include)
        }
    }
}
