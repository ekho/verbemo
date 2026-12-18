using System.IO;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillScriptTests : IDisposable
{
    private readonly string root = Directory.CreateTempSubdirectory().FullName;
    private readonly EventActionSettings action = new() { Events = ["summary.ready"] };
    private BackfillRunner Runner => new(root);
    private string Folder => Path.Combine(root, "real folder");
    private string Output => Path.Combine(Folder, "output");
    private AppSettings Settings => new() { EventActions = [action], EventActionTimeoutSeconds = 15 };
    public void Dispose() => Directory.Delete(root, true);

    private Guid Start(string command, bool second = false)
    {
        action.Script = Path.Combine(root, "run.cmd");
        File.WriteAllText(action.Script, "@echo off\r\n" + command + "\r\n");
        var now = DateTimeOffset.UtcNow;
        BackfillMeeting Meeting(string path, int age)
        {
            Directory.CreateDirectory(path);
            File.WriteAllText(Path.Combine(path, "summary.md"), "first");
            return BackfillMeeting.Current(path, "", now.AddSeconds(-age), false, false, action.Events);
        }
        var rows = new List<BackfillMeeting> { Meeting(Folder, 2) };
        if (second) rows.Add(Meeting(Path.Combine(root, "other"), 1));
        return Runner.Start(action, BackfillSelection.Preview(action, rows, now, _ => false), 0);
    }

    private Task<bool> Step(Guid id) => BackfillScript.Step(id, action, Runner, () => Settings);

    [Fact]
    public async Task LiveSuccessWithoutArchiveFlags()
    {
        var id = Start("if defined VERBEMO_BACKFILL exit /b 3");
        var ledger = new BackfillLedger(root);
        await EventActions.StartAsync(Settings, "summary.ready", Folder, ledger: ledger);
        Assert.True(ledger.Contains(Runner.Runs().Single().Items.Single().Key));
        Assert.False(await Step(id));
    }

    [Fact]
    public async Task LiveSuccessCannotAcknowledgeInterruptedScript()
    {
        var id = Start("@exit /b 0");
        var first = Runner.Next(id, action)!;
        new BackfillLedger(root).Mark(first.Key);
        Runner.Recover();
        Assert.Equal(BackfillState.Unknown, Runner.Transition(id, BackfillCommand.RetryFailed).Items.Single().State);
        Assert.False(await Step(id));
        Runner.Transition(id, BackfillCommand.Retry, deliveryId: first.DeliveryId);
        Assert.True(await Step(id));
        var row = Runner.Runs().Single().Items.Single();
        Assert.Equal(BackfillState.Success, row.State);
        Assert.Equal(first.DeliveryId, row.DeliveryId);
    }

    [Fact]
    public async Task RecoveryAndExplicitRetry()
    {
        var id = Start("""
            >"%~2\output" echo %~1
            >>"%~2\output" echo %~2
            >>"%~2\output" echo %VERBEMO_BACKFILL%
            >>"%~2\output" echo %VERBEMO_BACKFILL_ID%
            >>"%~2\output" echo %VERBEMO_DELIVERY_ID%
            >>"%~2\output" echo %VERBEMO_OCCURRED_AT%
            >>"%~2\output" echo %VERBEMO_MEETING_RECORDED_AT%
            >>"%~2\output" type "%~2\summary.md"
            """);
        var first = Runner.Next(id, action)!;
        Runner.Recover();
        Assert.Equal(BackfillState.Unknown, Runner.Transition(id, BackfillCommand.RetryFailed).Items.Single().State);
        Assert.False(await Step(id));
        Assert.False(File.Exists(Output));
        File.WriteAllText(Path.Combine(Folder, "summary.md"), "changed");
        Runner.Transition(id, BackfillCommand.Retry, deliveryId: first.DeliveryId);
        Assert.True(await Step(id));
        var row = Runner.Runs().Single().Items.Single();
        Assert.True(new BackfillLedger(root).Contains(row.Key), row.Reason);
        Assert.NotEqual(first.Key.Revision, row.Key.Revision);
        var lines = File.ReadAllLines(Output);
        Assert.Equal(new[] { "summary.ready", Folder, "1", id.ToString(), first.DeliveryId.ToString() }, lines.Take(5));
        Assert.Equal(row.OccurredAt, DateTimeOffset.Parse(lines[5]));
        Assert.Equal(row.RecordedAt, DateTimeOffset.Parse(lines[6]));
        Assert.Equal("changed", lines[7]);
    }

    [Theory]
    [InlineData("exit /b 3")]
    [InlineData("ping -n 10 127.0.0.1 >nul")]
    public async Task FailureContinues(string command)
    {
        var id = Start(command, true);
        var settings = Settings;
        var timeout = command.StartsWith("ping", StringComparison.Ordinal);
        if (timeout) settings.EventActionTimeoutSeconds = 1;
        Assert.True(await BackfillScript.Step(id, action, Runner, () => settings));
        var failed = Runner.Runs().Single().Items[0];
        Assert.Equal(BackfillState.Failed, failed.State);
        Assert.Equal(timeout ? "timed out" : "exit code 3", failed.Reason);
        File.WriteAllText(action.Script, "@exit /b 0");
        Assert.True(await Step(id));
        Assert.False(await Step(id));
        var rows = Runner.Runs().Single().Items;
        Assert.Equal(1, rows[0].Attempts);
        Assert.True(rows[1].State == BackfillState.Success, rows[1].Reason);
    }

    [Theory]
    [InlineData("live")]
    [InlineData("path")]
    [InlineData("deleted")]
    public async Task Recheck(string change)
    {
        var id = Start(@">""%~2\output"" echo unexpected");
        if (change == "deleted") Directory.Delete(Folder, true);
        Assert.False(await BackfillScript.Step(id, action, Runner, () =>
        {
            if (change == "live") new BackfillLedger(root).Mark(Runner.Runs().Single().Items.Single().Key);
            if (change == "path") action.Script += ".changed";
            return Settings;
        }));
        Assert.False(File.Exists(Output));
        var run = Runner.Runs().Single();
        if (change == "path") Assert.True(run.Paused);
        else Assert.Equal(BackfillState.Skipped, run.Items.Single().State);
    }
}
