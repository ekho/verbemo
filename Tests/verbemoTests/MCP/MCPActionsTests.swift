import Foundation
import Testing
@testable import verbemo

@Suite(.freshHome) @MainActor struct MCPActionsTests {
    private func call(_ name: String, _ values: [String: MCPJSON] = [:]) async throws -> MCPJSON {
        let command = try #require(MCPActions.commands.first { $0.name == name })
        return try await MCPActions.call(command, .init(values: values))
    }

    @Test func automationStatusDoesNotIncludeCallDetails() {
        #expect(MCPStatus.automation(.watching, enabled: false, notice: nil) == "disabled")
        #expect(MCPStatus.automation(.watching, enabled: true, notice: .microphoneAccess) == "microphone_access")
        #expect(MCPStatus.automation(.standingDown(.backstop("private")), enabled: true, notice: nil) == "waiting_for_call_end")
        #expect(MCPStatus.automation(.backingOff(until: .now), enabled: true, notice: nil) == "retrying")
    }

    @Test func persistedReceiptDoesNotReplayOrPersistSecrets() async throws {
        let home = Home.current
        let key = UUID().uuidString
        let input = MCPArguments(values: ["secret": .string("private-marker"), "idempotency_key": .string(key)])
        let journal = MCPJournal(home: home, root: home.url)
        let first = try await journal.run("set_provider_secret", args: input) {
            .object(["configured": .bool(true), "private": .string("private-marker")])
        }
        #expect(first["receipt"]?["state"] == .string("returned"))
        let reopened = MCPJournal(home: home, root: home.url)
        let result = try await reopened.run("set_provider_secret", args: input) {
            Issue.record("Duplicate call executed")
            return .null
        }
        #expect(result["duplicate"] == .bool(true))
        let files = try #require(FileManager.default.enumerator(at: home.configDirectory, includingPropertiesForKeys: nil))
        for case let file as URL in files.allObjects where file.pathExtension == "json" {
            #expect(try !String(contentsOf: file, encoding: .utf8).contains("private-marker"))
        }
        let history = try reopened.history(.init(values: [:]))
        #expect(history["total"] == .int(1))
        let operation = UUID()
        journal.record(id: operation, tool: "processing", meeting: nil, state: "running", terminal: false, stage: "summary")
        let interrupted = try reopened.history(.init(values: ["job_id": .string(operation.uuidString)]))
        #expect(interrupted["state"] == .string("unknown"))
        #expect(interrupted["stage"] == .string("summary"))
    }

    @Test func sessionAccessIsIndependentAndRevocable() async throws {
        #expect(Config.update(path: MCPActions.path, value: true))
        let workspace = MCPWorkspace()
        let runtime = MCPLibrary.Runtime(root: Home.current.url)
        var calls = 0
        workspace.perform = { _, _, _ in calls += 1; return .object(["ok": .bool(true)]) }
        let start = try #require(MCPActions.commands.first { $0.name == "start_recording" })
        func invoke(_ consent: Bool) async throws -> MCPJSON {
            try await MCPActions.call(start, .init(values: ["confirm": .bool(consent)]), runtime: runtime, workspace: workspace)
        }
        await #expect(throws: MCPFailure(.permissionDenied)) { try await invoke(true) }
        workspace.grants.insert("meetings")
        await #expect(throws: MCPFailure(.permissionDenied)) { try await invoke(true) }
        workspace.grants.insert("recording")
        await #expect(throws: MCPFailure(.invalidParams)) { try await invoke(false) }
        #expect(try await invoke(true)["ok"] == .bool(true))
        workspace.grants.removeAll()
        await #expect(throws: MCPFailure(.permissionDenied)) { try await invoke(true) }
        #expect(calls == 1)
    }

