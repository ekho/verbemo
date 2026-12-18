import Foundation

struct EventAction: Codable, Equatable, Sendable {
    var name: String
    var script: String
    var events: [String]
    var enabled: Bool
    var webhook: Webhook?
    var scriptId = UUID()
    var backfillRate = 1
    var id: UUID { webhook?.id ?? scriptId }

    private static let migrationLock = NSRecursiveLock()

    static func decode(_ raw: Any?) -> [EventAction]? {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode([EventAction].self, from: data)
    }

    static var configured: [EventAction] { configuration().actions }

    private static func configuration() -> (actions: [EventAction], seconds: Int) {
        migrationLock.withLock {
            guard case .parsed(let json) = Config.file(),
                  var raw = Config.value(.eventActions, in: json) as? [[String: Any]],
                  let actions = decode(raw) else { return ([], 5) }
            var changed = false
            for index in actions.indices where raw[index]["scriptId"] == nil {
                raw[index]["scriptId"] = actions[index].scriptId.uuidString
                changed = true
            }
            if changed && !Config.update(path: Config.Key.eventActions.path, value: raw) {
                NSLog("Unable to persist event action IDs")
            }
            return (actions, timeout(Config.value(.eventActionTimeout, in: json)) ?? 5)
        }
    }

    static func save(_ actions: [EventAction]) -> Bool {
        guard let data = try? JSONEncoder().encode(actions),
              let value = try? JSONSerialization.jsonObject(with: data) else { return false }
        let removed = Set(configured.map(\.id)).subtracting(actions.map(\.id))
        guard Config.update(path: Config.Key.eventActions.path, value: value) else { return false }
        for id in removed {
            do { try BackfillRunner.shared.purge(actionID: id) }
            catch { NSLog("Unable to clear event history: %@", error.localizedDescription) }
        }
        return true
    }

    static func notify(_ event: String, in directory: URL, artifacts: URL? = nil) {
        _ = start(event, in: directory, artifacts: artifacts)
    }

    struct Pending: Sendable {
        let group: DispatchGroup
        let deadline: DispatchTime

        func wait() { _ = group.wait(timeout: deadline) }
    }

    static func timeout(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              (1...600).contains(number.doubleValue), number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.intValue
    }

    func launch(_ event: String, in directory: URL, deadline: DispatchTime, archive: BackfillItem? = nil) async throws -> Int32 {
        var environment = ProcessInfo.processInfo.environment
        if let archive {
            environment["VERBEMO_BACKFILL"] = "1"
            environment["VERBEMO_BACKFILL_ID"] = archive.runID.uuidString
            environment["VERBEMO_DELIVERY_ID"] = archive.deliveryID.uuidString
            environment["VERBEMO_OCCURRED_AT"] = archive.occurredAt.ISO8601Format()
            environment["VERBEMO_MEETING_RECORDED_AT"] = archive.recordedAt?.ISO8601Format()
        }
        let now = DispatchTime.now()
        guard now < deadline else { throw URLError(.timedOut) }
        let remaining = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9
        return try await Subprocess.run(executable: script, arguments: [event, directory.path],
            input: Data(), timeout: remaining, environment: environment, currentDirectory: directory,
            absoluteDeadline: deadline).status
    }

    static func start(_ event: String, in directory: URL, artifacts: URL? = nil) -> Pending {
        do { try TranscriptVersions.recordBackfillRevision(event, in: directory) }
        catch { appendSessionLog("Unable to save event revision", to: directory, file: "transcribe.log") }
        let group = DispatchGroup()
        // Reading settings and persisting legacy IDs must not consume the shared script timeout.
        let (actions, seconds) = configuration()
        let deadline = DispatchTime.now() + .seconds(seconds)
        let logDirectory = event == "meeting.before_delete" ? Home.current.configDirectory : directory
        let logFile = event == "meeting.before_delete" ? "event-actions.log" : "transcribe.log"
        let occurrence = UUID()
        let occurred = Date()
        for action in actions where action.enabled && action.events.contains(event) {
            if let hook = action.webhook {
                var row = WebhookDelivery(id: UUID(), handler: hook.id, meeting: directory.path, event: event,
                                          created: occurred, next: occurred)
                do {
                    let revision = try? TranscriptVersions.backfillRevision(event, in: directory, artifacts: artifacts)
                    let body = try hook.snapshot(event, occurrence, row.id, occurred, directory, artifacts ?? directory)
                    if let revision, revision == (try? TranscriptVersions.backfillRevision(event, in: directory, artifacts: artifacts)) {
                        row.captured = BackfillKey(action: action, meeting: directory.path, event: event, revision: revision)
                    }
                    try WebhookQueue.shared.enqueue(row, body: body)
                } catch {
                    appendSessionLog("Webhook snapshot could not be saved", to: logDirectory, file: logFile)
                }
                continue
            }
            group.enter()
            Task(priority: .utility) {
                defer { group.leave() }
                do {
                    let revision = try? TranscriptVersions.backfillRevision(event, in: directory, artifacts: artifacts)
                    let status = try await action.launch(event, in: directory, deadline: deadline)
                    if status != 0 {
                        appendSessionLog("\(action.name) (\(event)) exited with status \(status)", to: logDirectory, file: logFile)
                    } else if let revision {
                        try BackfillLedger.shared.markLive(BackfillKey(action: action, meeting: directory.path, event: event, revision: revision))
                    }
                } catch {
                    let reason = (error as? URLError)?.code == .timedOut ? "timed out" : error.localizedDescription
                    appendSessionLog("\(action.name) (\(event)): \(reason)", to: logDirectory, file: logFile)
                }
            }
        }
        return Pending(group: group, deadline: deadline)
    }
}

extension EventAction {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        script = try values.decode(String.self, forKey: .script)
        events = try values.decode([String].self, forKey: .events)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        webhook = try values.decodeIfPresent(Webhook.self, forKey: .webhook)
        scriptId = try values.decodeIfPresent(UUID.self, forKey: .scriptId) ?? UUID()
        backfillRate = try values.decodeIfPresent(Int.self, forKey: .backfillRate) ?? 1
    }
}
