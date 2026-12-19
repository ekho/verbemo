import Foundation
import Testing
@testable import verbemo

@Suite(.freshHome) @MainActor struct MCPActionsTests {
    private func call(_ name: String, _ values: [String: MCPJSON] = [:]) async throws -> MCPJSON {
        let command = try #require(MCPActions.commands.first { $0.name == name })
        return try await MCPActions.call(command, .init(values: values))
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
