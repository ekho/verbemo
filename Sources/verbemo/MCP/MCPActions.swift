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
        var writes: Bool { !MCPStatus.names.contains(name) && !["describe_settings", "validate_settings", "preview_batch_deletion", "preview_deletion", "preview_processing", "read_live_transcript", "get_import", "get_playback", "get_job_history", "get_app_info", "get_ktalk_status", "get_cleanup_report", "preview_merge", "preview_cleanup", "search_calendar_events", "suggest_user_emails"].contains(name) && !name.hasPrefix("list_") && name != "preview_event_backfill" && name != "get_event_backfill" }
        var keys: Set<String> { Set(required + optional) }
    }
    static let fields = ["name", "events", "enabled", "script", "url", "auth", "field", "secret", "sections", "backfill_rate"]
    static let commands = [
        Command(name: "request_meeting_action", description: "Ask locally to open folder, open_transcript, copy_transcript or copy_summary for the currently selected meeting. Format text or markdown.", required: ["meeting_id", "operation", "confirm"], optional: ["format"]),

        Command(name: "list_library_view", description: "Return meeting IDs selected by the native view filters all, processing or attention, without changing the open view.", required: ["view"], optional: ["offset", "limit"]),
        Command(name: "get_playback", description: "Inspect the open player for a meeting, including position, speed and volume.", required: ["meeting_id"], optional: []),

        Command(name: "request_setting_edit", description: "Open the native editor for a schema key. recordings_dir uses the local picker. No supplied path, endpoint, credential or permission is accepted.", required: ["key", "confirm"], optional: []),

        Command(name: "list_job_history", description: "List durable native jobs and MCP dispatch receipts for this library, most recently updated first.", required: [], optional: ["offset", "limit"]),
        Command(name: "get_job_history", description: "Read a receipt by job_id or the UUID sent as idempotency_key. A returned command may have queued separate native work.", required: ["job_id"], optional: []),

        Command(name: "preview_batch_deletion", description: "Review 1–100 distinct idle meeting IDs. Before deletion handlers may transmit data. Pass the approved preview to delete_meetings.", required: ["meeting_ids"], optional: []),

        Command(name: "check_provider", description: "Check a supplied key at the official API for openai, anthropic, assemblyai or elevenlabs. Sends the key over HTTPS without saving it.", required: ["provider", "secret", "confirm"], optional: []),

        Command(name: "list_calendars", description: "List calendars after local permission is granted.", required: [], optional: []),
        Command(name: "search_calendar_events", description: "Find calendar events on an ISO date with time zone. Use returned selection_id to link a meeting.", required: ["date"], optional: ["query"]),
        Command(name: "suggest_user_emails", description: "Get my addresses from authorized calendars.", required: [], optional: []),
        Command(name: "set_meeting_event", description: "Link an idle meeting to selection_id from the latest search, or unlink with operation unlink.", required: ["operation", "meeting_id", "revision", "confirm"], optional: ["selection_id"]),
        Command(name: "get_ktalk_status", description: "Check KTalk integration without exposing diagnostic ports or tokens.", required: [], optional: []),
        Command(name: "request_ktalk_setup", description: "Open KTalk direct audio setup with local confirmation.", required: ["confirm"], optional: []),
        Command(name: "preview_merge", description: "Inspect two or more idle recordings. Originals are preserved.", required: ["meeting_ids"], optional: []),
        Command(name: "merge_recordings", description: "Merge only the reviewed recordings after user confirmation.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "preview_cleanup", description: "Review eligible meetings for the currently configured cleanup policy.", required: [], optional: []),
        Command(name: "apply_cleanup", description: "Run the reviewed cleanup selection after explicit permission.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "get_cleanup_report", description: "Check cleanup and report availability. Full paths remain in the local UI.", required: [], optional: []),
        Command(name: "list_processing_operations", description: "List cancellable runtime operations with execution IDs.", required: [], optional: []),
        Command(name: "cancel_job", description: "Cancel an execution by operation_id from list_processing_operations.", required: ["operation_id", "confirm"], optional: []),

        Command(name: "download_model", description: "Start downloading a model from list_models after confirmation.", required: ["model_id", "confirm"], optional: []),
        Command(name: "cancel_model_download", description: "Cancel a model download.", required: ["model_id", "confirm"], optional: []),
        Command(name: "delete_model", description: "Request deletion of an unused model. May require local approval and change transcription preferences.", required: ["model_id", "confirm"], optional: []),
        Command(name: "assign_speaker", description: "Set a speaker name or participant_id on the current version. Omit both to unlink.", required: ["meeting_id", "revision", "version_id", "speaker_id", "confirm"], optional: ["name", "participant_id"]),

        Command(name: "get_app_info", description: "Get version and project, support and license links.", required: [], optional: []),
        Command(name: "check_for_updates", description: "Open the native update check with user approval.", required: ["confirm"], optional: []),
        Command(name: "request_local_action", description: "Request setup, finish_setup (local approval, settings and recording), audio_test, microphone, login_items, config_folder, mcp, storage, recording_folder or quit. Quit requires local approval while idle.", required: ["operation", "confirm"], optional: []),
        Command(name: "control_playback", description: "Control the selected meeting: play, play_from, seek, pause, stop, speed or volume. Use start_ms for play_from or seek, value string for speed or volume 0 to 1.", required: ["meeting_id", "operation"], optional: ["start_ms", "value"]),

        Command(name: "read_live_transcript", description: "Read a page of provisional speech for the active meeting. Pass next_cursor to continue. On gap, replace cached rows with the new page.", required: ["meeting_id"], optional: ["offset", "limit", "cursor"]),
        Command(name: "preview_import", description: "Ask the local user to select media files. Only selected names are disclosed. Processing may use cloud providers.", required: [], optional: []),
        Command(name: "start_import", description: "Import the locally selected files only after explicit user approval.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "get_import", description: "Read the last import result for this session.", required: ["job_id"], optional: []),
        Command(name: "cancel_import", description: "Cancel the active import started via MCP.", required: ["job_id", "confirm"], optional: []),

        Command(name: "describe_settings", description: "List supported setting keys, value kinds, choices and restart requirements.", required: [], optional: []),
        Command(name: "validate_settings", description: "Validate a setting without writing. Pass a string, comma-separated list or true/false as text.", required: ["key", "value"], optional: []),
        Command(name: "update_settings", description: "Apply one validated setting after user confirmation. Never changes MCP access or secret paths.", required: ["key", "value", "confirm"], optional: ["settings_revision"]),
        Command(name: "set_provider_secret", description: "Set or rotate a write-only provider key. Provider: openai, anthropic, assemblyai, elevenlabs or openai-compatible (separate slot).", required: ["provider", "secret", "confirm"], optional: []),
        Command(name: "list_models", description: "List available model files and their installed state.", required: [], optional: []),
        Command(name: "preview_deletion", description: "Review an idle meeting before moving it to trash. A before-delete hook may send data.", required: ["meeting_id", "revision"], optional: []),
        Command(name: "delete_meetings", description: "Schedule the selected meeting or batch after approval. Use the returned deletion_id to undo the whole selection.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "undo_deletion", description: "Cancel a scheduled deletion within the undo window.", required: ["deletion_id"], optional: []),
        Command(name: "preview_processing", description: "Preview finish, summary, retranscribe or fragment (start_ms, end_ms) before processing. Optional one-time engine for retranscribe. Review possible cloud uploads.", required: ["meeting_id", "revision", "operation"], optional: ["start_ms", "end_ms", "engine"]),

        Command(name: "open_app_view", description: "Open a local page: allMeetings, live, calendar, ktalk, processing, attention, general, recording, eventActions, transcription, summary, storage, mcp or about.", required: ["view"], optional: ["meeting_id"]),
        Command(name: "start_calendar_recording", description: "Start a manual recording for the selected event. Also requires calendar access.", required: ["selection_id", "confirm"], optional: ["title"]),
        Command(name: "start_recording", description: "Start manual recording after explicit consent.", required: ["confirm"], optional: ["title"]),
        Command(name: "change_recording", description: "Pause, resume, rename or stop the active meeting by ID.", required: ["meeting_id", "operation", "confirm"], optional: ["title"]),
        Command(name: "rename_meeting", description: "Rename an idle meeting using the revision from get_meeting.", required: ["meeting_id", "revision", "title", "confirm"], optional: []),
        Command(name: "set_summary_instruction", description: "Set meeting summary instructions using the current revision.", required: ["meeting_id", "revision", "instruction", "confirm"], optional: []),
        Command(name: "start_processing", description: "Use preview_processing first. Run the exact previewed operation. Requires consent for possible cloud upload.", required: ["preview_id", "operation", "confirm"], optional: []),

        Command(name: "get_capabilities", description: "List available tools, platform and current handler write access.", required: [], optional: []),
        Command(name: "get_app_status", description: "Inspect setup, microphone permission, recording and processing activity. Does not request permission.", required: [], optional: []),
        Command(name: "get_recording_status", description: "Inspect setup, microphone permission, recording and processing activity. Does not request permission.", required: [], optional: []),
        Command(name: "list_jobs", description: "List current processing stages, ordered by meeting and stage. IDs identify a stage, not a historical execution.", required: [], optional: ["offset", "limit"]),
        Command(name: "get_job", description: "Read a current meeting stage by job_id. A disappeared stage returns content_changed.", required: ["job_id"], optional: []),

        Command(name: "preview_event_backfill", description: "title_contains filters displayed rows only, never the send selection. Preview existing recordings for an enabled handler. Period day, week (default), month, quarter, all or ISO timestamp. No data sent. Review counts and destination with user.", required: ["handler_id"], optional: ["period", "repeat_sent", "title_contains", "exclude_meeting_ids", "offset", "limit"]),
        Command(name: "start_event_backfill", description: "Only after explicit user approval of preview, pass its single-use preview_id and confirm=true within five minutes.", required: ["preview_id", "confirm"], optional: []),
        Command(name: "list_event_backfills", description: "List archive runs and counts by state.", required: [], optional: ["handler_id"]),
        Command(name: "get_event_backfill", description: "List deliveries in an archive run.", required: ["run_id"], optional: ["limit", "offset"]),
        Command(name: "change_event_backfill", description: "Explicitly confirm pause, resume, cancel, retry_failed, retry (delivery_id) or redirect (remaining events to changed recipient).", required: ["run_id", "operation", "confirm"], optional: ["delivery_id"]),
        Command(name: "list_event_actions", description: "List scripts and webhooks without credentials. URLs are hidden.", required: [], optional: []),
        Command(name: "update_event_settings", description: "Set exactly one of timeout_seconds (1–600) or retention_days (1–365, expires old deliveries immediately).", required: [], optional: ["timeout_seconds", "retention_days"]),
        Command(name: "create_event_action", description: "Create script (absolute script path) or webhook (url, auth none/header/basic, field header or username, write-only secret, sections). Disabled by default.", required: ["kind", "name", "events"], optional: ["enabled"] + fields.dropFirst(3)),
        Command(name: "update_event_action", description: "Patch a handler. Omit secret to keep it on unchanged destination and auth. Supply secret to rotate.", required: ["handler_id"], optional: fields),
        Command(name: "delete_event_action", description: "Delete a handler and its credential.", required: ["handler_id"], optional: []),
        Command(name: "test_webhook_draft", description: "POST synthetic data to an unsaved webhook. Uses only supplied credentials, never stores them. Returns status only.", required: ["url"], optional: ["auth", "field", "secret", "sections", "events"]),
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

    @MainActor static func call(_ command: Command, _ args: MCPArguments, archive: MCPArchive? = nil, runtime: MCPLibrary.Runtime? = nil, workspace: MCPWorkspace? = nil) async throws -> MCPJSON {
        guard command.writes, let workspace, let runtime else {
            return try await execute(command, args, archive: archive, runtime: runtime, workspace: workspace)
        }
        let authorized = MCPWorkspace.scopes[command.name].map { workspace.grants.contains($0) } ?? permitted
        guard authorized else { throw MCPFailure(.permissionDenied) }
        try runtime.check()
        var values = args.values
        values.removeValue(forKey: "idempotency_key")
        let clean = MCPArguments(values: values)
        try clean.validateKeys(command.keys)
        guard command.required.allSatisfy({ values[$0] != nil }),
              !command.required.contains("confirm") || values["confirm"] == .bool(true) else { throw MCPFailure(.invalidParams) }
        return try await workspace.journal(runtime.root).run(command.name, args: args) {
            try await execute(command, clean, archive: archive, runtime: runtime, workspace: workspace)
        }
    }

    @MainActor private static func execute(_ command: Command, _ args: MCPArguments, archive: MCPArchive? = nil, runtime: MCPLibrary.Runtime? = nil, workspace: MCPWorkspace? = nil) async throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        if let scope = MCPWorkspace.scopes[command.name] {
            guard let runtime, let workspace, workspace.grants.contains(scope), let perform = workspace.perform else {
                throw MCPFailure(.permissionDenied)
            }
            try args.validateKeys(command.keys)
            guard command.required.allSatisfy({ args.values[$0] != nil }),
                  !command.required.contains("confirm") || args.values["confirm"] == .bool(true) else { throw invalid }
            try runtime.check()
            return try await perform(command.name, args, runtime)
        }
        guard !command.writes || permitted else { throw MCPFailure(.permissionDenied) }
        try Task.checkCancellation()
        try args.validateKeys(command.keys)
        guard command.required.allSatisfy({ args.values[$0] != nil }) else { throw invalid }
        if MCPStatus.names.contains(command.name) {
            guard let runtime else { throw MCPFailure(.dataUnreadable) }
            let result = try MCPStatus.call(command.name, args, runtime, grants: workspace?.grants ?? [])
            if ["get_app_status", "get_recording_status"].contains(command.name), let diagnostics = workspace?.diagnostics {
                var fields = (result.object ?? [:]).merging(diagnostics()) { first, _ in first }
                fields["history_write_failed"] = .bool(workspace?.journal(runtime.root).unavailable == true)
                return .object(fields)
            }
            return result
        }
        func id(_ key: String) throws -> UUID {
            guard let text = try args.string(key), let value = UUID(uuidString: text) else { throw invalid }
            return value
        }
        let handler = try args.values["handler_id"] == nil ? nil : id("handler_id")
        if command.name == "test_webhook_draft" {
            var values = args.values
            values["kind"] = .string("webhook")
            values["name"] = .string("Preview")
            values["events"] = values["events"] ?? .array([.string("meeting.created")])
            let draft = try patch(MCPArguments(values: values), previous: nil, store: { _ in UUID() })
            guard var hook = draft.webhook, let event = draft.events.first else { throw invalid }
            hook.credential = nil
            let dir = FileManager.default.temporaryDirectory
            let body = try hook.snapshot(event, UUID(), UUID(), Date(), dir, dir, test: true)
            guard permitted else { throw MCPFailure(.permissionDenied) }
            let (code, _) = try await hook.post(body, secret: args.string("secret"))
            return .object(["status": .int(code)])
        }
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
