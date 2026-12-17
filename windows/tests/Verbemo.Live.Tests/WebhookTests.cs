using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class WebhookTests
{
    [Fact]
    public void SnapshotHonoursSelection()
    {
        var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid", Metadata: false, Speakers: true);
        using var json = JsonDocument.Parse(WebhookClient.Snapshot(hook, "meeting.created", Guid.NewGuid(), Guid.NewGuid(),
            DateTimeOffset.UtcNow, "demo", "demo"));
        var data = json.RootElement.GetProperty("data");
        Assert.Single(data.EnumerateObject());
        Assert.Equal(JsonValueKind.Null, data.GetProperty("speakers").ValueKind);
    }

    [Fact]
    public void MixedActionsRoundTrip()
    {
        var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid/in");
        EventActionSettings[] actions = [new() { Script = "run.cmd" }, new() { Webhook = hook }];
        var json = JsonSerializer.Serialize(actions, AppSettings.JsonOptions);
        var saved = JsonSerializer.Deserialize<EventActionSettings[]>(json, AppSettings.JsonOptions)!;
        Assert.Null(saved[0].Webhook);
        Assert.Equal(hook, saved[1].Webhook);
        Assert.Null((hook with { Url = "http://example.org" }).Endpoint);
    }
}
