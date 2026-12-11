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
