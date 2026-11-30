using NAudio.Wave;
using Verbemo.App;
using Verbemo.Core.Processing;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class RangedSessionAudioTests
{
    [Fact]
    public void Each_track_uses_the_same_meeting_clock_and_original_samples_survive_reset()
    {
        var temporary = Directory.CreateTempSubdirectory("verbemo-markers-test-");
        try
        {
            var mic = Track("mic.wav");
            var system = Track("system.wav");
            var original = new SessionAudio(temporary.FullName, "Meeting", mic, system, null, 100, 600);
            string clippedMic;
            using (var selected = RangedSessionAudio.Prepare(original, new(400, 800), default))
            {
                clippedMic = selected.Audio.Microphone!;
                Assert.Equal(0, selected.Audio.MicrophoneOffsetMs);
                Assert.Equal(200, selected.Audio.SystemOffsetMs);
                AssertTrack(clippedMic, firstSample: 300, frames: 400);
                AssertTrack(selected.Audio.System!, firstSample: 0, frames: 200);
            }
            Assert.False(File.Exists(clippedMic));
            using (var first = RangedSessionAudio.Prepare(original, new(200, 500), default))
                Assert.Null(first.Audio.System);
            using var full = RangedSessionAudio.Prepare(original, RecordingRange.Full, default);
            Assert.Same(original, full.Audio);
            AssertTrack(mic, 0, 1000);
            AssertTrack(system, 0, 1000);
            Assert.Throws<ProcessingFailure>(() => RangedSessionAudio.Prepare(original, new(1800, 2000), default));
        }
        finally { temporary.Delete(recursive: true); }

        string Track(string name)
        {
            var path = Path.Combine(temporary.FullName, name);
            using var writer = new WaveFileWriter(path, new WaveFormat(1000, 16, 1));
            using var buffer = new MemoryStream();
            using var binary = new BinaryWriter(buffer);
            for (short sample = 0; sample < 1000; sample++) binary.Write(sample);
            writer.Write(buffer.ToArray(), 0, (int)buffer.Length);
            return path;
        }
    }

    private static void AssertTrack(string path, int firstSample, int frames)
    {
        using var reader = new AudioFileReader(path);
        Assert.Equal(frames, reader.Length / reader.WaveFormat.BlockAlign);
        var samples = new float[frames];
        Assert.Equal(frames, ((ISampleProvider)reader).Read(samples.AsSpan()));
        Assert.Equal(firstSample, (int)Math.Round(samples[0] * 32768));
        Assert.Equal(firstSample + frames - 1, (int)Math.Round(samples[^1] * 32768));
    }
}
