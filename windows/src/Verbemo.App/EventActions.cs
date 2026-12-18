using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using Verbemo.Core.Processing;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class EventActions
{
    private static readonly SemaphoreSlim LogGate = new(1);

    internal static void Notify(AppSettings settings, string code, string directory, string? artifacts = null)
    {
        _ = StartAsync(settings, code, directory, artifacts: artifacts);
    }

    internal static async Task StartAsync(AppSettings settings, string code, string directory, string? logPath = null, string? artifacts = null, BackfillLedger? ledger = null)
    {
        try { Core.Processing.TranscriptVersions.RecordBackfillRevision(code, directory); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        { Trace.WriteLine("Unable to record event revision: " + ex.Message); }
        var clock = Stopwatch.StartNew();
        var limit = Limit(settings);
        var targets = settings.EventActions.Where(action => action.Enabled && action.Events.Contains(code)).ToArray();
        var occurrence = Guid.NewGuid();
        var occurred = DateTimeOffset.UtcNow;
        foreach (var target in targets)
            if (target.Webhook is { } hook) WebhookQueue.Capture(settings, hook, code, occurrence, occurred, directory, artifacts ?? directory);
        var tasks = targets.Where(action => action.Webhook is null)
            .Select(action => Task.Run(() => RunAsync(action, code, directory, clock, limit, artifacts, ledger, settings, logPath ?? Path.Combine(directory, "transcribe.log")))).ToArray();
        if (tasks.Length == 0) return;
        var remaining = limit - clock.Elapsed;
        if (remaining > TimeSpan.Zero)
            await Task.WhenAny(Task.WhenAll(tasks), Task.Delay(remaining)).ConfigureAwait(false);
    }

    internal static TimeSpan Limit(AppSettings settings) =>
        TimeSpan.FromSeconds(settings.EventActionTimeoutSeconds is >= 1 and <= 600 ? settings.EventActionTimeoutSeconds : 5);

    private static async Task RunAsync(EventActionSettings action, string code, string directory, Stopwatch clock,
        TimeSpan limit, string? artifacts, BackfillLedger? ledger, AppSettings settings, string logPath)
    {
        string? revision = null;
        try { revision = TranscriptVersions.BackfillRevision(code, directory, artifacts); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        { Trace.WriteLine("Unable to capture event revision"); }
        var error = await LaunchAsync(action, code, directory, clock, limit).ConfigureAwait(false);
        if (error != null) await LogAsync(logPath, action.Name, code, error).ConfigureAwait(false);
        else if (revision != null)
        {
            try
            {
                var key = new BackfillKey(action, directory, code, revision);
                if (ledger is null) BackfillLedger.Shared.MarkLive(key);
                else ledger.MarkLive(key, () => settings);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
            { await LogAsync(logPath, action.Name, code, "Unable to save delivery").ConfigureAwait(false); }
        }
    }

    internal static async Task<string?> LaunchAsync(EventActionSettings action, string code, string directory,
        Stopwatch clock, TimeSpan limit, BackfillItem? archive = null)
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
            if (archive != null)
            {
                info.Environment["VERBEMO_BACKFILL"] = "1";
                info.Environment["VERBEMO_BACKFILL_ID"] = archive.RunId.ToString();
                info.Environment["VERBEMO_DELIVERY_ID"] = archive.DeliveryId.ToString();
                info.Environment["VERBEMO_OCCURRED_AT"] = archive.OccurredAt.UtcDateTime.ToString("O");
                info.Environment["VERBEMO_MEETING_RECORDED_AT"] = archive.RecordedAt?.UtcDateTime.ToString("O");
            }
            var remaining = limit - clock.Elapsed;
            if (remaining <= TimeSpan.Zero) return "timed out";
            using var timeout = new CancellationTokenSource(remaining);
            using var process = Process.Start(info) ?? throw new InvalidOperationException("Process did not start.");
            try { await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false); }
            catch (OperationCanceledException) when (timeout.IsCancellationRequested)
            {
                if (!process.HasExited) process.Kill(entireProcessTree: true);
                return "timed out";
            }
            return process.ExitCode == 0 ? null : $"exit code {process.ExitCode}";
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            return archive == null ? ex.Message : "Launch failed";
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
