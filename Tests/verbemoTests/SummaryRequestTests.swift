import Foundation
import Testing
@testable import verbemo

struct SummaryRequestTests {
    @Test func automaticRetryAndExplicitProviderUseInstructionFromCommittedRange() async throws {
        let instruction = "Omit the budget discussion."
        let model = FakeModel("codex-cli") { call, _, _ in
            if call == 0 { throw URLError(.notConnectedToInternet) }
            return "Delivery notes"
        }
        let home = Home.withModels([model])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try home.writeConfig(["summary": ["backend": "codex-cli"], "speaker_names": ["enabled": false]])
        try await Home.$scoped.withValue(home) {
            let request = TranscriptVersions.Request(engine: "assemblyai", diarization: nil,
                range: RecordingRange(startMs: 3000, endMs: 5000), summaryInstruction: instruction)
            try request.write(to: dir)
            let segment = SessionFixture.meeting[1]
            try TranscriptVersions.commit(Transcript(engine: "assemblyai", model: "test",
                created_at: "2026-09-02T10:00:00Z", segments: [segment]), to: dir)
            #expect(await PostProcessor.finish(dir).summary)
            #expect(SessionState.value(dir, SessionState.Key.summaryStatus) as? String == SessionState.deferred)
            #expect(await PostProcessor.finish(dir).summary)
            #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "Delivery notes\n")
            #expect(model.prompts.count == 2)
            #expect(model.prompts.allSatisfy { $0.contains(instruction) && $0.contains(segment.text)
                && !$0.contains(SessionFixture.meeting[0].text) })

