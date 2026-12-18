import SwiftUI

extension BackfillRun {
    var needsRefresh: Bool { (active && !paused) || items.contains { $0.state == .sending } }
    var visiblePauses: Set<BackfillPause> { active && !cancelled ? pauses : [] }
}

struct BackfillSummary {
    private var counts: [BackfillState: Int] = [:]
    init(_ run: BackfillRun) {
        for item in run.items { counts[item.state, default: 0] += 1 }
    }
    var success: Int { counts[.success, default: 0] }
    var unknown: Int { counts[.unknown, default: 0] }
    var cancelled: Int { counts[.cancelled, default: 0] }
    var failed: Int { counts[.failed, default: 0] }
    var remaining: Int { counts[.pending, default: 0] + counts[.sending, default: 0] }
    var text: String {
        let skipped = counts[.skipped, default: 0]
        return localised("Sent \(success) · Failed \(failed) · Remaining \(remaining)\nSkipped \(skipped) · Cancelled \(cancelled) · Unknown \(unknown)",
                         "Отправлено \(success) · Ошибок \(failed) · Осталось \(remaining)\nПропущено \(skipped) · Отменено \(cancelled) · Результат неизвестен \(unknown)")
    }
}

// Only bookkeeping lives on the main actor. Overlapping wakes coalesce, even
// when a resume arrives between the final manifest read and worker exit.
@MainActor
final class BackfillWorker {
    static let shared = BackfillWorker()
    private var workers = Set<UUID>()
    private var queued = Set<UUID>()
    private var ready = false

    func start() {
        Task {
            do {
                let runs = try await Task.detached {
                    let runner = BackfillRunner.shared
                    try runner.recover()
                    return try runner.runs().filter { $0.active || $0.completionHandled != true }.map(\.id)
                }.value
                ready = true
                let pending = queued.union(runs)
                queued.removeAll()
                for id in pending { wake(id) }
            } catch { NSLog("Archive recovery failed: %@", error.localizedDescription) }
        }
    }

    func wake(_ id: UUID) {
        guard ready, workers.insert(id).inserted else { queued.insert(id); return }
        Task {
            repeat {
                queued.remove(id)
                do { try await Self.process(id) }
                catch { NSLog("Archive delivery stopped: %@", error.localizedDescription) }
            } while queued.contains(id)
            workers.remove(id)
        }
    }

    nonisolated private static func process(_ id: UUID) async throws {
        let runner = BackfillRunner.shared
        while !Task.isCancelled {
            var run = try runner.read(id)
            guard run.active else {
                let foreground = await MainActor.run { NSApp.isActive }
                if try runner.claimNotification(id, foreground: foreground) {
                    notifyUser(title: localised("Archive", "Архив") + " · " + run.name,
                               body: BackfillSummary(run).text, replacing: id.uuidString)
                }
                return
            }
            let matches = EventAction.configured.filter { $0.id == run.actionID }
            guard matches.count == 1, let action = matches.first else { return }
            if run.pauses.contains(.disabled), action.enabled { run = try runner.transition(id, .enable) }
            guard !run.paused else { return }
            if let delay = run.nextAt?.timeIntervalSinceNow, delay > 0 {
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            let sent = run.webhook
                ? try await WebhookQueue.shared.step(id, action: action, runner: runner)
                : try await BackfillScript.step(id, action: action, runner: runner)
            if !sent { try await Task.sleep(for: .seconds(1)) }
        }
    }
}

struct BackfillHistory: View {
    let initial: UUID?
    @State private var choices: [BackfillRun] = []
    @State private var selected: UUID?
    @State private var current: BackfillRun?
    @State private var warning: BackfillCommand?
    @State private var error: String?
    @State private var revision = 0

