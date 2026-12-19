using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Verbemo.Core.MCP;

namespace Verbemo.App.MCP;

/// Persists dispatch outcomes and native processing activity, never request bodies.
internal sealed class McpJournal(string home)
{
    private sealed record Receipt(Guid Id, string Tool, string? Meeting, DateTimeOffset Started, Guid Owner,
        string State, DateTimeOffset? Finished = null, Dictionary<string,string>? References = null);
    private readonly Guid owner = Guid.NewGuid();
    private readonly Lock gate = new();
    private string DirectoryFor(string root) => Path.Combine(home, "mcp-history",
        McpContract.Hash(Path.TrimEndingDirectorySeparator(Path.GetFullPath(root))));
    private string FileFor(string root, Guid id) => Path.Combine(DirectoryFor(root), id.ToString("D") + ".json");
    private static Receipt Read(string path)
    {
        if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) throw new McpFailure("data_unreadable");
        return JsonSerializer.Deserialize<Receipt>(File.ReadAllBytes(path)) ?? throw new McpFailure("data_unreadable");
    }
    private void Save(string root, Receipt receipt, bool create)
    {
        var folder = Directory.CreateDirectory(DirectoryFor(root));
        if (folder.Attributes.HasFlag(FileAttributes.ReparsePoint) || folder.Parent!.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new McpFailure("data_unreadable");
        var path = FileFor(root, receipt.Id);
        var temp = path + "." + Guid.NewGuid();
        try
        {
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(receipt));
            File.Move(temp, path, !create);
        }
        finally { File.Delete(temp); }
    }
    private JsonObject Project(Receipt item) => new()
    {
        ["job_id"] = item.Id.ToString("D"), ["tool"] = item.Tool, ["meeting_id"] = item.Meeting,
        ["state"] = item.Owner != owner && item.Finished == null ? "unknown" : item.State,
        ["started_at"] = item.Started.ToString("O"), ["finished_at"] = item.Finished?.ToString("O"),
        ["references"] = JsonSerializer.SerializeToNode(item.References ?? [])
    };
    public JsonObject History(string root, McpArguments args)
    {
        lock (gate)
        {
            if (args.String("job_id") is { } key)
            {
                if (!Guid.TryParseExact(key, "D", out var id) || !File.Exists(FileFor(root, id))) throw new McpFailure("content_changed");
                return Project(Read(FileFor(root, id)));
            }
            var directory = new DirectoryInfo(DirectoryFor(root));
            var files = directory.Exists ? directory.GetFiles("*.json").OrderByDescending(f => f.LastWriteTimeUtc)
                .ThenByDescending(f => f.Name, StringComparer.Ordinal).ToArray() : [];
            var offset = (int)(args.Integer("offset", null, 0, int.MaxValue) ?? 0);
            var limit = (int)(args.Integer("limit", null, 1, 100) ?? 20);
            var items = new JsonArray();
            foreach (var file in files.Skip(offset).Take(limit)) items.Add(Project(Read(file.FullName)));
            return new() { ["total"] = files.Length, ["items"] = items };
        }
    }

    private readonly Dictionary<string,Receipt> active = new(StringComparer.OrdinalIgnoreCase);
    internal bool Unavailable { get; private set; }
    internal void Observe(string root, ProcessingStatus status)
    {
        if (status.SessionDirectory is not { } path || !string.Equals(Path.GetDirectoryName(path),
            Path.TrimEndingDirectorySeparator(root), StringComparison.OrdinalIgnoreCase)) return;
        lock (gate)
        {
            if (!active.TryGetValue(path, out var item))
            {
                if (!status.IsBusy && status.Stage == "idle") return;
                item = new Receipt(Guid.NewGuid(), "processing", McpContract.MeetingId(root, Path.GetFileName(path)),
                    DateTimeOffset.UtcNow, owner, "running");
            }
            var state = status.IsBusy ? status.Stage : status.Stage switch
            {
                "complete" => "completed", "idle" => "cancelled", _ => "failed"
            };
            if (state == item.State && active.ContainsKey(path)) return;
            item = item with { State = state, Finished = status.IsBusy ? null : DateTimeOffset.UtcNow };
            if (status.IsBusy) active[path] = item;
            else active.Remove(path);
            try { Save(root, item, false); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or McpFailure) { Unavailable = true; }
        }
    }

    private static string? Meeting(string? id) => id != null && Regex.IsMatch(id, @"\Am_[0-9a-f]{64}\z") ? id : null;

    internal async Task<JsonObject> Run(string root, string tool, McpArguments args, Func<Task<JsonObject>> execute)
    {
        var key = args.String("idempotency_key");
        var id = Guid.NewGuid();
        if (key != null && !Guid.TryParseExact(key, "D", out id)) throw new McpFailure("invalid_params");
        var item = new Receipt(id, tool, Meeting(args.String("meeting_id")), DateTimeOffset.UtcNow, owner, "running");
        lock (gate)
        {
            var path = FileFor(root, id);
            if (File.Exists(path))
            {
                var old = Read(path);
                if (old.Tool != tool) throw new McpFailure("content_changed");
                return new() { ["duplicate"] = true, ["receipt"] = Project(old) };
            }
            Save(root, item, true);
        }
        JsonObject result;
        try { result = await execute().ConfigureAwait(false); }
        catch
        {
            lock (gate) Save(root, item with { State = "error", Finished = DateTimeOffset.UtcNow }, false);
            throw;
        }
        var references = new Dictionary<string,string>();
        foreach (var field in new[] { "job_id", "preview_id", "deletion_id", "run_id", "handler_id", "request_id" })
            if (result[field] is JsonValue value && value.TryGetValue<string>(out var text) && Guid.TryParseExact(text, "D", out _))
                references[field] = text;
        if (Meeting(result["meeting_id"]?.GetValue<string>()) is { } meeting) references["meeting_id"] = meeting;
        item = item with { State = "returned", Finished = DateTimeOffset.UtcNow, References = references };
        lock (gate) Save(root, item, false);
        if (key != null) result["receipt"] = Project(item);
        return result;
    }
}
