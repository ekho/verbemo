using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class WebhookTests
{
    [Fact]
    public async Task DeliveryPersistsAndReplaysUsingCurrentDestination()
    {
        var root = Directory.CreateTempSubdirectory("verbemo-webhook-");
        try
        {
            var store = new AppSettingsStore(Path.Combine(root.FullName, "config.json"), root.FullName);
            var settings = AppSettings.CreateConservative(root.FullName);
            var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid/in", Summary: true);
            var action = new EventActionSettings { Name = "demo", Webhook = hook, Events = ["summary.ready"] };
            settings.EventActions.Add(action);
            void Save() => File.WriteAllText(store.ConfigPath, JsonSerializer.Serialize(settings, AppSettings.JsonOptions));
            Save();
            var queue = new WebhookQueue(store, root.FullName);
            File.WriteAllText(Path.Combine(root.FullName, "summary.md"), "original");
            await EventActions.StartAsync(queue.Settings(), "summary.ready", root.FullName);
            File.WriteAllText(Path.Combine(root.FullName, "summary.md"), "new");
            using var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
            listener.Start();
            var port = ((System.Net.IPEndPoint)listener.LocalEndpoint).Port;
            action.Webhook = hook with { Url = $"http://127.0.0.1:{port}/updated", Summary = false };
            Save();
            var resumed = new WebhookQueue(store, root.FullName);
            var row = Assert.Single(resumed.History());
            var captured = Assert.IsType<BackfillKey>(row.Captured);
            Assert.Contains("summary", captured.Sections);
            var attempt = resumed.Attempt(row);
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            using var client = await listener.AcceptTcpClientAsync(timeout.Token);
            using var stream = client.GetStream();
            using var reader = new StreamReader(stream);
            Assert.Equal("POST /updated HTTP/1.1", await reader.ReadLineAsync(timeout.Token));
            int length = 0;
            while (await reader.ReadLineAsync(timeout.Token) is { Length: > 0 } header)
                if (header.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase)) length = int.Parse(header.Split(':')[1]);
            var chars = new char[length];
            Assert.Equal(length, await reader.ReadBlockAsync(chars.AsMemory(), timeout.Token));
            Assert.Contains("original", new string(chars));
            await stream.WriteAsync("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n"u8.ToArray(), timeout.Token);
            await attempt;
            Assert.Equal("delivered", Assert.Single(resumed.History()).State);
            var ledger = new BackfillLedger(root.FullName);
            Assert.False(ledger.Contains(captured));
            Assert.True(ledger.Contains(captured with { Recipient = action.RecipientFingerprint }));
            Assert.True(resumed.Change(row.Id, false));
            Assert.Equal(row.Id, Assert.Single(resumed.History()).Id);
            Assert.Equal("waiting", Assert.Single(resumed.History()).State);
            resumed.Purge(root.FullName);
            Assert.Empty(new WebhookQueue(store, root.FullName).History());
        }
        finally { root.Delete(true); }
    }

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
