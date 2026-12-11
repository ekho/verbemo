import AppKit

@MainActor
final class SummaryInstructionView: NSStackView {
    let field: NSTextField
    var text: String { field.currentEditor()?.string ?? field.stringValue }

    init(showsLabel: Bool = true, field: NSTextField = NSTextField()) {
        self.field = field
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: localised(
            "Summary instructions (optional)", "Инструкция для сводки (необязательно)"))
        label.font = .systemFont(ofSize: 13, weight: .medium)
        field.identifier = .init("summary.instruction")
        field.setAccessibilityLabel(label.stringValue)
        field.placeholderString = localised("For example, omit the conversation about the weekend.",
                                            "Например, пропусти разговор о выходных.")
        field.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false

        orientation = .vertical
        alignment = .leading
        spacing = 4
        if showsLabel { addArrangedSubview(label) }
        addArrangedSubview(field)
        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalTo: widthAnchor),
            field.heightAnchor.constraint(equalToConstant: 58),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A recording-level instruction also applies when only its transcript remains.
@MainActor
final class MeetingSummaryInstructionSection: NSStackView, NSTextFieldDelegate {
    let instruction = SummaryInstructionView(showsLabel: false, field: StudioTextField(height: nil))
    var onChange: ((String) -> Void)?
    private let toggle = NSButton()
    private var meetingID: String?
    private var expanded = false

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        identifier = .init("meeting.summaryInstruction")
        toggle.identifier = .init("playback.instruction.toggle")
        toggle.title = localised("Summary instructions", "Инструкция для сводки")
        toggle.imagePosition = .imageLeading
        toggle.isBordered = false
        toggle.font = .systemFont(ofSize: 12, weight: .medium)
        toggle.target = self
        toggle.action = #selector(toggleInstruction)
        toggle.setAccessibilityRole(.disclosureTriangle)
        toggle.setAccessibilityLabel(toggle.title)
        instruction.field.delegate = self
        addArrangedSubview(toggle)
        addArrangedSubview(instruction)
        instruction.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        isHidden = true
        updateDisclosure()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ value: String?, meetingID: String, enabled: Bool) {
        let text = value ?? ""
        if self.meetingID != meetingID {
            instruction.field.abortEditing()
            self.meetingID = meetingID
            instruction.field.stringValue = text
            expanded = !text.isEmpty
        } else if instruction.field.currentEditor() == nil, instruction.field.stringValue != text {
            instruction.field.stringValue = text
        }
        isHidden = !enabled
        updateDisclosure()
    }

    @objc private func toggleInstruction() {
        expanded.toggle()
        updateDisclosure()
    }

    private func updateDisclosure() {
        toggle.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        toggle.setAccessibilityExpanded(expanded)
        instruction.isHidden = !expanded
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !isHidden, notification.object as? NSTextField === instruction.field else { return }
        onChange?(instruction.text)
    }
}
