using System.Text.Json;
using System.Text.Json.Serialization;

namespace Verbemo.Core.Processing;

[JsonConverter(typeof(JsonStringEnumConverter<FragmentPlan>))]
public enum FragmentPlan { Reuse, Recognize, CreateFull }

public static class RecordingFragments
{
    public const string MarkersFile = "fragment-range.json";

    public static RecordingRange ReadMarkers(string directory)
    {
        // The durable request takes precedence until the worker saves the new markers.
        if (TranscriptionRequest.Read(directory) is { FragmentId: not null } pending)
            return pending.Range ?? RecordingRange.Full;
        try
        {
            return (JsonSerializer.Deserialize<RecordingRange>(File.ReadAllText(Path.Combine(directory, MarkersFile)))
                ?? throw new JsonException("Empty fragment range.")).Validate();
        }
        catch (FileNotFoundException) { return RecordingRange.Read(directory); }
    }

    public static async Task<TranscriptVersion?> FullSourceAsync(string directory, CancellationToken cancellationToken = default)
    {
        var versions = await TranscriptVersions.ReadAsync(directory, cancellationToken).ConfigureAwait(false);
        return versions.FirstOrDefault(version => version.IsFullSource);
    }

    public static async Task<(FragmentPlan Plan, bool Untimed)> PlanAsync(string directory, RecordingRange range,
        CancellationToken token = default)
    {
        var full = await FullSourceAsync(directory, token).ConfigureAwait(false);
        if (full is null) return (FragmentPlan.CreateFull, false);
        var document = await ReadSourceAsync(full.Directory, token).ConfigureAwait(false);
        var untimed = range != RecordingRange.Full && HasUntimedSpeech(document.Segments);
        return (untimed || CutsSpeech(range, document.Segments) ? FragmentPlan.Recognize : FragmentPlan.Reuse, untimed);
    }

    public static async Task<TranscriptDocument> ReadSourceAsync(string directory, CancellationToken token)
    {
        using var stream = File.OpenRead(Path.Combine(directory, "transcript.json"));
        var source = await JsonSerializer.DeserializeAsync<TranscriptDocument>(stream, cancellationToken: token).ConfigureAwait(false);
        if (source?.Segments is null || source.Segments.Any(segment => segment?.Text is null))
            throw new InvalidDataException(Localization.Localized.T("The full transcript is incomplete.", "Данные полной расшифровки неполны."));
        return source;
    }

    public static bool HasUntimedSpeech(IReadOnlyList<TranscriptSegment> segments) =>
        segments.Any(segment => !string.IsNullOrWhiteSpace(segment.Text) && (segment.StartMs < 0 || segment.EndMs <= segment.StartMs));

    public static bool CutsSpeech(RecordingRange range, IReadOnlyList<TranscriptSegment> segments) =>
        segments.Any(segment => !string.IsNullOrWhiteSpace(segment.Text)
            && (segment.StartMs < range.StartMs && range.StartMs < segment.EndMs
                || range.EndMs is long end && segment.StartMs < end && end < segment.EndMs));

    public static TranscriptDocument FromFull(TranscriptDocument full, TranscriptionRequest request) =>
        full with
        {
            Request = request,
            CreatedAt = DateTimeOffset.UtcNow,
            Segments = full.Segments.Where(segment =>
                !string.IsNullOrWhiteSpace(segment.Text) && segment.StartMs >= (request.Range?.StartMs ?? 0)
                && (request.Range?.EndMs is not long end || segment.EndMs <= end && segment.StartMs < end)).ToArray()
        };
}
