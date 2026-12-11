using Verbemo.Core.Processing;

namespace Verbemo.Core.Tests;

public sealed class TranscriptVersionsTests
{
    [Theory]
    [InlineData("not-json", typeof(System.Text.Json.JsonException))]
    [InlineData("""{"engine":"parakeet","range":{"start_ms":300,"end_ms":250}}""", typeof(InvalidDataException))]
    public async Task Broken_pending_markers_cannot_hide_completed_versions_or_reopen_the_full_recording(string request, Type error)
    {
        using var temp = new TemporaryDirectory();
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", new("whisper", "local", DateTimeOffset.UtcNow, [new(0, 1000, "Saved")]));
        await File.WriteAllTextAsync(Path.Combine(temp.Path, TranscriptVersions.RequestFile), request);
        Assert.True(Assert.Single(await TranscriptVersions.ReadAsync(temp.Path)).IsCurrent);
        Assert.Throws(error, () => { _ = RecordingRange.Read(temp.Path); });
    }

    [Fact]
    public async Task Replacement_keeps_each_engine_and_repeated_runs_with_their_own_names()
    {
        using var temp = new TemporaryDirectory();
        var first = new TranscriptDocument("assemblyai", "universal", DateTimeOffset.UtcNow.AddMinutes(-2),
            [new(0, 1000, "Original words", "A")]);
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", first, new Dictionary<string, string> { ["A"] = "Alice" });
        await File.WriteAllTextAsync(Path.Combine(temp.Path, "speakers.json"), "{\"names\":{\"A\":\"Alice\"}}");
        await File.WriteAllTextAsync(Path.Combine(temp.Path, "summary.md"), "AssemblyAI summary");
        await TranscriptVersions.ArchiveCurrentAsync(temp.Path);
        await TranscriptVersions.ArchiveCurrentAsync(temp.Path);
        Assert.Single(await TranscriptVersions.ReadAsync(temp.Path));

        var second = first with { Engine = "local", Model = "parakeet", CreatedAt = first.CreatedAt.AddMinutes(1), Segments = [new(0, 1000, "Second words")] };
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", second);
        await TranscriptVersions.ArchiveCurrentAsync(temp.Path);
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", second with { CreatedAt = second.CreatedAt.AddMinutes(1), Segments = [new(0, 1000, "Third words")] });
        var versions = await TranscriptVersions.ReadAsync(temp.Path);
        Assert.Equal(["AssemblyAI", "Parakeet v3", "Parakeet v3"], versions.Select(version => version.EngineName));
        Assert.Contains("Alice", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "transcript.md")));
        Assert.Contains("Alice", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "speakers.json")));
        Assert.Equal("AssemblyAI summary", await File.ReadAllTextAsync(Path.Combine(versions[0].Directory, "summary.md")));
        Assert.Contains("Second words", await File.ReadAllTextAsync(Path.Combine(versions[1].Directory, "transcript.md")));
        Assert.True(versions[2].IsCurrent);
    }

    [Fact]
    public async Task Legacy_ranged_history_survives_when_the_first_full_source_is_created_later()
    {
        using var temp = new TemporaryDirectory();
        var legacy = new TranscriptDocument("whisper", "tiny", DateTimeOffset.UtcNow.AddHours(-2),
            [new(400, 800, "Legacy fragment")]) { Request = new("whisper", new(400, 800)) };
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", legacy);
        await TranscriptVersions.ArchiveCurrentAsync(temp.Path);
        var full = legacy with { CreatedAt = legacy.CreatedAt.AddHours(1), Request = null,
            Segments = [new(0, 1000, "Full recording")] };
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", full);
        await TranscriptVersions.ArchiveCurrentAsync(temp.Path);
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", legacy with { CreatedAt = DateTimeOffset.UtcNow,
            Request = new("whisper", new(400, 800), FragmentId: Guid.NewGuid(), Plan: FragmentPlan.Recognize) });

        var versions = await TranscriptVersions.ReadAsync(temp.Path);
        Assert.Equal(3, versions.Count);
        Assert.Equal(full.CreatedAt, versions[0].CreatedAt);
        Assert.Equal(legacy.CreatedAt, versions[1].CreatedAt);
        Assert.True(versions[2].IsCurrent);
        Assert.Equal(versions[0], await RecordingFragments.FullSourceAsync(temp.Path));
    }

    [Fact]
    public async Task Untimed_legacy_words_require_audio_recognition_for_partial_ranges()
    {
        using var temp = new TemporaryDirectory();
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", new("whisper", "tiny", DateTimeOffset.UtcNow,
            [new(0, 0, "Local engine returned all words without timestamps")]));
        Assert.Equal((FragmentPlan.Recognize, true), await RecordingFragments.PlanAsync(temp.Path, new(200, 400)));
        Assert.Equal((FragmentPlan.Reuse, false), await RecordingFragments.PlanAsync(temp.Path, RecordingRange.Full));
    }

    [Theory]
    [InlineData(null, ProcessingStep.Pending)]
    [InlineData("transcribe.deferred", ProcessingStep.Deferred)]
    [InlineData("transcribe.failed", ProcessingStep.Failed)]
    public async Task Pending_or_failed_second_engine_does_not_hide_completed_transcript(string? marker, ProcessingStep state)
    {
        using var temp = new TemporaryDirectory();
        await File.WriteAllTextAsync(Path.Combine(temp.Path, "meta.json"), "{\"title\":\"Meeting\"}");
        await TranscriptWriter.WriteAsync(temp.Path, "Meeting", new("assemblyai", "universal", DateTimeOffset.UtcNow, [new(0, 1000, "Saved") ]));
        await File.WriteAllTextAsync(Path.Combine(temp.Path, TranscriptVersions.RequestFile), "parakeet");
        if (marker is not null) await File.WriteAllTextAsync(Path.Combine(temp.Path, marker), "Unavailable");
        var session = await SessionInventory.ReadAsync(temp.Path);
        Assert.Equal(state, session.Transcript);
        Assert.Equal([ProcessingStep.Done, state], session.Transcripts!.Select(version => version.State));
        Assert.Equal(["assemblyai", "parakeet"], session.Transcripts!.Select(version => version.Engine));
    }
}
