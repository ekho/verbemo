import AppKit
import AVFoundation
import Testing
@testable import verbemo

@Suite(.serialized) @MainActor
struct MeetingWaveformTests {
    private func button(_ view: NSView, _ id: String) throws -> NSButton {
        try #require(view.allDescendants.first { $0.identifier?.rawValue == id } as? NSButton)
    }

    private func click(_ button: NSButton) throws {
        try #require(button.isEnabled)
        #expect(button.sendAction(button.action, to: button.target))
    }

    @Test(.speaking(.russian)) func arrowsUseOwnBoundariesAndDetectOverlappingUtterances() throws {
        let editor = MeetingRangeEditor()
        editor.segments = [
            .init(speaker: "B", start_ms: 500, end_ms: 1500, text: "B"),
            .init(speaker: "A", start_ms: 200, end_ms: 1000, text: "A"),
        ]
        editor.populate(range: nil, durationMs: 2000)
        #expect(!(try button(editor, "playback.range.start.previous")).isEnabled)
        try click(button(editor, "playback.range.start.next"))
        #expect(editor.start.stringValue == "00:00")
        #expect(editor.validatedBounds?.startMs == 200)
        #expect(editor.feedback.isHidden)
        try click(button(editor, "playback.range.start.next"))
        #expect(editor.start.stringValue == "00:00")
        #expect(editor.validatedBounds?.startMs == 500)
        #expect(editor.feedback.stringValue.contains("Начало фрагмента внутри реплики"))
        try click(button(editor, "playback.range.end.previous"))
        try click(button(editor, "playback.range.end.previous"))
        #expect(editor.end.stringValue == "00:01")
        #expect(editor.feedback.stringValue.contains("Обе границы"))
        try click(button(editor, "playback.range.end.next"))
        try click(button(editor, "playback.range.end.next"))
        try click(button(editor, "playback.range.start.previous"))
        try click(button(editor, "playback.range.start.previous"))
        #expect(editor.start.stringValue == "00:00")
        #expect(editor.end.stringValue == "00:02")
        var submitted: RecordingRange?
        editor.onApply = { submitted = $0 }
        try click(editor.apply)
        #expect(submitted == RecordingRange(startMs: 0, endMs: 2000))
    }

