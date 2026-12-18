import Foundation
import Testing
@testable import verbemo

struct BackfillSelectionTests {
    let now = Date(timeIntervalSince1970: 1_710_093_600)
    let action = EventAction(name: "demo", script: "/tool", events: ["transcript.ready", "summary.ready"], enabled: true)

    @Test func totalsAndSelection() throws {
        let meetings = (0..<147).map { i in
            var revisions = [String:String]()
            if i < 142 { revisions["transcript.ready"] = "t" }
            if (82..<116).contains(i) { revisions["summary.ready"] = "s" }
            return BackfillMeeting(id: String(i), title: "Test", recordedAt: now, revisions: revisions)
        }
        let preview = BackfillSelection.preview(action: action, meetings: meetings, now: now) { Int($0.meeting)! < 82 }
        #expect(preview.found == 147 && preview.sent == 82 && preview.unavailable == 5)
        #expect(preview.meetingCount == 60 && preview.events.count == 94)
        let reduced = BackfillSelection.preview(action: action, meetings: meetings, excludedIDs: ["82"], now: now) { Int($0.meeting)! < 82 }
        #expect(reduced.meetingCount == 59 && reduced.events.count == 92 && reduced.eligible.count == 60)
    }

    @Test func partialAndScope() throws {
        let root = Home.sandbox().url
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = BackfillLedger(root: root)
        var hook = action
        hook.webhook = Webhook(url: "https://example.invalid")
        hook.webhook?.summary = false
        let meeting = BackfillMeeting(id: "a", title: "", recordedAt: now,
                                      revisions: ["transcript.ready":"t", "summary.ready":"s"], historyUnknown: true)
        func preview(_ repeatSent: Bool = false) throws -> BackfillPreview {
            try BackfillSelection.preview(action: hook, meetings: [meeting], repeatSent: repeatSent, now: now, contains: ledger.contains)
        }
        try ledger.mark(BackfillKey(action: hook, meeting: "a", event: "transcript.ready", revision: "t"))
        #expect(try preview().events.map(\.event) == ["summary.ready"])
        #expect(try preview().historyUnknown)
        #expect(try preview(true).events.count == 2)
        hook.webhook?.summary = true
        #expect(try preview().events.count == 2)
        for key in try preview().events { try ledger.mark(key) }
        hook.webhook?.summary = false
        #expect(try preview().events.isEmpty)
    }

    @Test func evidence() throws {
        let root = Home.sandbox().url
        defer { try? FileManager.default.removeItem(at: root) }
        var all = action
        all.events += ["meeting.created","meeting.updated","audio.saved","speakers.ready","processing.failed","meeting.before_delete"]
        func keys(_ audio: Bool) throws -> [BackfillKey] {
            var row = try BackfillMeeting.current(directory: root, title: "", recordedAt: now, audioAccessible: audio, historyUnknown: false, subscriptions: all.events)
            row.revisions["processing.failed"] = "x"
            row.revisions["meeting.before_delete"] = "x"
            return BackfillSelection.preview(action: all, meetings: [row], now: now) { _ in false }.events
        }
        let archive = root.appendingPathComponent("transcripts/old")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: archive.appendingPathComponent("transcript.json"))
        #expect(try keys(false).map(\.event) == ["meeting.created"])
        try TranscriptVersions.recordBackfillRevision("meeting.updated", in: root)
        try Data(#"{"segments":[{"speaker":"A"}]}"#.utf8).write(to: root.appendingPathComponent("transcript.json"))
        try Data("ok".utf8).write(to: root.appendingPathComponent("summary.md"))
        let ready = try keys(true)
        #expect(Set(ready.map(\.event)) == Set(all.events.prefix(6)))
        try Data("{}".utf8).write(to: root.appendingPathComponent("transcribe.requested"))
        #expect(try keys(true) == ready)
        try Data("{".utf8).write(to: root.appendingPathComponent("transcript.json"))
        #expect(try keys(false).map(\.event) == ["meeting.created", "meeting.updated", "summary.ready"])
        all.events = ["summary.ready"]
        #expect(try keys(false).map(\.event) == ["summary.ready"])
    }

    @Test func periods() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let midnight = try #require(ISO8601DateFormatter().date(from: "2024-03-10T05:00:00Z"))
        let end = midnight.addingTimeInterval(12 * 3600)
        func ids(_ period: BackfillPeriod, _ start: Date) -> [String] {
            let dates: [Date?] = [end, start, nil, start.addingTimeInterval(-1), end.addingTimeInterval(1), start]
            let rows = dates.enumerated().map { BackfillMeeting(id: String($0), title: "", recordedAt: $1, revisions: ["summary.ready":"s"]) }
            let p = BackfillSelection.preview(action: action, meetings: rows, period: period, now: end, calendar: calendar) { _ in false }
            #expect(p.missingDate == (period == .all ? 0 : 1))
            return p.events.map(\.meeting)
        }
        for (period, days) in [(BackfillPeriod.day,1),(.week,7),(.month,30),(.quarter,90)] {
            #expect(ids(period, end.addingTimeInterval(-86400 * Double(days))) == ["1","5","0"])
        }
        #expect(ids(.since(end), midnight) == ["1","5","0"])
        #expect(ids(.all, midnight) == ["3","1","5","0","4","2"])
    }
}
