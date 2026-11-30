import AppKit
import Testing
import KTalkIntegration
@testable import verbemo

@Suite(.serialized) @MainActor
struct KTalkSettingsTests {
    @Test(.freshHome, .speaking(.russian))
    func russianPageMovesExistingControlsAndKeepsTheirValues() throws {
        try page(title: "Интеграция с KTalk")
    }
    @Test(.freshHome, .speaking(.english))
    func englishPageMovesExistingControlsAndKeepsTheirValues() throws {
        try page(title: "KTalk integration")
    }
    private func page(title: String) throws {
        Config.update(path: ["call_integrations", "ktalk", "enabled"], value: true)
        Config.update(path: ["call_integrations", "ktalk", "space_url"], value: "https://synthetic.ktalk.ru")
        let destination = try #require(ApplicationNavigationState.Destination(rawValue: "ktalk"))
        #expect(destination.title == title)
        let app = ApplicationWindow()
        defer { _ = app.stopForTermination() }
        app.navigate(destination)
        let content = app.settings.content(for: destination)
        for entry in SettingsSchema.sections.flatMap(\.entries) where entry.path.first == "call_integrations" {
            #expect(SettingsPage.destination(for: entry.path) == destination)
            #expect(!entry.needsRestart)
            let key = entry.path.joined(separator: ".")
            let control = try #require(content.allDescendants.first { $0.identifier?.rawValue == key })
            #expect(!control.isHiddenOrHasHiddenAncestor)
            #expect(!app.settings.content(for: .general).allDescendants.contains { $0.identifier?.rawValue == key })
        }
        #expect(Config.ktalkIntegration().enabled)
        #expect(Config.ktalkIntegration().space == "https://synthetic.ktalk.ru")
    }

    @Test(.freshHome, .speaking(.russian)) func connectionStatusIsVisibleAndActionableBeforeACall() throws {
        let app = ApplicationWindow()
        defer { _ = app.stopForTermination() }
        let page = app.settings.content(for: .ktalk)
        let label = try #require(page.allDescendants.first { $0.identifier?.rawValue == "ktalk.status" } as? NSTextField)
        let launch = try #require(page.allDescendants.first { $0.identifier?.rawValue == "ktalk.launch" } as? NSButton)
        app.navigate(.ktalk)
        let bar = try #require(app.panel.contentView?.allDescendants.first { $0 is ActivityStatusBar } as? ActivityStatusBar)
        app.panel.orderFront(nil)
        defer { app.panel.orderOut(nil) }
        let badge = try #require(bar.allDescendants.first { $0.identifier?.rawValue == "activity.ktalk-connection" } as? NSButton)
        var destination: ApplicationNavigationState.Destination?
        bar.onAccess = { destination = $0 }
        for state in [KTalkConnection.portClosed, .waitingForSpace, .connected, .portConflict] {
            app.settings.updateKTalkStatus(state.detail, connection: state)
            bar.updateAccess(.init(microphone: .denied, systemAudio: nil, calendar: nil, ktalk: state))
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                app.panel.appearance = NSAppearance(named: appearance)
                app.panel.setContentSize(.init(width: 760, height: 640))
                app.panel.contentView?.layoutSubtreeIfNeeded()
                let frame = badge.convert(badge.bounds, to: bar)
                #expect(frame.width > 0 && frame.minX >= 0 && frame.maxX <= bar.bounds.width)
                #expect(badge.acceptsFirstResponder)
            }
            #expect(label.stringValue == state.detail)
            #expect(!badge.isHidden && badge.accessibilityLabel() == state.detail)
            #expect(badge.title == "KTalk")
            #expect(launch.isHidden == (state != .portClosed))
            #expect(badge.contentTintColor == (state == .connected ? .systemGreen : .systemOrange))
        }
        #expect(badge.sendAction(badge.action, to: badge.target))
        #expect(destination == .ktalk)
        app.settings.updateKTalkStatus(KTalkConnection.portClosed.detail, connection: .portClosed, blocked: true)
        #expect(!launch.isEnabled)
        bar.updateAccess(.init(microphone: .denied, systemAudio: nil, calendar: nil))
        #expect(badge.isHidden)
    }

    @Test func managedLaunchRechecksTheListenerAndNeverRestartsOnItsOwn() async {
        for (state, restart, finalState, busy, expected) in [
            (KTalkConnection.portClosed, false, KTalkConnection.notRunning, false, [String]()),
            (.portClosed, true, .notRunning, false, ["quit", "open"]),
            (.portClosed, true, .notRunning, true, []),
            (.portConflict, true, .portConflict, false, []),
            (.portClosed, true, .portConflict, false, ["quit"]),
            (.notRunning, false, .notRunning, false, ["open"])
        ] {
            var actions: [String] = []
            var results = [state, finalState]
            do {
                try await KTalkSetup.launch(restart: restart, allowed: { !busy },
                    inspect: { results.removeFirst() }, quit: { actions.append("quit") }, open: { actions.append("open") })
                #expect(expected.last == "open")
            } catch { #expect(expected.last != "open") }
            #expect(actions == expected)
        }
    }

    @Test(.freshHome) func monitorAppliesChangesWithoutRestart() async {
        let monitor = CallIntegrationMonitor()
        monitor.reloadConfiguration()
        #expect(monitor.connection == nil)
        Config.update(path: Config.Key.ktalkEnabled.path, value: true)
        monitor.reloadConfiguration()
        #expect(monitor.connection == .checking)
        Config.update(path: Config.Key.ktalkEnabled.path, value: nil)
        monitor.reloadConfiguration()
        #expect(monitor.connection == nil && monitor.observations.isEmpty)
        await monitor.stop()
    }

    @Test(.freshHome) func directReadinessDoesNotWarnAboutUnusedDevices() throws {
        let bar = ActivityStatusBar()
        bar.updateAccess(.init(microphone: .denied, systemAudio: nil, calendar: nil, directCallReady: true))
        for id in ["activity.microphone-access", "activity.system-access"] {
            let control = try #require(bar.allDescendants.first { $0.identifier?.rawValue == id } as? NSButton)
            #expect(control.contentTintColor != .systemOrange)
        }
    }

    @Test(.freshHome, .speaking(.russian)) func failedCaptureRemainsActionableAfterASR() throws {
        let dir = try SessionFixture.make(meta: ["capture_failure": "Allow microphone access"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try #require(SessionInventory.item(for: dir))
        let attention = try #require(MeetingPresentation.attention(for: item))
        #expect(attention.problems.contains { $0.contains("Запись неполная") })
    }
}
