using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using System.Windows;
using static Verbemo.Core.Localization.Localized;
using Verbemo.Core.MCP;
using Verbemo.Core.Processing;
using Verbemo.Core.Configuration;

namespace Verbemo.App.MCP;

internal sealed class McpWorkspace(VerbemoRuntime app)
{
    internal static readonly Dictionary<string,string> Scopes = new()
    {
        ["describe_settings"] = "settings",
        ["validate_settings"] = "settings",
        ["update_settings"] = "settings",
        ["set_provider_secret"] = "secrets",
        ["list_models"] = "models",
        ["preview_deletion"] = "deletion",
        ["delete_meetings"] = "deletion",
        ["undo_deletion"] = "deletion",
        ["preview_processing"] = "processing",
        ["read_live_transcript"] = "live",
        ["preview_import"] = "imports",
        ["start_import"] = "imports",
        ["get_import"] = "imports",
        ["cancel_import"] = "imports",
        ["get_app_info"] = "navigation",
        ["check_for_updates"] = "navigation",
        ["request_local_action"] = "navigation",
        ["control_playback"] = "navigation",
        ["download_model"] = "models",
        ["cancel_model_download"] = "models",
        ["delete_model"] = "models",
        ["assign_speaker"] = "meetings",
        ["check_provider"] = "secrets",
        ["open_app_view"] = "navigation",
        ["start_recording"] = "recording",
        ["change_recording"] = "recording",
        ["rename_meeting"] = "meetings",
        ["set_summary_instruction"] = "meetings",
        ["start_processing"] = "processing",
    };
    private sealed record Preview(string Id, string Meeting, string Revision, string Operation, long Until, string Settings, RecordingRange? Range, string? Engine);
    private Preview? preview;
    private readonly Dictionary<string,(string Path, long Until)> deletions = [];
    private sealed record Media(string Path, long Size, DateTime WriteTime)
    {
        internal static Media Inspect(string path)
        {
            var f = new System.IO.FileInfo(path);
            if (!f.Exists || f.Attributes.HasFlag(System.IO.FileAttributes.ReparsePoint)) throw new McpFailure("content_changed");
            return new(path, f.Length, f.LastWriteTimeUtc);
        }
    }
    private sealed record Selection(string Id, long Until, Media[] Files, string Settings);
    private sealed record SettingsRevision(string Id, string Settings);
    private SettingsRevision? settingsRevision;
    private Selection? selection;
    private readonly Lock liveLock = new();
    private readonly List<LiveLine> lines = [];
    private string? liveDirectory;
    private string? importJob;
    private CancellationTokenSource? importing;
    private JsonObject importResult = new();

    internal void Diagnostics(JsonObject result)
    {
        var state = app.State;
        result["auto_record_enabled"] = app.Settings.AutoRecord.Enabled;
        result["auto_record_warning"] = app.AutoRecordWarning != null;
        if (!state.IsRecording) return;
        result["started_at"] = state.StartedAt?.ToString("O");
        result["trigger"] = state.Trigger?.ToString() == "Manual" ? "manual" : "mic-activity";
        if (app.MicrophoneDecibels is double mic && double.IsFinite(mic)) result["microphone_db"] = mic;
        if (app.SystemDecibels is double system && double.IsFinite(system)) result["system_db"] = system;
    }

    internal void RecordingChanged(string? path, bool recording)
    {
        lock (liveLock)
        {
            if (!recording || liveDirectory != path) lines.Clear();
            liveDirectory = recording ? path : null;
        }
    }

    internal void Append(LiveLine line)
    {
        lock (liveLock)
        {
            if (liveDirectory == null || !Grants.ContainsKey("live")) return;
            int index = lines.FindLastIndex(l => l.Id == line.Id && l.Speaker == line.Speaker);
            if (index >= 0) lines[index] = line;
            else lines.Add(line);
        }
    }

    private string? pendingQuit;

    internal void DiscardPreview()
    {
        Interlocked.Exchange(ref pendingQuit, null);
        Interlocked.Exchange(ref preview, null);
        Interlocked.Exchange(ref settingsRevision, null);
        Interlocked.Exchange(ref selection, null);
        lock (liveLock) lines.Clear();
    }

