using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Verbemo.App;

internal enum BackfillState { Pending, Sending, Success, Failed, Unknown, Skipped, Cancelled }
internal enum BackfillPause { Manual, Disabled, Recipient, Authorization, Review }

internal sealed class BackfillItem(Guid runId, BackfillKey key, DateTimeOffset? recordedAt)
{
    public Guid RunId { get; init; } = runId;
    public BackfillKey Key { get; set; } = key;
    public DateTimeOffset? RecordedAt { get; init; } = recordedAt;
    public Guid DeliveryId { get; init; } = Guid.NewGuid();
    public Guid EventId { get; init; } = Guid.NewGuid();
    public DateTimeOffset OccurredAt { get; set; }
    public BackfillState State { get; set; }
    public string? Reason { get; set; }
    public int Attempts { get; set; }
    public DateTimeOffset? Deadline { get; set; }
    public DateTimeOffset? ReadyAt { get; set; }
    [JsonIgnore] public byte[]? Body { get; set; }
    public bool HasBody { get; set; }
    public string? RepeatRevision { get; set; }

    internal void Finish(BackfillState result, string? detail = null)
    {
        State = result;
        Reason = detail;
        if (result != BackfillState.Failed) HasBody = false;
    }
}

internal sealed record BackfillRun(Guid Id, Guid ActionId, string Name, string Period,
    bool Webhook, int Rate, DateTimeOffset Started, HashSet<string> Sections, List<BackfillItem> Items)
{
    public required string Recipient { get; set; }
    public HashSet<BackfillPause> Pauses { get; init; } = [];
    public DateTimeOffset? PausedAt { get; set; }
    public DateTimeOffset? NextAt { get; set; }
    public bool CompletionHandled { get; set; }
    public bool Cancelled { get; set; }
    internal bool Active => Items.Any(item => item.State is BackfillState.Pending or BackfillState.Sending);
    internal bool Paused => Pauses.Count > 0;

    internal void UpdatePause(DateTimeOffset now)
    {
        if (Paused) PausedAt ??= now;
        else if (PausedAt is { } start)
        {
            if (now > start)
                foreach (var item in Items) item.Deadline += now - start;
            PausedAt = null;
        }
    }
}

// Publish a snapshot before its referencing manifest and retire it only after
// the manifest no longer needs it. Status reads never load meeting content.
internal sealed class BackfillStore(string root)
{
    private readonly string directory = Path.Combine(root, "backfill-runs");
    private string Manifest(Guid id) => Path.Combine(directory, id + ".json");
    private string Body(Guid id) => Path.Combine(directory, id + ".body");

    internal BackfillRun Read(Guid id) =>
        JsonSerializer.Deserialize<BackfillRun>(File.ReadAllBytes(Manifest(id))) ?? throw new JsonException();

    internal List<BackfillRun> Runs(bool scrubOrphans = false)
    {
        if (!Directory.Exists(directory)) return [];
        List<BackfillRun> runs = [];
        foreach (var file in Directory.EnumerateFiles(directory, "*.json"))
        {
            if (!Guid.TryParse(Path.GetFileNameWithoutExtension(file), out var id)) continue;
            try
            {
                var run = Read(id);
                if (run.Id != id || run.Items is null || run.Sections is null || run.Pauses is null ||
                    run.Items.Any(item => item?.Key?.Sections is null)) throw new JsonException();
                runs.Add(run);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
            {
                System.Diagnostics.Trace.WriteLine($"Cannot read backfill manifest {id}");
                scrubOrphans = false; // The damaged run may still own a snapshot.
            }
        }
        if (scrubOrphans) Scrub(runs);
        return runs.OrderByDescending(run => run.Started).ToList();
    }

    internal byte[] Snapshot(Guid id) => File.ReadAllBytes(Body(id));

    private static void Write(string file, byte[] data)
    {
        var temp = file + "." + Guid.NewGuid();
        try
        {
            File.WriteAllBytes(temp, data);
            File.Move(temp, file, true);
        }
        finally { File.Delete(temp); }
    }

    internal void Save(BackfillRun run, BackfillItem? snapshot = null)
    {
        Directory.CreateDirectory(directory);
        if (snapshot?.Body is { } data) Write(Body(snapshot.DeliveryId), data);
        Write(Manifest(run.Id), JsonSerializer.SerializeToUtf8Bytes(run));
    }

    internal void Remove(BackfillRun run)
    {
        File.Delete(Manifest(run.Id));
        foreach (var item in run.Items.Where(item => item.HasBody)) Discard(item.DeliveryId);
    }

    private void Scrub(List<BackfillRun> runs)
    {
        if (!Directory.Exists(directory)) return;
        var retained = runs.SelectMany(run => run.Items).Where(item => item.HasBody).Select(item => item.DeliveryId).ToHashSet();
        foreach (var file in Directory.EnumerateFiles(directory, "*.body*"))
        {
            var parts = Path.GetFileName(file).Split('.');
            if (parts.Length < 2 || parts[1] != "body" || !Guid.TryParse(parts[0], out var id)) continue;
            bool temporary = parts.Length == 3 && Guid.TryParse(parts[2], out _);
            if (temporary || (parts.Length == 2 && !retained.Contains(id))) File.Delete(file);
        }
    }

    internal void Discard(Guid id) => File.Delete(Body(id));
}
