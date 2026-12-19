import Foundation

/// One pending confirmation per server generation. Never send paths, URLs,
/// credential references, or ledger keys to the client.
@MainActor final class MCPArchive {
    private struct Ticket {
        let id = UUID()
        let expires = ContinuousClock.now.advanced(by: .seconds(300))
        let action: EventAction
        let period: String
        let repeatSent: Bool
        let excluded: Set<String>
        let events: [BackfillKey]
    }
    private var ticket: Ticket?
    private let wake: (UUID) -> Void

    init(wake: @escaping (UUID) -> Void = { BackfillWorker.shared.wake($0) }) {
        self.wake = wake
    }

    func call(_ name: String, args: MCPArguments, actions: [EventAction], runtime: MCPLibrary.Runtime) async throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        let changed = MCPFailure(.contentChanged)
        let runner = BackfillRunner.shared
        func id(_ key: String) throws -> UUID {
            guard let text = try args.string(key), let value = UUID(uuidString: text) else { throw invalid }
            return value
        }
        let root = runtime.root
        func meetingID(_ path: String) -> String {
            MCPContract.meetingID(root: root, relative: URL(fileURLWithPath: path).lastPathComponent)
        }
        if name == "list_event_backfills" {
            let handler = try args.values["handler_id"] == nil ? nil : id("handler_id")
            let runs = try runner.runs().filter { handler == nil || $0.actionID == handler }.sorted { $0.started > $1.started }
            let items = runs.map { run in
                MCPJSON.object(["run_id": .string(run.id.uuidString), "handler_id": .string(run.actionID.uuidString),
                    "active": .bool(run.active), "cancelled": .bool(run.cancelled),
                    "pauses": .array(run.pauses.map { .string($0.rawValue) }),
                    "started": .string(ISO8601DateFormatter().string(from: run.started)),
                    "counts": .object(Dictionary(grouping: run.items, by: { $0.state.rawValue }).mapValues { .int($0.count) })])
            }
            return .object(["items": .array(items)])
        }
        if name == "get_event_backfill" || name == "change_event_backfill" {
            let run = try runner.read(id("run_id"))
            if name == "get_event_backfill" {
                let offset = try args.integer("offset") ?? 0
                let limit = try args.integer("limit", range: 1...100) ?? 20
                let items = run.items.dropFirst(offset).prefix(limit).map { item in
                    MCPJSON.object(["delivery_id": .string(item.deliveryID.uuidString), "event": .string(item.key.event),
                        "meeting_id": .string(meetingID(item.key.meeting)), "attempts": .int(item.attempts),
                        "state": .string(item.state.rawValue),
                        "reason": .optional(item.reason.map { ["expired", "unsubscribed", "unavailable", "delivered", "authorization", "retry stopped", "Configuration", "timed out", "Launch failed"].contains($0) ? $0 : "other" }),
                        "retry_candidate": .bool(!run.cancelled && [.failed, .unknown].contains(item.state))])
                }
                return .object(["items": .array(items), "total": .int(run.items.count)])
            }
            let command: BackfillCommand
            guard !run.cancelled else { throw changed }
            switch try args.string("operation") {
            case "pause" where run.active: command = .pause
            case "cancel" where run.active: command = .cancel
            case "resume" where run.active: command = .resume
            case "retry_failed" where run.items.contains(where: { $0.state == .failed }): command = .retryFailed
            case "retry":
                let delivery = try id("delivery_id")
                guard run.items.contains(where: { $0.deliveryID == delivery && [.failed, .unknown].contains($0.state) }) else { throw invalid }
                command = .retry(delivery)
            case "redirect" where run.active && run.pauses.contains(.recipient):
                guard let action = actions.first(where: { $0.id == run.actionID && $0.enabled }),
                      !run.items.contains(where: { $0.state == .sending }) else { throw changed }
                command = .redirect(action)
            default: throw invalid
            }
            guard args.values["confirm"] == .bool(true) else { throw invalid }
            let updated = try runner.transition(run.id, command)
            if args.values["operation"]?.string?.hasPrefix("retry") == true && !updated.active { throw changed }
            wake(run.id)
            return .object(["ok": .bool(true)])
        }

