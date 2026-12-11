using System.IO;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

public sealed partial class ProcessingCoordinator
{
    private async Task<bool> CreateFragmentAsync(string directory, string title,
        TranscriptionRequest request, CancellationToken token)
    {
        var range = request.Range ?? RecordingRange.Full;
        await AtomicFiles.WriteJsonAsync(Path.Combine(directory, RecordingFragments.MarkersFile), range, token).ConfigureAwait(false);
        var job = Path.Combine(directory, ".fragment-" + request.FragmentId!.Value.ToString("N"));
        var fragment = Path.Combine(job, "fragment");
        var full = await RecordingFragments.FullSourceAsync(directory, token).ConfigureAwait(false);
        if (full is null)
        {
            if (request.Plan != FragmentPlan.CreateFull)
                throw new ProcessingFailure(FailureKind.Environmental, T("Restore the full transcript to finish the fragment.",
                    "Для завершения фрагмента восстановите полную расшифровку."));
            var baseline = Path.Combine(job, "full");
            await PrepareFragmentTranscriptAsync(directory, baseline, title, request with
                { Range = null, FragmentId = null, SummaryInstruction = null, Plan = null }, null, token).ConfigureAwait(false);
            if (!await WriteFragmentSummaryAsync(directory, baseline, token).ConfigureAwait(false)) return false;
            await TranscriptVersions.ArchiveAsync(directory, baseline, token).ConfigureAwait(false);
            SessionsChanged?.Invoke(this, EventArgs.Empty);
            full = await RecordingFragments.FullSourceAsync(directory, token).ConfigureAwait(false)
                ?? throw new InvalidDataException(T("Cannot read the full transcript.", "Не удалось прочитать полную расшифровку."));
        }

        await PrepareFragmentTranscriptAsync(directory, fragment, title, request, full, token).ConfigureAwait(false);
        if (!await WriteFragmentSummaryAsync(directory, fragment, token).ConfigureAwait(false)) return false;

        // The entire new version is staged before touching the current one. Keep the
        // request until every file is installed so a restart can finish the same job.
        if (TranscriptionRequest.ReadApplied(directory)?.FragmentId != request.FragmentId)
            await TranscriptVersions.ArchiveCurrentAsync(directory, token).ConfigureAwait(false);
        foreach (var name in new[] { "speakers.json", "transcript.md", "summary.md", "transcript.json" })
        {
            var content = await File.ReadAllTextAsync(Path.Combine(fragment, name), token).ConfigureAwait(false);
            await AtomicFiles.WriteTextAsync(Path.Combine(directory, name), content, token).ConfigureAwait(false);
        }
        foreach (var marker in new[] { "summary.stale", "summary.off", "summary.failed", "summary.deferred",
                     "speakers.off", "speakers.failed", "speakers.deferred", "transcribe.deferred" })
            File.Delete(Path.Combine(directory, marker));
        WriteLedger(directory, ReadLedger(directory) with { LastError = null });
        CleanArchiveTracks(directory);
        File.Delete(Path.Combine(directory, TranscriptVersions.RequestFile));
        Directory.Delete(job, recursive: true);
        EventActions.Notify(actionSettings(), "transcript.ready", directory);
        var published = await ReadTranscriptAsync(directory, token).ConfigureAwait(false);
        if (published.IsDiarized) EventActions.Notify(actionSettings(), "speakers.ready", directory);
        EventActions.Notify(actionSettings(), "summary.ready", directory);
        SessionsChanged?.Invoke(this, EventArgs.Empty);
        return true;
    }

