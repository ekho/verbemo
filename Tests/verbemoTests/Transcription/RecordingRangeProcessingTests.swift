import AVFoundation
import Foundation
import Testing
@testable import verbemo

@Suite(.freshHome(config: #"{"keep_audio":false,"offline_echo_cancellation":false,"transcription":{"local_diarization":false},"speaker_names":{"enabled":false},"summary":{"enabled":false}}"#))
struct RecordingRangeProcessingTests {
    private static func importedMeeting() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("source.m4a")
        // A middle second at 880 Hz, surrounded by a distinct 220 Hz tone.
        let rate = 48_000.0
        try TestAudio.write(to: source, seconds: 3, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
        ]) { _, frame in
            let time = Double(frame) / rate
            let frequency = (1..<2).contains(time) ? 880.0 : 220.0
            return Float(0.4 * sin(2 * .pi * frequency * time))
        }
        try JSONSerialization.data(withJSONObject: [
            "files": ["source": "source.m4a"], "duration_seconds": 3,
        ]).write(to: dir.appendingPathComponent("meta.json"))
        return dir
    }

    // Count rising zero crossings away from AAC's leading/trailing frames.
    private static func frequency(in file: AVAudioFile, at seconds: Double) throws -> Double {
        let rate = file.processingFormat.sampleRate
        let frames = AVAudioFrameCount(rate / 10)
        file.framePosition = AVAudioFramePosition(seconds * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        try file.read(into: buffer, frameCount: frames)
        try #require(buffer.frameLength == frames)
        let samples = try #require(buffer.floatChannelData?[0])
        let crossings = (1..<Int(frames)).filter { samples[$0 - 1] <= 0 && samples[$0] > 0 }
        return Double(crossings.count) * rate / Double(frames)
    }

    @Test func importedRangeSurvivesRestartAndFullRecordingCanBeRestored() async throws {
        try #require(!Config.keepAudio())
        let dir = try Self.importedMeeting()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.m4a")
        let original = try Data(contentsOf: source)
        let originalFile = try AVAudioFile(forReading: source)
        let originalDuration = Double(originalFile.length) / originalFile.processingFormat.sampleRate
        let range = RecordingRange(startMs: 1_000, endMs: 2_000)
        let choice = TranscriptVersions.Request(engine: "openai", diarization: nil, range: range)
        try #require(PostProcessor.markForRetranscription(dir, request: choice))
        #expect(try TranscriptVersions.readRequest(dir) == choice)

        let excerpt = FakeEngine("openai", input: .mixed, answer: { audio, _ in
            let file = try AVAudioFile(forReading: audio)
            #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 1) < 0.02)
            #expect(abs(try Self.frequency(in: file, at: 0.1) - 880) < 25)
            #expect(abs(try Self.frequency(in: file, at: 0.8) - 880) < 25)
            return [.init(start: 0.125, end: 0.75, text: "middle"),
                    .init(start: 0.875, end: 1.125, text: "last"),
                    .init(start: 1, end: 1.25, text: "past the end")]
        })
        try await TranscriptionCoordinator(engine: excerpt, onStop: { nil }).transcribeNow(dir)
        let clipped = try #require(PostProcessor.readTranscript(dir))
        #expect(clipped.segments.map(\.start_ms) == [1_125, 1_875])
        #expect(clipped.segments.map(\.end_ms) == [1_750, 2_000])
        #expect(try TranscriptVersions.appliedRange(in: dir) == range)
        #expect(try Data(contentsOf: source) == original)

        try #require(PostProcessor.markForRetranscription(dir, request: .init(
            engine: "openai", diarization: nil, range: nil)))
        let entire = FakeEngine("openai", input: .mixed, answer: { audio, _ in
            let file = try AVAudioFile(forReading: audio)
            #expect(abs(Double(file.length) / file.processingFormat.sampleRate - originalDuration) < 0.02)
            #expect(abs(try Self.frequency(in: file, at: 0.1) - 220) < 25)
            return [.init(start: 0.125, end: 0.75, text: "whole")]
        })
        try await TranscriptionCoordinator(engine: entire, onStop: { nil }).transcribeNow(dir)
        #expect(PostProcessor.readTranscript(dir)?.segments.map(\.start_ms) == [125])
        let archive = try #require(TranscriptVersions.read(dir).first { !$0.isCurrent && !$0.isRequest })
        #expect(try TranscriptVersions.appliedRange(in: archive.dir) == range)
        #expect(PostProcessor.readTranscript(archive.dir)?.segments.map(\.text) == ["middle", "last"])
        #expect(try TranscriptVersions.appliedRange(in: dir) == nil)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func participantTracksIntersectTheRangeOnTheMeetingClock() async throws {
        let dir = try ParticipantTranscriptionTests.session()
        defer { try? FileManager.default.removeItem(at: dir) }
        let range = RecordingRange(startMs: 1_200, endMs: 2_200)
        try #require(PostProcessor.markForRetranscription(dir, request: .init(
            engine: "assemblyai", diarization: nil, range: range)))
        // The first track covers 0.5…1.5 and the second 1.5…2.5 on the recording.
        let engine = FakeEngine("assemblyai", input: .multichannel, answer: { audio, _ in
            let file = try AVAudioFile(forReading: audio)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            let ms = Int((duration * 1000).rounded())
            return [.init(start: 0, end: 0.125, text: String(ms))]
        })
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        let transcript = try #require(PostProcessor.readTranscript(dir))
        #expect(transcript.segments.map(\.start_ms) == [1_200, 1_500])
        #expect(transcript.segments.map(\.end_ms) == [1_325, 1_625])
        #expect(transcript.segments.map(\.text) == ["300", "700"])

        // The second participant joins after this selection has ended.
        try #require(PostProcessor.markForRetranscription(dir, request: .init(
            engine: "assemblyai", diarization: nil, range: RecordingRange(startMs: 500, endMs: 1_000))))
        let firstOnly = FakeEngine("assemblyai", input: .multichannel)
        try await TranscriptionCoordinator(engine: firstOnly, onStop: { nil }).transcribeNow(dir)
        #expect(firstOnly.counts.heard.count == 1)
        #expect(PostProcessor.readTranscript(dir)?.segments.map(\.start_ms) == [500])
    }

    @Test func stereoArchiveIsCroppedOnceAndBothChannelsReachTheEngine() async throws {
        let dir = try TestAudio.rawSession(seconds: 3)
        defer { try? FileManager.default.removeItem(at: dir) }
        TrackCompressor.compress(sessionDir: dir)
        let archive = dir.appendingPathComponent("audio.m4a")
        let original = try Data(contentsOf: archive)
        let range = RecordingRange(startMs: 1_000, endMs: 2_000)
        try #require(PostProcessor.markForRetranscription(dir, request: .init(
            engine: "assemblyai", diarization: nil, range: range)))
        let engine = FakeEngine("assemblyai", input: .multichannel, answer: { audio, _ in
            let file = try AVAudioFile(forReading: audio)
            #expect(file.processingFormat.channelCount == 2)
            #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 1) < 0.02)
            return [.init(start: 0.125, end: 0.25, text: "near", speaker: "1A"),
                    .init(start: 0.375, end: 0.5, text: "far", speaker: "2A")]
        })
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        #expect(engine.counts.heard.count == 1)
        let transcript = try #require(PostProcessor.readTranscript(dir))
        #expect(transcript.segments.map(\.speaker) == ["me", "them"])
        #expect(transcript.segments.map(\.start_ms) == [1_125, 1_375])
        #expect(try Data(contentsOf: archive) == original)
    }

    private actor RangeDiarizer: LocalDiarizationRuntime {
        private(set) var durations: [Double] = []

        func prepare() async throws {}
        func release() async {}

        func diarize(_ audio: URL) async throws -> [SpeakerTurn] {
            let file = try AVAudioFile(forReading: audio)
            durations.append(Double(file.length) / file.processingFormat.sampleRate)
            return [.init(speakerID: "local-fixture", start: 0, end: 1)]
        }
    }

    @Test func addingSpeakersLaterReadsOnlyTheSavedRange() async throws {
        let dir = try Self.importedMeeting()
        defer { try? FileManager.default.removeItem(at: dir) }
        let range = RecordingRange(startMs: 1_000, endMs: 2_000)
        try #require(PostProcessor.markForRetranscription(dir, request: .init(
            engine: "parakeet", diarization: nil, range: range)))
        let engine = FakeEngine("parakeet", answer: { _, _ in
            [.init(start: 0.25, end: 0.75, text: "word",
                   words: [.init(start: 0.25, end: 0.75, text: "word")])]
        })
        try await TranscriptionCoordinator(engine: engine, onStop: { nil }).transcribeNow(dir)
        let runtime = RangeDiarizer()
        try await TranscriptionCoordinator(engine: engine, onStop: { nil },
            diarizerFactory: { _ in runtime }, modelFingerprint: { _ in "fixture" }).diarizeNow(dir)
        let durations = await runtime.durations
        #expect(durations.count == 1)
        #expect(durations.allSatisfy { abs($0 - 1) < 0.02 })
        #expect(DiarizationState.read(dir)?.status == .completed)
        let transcript = try #require(PostProcessor.readTranscript(dir))
        #expect(transcript.segments.map(\.start_ms) == [1_250])
        #expect(transcript.segments.map(\.end_ms) == [1_750])
    }
}
