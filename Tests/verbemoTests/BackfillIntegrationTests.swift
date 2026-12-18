import Darwin
import Foundation
import Testing
@testable import verbemo

struct BackfillIntegrationTests {
    @Test func interruptedScriptDoesNotRepeatSideEffect() async throws {
        let root = Home.sandbox().url
        let folder = root.appendingPathComponent("real folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("run.sh")
        let marker = folder.appendingPathComponent("marker")
        let body = """
        #!/bin/sh
        echo "$1 $VERBEMO_DELIVERY_ID" >> "$2/marker"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let action = EventAction(name: "demo", script: script.path, events: ["meeting.created"], enabled: true)
        let now = Date()
        let meeting = try BackfillMeeting.current(directory: folder, title: "", recordedAt: now, audioAccessible: false,
                                                  historyUnknown: false, subscriptions: action.events)
        let preview = BackfillSelection.preview(action: action, meetings: [meeting], now: now) { _ in false }
        let runner = BackfillRunner(root: root)
        let run = try runner.start(action: action, preview: preview, rate: 0)
        let item = try #require(try runner.next(run, action: action))
        try #require(try runner.read(run).items.first?.state == .sending)
        let code = try await action.launch(item.key.event, in: folder, deadline: .now() + 5, archive: item)
        try #require(code == 0)
        let expected = "meeting.created \(item.deliveryID.uuidString)\n"
        try #require(try String(contentsOf: marker, encoding: .utf8) == expected)

        // Simulate exit after the side effect, before runner.complete records the outcome.
        let restored = BackfillRunner(root: root)
        try restored.recover()
        let sent = try await BackfillScript.step(run, action: action, runner: restored, load: { [action] }) {
            try await $0.launch($1, in: $2, deadline: .now() + 5, archive: $3)
        }
        #expect(!sent)
        #expect(try restored.read(run).items.first?.state == .unknown)
        #expect(try String(contentsOf: marker, encoding: .utf8) == expected)
    }

    @Test(arguments: [false, true])
    func selectedActionOnly(loseFirstResponse: Bool) async throws {
        let root = Home.sandbox().url
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { Darwin.close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        try withUnsafeMutablePointer(to: &address) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(Darwin.bind(listener, $0, size) == 0)
                try #require(getsockname(listener, $0, &size) == 0)
            }
        }
        try #require(listen(listener, 4) == 0)
        func action(_ path: String) -> EventAction {
            let url = "http://127.0.0.1:\(address.sin_port.bigEndian)/\(path)"
            return EventAction(name: path, script: "", events: ["transcript.ready", "summary.ready"], enabled: true,
                               webhook: Webhook(url: url, metadata: false, summary: true))
        }
        let original = action("target")
        let other = action("other")
        var target = original
        var now = Date()
        let summary = root.appendingPathComponent("summary.md")
        try Data(#"{"segments":[{"text":"private"}]}"#.utf8).write(to: root.appendingPathComponent("transcript.json"))
        try Data("selected".utf8).write(to: summary)
        let ledger = BackfillLedger(root: root)
        let runner = BackfillRunner(root: root, clock: { now })
        let queue = WebhookQueue(root: root.appendingPathComponent("webhooks"))
        func preview(_ action: EventAction) throws -> BackfillPreview {
            let meeting = try BackfillMeeting.current(directory: root, title: "", recordedAt: now, audioAccessible: false,
                                                      historyUnknown: false, subscriptions: action.events)
            return try BackfillSelection.preview(action: action, meetings: [meeting], now: now, contains: ledger.contains)
        }
        let run = try runner.start(action: target, preview: preview(target), rate: 0)
        target.webhook?.transcript = true
        func send(drop: Bool) async throws -> Data {
            async let response = Self.receive(listener, drop: drop)
            let sent = try await queue.step(run, action: target, runner: runner, load: { [other, target] })
            try #require(sent)
            return try await response
        }
        let first = try await send(drop: loseFirstResponse)
        let second = try await send(drop: false)
        if loseFirstResponse {
            now.addTimeInterval(120)
            let retry = try await send(drop: false)
            #expect(first == retry)
        }
        let more = try await queue.step(run, action: target, runner: runner, load: { [other, target] })
        #expect(!more)
        var ids = Set<String>()
        var events = Set<String>()
        for body in [first, second] {
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["backfill"] as? Bool == true)
            #expect(json["backfill_id"] as? String == run.uuidString.lowercased())
            ids.insert(try #require(json["delivery_id"] as? String))
            events.insert(try #require(json["event"] as? String))
            #expect(json["data"] as? [String: String] == ["summary": "selected"])
        }
        #expect(ids.count == 2)
        #expect(events == Set(target.events))
        #expect(try preview(other).events.count == 2)
        #expect(try preview(target).events.count == 2)
        #expect(try preview(original).events.isEmpty)
        try Data("changed".utf8).write(to: summary)
        #expect(try preview(original).events.map(\.event) == ["summary.ready"])
    }

    private static func receive(_ listener: Int32, drop: Bool) async throws -> Data {
        try await DedicatedThread.run("test backfill receiver") {
            func waitReadable(_ fd: Int32) throws {
                var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&item, 1, 10000) == 1 else { throw URLError(.timedOut) }
            }
            try waitReadable(listener)
            let client = accept(listener, nil, nil)
            try #require(client >= 0)
            defer { Darwin.close(client) }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var request = Data()
            while request.count < 65536 {
                try waitReadable(client)
                let count = Darwin.read(client, &buffer, buffer.count)
                try #require(count > 0)
                request.append(contentsOf: buffer.prefix(count))
                guard let end = request.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let headers = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                #expect(headers.first == "POST /target HTTP/1.1")
                let field = try #require(headers.first { $0.lowercased().hasPrefix("content-length:") })
                let length = try #require(Int(field.dropFirst(15).trimmingCharacters(in: .whitespaces)))
                let body = request[end.upperBound...]
                guard body.count >= length else { continue }
                if !drop {
                    let reply = Array("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8)
                    try #require(Darwin.send(client, reply, reply.count, 0) == reply.count)
                }
                return Data(body)
            }
            throw URLError(.dataLengthExceedsMaximum)
        }
    }
}