    private async Task PrepareFragmentTranscriptAsync(string directory, string staging, string title,
        TranscriptionRequest request, TranscriptVersion? full, CancellationToken token)
    {
        if (Has(staging, "transcript.json")) return;
        Directory.CreateDirectory(staging);
        var range = request.Range ?? RecordingRange.Full;
        var source = full is null ? null : await RecordingFragments.ReadSourceAsync(full.Directory, token).ConfigureAwait(false);
        TranscriptDocument transcript;
        SpeakerFile.Contents speakers;
        if (source is not null && !RecordingFragments.CutsSpeech(range, source.Segments)
            && (range == RecordingRange.Full || !RecordingFragments.HasUntimedSpeech(source.Segments)))
        {
            transcript = RecordingFragments.FromFull(source, request);
            speakers = await SpeakerFile.ReadAsync(full!.Directory, token).ConfigureAwait(false);
        }
        else
        {
            if (source is not null && request.Plan is not (FragmentPlan.Recognize or FragmentPlan.CreateFull))
                throw new ProcessingFailure(FailureKind.Environmental, T("The full transcript changed; the fragment now needs transcription.",
                    "Полная расшифровка изменилась. Теперь для фрагмента требуется повторное распознавание."));
            var current = settings();
            if (!current.Transcription.Enabled) throw new ProcessingFailure(FailureKind.Environmental,
                T("Enable transcription to recognize this audio.", "Включите расшифровку, чтобы распознать этот звук."));
            var plan = EngineResolver.Plan(request.Engine, current.Transcription.Cloud, current.Transcription.LocalEngine,
                provider => !string.IsNullOrWhiteSpace(secrets.Get(provider)), models.IsReady);
            if (!plan.Usable) throw new ProcessingFailure(FailureKind.Environmental, plan.Missing!);
            Publish(directory, "transcribing", T("Transcribing…", "Расшифровываю…"), true);
            var audio = await LoadAudioAsync(directory, token).ConfigureAwait(false);
            if (!audio.HasAudio) throw new ProcessingFailure(FailureKind.Recording,
                T("No track in this recording has any audio.", "Ни на одной дорожке записи нет звука."));
            using var selected = RangedSessionAudio.Prepare(audio, range, token);
            // Provider jobs and retry caches are specific to the exact audio sent.
            var input = selected.Audio with { Directory = staging };
            transcript = await RunPlanAsync(plan, input, current, token).ConfigureAwait(false);
            var segments = range == RecordingRange.Full ? transcript.Segments : range.OnRecordingTimeline(transcript.Segments);
            if (current.TranscriptEchoFilter && input.BothSides) segments = TranscriptEchoFilter.Filter(segments);
            transcript = transcript with { Request = request, CreatedAt = DateTimeOffset.UtcNow, Segments = segments };
            speakers = new(new Dictionary<string, string>(), new Dictionary<string, string>());
        }
        var included = transcript.Segments.Select(segment => segment.Speaker).OfType<string>().ToHashSet();
        Dictionary<string, string> Included(IReadOnlyDictionary<string, string> fields) =>
            fields.Where(pair => included.Contains(pair.Key)).ToDictionary(pair => pair.Key, pair => pair.Value);
        speakers = new(Included(speakers.Names), Included(speakers.Sources))
            { ManualNames = Included(speakers.ManualNames), ParticipantIds = Included(speakers.ParticipantIds) };
        await SpeakerFile.WriteAsync(staging, speakers, token).ConfigureAwait(false);
        await TranscriptWriter.WriteAsync(staging, title, transcript, speakers.Names, token).ConfigureAwait(false);
    }

    private async Task<bool> WriteFragmentSummaryAsync(string directory, string staging, CancellationToken token)
    {
        if (Has(staging, "summary.md")) return true;
        if (MeetingEgress.Route(EgressPurpose.Summary, settings()) is null)
        {
            await DeferAsync(directory, "summary.deferred", T("Enable summaries to finish creating the fragment.",
                "Включите создание сводок, чтобы завершить обработку фрагмента."), token).ConfigureAwait(false);
            return false;
        }
        var document = await ReadTranscriptAsync(staging, token).ConfigureAwait(false);
        if (document.Segments.All(segment => string.IsNullOrWhiteSpace(segment.Text)))
        {
            await AtomicFiles.WriteTextAsync(Path.Combine(staging, "summary.md"),
                T("No speech in this range.", "В выбранном фрагменте нет речи."), token).ConfigureAwait(false);
            return true;
        }
        Publish(directory, "summary", T("Writing the summary…", "Создаю сводку…"), true);
        try
        {
            var markdown = await File.ReadAllTextAsync(Path.Combine(staging, "transcript.md"), token).ConfigureAwait(false);
            await new SummaryService(languageModels, settings).GenerateAsync(staging, markdown, token, meetingDirectory: directory).ConfigureAwait(false);
            File.Delete(Path.Combine(directory, "summary.deferred"));
            return true;
        }
        catch (ProcessingFailure failure)
        {
            await LanguageModelFailedAsync(directory, "summary", failure, ledger => ledger.SummaryAttempts,
                (ledger, attempts) => ledger with { SummaryAttempts = attempts }, "summary_failed",
                settings().Summary.Backend, token).ConfigureAwait(false);
            return false;
        }
    }
}
