using System.IO;
using Verbemo.App.MCP;
using Verbemo.Core.Configuration;

namespace Verbemo.App;

internal enum BackfillCommand { Pause, Resume, Disable, Enable, Recipient, Cancel, Redirect, RetryFailed, Retry }

internal sealed class BackfillOutcome
{
    internal static readonly BackfillOutcome Success = new();
    internal static readonly BackfillOutcome Authorization = new();
    internal static readonly BackfillOutcome Review = new();
    internal static BackfillOutcome Failure(string reason) => new() { Error = reason };
    internal static BackfillOutcome Skipped(string reason) => new() { Skip = reason };
    internal static BackfillOutcome Retry(TimeSpan delay) => new() { Delay = delay };
    internal string? Error { get; private init; }
    internal string? Skip { get; private init; }
    internal TimeSpan? Delay { get; private init; }
}

internal sealed class BackfillRunner(string root, Func<DateTimeOffset>? clock = null)
{
    internal static BackfillRunner Shared => new(McpProfile.Current().DataDirectory);
    private static readonly object Gate = new();
    private readonly BackfillStore store = new(root);
    private readonly BackfillLedger ledger = new(root);
    private DateTimeOffset Now => clock?.Invoke() ?? DateTimeOffset.UtcNow;

    // New choices apply to future runs. A pending item can only lose sections.
    internal static EventActionSettings Limited(EventActionSettings action, HashSet<string> sections)
    {
        if (action.Webhook is not { } hook) return action;
        return new EventActionSettings
        {
            Name = action.Name, Events = action.Events, Enabled = action.Enabled, BackfillRate = action.BackfillRate,
            Webhook = hook with
            {
                Metadata = hook.Metadata && sections.Contains("metadata"),
                Transcript = hook.Transcript && sections.Contains("transcript"),
                Summary = hook.Summary && sections.Contains("summary"),
                Speakers = hook.Speakers && sections.Contains("speakers"),
                Details = hook.Metadata && sections.Contains("metadata") && hook.Details && sections.Contains("details"),
                Calendar = hook.Calendar && sections.Contains("calendar"),
                Participants = hook.Participants && sections.Contains("participants")
            }
        };
    }

    internal bool AlreadyDelivered(BackfillItem item) =>
        item.RepeatRevision != item.Key.Revision && ledger.Contains(item.Key);

    internal List<BackfillRun> Runs() { lock (Gate) return store.Runs(); }

    internal BackfillRun Read(Guid id) { lock (Gate) return store.Read(id); }

    internal bool ClaimNotification(Guid id, bool foreground)
    {
        lock (Gate)
        {
            var run = store.Read(id);
            if (run.Active || run.CompletionHandled) return false;
            run.CompletionHandled = true;
            store.Save(run);
            return !foreground;
        }
    }

    internal Guid Start(EventActionSettings action, BackfillPreview preview, int? rate = null,
        bool repeatSent = false, string period = "")
    {
        lock (Gate)
        {
            if (store.Runs().FirstOrDefault(run => run.ActionId == action.Id && run.Active) is { } existing) return existing.Id;
            var speed = rate ?? action.BackfillRate;
            if (!action.Enabled || preview.Events.Count == 0 || speed is not (0 or 1 or 5 or 10) ||
                preview.Events.Any(key => key.ActionId != action.Id || key.Recipient != action.RecipientFingerprint ||
                    !key.Sections.SetEquals(action.BackfillSections) || !action.Events.Contains(key.Event)))
                throw new ArgumentException("Invalid backfill confirmation", nameof(preview));
            var id = Guid.NewGuid();
            var dates = preview.Eligible.ToDictionary(row => row.Id, row => row.RecordedAt);
            var items = preview.Events.Select(key => new BackfillItem(id, key, dates.GetValueOrDefault(key.Meeting))
            {
                RepeatRevision = repeatSent && ledger.Contains(key) ? key.Revision : null
            }).ToList();
            store.Save(new(id, action.Id, action.Name, period, action.Webhook != null, speed, Now, action.BackfillSections, items)
                { Recipient = action.RecipientFingerprint });
            return id;
        }
    }

