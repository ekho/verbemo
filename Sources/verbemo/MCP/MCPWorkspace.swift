import Foundation

@MainActor final class MCPWorkspace {
    static let scopes = [
        "describe_settings": "settings",
        "validate_settings": "settings",
        "update_settings": "settings",
        "set_provider_secret": "secrets",
        "list_models": "models",
        "preview_deletion": "deletion",
        "delete_meetings": "deletion",
        "undo_deletion": "deletion",
        "preview_processing": "processing",
        "read_live_transcript": "live",
        "preview_import": "imports",
        "start_import": "imports",
        "get_import": "imports",
        "cancel_import": "imports",
        "get_app_info": "navigation",
        "check_for_updates": "navigation",
        "request_local_action": "navigation",
        "control_playback": "navigation",
        "download_model": "models",
        "cancel_model_download": "models",
        "delete_model": "models",
        "assign_speaker": "meetings",
        "list_calendars": "calendar",
        "search_calendar_events": "calendar",
        "suggest_user_emails": "calendar",
        "set_meeting_event": "calendar",
        "get_ktalk_status": "navigation",
        "request_ktalk_setup": "navigation",
        "preview_merge": "meetings",
        "merge_recordings": "meetings",
        "preview_cleanup": "deletion",
        "apply_cleanup": "deletion",
        "get_cleanup_report": "deletion",
        "list_processing_operations": "processing",
        "cancel_job": "processing",
        "check_provider": "secrets",
        "open_app_view": "navigation",
        "start_calendar_recording": "recording",
        "start_recording": "recording",
        "change_recording": "recording",
        "rename_meeting": "meetings",
        "set_summary_instruction": "meetings",
        "start_processing": "processing",
    ]
    struct Preview {
        let id = UUID()
        let expires = ContinuousClock.now.advanced(by: .seconds(300))
        let meeting: String
        let revision: String
        let operation: String
        let config: [String: MCPJSON]
        let range: RecordingRange?
        let engine: String?
    }
    struct Input: Equatable {
        let url: URL
        let date: Date
        let size: Int
        let inode: UInt64

        init(_ url: URL) throws {
            let file = url.resolvingSymlinksInPath()
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let date = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? Int,
                  let inode = attributes[.systemFileNumber] as? UInt64 else { throw MCPFailure(.invalidParams) }
            self.url = file
            self.date = date
            self.size = size
            self.inode = inode
        }
    }
    var settingsRevision: (id: String, config: [String: MCPJSON])?
    var media: (id: String, expires: ContinuousClock.Instant, files: [Input], config: [String: MCPJSON])?
    var importJob: (id: UUID, result: MCPJSON)?
    var preview: Preview?
    var calendarChoices: [String: CalendarWatcher.Meeting] = [:]
    var merge: (id: String, expires: ContinuousClock.Instant, plan: RecordingMerge.Plan)?
    var cleanup: (id: String, expires: ContinuousClock.Instant, plan: RecordingCleanupController.Selection)?
    var pendingQuit: UUID?
    func invalidate() {
        pendingQuit = nil
        settingsRevision = nil
        preview = nil
        media = nil
        calendarChoices.removeAll()
        merge = nil
        cleanup = nil
    }
    var grants: Set<String> = [] {
        didSet { invalidate() }
    }
    var diagnostics: (() -> [String: MCPJSON])?
    var perform: ((String, MCPArguments, MCPLibrary.Runtime) async throws -> MCPJSON)?
}
