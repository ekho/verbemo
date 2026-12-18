using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.MCP;
using static Verbemo.Core.MCP.McpContract;

namespace Verbemo.Core.Configuration;

public static class WebhookSnapshot
{
    public static string Create(WebhookSettings hook, string code, Guid occurrence, Guid delivery,
        DateTimeOffset occurred, string root, string artifacts, bool test = false)
    {
        byte[]? Read(string folder, string name)
        {
            if (test) return null;
            try
            {
                var file = new FileInfo(Path.Combine(folder, name));
                return file.Exists && file.LinkTarget is null ? File.ReadAllBytes(file.FullName) : null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
        }
        static JsonObject? Document(byte[]? bytes)
        {
            try { return bytes == null ? null : JsonNode.Parse(bytes) as JsonObject; }
            catch (JsonException) { return null; }
        }
        var saved = Document(Read(root, "meta.json"));
        var meta = saved ?? Document(Read(root, ".recording.json")) ?? new JsonObject();
        if (test) meta = JsonNode.Parse("""
            {"title":"Demo","started":"2026-12-17T09:00:00Z","duration_seconds":1,"trigger":"manual","partial":false,
             "calendar":{"event_id":"demo","event_id_source":"synthetic","association":"confirmed","title":"Demo",
              "calendar_title":"Work","time_zone":"UTC","scheduled_start":"2026-12-17T09:00:00Z","scheduled_end":"2026-12-17T09:30:00Z",
              "recurring":true,"occurrence_date":"2026-12-17T09:00:00Z","detached":false,
              "participants":[{"id":"mailto:alex@example.com","name":"Alex","email":"alex@example.com","organizer":true}]}}
            """)!.AsObject();
        var extended = (hook.Metadata && hook.Details) || hook.Calendar || hook.Participants;
        var raw = hook.Transcript || extended ? Read(artifacts, "transcript.json") : null;
        var transcript = Document(raw);
        var segments = test ? JsonNode.Parse("""[{"start_ms":0,"end_ms":1000,"text":"Hello","speaker":"me"}]""")!.AsArray()
            : transcript?["segments"] as JsonArray;
        var file = test ? JsonNode.Parse("""{"names":{"me":"Alex"},"participantIds":{"me":"mailto:alex@example.com"}}""")!.AsObject()
            : hook.Speakers || extended ? Document(Read(artifacts, "speakers.json")) : null;
        var names = (file?["names"] as JsonObject)?.Where(p => Text(p.Value) != null).ToDictionary(p => p.Key, p => Text(p.Value)!);
        var entries = file?["speakers"] as JsonObject;
        if (extended && entries != null)
        {
            names ??= [];
            foreach (var (label, entry) in entries)
                if (entry is JsonObject obj && Text(obj["name"]) is string name) names.TryAdd(label, name);
        }
        JsonArray people;
        try { people = McpLibrary.Participants(meta); }
        catch (McpFailure) { people = []; }
        var ids = people.Select(p => Text(p?["participant_id"])).ToHashSet();
        var links = new Dictionary<string, string>();
        var rows = segments?.OfType<JsonObject>().ToList();
        var labels = rows?.Select(row => Text(row["speaker"]) ?? "").ToHashSet() ?? [];
        foreach (var label in labels.Where(x => !Unknown(x)))
        {
            var entry = entries?[label] as JsonObject;
            var id = Text((file?["participantIds"] as JsonObject)?[label]) ?? Text(entry?["participantID"]) ?? Text(entry?["participant_id"]);
            if (id != null && ids.Contains(id)) links[label] = id;
        }
        var data = new Dictionary<string, object?>();
        if (hook.Calendar) data["calendar"] = Calendar(meta["calendar"] as JsonObject);
        if (hook.Participants)
        {
            foreach (var person in people.OfType<JsonObject>())
                person["speaker_ids"] = JsonSerializer.SerializeToNode(links.Where(x => x.Value == Text(person["participant_id"])).Select(x => x.Key).Order(StringComparer.Ordinal));
            data["participants"] = people;
        }
        if (hook.Transcript)
            data["transcript"] = rows?.Select((segment, index) =>
            {
                var row = segment.Where(p => p.Key is "start_ms" or "end_ms" or "text" or "speaker")
                    .ToDictionary(p => p.Key, p => p.Value);
                var label = Text(segment["speaker"]) ?? "";
                row["segment_index"] = index;
                if (hook.Speakers) row["speaker_name"] = Unknown(label) ? null : names?.GetValueOrDefault(label);
                if (hook.Participants) row["participant_id"] = links.GetValueOrDefault(label);
                return row;
            }).ToArray();
        if (hook.Speakers) data["speakers"] = names;
        if (hook.Summary) data["summary"] = test ? "Demo summary" : Read(artifacts, "summary.md") is { } summary ? System.Text.Encoding.UTF8.GetString(summary) : null;
        if (hook.Metadata)
        {
            var id = test ? "demo" : Path.GetFileName(Path.TrimEndingDirectorySeparator(root));
            var fields = new JsonObject { ["id"] = id, ["title"] = test ? "Demo" : Text(saved?["title"]) ?? id };
            data["metadata"] = fields;
            if (hook.Details)
            {
                var source = Text(meta["trigger"]);
                var start = Text(meta["started"]);
                fields["meeting_id"] = test ? "m_demo" : MeetingId(Directory.GetParent(root)!.FullName, id);
                fields["version_id"] = test ? "v_demo" : Version(transcript, raw, Document(Read(artifacts, "diarization.json")));
                fields["source"] = source;
                fields["started_at"] = source == "import" || Date(start) == null ? null : start;
                fields["duration_seconds"] = meta["duration_seconds"]?.GetValueKind() == JsonValueKind.Number ? meta["duration_seconds"]?.DeepClone() : null;
                var reason = Text(meta["stop_reason"]);
                bool? interrupted = reason is "interrupted" or "recovered-after-crash" || Bool(meta["recovered"]) == true ||
                    meta["stalled_tracks"] is JsonArray { Count: > 0 } ? true : reason == null ? null : false;
                fields["partial"] = Bool(meta["partial"]) ?? interrupted;
                fields["summary_stale"] = Bool((root == artifacts ? meta : Document(Read(artifacts, "meta.json")))?["summary_stale"]) ?? false;
                fields["participant_assignment"] = labels.Count == 0 || labels.Contains("them") || labels.Contains("speaker")
                    ? "unknown" : labels.All(links.ContainsKey) ? "complete" : "incomplete";
                fields["revision"] = Hash(Encode(JsonSerializer.SerializeToNode(data)!));
            }
        }
        return JsonSerializer.Serialize(new { schema_version = 1, event_id = occurrence, delivery_id = delivery,
            @event = code, occurred_at = occurred.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture), test, data });
    }

