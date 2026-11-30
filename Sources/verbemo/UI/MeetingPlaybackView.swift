import AppKit
import AVFoundation

@MainActor
final class MeetingPlaybackView: JournalSurface {
    struct Source: Equatable {
        let url: URL
        let offsetMs: Int
    }
    private(set) var player = AVPlayer()
    private let play = NSButton()
    private let stop = NSButton()
    let rangeEditor = MeetingRangeEditor()
    private let rangeToggle = NSButton()
    private let content = NSStackView()
    private var editorWidth: NSLayoutConstraint?
    private var contentTrailing: NSLayoutConstraint?
    private var savedRange: RecordingRange?
    private var markerVersion: String?
    private let timeline = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let time = NSTextField(labelWithString: "00:00 / 00:00")
    private let volume = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let speed = NSPopUpButton()
    private let message = NSTextField(labelWithString: "")
    var serviceViews: [NSView] { [message] }
    private let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]
    private var sources: [Source] = []
    private var duration: Double = 0
    private var loading: Task<Void, Never>?
    private var ticking: Task<Void, Never>?

    init() {
        super.init(StudioStyle.inset)
        identifier = .init("meeting.playback")
        layer?.cornerRadius = 9
        play.isBordered = false
        play.contentTintColor = StudioStyle.accent
        play.target = self
        play.action = #selector(togglePlayback)
        play.identifier = .init("playback.play")
        play.widthAnchor.constraint(equalToConstant: 30).isActive = true
        play.heightAnchor.constraint(equalToConstant: 30).isActive = true
        stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
        stop.bezelStyle = .rounded
        stop.target = self
        stop.action = #selector(stopPlayback)
        stop.identifier = .init("playback.stop")
        stop.toolTip = localised("Stop and return to the beginning", "Остановить и вернуться к началу")
        stop.setAccessibilityLabel(stop.toolTip)
        stop.widthAnchor.constraint(equalToConstant: 30).isActive = true
        stop.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let timelineCell = RecordingRangeSliderCell()
        timeline.cell = timelineCell
        timeline.minValue = 0
        timeline.maxValue = 1
        timeline.target = self
        timeline.action = #selector(seek)
        timeline.isContinuous = true
        timeline.identifier = .init("playback.timeline")
        timeline.setAccessibilityLabel(localised("Meeting position", "Позиция во встрече"))
        timeline.setContentHuggingPriority(.init(1), for: .horizontal)
        timeline.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = StudioStyle.muted
        volume.controlSize = .small
        volume.target = self
        volume.action = #selector(changeVolume)
        volume.setAccessibilityLabel(localised("Playback volume", "Громкость воспроизведения"))
        volume.widthAnchor.constraint(equalToConstant: 56).isActive = true
        let speaker = NSImageView(image: NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil)!)
        speaker.contentTintColor = StudioStyle.muted
        speed.addItems(withTitles: ["0.75×", "1×", "1.25×", "1.5×", "2×"])
        speed.selectItem(at: 1)
        speed.isBordered = false
        speed.font = .systemFont(ofSize: 11)
        speed.target = self
        speed.action = #selector(changeSpeed)
        speed.setAccessibilityLabel(localised("Playback speed", "Скорость воспроизведения"))
        rangeToggle.identifier = .init("playback.range")
        rangeToggle.title = ""
        rangeToggle.image = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)
        rangeToggle.imagePosition = .imageOnly
        rangeToggle.bezelStyle = .rounded
        rangeToggle.setButtonType(.toggle)
        rangeToggle.target = self
        rangeToggle.action = #selector(toggleRangeEditor)
        updateRangeLabel()
        rangeEditor.isHidden = true
        rangeEditor.positionMs = { [weak self] in
            guard let self else { return 0 }
            return Int((timeline.doubleValue * 1000).rounded())
        }
        rangeEditor.onRangeChange = { [weak self] draft in
            guard let self else { return }
            showMarkers(rangeEditor.isHidden ? savedRange : draft)
        }
        let row = NSStackView(views: [play, stop, timeline, time, speaker, volume, speed, rangeToggle])
        row.spacing = 8
        message.font = .systemFont(ofSize: 11)
        message.textColor = StudioStyle.muted
        message.identifier = .init("playback.message")
        message.lineBreakMode = .byTruncatingTail
        content.addArrangedSubview(row)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: content.widthAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        contentTrailing = content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        message.isHidden = true
        refreshControls()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { loading?.cancel(); ticking?.cancel() }

    static func sources(in dir: URL) -> [Source] {
        let meta = SessionState.read(dir) ?? [:]
        let files = meta["files"] as? [String: String] ?? [:]
        let offsets = meta["start_offset_ms"] as? [String: Int] ?? [:]
        let available = Set(MeetingPresentation.audioFiles(dir))
        var seen: Set<URL> = []
        return files.sorted { $0.key < $1.key }.compactMap { key, name in
            let url = dir.appendingPathComponent(name).standardizedFileURL
            guard available.contains(url), seen.insert(url).inserted else { return nil }
            return Source(url: url, offsetMs: max(0, offsets[key] ?? 0))
        }
    }

    /// A shared timeline streams the originals without exporting or rewriting audio.
    static func makeItem(_ sources: [Source], isMerged: Bool = false) async throws -> AVPlayerItem {
        let composition = AVMutableComposition()
        var tracks: [AVMutableCompositionTrack] = []
        var intervals: [(start: Double, end: Double)] = []
        for source in sources {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: source.url)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            for track in audio {
                let range = try await track.load(.timeRange)
                guard range.duration.isNumeric, range.duration.seconds > 0 else { continue }
                guard let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try destination.insertTimeRange(range, of: track, at: CMTime(value: Int64(source.offsetMs), timescale: 1000))
                tracks.append(destination)
                let start = Double(source.offsetMs) / 1000
                intervals.append((start, start + range.duration.seconds))
            }
        }
        guard !tracks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let mix = AVMutableAudioMix()
        let boundaries = isMerged ? Set(intervals.flatMap { [$0.start, $0.end] }).sorted() : []
        let gains = boundaries.map { time in
            (time, 1 / Float(max(1, intervals.filter { $0.start <= time && $0.end > time }.count)))
        }
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(1 / Float(tracks.count), at: .zero)
            // Sequential parts must not grow quieter as more source tracks are added.
            for (time, gain) in gains {
                parameters.setVolume(gain, at: CMTime(seconds: time, preferredTimescale: 48_000))
            }
            return parameters
        }
        let item = AVPlayerItem(asset: composition)
        item.audioMix = mix
        return item
    }

    func setRange(_ range: RecordingRange?, instruction: String?, versionID: String, blocker: String?) {
        if rangeEditor.blocker != blocker { rangeEditor.blocker = blocker }
        guard range != savedRange || versionID != markerVersion else { return }
        markerVersion = versionID
        savedRange = range
        rangeEditor.instruction.field.stringValue = instruction ?? ""
        // A newly queued job or a different version supplies its own markers.
        closeRangeEditor()
    }

    func closeRangeEditor() {
        editorWidth?.isActive = false
        editorWidth = nil
        if rangeEditor.superview != nil {
            content.removeArrangedSubview(rangeEditor)
            rangeEditor.removeFromSuperview()
        }
        rangeEditor.isHidden = true
        rangeToggle.state = .off
        updateRangeLabel()
        showMarkers(savedRange)
    }

    private func showMarkers(_ range: RecordingRange?) {
        (timeline.cell as? RecordingRangeSliderCell)?.range = range
        timeline.needsDisplay = true
    }

    private func updateRangeLabel() {
        var label = localised("Transcription range", "Фрагмент для расшифровки")
        if let savedRange {
            label += " · " + MeetingRangeEditor.time(savedRange.startMs) + " – " + MeetingRangeEditor.time(savedRange.endMs)
        }
        rangeToggle.toolTip = label
        rangeToggle.setAccessibilityLabel(label)
        rangeToggle.contentTintColor = savedRange == nil ? nil : StudioStyle.accent
    }

    @objc private func toggleRangeEditor() {
        guard rangeToggle.state == .on, duration > 0 else { closeRangeEditor(); return }
        rangeEditor.isHidden = false
        content.addArrangedSubview(rangeEditor)
        editorWidth = rangeEditor.widthAnchor.constraint(equalTo: content.widthAnchor)
        editorWidth?.isActive = true
        rangeEditor.populate(range: savedRange, durationMs: Int((duration * 1000).rounded()))
        window?.makeFirstResponder(rangeEditor.start)
    }

    func setMeeting(_ dir: URL?) {
        let next = dir.map(Self.sources) ?? []
        isHidden = next.isEmpty
        // A hidden player must not impose its controls' minimum width on the inspector split.
        contentTrailing?.isActive = !next.isEmpty
        guard sources != next else { return }
        savedRange = nil
        markerVersion = nil
        rangeEditor.instruction.field.stringValue = ""
        closeRangeEditor()
        sources = next
        loading?.cancel()
        ticking?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        duration = 0
        timeline.doubleValue = 0
        message.isHidden = next.isEmpty
        message.stringValue = localised("Loading audio…", "Загрузка аудио…")
        message.toolTip = message.stringValue
        refreshControls()
        guard !next.isEmpty else { return }
        let isMerged = dir.flatMap(SessionState.read)?["merge"] != nil
        loading = Task { [weak self] in
            do {
                let item = try await Self.makeItem(next, isMerged: isMerged)
                let duration = try await item.asset.load(.duration)
                try Task.checkCancellation()
                guard let self else { return }
                self.player.replaceCurrentItem(with: item)
                self.duration = duration.seconds
                self.timeline.maxValue = duration.seconds
                self.message.isHidden = true
                self.refreshControls()
                self.ticking = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.refreshControls()
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.message.stringValue = localised("Could not play the meeting audio.", "Не удалось воспроизвести аудио встречи.")
                self.message.toolTip = error.localizedDescription
                self.message.isHidden = false
            }
        }
    }
    func settled() async { await loading?.value }

    func play(from seconds: TimeInterval) {
        guard seconds.isFinite, duration > 0, let item = player.currentItem, item.status != .failed else { return }
        player.seek(to: CMTime(seconds: min(duration, max(0, seconds)), preferredTimescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        player.playImmediately(atRate: rates[speed.indexOfSelectedItem])
        refreshControls()
    }

    private func refreshControls() {
        let failed = player.currentItem?.status == .failed
        if failed {
            player.pause()
            message.stringValue = localised("Could not play the meeting audio.", "Не удалось воспроизвести аудио встречи.")
            message.isHidden = false
        }
        play.isEnabled = player.currentItem != nil && !failed
        timeline.isEnabled = play.isEnabled
        rangeToggle.isEnabled = play.isEnabled && duration > 0
        let playing = player.rate != 0
        play.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        play.setAccessibilityLabel(playing ? localised("Pause playback", "Приостановить воспроизведение") : localised("Play meeting", "Воспроизвести встречу"))
        let position = player.currentTime().seconds
        let seconds = position.isFinite ? max(0, position) : 0
        stop.isEnabled = play.isEnabled && (playing || seconds > 0.01)
        play.toolTip = play.accessibilityLabel()
        if timeline.cell?.isHighlighted != true { timeline.doubleValue = seconds }
        time.stringValue = Self.timestamp(seconds) + " / " + Self.timestamp(duration)
        timeline.setAccessibilityValueDescription(Self.timestamp(seconds))
    }
    private static func timestamp(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
    @objc func stopPlayback() {
        player.pause()
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        timeline.doubleValue = 0
        refreshControls()
    }
    @objc private func togglePlayback() {
        if player.rate != 0 { player.pause() }
        else {
            if player.currentTime().seconds >= duration - 0.05 { player.seek(to: .zero) }
            player.playImmediately(atRate: rates[speed.indexOfSelectedItem])
        }
        refreshControls()
    }
    @objc private func seek() { player.seek(to: CMTime(seconds: timeline.doubleValue, preferredTimescale: 1000)) }
    @objc private func changeVolume() { player.volume = volume.floatValue }
    @objc private func changeSpeed() { if player.rate != 0 { player.rate = rates[speed.indexOfSelectedItem] } }
}

/// Marks the selected interval on the same track the playback thumb follows.
@MainActor
private final class RecordingRangeSliderCell: NSSliderCell {
    var range: RecordingRange?

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        super.drawBar(inside: rect, flipped: flipped)
        guard let range, maxValue > 0, rect.width > 0 else { return }
        let start = min(1, Double(range.startMs) / (maxValue * 1000))
        let end = min(1, Double(range.endMs) / (maxValue * 1000))
        let left = rect.minX + rect.width * start
        let right = rect.minX + rect.width * end
        StudioStyle.accent.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: NSRect(x: left, y: rect.midY - 1, width: right - left, height: 2),
                     xRadius: 1, yRadius: 1).fill()
        StudioStyle.accent.setFill()
        for x in [left, right] {
            NSBezierPath(roundedRect: NSRect(x: x - 1, y: rect.midY - 5, width: 2, height: 10),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}
