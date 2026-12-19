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
