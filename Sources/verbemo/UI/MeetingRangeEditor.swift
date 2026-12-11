import AppKit

/// Draft markers use the original playback clock. They are submitted together.
@MainActor
final class MeetingRangeEditor: NSStackView, NSTextFieldDelegate {
    enum Edge: Int, CaseIterable {
        case start, end

        var label: String {
            switch self {
            case .start: localised("Start", "Начало")
            case .end: localised("End", "Конец")
            }
        }
    }

    let start = StudioTextField(height: StudioStyle.inputHeight)
    let end = StudioTextField(height: StudioStyle.inputHeight)
    let apply = NSButton()
    let instruction = SummaryInstructionView(showsLabel: false, field: StudioTextField(height: nil))
    private let instructionToggle = NSButton()
    private var instructionExpanded = false
    var showsSummaryInstruction = true {
        didSet { updateInstructionDisclosure() }
    }
    let destination = NSTextField(wrappingLabelWithString: "")
    let feedback = NSTextField(wrappingLabelWithString: "")
    private var wideTimeConstraints: [NSLayoutConstraint] = []
    private var narrowTimeConstraints: [NSLayoutConstraint] = []
    private var timesAreNarrow = true
    private let length = NSTextField(labelWithString: "")
    private let cancel = NSButton()
    private var steps: [(button: NSButton, edge: Edge, previous: Bool)] = []
    private var durationMs = 0
    private var starts: [Int] = [0]
    private var ends: [Int] = []
    var segments: [Transcript.Segment] = [] {
        didSet {
            guard segments != oldValue else { return }
            starts = Set([0] + segments.map(\.start_ms)).sorted()
            ends = Set(segments.map(\.end_ms)).sorted()
            validate()
        }
    }
    var onApply: ((RecordingRange?, String?) -> Void)?
    var onCancel: (() -> Void)?
    var onRangeChange: ((RecordingRange) -> Void)?
    var blocker: String? { didSet { validate() } }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        let fields = NSStackView()
        fields.spacing = 12
        for edge in Edge.allCases {
            let field = edge == .start ? start : end
            let id = edge == .start ? "start" : "end"
            let caption = StudioStyle.caption(edge.label)
            field.identifier = .init("playback.range." + id)
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.delegate = self
            field.setAccessibilityLabel(edge.label)
            field.setAccessibilityHelp(localised("Enter a time such as 0:04.500.", "Введите время, например 0:04,500."))
            field.widthAnchor.constraint(equalToConstant: 92).isActive = true
            let arrows = NSStackView()
            arrows.orientation = .vertical
            arrows.spacing = 1
            for previous in [true, false] {
                let button = NSButton()
                button.image = NSImage(systemSymbolName: previous ? "chevron.up" : "chevron.down", accessibilityDescription: nil)
                button.imagePosition = .imageOnly
                button.isBordered = false
                button.controlSize = .small
                button.identifier = .init("playback.range." + id + (previous ? ".previous" : ".next"))
                let hint: String
                switch (edge, previous) {
                case (.start, true): hint = localised("Previous utterance start or recording start", "Предыдущее начало реплики или начало записи")
                case (.start, false): hint = localised("Next utterance start", "Следующее начало реплики")
                case (.end, true): hint = localised("Previous utterance end", "Предыдущий конец реплики")
                case (.end, false): hint = localised("Next utterance end or recording end", "Следующий конец реплики или конец записи")
                }
                button.toolTip = hint
                button.setAccessibilityLabel(hint)
                button.target = self
                button.action = #selector(step(_:))
                button.widthAnchor.constraint(equalToConstant: 24).isActive = true
                button.heightAnchor.constraint(equalToConstant: 15).isActive = true
                arrows.addArrangedSubview(button)
                steps.append((button, edge, previous))
            }
            let input = NSStackView(views: [field, arrows])
            input.spacing = 1
            let group = NSStackView(views: [caption, input])
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 2
            fields.addArrangedSubview(group)
        }
        length.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        length.identifier = .init("playback.range.duration")
        let caption = StudioStyle.caption(localised("Duration", "Длительность"))
        let duration = NSStackView(views: [caption, length])
        duration.orientation = .vertical
        duration.alignment = .leading
        duration.spacing = 4
        let exactTimes = NSView()
        for group in [fields, duration] {
            group.translatesAutoresizingMaskIntoConstraints = false
            exactTimes.addSubview(group)
        }
        addArrangedSubview(exactTimes)
        NSLayoutConstraint.activate([
            exactTimes.widthAnchor.constraint(equalTo: widthAnchor),
            fields.leadingAnchor.constraint(equalTo: exactTimes.leadingAnchor),
            fields.topAnchor.constraint(equalTo: exactTimes.topAnchor),
        ])
        wideTimeConstraints = [
            duration.leadingAnchor.constraint(equalTo: fields.trailingAnchor, constant: 12),
            duration.centerYAnchor.constraint(equalTo: fields.centerYAnchor),
            exactTimes.bottomAnchor.constraint(equalTo: fields.bottomAnchor),
        ]
        narrowTimeConstraints = [
            duration.leadingAnchor.constraint(equalTo: fields.leadingAnchor),
            duration.topAnchor.constraint(equalTo: fields.bottomAnchor, constant: 4),
            exactTimes.bottomAnchor.constraint(equalTo: duration.bottomAnchor),
        ]
        NSLayoutConstraint.activate(narrowTimeConstraints)
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .labelColor
        feedback.identifier = .init("playback.range.feedback")
        destination.font = .systemFont(ofSize: 12)
        destination.textColor = StudioStyle.muted
        instructionToggle.title = localised("Summary instructions", "Инструкция для сводки")
        instructionToggle.identifier = .init("playback.range.instruction.toggle")
        instructionToggle.imagePosition = .imageLeading
        instructionToggle.isBordered = false
        instructionToggle.font = .systemFont(ofSize: 12, weight: .medium)
        instructionToggle.target = self
        instructionToggle.action = #selector(toggleInstruction)
        instructionToggle.setAccessibilityRole(.disclosureTriangle)
        instructionToggle.setAccessibilityLabel(instructionToggle.title)
        for view in [feedback, instructionToggle, instruction, destination] as [NSView] {
            addArrangedSubview(view)
            if view !== instructionToggle { view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
        }
        updateInstructionDisclosure()
        apply.title = localised("Apply", "Применить")
        apply.identifier = .init("playback.range.apply")
        apply.target = self
        apply.action = #selector(submit)
        cancel.title = localised("Cancel", "Отмена")
        cancel.identifier = .init("playback.range.cancel")
        cancel.target = self
        cancel.action = #selector(cancelEditing)
        for button in [apply, cancel] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        let actions = NSStackView(views: [NSView(), cancel, apply])
        addArrangedSubview(actions)
        actions.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let narrow = newSize.width < 345
        guard !wideTimeConstraints.isEmpty, narrow != timesAreNarrow else { return }
        timesAreNarrow = narrow
        NSLayoutConstraint.deactivate(narrow ? wideTimeConstraints : narrowTimeConstraints)
        NSLayoutConstraint.activate(narrow ? narrowTimeConstraints : wideTimeConstraints)
    }