    private static string? Version(JsonObject? document, byte[]? bytes, JsonObject? timeline)
    {
        if (document == null || bytes == null || Text(document["engine"]) == null || Text(document["model"]) == null ||
            Date(Text(document["created_at"])) == null || document["segments"] is not JsonArray segments ||
            segments.Any(x => x is not JsonObject row || Text(row["text"]) == null || row["speaker"] != null && Text(row["speaker"]) == null)) return null;
        var generation = timeline?["schemaVersion"]?.ToJsonString() == "1" && Text(timeline["transcriptSHA256"]) == Hash(bytes)
            && Text(timeline["generationFingerprint"]) is { Length: 64 } fingerprint && fingerprint.All(char.IsAsciiHexDigit) ? fingerprint : "";
        try { return VersionId(document, generation); }
        catch (McpFailure) { return null; }
    }

    private static JsonObject? Calendar(JsonObject? input)
    {
        if (input == null || input.Count == 0) return null;
        var result = new JsonObject();
        foreach (var key in new[] { "event_id", "event_id_source", "eventkit_external_id", "provider", "provider_event_id",
            "ical_uid", "association", "title", "calendar_title", "time_zone", "scheduled_start", "scheduled_end", "occurrence_date" })
            result[key] = Text(input[key]);
        result["recurring"] = Bool(input["recurring"]);
        result["detached"] = Bool(input["detached"]);
        result["conference_url"] = Uri.TryCreate(Text(input["link"]), UriKind.Absolute, out var url) &&
            url.Scheme == "https" && url.UserInfo == "" && url.Query == "" && url.Fragment == "" ? url.AbsoluteUri : null;
        return result;
    }
}
