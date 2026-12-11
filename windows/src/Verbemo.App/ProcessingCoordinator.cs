using System.Diagnostics;
using System.Collections.Concurrent;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Threading.Channels;
using Verbemo.Core.Analytics;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using Verbemo.Core.Sessions;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

public sealed record ProcessingStatus(string? SessionDirectory, string Stage, string Message, bool IsBusy);
internal sealed record ProcessingActivity(IReadOnlyList<ProcessingStatus> Running, int Waiting);

/// <summary>What one session's processing has cost so far, kept in its processing.json.</summary>
public sealed record ProcessingLedger(
    int TranscribeAttempts = 0,
    int NamesAttempts = 0,
    int SummaryAttempts = 0,
    bool HookRan = false,
    bool NamesAsked = false,
    string? LastError = null);

/// <summary>
/// Turns recordings into transcripts, names and summaries, one session at a time.
/// </summary>
/// <remarks>
/// What a failure costs depends on whose fault it was. A missing key, a model not
/// downloaded or no network is this computer's, and waits for the computer to
/// change without using up an attempt; only a failure of the recording itself
/// counts towards the three a transcription gets. Names and summaries give up
/// after five tries that reached a model, so a transcript is not re-sent to
/// every backend at every launch for ever. The on_stop command runs once, after
/// names and summary are done or definitively skipped.
/// </remarks>
public sealed partial class ProcessingCoordinator : IAsyncDisposable
{
    public const int TranscribeAttemptLimit = 3;
    public const int LanguageModelAttemptLimit = 5;

    private readonly Func<AppSettings> settings;
    private readonly Func<bool> configReadable;
    private readonly SecretStore secrets;
    private readonly ModelManager models;
    private readonly HttpClient httpClient;
    private readonly AnalyticsService analytics;
    private readonly LanguageModels languageModels;
    private readonly Func<string, AppSettings, ITranscriptionEngine>? localEngineFactory;
    private readonly Channel<string> queue = Channel.CreateUnbounded<string>();
    private readonly CancellationTokenSource lifetime = new();
    private readonly HashSet<string> queued = new(StringComparer.OrdinalIgnoreCase);
    private readonly Lock queueLock = new();
    private readonly HashSet<string> again = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> reading = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> afterRead = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> preparing = new(StringComparer.OrdinalIgnoreCase);
    private readonly ConcurrentDictionary<string, ProcessingStatus> statuses = new(StringComparer.OrdinalIgnoreCase);
    private string? current;
    private Task? worker;

    public ProcessingCoordinator(
        Func<AppSettings> settings,
        Func<bool> configReadable,
        SecretStore secrets,
        ModelManager models,
        HttpClient httpClient,
        AnalyticsService analytics,
        Func<string, AppSettings, ITranscriptionEngine>? localEngineFactory = null,
        Func<EgressPurpose, IReadOnlyList<LanguageModelBackend>>? languageModelBackends = null)
    {
        this.settings = settings;
        this.configReadable = configReadable;
        this.secrets = secrets;
        this.models = models;
        this.httpClient = httpClient;
        this.analytics = analytics;
        this.localEngineFactory = localEngineFactory;
        languageModels = new LanguageModels(httpClient, secrets, settings, languageModelBackends);
    }

    public event EventHandler<ProcessingStatus>? StatusChanged;
    public event EventHandler? SessionsChanged;

    public LanguageModels LanguageModels => languageModels;

    public ProcessingStatus? StatusFor(string directory)
    {
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        lock (queueLock)
        {
            if (preparing.Contains(directory)) return RunningStatus(directory);
            return statuses.GetValueOrDefault(directory) is { } status
                ? status with { IsBusy = queued.Contains(directory) } : null;
        }
    }

    internal ProcessingActivity Activity
    {
        get
        {
            lock (queueLock)
            {
                var running = preparing.Order(StringComparer.OrdinalIgnoreCase).Select(RunningStatus).ToList();
                if (current is not null) running.Insert(0, RunningStatus(current));
                return new(running, queued.Count - (current is null ? 0 : 1));
            }
        }
    }

    private static ProcessingStatus PreparingStatus(string directory) =>
        new(directory, "preparing", T("Preparing processing…", "Подготавливаю обработку…"), true);

    // Ownership lasts until cleanup finishes, even after a completion/failure event.
    private ProcessingStatus RunningStatus(string directory) => statuses.GetValueOrDefault(directory) is { IsBusy: true } status
        ? status : new(directory, "finishing", T("Finishing processing…", "Завершаю обработку…"), true);

    /// <summary>Reserve this session while an action changes its files; other sessions can still queue.</summary>
    internal bool TryUseIdleSession(string directory, Action action)
    {
        using var reservation = TryReserveIdleSession(directory);
        if (reservation is null) return false;
        action();
        return true;
    }

    internal IDisposable? TryReserveIdleSession(string directory)
    {
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        lock (queueLock)
        {
            if (queued.Contains(directory) || reading.Contains(directory) || !preparing.Add(directory)) return null;
            statuses[directory] = PreparingStatus(directory);
        }
        return new Reservation(() => { lock(queueLock) preparing.Remove(directory); });
    }

    // Reads share writer exclusion, but must not appear as processing activity.
    internal IDisposable? TryReserveReadSession(string directory, Func<bool> pendingDeletion)
    {
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        // Deletion acquires its own gate before the writer reservation; keep that lock order.
        if (pendingDeletion()) return null;
        lock (queueLock)
        {
            if (queued.Contains(directory) || preparing.Contains(directory) || !reading.Add(directory)) return null;
        }
        return new Reservation(() =>
        {
            bool enqueue;
            lock (queueLock)
            {
                reading.Remove(directory);
                enqueue = afterRead.Remove(directory) && !lifetime.IsCancellationRequested && queued.Add(directory);
            }
            if (enqueue) PublishQueued(directory);
        });
    }

    private sealed class Reservation(Action release) : IDisposable
    {
        private Action? action = release;
        public void Dispose() => Interlocked.Exchange(ref action, null)?.Invoke();
    }

    public bool IsBusy
    {
        get { lock (queueLock) return queued.Count > 0 || preparing.Count > 0; }
    }

    public void Start()
    {
        Rescan();
        worker ??= Task.Run(() => WorkerAsync(lifetime.Token));
    }

