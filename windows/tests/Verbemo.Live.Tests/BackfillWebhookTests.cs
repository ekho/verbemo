using System.IO;
using System.Net.Http;
using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillWebhookTests : IDisposable
{
    private readonly string root = Directory.CreateTempSubdirectory().FullName;
    private readonly WebhookSettings hook = new(Guid.NewGuid(), "https://example.invalid", Summary: true);
    private DateTimeOffset now = DateTimeOffset.UnixEpoch;
    private readonly List<string> requests = [];
    private WebhookQueue Queue => new(new AppSettingsStore(Path.Combine(root, "config.json"), root), root);
    private BackfillRunner Runner => new(root, () => now);
    private EventActionSettings Action => new() { Events = ["summary.ready"], Webhook = hook };
    public void Dispose() => Directory.Delete(root, true);

    [Fact]
    public void PendingConsentDoesNotExpand()
    {
        var action = Action;
        var original = action.BackfillSections;
        action.Webhook = hook with { Details = true, Calendar = true, Participants = true };
        Assert.True(action.BackfillSections.Except(original).ToHashSet().SetEquals(["details", "calendar", "participants"]));
        Assert.True(BackfillRunner.Limited(action, original).BackfillSections.SetEquals(original));
        Assert.True(BackfillRunner.Limited(action, ["calendar"]).BackfillSections.SetEquals(["calendar"]));
        action.Webhook = action.Webhook with { Metadata = false };
        Assert.DoesNotContain("details", action.BackfillSections);
    }

    private Guid Start(bool repeat = false)
    {
        File.WriteAllText(Path.Combine(root, "summary.md"), "first");
        var meeting = BackfillMeeting.Current(root, "", now, false, false, Action.Events);
        var preview = BackfillSelection.Preview(Action, [meeting], now, _ => false);
        return Runner.Start(Action, preview, 0, repeat);
    }

    private Task<bool> Send(Guid id, int status, WebhookSettings? target = null)
    {
        var action = Action;
        action.Webhook = target ?? hook;
        return Queue.Step(id, action, Runner, (used, body) =>
        {
            Assert.Equal(action.Webhook, used);
            requests.Add(body);
            if (status == 0) throw new HttpRequestException();
            return Task.FromResult((status, TimeSpan.FromSeconds(120)));
        }, () => [action]);
    }

    [Theory]
    [InlineData("live")]
    [InlineData("url")]
    [InlineData("scope")]
    [InlineData("queue")]
    public async Task BeforePost(string change)
    {
        var id = Start();
        var queue = Queue;
        var current = Action;
        var sent = await queue.Step(id, Action, Runner, (_, _) =>
        {
            throw new InvalidOperationException("unexpected POST");
        }, () =>
        {
            var row = Runner.Runs().Single().Items.Single();
            Assert.Equal(BackfillState.Sending, row.State);
            if (change == "live") new BackfillLedger(root).Mark(row.Key);
            if (change == "url") current.Webhook = hook with { Url = "https://new.invalid" };
            if (change == "scope") current.Webhook = hook with { Summary = false };
            if (change == "queue") WebhookQueue.Capture(queue.Settings(), hook, row.Key.Event, Guid.NewGuid(), now, root, root);
            return [current];
        });
        var result = Runner.Runs().Single().Items.Single();
        Assert.Equal(change == "live" ? BackfillState.Skipped : BackfillState.Pending, result.State);
        Assert.False(sent);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(408)]
    [InlineData(429)]
    [InlineData(503)]
    public async Task Retry(int code)
    {
        var id = Start();
        await Send(id, code);
        var row = Runner.Runs().Single().Items.Single();
        Assert.True(row.ReadyAt >= now.AddSeconds(code == 0 ? 10 : 120));
        using var json = JsonDocument.Parse(requests.Single());
        var data = json.RootElement;
        Assert.True(data.GetProperty("backfill").GetBoolean());
        Assert.Equal(id, data.GetProperty("backfill_id").GetGuid());
        Assert.Equal(row.DeliveryId, data.GetProperty("delivery_id").GetGuid());
        Assert.Equal(row.EventId, data.GetProperty("event_id").GetGuid());
        Assert.Equal("1970-01-01T00:00:00Z", data.GetProperty("meeting_recorded_at").GetString());
        Assert.Equal("1970-01-01T00:00:00Z", data.GetProperty("occurred_at").GetString());
        Assert.False(data.GetProperty("data").TryGetProperty("audio", out _));
        File.WriteAllText(Path.Combine(root, "summary.md"), "second");
        Queue.Purge();
        now = row.ReadyAt!.Value;
        await Send(id, 204, hook with { Credential = Guid.NewGuid() });
        Assert.Equal(requests[0], requests[1]);
        Assert.True(new BackfillLedger(root).Contains(row.Key));
        var repeat = Start(true);
        await Send(repeat, 200);
        Assert.NotEqual(row.DeliveryId, Runner.Runs().Single(r => r.Id == repeat).Items.Single().DeliveryId);
    }

    [Theory]
    [InlineData(401)]
    [InlineData(403)]
    public async Task Guard(int code)
    {
        var id = Start();
        await Send(id, code);
        Assert.Contains(BackfillPause.Authorization, Runner.Runs().Single().Pauses);
        Runner.Transition(id, BackfillCommand.Resume);
        await Send(id, 200, hook with { Summary = false });
        Assert.Contains(BackfillPause.Review, Runner.Runs().Single().Pauses);
        Runner.Transition(id, BackfillCommand.Resume);
        var other = Action;
        other.Webhook = hook with { Url = "https://other.invalid" };
        await Send(id, 200, other.Webhook);
        Assert.Contains(BackfillPause.Recipient, Runner.Runs().Single().Pauses);
        Assert.Single(requests);
        Runner.Transition(id, BackfillCommand.Redirect, other);
        await Send(id, 400, other.Webhook);
        Assert.Equal(BackfillState.Failed, Runner.Runs().Single().Items.Single().State);
        Runner.Transition(id, BackfillCommand.RetryFailed);
        await Send(id, 429, other.Webhook);
        Assert.Equal(requests[1], requests[2]);
        now = now.AddDays(1);
        await Send(id, 200, other.Webhook);
        Assert.Equal("expired", Runner.Runs().Single().Items.Single().Reason);
        Assert.Equal(3, requests.Count);
        Runner.Transition(id, BackfillCommand.RetryFailed);
        Runner.Transition(id, BackfillCommand.Cancel);
        Assert.False(await Send(id, 200, other.Webhook));
    }
}