            try await PostProcessor.regenerateSummary(dir, request: SummaryRequest.capture(backend: "codex-cli"))
            #expect(model.prompts.count == 3)
            #expect(model.prompts.last?.contains(instruction) == true)
        }
    }

    @Test func savedInstructionReachesEveryChunkAndMergeUntilCleared() async throws {
        let model = FakeModel("codex-cli", answer: "Notes")
        model.promptLimit = 35
        let home = Home.withModels([model])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try await Home.$scoped.withValue(home) {
            let route = try SummaryRequest.capture(backend: "codex-cli")
            try await PostProcessor.regenerateSummary(dir, request: route.withInstruction("  Skip the warm-up.\n"))
            let prompts = model.prompts
            #expect(prompts.count > 2)
            #expect(prompts.allSatisfy { $0.hasSuffix("User instructions for this summary:\nSkip the warm-up.") })
            #expect(prompts.last?.contains("Combine them into one note.") == true)
            #expect(try MeetingSummaryInstruction.read(in: dir) == "Skip the warm-up.")
            try await PostProcessor.regenerateSummary(dir, request: route.withInstruction("  \n"))
            let blank = Array(model.prompts.dropFirst(prompts.count))
            #expect(try MeetingSummaryInstruction.read(in: dir) == "")
            #expect(blank.count == prompts.count)
            #expect(blank.allSatisfy { !$0.contains("User instructions for this summary:") && !$0.contains("Skip the warm-up.") })
        }
    }

    @Test func historicalSummaryUsesTheMeetingInstructionAndExplicitClearOutlivesLegacyMetadata() async throws {
        let first = try SessionFixture.make()
        let other = try SessionFixture.make()
        defer { for url in [first, other] { try? FileManager.default.removeItem(at: url) } }
        let legacy = "Historical focus."
        let preference = "List outstanding tasks."
        let model = FakeModel("ollama") { call, _, prompt in
            #expect(prompt.contains(preference) == (call <= 1))
            #expect(!prompt.contains(legacy))
            return "Version notes."
        }
        let models = Home.withModels([model])
        defer { try? FileManager.default.removeItem(at: models.url) }
        try models.writeConfig(["summary": ["enabled": true, "backend": "ollama"], "speaker_names": ["enabled": false]])
        try await Home.$scoped.withValue(models) {
            let legacyRequest = TranscriptVersions.Request(engine: "whisper", diarization: nil, summaryInstruction: legacy)
            try SessionState.amend(first, with: [TranscriptVersions.requestKey:
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyRequest))])
            try TranscriptVersions.Request(engine: "whisper", diarization: nil).write(to: first)
            try TranscriptVersions.commit(.init(engine: "whisper", model: "test", created_at: "2026-03-01T10:00:00Z",
                segments: [SessionFixture.meeting[0]]), to: first)
            let history = try #require(TranscriptVersions.read(first).first { !$0.isCurrent })
            #expect(try MeetingSummaryInstruction.read(in: first) == legacy)
            let provider = try SummaryRequest.capture(backend: "ollama")
            try await PostProcessor.regenerateSummary(history.dir, request: provider.withInstruction(preference))
            #expect(try MeetingSummaryInstruction.read(in: first) == preference)
            #expect(!FileManager.default.fileExists(atPath: history.dir.appendingPathComponent(MeetingSummaryInstruction.filename).path))
            try await PostProcessor.regenerateSummary(first, request: provider)
            try await PostProcessor.regenerateSummary(history.dir, request: provider.withInstruction("  "))
            try await PostProcessor.regenerateSummary(first, request: provider)
            #expect(try Data(contentsOf: first.appendingPathComponent(MeetingSummaryInstruction.filename)).isEmpty)
            #expect(try MeetingSummaryInstruction.read(in: first).isEmpty)
            #expect(try MeetingSummaryInstruction.read(in: other).isEmpty)
            #expect(model.callCount == 4)
        }
    }

    @Test func blankFragmentInstructionClearsTheMeetingPreferenceDuringAdmission() throws {
        let dir = try SessionFixture.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        try MeetingSummaryInstruction.save("Saved preference", in: dir)
        let range = RecordingRange(startMs: 3000, endMs: 5000)
        let request = RecordingFragments.request(engine: "whisper", diarization: nil, range: range,
            summaryInstruction: "  ", plan: .reuseSegments)
        #expect(PostProcessor.markForRetranscription(dir, request: request))
        #expect(try MeetingSummaryInstruction.read(in: dir).isEmpty)
    }

    @Test func selectedProviderIsFrozenAndDoesNotChangeOtherMeetings() async throws {
        let chosen = FakeModel("codex-cli") { _, system, prompt in
            #expect(system.contains("English"))
            #expect(prompt.contains("Original template"))
            return "chosen"
        }
        let configured = FakeModel("claude-cli", answer: "configured")
        let home = Home.withModels([configured, chosen])
        let first = try SessionFixture.make()
        let second = try SessionFixture.make()
        defer { for url in [home.url, first, second] { try? FileManager.default.removeItem(at: url) } }
        try home.writeConfig(["summary": ["backend": "claude-cli", "language": "English", "template": "Original template"]])
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            let before = try Data(contentsOf: Config.path)
            try await PostProcessor.regenerateSummary(first, request: request)
            #expect(try Data(contentsOf: Config.path) == before)
            try await PostProcessor.regenerateSummary(second)
            #expect(try String(contentsOf: first.appendingPathComponent("summary.md"), encoding: .utf8) == "chosen\n")
            #expect(try String(contentsOf: second.appendingPathComponent("summary.md"), encoding: .utf8) == "configured\n")
            try home.writeConfig(["summary": ["enabled": false, "backend": "none", "language": "Russian"]])
            try await PostProcessor.regenerateSummary(first, request: request)
            #expect(chosen.callCount == 2 && configured.callCount == 1)
            #expect(request.settings.language == "English")
        }
    }

    @Test(arguments: [true, false]) func selectedFailureCannotFallBackOrBecomeBackgroundWork(explicit: Bool) async throws {
        let chosen = FakeModel("codex-cli", failing: LLMError.exit(1, "Not logged in"))
        let other = FakeModel("claude-cli", answer: "must not receive transcript")
        let home = Home.withModels([other, chosen])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try home.writeConfig(["summary": ["backend": "codex-cli"], "speaker_names": ["enabled": false]])
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: explicit ? "codex-cli" : nil)
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir, request: request) }
            try home.writeConfig(["summary": ["backend": "claude-cli"], "speaker_names": ["enabled": false]])
            for _ in 0..<8 { #expect(await PostProcessor.finish(dir).isEmpty) }
            #expect(chosen.callCount == 1 && other.callCount == 0)
            #expect(SessionState.value(dir, SessionState.Key.summaryFailedFor) as? String == request.fingerprint)
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir, request: request) }
            #expect(chosen.callCount == 2 && other.callCount == 0)
        }
    }

    @Test func accessFailureNeverSendsTranscriptOrChangesOldSummary() async throws {
        let backend = LLMBackend(name: "codex-cli", model: nil, checkAccess: { throw LLMError.exit(1, "Not logged in") }) { _, _ in
            Issue.record("Unavailable backend received the transcript")
            return "wrong"
        }
        let home = Home.sandbox(languageModels: { _ in [backend] })
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try Data("old".utf8).write(to: dir.appendingPathComponent("summary.md"))
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir, request: request) }
            #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "old")
            #expect(!SessionClaim.isHeld(dir))
        }
    }

    @Test func cancelledReplacementKeepsOldSummary() async throws {
        let model = FakeModel("codex-cli", failing: CancellationError())
        let home = Home.withModels([model])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try Data("old".utf8).write(to: dir.appendingPathComponent("summary.md"))
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir, request: request) }
            #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "old")
            #expect(!SessionClaim.isHeld(dir))
        }
    }
    @Test func unwritableMetadataStopsBeforeSendingText() async throws {
        let model = FakeModel("codex-cli", answer: "must not send")
        let home = Home.withModels([model])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        let meta = dir.appendingPathComponent("meta.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: meta.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: meta.path) }
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(dir, request: request) }
            #expect(model.callCount == 0)
        }
    }

    @Test func selectedArchiveUsesRootClaimAndDoesNotReplaceCurrentSummary() async throws {
        let model = FakeModel("codex-cli", answer: "archive replacement")
        let home = Home.withModels([model])
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try Data("old archive".utf8).write(to: dir.appendingPathComponent("summary.md"))
        let archive = try #require(try TranscriptVersions.archiveCurrent(dir))
        try Transcript(engine: "assemblyai", model: "newer", created_at: "2026-10-22T11:00:00Z",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 1000, text: "New transcript only")]).write(to: dir)
        try Data("current summary".utf8).write(to: dir.appendingPathComponent("summary.md"))
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            try SessionClaim.acquire(dir, stage: .transcribe)
            await #expect(throws: (any Error).self) { try await PostProcessor.regenerateSummary(archive, request: request) }
            SessionClaim.release(dir)
            #expect(model.callCount == 0)
            try await PostProcessor.regenerateSummary(archive, request: request)
            #expect(try String(contentsOf: archive.appendingPathComponent("summary.md"), encoding: .utf8) == "archive replacement\n")
            #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "current summary")
            #expect(SessionState.value(dir, SessionState.Key.summaryManual) == nil)
            #expect(model.prompts.first?.contains("Фёдор") == true)
            #expect(model.prompts.first?.contains("New transcript only") == false)
        }
    }

    @Test func cancellationInFlightCannotPublishEvenIfBackendIgnoresIt() async throws {
        let gate = Gate()
        let entered = Gate()
        let backend = LLMBackend(name: "codex-cli", model: nil) { _, _ in
            entered.open()
            await gate.pass()
            return "late replacement"
        }
        let home = Home.sandbox(languageModels: { _ in [backend] })
        let dir = try SessionFixture.make()
        defer { for url in [home.url, dir] { try? FileManager.default.removeItem(at: url) } }
        try Data("old".utf8).write(to: dir.appendingPathComponent("summary.md"))
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            let task = Task { try await PostProcessor.regenerateSummary(dir, request: request) }
            await entered.pass()
            task.cancel()
            gate.open()
            await #expect(throws: (any Error).self) { try await task.value }
            #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) == "old")
            #expect(!SessionClaim.isHeld(dir))
        }
    }

    @Test func parallelRequestsKeepIndependentRoutesAndPrompts() async throws {
        let entered = Gate(), release = Gate()
        let codex = LLMBackend(name: "codex-cli", model: nil) { system, _ in
            entered.open()
            await release.pass()
            #expect(system.contains("English"))
            return "first"
        }
        let ollama = LLMBackend(name: "ollama", model: "local") { system, _ in
            #expect(system.contains("Russian"))
            return "second"
        }
        let home = Home.sandbox(languageModels: { LLMBackend.chain(preference: $0, from: [codex, ollama]) })
        let first = try SessionFixture.make(), second = try SessionFixture.make()
        defer { for url in [home.url, first, second] { try? FileManager.default.removeItem(at: url) } }
        try home.writeConfig(["summary": ["language": "English"]])
        try await Home.$scoped.withValue(home) {
            let request = try SummaryRequest.capture(backend: "codex-cli")
            let task = Task { try await PostProcessor.regenerateSummary(first, request: request) }
            await entered.pass()
            try home.writeConfig(["summary": ["language": "Russian", "backend": "ollama"]])
            let next = try SummaryRequest.capture(backend: "ollama")
            do { try await PostProcessor.regenerateSummary(second, request: next) }
            catch { release.open(); throw error }
            release.open()
            try await task.value
            #expect(try String(contentsOf: first.appendingPathComponent("summary.md"), encoding: .utf8) == "first\n")
            #expect(try String(contentsOf: second.appendingPathComponent("summary.md"), encoding: .utf8) == "second\n")
        }
    }

    @Test func keyResolutionUsesTheSameConfigurationSnapshotAsEndpoint() throws {
        let home = Home.sandbox()
        defer { try? FileManager.default.removeItem(at: home.url) }
        try Home.$scoped.withValue(home) {
            let old = home.url.appendingPathComponent("old-key")
            let new = home.url.appendingPathComponent("new-key")
            try Data("old synthetic key".utf8).write(to: old)
            try Data("new synthetic key".utf8).write(to: new)
            let snapshot: [String: Any] = ["transcription": ["openai": ["api_key_path": old.path]]]
            try home.writeConfig(["transcription": ["openai": ["api_key_path": new.path]]])
            #expect(Credentials.summaryOpenAIKey(in: snapshot) == "old synthetic key")
        }
    }

}
