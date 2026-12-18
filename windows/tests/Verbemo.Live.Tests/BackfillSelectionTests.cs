using System.IO;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillSelectionTests
{
    private readonly DateTimeOffset now = new(2024, 3, 10, 17, 0, 0, TimeSpan.Zero);
    private readonly EventActionSettings action = new() { Events = ["transcript.ready", "summary.ready"], Script = "demo" };

    [Fact]
    public void TotalsAndSelection()
    {
        var meetings = Enumerable.Range(0, 147).Select(i =>
        {
            Dictionary<string, string> revisions = [];
            if (i < 142) revisions["transcript.ready"] = "t";
            if (i is >= 82 and < 116) revisions["summary.ready"] = "s";
            return new BackfillMeeting(i.ToString(), "Test", now, revisions);
        }).ToArray();
        static bool Sent(BackfillKey key) => int.Parse(key.Meeting) < 82;
        var preview = BackfillSelection.Preview(action, meetings, now, Sent);
        Assert.Equal((147, 82, 5, 60, 94), (preview.Found, preview.Sent, preview.Unavailable, preview.MeetingCount, preview.Events.Count));
        var reduced = BackfillSelection.Preview(action, meetings, now, Sent, excludedIDs: ["82"]);
        Assert.Equal((59, 92, 60), (reduced.MeetingCount, reduced.Events.Count, reduced.Eligible.Count));
    }

    [Fact]
    public void PartialAndScope()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var ledger = new BackfillLedger(root);
            action.Webhook = new(Guid.NewGuid(), "https://example.invalid");
            var row = new BackfillMeeting("a", "", now, new() { ["transcript.ready"] = "t", ["summary.ready"] = "s" }, true);
            BackfillPreview Preview(bool repeat = false) => BackfillSelection.Preview(action, [row], now, ledger.Contains, repeatSent: repeat);
            ledger.Mark(new(action, "a", "transcript.ready", "t"));
            Assert.Equal("summary.ready", Assert.Single(Preview().Events).Event);
            Assert.True(Preview().HistoryUnknown);
            Assert.Equal(2, Preview(true).Events.Count);
            action.Webhook = action.Webhook with { Summary = true };
            Assert.Equal(2, Preview().Events.Count);
            foreach (var key in Preview().Events) ledger.Mark(key);
            action.Webhook = action.Webhook with { Summary = false };
            Assert.Empty(Preview().Events);
        }
        finally { Directory.Delete(root, true); }
    }

    [Fact]
    public void Evidence()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            action.Events.AddRange(["meeting.created", "meeting.updated", "audio.saved", "speakers.ready", "processing.failed", "meeting.before_delete"]);
            IEnumerable<(string, string)> Keys(bool audio)
            {
                var row = BackfillMeeting.Current(root, "", now, audio, false, action.Events);
                row.Revisions["processing.failed"] = row.Revisions["meeting.before_delete"] = "x";
                return BackfillSelection.Preview(action, [row], now, _ => false).Events.Select(k => (k.Event, k.Revision));
            }
            var archive = Directory.CreateDirectory(Path.Combine(root, "transcripts", "old"));
            File.WriteAllText(Path.Combine(archive.FullName, "transcript.json"), "{}");
            Assert.Equal("meeting.created", Assert.Single(Keys(false)).Item1);
            TranscriptVersions.RecordBackfillRevision("meeting.updated", root);
            File.WriteAllText(Path.Combine(root, "transcript.json"), """{"segments":[{"speaker":"A"}]}""");
            File.WriteAllText(Path.Combine(root, "summary.md"), "ok");
            var ready = Keys(true).ToArray();
            Assert.Equal(action.Events.Take(6).Order(), ready.Select(k => k.Item1).Order());
            File.WriteAllText(Path.Combine(root, "transcribe.requested"), "{}");
            Assert.Equal(ready, Keys(true));
            File.WriteAllText(Path.Combine(root, "transcript.json"), "{");
            Assert.Equal(new[] { "meeting.created", "meeting.updated", "summary.ready" }, Keys(false).Select(k => k.Item1));
            action.Events = ["summary.ready"];
            Assert.Equal("summary.ready", Assert.Single(Keys(false)).Item1);
        }
        finally { Directory.Delete(root, true); }
    }

    [Fact]
    public void Periods()
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById("Eastern Standard Time");
        var midnight = now.AddHours(-12);
        string[] Ids(BackfillPeriod period, DateTimeOffset start)
        {
            DateTimeOffset?[] dates = [now, start, null, start.AddSeconds(-1), now.AddSeconds(1), start];
            var rows = dates.Select((date, i) => new BackfillMeeting(i.ToString(), "", date, new() { ["summary.ready"] = "s" }));
            var p = BackfillSelection.Preview(action, rows, now, _ => false, period, customStart: new(2024,3,10), zone: zone);
            Assert.Equal(period == BackfillPeriod.All ? 0 : 1, p.MissingDate);
            return p.Events.Select(e => e.Meeting).ToArray();
        }
        foreach (var (period, days) in new[] { (BackfillPeriod.Day, 1), (BackfillPeriod.Week, 7), (BackfillPeriod.Month, 30), (BackfillPeriod.Quarter, 90) })
            Assert.Equal(new[] { "1", "5", "0" }, Ids(period, now.AddDays(-days)));
        Assert.Equal(new[] { "1", "5", "0" }, Ids(BackfillPeriod.Since, midnight));
        Assert.Equal(new[] { "3", "1", "5", "0", "4", "2" }, Ids(BackfillPeriod.All, midnight));
    }
}
