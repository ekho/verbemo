import AppKit
import Testing
@testable import verbemo

struct BackfillDialogTests {
    @Test func routingAfterSave() {
        let action = EventAction(name: "demo", script: "/tool", events: ["summary.ready"], enabled: true)
        var previous = action
        previous.enabled = false
        #expect(BackfillOffer.route(nil, nil) == .none)
        #expect(BackfillOffer.route(nil, action) == .offer)
        #expect(BackfillOffer.route(previous, action) == .offer)
        #expect(BackfillOffer.route(action, action) == .none)
        #expect(BackfillOffer.route(previous, action, active: true, empty: true) == .existing)
        #expect(BackfillOffer.route(nil, action, empty: true) == .none)
        #expect(BackfillOffer.route(action, action, empty: true, manual: true) == .offer)
        #expect(!BackfillPreview().canConfirm)
        previous = action
        previous.script = "/old"
        #expect(BackfillOffer.route(previous, action) == .offer)
        #expect(action.enabled)
    }

    @Test(.freshHome) @MainActor func dismissAfterSwitch() async throws {
        let root = Config.resolveRoot(cliOverride: nil).appendingPathComponent("Synthetic")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("meta.json"))
        let action = EventAction(name: "demo", script: "/tool", events: ["meeting.created"], enabled: false)
        try #require(EventAction.save([action]))
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                            styleMask: [.titled], backing: .buffered, defer: false)
        let editor = EventActionsControl(frame: host.contentView?.bounds ?? .zero)
        host.contentView = editor
        host.orderFront(nil)
        defer { host.orderOut(nil) }
        let toggle = try #require(editor.allDescendants.compactMap { $0 as? NSSwitch }.first)
        toggle.state = .on
        try #require(toggle.sendAction(toggle.action, to: toggle.target))
        for _ in 0..<150 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
        let sheet = try #require(host.attachedSheet)
        host.endSheet(sheet)
        editor.refresh()
        #expect(EventAction.configured.first?.enabled == true)
        #expect(try BackfillRunner.shared.runs().isEmpty)
    }

    @Test(.freshHome) func redirectPreservesPauseAndScope() throws {
        let runner = BackfillRunner.shared
        let now = Date()
        let action = EventAction(name: "demo", script: "", events: ["meeting.created"], enabled: true,
                                 webhook: Webhook(url: "https://example.invalid"))
        let row = BackfillMeeting(id: "test", title: "", recordedAt: now, revisions: ["meeting.created": "1"])
        let preview = BackfillSelection.preview(action: action, meetings: [row], now: now) { _ in false }
        let id = try runner.start(action: action, preview: preview)
        var changed = action
        changed.webhook?.summary = true
        #expect(BackfillOffer.route(action, changed) == .offer)
        #expect(BackfillOffer.route(changed, action) == .none)
        changed.webhook?.url = "https://new.invalid"
        try runner.transition(id, .pause)
        try runner.transition(id, .recipient)
        let redirected = try runner.transition(id, .redirect(changed))
        #expect(redirected.pauses == [.manual])
        #expect(redirected.recipient == changed.recipientFingerprint)
        #expect(redirected.items.first?.key.sections == action.backfillSections)
        try runner.transition(id, .resume)
        #expect(try runner.next(id, action: changed) != nil)
    }
}