    private func change(_ run: BackfillRun, _ command: BackfillCommand) {
        Task {
            do {
                let changed = try await Task.detached { try BackfillRunner.shared.transition(run.id, command) }.value
                error = nil
                switch command {
                case .retry, .retryFailed:
                    if !changed.active { error = localised("Finish the other run first.", "Сначала завершите другую отправку.") }
                default: break
                }
                BackfillWorker.shared.wake(run.id)
                revision += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private func retry(_ run: BackfillRun, _ command: BackfillCommand) {
        if run.webhook { change(run, command) } else { warning = command }
    }

    private func reason(_ value: String?) -> String {
        switch value {
        case "expired": localised("Retry window expired", "Истекло время повторов")
        case "unsubscribed": localised("Event no longer selected", "Событие больше не выбрано")
        case "unavailable": localised("Data unavailable", "Данные недоступны")
        case "delivered": localised("Already sent", "Уже отправлено")
        case "authorization": localised("Authorization failed", "Ошибка доступа")
        case "retry stopped": localised("Retries stopped", "Повторы остановлены")
        case "Configuration": localised("Configuration error", "Ошибка настройки")
        case "timed out": localised("Timed out", "Превышено время ожидания")
        case "Launch failed": localised("Launch failed", "Не удалось запустить")
        default: value ?? ""
        }
    }

    private func status(_ item: BackfillItem) -> String {
        switch item.state {
        case .pending: localised("Pending", "Ожидает")
        case .sending: localised("Sending", "Отправка")
        case .success: localised("Sent", "Отправлено")
        case .failed: localised("Failed", "Ошибка")
        case .unknown: localised("Result unknown", "Результат неизвестен")
        case .cancelled: localised("Cancelled", "Отменено")
        case .skipped: localised("Skipped", "Пропущено")
        }
    }

    private func pause(_ reason: BackfillPause) -> String {
        switch reason {
        case .authorization: localised("Check credentials before resuming", "Проверьте доступ перед продолжением")
        case .review: localised("Check permissions and selected data before resuming", "Проверьте разрешения и состав данных перед продолжением")
        case .disabled: localised("Action disabled", "Действие выключено")
        case .manual: localised("Paused", "Приостановлено")
        case .recipient: localised("Confirm recipient in action settings", "Подтвердите получателя в настройках действия")
        }
    }

    @ViewBuilder private func details(_ run: BackfillRun) -> some View {
        let summary = BackfillSummary(run)
        Text(summary.text)
        ProgressView(value: Double(run.items.count - summary.remaining), total: Double(max(1, run.items.count)))
            .accessibilityLabel(localised("Progress", "Выполнено"))
        ForEach(run.visiblePauses.sorted { $0.rawValue < $1.rawValue }, id: \.self) { Text(pause($0)) }
        HStack {
            if run.active && !run.cancelled {
                if !run.paused {
                    Button(localised("Pause", "Пауза")) { change(run, .pause) }
                } else if run.pauses.isDisjoint(with: [.disabled, .recipient]) {
                    Button(localised("Resume", "Продолжить")) { change(run, .resume) }
                }
                Button(localised("Cancel delivery", "Отменить отправку")) { change(run, .cancel) }
            } else if !run.cancelled && summary.failed > 0 {
                Button(localised("Retry failed", "Повторить неудачные")) { retry(run, .retryFailed) }
            }
        }
        List(run.items, id: \.deliveryID) { item in
            let name = (item.key.meeting as NSString).lastPathComponent + " · " + item.key.event
            VStack(alignment: .leading) {
                Text(name).bold()
                Text(status(item) + " " + reason(item.reason))
                if !run.cancelled && [.failed, .unknown].contains(item.state) {
                    Button(localised("Retry", "Повторить")) { retry(run, .retry(item.deliveryID)) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(localised("Retry ", "Повторить ") + name)
                }
            }.padding(.vertical, 4).listRowBackground(Color(nsColor: JournalStyle.paper))
        }.scrollContentBackground(.hidden)
            .alert(localised("Retry script?", "Повторить запуск скрипта?"),
                   isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } }),
                   presenting: warning) { command in
                Button(localised("Cancel", "Отмена"), role: .cancel) {}
                Button(localised("Retry", "Повторить")) { change(run, command) }
            } message: { _ in
                Text(localised("Files may have changed. Repeating the script can duplicate its effects.",
                               "Файлы могли измениться. Скрипт может повторить уже выполненные действия."))
            }
    }

    var body: some View {
        VStack(alignment: .leading) {
            if let error { Text(error) }
            if choices.isEmpty { Text(localised("No deliveries", "Нет отправок")); Spacer() }
            else {
                Picker(localised("Run", "Запуск"), selection: $selected) {
                    ForEach(choices) { run in
                        Text(run.name + " · " + run.period + " · " + run.started.formatted()).tag(Optional(run.id))
                    }
                }
                if let current, current.id == selected { details(current) }
                else { Spacer() }
            }
        }.task {
            do {
                choices = try await Task.detached { try BackfillRunner.shared.runs() }.value
                selected = choices.first(where: { $0.id == initial })?.id ?? choices.first?.id
            } catch { self.error = error.localizedDescription }
        }.task(id: [selected?.uuidString ?? "", String(revision)]) {
            guard let id = selected else { return }
            do {
                while !Task.isCancelled {
                    let run = try await Task.detached { try BackfillRunner.shared.read(id) }.value
                    try Task.checkCancellation()
                    current = run
                    guard run.needsRefresh else { return }
                    try await Task.sleep(for: .seconds(1))
                }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
