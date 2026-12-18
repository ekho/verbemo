import Foundation

private final class NoWebhookRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Webhook: Codable, Equatable, Sendable {
    var id = UUID()
    var url = ""
    var auth = "none"
    var field = "Authorization"
    var credential: UUID?

    var validAuth: Bool {
        switch auth {
        case "none": return true
        case "basic": return !field.isEmpty && !field.contains(":") && !field.contains(where: { $0.isNewline })
        case "header":
            return field.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil &&
                !["host", "content-length", "content-type", "transfer-encoding", "connection"].contains(field.lowercased())
        default: return false
        }
    }

    func authorization(_ input: String?) throws -> (String, String)? {
        guard validAuth else { throw URLError(.badURL) }
        if auth == "none" { return nil }
        let value = try input ?? WebhookSecrets.read(credential)
        guard !value.isEmpty, !value.contains(where: { $0.isNewline }) else { throw URLError(.userAuthenticationRequired) }
        if auth == "basic" { return ("Authorization", "Basic " + Data((field + ":" + value).utf8).base64EncodedString()) }
        return (field, value)
    }

    var metadata = true
    var transcript = false
    var speakers = false
    var summary = false
    // Missing keys in previously saved actions must stay off.
    var details: Bool?
    var calendar: Bool?
    var participants: Bool?

