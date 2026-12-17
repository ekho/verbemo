import Foundation

struct EventAction: Codable, Equatable, Sendable {
    var name: String
    var script: String
    var events: [String]
    var enabled: Bool
    var webhook: Webhook?

    static func decode(_ raw: Any?) -> [EventAction]? {
        guard let raw, JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode([EventAction].self, from: data)
    }

    static var configured: [EventAction] {
        guard case .parsed(let json) = Config.file() else { return [] }
        return decode(Config.value(.eventActions, in: json)) ?? []
    }

    static func save(_ actions: [EventAction]) -> Bool {
        guard let data = try? JSONEncoder().encode(actions),
              let value = try? JSONSerialization.jsonObject(with: data) else { return false }
        return Config.update(path: Config.Key.eventActions.path, value: value)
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

    static func start(_ event: String, in directory: URL, artifacts: URL? = nil) -> Pending {
        let group = DispatchGroup()
        guard case .parsed(let config) = Config.file() else { return Pending(group: group, deadline: .now()) }
        let seconds = timeout(Config.value(.eventActionTimeout, in: config)) ?? 5
        let deadline = DispatchTime.now() + .seconds(seconds)
        let actions = decode(Config.value(.eventActions, in: config)) ?? []
        let logDirectory = event == "meeting.before_delete" ? Home.current.configDirectory : directory
        let logFile = event == "meeting.before_delete" ? "event-actions.log" : "transcribe.log"
        let occurrence = UUID()
        let occurred = Date()
        for action in actions where action.enabled && action.events.contains(event) {
            if let hook = action.webhook {
                let row = WebhookDelivery(id: UUID(), handler: hook.id, meeting: directory.path, event: event,
                                          created: occurred, next: occurred)
                do {
                    let body = try hook.snapshot(event, occurrence, row.id, occurred, directory, artifacts ?? directory)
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
                    let now = DispatchTime.now()
                    guard now < deadline else { throw URLError(.timedOut) }
                    let remaining = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9
                    let result = try await Subprocess.run(executable: action.script,
                        arguments: [event, directory.path], input: Data(), timeout: remaining,
                        currentDirectory: directory, absoluteDeadline: deadline)
                    if result.status != 0 {
                        appendSessionLog("\(action.name) (\(event)) exited with status \(result.status)", to: logDirectory, file: logFile)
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