    @objc private func toggleInstruction() {
        instructionExpanded.toggle()
        updateInstructionDisclosure()
    }

    private func updateInstructionDisclosure() {
        instructionToggle.isHidden = !showsSummaryInstruction
        instructionToggle.image = NSImage(systemSymbolName: instructionExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        instructionToggle.setAccessibilityExpanded(instructionExpanded)
        instruction.isHidden = !showsSummaryInstruction || !instructionExpanded
    }

    func populate(range: RecordingRange?, durationMs: Int) {
        self.durationMs = durationMs
        instructionExpanded = !instruction.text.isEmpty
        updateInstructionDisclosure()
        start.stringValue = Self.time(range?.startMs ?? 0)
        end.stringValue = Self.time(range?.endMs ?? durationMs)
        validate()
    }

    func move(_ edge: Edge, to position: Int) {
        guard durationMs > 0 else { return }
        let lower = min(durationMs - 1, Self.milliseconds(start.stringValue) ?? 0)
        let upper = max(1, min(durationMs, Self.milliseconds(end.stringValue) ?? durationMs))
        switch edge {
        case .start:
            start.stringValue = Self.time(max(0, min(upper - 1, position)))
            end.stringValue = Self.time(upper)
        case .end:
            end.stringValue = Self.time(min(durationMs, max(lower + 1, position)))
            start.stringValue = Self.time(lower)
        }
        validate()
    }

    private func target(for edge: Edge, previous: Bool) -> Int? {
        guard let bounds = validatedBounds else { return nil }
        switch (edge, previous) {
        case (.start, true): return starts.last { $0 >= 0 && $0 < bounds.startMs }
        case (.start, false): return starts.first { $0 > bounds.startMs && $0 < bounds.endMs }
        case (.end, true): return ends.last { $0 < bounds.endMs && $0 > bounds.startMs }
        case (.end, false):
            return ends.first { $0 > bounds.endMs && $0 <= durationMs } ?? (bounds.endMs < durationMs ? durationMs : nil)
        }
    }

    @objc private func step(_ button: NSButton) {
        guard let step = steps.first(where: { $0.button === button }),
              let target = target(for: step.edge, previous: step.previous) else { return }
        move(step.edge, to: target)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)) else { return false }
        let edge: Edge = control === start ? .start : .end
        if let position = target(for: edge, previous: selector == #selector(NSResponder.moveUp(_:))) {
            move(edge, to: position)
        }
        return true
    }

    @objc private func cancelEditing() { onCancel?() }
    @objc private func submit() {
        guard let bounds = validatedBounds, blocker == nil else { return }
        let text = instruction.text.trimmingCharacters(in: .whitespacesAndNewlines)
        onApply?(bounds, !showsSummaryInstruction || text.isEmpty ? nil : text)
    }
    func controlTextDidChange(_ obj: Notification) { validate() }

    private var validatedBounds: RecordingRange? {
        guard let lower = Self.milliseconds(start.stringValue),
              let upper = Self.milliseconds(end.stringValue),
              lower < upper, upper <= durationMs else { return nil }
        return .init(startMs: lower, endMs: upper)
    }

    private func cutWarning(_ bounds: RecordingRange) -> String? {
        let cuts = RecordingFragments.cutBoundaries(bounds, in: segments)
        let reason: String
        switch (cuts.start, cuts.end) {
        case (true, true): reason = localised("Both boundaries cut through utterances.", "Обе границы проходят внутри реплик.")
        case (true, false): reason = localised("The fragment starts inside an utterance.", "Начало фрагмента внутри реплики.")
        case (false, true): reason = localised("The fragment ends inside an utterance.", "Конец фрагмента внутри реплики.")
        default:
            guard RecordingFragments.hasUntimedSpeech(in: segments) else { return nil }
            reason = localised("Some utterances have no precise timestamps.", "У части реплик нет точных меток времени.")
        }
        return reason + localised(" The audio will need to be transcribed again.", " Потребуется повторная расшифровка.")
    }

    private func validate() {
        let bounds = validatedBounds
        let issue: String?
        if durationMs == 0 { issue = nil }
        else if Self.milliseconds(start.stringValue) == nil || Self.milliseconds(end.stringValue) == nil {
            issue = localised("Enter a time such as 0:04.500.", "Введите время, например 0:04,500.")
        } else if bounds == nil {
            issue = localised("Start must be before end, within the recording.", "Начало должно быть раньше конца, обе метки — в пределах записи.")
        } else { issue = blocker ?? bounds.flatMap(cutWarning) }
        let oldMessage = feedback.stringValue
        feedback.stringValue = issue ?? ""
        feedback.isHidden = issue == nil
        if let issue, oldMessage != issue, !isHiddenOrHasHiddenAncestor, window != nil {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: issue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        length.stringValue = bounds.map { Self.time($0.endMs - $0.startMs) } ?? "—"
        length.setAccessibilityLabel(localised("Duration", "Длительность"))
        apply.isEnabled = bounds != nil && blocker == nil
        for step in steps {
            step.button.isEnabled = target(for: step.edge, previous: step.previous) != nil
        }
        if let bounds { onRangeChange?(bounds) }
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