    private async Task RunImport(Media[] files, CancellationTokenSource source)
    {
        int imported = 0, failed = 0;
        try
        {
            foreach (var file in files)
            {
                if (source.IsCancellationRequested || !Grants.ContainsKey("imports")) break;
                try
                {
                    if (Media.Inspect(file.Path) != file) throw new McpFailure("content_changed");
                    await app.ImportAsync(file.Path, source.Token);
                    imported++;
                }
                catch (OperationCanceledException) { break; }
                catch (Exception) { failed++; }
            }
        }
        finally
        {
            importResult = new() { ["state"] = source.IsCancellationRequested || !Grants.ContainsKey("imports") ? "cancelled" : "finished",
                ["imported"] = imported, ["failed"] = failed };
            importing = null;
            source.Dispose();
        }
    }

    internal ConcurrentDictionary<string,bool> Grants { get; } = new();

    internal async Task<JsonObject> Call(string name, JsonObject values, McpLibrary.Runtime runtime, CancellationToken token)
    {
        runtime.Check();
        var args = new McpArguments(values);
        var invalid = new McpFailure("invalid_params");
        var changed = new McpFailure("content_changed");
        var title = args.String("title")?.Trim();
        if (title != null && (title.Length is 0 or > 512 || title.Contains('\r') || title.Contains('\n'))) throw invalid;
        string Configuration() => McpContract.Hash(SettingsDocument.ToNode(app.Settings).ToJsonString());
        var operation = args.String("operation") ?? "delete";
        Preview? pending = null;
        if (name is "delete_meetings" or "start_processing")
        {
            pending = Volatile.Read(ref preview);
            if (pending == null || pending.Id != args.String("preview_id") || pending.Operation != operation ||
                pending.Until <= Environment.TickCount64 || Interlocked.CompareExchange(ref preview, null, pending) != pending) throw changed;
        }
        var id = pending?.Meeting ?? args.String("meeting_id");
        var directory = (pending?.Revision ?? args.String("revision")) is { } revision
            ? await Task.Run(() => McpLibrary.ResolveIdle(id!, revision, runtime, args.String("version_id")), token).ConfigureAwait(false) : null;
        return await Application.Current.Dispatcher.InvokeAsync(async () =>
        {
            token.ThrowIfCancellationRequested();
            runtime.Check();
            if (!Grants.ContainsKey(Scopes[name])) throw new McpFailure("permission_denied");
            if (!string.Equals(System.IO.Path.TrimEndingDirectorySeparator(app.Settings.RecordingsDirectory), runtime.Root,
                StringComparison.OrdinalIgnoreCase)) throw changed;
            if (directory != null && (app.Deletions.IsPending(directory) || app.ProcessingStatusFor(directory)?.IsBusy == true
                || string.Equals(directory, app.State.SessionDirectory, StringComparison.OrdinalIgnoreCase) && app.State.IsRecording
                || new System.IO.DirectoryInfo(directory).Attributes.HasFlag(System.IO.FileAttributes.ReparsePoint))) throw changed;
            if (pending != null && pending.Settings != Configuration()) throw changed;
            switch (name)
            {
                case "check_provider": return await McpPreferences.CheckProvider(args, token);
                case "describe_settings" or "validate_settings" or "update_settings" or "set_provider_secret":
                    if (name == "update_settings")
                    {
                        var extra = args.String("key")?.Split('.')[0] switch
                        {
                            "auto_record" or "system_audio" or "mic_voice_processing" or "keep_audio" => "recording",
                            "transcription" or "summary" or "speaker_names" or "offline_echo_cancellation" or "transcript_echo_filter" => "processing",
                            "live_transcription" => "live",
                            _ => null
                        };
                        if (extra != null && !Grants.ContainsKey(extra)) throw new McpFailure("permission_denied");
                    }
                    if (args.String("settings_revision") is { } expected &&
                        (Volatile.Read(ref settingsRevision) is not { } currentVersion ||
                         currentVersion.Id != expected || currentVersion.Settings != Configuration())) throw changed;
                    var result = McpPreferences.Apply(app, name, args);
                    if (name is "validate_settings" or "describe_settings")
                    {
                        var settings = Configuration();
                        var version = Volatile.Read(ref settingsRevision);
                        if (version == null || version.Settings != settings)
                        {
                            version = new SettingsRevision(Guid.NewGuid().ToString(), settings);
                            Volatile.Write(ref settingsRevision, version);
                        }
                        result["settings_revision"] = version.Id;
                    }
                    return result;
                case "download_model" or "cancel_model_download" or "delete_model":
                    var model = args.String("model_id") ?? throw invalid;
                    if (!Verbemo.Core.Processing.ModelCatalog.Models.ContainsKey(model)) throw invalid;
                    if (name == "delete_model")
                    {
                        if (app.ModelInUse(model) || app.IsLocalModelDownloading(model)) throw changed;
                        app.DeleteModel(model);
                    }
                    else if (name == "cancel_model_download") app.CancelModelDownload(model);
                    else await app.EnsureLocalModelAsync(model, token);
                    return new JsonObject { ["state"] = "requested" };
                case "list_models":
                    var models = Verbemo.Core.Processing.ModelCatalog.Models.Select(pair => new {
                        model_id = pair.Key, installed = app.IsLocalModelReady(pair.Key),
                        size_bytes = app.LocalModelBytes(pair.Key), downloading = app.IsLocalModelDownloading(pair.Key) });
                    return new JsonObject { ["items"] = System.Text.Json.JsonSerializer.SerializeToNode(models) };
                case "read_live_transcript":
                    lock (liveLock)
                    {
                        if (liveDirectory == null || liveDirectory != app.State.SessionDirectory ||
                            McpContract.MeetingId(runtime.Root, System.IO.Path.GetFileName(liveDirectory)) != id) throw changed;
                        var offset = (int)(args.Integer("offset", null, 0, int.MaxValue) ?? 0);
                        var limit = (int)(args.Integer("limit", null, 1, 100) ?? 20);
                        var livePage = lines.Skip(offset).Take(limit).Select(line => new { speaker = line.Speaker, text = line.Text,
                            start_ms = (long)line.At.TotalMilliseconds, provisional = !line.IsFinal });
                        return new JsonObject { ["items"] = System.Text.Json.JsonSerializer.SerializeToNode(livePage), ["total"] = lines.Count };
                    }
                case "preview_import":
                    selection = null;
                    var picker = new Microsoft.Win32.OpenFileDialog { Multiselect = true, CheckFileExists = true,
                        Filter = "Audio / video|*.wav;*.mp3;*.m4a;*.ogg;*.mp4;*.mov;*.webm;*.flac;*.mkv;*.aac;*.wma" };
                    if (picker.ShowDialog(Application.Current.MainWindow) != true) throw changed;
                    token.ThrowIfCancellationRequested();
                    if (!Grants.ContainsKey("imports")) throw changed;
                    var files = picker.FileNames.Select(Media.Inspect).ToArray();
                    if (files.Select(f => f.Path).Distinct(StringComparer.OrdinalIgnoreCase).Count() != files.Length) throw invalid;
                    var selected = new Selection(Guid.NewGuid().ToString(), Environment.TickCount64 + 300000, files, Configuration());
                    Interlocked.Exchange(ref selection, selected);
                    return new JsonObject { ["preview_id"] = selected.Id,
                        ["files"] = System.Text.Json.JsonSerializer.SerializeToNode(files.Select(f => System.IO.Path.GetFileName(f.Path))) };
                case "start_import":
                    var list = Volatile.Read(ref selection);
                    if (list == null || list.Settings != Configuration() || list.Id != args.String("preview_id") || list.Until <= Environment.TickCount64 || importing != null ||
                        Interlocked.CompareExchange(ref selection, null, list) != list || list.Files.Any(f => Media.Inspect(f.Path) != f)) throw changed;
                    importJob = Guid.NewGuid().ToString();
                    importResult = new() { ["state"] = "running" };
                    importing = new CancellationTokenSource();
                    _ = RunImport(list.Files, importing);
                    return new JsonObject { ["job_id"] = importJob };
                case "get_import" or "cancel_import":
                    if (importJob == null || importJob != args.String("job_id")) throw changed;
                    if (name == "get_import") return importResult.DeepClone().AsObject();
                    if (importing == null) throw changed;
                    importing.Cancel();
                    break;
                case "get_app_info":
                    return new JsonObject { ["version"] = VerbemoRuntime.AppVersion, ["source"] = "https://github.com/ekho/verbemo",
                        ["support"] = "https://github.com/ekho/verbemo/issues",
                        ["licenses"] = "https://github.com/ekho/verbemo/blob/master/docs/origin.md" };
                case "check_for_updates":
                    _ = App.CheckForUpdatesAsync();
                    return new JsonObject { ["state"] = "requested" };
                case "request_local_action":
                    var request = Guid.NewGuid().ToString();
                    switch (operation)
                    {
                        case "quit":
                            bool Idle() => !app.State.IsRecording && !app.IsProcessing && importing == null &&
                                !ModelCatalog.Models.Keys.Any(app.IsLocalModelDownloading);
                            if (!Idle() || Interlocked.CompareExchange(ref pendingQuit, request, null) != null) throw changed;
                            try
                            {
                                if (System.Windows.MessageBox.Show(
                                    T("An MCP client requests quitting Verbemo. Quit?", "Клиент MCP просит завершить Verbemo. Выйти?"),
                                    "Verbemo", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes)
                                    return new JsonObject { ["request_id"] = request, ["state"] = "declined" };
                                runtime.Check();
                                if (Volatile.Read(ref pendingQuit) != request || !Grants.ContainsKey("navigation") || !Idle()) throw changed;
                                _ = Application.Current.Dispatcher.InvokeAsync(async () =>
                                {
                                    if (Idle() && Grants.ContainsKey("navigation")) await App.QuitAsync();
                                });
                            }
                            finally { Interlocked.CompareExchange(ref pendingQuit, null, request); }
                            break;
                        case "config_folder": VerbemoRuntime.Open(System.IO.Path.GetDirectoryName(app.ConfigPath)!); break;
                        case "login_items": VerbemoRuntime.Open("ms-settings:startupapps"); break;
                        case "setup" or "audio_test": App.ShowSetup(); break;
                        case "microphone": MicrophoneAccess.OpenSettings(); break;
                        case "mcp" or "storage":
                            if (Application.Current.MainWindow is not ApplicationWindow target) throw changed;
                            target.ShowDestination(operation == "mcp" ? ApplicationDestination.Mcp : ApplicationDestination.Storage);
                            target.Reveal();
                            break;
                        case "recording_folder": VerbemoRuntime.Open(runtime.Root); break;
                        default: throw invalid;
                    }
                    return new JsonObject { ["request_id"] = request, ["state"] = "requested" };
                case "control_playback":
                    if (Application.Current.MainWindow is not ApplicationWindow main) throw changed;
                    main.Library.Player.Control(runtime.Root, id!, args);
                    break;
                case "open_app_view":
                    if (Application.Current.MainWindow is not ApplicationWindow window ||
                        !Enum.TryParse<ApplicationDestination>(args.String("view"), true, out var page) ||
                        !string.Equals(page.ToString(), args.String("view"), StringComparison.OrdinalIgnoreCase)) throw invalid;
                    if (id != null && page != ApplicationDestination.AllMeetings) throw invalid;
                    window.ShowDestination(page);
                    if (id != null) { window.ShowAllMeetings(); window.Library.RevealMeeting(id); }
                    window.Reveal();
                    break;
                case "start_recording":
                    if (app.State.IsRecording || MicrophoneAccess.Read() != MicrophoneAccess.State.Allowed) throw changed;
                    await app.StartManualAsync();
                    if (app.State.SessionDirectory is not { } active || !app.State.IsRecording) throw changed;
                    if (title != null) await app.RenameRecordingAsync(title);
                    return new JsonObject { ["meeting_id"] = McpContract.MeetingId(runtime.Root, System.IO.Path.GetFileName(active)) };
                case "change_recording":
                    if (!app.State.IsRecording || app.State.SessionDirectory is not { } current ||
                        McpContract.MeetingId(runtime.Root, System.IO.Path.GetFileName(current)) != id) throw changed;
                    switch (args.String("operation"))
                    {
                        case "pause" when !app.State.IsPaused:
                        case "resume" when app.State.IsPaused: await app.TogglePauseAsync(); break;
                        case "stop": await app.StopManualAsync(DateTimeOffset.Now); break;
                        case "rename": await app.RenameRecordingAsync(title ?? throw invalid); break;
                        default: throw invalid;
                    }
                    break;
                case "preview_deletion" or "preview_processing":
                    if (name == "preview_processing" && operation is not ("finish" or "summary" or "retranscribe" or "fragment")) throw invalid;
                    var engine = args.String("engine");
                    if (engine != null && (operation != "retranscribe" ||
                        !TranscriptionSettings.CloudEngines.Contains(engine) && !TranscriptionSettings.LocalEngines.Contains(engine))) throw invalid;
                    RecordingRange? range = null;
                    string? plan = null;
                    if (operation == "fragment")
                    {
                        range = new RecordingRange(args.Integer("start_ms", null, 0, int.MaxValue) ?? throw invalid,
                            args.Integer("end_ms", null, 1, int.MaxValue) ?? throw invalid).Validate();
                        var fragment = await RecordingFragments.PlanAsync(directory!, range, token);
                        plan = fragment.Plan switch { FragmentPlan.Reuse => "reuseSegments", FragmentPlan.CreateFull => "needsFullTranscript", _ => "recognizeAudio" };
                    }
                    else if (values.ContainsKey("start_ms") || values.ContainsKey("end_ms")) throw invalid;
                    var ticket = new Preview(Guid.NewGuid().ToString(), id!, args.String("revision")!, operation, Environment.TickCount64 + 300000, Configuration(), range, engine);
                    Interlocked.Exchange(ref preview, ticket);
                    return new JsonObject { ["preview_id"] = ticket.Id, ["meeting_id"] = id, ["operation"] = operation,
                        ["engine"] = engine ?? app.Settings.Transcription.Engine,
                        ["summary_backend"] = app.GetValue("summary.backend")?.DeepClone(),
                        ["fragment_plan"] = plan, ["may_send_data"] = true, ["expires_seconds"] = 300, ["undo_ms"] = operation == "delete" ? JsonValue.Create(6500) : null };
                case "delete_meetings":
                    foreach (var old in deletions.Where(x => x.Value.Until <= Environment.TickCount64).ToArray()) deletions.Remove(old.Key);
                    var deletion = Guid.NewGuid().ToString();
                    deletions[deletion] = (directory!, Environment.TickCount64 + 6500);
                    app.Deletions.Schedule(directory!);
                    return new JsonObject { ["deletion_id"] = deletion, ["undo_ms"] = 6500 };
                case "undo_deletion":
                    if (!deletions.Remove(args.String("deletion_id") ?? throw invalid, out var entry) ||
                        entry.Until <= Environment.TickCount64 || !app.Deletions.TryUndo(entry.Path)) throw changed;
                    break;
                case "assign_speaker":
                    var speaker = args.String("speaker_id") ?? throw invalid;
                    var person = args.String("participant_id");
                    if (args.String("name") is { } display)
                    {
                        if (person != null) throw invalid;
                        await app.SetSpeakerNameAsync(directory!, speaker, display, token);
                    }
                    else
                    {
                        var calendar = await Verbemo.Core.Sessions.MeetingCalendarMetadata.ReadAsync(directory!, token);
                        var participant = calendar?.Participants.SingleOrDefault(p => p.Id == person);
                        if (person != null && participant == null) throw invalid;
                        if (!Grants.ContainsKey("meetings")) throw new McpFailure("permission_denied");
                        await app.SetSpeakerParticipantAsync(directory!, speaker, participant, token);
                    }
                    break;
                case "rename_meeting": await app.RenameSessionAsync(directory!, title ?? throw invalid); break;
                case "set_summary_instruction": await app.SetSummaryInstructionAsync(directory!, args.String("instruction") ?? throw invalid, token); break;
                case "start_processing":
                    switch (args.String("operation"))
                    {
                        case "fragment":
                            var selectedRange = pending?.Range ?? throw invalid;
                            var previewPlan = await RecordingFragments.PlanAsync(directory!, selectedRange, token);
                            if (!Grants.ContainsKey("processing") || Configuration() != pending.Settings) throw changed;
                            await app.ApplyFragmentAsync(directory!, selectedRange, previewPlan.Plan, null);
                            break;
                        case "finish": app.FinishProcessing(directory!); break;
                        case "summary": await app.RegenerateSummaryAsync(directory!, token); break;
                        case "retranscribe": await app.RetranscribeAsync(directory!, pending?.Engine); break;
                        default: throw invalid;
                    }
                    break;
                default: throw invalid;
            }
            return new JsonObject { ["ok"] = true };
        }).Task.Unwrap().ConfigureAwait(false);
    }
}
