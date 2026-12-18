import CryptoKit
import Foundation

extension EventAction {
    var recipientFingerprint: String {
        BackfillLedger.digest(webhook.map { "webhook:" + $0.url } ?? "script:" + script)
    }

    var backfillSections: Set<String> {
        guard let hook = webhook else { return [] }
        return Set(["metadata": hook.metadata, "summary": hook.summary, "transcript": hook.transcript,
                    "speakers": hook.speakers].compactMap { $1 ? $0 : nil })
    }
}

struct BackfillKey: Codable, Hashable, Sendable {
    let actionID: UUID
    let recipient: String
    let meeting: String
    let event: String
    let revision: String
    let sections: Set<String>

    init(action: EventAction, meeting: String, event: String, revision: String) {
        actionID = action.id
        recipient = action.recipientFingerprint
        self.meeting = meeting
        self.event = event
        self.revision = revision
        sections = action.backfillSections
    }
}

struct BackfillLedger: Sendable {
    let root: URL
    static var shared: Self { Self(root: Home.current.configDirectory) }
    private static let lock = NSLock()
    private var directory: URL { root.appendingPathComponent("backfill-successes") }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func path(_ key: BackfillKey) -> URL {
        directory.appendingPathComponent(key.actionID.uuidString).appendingPathComponent(Self.digest(key.meeting))
    }

    private func read(_ url: URL) throws -> [BackfillKey] {
        do { return try JSONDecoder().decode([BackfillKey].self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func contains(_ key: BackfillKey) throws -> Bool {
        try Self.lock.withLock {
            try read(path(key)).contains {
                $0.actionID == key.actionID && $0.meeting == key.meeting && $0.recipient == key.recipient &&
                $0.event == key.event && $0.revision == key.revision && $0.sections.isSuperset(of: key.sections)
            }
        }
    }

    func mark(_ key: BackfillKey) throws {
        try Self.lock.withLock {
            let url = path(key)
            var rows = try read(url)
            guard !rows.contains(key) else { return }
            rows.append(key)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(rows).write(to: url, options: .atomic)
        }
    }

    private func remove(_ path: URL) throws {
        do { try FileManager.default.removeItem(at: path) }
        catch CocoaError.fileNoSuchFile { }
    }

    func purge(actionID: UUID) throws {
        try Self.lock.withLock { try remove(directory.appendingPathComponent(actionID.uuidString)) }
    }

    func purge(meeting: String) throws {
        try Self.lock.withLock {
            let name = Self.digest(meeting)
            do {
                for action in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    where UUID(uuidString: action.lastPathComponent) != nil {
                    try remove(action.appendingPathComponent(name))
                }
            } catch CocoaError.fileReadNoSuchFile { }
        }
    }
}
