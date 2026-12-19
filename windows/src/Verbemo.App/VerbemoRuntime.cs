using System.Diagnostics;
using System.Collections.Concurrent;
using Verbemo.App.MCP;
using Verbemo.Core.MCP;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Net.NetworkInformation;
using System.Text.Json;
using System.Text.Json.Nodes;
using Verbemo.Core.Analytics;
using Verbemo.Core.Configuration;
using Verbemo.Core.Localization;
using Verbemo.Core.Processing;
using Verbemo.Core.Recording;
using Verbemo.Core.Sessions;
using Microsoft.Win32;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

/// <summary>
/// Everything that runs whether or not a window is open: the recorder, the call
/// monitor, the processing queue, and the settings they all read.
/// </summary>
/// <remarks>
/// Settings change in one place, <see cref="Update"/>, which writes the file and
/// then applies the change to every part that depends on it — the auto-record
/// switch, the recordings folder, the call-app lists, the tray icon — so a
/// switch flipped in any window or in the tray takes effect at once and every
/// other surface shows the same answer.
/// </remarks>
public sealed class VerbemoRuntime : IAsyncDisposable
{
    internal McpController Mcp { get; }
    private readonly ConcurrentDictionary<string, ProcessingStatus> mcpProcessing = new(StringComparer.OrdinalIgnoreCase);
    internal BackfillWorker Archive { get; }
    internal WebhookQueue Webhooks { get; }
    private readonly AppSettingsStore store;
    private readonly SessionStore sessions;
    private readonly RecordingCoordinator coordinator;
    internal SessionDeletionController Deletions { get; }
    private readonly CallActivityMonitor activityMonitor;
    private readonly HttpClient httpClient;
    private readonly SecretStore secrets;
    private readonly ModelManager models;
    private readonly ProcessingCoordinator processing;
    private readonly WindowsAudioCapture capture;
    private readonly LiveTranscriptionCoordinator liveTranscription;
    private readonly AnalyticsService analytics;
    private readonly CancellationTokenSource lifetime = new();
    private readonly FileSystemWatcher? configWatcher;
    private readonly Lock settingsLock = new();
    private AppSettings settings;
    private IReadOnlyList<ConfigProblem> problems;
    private CancellationTokenSource? reloadDebounce;
    private bool disposed;

