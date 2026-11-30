import AppKit

/// Draft markers use the original playback clock. They are submitted together.
@MainActor
final class MeetingRangeEditor: NSStackView, NSTextFieldDelegate {
    let start = NSTextField()
    let end = NSTextField()
    let apply = NSButton()
    let instruction = SummaryInstructionView()
    let destination = NSTextField(wrappingLabelWithString: "")
    let feedback = NSTextField(wrappingLabelWithString: "")
    private let reset = NSButton()
    private var durationMs = 0
    var positionMs: (() -> Int)?
    var onApply: ((RecordingRange?, String?) -> Void)?
    var onRangeChange: ((RecordingRange?) -> Void)?
    var blocker: String? { didSet { validate() } }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        for (field, label, id) in [
            (start, localised("Start", "Начало"), "start"),
            (end, localised("End", "Конец"), "end"),
        ] {
            let caption = NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 12)
            caption.widthAnchor.constraint(equalToConstant: 52).isActive = true
            field.identifier = .init("playback.range." + id)
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.delegate = self
            field.setAccessibilityLabel(label)
            field.setAccessibilityHelp(localised("Minutes and seconds, or hours, minutes and seconds.", "Минуты и секунды или часы, минуты и секунды."))
            field.widthAnchor.constraint(equalToConstant: 98).isActive = true
            let mark = NSButton(title: localised("Use playhead", "Текущая позиция"), target: self, action: #selector(markPosition(_:)))
            mark.tag = field === start ? 0 : 1
            mark.identifier = .init("playback.range.mark." + id)
            mark.controlSize = .small
            mark.bezelStyle = .rounded
            mark.toolTip = field === start
                ? localised("Set start to current playback position", "Поставить начало в текущую позицию плеера")
                : localised("Set end to current playback position", "Поставить конец в текущую позицию плеера")
            mark.setAccessibilityLabel(mark.toolTip)
            let row = NSStackView(views: [caption, field, mark])
            row.spacing = 8
            addArrangedSubview(row)
        }
        addArrangedSubview(instruction)
        instruction.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        destination.font = .systemFont(ofSize: 12)
        destination.textColor = StudioStyle.muted
        addArrangedSubview(destination)
        destination.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        addArrangedSubview(feedback)
        feedback.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        apply.title = localised("Apply and transcribe", "Применить и расшифровать")
        apply.identifier = .init("playback.range.apply")
        apply.target = self
        apply.action = #selector(submit)
        reset.title = localised("Full recording", "Вся запись")
        reset.identifier = .init("playback.range.reset")
        reset.target = self
        reset.action = #selector(useFullRecording)
        for button in [apply, reset] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        addArrangedSubview(NSStackView(views: [apply, reset]))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func populate(range: RecordingRange?, durationMs: Int) {
        self.durationMs = durationMs
        start.stringValue = Self.time(range?.startMs ?? 0)
        end.stringValue = Self.time(range?.endMs ?? durationMs)
        validate()
    }

    @objc private func useFullRecording() {
        populate(range: nil, durationMs: durationMs)
    }
    @objc private func markPosition(_ sender: NSButton) {
        guard let position = positionMs?() else { return }
        (sender.tag == 0 ? start : end).stringValue = Self.time(min(durationMs, max(0, position)))
        validate()
    }
    @objc private func submit() {
        guard let bounds = validatedBounds, blocker == nil else { return }
        let text = instruction.text.trimmingCharacters(in: .whitespacesAndNewlines)
        onApply?(normalized(bounds), instruction.isHidden || text.isEmpty ? nil : text)
    }
    func controlTextDidChange(_ obj: Notification) { validate() }

    private var validatedBounds: RecordingRange? {
        guard let lower = Self.milliseconds(start.stringValue),
              let upper = Self.milliseconds(end.stringValue),
              lower < upper, upper <= durationMs else { return nil }
        return .init(startMs: lower, endMs: upper)
    }
    private func normalized(_ range: RecordingRange) -> RecordingRange? {
        range.startMs == 0 && range.endMs == durationMs ? nil : range
    }
    private func validate() {
        let bounds = validatedBounds
        let issue: String?
        if durationMs == 0 { issue = nil }
        else if Self.milliseconds(start.stringValue) == nil || Self.milliseconds(end.stringValue) == nil {
            issue = localised("Enter a time such as 12:30 or 1:02:30.", "Введите время, например 12:30 или 1:02:30.")
        } else if bounds == nil {
            issue = localised("Start must be before end, within the recording.", "Начало должно быть раньше конца, обе метки — в пределах записи.")
        } else { issue = blocker }
        feedback.stringValue = issue ?? ""
        feedback.isHidden = issue == nil
        apply.isEnabled = bounds != nil && blocker == nil
        reset.isEnabled = bounds.map { normalized($0) != nil } ?? true
        onRangeChange?(bounds.flatMap(normalized))
    }

    static func time(_ ms: Int) -> String {
        let seconds = ms / 1000
        let base = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
        return ms % 1000 == 0 ? base : base + String(format: ".%03d", ms % 1000)
    }

    static func milliseconds(_ text: String) -> Int? {
        let time = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let parts = time.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), let last = parts.last else { return nil }
        let seconds = last.split(separator: ".", omittingEmptySubsequences: false)
        let units = Array(parts.dropLast()) + seconds.prefix(1)
        guard (1...2).contains(seconds.count), units.count == parts.count else { return nil }
        var total = 0
        for (index, part) in units.enumerated() {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(part), index == 0 || value < 60,
                  value < Int.max / 1000, total <= (Int.max / 1000 - value) / 60 else { return nil }
            total = total * 60 + value
        }
        let fraction = seconds.count == 2 ? String(seconds[1]) : "0"
        guard (1...3).contains(fraction.count), fraction.utf8.allSatisfy({ (48...57).contains($0) }),
              let ms = Int(fraction.padding(toLength: 3, withPad: "0", startingAt: 0)),
              total <= (Int.max - ms) / 1000 else { return nil }
        return total * 1000 + ms
    }
}
