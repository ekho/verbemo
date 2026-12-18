using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class EventActions
{
    private static readonly SemaphoreSlim LogGate = new(1);

    internal static void Notify(AppSettings settings, string code, string directory, string? artifacts = null)
    {
        _ = StartAsync(settings, code, directory, artifacts: artifacts);
    }

    internal static async Task StartAsync(AppSettings settings, string code, string directory, string? logPath = null, string? artifacts = null)
    {
        try { Core.Processing.TranscriptVersions.RecordBackfillRevision(code, directory); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        { Trace.WriteLine("Unable to record event revision: " + ex.Message); }
        var clock = Stopwatch.StartNew();
        var limit = TimeSpan.FromSeconds(settings.EventActionTimeoutSeconds is >= 1 and <= 600 ? settings.EventActionTimeoutSeconds : 5);
        var targets = settings.EventActions.Where(action => action.Enabled && action.Events.Contains(code)).ToArray();
        var occurrence = Guid.NewGuid();
        var occurred = DateTimeOffset.UtcNow;
        foreach (var target in targets)
            if (target.Webhook is { } hook) WebhookQueue.Capture(settings, hook, code, occurrence, occurred, directory, artifacts ?? directory);
        var tasks = targets.Where(action => action.Webhook is null)
            .Select(action => Task.Run(() => RunAsync(action, code, directory, clock, limit, logPath ?? Path.Combine(directory, "transcribe.log")))).ToArray();
        if (tasks.Length == 0) return;
        var remaining = limit - clock.Elapsed;
        if (remaining > TimeSpan.Zero)
            await Task.WhenAny(Task.WhenAll(tasks), Task.Delay(remaining)).ConfigureAwait(false);
    }

    private static async Task RunAsync(EventActionSettings action, string code, string directory, Stopwatch clock, TimeSpan limit, string logPath)
    {
        try
        {
            // Windows keeps a process's working directory open until exit. A background
            // action must not pin the meeting when its owner sends it to the Recycle Bin.
            var info = new ProcessStartInfo { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetTempPath() };
            var extension = Path.GetExtension(action.Script).ToLowerInvariant();
            if (extension is ".cmd" or ".bat")
            {
                info.FileName = Path.Combine(Environment.SystemDirectory, "cmd.exe");
                // Keep paths out of command text. Expand each quoted value once with delayed expansion off.
                info.Environment["VERBEMO_ACTION_SCRIPT"] = action.Script;
                info.Environment["VERBEMO_ACTION_CODE"] = code;
                info.Environment["VERBEMO_ACTION_FOLDER"] = directory;
                info.Arguments = "/d /v:off /s /c \"\"%VERBEMO_ACTION_SCRIPT%\" \"%VERBEMO_ACTION_CODE%\" \"%VERBEMO_ACTION_FOLDER%\"\"";
            }
            else
            {
                info.FileName = action.Script;
                if (extension == ".ps1")
                {
                    info.FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
                    foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-File", action.Script })
                        info.ArgumentList.Add(arg);
                }
                info.ArgumentList.Add(code);
                info.ArgumentList.Add(directory);
            }
            var remaining = limit - clock.Elapsed;
            if (remaining <= TimeSpan.Zero)
            {
                await LogAsync(logPath, action.Name, code, "timed out").ConfigureAwait(false);
                return;
            }
            using var timeout = new CancellationTokenSource(remaining);
            using var process = Process.Start(info) ?? throw new InvalidOperationException("Process did not start.");
            try { await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false); }
            catch (OperationCanceledException) when (timeout.IsCancellationRequested)
            {
                if (!process.HasExited) process.Kill(entireProcessTree: true);
                await LogAsync(logPath, action.Name, code, "timed out").ConfigureAwait(false);
                return;
            }
            if (process.ExitCode != 0)
                await LogAsync(logPath, action.Name, code, $"exit code {process.ExitCode}").ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            await LogAsync(logPath, action.Name, code, ex.Message).ConfigureAwait(false);
        }
    }

    private static async Task LogAsync(string logPath, string name, string code, string reason)
    {
        await LogGate.WaitAsync().ConfigureAwait(false);
        try { await File.AppendAllTextAsync(logPath,
            $"{DateTimeOffset.UtcNow:O} {name} ({code}): {reason}{Environment.NewLine}").ConfigureAwait(false); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.WriteLine(ex.Message); }
        finally { LogGate.Release(); }
    }
}
