import AppKit
import AVFoundation
import Testing
@testable import verbemo

@Suite(.serialized) @MainActor
struct MeetingPlaybackTests {
    @Test(.freshHome(config: #"{"summary":{"backend":"codex-cli"},"transcription":{"enabled":true,"engine":"whisper","diarization":{"enabled":false}}}"#), .speaking(.russian))
    func markerEditorValidatesAndQueuesOneRequestWithTheDisplayedRangeAndInstruction() async throws {
        let recordings = try TestRecordings()
        defer { recordings.remove() }
        let dir = try recordings.session("2026-11-30-120000-range", seconds: 5)
        try TranscriptVersions.commit(.init(engine: "whisper", model: "fixture", created_at: "2026-11-30T12:00:00Z",
            segments: [.init(speaker: "me", start_ms: 500, end_ms: 1_500, text: "Первая реплика."),
                       .init(speaker: "me", start_ms: 2_000, end_ms: 4_000, text: "Вторая реплика.")]), to: dir)
        try TranscriptVersions.Request(engine: "whisper", diarization: nil,
                                      range: .init(startMs: 2_000, endMs: 4_000)).write(to: dir)
        try TranscriptVersions.commit(.init(engine: "whisper", model: "fixture", created_at: "2026-11-30T12:10:00Z",
            segments: [.init(speaker: "me", start_ms: 2_000, end_ms: 4_000, text: "Вторая реплика.")]), to: dir)
        let app = ApplicationWindow()
        let library = MeetingLibraryController(root: recordings.root, hostWindow: app.panel)
        app.libraryProvider = { library }
        app.navigate(.allMeetings)
        let scenario = Task { @MainActor in
            try await exerciseRangeEditor(app: app, library: library, dir: dir)
        }
        let outcome = await scenario.result
        for task in app.stopForTermination() + library.stopForTermination() { await task.value }
        try outcome.get()
    }

    private func exerciseRangeEditor(app: ApplicationWindow, library: MeetingLibraryController, dir: URL) async throws {
        app.panel.setContentSize(.init(width: 760, height: 640))
        var queued: [URL] = []
        library.onRetranscribe = { queued.append($0) }
        try #require(await library.reveal(dir))
        let player = try #require(library.contentView.allDescendants.compactMap { $0 as? MeetingPlaybackView }.first)
        await player.settled()
        func button(_ id: String) throws -> NSButton {
            try #require(player.allDescendants.first { $0.identifier?.rawValue == id } as? NSButton)
        }
        func activate(_ button: NSButton) throws {
            try #require(button.isEnabled)
            #expect(button.sendAction(button.action, to: button.target))
        }
        let toggle = try button("playback.range")
        func openEditor() throws {
            toggle.state = .on
            try activate(toggle)
        }
        try #require(toggle.isEnabled)
        let instructions = player.summaryInstructionSection
        let disclosure = try #require(instructions.allDescendants.first { $0.identifier?.rawValue == "playback.instruction.toggle" } as? NSButton)
        try activate(disclosure)
        instructions.instruction.field.stringValue = "Пропусти обсуждение ужина."
        instructions.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: instructions.instruction.field))
        try openEditor()
        let editor = player.rangeEditor
        try #require(!editor.isHidden)
        #expect(MeetingRangeEditor.milliseconds(editor.start.stringValue) == 2_000)
        #expect(MeetingRangeEditor.milliseconds(editor.end.stringValue) == 4_000)
        let versions = try #require(library.contentView.allDescendants.first { $0.identifier?.rawValue == "transcript-versions" } as? NSPopUpButton)
        versions.selectItem(at: 0)
        #expect(versions.sendAction(versions.action, to: versions.target))
        if editor.isHidden { try openEditor() }
        #expect(MeetingRangeEditor.milliseconds(editor.start.stringValue) == 2_000)
        #expect(MeetingRangeEditor.milliseconds(editor.end.stringValue) == 4_000)
        try activate(button("playback.range.start.previous"))
        #expect(editor.validatedBounds?.startMs == 500)
        editor.end.stringValue = "0:00,1"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.end))
        #expect(!editor.apply.isEnabled)
        editor.end.stringValue = "0:01"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.end))
        #expect(editor.apply.isEnabled)
        #expect(editor.feedback.stringValue.contains("повторная расшифровка"))
        try activate(editor.apply)
        for _ in 0..<150 where app.panel.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let confirmation = try #require(app.panel.attachedSheet)
        app.panel.endSheet(confirmation, returnCode: .alertSecondButtonReturn)
        for _ in 0..<150 where !editor.apply.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        #expect(queued.isEmpty)
        #expect(MeetingRangeEditor.milliseconds(editor.end.stringValue) == 1_000)
        try activate(button("playback.range.end.next"))
        #expect(editor.validatedBounds?.endMs == 1_500)
        #expect(editor.apply.isEnabled)
        #expect(editor.feedback.isHidden)
        #expect(!instructions.instruction.isHidden)
        #expect(queued.isEmpty)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            app.panel.appearance = NSAppearance(named: appearance)
            app.panel.contentView?.layoutSubtreeIfNeeded()
            for control: NSView in [editor.start, editor.end, editor.apply] {
                let rect = control.convert(control.bounds, to: player)
                #expect(rect.width > 0 && rect.minX >= 0 && rect.maxX <= player.bounds.width + 1)
            }
            if let output = ProcessInfo.processInfo.environment["VERBEMO_RANGE_SHOTS"] {
                let image = try #require(player.bitmapImageRepForCachingDisplay(in: player.bounds))
                player.cacheDisplay(in: player.bounds, to: image)
                try #require(image.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent("verbemo-range-\(name).png"))
            }
        }
        try activate(editor.apply)
        for _ in 0..<100 where queued.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(app.panel.attachedSheet == nil)
        #expect(queued.map { $0.resolvingSymlinksInPath().path } == [dir.resolvingSymlinksInPath().path])
        let request = try #require(try RecordingFragments.pending(in: dir))
        #expect(request.range == RecordingRange(startMs: 500, endMs: 1_500))
        #expect(request.fragmentPlan == .reuseSegments)
        #expect(try RecordingFragments.markers(in: dir) == request.range)
        #expect(request.summaryInstruction == "Пропусти обсуждение ужина.")
    }

    @Test(.freshHome(config: #"{"summary":{"backend":"codex-cli"},"transcription":{"enabled":true,"engine":"whisper","diarization":{"enabled":false}}}"#), .speaking(.russian))
    func missingFullVersionRequiresConsentBeforeSavingOrQueuingTheFragment() async throws {
        let recordings = try TestRecordings()
        defer { recordings.remove() }
        let dir = try recordings.session("2026-12-11-120000-full-first", seconds: 5)
        let app = ApplicationWindow()
        let library = MeetingLibraryController(root: recordings.root, hostWindow: app.panel)
        app.libraryProvider = { library }
        app.navigate(.allMeetings)
        var queued = 0
        library.onRetranscribe = { _ in queued += 1 }
        defer {
            _ = app.stopForTermination()
            _ = library.stopForTermination()
        }
        try #require(await library.reveal(dir))
        let player = try #require(library.contentView.allDescendants.compactMap { $0 as? MeetingPlaybackView }.first)
        await player.settled()
        let scissors = try #require(player.allDescendants.first { $0.identifier?.rawValue == "playback.range" } as? NSButton)
        scissors.state = .on
        try #require(scissors.sendAction(scissors.action, to: scissors.target))
        let editor = player.rangeEditor
        editor.start.stringValue = "0:01"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.start))
        editor.end.stringValue = "0:03"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.end))
        try #require(editor.apply.isEnabled)
        try #require(editor.apply.sendAction(editor.apply.action, to: editor.apply.target))
        for _ in 0..<150 where app.panel.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let sheet = try #require(app.panel.attachedSheet)
        #expect(sheet.contentView?.allDescendants.compactMap { $0 as? NSButton }
            .contains { $0.title == "Расшифровать всю запись и создать фрагмент" } == true)
        #expect(try RecordingFragments.pending(in: dir) == nil)
        #expect(try RecordingFragments.markers(in: dir) == nil)
        app.panel.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        for _ in 0..<150 where queued == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(queued == 1)
        let pending = try #require(try RecordingFragments.pending(in: dir))
        #expect(pending.fragmentPlan == .needsFullTranscript)
        #expect(try RecordingFragments.markers(in: dir) == RecordingRange(startMs: 1_000, endMs: 3_000))
    }

    @Test func rangeTimeAcceptsLongMeetingsAndRejectsMalformedValues() {
        #expect(MeetingRangeEditor.milliseconds("1:02:30") == 3_750_000)
        #expect(MeetingRangeEditor.time(3_750_750) == "1:02:30")
        for value in ["", "0:01,3", "2.5", ":12", "1:60", "-1", "1.2.3", "1:02:03:04", String(repeating: "9", count: 40)] {
            #expect(MeetingRangeEditor.milliseconds(value) == nil)
        }
    }

    @Test(.freshHome) func bothSourcesPlayOnTheirRecordedTimeline() async throws {
        let dir = Home.current.url.appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("meta.json"))
        try TestAudio.write(to: dir.appendingPathComponent("mic.caf"), seconds: 1, sampleRate: 16_000) { _, _ in 0.2 }
        try TestAudio.write(to: dir.appendingPathComponent("system.caf"), seconds: 1, sampleRate: 16_000) { _, _ in 0.4 }
        try SessionState.amend(dir, with: ["files": ["mic": "mic.caf", "system": "system.caf"], "start_offset_ms": ["mic": 0, "system": 500]])
        let item = try await MeetingPlaybackView.makeItem(MeetingPlaybackView.sources(in: dir))
        #expect(abs(try await item.asset.load(.duration).seconds - 1.5) < 0.01)
        let reader = try AVAssetReader(asset: item.asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: try await item.asset.loadTracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = item.audioMix
        reader.add(output)
        #expect(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
            let result = values.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            #expect(result == kCMBlockBufferNoErr)
            samples += values
        }
        #expect(reader.status == .completed)
        #expect(samples.count >= 24_000)
        guard samples.count >= 24_000 else { return }
        #expect(abs(samples[4_000] - 0.1) < 0.01)
        #expect(abs(samples[12_000] - 0.3) < 0.01)
        #expect(abs(samples[20_000] - 0.2) < 0.01)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["mic.caf", "system.caf", "meta.json"])
    }

    @Test(.freshHome, .speaking(.russian)) func transcriptTimestampPlaysTheSharedTimelineAndDisablesWithoutAudio() async throws {
        let dir = try TestAudio.rawSession(seconds: 4)
        defer { try? FileManager.default.removeItem(at: dir) }
        let player = MeetingPlaybackView()
        player.player.isMuted = true
        player.setMeeting(dir)
        await player.settled()
        let transcript = Transcript(engine: "nemotron", model: "test", created_at: "", segments: [
            .init(speaker: "me", start_ms: 1500, end_ms: 2500, text: "Проверка времени."),
        ])
        let view = MeetingTranscriptView()
        view.onPlayFrom = { player.play(from: $0) }
        view.update(transcript: transcript, names: nil, participants: [], canEdit: false, canPlay: true)
        let table = try #require(view.documentView as? NSTableView)
        let row = try #require(view.tableView(table, viewFor: table.tableColumns[0], row: 0))
        let button = try #require(row.allDescendants.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "transcript.playFrom" })
        #expect(button.isEnabled)
        #expect(button.accessibilityLabel() == "Воспроизвести с 00:01")
        #expect(NSApplication.shared.sendAction(try #require(button.action), to: button.target, from: button))
        for _ in 0..<100 {
            if player.player.currentTime().seconds >= 1.49 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(player.player.currentTime().seconds >= 1.49)
        #expect(player.player.currentTime().seconds < 2.5)
        #expect(player.player.rate > 0)
        player.setMeeting(nil)
        view.update(transcript: transcript, names: nil, participants: [], canEdit: false)
        let disabledRow = try #require(view.tableView(table, viewFor: table.tableColumns[0], row: 0))
        let disabled = try #require(disabledRow.allDescendants.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "transcript.playFrom" })
        #expect(!disabled.isEnabled)
        player.play(from: .nan)
        player.play(from: 1.5)
        #expect(player.player.rate == 0)
        #expect(player.player.currentItem == nil)
    }

    @Test(.freshHome) func archivedStereoIsNotPlayedTwiceAndSelectionClearsOldAudio() async throws {
        let dir = Home.current.url.appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("meta.json"))
        try TestAudio.write(to: dir.appendingPathComponent("audio.caf"), seconds: 0.25, channels: 2) { _, _ in 0 }
        try SessionState.amend(dir, with: ["files": ["mic": "audio.caf", "system": "audio.caf"], "audio_channels": ["mic": 0, "system": 1]])
        #expect(MeetingPlaybackView.sources(in: dir).count == 1)
        let view = MeetingPlaybackView()
        view.setMeeting(dir)
        await view.settled()
        let item = try #require(view.player.currentItem)
        #expect(try await item.asset.loadTracks(withMediaType: .audio).count == 1)
        view.setMeeting(nil)
        #expect(view.player.currentItem == nil)
        #expect(view.player.rate == 0)
        #expect(view.isHidden)
        view.setMeeting(dir)
        view.setMeeting(nil)
        await view.settled()
        #expect(view.player.currentItem == nil, "Cancelled loading must not restore a previous meeting")
    }

    @Test(.freshHome, .speaking(.russian)) func corruptAudioIsReportedInsteadOfPlayingOnlyTheGoodTrack() async throws {
        let dir = Home.current.url.appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("meta.json"))
        try TestAudio.write(to: dir.appendingPathComponent("mic.caf"), seconds: 0.1) { _, _ in 0 }
        try Data("broken".utf8).write(to: dir.appendingPathComponent("system.caf"))
        try SessionState.amend(dir, with: ["files": ["mic": "mic.caf", "system": "system.caf"]])
        let view = MeetingPlaybackView()
        view.setMeeting(dir)
        await view.settled()
        #expect(view.player.currentItem == nil)
        let message = try #require(view.serviceViews.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "playback.message" })
        #expect(!message.isHiddenOrHasHiddenAncestor)
        #expect(message.stringValue == "Не удалось воспроизвести аудио встречи.")
    }
    @Test(.freshHome) func stopResetsPositionWithoutReplacingThePlayerItemOrVolume() async throws {
        let dir = Home.current.url.appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("meta.json"))
        try TestAudio.write(to: dir.appendingPathComponent("mic.caf"), seconds: 4) { _, _ in 0 }
        try SessionState.amend(dir, with: ["files": ["mic": "mic.caf"]])
        let view = MeetingPlaybackView()
        view.setMeeting(dir)
        await view.settled()
        let item = try #require(view.player.currentItem)
        view.player.volume = 0.35
        view.play(from: 1.5)
        for _ in 0..<100 where view.player.currentTime().seconds < 1.49 { try await Task.sleep(for: .milliseconds(10)) }
        view.stopPlayback()
        for _ in 0..<100 where view.player.currentTime().seconds > 0.01 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.player.rate == 0)
        #expect(view.player.currentTime().seconds < 0.01)
        #expect(view.player.currentItem === item)
        #expect(abs(view.player.volume - 0.35) < 0.001)
        view.setMeeting(nil)
    }

}
