using System.IO;
using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillLedgerTests
{
    [Fact]
    public void Identity()
    {
        var action = JsonSerializer.Deserialize<EventActionSettings>("""{"Name":"old","Script":"tool","Enabled":false}""")!;
        var id = action.Id;
        action.Name = "new";
        var saved = JsonSerializer.Deserialize<EventActionSettings>(JsonSerializer.Serialize(action))!;
        Assert.Equal(id, saved.Id);
        Assert.False(saved.Enabled);
        Assert.Equal(1, saved.BackfillRate);
        Assert.NotEqual(id, new EventActionSettings { Name = "new", Script = "tool" }.Id);
    }

    [Fact]
    public async Task MigrationAndEditWithoutSubscribers()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var store = new AppSettingsStore(Path.Combine(root, "config.json"), root);
            File.WriteAllText(store.ConfigPath, """{"event_actions":[{"name":"old","script":"tool","enabled":false,"events":[]}]}""");
            var settings = VerbemoRuntime.LoadActions(store).Settings;
            Assert.Equal(settings.EventActions.Single().Id, store.Load().Settings.EventActions.Single().Id);
            Assert.False(settings.EventActions.Single().Enabled);
            Assert.Null(TranscriptVersions.BackfillRevision("meeting.updated", root));
            await EventActions.StartAsync(settings, "meeting.updated", root);
            Assert.NotNull(TranscriptVersions.BackfillRevision("meeting.updated", root));
        }
        finally { Directory.Delete(root, true); }
    }

    [Fact]
    public void RemovalWithUnrelatedWarnings()
    {
        var before = new AppSettings { EventActions = [new()] };
        var after = new AppSettings();
        var issues = new[] { new ConfigProblem(false, "language", "unknown") };
        Assert.Equal(before.EventActions.Single().Id, Assert.Single(VerbemoRuntime.RemovedActions(before, after, true, issues)));
        Assert.Empty(VerbemoRuntime.RemovedActions(before, after, false, issues));
    }

    [Fact]
    public void SpeakersWithoutNames()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var transcript = Path.Combine(root, "transcript.json");
            File.WriteAllText(transcript, """{"segments":[{"speaker":"one"}]}""");
            var first = TranscriptVersions.BackfillRevision("speakers.ready", root);
            Assert.NotNull(first);
            File.WriteAllText(transcript, """{"segments":[{"speaker":"two"}]}""");
            Assert.NotEqual(first, TranscriptVersions.BackfillRevision("speakers.ready", root));
        }
        finally { Directory.Delete(root, true); }
    }

    [Fact]
    public void SpeakerEvidenceAndLateLiveSuccess()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var meeting = Directory.CreateDirectory(Path.Combine(root, "meeting")).FullName;
            File.WriteAllText(Path.Combine(meeting, "transcript.json"), """{"segments":[{"speaker":"me"},{"speaker":"them"}]}""");
            var speakers = Path.Combine(meeting, "speakers.json");
            File.WriteAllText(speakers, """{"names":{}}""");
            Assert.Null(TranscriptVersions.BackfillRevision("speakers.ready", meeting));
            File.WriteAllText(speakers, """{"names":{"them":"Alex"}}""");
            Assert.NotNull(TranscriptVersions.BackfillRevision("speakers.ready", meeting));
            var ledger = new BackfillLedger(root);
            var settings = new AppSettings();
            foreach (var action in new EventActionSettings[] { new(), new() { Webhook = new(Guid.NewGuid(), "https://example.invalid") } })
            {
                var key = new BackfillKey(action, meeting, "meeting.created", "created");
                settings.EventActions.Add(action);
                ledger.MarkLive(key, () => settings);
                Assert.True(ledger.Contains(key));
                settings.EventActions.Clear();
                ledger.Purge(action.Id);
                ledger.MarkLive(key, () => settings);
                Assert.False(ledger.Contains(key));
                settings.EventActions.Add(action);
                Directory.Delete(meeting, true);
                ledger.Purge(meeting);
                ledger.MarkLive(key, () => settings);
                Assert.False(ledger.Contains(key));
                Directory.CreateDirectory(meeting);
            }
        }
        finally { Directory.Delete(root, true); }
    }

    [Fact]
    public void Markers()
    {
        var root = Directory.CreateTempSubdirectory().FullName;
        try
        {
            var ledger = new BackfillLedger(root);
            var action = new EventActionSettings { Webhook = new(Guid.NewGuid(), "https://example.invalid") };
            var summary = Path.Combine(root, "summary.md");
            BackfillKey Key() => new(action, root, "summary.ready", TranscriptVersions.BackfillRevision("summary.ready", root)!);
            File.WriteAllText(summary, "a");
            var first = Key();
            ledger.Mark(first);
            var queue = new WebhookQueue(new AppSettingsStore(Path.Combine(root, "config.json"), root), root);
            WebhookQueue.Capture(queue.Settings(), action.Webhook, first.Event, Guid.NewGuid(),
                DateTimeOffset.UtcNow.AddDays(-10), root, root);
            Assert.Single(queue.History());
            queue.Purge();
            Assert.Empty(queue.History());
            action.Webhook = action.Webhook with { Credential = Guid.NewGuid() };
            Assert.True(new BackfillLedger(root).Contains(Key()));
            action.Webhook = action.Webhook with { Summary = true };
            Assert.False(ledger.Contains(Key()));
            ledger.Mark(Key());
            action.Webhook = action.Webhook with { Summary = false };
            Assert.True(ledger.Contains(Key()));
            action.Webhook = action.Webhook with { Url = "https://example.invalid/new" };
            Assert.False(ledger.Contains(Key()));
            action.Webhook = action.Webhook with { Url = "https://example.invalid" };
            File.WriteAllText(summary, "b");
            Assert.False(ledger.Contains(Key()));
            ledger.Purge(root);
            Assert.False(ledger.Contains(first));
            ledger.Mark(first);
            ledger.Purge(action.Id);
            Assert.False(ledger.Contains(first));
        }
        finally { Directory.Delete(root, true); }
    }
}