    /// <summary>
    /// Queues every session that has work left. Called at launch, when settings
    /// change — a new key, a model downloaded — when the network comes back, and
    /// on a slow clock, which is what lets an environmental failure recover.
    /// </summary>
    public void Rescan()
    {
        var root = settings().RecordingsDirectory;
        try
        {
            if (!Directory.Exists(root)) return;
            foreach (var directory in Directory.EnumerateDirectories(root))
            {
                try
                {
                    if (NeedsWork(directory)) Enqueue(directory);
                }
                catch (Exception exception) when (exception is IOException or UnauthorizedAccessException) { }
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // A recordings folder on a share that just went away; the next rescan tries again.
        }
    }

    private bool NeedsWork(string directory)
    {
        if (Path.GetFileName(directory).StartsWith('.')) return false;
        if (!File.Exists(Path.Combine(directory, "meta.json")) || File.Exists(Path.Combine(directory, ".recording.json"))) return false;
        if (Has(directory, "transcribe.failed") || Has(directory, "summary.failed") && Has(directory, TranscriptVersions.RequestFile)) return false;
        if (Has(directory, "transcribe.off")) return !ReadLedger(directory).HookRan;
        if (!Has(directory, "transcript.json") || Has(directory, TranscriptVersions.RequestFile)) return true;
        var current = settings();
        // A session finished while naming or summaries were off stays that way:
        // switching them on is not a request to send every old meeting to a model.
        // Finish on the session is.
        var namesPending = current.SpeakerNames.Enabled && !Has(directory, "speakers.json") && !Has(directory, "speakers.failed") && !Has(directory, "speakers.off");
        var summaryPending = current.Summary.Enabled && (!Has(directory, "summary.md") || Has(directory, "summary.stale"))
                             && !Has(directory, "summary.failed") && !Has(directory, "summary.off");
        return namesPending || summaryPending || !ReadLedger(directory).HookRan;
    }

    public void Enqueue(string sessionDirectory)
    {
        var directory = Path.GetFullPath(sessionDirectory).TrimEnd(Path.DirectorySeparatorChar);
        lock (queueLock)
        {
            if (reading.Contains(directory)) { afterRead.Add(directory); return; }
            if (preparing.Contains(directory)) return;
            if (!queued.Add(directory))
            {
                // Asked for while it is being worked on: go round once more after,
                // so a change made mid-pass is not lost to the pass that missed it.
                if (string.Equals(current, directory, StringComparison.OrdinalIgnoreCase)) again.Add(directory);
                return;
            }
        }
        PublishQueued(directory);
    }

    private void PublishQueued(string directory)
    {
        Publish(directory, "queued", T("Queued for processing", "В очереди на обработку"), true);
        queue.Writer.TryWrite(directory);
    }

    public Task EnsureLocalModelAsync(string model, CancellationToken cancellationToken = default) =>
        models.EnsureReadyAsync(model, cancellationToken);

    public async Task<string> ImportAsync(string source, CancellationToken cancellationToken = default)
    {
        var root = settings().RecordingsDirectory;
        var started = DateTimeOffset.Now;
        var title = Path.GetFileNameWithoutExtension(source);
        var baseName = $"{started:yyyy.MM.dd-HHmm} {title}";
        var directory = Path.Combine(root, baseName);
        for (var suffix = 2; Directory.Exists(directory); suffix++) directory = Path.Combine(root, $"{baseName}-{suffix}");
        // Copied under a hidden name and renamed once whole, so a rescan never
        // picks up half a file.
        var staging = Path.Combine(root, "." + Path.GetFileName(directory));
        using (var reservation = TryReserveIdleSession(directory) ?? throw new IOException(T("This file is already being imported.", "Этот файл уже импортируется.")))
        {
            try
            {
                Publish(directory, "importing", T("Importing audio…", "Импортирую аудио…"), true);
                Directory.CreateDirectory(staging);
                var destination = Path.Combine(staging, "source" + Path.GetExtension(source).ToLowerInvariant());
                await using (var input = File.OpenRead(source))
                await using (var output = File.Create(destination))
                    await input.CopyToAsync(output, cancellationToken).ConfigureAwait(false);
                var duration = AudioPreprocessor.DurationSeconds(destination);
                await AtomicFiles.WriteJsonAsync(Path.Combine(staging, "meta.json"), new
                {
                    started,
                    ended = started.AddSeconds(duration),
                    duration_seconds = duration,
                    title,
                    trigger = "import",
                    stop_reason = "imported",
                    platform = "windows",
                    files = new { source = Path.GetFileName(destination) },
                }, cancellationToken).ConfigureAwait(false);
                Directory.Move(staging, directory);
            }
            catch (Exception error)
            {
                var cancelled = error is OperationCanceledException;
                var terminal = new ProcessingStatus(directory, cancelled ? "idle" : "failed", cancelled ? "" : error.Message, false);
                lock (queueLock) { statuses[directory] = terminal; reservation.Dispose(); }
                StatusChanged?.Invoke(this, terminal);
                SessionsChanged?.Invoke(this, EventArgs.Empty);
                throw;
            }
        }
        Enqueue(directory);
        SessionsChanged?.Invoke(this, EventArgs.Empty);
        return directory;
    }

    /// <summary>
    /// "Finish": clears what gave up or is waiting and tries again, keeping the
    /// transcript and every name somebody typed.
    /// </summary>
    public void Finish(string directory)
    {
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        if (!TryUseIdleSession(directory, () =>
        {
            foreach (var marker in new[] { "transcribe.failed", "transcribe.deferred", "speakers.failed", "speakers.deferred", "speakers.off",
                     "summary.failed", "summary.deferred", "summary.off" })
                File.Delete(Path.Combine(directory, marker));
            WriteLedger(directory, ReadLedger(directory) with { TranscribeAttempts = 0, NamesAttempts = 0, SummaryAttempts = 0, LastError = null });
        })) return;
        Enqueue(directory);
    }

    /// <summary>
    /// Transcribes a session again, optionally with a particular engine, which is
    /// remembered by the session so a queue draining in the background never
    /// substitutes its own. Provider caches go, or a corrected language would
    /// return the old text. The existing transcript and names remain available
    /// until the replacement succeeds; completed versions are archived separately.
    /// </summary>
    public Task RetranscribeAsync(string directory, string? engine, CancellationToken cancellationToken = default) =>
        QueueRetranscriptionAsync(directory, engine, null, cancellationToken, null);

    public Task RetranscribeRangeAsync(string directory, string? engine, RecordingRange range,
        CancellationToken cancellationToken = default, string? summaryInstruction = null) =>
        QueueRetranscriptionAsync(directory, engine, range.Validate(), cancellationToken, summaryInstruction);

    public Task ApplyFragmentAsync(string directory, RecordingRange range, FragmentPlan consentedPlan,
        string? summaryInstruction = null, CancellationToken cancellationToken = default) =>
        QueueRetranscriptionAsync(directory, null, range.Validate(), cancellationToken, summaryInstruction, consentedPlan);

    private async Task QueueRetranscriptionAsync(string directory, string? engine, RecordingRange? range,
        CancellationToken cancellationToken, string? summaryInstruction, FragmentPlan? consentedPlan = null)
    {
        var fragment = consentedPlan.HasValue;
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        lock (queueLock)
        {
            if (queued.Contains(directory) || reading.Contains(directory) || !preparing.Add(directory))
                throw new InvalidOperationException(T(
                    "This recording is being processed right now; try again when it finishes.",
                    "Эта запись сейчас обрабатывается — попробуйте, когда закончится."));
            statuses[directory] = PreparingStatus(directory);
        }
        var accepted = false;
        try
        {
            if (Has(directory, ".recording.json"))
                throw new InvalidOperationException(T("Stop recording before transcribing.", "Завершите запись перед расшифровкой."));
            var pending = TranscriptionRequest.Read(directory);
            if (pending is not null && (fragment || pending.FragmentId is not null))
                throw new InvalidOperationException(T("Finish the pending transcription first.", "Сначала завершите ожидающую расшифровку."));
            if (fragment && (!configReadable() || MeetingEgress.Route(EgressPurpose.Summary, settings()) is null))
                throw new InvalidOperationException(T("Configure summaries before creating a fragment.", "Настройте создание сводок перед сохранением фрагмента."));
            if (fragment && (await RecordingFragments.PlanAsync(directory, range!, cancellationToken).ConfigureAwait(false)).Plan != consentedPlan)
                throw new InvalidOperationException(T("The full transcript changed. Apply the markers again.",
                    "Полная расшифровка изменилась. Примените границы ещё раз."));
            var previous = pending ?? TranscriptionRequest.ReadApplied(directory);
            range ??= previous?.Range ?? RecordingRange.Full;
            var hasAudio = fragment
                ? Directory.EnumerateFiles(directory).Any(path => !Path.GetFileName(path).StartsWith('.') && IsMedia(path))
                : (await LoadAudioAsync(directory, cancellationToken).ConfigureAwait(false)).HasAudio;
            if (!hasAudio)
                throw new InvalidOperationException(T(
                    "This session's audio was not kept, so there is nothing to transcribe again.",
                    "Звук этой записи не сохранён, расшифровывать заново нечего."));
            if (summaryInstruction is not null)
                await MeetingSummaryInstruction.WriteAsync(directory, summaryInstruction, cancellationToken).ConfigureAwait(false);
            if (!fragment) ProviderCache.Clear(directory);
            foreach (var file in new[] { "transcribe.failed", "transcribe.deferred", "transcribe.off",
                         "speakers.failed", "speakers.deferred", "summary.failed", "summary.deferred" })
                File.Delete(Path.Combine(directory, file));
            engine ??= settings().Transcription.Engine;
            var choice = Path.Combine(directory, "transcribe.engine");
            await AtomicFiles.WriteTextAsync(choice, engine, cancellationToken).ConfigureAwait(false);
            // on_stop has had its run for this session; a new transcript does not earn another.
            WriteLedger(directory, new ProcessingLedger(HookRan: ReadLedger(directory).HookRan));
            var request = new TranscriptionRequest(engine, range == RecordingRange.Full ? null : range,
                string.IsNullOrWhiteSpace(summaryInstruction) ? null : summaryInstruction.Trim(),
                fragment || previous?.PreserveAudio == true || previous?.Range is not null || range != RecordingRange.Full,
                fragment ? Guid.NewGuid() : null, consentedPlan);
            await AtomicFiles.WriteJsonAsync(Path.Combine(directory, TranscriptVersions.RequestFile), request, cancellationToken).ConfigureAwait(false);
            accepted = true;
        }
        finally
        {
            lock (queueLock)
            {
                preparing.Remove(directory);
                if (accepted) queued.Add(directory);
            }
        }
        PublishQueued(directory);
    }

    public async Task RegenerateSummaryAsync(string directory, CancellationToken cancellationToken = default,
        string? additionalInstruction = null)
    {
        directory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar);
        var root = TranscriptVersions.ValidatedSessionRoot(directory);
        lock (queueLock)
        {
            if (queued.Contains(root) || reading.Contains(root) || !preparing.Add(root))
                throw new InvalidOperationException(T("Wait for processing to finish.", "Дождитесь завершения обработки."));
            statuses[root] = PreparingStatus(root);
        }
        using var operation = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, lifetime.Token);
        try
        {
            cancellationToken = operation.Token;
            var state = new MeetingActionState(Has(directory, "transcript.json") && Has(directory, "transcript.md"),
                Has(directory, "summary.md"), false, Has(root, ".recording.json"), false, configReadable(),
                settings().Transcription.Enabled, MeetingEgress.Route(EgressPurpose.Summary, settings()) is not null,
                Has(root, TranscriptVersions.RequestFile));
            if (state.Reason(MeetingAction.RegenerateSummary) is { } reason) throw new InvalidOperationException(reason);
            var document = await ReadTranscriptAsync(directory, cancellationToken).ConfigureAwait(false);
            if (document.Segments is not { Count: > 0 } || document.Segments.Any(s => s is null || s.Text is null)
                || !document.Segments.Any(s => !string.IsNullOrWhiteSpace(s.Text)))
                throw new InvalidOperationException(T("A finished transcript is required.", "Сначала нужна готовая расшифровка."));
            var names = await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false);
            var markdown = TranscriptWriter.RenderMarkdown(await ReadTitleAsync(root, cancellationToken), document, names.Names);
            Publish(root, "summary", T("Writing the summary…", "Создаю сводку…"), true);
            await new SummaryService(languageModels, settings).GenerateAsync(directory, markdown, cancellationToken, additionalInstruction, meetingDirectory: root).ConfigureAwait(false);
            foreach (var marker in new[] { "summary.failed", "summary.deferred", "summary.off" }) File.Delete(Path.Combine(directory, marker));
        }
        finally
        {
            var idle = new ProcessingStatus(root, "idle", "", false);
            lock (queueLock) { statuses[root] = idle; preparing.Remove(root); }
            StatusChanged?.Invoke(this, idle);
            SessionsChanged?.Invoke(this, EventArgs.Empty);
        }
    }

    public async Task SetSpeakerNameAsync(string directory, string label, string name, CancellationToken cancellationToken = default, string? title = null)
    {
        var root = TranscriptVersions.ValidatedSessionRoot(directory);
        using var reservation = TryReserveIdleSession(root) ?? throw new InvalidOperationException(T("Wait for processing to finish.", "Дождитесь завершения обработки."));
        var transcript = await ReadTranscriptAsync(directory, cancellationToken).ConfigureAwait(false);
        if (Has(root, ".recording.json") || Has(root, TranscriptVersions.RequestFile))
            throw new InvalidOperationException(T("A finished transcript is required.", "Сначала нужна готовая расшифровка."));
        if (SpeakerLabels.IsUnknown(label) || !transcript.Segments.Any(segment => segment.Speaker == label))
            throw new InvalidOperationException(T("This voice cannot be identified.", "Этот голос нельзя определить."));
        var file = await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false);
        var names = new Dictionary<string, string>(file.Names);
        var sources = new Dictionary<string, string>(file.Sources);
        if (string.IsNullOrWhiteSpace(name))
        {
            names.Remove(label);
            sources[label] = "manual";
        }
        else
        {
            names[label] = name.Trim();
            sources[label] = "manual";
        }
        var ids = new Dictionary<string,string>(file.ParticipantIds);
        var manual = new Dictionary<string,string>(file.ManualNames);
        ids.Remove(label);
        manual.Remove(label);
        await SpeakerFile.WriteAsync(directory, new SpeakerFile.Contents(names,sources) { ParticipantIds = ids, ManualNames = manual }, cancellationToken).ConfigureAwait(false);
        await TranscriptWriter.WriteAsync(directory, title ?? await ReadTitleAsync(directory, cancellationToken), transcript, names, cancellationToken)
            .ConfigureAwait(false);
        SessionsChanged?.Invoke(this, EventArgs.Empty);
    }

    public async Task SetSpeakerParticipantAsync(string directory, string speakerId, CalendarParticipant? participant, CancellationToken cancellationToken = default)
    {
        var root = TranscriptVersions.ValidatedSessionRoot(directory);
        using var reservation = TryReserveIdleSession(root) ?? throw new InvalidOperationException(T("Wait for processing to finish.", "Дождитесь завершения обработки."));
        if(Has(root,".recording.json") || Has(root,TranscriptVersions.RequestFile)) throw new InvalidOperationException(T("A finished transcript is required.", "Сначала нужна готовая расшифровка."));
        var calendar = await MeetingCalendarMetadata.ReadAsync(root,cancellationToken).ConfigureAwait(false);
        if(participant is not null && calendar?.IsConfirmed != true) throw new InvalidOperationException("This meeting has no confirmed calendar event.");
        var document = await ReadTranscriptAsync(directory,cancellationToken).ConfigureAwait(false);
        if(SpeakerLabels.IsUnknown(speakerId) || participant is not null && !document.IsDiarized && speakerId != SpeakerLabels.Me) throw new InvalidOperationException(T("Speaker separation is required for matching participants.", "Для сопоставления участников нужно разделение говорящих."));
        if(!document.Segments.Any(s => s.Speaker == speakerId)) throw new InvalidOperationException("Unknown speaker.");
        var stored = await SpeakerFile.ReadAsync(directory,cancellationToken).ConfigureAwait(false);
        var names = new Dictionary<string,string>(stored.Names);
        var sources = new Dictionary<string,string>(stored.Sources);
        var ids = new Dictionary<string,string>(stored.ParticipantIds);
        var manual = new Dictionary<string,string>(stored.ManualNames);
        if(participant is not null)
        {
            var known = calendar!.Participants.FirstOrDefault(p => p.Id == participant.Id) ?? throw new InvalidOperationException("This person is not invited to the event.");
            if(!ids.ContainsKey(speakerId) && sources.GetValueOrDefault(speakerId) == "manual" && names.TryGetValue(speakerId,out var typed)) manual[speakerId] = typed;
            names[speakerId] = known.Name;
            sources[speakerId] = "calendar";
            ids[speakerId] = known.Id;
        }
        else
        {
            var linked = ids.Remove(speakerId);
            var configuredName = settings().UserName?.Trim();
            if(manual.Remove(speakerId,out var typed)) { names[speakerId] = typed; sources[speakerId] = "manual"; }
            else if(linked && speakerId == SpeakerLabels.Me && !string.IsNullOrEmpty(configuredName))
            { names[speakerId] = configuredName; sources[speakerId] = "manual"; }
            else if(linked) { names.Remove(speakerId); sources[speakerId] = "manual"; }
            else sources[speakerId] = "manual";
        }
        await SpeakerFile.WriteAsync(directory,new SpeakerFile.Contents(names,sources) { ParticipantIds = ids, ManualNames = manual },cancellationToken).ConfigureAwait(false);
        await TranscriptWriter.WriteAsync(directory,await ReadTitleAsync(root,cancellationToken),document,names,cancellationToken).ConfigureAwait(false);
        SessionsChanged?.Invoke(this,EventArgs.Empty);
    }

    public async Task RefreshSelfParticipantAsync(string directory, CancellationToken cancellationToken = default)
    {
        var current = settings();
        var stored = await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false);
        if (current.UserEmails.Count == 0 && !stored.Sources.Values.Contains("calendar-auto")) return;
        var root = TranscriptVersions.ValidatedSessionRoot(directory);
        using var reservation = TryReserveIdleSession(root);
        if (reservation is null || Has(root, ".recording.json") || Has(root, TranscriptVersions.RequestFile)) return;
        var document = await ReadTranscriptAsync(directory, cancellationToken).ConfigureAwait(false);
        if (await SpeakerFile.ApplySelfParticipantAsync(directory, document, settings(), cancellationToken).ConfigureAwait(false))
            await TranscriptWriter.WriteAsync(directory, await ReadTitleAsync(root, cancellationToken).ConfigureAwait(false), document,
                (await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false)).Names, cancellationToken).ConfigureAwait(false);
    }

    private async Task WorkerAsync(CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var directory in queue.Reader.ReadAllAsync(cancellationToken))
            {
                lock (queueLock) { current = directory; statuses[directory] = PreparingStatus(directory); }
                try
                {
                    await ProcessAsync(directory, cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
                {
                    return;
                }
                catch (Exception exception)
                {
                    // Nothing one session does may stop the queue for the others:
                    // it is written down, and the session waits for the next pass.
                    try
                    {
                        await File.AppendAllTextAsync(Path.Combine(directory, "transcribe.log"),
                            $"{DateTimeOffset.UtcNow:O} {exception}{Environment.NewLine}", CancellationToken.None).ConfigureAwait(false);
                    }
                    catch (Exception logging) when (logging is IOException or UnauthorizedAccessException) { }
                    Publish(directory, "deferred", exception.Message, false);
                    ScheduleRetry(directory, TimeSpan.FromMinutes(10));
                }
                finally
                {
                    bool repeat;
                    lock (queueLock)
                    {
                        queued.Remove(directory);
                        current = null;
                        repeat = again.Remove(directory);
                    }
                    SessionsChanged?.Invoke(this, EventArgs.Empty);
                    if (repeat) Enqueue(directory);
                }
            }
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
        }
    }

    private async Task ProcessAsync(string directory, CancellationToken cancellationToken)
    {
        if (!Directory.Exists(directory) || !File.Exists(Path.Combine(directory, "meta.json"))) return;
        if (!configReadable())
        {
            Publish(directory, "deferred", T("Waiting for config.json to be fixed", "Жду, пока исправят config.json"), false);
            return;
        }

        var current = settings();
        var title = await ReadTitleAsync(directory, cancellationToken).ConfigureAwait(false);
        var ledger = ReadLedger(directory);

        if (!Has(directory, "transcript.json") || Has(directory, TranscriptVersions.RequestFile))
        {
            if (Has(directory, "transcribe.failed") || Has(directory, "summary.failed") && Has(directory, TranscriptVersions.RequestFile)) return;
            if (!current.Transcription.Enabled && !Has(directory, TranscriptVersions.RequestFile))
            {
                await AtomicFiles.WriteTextAsync(Path.Combine(directory, "transcribe.off"), "disabled", cancellationToken).ConfigureAwait(false);
                await RunHookOnceAsync(directory, cancellationToken).ConfigureAwait(false);
                Publish(directory, "complete", T("Recording saved (transcription is off)", "Запись сохранена (расшифровка выключена)"), false);
                return;
            }
            var transcribed = await TranscribeAsync(directory, title, ledger, cancellationToken).ConfigureAwait(false);
            if (!transcribed) return;
            ledger = ReadLedger(directory);
        }

        var transcript = await ReadTranscriptAsync(directory, cancellationToken).ConfigureAwait(false);
        var namesSettled = transcript.Request?.FragmentId is not null || await NameSpeakersAsync(directory, title, transcript, cancellationToken).ConfigureAwait(false);
        var summarySettled = await SummarizeAsync(directory, cancellationToken).ConfigureAwait(false);
        if (!namesSettled || !summarySettled) return;

        await RunHookOnceAsync(directory, cancellationToken).ConfigureAwait(false);
        Publish(directory, "complete", T($"Finished {title}", $"Готово: {title}"), false);
    }

    /// <returns>Whether there is now a transcript.</returns>
    private async Task<bool> TranscribeAsync(string directory, string title, ProcessingLedger ledger, CancellationToken cancellationToken)
    {
        var current = settings();
        RangedSessionAudio.Recover(directory);
        var request = TranscriptionRequest.Read(directory);
        var engine = request?.Engine ?? ReadText(directory, "transcribe.engine") ?? current.Transcription.Engine;
        try
        {
            if (request?.FragmentId is not null)
                return await CreateFragmentAsync(directory, title, request, cancellationToken).ConfigureAwait(false);
            Publish(directory, "transcribing", T("Transcribing…", "Расшифровываю…"), true);
            var audio = await LoadAudioAsync(directory, cancellationToken).ConfigureAwait(false);
            if (!audio.HasAudio)
            {
                await GiveUpAsync(directory, T("No track in this recording has any audio.", "Ни на одной дорожке записи нет звука."), cancellationToken).ConfigureAwait(false);
                return false;
            }
            var plan = EngineResolver.Plan(engine, current.Transcription.Cloud, current.Transcription.LocalEngine,
                provider => !string.IsNullOrWhiteSpace(secrets.Get(provider)), models.IsReady);
            if (!plan.Usable)
            {
                await DeferAsync(directory, "transcribe.deferred", plan.Missing!, cancellationToken).ConfigureAwait(false);
                return false;
            }
            var selectedRequest = request ?? TranscriptionRequest.ReadApplied(directory);
            var range = selectedRequest?.Range ?? RecordingRange.Full;
            using var selected = RangedSessionAudio.Prepare(audio, range, cancellationToken);
            var transcript = await RunPlanAsync(plan, selected.Audio, current, cancellationToken).ConfigureAwait(false);
            transcript = transcript with { Request = selectedRequest };
            if (range != RecordingRange.Full)
                transcript = transcript with { Segments = range.OnRecordingTimeline(transcript.Segments) };
            if (current.TranscriptEchoFilter && selected.Audio.BothSides)
                transcript = transcript with { Segments = TranscriptEchoFilter.Filter(transcript.Segments) };
            if (transcript.Segments.All(segment => string.IsNullOrWhiteSpace(segment.Text)))
            {
                await GiveUpAsync(directory, T("No speech was heard in this recording.", "В записи не слышно речи."), cancellationToken).ConfigureAwait(false);
                return false;
            }
            var speakers = await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false);
            var replacing = request is not null;
            var names = replacing
                ? speakers.Names.Where(pair => speakers.Sources.GetValueOrDefault(pair.Key) == "manual").Concat(speakers.ManualNames)
                    .GroupBy(pair => pair.Key).ToDictionary(group => group.Key, group => group.Last().Value)
                : speakers.Names;
            await TranscriptVersions.ArchiveCurrentAsync(directory, cancellationToken).ConfigureAwait(false);
            if (replacing && Has(directory, "summary.md"))
                await AtomicFiles.WriteTextAsync(Path.Combine(directory, "summary.stale"), "retranscribed", cancellationToken).ConfigureAwait(false);
            await TranscriptWriter.WriteAsync(directory, title, transcript, names, cancellationToken).ConfigureAwait(false);
            if (replacing)
            {
                if (names.Count == 0) File.Delete(Path.Combine(directory, "speakers.json"));
                else await SpeakerFile.WriteAsync(directory, names, names.ToDictionary(pair => pair.Key, _ => "manual"), cancellationToken).ConfigureAwait(false);
                foreach (var marker in new[] { TranscriptVersions.RequestFile, "speakers.off", "summary.off" })
                    File.Delete(Path.Combine(directory, marker));
            }
            File.Delete(Path.Combine(directory, "transcribe.deferred"));
            SessionsChanged?.Invoke(this, EventArgs.Empty);
            WriteLedger(directory, ReadLedger(directory) with { LastError = null });
            _ = analytics.RecordAsync("transcript_finished", new Dictionary<string, object?>
            {
                ["engine"] = transcript.Engine,
                ["model"] = KnownModel(transcript.Engine, transcript.Model),
            });
            try
            {
                if (selectedRequest?.PreserveAudio == true || range != RecordingRange.Full) CleanArchiveTracks(directory);
                else await SettleAudioAsync(audio, current.KeepAudio, cancellationToken).ConfigureAwait(false);
            }
            catch (Exception exception) when (exception is not OperationCanceledException)
            {
                // The transcript is safe; the raw tracks stay rather than be lost to a failed archive.
                await File.AppendAllTextAsync(Path.Combine(directory, "transcribe.log"),
                    $"{DateTimeOffset.UtcNow:O} archive: {exception.Message}{Environment.NewLine}", cancellationToken).ConfigureAwait(false);
            }
            return true;
        }
        catch (ProcessingFailure failure)
        {
            await File.AppendAllTextAsync(Path.Combine(directory, "transcribe.log"),
                $"{DateTimeOffset.UtcNow:O} {failure.Kind}: {failure.Message}{Environment.NewLine}", cancellationToken).ConfigureAwait(false);
            if (failure.Kind != FailureKind.Recording)
            {
                await DeferAsync(directory, "transcribe.deferred", failure.Message, cancellationToken).ConfigureAwait(false);
                _ = analytics.RecordAsync("transcript_failed", new Dictionary<string, object?>
                {
                    ["engine"] = engine, ["reason"] = Reason(failure), ["outcome"] = "deferred",
                });
                if (failure.Kind == FailureKind.Transient) ScheduleRetry(directory, TimeSpan.FromMinutes(2));
                return false;
            }
            var attempts = ledger.TranscribeAttempts + 1;
            WriteLedger(directory, ReadLedger(directory) with { TranscribeAttempts = attempts, LastError = failure.Message });
            _ = analytics.RecordAsync("transcript_failed", new Dictionary<string, object?>
            {
                ["engine"] = engine, ["reason"] = Reason(failure), ["outcome"] = attempts >= TranscribeAttemptLimit ? "gave_up" : "deferred",
            });
            if (attempts >= TranscribeAttemptLimit)
            {
                await GiveUpAsync(directory, failure.Message, cancellationToken).ConfigureAwait(false);
                return false;
            }
            await DeferAsync(directory, "transcribe.deferred", failure.Message, cancellationToken).ConfigureAwait(false);
            ScheduleRetry(directory, TimeSpan.FromSeconds(30));
            return false;
        }
    }

    /// <summary>
    /// The cloud first when the plan has one, and this computer's model only when
    /// the cloud could not be reached or was busy — for this session alone.
    /// </summary>
    private async Task<TranscriptDocument> RunPlanAsync(EnginePlan plan, SessionAudio audio, AppSettings current, CancellationToken cancellationToken)
    {
        if (plan.Cloud is { } cloud)
        {
            try
            {
                return await CreateCloud(cloud, current, cache: true).TranscribeAsync(audio, cancellationToken).ConfigureAwait(false);
            }
            catch (ProcessingFailure failure) when (plan.Local is not null && failure.Kind != FailureKind.Recording)
            {
                _ = analytics.RecordAsync("transcript_fallback", new Dictionary<string, object?>
                {
                    ["from_engine"] = cloud, ["to_engine"] = plan.Local, ["reason"] = Reason(failure),
                });
                await File.AppendAllTextAsync(Path.Combine(audio.Directory, "transcribe.log"),
                    $"{DateTimeOffset.UtcNow:O} {cloud} → {plan.Local}: {failure.Message}{Environment.NewLine}", cancellationToken).ConfigureAwait(false);
            }
        }
        return await CreateLocal(plan.Local!, current).TranscribeAsync(audio, cancellationToken).ConfigureAwait(false);
    }

    public ITranscriptionEngine CreateCloud(string provider, AppSettings current, bool cache)
    {
        var key = secrets.Get(provider) ?? throw new ProcessingFailure(FailureKind.Environmental,
            T($"{EngineResolver.DisplayName(provider)} needs a key.", $"Для {EngineResolver.DisplayName(provider)} нужен ключ."));
        var expected = MeetingLanguages.Expected(current.Transcription.Language);
        return provider switch
        {
            "openai" => new OpenAiTranscriptionEngine(httpClient, key, current.Transcription.OpenAi.Model, MeetingLanguages.Pin(expected), cache),
            "elevenlabs" => new ElevenLabsTranscriptionEngine(httpClient, key, cache),
            _ => new AssemblyAiTranscriptionEngine(httpClient, key, expected, current.Transcription.AssemblyAi.SpeechModel, cache),
        };
    }

    public ITranscriptionEngine CreateLocal(string model, AppSettings current) =>
        localEngineFactory?.Invoke(model, current)
        ?? new LocalTranscriptionEngine(models, model, MeetingLanguages.Pin(MeetingLanguages.Expected(current.Transcription.Language)));

    /// <returns>Whether naming is done, off, or given up on — anything but waiting.</returns>
    private async Task<bool> NameSpeakersAsync(string directory, string title, TranscriptDocument transcript, CancellationToken cancellationToken)
    {
        if (await SpeakerFile.ApplySelfParticipantAsync(directory, transcript, settings(), cancellationToken).ConfigureAwait(false))
            await TranscriptWriter.WriteAsync(directory, title, transcript,
                (await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false)).Names, cancellationToken).ConfigureAwait(false);
        var current = settings();
        if (!current.SpeakerNames.Enabled)
        {
            await AtomicFiles.WriteTextAsync(Path.Combine(directory, "speakers.off"), "disabled", cancellationToken).ConfigureAwait(false);
            return true;
        }
        if (Has(directory, "speakers.failed") || Has(directory, "speakers.off")) return true;
        if (Has(directory, "speakers.json") && !Has(directory, "speakers.deferred"))
        {
            // Asked once and answered: labels the model could not name stay
            // unnamed rather than send the transcript again at every pass.
            if (ReadLedger(directory).NamesAsked) return true;
            var labels = transcript.Segments.Select(segment => segment.Speaker).OfType<string>().Distinct();
            var known = (await SpeakerFile.ReadAsync(directory, cancellationToken).ConfigureAwait(false)).Names;
            if (labels.All(known.ContainsKey) || MeetingEgress.Route(EgressPurpose.SpeakerNames, current) is null) return true;
        }
        Publish(directory, "speakers", T("Working out who spoke…", "Определяю участников…"), true);
        try
        {
            var result = await new SpeakerNamingService(languageModels, settings).ResolveAsync(directory, transcript, cancellationToken).ConfigureAwait(false);
            await TranscriptWriter.WriteAsync(directory, title, transcript, result.Names, cancellationToken).ConfigureAwait(false);
            File.Delete(Path.Combine(directory, "speakers.deferred"));
            if (result.AskedModel) WriteLedger(directory, ReadLedger(directory) with { NamesAsked = true });
            if (result.AskedModel)
                _ = analytics.RecordAsync("speaker_names_finished", new Dictionary<string, object?> { ["backend"] = current.SpeakerNames.Backend });
            return true;
        }
        catch (ProcessingFailure failure)
        {
            return await LanguageModelFailedAsync(directory, "speakers", failure,
                ledger => ledger.NamesAttempts, (ledger, attempts) => ledger with { NamesAttempts = attempts },
                "speaker_names_failed", current.SpeakerNames.Backend, cancellationToken).ConfigureAwait(false);
        }
    }

    /// <returns>Whether the summary is done, off, or given up on.</returns>
    private async Task<bool> SummarizeAsync(string directory, CancellationToken cancellationToken)
    {
        var current = settings();
        if (MeetingEgress.Route(EgressPurpose.Summary, current) is null)
        {
            if (!Has(directory, "summary.md"))
                await AtomicFiles.WriteTextAsync(Path.Combine(directory, "summary.off"), "disabled", cancellationToken).ConfigureAwait(false);
            return true;
        }
        if (Has(directory, "summary.failed") || Has(directory, "summary.off")) return true;
        if (Has(directory, "summary.md") && !Has(directory, "summary.stale")) return true;
        Publish(directory, "summary", T("Writing the summary…", "Создаю сводку…"), true);
        try
        {
            var markdown = await File.ReadAllTextAsync(Path.Combine(directory, "transcript.md"), cancellationToken).ConfigureAwait(false);
            var answer = await new SummaryService(languageModels, settings).GenerateAsync(directory, markdown, cancellationToken).ConfigureAwait(false);
            File.Delete(Path.Combine(directory, "summary.deferred"));
            _ = analytics.RecordAsync("summary_finished", new Dictionary<string, object?>
            {
                ["backend"] = answer.Backend, ["model"] = answer.Model,
            });
            return true;
        }
        catch (ProcessingFailure failure)
        {
            return await LanguageModelFailedAsync(directory, "summary", failure,
                ledger => ledger.SummaryAttempts, (ledger, attempts) => ledger with { SummaryAttempts = attempts },
                "summary_failed", current.Summary.Backend, cancellationToken).ConfigureAwait(false);
        }
    }

    /// <summary>
    /// Waits while nothing could be reached; counts every try that reached a model
    /// and gave up after five, so a stale failure is not retried at every launch.
    /// </summary>
    private async Task<bool> LanguageModelFailedAsync(
        string directory, string prefix, ProcessingFailure failure,
        Func<ProcessingLedger, int> attemptsOf, Func<ProcessingLedger, int, ProcessingLedger> withAttempts,
        string analyticsEvent, string backend, CancellationToken cancellationToken)
    {
        var ledger = ReadLedger(directory);
        if (failure.Kind == FailureKind.Environmental)
        {
            await DeferAsync(directory, $"{prefix}.deferred", failure.Message, cancellationToken).ConfigureAwait(false);
            _ = analytics.RecordAsync(analyticsEvent, new Dictionary<string, object?> { ["backend"] = backend, ["reason"] = Reason(failure), ["outcome"] = "deferred" });
            return false;
        }
        var attempts = attemptsOf(ledger) + 1;
        WriteLedger(directory, withAttempts(ledger, attempts) with { LastError = failure.Message });
        var gaveUp = attempts >= LanguageModelAttemptLimit;
        _ = analytics.RecordAsync(analyticsEvent, new Dictionary<string, object?>
        {
            ["backend"] = backend, ["reason"] = Reason(failure), ["outcome"] = gaveUp ? "gave_up" : "deferred",
        });
        if (gaveUp)
        {
            File.Delete(Path.Combine(directory, $"{prefix}.deferred"));
            await AtomicFiles.WriteTextAsync(Path.Combine(directory, $"{prefix}.failed"), failure.Message, cancellationToken).ConfigureAwait(false);
            Publish(directory, "failed", failure.Message, false);
            return true;
        }
        await DeferAsync(directory, $"{prefix}.deferred", failure.Message, cancellationToken).ConfigureAwait(false);
        ScheduleRetry(directory, TimeSpan.FromMinutes(failure.Kind == FailureKind.Transient ? 5 : 1));
        return false;
    }

    private async Task DeferAsync(string directory, string marker, string message, CancellationToken cancellationToken)
    {
        await AtomicFiles.WriteTextAsync(Path.Combine(directory, marker), message, cancellationToken).ConfigureAwait(false);
        WriteLedger(directory, ReadLedger(directory) with { LastError = message });
        Publish(directory, "deferred", message, false);
    }

    /// <summary>
    /// The transcription is over for good. The audio is kept whatever keep_audio
    /// says — a recording that never got a transcript is all there is of that
    /// meeting — but compressed, so a failed session does not hold gigabytes.
    /// </summary>
    private async Task GiveUpAsync(string directory, string message, CancellationToken cancellationToken)
    {
        await AtomicFiles.WriteTextAsync(Path.Combine(directory, "transcribe.failed"), message, cancellationToken).ConfigureAwait(false);
        File.Delete(Path.Combine(directory, "transcribe.deferred"));
        WriteLedger(directory, ReadLedger(directory) with { LastError = message });
        var audio = await LoadAudioAsync(directory, cancellationToken).ConfigureAwait(false);
        if (audio.HasAudio)
        {
            try
            {
                var request = TranscriptionRequest.Read(directory) ?? TranscriptionRequest.ReadApplied(directory);
                if (request?.PreserveAudio == true || request?.Range is not null) CleanArchiveTracks(directory);
                else await SettleAudioAsync(audio, keep: true, cancellationToken).ConfigureAwait(false);
            }
            catch (Exception exception) when (exception is not OperationCanceledException)
            {
                // The raw tracks stay; a failed compression costs space, not the meeting.
            }
        }
        Publish(directory, "failed", message, false);
    }

    private void ScheduleRetry(string directory, TimeSpan delay) => _ = Task.Run(async () =>
    {
        try
        {
            await Task.Delay(delay, lifetime.Token).ConfigureAwait(false);
            Enqueue(directory);
        }
        catch (OperationCanceledException) { }
    });

    public static async Task<SessionAudio> LoadAudioAsync(string directory, CancellationToken cancellationToken)
    {
        using var meta = JsonDocument.Parse(await File.ReadAllTextAsync(Path.Combine(directory, "meta.json"), cancellationToken).ConfigureAwait(false));
        var root = meta.RootElement;
        var title = root.TryGetProperty("title", out var titleValue) && titleValue.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(titleValue.GetString())
            ? titleValue.GetString()!
            : Path.GetFileName(directory);
        var mic = Path.Combine(directory, "mic.wav");
        var system = Path.Combine(directory, "system.wav");
        var single = Directory.EnumerateFiles(directory).FirstOrDefault(path =>
            Path.GetFileNameWithoutExtension(path).Equals("source", StringComparison.OrdinalIgnoreCase) && IsMedia(path));
        var archive = Path.Combine(directory, "audio.m4a");
        if (!AudioPreprocessor.HasSamples(mic) && !AudioPreprocessor.HasSamples(system) && single is null && File.Exists(archive))
        {
            // Kept audio is one stereo file, mic left and the call right, already
            // aligned: split back into its two sides, it transcribes like a fresh
            // recording. The halves are hidden and go when the audio is settled.
            mic = Path.Combine(directory, ".archive-mic.wav");
            system = Path.Combine(directory, ".archive-system.wav");
            if (!File.Exists(mic) || !File.Exists(system)) AudioPreprocessor.SplitStereo(archive, mic, system);
            return new SessionAudio(directory, title, AudioPreprocessor.HasSamples(mic) ? mic : null,
                AudioPreprocessor.HasSamples(system) ? system : null, null, 0, 0);
        }
        var micOffset = 0;
        var systemOffset = 0;
        if (root.TryGetProperty("start_offset_ms", out var offsets))
        {
            if (offsets.TryGetProperty("mic", out var value)) value.TryGetInt32(out micOffset);
            if (offsets.TryGetProperty("system", out value)) value.TryGetInt32(out systemOffset);
        }
        return new SessionAudio(directory, title,
            AudioPreprocessor.HasSamples(mic) ? mic : null,
            AudioPreprocessor.HasSamples(system) ? system : null,
            single, micOffset, systemOffset);
    }

    private static bool IsMedia(string path) => new[] { ".wav", ".m4a", ".mp3", ".flac", ".ogg", ".mp4", ".aac", ".mov", ".mkv", ".webm", ".wma" }
        .Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);

    private static void CleanArchiveTracks(string directory)
    {
        File.Delete(Path.Combine(directory, ".archive-mic.wav"));
        File.Delete(Path.Combine(directory, ".archive-system.wav"));
    }

    /// <summary>
    /// After a transcript: one stereo M4A — mic left, the call right — when the
    /// audio is kept, and the raw tracks gone either way.
    /// </summary>
    private static async Task SettleAudioAsync(SessionAudio audio, bool keep, CancellationToken cancellationToken)
    {
        var archive = Path.Combine(audio.Directory, "audio.m4a");
        if (keep && !File.Exists(archive) && (audio.Microphone is not null || audio.System is not null))
        {
            var temp = Path.Combine(audio.Directory, ".archive.wav");
            var partial = Path.Combine(audio.Directory, ".audio.m4a");
            try
            {
                await Task.Run(() =>
                {
                    AudioPreprocessor.CreateAlignedStereo16k(audio.Microphone, audio.System, audio.MicrophoneOffsetMs, audio.SystemOffsetMs, temp);
                    AudioPreprocessor.EncodeAac(temp, partial);
                }, cancellationToken).ConfigureAwait(false);
                File.Move(partial, archive);
            }
            finally
            {
                File.Delete(temp);
                File.Delete(partial);
            }
        }
        foreach (var name in new[] { "mic.wav", "system.wav", ".archive-mic.wav", ".archive-system.wav" }) File.Delete(Path.Combine(audio.Directory, name));
        if (!keep && audio.Single is not null) File.Delete(audio.Single);
        var live = Path.Combine(audio.Directory, ".live");
        if (Directory.Exists(live)) Directory.Delete(live, recursive: true);
    }

    private async Task RunHookOnceAsync(string directory, CancellationToken cancellationToken)
    {
        var ledger = ReadLedger(directory);
        if (ledger.HookRan || !configReadable()) return;
        WriteLedger(directory, ledger with { HookRan = true });
        if (settings().OnStop is not { } hook || string.IsNullOrWhiteSpace(hook.Executable)) return;
        try
        {
            var info = new ProcessStartInfo(hook.Executable) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory };
            foreach (var argument in hook.Arguments) info.ArgumentList.Add(argument.Replace("{session}", directory, StringComparison.Ordinal));
            // A hook may open a viewer such as Notepad. Launch it once, then
            // let the queue continue while the viewer remains open.
            using var process = Process.Start(info);
        }
        catch (Exception exception) when (exception is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            await File.AppendAllTextAsync(Path.Combine(directory, "transcribe.log"),
                $"{DateTimeOffset.UtcNow:O} on_stop: {exception.Message}{Environment.NewLine}", cancellationToken).ConfigureAwait(false);
        }
    }

    private static bool Has(string directory, string name) => File.Exists(Path.Combine(directory, name));

    private static string? ReadText(string directory, string name)
    {
        var path = Path.Combine(directory, name);
        return File.Exists(path) && File.ReadAllText(path).Trim() is { Length: > 0 } text ? text : null;
    }

    private static ProcessingLedger ReadLedger(string directory)
    {
        var path = Path.Combine(directory, "processing.json");
        if (!File.Exists(path)) return new ProcessingLedger();
        try
        {
            return JsonSerializer.Deserialize<ProcessingLedger>(File.ReadAllText(path), LedgerOptions) ?? new ProcessingLedger();
        }
        catch (JsonException) { return new ProcessingLedger(); }
    }

    private static void WriteLedger(string directory, ProcessingLedger ledger)
    {
        var path = Path.Combine(directory, "processing.json");
        var temporary = path + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(ledger, LedgerOptions));
        File.Move(temporary, path, overwrite: true);
    }

    public static ProcessingLedger Ledger(string directory) => ReadLedger(directory);

    private static readonly JsonSerializerOptions LedgerOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
    };

    private static async Task<TranscriptDocument> ReadTranscriptAsync(string directory, CancellationToken cancellationToken) =>
        JsonSerializer.Deserialize<TranscriptDocument>(await File.ReadAllTextAsync(Path.Combine(directory, "transcript.json"), cancellationToken).ConfigureAwait(false))
        ?? throw new InvalidDataException("transcript.json is empty");

    public static async Task<string> ReadTitleAsync(string directory, CancellationToken cancellationToken)
    {
        using var meta = JsonDocument.Parse(await File.ReadAllTextAsync(Path.Combine(directory, "meta.json"), cancellationToken).ConfigureAwait(false));
        return meta.RootElement.TryGetProperty("title", out var value) && value.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(value.GetString())
            ? value.GetString()!
            : Path.GetFileName(directory);
    }

    private void Publish(string directory, string stage, string message, bool busy)
    {
        var status = new ProcessingStatus(directory, stage, message, busy);
        lock (queueLock) statuses[directory] = status;
        StatusChanged?.Invoke(this, status);
        SessionsChanged?.Invoke(this, EventArgs.Empty);
    }

    private static string KnownModel(string engine, string model) => (engine, model) switch
    {
        ("assemblyai", _) => "universal-3-pro",
        ("openai", "gpt-4o-transcribe-diarize") => "gpt-4o-transcribe-diarize",
        ("elevenlabs", _) => "scribe_v2",
        ("parakeet", _) => "parakeet-v3",
        ("gigaam", _) => "gigaam-v3",
        ("whisper", _) => "whisper-large-v3-turbo",
        _ => "custom",
    };

    private static string Reason(ProcessingFailure failure) => failure.Kind switch
    {
        FailureKind.Environmental when failure.Unreachable => "no_network",
        FailureKind.Environmental when failure.Message.Contains("key", StringComparison.OrdinalIgnoreCase)
                                       || failure.Message.Contains("ключ", StringComparison.OrdinalIgnoreCase) => "no_key",
        FailureKind.Environmental => "no_model",
        FailureKind.Transient => "usage_limit",
        _ => "unknown",
    };

    public async ValueTask DisposeAsync()
    {
        await lifetime.CancelAsync().ConfigureAwait(false);
        queue.Writer.TryComplete();
        if (worker is not null)
            try { await worker.ConfigureAwait(false); } catch (OperationCanceledException) { }
        lifetime.Dispose();
    }
}
