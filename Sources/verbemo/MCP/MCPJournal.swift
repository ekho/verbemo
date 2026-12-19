import Foundation

/// A receipt covers command dispatch. Native processing has its own lifecycle.
/// Only closed-set states, generated IDs and timestamps cross this boundary.
@MainActor final class MCPJournal {
    private struct Receipt: Codable {
        let id: UUID
        let tool: String
        let meeting: String?
        let started: Date
        let owner: UUID
        var state: String
        var finished: Date?
        var stage: String?
        var references: [String: String] = [:]
    }
    private let owner = UUID()
    private let directory: URL
    private let fm = FileManager.default
    private static let references = ["job_id", "preview_id", "deletion_id", "run_id", "handler_id", "request_id"]

    init(home: Home, root: URL) {
        directory = home.configDirectory.appendingPathComponent("mcp-history")
            .appendingPathComponent(MCPContract.hash(MCPContract.normalizedRoot(root).path))
    }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + ".json") }

    private func read(_ id: UUID) throws -> Receipt {
        let url = file(id)
        guard (try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular else {
            throw MCPFailure(.dataUnreadable)
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url))
        guard receipt.id == id else { throw MCPFailure(.dataUnreadable) }
        return receipt
    }

    private func save(_ item: Receipt, new: Bool) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for folder in [directory, directory.deletingLastPathComponent()] {
            guard (try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory else {
                throw MCPFailure(.dataUnreadable)
            }
        }
        try JSONEncoder().encode(item).write(to: file(item.id), options: new ? .withoutOverwriting : .atomic)
    }

    private func project(_ item: Receipt) -> MCPJSON {
        let state = item.owner != owner && item.finished == nil ? "unknown" : item.state
        let date = ISO8601DateFormatter()
        return .object(["job_id": .string(item.id.uuidString.lowercased()), "tool": .string(item.tool),
            "meeting_id": .optional(item.meeting), "state": .string(state), "stage": .optional(item.stage),
            "started_at": .string(date.string(from: item.started)), "finished_at": .optional(item.finished.map(date.string)),
            "references": .object(item.references.mapValues(MCPJSON.string))])
    }

    func history(_ args: MCPArguments) throws -> MCPJSON {
        if let key = try args.string("job_id") {
            guard let id = UUID(uuidString: key), fm.fileExists(atPath: file(id).path) else { throw MCPFailure(.contentChanged) }
            return project(try read(id))
        }
        let limit = try args.integer("limit", range: 1...100) ?? 20
        let offset = try args.integer("offset") ?? 0
        let files = fm.fileExists(atPath: directory.path) ? try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) : []
        let ids = try files.compactMap { url -> (UUID, Date)? in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            return (id, try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast)
        }.sorted { ($0.1, $0.0.uuidString) > ($1.1, $1.0.uuidString) }
        return .object(["total": .int(ids.count), "items": .array(try ids.dropFirst(offset).prefix(limit).map { project(try read($0.0)) })])
    }

    func record(id: UUID, tool: String, meeting: String?, state: String, terminal: Bool, stage: String? = nil) {
        do {
            var item = fm.fileExists(atPath: file(id).path) ? try read(id) :
                Receipt(id: id, tool: tool, meeting: meeting, started: Date(), owner: owner, state: state)
            guard item.finished == nil, item.tool == tool else { return }
            item.stage = stage
            item.state = state
            if terminal { item.finished = Date() }
            try save(item, new: false)
        } catch { unavailable = true }
    }
    private(set) var unavailable = false

    func run(_ tool: String, args: MCPArguments, action: () async throws -> MCPJSON) async throws -> MCPJSON {
        let key = try args.string("idempotency_key")
        guard let id = key.map({ UUID(uuidString: $0) }) ?? UUID() else { throw MCPFailure(.invalidParams) }
        if fm.fileExists(atPath: file(id).path) {
            let item = try read(id)
            guard item.tool == tool else { throw MCPFailure(.contentChanged) }
            return .object(["duplicate": .bool(true), "receipt": project(item)])
        }
        let meeting = try args.string("meeting_id")
        var item = Receipt(id: id, tool: tool, meeting: meeting?.wholeMatch(of: /m_[0-9a-f]{64}/) != nil ? meeting : nil,
                           started: Date(), owner: owner, state: "running")
        try save(item, new: true)
        do {
            let result = try await action()
            item.state = "returned"
            item.finished = Date()
            for field in Self.references {
                if let value = result[field]?.string, UUID(uuidString: value) != nil { item.references[field] = value }
            }
            if let value = result["meeting_id"]?.string, value.wholeMatch(of: /m_[0-9a-f]{64}/) != nil {
                item.references["meeting_id"] = value
            }
            try save(item, new: false)
            guard key != nil, var response = result.object else { return result }
            response["receipt"] = project(item)
            return .object(response)
        } catch {
            item.state = "error"
            item.finished = Date()
            try? save(item, new: false)
            throw error
        }
    }
}
