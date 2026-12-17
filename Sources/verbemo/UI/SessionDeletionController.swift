import AppKit

/// Keep the folder claimed until Undo expires and Finder has moved it safely.
@MainActor
final class SessionDeletionController {
    typealias Recycle = (URL, @escaping @MainActor @Sendable (Error?) -> Void) -> Void
    private struct Pending {
        let dir: URL
        let task: Task<Void, Never>
        let completion: (Result<Void, Error>) -> Void
    }
    private let delay: TimeInterval
    private let recycle: Recycle
    private var pending: [UUID: Pending] = [:]
    private var recycling: Set<URL> = []
    private var accepting = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var pendingCount: Int { pending.count }
    var hasWork: Bool { !pending.isEmpty || !recycling.isEmpty }
    func isPending(_ dir: URL) -> Bool { recycling.contains(dir) || pending.values.contains { $0.dir == dir } }

    init(delay: TimeInterval = 6.5, recycle: @escaping Recycle = { dir, completion in
        SessionDeletionController.moveToTrash(dir) { destination, error in
            if let destination { SessionClaim.release(destination) }
            completion(error)
        }
    }) {
        self.delay = delay
        self.recycle = recycle
    }

    /// Finder retains the original location for Put Back; never fall back to permanent deletion.
    static func moveToTrash(_ url: URL, completion: @escaping @MainActor @Sendable (URL?, Error?) -> Void) {
        NSWorkspace.shared.recycle([url]) { destinations, error in
            Task { @MainActor in
                completion(destinations[url], error ?? (destinations[url] == nil ? CocoaError(.fileWriteUnknown) : nil))
            }
        }
    }

    @discardableResult
    func schedule(_ dir: URL, completion: @escaping (Result<Void, Error>) -> Void) throws -> UUID {
        guard accepting else { throw CancellationError() }
        guard !FileManager.default.fileExists(atPath: dir.appendingPathComponent(".recording.json").path) else {
            throw CocoaError(.fileLocking)
        }
        try SessionClaim.acquire(dir, stage: .finish)
        let id = UUID()
        let task = Task { [weak self, delay] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.commit(id)
        }
        pending[id] = Pending(dir: dir, task: task, completion: completion)
        return id
    }

    @discardableResult
    func undo(_ id: UUID) -> Bool {
        guard let item = pending.removeValue(forKey: id) else { return false }
        item.task.cancel()
        SessionClaim.release(item.dir)
        return true
    }

    func commit(_ id: UUID) {
        guard let item = pending.removeValue(forKey: id) else { return }
        item.task.cancel()
        recycling.insert(item.dir)
        let actions = EventAction.start("meeting.before_delete", in: item.dir)
        if actions.group.wait(timeout: .now()) == .success {
            finishRecycling(item)
        } else {
            Task {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async { actions.wait(); continuation.resume() }
                }
                finishRecycling(item)
            }
        }
    }

    private func finishRecycling(_ item: Pending) {
        recycle(item.dir) { [weak self] error in
            if error == nil { WebhookQueue.shared.purge(meeting: item.dir) }
            SessionClaim.release(item.dir)
            self?.recycling.remove(item.dir)
            item.completion(error.map { .failure($0) } ?? .success(()))
            if let self, self.recycling.isEmpty {
                let waiting = self.waiters
                self.waiters.removeAll()
                for waiter in waiting { waiter.resume() }
            }
        }
    }

    func stopForTermination() -> Task<Void, Never> {
        accepting = false
        cancelAll()
        return Task {
            await withCheckedContinuation { continuation in
                if recycling.isEmpty { continuation.resume() }
                else { waiters.append(continuation) }
            }
        }
    }

    func cancelAll() { for id in Array(pending.keys) { undo(id) } }
}
