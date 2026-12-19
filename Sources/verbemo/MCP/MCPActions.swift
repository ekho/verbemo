import Foundation

enum MCPActions {
    static let path = ["mcp", "allow_event_changes"]
    static var permitted: Bool {
        guard case .parsed(let json) = Config.file(),
              let flag = (json["mcp"] as? [String: Any])?["allow_event_changes"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
        return flag.boolValue
    }

    struct Command {
        let name: String
        let description: String
        let required: [String]
        let optional: [String]
        var writes: Bool { !name.hasPrefix("list_") && name != "preview_event_backfill" && name != "get_event_backfill" }
        var keys: Set<String> { Set(required + optional) }
    }
    static let fields = ["name", "events", "enabled", "script", "url", "auth", "field", "secret", "sections", "backfill_rate"]
    static let commands = [
        Command(name: "preview_event_backfill", description: "Preview existing recordings for an enabled handler. Period day, week (default), month, quarter, all or ISO timestamp. No data sent. Review counts and destination with user.", required: ["handler_id"], optional: ["period", "repeat_sent", "exclude_meeting_ids", "offset", "limit"]),
        Command(name: "start_event_backfill", description: "Only after explicit user approval of preview, pass its single-use preview_id and confirm=true within five minutes.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "list_event_backfills", description: "List archive runs and counts by state.", required: [], optional: ["handler_id"]),
        Command(name: "get_event_backfill", description: "List deliveries in an archive run.", required: ["run_id"], optional: ["limit", "offset"]),
        Command(name: "change_event_backfill", description: "Explicitly confirm pause, resume, cancel, retry_failed, retry (delivery_id) or redirect (remaining events to changed recipient).", required: ["run_id", "operation", "confirm"], optional: ["delivery_id"]),
        Command(name: "list_event_actions", description: "List scripts and webhooks without credentials. URLs are hidden.", required: [], optional: []),
        Command(name: "update_event_settings", description: "Set exactly one of timeout_seconds (1–600) or retention_days (1–365, expires old deliveries immediately).", required: [], optional: ["timeout_seconds", "retention_days"]),
        Command(name: "create_event_action", description: "Create script (absolute script path) or webhook (url, auth none/header/basic, field header or username, write-only secret, sections). Disabled by default.", required: ["kind", "name", "events"], optional: ["enabled"] + fields.dropFirst(3)),
        Command(name: "update_event_action", description: "Patch a handler. Omit secret to keep it on unchanged destination and auth. Supply secret to rotate.", required: ["handler_id"], optional: fields),
        Command(name: "delete_event_action", description: "Delete a handler and its credential.", required: ["handler_id"], optional: []),
        Command(name: "test_webhook", description: "POST synthetic data to a saved webhook. Returns status only.", required: ["handler_id"], optional: []),
        Command(name: "list_webhook_deliveries", description: "List delivery history, newest first.", required: [], optional: ["handler_id", "state", "limit", "offset"]),
        Command(name: "change_webhook_delivery", description: "Use operation cancel, send_now, retry or replay.", required: ["delivery_id", "operation"], optional: [])
    ]
    static let sections = ["metadata", "details", "calendar", "participants", "transcript", "speakers", "summary"]
    static func selected(_ hook: Webhook) -> [String] {
        zip(sections, [hook.metadata, hook.details == true, hook.calendar == true, hook.participants == true,
                       hook.transcript, hook.speakers, hook.summary]).compactMap { $1 ? $0 : nil }
    }
    static func project(_ action: EventAction) -> MCPJSON {
        var item: [String: MCPJSON] = ["handler_id": .string(action.id.uuidString), "name": .string(action.name),
            "backfill_rate": .int(action.backfillRate), "enabled": .bool(action.enabled), "events": .array(action.events.map(MCPJSON.string)),
            "kind": .string(action.webhook == nil ? "script" : "webhook")]
        if let hook = action.webhook {
            item["auth"] = .string(hook.auth)
            item["field"] = .string(hook.field)
            item["secret_configured"] = .bool(hook.credential != nil)
            item["sections"] = .array(selected(hook).map(MCPJSON.string))
        } else { item["script"] = .string(action.script) }
        return .object(item)
    }

    static func patch(_ args: MCPArguments, previous: EventAction?,
                      store: (String) throws -> UUID = WebhookSecrets.store) throws -> EventAction {
        let invalid = MCPFailure(.invalidParams)
        var action = previous ?? EventAction(name: "", script: "", events: [], enabled: false)
        if let rate = try args.integer("backfill_rate", range: 0...10) {
            guard [0, 1, 5, 10].contains(rate) else { throw invalid }
            action.backfillRate = rate
        }
        if let name = try args.string("name") { action.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let events = try args.strings("events") { action.events = events }
        if let value = args.values["enabled"] {
            guard let enabled = value.bool else { throw invalid }
            action.enabled = enabled
        }
        guard !action.name.isEmpty, !action.events.isEmpty,
              action.events.allSatisfy({ MeetingEvent(rawValue: $0) != nil }),
              Set(action.events).count == action.events.count else { throw invalid }
        let kind = try args.choice("kind", ["script", "webhook"], default: action.webhook == nil ? "script" : "webhook")
        if kind == "script" {
            try args.validateKeys(["kind", "handler_id", "name", "events", "enabled", "script", "backfill_rate"])
            if let script = try args.string("script") { action.script = script }
            guard action.script.hasPrefix("/"), !action.script.utf8.contains(0) else { throw invalid }
            return action
        }
        guard args.values["script"] == nil else { throw invalid }
        var hook = action.webhook ?? Webhook()
        if let url = try args.string("url") { hook.url = url }
        if let auth = try args.string("auth") { hook.auth = auth }
        if let field = try args.string("field") { hook.field = field }
        if let keys = try args.strings("sections") {
            guard !keys.isEmpty, Set(keys).isSubset(of: sections) else { throw invalid }
            hook.metadata = keys.contains("metadata")
            hook.details = keys.contains("details")
            hook.calendar = keys.contains("calendar")
            hook.participants = keys.contains("participants")
            hook.transcript = keys.contains("transcript")
            hook.speakers = keys.contains("speakers")
            hook.summary = keys.contains("summary")
        }
        guard hook.endpoint != nil, hook.validAuth else { throw invalid }
        let secret = try args.string("secret")
        if hook.auth == "none" {
            guard secret == nil else { throw invalid }
            hook.credential = nil
        } else if let secret {
            guard (try? hook.authorization(secret)) != nil else { throw invalid }
            hook.credential = try store(secret)
        } else {
            // Compare exact bytes, including path and query, before reusing a credential.
            guard let old = previous?.webhook, old.credential != nil,
                  old.url.utf8.elementsEqual(hook.url.utf8), old.auth == hook.auth,
                  old.field.utf8.elementsEqual(hook.field.utf8) else { throw invalid }
        }
        action.webhook = hook
        return action
    }

    @MainActor static func call(_ command: Command, _ args: MCPArguments, archive: MCPArchive? = nil, runtime: MCPLibrary.Runtime? = nil) async throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        guard !command.writes || permitted else { throw MCPFailure(.permissionDenied) }
        try Task.checkCancellation()
        try args.validateKeys(command.keys)
        guard command.required.allSatisfy({ args.values[$0] != nil }) else { throw invalid }
        func id(_ key: String) throws -> UUID {
            guard let text = try args.string(key), let value = UUID(uuidString: text) else { throw invalid }
            return value
        }
        let handler = try args.values["handler_id"] == nil ? nil : id("handler_id")
        if command.name == "update_event_settings" {
            guard args.values.count == 1 else { throw invalid }
            if let seconds = try args.integer("timeout_seconds", range: 1...600) {
                guard Config.update(path: Config.Key.eventActionTimeout.path, value: seconds) else { throw MCPFailure(.dataUnreadable) }
            } else if let days = try args.integer("retention_days", range: 1...365) {
                try WebhookQueue.shared.setRetention(days)
            }
            return .object(["ok": .bool(true)])
        }
        if command.name == "list_webhook_deliveries" {
            let state = try args.choice("state", ["waiting", "delivered", "failed", "cancelled"])
            let offset = try args.integer("offset") ?? 0
            let limit = try args.integer("limit", range: 1...100) ?? 20
            let rows = WebhookQueue.shared.history.filter {
                (handler == nil || $0.handler == handler) && (state == nil || $0.state.rawValue == state)
            }
            let items = rows.dropFirst(offset).prefix(limit).map { row in
                MCPJSON.object(["delivery_id": .string(row.id.uuidString), "handler_id": .string(row.handler.uuidString),
                    "event": .string(row.event), "state": .string(row.state.rawValue), "running": .bool(row.running),
                    "attempts": .int(row.attempts), "created": .string(ISO8601DateFormatter().string(from: row.created)),
                    "next_attempt": row.state == .waiting && !row.running ? .string(ISO8601DateFormatter().string(from: row.next)) : .null,
                    "result": .string(row.result)])
            }
            return .object(["items": .array(items), "total": .int(rows.count)])
        }
        if command.name == "change_webhook_delivery" {
            guard let operation = try args.string("operation") else { throw invalid }
            try WebhookQueue.shared.change(id("delivery_id"), cancel: operation == "cancel", operation: operation)
            return .object(["ok": .bool(true)])
        }
        guard case .parsed(let json) = Config.file() else { throw MCPFailure(.dataUnreadable) }
        if let raw = Config.value(.eventActions, in: json), EventAction.decode(raw) == nil { throw MCPFailure(.dataUnreadable) }
        var actions = EventAction.configured
        guard Set(actions.map(\.id)).count == actions.count else { throw MCPFailure(.dataUnreadable) }
        if command.name.contains("event_backfill") {
            guard let archive, let runtime else { throw MCPFailure(.dataUnreadable) }
            return try await archive.call(command.name, args: args, actions: actions, runtime: runtime)
        }
        if command.name == "list_event_actions" {
            return .object(["items": .array(actions.map(project)), "allow_event_changes": .bool(permitted),
                            "timeout_seconds": .int(EventAction.timeout(Config.value(.eventActionTimeout, in: json)) ?? 5),
                            "retention_days": .int(WebhookQueue.shared.retention)])
        }
        let index = actions.firstIndex { $0.id == handler }
        if handler != nil && index == nil { throw invalid }
        let previous = index.map { actions[$0] }
        if command.name == "test_webhook" {
            guard let hook = previous?.webhook, let event = previous?.events.first else { throw invalid }
            let dir = FileManager.default.temporaryDirectory
            let body = try hook.snapshot(event, UUID(), UUID(), Date(), dir, dir, test: true)
            let (code, _) = try await hook.post(body)
            return .object(["status": .int(code)])
        }
        let old = previous?.webhook?.credential
        var replacement: EventAction?
        if command.name == "delete_event_action", let index { actions.remove(at: index) }
        else {
            let draft = try patch(args, previous: previous)
            replacement = draft
            if let index { actions[index] = draft } else { actions.append(draft) }
        }
        let fresh = replacement?.webhook?.credential
        guard EventAction.save(actions) else {
            if fresh != old { WebhookSecrets.remove(fresh) }
            throw MCPFailure(.dataUnreadable)
        }
        if old != fresh && !actions.contains(where: { $0.webhook?.credential == old }) { WebhookSecrets.remove(old) }
        if let replacement, previous?.enabled == false, replacement.enabled,
           let runs = try? BackfillRunner.shared.runs() {
            for run in runs where run.actionID == replacement.id && run.active {
                BackfillWorker.shared.wake(run.id)
            }
        }
        return replacement.map(project) ?? .object(["ok": .bool(true)])
    }
}
