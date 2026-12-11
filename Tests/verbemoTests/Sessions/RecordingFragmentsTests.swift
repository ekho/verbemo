import Foundation
import Testing
@testable import verbemo

@Suite(.serialized, .freshHome(config: #"{"offline_echo_cancellation":false,"keep_audio":false,"speaker_names":{"enabled":false},"summary":{"enabled":false}}"#))
struct RecordingFragmentsTests {
    private let middle = RecordingRange(startMs: 200, endMs: 800)
    private let first = Transcript.Segment(speaker: "A", start_ms: 20, end_ms: 180, text: "First.")
    private let second = Transcript.Segment(speaker: "B", start_ms: 250, end_ms: 750, text: "Second.")

    private func writeFull(_ dir: URL) throws {
        try Transcript(engine: "assemblyai", model: "test", created_at: "2026-01-01T00:00:00Z",
            segments: [first, second]).write(to: dir)
        try SpeakerNames(speakers: ["B": .init(name: "Борис", source: .model)]).write(to: dir)
        try writeSummary("Full summary", dir)
    }

    private func writeSummary(_ text: String, _ dir: URL) throws {
        try Data(text.utf8).write(to: dir.appendingPathComponent("summary.md"), options: .atomic)
        try SessionState.amend(dir, with: [SessionState.Key.summaryStale: nil])
    }

    private func queue(_ range: RecordingRange, _ dir: URL) throws {
        let request = try RecordingFragments.request(engine: "whisper", diarization: nil, range: range,
            summaryInstruction: "Keep decisions.", plan: RecordingFragments.plan(in: dir, range: range))
        try #require(PostProcessor.markForRetranscription(dir, request: request))
    }

    @Test("Apply uses the original full version and its names, including after another cut and a restart")
    func reusesOriginal() async throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("fragments")
        try writeFull(dir)
        let engine = FakeEngine("whisper")
        try queue(middle, dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(PostProcessor.readTranscript(dir)?.segments == [second])
        #expect(SpeakerNames.read(from: dir)?.name(for: "B") == "Борис")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("summary.md").path))
        try writeSummary("Summary of second", dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        let earlier = RecordingRange(startMs: 0, endMs: 200)
        try queue(earlier, dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        try writeSummary("Summary of first", dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(engine.counts.prepared == 0)
        #expect(PostProcessor.readTranscript(dir)?.segments == [first])
        #expect(try RecordingFragments.markers(in: dir) == earlier)
        #expect(try RecordingFragments.fullTranscript(in: dir)?.segments == [first, second])
        let versions = TranscriptVersions.read(dir)
        #expect(versions.count == 3)
        #expect(try String(contentsOf: versions[0].dir.appendingPathComponent("summary.md"), encoding: .utf8) == "Full summary")
        #expect(try String(contentsOf: versions[1].dir.appendingPathComponent("summary.md"), encoding: .utf8) == "Summary of second")
    }

    @Test("Repeated aligned Apply with transcription switched off sends only the selected text and instruction")
    func generatesFragmentSummaries() async throws {
        let model = FakeModel("ollama") { index, system, prompt in
            #expect((system + prompt).contains("Keep decisions."))
            #expect(prompt.contains("Second."))
            #expect(!prompt.contains("First."))
            return "Fragment summary \(index + 1)"
        }
        let home = Home.withModels([model])
        defer { try? FileManager.default.removeItem(at: home.url) }
        try home.writeConfig(["summary": ["enabled": true, "backend": "ollama"],
                              "speaker_names": ["enabled": false], "transcription": ["enabled": false]])
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("summary-only")
        try writeFull(dir)
        let engine = FakeEngine("whisper")
        try await Home.$scoped.withValue(home) {
            for _ in 0..<2 {
                try queue(middle, dir)
                let coordinator = TranscriptionCoordinator(engine: engine, onStop: { nil })
                await coordinator.resumePending(root: recordings.root)
                await coordinator.waitUntilIdle()
                #expect(try RecordingFragments.pending(in: dir) == nil)
            }
        }
        #expect(engine.counts.prepared == 0)
        #expect(model.callCount == 2)
        let versions = TranscriptVersions.read(dir)
        #expect(versions.count == 3)
        #expect(versions.filter(\.isFragment).count == 2)
        #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8).contains("Fragment summary 2"))
    }

    @Test("A cut through either side of an utterance recognizes only the clipped audio")
    func recognizesOnlyCutSpeech() async throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("cut")
        try writeFull(dir)
        let cut = RecordingRange(startMs: 500, endMs: 900)
        #expect(try RecordingFragments.plan(in: dir, range: cut) == .recognizeAudio)
        #expect(try RecordingFragments.plan(in: dir, range: .init(startMs: 0, endMs: 500)) == .recognizeAudio)
        try queue(cut, dir)
        let engine = FakeEngine("whisper", input: .mixed, answer: { _, _ in
            [.init(start: 0.02, end: 0.18, text: "Clipped speech.")]
        })
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        let segment = try #require(PostProcessor.readTranscript(dir)?.segments.first)
        #expect(engine.counts.heard.count == 1)
        #expect(segment.text == "Clipped speech.")
        #expect(segment.start_ms == 520)
        #expect(segment.end_ms == 680)
    }

    @Test("Pending full-first processing keeps audio until the original summary has completed, across restart")
    func resumesAfterFull() async throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("full-first")
        try queue(middle, dir)
        let engine = FakeEngine("whisper", input: .mixed, answer: { _, _ in
            [.init(start: 0.3, end: 0.7, text: "Whole utterance.")]
        })
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(engine.counts.heard.count == 1)
        #expect(try RecordingFragments.pending(in: dir)?.range == middle)
        #expect(try TranscriptVersions.appliedRange(in: dir) == nil)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("mic.caf").path))
        #expect(TranscriptionCoordinator.pendingSessions(in: recordings.root).count == 1)
        try writeSummary("Full recording summary", dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(engine.counts.heard.count == 1)
        #expect(try RecordingFragments.pending(in: dir) != nil)
        try writeSummary("Fragment summary", dir)
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(try RecordingFragments.pending(in: dir) == nil)
        #expect(try TranscriptVersions.appliedRange(in: dir) == middle)
        let versions = TranscriptVersions.read(dir)
        #expect(versions.count == 2)
        #expect(try String(contentsOf: versions[0].dir.appendingPathComponent("summary.md"), encoding: .utf8) == "Full recording summary")
    }

    @Test("Full-first Apply that cuts an utterance recognizes and summarizes both versions in order")
    func fullThenCut() async throws {
        let model = FakeModel("ollama") { index, _, prompt in
            if index == 0 {
                #expect(prompt.contains("Full utterance."))
                #expect(!prompt.contains("Keep decisions."))
                return "Full notes."
            }
            #expect(prompt.contains("Cut utterance."))
            #expect(prompt.contains("Keep decisions."))
            #expect(!prompt.contains("Full utterance."))
            return "Cut notes."
        }
        let home = Home.withModels([model])
        defer { try? FileManager.default.removeItem(at: home.url) }
        try home.writeConfig(["summary": ["enabled": true, "backend": "ollama"],
            "speaker_names": ["enabled": false], "keep_audio": false, "offline_echo_cancellation": false])
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("full-then-cut")
        let engine = FakeEngine("whisper", input: .mixed, answer: { _, call in
            if call == 1 { return [.init(start: 0, end: 1, text: "Full utterance.")] }
            return [.init(start: 0.02, end: 0.18, text: "Cut utterance.")]
        })
        try await Home.$scoped.withValue(home) {
            try queue(middle, dir)
            try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
            #expect(try RecordingFragments.pending(in: dir) == nil)
        }
        #expect(engine.counts.heard.count == 2)
        #expect(model.callCount == 2)
        let versions = TranscriptVersions.read(dir)
        #expect(versions.count == 2)
        #expect(try String(contentsOf: versions[0].dir.appendingPathComponent("summary.md"), encoding: .utf8).contains("Full notes."))
        #expect(try String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8).contains("Cut notes."))
        #expect(PostProcessor.readTranscript(dir)?.segments.first?.start_ms == 220)
    }

    @Test("Each accepted Apply has a separate archive identity even with byte-identical ASR output")
    func identicalBytes() throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("same-bytes")
        try writeFull(dir)
        let identical = Transcript(engine: "assemblyai", model: "test", created_at: "2026-02-01T00:00:00Z", segments: [second])
        for index in 1...3 {
            try queue(middle, dir)
            let request = try #require(try RecordingFragments.pending(in: dir))
            try request.write(to: dir)
            try TranscriptVersions.commit(identical, to: dir)
            try writeSummary("Summary \(index)", dir)
            #expect(try RecordingFragments.prepare(request, in: dir) == .complete)
        }
        let versions = TranscriptVersions.read(dir)
        #expect(versions.count == 4)
        let summaries = try versions.map { try String(contentsOf: $0.dir.appendingPathComponent("summary.md"), encoding: .utf8) }
        #expect(Set(summaries) == ["Full summary", "Summary 1", "Summary 2", "Summary 3"])
    }

    @Test("The first full version precedes an older partial history and untimed speech requires recognition")
    func legacyPartialHistory() throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("legacy")
        try TranscriptVersions.Request(engine: "whisper", diarization: nil, range: middle).write(to: dir)
        try TranscriptVersions.commit(.init(engine: "whisper", model: "test", created_at: "2025-01-01T10:00:00Z",
            segments: [second]), to: dir)
        #expect(try RecordingFragments.plan(in: dir, range: middle) == .needsFullTranscript)
        try queue(middle, dir)
        let request = try #require(try RecordingFragments.pending(in: dir))
        #expect(try RecordingFragments.prepare(request, in: dir) == .processRequest)
        let untimed = Transcript.Segment(speaker: "B", start_ms: 0, end_ms: 0, text: "Unknown timing.")
        try TranscriptVersions.commit(.init(engine: "whisper", model: "test", created_at: "2026-01-01T10:00:00Z",
            segments: [untimed]), to: dir)
        let versions = TranscriptVersions.read(dir)
        #expect(versions.first?.isCurrent == true)
        #expect(versions[1].isFragment)
        #expect(try RecordingFragments.plan(in: dir, range: middle) == .recognizeAudio)
    }

    @Test("A stale reuse consent cannot authorize clipped audio recognition or whole recording recognition")
    func scopeCannotExpand() throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("changed")
        try writeFull(dir)
        try queue(middle, dir)
        let request = try #require(try RecordingFragments.pending(in: dir))
        #expect(!PostProcessor.markForRetranscription(dir, request: .capture(engine: "openai")))
        let crossing = Transcript.Segment(speaker: "B", start_ms: 100, end_ms: 400, text: "Moved boundary.")
        try Transcript(engine: "assemblyai", model: "test", created_at: "2026-01-01T00:00:00Z",
            segments: [crossing]).write(to: dir)
        try request.write(to: dir)
        #expect(throws: (any Error).self) { try RecordingFragments.commitReusableSegments(request, in: dir) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("transcript.json"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent(TranscriptVersions.requestFile))
        #expect(throws: (any Error).self) { try RecordingFragments.prepare(request, in: dir) }
    }

    @Test("A selection in silence produces its own empty transcript and a local summary")
    func silence() async throws {
        let recordings = try TestRecordings(); defer { recordings.remove() }
        let dir = try recordings.session("quiet")
        try writeFull(dir)
        try queue(.init(startMs: 180, endMs: 250), dir)
        let engine = FakeEngine("whisper")
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(engine.counts.prepared == 0)
        #expect(PostProcessor.readTranscript(dir)?.segments.isEmpty == true)
        #expect(PostProcessor.hasCurrentSummary(dir))
        #expect(TranscriptVersions.read(dir).count == 2)
    }
}
