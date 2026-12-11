import Foundation

/// A pending Apply survives the full-recording pass, its summary, and a restart.
enum RecordingFragments {
    enum Plan: String, Codable, Sendable { case needsFullTranscript, reuseSegments, recognizeAudio }
    static let pendingKey = "pending_recording_fragment"
    static let markersKey = "recording_fragment_markers"

    static func request(engine: String, diarization: DiarizationState.Request?, range: RecordingRange,
                        summaryInstruction: String?, plan: Plan) -> TranscriptVersions.Request {
        .init(engine: engine, diarization: diarization, range: range,
              summaryInstruction: summaryInstruction, fragmentID: UUID(), fragmentPlan: plan)
    }

    private static func source(in dir: URL, versions: [TranscriptVersions.Version]? = nil) throws -> TranscriptVersions.Version? {
        // An intermediate transcript waiting for speaker inference can also be archived.
        // Prefer a finished full version so its original speaker labels survive the cut.
        let versions = (versions ?? TranscriptVersions.read(dir)).filter { !$0.isRequest }
        for version in versions where try TranscriptVersions.appliedRange(in: version.dir) == nil {
            if DiarizationState.persisted(in: version.dir).isFinal { return version }
        }
        return nil
    }

    static func fullTranscript(in dir: URL, versions: [TranscriptVersions.Version]? = nil) throws -> Transcript? {
        guard let full = try source(in: dir, versions: versions) else { return nil }
        return try transcript(at: full.dir)
    }

