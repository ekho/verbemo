import Foundation

enum BackfillScript {
    private static func prepare(_ item: inout BackfillItem, action: EventAction) -> Bool {
        let path = URL(fileURLWithPath: item.key.meeting)
        let event = item.key.event
        guard let info = try? path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true else { return false }
        let audio = event == "audio.saved" && SessionInventory.item(for: path)?.hasAudio == true
        guard let meeting = try? BackfillMeeting.current(directory: path, title: "", recordedAt: item.recordedAt,
                audioAccessible: audio, historyUnknown: false, subscriptions: [event]),
              let revision = meeting.revisions[event] else { return false }
        item.key = BackfillKey(action: action, meeting: item.key.meeting, event: event, revision: revision)
        return true
    }

    @discardableResult
    static func step(_ runID: UUID, action: EventAction, runner: BackfillRunner,
                     load: () throws -> [EventAction] = { EventAction.configured },
                     launch: (EventAction, String, URL, BackfillItem) async throws -> Int32 = { target, event, path, item in
                         guard case .parsed(let config) = Config.file() else { throw CocoaError(.fileReadUnknown) }
                         let seconds = EventAction.timeout(Config.value(.eventActionTimeout, in: config)) ?? 5
                         return try await target.launch(event, in: path, deadline: .now() + .seconds(seconds), archive: item)
                     }) async throws -> Bool {
        guard action.webhook == nil,
              let item = try runner.next(runID, action: action, prepare: { prepare(&$0, action: action) }) else { return false }
        let target: EventAction
        do {
            let matches = try load().filter { $0.id == item.key.actionID }
            guard matches.count == 1, let current = matches.first, current.webhook == nil,
                  current.enabled, current.events.contains(item.key.event),
                  current.recipientFingerprint == item.key.recipient else {
                try runner.complete(item, .review)
                return false
            }
            target = current
            if try runner.alreadyDelivered(item) {
                try runner.complete(item, .skipped("delivered"))
                return false
            }
        } catch {
            try runner.complete(item, .review)
            throw error
        }
        let outcome: BackfillOutcome
        do {
            let status = try await launch(target, item.key.event, URL(fileURLWithPath: item.key.meeting), item)
            outcome = status == 0 ? .success : .failure("exit code \(status)")
        } catch URLError.timedOut { outcome = .failure("timed out") }
        catch { outcome = .failure("Launch failed") }
        try runner.complete(item, outcome)
        return true
    }
}
