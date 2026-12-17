import Foundation
import os

struct WebhookDelivery: Codable, Sendable, Identifiable, Equatable {
    enum State: String, Codable { case waiting, delivered, failed, cancelled }
    let id: UUID
    let handler: UUID
    let meeting: String
    let event: String
    let created: Date
    var next: Date
    var manual = false
    var attempts = 0
    var result = ""
    var state = State.waiting
    var running = false

    mutating func finish(_ code: Int, at now: Date) {
        running = false
        result = code > 0 ? "HTTP \(code)" : (code == 0 ? "Network" : "Configuration")
        if (200..<300).contains(code) { state = .delivered; return }
        let delay = [10, 60, 300, 1800, 3600][min(4, max(0, attempts - 1))]
        next = now.addingTimeInterval(TimeInterval(delay))
        if !(code == 0 || code == 408 || code == 429 || code >= 500) || next.timeIntervalSince(created) > 86400 {
            state = .failed
        }
    }
}

final class WebhookQueue: Sendable {
    static let shared = WebhookQueue(root: Home.process.configDirectory.appendingPathComponent("webhooks"))
    private let root: URL
    private let rows: OSAllocatedUnfairLock<[UUID: WebhookDelivery]>

    init(root: URL) {
        self.root = root
        var entries: [UUID: WebhookDelivery] = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  var row = try? JSONDecoder().decode(WebhookDelivery.self, from: data),
                  file.deletingPathExtension().lastPathComponent == row.id.uuidString else { continue }
            row.running = false
            entries[row.id] = row
        }
        rows = OSAllocatedUnfairLock(initialState: entries)
    }

    private func path(_ id: UUID, _ suffix: String) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension(suffix)
    }

    private func write(_ row: WebhookDelivery) throws {
        try JSONEncoder().encode(row).write(to: path(row.id, "json"), options: .atomic)
    }

    func enqueue(_ row: WebhookDelivery, body: Data) throws {
        try rows.withLock { items in
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try body.write(to: path(row.id, "body"), options: .atomic)
            do { try write(row) }
            catch { try? FileManager.default.removeItem(at: path(row.id, "body")); throw error }
            items[row.id] = row
        }
    }

    var pending: [WebhookDelivery] {
        rows.withLock { $0.values.filter { $0.state == .waiting } }.sorted { $0.created < $1.created }
    }

    var history: [WebhookDelivery] { rows.withLock { Array($0.values) }.sorted { $0.created > $1.created } }

    func change(_ id: UUID, cancel: Bool) throws {
        try rows.withLock { items in
            guard var item = items[id], !item.running else { return }
            item.state = cancel ? .cancelled : .waiting
            item.manual = !cancel
            item.next = Date()
            try write(item)
            items[id] = item
        }
    }

    var retention: Int {
        guard let value = try? String(contentsOf: root.appendingPathComponent("days"), encoding: .utf8),
              let days = Int(value), (1...365).contains(days) else { return 7 }
        return days
    }

    func setRetention(_ days: Int) throws {
        guard (1...365).contains(days) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try String(days).write(to: root.appendingPathComponent("days"), atomically: true, encoding: .utf8)
        purge()
    }

    func purge(meeting: URL? = nil, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(retention) * 86400)
        rows.withLock { items in
            let expired = items.values.filter {
                $0.created <= cutoff || ($0.meeting == meeting?.path && $0.event != "meeting.before_delete")
            }
            for item in expired {
                items.removeValue(forKey: item.id)
                for suffix in ["body", "json"] {
                    do { try FileManager.default.removeItem(at: path(item.id, suffix)) }
                    catch { NSLog("Webhook file cleanup failed") }
                }
            }
        }
    }

    func start() {
        Task(priority: .utility) {
            var cleanup = Date.distantPast
            while !Task.isCancelled {
                let now = Date()
                if now >= cleanup { purge(now: now); cleanup = now.addingTimeInterval(60) }
                for row in pending where row.next <= now {
                    await attempt(row.id, now: Date())
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func attempt(_ id: UUID, now: Date, actions: [EventAction] = EventAction.configured,
                 send: @Sendable (Webhook, Data) async throws -> Int = { try await $0.post($1).0 }) async {
        let claimed = rows.withLock { items -> WebhookDelivery? in
            guard var item = items[id], !item.running, item.state == .waiting, item.next <= now else { return nil }
            if !item.manual && now.timeIntervalSince(item.created) > 86400 {
                item.state = .failed
                item.result = "Expired"
                items[id] = item
                try? write(item)
                return nil
            }
            item.running = true
            items[id] = item
            return item
        }
        guard var row = claimed else { return }
        let matches = actions.filter { $0.webhook?.id == row.handler }
        if matches.count == 1, matches.first?.enabled == false {
            rows.withLock { $0[id]?.running = false }
            return
        }
        row.manual = false
        row.attempts += 1
        let code: Int
        do {
            guard matches.count == 1, let hook = matches.first?.webhook else { throw URLError(.badURL) }
            let body = try Data(contentsOf: path(id, "body"))
            code = try await send(hook, body)
        } catch let error as URLError where ![.badURL, .userAuthenticationRequired].contains(error.code) {
            code = 0
        } catch { code = -1 }
        row.finish(code, at: max(now, Date()))
        rows.withLock { [row] items in
            guard items[id]?.running == true else { return }
            items[id] = row
            do { try write(row) }
            catch { items[id]?.result = "Storage"; items[id]?.state = .failed }
        }
    }
}
