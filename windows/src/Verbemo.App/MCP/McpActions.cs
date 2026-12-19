using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;

namespace Verbemo.App.MCP;

internal sealed class McpActions(AppSettingsStore store, SecretStore secrets, WebhookQueue queue,
    Action<Action<AppSettings>> update, Func<string,bool>? deleting = null, Action<Guid>? wake = null)
{
    internal McpWorkspace? Workspace { get; init; }
    private readonly McpArchive archive = new(store, deleting ?? (_ => false), wake);
    internal void ResetPreview() { archive.Reset(); Workspace?.DiscardPreview(); }
    internal record Command(string Description, string[] Required, string[] Optional, bool Writes = true);
    private static readonly string[] Fields = ["name","events","enabled","script","url","auth","field","secret","sections","backfill_rate"];
    internal static readonly Dictionary<string,Command> Commands = new()
    {
        ["describe_settings"] = new("List supported setting keys, value kinds, choices and restart requirements.", [], [], false),
        ["validate_settings"] = new("Validate a setting without writing. Pass a string, comma-separated list or true/false as text.", ["key", "value"], [], false),
        ["update_settings"] = new("Apply one validated setting after user confirmation. Never changes MCP access or secret paths.", ["key", "value", "confirm"], ["settings_revision"]),
        ["set_provider_secret"] = new("Set or rotate a write-only provider key. Provider: openai, anthropic, assemblyai, elevenlabs or openai-compatible (separate slot).", ["provider", "secret", "confirm"], []),
        ["list_models"] = new("List available model files and their installed state.", [], [], false),
        ["preview_deletion"] = new("Review an idle meeting before moving it to trash. A before-delete hook may send data.", ["meeting_id", "revision"], [], false),
        ["delete_meetings"] = new("Schedule the selected meeting or batch after approval. Use the returned deletion_id to undo the whole selection.", ["preview_id", "confirm"], []),
        ["undo_deletion"] = new("Cancel a scheduled deletion within the undo window.", ["deletion_id"], []),
        ["preview_processing"] = new("Preview finish, summary, retranscribe or fragment (start_ms, end_ms) before processing. Optional one-time engine for retranscribe. Review possible cloud uploads.", ["meeting_id", "revision", "operation"], ["start_ms", "end_ms", "engine"], false),
        ["read_live_transcript"] = new("Read a page of provisional speech for the active meeting. Pass next_cursor to continue. On gap, replace cached rows with the new page.", ["meeting_id"], ["offset", "limit", "cursor"], false),
        ["preview_import"] = new("Ask the local user to select media files. Only selected names are disclosed. Processing may use cloud providers.", [], []),
        ["start_import"] = new("Import the locally selected files only after explicit user approval.", ["preview_id", "confirm"], []),
        ["get_import"] = new("Read the last import result for this session.", ["job_id"], [], false),
        ["cancel_import"] = new("Cancel the active import started via MCP.", ["job_id", "confirm"], []),
        ["get_app_info"] = new("Get version and project, support and license links.", [], [], false),
        ["check_for_updates"] = new("Open the native update check with user approval.", ["confirm"], []),
        ["request_local_action"] = new("Request setup, finish_setup (local approval, settings and recording), audio_test, microphone, login_items, config_folder, mcp, storage, recording_folder or quit. Quit requires local approval while idle.", ["operation", "confirm"], []),
        ["control_playback"] = new("Control the selected meeting: play, play_from, seek, pause, stop, speed or volume. Use start_ms for play_from or seek, value string for speed or volume 0 to 1.", ["meeting_id", "operation"], ["start_ms", "value"]),
        ["download_model"] = new("Start downloading a model from list_models after confirmation.", ["model_id", "confirm"], []),
        ["cancel_model_download"] = new("Cancel a model download.", ["model_id", "confirm"], []),
        ["delete_model"] = new("Request deletion of an unused model. May require local approval and change transcription preferences.", ["model_id", "confirm"], []),
        ["assign_speaker"] = new("Set a speaker name or participant_id on the current version. Omit both to unlink.", ["meeting_id", "revision", "version_id", "speaker_id", "confirm"], ["name", "participant_id"]),
        ["check_provider"] = new("Check a supplied key at the official API for openai, anthropic, assemblyai or elevenlabs. Sends the key over HTTPS without saving it.", ["provider", "secret", "confirm"], []),
        ["preview_batch_deletion"] = new("Review 1–100 distinct idle meeting IDs. Before deletion handlers may transmit data. Pass the approved preview to delete_meetings.", ["meeting_ids"], [], false),
        ["list_job_history"] = new("List durable native jobs and MCP dispatch receipts for this library, most recently updated first.", [], ["offset", "limit"], false),
        ["get_job_history"] = new("Read a receipt by job_id or the UUID sent as idempotency_key. A returned command may have queued separate native work.", ["job_id"], [], false),
        ["request_setting_edit"] = new("Open the native editor for a schema key. recordings_dir uses the local picker. No supplied path, endpoint, credential or permission is accepted.", ["key", "confirm"], []),
        ["list_library_view"] = new("Return meeting IDs selected by the native view filters all, processing or attention, without changing the open view.", ["view"], ["offset", "limit"], false),
        ["get_playback"] = new("Inspect the open player for a meeting, including position, speed and volume.", ["meeting_id"], [], false),
        ["request_meeting_action"] = new("Ask locally to open folder, copy_transcript or copy_summary for the currently selected meeting. Format text or markdown.", ["meeting_id", "operation", "confirm"], ["format"]),
        ["open_app_view"] = new("Open a local page: allMeetings, processing, attention, general, recording, eventActions, transcription, summary, storage, mcp or about.", ["view"], ["meeting_id"]),
        ["start_recording"] = new("Start manual recording after explicit consent.", ["confirm"], ["title"]),
        ["change_recording"] = new("Pause, resume, rename or stop the active meeting by ID.", ["meeting_id", "operation", "confirm"], ["title"]),
        ["rename_meeting"] = new("Rename an idle meeting using the revision from get_meeting.", ["meeting_id", "revision", "title", "confirm"], []),
        ["set_summary_instruction"] = new("Set meeting summary instructions using the current revision.", ["meeting_id", "revision", "instruction", "confirm"], []),
        ["start_processing"] = new("Use preview_processing first. Run the exact previewed operation. Requires consent for possible cloud upload.", ["preview_id", "operation", "confirm"], []),
        ["get_capabilities"] = new("List available tools, platform and current handler write access.", [], [], false),
        ["get_app_status"] = new("Inspect setup, microphone permission, recording and processing activity. Does not request permission.", [], [], false),
        ["get_recording_status"] = new("Inspect setup, microphone permission, recording and processing activity. Does not request permission.", [], [], false),
        ["list_jobs"] = new("List current processing stages, ordered by meeting and stage. IDs identify a stage, not a historical execution.", [], ["offset", "limit"], false),
        ["get_job"] = new("Read a current meeting stage by job_id. A disappeared stage returns content_changed.", ["job_id"], [], false),
        ["preview_event_backfill"] = new("title_contains filters displayed rows only, never the send selection. Preview existing recordings for an enabled handler. Period day, week (default), month, quarter, all or ISO timestamp. No data sent. Review counts and destination with user.", ["handler_id"], ["period", "repeat_sent", "title_contains", "exclude_meeting_ids", "offset", "limit"], false),
        ["start_event_backfill"] = new("Only after explicit user approval of preview, pass its single-use preview_id and confirm=true within five minutes.", ["preview_id", "confirm"], [], true),
        ["list_event_backfills"] = new("List archive runs and counts by state.", [], ["handler_id"], false),
        ["get_event_backfill"] = new("List deliveries in an archive run.", ["run_id"], ["limit", "offset"], false),
        ["change_event_backfill"] = new("Explicitly confirm pause, resume, cancel, retry_failed, retry (delivery_id) or redirect (remaining events to changed recipient).", ["run_id", "operation", "confirm"], ["delivery_id"], true),
        ["list_event_actions"] = new("List scripts and webhooks without credentials or URLs.", [], [], false),
        ["update_event_settings"] = new("Set exactly one of timeout_seconds (1–600) or retention_days (1–365, expires old deliveries immediately).", [], ["timeout_seconds","retention_days"]),
        ["create_event_action"] = new("Create script (absolute script path) or webhook (url, auth none/header/basic, field header or username, write-only secret, sections). Disabled by default.",
            ["kind","name","events"], Fields[2..]),
        ["update_event_action"] = new("Patch a handler. Omit secret to keep it on unchanged destination and auth. Supply secret to rotate.", ["handler_id"], Fields),
        ["delete_event_action"] = new("Delete a handler and its credential.", ["handler_id"], []),
        ["test_webhook_draft"] = new("POST synthetic data to an unsaved webhook. Uses only supplied credentials, never stores them. Returns status only.", ["url"], ["auth","field","secret","sections","events"]),
        ["test_webhook"] = new("POST synthetic data to a saved webhook. Returns status only.", ["handler_id"], []),
        ["list_webhook_deliveries"] = new("List delivery history, newest first.", [], ["handler_id","state","limit","offset"], false),
        ["change_webhook_delivery"] = new("Use operation cancel, send_now, retry or replay.", ["delivery_id","operation"], [])
    };
    private static McpFailure Invalid() => new("invalid_params");
    internal static JsonObject Project(EventActionSettings item)
    {
        var result = new JsonObject { ["handler_id"] = item.Id.ToString(), ["name"] = item.Name,
            ["backfill_rate"] = item.BackfillRate, ["enabled"] = item.Enabled, ["events"] = JsonSerializer.SerializeToNode(item.Events),
            ["kind"] = item.Webhook is null ? "script" : "webhook" };
        if (item.Webhook is { } hook)
        {
            result["auth"] = hook.Auth;
            result["field"] = hook.Field;
            result["secret_configured"] = hook.Credential.HasValue;
            result["sections"] = JsonSerializer.SerializeToNode(item.BackfillSections);
        }
        else result["script"] = item.Script;
        return result;
    }

    internal static EventActionSettings Patch(JsonObject values, EventActionSettings? previous, Func<string,Guid> save)
    {
        var args = new McpArguments(values);
        var item = previous ?? new EventActionSettings { Enabled = false };
        if (args.Integer("backfill_rate", null, 0, 10) is long rate)
            item.BackfillRate = rate is 0 or 1 or 5 or 10 ? (int)rate : throw Invalid();
        item.Name = (args.String("name") ?? item.Name).Trim();
        if (args.Strings("events") is { } events) item.Events = [..events];
        if (values.ContainsKey("enabled"))
            item.Enabled = values["enabled"] is JsonValue flag && flag.TryGetValue<bool>(out var b) ? b : throw Invalid();
        if (item.Name.Length == 0 || item.Events.Count == 0 || item.Events.Distinct().Count() != item.Events.Count ||
            item.Events.Any(e => e is not ("meeting.created" or "meeting.updated" or "meeting.before_delete" or "summary.ready"
                or "audio.saved" or "transcript.ready" or "speakers.ready" or "processing.failed"))) throw Invalid();
        if (args.Choice("kind", ["script","webhook"], item.Webhook is null ? "script" : "webhook") == "script")
        {
            args.Keys(["handler_id","kind","name","events","enabled","script","backfill_rate"]);
            item.Script = args.String("script") ?? item.Script;
            if (!Path.IsPathFullyQualified(item.Script) || item.Script[1] != ':' || item.Script.Contains('\0')) throw Invalid();
            return item;
        }
        if (values.ContainsKey("script")) throw Invalid();
        var old = item.Webhook;
        var hook = old ?? new WebhookSettings(Guid.NewGuid(), "");
        hook = hook with { Url = args.String("url") ?? hook.Url, Auth = args.String("auth") ?? hook.Auth,
                           Field = args.String("field") ?? hook.Field };
        if (args.Strings("sections") is { } keys)
        {
            if (keys.Length == 0 || keys.Except(["metadata","details","calendar","participants","transcript","speakers","summary"]).Any()) throw Invalid();
            hook = hook with { Metadata = keys.Contains("metadata"), Details = keys.Contains("details"),
                Calendar = keys.Contains("calendar"), Participants = keys.Contains("participants"),
                Transcript = keys.Contains("transcript"), Speakers = keys.Contains("speakers"), Summary = keys.Contains("summary") };
        }
        if (hook.Endpoint is null || !WebhookClient.ValidAuth(hook)) throw Invalid();
        var secret = args.String("secret");
        if (hook.Auth == "none")
        {
            if (secret != null) throw Invalid();
            hook = hook with { Credential = null };
        }
        else if (secret != null)
        {
            if (string.IsNullOrWhiteSpace(secret) || secret.IndexOfAny(['\r','\n']) >= 0) throw Invalid();
            hook = hook with { Credential = save(secret) };
        }
        else if (old?.Credential == null || old.Url != hook.Url || old.Field != hook.Field || old.Auth != hook.Auth) throw Invalid();
        item.Webhook = hook;
        return item;
    }

    internal McpJournal Journal { get; } = new(Path.GetDirectoryName(store.ConfigPath)!);

    internal async Task<JsonObject> Call(string name, JsonObject values, CancellationToken token, McpLibrary.Runtime? runtime = null)
    {
        var command = Commands[name];
        if (!command.Writes || Workspace == null) return await Execute(name, values, token, runtime).ConfigureAwait(false);
        var settings = McpController.ReadConfiguration(store).Settings;
        var allowed = McpWorkspace.Scopes.TryGetValue(name, out var scope)
            ? Workspace.Grants.ContainsKey(scope) : settings.Mcp.AllowEventChanges;
        if (!allowed) throw new McpFailure("permission_denied");
        token.ThrowIfCancellationRequested();
        var clean = values.DeepClone().AsObject();
        clean.Remove("idempotency_key");
        new McpArguments(clean).Keys(command.Required.Concat(command.Optional));
        if (!command.Required.All(clean.ContainsKey) || (command.Required.Contains("confirm") &&
            !(clean["confirm"] is JsonValue consent && consent.TryGetValue<bool>(out var yes) && yes))) throw Invalid();
        return await Journal.Run(runtime?.Root ?? settings.RecordingsDirectory, name, new McpArguments(values),
            () => Execute(name, clean, token, runtime)).ConfigureAwait(false);
    }

    private async Task<JsonObject> Execute(string name, JsonObject values, CancellationToken token, McpLibrary.Runtime? runtime)
    {
        var command = Commands[name];
        var config = McpController.ReadConfiguration(store);
        var settings = config.Settings;
        if (McpWorkspace.Scopes.TryGetValue(name, out var scope))
        {
            if (runtime == null || Workspace == null || !Workspace.Grants.ContainsKey(scope)) throw new McpFailure("permission_denied");
            new McpArguments(values).Keys(command.Required.Concat(command.Optional));
            if (!command.Required.All(values.ContainsKey) || (command.Required.Contains("confirm") &&
                !(values["confirm"] is JsonValue consent && consent.TryGetValue<bool>(out var yes) && yes))) throw Invalid();
            if (name is "list_job_history" or "get_job_history")
                return Journal.History(runtime.Root, new McpArguments(values));
            return await Workspace.Call(name, values, runtime, token).ConfigureAwait(false);
        }
        if (command.Writes && !settings.Mcp.AllowEventChanges) throw new McpFailure("permission_denied");
        token.ThrowIfCancellationRequested();
        var args = new McpArguments(values);
        args.Keys(command.Required.Concat(command.Optional));
        if (!command.Required.All(values.ContainsKey)) throw Invalid();
        if (McpStatus.Supports(name))
        {
            var status = McpStatus.Call(name, args, runtime ?? throw new McpFailure("data_unreadable"), settings.Mcp.AllowEventChanges,
                File.Exists(Path.Combine(Path.GetDirectoryName(store.ConfigPath)!, "setup.json")), Workspace?.Grants.Keys.Order().ToArray() ?? []);
            if (name is "get_app_status" or "get_recording_status")
            {
                Workspace?.Diagnostics(status);
                status["history_write_failed"] = Journal.Unavailable;
            }
            return status;
        }
        Guid Id(string key) => Guid.TryParse(args.String(key), out var id) ? id : throw Invalid();
        Guid? handler = values.ContainsKey("handler_id") ? Id("handler_id") : null;
        if (name.Contains("event_backfill", StringComparison.Ordinal))
            return await archive.Call(name, values, settings, token).ConfigureAwait(false);
        switch (name)
        {
            case "update_event_settings":
                if (values.Count != 1) throw Invalid();
                if (args.Integer("timeout_seconds", null, 1, 600) is long seconds)
                    update(next => next.EventActionTimeoutSeconds = (int)seconds);
                else if (args.Integer("retention_days", null, 1, 365) is long days)
                    queue.Retention = (int)days;
                return new() { ["ok"] = true };
            case "list_webhook_deliveries":
                var state = args.Choice("state", ["waiting","delivered","failed","cancelled"]);
                var rows = queue.History().Where(r => (handler == null || handler == r.Handler) && (state == null || state == r.State)).ToArray();
                var items = rows.Skip((int)args.Integer("offset",0,0,int.MaxValue)!.Value).Take((int)args.Integer("limit",20,1,100)!.Value)
                    .Select(r => new { delivery_id = r.Id, handler_id = r.Handler, @event = r.Event, state = r.State,
                        running = queue.IsActive(r.Id), attempts = r.Attempts, created = r.Created, next_attempt = r.State == "waiting" && !queue.IsActive(r.Id) ? r.Next : (DateTimeOffset?)null, result = r.Result });
                return new() { ["total"] = rows.Length, ["items"] = JsonSerializer.SerializeToNode(items) };
            case "change_webhook_delivery":
                var op = args.Choice("operation", ["cancel","send_now","retry","replay"]) ?? throw Invalid();
                if (!queue.Change(Id("delivery_id"), op == "cancel", op)) throw new McpFailure("content_changed");
                return new() { ["ok"] = true };
            case "list_event_actions":
                return new() { ["items"] = new JsonArray(settings.EventActions.Select(Project).ToArray()),
                    ["timeout_seconds"] = settings.EventActionTimeoutSeconds is >= 1 and <= 600 ? settings.EventActionTimeoutSeconds : 5,
                    ["retention_days"] = queue.Retention, ["allow_event_changes"] = settings.Mcp.AllowEventChanges };
            case "test_webhook_draft":
            {
                var fields = values.DeepClone().AsObject();
                fields["kind"] = "webhook";
                fields["name"] = "Preview";
                if (!fields.ContainsKey("events")) fields["events"] = new JsonArray("meeting.created");
                var draft = Patch(fields, null, _ => Guid.NewGuid());
                var destination = draft.Webhook! with { Credential = null };
                var payload = WebhookClient.Snapshot(destination, draft.Events[0], Guid.NewGuid(), Guid.NewGuid(),
                    DateTimeOffset.UtcNow, "", "", test: true);
                token.ThrowIfCancellationRequested();
                if (!McpController.ReadConfiguration(store).Settings.Mcp.AllowEventChanges) throw new McpFailure("permission_denied");
                var resultCode = await WebhookClient.Post(destination, payload, args.String("secret")).ConfigureAwait(false);
                return new() { ["status"] = resultCode.Code };
            }
            case "test_webhook":
                var target = settings.EventActions.SingleOrDefault(a => a.Id == handler);
                if (target?.Webhook is not { } hook || target.Events.Count == 0) throw Invalid();
                var body = WebhookClient.Snapshot(hook, target.Events[0], Guid.NewGuid(), Guid.NewGuid(), DateTimeOffset.UtcNow,
                    Path.GetTempPath(), Path.GetTempPath(), test: true);
                var response = await WebhookClient.Post(hook, body).ConfigureAwait(false);
                return new() { ["status"] = response.Code };
        }
        Guid? fresh = null, remove = null;
        JsonObject result = new() { ["ok"] = true };
        try
        {
            update(next =>
            {
                token.ThrowIfCancellationRequested();
                if (!next.Mcp.AllowEventChanges) throw new McpFailure("permission_denied");
                var actions = next.EventActions;
                var previous = actions.SingleOrDefault(a => a.Id == handler);
                if (handler != null && previous == null) throw Invalid();
                var old = previous?.Webhook?.Credential;
                if (name == "delete_event_action") actions.Remove(previous!);
                else
                {
                    var item = Patch(values, previous, secret =>
                    {
                        var id = Guid.NewGuid();
                        secrets.Set(WebhookClient.Key(id), secret);
                        fresh = id;
                        return id;
                    });
                    if (previous == null) actions.Add(item);
                    result = Project(item);
                }
                if (old != null && !actions.Any(a => a.Webhook?.Credential == old)) remove = old;
            });
        }
        catch
        {
            if (fresh is Guid failed) secrets.Set(WebhookClient.Key(failed), null);
            throw;
        }
        if (remove is Guid obsolete) secrets.Set(WebhookClient.Key(obsolete), null);
        return result;
    }
}
