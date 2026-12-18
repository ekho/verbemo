using System.Security.Cryptography;
using System.Text.Json;

namespace Verbemo.Core.Processing;

public sealed record TranscriptVersion(string Directory, string Engine, DateTimeOffset CreatedAt, ProcessingStep State, bool IsCurrent = false)
{
    public string EngineName => EngineResolver.DisplayName(Engine);
    public TranscriptionRequest? Request { get; init; }
    public RecordingRange Range => Request?.Range ?? RecordingRange.Full;
    public bool IsFullSource => State == ProcessingStep.Done && Request?.FragmentId is null && Range == RecordingRange.Full;
}

/// <summary>Completed transcripts remain readable when another engine is requested.</summary>
public static class TranscriptVersions
{
    // A generation token survives loss of the journal and avoids hashing gigabytes of audio.
    public static void RecordBackfillRevision(string code, string directory)
    {
        if (code is not ("meeting.updated" or "audio.saved")) return;
        var path = Path.Combine(directory, "." + code + ".revision");
        var temp = path + "." + Guid.NewGuid();
        try
        {
            File.WriteAllBytes(temp, Guid.NewGuid().ToByteArray());
            File.Move(temp, path, true);
        }
        finally { File.Delete(temp); }
    }

    public static string? BackfillRevision(string code, string directory, string? artifacts = null)
    {
        if (code == "meeting.created") return "created";
        if (code == "speakers.ready")
        {
            var root = artifacts ?? directory;
            SortedDictionary<string, string> names = new(StringComparer.Ordinal);
            if (BackfillData(Path.Combine(root, "speakers.json")) is { } mapping)
            {
                using var speakers = JsonDocument.Parse(mapping);
                if (speakers.RootElement.TryGetProperty("names", out var entries) && entries.ValueKind == JsonValueKind.Object)
                    foreach (var entry in entries.EnumerateObject())
                        if (entry.Name.Length > 0 && entry.Value.ValueKind == JsonValueKind.String &&
                            entry.Value.GetString() is { } name && !string.IsNullOrWhiteSpace(name)) names[entry.Name] = name;
            }
            var data = BackfillData(Path.Combine(root, "transcript.json"));
            List<Dictionary<string, JsonElement>> assignments = [];
            if (data is not null)
            {
                using var document = JsonDocument.Parse(data);
                if (document.RootElement.TryGetProperty("segments", out var segments) && segments.ValueKind == JsonValueKind.Array)
                    foreach (var segment in segments.EnumerateArray())
                        assignments.Add(segment.EnumerateObject().Where(p => p.Name is "start_ms" or "end_ms" or "speaker")
                            .OrderBy(p => p.Name, StringComparer.Ordinal).ToDictionary(p => p.Name, p => p.Value.Clone()));
            }
            if (!assignments.Any(row => row.TryGetValue("speaker", out var value) && value.ValueKind == JsonValueKind.String &&
                value.GetString() is { } label && label is not ("" or "speaker" or SpeakerLabels.Me or SpeakerLabels.Them) &&
                !SpeakerLabels.IsUnknown(label))) assignments.Clear();
            if (names.Count == 0 && assignments.Count == 0) return null;
            var bytesToHash = JsonSerializer.SerializeToUtf8Bytes(new { labels = assignments, names });
            return Convert.ToHexString(SHA256.HashData(bytesToHash)).ToLowerInvariant();
        }
        var file = code switch
        {
            "meeting.updated" or "audio.saved" => Path.Combine(directory, "." + code + ".revision"),
            "summary.ready" => Path.Combine(artifacts ?? directory, "summary.md"),
            "transcript.ready" => Path.Combine(artifacts ?? directory, "transcript.json"),
            _ => null
        };
        if (file is null) return null;
        var bytes = BackfillData(file);
        if (bytes is null) return code == "audio.saved" ? "legacy-audio" : null;
        return Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    }

