# Webhook event actions for macOS and Windows

[Issue #159](https://github.com/ekho/verbemo/issues/159) · 17 December 2026

## Problem Statement

Sending meeting events to n8n currently requires maintaining a local script. A local folder path is insufficient for a remote workflow. Users need to select what leaves the computer, recover after outages, and inspect or replay deliveries without reconstructing earlier meeting versions.

## Solution

Add Webhook alongside Script in Event actions. Capture selected data once per matching webhook. Send that snapshot using the handler's current destination on every attempt. Surface delivery history within Processing.

## User Stories

1. As a script user, I want my existing actions to keep running unchanged so I can upgrade without migration work.
2. As a user, I want to choose a handler type and one or more events when adding an action so I can route events independently.
3. As a user, I want several handlers for the same event so local scripts and remote workflows can run together.
4. As a user, I want to select data per webhook so each recipient gets only the intended sections.
5. As an n8n operator, I want Header Auth, Basic Auth or no authentication so I can match the incoming Webhook node.
6. As a user, I want a synthetic test with response diagnostics so I can check settings without sharing a real meeting.
7. As a workflow author, I want a versioned JSON envelope and stable identifiers so I can recognise retries.
8. As a user, I want the original snapshot preserved through edits and restarts so late delivery reflects the event.
9. As a user, I want queued work to follow URL and credential edits so I can correct a destination once.
10. As a user, I want automatic retries independent of meeting processing so an outage does not block recordings.
11. As a user, I want to inspect attempts, send now, cancel or replay even a success so I can diagnose a workflow.
12. As a user, I want a configurable history lifetime so I can limit retained meeting data.
13. As a user, I want deletion to remove ordinary snapshots while allowing an explicit before-delete webhook to finish so deletion workflows still work.

## Implementation Decisions

### Editor and delivery

Preserve script arguments, timeout, logging and deletion behaviour. Keep the existing event codes on both platforms. Offer meeting.created, meeting.updated, audio.saved, transcript.ready, speakers.ready, summary.ready, processing.failed and meeting.before_delete. Delivery failures never generate processing.failed.

Default to metadata only. Offer transcript, summary and speakers independently. For each subscribed action, capture the relevant meeting version at the event boundary, before later edits or deletion. Never add audio or fill missing sections from a later version.

POST versioned JSON. Proposed v1 fields are schema_version, event_id, delivery_id, event, occurred_at (UTC), test and data. Share event_id across handlers for one occurrence. Keep delivery_id and body stable across attempts for each handler. Omit unselected sections and use null for selected results not yet available. Document receiver deduplication and the possibility of duplicates after a lost response.

Persist the snapshot, stable handler reference and operational bookkeeping only. Resolve the current URL, authentication mode, headers and secrets immediately before every initial, automatic or manual send. Changing a URL redirects pending and replayed snapshots automatically, without confirmation. Explain this consequence beside the URL. Changing data selection affects future events only. Never match by name or fall back to another handler. Proposed behaviour for a disabled action is to pause pending sends. A removed action cannot send again, even if its name is reused.

Support custom headers including Header Auth, Basic Auth and None. Store credentials in Keychain or Windows Credential Manager. Keep secrets out of queue records, diagnostics and logs. Test the editor's current input with synthetic data and test=true. Show HTTP status, elapsed time and a bounded, redacted response body. Keep tests outside the live retry queue.

### Recovery and history

Persist before sending and resume on restart. Never wait for the network on the meeting processing path. Capture before-delete data while files exist. A failed webhook must not veto deletion. On meeting deletion cancel pending ordinary work, purge ordinary snapshots and prevent late callbacks from restoring them. Preserve explicitly subscribed meeting.before_delete deliveries through normal retention.

Proposed retry policy from the discussion: try immediately, then after 10 seconds, 1 minute, 5 minutes, 30 minutes and hourly up to 24 hours. Treat 2xx as accepted. Retry network failures, 408, 429 and 5xx. Surface other failures for manual retry. Never forward secrets through redirects. Acknowledge receipt separately from downstream workflow completion.

In Processing, separate meeting processing and webhook deliveries. Filter all, pending, delivered and failed. Show meeting, handler, event, time, attempts, last result and next attempt. Allow send now, cancellation, failure retry and successful replay. Prevent overlapping attempts for the same delivery. Show active and waiting deliveries in the compact macOS queue. Keep history and snapshots for seven days by default with configurable expiry and automatic cleanup.

## Testing Decisions

Use synthetic meetings, isolated settings and a local HTTP receiver on each platform. Exercise actual event producers and observe received requests and visible history. Reuse existing import, summary regeneration, deletion, settings and editor test patterns. Control time for retry and expiry tests.

- Run a script and two webhooks with different selections for one event. Compare both platforms against shared JSON examples for all eight events.
- Fail at endpoint A, edit the meeting, change selection, URL and credentials, restart and retry. Endpoint B must receive the original body with current credentials. Repeat manually after success. No second request goes to A.
- Exercise lost acknowledgments, unavailable secrets, disabled and removed handlers, retry exhaustion, cancellation, expiry and restart during delivery.
- Delete a meeting with pending deliveries. Verify removal of ordinary snapshots and delivery of the before-delete snapshot after restart.
- Check settings persistence, test diagnostics, journal controls, narrow layouts, both themes and keyboard accessibility on macOS and Windows. Record real n8n acceptance separately from local receiver results.

## Out of Scope

Audio transfer, arbitrary body templates, JWT creation, OAuth2 login, exactly-once workflow execution and changes to existing n8n workflows.

## Further Notes

The guaranteed snapshot is the data selected at event time. The destination is deliberately mutable. A new endpoint can receive historic data selected before the edit. A request already transmitted cannot be recalled.
