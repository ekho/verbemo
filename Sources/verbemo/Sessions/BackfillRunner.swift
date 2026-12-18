import Foundation

enum BackfillCommand {
    case pause, resume, disable, enable, recipient, cancel, redirect(EventAction), retryFailed, retry(UUID)
}

enum BackfillOutcome: Sendable {
    case success, failure(String), retry(TimeInterval), authorization, skipped(String), review
}

struct BackfillRunner {
    private static let gate = NSLock()
    static var shared: Self { Self(root: Home.current.configDirectory) }
    private let store: BackfillStore
    private let ledger: BackfillLedger
    private let clock: () -> Date

    init(root: URL, clock: @escaping () -> Date = Date.init) {
        store = BackfillStore(root: root)
        ledger = BackfillLedger(root: root)
        self.clock = clock
    }

    func alreadyDelivered(_ item: BackfillItem) throws -> Bool {
        try item.repeatRevision != item.key.revision && ledger.contains(item.key)
    }

    func runs() throws -> [BackfillRun] { try Self.gate.withLock { try store.runs() } }

    func read(_ id: UUID) throws -> BackfillRun { try Self.gate.withLock { try store.read(id) } }

    func claimNotification(_ id: UUID, foreground: Bool) throws -> Bool {
        try Self.gate.withLock {
            var run = try store.read(id)
            guard !run.active, run.completionHandled != true else { return false }
            run.completionHandled = true
            try store.save(run)
            return !foreground
        }
    }

    func start(action: EventAction, preview: BackfillPreview, rate: Int? = nil,
               repeatSent: Bool = false, period: String = "") throws -> UUID {
        try Self.gate.withLock {
            if let run = try store.runs().first(where: { $0.actionID == action.id && $0.active }) { return run.id }
            let speed = rate ?? action.backfillRate
            guard action.enabled, !preview.events.isEmpty, [0, 1, 5, 10].contains(speed),
                  preview.events.allSatisfy({ $0.actionID == action.id && $0.recipient == action.recipientFingerprint &&
                      $0.sections == action.backfillSections && action.events.contains($0.event) }) else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            let id = UUID()
            let dates = Dictionary(uniqueKeysWithValues: preview.eligible.map { ($0.id, $0.recordedAt) })
            let items = try preview.events.map { key in
                var item = BackfillItem(runID: id, key: key, recordedAt: dates[key.meeting] ?? nil)
                if repeatSent, try ledger.contains(key) { item.repeatRevision = key.revision }
                return item
            }
            try store.save(BackfillRun(id: id, actionID: action.id, name: action.name, period: period,
                                       webhook: action.webhook != nil, rate: speed, started: clock(),
                                       sections: action.backfillSections, recipient: action.recipientFingerprint, items: items))
            return id
        }
    }

    @discardableResult
    func transition(_ id: UUID, _ command: BackfillCommand) throws -> BackfillRun {
        try Self.gate.withLock {
            var run = try store.read(id)
            var discard = [UUID]()
            switch command {
            case .pause: run.pauses.insert(.manual)
            case .resume: run.pauses.subtract([.manual, .authorization, .review])
            case .recipient: run.pauses.insert(.recipient)
            case .disable: run.pauses.insert(.disabled)
            case .enable: run.pauses.remove(.disabled)
            case .cancel:
                run.cancelled = true
                for i in run.items.indices where run.items[i].state != .sending {
                    if run.items[i].hasBody { discard.append(run.items[i].deliveryID) }
                    run.items[i].hasBody = false
                    if run.items[i].state == .pending { run.items[i].finish(.cancelled) }
                }
            case .redirect(let action):
                guard action.id == run.actionID,
                      !run.items.contains(where: { $0.state == .sending }) else { return run }
                let action = action.limited(to: run.sections)
                run.recipient = action.recipientFingerprint
                run.pauses.remove(.recipient)
                for i in run.items.indices where run.items[i].state == .pending {
                    let old = run.items[i]
                    if old.hasBody { discard.append(old.deliveryID) }
                    let key = BackfillKey(action: action, meeting: old.key.meeting, event: old.key.event, revision: old.key.revision)
                    run.items[i] = BackfillItem(runID: id, key: key, recordedAt: old.recordedAt)
                }
            case .retryFailed, .retry:
                guard !run.cancelled, try !store.runs().contains(where: {
                    $0.id != id && $0.actionID == run.actionID && $0.active
                }) else { return run }
                for i in run.items.indices {
                    let old = run.items[i]
                    if case .retry(let target) = command {
                        guard old.deliveryID == target, [.failed, .unknown].contains(old.state) else { continue }
                    } else if old.state != .failed { continue }
                    if old.state == .unknown, try ledger.contains(old.key) { run.items[i].repeatRevision = old.key.revision }
                    run.items[i].state = .pending
                    run.items[i].reason = nil
                    run.items[i].deadline = nil
                    run.items[i].readyAt = nil
                }
            }
            run.updatePause(clock())
            try store.save(run)
            try discard.forEach(store.discard)
            return run
        }
    }

