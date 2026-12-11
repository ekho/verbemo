import Foundation

struct EventAction: Codable, Equatable, Sendable {
    var name: String
    var script: String
    var events: [String]
    var enabled: Bool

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

    static func notify(_ event: String, in directory: URL) {
        for action in configured where action.enabled && action.events.contains(event) {
            Task(priority: .utility) {
                do {
                    let result = try await Subprocess.run(executable: action.script,
                        arguments: [event, directory.path], input: Data(), timeout: 5,
                        currentDirectory: directory)
                    if result.status != 0 {
                        appendSessionLog("\(action.name) (\(event)) exited with status \(result.status)", to: directory)
                    }
                } catch {
                    appendSessionLog("\(action.name) (\(event)): \(error.localizedDescription)", to: directory)
                }
            }
        }
    }
}
