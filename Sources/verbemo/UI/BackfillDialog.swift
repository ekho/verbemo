import AppKit
import SwiftUI

extension BackfillPreview {
    var canConfirm: Bool { !events.isEmpty }
}

enum BackfillOffer {
    enum Route { case none, offer, existing }
    @MainActor static var showDetails: ((UUID) -> Void)?

    static func route(_ previous: EventAction?, _ saved: EventAction?, active: Bool = false,
                      empty: Bool = false, manual: Bool = false) -> Route {
        guard let saved, saved.enabled else { return .none }
        if !manual, let previous, previous.enabled, previous.recipientFingerprint == saved.recipientFingerprint,
           saved.backfillSections.isSubset(of: previous.backfillSections) { return .none }
        if active { return .existing }
        return empty && !manual ? .none : .offer
    }

    static func count(_ n: Int) -> String {
        let noun: String
        switch (n % 100, n % 10) {
        case (11...14, _): noun = "событий"
        case (_, 1): noun = "событие"
        case (_, 2...4): noun = "события"
        default: noun = "событий"
        }
        return "\(n) " + localised(n == 1 ? "event" : "events", noun)
    }

    static func inventory(_ root: URL, action: EventAction, historyUnknown: Bool) throws -> [BackfillMeeting] {
        try SessionInventory.sessionFolders(in: root).compactMap { path in
            guard let info = try? path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink == false,
                  let row = SessionInventory.item(for: path) else { return nil }
            return try BackfillMeeting.current(directory: path, title: row.title ?? row.name,
                recordedAt: row.started, audioAccessible: row.hasAudio, historyUnknown: historyUnknown, subscriptions: action.events)
        }
    }

    @MainActor static func open(parent: NSWindow?, previous: EventAction?, saved: EventAction?, manual: Bool = false) {
        let runner = BackfillRunner.shared
        do {
            guard let saved else {
                if let previous { try runner.purge(actionID: previous.id) }
                return
            }
            var run = try runner.runs().first { $0.actionID == saved.id && $0.active }
            if let current = run, current.recipient != saved.recipientFingerprint {
                run = try runner.transition(current.id, .recipient)
            }
            if let current = run, !manual, previous?.enabled != saved.enabled {
                run = try runner.transition(current.id, saved.enabled ? .enable : .disable)
            }
            guard let parent, route(previous, saved, active: run != nil, manual: manual) != .none else { return }
            Task { @MainActor [weak parent] in
                guard let parent, parent.isVisible, EventAction.configured.contains(saved) else { return }
                if let run {
                    if run.recipient != saved.recipientFingerprint || run.pauses.contains(.recipient) {
                        redirect(run, action: saved, parent: parent)
                    } else { showDetails?(run.id) }
                    return
                }
                let root = Config.resolveRoot(cliOverride: nil)
                do {
                    let meetings = try await Task.detached(priority: .userInitiated) {
                        try inventory(root, action: saved, historyUnknown: previous != nil)
                    }.value
                    guard parent.isVisible, EventAction.configured.contains(saved),
                          route(previous, saved, empty: meetings.isEmpty, manual: manual) == .offer else { return }
                    let sheet = NSWindow()
                    let view = BackfillDialog(action: saved, meetings: meetings, manual: manual) { [weak sheet] in
                        if let sheet { sheet.sheetParent?.endSheet(sheet) }
                    }
                    sheet.contentViewController = NSHostingController(rootView: view)
                    sheet.backgroundColor = JournalStyle.paper
                    _ = await parent.beginSheet(sheet)
                } catch { _ = await NSAlert(error: error).beginSheetModal(for: parent) }
            }
        } catch { if let parent { NSAlert(error: error).beginSheetModal(for: parent) } }
    }

    @MainActor private static func redirect(_ run: BackfillRun, action: EventAction, parent: NSWindow) {
        let alert = NSAlert()
        alert.messageText = localised("Send remaining events to the new recipient?", "Отправить остаток новому получателю?")
        alert.informativeText = (action.webhook?.url ?? action.script) + "\n" +
            localised("Sent data stays with the previous recipient.", "Переданные данные останутся у прежнего получателя.")
        alert.addButton(withTitle: localised("Keep paused", "Оставить на паузе"))
        alert.addButton(withTitle: localised("Continue", "Продолжить"))
        alert.addButton(withTitle: localised("Cancel delivery", "Отменить отправку"))
        alert.beginSheetModal(for: parent) { answer in
            do {
                guard EventAction.configured.contains(action) else { return }
                if answer == .alertSecondButtonReturn {
                    let changed = try BackfillRunner.shared.transition(run.id, .redirect(action))
                    if changed.recipient != action.recipientFingerprint || changed.pauses.contains(.recipient) {
                        let warning = NSAlert()
                        warning.messageText = localised("Wait for pending requests before retrying.",
                            "Дождитесь завершения запросов перед повтором.")
                        warning.beginSheetModal(for: parent)
                        return
                    }
                } else if answer == .alertThirdButtonReturn {
                    try BackfillRunner.shared.transition(run.id, .cancel)
                }
                showDetails?(run.id)
            } catch { NSAlert(error: error).beginSheetModal(for: parent) }
        }
    }
}

