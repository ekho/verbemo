using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using Verbemo.Core.Processing;

namespace Verbemo.App;

internal static class MeetingSummaryInstruction
{
    internal const string FileName = "summary-instruction.txt";

    public static string Read(string meetingDirectory)
    {
        try
        {
            // Autosave can replace this short file while a background summary is starting.
            using var stream = File.Open(Path.Combine(meetingDirectory, FileName), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            using var reader = new StreamReader(stream);
            return reader.ReadToEnd().Trim();
        }
        catch (FileNotFoundException) { }

        // Old installations stored instructions only on individual generations.
        // An explicitly empty settings file takes precedence over all of them.
        var pending = TranscriptionRequest.Read(meetingDirectory)?.SummaryInstruction;
        if (!string.IsNullOrWhiteSpace(pending)) return pending.Trim();
        var current = ReadLegacy(meetingDirectory)?.Request?.SummaryInstruction;
        if (!string.IsNullOrWhiteSpace(current)) return current.Trim();
        var history = Path.Combine(meetingDirectory, "transcripts");
        if (!Directory.Exists(history)) return "";
        return new DirectoryInfo(history).EnumerateDirectories()
            .Where(item => item.Name.Length == 64 && item.Name.All(Uri.IsHexDigit)
                && !item.Attributes.HasFlag(FileAttributes.ReparsePoint))
            .Select(item => ReadLegacy(item.FullName))
            .OfType<LegacyTranscript>()
            .Where(version => !string.IsNullOrWhiteSpace(version.Request?.SummaryInstruction))
            .OrderByDescending(version => version.CreatedAt)
            .Select(version => version.Request!.SummaryInstruction!.Trim()).FirstOrDefault() ?? "";
    }

    private sealed record LegacyTranscript([property: JsonPropertyName("created_at")] DateTimeOffset CreatedAt,
        [property: JsonPropertyName("transcription_request")] TranscriptionRequest? Request);

    private static LegacyTranscript? ReadLegacy(string directory)
    {
        try
        {
            using var stream = File.Open(Path.Combine(directory, "transcript.json"), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            return JsonSerializer.Deserialize<LegacyTranscript>(stream);
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException or JsonException)
        {
            return null;
        }
    }

    public static Task WriteAsync(string meetingDirectory, string instruction, CancellationToken token = default) =>
        AtomicFiles.WriteTextAsync(Path.Combine(meetingDirectory, FileName), instruction.Trim(), token);
}
