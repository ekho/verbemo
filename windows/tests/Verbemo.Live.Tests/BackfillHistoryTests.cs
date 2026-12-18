using System.IO;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillHistoryTests
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Completion(bool foreground)
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var runner = new BackfillRunner(root.FullName);
            var action = new EventActionSettings { Events = ["summary.ready"], Script = "demo" };
            var preview = BackfillSelection.Preview(action, Enumerable.Range(1, 4).Select(i =>
                new BackfillMeeting(i.ToString(), "", null, new() { ["summary.ready"] = "v" })),
                DateTimeOffset.UtcNow, _ => false, BackfillPeriod.All);
            var id = runner.Start(action, preview, 0);
            runner.Complete(runner.Next(id, action)!, BackfillOutcome.Failure("exit"));
            Assert.NotNull(runner.Next(id, action));
            runner.Recover();
            runner.Transition(id, BackfillCommand.RetryFailed);
            var item = runner.Next(id, action)!;
            Assert.True(new BackfillSummary(runner.Transition(id, BackfillCommand.Pause)).NeedsRefresh);
            Assert.True(new BackfillSummary(runner.Transition(id, BackfillCommand.Cancel)).NeedsRefresh);
            var summary = new BackfillSummary(runner.Complete(item, BackfillOutcome.Success));
            Assert.False(summary.NeedsRefresh);
            Assert.Empty(summary.VisiblePauses);
            Assert.Equal(1, summary.Success);
            Assert.Equal(1, summary.Unknown);
            Assert.Equal(2, summary.Cancelled);
            Assert.Equal(!foreground, runner.ClaimNotification(id, foreground));
            Assert.False(new BackfillRunner(root.FullName).ClaimNotification(id, false));
        }
        finally { root.Delete(true); }
    }
}
