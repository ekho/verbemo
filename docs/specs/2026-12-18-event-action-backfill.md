# Backfill for event actions

Final product specification · 18 December 2026 · Decisions 1–35

Users can populate an integration with selected existing meetings without interrupting new events or reprocessing recordings. Both native apps support scripts and webhooks. Flutter Studio simulates the same controls, states and terminology with synthetic data. See the [glossary](../../GLOSSARY.md) and [implementation plan](../superpowers/plans/2026-12-18-event-action-backfill.md).

This describes target behavior. Ordinary webhook replay from history retains its existing delivery ID. No bulk operation starts from an upgrade, application launch or settings load. Previously confirmed runs may resume.

## Enabling and disabling (1–2, 6–7, 21, 28, 30)

- Users can disable an action without deleting it or losing its configuration or history. Skip new events while disabled, let in-flight work finish, pause queued work and resume it on re-enable unless a separate pause still applies.
- Offer backfill after saving a new enabled action or switching a disabled action on. Ordinary edits to an enabled action do not prompt.
- If a run is unfinished, show its status instead of offering another run. Preserve manual pauses and outstanding recipient confirmations. Suppress the automatic offer for an empty library.
- Keep the on/off switch visible in the list and editor. Prompt only after a successful save. The action is already enabled for new events. Declining backfill leaves it enabled. Existing meetings require explicit confirmation.
- Include “Отправить существующие записи…” in each enabled action's menu. Reuse the same dialog.

## Selection (3, 5, 13, 27–28)

- Filter by recording date. Offer the last 24 hours, 7 days (default), 30 days, 90 days, a custom start date and all time.
- Show the action and period. Recalculate meetings found, already sent, lacking applicable results, remaining unique meetings and outgoing event count when the period or repeat option changes. Label the confirmation with the event count.
- Skip successful submissions by action, recipient, meeting, event type and result version unless the user selects “Отправить повторно”.
- Start with a collapsed list and all eligible meetings selected. Allow title search, individual exclusions, select all and deselect all. Recalculate both meeting and event counts after selection changes.
- For an empty result explain why, allow a period change and disable submission.

Use “Отправить существующие записи?” with the action name, recipient, selected sections, period and counts. Use “Только новые записи” on enable and “Отмена” for manual entry. Closing the dialog sends nothing from the archive. For example, 147 matches minus 82 fully delivered and 5 with no applicable results leaves 60 selected meetings. If 34 contribute two events and 26 contribute one, confirm with “Отправить 94 события”. Count a partially delivered meeting once and only include its outstanding events by default.

## Delivery (4, 9, 14–15)

Use [current meeting data](../adr/0001-backfill-current-meeting-data.md). Target only the chosen action. Respect its subscriptions and data selection. Never trigger processing to produce missing results. Exclude processing.failed and meeting.before_delete.

A meeting with both a transcript and a summary generates two submissions for an action subscribed to both ready events. If only the transcript was already delivered successfully, the default selection sends just the summary.

## Eligibility

| Subscribed event | Required evidence |
| --- | --- |
| meeting.created | Existing meeting |
| meeting.updated | Confirmed manual change |
| audio.saved | Accessible audio |
| transcript.ready | Available transcript |
| speakers.ready | Available speaker results |
| summary.ready | Available summary |

Use only the current completed version. During reprocessing use the last ready result. Exclude archived versions. Track manual changes going forward and skip meeting.updated for legacy meetings without reliable evidence of an edit.

A changed result is eligible again (8–9). Keep [success markers](../adr/0002-retain-success-markers.md) separate from the journal. Warn about possible duplicates when previous delivery status is unknown for legacy data.

## Execution (11–12, 22–26, 33)

Run in the background, oldest recording first, sequentially per action. Prioritize new events. Show progress and error counts. Allow pause and cancellation. Resume unfinished work across restarts, respecting pauses and disabled actions.

Mark webhook backfill requests with `backfill: true` and script calls with `VERBEMO_BACKFILL=1`. Preserve existing positional arguments.

### Confirmation and retries

Freeze the selected meetings at confirmation. Use current data immediately before the first attempt for each event. Skip a version already delivered by a new live event during the run. Keep the webhook body and delivery_id unchanged across retries, including recovery after a failure. An intentional new submission via “Отправить повторно” gets a fresh delivery_id.

### Rate and lifetime

- In advanced action settings offer 1 (default), 5 or 10 backfill events per second or no limit. Respect Retry-After. Ordinary live events remain outside this throttle.
- Removing a meeting drops its queued backfill work and success markers. Before deleting an action warn with the number of outstanding submissions. Deletion cancels its unfinished work and clears its markers. Already transmitted data cannot be recalled.

## Recipient and data changes (16–18)

Treat a changed webhook URL or script path as a new recipient and offer backfill again. Renaming the action or rotating credentials preserves success markers. Offer resubmission with newly selected data when the webhook selection expands. Removing sections alone triggers no resend.

