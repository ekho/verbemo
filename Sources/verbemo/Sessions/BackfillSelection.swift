import Foundation

enum BackfillPeriod: Codable, Equatable, Sendable {
    case day, week, month, quarter, since(Date), all

    func start(now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .day: now.addingTimeInterval(-86400)
        case .week: now.addingTimeInterval(-7 * 86400)
        case .month: now.addingTimeInterval(-30 * 86400)
        case .quarter: now.addingTimeInterval(-90 * 86400)
        case .since(let date): calendar.startOfDay(for: date)
        case .all: nil
        }
    }
}

struct BackfillMeeting: Identifiable, Sendable {
    let id: String
    let title: String
    let recordedAt: Date?
    var revisions: [String: String]
    var historyUnknown = false

    // Only the meeting root holds current results, even while a replacement is pending.
    static func current(directory: URL, title: String, recordedAt: Date?, audioAccessible: Bool,
                        historyUnknown: Bool, subscriptions: [String]) throws -> Self {
        var revisions = [String: String]()
        for code in BackfillSelection.codes where subscriptions.contains(code) {
            guard code != "audio.saved" || audioAccessible else { continue }
            do {
                guard let revision = try TranscriptVersions.backfillRevision(code, in: directory) else { continue }
                // The transcript revision hashes raw bytes, including incomplete JSON.
                if code == "transcript.ready" {
                    let data = try Data(contentsOf: directory.appendingPathComponent("transcript.json"))
                    guard try JSONSerialization.jsonObject(with: data) is [String: Any] else { continue }
                }
                revisions[code] = revision
            } catch CocoaError.propertyListReadCorrupt, CocoaError.fileReadCorruptFile {
                continue
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch CocoaError.fileReadNoPermission {
                continue
            }
        }
        return Self(id: directory.path, title: title, recordedAt: recordedAt,
                    revisions: revisions, historyUnknown: historyUnknown)
    }
}

struct BackfillPreview: Sendable {
    var found = 0
    var missingDate = 0
    var sent = 0
    var unavailable = 0
    var historyUnknown = false
    var eligible = [BackfillMeeting]()
    var meetingCount = 0
    var events = [BackfillKey]()

    func visible(_ search: String) -> [BackfillMeeting] {
        search.isEmpty ? eligible : eligible.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }
}

enum BackfillSelection {
    static let codes = ["meeting.created", "meeting.updated", "audio.saved",
                        "transcript.ready", "speakers.ready", "summary.ready"]

    static func preview(action: EventAction, meetings: [BackfillMeeting], period: BackfillPeriod = .week,
                        repeatSent: Bool = false, excludedIDs: Set<String> = [], now: Date,
                        calendar: Calendar = .current, contains: (BackfillKey) throws -> Bool) rethrows -> BackfillPreview {
        var result = BackfillPreview()
        let start = period.start(now: now, calendar: calendar)
        let subscriptions = codes.filter { action.events.contains($0) }
        var seen = Set<String>()
        let ordered = meetings.sorted {
            ($0.recordedAt ?? .distantFuture, $0.id) < ($1.recordedAt ?? .distantFuture, $1.id)
        }
        for row in ordered where seen.insert(row.id).inserted {
            if let start {
                guard let date = row.recordedAt else { result.missingDate += 1; continue }
                guard start <= date && date <= now else { continue }
            }
            result.found += 1
            let keys = subscriptions.compactMap { code in
                row.revisions[code].map { BackfillKey(action: action, meeting: row.id, event: code, revision: $0) }
            }
            guard !keys.isEmpty else { result.unavailable += 1; continue }
            let pending = try keys.filter { try !contains($0) }
            if pending.isEmpty { result.sent += 1 }
            guard repeatSent || !pending.isEmpty else { continue }
            result.eligible.append(row)
            guard !excludedIDs.contains(row.id) else { continue }
            result.historyUnknown = result.historyUnknown || (row.historyUnknown && !pending.isEmpty)
            result.meetingCount += 1
            result.events += repeatSent ? keys : pending
        }
        return result
    }
}
