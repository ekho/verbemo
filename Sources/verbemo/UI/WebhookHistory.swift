import SwiftUI

struct WebhookHistory: View {
    private let queue = WebhookQueue.shared
    @State private var rows: [WebhookDelivery] = []
    @State private var filter: WebhookDelivery.State?
    @State private var days = WebhookQueue.shared.retention
    @State private var error = false
    let initial: UUID?
    @State private var archive: Bool
    let close: () -> Void

    init(initial: UUID? = nil, close: @escaping () -> Void) {
        self.initial = initial
        _archive = State(initialValue: initial != nil)
        self.close = close
    }

    private func title(_ state: WebhookDelivery.State) -> String {
        switch state {
        case .waiting: localised("Pending", "Ожидают")
        case .cancelled: localised("Cancelled", "Отменены")
        case .failed: localised("Failed", "Ошибки")
        case .delivered: localised("Delivered", "Доставлены")
        }
    }

    private func change(_ row: WebhookDelivery, cancel: Bool) {
        do { try queue.change(row.id, cancel: cancel); rows = queue.history }
        catch { self.error = true }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Picker(localised("Deliveries", "Отправки"), selection: $archive) {
                Text(localised("Live webhooks", "Новые вебхуки")).tag(false)
                Text(localised("Archive", "Архив")).tag(true)
            }.pickerStyle(.segmented)
            if archive { BackfillHistory(initial: initial) }
            else { live }
            HStack { Spacer(); Button(localised("Close", "Закрыть"), action: close).keyboardShortcut(.cancelAction) }
        }.padding().frame(width: 520, height: 490).eventActionSurface()
    }

    private var live: some View {
        VStack(alignment: .leading) {
            Picker(localised("Status", "Статус"), selection: $filter) {
                Text(localised("All", "Все")).tag(WebhookDelivery.State?.none)
                ForEach([WebhookDelivery.State.waiting, .delivered, .failed, .cancelled], id: \.self) {
                    Text(title($0)).tag(Optional($0))
                }
            }.pickerStyle(.segmented)
            let actions = EventAction.configured
            let visible = rows.filter { filter == nil || $0.state == filter }
            List(visible) { row in
                let action = actions.first { $0.webhook?.id == row.handler }
                VStack(alignment: .leading, spacing: 5) {
                    Text((row.meeting as NSString).lastPathComponent + " → " + (action?.name ?? "—")).bold()
                    Text(row.event + " · " + row.created.formatted())
                        .foregroundStyle(Color(nsColor: JournalStyle.muted))
                    Text((row.running ? localised("Sending", "Отправка") : title(row.state)) + " · " +
                         localised("Attempts", "Попыток") + " \(row.attempts) · " + row.result)
                    if row.state == .waiting && !row.running {
                        Text(action?.enabled == true ? localised("Next", "Далее") + " · " + row.next.formatted() : localised("Paused", "Приостановлено"))
                    }
                    HStack {
                        Button(localised("Send now", "Отправить сейчас")) { change(row, cancel: false) }
                            .disabled(action?.enabled != true)
                        if row.state == .waiting { Button(localised("Cancel", "Отменить")) { change(row, cancel: true) } }
                    }.buttonStyle(.bordered).disabled(row.running)
                }.padding(.vertical, 6).accessibilityElement(children: .contain)
                    .listRowBackground(Color(nsColor: JournalStyle.paper))
                    .listRowSeparatorTint(Color(nsColor: JournalStyle.line))
            }.scrollContentBackground(.hidden).overlay { if visible.isEmpty { Text(localised("No deliveries", "Нет отправок")) } }
            if error { Text(localised("Could not save changes", "Не удалось сохранить изменения")) }
            HStack {
                Stepper(localised("Keep history for \(days) days", "Хранить историю, дней: \(days)"), value: $days, in: 1...365)
                Button(localised("Apply", "Применить")) {
                    do { try queue.setRetention(days); rows = queue.history }
                    catch { self.error = true }
                }
            }
        }.task {
            while !Task.isCancelled {
                rows = queue.history
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
