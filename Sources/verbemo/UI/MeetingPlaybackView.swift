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
    private let waveform = MeetingWaveform()
    private let axisEnd = StudioStyle.caption("00:00")
    private let savedLabel = StudioStyle.caption("")
    let summaryInstructionSection = MeetingSummaryInstructionSection()
    var onSummaryInstructionChange: ((String) -> Void)? {
        get { summaryInstructionSection.onChange }
        set { summaryInstructionSection.onChange = newValue }
    }
    var summaryInstruction: String? {
        let text = summaryInstructionSection.instruction.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    func configureSummaryInstruction(_ value: String?, meetingID: String, enabled: Bool) {
        summaryInstructionSection.configure(value, meetingID: meetingID, enabled: enabled)
    }
    private var sampling: Task<Void, Never>?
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
        waveform.onSeek = { [weak self] value in self?.seek(to: Double(value) / 1000) }
        waveform.onMove = { [weak self] edge, value in self?.rangeEditor.move(edge, to: value) }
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
        rangeEditor.onCancel = { [weak self] in self?.closeRangeEditor() }
        rangeEditor.onRangeChange = { [weak self] draft in
            guard let self, !rangeEditor.isHidden, waveform.range != draft else { return }
            showMarkers(draft)
        }
        let row = NSStackView(views: [play, stop, rangeToggle, time, NSView(), speaker, volume, speed])
        row.spacing = 5
        let axis = NSStackView(views: [StudioStyle.caption("00:00"), NSView(), axisEnd])
        savedLabel.lineBreakMode = .byTruncatingTail
        savedLabel.identifier = .init("playback.range.saved")
        savedLabel.isHidden = true
        message.font = .systemFont(ofSize: 11)
        message.textColor = StudioStyle.muted
        message.identifier = .init("playback.message")
        message.lineBreakMode = .byTruncatingTail
        for view in [waveform, axis, row, savedLabel] as [NSView] {
            content.addArrangedSubview(view)
        }
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            axis.widthAnchor.constraint(equalTo: content.widthAnchor),
            waveform.widthAnchor.constraint(equalTo: content.widthAnchor),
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
    deinit { loading?.cancel(); ticking?.cancel(); sampling?.cancel() }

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

    func setRange(_ range: RecordingRange?, versionID: String, blocker: String?, segments: [Transcript.Segment] = []) {
        rangeEditor.segments = segments
        if rangeEditor.blocker != blocker { rangeEditor.blocker = blocker }
        guard range != savedRange || versionID != markerVersion else { return }
        markerVersion = versionID
        savedRange = range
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
        let editing = !rangeEditor.isHidden
        waveform.editing = false
        rangeEditor.isHidden = true
        rangeToggle.isHidden = false
        rangeToggle.state = .off
        updateRangeLabel()
        showMarkers(savedRange)
        if editing { window?.makeFirstResponder(rangeToggle) }
    }

    private func showMarkers(_ range: RecordingRange?) {
        let changed = waveform.range != range
        waveform.range = range
        let bounds = playbackBounds
        player.currentItem?.forwardPlaybackEndTime = range == nil ? .invalid : CMTime(seconds: bounds.upperBound, preferredTimescale: 1000)
        let position = player.currentTime().seconds
        if player.currentItem != nil, changed || (position.isFinite && !bounds.contains(position)) {
            player.pause()
            seek(to: bounds.lowerBound)
        }
    }

    private func updateRangeLabel() {
        let label = savedRange == nil ? localised("Trim recording", "Обрезать") : localised("Edit fragment", "Изменить фрагмент")
        rangeToggle.toolTip = label
        rangeToggle.setAccessibilityLabel(label)
        rangeToggle.contentTintColor = savedRange == nil ? nil : StudioStyle.accent
        savedLabel.stringValue = savedRange.map {
            localised("Transcription fragment  ", "Фрагмент для расшифровки  ")
                + MeetingRangeEditor.time($0.startMs) + " – " + MeetingRangeEditor.time($0.endMs)
        } ?? ""
        savedLabel.isHidden = savedRange == nil || !rangeEditor.isHidden
    }

    @objc private func toggleRangeEditor() {
        guard rangeToggle.state == .on, duration > 0 else { closeRangeEditor(); return }
        rangeEditor.isHidden = false
        waveform.editing = true
        rangeToggle.isHidden = true
        savedLabel.isHidden = true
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
        rangeEditor.segments = []
        closeRangeEditor()
        sources = next
        loading?.cancel()
        ticking?.cancel()
        sampling?.cancel()
        waveform.peaks = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        duration = 0
        waveform.positionMs = 0
        waveform.durationMs = 0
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
                self.waveform.durationMs = Int((duration.seconds * 1000).rounded())
                self.axisEnd.stringValue = Self.timestamp(duration.seconds)
                self.showMarkers(self.savedRange)
                self.sampling = Task(priority: .utility) { [weak self] in
                    do {
                        let peaks = try await MeetingWaveformPeaks.read(asset: item.asset, mix: item.audioMix, duration: duration.seconds)
                        try Task.checkCancellation()
                        self?.waveform.peaks = peaks
                    } catch {
                        guard !Task.isCancelled, let self else { return }
                        self.message.stringValue = localised("Waveform unavailable.", "Не удалось показать звуковую волну.")
                        self.message.toolTip = error.localizedDescription
                        self.message.isHidden = false
                    }
                }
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
    func settled() async {
        await loading?.value
        await sampling?.value
    }

    private var playbackBounds: ClosedRange<Double> {
        guard let range = waveform.range else { return 0...duration }
        let upper = min(duration, Double(range.endMs) / 1000)
        return min(upper, Double(range.startMs) / 1000)...upper
    }

    private func seek(to seconds: Double) {
        let bounds = playbackBounds
        let target = min(bounds.upperBound, max(bounds.lowerBound, seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        waveform.positionMs = Int((target * 1000).rounded())
    }

    func mcpState() throws -> MCPJSON {
        let position = player.currentTime().seconds
        guard position.isFinite, duration.isFinite, duration > 0, player.currentItem?.status == .readyToPlay,
              rates.indices.contains(speed.indexOfSelectedItem) else { throw MCPFailure(.artifactNotReady) }
        return .object(["position_ms": .number((position * 1000).rounded()), "duration_ms": .number((duration * 1000).rounded()),
            "playing": .bool(player.rate != 0), "speed": .number(Double(rates[speed.indexOfSelectedItem])),
            "volume": .number(Double(player.volume))])
    }

    func controlMCP(_ args: MCPArguments) throws {
        let invalid = MCPFailure(.invalidParams)
        guard duration > 0, player.currentItem?.status == .readyToPlay else { throw MCPFailure(.artifactNotReady) }
        switch try args.string("operation") {
        case "play": if player.rate == 0 { togglePlayback() }
        case "pause": player.pause()
        case "stop": stopPlayback()
        case "seek", "play_from":
            guard let ms = try args.integer("start_ms"), Double(ms) / 1000 <= duration else { throw invalid }
            if try args.string("operation") == "play_from" { play(from: Double(ms) / 1000) }
            else { seek(to: Double(ms) / 1000) }
        case "speed":
            guard let value = Float(try args.string("value") ?? ""), let index = rates.firstIndex(of: value) else { throw invalid }
            speed.selectItem(at: index)
            changeSpeed()
        case "volume":
            guard let value = Float(try args.string("value") ?? ""), (0...1).contains(value) else { throw invalid }
            volume.floatValue = value
            changeVolume()
        default: throw invalid
        }
        refreshControls()
    }

    func play(from seconds: TimeInterval) {
        guard seconds.isFinite, duration > 0, let item = player.currentItem, item.status != .failed else { return }
        seek(to: seconds)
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
        waveform.isHidden = failed
        rangeToggle.isEnabled = play.isEnabled && duration > 0
        let playing = player.rate != 0
        play.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        play.setAccessibilityLabel(playing ? localised("Pause playback", "Приостановить воспроизведение") : localised("Play meeting", "Воспроизвести встречу"))
        let position = player.currentTime().seconds
        let seconds = position.isFinite ? max(0, position) : 0
        stop.isEnabled = play.isEnabled && (playing || abs(seconds - playbackBounds.lowerBound) > 0.001)
        play.toolTip = play.accessibilityLabel()
        waveform.positionMs = Int((seconds * 1000).rounded())
        time.stringValue = Self.timestamp(seconds) + " / " + Self.timestamp(duration)
    }
    private static func timestamp(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
    @objc func stopPlayback() {
        player.pause()
        seek(to: playbackBounds.lowerBound)
        refreshControls()
    }
    @objc private func togglePlayback() {
        if player.rate != 0 { player.pause() }
        else {
            let bounds = playbackBounds
            let current = player.currentTime().seconds
            if !bounds.contains(current) || current >= bounds.upperBound {
                seek(to: bounds.lowerBound)
            }
            player.playImmediately(atRate: rates[speed.indexOfSelectedItem])
        }
        refreshControls()
    }
    @objc private func changeVolume() { player.volume = volume.floatValue }
    @objc private func changeSpeed() { if player.rate != 0 { player.rate = rates[speed.indexOfSelectedItem] } }
}