    private VerbemoRuntime(AppSettingsStore store, SettingsLoad load, string dataDirectory)
    {
        this.store = store;
        settings = load.Settings;
        problems = load.Problems;
        DataDirectory = dataDirectory;
        Webhooks = new(store, dataDirectory);
        _ = Webhooks.Run(lifetime.Token);
        Archive = new(this, lifetime.Token);
        SetupPath = Path.Combine(dataDirectory, "setup.json");

        TryCreateDirectory(settings.RecordingsDirectory);
        sessions = new SessionStore(settings.RecordingsDirectory, Environment.ProcessId);
        var recovered = sessions.RecoverInterrupted(DateTimeOffset.Now, ProcessIsAlive);
        foreach (var directory in recovered)
        {
            AudioPreprocessor.RepairHeader(Path.Combine(directory, "mic.wav"));
            AudioPreprocessor.RepairHeader(Path.Combine(directory, "system.wav"));
            EventActions.Notify(Webhooks.Settings(), "audio.saved", directory);
        }
        RecoveredSessionCount = recovered.Count;

        capture = new WindowsAudioCapture();
        coordinator = new RecordingCoordinator(sessions, new AutoRecordPolicy(Options(settings)), capture,
            () => Settings.SystemAudio == "all");
        activityMonitor = new CallActivityMonitor(Matcher(settings));
        httpClient = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        httpClient.DefaultRequestHeaders.UserAgent.ParseAdd($"Verbemo-Windows/{AppVersion}");
        secrets = new SecretStore(McpProfile.Current().CredentialPrefix);
        models = new ModelManager(dataDirectory, httpClient);
        analytics = new AnalyticsService(dataDirectory, () => Settings, () => !ConfigUnreadable, httpClient);
        processing = new ProcessingCoordinator(() => Settings, () => !ConfigUnreadable, secrets, models, httpClient, analytics, actionSettings: Webhooks.Settings);
        Deletions = new SessionDeletionController(processing.TryReserveIdleSession, directory =>
        {
            Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(directory, Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs,
                Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
            Webhooks.Purge(directory);
            PurgeBackfill(ledger => ledger.Purge(directory));
        },
            beforeRecycle: directory => EventActions.StartAsync(Webhooks.Settings(), "meeting.before_delete", directory, Path.Combine(DataDirectory, "event-actions.log")));
        Deletions.Changed += (_, _) => SessionsChanged?.Invoke(this, EventArgs.Empty);
        Deletions.Failed += (_, error) => Notify("Verbemo", error.Message, NotificationKind.Error);
        liveTranscription = new LiveTranscriptionCoordinator(capture, models, () => Settings);
        Mcp = new McpController(store, secrets, McpSnapshot,
            new Dictionary<string, JsonNode?> { ["interface_language"] = JsonValue.Create(settings.InterfaceLanguage) },
            new McpActions(store, secrets, Webhooks, UpdateActions, path => Deletions.IsPending(path), Archive.Wake) { Workspace = new McpWorkspace(this) });

        coordinator.RecordingStarted += (_, directory) => EventActions.Notify(Webhooks.Settings(), "meeting.created", directory);
        coordinator.RecordingRenamed += (_, directory) => EventActions.Notify(Webhooks.Settings(), "meeting.updated", directory);
        coordinator.StateChanged += (_, state) =>
        {
            Mcp.Workspace?.RecordingChanged(state.SessionDirectory, state.IsRecording);
            if (!state.IsRecording) Interlocked.Exchange(ref lostRecordingTracks, 0);
            StateChanged?.Invoke(this, state);
            SessionsChanged?.Invoke(this,EventArgs.Empty);
            if (state.IsRecording)
                _ = analytics.RecordAsync("recording_started", new Dictionary<string, object?> { ["trigger"] = TriggerName(state.Trigger) });
        };
        coordinator.RecordingCompleted += (_, recording) =>
        {
            if (!recording.Discarded && recording.Settled)
            {
                EventActions.Notify(Webhooks.Settings(), "audio.saved", recording.Session.Directory);
                processing.Enqueue(recording.Session.Directory);
            }
            SessionsChanged?.Invoke(this, EventArgs.Empty);
            if (recording.Discarded)
            {
                if (!recording.Settled)
                    Notify(T("Couldn’t remove the short recording", "Не удалось удалить короткую запись"),
                        recording.Session.Directory, NotificationKind.Error);
                return;
            }
            _ = analytics.RecordAsync("recording_finished", new Dictionary<string, object?>
            {
                ["trigger"] = TriggerName(recording.Session.Trigger),
                ["duration_bucket"] = AnalyticsPolicy.DurationBucket((DateTimeOffset.Now - recording.Session.StartedAt).TotalSeconds),
                ["live_used"] = Settings.LiveTranscription.Enabled,
                ["system_audio"] = AudioPreprocessor.HasSamples(recording.Session.SystemTrack),
            });
        };
        coordinator.AutomaticStartFailed += (_, failure) =>
        {
            Notify(T("Couldn't start recording", "Не удалось начать запись"),
                failure.Error.Message + " " + T($"Trying again in {(int)failure.RetryIn.TotalSeconds} s.", $"Повторю через {(int)failure.RetryIn.TotalSeconds} с."),
                NotificationKind.Error);
            _ = analytics.RecordAsync("recording_start_failed", new Dictionary<string, object?>
            {
                ["trigger"] = "mic-activity", ["component"] = "capture", ["reason"] = "unknown",
            });
        };
        processing.StatusChanged += (_, status) =>
        {
            if (status.SessionDirectory is { } directory) mcpProcessing[directory] = status;
            Mcp.Observe(Settings.RecordingsDirectory, status);
            ProcessingStatusChanged?.Invoke(this, status);
            if (status.Stage == "complete" && status.SessionDirectory is not null)
                Notify("Verbemo", status.Message, NotificationKind.Information);
            else if (status.Stage == "failed")
                Notify(T("Verbemo — processing failed", "Verbemo — обработка не удалась"), status.Message, NotificationKind.Error);
        };
        processing.SessionsChanged += (_, _) => SessionsChanged?.Invoke(this, EventArgs.Empty);
        models.Progress += (_, progress) => DownloadProgressChanged?.Invoke(this, progress);
        models.DownloadStateChanged += (_, _) => ModelDownloadsChanged?.Invoke(this,EventArgs.Empty);
        models.DownloadStarted += (_, item) => _ = analytics.RecordAsync("model_download_started", new Dictionary<string, object?> { ["asset"] = AnalyticsAsset(item) });
        models.DownloadFinished += (_, item) =>
        {
            _ = analytics.RecordAsync("model_download_finished", new Dictionary<string, object?> { ["asset"] = AnalyticsAsset(item) });
            Task.Run(processing.Rescan);
            if (item.Equals("Model nemotron-live", StringComparison.OrdinalIgnoreCase)) _ = liveTranscription.RefreshAsync();
        };
        models.DownloadFailed += (_, item) => _ = analytics.RecordAsync("model_download_failed", new Dictionary<string, object?> { ["asset"] = AnalyticsAsset(item), ["reason"] = "unknown" });
        liveTranscription.LineReady += (_, line) =>
        {
            Mcp.Workspace?.Append(line);
            LiveLineReady?.Invoke(this, line);
        };
        capture.TrackLost += (_, track) =>
        {
            var microphone = track == "mic";
            if (State.IsRecording) Interlocked.Or(ref lostRecordingTracks, microphone ? 1 : 2);
            Notify(T("A recording device went away", "Устройство записи пропало"), LostTrackMessage(microphone), NotificationKind.Warning);
        };
        liveTranscription.StatusChanged += (_, status) => LiveStatusChanged?.Invoke(this, status);

        try
        {
            configWatcher = new FileSystemWatcher(Path.GetDirectoryName(store.ConfigPath)!, Path.GetFileName(store.ConfigPath))
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size | NotifyFilters.CreationTime,
                EnableRaisingEvents = true,
            };
            configWatcher.Changed += (_, _) => ScheduleReload();
            configWatcher.Created += (_, _) => ScheduleReload();
            configWatcher.Renamed += (_, _) => ScheduleReload();
            configWatcher.Deleted += (_, _) => ScheduleReload();
        }
        catch (Exception exception) when (exception is ArgumentException or IOException)
        {
            configWatcher = null;
        }
    }

