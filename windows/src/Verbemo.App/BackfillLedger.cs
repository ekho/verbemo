using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Verbemo.App.MCP;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

[method: JsonConstructor]
internal sealed record BackfillKey(Guid ActionId, string Recipient, string Meeting, string Event, string Revision, HashSet<string> Sections)
{
    internal BackfillKey(EventActionSettings action, string meeting, string code, string revision)
        : this(action.Id, action.RecipientFingerprint, meeting, code, revision, action.BackfillSections) { }
}

internal sealed class BackfillLedger(string root)
{
    internal static BackfillLedger Shared => new(McpProfile.Current().DataDirectory);
    private static readonly object Gate = new();
    private readonly string directory = Path.Combine(root, "backfill-successes");

    private static string Name(string meeting) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(meeting.ToUpperInvariant())));
    private string Location(BackfillKey key) => Path.Combine(directory, key.ActionId.ToString(), Name(key.Meeting));

    private static List<BackfillKey> Read(string file)
    {
        try { return JsonSerializer.Deserialize<List<BackfillKey>>(File.ReadAllBytes(file)) ?? throw new JsonException(); }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException) { return []; }
    }

    private static bool Covers(BackfillKey row, BackfillKey key) =>
        row.ActionId == key.ActionId && string.Equals(row.Meeting, key.Meeting, StringComparison.OrdinalIgnoreCase) &&
        row.Recipient == key.Recipient && row.Event == key.Event && row.Revision == key.Revision &&
        row.Sections.IsSupersetOf(key.Sections);

    internal bool Contains(BackfillKey key)
    {
        lock (Gate) return Read(Location(key)).Any(row => Covers(row, key));
    }

    internal void MarkLive(BackfillKey key, Func<AppSettings>? current = null)
    {
        lock (Gate)
        {
            if (!Directory.Exists(key.Meeting)) return;
            var settings = current?.Invoke() ?? McpProfile.Current().Store.Load().Settings;
            if (settings.EventActions.Any(action => action.Id == key.ActionId)) Mark(key);
        }
    }

    internal void Mark(BackfillKey key)
    {
        lock (Gate)
        {
            var file = Location(key);
            var rows = Read(file);
            if (rows.Any(row => Covers(row, key))) return;
            rows.Add(key);
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            var temp = file + "." + Guid.NewGuid();
            try
            {
                File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(rows));
                File.Move(temp, file, true);
            }
            finally { File.Delete(temp); }
        }
    }

    internal void Purge(Guid actionId)
    {
        lock (Gate)
        {
            var folder = Path.Combine(directory, actionId.ToString());
            if (Directory.Exists(folder)) Directory.Delete(folder, true);
        }
    }

    internal void Purge(string meeting)
    {
        lock (Gate)
        {
            if (!Directory.Exists(directory)) return;
            var name = Name(meeting);
            foreach (var folder in Directory.EnumerateDirectories(directory))
                if (Guid.TryParse(Path.GetFileName(folder), out _)) File.Delete(Path.Combine(folder, name));
        }
    }
}