    func snapshot(_ event: String, _ occurrence: UUID, _ delivery: UUID, _ date: Date,
                  _ directory: URL, _ artifacts: URL, test: Bool = false, archive: BackfillItem? = nil) throws -> Data {
        func read(_ root: URL, _ name: String) -> Data? {
            let path = root.appendingPathComponent(name)
            guard !test, (try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                $0.isRegularFile == true && $0.isSymbolicLink != true
            }) == true else { return nil }
            return try? Data(contentsOf: path)
        }
        func object(_ root: URL, _ name: String) -> [String: Any] {
            guard let data = read(root, name) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        let extended = (metadata && details == true) || calendar == true || participants == true
        let saved = object(directory, "meta.json")
        let meta = saved.isEmpty && extended ? object(directory, ".recording.json") : saved
        let rawCalendar = test ? Webhook.demoCalendar : meta["calendar"] as? [String: Any]
        let people = rawCalendar.flatMap(MeetingCalendarMetadata.init)?.participants ?? []
        let ids = Set(people.map(\.id))
        let bytes = transcript || extended ? read(artifacts, "transcript.json") : nil
        let document = bytes.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let segments = test ? [["start_ms": 0, "end_ms": 1000, "text": "Hello", "speaker": "me"]] :
            document?["segments"] as? [[String: Any]]
        let namesFile = speakers || extended ? object(artifacts, "speakers.json") : [:]
        var names = namesFile["names"] as? [String: String]
        var links = namesFile["participantIds"] as? [String: String] ?? [:]
        if extended, let entries = namesFile["speakers"] as? [String: [String: Any]] {
            var display = names ?? [:]
            for (label, entry) in entries {
                display[label] = display[label] ?? entry["name"] as? String
                links[label] = links[label] ?? entry["participantID"] as? String ?? entry["participant_id"] as? String
            }
            names = display
        }
        if test { names = ["me": "Alex"]; links = ["me": "mailto:alex@example.com"] }
        let labels = segments?.map { $0["speaker"] as? String ?? "" } ?? []
        func known(_ label: String) -> Bool {
            !label.isEmpty && label != "?" && !label.hasSuffix(" ?")
        }
        let observed = Set(labels.filter(known))
        links = links.filter { observed.contains($0.key) && ids.contains($0.value) }
        var data: [String: Any] = [:]
        if calendar == true { data["calendar"] = rawCalendar.map(Self.calendarFields) as Any? ?? NSNull() }
        if participants == true {
            data["participants"] = people.map { person -> [String: Any] in
                ["participant_id": person.id, "name": person.name, "email": person.email as Any,
                 "organizer": person.organizer as Any, "speaker_ids": links.filter { $0.value == person.id }.keys.sorted()]
            }
        }
        if transcript {
            data["transcript"] = segments?.enumerated().map { index, segment -> [String: Any] in
                var row = segment.filter { ["start_ms", "end_ms", "text", "speaker"].contains($0.key) }
                let label = labels[index]
                row["segment_index"] = index
                if speakers { row["speaker_name"] = (known(label) ? names?[label] : nil) as Any }
                if participants == true { row["participant_id"] = links[label] as Any }
                return row
            } as Any? ?? NSNull()
        }
        if summary {
            let text = read(artifacts, "summary.md").flatMap { String(data: $0, encoding: .utf8) }
            data["summary"] = test ? "Demo summary" : (text as Any? ?? NSNull())
        }
        if speakers { data["speakers"] = names as Any? ?? NSNull() }
        if metadata {
            let id = test ? "demo" : directory.lastPathComponent
            var fields: [String: Any] = ["id": id, "title": test ? "Demo" : saved["title"] as? String ?? id]
            if details == true {
                var version: String?
                // Only attach a version when MCP inspected the exact bytes projected above.
                if let bytes, let file = try? MCPFiles.Directory.root(artifacts).file("transcript.json"),
                   let parsed = try? MCPTextArtifacts.Transcript(file: file, check: {}),
                   parsed.rawHash == MCPContract.hash(bytes) {
                    version = try? parsed.versionID(timeline: read(artifacts, "diarization.json"))
                }
                let source = meta["trigger"] as? String
                let start = meta["started"] as? String
                let uncertain = labels.isEmpty || labels.contains("them") || labels.contains("speaker")
                let complete = labels.allSatisfy { links[$0] != nil }
                let versionMeta = directory == artifacts ? meta : object(artifacts, "meta.json")
                fields["meeting_id"] = test ? "m_demo" : MCPContract.meetingID(root: directory.deletingLastPathComponent(), relative: id)
                fields["version_id"] = (test ? "v_demo" : version) as Any
                fields["source"] = (test ? "manual" : source) as Any
                fields["started_at"] = (test ? "2026-12-17T09:00:00Z" : source == "import" ? nil : start.flatMap { MCPContract.date($0) == nil ? nil : $0 }) as Any
                fields["duration_seconds"] = (test ? 1 : meta["duration_seconds"] as? NSNumber) as Any
                let reason = meta["stop_reason"] as? String
                let interrupted = reason == "interrupted" || reason == "recovered-after-crash" ||
                    meta["recovered"] as? Bool == true || (meta["stalled_tracks"] as? [String])?.isEmpty == false
                let partial = meta["partial"] as? Bool ?? (interrupted ? true : reason == nil ? nil : false)
                fields["partial"] = (test ? false : partial) as Any
                fields["summary_stale"] = versionMeta["summary_stale"] as? Bool ?? false
                fields["participant_assignment"] = uncertain ? "unknown" : complete ? "complete" : "incomplete"
                data["metadata"] = fields
                fields["revision"] = MCPContract.hash(try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]))
            }
            data["metadata"] = fields
        }
        var payload: [String: Any] = [
            "schema_version": 1, "event_id": occurrence.uuidString.lowercased(),
            "delivery_id": delivery.uuidString.lowercased(), "event": event,
            "occurred_at": ISO8601DateFormatter().string(from: date), "test": test, "data": data
        ]
        if let archive {
            payload["backfill"] = true
            payload["backfill_id"] = archive.runID.uuidString.lowercased()
            payload["meeting_recorded_at"] = archive.recordedAt.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull()
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    var endpoint: URL? {
        guard let value = URL(string: url), let host = value.host, !host.isEmpty, value.user == nil,
              value.password == nil, value.scheme == "https" ||
              (value.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)) else { return nil }
        return value
    }

    func post(_ body: Data, secret: String? = nil, preview: Bool = false) async throws -> (Int, String) {
        let result = try await request(body, secret: secret, preview: preview)
        return (result.code, result.preview)
    }

    func postArchive(_ body: Data) async throws -> (Int, TimeInterval) {
        let result = try await request(body, secret: nil, preview: false)
        return (result.code, result.delay)
    }

    static func retryAfter(_ header: String?, now: Date = Date()) -> TimeInterval {
        guard let header else { return 0 }
        if let seconds = UInt(header) { return min(Double(seconds), 86400) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return min(format.date(from: header)?.timeIntervalSince(now) ?? 0, 86400)
    }

    private func request(_ body: Data, secret: String?, preview: Bool) async throws
        -> (code: Int, preview: String, delay: TimeInterval) {
        guard let endpoint else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let header = try authorization(secret)
        if let (name, value) = header { request.setValue(value, forHTTPHeaderField: name) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 30
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoWebhookRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard preview else { return (http.statusCode, "", Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))) }
        var result = Data()
        for try await byte in bytes.prefix(1024) { result.append(byte) }
        var text = String(decoding: result, as: UTF8.self)
        if let token = header?.1 {
            for part in [token] + token.split(separator: " ").map(String.init) where !part.isEmpty {
                text = text.replacingOccurrences(of: part, with: "•••")
            }
        }
        return (http.statusCode, text, 0)
    }
}

private extension Webhook {
    static var demoCalendar: [String: Any] { [
        "event_id": "demo", "event_id_source": "synthetic", "association": "confirmed",
        "title": "Demo", "calendar_title": "Work", "time_zone": "UTC",
        "scheduled_start": "2026-12-17T09:00:00Z", "scheduled_end": "2026-12-17T09:30:00Z",
        "recurring": true, "occurrence_date": "2026-12-17T09:00:00Z", "detached": false,
        "participants": [["id": "mailto:alex@example.com", "name": "Alex", "email": "alex@example.com", "organizer": true]]
    ] }

    static func calendarFields(_ calendar: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for key in ["event_id", "event_id_source", "eventkit_external_id", "provider", "provider_event_id",
                    "ical_uid", "association", "title", "calendar_title", "time_zone", "scheduled_start",
                    "scheduled_end", "occurrence_date"] {
            result[key] = (calendar[key] as? String) as Any
        }
        for key in ["recurring", "detached"] { result[key] = (calendar[key] as? Bool) as Any }
        result["conference_url"] = NSNull()
        if let link = calendar["link"] as? String, let url = URL(string: link),
           url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
           url.query == nil, url.fragment == nil {
            result["conference_url"] = url.absoluteString
        }
        return result
    }
}
