import Foundation

/// Deliberately independent of the export policy. Never allow an endpoint,
/// credential path, hook or MCP grant through this editor.
enum MCPPreferences {
    static let editable: Set<String> = [
        "window", "calendar", "calendar_ids", "cleanup.mode", "cleanup.days",
        "interface_language", "interface_theme", "user_email", "user_name", "menu_bar_icon", "dock_icon", "taskbar_icon", "tray_icon",
        "auto_record.enabled", "auto_record.apps", "auto_record.ignore_apps", "auto_record.any_app", "auto_record.calendar", "auto_record.mic_activity",
        "auto_record.start_delay_seconds", "auto_record.stop_delay_seconds", "auto_record.min_duration_seconds", "auto_record.max_duration_minutes", "auto_record.silence_stop_minutes",
        "system_audio", "mic_voice_processing", "offline_echo_cancellation", "live_transcription.enabled", "keep_audio", "transcript_echo_filter",
        "transcription.enabled", "transcription.language", "transcription.engine", "transcription.local_engine", "transcription.cloud", "transcription.local_diarization",
        "transcription.diarization_model", "transcription.diarization_threshold", "transcription.model", "transcription.openai.model", "transcription.assemblyai.speech_model",
        "summary.enabled", "summary.template", "summary.language", "summary.backend", "summary.model", "summary.ollama_model", "summary.openai_model",
        "speaker_names.enabled", "speaker_names.model", "speaker_names.backend",
    ]

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func checkProvider(_ args: MCPArguments) async throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        guard let secret = try args.string("secret"), !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !secret.contains(where: { $0.isNewline }) else { throw invalid }
        let service: Credentials.Check.Service
        switch try args.string("provider") {
        case "openai": service = .openAI(baseURL: "https://api.openai.com/v1")
        case "assemblyai": service = .assemblyAI
        case "elevenlabs": service = .elevenLabs
        case "anthropic": service = .anthropic
        default: throw invalid
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let result = await Credentials.Check(service: service, key: secret).ask(session: session)
        let verdict: String
        switch result {
        case .works: verdict = "works"
        case .refused: verdict = "refused"
        case .unreachable, .unexpected: verdict = "unchecked"
        }
        return .object(["verdict": .string(verdict)])
    }

    static func apply(_ name: String, _ args: MCPArguments) throws -> MCPJSON {
        let invalid = MCPFailure(.invalidParams)
        if name == "set_provider_secret" {
            guard let provider = try args.choice("provider", ["openai", "assemblyai", "elevenlabs", "anthropic", "openai-compatible"]),
                  let secret = try args.string("secret"), !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !secret.contains(where: { $0.isNewline }) else { throw invalid }
            let slot: Credentials.Slot
            switch provider {
            case "openai-compatible":
                guard Config.summary().openAICompatible else { throw invalid }
                slot = Credentials.summarySlot(for: "openai-api", in: Config.raw())
                guard slot.path == Credentials.openAICompatibleKeyPath else { throw MCPFailure(.permissionDenied) }
            case "anthropic": slot = Credentials.summarySlot(for: "anthropic-api", in: Config.raw())
            default: slot = Credentials.transcriptionSlot(for: provider, in: Config.raw())
            }
            guard slot.isVerbemos, !slot.isNamedInConfig else { throw MCPFailure(.permissionDenied) }
            try Credentials.writeSecret(secret, to: slot.path)
            return .object(["configured": .bool(true)])
        }
        let entries = SettingsSchema.everyEntry.filter { editable.contains($0.path.joined(separator: ".")) }
        if name == "describe_settings" {
            return .object(["items": .array(entries.map { entry in
                let kind: String
                var options: [String] = []
                switch entry.kind {
                case .toggle: kind = "boolean"
                case .choice(let values): kind = "choice"; options = values
                case .number: kind = "number"
                case .list: kind = "list"
                default: kind = "text"
                }
                return .object(["key": .string(entry.path.joined(separator: ".")), "kind": .string(kind),
                                "choices": .array(options.map(MCPJSON.string)), "needs_restart": .bool(entry.needsRestart)])
            })])
        }
        guard let key = try args.string("key"), let text = try args.string("value"),
              let entry = entries.first(where: { $0.path.joined(separator: ".") == key }) else { throw invalid }
        let input: SettingsSchema.Input
        switch entry.kind {
        case .toggle:
            guard let flag = Bool(text) else { throw invalid }
            input = .flag(flag)
        case .choice: input = .choice(text)
        case .number:
            guard let n = Double(text), (0...86400).contains(n) else { throw invalid }
            input = .text(text)
        default: input = .text(text)
        }
        let value: Any?
        switch SettingsSchema.resolve(input, for: entry) {
        case .invalid: throw invalid
        case .set(let parsed): value = parsed
        case .clear: value = nil
        }
        if key == "cleanup.days" {
            guard let days = Int(text), RecordingCleanup.valid(days: days) else { throw invalid }
        }
        if key == "cleanup.mode", text != "off" {
            var candidate = Config.raw()
            var policy = candidate["cleanup"] as? [String: Any] ?? [:]
            policy["mode"] = text
            candidate["cleanup"] = policy
            guard (try? RecordingCleanup.policy(in: candidate)) != nil else { throw invalid }
        }
        if name == "update_settings", !Config.update(path: entry.path, value: value) { throw MCPFailure(.dataUnreadable) }
        return .object(["valid": .bool(true), "saved": .bool(name == "update_settings"), "needs_restart": .bool(entry.needsRestart)])
    }
}
