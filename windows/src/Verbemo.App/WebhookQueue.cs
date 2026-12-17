using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal sealed record WebhookDelivery(Guid Id, Guid Handler, string Meeting, string Event, DateTimeOffset Created,
    DateTimeOffset Next, int Attempts = 0, string Result = "", string State = "waiting", bool Manual = false)
{
    internal WebhookDelivery Finish(int code, DateTimeOffset now)
    {
        var next = now.AddSeconds(new[] { 10, 60, 300, 1800, 3600 }[Math.Min(Attempts, 4)]);
        var retry = (code is 0 or 408 or 429 or >= 500) && next <= Created.AddHours(24);
        return this with { Manual = false, Next = next, Attempts = Attempts + 1,
            Result = code > 0 ? $"HTTP {code}" : code == 0 ? "Network" : "Configuration",
            State = code is >= 200 and < 300 ? "delivered" : retry ? "waiting" : "failed" };
    }
}

internal sealed class WebhookQueue
{
    private static readonly ConditionalWeakTable<AppSettings, WebhookQueue> Owners = new();
    private readonly Dictionary<Guid, WebhookDelivery> rows = [];
    private readonly HashSet<Guid> active = [];
    private readonly string root;
    private readonly AppSettingsStore store;

    internal WebhookQueue(AppSettingsStore store, string directory)
    {
        this.store = store;
        root = Path.Combine(directory, "webhooks");
        try
        {
            if (!Directory.Exists(root)) return;
            foreach (var file in Directory.GetFiles(root, "*.json"))
            {
                try
                {
                    var item = JsonSerializer.Deserialize<WebhookDelivery>(File.ReadAllText(file));
                    if (item != null && Path.GetFileNameWithoutExtension(file) == item.Id.ToString()) rows[item.Id] = item;
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
                { Trace.WriteLine("Unreadable webhook record"); }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.WriteLine("Webhook queue unavailable"); }
    }

    internal AppSettings Settings()
    {
        var settings = store.Load().Settings;
        Owners.AddOrUpdate(settings, this);
        return settings;
    }

    private string FileFor(Guid id, string extension) => Path.Combine(root, id + extension);
    private void Save(WebhookDelivery row)
    {
        var temp = FileFor(row.Id, ".tmp");
        File.WriteAllText(temp, JsonSerializer.Serialize(row));
        File.Move(temp, FileFor(row.Id, ".json"), true);
        rows[row.Id] = row;
    }

    internal static void Capture(AppSettings settings, WebhookSettings hook, string code, Guid occurrence,
        DateTimeOffset now, string directory, string artifacts)
    {
        if (!Owners.TryGetValue(settings, out var queue)) return;
        var item = new WebhookDelivery(Guid.NewGuid(), hook.Id, directory, code, now, now);
        try
        {
            var body = WebhookClient.Snapshot(hook, code, occurrence, item.Id, now, directory, artifacts);
            lock (queue.rows)
            {
                Directory.CreateDirectory(queue.root);
                File.WriteAllText(queue.FileFor(item.Id, ".body"), body, new UTF8Encoding(false));
                try { queue.Save(item); }
                catch { File.Delete(queue.FileFor(item.Id, ".body")); throw; }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        { Trace.WriteLine("Webhook snapshot could not be saved"); }
    }

    internal WebhookDelivery[] History()
    {
        lock (rows) return rows.Values.OrderByDescending(row => row.Created).ToArray();
    }

    internal int Retention
    {
        get
        {
            try
            {
                var file = Path.Combine(root, "days");
                if (File.Exists(file) && int.TryParse(File.ReadAllText(file), out var days) && days is >= 1 and <= 365) return days;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.WriteLine("Retention unavailable"); }
            return 7;
        }
        set
        {
            if (value is < 1 or > 365) throw new ArgumentOutOfRangeException(nameof(value));
            Directory.CreateDirectory(root);
            File.WriteAllText(Path.Combine(root, "days"), value.ToString());
            Purge();
        }
    }

    internal void Purge(string? meeting = null)
    {
        var cutoff = DateTimeOffset.UtcNow.AddDays(-Retention);
        lock (rows)
        {
            foreach (var item in rows.Values.Where(r => r.Created <= cutoff ||
                (r.Event != "meeting.before_delete" && string.Equals(r.Meeting, meeting, StringComparison.OrdinalIgnoreCase))).ToArray())
            {
                rows.Remove(item.Id);
                foreach (var suffix in new[] { ".body", ".json", ".tmp" })
                {
                    try { File.Delete(FileFor(item.Id, suffix)); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.WriteLine("Webhook cleanup failed"); }
                }
            }
        }
    }

    internal bool IsActive(Guid id) { lock (rows) return active.Contains(id); }

    internal bool Change(Guid id, bool cancel)
    {
        lock (rows)
        {
            if (active.Contains(id) || !rows.TryGetValue(id, out var item)) return false;
            try { Save(item with { State = cancel ? "cancelled" : "waiting", Manual = !cancel, Next = DateTimeOffset.UtcNow }); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
            return true;
        }
    }

    internal async Task Run(CancellationToken token)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
        try
        {
            var cleanup = DateTimeOffset.MinValue;
            while (await timer.WaitForNextTickAsync(token).ConfigureAwait(false))
            {
                if (DateTimeOffset.UtcNow >= cleanup) { Purge(); cleanup = DateTimeOffset.UtcNow.AddMinutes(1); }
                foreach (var item in History().Reverse().Where(row => row.State == "waiting" && row.Next <= DateTimeOffset.UtcNow))
                {
                    token.ThrowIfCancellationRequested();
                    await Attempt(item).ConfigureAwait(false);
                }
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
    }

    internal async Task Attempt(WebhookDelivery item)
    {
        lock (rows)
        {
            if (item.State != "waiting" || rows.GetValueOrDefault(item.Id) != item || !active.Add(item.Id)) return;
        }
        try
        {
            var result = item with { State = "failed", Result = "Expired" };
            if (item.Manual || DateTimeOffset.UtcNow <= item.Created.AddHours(24))
            {
                int code;
                try
                {
                    var target = store.Load().Settings.EventActions.SingleOrDefault(a => a.Webhook?.Id == item.Handler);
                    if (target is { Enabled: false }) return;
                    var body = File.ReadAllText(FileFor(item.Id, ".body"));
                    code = (await WebhookClient.Post(target?.Webhook ?? throw new InvalidOperationException(), body).ConfigureAwait(false)).Code;
                }
                catch (Exception ex) when (ex is HttpRequestException or OperationCanceledException) { code = 0; }
                catch (Exception ex) when (ex is InvalidOperationException or FormatException or IOException or UnauthorizedAccessException or ArgumentException)
                { code = -1; }
                result = item.Finish(code, DateTimeOffset.UtcNow);
            }
            lock (rows)
            {
                if (rows.GetValueOrDefault(item.Id) == item) Save(result);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            lock (rows) if (rows.ContainsKey(item.Id)) rows[item.Id] = item with { State = "failed", Result = "Storage" };
        }
        finally { lock (rows) active.Remove(item.Id); }
    }
}