    // Prepare current data outside the gate. Competing claims must still match the
    // pending attempt after reloading the manifest, before any external side effect.
    func next(_ id: UUID, action: EventAction, livePending: Bool = false,
              prepare: (inout BackfillItem) throws -> Bool = { _ in true }) throws -> BackfillItem? {
        while !livePending {
            let run = try Self.gate.withLock { try store.read(id) }
            let now = clock()
            guard action.id == run.actionID, run.active, !run.cancelled, !run.paused,
                  !run.items.contains(where: { $0.state == .sending }),
                  (run.nextAt ?? .distantPast) <= now else { return nil }
            guard action.enabled else { try transition(id, .disable); return nil }
            guard var item = run.items.first(where: { $0.state == .pending &&
                (($0.readyAt ?? .distantPast) <= now || ($0.deadline ?? .distantFuture) <= now) }) else { return nil }
            if action.recipientFingerprint != item.key.recipient ||
                (item.hasBody && !item.key.sections.isSubset(of: action.backfillSections)) {
                try Self.gate.withLock {
                    var current = try store.read(id)
                    guard current.recipient == run.recipient else { return }
                    current.pauses.insert(action.recipientFingerprint != item.key.recipient ? .recipient : .review)
                    current.updatePause(clock())
                    try store.save(current)
                }
                return nil
            }
            let original = item
            let snapshot = item.hasBody ? try store.snapshot(item.deliveryID) : nil
            item.body = snapshot
            if item.attempts == 0 { item.occurredAt = now }
            if (item.deadline ?? .distantFuture) <= now { item.finish(.failed, "expired") }
            else if !action.events.contains(item.key.event) { item.finish(.skipped, "unsubscribed") }
            else if try !prepare(&item) { item.finish(.skipped, "unavailable") }
            if let snapshot {
                item.body = snapshot
                item.key = original.key
                item.occurredAt = original.occurredAt
            }
            let claimed = try Self.gate.withLock { () -> Bool? in
                var current = try store.read(id)
                let time = clock()
                guard !current.paused, !current.cancelled, (current.nextAt ?? .distantPast) <= time,
                      !current.items.contains(where: { $0.state == .sending }),
                      let i = current.items.firstIndex(where: { $0.deliveryID == original.deliveryID }),
                      current.items[i].state == .pending, current.items[i].attempts == original.attempts else { return nil }
                guard item.key.meeting == original.key.meeting, item.key.event == original.key.event,
                      item.key.actionID == action.id, item.key.recipient == current.recipient,
                      item.state != .pending || item.key.sections.isSubset(of: action.backfillSections),
                      item.key.sections.isSubset(of: current.sections) else { throw CocoaError(.fileReadNoPermission) }
                item.deadline = current.items[i].deadline
                if item.state == .pending, (item.deadline ?? .distantFuture) <= time { item.finish(.failed, "expired") }
                if item.state == .pending, try alreadyDelivered(item) {
                    item.finish(.skipped, "delivered")
                }
                if item.state == .pending {
                    item.state = .sending
                    item.attempts += 1
                    item.hasBody = item.body != nil
                    if current.webhook, item.deadline == nil { item.deadline = time.addingTimeInterval(86400) }
                    if current.rate > 0 { current.nextAt = time.addingTimeInterval(1 / Double(current.rate)) }
                }
                current.items[i] = item
                current.items[i].body = nil
                try store.save(current, snapshot: item.hasBody && !original.hasBody ? item : nil)
                if original.hasBody && !item.hasBody { try store.discard(original.deliveryID) }
                return item.state == .sending
            }
            guard let claimed else { return nil }
            if claimed { return item }
        }
        return nil
    }