private struct BackfillDialog: View {
    let action: EventAction
    let meetings: [BackfillMeeting]
    let manual: Bool
    let close: () -> Void
    @State private var date = Date()
    @State private var index = 1
    @State private var again = false
    @State private var excluded = Set<String>()
    @State private var search = ""
    @State private var preview = BackfillPreview()
    @State private var error = ""
    @State private var loaded: Query?
    private let now = Date()
    private let labels = [localised("24 hours","24 часа"), localised("7 days","7 дней"), localised("30 days","30 дней"),
                          localised("90 days","90 дней"), localised("Since","С даты"), localised("All time","За всё время")]

    private struct Query: Equatable, Sendable {
        let period: BackfillPeriod
        let again: Bool
        let excluded: Set<String>
    }

    private var query: Query {
        let ranges: [BackfillPeriod] = [.day, .week, .month, .quarter, .since(date), .all]
        return Query(period: ranges[index], again: again, excluded: excluded)
    }

    private var scope: String {
        guard action.webhook != nil else { return localised("Meeting folder", "Папка встречи") }
        let labels = ["metadata": localised("Metadata","Метаданные"), "summary": localised("Summary","Сводка"),
                      "transcript": localised("Transcript","Расшифровка"), "speakers": localised("Speakers","Говорящие"),
                      "details": localised("Extended metadata","Подробные метаданные"),
                      "calendar": localised("Calendar and link","Календарь и ссылка"),
                      "participants": localised("Invitees and emails","Участники и почта")]
        let names = action.backfillSections.sorted().compactMap { labels[$0] }
        return names.isEmpty ? localised("No sections", "Без разделов") : names.joined(separator: " · ")
    }

    private func refresh(_ input: Query) async {
        error = ""
        do {
            let result = try await Task.detached(priority: .userInitiated) { [action, meetings, now, ledger = BackfillLedger.shared] in
                try BackfillSelection.preview(action: action, meetings: meetings, period: input.period,
                    repeatSent: input.again, excludedIDs: input.excluded, now: now, contains: ledger.contains)
            }.value
            guard !Task.isCancelled else { return }
            preview = result
            loaded = input
        } catch {
            if !Task.isCancelled { self.error = localised("Cannot read history", "Не удалось прочитать историю") }
        }
    }

    private func confirm() {
        guard query == loaded, preview.canConfirm, EventAction.configured.contains(action) else {
            error = localised("Settings changed. Reopen this dialog.", "Настройки изменились. Откройте диалог заново.")
            return
        }
        do {
            let period = labels[index] + (index == 4 ? " " + date.formatted(date: .numeric, time: .omitted) : "")
            let id = try BackfillRunner.shared.start(action: action, preview: preview, repeatSent: again, period: period)
            close()
            BackfillOffer.showDetails?(id)
        } catch { self.error = localised("Cannot start delivery", "Не удалось начать отправку") }
    }

    private var checklist: some View {
        DisclosureGroup(localised("Meetings", "Встречи")) {
            TextField(localised("Search by title", "Поиск по названию"), text: $search)
            HStack {
                Button(localised("Select all", "Выбрать все")) { excluded.removeAll() }
                Button(localised("Deselect all", "Снять выбор")) { excluded = Set(meetings.map(\.id)) }
            }
            LazyVStack(alignment: .leading) {
                ForEach(preview.visible(search)) { row in
                    Toggle(row.title, isOn: Binding(get: { !excluded.contains(row.id) }, set: { selected in
                        if selected { excluded.remove(row.id) } else { excluded.insert(row.id) }
                    })).toggleStyle(.checkbox)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localised("Send existing recordings?", "Отправить существующие записи?")).font(.title2)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(action.name).font(.headline)
                    Text(action.webhook?.url ?? action.script).textSelection(.enabled)
                    Text(scope)
                    Picker(localised("Recording period", "Период записи"), selection: $index) {
                        ForEach(labels.indices, id: \.self) { Text(labels[$0]).tag($0) }
                    }
                    if index == 4 {
                        DatePicker(labels[4], selection: $date, in: ...now, displayedComponents: .date)
                    }
                    Toggle(localised("Send again", "Отправить повторно"), isOn: $again).toggleStyle(.checkbox)
                    Text(localised("Found \(preview.found) · Sent \(preview.sent) · Unavailable \(preview.unavailable) · Selected meetings \(preview.meetingCount)",
                        "Найдено \(preview.found) · Отправлено \(preview.sent) · Без результатов \(preview.unavailable) · Выбрано встреч \(preview.meetingCount)"))
                    if preview.missingDate > 0 {
                        Text(localised("Undated, only in All time: \(preview.missingDate)", "Без даты, только за всё время: \(preview.missingDate)"))
                    }
                    if preview.historyUnknown {
                        Text(localised("Earlier deliveries may be missing from history. Duplicates are possible.",
                                       "История старых отправок может быть неполной. Возможны дубли."))
                    }
                    if !preview.canConfirm && loaded == query {
                        Text(localised("No events selected. Check the period and selection.",
                                       "Нет событий для отправки. Проверьте период и выбор встреч."))
                    }
                    checklist
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            if !error.isEmpty { Text(error) }
            HStack {
                Button(manual ? localised("Cancel","Отмена") : localised("New recordings only","Только новые записи"), action: close)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(localised("Send ", "Отправить ") + BackfillOffer.count(preview.events.count), action: confirm)
                    .disabled(!preview.canConfirm || loaded != query || !error.isEmpty)
            }
        }.padding(18).frame(width: 480, height: min(520, (NSScreen.main?.visibleFrame.height ?? 700) - 100))
            .eventActionSurface().task(id: query) { await refresh(query) }
    }
}
