using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class WebhookTests
{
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
