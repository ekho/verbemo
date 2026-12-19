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
    var captured: BackfillKey?

    static func delay(_ attempts: Int) -> TimeInterval {
        [10, 60, 300, 1800, 3600][min(4, max(0, attempts - 1))]
    }

    mutating func finish(_ code: Int, at now: Date) {
        running = false
        result = code > 0 ? "HTTP \(code)" : (code == 0 ? "Network" : "Configuration")
        if (200..<300).contains(code) { state = .delivered; return }
        next = now.addingTimeInterval(Self.delay(attempts))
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

    func change(_ id: UUID, cancel: Bool, operation: String? = nil) throws {
        try rows.withLock { items in
            guard var item = items[id], !item.running else {
                if operation != nil { throw MCPFailure(.contentChanged) }
                return
            }
            if let operation {
                switch (operation, item.state) {
                case ("cancel", .waiting), ("send_now", .waiting), ("retry", .failed),
                     ("retry", .cancelled), ("replay", .delivered): break
                default: throw MCPFailure(.invalidParams)
                }
            }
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

    func attempt(_ id: UUID, now: Date, actions: [EventAction]? = nil,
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
        let matches = (actions ?? EventAction.configured).filter { $0.webhook?.id == row.handler }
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
        let recipient = matches.first
        rows.withLock { [row] items in
            guard items[id]?.running == true else { return }
            if row.state == .delivered, let captured = row.captured, var actual = recipient {
                actual.webhook?.metadata = captured.sections.contains("metadata")
                actual.webhook?.summary = captured.sections.contains("summary")
                actual.webhook?.transcript = captured.sections.contains("transcript")
                actual.webhook?.speakers = captured.sections.contains("speakers")
                do {
                    let ledger = BackfillLedger(root: root.deletingLastPathComponent())
                    let key = BackfillKey(action: actual, meeting: row.meeting, event: row.event, revision: captured.revision)
                    if let actions { try ledger.markLive(key) { actions } }
                    else { try ledger.markLive(key) }
                } catch { NSLog("Unable to record successful webhook") }
            }
            items[id] = row
            do { try write(row) }
            catch { items[id]?.result = "Storage"; items[id]?.state = .failed }
        }
    }
}

extension WebhookQueue {
    private func prepare(_ item: inout BackfillItem, action: EventAction) throws -> Bool {
        let path = URL(fileURLWithPath: item.key.meeting)
        let event = item.key.event
        guard let info = try? path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true else { return false }
        let audio = event == "audio.saved" && SessionInventory.item(for: path)?.hasAudio == true
        let meeting = try BackfillMeeting.current(directory: path, title: "", recordedAt: item.recordedAt,
                                                  audioAccessible: audio, historyUnknown: false, subscriptions: [event])
        guard let revision = meeting.revisions[event] else { return false }
        if item.hasBody { return true }
        let action = action.limited(to: item.key.sections)
        guard let hook = action.webhook else { return false }
        item.key = BackfillKey(action: action, meeting: item.key.meeting, event: event, revision: revision)
        item.body = try hook.snapshot(event, item.eventID, item.deliveryID, item.occurredAt, path, path, archive: item)
        return (try? TranscriptVersions.backfillRevision(event, in: path)) == revision
    }

    @discardableResult
    func step(_ runID: UUID, action: EventAction, runner: BackfillRunner,
              load: () throws -> [EventAction] = { EventAction.configured },
              send: (Webhook, Data) async throws -> (Int, TimeInterval) = { try await $0.postArchive($1) }) async throws -> Bool {
        guard let hook = action.webhook else { return false }
        func livePending() -> Bool {
            pending.contains { $0.handler == hook.id && ($0.running || $0.next <= Date()) }
        }
        guard let item = try runner.next(runID, action: action, livePending: livePending(), prepare: {
            try prepare(&$0, action: action)
        }) else { return false }
        let matches: [EventAction]
        do { matches = try load().filter { $0.id == action.id } }
        catch {
            try runner.complete(item, .review)
            throw error
        }
        guard matches.count == 1, let current = matches.first, let target = current.webhook,
              current.enabled, current.events.contains(item.key.event),
              current.recipientFingerprint == item.key.recipient, current.backfillSections == action.backfillSections,
              !livePending() else {
            try runner.complete(item, .retry(0))
            return false
        }
        guard let body = item.body, target.endpoint != nil, target.validAuth else {
            try runner.complete(item, .failure("Configuration"))
            return true
        }
        // A live request may have finished while settings were being reloaded.
        let ledger = BackfillLedger(root: root.deletingLastPathComponent())
        if item.repeatRevision != item.key.revision {
            let delivered: Bool
            do { delivered = try ledger.contains(item.key) }
            catch {
                try runner.complete(item, .review)
                throw error
            }
            if delivered {
                try runner.complete(item, .skipped("delivered"))
                return false
            }
        }
        let delay = WebhookDelivery.delay(item.attempts)
        let outcome: BackfillOutcome
        do {
            let (code, retry) = try await send(target, body)
            switch code {
            case 200..<300: outcome = .success
            case 401, 403: outcome = .authorization
            case 0, 408, 429, 500...: outcome = .retry(max(delay, retry))
            default: outcome = .failure("HTTP \(code)")
            }
        } catch URLError.userAuthenticationRequired { outcome = .authorization }
        catch URLError.badURL { outcome = .failure("Configuration") }
        catch { outcome = .retry(delay) }
        try runner.complete(item, outcome)
        return true
    }
}