[Pause an unfinished run on recipient change](../adr/0003-confirm-backfill-recipient-changes.md). Let the user explicitly continue remaining work with the new recipient or cancel it. Already transmitted data stays with the previous recipient.

## Recovery and visibility (19–21, 29–31)

- Allow concurrent runs across actions. Open the existing run if a second run is requested for the same action.
- Reuse webhook retries with a 24-hour window starting when each event enters the delivery queue, excluding time spent manually paused or disabled. Waiting in the run before dispatch consumes none of this window. Script failures require manual retry. Continue after individual failures. Pause the run on authentication failure.
- In Processing, show shared run history for scripts and webhooks with action, period, progress, successes, errors, remaining work, details, pause and cancel. Show final totals and “Повторить неудачные” on completion. Link to details from a compact status in action settings.
- When Verbemo is in the background, send one system notification with the run outcome. Keep the result in Processing. Suppress per-item backfill notifications.

## Integration contract (12, 22, 31–34)

Backfill adds fields to JSON v1. Preserve existing event codes, event_id, delivery_id, schema_version, test flag and data selection. Never attach audio to a webhook, even for audio.saved. Ordinary events keep their existing contract. Example of the relevant fields for one real archive event using synthetic values:

```json
{
  "schema_version": 1,
  "event": "summary.ready",
  "event_id": "514793bf-392e-466b-aa27-ced01efe0aed",
  "delivery_id": "ec871218-b948-44dd-8225-9390cadb2df1",
  "test": false,
  "backfill": true,
  "backfill_id": "4ec82d5c-90ab-44f4-902d-09da896fa9a4",
  "occurred_at": "2026-12-18T10:00:00Z",
  "meeting_recorded_at": "2026-11-15T14:30:00Z",
  "data": {"metadata": {"id": "demo"}, "summary": "Demo"}
}
```

| JSON field | Script environment | Meaning |
| --- | --- | --- |
| backfill | VERBEMO_BACKFILL=1 | Archive event |
| backfill_id | VERBEMO_BACKFILL_ID | One UUID shared by the confirmed run |
| delivery_id | VERBEMO_DELIVERY_ID | One UUID per logical submission, stable on retry |
| occurred_at | VERBEMO_OCCURRED_AT | UTC time the archive event was formed |
| meeting_recorded_at | VERBEMO_MEETING_RECORDED_AT | UTC time of the recording |

Scripts receive the event code and actual meeting folder in the original order. Do not copy the meeting. Before a manual retry warn that files may have changed. Persist dispatch intent before launch. If Verbemo exits without a recorded outcome, show “Результат неизвестен”, allow explicit retry and continue the other items. Never silently rerun that script. A script may use the delivery ID to suppress repeated side effects. Neither transport guarantees exactly-once execution.

Keep live and archive activity distinguishable in Processing. Live delivery does not wait behind archive work. Recheck success before dispatch. A live success for the same version during the run supersedes queued archive work.

## Operational defaults for implementation

These resolve cases left implicit in the product decisions. Exercise them in both native suites and the prototype where visible.

- Use a rolling window ending at preview time, inclusive, with 24 hours per preset day. Custom dates start at local midnight. Exclude missing recording dates from bounded windows with an explanation. For all time include them with a null JSON recording timestamp and omit the corresponding script variable. Never substitute file modification time.
- Confirmation fixes the selected meeting/event pairs and maximum data scope. Later edits cannot silently add events or sections. Recheck availability and current permissions before dispatch. Skip newly ineligible items with a reason. If a stored retry body exceeds the current selection, pause it for explicit review or cancellation. Never rewrite a previously sent body under its original ID.
- Treat successful HTTP 2xx or script exit 0 as success. Treat HTTP 401/403 as an authorization pause. Preserve the existing transient retry schedule, honoring a longer Retry-After within the active retry budget. Expiry leaves a visible failure for manual retry. A delayed retry must not block other ready work. A user pause survives disabling and re-enabling.
- Cancellation stops new attempts and retries. Let in-flight work settle and report the actual outcome. Separate skipped, cancelled and unknown counts from successes and failures. Manual retry of failures excludes unknown script outcomes. Keep active retry bodies until completion, cancellation or deletion even if journal retention is shorter. Never persist credentials in run records.
- When a newly enabled action has a pending run, the existing run takes precedence over any new offer. A recipient change still requires explicit confirmation. Distinguish redirecting remaining work from starting a fresh run for a different recipient.

## Acceptance and delivery scope (35)

The [implementation plan](../superpowers/plans/2026-12-18-event-action-backfill.md) defines executable checks. Require parity of event selection, counts, identity, recovery and terminology on macOS and Windows. Exercise the real native settings and Processing screens with synthetic meetings, a loopback receiver and a harmless script. Verify narrow layouts, both themes, keyboard and accessibility. Verify Flutter Studio simulations separately, including errors and restarts. Publish user instructions and an n8n integration example that deduplicates by delivery_id, groups by backfill_id and suppresses archive notifications. Automated tests, native UI evidence, prototype evidence and actual n8n acceptance are distinct.
