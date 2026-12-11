using Verbemo.App;
using Verbemo.Core.Processing;
using System.Text.Json;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class MeetingPlayerTests
{
    [Fact]
    public void Version_changes_preserve_meeting_markers_and_editor_drafts() => WithPlayer((player, root) =>
    {
        var meeting = Path.Combine(root, "first");
        var saved = new RecordingRange(100, 800);
        File.WriteAllText(Path.Combine(meeting, RecordingFragments.MarkersFile), JsonSerializer.Serialize(saved));
        player.Load(meeting);
        var editor = player.RangeEditor;
        Assert.Equal(saved, editor.PlaybackRange);
        var other = new TranscriptVersion(meeting, "parakeet", DateTimeOffset.UtcNow, ProcessingStep.Done)
            { Request = new("parakeet", new(250, 520)) };
        player.ShowRange(other);
        editor.SetDuration(1000);
        editor.Begin();
        editor.MoveHandle(true, 300);
        player.ShowRange(other with { CreatedAt = other.CreatedAt.AddMinutes(1) });
        Assert.Equal(new RecordingRange(300, 800), editor.PlaybackRange);
        Assert.True(editor.Editing);
        player.Load(Path.Combine(root, "second"));
        Assert.Equal(RecordingRange.Full, editor.PlaybackRange);
        Assert.False(editor.Editing);
    });

    [Fact]
    public void Volume_and_speed_survive_switching_meetings() => WithPlayer((player, root) =>
    {
        player.Load(Path.Combine(root, "first"));
        var controls = ((StackPanel)player.Child).Children.OfType<WrapPanel>().Single().Children;
        controls.OfType<Slider>().Single(slider => System.Windows.Automation.AutomationProperties.GetName(slider)
            == Verbemo.Core.Localization.Localized.T("Playback volume", "Громкость воспроизведения")).Value = 0;
        controls.OfType<ComboBox>().Single().SelectedIndex = 4;
        player.Load(Path.Combine(root, "second"));
        Until(() =>
        {
            var clock = RecordingActionsTests.Field<ClockGroup>(player, "clock");
            return clock.IsPaused && clock.Controller!.SpeedRatio == 2;
        }, player);
        Assert.All(RecordingActionsTests.Field<List<MediaPlayer>>(player, "players"), track => Assert.Equal(0, track.Volume));
        Assert.Equal(2, RecordingActionsTests.Field<ClockGroup>(player, "clock").Controller!.SpeedRatio);
    });

    [AudioPlaybackFact]
    public void Native_seek_waits_for_loading_and_stays_paused_after_unload() => WithPlayer((player, root) =>
    {
        player.Load(Path.Combine(root, "first"));
        Until(() => RecordingActionsTests.Field<List<MediaPlayer>>(player, "players").All(track => track.NaturalDuration.HasTimeSpan)
            && RecordingActionsTests.Field<ClockGroup>(player, "clock").IsPaused, player);
        player.Load(Path.Combine(root, "second"));
        player.Seek(.25);
        player.RaiseEvent(new System.Windows.RoutedEventArgs(System.Windows.FrameworkElement.UnloadedEvent));
        Until(() => Math.Abs(RecordingActionsTests.Field<Slider>(player, "position").Value - .25) < .01, player);
        Assert.True(RecordingActionsTests.Field<ClockGroup>(player, "clock").IsPaused);
        Assert.InRange(RecordingActionsTests.Field<ClockGroup>(player, "clock").CurrentTime!.Value.TotalSeconds, .24, .26);
        Assert.InRange(RecordingActionsTests.Field<Slider>(player, "position").Value, .24, .26);
    });

    [AudioPlaybackFact]
    public void Draft_and_applied_ranges_bound_native_playback_and_stop_resets_to_start() => WithPlayer((player, root) =>
    {
        player.Load(Path.Combine(root, "first"));
        var editor = player.RangeEditor;
        Until(() => RecordingActionsTests.Field<Button>(player, "trim").IsEnabled, player);
        editor.Begin();
        editor.MoveHandle(true, 200);
        editor.MoveHandle(false, 600);
        player.Seek(.8, false);
        var position = RecordingActionsTests.Field<Slider>(player, "position");
        Until(() => Math.Abs(position.Value - .6) < .02, player);
        editor.Accept(new RecordingRange(200, 600));
        var stop = RecordingActionsTests.Field<Button>(player, "stop");
        stop.RaiseEvent(new System.Windows.RoutedEventArgs(Button.ClickEvent));
        Until(() => Math.Abs(position.Value - .2) < .02 && RecordingActionsTests.Field<ClockGroup>(player, "clock").IsPaused, player);
        var play = RecordingActionsTests.Field<Button>(player, "play");
        play.RaiseEvent(new System.Windows.RoutedEventArgs(Button.ClickEvent));
        Until(() => position.Value > .27, player);
        var clock = RecordingActionsTests.Field<ClockGroup>(player, "clock");
        Assert.Equal(TimeSpan.FromMilliseconds(600), clock.Timeline.Duration.TimeSpan);
        play.RaiseEvent(new System.Windows.RoutedEventArgs(Button.ClickEvent));
        var paused = position.Value;
        play.RaiseEvent(new System.Windows.RoutedEventArgs(Button.ClickEvent));
        Assert.True(position.Value >= paused - .01);
        Until(() => clock.IsPaused && Math.Abs(position.Value - .6) < .02, player);
        play.RaiseEvent(new System.Windows.RoutedEventArgs(Button.ClickEvent));
        Until(() => !clock.IsPaused && position.Value > .21 && position.Value < .6, player);
        Until(() => clock.IsPaused && Math.Abs(position.Value - .6) < .02, player);
    });

    [Fact]
    public void Waveform_peaks_follow_the_recorded_signal_and_track_offset()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid() + ".wav");
        try
        {
            using (var writer = new NAudio.Wave.WaveFileWriter(path, new NAudio.Wave.WaveFormat(8000, 16, 1)))
            {
                for (int i = 0; i < 8000; i++) writer.WriteSample(i < 4000 ? .75f : 0);
            }
            var peaks = RecordingWaveform.ReadPeaks([(path, 1)], default);
            Assert.All(peaks.Take(800), p => Assert.Equal(0f, p));
            Assert.InRange(peaks[950], .74f, .76f);
            Assert.All(peaks.Skip(1201), p => Assert.Equal(0f, p));
        }
        finally { File.Delete(path); }
    }

    public sealed class AudioPlaybackFactAttribute : FactAttribute
    {
        public AudioPlaybackFactAttribute()
        {
            if (NAudio.Wave.WaveOut.DeviceCount == 0)
                Skip = "Requires a Windows playback device; run this native-media check on a Windows desktop before release.";
        }
    }

    private static void WithPlayer(Action<MeetingPlayer, string> test) => ApplicationWindowTests.OnSta(() =>
    {
        var root = Path.Combine(Path.GetTempPath(), "verbemo-journal-player", Guid.NewGuid().ToString("N"));
        try
        {
            foreach (var name in new[] { "first", "second" })
            {
                var directory = Path.Combine(root, name);
                Directory.CreateDirectory(directory);
                using var wav = new NAudio.Wave.WaveFileWriter(Path.Combine(directory, "mic.wav"), new NAudio.Wave.WaveFormat(16000, 16, 1));
                wav.Write(new byte[32000], 0, 32000);
            }
            using var player = new MeetingPlayer();
            var window = new System.Windows.Window { Content = player, Width = 400, Height = 150 };
            window.Show();
            try { test(player, root); }
            finally { window.Close(); }
        }
        finally
        {
            // The waveform worker closes its decoder off the UI thread after cancellation.
            ApplicationWindowTests.Until(() =>
            {
                if (!Directory.Exists(root)) return true;
                try { Directory.Delete(root, true); return true; }
                catch (IOException) { return false; }
            });
        }
    });

    private static void Until(Func<bool> condition, MeetingPlayer player)
    {
        var frame = new DispatcherFrame();
        var elapsed = System.Diagnostics.Stopwatch.StartNew();
        var tick = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(20) };
        tick.Tick += (_, _) => { if (condition() || elapsed.Elapsed > TimeSpan.FromSeconds(5)) { tick.Stop(); frame.Continue = false; } };
        tick.Start();
        Dispatcher.PushFrame(frame);
        Assert.True(condition(), "Timed out waiting for the native media clock. "
            + RecordingActionsTests.Field<TextBlock>(player, "error").Text
            + "; audio-devices=" + NAudio.Wave.WaveOut.DeviceCount
            + "; position=" + RecordingActionsTests.Field<Slider>(player, "position").Value
            + "; maximum=" + RecordingActionsTests.Field<Slider>(player, "position").Maximum
            + "; native=" + RecordingActionsTests.Field<ClockGroup>(player, "clock").CurrentTime
            + "; range=" + player.RangeEditor.PlaybackRange
            + "; paused=" + RecordingActionsTests.Field<ClockGroup>(player, "clock").IsPaused
            + "; durations=" + string.Join(",", RecordingActionsTests.Field<List<MediaPlayer>>(player, "players").Select(track => track.NaturalDuration)));
    }

    [Fact]
    public void Archive_replaces_raw_tracks_and_raw_offsets_stay_on_the_meeting_timeline()
    {
        var root = Path.Combine(Path.GetTempPath(), "verbemo-journal-player", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            File.WriteAllText(Path.Combine(root, "mic.wav"), "fixture");
            File.WriteAllText(Path.Combine(root, "system.wav"), "fixture");
            File.WriteAllText(Path.Combine(root, "meta.json"), "{\"start_offset_ms\":{\"mic\":250,\"system\":700}}");
            var tracks = MeetingPlayer.Tracks(root);
            Assert.Equal(new[] { 0.25, 0.7 }, tracks.Select(track => track.Offset));
            File.WriteAllText(Path.Combine(root, "audio.m4a"), "fixture");
            var archive = Assert.Single(MeetingPlayer.Tracks(root));
            Assert.Equal("audio.m4a", Path.GetFileName(archive.Path));
            Assert.Equal(0, archive.Offset);
            Assert.Equal("fixture", File.ReadAllText(Path.Combine(root, "mic.wav")));
        }
        finally { Directory.Delete(root, true); }
    }
}