    @Test func wholeSecondEditingOnlyChangesTheEditedEdge() throws {
        let editor = MeetingRangeEditor()
        editor.populate(range: .init(startMs: 3_600_490, endMs: 3_600_890), durationMs: 4_000_010)
        #expect(editor.start.stringValue == "1:00:00")
        #expect(editor.end.stringValue == "1:00:00")
        #expect(editor.apply.isEnabled)
        editor.end.stringValue = "1:00:02"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.end))
        #expect(editor.validatedBounds == .init(startMs: 3_600_490, endMs: 3_602_000))
        editor.start.stringValue = "1:00:00.4"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.start))
        #expect(!editor.apply.isEnabled)
        editor.start.stringValue = "1:00:00"
        editor.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: editor.start))
        #expect(editor.validatedBounds == .init(startMs: 3_600_000, endMs: 3_602_000))
        #expect(editor.start.alignment == .right && editor.end.alignment == .right)
    }

    @Test func meetingInstructionsAreAvailableWithoutAudioAndIndependentOfTrim() throws {
        let view = MeetingPlaybackView()
        view.setMeeting(nil)
        var changes: [String] = []
        view.onSummaryInstructionChange = { changes.append($0) }
        view.configureSummaryInstruction("First", meetingID: "one", enabled: true)
        let section = view.summaryInstructionSection
        #expect(!section.isHidden && !section.instruction.isHidden)
        section.instruction.field.stringValue = "Updated"
        section.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: section.instruction.field))
        #expect(changes == ["Updated"])
        view.closeRangeEditor()
        #expect(view.summaryInstruction == "Updated")
        view.configureSummaryInstruction(nil, meetingID: "two", enabled: true)
        #expect(view.summaryInstruction == nil && section.instruction.isHidden)
        try click(button(section, "playback.instruction.toggle"))
        #expect(!section.instruction.isHidden)
        view.configureSummaryInstruction("Updated", meetingID: "one", enabled: true)
        #expect(view.summaryInstruction == "Updated")
        #expect(changes == ["Updated"])
    }

    @Test(.speaking(.russian)) func untimedSpeechWarnsForFullAndPartialRecording() {
        let editor = MeetingRangeEditor()
        editor.segments = [.init(speaker: "A", start_ms: 0, end_ms: 0, text: "Слова без меток")]
        editor.populate(range: nil, durationMs: 2000)
        #expect(!editor.feedback.isHidden)
        editor.move(.end, to: 1500)
        #expect(editor.feedback.stringValue == "У части реплик нет точных меток времени. Потребуется повторная расшифровка.")
        #expect(editor.apply.isEnabled)
    }

    @Test func resizingAnOpenEditorKeepsDurationNextToEndOrWrapsBelow() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1340, height: 680),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let root = try #require(window.contentView)
        let editor = MeetingRangeEditor()
        editor.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 268),
            editor.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            editor.topAnchor.constraint(equalTo: root.topAnchor),
        ])
        editor.populate(range: .init(startMs: 1250, endMs: 3000), durationMs: 5000)
        let endArrows = try button(editor, "playback.range.end.next")
        let duration = try #require(editor.allDescendants.first { $0.identifier?.rawValue == "playback.range.duration" })
        for width in [1340, 840, 760, 565, 1340] {
            window.setContentSize(.init(width: width, height: 680))
            root.layoutSubtreeIfNeeded()
            let end = endArrows.convert(endArrows.bounds, to: root)
            let value = duration.convert(duration.bounds, to: root)
            #expect(value.maxX <= root.bounds.maxX - 12)
            if width == 565 {
                let start = editor.start.convert(editor.start.bounds, to: root)
                #expect(abs(value.minX - start.minX) <= 2)
                #expect(abs(value.midY - end.midY) > 15)
            } else {
                #expect((8...16).contains(value.minX - end.maxX))
                #expect(abs(value.midY - end.midY) < 15)
            }
        }
        #expect(editor.start.stringValue == "00:01")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func allFragmentInputsUseTheStudioBezelAndEditingPalette(appearance: NSAppearance.Name) throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 460, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        let root = try #require(window.contentView)
        let editor = MeetingRangeEditor()
        editor.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.widthAnchor.constraint(equalTo: root.widthAnchor), editor.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            editor.topAnchor.constraint(equalTo: root.topAnchor),
        ])
        let instructions = MeetingSummaryInstructionSection()
        instructions.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(instructions)
        NSLayoutConstraint.activate([
            instructions.widthAnchor.constraint(equalTo: editor.widthAnchor),
            instructions.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            instructions.topAnchor.constraint(equalTo: editor.bottomAnchor),
        ])
        instructions.configure("Notes", meetingID: "A", enabled: true)
        editor.populate(range: nil, durationMs: 2000)
        root.layoutSubtreeIfNeeded()

        // Compare both the fill and the stroke to the owning Studio drawing
        // routine, in the same window and color space as the actual control.
        let reference = ReferenceInputBezel(frame: .init(x: 0, y: 0, width: 92, height: 26))
        root.addSubview(reference)
        func bezelSamples(_ view: NSView) throws -> [NSColor] {
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            return try [(0, image.pixelsHigh / 2), (image.pixelsWide / 2, 4)].map { x, y in
                try #require(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            }
        }
        let expected = try bezelSamples(reference)
        #expect(expected[0] != expected[1])
        for field in [editor.start, editor.end, instructions.instruction.field] {
            window.makeFirstResponder(nil)
            #expect(try bezelSamples(field) == expected)
            #expect(field.backgroundColor == StudioStyle.paper)
            #expect(field.textColor == StudioStyle.ink)
            try #require(window.makeFirstResponder(field))
            let text = try #require(field.currentEditor() as? NSTextView)
            if field === editor.start || field === editor.end {
                let manager = try #require(text.layoutManager)
                let container = try #require(text.textContainer)
                manager.ensureLayout(for: container)
                let used = manager.usedRect(for: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
                let value = text.convert(used, to: field)
                #expect(abs(value.midY - field.bounds.midY) <= 2)
                #expect(value.maxX >= field.bounds.maxX - 10)
            }
            #expect(text.backgroundColor == StudioStyle.paper)
            #expect(text.textColor == StudioStyle.ink)
            #expect(text.insertionPointColor == StudioStyle.accent)
            #expect(text.selectedTextAttributes[.backgroundColor] as? NSColor == StudioStyle.selection)
            #expect(text.selectedTextAttributes[.foregroundColor] as? NSColor == StudioStyle.ink)
        }
    }

    @Test(.speaking(.russian)) func accessibleThumbsHaveIndependentLabelsPositionsAndActions() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 48),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let waveform = MeetingWaveform()
        window.contentView = waveform
        waveform.durationMs = 5000
        waveform.range = .init(startMs: 1000, endMs: 4000)
        waveform.editing = true
        waveform.layoutSubtreeIfNeeded()
        var moves: [Int] = []
        waveform.onMove = { edge, ms in
            guard let current = waveform.range else { return }
            moves.append(ms)
            waveform.range = edge == .start ? .init(startMs: ms, endMs: current.endMs) : .init(startMs: current.startMs, endMs: ms)
        }
        let start = try #require(waveform.allDescendants.first { $0.identifier?.rawValue == "playback.range.handle.start" } as? NSSlider)
        let end = try #require(waveform.allDescendants.first { $0.identifier?.rawValue == "playback.range.handle.end" } as? NSSlider)
        #expect(start.accessibilityLabel() == "Начало фрагмента")
        #expect(end.accessibilityLabel() == "Конец фрагмента")
        #expect(start.accessibilityRole() == .slider && end.accessibilityRole() == .slider)
        #expect(start.frame.maxX < end.frame.minX)
        #expect((start.accessibilityValue() as? NSNumber)?.doubleValue == 1)
        #expect((end.accessibilityValue() as? NSNumber)?.doubleValue == 4)
        #expect(start.accessibilityPerformIncrement())
        #expect(end.accessibilityPerformDecrement())
        #expect(moves == [1100, 3900])
        #expect(start.accessibilityValueDescription() == "00:01")
        #expect(end.accessibilityValueDescription() == "00:03")
        start.setAccessibilityValue(2.4)
        #expect(moves.last == 2400)
        let left = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123))
        end.keyDown(with: left)
        #expect(moves.last == 3800)
        waveform.layoutSubtreeIfNeeded()
        let x = start.frame.midX
        let hit = waveform.hitTest(.init(x: x, y: 24))
        try #require(hit === start)
        func mouse(_ type: NSEvent.EventType, at x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .init(x: x, y: 24), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        start.mouseDown(with: try mouse(.leftMouseDown, at: x))
        start.mouseDragged(with: try mouse(.leftMouseDragged, at: x + 38.2))
        #expect(abs(try #require(moves.last) - 2900) <= 1)
        waveform.editing = false
        #expect(start.isHidden && end.isHidden)
    }

    @Test(.freshHome) func waveformShowsSignalAndSilenceAtOriginalOffsets() async throws {
        let dir = Home.current.url
        let first = dir.appendingPathComponent("first.caf")
        let second = dir.appendingPathComponent("second.caf")
        try TestAudio.writeTone(to: first, seconds: 0.5, frequency: 440)
        try TestAudio.writeTone(to: second, seconds: 0.5, frequency: 880)
        let item = try await MeetingPlaybackView.makeItem([
            .init(url: first, offsetMs: 0), .init(url: second, offsetMs: 1500),
        ])
        let peaks = try await MeetingWaveformPeaks.read(asset: item.asset, mix: item.audioMix, duration: 2, count: 16)
        #expect(peaks.count == 16)
        #expect(peaks[1] > 0.15)
        #expect(peaks[8] < 0.001)
        #expect(peaks[14] > 0.15)
    }

    @Test(.freshHome) func draftAndSavedRangeConstrainNormalTransport() async throws {
        let dir = try TestAudio.rawSession()
        defer { try? FileManager.default.removeItem(at: dir) }
        let view = MeetingPlaybackView()
        defer { view.setMeeting(nil) }
        view.player.isMuted = true
        view.setMeeting(dir)
        await view.settled()
        let saved = RecordingRange(startMs: 300, endMs: 1500)
        view.setRange(saved, versionID: "one", blocker: nil)
        let toggle = try button(view, "playback.range")
        toggle.state = .on
        try click(toggle)
        view.rangeEditor.move(.start, to: 700)
        view.play(from: 1.0)
        try await waitFor { view.player.currentTime().seconds > 0.99 }
        view.rangeEditor.move(.end, to: 1150)
        try await waitFor { view.player.rate == 0 && abs(view.player.currentTime().seconds - 0.7) < 0.002 }
        let play = try button(view, "playback.play")
        view.stopPlayback()
        try await waitFor { abs(view.player.currentTime().seconds - 0.7) < 0.002 }
        try click(play)
        try await waitFor { view.player.currentTime().seconds > 0.8 }
        try click(play)
        let paused = view.player.currentTime().seconds
        #expect(view.player.rate == 0)
        try click(play)
        try await waitFor { view.player.rate == 0 }
        #expect(paused > 0.8)
        #expect(abs(view.player.currentTime().seconds - 1.15) < 0.005)
        try click(play)
        try await waitFor { view.player.rate > 0 && view.player.currentTime().seconds < 1 }
        view.stopPlayback()
        try click(button(view, "playback.range.cancel"))
        #expect(view.rangeEditor.isHidden)
        view.stopPlayback()
        try await waitFor { abs(view.player.currentTime().seconds - 0.3) < 0.002 }
        #expect(abs(try #require(view.player.currentItem).forwardPlaybackEndTime.seconds - 1.5) < 0.001)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}


@MainActor
private final class ReferenceInputBezel: NSView {
    override func draw(_ dirtyRect: NSRect) { StudioStyle.drawInputBezel(in: bounds) }
}