    @discardableResult
    func complete(_ item: BackfillItem, _ outcome: BackfillOutcome) throws -> BackfillRun {
        try Self.gate.withLock {
            var run = try store.read(item.runID)
            guard let i = run.items.firstIndex(where: { $0.deliveryID == item.deliveryID }),
                  run.items[i].state == .sending, run.items[i].attempts == item.attempts else { return run }
            var row = run.items[i]
            let now = clock()
            switch outcome {
            case .success: try ledger.mark(row.key); row.finish(.success)
            case .failure(let reason): row.finish(.failed, reason)
            case .skipped(let reason): row.finish(.skipped, reason)
            case .retry(let delay) where run.webhook && !run.cancelled:
                row.readyAt = now.addingTimeInterval(delay)
                row.state = .pending
            case .authorization where run.cancelled: row.finish(.failed, "authorization")
            case .authorization, .review:
                if run.cancelled { row.finish(.cancelled) }
                else {
                    if case .authorization = outcome { run.pauses.insert(.authorization) }
                    else { run.pauses.insert(.review) }
                    row.state = .pending
                }
            case .retry: row.finish(.failed, "retry stopped")
            }
            if run.cancelled { row.hasBody = false }
            run.items[i] = row
            run.updatePause(now)
            try store.save(run)
            if item.hasBody && !row.hasBody { try store.discard(item.deliveryID) }
            return run
        }
    }

    func recover() throws {
        try Self.gate.withLock {
            let runs = try store.runs(scrubOrphans: true)
            for var run in runs {
                guard let i = run.items.firstIndex(where: { $0.state == .sending }) else { continue }
                let row = run.items[i]
                // A concurrent live success cannot acknowledge a script's side effects.
                if !run.webhook { run.items[i].finish(.unknown) }
                else if row.repeatRevision == nil, try ledger.contains(row.key) { run.items[i].finish(.success) }
                else if run.cancelled { run.items[i].finish(.cancelled) }
                else { run.items[i].state = .pending }
                try store.save(run)
                if row.hasBody && !run.items[i].hasBody { try store.discard(row.deliveryID) }
            }
        }
    }

    func purge(actionID: UUID) throws {
        try Self.gate.withLock {
            for run in try store.runs() where run.actionID == actionID { try store.remove(run) }
            try ledger.purge(actionID: actionID)
        }
    }

    func purge(meeting: String) throws {
        try Self.gate.withLock {
            for var run in try store.runs() {
                let deleted = run.items.filter { $0.key.meeting == meeting }
                guard !deleted.isEmpty else { continue }
                run.items.removeAll { $0.key.meeting == meeting }
                try store.save(run)
                for row in deleted where row.hasBody { try store.discard(row.deliveryID) }
            }
            try ledger.purge(meeting: meeting)
        }
    }
}

extension EventAction {
    /// New choices apply to future runs. A pending item can only lose sections.
    func limited(to sections: Set<String>) -> EventAction {
        var copy = self
        let allowed = backfillSections.intersection(sections)
        copy.webhook?.metadata = allowed.contains("metadata")
        copy.webhook?.transcript = allowed.contains("transcript")
        copy.webhook?.summary = allowed.contains("summary")
        copy.webhook?.speakers = allowed.contains("speakers")
        copy.webhook?.details = allowed.contains("metadata") && allowed.contains("details")
        copy.webhook?.calendar = allowed.contains("calendar")
        copy.webhook?.participants = allowed.contains("participants")
        return copy
    }
}