    internal BackfillRun Transition(Guid id, BackfillCommand command, EventActionSettings? action = null, Guid? deliveryId = null)
    {
        lock (Gate)
        {
            var run = store.Read(id);
            List<Guid> discard = [];
            switch (command)
            {
                case BackfillCommand.Pause: run.Pauses.Add(BackfillPause.Manual); break;
                case BackfillCommand.Resume:
                    run.Pauses.ExceptWith([BackfillPause.Manual, BackfillPause.Authorization, BackfillPause.Review]);
                    break;
                case BackfillCommand.Recipient: run.Pauses.Add(BackfillPause.Recipient); break;
                case BackfillCommand.Disable: run.Pauses.Add(BackfillPause.Disabled); break;
                case BackfillCommand.Enable: run.Pauses.Remove(BackfillPause.Disabled); break;
                case BackfillCommand.Cancel:
                    run.Cancelled = true;
                    foreach (var item in run.Items.Where(row => row.State != BackfillState.Sending))
                    {
                        if (item.HasBody) discard.Add(item.DeliveryId);
                        item.HasBody = false;
                        if (item.State == BackfillState.Pending) item.Finish(BackfillState.Cancelled);
                    }
                    break;
                case BackfillCommand.Redirect:
                    if (action == null || action.Id != run.ActionId ||
                        run.Items.Any(row => row.State == BackfillState.Sending)) return run;
                    action = Limited(action, run.Sections);
                    run.Recipient = action.RecipientFingerprint;
                    run.Pauses.Remove(BackfillPause.Recipient);
                    for (int i = 0; i < run.Items.Count; i++)
                    {
                        var old = run.Items[i];
                        if (old.State != BackfillState.Pending) continue;
                        if (old.HasBody) discard.Add(old.DeliveryId);
                        var key = new BackfillKey(action, old.Key.Meeting, old.Key.Event, old.Key.Revision);
                        run.Items[i] = new(id, key, old.RecordedAt);
                    }
                    break;
                case BackfillCommand.RetryFailed:
                case BackfillCommand.Retry:
                    if (run.Cancelled || store.Runs().Any(other => other.Id != id && other.ActionId == run.ActionId && other.Active))
                        return run;
                    foreach (var row in run.Items)
                    {
                        if (command == BackfillCommand.Retry)
                        {
                            if (row.DeliveryId != deliveryId || row.State is not (BackfillState.Failed or BackfillState.Unknown)) continue;
                        }
                        else if (row.State != BackfillState.Failed) continue;
                        if (row.State == BackfillState.Unknown && ledger.Contains(row.Key)) row.RepeatRevision = row.Key.Revision;
                        row.State = BackfillState.Pending;
                        row.Reason = null;
                        row.Deadline = row.ReadyAt = null;
                    }
                    break;
            }
            run.UpdatePause(Now);
            store.Save(run);
            discard.ForEach(store.Discard);
            return run;
        }
    }

    // Prepare without holding the gate. Recheck that this is still the same ready
    // attempt before publishing dispatch intent.
    internal BackfillItem? Next(Guid id, EventActionSettings action, bool livePending = false, Func<BackfillItem, bool>? prepare = null)
    {
        while (!livePending)
        {
            BackfillRun run;
            lock (Gate) run = store.Read(id);
            var now = Now;
            if (action.Id != run.ActionId || !run.Active || run.Cancelled || run.Paused ||
                run.Items.Any(row => row.State == BackfillState.Sending) || run.NextAt > now) return null;
            if (!action.Enabled) { Transition(id, BackfillCommand.Disable); return null; }
            var item = run.Items.FirstOrDefault(row => row.State == BackfillState.Pending &&
                (row.ReadyAt == null || row.ReadyAt <= now || row.Deadline <= now));
            if (item == null) return null;
            if (action.RecipientFingerprint != item.Key.Recipient ||
                (item.HasBody && !item.Key.Sections.IsSubsetOf(action.BackfillSections)))
            {
                lock (Gate)
                {
                    var current = store.Read(id);
                    if (current.Recipient != run.Recipient) return null;
                    current.Pauses.Add(action.RecipientFingerprint != item.Key.Recipient ? BackfillPause.Recipient : BackfillPause.Review);
                    current.UpdatePause(Now);
                    store.Save(current);
                }
                return null;
            }
            var hadBody = item.HasBody;
            var snapshot = hadBody ? store.Snapshot(item.DeliveryId) : null;
            item.Body = snapshot?.ToArray();
            if (item.Attempts == 0) item.OccurredAt = now;
            if (item.Deadline <= now) item.Finish(BackfillState.Failed, "expired");
            else if (!action.Events.Contains(item.Key.Event)) item.Finish(BackfillState.Skipped, "unsubscribed");
            else if (prepare?.Invoke(item) == false) item.Finish(BackfillState.Skipped, "unavailable");
            lock (Gate)
            {
                var current = store.Read(id);
                var time = Now;
                int index = current.Items.FindIndex(row => row.DeliveryId == item.DeliveryId);
                if (current.Paused || current.Cancelled || current.NextAt > time ||
                    current.Items.Any(row => row.State == BackfillState.Sending) || index < 0 ||
                    current.Items[index].State != BackfillState.Pending || current.Items[index].Attempts != item.Attempts) return null;
                var original = current.Items[index];
                if (snapshot != null)
                {
                    item.Body = snapshot;
                    item.Key = original.Key;
                    item.OccurredAt = original.OccurredAt;
                }
                if (item.Key.Meeting != original.Key.Meeting || item.Key.Event != original.Key.Event ||
                    item.Key.ActionId != action.Id || item.Key.Recipient != current.Recipient ||
                    !item.Key.Sections.IsSubsetOf(current.Sections) ||
                    (item.State == BackfillState.Pending && !item.Key.Sections.IsSubsetOf(action.BackfillSections)))
                    throw new InvalidDataException("Invalid backfill scope");
                item.Deadline = original.Deadline;
                if (item.State == BackfillState.Pending && item.Deadline <= time) item.Finish(BackfillState.Failed, "expired");
                if (item.State == BackfillState.Pending && AlreadyDelivered(item))
                    item.Finish(BackfillState.Skipped, "delivered");
                if (item.State == BackfillState.Pending)
                {
                    item.State = BackfillState.Sending;
                    item.Attempts++;
                    item.HasBody = item.Body != null;
                    if (current.Webhook) item.Deadline ??= time.AddDays(1);
                    if (current.Rate > 0) current.NextAt = time.AddMilliseconds(1000 / current.Rate);
                }
                current.Items[index] = item;
                store.Save(current, item.HasBody && !hadBody ? item : null);
                if (hadBody && !item.HasBody) store.Discard(item.DeliveryId);
                if (item.State == BackfillState.Sending) return item;
            }
        }
        return null;
    }

