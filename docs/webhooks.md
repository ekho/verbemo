# Deliver meeting events to n8n

1. In a new n8n workflow add a **Webhook** trigger. Use **POST**, a unique path and **Header Auth** with a header such as `X-API-Key` and a random value. Use the test URL only while the trigger listens for tests. For regular deliveries publish the workflow and copy its production URL.
2. In Verbemo open **Settings → Event actions → Add action**. Choose **Webhook**, enter a name and the HTTPS URL, select the events and choose which sections may leave the computer. Plain HTTP is allowed for loopback testing only. Redirects are rejected.
3. Choose Header Auth and enter the matching header name and complete value (including the prefix for `Authorization: Bearer …`). Basic Auth takes a username and password. None sends no credential. Secrets are stored in Keychain or Windows Credential Manager. Keep tokens out of URLs. The address itself is stored in settings.
4. **Test webhook** sends a synthetic example with `test: true` using the draft settings. Check the HTTP status, elapsed time and response preview. Route test requests away from production effects. Save the action. Multiple scripts and webhooks may subscribe independently.
5. In n8n read the JSON from `$json.body`. Store the delivery ID with a unique constraint alongside the data before acknowledging with 2xx. If a duplicate arrives, acknowledge the already stored ID. Use **Respond to Webhook** after durable storage. An immediate response confirms workflow start only.

## JSON v1

Example with all sections selected. Each occurrence shares an event ID across handlers. Each handler gets its own delivery ID, retained on automatic retries and manual replay. An intentional replay can therefore be ignored by a receiver that has already processed that ID.

```json
{
  "schema_version": 1,
  "event_id": "bd0a0a82-588d-4c8f-a565-02641db70482",
  "delivery_id": "e889bd42-cdaa-47d1-92d4-98aa625ade2c",
  "event": "summary.ready",
  "occurred_at": "2026-12-17T09:00:00Z",
  "test": true,
  "data": {
    "metadata": {
      "id": "demo", "title": "Demo", "meeting_id": "m_demo", "version_id": "v_demo",
      "started_at": "2026-12-17T09:00:00Z", "duration_seconds": 1, "source": "manual",
      "revision": "example-digest", "partial": false, "summary_stale": false,
      "participant_assignment": "complete"
    },
    "calendar": {
      "event_id": "demo", "event_id_source": "synthetic", "eventkit_external_id": null,
      "provider": null, "provider_event_id": null, "ical_uid": null,
      "title": "Demo", "calendar_title": "Work", "association": "confirmed",
      "scheduled_start": "2026-12-17T09:00:00Z", "scheduled_end": "2026-12-17T09:30:00Z",
      "time_zone": "UTC", "recurring": true, "detached": false,
      "occurrence_date": "2026-12-17T09:00:00Z", "conference_url": null
    },
    "participants": [{"participant_id": "mailto:alex@example.com", "name": "Alex",
                      "email": "alex@example.com", "organizer": true, "speaker_ids": ["me"]}],
    "transcript": [{"segment_index": 0, "start_ms": 0, "end_ms": 1000, "text": "Hello",
                    "speaker": "me", "speaker_name": "Alex", "participant_id": "mailto:alex@example.com"}],
    "speakers": {"me": "Alex"},
    "summary": "Demo summary"
  }
}
```

Only **Metadata** is selected by default. Existing configurations keep their original disclosure settings. For a self-contained export enable all seven boxes on that action. Test requests use synthetic data. Missing sections were not selected. Unavailable artifacts are null. Audio and calendar notes are excluded. Summary is Markdown.

## Joining deliveries

- Enable **Metadata** and **Extended metadata** together. The original `id` is the folder name. Use MCP's `meeting_id` within one library (moving or renaming the folder changes it). `started_at` is the recorded start, null for imports with only an import date. `partial` is the stored flag when available. Otherwise interrupted, recovered or stalled recordings report true, other recorded stop reasons false and unknown states null. It does not reflect MCP query warnings.
- Subscribe to `transcript.ready`, `speakers.ready` and `summary.ready`. Join on the same non-null `meeting_id` and `version_id`, including for archived summaries. Never attach a stale summary as current. A missing version cannot prove compatibility. A change to text, labels, timing or the diarization generation can change the version. A display-name correction can leave it unchanged.
- Compare `revision` for equality within the same producer and selection. It hashes the selected data before adding the revision, excluding envelope IDs and timestamps. It is neither an ordering key nor the MCP library revision. Deduplicate by `delivery_id`. Retries may arrive after newer events.
- Subscribe to `meeting.updated` for edits such as speaker corrections and calendar association changes where supported. Recompute the selected projection on receipt. There is no filesystem watcher for external transcript edits. An editor saving changed segments should emit the existing update for that version. No separate event type is required.
- **Transcript** uses zero-based file order and milliseconds from recording start. Keep `speaker` (MCP's `speaker_id`) even without a name. **Speakers** permits names. **Invitees and emails** permits calendar identities, including IDs that may contain email addresses, and segment links. Only observed labels with a saved link to a current invitee appear in `speaker_ids`. An empty list does not prove absence. Unknown labels never imply a person. Assignment is `complete`, `incomplete` or `unknown` (including mixed tracks). Legacy `legacy-N` IDs are positional within a snapshot.

## Calendar identity

**Calendar and link** is independent of invitees. Without a calendar snapshot expect null and an empty invitee list. Treat candidate and missing associations as unconfirmed. Conference links can grant access. Only HTTPS links without credentials, query or fragment are eligible. Older snapshots and platforms without an EventKit source may lack provenance and recurrence fields. No live calendar lookup occurs during delivery.

On macOS, [eventIdentifier](https://developer.apple.com/documentation/eventkit/ekevent/eventidentifier) is an EventKit lookup key that can change when an event moves calendars. [calendarItemExternalIdentifier](https://developer.apple.com/documentation/eventkit/ekcalendaritem/calendaritemexternalidentifier) is server-supplied, may have duplicates and is shared by occurrences. It is sent as `eventkit_external_id`. [occurrenceDate](https://developer.apple.com/documentation/eventkit/ekevent/occurrencedate) identifies the original slot even for a moved, detached occurrence. Preserve it separately from scheduled start. Floating dates require timezone context.

[Google Calendar](https://developers.google.com/workspace/calendar/api/v3/reference/events) uses distinct instance IDs and a shared iCalUID. EventKit does not guarantee either mapping. Leave provider, provider_event_id and ical_uid null without independent evidence. In n8n, use the external ID only as a candidate. Require a verified calendar and series mapping plus matching originalStartTime for recurring events. If these are missing or ambiguous, leave the event unmatched. Direct provider lookup would require a separate integration.

See [Configuration](configuration.md) for event codes and script behaviour.

## Recovery and privacy

Open **Processing → Webhooks** to filter history, cancel pending sends or send a stored snapshot again, including a success. Network failures, 408, 429 and 5xx retry after 10 seconds, 1 minute, 5 minutes, 30 minutes and then hourly for up to 24 hours from the event. Other failures require manual retry. Verbemo resumes pending work at launch. Correct missing credentials before retrying.

Every attempt uses the handler’s **current address and credentials**. Changing the URL redirects pending and replayed snapshots immediately, even if they contain sections no longer selected. Changing the selection affects future events only. Disabling pauses the handler. Recreating it under the same name does not reconnect old deliveries.

Snapshots contain readable meeting data in the local application profile. History and bodies expire after seven days by default. You can adjust this in the journal. Shortening retention purges expired data. Deleting a meeting removes ordinary snapshots. An explicitly subscribed `meeting.before_delete` snapshot survives until expiry. Data already transmitted cannot be recalled.
