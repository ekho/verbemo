using System.IO;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillRunnerTests : IDisposable
{
    private readonly string root = Directory.CreateTempSubdirectory().FullName;
    private readonly EventActionSettings action = new() { Events = ["summary.ready"], Script = "demo" };
    private DateTimeOffset now = DateTimeOffset.UnixEpoch;
    private BackfillRunner Runner => new(root, () => now);
    public void Dispose() => Directory.Delete(root, true);

    private BackfillPreview Preview(EventActionSettings target) => BackfillSelection.Preview(target,
        new[] { "later", "first", "last" }.Select((id, i) => new BackfillMeeting(id, "", now.AddHours(i == 1 ? -2 : i - 2 + 0.5),
            new() { ["summary.ready"] = "v" })), now, _ => false, BackfillPeriod.All);

    [Fact]
    public void DamagedManifestDoesNotBlockRecoveryOrPurge()
    {
        var id = Runner.Start(action, Preview(action));
        var directory = Path.Combine(root, "backfill-runs");
        var snapshot = Path.Combine(directory, Guid.NewGuid() + ".body");
        File.WriteAllText(snapshot, "preserve");
        File.WriteAllText(Path.Combine(directory, Guid.NewGuid() + ".json"), "{");
        Runner.Recover();
        Assert.Equal(id, Assert.Single(Runner.Runs()).Id);
        Assert.True(File.Exists(snapshot));
        Runner.Purge(action.Id);
        Assert.Empty(Runner.Runs());
        Assert.True(File.Exists(snapshot));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(1, 1000)]
    [InlineData(5, 200)]
    [InlineData(10, 100)]
    public void Claims(int rate, int milliseconds)
    {
        var id = Runner.Start(action, Preview(action), rate);
        Assert.Equal(id, Runner.Start(action, Preview(action)));
        var other = new EventActionSettings { Script = "other", Events = action.Events };
        Runner.Start(other, Preview(other));
        Assert.Equal(2, Runner.Runs().Count(run => run.Active));
        Assert.Null(Runner.Next(id, action, livePending: true));
        var first = Runner.Next(id, action)!;
        Assert.Equal("first", first.Key.Meeting);
        Assert.Null(Runner.Next(id, action));
        Runner.Complete(first, BackfillOutcome.Success);
        if (rate > 0)
        {
            now = now.AddMilliseconds(milliseconds - 1);
            Assert.Null(Runner.Next(id, action));
            now = now.AddMilliseconds(1);
        }
        var second = Runner.Next(id, action)!;
        Runner.Transition(id, BackfillCommand.Cancel);
        var run = Runner.Complete(second, BackfillOutcome.Success);
        Assert.False(run.Active);
        Assert.Equal(BackfillState.Cancelled, run.Items.Last().State);
        Assert.Null(Runner.Next(id, action));
    }

    [Fact]
    public void LiveAndRecovery()
    {
        var preview = Preview(action);
        var id = Runner.Start(action, preview, 0);
        new BackfillLedger(root).Mark(preview.Events[0]);
        Assert.Equal("later", Runner.Next(id, action)!.Key.Meeting);
        Runner.Recover();
        var run = Runner.Runs().Single();
        Assert.Equal(BackfillState.Skipped, run.Items[0].State);
        Assert.Equal(BackfillState.Unknown, run.Items[1].State);
        Runner.Purge("last");
        Assert.Null(Runner.Next(id, action));
        Runner.Purge(action.Id);
        Assert.Empty(Runner.Runs());
    }

    [Fact]
    public void PauseAndDelay()
    {
        action.Webhook = new(Guid.NewGuid(), "https://example.invalid");
        var id = Runner.Start(action, Preview(action), 0);
        var first = Runner.Next(id, action, prepare: item => { item.Body = [42]; return true; })!;
        Runner.Complete(first, BackfillOutcome.Retry(TimeSpan.FromMinutes(2)));
        var second = Runner.Next(id, action)!;
        Assert.Equal("later", second.Key.Meeting);
        Runner.Complete(second, BackfillOutcome.Success);
        Runner.Transition(id, BackfillCommand.Pause);
        Runner.Transition(id, BackfillCommand.Disable);
        now = now.AddDays(2);
        Runner.Transition(id, BackfillCommand.Enable);
        Assert.Null(Runner.Next(id, action));
        Runner.Transition(id, BackfillCommand.Resume);
        var orphan = Path.Combine(root, "backfill-runs", Guid.NewGuid() + ".body");
        File.WriteAllBytes(orphan, [1]);
        var temp = Path.Combine(root, "backfill-runs", first.DeliveryId + ".body." + Guid.NewGuid());
        File.WriteAllBytes(temp, [2]);
        Runner.Recover();
        Assert.False(File.Exists(orphan));
        Assert.False(File.Exists(temp));
        var retry = Runner.Next(id, action)!;
        Assert.Equal(now.AddDays(1), retry.Deadline);
        Assert.Equal(first.DeliveryId, retry.DeliveryId);
        Assert.Equal(first.Body, retry.Body);
        Runner.Recover();
        var recovered = Runner.Next(id, action)!;
        Assert.Equal(first.DeliveryId, recovered.DeliveryId);
        Runner.Complete(recovered, BackfillOutcome.Failure("400"));
        Runner.Transition(id, BackfillCommand.RetryFailed);
        var manual = Runner.Next(id, action, prepare: item => { item.Body = [13]; return true; })!;
        Assert.Equal(first.DeliveryId, manual.DeliveryId);
        Assert.Equal(first.Body, manual.Body);
        Runner.Complete(manual, BackfillOutcome.Success);
        var last = Runner.Next(id, action)!;
        Runner.Transition(id, BackfillCommand.Cancel);
        var result = Runner.Complete(last, BackfillOutcome.Authorization);
        Assert.Equal(BackfillState.Failed, result.Items.Last().State);
        Assert.Empty(Directory.GetFiles(root, "*.body", SearchOption.AllDirectories));
    }
}
