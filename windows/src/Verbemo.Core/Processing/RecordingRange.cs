using System.Text.Json;
using System.Text.Json.Serialization;
using Verbemo.Core.Configuration;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.Core.Processing;

/// <summary>Millisecond markers on the original playback timeline, with an exclusive end.</summary>
public sealed record RecordingRange(
    [property: JsonPropertyName("start_ms"), JsonRequired] long StartMs,
    [property: JsonPropertyName("end_ms")] long? EndMs)
{
    public static RecordingRange Full { get; } = new(0, null);

    public RecordingRange Validate()
    {
        if (StartMs < 0 || StartMs > int.MaxValue || EndMs is { } end && (end <= StartMs || end > int.MaxValue))
            throw new InvalidDataException(T("Choose an end after the start of the recording range.",
                "Конец фрагмента должен быть позже его начала."));
        return this;
    }

    public IReadOnlyList<TranscriptSegment> OnRecordingTimeline(IReadOnlyList<TranscriptSegment> segments)
    {
        var length = (EndMs ?? long.MaxValue) - StartMs;
        return segments.Where(segment => segment.EndMs >= 0 && segment.StartMs < length && segment.EndMs >= segment.StartMs)
            .Select(segment => segment with
            {
                StartMs = StartMs + Math.Clamp(segment.StartMs, 0, length),
                EndMs = StartMs + Math.Clamp(segment.EndMs, 0, length),
            }).ToArray();
    }

    public static RecordingRange Read(string directory) =>
        (TranscriptionRequest.Read(directory) ?? TranscriptionRequest.ReadApplied(directory))?.Range ?? Full;
}

public sealed record TranscriptionRequest(
    [property: JsonPropertyName("engine"), JsonRequired] string Engine,
    [property: JsonPropertyName("range")] RecordingRange? Range,
    [property: JsonPropertyName("summaryInstruction")] string? SummaryInstruction = null,
    [property: JsonPropertyName("preserve_audio_for_range")] bool PreserveAudio = false,
    [property: JsonPropertyName("fragment_id"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Guid? FragmentId = null,
    [property: JsonPropertyName("fragment_plan"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] FragmentPlan? Plan = null)
{
    // Read only the version metadata; do not materialize meeting text or speaker turns.
    private sealed record Header([property: JsonPropertyName("transcription_request")] TranscriptionRequest? Request);

    public static TranscriptionRequest? ReadApplied(string directory)
    {
        try
        {
            using var stream = File.OpenRead(Path.Combine(directory, "transcript.json"));
            return JsonSerializer.Deserialize<Header>(stream)?.Request?.Validate();
        }
        catch (FileNotFoundException) { return null; }
    }

    public static TranscriptionRequest? Read(string directory)
    {
        string data;
        try { data = File.ReadAllText(Path.Combine(directory, TranscriptVersions.RequestFile)).Trim(); }
        catch (FileNotFoundException) { return null; }
        if (IsEngine(data)) return new(data, null); // Earlier Windows requests contain the engine alone.
        return (JsonSerializer.Deserialize<TranscriptionRequest>(data) ?? throw new JsonException("Empty request.")).Validate();
    }

    private TranscriptionRequest Validate()
    {
        if (!IsEngine(Engine)) throw new JsonException("Unknown transcription engine.");
        Range?.Validate();
        return this;
    }

    private static bool IsEngine(string engine) => engine == "auto" || TranscriptionSettings.CloudEngines.Contains(engine)
        || TranscriptionSettings.LocalEngines.Contains(engine);
}
