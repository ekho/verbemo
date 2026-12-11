import AppKit
import SwiftUI

enum MeetingEvent: String, CaseIterable {
    case created = "meeting.created", updated = "meeting.updated", beforeDelete = "meeting.before_delete"
    case transcript = "transcript.ready", summary = "summary.ready", audio = "audio.saved"
    case speakers = "speakers.ready", failure = "processing.failed"

    var title: String {
        switch self {
        case .created: localised("Meeting created", "Встреча создана")
        case .updated: localised("Meeting edited", "Встреча изменена")
        case .beforeDelete: localised("Before meeting deletion", "Перед удалением встречи")
        case .transcript: localised("Transcript ready", "Расшифровка готова")
        case .summary: localised("Summary ready", "Сводка готова")
        case .audio: localised("Audio saved", "Аудио сохранено")
        case .speakers: localised("Speakers separated", "Говорящие разделены")
        case .failure: localised("Processing failed", "Ошибка обработки")
        }
    }
}

@MainActor
final class EventActionsControl: NSControl {
    private let list = NSStackView()
    private var displayed: [EventAction]?
    private var displayedExample: String?
    private var sheet: NSWindow?

    override init(frame: NSRect) {
        super.init(frame: frame)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        addSubview(list)
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo: leadingAnchor),
            list.trailingAnchor.constraint(equalTo: trailingAnchor), list.topAnchor.constraint(equalTo: topAnchor),
            list.bottomAnchor.constraint(equalTo: bottomAnchor)])
        setAccessibilityRole(.group)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityChildren() -> [Any]? { NSAccessibility.unignoredChildren(from: subviews) }

    private static func example(_ script: String) -> String {
        let path = Config.resolveRoot(cliOverride: nil).appendingPathComponent(localised("<record folder>", "<папка записи>")).path
        let event = localised("<event code>", "<код события>")
        func display(_ value: String) -> String { value.contains(where: \.isWhitespace) ? "\"\(value)\"" : value }
        return "\(display(script)) \(event) \(display(path))"
    }

    func refresh() {
        let actions = EventAction.configured
        let example = Self.example("/path/to/script.sh")
        guard displayed != actions || displayedExample != example else { return }
        displayedExample = example
        displayed = actions
        for child in list.arrangedSubviews { child.removeFromSuperview() }
        let add = NSButton(title: localised("Add action", "Добавить действие"), target: self, action: #selector(openEditor(_:)))
        add.tag = -1
        list.addArrangedSubview(add)
        for (index, action) in actions.enumerated() {
            let edit = NSButton(title: action.name, target: self, action: #selector(openEditor(_:)))
            edit.isBordered = false
            edit.alignment = .left
            edit.tag = index
            let detail = NSTextField(wrappingLabelWithString: action.events.map { MeetingEvent(rawValue: $0)?.title ?? $0 }.joined(separator: " · "))
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: 11)
            let words = NSStackView(views: [edit, detail])
            words.orientation = .vertical
            words.alignment = .leading
            let toggle = NSSwitch()
            toggle.tag = index
            toggle.state = action.enabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(toggleAction(_:))
            toggle.setAccessibilityLabel(action.name)
            toggle.identifier = .init("event-actions.toggle")
            let trash = NSButton(image: NSImage(systemSymbolName: "trash", accessibilityDescription: nil) ?? NSImage(),
                                 target: self, action: #selector(deleteAction(_:)))
            trash.tag = index
            trash.identifier = .init("event-actions.delete")
            trash.setAccessibilityLabel(localised("Delete", "Удалить") + " «\(action.name)»")
            trash.toolTip = trash.accessibilityLabel()
            let row = NSStackView(views: [words, SetupLayout.spacer(), toggle, trash])
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        let guide = NSTextField(wrappingLabelWithString: example)
        guide.isSelectable = true
        guide.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        let disclosure = NSButton(checkboxWithTitle: localised("What the script receives", "Что получает скрипт"),
                                  target: self, action: #selector(toggleGuide(_:)))
        disclosure.setButtonType(.pushOnPushOff)
        list.addArrangedSubview(disclosure)
        list.addArrangedSubview(guide)
        guide.isHidden = true
        guide.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    @objc private func toggleGuide(_ sender: NSButton) { list.arrangedSubviews.last?.isHidden = sender.state != .on }

    private func persist(_ actions: [EventAction], replacing previous: [EventAction]) -> Bool {
        guard previous == EventAction.configured, EventAction.save(actions) else {
            NSSound.beep()
            refresh()
            return false
        }
        refresh()
        return true
    }

    @objc private func toggleAction(_ sender: NSSwitch) {
        guard var actions = displayed, actions.indices.contains(sender.tag) else { return }
        let previous = actions
        actions[sender.tag].enabled = sender.state == .on
        if !persist(actions, replacing: previous) { sender.state = previous[sender.tag].enabled ? .on : .off }
    }

    @objc private func deleteAction(_ sender: NSButton) {
        guard let actions = displayed, actions.indices.contains(sender.tag), let window else { return }
        confirmDeletion(sender.tag, actions: actions, parent: window)
    }

    private func confirmDeletion(_ index: Int, actions: [EventAction], parent: NSWindow) {
        let alert = NSAlert()
        alert.messageText = localised("Delete action", "Удалить действие") + " «\(actions[index].name)»?"
        alert.addButton(withTitle: localised("Cancel", "Отмена"))
        alert.addButton(withTitle: localised("Delete", "Удалить"))
        alert.beginSheetModal(for: parent) { response in
            guard response == .alertSecondButtonReturn else { return }
            var updated = actions
            updated.remove(at: index)
            if self.persist(updated, replacing: actions) { self.closeEditor() }
        }
    }

    private func closeEditor() {
        if let sheet { sheet.sheetParent?.endSheet(sheet); self.sheet = nil }
    }

    @objc private func openEditor(_ sender: NSButton) {
        guard let parent = window, let actions = displayed else { return }
        let index = sender.tag
        let isNew = index < 0
        guard isNew || actions.indices.contains(index) else { return }
        let initial = isNew ? EventAction(name: "", script: "", events: [], enabled: true) : actions[index]
        let editor = ActionEditor(draft: initial, isNew: isNew, example: Self.example, cancel: closeEditor, remove: {
            if let sheet = self.sheet { self.confirmDeletion(index, actions: actions, parent: sheet) }
        }, save: { draft in
            var updated = actions
            if isNew { updated.append(draft) } else { updated[index] = draft }
            if self.persist(updated, replacing: actions) { self.closeEditor() }
        })
        let window = NSWindow(contentViewController: NSHostingController(rootView: editor))
        sheet = window
        parent.beginSheet(window)
    }
}

private struct ActionEditor: View {
    @State var draft: EventAction
    let isNew: Bool
    let example: (String) -> String
    let cancel: () -> Void
    let remove: () -> Void
    let save: (EventAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? localised("New action", "Новое действие") : localised("Edit action", "Редактирование действия")).font(.title2)
            TextField(localised("Name", "Название"), text: $draft.name)
            TextField(localised("Script path", "Путь к скрипту"), text: $draft.script)
            Text(localised("Run on events", "Вызывать при событиях")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(MeetingEvent.allCases, id: \.self) { event in
                        Toggle(isOn: Binding(get: { draft.events.contains(event.rawValue) }, set: { selected in
                            draft.events.removeAll { $0 == event.rawValue }
                            if selected { draft.events.append(event.rawValue) }
                        })) {
                            Text(event.title) + Text("  " + event.rawValue).font(.system(.caption, design: .monospaced))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 230)
            Text(localised("Example invocation", "Пример вызова")).font(.headline)
            Text(example(draft.script.isEmpty ? localised("<script path>", "<путь к скрипту>") : draft.script))
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Toggle(draft.enabled ? localised("Action enabled", "Действие включено") : localised("Action disabled", "Действие выключено"),
                   isOn: $draft.enabled).toggleStyle(.switch)
            HStack {
                if !isNew { Button(localised("Delete action…", "Удалить действие…"), role: .destructive, action: remove) }
                Spacer()
                Button(localised("Cancel", "Отмена"), action: cancel).keyboardShortcut(.cancelAction)
                Button(localised("Save", "Сохранить")) { save(draft) }.keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              draft.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.events.isEmpty)
            }
        }.padding(20).frame(minWidth: 410, idealWidth: 490)
    }
}
