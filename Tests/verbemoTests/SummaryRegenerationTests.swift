import Foundation
import Testing
@testable import verbemo

struct SummaryRegenerationTests {
    private func run(_ model: FakeModel, _ body: () async throws -> Void) async throws {
        let home = Home.withModels([model])
        defer { try? FileManager.default.removeItem(at: home.url) }
        try home.writeConfig(["summary": ["backend": "auto"], "speaker_names": ["enabled": false]])
        try await Home.$scoped.withValue(home) { try await body() }
    }
    @Test func readySummaryCanBeRegeneratedWithoutNaming() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldTranscript = try Data(contentsOf: dir.appendingPathComponent("transcript.json"))
        try Data("old".utf8).write(to: dir.appendingPathComponent("summary.md"))
        let model = FakeModel("claude-cli", answer: "new summary")
        try await run(model) { try await PostProcessor.regenerateSummary(dir) }
        #expect(model.callCount == 1)
        #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "new summary\n")
        #expect(try Data(contentsOf: dir.appendingPathComponent("transcript.json")) == oldTranscript)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(SpeakerNames.file).path))
        #expect(!SessionClaim.isHeld(dir))
    }
    @Test func regeneratedSummaryReachesConfiguredAction() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("export summary.sh")
        let receipt = dir.appendingPathComponent("receipt")
        try Data(#"""
        #!/bin/sh
        [ "$#" -eq 2 ] || exit 1
        { echo "$1"; cat "$2/summary.md"; } > "$2/result.tmp"
        mv "$2/result.tmp" "$2/receipt"
        """#.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try await run(FakeModel("claude-cli", answer: "saved text")) {
            let action: [String: Any] = ["name": "Export", "script": script.path,
                                         "events": ["summary.ready"], "enabled": true]
            var config = Config.raw()
            config["event_actions"] = [action]
            try Home.current.writeConfig(config)
            try await PostProcessor.regenerateSummary(dir)
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: receipt.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try String(contentsOf: receipt, encoding: .utf8) == "summary.ready\nsaved text\n")
        }
    }

    @Test func summaryActionsShareDeadline() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("slow.sh")
        try Data("#!/bin/sh\necho started >> starts\nexec /bin/sleep 15\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try await run(FakeModel("claude-cli", answer: "saved")) {
            var config = Config.raw()
            config["event_action_timeout_seconds"] = 1
            config["event_actions"] = ["first", "second"].map { name -> [String: Any] in
                ["name": name, "script": script.path, "events": ["summary.ready"], "enabled": true]
            }
            try Home.current.writeConfig(config)
            try await PostProcessor.regenerateSummary(dir)
            let log = dir.appendingPathComponent("transcribe.log")
            for _ in 0..<100 {
                if (try? String(contentsOf: log, encoding: .utf8).components(separatedBy: "timed out").count) == 3 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let messages = try String(contentsOf: log, encoding: .utf8)
            #expect(messages.contains("first (summary.ready): timed out"))
            #expect(messages.contains("second (summary.ready): timed out"))
            #expect(try String(contentsOf: dir.appendingPathComponent("starts"), encoding: .utf8) == "started\nstarted\n")
        }
    }

    @Test func failedSummaryNotifiesOnceDespiteScriptFailure() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("failed.sh")
        try Data("#!/bin/sh\necho \"$1\" >> failures\nexit 9".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try await run(FakeModel("claude-cli", failing: URLError(.notConnectedToInternet))) {
            var config = Config.raw()
            config["event_actions"] = [["name": "Alert", "script": script.path,
                "events": ["processing.failed"], "enabled": true]]
            try Home.current.writeConfig(config)
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir) }
            let log = dir.appendingPathComponent("transcribe.log")
            for _ in 0..<100 {
                if (try? String(contentsOf: log, encoding: .utf8).contains("exited with status 9")) == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(try String(contentsOf: dir.appendingPathComponent("failures"), encoding: .utf8) == "processing.failed\n")
        }
    }

    @Test func pendingRequestAndBusySessionNeverCallModel() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = FakeModel("claude-cli", answer: "must not run")
        try Data("gigaam".utf8).write(to: dir.appendingPathComponent(TranscriptVersions.requestFile))
        try await run(model) {
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir) }
            try FileManager.default.removeItem(at: dir.appendingPathComponent(TranscriptVersions.requestFile))
            try SessionClaim.acquire(dir, stage: .transcribe)
            defer { SessionClaim.release(dir) }
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir) }
        }
        #expect(model.callCount == 0)
    }
    @Test func backendFailureKeepsOldSummaryAndNames() async throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("old summary".utf8).write(to: dir.appendingPathComponent("summary.md"))
        PostProcessor.rename("them A", to: "Анна", in: dir)
        let oldNames = try Data(contentsOf: dir.appendingPathComponent(SpeakerNames.file))
        let model = FakeModel("claude-cli", failing: URLError(.notConnectedToInternet))
        try await run(model) {
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir) }
        }
        #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "old summary")
        #expect(try Data(contentsOf: dir.appendingPathComponent(SpeakerNames.file)) == oldNames)
    }
}