    public static string AppVersion =>
        typeof(VerbemoRuntime).Assembly.GetCustomAttributes(typeof(System.Reflection.AssemblyInformationalVersionAttribute), false)
            .OfType<System.Reflection.AssemblyInformationalVersionAttribute>().FirstOrDefault()?.InformationalVersion.Split('+')[0]
        ?? "0.0.0";

    public string DataDirectory { get; }
    internal double? MicrophoneDecibels => State.IsRecording && !State.IsPaused ? capture.MicrophoneLevel.Decibels : null;
    internal double? SystemDecibels => State.IsRecording && !State.IsPaused ? capture.SystemLevel.Decibels : null;
    public string ConfigPath => store.ConfigPath;
    public string SetupPath { get; }
    public bool IsSetupComplete => File.Exists(SetupPath);
    public int RecoveredSessionCount { get; }

    /// <summary>The settings in force. A snapshot: change them through <see cref="Update"/>.</summary>
    public AppSettings Settings
    {
        get { lock (settingsLock) return settings; }
    }

    public IReadOnlyList<ConfigProblem> ConfigProblems
    {
        get { lock (settingsLock) return problems; }
    }

    public bool ConfigUnreadable => ConfigProblems.Any(problem => problem.Unreadable);

    public RecordingState State => coordinator.State;
    public AutoRecordPolicy AutoRecord => coordinator.Policy;
    public bool IsProcessing => processing.IsBusy;
    internal ProcessingActivity ProcessingActivity
    {
        get
        {
            var activity = processing.Activity;
            return activity with { Running = activity.Running.Where(job => job.SessionDirectory is not { } directory || !Deletions.IsPending(directory)).ToArray() };
        }
    }
    private int lostRecordingTracks;

    internal string? RecordingWarningFor(bool microphone) =>
        (Volatile.Read(ref lostRecordingTracks) & (microphone ? 1 : 2)) == 0 ? null : LostTrackMessage(microphone);

    private static string LostTrackMessage(bool microphone) => microphone
        ? T("The microphone stopped delivering sound.", "Микрофон перестал давать звук.")
        : T("The call audio stopped. Start a new recording to pick up the new device.",
            "Звук звонка пропал. Чтобы подхватить новое устройство, начните запись заново.");
    internal string? AutoRecordWarning { get; private set; }
    public string LiveStatus => liveTranscription.Status;
    public LanguageModels LanguageModels => processing.LanguageModels;
    public HttpClient Http => httpClient;

    public event EventHandler<RecordingState>? StateChanged;
    public event EventHandler<ProcessingStatus>? ProcessingStatusChanged;
    public event EventHandler<DownloadProgress>? DownloadProgressChanged;
    public event EventHandler? SessionsChanged;
    public event EventHandler<LiveLine>? LiveLineReady;
    public event EventHandler<string>? LiveStatusChanged;
    public event EventHandler? ModelDownloadsChanged;
    /// <summary>Settings or their problems changed — here or in the file.</summary>
    public event EventHandler? SettingsChanged;
    public event EventHandler<(string Title, string Message, NotificationKind Kind)>? NotificationRequested;

    /// <summary>
    /// Reads the config and settles the interface language before anything shows
    /// a word: every window reads its words once, when it is built.
    /// </summary>
    public static VerbemoRuntime Create()
    {
        var profile = McpProfile.Current();
        var dataDirectory = profile.DataDirectory;
        var home = profile.HomeDirectory;
        Directory.CreateDirectory(dataDirectory);
        var store = new AppSettingsStore(Path.Combine(dataDirectory, "config.json"), home);
        Current = Choose(store.Load().Settings.InterfaceLanguage, CultureInfo.CurrentUICulture.Name);
        // Read again now the language is settled, so what the file's problems
        // say is said in it.
        var load = LoadActions(store);
        return new VerbemoRuntime(store, load, dataDirectory);
    }

