using Verbemo.App;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using NAudio.Wave;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class RetranscriptionTests
{
    [Theory]
    [InlineData(false, false)]
    [InlineData(true, false)]
    [InlineData(false, true)]
    [InlineData(true, true)]
    public async Task Second_engine_publishes_progress_and_keeps_original_until_success(bool fail, bool trim)
    {
        var root = Path.Combine(Path.GetTempPath(), "verbemo-retranscription-tests", Guid.NewGuid().ToString("N"));
        var directory = Path.Combine(root, "recordings", "meeting");
        Directory.CreateDirectory(directory);
        var settings = AppSettings.CreateConservative(root);
        settings.RecordingsDirectory = Path.GetDirectoryName(directory)!;
        settings.Transcription.Enabled = false; // An explicit request still runs.
        settings.Transcription.Engine = "whisper";
        settings.KeepAudio = !trim; // A rerun must not apply a new retention preference to an existing recording.
        settings.SpeakerNames.Enabled = false;
        settings.Summary.Enabled = trim;
        settings.Summary.Backend = "ollama";
        await File.WriteAllTextAsync(Path.Combine(directory, "meta.json"), "{\"title\":\"Test meeting\"}");
        var source = Path.Combine(directory, "source.wav");
        using (var wave = new WaveFileWriter(source, new WaveFormat(16000, 16, 1)))
        {
            var samples = new byte[32000];
            wave.Write(samples, 0, samples.Length);
        }
        var originalBytes = await File.ReadAllBytesAsync(source);
        var selected = new RecordingRange(250, 750);
        var original = new TranscriptDocument("assemblyai", "universal", DateTimeOffset.UtcNow.AddMinutes(-1), [new(0, 1000, "AssemblyAI words", "A")]);
        await TranscriptWriter.WriteAsync(directory, "Test meeting", original);
        await SpeakerFile.WriteAsync(directory, new Dictionary<string, string> { ["A"] = "Alice" }, new Dictionary<string, string> { ["A"] = "model" }, CancellationToken.None);
        await File.WriteAllTextAsync(Path.Combine(directory, "summary.md"), "Original summary");
        var engine = new ControlledEngine(fail);
        using var http = new HttpClient();
        await using var analytics = new AnalyticsService(root, () => settings, () => false, http);
        var models = new ModelManager(root, http, root);
        Directory.CreateDirectory(models.ModelDirectory);
        Directory.CreateDirectory(Path.Combine(root, "local-runtime"));
        await File.WriteAllBytesAsync(Path.Combine(root, "local-runtime", "transcribe-cli.exe"), []);
        await File.WriteAllBytesAsync(models.ModelPath("parakeet"), []);
        const string instruction = "Exclude the warm-up";
        var prompts = new List<string>();
        var processor = new ProcessingCoordinator(() => settings, () => true, new SecretStore(), models, http, analytics,
            (model, _) => { Assert.Equal("parakeet", model); return engine; },
            _ => [new("ollama", "fake", false, (_, prompt, _) =>
            {
                prompts.Add(prompt);
                return Task.FromResult("Updated summary");
            })]);
        var settled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var updates = 0;
        processor.SessionsChanged += (_, _) =>
        {
            Interlocked.Increment(ref updates);
            if (processor.StatusFor(directory) is { IsBusy: false } status && status.Stage == (fail ? "deferred" : "complete")) settled.TrySetResult();
        };
        try
        {
            if (trim) await processor.RetranscribeRangeAsync(directory, "parakeet", selected, summaryInstruction: instruction);
            else await processor.RetranscribeAsync(directory, "parakeet");
            Assert.Equal(trim ? selected : RecordingRange.Full, RecordingRange.Read(directory));
            Assert.Equal("queued", processor.StatusFor(directory)?.Stage);
            Assert.True(updates > 0);
            Assert.Equal(original.Engine, (await ReadDocumentAsync(directory)).Engine);
            Assert.Equal(original.CreatedAt, (await ReadDocumentAsync(directory)).CreatedAt);
            Assert.False(File.Exists(Path.Combine(directory, "summary.stale")));
            await Assert.ThrowsAsync<InvalidOperationException>(() => processor.RetranscribeAsync(directory, "whisper"));
            processor.Start();
            await engine.Started.Task.WaitAsync(TimeSpan.FromSeconds(10));
            Assert.Equal("transcribing", processor.StatusFor(directory)?.Stage);
            Assert.Equal(trim ? .5 : 1d, engine.DurationSeconds, 3);
            Assert.Contains("AssemblyAI words", await File.ReadAllTextAsync(Path.Combine(directory, "transcript.md")));
            Assert.Contains("Alice", await File.ReadAllTextAsync(Path.Combine(directory, "speakers.json")));
            engine.Release.TrySetResult();
            await settled.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var versions = await TranscriptVersions.ReadAsync(directory);
            Assert.Equal(2, versions.Count);
            Assert.Equal("assemblyai", versions[0].Engine);
            Assert.Equal("parakeet", versions[1].Engine);
            Assert.Equal(fail ? ProcessingStep.Deferred : ProcessingStep.Done, versions[1].State);
            Assert.Equal(fail, File.Exists(Path.Combine(directory, TranscriptVersions.RequestFile)));
            Assert.Equal(!fail && !trim, File.Exists(Path.Combine(directory, "summary.stale")));
            Assert.Equal(fail ? "assemblyai" : "parakeet", (await ReadDocumentAsync(directory)).Engine);
            Assert.Equal(originalBytes, await File.ReadAllBytesAsync(source));
            Assert.Equal(trim ? selected : RecordingRange.Full, RecordingRange.Read(directory));
            if (!fail && trim)
            {
                Assert.Equal(RecordingRange.Full, RecordingRange.Read(versions[0].Directory));
                Assert.Equal("Original summary", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "summary.md")));
                var prompt = Assert.Single(prompts);
                Assert.Contains(instruction, prompt);
                Assert.Contains("Parakeet words", prompt);
                Assert.DoesNotContain("AssemblyAI words", prompt);
                var segment = Assert.Single((await ReadDocumentAsync(directory)).Segments);
                Assert.Equal(250, segment.StartMs);
                Assert.Equal(750, segment.EndMs);
            }
            if (!fail)
            {
                Assert.Contains("Alice", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "speakers.json")));
                await processor.SetSpeakerNameAsync(versions[0].Directory, "A", "Archived name", title: "Test meeting");
                await processor.SetSpeakerNameAsync(directory, "0", "Current name");
                Assert.Contains("Archived name", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "transcript.md")));
                Assert.DoesNotContain("Current name", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "transcript.md")));
                Assert.Contains("Current name", await File.ReadAllTextAsync(Path.Combine(directory, "transcript.md")));
                Assert.DoesNotContain("Archived name", await File.ReadAllTextAsync(Path.Combine(directory, "transcript.md")));
            }
            if (!fail && trim)
            {
                settled = new(TaskCreationOptions.RunContinuationsAsynchronously);
                await processor.RetranscribeRangeAsync(directory, "parakeet", RecordingRange.Full);
                await settled.Task.WaitAsync(TimeSpan.FromSeconds(10));
                Assert.Equal(1d, engine.DurationSeconds, 3);
                Assert.Equal(RecordingRange.Full, RecordingRange.Read(directory));
                Assert.Equal(originalBytes, await File.ReadAllBytesAsync(source));
                Assert.DoesNotContain(instruction, prompts.Last());
                var archive = (await TranscriptVersions.ReadAsync(directory)).Where(version => !version.IsCurrent);
                Assert.Contains(archive, version => TranscriptionRequest.ReadApplied(version.Directory)?.Range == selected);
            }
        }
        finally
        {
            engine.Release.TrySetResult();
            await processor.DisposeAsync();
            Directory.Delete(root, recursive: true);
        }
    }

    private static async Task<TranscriptDocument> ReadDocumentAsync(string directory) =>
        System.Text.Json.JsonSerializer.Deserialize<TranscriptDocument>(await File.ReadAllTextAsync(Path.Combine(directory, "transcript.json")))!;

    private sealed class ControlledEngine(bool fail) : ITranscriptionEngine
    {
        public double DurationSeconds { get; private set; }
        public string Name => "parakeet";
        public TaskCompletionSource Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public async Task<TranscriptDocument> TranscribeAsync(SessionAudio audio, CancellationToken cancellationToken)
        {
            using (var wave = new WaveFileReader(audio.Only.Path)) DurationSeconds = wave.TotalTime.TotalSeconds;
            Started.TrySetResult();
            await Release.Task.WaitAsync(cancellationToken);
            if (fail) throw new ProcessingFailure(FailureKind.Environmental, "Test engine unavailable");
            return new("parakeet", "parakeet", DateTimeOffset.UtcNow, [new(0, 1000, "Parakeet words", "0")]);
        }
    }
}