    private static func transcript(at dir: URL) throws -> Transcript {
        try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: dir.appendingPathComponent("transcript.json")))
    }

    static func plan(in dir: URL, range: RecordingRange) throws -> Plan {
        try range.validate()
        guard let full = try fullTranscript(in: dir) else { return .needsFullTranscript }
        return slicesSpeech(range, in: full) ? .recognizeAudio : .reuseSegments
    }

    static func cutBoundaries(_ range: RecordingRange, in segments: [Transcript.Segment]) -> (start: Bool, end: Bool) {
        let start = segments.contains { $0.start_ms < range.startMs && range.startMs < $0.end_ms }
        let end = segments.contains { $0.start_ms < range.endMs && range.endMs < $0.end_ms }
        return (start, end)
    }

    static func hasUntimedSpeech(in segments: [Transcript.Segment]) -> Bool {
        segments.contains {
            $0.end_ms <= $0.start_ms && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func slicesSpeech(_ range: RecordingRange, in transcript: Transcript) -> Bool {
        let cuts = cutBoundaries(range, in: transcript.segments)
        return cuts.start || cuts.end || hasUntimedSpeech(in: transcript.segments)
    }

    private static func selectedSegments(_ range: RecordingRange, in transcript: Transcript) -> [Transcript.Segment] {
        transcript.segments.filter {
            $0.start_ms >= range.startMs && $0.end_ms <= range.endMs && $0.start_ms < range.endMs
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func markers(in dir: URL) throws -> RecordingRange? {
        if let raw = SessionState.value(dir, markersKey) {
            if raw is NSNull { return nil }
            let range = try decode(RecordingRange.self, raw)
            try range.validate()
            return range
        }
        if let pending = try TranscriptVersions.readRequest(dir) { return pending.range }
        return try TranscriptVersions.appliedRange(in: dir)
    }

    private static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ raw: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: raw))
    }

    static func pending(in dir: URL) throws -> TranscriptVersions.Request? {
        guard let raw = SessionState.value(dir, pendingKey) else { return nil }
        let request = try decode(TranscriptVersions.Request.self, raw)
        guard request.fragmentID != nil else { throw CocoaError(.coderReadCorrupt) }
        try request.validate()
        return request
    }

    /// Called under the session claim. Publish the entire intent before starting any stage.
    static func queue(_ request: TranscriptVersions.Request, in dir: URL) throws {
        guard let range = request.range, request.fragmentID != nil else { throw CocoaError(.coderInvalidValue) }
        try request.validate()
        guard try pending(in: dir) == nil, !TranscriptVersions.isRequested(dir) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let currentPlan = try plan(in: dir, range: range)
        if currentPlan == .needsFullTranscript && request.fragmentPlan != .needsFullTranscript ||
            currentPlan == .recognizeAudio && request.fragmentPlan == .reuseSegments {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let instruction = request.summaryInstruction { try MeetingSummaryInstruction.save(instruction, in: dir) }
        try SessionState.amend(dir, with: [pendingKey: try object(request), markersKey: try object(range),
            SessionState.Key.preserveAudioForRange: true, SessionState.Key.transcriptionFailed: nil,
            SessionState.Key.transcriptionAttempts: nil, SessionState.Key.transcriptionDeferred: nil])
        EventAction.notify("meeting.updated", in: dir)
    }

    static func isPublished(_ request: TranscriptVersions.Request, metadata: [String: Any]?) -> Bool {
        guard let id = request.fragmentID,
              let applied = metadata?[TranscriptVersions.requestKey] as? [String: Any],
              let raw = applied["fragmentID"] as? String else { return false }
        return UUID(uuidString: raw) == id
    }

    /// Background sweeps may run between committing the intent and writing its transcript.
    /// Only the explicitly requested full-first pass may send a preceding version for summary.
    static func permitsPostProcessing(in dir: URL, metadata: [String: Any]) -> Bool {
        guard let raw = metadata[pendingKey] else { return true }
        guard let request = try? decode(TranscriptVersions.Request.self, raw) else { return false }
        if isPublished(request, metadata: metadata) { return true }
        guard request.fragmentPlan == .needsFullTranscript else { return false }
        do { return try TranscriptVersions.appliedRange(in: dir) == nil }
        catch { return false }
    }

    static func canRunWithoutASR(in dir: URL) -> Bool {
        guard let request = try? pending(in: dir), let range = request.range else { return false }
        return isPublished(request, metadata: SessionState.read(dir)) || (try? plan(in: dir, range: range)) == .reuseSegments
    }

    /// Summary regeneration and the background sweep can independently finish the last stage.
    static func finishIfSummarized(in dir: URL) throws {
        guard let request = try pending(in: dir), isPublished(request, metadata: SessionState.read(dir)),
              DiarizationState.persisted(in: dir).isFinal, PostProcessor.hasCurrentSummary(dir) else { return }
        try SessionState.amend(dir, with: [pendingKey: nil])
    }

    enum Next { case processRequest, finishPublishedTranscript, complete }

    /// Called under the session claim before each stage, including recovery after a crash.
    static func prepare(_ request: TranscriptVersions.Request, in dir: URL) throws -> Next {
        if let staged = try TranscriptVersions.readRequest(dir) {
            let preparingFull = request.fragmentPlan == .needsFullTranscript && staged.fragmentID == nil &&
                staged.range == nil && staged.engine == request.engine && staged.diarization == request.diarization
            guard staged == request || preparingFull else { throw CocoaError(.fileReadCorruptFile) }
            return .processRequest
        }
        if isPublished(request, metadata: SessionState.read(dir)) {
            guard DiarizationState.persisted(in: dir).isFinal, PostProcessor.hasCurrentSummary(dir) else {
                return .finishPublishedTranscript
            }
            try SessionState.amend(dir, with: [pendingKey: nil])
            return .complete
        }
        if let full = try source(in: dir) {
            if full.isCurrent, request.fragmentPlan == .needsFullTranscript, !PostProcessor.hasCurrentSummary(dir) {
                return .finishPublishedTranscript
            }
            try request.write(to: dir)
        } else if request.fragmentPlan != .needsFullTranscript {
            throw CocoaError(.fileReadNoSuchFile)
        } else if PostProcessor.readTranscript(dir) != nil, try TranscriptVersions.appliedRange(in: dir) == nil {
            // The full transcript is already here, but its speaker stage is unfinished.
            return .finishPublishedTranscript
        } else {
            try TranscriptVersions.Request(engine: request.engine, diarization: request.diarization).write(to: dir)
        }
        TranscriptionScratch.remove(in: dir, includingDerivedAudio: true)
        return .processRequest
    }

    static func commitReusableSegments(_ request: TranscriptVersions.Request, in dir: URL) throws -> Bool {
        guard request.fragmentID != nil, let range = request.range else { return false }
        guard let full = try source(in: dir) else { throw CocoaError(.fileReadNoSuchFile) }
        let original = try transcript(at: full.dir)
        if slicesSpeech(range, in: original) {
            guard request.fragmentPlan != .reuseSegments else { throw CocoaError(.fileReadCorruptFile) }
            return false
        }
        let segments = selectedSegments(range, in: original)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let clipped = Transcript(engine: original.engine, model: original.model, created_at: stamp.string(from: Date()), segments: segments)
        let labels = Set(segments.map(\.speaker))
        var names = SpeakerNames.read(from: full.dir) ?? SpeakerNames()
        names.speakers = names.speakers.filter { labels.contains($0.key) }
        try TranscriptVersions.commit(clipped, to: dir,
            sidecars: [DiarizationArtifacts.asrFile: nil, DiarizationArtifacts.timelineFile: nil],
            metadata: [DiarizationState.key: nil,
                       "transcription_input": "transcript_segments", "echo_filter": nil],
            sourceNames: names, summary: segments.isEmpty
                ? localised("There is no speech in the selected fragment.", "В выбранном фрагменте нет речи.") : nil)
        EventAction.notify("transcript.ready", in: dir)
        if segments.contains(where: { !["", "me", "them", "speaker"].contains($0.speaker) && !SpeakerNames.isUnknown($0.speaker) }) {
            EventAction.notify("speakers.ready", in: dir)
        }
        if segments.isEmpty { EventAction.notify("summary.ready", in: dir) }
        return true
    }
}
