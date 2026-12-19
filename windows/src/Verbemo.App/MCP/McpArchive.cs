using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;

namespace Verbemo.App.MCP;

internal sealed class McpArchive(AppSettingsStore store, Func<string,bool> deleting, Action<Guid>? wake)
{
    private sealed record Ticket(Guid Id, long Expires, Guid Handler, string Configuration,
        string Period, bool Repeat, string[] Excluded, string Selection);
    private Ticket? ticket;
    internal void Reset() => Interlocked.Exchange(ref ticket, null);
    private static McpFailure Invalid() => new("invalid_params");
    private static McpFailure Changed() => new("content_changed");
    private static string Fingerprint(EventActionSettings action) => McpContract.Hash(JsonSerializer.Serialize(action));

    internal async Task<JsonObject> Call(string name, JsonObject values, AppSettings settings, CancellationToken token)
    {
        var args = new McpArguments(values);
        Guid Id(string key) => Guid.TryParse(args.String(key), out var id) ? id : throw Invalid();
        bool Flag(string key) => values[key] is JsonValue flag && flag.TryGetValue<bool>(out var b) ? b : throw Invalid();
        string MeetingId(string path) => McpContract.MeetingId(settings.RecordingsDirectory, Path.GetFileName(path));
        var root = Path.GetDirectoryName(store.ConfigPath)!;
        var runner = new BackfillRunner(root);
        var offset = (int)args.Integer("offset",0,0,int.MaxValue)!.Value;
        var limit = (int)args.Integer("limit",20,1,100)!.Value;
        if (name == "list_event_backfills")
        {
            Guid? handler = values.ContainsKey("handler_id") ? Id("handler_id") : null;
            var runs = runner.Runs().Where(r => handler == null || handler == r.ActionId).OrderByDescending(r => r.Started)
                .Select(r => new { run_id = r.Id, handler_id = r.ActionId, active = r.Active, cancelled = r.Cancelled,
                    pauses = r.Pauses.Select(p => p.ToString().ToLowerInvariant()), started = r.Started,
                    counts = r.Items.GroupBy(i => i.State.ToString().ToLowerInvariant()).ToDictionary(g => g.Key, g => g.Count()) });
            return new() { ["items"] = JsonSerializer.SerializeToNode(runs) };
        }
        if (name is "get_event_backfill" or "change_event_backfill")
        {
            var run = runner.Read(Id("run_id"));
            if (name == "get_event_backfill")
            {
                var items = run.Items.Skip(offset).Take(limit).Select(i => new { delivery_id = i.DeliveryId,
                    @event = i.Key.Event, meeting_id = MeetingId(i.Key.Meeting), attempts = i.Attempts,
                    state = i.State.ToString().ToLowerInvariant(),
                    reason = i.Reason is null or "expired" or "unsubscribed" or "unavailable" or "delivered" or "authorization" or "retry stopped" or "Configuration" or "timed out" or "Launch failed" ? i.Reason : "other",
                    retry_candidate = !run.Cancelled && i.State is (BackfillState.Failed or BackfillState.Unknown) });
                return new() { ["items"] = JsonSerializer.SerializeToNode(items), ["total"] = run.Items.Count };
            }
            if (!Flag("confirm")) throw Invalid();
            if (run.Cancelled) throw Changed();
            Guid? delivery = values.ContainsKey("delivery_id") ? Id("delivery_id") : null;
            var target = settings.EventActions.SingleOrDefault(a => a.Id == run.ActionId && a.Enabled);
            var command = args.String("operation") switch
            {
                "pause" when run.Active => BackfillCommand.Pause,
                "cancel" when run.Active => BackfillCommand.Cancel,
                "resume" when run.Active => BackfillCommand.Resume,
                "retry_failed" when run.Items.Any(i => i.State == BackfillState.Failed) => BackfillCommand.RetryFailed,
                "retry" when run.Items.Any(i => i.DeliveryId == delivery && i.State is BackfillState.Failed or BackfillState.Unknown) => BackfillCommand.Retry,
                "redirect" when run.Active && target != null && run.Pauses.Contains(BackfillPause.Recipient)
                    && run.Items.All(i => i.State != BackfillState.Sending) => BackfillCommand.Redirect,
                _ => throw Invalid()
            };
            var changed = runner.Transition(run.Id, command, target, delivery);
            if (command is BackfillCommand.Retry or BackfillCommand.RetryFailed && !changed.Active) throw Changed();
            wake?.Invoke(run.Id);
            return new() { ["ok"] = true };
        }

        Ticket? pending = null;
        if (name == "start_event_backfill")
        {
            if (!Flag("confirm")) throw Invalid();
            pending = Volatile.Read(ref ticket);
            if (pending == null || pending.Id != Id("preview_id") || pending.Expires <= Environment.TickCount64 ||
                Interlocked.CompareExchange(ref ticket, null, pending) != pending) throw Changed();
        }
        var handlerId = pending?.Handler ?? Id("handler_id");
        var action = settings.EventActions.SingleOrDefault(a => a.Id == handlerId && a.Enabled) ?? throw Changed();
        if (runner.Runs().Any(r => r.ActionId == handlerId && r.Active)) throw Changed();
        var fingerprint = Fingerprint(action);
        if (pending != null && pending.Configuration != fingerprint) throw Changed();
        var period = pending?.Period ?? args.String("period") ?? "week";
        var since = McpContract.Date(period);
        var range = period switch
        {
            "day" => BackfillPeriod.Day, "week" => BackfillPeriod.Week, "month" => BackfillPeriod.Month,
            "quarter" => BackfillPeriod.Quarter, "all" => BackfillPeriod.All,
            _ when since != null => BackfillPeriod.Since, _ => throw Invalid()
        };
        var again = pending?.Repeat ?? (values.ContainsKey("repeat_sent") && Flag("repeat_sent"));
        var excluded = (pending?.Excluded ?? args.Strings("exclude_meeting_ids") ?? []).ToHashSet();
        var rows = await BackfillDialog.Inventory(settings.RecordingsDirectory, action, deleting, true).ConfigureAwait(false);
        var skip = rows.Where(r => excluded.Contains(MeetingId(r.Id))).Select(r => r.Id).ToArray();
        if (skip.Length != excluded.Count) throw Invalid();
        var preview = BackfillSelection.Preview(action, rows, DateTimeOffset.UtcNow, new BackfillLedger(root).Contains,
            range, again, skip, since == null ? null : DateOnly.FromDateTime(since.Value.LocalDateTime));
        var selection = McpContract.Hash(JsonSerializer.Serialize(preview.Events.Select(k => new { k.Meeting, k.Event, k.Revision })));
        token.ThrowIfCancellationRequested();
        var current = McpController.ReadConfiguration(store).Settings;
        var fresh = current.EventActions.SingleOrDefault(a => a.Id == handlerId);
        if (fresh == null || Fingerprint(fresh) != fingerprint || current.RecordingsDirectory != settings.RecordingsDirectory) throw Changed();
        if (pending != null)
        {
            if (!current.Mcp.AllowEventChanges || pending.Selection != selection || pending.Expires <= Environment.TickCount64) throw Changed();
            var id = runner.Start(action, preview, repeatSent: again, period: period);
            wake?.Invoke(id);
            return new() { ["run_id"] = id.ToString() };
        }
        var next = preview.Events.Count == 0 ? null : new Ticket(Guid.NewGuid(), Environment.TickCount64 + 300000,
            handlerId, fingerprint, period, again, [..excluded], selection);
        Interlocked.Exchange(ref ticket, next);
        var search = args.String("title_contains") ?? "";
        var visible = preview.Eligible.Where(m => !excluded.Contains(MeetingId(m.Id))
            && m.Title.Contains(search, StringComparison.OrdinalIgnoreCase)).ToArray();
        var meetings = visible.Skip(offset).Take(limit)
            .Select(m => new { meeting_id = MeetingId(m.Id), title = m.Title });
        return new() { ["preview_id"] = next?.Id.ToString(), ["handler"] = McpActions.Project(action),
            ["period"] = period, ["repeat_sent"] = again, ["items"] = JsonSerializer.SerializeToNode(meetings),
            ["meetings"] = preview.MeetingCount, ["events"] = preview.Events.Count, ["already_sent"] = preview.Sent,
            ["found"] = preview.Found, ["unavailable"] = preview.Unavailable, ["missing_date"] = preview.MissingDate,
            ["matching"] = visible.Length, ["recipient_label"] = action.Name + " · " + action.Id.ToString(),
            ["history_unknown"] = preview.HistoryUnknown };
    }
}
