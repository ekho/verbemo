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
        ["preview_batch_deletion"] = "deletion",
        ["list_job_history"] = "history",
        ["get_job_history"] = "history",
        ["request_setting_edit"] = "settings",
        ["list_library_view"] = "navigation",
        ["get_playback"] = "navigation",
        ["request_meeting_action"] = "navigation",
        ["open_app_view"] = "navigation",
        ["start_recording"] = "recording",
        ["change_recording"] = "recording",
        ["rename_meeting"] = "meetings",
        ["set_summary_instruction"] = "meetings",
        ["start_processing"] = "processing",
    };
    private sealed record Preview(string Id, string Meeting, string Revision, string Operation, long Until, string Settings, RecordingRange? Range, string? Engine);
    private Preview? preview;
    private sealed record Candidate(string Id, string Path, string Revision);
    private sealed record Batch(string Id, long Until, string Settings, Candidate[] Items);
    private Batch? batch;
    private readonly Dictionary<string,(string Path, long Until, Guid Generation)> deletions = [];
    private readonly Dictionary<string,(long Until, List<(string Meeting, string Token)> Items)> groups = [];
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
    private (string Token, int Offset, string Digest)? liveCursor;
    private string? importJob;
    private CancellationTokenSource? importing;
    private JsonObject importResult = new();

    internal void Diagnostics(JsonObject result)
    {
        var state = app.State;
        result["auto_record_enabled"] = app.Settings.AutoRecord.Enabled;
        result["auto_record_warning"] = app.AutoRecordWarning != null;
        result["auto_record_state"] = McpStatus.Automation(app.AutoRecord.Phase, app.AutoRecord.Enabled, app.AutoRecordWarning != null);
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
            if (!recording || liveDirectory != path) { lines.Clear(); liveCursor = null; }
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
        Interlocked.Exchange(ref batch, null);
        Interlocked.Exchange(ref preview, null);
        Interlocked.Exchange(ref settingsRevision, null);
        Interlocked.Exchange(ref selection, null);
        lock (liveLock) { lines.Clear(); liveCursor = null; }
    }

    private async Task RunImport(Media[] files, CancellationTokenSource source)
    {
        int imported = 0, failed = 0;
        var results = new JsonArray();
        importResult["items"] = results;
        try
        {
            foreach (var file in files)
            {
                if (source.IsCancellationRequested || !Grants.ContainsKey("imports")) break;
                try
                {
                    if (Media.Inspect(file.Path) != file) throw new McpFailure("content_changed");
                    var dir = await app.ImportAsync(file.Path, source.Token);
                    results.Add(new JsonObject { ["file"] = System.IO.Path.GetFileName(file.Path), ["state"] = "imported",
                        ["meeting_id"] = McpContract.MeetingId(System.IO.Path.GetDirectoryName(dir)!, System.IO.Path.GetFileName(dir)) });
                    imported++;
                }
                catch (OperationCanceledException) { break; }
                catch (Exception)
                {
                    results.Add(new JsonObject { ["file"] = System.IO.Path.GetFileName(file.Path), ["state"] = "failed" });
                    failed++;
                }
            }
        }
        finally
        {
            importResult = new() { ["state"] = source.IsCancellationRequested || !Grants.ContainsKey("imports") ? "cancelled" : "finished",
                ["imported"] = imported, ["failed"] = failed, ["items"] = results.DeepClone() };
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
        var approved = name == "delete_meetings" ? Volatile.Read(ref batch) : null;
        Candidate[]? candidates = null;
        if (name == "preview_batch_deletion" || approved != null)
        {
            if (approved != null && (approved.Id != args.String("preview_id") || approved.Until <= Environment.TickCount64 ||
                Interlocked.CompareExchange(ref batch, null, approved) != approved)) throw changed;
            var ids = approved?.Items.Select(i => i.Id).ToArray() ?? args.Strings("meeting_ids") ?? throw invalid;
            if (ids.Length is < 1 or > 100 || ids.Distinct().Count() != ids.Length) throw invalid;
            candidates = await Task.Run(() => ids.Select(meetingId =>
            {
                var item = McpLibrary.InspectIdle(meetingId, runtime);
                return new Candidate(meetingId, item.Path, item.Revision);
            }).ToArray(), token).ConfigureAwait(false);
        }
        else if (name is "delete_meetings" or "start_processing")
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
            if (candidates != null)
            {
                if (candidates.Any(c => app.Deletions.IsPending(c.Path) || app.ProcessingStatusFor(c.Path)?.IsBusy == true ||
                    string.Equals(c.Path, app.State.SessionDirectory, StringComparison.OrdinalIgnoreCase) && app.State.IsRecording ||
                    new System.IO.DirectoryInfo(c.Path).Attributes.HasFlag(System.IO.FileAttributes.ReparsePoint))) throw changed;
                if (approved == null)
                {
                    var planId = Guid.NewGuid().ToString();
                    Interlocked.Exchange(ref preview, null);
                    Interlocked.Exchange(ref batch, new Batch(planId, Environment.TickCount64 + 300000, Configuration(), candidates));
                    return new JsonObject { ["preview_id"] = planId, ["expires_seconds"] = 300, ["undo_ms"] = 6500,
                        ["may_send_data"] = true, ["meeting_ids"] = System.Text.Json.JsonSerializer.SerializeToNode(candidates.Select(c => c.Id)) };
                }
                if (!approved.Items.SequenceEqual(candidates) || approved.Settings != Configuration() || approved.Until <= Environment.TickCount64) throw changed;
                var group = Guid.NewGuid().ToString();
                var until = Environment.TickCount64 + 6500;
                var items = new JsonArray();
                var tokens = new List<(string, string)>();
                foreach (var old in groups.Where(x => x.Value.Until <= Environment.TickCount64).ToArray()) groups.Remove(old.Key);
                foreach (var old in deletions.Where(x => x.Value.Until <= Environment.TickCount64).ToArray()) deletions.Remove(old.Key);
                foreach (var candidate in candidates)
                {
                    Guid? generation;
                    try { generation = app.Deletions.ScheduleTracked(candidate.Path); }
                    catch (InvalidOperationException) { generation = null; }
                    var resultItem = new JsonObject { ["meeting_id"] = candidate.Id,
                        ["state"] = generation == null ? "rejected" : "scheduled" };
                    if (generation != null)
                    {
                        var key = Guid.NewGuid().ToString();
                        deletions[key] = (candidate.Path, until, generation.Value);
                        tokens.Add((candidate.Id, key));
                        resultItem["deletion_id"] = key;
                    }
                    items.Add(resultItem);
                }
                groups[group] = (until, tokens);
                return new JsonObject { ["deletion_id"] = group, ["undo_ms"] = 6500, ["items"] = items };
            }
            switch (name)
            {
                case "request_setting_edit":
                    var settingKey = args.String("key") ?? throw invalid;
                    if (!SettingsSchema.Entries.Any(e => e.Path == settingKey)) throw invalid;
                    if (Application.Current.MainWindow is not ApplicationWindow editor) throw changed;
                    editor.ShowDestination(SettingsContentView.Destination(settingKey));
                    editor.Reveal();
                    var editState = "opened";
                    if (settingKey == "recordings_dir")
                    {
                        editState = editor.ChooseRecordingsFolder(() => {
                            runtime.Check();
                            return !token.IsCancellationRequested && Grants.ContainsKey("settings");
                        }) ? "selected" : "declined";
                    }
                    return new JsonObject { ["request_id"] = Guid.NewGuid().ToString(), ["state"] = editState };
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
                        size_bytes = app.LocalModelBytes(pair.Key), downloading = app.IsLocalModelDownloading(pair.Key),
                        partial = !app.IsLocalModelReady(pair.Key) && app.LocalModelBytes(pair.Key) > 0,
                        download_bytes = pair.Value.Size, can_delete = app.LocalModelBytes(pair.Key) > 0 &&
                            !app.ModelInUse(pair.Key) && !app.IsLocalModelDownloading(pair.Key) });
                    var drive = System.IO.Path.GetPathRoot(app.ConfigPath);
                    return new JsonObject { ["items"] = System.Text.Json.JsonSerializer.SerializeToNode(models),
                        ["free_bytes"] = drive == null ? null : new System.IO.DriveInfo(drive).AvailableFreeSpace };
                case "read_live_transcript":
                    lock (liveLock)
                    {
                        if (liveDirectory == null || liveDirectory != app.State.SessionDirectory ||
                            McpContract.MeetingId(runtime.Root, System.IO.Path.GetFileName(liveDirectory)) != id) throw changed;
                        var offset = (int)(args.Integer("offset", null, 0, int.MaxValue) ?? 0);
                        var limit = (int)(args.Integer("limit", null, 1, 100) ?? 20);
                        var all = lines.Select(line => new { speaker = line.Speaker, text = line.Text,
                            start_ms = (long)line.At.TotalMilliseconds, provisional = !line.IsFinal }).ToArray();
                        string Digest(int n) => McpContract.Hash(System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(all.Take(n)));
                        var gap = offset > all.Length;
                        if (args.String("cursor") is { } cursor)
                        {
                            if (values.ContainsKey("offset")) throw invalid;
                            if (liveCursor is { } last && last.Token == cursor && last.Offset <= all.Length && last.Digest == Digest(last.Offset))
                                offset = last.Offset;
                            else gap = true;
                        }
                        if (gap) offset = 0;
                        var end = offset + Math.Min(limit, all.Length - offset);
                        var next = Guid.NewGuid().ToString();
                        liveCursor = (next, end, Digest(end));
                        return new JsonObject { ["items"] = System.Text.Json.JsonSerializer.SerializeToNode(all.Skip(offset).Take(limit)),
                            ["total"] = all.Length, ["gap"] = gap, ["next_cursor"] = next };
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
                        case "setup": App.ShowSetup(); break;
                        case "finish_setup":
                            if (!Grants.ContainsKey("settings") || !Grants.ContainsKey("recording")) throw new McpFailure("permission_denied");
                            if (app.IsSetupComplete) throw changed;
                            if (System.Windows.MessageBox.Show(T("Finish setup and start configured automation?", "Завершить настройку и запустить настроенную автоматизацию?"),
                                "Verbemo", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes)
                                return new JsonObject { ["request_id"] = request, ["state"] = "declined" };
                            runtime.Check();
                            if (!Grants.ContainsKey("settings") || !Grants.ContainsKey("recording") || !Grants.ContainsKey("navigation")) throw changed;
                            await app.CompleteSetupAsync();
                            return new JsonObject { ["request_id"] = request, ["state"] = "completed" };
                        case "audio_test": VerbemoRuntime.Open("ms-settings:sound"); break;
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
                case "request_meeting_action":
                    if (operation is not ("folder" or "copy_transcript" or "copy_summary") ||
                        args.String("format") is not (null or "text" or "markdown")) throw invalid;
                    if (Application.Current.MainWindow is not ApplicationWindow actionWindow) throw changed;
                    if (System.Windows.MessageBox.Show(T("Allow an MCP action on the selected meeting?", "Разрешить действие MCP с выбранной встречей?") +
                        Environment.NewLine + operation, "Verbemo", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes)
                        return new JsonObject { ["state"] = "declined" };
                    runtime.Check();
                    if (!Grants.ContainsKey("navigation")) throw changed;
                    await actionWindow.Library.McpMeetingAction(id!, operation, args.String("format") == "markdown",
                        () => Grants.ContainsKey("navigation") && !token.IsCancellationRequested);
                    return new JsonObject { ["state"] = "completed" };
                case "list_library_view":
                {
                    if (Application.Current.MainWindow is not ApplicationWindow libraryWindow) throw changed;
                    var filter = args.String("view") switch { "all" => MeetingFilter.All, "processing" => MeetingFilter.Processing,
                        "attention" => MeetingFilter.Attention, _ => throw invalid };
                    var rows = libraryWindow.Library.McpView(runtime.Root, filter);
                    var skip = (int)(args.Integer("offset", null, 0, int.MaxValue) ?? 0);
                    var take = (int)(args.Integer("limit", null, 1, 100) ?? 20);
                    return new JsonObject { ["total"] = rows.Length,
                        ["meeting_ids"] = System.Text.Json.JsonSerializer.SerializeToNode(rows.Skip(skip).Take(take)) };
                }
                case "get_playback":
                    if (Application.Current.MainWindow is not ApplicationWindow playerWindow) throw changed;
                    return playerWindow.Library.Player.McpState(runtime.Root, id!);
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
                    Interlocked.Exchange(ref batch, null);
                    Interlocked.Exchange(ref preview, ticket);
                    return new JsonObject { ["preview_id"] = ticket.Id, ["meeting_id"] = id, ["operation"] = operation,
                        ["engine"] = engine ?? app.Settings.Transcription.Engine,
                        ["summary_backend"] = app.GetValue("summary.backend")?.DeepClone(),
                        ["fragment_plan"] = plan, ["may_send_data"] = true, ["expires_seconds"] = 300, ["undo_ms"] = operation == "delete" ? JsonValue.Create(6500) : null };
                case "delete_meetings":
                    foreach (var old in deletions.Where(x => x.Value.Until <= Environment.TickCount64).ToArray()) deletions.Remove(old.Key);
                    var deletion = Guid.NewGuid().ToString();
                    var reservation = app.Deletions.ScheduleTracked(directory!) ?? throw changed;
                    deletions[deletion] = (directory!, Environment.TickCount64 + 6500, reservation);
                    return new JsonObject { ["deletion_id"] = deletion, ["undo_ms"] = 6500 };
                case "undo_deletion":
                    var undoId = args.String("deletion_id") ?? throw invalid;
                    if (groups.Remove(undoId, out var undo))
                    {
                        if (undo.Until <= Environment.TickCount64) throw changed;
                        var undone = new JsonArray();
                        foreach (var pair in undo.Items)
                        {
                            var success = deletions.Remove(pair.Token, out var targetEntry) &&
                                app.Deletions.TryUndo(targetEntry.Path, targetEntry.Generation);
                            undone.Add(new JsonObject { ["meeting_id"] = pair.Meeting, ["state"] = success ? "undone" : "unavailable" });
                        }
                        return new JsonObject { ["items"] = undone };
                    }
                    if (!deletions.Remove(undoId, out var entry) ||
                        entry.Until <= Environment.TickCount64 || !app.Deletions.TryUndo(entry.Path, entry.Generation)) throw changed;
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
