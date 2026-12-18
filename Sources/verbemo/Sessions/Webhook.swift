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
        var data: [String: Any] = [:]
        if metadata {
            let title = object(directory, "meta.json")["title"] as? String
            data["metadata"] = ["id": test ? "demo" : directory.lastPathComponent,
                                "title": test ? "Demo" : title ?? directory.lastPathComponent]
        }
        if transcript {
            let segments = object(artifacts, "transcript.json")["segments"] as? [[String: Any]]
            data["transcript"] = segments?.map { $0.filter { ["start_ms", "end_ms", "text", "speaker"].contains($0.key) } } as Any? ?? NSNull()
            if test { data["transcript"] = [["start_ms": 0, "end_ms": 1000, "text": "Hello", "speaker": "me"]] }
        }
        if summary {
            let text = read(artifacts, "summary.md").flatMap { String(data: $0, encoding: .utf8) }
            data["summary"] = test ? "Demo summary" : (text as Any? ?? NSNull())
        }
        if speakers {
            let names = object(artifacts, "speakers.json")["names"] as? [String: String]
            data["speakers"] = test ? ["me": "Alex"] : (names as Any? ?? NSNull())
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
