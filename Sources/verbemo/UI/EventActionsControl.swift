import AppKit

@MainActor
final class EventActionsControl: NSButton {
    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(editAction)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func refresh() {
        title = EventAction.configured.first?.name ?? localised("Add action…", "Добавить действие…")
    }

    @objc private func editAction() {
        guard let window else { return }
        let current = EventAction.configured.first
        let name = NSTextField(string: current?.name ?? "")
        let path = NSTextField(string: current?.script ?? "")
        let alert = NSAlert()
        alert.messageText = localised("Event action", "Действие по событию")
        let nameLabel = localised("Name", "Название")
        let pathLabel = localised("Script path", "Путь к скрипту")
        name.setAccessibilityLabel(nameLabel)
        path.setAccessibilityLabel(pathLabel)
        let event = NSButton(checkboxWithTitle: localised("Summary ready", "Сводка готова") + " · summary.ready",
                             target: nil, action: nil)
        event.state = .on
        let form = NSStackView(views: [NSTextField(labelWithString: nameLabel), name,
                                       NSTextField(labelWithString: pathLabel), path, event])
        form.orientation = .vertical
        form.alignment = .leading
        for field in [name, path] { field.widthAnchor.constraint(equalToConstant: 320).isActive = true }
        form.frame.size = form.fittingSize
        alert.accessoryView = form
        alert.addButton(withTitle: localised("Save", "Сохранить"))
        alert.addButton(withTitle: localised("Cancel", "Отмена"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !path.stringValue.isEmpty, event.state == .on else { NSSound.beep(); return }
            var actions = EventAction.configured
            let action = EventAction(name: title, script: path.stringValue, events: ["summary.ready"], enabled: true)
            if actions.isEmpty { actions.append(action) } else { actions[0] = action }
            if EventAction.save(actions) { self.refresh() } else { NSSound.beep() }
        }
    }
}
