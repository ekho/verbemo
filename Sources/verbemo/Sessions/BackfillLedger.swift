import CryptoKit
import Foundation

// createDirectory does not apply attributes to directories left by earlier releases.
func secureBackfillDirectory(_ url: URL, create: Bool) throws {
    let files = FileManager.default
    let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    if create { try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: permissions) }
    else if !files.fileExists(atPath: url.path) { return }
    let attributes = try files.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileReadNoPermission) }
    if attributes[.posixPermissions] as? Int != 0o700 { try files.setAttributes(permissions, ofItemAtPath: url.path) }
}

extension EventAction {
    var recipientFingerprint: String {
        BackfillLedger.digest(webhook.map { "webhook:" + $0.url } ?? "script:" + script)
    }

    var backfillSections: Set<String> {
        guard let hook = webhook else { return [] }
        return Set(["metadata": hook.metadata, "summary": hook.summary, "transcript": hook.transcript,
                    "speakers": hook.speakers, "details": hook.metadata && hook.details == true,
                    "calendar": hook.calendar == true, "participants": hook.participants == true].compactMap { $1 ? $0 : nil })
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
            try secureBackfillDirectory(directory, create: false)
            try secureBackfillDirectory(path(key).deletingLastPathComponent(), create: false)
            return try read(path(key)).contains {
                $0.actionID == key.actionID && $0.meeting == key.meeting && $0.recipient == key.recipient &&
                $0.event == key.event && $0.revision == key.revision && $0.sections.isSuperset(of: key.sections)
            }
        }
    }

    func markLive(_ key: BackfillKey, actions: () -> [EventAction] = {
        guard case .parsed(let json) = Config.file() else { return [] }
        return EventAction.decode(Config.value(.eventActions, in: json)) ?? []
    }) throws {
        try mark(key) {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: key.meeting, isDirectory: &isDirectory)
                && isDirectory.boolValue && actions().contains { $0.id == key.actionID }
        }
    }

    func mark(_ key: BackfillKey) throws { try mark(key) { true } }

    private func mark(_ key: BackfillKey, ifCurrent: () -> Bool) throws {
        try Self.lock.withLock {
            guard ifCurrent() else { return }
            let url = path(key)
            try secureBackfillDirectory(directory, create: true)
            try secureBackfillDirectory(url.deletingLastPathComponent(), create: true)
            var rows = try read(url)
            guard !rows.contains(key) else { return }
            rows.append(key)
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
