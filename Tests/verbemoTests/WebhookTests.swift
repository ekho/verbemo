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