    internal BackfillRun Complete(BackfillItem item, BackfillOutcome outcome)
    {
        lock (Gate)
        {
            var run = store.Read(item.RunId);
            var row = run.Items.FirstOrDefault(r => r.DeliveryId == item.DeliveryId);
            if (row == null || row.State != BackfillState.Sending || row.Attempts != item.Attempts) return run;
            var now = Now;
            if (ReferenceEquals(outcome, BackfillOutcome.Success))
            {
                ledger.Mark(row.Key);
                row.Finish(BackfillState.Success);
            }
            else if (outcome.Error is { } error) row.Finish(BackfillState.Failed, error);
            else if (outcome.Skip is { } reason) row.Finish(BackfillState.Skipped, reason);
            else if (outcome.Delay is { } delay)
            {
                if (run.Webhook && !run.Cancelled)
                {
                    row.ReadyAt = now + delay;
                    row.State = BackfillState.Pending;
                }
                else row.Finish(BackfillState.Failed, "retry stopped");
            }
            else if (run.Cancelled && ReferenceEquals(outcome, BackfillOutcome.Authorization))
                row.Finish(BackfillState.Failed, "authorization");
            else if (run.Cancelled) row.Finish(BackfillState.Cancelled);
            else
            {
                run.Pauses.Add(ReferenceEquals(outcome, BackfillOutcome.Authorization) ? BackfillPause.Authorization : BackfillPause.Review);
                row.State = BackfillState.Pending;
            }
            if (run.Cancelled) row.HasBody = false;
            run.UpdatePause(now);
            store.Save(run);
            if (item.HasBody && !row.HasBody) store.Discard(item.DeliveryId);
            return run;
        }
    }

    internal void Recover()
    {
        lock (Gate)
        {
            var runs = store.Runs(scrubOrphans: true);
            foreach (var run in runs)
            {
                var row = run.Items.FirstOrDefault(item => item.State == BackfillState.Sending);
                if (row == null) continue;
                bool hadBody = row.HasBody;
                // A concurrent live success cannot acknowledge a script's side effects.
                if (!run.Webhook) row.Finish(BackfillState.Unknown);
                else if (row.RepeatRevision == null && ledger.Contains(row.Key)) row.Finish(BackfillState.Success);
                else if (run.Cancelled) row.Finish(BackfillState.Cancelled);
                else row.State = BackfillState.Pending;
                store.Save(run);
                if (hadBody && !row.HasBody) store.Discard(row.DeliveryId);
            }
        }
    }

    internal void Purge(Guid actionId)
    {
        lock (Gate)
        {
            foreach (var run in store.Runs().Where(run => run.ActionId == actionId)) store.Remove(run);
            ledger.Purge(actionId);
        }
    }

    internal void Purge(string meeting)
    {
        lock (Gate)
        {
            foreach (var run in store.Runs())
            {
                var deleted = run.Items.Where(item => string.Equals(item.Key.Meeting, meeting, StringComparison.OrdinalIgnoreCase)).ToList();
                if (deleted.Count == 0) continue;
                run.Items.RemoveAll(deleted.Contains);
                store.Save(run);
                foreach (var item in deleted.Where(row => row.HasBody)) store.Discard(item.DeliveryId);
            }
            ledger.Purge(meeting);
        }
    }
}
