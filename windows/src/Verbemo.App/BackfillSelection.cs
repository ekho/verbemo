using System.IO;
using System.Text.Json;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;

namespace Verbemo.App;

internal enum BackfillPeriod { Day, Week, Month, Quarter, Since, All }

internal sealed record BackfillMeeting(string Id, string Title, DateTimeOffset? RecordedAt,
    Dictionary<string, string> Revisions, bool HistoryUnknown = false)
{
    // A pending replacement does not displace the completed files in the meeting root.
    internal static BackfillMeeting Current(string directory, string title, DateTimeOffset? recordedAt,
        bool audioAccessible, bool historyUnknown, IEnumerable<string> subscriptions)
    {
        Dictionary<string, string> revisions = [];
        foreach (var code in BackfillSelection.Codes.Intersect(subscriptions))
        {
            if (code == "audio.saved" && !audioAccessible) continue;
            try
            {
                if (TranscriptVersions.BackfillRevision(code, directory) is not { } revision) continue;
                // The transcript revision hashes raw bytes, including incomplete JSON.
                if (code == "transcript.ready")
                {
                    using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(directory, "transcript.json")));
                    if (document.RootElement.ValueKind != JsonValueKind.Object) continue;
                }
                revisions[code] = revision;
            }
            catch (Exception ex) when (ex is JsonException or InvalidOperationException or IOException or UnauthorizedAccessException)
            {
                // One unavailable result must not hide independent events.
                continue;
            }
        }
        return new(directory, title, recordedAt, revisions, historyUnknown);
    }
}

internal sealed class BackfillPreview
{
    internal int Found { get; set; }
    internal int MissingDate { get; set; }
    internal int Sent { get; set; }
    internal int Unavailable { get; set; }
    internal bool HistoryUnknown { get; set; }
    internal List<BackfillMeeting> Eligible { get; } = [];
    internal int MeetingCount { get; set; }
    internal List<BackfillKey> Events { get; } = [];

    internal IEnumerable<BackfillMeeting> Visible(string search) =>
        Eligible.Where(row => row.Title.Contains(search, StringComparison.CurrentCultureIgnoreCase));
}

internal static class BackfillSelection
{
    internal static readonly string[] Codes = ["meeting.created", "meeting.updated", "audio.saved",
        "transcript.ready", "speakers.ready", "summary.ready"];

    internal static BackfillPreview Preview(EventActionSettings action, IEnumerable<BackfillMeeting> meetings,
        DateTimeOffset now, Func<BackfillKey, bool> contains, BackfillPeriod period = BackfillPeriod.Week,
        bool repeatSent = false, IEnumerable<string>? excludedIDs = null, DateOnly? customStart = null, TimeZoneInfo? zone = null)
    {
        DateTimeOffset? start = period switch
        {
            BackfillPeriod.Day => now.AddDays(-1),
            BackfillPeriod.Week => now.AddDays(-7),
            BackfillPeriod.Month => now.AddDays(-30),
            BackfillPeriod.Quarter => now.AddDays(-90),
            BackfillPeriod.Since => StartOfDay(customStart ?? throw new ArgumentNullException(nameof(customStart)), zone ?? TimeZoneInfo.Local),
            BackfillPeriod.All => null,
            _ => throw new ArgumentOutOfRangeException(nameof(period))
        };
        var result = new BackfillPreview();
        var subscriptions = Codes.Where(action.Events.Contains).ToArray();
        var excluded = new HashSet<string>(excludedIDs ?? [], StringComparer.OrdinalIgnoreCase);
        var ordered = meetings.OrderBy(row => row.RecordedAt ?? DateTimeOffset.MaxValue)
            .ThenBy(row => row.Id, StringComparer.Ordinal).DistinctBy(row => row.Id, StringComparer.OrdinalIgnoreCase);
        foreach (var row in ordered)
        {
            if (start is { } lower)
            {
                if (row.RecordedAt is not { } date) { result.MissingDate++; continue; }
                if (date < lower || date > now) continue;
            }
            result.Found++;
            var keys = subscriptions.Where(row.Revisions.ContainsKey)
                .Select(code => new BackfillKey(action, row.Id, code, row.Revisions[code])).ToArray();
            if (keys.Length == 0) { result.Unavailable++; continue; }
            var pending = keys.Where(key => !contains(key)).ToArray();
            if (pending.Length == 0) result.Sent++;
            if (!repeatSent && pending.Length == 0) continue;
            result.Eligible.Add(row);
            if (excluded.Contains(row.Id)) continue;
            result.HistoryUnknown |= row.HistoryUnknown && pending.Length != 0;
            result.MeetingCount++;
            result.Events.AddRange(repeatSent ? keys : pending);
        }
        return result;
    }

    private static DateTimeOffset StartOfDay(DateOnly date, TimeZoneInfo zone)
    {
        var local = date.ToDateTime(TimeOnly.MinValue);
        while (zone.IsInvalidTime(local)) local = local.AddMinutes(1);
        return new DateTimeOffset(local, zone.IsAmbiguousTime(local) ? zone.GetAmbiguousTimeOffsets(local).Max() : zone.GetUtcOffset(local));
    }
}
