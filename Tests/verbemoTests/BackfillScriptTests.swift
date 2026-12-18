import Foundation
import Testing
@testable import verbemo

struct BackfillScriptTests {
    let root = Home.sandbox().url
    var folder: URL { root.appendingPathComponent("real folder") }
    var output: URL { folder.appendingPathComponent("output") }
    var runner: BackfillRunner { BackfillRunner(root: root) }
    let action = EventAction(name: "demo", script: "/tool", events: ["summary.ready"], enabled: true)

    func start(second: Bool = false) throws -> UUID {
        let now = Date()
        let paths = second ? [folder, root.appendingPathComponent("other")] : [folder]
        let rows = try paths.enumerated().map { index, path in
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try Data("first".utf8).write(to: path.appendingPathComponent("summary.md"))
            return try BackfillMeeting.current(directory: path, title: "", recordedAt: now.addingTimeInterval(Double(index - 2)),
                audioAccessible: false, historyUnknown: false, subscriptions: ["summary.ready"])
        }
        let preview = BackfillSelection.preview(action: action, meetings: rows, now: now) { _ in false }
        return try runner.start(action: action, preview: preview, rate: 0)
    }

    @Test func liveSuccessWithoutArchiveFlags() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let home = Home.sandbox()
        defer { try? FileManager.default.removeItem(at: home.url) }
        try Home.$scoped.withValue(home) {
            try FileManager.default.createDirectory(at: home.configDirectory, withIntermediateDirectories: true)
            var target = action
            target.script = root.appendingPathComponent("live.sh").path
            try "#!/bin/sh\ntest -z \"$VERBEMO_BACKFILL\"".write(toFile: target.script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.script)
            try #require(EventAction.save([target]))
            try Data("summary".utf8).write(to: root.appendingPathComponent("summary.md"))
            EventAction.start("summary.ready", in: root).wait()
            let revision = try #require(try TranscriptVersions.backfillRevision("summary.ready", in: root))
            let key = BackfillKey(action: target, meeting: root.path, event: "summary.ready", revision: revision)
            #expect(try BackfillLedger.shared.contains(key))
        }
    }

    @Test func liveSuccessCannotAcknowledgeInterruptedScript() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try start()
        let first = try #require(try runner.next(id, action: action))
        try BackfillLedger(root: root).mark(first.key)
        try runner.recover()
        #expect(try runner.transition(id, .retryFailed).items.first?.state == .unknown)
        #expect(try runner.next(id, action: action) == nil)
        try runner.transition(id, .retry(first.deliveryID))
        #expect(try runner.next(id, action: action)?.deliveryID == first.deliveryID)
    }

    @Test func recoveryAndExplicitRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try start()
        let first = try #require(try runner.next(id, action: action))
        try runner.recover()
        #expect(try runner.transition(id, .retryFailed).items.first?.state == .unknown)
        let sent = try await BackfillScript.step(id, action: action, runner: runner, load: { [action] }) { _, _, _, _ in
            Issue.record("unexpected launch")
            return 0
        }
        #expect(!sent)
        try Data("changed".utf8).write(to: folder.appendingPathComponent("summary.md"))
        try runner.transition(id, .retry(first.deliveryID))
        let retried = try await BackfillScript.step(id, action: action, runner: runner, load: { [action] }) { target, event, path, item in
            #expect(try runner.runs().first?.items.first?.state == .sending)
            var script = target
            script.script = root.appendingPathComponent("test.sh").path
            let body = """
            #!/bin/sh
            echo "$1" > output
            echo "$2" >> output
            echo "$VERBEMO_BACKFILL" >> output
            echo "$VERBEMO_BACKFILL_ID" >> output
            echo "$VERBEMO_DELIVERY_ID" >> output
            echo "$VERBEMO_OCCURRED_AT" >> output
            echo "$VERBEMO_MEETING_RECORDED_AT" >> output
            cat summary.md >> output
            """
            try body.write(toFile: script.script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.script)
            return try await script.launch(event, in: path, deadline: .now() + 5, archive: item)
        }
        #expect(retried)
        let row = try #require(try runner.runs().first?.items.first)
        #expect(try BackfillLedger(root: root).contains(row.key))
        #expect(row.key.revision != first.key.revision)
        let lines = try String(contentsOf: output, encoding: .utf8).components(separatedBy: "\n")
        try #require(lines.count == 8)
        #expect(Array(lines.prefix(5)) == ["summary.ready", folder.path, "1", id.uuidString, first.deliveryID.uuidString])
        #expect(lines[5] == row.occurredAt.ISO8601Format())
        #expect(lines[6] == row.recordedAt?.ISO8601Format())
        #expect(lines[7] == "changed")
    }

    @Test(arguments: [false, true]) func failureContinues(timeout: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try start(second: true)
        var calls = 0
        for _ in 0..<3 {
            _ = try await BackfillScript.step(id, action: action, runner: runner, load: { [action] }) { _, _, _, _ in
                calls += 1
                if calls > 1 { return 0 }
                if timeout { throw URLError(.timedOut) }
                return 3
            }
        }
        #expect(calls == 2)
        #expect(try runner.runs().first?.items.map(\.state) == [.failed, .success])
    }

    @Test(arguments: ["live", "path", "deleted"]) func recheck(change: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try start()
        if change == "deleted" { try FileManager.default.removeItem(at: folder) }
        let sent = try await BackfillScript.step(id, action: action, runner: runner, load: {
            var target = action
            if change == "path" { target.script += ".changed" }
            if change == "live" {
                let key = try #require(try runner.runs().first?.items.first?.key)
                try BackfillLedger(root: root).mark(key)
            }
            return [target]
        }) { _, _, _, _ in
            Issue.record("unexpected launch")
            return 0
        }
        #expect(!sent)
        let run = try #require(try runner.runs().first)
        if change == "path" { #expect(run.paused) }
        else { #expect(run.items.first?.state == .skipped) }
    }
}
