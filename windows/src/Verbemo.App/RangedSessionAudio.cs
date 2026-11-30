using System.IO;
using NAudio.Wave;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

/// <summary>Owns only the temporary engine inputs. The meeting directory still owns provider retries and the originals.</summary>
internal sealed class RangedSessionAudio : IDisposable
{
    private const string ScratchDirectory = ".transcription-range-audio";
    private readonly DirectoryInfo? temporary;
    public SessionAudio Audio { get; }

    private RangedSessionAudio(SessionAudio audio, DirectoryInfo? temporary) => (Audio, this.temporary) = (audio, temporary);

    public static RangedSessionAudio Prepare(SessionAudio source, RecordingRange range, CancellationToken token)
    {
        range.Validate();
        if (range == RecordingRange.Full) return new(source, null);
        var temporary = Directory.CreateDirectory(Path.Combine(source.Directory, ScratchDirectory));
        try
        {
            var mic = Clip(source.Microphone, source.MicrophoneOffsetMs, "mic.wav");
            var system = Clip(source.System, source.SystemOffsetMs, "system.wav");
            var single = Clip(source.Single, 0, "source.wav");
            var audio = source with
            {
                Microphone = mic, System = system, Single = single,
                MicrophoneOffsetMs = (int)Math.Max(0, source.MicrophoneOffsetMs - range.StartMs),
                SystemOffsetMs = (int)Math.Max(0, source.SystemOffsetMs - range.StartMs),
            };
            if (!audio.HasAudio) throw new ProcessingFailure(FailureKind.Recording,
                T("The selected range contains no audio.", "В выбранном фрагменте нет звука."));
            return new(audio, temporary);
        }
        catch
        {
            Clear(temporary);
            throw;
        }

        string? Clip(string? path, int offsetMs, string name)
        {
            if (path is null || range.EndMs <= offsetMs) return null;
            using var reader = new AudioFileReader(path);
            var format = reader.WaveFormat;
            // Round upward to the first sample at or after each marker. Keep channel frames together.
            long At(long ms) => (Math.Max(0, ms - offsetMs) * format.SampleRate + 999) / 1000 * format.BlockAlign;
            var first = At(range.StartMs);
            if (first >= reader.Length) return null;
            var last = range.EndMs is { } end ? Math.Min(reader.Length, At(end)) : reader.Length;
            if (first >= last) return null;
            var destination = Path.Combine(temporary.FullName, name);
            var buffer = new byte[4096 * format.BlockAlign];
            // Decoders for compressed imports may seek only to approximate frames. Discard decoded
            // samples up to the marker, so earlier speech cannot reach the engine.
            if (Path.GetExtension(path).Equals(".wav", StringComparison.OrdinalIgnoreCase)) reader.Position = first;
            else if (Copy(first, null) < first) return null;
            using var writer = new WaveFileWriter(destination, format);
            return Copy(last - first, writer) == 0 ? null : destination;

            long Copy(long count, WaveFileWriter? output)
            {
                long copied = 0;
                while (copied < count)
                {
                    token.ThrowIfCancellationRequested();
                    var read = reader.Read(buffer, 0, (int)Math.Min(count - copied, buffer.Length));
                    if (read == 0) break;
                    output?.Write(buffer, 0, read);
                    copied += read;
                }
                return copied;
            }
        }
    }

    // A crashed job leaves at most one set of clips in its own meeting. Remove only our files
    // while the coordinator owns this meeting and before attempting to open another source.
    public static void Recover(string meeting) => Clear(new DirectoryInfo(Path.Combine(meeting, ScratchDirectory)));

    private static void Clear(DirectoryInfo directory)
    {
        if (!directory.Exists) return;
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new IOException(T("The range processing folder is a link.", "Папка обработки фрагмента является ссылкой."));
        foreach (var name in new[] { "mic.wav", "system.wav", "source.wav" })
            File.Delete(Path.Combine(directory.FullName, name));
        directory.Delete();
    }

    public void Dispose()
    {
        if (temporary is not null) Clear(temporary);
    }
}
