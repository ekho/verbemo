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