    @Test func providerProbeRejectsExternalDestinationsAndHeaderInjectionBeforeNetwork() async {
        for (provider, key) in [("https://example.invalid", "marker"), ("openai", "marker\nheader")] {
            await #expect(throws: MCPFailure(.invalidParams)) {
                try await MCPPreferences.checkProvider(.init(values: ["provider": .string(provider), "secret": .string(key)]))
            }
        }
    }

    @Test func settingsAllowlistRejectsEscalationAndValidationDoesNotWrite() throws {
        let path = ["keep_audio"]
        #expect(Config.update(path: path, value: true))
        let args = MCPArguments(values: ["key": .string("keep_audio"), "value": .string("false")])
        #expect(try MCPPreferences.apply("validate_settings", args)["saved"] == .bool(false))
        #expect(Config.raw()["keep_audio"] as? Bool == true)
        for key in ["mcp.token", "mcp.allow_event_changes", "event_actions", "summary.openai_base_url",
                    "summary.api_key_path", "recordings_dir", "cleanup.mode"] {
            #expect(throws: MCPFailure(.invalidParams)) {
                try MCPPreferences.apply("update_settings", .init(values: ["key": .string(key), "value": .string("true")]))
            }
        }
        #expect(try MCPPreferences.apply("update_settings", args)["saved"] == .bool(true))
    }

    @Test func stageLookupAvoidsExposingPaths() throws {
        let runtime = MCPLibrary.Runtime(root: Home.current.url, processing: ["private-name": ["summary": "running"]])
        let result = try MCPStatus.call("list_jobs", .init(values: [:]), runtime)
        let item = try #require(result["items"]?.array?.first)
        #expect(item["stage"] == .string("summary"))
        #expect(!String(decoding: try result.encoded(), as: UTF8.self).contains("private-name"))
        let args = MCPArguments(values: ["job_id": try #require(item["job_id"])])
        #expect(try MCPStatus.call("get_job", args, runtime) == item)
        #expect(throws: MCPFailure(.contentChanged)) {
            try MCPStatus.call("get_job", args, .init(root: Home.current.url))
        }
    }

    @Test func permissionAndScriptLifecycle() async throws {
        for command in MCPActions.commands where command.writes {
            await #expect(throws: MCPFailure(.permissionDenied)) { try await call(command.name) }
        }
        #expect(Config.update(path: MCPActions.path, value: true))
        let item = try await call("create_event_action", ["kind": .string("script"), "name": .string("QA"),
            "events": .array([.string("summary.ready")]), "script": .string("/tmp/verbemo-synthetic")])
        let id = try #require(item["handler_id"])
        #expect(item["enabled"] == .bool(false))
        let update = try await call("update_event_action", ["handler_id": id, "enabled": .bool(true)])
        #expect(update["enabled"] == .bool(true))
        #expect(Config.update(path: MCPActions.path, value: false))
        await #expect(throws: MCPFailure(.permissionDenied)) { try await call("delete_event_action", ["handler_id": id]) }
        #expect(try await call("list_event_actions")["items"] == .array([update]))
        #expect(Config.update(path: MCPActions.path, value: true))
        _ = try await call("delete_event_action", ["handler_id": id])
        #expect(EventAction.configured.isEmpty)
    }

    @Test func secretIsWriteOnlyAndBoundToExactDestination() throws {
        let first = UUID(), second = UUID()
        let created = try MCPActions.patch(.init(values: ["kind": .string("webhook"), "name": .string("Test"),
            "events": .array([.string("summary.ready")]), "url": .string("https://example.org/private"),
            "auth": .string("header"), "secret": .string("sentinel")]), previous: nil) { _ in first }
        let text = String(decoding: try MCPActions.project(created).encoded(), as: UTF8.self)
        for hidden in ["sentinel", "private", first.uuidString] { #expect(!text.contains(hidden)) }
        for (key, value) in ["url": "https://example.org/other", "field": "X-Secret", "auth": "basic"] {
            #expect(throws: MCPFailure(.invalidParams)) {
                try MCPActions.patch(.init(values: [key: .string(value)]), previous: created)
            }
        }
        let kept = try MCPActions.patch(.init(values: ["enabled": .bool(true)]), previous: created)
        #expect(kept.webhook?.credential == first)
        let rotated = try MCPActions.patch(.init(values: ["secret": .string("new")]), previous: kept) { _ in second }
        #expect(rotated.webhook?.credential == second)
    }

    @Test func archiveRequiresFreshSingleUseExplicitConsent() async throws {
        let root = Home.current.url.appendingPathComponent("library")
        let folder = root.appendingPathComponent("qa")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"title":"Synthetic"}"#.utf8).write(to: folder.appendingPathComponent("meta.json"))
        #expect(Config.update(path: MCPActions.path, value: true))
        var woken: [UUID] = []
        let archive = MCPArchive { woken.append($0) }
        let runtime = MCPLibrary.Runtime(root: root)
        func invoke(_ name: String, _ values: [String: MCPJSON]) async throws -> MCPJSON {
            let cmd = try #require(MCPActions.commands.first { $0.name == name })
            return try await MCPActions.call(cmd, .init(values: values), archive: archive, runtime: runtime)
        }
        let handler = try await call("create_event_action", ["kind": .string("webhook"), "name": .string("Demo"),
            "events": .array([.string("meeting.created")]), "enabled": .bool(true), "backfill_rate": .int(5),
            "url": .string("https://example.invalid/private")])
        #expect(handler["backfill_rate"] == .int(5))
        let id = try #require(handler["handler_id"])
        _ = try await call("update_event_settings", ["timeout_seconds": .int(23)])
        #expect(try await call("list_event_actions")["timeout_seconds"] == .int(23))
        await #expect(throws: MCPFailure(.invalidParams)) {
            try await call("update_event_settings", ["retention_days": .int(0)])
        }
        let request: [String: MCPJSON] = ["handler_id": id, "period": .string("all")]
        let narrowed = try await invoke("preview_event_backfill", request.merging(["title_contains": .string("no-match-qa")]) { _, new in new })
        #expect(narrowed["matching"] == .int(0))
        #expect(narrowed["events"] == .int(1))
        #expect(narrowed["found"] == .int(1))
        let preview = try await invoke("preview_event_backfill", request)
        #expect(preview["events"] == .int(1))
        #expect(try BackfillRunner.shared.runs().isEmpty)
        let key = try #require(preview["preview_id"])
        await #expect(throws: MCPFailure(.invalidParams)) {
            try await invoke("start_event_backfill", ["preview_id": key, "confirm": .bool(false)])
        }
        _ = try await call("update_event_action", ["handler_id": id, "url": .string("https://example.invalid/changed")])
        await #expect(throws: MCPFailure(.contentChanged)) {
            try await invoke("start_event_backfill", ["preview_id": key, "confirm": .bool(true)])
        }
        #expect(try BackfillRunner.shared.runs().isEmpty)
        let fresh = try await invoke("preview_event_backfill", request)
        let consent: [String: MCPJSON] = ["preview_id": try #require(fresh["preview_id"]), "confirm": .bool(true)]
        let result = try await invoke("start_event_backfill", consent)
        let run = try #require(result["run_id"])
        #expect(woken.map { MCPJSON.string($0.uuidString) } == [run])
        await #expect(throws: MCPFailure(.contentChanged)) { try await invoke("start_event_backfill", consent) }
        #expect(try await invoke("get_event_backfill", ["run_id": run])["total"] == .int(1))
        for operation in ["pause", "resume", "cancel"] {
            _ = try await invoke("change_event_backfill", ["run_id": run, "operation": .string(operation), "confirm": .bool(true)])
        }
        #expect(try BackfillRunner.shared.runs().first?.cancelled == true)
    }

    @Test func deliveryTransitions() throws {
        let queue = WebhookQueue(root: Home.current.url.appendingPathComponent("qa-deliveries"))
        let row = WebhookDelivery(id: UUID(), handler: UUID(), meeting: "test", event: "summary.ready", created: Date(), next: Date())
        try queue.enqueue(row, body: Data())
        #expect(throws: MCPFailure(.invalidParams)) { try queue.change(row.id, cancel: false, operation: "replay") }
        try queue.change(row.id, cancel: true, operation: "cancel")
        #expect(queue.history.first?.state == .cancelled)
        try queue.change(row.id, cancel: false, operation: "retry")
        #expect(queue.history.first?.manual == true)
    }
}
