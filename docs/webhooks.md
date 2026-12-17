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
    "metadata": {"id": "demo", "title": "Demo"},
    "transcript": [{"start_ms": 0, "end_ms": 1000, "text": "Hello", "speaker": "me"}],
    "speakers": {"me": "Alex"},
    "summary": "Demo summary"
  }
}
```

Only metadata is selected by default. Its ID is the meeting folder name. Transcript segments can include speaker labels. The speakers section maps labels to names. Summary is Markdown. Unselected sections are absent and unavailable selected results are null. Audio is never included. Event codes and script behaviour are described in [Configuration](configuration.md).

## Recovery and privacy

Open **Processing → Webhooks** to filter history, cancel pending sends or send a stored snapshot again, including a success. Network failures, 408, 429 and 5xx retry after 10 seconds, 1 minute, 5 minutes, 30 minutes and then hourly for up to 24 hours from the event. Other failures require manual retry. Verbemo resumes pending work at launch. Correct missing credentials before retrying.

Every attempt uses the handler’s **current address and credentials**. Changing the URL redirects pending and replayed snapshots immediately, even if they contain sections no longer selected. Changing the selection affects future events only. Disabling pauses the handler. Recreating it under the same name does not reconnect old deliveries.

Snapshots contain readable meeting data in the local application profile. History and bodies expire after seven days by default. You can adjust this in the journal. Shortening retention purges expired data. Deleting a meeting removes ordinary snapshots. An explicitly subscribed `meeting.before_delete` snapshot survives until expiry. Data already transmitted cannot be recalled.
