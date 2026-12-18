using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillIntegrationTests
{
    [Fact]
    public async Task InterruptedScriptDoesNotRepeatSideEffect()
    {
        var root = Directory.CreateTempSubdirectory("verbemo-script-");
        try
        {
            var folder = root.CreateSubdirectory("real folder").FullName;
            var marker = Path.Combine(folder, "marker");
            var action = new EventActionSettings
            {
                Script = Path.Combine(root.FullName, "run.cmd"),
                Events = ["meeting.created"]
            };
            File.WriteAllText(action.Script, """
                @echo off
                >>"%~2\marker" echo %~1 %VERBEMO_DELIVERY_ID%
                """);
            var now = DateTimeOffset.UtcNow;
            var meeting = BackfillMeeting.Current(folder, "", now, false, false, action.Events);
            var runner = new BackfillRunner(root.FullName);
            var run = runner.Start(action, BackfillSelection.Preview(action, [meeting], now, _ => false), 0);
            var item = Assert.IsType<BackfillItem>(runner.Next(run, action));
            Assert.Equal(BackfillState.Sending, runner.Runs().Single().Items.Single().State);
            Assert.Null(await EventActions.LaunchAsync(action, item.Key.Event, folder,
                System.Diagnostics.Stopwatch.StartNew(), TimeSpan.FromSeconds(15), item));
            var expected = $"meeting.created {item.DeliveryId}";
            Assert.Equal(expected, Assert.Single(File.ReadAllLines(marker)));

            // Simulate exit after the side effect, before runner.Complete records the outcome.
            var restored = new BackfillRunner(root.FullName);
            restored.Recover();
            Assert.False(await BackfillScript.Step(run, action, restored, () => new AppSettings { EventActions = [action] }));
            Assert.Equal(BackfillState.Unknown, restored.Runs().Single().Items.Single().State);
            Assert.Equal(expected, Assert.Single(File.ReadAllLines(marker)));
        }
        finally { root.Delete(true); }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task SelectedActionOnly(bool loseFirstResponse)
    {
        var root = Directory.CreateTempSubdirectory("verbemo-archive-");
        try
        {
            using var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            var url = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
            EventActionSettings Action(string path) => new()
            {
                Events = ["transcript.ready", "summary.ready"],
                Webhook = new(Guid.NewGuid(), url + path, Metadata: false, Summary: true)
            };
            var target = Action("/target");
            var other = Action("/other");
            var now = DateTimeOffset.UtcNow;
            var folder = root.FullName;
            File.WriteAllText(Path.Combine(folder, "transcript.json"), """{"segments":[{"text":"private"}]}""");
            var summary = Path.Combine(folder, "summary.md");
            File.WriteAllText(summary, "selected");
            var ledger = new BackfillLedger(folder);
            var runner = new BackfillRunner(folder, () => now);
            var queue = new WebhookQueue(new AppSettingsStore(Path.Combine(folder, "config.json"), folder), folder);
            BackfillPreview Preview(EventActionSettings action) => BackfillSelection.Preview(action,
                [BackfillMeeting.Current(folder, "", now, false, false, action.Events)], now, ledger.Contains);

            var original = target.Webhook!;
            var run = runner.Start(target, Preview(target), 0);
            target.Webhook = original with { Transcript = true };
            async Task<byte[]> Send(bool drop)
            {
                var response = Receive(listener, drop);
                Assert.True(await queue.Step(run, target, runner, load: () => [other, target]));
                return await response;
            }
            var first = await Send(loseFirstResponse);
            var second = await Send(false);
            if (loseFirstResponse)
            {
                now = now.AddMinutes(2);
                Assert.Equal(first, await Send(false));
            }
            Assert.False(await queue.Step(run, target, runner, load: () => [other, target]));
            Assert.False(listener.Pending());
            var ids = new HashSet<Guid>();
            var events = new HashSet<string>();
            foreach (var body in new[] { first, second })
            {
                using var document = JsonDocument.Parse(body);
                var json = document.RootElement;
                Assert.True(json.GetProperty("backfill").GetBoolean());
                Assert.Equal(run, json.GetProperty("backfill_id").GetGuid());
                Assert.True(ids.Add(json.GetProperty("delivery_id").GetGuid()));
                events.Add(json.GetProperty("event").GetString()!);
                var section = Assert.Single(json.GetProperty("data").EnumerateObject());
                Assert.Equal("summary", section.Name);
                Assert.Equal("selected", section.Value.GetString());
            }
            Assert.True(events.SetEquals(target.Events));
            Assert.Equal(2, Preview(other).Events.Count);
            Assert.Equal(2, Preview(target).Events.Count);
            target.Webhook = original;
            Assert.Empty(Preview(target).Events);
            File.WriteAllText(summary, "changed");
            Assert.Equal("summary.ready", Assert.Single(Preview(target).Events).Event);
        }
        finally { root.Delete(true); }
    }

    private static async Task<byte[]> Receive(TcpListener listener, bool drop)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        var token = timeout.Token;
        using var client = await listener.AcceptTcpClientAsync(token);
        using var stream = client.GetStream();
        using var reader = new StreamReader(stream, System.Text.Encoding.Latin1);
        Assert.Equal("POST /target HTTP/1.1", await reader.ReadLineAsync(token));
        int length = 0;
        while (await reader.ReadLineAsync(token) is { Length: > 0 } header)
            if (header.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                length = int.Parse(header.Split(':')[1]);
        Assert.InRange(length, 1, 65536);
        var body = new char[length];
        Assert.Equal(length, await reader.ReadBlockAsync(body.AsMemory(), token));
        if (!drop)
            await stream.WriteAsync("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"u8.ToArray(), token);
        return System.Text.Encoding.Latin1.GetBytes(body);
    }
}
