import Foundation

enum MCPStatus {
    static let names: Set<String> = ["get_capabilities", "get_app_status", "get_recording_status", "list_jobs", "get_job"]

    @MainActor static func automation(_ phase: AutoRecordController.Phase, enabled: Bool,
                                      notice: AutoRecordController.Notice?) -> String {
        if case .recording = phase { return "recording" }
        guard enabled else { return "disabled" }
        if case .microphoneAccess? = notice { return "microphone_access" }
        switch phase {
        case .watching: return "watching"
        case .recording: return "recording"
        case .standingDown: return "waiting_for_call_end"
        case .backingOff: return "retrying"
        }
    }

    @MainActor static func call(_ name: String, _ args: MCPArguments, _ runtime: MCPLibrary.Runtime, grants: Set<String> = []) throws -> MCPJSON {
        try runtime.check()
        if name == "get_capabilities" {
            return .object(["platform": .string("macos"),
                            "version": .string(Runtime.appBundle?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"),
                            "build": .string(Runtime.appBundle?.infoDictionary?["CFBundleVersion"] as? String ?? "development"),
                            "required_grants": .object(MCPWorkspace.scopes.mapValues(MCPJSON.string)), "tools": .array(MCPContract.tools.map(MCPJSON.string)),
                            "session_grants": .array(grants.sorted().map(MCPJSON.string)), "allow_event_changes": .bool(MCPActions.permitted)])
        }
        func meeting(_ relative: String) -> String {
            MCPContract.meetingID(root: runtime.root, relative: relative)
        }
        let jobs = runtime.processing.flatMap { relative, stages in
            stages.map { stage, state in (meeting(relative), stage, state) }
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        if name == "get_app_status" || name == "get_recording_status" {
            let active = runtime.recording.first
            return .object(["setup_complete": .bool(!SetupState.isPending),
                "microphone": .string(String(describing: SetupPermissions.microphone())),
                "calendar": .string(String(describing: SetupPermissions.calendar())),
                "accessibility": .string(String(describing: SetupPermissions.accessibility())),
                "system_audio_heard_at": .optional(SetupState.systemAudioHeardAt().map { ISO8601DateFormatter().string(from: $0) }),
                "meeting_id": .optional(active.map { meeting($0.key) }),
                "recording_state": .string(active?.value ?? "idle"), "job_count": .int(jobs.count)])
        }
        let items: [MCPJSON] = jobs.map { id, stage, state in
            .object(["meeting_id": .string(id), "stage": .string(stage), "state": .string(state),
                     "job_id": .string(id + "." + stage)])
        }
        if name == "get_job" {
            guard let id = try args.string("job_id") else { throw MCPFailure(.invalidParams) }
            guard let item = items.first(where: { $0["job_id"]?.string == id }) else { throw MCPFailure(.contentChanged) }
            return item
        }
        let offset = try args.integer("offset") ?? 0
        let limit = try args.integer("limit", range: 1...100) ?? 20
        return .object(["items": .array(Array(items.dropFirst(offset).prefix(limit))), "total": .int(items.count)])
    }
}
