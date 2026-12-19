using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class SessionDeletionTests
{
    [Fact]
    public void Stale_ticket_cannot_undo_a_later_deletion_of_the_same_meeting()
    {
        using var controller = new SessionDeletionController(_ => new Release(() => { }), _ => { },
            token => Task.Delay(Timeout.Infinite, token));
        var first = controller.ScheduleTracked("one");
        Assert.NotNull(first);
        Assert.True(controller.TryUndo("one", first));
        var next = controller.ScheduleTracked("one");
        Assert.NotNull(next);
        Assert.False(controller.TryUndo("one", first));
        Assert.True(controller.IsPending("one"));
        Assert.True(controller.TryUndo("one", next));
    }

    [Fact]
    public async Task Undo_and_shutdown_cancel_before_recycle_and_release_reservation()
    {
        var released = 0;
        var recycled = 0;
        var delay = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var controller = new SessionDeletionController(_ => new Release(() => released++), _ => recycled++,
            token => delay.Task.WaitAsync(token));
        controller.Schedule("one");
        Assert.True(controller.IsPending("one"));
        controller.Undo("one");
        Assert.Equal(1, released);
        controller.Schedule("two");
        controller.Dispose();
        delay.TrySetResult();
        await controller.WhenIdle;
        Assert.Equal(2, released);
        Assert.Equal(0, recycled);
    }
    [Fact]
    public async Task Recycle_failure_restores_visibility_and_reports_error()
    {
        var delay = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var controller = new SessionDeletionController(_ => new Release(() => {}), _ => throw new IOException("Denied"),
            token => delay.Task.WaitAsync(token));
        Exception? error = null;
        controller.Failed += (_, e) => error = e;
        controller.Schedule("one");
        delay.TrySetResult();
        await controller.WhenIdle;
        Assert.False(controller.IsPending("one"));
        Assert.IsType<IOException>(error);
    }
    [Fact]
    public async Task Before_delete_keeps_the_folder_readable_until_one_shared_deadline()
    {
        var root = Directory.CreateTempSubdirectory("verbemo-delete-events-").FullName;
        var meeting = Directory.CreateDirectory(Path.Combine(root, "meeting with spaces")).FullName;
        var recycled = Path.Combine(root, "recycled");
        var log = Path.Combine(root, "actions.log");
        var settings = AppSettings.CreateConservative(root);
        settings.EventActionTimeoutSeconds = 2;
        await File.WriteAllTextAsync(Path.Combine(meeting, "meta.json"), "{}");
        const string code = "meeting.before_delete";
        try
        {
            foreach (var name in new[] { "slow", "fails" })
            {
                var script = Path.Combine(root, name + ".cmd");
                await File.WriteAllTextAsync(script, """
                    @echo off
                    if not exist "%~2\meta.json" exit /b 4
                    echo %~1>"%~dpn0.started"
                    if "%~n0"=="fails" exit /b 7
                    ping -n 12 127.0.0.1 >nul
                    echo finished>"%~dpn0.finished"
                    """);
                settings.EventActions.Add(new() { Name = name, Script = script, Events = [code] });
            }
            settings.EventActions.Add(new() { Name = "missing", Script = Path.Combine(root, "missing.exe"), Events = [code] });
            using var controller = new SessionDeletionController(_ => new Release(() => {}),
                path => Directory.Move(path, recycled), _ => Task.CompletedTask,
                path => EventActions.StartAsync(settings, code, path, log));
            controller.Schedule(meeting);
            await controller.WhenIdle.WaitAsync(TimeSpan.FromSeconds(8));
            Assert.True(Directory.Exists(recycled));
            foreach (var name in new[] { "slow", "fails" })
                Assert.Equal(code, (await File.ReadAllTextAsync(Path.Combine(root, name + ".started"))).Trim());
            string messages = "";
            for (var i = 0; i < 100; i++)
            {
                if (File.Exists(log))
                {
                    using var reader = new StreamReader(new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite));
                    messages = await reader.ReadToEndAsync();
                }
                // StartAsync returns at the shared deadline. A timeout line can
                // already be visible while AppendAllTextAsync still owns the file.
                if (messages.Contains("slow (meeting.before_delete): timed out") &&
                    messages.Contains("fails (meeting.before_delete): exit code 7") &&
                    messages.Contains("missing (meeting.before_delete):"))
                {
                    try
                    {
                        using var closed = File.Open(log, FileMode.Open, FileAccess.Read, FileShare.None);
                        break;
                    }
                    catch (IOException error) when ((error.HResult & 0xffff) == 32 && i < 99) { }
                }
                await Task.Delay(50);
            }
            Assert.Contains("fails (meeting.before_delete): exit code 7", messages);
            Assert.Contains("missing (meeting.before_delete):", messages);
            Assert.Contains("slow (meeting.before_delete): timed out", messages);
            Assert.False(File.Exists(Path.Combine(root, "slow.finished")));
        }
        finally { Directory.Delete(root, true); }
    }

    private sealed class Release(Action action) : IDisposable { public void Dispose() => action(); }
}