    // Patch the raw array so migration preserves unrelated and unknown settings.
    internal static SettingsLoad LoadActions(AppSettingsStore store, AppSettings? lastGood = null)
    {
        var load = store.Load(lastGood);
        if (load.Raw?["event_actions"] is not JsonArray rows || rows.Count != load.Settings.EventActions.Count) return load;
        var changed = false;
        for (var i = 0; i < rows.Count; i++)
        {
            if (rows[i] is not JsonObject row || row.Any(p => p.Key.Equals("scriptId", StringComparison.OrdinalIgnoreCase))) continue;
            row["scriptId"] = load.Settings.EventActions[i].ScriptId;
            changed = true;
        }
        if (!changed) return load;
        var temp = store.ConfigPath + "." + Guid.NewGuid();
        try
        {
            File.WriteAllText(temp, load.Raw.ToJsonString(AppSettings.JsonOptions));
            File.Replace(temp, store.ConfigPath, null);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        { Trace.WriteLine("Unable to persist action IDs: " + ex.Message); }
        finally { if (File.Exists(temp)) File.Delete(temp); }
        return load;
    }

    private void PurgeBackfill(Action<BackfillRunner> purge)
    {
        try { purge(new BackfillRunner(DataDirectory)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        { Trace.WriteLine("Unable to clear event history: " + ex.Message); }
    }

    public async Task StartAsync()
    {
        await Mcp.ReconcileAsync();
        _ = liveTranscription.RefreshAsync();
        if (!ConfigUnreadable && !IsTestInstance)
        {
            try { StartupRegistration.SetEnabled(Settings.StartAtLogin); }
            catch (Exception exception) when (exception is UnauthorizedAccessException or IOException or System.Security.SecurityException) { }
        }
        // Before the queue, which records events into the pending file this
        // loads, and whatever it throws: statistics once stopped this method
        // short of the queue, the call watcher and the rescans, and a meeting
        // waited for a transcript that never came. Nothing may wait on them.
        try { await analytics.StartAsync(lifetime.Token); }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            App.WriteCrashLog(exception);
        }
        processing.Start();
        SystemEvents.PowerModeChanged += PowerModeChanged;
        NetworkChange.NetworkAvailabilityChanged += NetworkAvailabilityChanged;
        // On the thread pool: a look at every audio session and process each
        // second is no work for the thread that draws the windows.
        _ = Task.Run(() => ObserveCallsAsync(lifetime.Token));
        _ = Task.Run(() => RescanPeriodicallyAsync(lifetime.Token));
        _ = UpdateService.CheckAsync(() => State.IsRecording || IsProcessing, interactive: false, lifetime.Token);
        if (ConfigUnreadable)
            Notify("Verbemo", ConfigProblems.First(problem => problem.Unreadable).Headline, NotificationKind.Warning);
    }

    // MARK: settings

    /// <summary>Changes settings, writes them, and applies them everywhere.</summary>
    /// <exception cref="ConfigUnreadableException">config.json cannot be read; nothing is written over it.</exception>
    public void Update(Action<AppSettings> change)
    {
        AppSettings previous, next;
        lock (settingsLock)
        {
            if (problems.FirstOrDefault(problem => problem.Unreadable) is { } problem) throw new ConfigUnreadableException(problem);
            previous = settings;
            next = settings.Clone();
            change(next);
            store.Save(next);
            settings = next;
        }
        Apply(previous, next, explicitSave: true);
    }

    /// <summary>One setting by its path in the file; null puts its default back.</summary>
    public void SetValue(string path, JsonNode? value) =>
        Update(target => Replace(target, SettingsDocument.With(target, path, value, store.HomeDirectory)));

    public JsonNode? GetValue(string path) => SettingsDocument.Get(SettingsDocument.ToNode(Settings), path);

    public JsonNode? DefaultFor(string path) => SettingsSchema.DefaultFor(path, store.HomeDirectory);

    public string DescribeDefault(SettingEntry entry) => SettingsSchema.DescribeDefault(entry, store.HomeDirectory);

    private static void Replace(AppSettings target, AppSettings source)
    {
        foreach (var property in typeof(AppSettings).GetProperties().Where(property => property.CanWrite))
            property.SetValue(target, property.GetValue(source));
    }

    internal void SetMcpPreference(string key, JsonNode? value)
    {
        if (!McpPreferences.Editable.Contains(key)) throw new McpFailure("permission_denied");
        AppSettings previous, next;
        lock (settingsLock)
        {
            var current = McpController.ReadConfiguration(store);
            previous = settings;
            if (!JsonNode.DeepEquals(SettingsDocument.ToNode(current.Settings), SettingsDocument.ToNode(previous)))
                throw new McpFailure("content_changed");
            next = SettingsDocument.With(previous, key, value, store.HomeDirectory);
            var expected = current.Raw!.DeepClone().AsObject();
            var node = expected;
            var parts = key.Split('.');
            foreach (var part in parts.SkipLast(1))
            {
                if (!node.ContainsKey(part)) node[part] = new JsonObject();
                node = node[part] as JsonObject ?? throw new McpFailure("data_unreadable");
            }
            node[parts[^1]] = SettingsDocument.Get(SettingsDocument.ToNode(next), key)?.DeepClone();
            SaveMcpChange(current.Raw!, expected);
            settings = next;
        }
        Apply(previous, next, fromMcpEditor: true);
    }

    private JsonObject? lastActionWrite;

    private void UpdateActions(Action<AppSettings> change)
    {
        AppSettings previous, next;
        lock (settingsLock)
        {
            var current = McpController.ReadConfiguration(store);
            var raw = current.Raw!;
            var saved = raw["event_actions"];
            if (!current.Settings.Mcp.AllowEventChanges) throw new McpFailure("permission_denied");
            if ((saved != null && (saved is not JsonArray rows || rows.Count != current.Settings.EventActions.Count))
                || !JsonNode.DeepEquals(SettingsDocument.ToNode(current.Settings)["event_actions"], SettingsDocument.ToNode(settings)["event_actions"]))
                throw new McpFailure("content_changed");
            previous = settings;
            next = settings.Clone();
            change(next);
            // Preserve all unrelated fields, including settings the current build cannot interpret.
            var expected = (JsonObject)raw.DeepClone();
            if (next.EventActionTimeoutSeconds != previous.EventActionTimeoutSeconds)
                expected["event_action_timeout_seconds"] = next.EventActionTimeoutSeconds;
            else
                expected["event_actions"] = JsonSerializer.SerializeToNode(next.EventActions, AppSettings.JsonOptions);
            SaveMcpChange(raw, expected);
            settings = next;
        }
        foreach (var action in next.EventActions.Where(a => a.Enabled && previous.EventActions.Any(old => old.Id == a.Id && !old.Enabled)))
        {
            try
            {
                foreach (var run in new BackfillRunner(DataDirectory).Runs().Where(r => r.ActionId == action.Id && r.Active))
                    Archive.Wake(run.Id);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
            { Trace.WriteLine("Unable to resume archive"); }
        }
        foreach (var removed in RemovedActions(previous, next, true, []))
            PurgeBackfill(ledger => ledger.Purge(removed));
        SettingsChanged?.Invoke(this, EventArgs.Empty);
    }

    private void SaveMcpChange(JsonObject raw, JsonObject expected)
    {
        var temp = store.ConfigPath + "." + Guid.NewGuid();
        try
        {
            File.WriteAllText(temp, expected.ToJsonString(AppSettings.JsonOptions));
            if (!JsonNode.DeepEquals(store.ReadDocument(), raw)) throw new McpFailure("content_changed");
            File.Replace(temp, store.ConfigPath, null);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
        lastActionWrite = expected;
    }

    private void ScheduleReload()
    {
        // A handler write has already been applied. Do not disconnect its own caller.
        lock (settingsLock)
        {
            if (lastActionWrite != null)
            {
                if (JsonNode.DeepEquals(store.Load().Raw, lastActionWrite)) return;
                lastActionWrite = null;
            }
        }
        Mcp.Revoke();
        var debounce = new CancellationTokenSource();
        Interlocked.Exchange(ref reloadDebounce, debounce)?.Cancel();
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(300, debounce.Token);
                Reload();
            }
            catch (OperationCanceledException) { }
            catch (IOException) { ScheduleReload(); }
        });
    }

    /// <summary>
    /// Takes up what the file says now. While it cannot be read the settings last
    /// read stay in force; the moment it can, it is obeyed again and the work that
    /// waited for it resumes.
    /// </summary>
    private void Reload()
    {
        AppSettings previous;
        bool wasUnreadable;
        lock (settingsLock)
        {
            previous = settings;
            wasUnreadable = problems.Any(problem => problem.Unreadable);
            var load = LoadActions(store, settings);
            if (JsonNode.DeepEquals(SettingsDocument.ToNode(load.Settings), SettingsDocument.ToNode(settings))
                && load.Problems.Select(problem => problem.Explanation).SequenceEqual(problems.Select(problem => problem.Explanation)))
            { _ = Mcp.ReconcileAsync(); return; }
            settings = load.Settings;
            problems = load.Problems;
        }
        Apply(previous, Settings);
        if (wasUnreadable && !ConfigUnreadable) processing.Rescan();
        if (!wasUnreadable && ConfigUnreadable)
            Notify("Verbemo", ConfigProblems.First(problem => problem.Unreadable).Headline, NotificationKind.Warning);
    }

    internal static IEnumerable<Guid> RemovedActions(AppSettings previous, AppSettings next, bool explicitSave,
        IReadOnlyList<ConfigProblem> warnings) =>
        explicitSave || warnings.Count == 0
            ? previous.EventActions.Select(a => a.Id).Except(next.EventActions.Select(a => a.Id))
            : [];

    private void Apply(AppSettings previous, AppSettings next, bool explicitSave = false, bool fromMcpEditor = false)
    {
        foreach (var removed in RemovedActions(previous, next, explicitSave, ConfigProblems))
            PurgeBackfill(ledger => ledger.Purge(removed));
        if (!fromMcpEditor)
        {
            Mcp.Revoke();
            _ = Mcp.ReconcileAsync();
        }
        coordinator.Policy.Update(Options(next));
        if (!string.Equals(previous.RecordingsDirectory, next.RecordingsDirectory, StringComparison.OrdinalIgnoreCase))
        {
            TryCreateDirectory(next.RecordingsDirectory);
            coordinator.SetSessionsRoot(next.RecordingsDirectory);
        }
        if (previous.LiveTranscription.Enabled != next.LiveTranscription.Enabled
            || previous.Transcription.Enabled != next.Transcription.Enabled
            || previous.Transcription.Language != next.Transcription.Language)
            _ = liveTranscription.RefreshAsync();
        activityMonitor.Matcher = Matcher(next);
        if (previous.StartAtLogin != next.StartAtLogin && !ConfigUnreadable && !IsTestInstance)
        {
            try { StartupRegistration.SetEnabled(next.StartAtLogin); }
            catch (Exception exception) when (exception is UnauthorizedAccessException or IOException or System.Security.SecurityException) { }
        }
        _ = analytics.SetEnabledAsync(next.Analytics && !ConfigUnreadable);
        if (previous.Analytics != next.Analytics || previous.AutoRecord.Enabled != next.AutoRecord.Enabled)
            _ = analytics.RecordAsync("setting_changed");
        Task.Run(processing.Rescan);
        SettingsChanged?.Invoke(this, EventArgs.Empty);
    }

    private static AutoRecordOptions Options(AppSettings settings) => new(
        settings.AutoRecord.Enabled && settings.AutoRecord.MicrophoneActivity,
        TimeSpan.FromSeconds(Math.Max(0, settings.AutoRecord.StartDelaySeconds)),
        TimeSpan.FromSeconds(Math.Max(0, settings.AutoRecord.StopDelaySeconds)),
        TimeSpan.FromSeconds(Math.Max(0, settings.AutoRecord.MinimumDurationSeconds)),
        TimeSpan.FromMinutes(Math.Max(1, settings.AutoRecord.SilenceStopMinutes)),
        TimeSpan.FromMinutes(Math.Max(1, settings.AutoRecord.MaximumDurationMinutes)));

    private static CallProcessMatcher Matcher(AppSettings settings) =>
        new(settings.AutoRecord.CallProcesses, settings.AutoRecord.IgnoreProcesses);

    public string? GetSecret(string name) => secrets.Get(name);

    public void SetSecret(string name, string? value)
    {
        secrets.Set(name, value);
        Task.Run(processing.Rescan);
        SettingsChanged?.Invoke(this, EventArgs.Empty);
    }

    // MARK: recording

    public async Task StartManualAsync()
    {
        try
        {
            await coordinator.StartManualAsync(DateTimeOffset.Now);
        }
        catch
        {
            _ = analytics.RecordAsync("recording_start_failed", new Dictionary<string, object?>
            {
                ["trigger"] = "manual", ["component"] = "capture", ["reason"] = "unknown",
            });
            throw;
        }
    }

    public Task StopManualAsync(DateTimeOffset clickedAt) => coordinator.StopAsync(clickedAt, "manual");

    public Task TogglePauseAsync() => coordinator.TogglePauseAsync();

    public Task RenameRecordingAsync(string title) => coordinator.RenameAsync(title);

    public async Task StopForExitAsync()
    {
        await Mcp.DisposeAsync();
        if (State.IsRecording) await coordinator.StopAsync(DateTimeOffset.Now, "quit");
    }

    internal void SetMcpEnabled(bool enabled)
    {
        Mcp.Workspace?.Grants.Clear();
        Mcp.Revoke();
        if (enabled) Mcp.EnsureToken();
        Update(value => value.Mcp.Enabled = enabled);
    }

    private McpLibrary.Runtime McpSnapshot(string root, int port, CancellationToken cancellation)
    {
        var recordings = new Dictionary<string,string>();
        var state = State;
        if (state.IsRecording && state.SessionDirectory is { } active
            && string.Equals(Path.GetDirectoryName(active), Path.TrimEndingDirectorySeparator(root), StringComparison.OrdinalIgnoreCase))
            recordings[Path.GetFileName(active)] = state.IsPaused ? "paused" : "recording";
        var jobs = new Dictionary<string,IReadOnlyDictionary<string,string>>();
        foreach (var (directory,status) in mcpProcessing)
        {
            if (!string.Equals(Path.GetDirectoryName(directory),Path.TrimEndingDirectorySeparator(root),StringComparison.OrdinalIgnoreCase)) continue;
            var stages = new Dictionary<string,string>();
            var stage = status.Stage switch { "transcribing" => "transcription", "speakers" => "speaker_naming", "summary" => "summary", _ => null };
            if (status.IsBusy) { stages["audio"] = "running"; if(stage is not null) stages[stage] = "running"; }
            // Missing/idle status is not evidence of cancellation or successful processing.
            if (stages.Count > 0) jobs[Path.GetFileName(directory)] = stages;
        }
        return new(root,port,recordings,jobs,
            relative => Deletions.IsPending(Path.Combine(root,relative)),
            relative => processing.TryReserveReadSession(Path.Combine(root,relative), () => Deletions.IsPending(Path.Combine(root,relative))), cancellation);
    }

    public void SetAutoRecord(bool enabled) => Update(settings => settings.AutoRecord.Enabled = enabled);

    /// <summary>Sleep ends a recording cleanly: the devices go away under it, and a meeting does not survive a closed lid anyway.</summary>
    private void PowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Suspend && State.IsRecording)
            Task.Run(() => coordinator.StopAsync(DateTimeOffset.Now, "sleep")).Wait(TimeSpan.FromSeconds(10));
        else if (e.Mode == PowerModes.Resume)
            Task.Run(processing.Rescan);
    }

    private void NetworkAvailabilityChanged(object? sender, NetworkAvailabilityEventArgs e)
    {
        if (e.IsAvailable) Task.Run(processing.Rescan);
    }

    private async Task ObserveCallsAsync(CancellationToken cancellationToken)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
        var monitorFailing = false;
        try
        {
            while (await timer.WaitForNextTickAsync(cancellationToken))
            {
                var now = DateTimeOffset.Now;
                try
                {
                    await coordinator.EnforceCeilingAsync(now, cancellationToken);
                    if (!coordinator.Policy.Enabled && !State.IsRecording && coordinator.Policy.Phase == AutoRecordPhase.Watching) continue;
                    var observation = activityMonitor.Observe(now);
                    await coordinator.ObserveAsync(observation, cancellationToken);
                    monitorFailing = false;
                    AutoRecordWarning = null;
                }
                catch (Exception exception) when (exception is not OperationCanceledException)
                {
                    if (monitorFailing) continue;
                    monitorFailing = true;
                    AutoRecordWarning = exception.Message;
                    Notify(T("Can't see which app uses the microphone", "Не вижу, какое приложение занимает микрофон"),
                        exception.Message, NotificationKind.Warning);
                }
            }
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { }
    }

    private async Task RescanPeriodicallyAsync(CancellationToken cancellationToken)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromMinutes(10));
        try
        {
            while (await timer.WaitForNextTickAsync(cancellationToken)) processing.Rescan();
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { }
    }

    // MARK: sessions

    public async Task<IReadOnlyList<SessionListItem>> LoadSessionsAsync(CancellationToken cancellationToken = default) =>
        (await SessionInventory.ScanAsync(Settings.RecordingsDirectory, cancellationToken)).Where(item => !Deletions.IsPending(item.Directory)).ToArray();

    public void ScheduleDeletion(string directory)
    {
        if (string.Equals(State.SessionDirectory, directory, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(T("Finish the recording first.", "Сначала завершите запись."));
        Deletions.Schedule(directory);
    }

    public async Task RenameSessionAsync(string directory, string title)
    {
        if (string.IsNullOrWhiteSpace(title)) throw new InvalidOperationException(T("Enter a meeting title.", "Введите название встречи."));
        if (string.Equals(State.SessionDirectory, directory, StringComparison.OrdinalIgnoreCase)) { await RenameRecordingAsync(title); return; }
        using var reservation = processing.TryReserveIdleSession(directory) ?? throw new InvalidOperationException(T("Wait for processing to finish.", "Дождитесь завершения обработки."));
        var path = Path.Combine(directory, "meta.json");
        var json = System.Text.Json.Nodes.JsonNode.Parse(await File.ReadAllTextAsync(path))?.AsObject() ?? throw new InvalidDataException("Invalid meta.json");
        json["title"] = title.Trim();
        await AtomicFiles.WriteTextAsync(path, json.ToJsonString(AppSettings.JsonOptions), default);
        EventActions.Notify(Webhooks.Settings(), "meeting.updated", directory);
        SessionsChanged?.Invoke(this, EventArgs.Empty);
    }

    public Task<string> ImportAsync(string source, CancellationToken cancellationToken = default) =>
        processing.ImportAsync(source, cancellationToken);

    public void FinishProcessing(string directory) => processing.Finish(directory);

    public Task RetranscribeAsync(string directory, string? engine) => processing.RetranscribeAsync(directory, engine);

    public Task ApplyFragmentAsync(string directory, RecordingRange range, FragmentPlan plan, string? summaryInstruction) =>
        processing.ApplyFragmentAsync(directory, range, plan, summaryInstruction);

    public Task RetranscribeRangeAsync(string directory, string? engine, RecordingRange range, string? summaryInstruction = null) =>
        processing.RetranscribeRangeAsync(directory, engine, range, summaryInstruction: summaryInstruction);

    public async Task SetSummaryInstructionAsync(string directory, string instruction, CancellationToken cancellationToken = default)
    {
        await MeetingSummaryInstruction.WriteAsync(directory, instruction, cancellationToken);
        EventActions.Notify(Webhooks.Settings(), "meeting.updated", directory);
    }

    public Task RegenerateSummaryAsync(string directory, CancellationToken cancellationToken = default, string? additionalInstruction = null) =>
        processing.RegenerateSummaryAsync(directory, cancellationToken, additionalInstruction: additionalInstruction);

    public ProcessingStatus? ProcessingStatusFor(string directory) => processing.StatusFor(directory);

    public Task SetSpeakerNameAsync(string directory, string label, string name, CancellationToken cancellationToken = default, string? title = null) =>
        processing.SetSpeakerNameAsync(directory, label, name, cancellationToken, title);

    public Task SetSpeakerParticipantAsync(string directory, string label, CalendarParticipant? participant, CancellationToken cancellationToken = default) =>
        processing.SetSpeakerParticipantAsync(directory,label,participant,cancellationToken);

    public Task RefreshSelfParticipantAsync(string directory, CancellationToken cancellationToken = default) =>
        processing.RefreshSelfParticipantAsync(directory, cancellationToken);

    /// <summary>Moves a session to the Recycle Bin, where it can still be got back.</summary>
    public void DeleteSession(string directory)
    {
        if (State.SessionDirectory is { } recording && string.Equals(recording, directory, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(T("This session is still recording.", "Эта встреча ещё записывается."));
        if (!processing.TryUseIdleSession(directory, () => Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(directory,
            Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs, Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin)))
            throw new InvalidOperationException(T("This recording is queued or being processed.", "Эта запись в очереди или обрабатывается."));
        PurgeBackfill(ledger => ledger.Purge(directory));
        SessionsChanged?.Invoke(this, EventArgs.Empty);
    }

    public Task EnsureLocalModelAsync(string model, CancellationToken cancellationToken = default) =>
        processing.EnsureLocalModelAsync(model, cancellationToken);

    public bool IsLocalModelReady(string model) => models.IsReady(model);
    public bool IsLocalModelDownloading(string model) => models.IsDownloading(model);
    public bool LocalRuntimePresent => models.CliPath is not null;
    public long? LocalModelBytes(string model) => models.DownloadedBytes(model);
    public void CancelModelDownload(string model) => models.CancelDownload(model);
    public bool ModelInUse(string model) => State.IsRecording || IsProcessing
        || model == Settings.Transcription.LocalEngine || model == Settings.Transcription.Engine
        || model == "nemotron-live" && Settings.LiveTranscription.Enabled;
    public void DeleteModel(string model)
    {
        models.Delete(model,ModelInUse(model));
        SettingsChanged?.Invoke(this,EventArgs.Empty);
    }

    public Task CompleteSetupAsync(CancellationToken cancellationToken = default) =>
        AtomicFiles.WriteJsonAsync(SetupPath, new { version = 1, completed_at = DateTimeOffset.UtcNow }, cancellationToken);

    public void TrackArtifact(string artifact) =>
        _ = analytics.RecordAsync("artifact_opened", new Dictionary<string, object?> { ["artifact"] = artifact });

    public void TrackSettingsOpened() => _ = analytics.RecordAsync("settings_opened");

    public void Notify(string title, string message, NotificationKind kind) =>
        NotificationRequested?.Invoke(this, (title, message, kind));

    /// <summary>Opens a file, folder or link the way Explorer would, and says so when Windows can't.</summary>
    public static void Open(string target)
    {
        try
        {
            Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });
        }
        catch (Exception exception) when (exception is System.ComponentModel.Win32Exception or InvalidOperationException or FileNotFoundException)
        {
            Ui.ShowError(null, T("Couldn’t open it", "Не удалось открыть"), $"{target}\n{exception.Message}");
        }
    }

    private static void TryCreateDirectory(string path)
    {
        try { Directory.CreateDirectory(path); }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException) { }
    }

    private static bool ProcessIsAlive(int processId)
    {
        try { return !Process.GetProcessById(processId).HasExited; }
        catch (ArgumentException) { return false; }
    }

    private static string TriggerName(SessionTrigger? trigger) => trigger == SessionTrigger.Manual ? "manual" : "mic-activity";

    private static string AnalyticsAsset(string item) => item.ToLowerInvariant() switch
    {
        "model parakeet" => "parakeet-v3",
        "model gigaam" => "gigaam-v3",
        "model whisper" => "whisper-large-v3-turbo",
        "model nemotron-live" => "nemotron-live",
        _ => "runtime",
    };

    private static bool IsTestInstance
    {
        get
        {
#if DEBUG
            return !string.IsNullOrEmpty(Environment.GetEnvironmentVariable(ProductIdentity.TestDataEnvironmentVariable));
#else
            return false;
#endif
        }
    }

    public async ValueTask DisposeAsync()
    {
        await Mcp.DisposeAsync();
        Deletions.Dispose();
        models.CancelAllDownloads();
        if (disposed) return;
        disposed = true;
        SystemEvents.PowerModeChanged -= PowerModeChanged;
        NetworkChange.NetworkAvailabilityChanged -= NetworkAvailabilityChanged;
        await lifetime.CancelAsync();
        configWatcher?.Dispose();
        activityMonitor.Dispose();
        await liveTranscription.DisposeAsync();
        await processing.DisposeAsync();
        await coordinator.DisposeAsync();
        await analytics.DisposeAsync();
        httpClient.Dispose();
        lifetime.Dispose();
    }
}

public enum NotificationKind
{
    Information,
    Warning,
    Error,
}
