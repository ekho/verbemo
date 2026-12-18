import Foundation
import CryptoKit

/// Milliseconds on the original meeting timeline. The end marker is exclusive.
struct RecordingRange: Codable, Equatable, Sendable {
    let startMs: Int
    let endMs: Int

    enum CodingKeys: String, CodingKey {
        case startMs = "start_ms"
        case endMs = "end_ms"
    }

    func validate() throws {
        guard startMs >= 0, endMs > startMs else { throw CocoaError(.coderInvalidValue) }
    }
}

/// The latest result remains at the recording root for CLI and hook compatibility.
/// Previous results have their own transcript, names, summary and processing state.
enum TranscriptVersions {
    // A generation token survives journal cleanup without hashing gigabytes of audio.
    static func recordBackfillRevision(_ event: String, in directory: URL) throws {
        guard event == "meeting.updated" || event == "audio.saved" else { return }
        try Data(UUID().uuidString.utf8).write(to: directory.appendingPathComponent(".\(event).revision"), options: .atomic)
    }

    static func backfillRevision(_ event: String, in directory: URL, artifacts: URL? = nil) throws -> String? {
        let file: URL
        switch event {
        case "meeting.created": return "created"
        case "meeting.updated", "audio.saved": file = directory.appendingPathComponent(".\(event).revision")
        case "summary.ready": file = (artifacts ?? directory).appendingPathComponent("summary.md")
        case "transcript.ready": file = (artifacts ?? directory).appendingPathComponent("transcript.json")
        case "speakers.ready":
            let root = artifacts ?? directory
            var names: [String: String] = [:]
            if let data = try backfillData(root.appendingPathComponent("speakers.json")),
               let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let mapping = json["names"] as? [String: String] {
                names = mapping.filter { !$0.key.isEmpty && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            var assignments: [[String: Any]] = []
            if let data = try backfillData(root.appendingPathComponent("transcript.json")),
               let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let segments = json["segments"] as? [[String: Any]],
               segments.contains(where: { segment in
                   guard let label = segment["speaker"] as? String else { return false }
                   return !["me", "them", "speaker", "", "?"].contains(label) && !label.hasSuffix(" ?")
               }) {
                assignments = segments.map { $0.filter { ["start_ms", "end_ms", "speaker"].contains($0.key) } }
            }
            guard !names.isEmpty || !assignments.isEmpty else { return nil }
            return id(try JSONSerialization.data(withJSONObject: ["labels": assignments, "names": names], options: .sortedKeys))
        default: return nil
        }
        let digest = try backfillData(file).map(id)
        return digest ?? (event == "audio.saved" ? "legacy-audio" : nil)
    }

    private static func backfillData(_ file: URL) throws -> Data? {
        do {
            let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { return nil }
            let data = try Data(contentsOf: file)
            return data.isEmpty ? nil : data
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    static let requestFile = "transcribe.requested"
    static let requestKey = "transcription_request"

    struct Request: Codable, Equatable, Sendable {
        let engine: String
        // nil is an explicit opt-out, independent of subsequent settings changes.
        let diarization: DiarizationState.Request?
        let range: RecordingRange?
        let summaryInstruction: String?
        let fragmentID: UUID?
        let fragmentPlan: RecordingFragments.Plan?

        init(engine: String, diarization: DiarizationState.Request?, range: RecordingRange? = nil,
             summaryInstruction: String? = nil, fragmentID: UUID? = nil, fragmentPlan: RecordingFragments.Plan? = nil) {
            self.fragmentID = fragmentID
            self.fragmentPlan = fragmentPlan
            self.engine = engine
            self.diarization = diarization
            self.range = range
            let instruction = summaryInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.summaryInstruction = instruction?.isEmpty == true && fragmentID == nil ? nil : instruction
        }

        static func capture(engine: String, range: RecordingRange? = nil, summaryInstruction: String? = nil) -> Self {
            Self(engine: engine, diarization: Config.localDiarizationEnabled() && !Config.cloudEngines.contains(engine)
                ? .init(engine: engine, threshold: Config.diarizationThreshold(),
                        explicit: true, model: Config.diarizationModel()) : nil, range: range,
                summaryInstruction: summaryInstruction)
        }

        /// Reuse the meeting's selection when an entry point only changes the engine.
        static func repeating(in dir: URL, engine: String) throws -> Self {
            if let pending = try TranscriptVersions.readRequest(dir) {
                return capture(engine: engine, range: pending.range, summaryInstruction: pending.summaryInstruction)
            }
            return try capture(engine: engine, range: TranscriptVersions.appliedRange(in: dir),
                               summaryInstruction: TranscriptVersions.appliedSummaryInstruction(in: dir))
        }

        func validate() throws {
            try range?.validate()
            guard EngineResolver.knownEngines.contains(engine),
                  (fragmentID == nil) == (fragmentPlan == nil), fragmentID == nil || range != nil,
                  diarization.map({ $0.engine == engine && $0.threshold.isFinite
                      && (0.3...1.2).contains($0.threshold) }) ?? true else {
                throw CocoaError(.coderReadCorrupt)
            }
        }

        func write(to dir: URL) throws {
            try validate()
            try JSONEncoder().encode(self).write(
                to: dir.appendingPathComponent(requestFile), options: .atomic)
        }
    }

    static func readRequest(_ dir: URL) throws -> Request? {
        guard isRequested(dir) else { return nil }
        let data = try Data(contentsOf: dir.appendingPathComponent(requestFile))
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           EngineResolver.knownEngines.contains(text) {
            return .capture(engine: text)
        }
        let request = try JSONDecoder().decode(Request.self, from: data)
        try request.validate()
        return request
    }

    /// The committed transcript owns its recording range, even while a replacement is queued.
    static func appliedRange(in dir: URL) throws -> RecordingRange? {
        guard let metadata = SessionState.read(dir) else {
            throw SessionState.StateError.unreadable(dir.appendingPathComponent("meta.json"))
        }
        guard let request = metadata[requestKey] else { return nil }
        guard let fields = request as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
        guard let raw = fields["range"], !(raw is NSNull) else { return nil }
        guard let object = raw as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
        let range = try JSONDecoder().decode(RecordingRange.self, from: JSONSerialization.data(withJSONObject: object))
        try range.validate()
        return range
    }

    static func appliedSummaryInstruction(in dir: URL) -> String? {
        let request = SessionState.value(dir, requestKey) as? [String: Any]
        return request?["summaryInstruction"] as? String
    }

    static let journalDirectory = ".transcript-commit"
    private static let transactionFiles: Set<String> = [
        "transcript.json", "transcript.md", SpeakerNames.file, "meta.json",
        "asr.json", "diarization.json", "summary.md", DiarizationArtifacts.candidateFile, requestFile,
    ]

    private static func rejectSymbolicLinks(_ urls: [URL]) throws {
        for url in urls where (try? url.resourceValues(
            forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    struct Version {
        let dir: URL
        let engine: String
        let model: String
        let createdAt: Date
        let state: SessionInventory.Step
        let isCurrent: Bool
        let isRequest: Bool
        var diarization: DiarizationState.Request? = nil
        var hasSavedRequest = false
        var isFragment = false
        var sequence = 0

        var title: String {
            let name = RecordingsEngineName.name(engine)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: localised("en_US", "ru_RU"))
            formatter.dateStyle = .medium
            formatter.timeStyle = .medium
            let stamp = formatter.string(from: createdAt)
            let speakers = hasSavedRequest ? " · " + (diarization?.model.title
                ?? localised("Diarization off", "Без диаризации")) : ""
            let fragment = isFragment ? localised("Fragment · ", "Фрагмент · ") : ""
            return fragment + (isRequest ? "\(name) · \(state.described)" : "\(name) · \(stamp)") + speakers
        }
    }

    static func isRequested(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(requestFile).path)
    }

    static func read(_ dir: URL) -> [Version] {
        let fm = FileManager.default
        let currentData = try? Data(contentsOf: dir.appendingPathComponent("transcript.json"))
        let currentID = currentData.map { archiveID($0, in: dir) }
        let archives = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent("transcripts"),
            includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        var versions = archives.compactMap { folder -> Version? in
            // A snapshot of the current generation is hidden, including one
            // saved under an older folder scheme. Identical transcript bytes
            // with a different bound speaker timeline remain distinct.
            if let currentData, let currentID,
               let archivedData = try? Data(contentsOf: folder.appendingPathComponent("transcript.json")),
               archivedData == currentData,
               archiveID(archivedData, in: folder) == currentID { return nil }
            return version(in: folder, current: false)
        }.sorted { ($0.sequence, $0.createdAt, $0.dir.path) < ($1.sequence, $1.createdAt, $1.dir.path) }
        if let current = version(in: dir, current: true) { versions.append(current) }
        if versions.contains(where: \.isFragment),
           let full = versions.firstIndex(where: { !$0.isFragment && DiarizationState.persisted(in: $0.dir).isFinal }),
           full != 0 {
            let original = versions.remove(at: full)
            versions.insert(original, at: 0)
        }
        let fragment = try? RecordingFragments.pending(in: dir)
        let awaitingFragment = fragment.map { !RecordingFragments.isPublished($0, metadata: SessionState.read(dir)) } ?? false
        if isRequested(dir) || awaitingFragment {
            let request = (try? readRequest(dir)) ?? fragment
            let engine = request?.engine
            let created = (try? dir.appendingPathComponent(requestFile).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            versions.append(Version(dir: dir, engine: engine ?? Config.transcriptionEngine(), model: "",
                createdAt: created, state: requestState(dir), isCurrent: false, isRequest: true,
                diarization: request?.diarization, hasSavedRequest: true, isFragment: fragment != nil))
        }
        return versions
    }

    static func requestState(_ dir: URL) -> SessionInventory.Step {
        if let failure = SessionState.value(dir, SessionState.Key.transcriptionFailed) as? String {
            return .failed(failure)
        }
        if SessionState.value(dir, SessionState.Key.transcriptionDeferred) as? Bool == true { return .deferred }
        return Config.transcriptionEnabled() || SessionState.value(dir, RecordingFragments.pendingKey) != nil ? .pending : .off
    }

    private static func version(in dir: URL, current: Bool) -> Version? {
        guard let transcript = PostProcessor.readTranscript(dir) else { return nil }
        let metadata = SessionState.read(dir)
        let saved = metadata?[requestKey] as? [String: Any]
        return Version(dir: dir, engine: transcript.engine, model: transcript.model,
            createdAt: creationDate(transcript.created_at),
            state: .done, isCurrent: current, isRequest: false,
            diarization: DiarizationState.read(dir)?.request,
            hasSavedRequest: saved != nil,
            isFragment: saved?["range"] is [String: Any],
            sequence: metadata?["transcript_version_sequence"] as? Int ?? 0)
    }

    private static func creationDate(_ value: String) -> Date {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: value) ?? ISO8601DateFormatter().date(from: value) ?? .distantPast
    }

    private static func id(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct TimelineIdentity: Decodable {
        let schemaVersion: Int
        let transcriptSHA256: String
        let generationFingerprint: String
    }

    /// Keep the historical transcript JSON hash for legacy/unbound results.
    /// A valid speaker timeline adds its inference generation to the archive
    /// identity without changing the canonical transcript or sidecar hashes.
    private static func archiveID(_ data: Data, in dir: URL) -> String {
        let jsonHash = id(data)
        let request = SessionState.value(dir, requestKey) as? [String: Any]
        let generation = (request?["fragmentID"] as? String).flatMap(UUID.init(uuidString:))
        let base = generation.map { id(Data("\(jsonHash)|\($0.uuidString)".utf8)) } ?? jsonHash
        guard let timeline = try? Data(contentsOf: dir.appendingPathComponent(
            DiarizationArtifacts.timelineFile)),
              let identity = try? JSONDecoder().decode(TimelineIdentity.self, from: timeline),
              identity.schemaVersion == 1,
              identity.transcriptSHA256 == jsonHash,
              identity.generationFingerprint.count == 64,
              identity.generationFingerprint.allSatisfy({ $0.isHexDigit })
        else { return base }
        return id(Data("verbemo-transcript-version-v1\u{1f}\(base)\u{1f}\(identity.generationFingerprint)".utf8))
    }

    /// Publish a complete snapshot with a directory rename. Hidden staging folders
    /// are ignored on recovery, and a retry of the same snapshot is idempotent.
    @discardableResult
    static func archiveCurrent(_ dir: URL) throws -> URL? {
        let fm = FileManager.default
        let current = dir.appendingPathComponent("transcript.json")
        guard fm.fileExists(atPath: current.path) else { return nil }
        let data = try Data(contentsOf: current)
        let archives = dir.appendingPathComponent("transcripts")
        try fm.createDirectory(at: archives, withIntermediateDirectories: true)
        let identity = archiveID(data, in: dir)
        let destination = archives.appendingPathComponent(identity, isDirectory: true)
        let target = archives.appendingPathComponent(identity)
        if fm.fileExists(atPath: destination.path) {
            guard let saved = try? Data(contentsOf: destination.appendingPathComponent("transcript.json")),
                  saved == data, archiveID(saved, in: destination) == identity
            else { throw CocoaError(.fileWriteFileExists) }
            return destination
        }
        let staging = archives.appendingPathComponent(".\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for file in ["transcript.json", "transcript.md", SpeakerNames.file, "summary.md", "meta.json",
                     "asr.json", "diarization.json"] {
            let source = dir.appendingPathComponent(file)
            if fm.fileExists(atPath: source.path) { try fm.copyItem(at: source, to: staging.appendingPathComponent(file)) }
        }
        if var meta = SessionState.read(staging) {
            meta.removeValue(forKey: RecordingFragments.pendingKey)
            meta.removeValue(forKey: RecordingFragments.markersKey)
            meta["transcript_session_name"] = dir.lastPathComponent
            try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
                .write(to: staging.appendingPathComponent("meta.json"), options: .atomic)
        }
        try fm.moveItem(at: staging, to: target)
        return destination
    }

    /// Publish the files that identify one transcript generation under a
    /// journal. A process killed between renames leaves the old generation in
    /// the journal for the next claimant to restore.
    static func commit(
        _ transcript: Transcript, to dir: URL,
        sidecars: [String: Data?] = [:], metadata: [String: Any?] = [:],
        preserveRemoteNames: Bool = true, sourceNames: SpeakerNames? = nil, summary: String? = nil,
        archivePrevious: Bool = true
    ) throws {
        try SessionLock.withLock(dir) {
            try recover(dir)
            let fm = FileManager.default
            let oldJSON = try? Data(contentsOf: dir.appendingPathComponent("transcript.json"))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let json = try encoder.encode(transcript)
            if oldJSON == json, !isRequested(dir), sidecars.isEmpty, metadata.isEmpty { return }

            if archivePrevious { try archiveCurrent(dir) }
            let manual = SpeakerNames.read(from: dir)?.speakers.filter {
                $0.value.source == .manual || $0.value.source == .integration
            } ?? [:]
            let integrated = Set(try (SessionState.read(dir)?["call_audio"] == nil ? [] : SessionMeta.read(from: dir).tracks)
                .compactMap { $0.participant?.speakerID })
            let retained = (preserveRemoteNames ? manual : manual.filter { $0.key == "me" || integrated.contains($0.key) }).reduce(into: [String: SpeakerNames.Entry]()) { result, pair in
                let (label, entry) = pair
                if integrated.contains(label) { result[label] = entry; return }
                let retained: SpeakerNames.Entry?
                if entry.participantID == nil { retained = entry }
                else { retained = entry.manualName.map { SpeakerNames.Entry(name: $0, source: .manual) } }
                result[label] = retained
            }
            let names = sourceNames ?? (retained.isEmpty ? nil : SpeakerNames(speakers: retained))
            let title = SessionState.value(dir, "transcript_session_name") as? String
                ?? dir.lastPathComponent
            guard var nextMeta = SessionState.read(dir) else {
                throw SessionState.StateError.unreadable(dir.appendingPathComponent("meta.json"))
            }
            let request = try readRequest(dir)
            if archivePrevious, nextMeta[RecordingFragments.pendingKey] != nil || nextMeta["transcript_version_sequence"] != nil {
                let previous = nextMeta["transcript_version_sequence"] as? Int ?? 0
                guard previous < Int.max else { throw CocoaError(.coderReadCorrupt) }
                nextMeta["transcript_version_sequence"] = previous + 1
            }
            if let request {
                nextMeta[requestKey] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))
                nextMeta[SessionState.Key.transcriptionEngine] = request.engine
                if request.range != nil { nextMeta[SessionState.Key.preserveAudioForRange] = true }
            }
            if isRequested(dir) || oldJSON != nil {
                let reset: [String: Any?] = [
                    SessionState.Key.summaryStale: oldJSON != nil && fm.fileExists(atPath: dir.appendingPathComponent("summary.md").path) ? true : nil,
                    SessionState.Key.speakersStatus: nil, SessionState.Key.summaryStatus: nil,
                    SessionState.Key.summaryManual: nil,
                    SessionState.Key.speakersFailedFor: nil, SessionState.Key.summaryFailedFor: nil,
                    SessionState.Key.speakersDeferrals: nil, SessionState.Key.summaryDeferrals: nil,
                    SessionState.Key.transcriptionFailed: nil, SessionState.Key.transcriptionAttempts: nil,
                    SessionState.Key.transcriptionDeferred: nil,
                ]
                for (key, value) in reset {
                    if let value { nextMeta[key] = value } else { nextMeta.removeValue(forKey: key) }
                }
            }
            for (key, value) in metadata {
                if let value { nextMeta[key] = value } else { nextMeta.removeValue(forKey: key) }
            }
            if summary != nil {
                nextMeta.removeValue(forKey: SessionState.Key.summaryStale)
                nextMeta.removeValue(forKey: RecordingFragments.pendingKey)
            }
            let meta = try JSONSerialization.data(withJSONObject: nextMeta, options: [.prettyPrinted, .sortedKeys])
            let namesData = try names.map { try encoder.encode($0) }
            var next: [String: Data?] = [
                "transcript.md": Data(transcript.rendered(title: title, names: names).utf8),
                "transcript.json": json,
                SpeakerNames.file: namesData,
                "meta.json": meta,
            ]
            if request?.fragmentID != nil {
                // A failed summary for this new fragment must never display its predecessor's text.
                next.updateValue(summary.map { Data($0.utf8) }, forKey: "summary.md")
            }
            for (file, data) in sidecars {
                guard ["asr.json", "diarization.json"].contains(file) else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                next.updateValue(data, forKey: file)
            }
            // Candidate text is private retry state. Its disappearance is part
            // of publishing the final generation, including crash recovery.
            next.updateValue(nil, forKey: DiarizationArtifacts.candidateFile)
            if isRequested(dir) { next.updateValue(nil, forKey: requestFile) }
            let journal = dir.appendingPathComponent(journalDirectory)
            let previous = journal.appendingPathComponent("previous")
            let staged = journal.appendingPathComponent("staged")
            try rejectSymbolicLinks([dir, journal, previous, staged]
                + next.keys.map { dir.appendingPathComponent($0) })
            try fm.createDirectory(at: previous, withIntermediateDirectories: true)
            do {
                try fm.createDirectory(at: staged, withIntermediateDirectories: true)
                var existing: [String] = []
                for file in next.keys.sorted() {
                    let old = dir.appendingPathComponent(file)
                    if fm.fileExists(atPath: old.path) {
                        try fm.copyItem(at: old, to: previous.appendingPathComponent(file))
                        existing.append(file)
                    }
                    if let data = next[file] ?? nil {
                        try data.write(to: staged.appendingPathComponent(file), options: .atomic)
                    }
                }
                try encoder.encode(Journal(files: next.keys.sorted(), existing: existing))
                    .write(to: journal.appendingPathComponent("manifest.json"), options: .atomic)
                for file in next.keys.sorted() {
                    let target = dir.appendingPathComponent(file)
                    if let data = next[file] ?? nil {
                        try data.write(to: target, options: .atomic)
                    } else if fm.fileExists(atPath: target.path) {
                        try fm.removeItem(at: target)
                    }
                }
                try Data().write(to: journal.appendingPathComponent("published"), options: .atomic)
                try fm.removeItem(at: journal)
            } catch {
                try? recover(dir)
                throw error
            }
        }
    }

    private struct Journal: Codable {
        let files: [String]
        let existing: [String]
    }

    /// Called under the session claim before interpreting transcript.json.
    static func recover(_ dir: URL) throws {
        let fm = FileManager.default
        let journal = dir.appendingPathComponent(journalDirectory)
        try rejectSymbolicLinks([dir, journal])
        guard fm.fileExists(atPath: journal.path) else { return }
        let previous = journal.appendingPathComponent("previous")
        let staged = journal.appendingPathComponent("staged")
        let manifestURL = journal.appendingPathComponent("manifest.json")
        let published = journal.appendingPathComponent("published")
        try rejectSymbolicLinks([previous, staged, manifestURL, published])
        if fm.fileExists(atPath: published.path) {
            try fm.removeItem(at: journal)
            return
        }
        guard fm.fileExists(atPath: manifestURL.path) else {
            // Publication never began: only private staging may exist.
            try fm.removeItem(at: journal)
            return
        }
        let manifest = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: manifestURL))
        guard Set(manifest.files).count == manifest.files.count,
              Set(manifest.existing).count == manifest.existing.count,
              Set(manifest.files).isSubset(of: transactionFiles),
              Set(manifest.existing).isSubset(of: Set(manifest.files))
        else { throw CocoaError(.fileReadCorruptFile) }
        try rejectSymbolicLinks(manifest.files.flatMap {
            [dir.appendingPathComponent($0), previous.appendingPathComponent($0)]
        })
        for file in manifest.files {
            let target = dir.appendingPathComponent(file)
            if manifest.existing.contains(file) {
                let old = try Data(contentsOf: previous.appendingPathComponent(file))
                try old.write(to: target, options: .atomic)
            } else if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
        }
        try fm.removeItem(at: journal)
    }
}

enum RecordingsEngineName {
    static func name(_ id: String) -> String {
        switch id {
        case "local", "parakeet": return "Parakeet"
        case "whisper": return "Whisper"
        case "gigaam": return "GigaAM"
        case "nemotron": return "Nemotron 3.5 ASR"
        case "assemblyai": return "AssemblyAI"
        case "openai": return "OpenAI"
        case "elevenlabs": return "ElevenLabs"
        case "auto": return localised("Automatic", "Автоматически")
        default: return id
        }
    }
}
