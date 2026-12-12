import Foundation

/// Every schema entry belongs to one task-oriented page, including rare options.
enum SettingsPage {
    static func destination(for path: [String]) -> ApplicationNavigationState.Destination {
        if path == ["auto_record", "calendar"] || path == ["user_name"] || path == ["user_email"] { return .calendar }
        switch path.first {
        case "mcp": return .mcp
        case "call_integrations": return .ktalk
        case "transcription", "live_transcription", "transcript_echo_filter": return .transcription
        case "summary", "speaker_names": return .summary
        case "recordings_dir", "keep_audio", "cleanup": return .storage
        case "calendar", "calendar_ids": return .calendar
        case "auto_record", "system_audio", "mic_voice_processing", "offline_echo_cancellation": return .recording
        case "event_actions", "event_action_timeout_seconds": return .eventActions
        default: return .general
        }
    }
}
