import Foundation
import Testing
@testable import verbemo

struct BackfillRunnerTests {
    let root = Home.sandbox().url
    let action = EventAction(name: "demo", script: "/tool", events: ["summary.ready"], enabled: true)
    let now = Date(timeIntervalSince1970: 0)

    func preview(_ target: EventAction) -> BackfillPreview {
        let rows = ["later", "first", "last"].enumerated().map { i, id in
            BackfillMeeting(id: id, title: "", recordedAt: now.addingTimeInterval([-1, -2, 0][i]),
                            revisions: ["summary.ready": "v"])
        }
        return BackfillSelection.preview(action: target, meetings: rows, now: now) { _ in false }
    }

    @Test func damagedManifestDoesNotBlockRecoveryOrPurge() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = BackfillRunner(root: root)
        let id = try runner.start(action: action, preview: preview(action))
        let directory = root.appendingPathComponent("backfill-runs")
        let snapshot = directory.appendingPathComponent(UUID().uuidString + ".body")
        try Data("preserve".utf8).write(to: snapshot)
        try Data("{".utf8).write(to: directory.appendingPathComponent(UUID().uuidString + ".json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try runner.recover()
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        #expect(try runner.runs().map(\.id) == [id])
        #expect(FileManager.default.fileExists(atPath: snapshot.path))
        try runner.purge(actionID: action.id)
        #expect(try runner.runs().isEmpty)
        #expect(FileManager.default.fileExists(atPath: snapshot.path))
    }

    @Test(arguments: [0, 1, 5, 10]) func claims(rate: Int) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var time = now
        func runner() -> BackfillRunner { BackfillRunner(root: root, clock: { time }) }
        let id = try runner().start(action: action, preview: preview(action), rate: rate)
        #expect(try runner().start(action: action, preview: preview(action)) == id)
        var other = action
        other.scriptId = UUID()
        _ = try runner().start(action: other, preview: preview(other))
        #expect(try runner().runs().filter(\.active).count == 2)
        #expect(try runner().next(id, action: action, livePending: true) == nil)
        let first = try #require(try runner().next(id, action: action))
        #expect(first.key.meeting == "first")
        #expect(try runner().next(id, action: action) == nil)
        try runner().complete(first, .success)
        if rate > 0 {
            time = now.addingTimeInterval(1 / Double(rate) - 0.001)
            #expect(try runner().next(id, action: action) == nil)
            time = now.addingTimeInterval(1 / Double(rate))
        }
        let second = try #require(try runner().next(id, action: action))
        try runner().transition(id, .cancel)
        let run = try runner().complete(second, .success)
        #expect(!run.active)
        #expect(run.items.last?.state == .cancelled)
        #expect(try runner().next(id, action: action) == nil)
    }

    @Test func liveAndRecovery() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = BackfillRunner(root: root)
        let selection = preview(action)
        let id = try runner.start(action: action, preview: selection, rate: 0)
        try BackfillLedger(root: root).mark(selection.events[0])
        #expect(try runner.next(id, action: action)?.key.meeting == "later")
        try runner.recover()
        let run = try #require(try runner.runs().first)
        #expect(run.items.map(\.state) == [.skipped, .unknown, .pending])
        try runner.purge(meeting: "last")
        #expect(try runner.next(id, action: action) == nil)
        try runner.purge(actionID: action.id)
        #expect(try runner.runs().isEmpty)
    }

    @Test func pauseAndDelay() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var hook = action
        hook.webhook = Webhook(url: "https://example.invalid")
        var time = now
        func runner() -> BackfillRunner { BackfillRunner(root: root, clock: { time }) }
        let id = try runner().start(action: hook, preview: preview(hook), rate: 0)
        let first = try #require(try runner().next(id, action: hook, prepare: { $0.body = Data([42]); return true }))
        try runner().complete(first, .retry(120))
        let second = try #require(try runner().next(id, action: hook))
        #expect(second.key.meeting == "later")
        try runner().complete(second, .success)
        try runner().transition(id, .pause)
        try runner().transition(id, .disable)
        time.addTimeInterval(172800)
        try runner().transition(id, .enable)
        #expect(try runner().next(id, action: hook) == nil)
        try runner().transition(id, .resume)
        let orphan = root.appendingPathComponent("backfill-runs/\(UUID().uuidString).body")
        try Data([1]).write(to: orphan)
        try runner().recover()
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        let retry = try #require(try runner().next(id, action: hook))
        #expect(retry.deadline == time.addingTimeInterval(86400))
        #expect(first.deliveryID == retry.deliveryID && first.body == retry.body)
        try runner().recover()
        let recovered = try #require(try runner().next(id, action: hook))
        #expect(recovered.deliveryID == first.deliveryID)
        try runner().complete(recovered, .failure("400"))
        try runner().transition(id, .retryFailed)
        let manual = try #require(try runner().next(id, action: hook, prepare: { $0.body = Data([13]); return true }))
        #expect(manual.deliveryID == first.deliveryID && manual.body == first.body)
        try runner().complete(manual, .success)
        let last = try #require(try runner().next(id, action: hook))
        try runner().transition(id, .cancel)
        let result = try runner().complete(last, .authorization)
        #expect(result.items.last?.state == .failed)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backfill-runs").path)
        #expect(!files.contains { $0.hasSuffix(".body") })
    }
}
