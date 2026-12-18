using System.Diagnostics;
using System.IO;
using System.Text.Json;
using Verbemo.App.MCP;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;

namespace Verbemo.App;

internal static class BackfillScript
{
    private static bool Prepare(BackfillItem row, EventActionSettings action)
    {
        var path = row.Key.Meeting;
        var code = row.Key.Event;
        try
        {
            if (!Directory.Exists(path) || new DirectoryInfo(path).LinkTarget != null) return false;
            var audio = code == "audio.saved" && SessionInventory.ReadAsync(path).GetAwaiter().GetResult().HasAudio;
            var meeting = BackfillMeeting.Current(path, "", row.RecordedAt, audio, false, [code]);
            if (!meeting.Revisions.TryGetValue(code, out var revision)) return false;
            row.Key = new(action, path, code, revision);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        { return false; }
    }

    internal static async Task<bool> Step(Guid runId, EventActionSettings action, BackfillRunner runner,
        Func<AppSettings>? load = null)
    {
        if (action.Webhook != null) return false;
        var item = runner.Next(runId, action, prepare: row => Prepare(row, action));
        if (item == null) return false;
        AppSettings settings;
        EventActionSettings target;
        try
        {
            settings = load?.Invoke() ?? McpProfile.Current().Store.Load().Settings;
            var matches = settings.EventActions.Where(a => a.Id == item.Key.ActionId).ToArray();
            if (matches.Length != 1 || matches[0].Webhook != null || !matches[0].Enabled ||
                matches[0].RecipientFingerprint != item.Key.Recipient || !matches[0].Events.Contains(item.Key.Event))
            {
                runner.Complete(item, BackfillOutcome.Review);
                return false;
            }
            target = matches[0];
            if (runner.AlreadyDelivered(item))
            {
                runner.Complete(item, BackfillOutcome.Skipped("delivered"));
                return false;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            runner.Complete(item, BackfillOutcome.Review);
            return false;
        }
        var error = await EventActions.LaunchAsync(target, item.Key.Event, item.Key.Meeting,
            Stopwatch.StartNew(), EventActions.Limit(settings), item).ConfigureAwait(false);
        runner.Complete(item, error == null ? BackfillOutcome.Success : BackfillOutcome.Failure(error));
        return true;
    }
}
