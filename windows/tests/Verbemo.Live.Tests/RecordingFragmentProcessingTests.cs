using System.Text.Json;
using NAudio.Wave;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class RecordingFragmentProcessingTests
{
    [Theory]
    [InlineData(true, false, true)]
    [InlineData(true, false, false)]
    [InlineData(false, false, false)]
    [InlineData(true, true, true)]
    public async Task Fragments_use_full_source_and_preserve_every_version(bool existingFull, bool cut, bool hasFullSummary)
    {
        var root = Path.Combine(Path.GetTempPath(), "verbemo-fragment-tests", Guid.NewGuid().ToString("N"));
        var directory = Path.Combine(root, "meetings", "Test");
        Directory.CreateDirectory(directory);
        var settings = AppSettings.CreateConservative(root);
        settings.RecordingsDirectory = Path.GetDirectoryName(directory)!;
        settings.Transcription.Engine = "parakeet";
        settings.Transcription.Enabled = !existingFull || cut;
        settings.KeepAudio = false;
        // The cut-fragment case first fails, retries, then publishes a diarized version.
        // Keep receipts outside the meeting to verify the two arguments independently.
        if (cut)
        {
            var probe = Path.Combine(root, "action probe.cmd");
            await File.WriteAllTextAsync(probe, """
                @echo off
                if not exist "%~2\meta.json" exit /b 1
                echo %~2>"%~dp0%~1.tmp"
                move /y "%~dp0%~1.tmp" "%~dp0%~1.txt" >nul
                if "%~1"=="processing.failed" exit /b 9
                """);
            settings.EventActions = [new() { Name = "Probe", Script = probe, Events =
                ["meeting.updated", "processing.failed", "transcript.ready", "speakers.ready", "summary.ready"] }];
        }
        settings.Summary.Enabled = true;
        settings.Summary.Backend = "ollama";
        settings.SpeakerNames.Enabled = true;
        await File.WriteAllTextAsync(Path.Combine(directory, "meta.json"), """{"title":"Test"}""");
        var wav = Path.Combine(directory, "source.wav");
        using (var writer = new WaveFileWriter(wav, new WaveFormat(16000, 16, 1)))
            writer.Write(new byte[32000], 0, 32000);
        var originalAudio = await File.ReadAllBytesAsync(wav);
        var engine = new Engine();
        if (existingFull)
        {
            await TranscriptWriter.WriteAsync(directory, "Test", Engine.Full());
            if (hasFullSummary) await File.WriteAllTextAsync(Path.Combine(directory, "summary.md"), "Full summary");
            await SpeakerFile.WriteAsync(directory, new Dictionary<string, string> { ["A"] = "Alice" },
                new Dictionary<string, string> { ["A"] = "manual" }, default);
        }
        using var http = new HttpClient();
        await using var analytics = new AnalyticsService(root, () => settings, () => false, http);
        var models = new ModelManager(root, http, root);
        Directory.CreateDirectory(models.ModelDirectory);
        Directory.CreateDirectory(Path.Combine(root, "local-runtime"));
        await File.WriteAllBytesAsync(Path.Combine(root, "local-runtime", "transcribe-cli.exe"), []);
        await File.WriteAllBytesAsync(models.ModelPath("parakeet"), []);
        var prompts = new List<string>();
        var failOnce = cut;
        var processor = new ProcessingCoordinator(() => settings, () => true, new SecretStore(), models, http, analytics,
            (_, _) => engine, purpose => [new("ollama", "fake", false, (_, prompt, _) =>
            {
                Assert.Equal(EgressPurpose.Summary, purpose);
                if (failOnce)
                {
                    failOnce = false;
                    throw new ProcessingFailure(FailureKind.Environmental, "Summary service offline");
                }
                prompts.Add(prompt);
                return Task.FromResult("Summary " + prompts.Count);
            })]);
        var range = new RecordingRange(cut ? 500 : 400, 800);
        var plan = !existingFull ? FragmentPlan.CreateFull : cut ? FragmentPlan.Recognize : FragmentPlan.Reuse;
        var complete = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var deferred = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        processor.SessionsChanged += (_, _) =>
        {
            var state = processor.StatusFor(directory);
            if (state is { IsBusy: false, Stage: "complete" }) complete.TrySetResult();
            if (state is { IsBusy: false, Stage: "deferred" }) deferred.TrySetResult();
        };
        try
        {
            settings.Summary.Enabled = false;
            await Assert.ThrowsAsync<InvalidOperationException>(() => processor.ApplyFragmentAsync(directory, range, plan));
            Assert.False(File.Exists(Path.Combine(directory, TranscriptVersions.RequestFile)));
            settings.Summary.Enabled = true;
            await processor.ApplyFragmentAsync(directory, range, plan, "Focus on the decision");
            Assert.Equal(range, RecordingFragments.ReadMarkers(directory));
            if (existingFull && !cut)
            {
                // A restart after a reuse-only request must never widen its consent
                // to recognizing the whole recording when the source has disappeared.
                settings.Transcription.Enabled = true;
                var source = Path.Combine(directory, "transcript.json");
                File.Move(source, source + ".saved");
                processor.Start();
                await deferred.Task.WaitAsync(TimeSpan.FromSeconds(15));
                Assert.Empty(engine.Durations);
                Assert.Empty(prompts);
                Assert.True(File.Exists(Path.Combine(directory, "transcribe.deferred")));
                File.Move(source + ".saved", source);
                settings.Transcription.Enabled = false;
                processor.Finish(directory);
            }
            else processor.Start();
            if (cut)
            {
                await deferred.Task.WaitAsync(TimeSpan.FromSeconds(15));
                Assert.Equal("Full summary", await File.ReadAllTextAsync(Path.Combine(directory, "summary.md")));
                Assert.Equal(ProcessingStep.Deferred, (await TranscriptVersions.ReadAsync(directory))[^1].State);
                processor.Finish(directory);
            }
            await complete.Task.WaitAsync(TimeSpan.FromSeconds(15));
            if (cut)
            {
                foreach (var code in settings.EventActions.Single().Events)
                {
                    var receipt = Path.Combine(root, code + ".txt");
                    for (int i = 0; i < 100 && !File.Exists(receipt); i++) await Task.Delay(50);
                    Assert.Equal(new[] { directory }, await File.ReadAllLinesAsync(receipt));
                }
                settings.EventActions = [];
            }
            var versions = await TranscriptVersions.ReadAsync(directory);
            Assert.Equal(2, versions.Count);
            var fullSummary = Path.Combine(versions[0].Directory, "summary.md");
            if (existingFull && !hasFullSummary) Assert.False(File.Exists(fullSummary));
            else Assert.Equal(existingFull ? "Full summary" : "Summary 1", (await File.ReadAllTextAsync(fullSummary)).Trim());
            Assert.Equal(existingFull ? cut ? 1 : 0 : 1, engine.Durations.Count);
            Assert.Equal(existingFull ? 1 : 2, prompts.Count);
            var prompt = prompts.Last();
            Assert.All(prompts, sent => Assert.Contains("Focus on the decision", sent));
            Assert.DoesNotContain("outside", prompt);
            Assert.Contains(cut ? "clipped speech" : "inside", prompt);
            Assert.Equal(range.StartMs, (await CurrentAsync()).Segments.Single().StartMs);
            if (existingFull && !cut) Assert.Contains("Alice", prompt);
            if (cut) Assert.Equal(.3, Assert.Single(engine.Durations), 3);
            if (existingFull && !cut)
            {
                // Recreate a power loss between installing the new Markdown/summary and
                // replacing transcript.json. The original bundle has already been archived.
                var request = versions[1].Request!;
                var staged = Path.Combine(directory, ".fragment-" + request.FragmentId!.Value.ToString("N"), "fragment");
                Directory.CreateDirectory(staged);
                foreach (var name in new[] { "speakers.json", "transcript.md", "summary.md", "transcript.json" })
                    File.Copy(Path.Combine(directory, name), Path.Combine(staged, name));
                File.Copy(Path.Combine(versions[0].Directory, "transcript.json"), Path.Combine(directory, "transcript.json"), true);
                await AtomicFiles.WriteJsonAsync(Path.Combine(directory, TranscriptVersions.RequestFile), request, default);
                complete = new(TaskCreationOptions.RunContinuationsAsynchronously);
                processor.Enqueue(directory);
                await complete.Task.WaitAsync(TimeSpan.FromSeconds(15));
                versions = await TranscriptVersions.ReadAsync(directory);
                Assert.Equal(2, versions.Count);
                if (hasFullSummary) Assert.Equal("Full summary", await File.ReadAllTextAsync(fullSummary));
                else Assert.False(File.Exists(fullSummary));
                Assert.Equal("Summary 1", (await File.ReadAllTextAsync(Path.Combine(directory, "summary.md"))).Trim());
                Assert.Empty(engine.Durations);
                Assert.Single(prompts);
            }
            // Reapplying exactly the same markers is another version, even if its words match.
            var firstFragment = versions[1].Request!.FragmentId;
            complete = new(TaskCreationOptions.RunContinuationsAsynchronously);
            await processor.ApplyFragmentAsync(directory, range, cut ? FragmentPlan.Recognize : FragmentPlan.Reuse);
            await complete.Task.WaitAsync(TimeSpan.FromSeconds(15));
            versions = await TranscriptVersions.ReadAsync(directory);
            Assert.Equal(3, versions.Count);
            Assert.Equal(firstFragment, versions[1].Request!.FragmentId);
            Assert.NotEqual(firstFragment, versions[2].Request!.FragmentId);
            Assert.Contains("Focus on the decision", prompts.Last());
            // The older full version remains the source, including for different markers and pure silence.
            var silence = new RecordingRange(200, 400);
            var calls = prompts.Count;
            complete = new(TaskCreationOptions.RunContinuationsAsynchronously);
            await processor.ApplyFragmentAsync(directory, silence, FragmentPlan.Reuse);
            await complete.Task.WaitAsync(TimeSpan.FromSeconds(15));
            Assert.Empty((await CurrentAsync()).Segments);
            Assert.Equal(calls, prompts.Count);
            Assert.Equal(silence, RecordingFragments.ReadMarkers(directory));
            Assert.Equal(4, (await TranscriptVersions.ReadAsync(directory)).Count);
            Assert.Equal(originalAudio, await File.ReadAllBytesAsync(wav));
        }
        finally
        {
            await processor.DisposeAsync();
            Directory.Delete(root, true);
        }
        async Task<TranscriptDocument> CurrentAsync() =>
            JsonSerializer.Deserialize<TranscriptDocument>(await File.ReadAllTextAsync(Path.Combine(directory, "transcript.json")))!;
    }

    private sealed class Engine : ITranscriptionEngine
    {
        public string Name => "parakeet";
        public List<double> Durations { get; } = [];
        public static TranscriptDocument Full() => new("local", "parakeet", DateTimeOffset.UtcNow,
            [new(0, 200, "outside", "B"), new(400, 800, "inside", "A")]);
        public Task<TranscriptDocument> TranscribeAsync(SessionAudio audio, CancellationToken token)
        {
            using var reader = new WaveFileReader(audio.Only.Path);
            Durations.Add(reader.TotalTime.TotalSeconds);
            return Task.FromResult(reader.TotalTime.TotalMilliseconds > 900 ? Full() :
                Full() with { Segments = [new(0, 300, "clipped speech", "A")] });
        }
    }
}
