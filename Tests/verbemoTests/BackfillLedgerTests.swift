import Foundation
import Testing
@testable import verbemo

struct BackfillLedgerTests {
    @Test func identity() throws {
        let raw = Data(#"{"name":"old","script":"/tool","enabled":false,"events":[]}"#.utf8)
        var action = try JSONDecoder().decode(EventAction.self, from: raw)
        let id = action.id
        action.name = "new"
        let saved = try JSONDecoder().decode(EventAction.self, from: JSONEncoder().encode(action))
        #expect(saved.id == id)
        #expect(!saved.enabled && saved.backfillRate == 1)
        #expect(EventAction(name: "new", script: "/tool", events: [], enabled: true).id != id)
    }

    @Test func migrationAndEditWithoutSubscribers() throws {
        let home = Home.sandbox()
        defer { try? FileManager.default.removeItem(at: home.url) }
        try Home.$scoped.withValue(home) {
            let raw = Data(#"{"event_actions":[{"name":"old","script":"/tool","enabled":false,"events":[]}]}"#.utf8)
            try FileManager.default.createDirectory(at: home.configDirectory, withIntermediateDirectories: true)
            try raw.write(to: Config.path)
            let first = try #require(EventAction.configured.first)
            #expect(EventAction.configured.first?.id == first.id)
            #expect(!first.enabled)
            #expect(try TranscriptVersions.backfillRevision("meeting.updated", in: home.url) == nil)
            EventAction.notify("meeting.updated", in: home.url)
            #expect(try TranscriptVersions.backfillRevision("meeting.updated", in: home.url) != nil)
        }
    }

    @Test func speakersWithoutNames() throws {
        let root = Home.sandbox().url
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = root.appendingPathComponent("transcript.json")
        try Data(#"{"segments":[{"speaker":"one"}]}"#.utf8).write(to: transcript)
        let first = try #require(try TranscriptVersions.backfillRevision("speakers.ready", in: root))
        try Data(#"{"segments":[{"speaker":"two"}]}"#.utf8).write(to: transcript)
        #expect(try first != TranscriptVersions.backfillRevision("speakers.ready", in: root))
    }

    @Test func markers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = BackfillLedger(root: root)
        var action = EventAction(name: "x", script: "", events: [], enabled: true, webhook: Webhook(url: "https://example.invalid"))
        let summary = root.appendingPathComponent("summary.md")
        func key() throws -> BackfillKey {
            let revision = try #require(try TranscriptVersions.backfillRevision("summary.ready", in: root))
            return BackfillKey(action: action, meeting: root.path, event: "summary.ready", revision: revision)
        }
        try Data("a".utf8).write(to: summary)
        let first = try key()
        try ledger.mark(first)
        let queue = WebhookQueue(root: root.appendingPathComponent("webhooks"))
        try queue.enqueue(WebhookDelivery(id: UUID(), handler: action.id, meeting: root.path,
                                          event: first.event, created: .distantPast, next: .distantPast), body: Data())
        #expect(queue.history.count == 1)
        queue.purge()
        #expect(queue.history.isEmpty)
        action.webhook?.credential = UUID()
        #expect(try BackfillLedger(root: root).contains(key()))
        action.webhook?.summary = true
        #expect(try !ledger.contains(key()))
        try ledger.mark(key())
        action.webhook?.summary = false
        #expect(try ledger.contains(key()))
        action.webhook?.url += "/new"
        #expect(try !ledger.contains(key()))
        action.webhook?.url = "https://example.invalid"
        try Data("b".utf8).write(to: summary)
        #expect(try !ledger.contains(key()))
        try ledger.purge(meeting: root.path)
        #expect(try !ledger.contains(first))
        try ledger.mark(first)
        try ledger.purge(actionID: action.id)
        #expect(try !ledger.contains(first))
    }
}