    private static byte[]? BackfillData(string file)
    {
        try
        {
            if ((File.GetAttributes(file) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0) return null;
            var bytes = File.ReadAllBytes(file);
            return bytes.Length == 0 ? null : bytes;
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    public const string RequestFile = "transcribe.requested";

    public static string ValidatedSessionRoot(string artifactDirectory)
    {
        var directory = new DirectoryInfo(Path.GetFullPath(artifactDirectory));
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new InvalidOperationException("A transcript version must remain inside its meeting.");
        if (File.Exists(Path.Combine(directory.FullName, "meta.json"))) return directory.FullName;
        var parent = directory.Parent;
        var root = parent?.Parent;
        if (parent?.Name != "transcripts" || root is null || !File.Exists(Path.Combine(root.FullName, "meta.json"))
            || (parent.Attributes & FileAttributes.ReparsePoint) != 0 || (root.Attributes & FileAttributes.ReparsePoint) != 0
            || directory.Name.Length != 64 || !directory.Name.All(Uri.IsHexDigit))
            throw new InvalidOperationException("This is not a saved transcript version.");
        return root.FullName;
    }

    public static Task ArchiveCurrentAsync(string directory, CancellationToken cancellationToken = default) =>
        ArchiveAsync(directory, directory, cancellationToken);

    public static async Task ArchiveAsync(string directory, string artifactDirectory, CancellationToken cancellationToken)
    {
        var path = Path.Combine(artifactDirectory, "transcript.json");
        if (!File.Exists(path)) return;
        var json = await File.ReadAllBytesAsync(path, cancellationToken).ConfigureAwait(false);
        var id = Convert.ToHexStringLower(SHA256.HashData(json));
        var root = Path.Combine(directory, "transcripts");
        var destination = Path.Combine(root, id);
        if (System.IO.Directory.Exists(destination)) return;
        var staging = Path.Combine(root, "." + Guid.NewGuid().ToString("N"));
        System.IO.Directory.CreateDirectory(staging);
        try
        {
            foreach (var name in new[] { "transcript.json", "transcript.md", "speakers.json", "summary.md", "summary.stale" })
            {
                var source = Path.Combine(artifactDirectory, name);
                if (File.Exists(source)) File.Copy(source, Path.Combine(staging, name));
            }
            cancellationToken.ThrowIfCancellationRequested();
            System.IO.Directory.Move(staging, destination);
        }
        finally
        {
            if (System.IO.Directory.Exists(staging)) System.IO.Directory.Delete(staging, recursive: true);
        }
    }

    public static async Task<IReadOnlyList<TranscriptVersion>> ReadAsync(string directory, CancellationToken cancellationToken = default)
    {
        var versions = new List<TranscriptVersion>();
        var root = Path.Combine(directory, "transcripts");
        if (System.IO.Directory.Exists(root))
            foreach (var archive in System.IO.Directory.EnumerateDirectories(root).Where(path => !Path.GetFileName(path).StartsWith('.')))
                await AddAsync(archive, false).ConfigureAwait(false);
        versions = versions.OrderBy(version => version.CreatedAt).ToList();
        await AddAsync(directory, true).ConfigureAwait(false);
        var requested = Path.Combine(directory, RequestFile);
        if (File.Exists(requested))
        {
            TranscriptionRequest? request;
            try { request = TranscriptionRequest.Read(directory); }
            catch (Exception exception) when (exception is JsonException or InvalidDataException) { return versions; }
            if (request is null) return versions;
            bool HasProblem(string suffix) => File.Exists(Path.Combine(directory, "transcribe." + suffix))
                || request.FragmentId is not null && File.Exists(Path.Combine(directory, "summary." + suffix));
            var state = HasProblem("failed") ? ProcessingStep.Failed : HasProblem("deferred") ? ProcessingStep.Deferred : ProcessingStep.Pending;
            versions.Add(new TranscriptVersion(directory, request.Engine, File.GetLastWriteTimeUtc(requested), state)
                { Request = request });
        }
        // Older Windows sessions could contain ranged ASR runs without any saved full
        // transcript. Once created, the first complete, untrimmed source is always v1.
        var firstFull = versions.Where(version => version.IsFullSource).MinBy(version => version.CreatedAt);
        if (firstFull is not null && versions[0] != firstFull)
        {
            versions.Remove(firstFull);
            versions.Insert(0, firstFull);
        }
        return versions;

        async Task AddAsync(string path, bool current)
        {
            var transcript = Path.Combine(path, "transcript.json");
            if (!File.Exists(transcript)) return;
            try
            {
                var document = JsonSerializer.Deserialize<TranscriptDocument>(await File.ReadAllTextAsync(transcript, cancellationToken).ConfigureAwait(false));
                if (document is null) return;
                var engine = document.Engine == "local" ? document.Model : document.Engine;
                // A crash after archiving but before replacing the current file must not show it twice.
                if (current)
                {
                    var id = Convert.ToHexStringLower(SHA256.HashData(await File.ReadAllBytesAsync(transcript, cancellationToken).ConfigureAwait(false)));
                    versions.RemoveAll(version => Path.GetFileName(version.Directory) == id);
                }
                versions.Add(new TranscriptVersion(path, engine, document.CreatedAt, ProcessingStep.Done, current)
                    { Request = document.Request });
            }
            catch (Exception exception) when (exception is JsonException or IOException or UnauthorizedAccessException)
            {
                // One broken historical file must not hide the remaining versions.
            }
        }
    }
}