        let pending: Ticket?
        if name == "start_event_backfill" {
            guard args.values["confirm"] == .bool(true) else { throw invalid }
            let key = try id("preview_id")
            guard let saved = ticket, saved.id == key, saved.expires > .now else { throw changed }
            ticket = nil
            pending = saved
        } else { pending = nil }
        let handler = try pending?.action.id ?? id("handler_id")
        guard let action = actions.first(where: { $0.id == handler && $0.enabled }),
              pending == nil || pending?.action == action,
              try !runner.runs().contains(where: { $0.actionID == handler && $0.active }) else { throw changed }
        let period = try pending?.period ?? args.string("period") ?? "week"
        let range: BackfillPeriod
        switch period {
        case "day": range = .day
        case "week": range = .week
        case "month": range = .month
        case "quarter": range = .quarter
        case "all": range = .all
        default:
            guard let date = MCPContract.date(period) else { throw invalid }
            range = .since(date)
        }
        if let value = args.values["repeat_sent"], value.bool == nil { throw invalid }
        let again = pending?.repeatSent ?? args.values["repeat_sent"]?.bool ?? false
        let excluded = try pending?.excluded ?? Set(args.strings("exclude_meeting_ids") ?? [])
        let ledger = BackfillLedger.shared
        let preview = try await Task.detached {
            let rows = try BackfillOffer.inventory(root, action: action, historyUnknown: true).filter {
                let relative = URL(fileURLWithPath: $0.id).lastPathComponent
                return !runtime.pendingDeletion(relative) && runtime.recording[relative] == nil
            }
            let skip = rows.filter { excluded.contains(MCPContract.meetingID(root: root, relative: URL(fileURLWithPath: $0.id).lastPathComponent)) }
            guard skip.count == excluded.count else { throw MCPFailure(.invalidParams) }
            return try BackfillSelection.preview(action: action, meetings: rows, period: range,
                repeatSent: again, excludedIDs: Set(skip.map(\.id)), now: Date(), contains: ledger.contains)
        }.value
        try runtime.check()
        try Task.checkCancellation()
        guard EventAction.configured.contains(action) else { throw changed }
        if let pending {
            guard MCPActions.permitted, pending.events == preview.events, pending.expires > .now else { throw changed }
            let run = try runner.start(action: action, preview: preview, repeatSent: again, period: period)
            wake(run)
            return .object(["run_id": .string(run.uuidString)])
        }
        let next = Ticket(action: action, period: period, repeatSent: again, excluded: excluded, events: preview.events)
        let offset = try args.integer("offset") ?? 0
        let limit = try args.integer("limit", range: 1...100) ?? 20
        let search = try args.string("title_contains") ?? ""
        let visible = preview.eligible.filter {
            !excluded.contains(meetingID($0.id)) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }
        let items = visible.dropFirst(offset).prefix(limit).map {
            MCPJSON.object(["meeting_id": .string(meetingID($0.id)), "title": .string($0.title)])
        }
        ticket = preview.events.isEmpty ? nil : next
        return .object(["preview_id": .optional(ticket?.id.uuidString), "handler": MCPActions.project(action),
            "period": .string(period), "repeat_sent": .bool(again), "items": .array(items),
            "meetings": .int(preview.meetingCount), "events": .int(preview.events.count),
            "found": .int(preview.found), "unavailable": .int(preview.unavailable),
            "missing_date": .int(preview.missingDate), "matching": .int(visible.count),
            "recipient_label": .string(action.name + " · " + action.id.uuidString.lowercased()),
            "already_sent": .int(preview.sent), "history_unknown": .bool(preview.historyUnknown)])
    }
}
