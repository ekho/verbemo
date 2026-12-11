import Accelerate
import AppKit
import AVFoundation

/// Read the same mix as the player in bounded buffers. Each peak covers a
/// fixed interval on the original clock, including gaps between sources.
enum MeetingWaveformPeaks {
    static func read(asset: AVAsset, mix: AVAudioMix?, duration: Double, count: Int = 2048) async throws -> [Float] {
        guard duration.isFinite, duration > 0, count > 0 else { throw CocoaError(.coderInvalidValue) }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 16_000.0
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        defer { reader.cancelReading() }
        var peaks = [Float](repeating: 0, count: count)
        var samples: [Float] = []
        let framesPerBin = duration * sampleRate / Double(count)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = CMBlockBufferGetDataLength(block)
            let frames = bytes / MemoryLayout<Float>.stride
            guard frames > 0 else { continue }
            if samples.count < frames { samples = .init(repeating: 0, count: frames) }
            let result = try samples.withUnsafeMutableBytes { buffer in
                guard let destination = buffer.baseAddress else { throw CocoaError(.fileReadCorruptFile) }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * MemoryLayout<Float>.stride,
                                                  destination: destination)
            }
            guard result == noErr else { throw CocoaError(.fileReadCorruptFile) }
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds * sampleRate
            guard start.isFinite else { throw CocoaError(.fileReadCorruptFile) }
            try samples.withUnsafeBufferPointer { buffer in
                guard let address = buffer.baseAddress else { throw CocoaError(.fileReadCorruptFile) }
                var offset = 0
                while offset < frames {
                    let bin = min(count - 1, max(0, Int((start + Double(offset)) / framesPerBin)))
                    let next = min(frames, max(offset + 1, Int(ceil(Double(bin + 1) * framesPerBin - start))))
                    var peak: Float = 0
                    vDSP_maxmgv(address + offset, 1, &peak, vDSP_Length(next - offset))
                    peaks[bin] = max(peaks[bin], peak)
                    offset = next
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return peaks
    }
}

@MainActor
final class MeetingWaveform: NSView {
    enum Thumb {
        case playhead, start, end
    }

    var peaks: [Float] = [] {
        didSet {
            amplitude = CGFloat(max(0.01, peaks.max() ?? 1))
            needsDisplay = true
        }
    }
    var durationMs = 0 { didSet { updateControls() } }
    var positionMs = 0 { didSet { if positionMs != oldValue { updateControls() } } }
    var range: RecordingRange? { didSet { updateControls() } }
    var editing = false { didSet { updateControls() } }
    var onSeek: ((Int) -> Void)?
    var onMove: ((MeetingRangeEditor.Edge, Int) -> Void)?
    private var amplitude: CGFloat = 1
    private let inset: CGFloat = 9
    private let playhead = WaveformSlider(.playhead)
    private let start = WaveformSlider(.start)
    private let end = WaveformSlider(.end)

    init() {
        super.init(frame: .zero)
        for (slider, id, label) in [
            (playhead, "playback.timeline", localised("Meeting position", "Позиция во встрече")),
            (start, "playback.range.handle.start", localised("Fragment start", "Начало фрагмента")),
            (end, "playback.range.handle.end", localised("Fragment end", "Конец фрагмента")),
        ] {
            slider.identifier = .init(id)
            slider.setAccessibilityLabel(label)
            slider.toolTip = label
            slider.owner = self
            addSubview(slider)
        }
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: 48) }
    override func layout() {
        super.layout()
        playhead.frame = bounds
        // Handles sit outside the selected interval so even adjacent edges can be dragged separately.
        start.frame = NSRect(x: x(range?.startMs ?? 0) - inset, y: 0, width: inset, height: bounds.height)
        end.frame = NSRect(x: x(range?.endMs ?? durationMs), y: 0, width: inset, height: bounds.height)
    }

    private func x(_ ms: Int) -> CGFloat {
        inset + max(0, bounds.width - 2 * inset) * min(1, max(0, Double(ms) / Double(max(1, durationMs))))
    }

    fileprivate func milliseconds(at point: NSPoint) -> Int {
        let ratio = (convert(point, from: nil).x - inset) / max(1, bounds.width - 2 * inset)
        return Int((min(1, max(0, ratio)) * Double(durationMs)).rounded())
    }

