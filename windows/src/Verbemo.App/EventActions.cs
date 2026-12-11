using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal static class EventActions
{
    internal static void Notify(AppSettings settings, string code, string directory)
    {
        foreach (var action in settings.EventActions.Where(action => action.Enabled && action.Events.Contains(code)))
            _ = Task.Run(() => RunAsync(action, code, directory));
    }

    private static async Task RunAsync(EventActionSettings action, string code, string directory)
    {
        try
        {
            var info = new ProcessStartInfo { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory };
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
            using var process = Process.Start(info) ?? throw new InvalidOperationException("Process did not start.");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            try { await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false); }
            catch (OperationCanceledException) when (timeout.IsCancellationRequested)
            {
                if (!process.HasExited) process.Kill(entireProcessTree: true);
                await LogAsync(directory, action.Name, code, "timed out").ConfigureAwait(false);
                return;
            }
            if (process.ExitCode != 0)
                await LogAsync(directory, action.Name, code, $"exit code {process.ExitCode}").ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            await LogAsync(directory, action.Name, code, ex.Message).ConfigureAwait(false);
        }
    }

    private static async Task LogAsync(string directory, string name, string code, string reason)
    {
        try { await File.AppendAllTextAsync(Path.Combine(directory, "transcribe.log"),
            $"{DateTimeOffset.UtcNow:O} {name} ({code}): {reason}{Environment.NewLine}").ConfigureAwait(false); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.WriteLine(ex.Message); }
    }
}
