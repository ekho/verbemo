import Foundation

/// Shared with Windows. An empty file is an explicit choice and overrides legacy version metadata.
enum MeetingSummaryInstruction {
    static let filename = "summary-instruction.txt"

    static func read(in meeting: URL, versions: [TranscriptVersions.Version]? = nil) throws -> String {
        let file = meeting.appendingPathComponent(filename)
        do {
            let resource = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard resource.isSymbolicLink != true, resource.isRegularFile == true else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Existing meetings may have instructions only in a pending request or a saved version.
        }
        func nonempty(_ value: String?) -> String? {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        if let text = try nonempty(RecordingFragments.pending(in: meeting)?.summaryInstruction) { return text }
        if let text = try nonempty(TranscriptVersions.readRequest(meeting)?.summaryInstruction) { return text }
        if let text = nonempty(TranscriptVersions.appliedSummaryInstruction(in: meeting)) { return text }
        guard FileManager.default.fileExists(atPath: meeting.appendingPathComponent("transcripts").path) else { return "" }
        let history = (versions ?? TranscriptVersions.read(meeting)).filter { !$0.isCurrent && !$0.isRequest }
        for version in history.sorted(by: { ($0.sequence, $0.createdAt, $0.dir.path) > ($1.sequence, $1.createdAt, $1.dir.path) }) {
            if let text = nonempty(TranscriptVersions.appliedSummaryInstruction(in: version.dir)) { return text }
        }
        return ""
    }

    static func save(_ text: String, in meeting: URL) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try Data(clean.utf8).write(to: meeting.appendingPathComponent(filename), options: .atomic)
    }
}