    fileprivate func move(_ thumb: Thumb, to value: Int) {
        switch thumb {
        case .playhead: onSeek?(value)
        case .start: onMove?(.start, value)
        case .end: onMove?(.end, value)
        }
    }

    private func updateControls() {
        let lo = min(durationMs, range?.startMs ?? 0)
        let hi = min(durationMs, range?.endMs ?? durationMs)
        for (slider, minMs, valueMs, maxMs) in [
            (playhead, lo, positionMs, hi), (start, 0, lo, max(0, hi - 1)), (end, min(durationMs, lo + 1), hi, durationMs),
        ] {
            slider.update(minimum: minMs, value: valueMs, maximum: maxMs, enabled: durationMs > 0)
        }
        start.isHidden = !editing
        end.isHidden = !editing
        needsDisplay = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioStyle.paper.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        if let range {
            StudioStyle.selection.setFill()
            NSRect(x: x(range.startMs), y: 0, width: x(range.endMs) - x(range.startMs), height: bounds.height).fill()
        }
        let width = bounds.width - 2 * inset
        guard width > 0 else { return }
        let head = x(positionMs)
        if !peaks.isEmpty {
            let bars = max(1, min(peaks.count, Int(width / 3)))
            let stride = width / CGFloat(bars)
            for i in 0..<bars {
                let peak = peaks[i * peaks.count / bars..<(i + 1) * peaks.count / bars].max() ?? 0
                let h = max(1, CGFloat(peak) / amplitude * (bounds.height - 8))
                let barX = inset + CGFloat(i) * stride
                (barX < head ? StudioStyle.accent : StudioStyle.muted).setFill()
                NSRect(x: barX, y: bounds.midY - h / 2, width: max(1, stride - 1), height: h).fill()
            }
        }
        StudioStyle.ink.setFill()
        NSRect(x: head - 1, y: 0, width: 2, height: bounds.height).fill()
    }
}

/// Native slider semantics with the waveform's shared coordinate system.
@MainActor
private final class WaveformSlider: NSSlider {
    let thumb: MeetingWaveform.Thumb
    weak var owner: MeetingWaveform?
    private var dragOffset = 0

    init(_ thumb: MeetingWaveform.Thumb) {
        self.thumb = thumb
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        target = self
        action = #selector(changed)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

    func update(minimum: Int, value: Int, maximum: Int, enabled: Bool) {
        minValue = Double(minimum) / 1000
        maxValue = Double(maximum) / 1000
        doubleValue = Double(value) / 1000
        isEnabled = enabled
        super.setAccessibilityValue(NSNumber(value: doubleValue))
        setAccessibilityMinValue(NSNumber(value: minValue))
        setAccessibilityMaxValue(NSNumber(value: maxValue))
        setAccessibilityValueDescription(MeetingRangeEditor.time(Int((doubleValue * 1000).rounded())))
    }

    override func setAccessibilityValue(_ value: Any?) {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return }
        let seconds = min(maxValue, max(minValue, number.doubleValue))
        owner?.move(thumb, to: Int((seconds * 1000).rounded()))
    }

    @objc private func changed() { owner?.move(thumb, to: Int((doubleValue * 1000).rounded())) }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let owner else { return }
        window?.makeFirstResponder(self)
        let point = owner.milliseconds(at: event.locationInWindow)
        dragOffset = thumb == .playhead ? 0 : Int((doubleValue * 1000).rounded()) - point
        owner.move(thumb, to: point + dragOffset)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let owner else { return }
        owner.move(thumb, to: owner.milliseconds(at: event.locationInWindow) + dragOffset)
    }
    private func adjust(by milliseconds: Int) -> Bool {
        guard isEnabled, let owner else { return false }
        let current = Int((doubleValue * 1000).rounded())
        let lower = Int((minValue * 1000).rounded())
        let upper = Int((maxValue * 1000).rounded())
        let value = min(upper, max(lower, current + milliseconds))
        guard current != value else { return false }
        owner.move(thumb, to: value)
        return true
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: 100) }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -100) }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 123 || event.keyCode == 124 else { super.keyDown(with: event); return }
        let step = event.modifierFlags.contains(.shift) ? 1000 : 100
        _ = adjust(by: event.keyCode == 123 ? -step : step)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard thumb != .playhead else { return }
        StudioStyle.accent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        StudioStyle.paper.setFill()
        NSRect(x: bounds.midX - 0.75, y: bounds.midY - 5, width: 1.5, height: 10).fill()
    }
}
