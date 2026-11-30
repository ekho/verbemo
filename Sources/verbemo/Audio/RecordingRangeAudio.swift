import AVFoundation
import Foundation

/// A bounded view of the original tracks for one recognition job. File offsets
/// in the returned metadata are relative to the selected fragment's start.
struct RecordingRangeAudio {
    static let folderPrefix = ".transcription-range-"
    let directory: URL
    let meta: SessionMeta

    static func prepare(_ range: RecordingRange, in session: URL, meta: SessionMeta) throws -> Self {
        let fm = FileManager.default
        let root = session.standardizedFileURL.resolvingSymlinksInPath()
        var identities = ["pcm-v1", String(range.startMs), String(range.endMs)]
        struct Source: Hashable {
            let file: String
            let offset: Int
        }
        var sources: [Source] = []
        var tracks: [SessionMeta.Track] = []
        for track in meta.tracks {
            let url = root.appendingPathComponent(track.file)
            guard track.file == url.lastPathComponent, !track.file.contains("\\"),
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
                  track.offsetMs >= 0 else { throw DiarizationAudioSource.SourceError.invalidPath }
            let offset = track.channel == nil ? track.offsetMs : 0
            identities += [track.speaker, String(track.channel ?? -1)]
            let source = Source(file: track.file, offset: offset)
            let index: Int
            if let existing = sources.firstIndex(of: source) {
                index = existing
            } else {
                index = sources.count
                sources.append(source)
                let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                identities += [track.file, String(offset), String(info?.fileSize ?? -1),
                               String(info?.contentModificationDate?.timeIntervalSince1970 ?? 0)]
            }
            tracks.append(.init(file: "track-\(index).wav", speaker: track.speaker,
                                offsetMs: max(0, offset - range.startMs),
                                channel: track.channel, participant: track.participant))
        }

        // Keep provider job IDs and response caches in the same namespace on a
        // retry. Different markers or source files can never pick up that job.
        let digest = DiarizationArtifacts.sha256(Data(identities.joined(separator: "\u{1f}").utf8))
        let directory = root.appendingPathComponent(folderPrefix + digest, isDirectory: true)
        guard directory.resolvingSymlinksInPath().path == directory.path else {
            throw DiarizationAudioSource.SourceError.invalidPath
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let projected = SessionMeta(tracks: tracks, title: meta.title, attendees: meta.attendees,
                                    app: meta.app, callAudio: meta.callAudio)
        let result = Self(directory: directory, meta: projected)
        do {
            for (index, source) in sources.enumerated() {
                try Task.checkCancellation()
                let input = root.appendingPathComponent(source.file)
                let output = directory.appendingPathComponent("track-\(index).wav")
                // A missing original remains missing: the existing input logic
                // distinguishes an absent microphone from a lost participant.
                guard (try? output.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
                    else { throw DiarizationAudioSource.SourceError.invalidPath }
                if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
                guard fm.fileExists(atPath: input.path) else { continue }
                if (try input.resourceValues(forKeys: [.fileSizeKey])).fileSize == 0 {
                    // Recorder placeholders are treated as silent by TranscriptionInputs.
                    try Data().write(to: output, options: .withoutOverwriting)
                    continue
                }
                try extract(input, offsetMs: source.offset, range: range, to: output)
                // Offline echo cancellation derives its retry identity from the
                // input's mtime as well as its bounded directory, channel and size.
                if let date = try input.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    try fm.setAttributes([.modificationDate: date], ofItemAtPath: output.path)
                }
            }
        } catch {
            result.removeAudio()
            throw error
        }
        return result
    }

    func removeAudio() {
        let fm = FileManager.default
        for name in Set(meta.tracks.map(\.file) + TranscriptionScratch.derivedAudio) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func extract(_ input: URL, offsetMs: Int, range: RecordingRange, to output: URL) throws {
        let reader = try AVAudioFile(forReading: input)
        let format = reader.processingFormat
        let rate = format.sampleRate
        guard rate.isFinite, rate > 0 else { throw DiarizationAudioSource.SourceError.invalidPCM }
        func frame(at marker: Int) -> AVAudioFramePosition {
            let value = ceil(Double(max(0, marker - offsetMs)) * rate / 1000)
            return value >= Double(reader.length) ? reader.length : AVAudioFramePosition(value)
        }
        let start = frame(at: range.startMs)
        let end = frame(at: range.endMs)
        let writer = try AVAudioFile(forWriting: output, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard start < end else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)
        else { throw DiarizationAudioSource.SourceError.invalidPCM }
        reader.framePosition = start
        while reader.framePosition < end {
            try Task.checkCancellation()
            try reader.read(into: buffer, frameCount: AVAudioFrameCount(min(16_384, end - reader.framePosition)))
            guard buffer.frameLength > 0 else { throw DiarizationAudioSource.SourceError.invalidPCM }
            try writer.write(from: buffer)
        }
    }
}

extension RecordingRange {
    var diarizationSourcePrefix: String { "diarization-source-range-\(startMs)-\(endMs)-" }

    /// Engines and the diarizer work on the fragment clock. Published text is
    /// seekable on the full recording, including after a deferred speaker pass.
    func onRecordingClock(_ segments: [Transcript.Segment]) -> [Transcript.Segment] {
        let duration = endMs - startMs
        return segments.compactMap { segment in
            guard segment.start_ms < duration, segment.end_ms >= 0 else { return nil }
            return .init(speaker: segment.speaker,
                         start_ms: startMs + max(0, segment.start_ms),
                         end_ms: startMs + min(duration, max(segment.start_ms, segment.end_ms)),
                         text: segment.text)
        }
    }
}
