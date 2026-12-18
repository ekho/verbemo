import Foundation

enum BackfillState: String, Codable, Sendable {
    case pending, sending, success, failed, unknown, skipped, cancelled
}

struct BackfillItem: Codable, Sendable {
    let runID: UUID
    var key: BackfillKey
    let recordedAt: Date?
    var deliveryID = UUID()
    var eventID = UUID()
    var occurredAt = Date()
    var state = BackfillState.pending
    var reason: String?
    var attempts = 0
    var deadline: Date?
    var readyAt: Date?
    var body: Data?
    var hasBody = false
    var repeatRevision: String?

    mutating func finish(_ result: BackfillState, _ detail: String? = nil) {
        state = result
        reason = detail
        if result != .failed { hasBody = false }
    }
}

enum BackfillPause: String, Codable, Sendable { case manual, disabled, recipient, authorization, review }

struct BackfillRun: Codable, Sendable, Identifiable {
    let id: UUID
    let actionID: UUID
    let name: String
    let period: String
    let webhook: Bool
    let rate: Int
    let started: Date
    let sections: Set<String>
    var recipient: String
    var items: [BackfillItem]
    var pauses = Set<BackfillPause>()
    var pausedAt: Date?
    var nextAt: Date?
    var completionHandled: Bool?
    var cancelled = false
    var active: Bool { items.contains { $0.state == .pending || $0.state == .sending } }
    var paused: Bool { !pauses.isEmpty }

    mutating func updatePause(_ now: Date) {
        if paused {
            if pausedAt == nil { pausedAt = now }
        } else if let pausedAt {
            let duration = max(0, now.timeIntervalSince(pausedAt))
            for i in items.indices { items[i].deadline?.addTimeInterval(duration) }
            self.pausedAt = nil
        }
    }
}

// One atomic manifest per run. Write immutable bodies before publishing references,
// retire them only after the manifest no longer needs them.
struct BackfillStore {
    let root: URL
    private var directory: URL { root.appendingPathComponent("backfill-runs") }
    private func path(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    private func body(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".body") }

    func read(_ id: UUID) throws -> BackfillRun {
        try secureBackfillDirectory(directory, create: false)
        let run = try JSONDecoder().decode(BackfillRun.self, from: Data(contentsOf: path(id)))
        guard run.id == id else { throw CocoaError(.fileReadCorruptFile) }
        return run
    }

    func runs(scrubOrphans: Bool = false) throws -> [BackfillRun] {
        try secureBackfillDirectory(directory, create: false)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        var runs: [BackfillRun] = []
        var complete = true
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            do { runs.append(try read(id)) }
            catch {
                NSLog("Cannot read backfill manifest %@", id.uuidString)
                complete = false
            }
        }
        // A damaged run may still own a snapshot.
        if complete && scrubOrphans { try scrub(runs) }
        return runs.sorted { $0.started > $1.started }
    }

    func snapshot(_ id: UUID) throws -> Data {
        try secureBackfillDirectory(directory, create: false)
        return try Data(contentsOf: body(id))
    }

    func save(_ run: BackfillRun, snapshot: BackfillItem? = nil) throws {
        try secureBackfillDirectory(directory, create: true)
        if let snapshot, let data = snapshot.body {
            try data.write(to: body(snapshot.deliveryID), options: .atomic)
        }
        try JSONEncoder().encode(run).write(to: path(run.id), options: .atomic)
    }

    func remove(_ run: BackfillRun) throws {
        try FileManager.default.removeItem(at: path(run.id))
        for item in run.items where item.hasBody { try discard(item.deliveryID) }
    }

    private func scrub(_ runs: [BackfillRun]) throws {
        let retained = Set(runs.flatMap(\.items).filter(\.hasBody).map(\.deliveryID))
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "body" {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !retained.contains(id) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    func discard(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: body(id)) }
        catch CocoaError.fileNoSuchFile { }
    }
}
