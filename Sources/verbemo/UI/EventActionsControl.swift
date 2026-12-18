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

    private var statuses: [UUID: String] = [:]
    private var links: [UUID] = []

    @objc private func details(_ sender: NSButton) {
        if links.indices.contains(sender.tag) { BackfillOffer.showDetails?(links[sender.tag]) }
    }

    @objc private func sendArchive(_ sender: NSMenuItem) {
        guard let displayed, displayed.indices.contains(sender.tag) else { return }
        let action = displayed[sender.tag]
        BackfillOffer.open(parent: window, previous: action, saved: action, manual: true)
    }

    func refresh() {
        let actions = EventAction.configured
        let runs = (try? BackfillRunner.shared.runs()) ?? []
        let latest = Dictionary(grouping: runs, by: \.actionID).compactMapValues {
            $0.first(where: \.active) ?? $0.first // Runs are newest first.
        }
        let current = latest.mapValues { run in
            let status = !run.active ? localised("Finished","Завершено") :
                run.paused ? localised("Paused","Пауза") : localised("Sending","Отправка")
            let done = run.items.filter { $0.state != .pending && $0.state != .sending }.count
            return "\(status) · \(done)/\(run.items.count) →"
        }
        guard displayed != actions || current != statuses || Set(links) != Set(latest.values.map(\.id)) else { return }
        statuses = current
        links.removeAll()
        displayed = actions
        for child in list.arrangedSubviews { child.removeFromSuperview() }
        let add = NSButton(title: localised("Add action", "Добавить действие"), target: self, action: #selector(openEditor(_:)))
        add.tag = -1
        list.addArrangedSubview(add)
        for (index, action) in actions.enumerated() {
            let edit = NSButton(title: action.name, target: self, action: #selector(openEditor(_:)))
            edit.isBordered = false
            edit.contentTintColor = JournalStyle.ink
            edit.alignment = .left
            edit.tag = index
            let kind = action.webhook == nil ? localised("Script", "Скрипт") : localised("Webhook", "Вебхук")
            let detail = NSTextField(wrappingLabelWithString: kind + " · " + action.events.map { MeetingEvent(rawValue: $0)?.title ?? $0 }.joined(separator: " · "))
            detail.textColor = JournalStyle.muted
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
            if let run = latest[action.id], let status = statuses[action.id] {
                let button = NSButton(title: status, target: self, action: #selector(details(_:)))
                button.tag = links.count
                links.append(run.id)
                words.addArrangedSubview(button)
            }
            let row = NSStackView(views: [words, SetupLayout.spacer(), toggle])
            if action.enabled {
                let menu = NSPopUpButton(frame: .zero, pullsDown: true)
                menu.addItem(withTitle: "…")
                menu.setAccessibilityLabel(localised("More actions", "Другие действия") + " " + action.name)
                let send = NSMenuItem(title: localised("Send existing recordings…", "Отправить существующие записи…"),
                                      action: #selector(sendArchive(_:)), keyEquivalent: "")
                send.target = self
                send.tag = index
                menu.menu?.addItem(send)
                row.addArrangedSubview(menu)
            }
            row.addArrangedSubview(trash)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
    }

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
        if persist(actions, replacing: previous) {
            BackfillOffer.open(parent: window, previous: previous[sender.tag], saved: actions[sender.tag])
        } else { sender.state = previous[sender.tag].enabled ? .on : .off }
    }

    @objc private func deleteAction(_ sender: NSButton) {
        guard let actions = displayed, actions.indices.contains(sender.tag), let window else { return }
        confirmDeletion(sender.tag, actions: actions, parent: window)
    }

    private func confirmDeletion(_ index: Int, actions: [EventAction], parent: NSWindow) {
        let alert = NSAlert()
        alert.messageText = localised("Delete action", "Удалить действие") + " «\(actions[index].name)»?"
        do {
            let count = try BackfillRunner.shared.runs().filter { $0.actionID == actions[index].id }
                .flatMap(\.items).filter { $0.state == .pending || $0.state == .sending }.count
            alert.informativeText = localised("Outstanding submissions: \(count). Sent data cannot be recalled.",
                                             "Незавершённых отправок: \(count). Переданные данные вернуть нельзя.")
        } catch { NSAlert(error: error).beginSheetModal(for: parent); return }
        alert.addButton(withTitle: localised("Cancel", "Отмена"))
        alert.addButton(withTitle: localised("Delete", "Удалить"))
        alert.beginSheetModal(for: parent) { response in
            guard response == .alertSecondButtonReturn else { return }
            var updated = actions
            updated.remove(at: index)
            if self.persist(updated, replacing: actions) {
                WebhookSecrets.remove(actions[index].webhook?.credential)
                self.closeEditor()
                BackfillOffer.open(parent: self.window, previous: actions[index], saved: nil)
            }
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
            let saved = self.persist(updated, replacing: actions)
            if initial.webhook?.credential != draft.webhook?.credential {
                WebhookSecrets.remove(saved ? initial.webhook?.credential : draft.webhook?.credential)
            }
            if saved {
                self.closeEditor()
                BackfillOffer.open(parent: parent, previous: isNew ? nil : initial, saved: draft)
            }
            return saved
        })
        let window = NSWindow(contentViewController: NSHostingController(rootView: editor))
        window.backgroundColor = JournalStyle.paper
        sheet = window
        parent.beginSheet(window)
    }
}

extension View {
    @MainActor
    func eventActionSurface() -> some View {
        self.background(Color(nsColor: JournalStyle.paper))
            .foregroundStyle(Color(nsColor: JournalStyle.ink))
            .tint(Color(nsColor: JournalStyle.accent))
    }
}

private struct ActionEditor: View {
    @State private var secret = ""
    @State private var testing = false
    @State private var status = ""
    @State private var newHook = Webhook()
    @State var draft: EventAction
    let isNew: Bool
    let example: (String) -> String
    let cancel: () -> Void
    let remove: () -> Void
    let save: (EventAction) -> Bool

    private func persist() {
        var action = draft
        if let hook = draft.webhook {
            action.script = ""
            if hook.auth == "none" { action.webhook?.credential = nil }
            else if !secret.isEmpty {
                do { action.webhook?.credential = try WebhookSecrets.store(secret) }
                catch { status = localised("Keychain unavailable", "Связка ключей недоступна"); return }
            }
        }
        if !save(action) { status = localised("Could not save", "Не удалось сохранить") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? localised("New action", "Новое действие") : localised("Edit action", "Редактирование действия")).font(.title2)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(localised("Name", "Название"), text: $draft.name)
                    Picker(localised("Type", "Тип"), selection: Binding(get: { draft.webhook != nil }, set: {
                        draft.webhook = $0 ? newHook : nil
                    })) {
                        Text(localised("Script", "Скрипт")).tag(false)
                        Text(localised("Webhook", "Вебхук")).tag(true)
                    }.pickerStyle(.segmented).disabled(!isNew)
                    if let current = draft.webhook {
                        // SwiftUI can still read or write outgoing fields after switching to Script.
                        let hook = Binding(
                            get: { draft.webhook ?? current },
                            set: { if draft.webhook != nil { draft.webhook = $0 } }
                        )
                        TextField("URL", text: hook.url)
                        if !hook.url.wrappedValue.isEmpty && hook.wrappedValue.endpoint == nil {
                            Text(localised("Use HTTPS or a local loopback URL.", "Укажите HTTPS-адрес или локальный адрес loopback.")).font(.caption)
                        }
                        Picker(localised("Authentication", "Авторизация"), selection: hook.auth) {
                            Text(localised("None", "Нет")).tag("none")
                            Text("Header Auth").tag("header")
                            Text("Basic Auth").tag("basic")
                        }.onChange(of: hook.auth.wrappedValue) { _, mode in
                            secret = ""
                            draft.webhook?.credential = nil
                            draft.webhook?.field = mode == "header" ? "Authorization" : ""
                        }
                        if hook.auth.wrappedValue != "none" {
                            TextField(hook.auth.wrappedValue == "header" ? localised("Header", "Заголовок") : localised("Username", "Логин"), text: hook.field)
                            SecureField(hook.credential.wrappedValue == nil ? localised("Secret", "Секрет") : localised("Leave blank to keep secret", "Оставьте пустым, чтобы сохранить секрет"), text: $secret)
                        }
                        Text(localised("Include in webhook", "Отправляемые данные")).font(.headline)
                        LazyVGrid(columns: [.init(.flexible(), alignment: .leading), .init(.flexible(), alignment: .leading)], alignment: .leading) {
                            Toggle(localised("Metadata", "Метаданные"), isOn: hook.metadata)
                            Toggle(localised("Transcript", "Расшифровка"), isOn: hook.transcript)
                            Toggle(localised("Summary", "Сводка"), isOn: hook.summary)
                            Toggle(localised("Speakers", "Говорящие"), isOn: hook.speakers)
                            Toggle(localised("Calendar and link", "Календарь и ссылка"), isOn: Binding(
                                get: { hook.calendar.wrappedValue == true }, set: { hook.calendar.wrappedValue = $0 }))
                            Toggle(localised("Invitees and emails", "Участники и почта"), isOn: Binding(
                                get: { hook.participants.wrappedValue == true }, set: { hook.participants.wrappedValue = $0 }))
                            Toggle(localised("Extended metadata", "Подробные метаданные"), isOn: Binding(
                                get: { hook.details.wrappedValue == true }, set: { hook.details.wrappedValue = $0 }))
                        }.toggleStyle(.checkbox)
                        Text(localised("Pending deliveries will use this URL.", "Ожидающие отправки уйдут на этот адрес.")).font(.caption)
                    } else {
                        TextField(localised("Script path", "Путь к скрипту"), text: $draft.script)
                    }
                    Text(localised("Run on events", "Вызывать при событиях")).font(.headline)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(MeetingEvent.allCases, id: \.self) { event in
                            Toggle(isOn: Binding(get: { draft.events.contains(event.rawValue) }, set: { selected in
                                draft.events.removeAll { $0 == event.rawValue }
                                if selected { draft.events.append(event.rawValue) }
                            })) {
                                Text(event.title) + Text("  " + event.rawValue).font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if draft.webhook == nil {
                        Text(localised("Example invocation", "Пример вызова")).font(.headline)
                        Text(example(draft.script.isEmpty ? localised("<script path>", "<путь к скрипту>") : draft.script))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    DisclosureGroup(localised("Advanced", "Дополнительно")) {
                        Picker(localised("Archive events per second","Событий архива в секунду"), selection: $draft.backfillRate) {
                            ForEach([1, 5, 10], id: \.self) { Text(String($0)).tag($0) }
                            Text(localised("Unlimited","Без ограничения")).tag(0)
                        }
                    }
                    Toggle(draft.enabled ? localised("Action enabled", "Действие включено") : localised("Action disabled", "Действие выключено"),
                           isOn: $draft.enabled).toggleStyle(.switch)
                    if let hook = draft.webhook {
                        Button(localised("Test webhook", "Проверить вебхук")) {
                            let event = draft.events.first ?? "meeting.created"
                            let value = secret.isEmpty ? nil : secret
                            testing = true
                            status = ""
                            Task {
                                defer { testing = false }
                                let start = Date()
                                do {
                                    let path = URL(fileURLWithPath: "/")
                                    let body = try hook.snapshot(event, UUID(), UUID(), start, path, path, test: true)
                                    let (code, response) = try await hook.post(body, secret: value, preview: true)
                                    status = "HTTP \(code) · \(Int(Date().timeIntervalSince(start) * 1000)) ms\n" + response
                                } catch { status = localised("Check URL, network and credentials", "Проверьте URL, сеть и авторизацию") }
                            }
                        }.disabled(testing || hook.endpoint == nil || !hook.validAuth)
                    }
                }.padding(4)
            }.frame(height: min(590, (NSScreen.main?.visibleFrame.height ?? 760) - 180) - (status.isEmpty ? 0 : 72))
            if !status.isEmpty {
                ScrollView { Text(status).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .padding(8).frame(height: 60)
                    .background(Color(nsColor: JournalStyle.inset), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                if !isNew { Button(localised("Delete action…", "Удалить действие…"), role: .destructive, action: remove) }
                Spacer()
                Button(localised("Cancel", "Отмена"), action: cancel).keyboardShortcut(.cancelAction)
                Button(localised("Save", "Сохранить")) { persist() }.keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (draft.webhook.map { $0.endpoint == nil || !$0.validAuth || ($0.auth != "none" && $0.credential == nil && secret.isEmpty) } ?? draft.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || draft.events.isEmpty)
            }
        }.padding(20).frame(width: 490).eventActionSurface()
    }
}
