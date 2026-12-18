import Foundation
import Testing
@testable import verbemo

struct BackfillHistoryTests {
    @Test(arguments: [true, false]) func completion(foreground: Bool) throws {
        let root = Home.sandbox().url
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = BackfillRunner(root: root)
        let action = EventAction(name: "demo", script: "/tool", events: ["summary.ready"], enabled: true)
        let meetings = (1...4).map { BackfillMeeting(id: String($0), title: "", recordedAt: Date(), revisions: ["summary.ready": "v"]) }
        let preview = BackfillSelection.preview(action: action, meetings: meetings, now: Date()) { _ in false }
        let id = try runner.start(action: action, preview: preview, rate: 0)
        try runner.complete(#require(try runner.next(id, action: action)), .failure("exit"))
        #expect(try runner.next(id, action: action) != nil)
        try runner.recover()
        try runner.transition(id, .retryFailed)
        let item = try #require(try runner.next(id, action: action))
        let paused = try runner.transition(id, .pause)
        #expect(paused.needsRefresh)
        let cancelling = try runner.transition(id, .cancel)
        #expect(cancelling.needsRefresh)
        let finished = try runner.complete(item, .success)
        #expect(!finished.needsRefresh)
        #expect(finished.visiblePauses.isEmpty)
        let summary = BackfillSummary(finished)
        #expect(summary.success == 1)
        #expect(summary.unknown == 1)
        #expect(summary.cancelled == 2)
        #expect(try runner.claimNotification(id, foreground: foreground) == !foreground)
        #expect(try !BackfillRunner(root: root).claimNotification(id, foreground: false))
    }
}
