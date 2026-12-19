using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class MeetingPlayer : Border, IDisposable
{
    private readonly Button play;
    private readonly Slider position;
    private readonly RecordingWaveform waveform;
    private readonly Button trim;
    private readonly TextBlock saved = Ui.Status();
    private readonly TextBlock axisEnd = Ui.Status();
    private readonly Button stop;
    private readonly TextBlock time = Ui.Status("00:00 / 00:00");
    private readonly TextBlock error = Ui.Status("", Ui.Caution);
    internal RecordingRangeEditor RangeEditor { get; }
    private readonly List<MediaPlayer> players = [];
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(40) };
    private ClockGroup? clock;
    private string? directory;
    private (string Directory, DateTimeOffset? CreatedAt, bool Pending, TranscriptionRequest? Request)? rangeSource;
    private bool playing;
    private bool refreshing;
    private CancellationTokenSource? loading;
    private int sourceGeneration;
    private long? clockEndMs;
    private RecordingRange playbackRange = RecordingRange.Full;
    private readonly ComboBox speed;
    private readonly Slider volume;
    private double playbackSpeed = 1;
    private double playbackVolume = .5;
    private (double Seconds, bool Start)? pendingSeek;

    public MeetingPlayer()
    {
        CornerRadius = new CornerRadius(8);
        Padding = new Thickness(10);
        Margin = new Thickness(0, 0, 0, 12);
        SetResourceReference(BackgroundProperty, "JournalInset");
        RangeEditor = new RecordingRangeEditor();
        waveform = new RecordingWaveform(RangeEditor);
        position = waveform.Position;
        var body = new WrapPanel();
        play = JournalStyle.IconButton("\uE768", T("Play", "Слушать"), Toggle);
        stop = JournalStyle.IconButton("\uE71A", T("Stop and return to start", "Остановить и вернуться к началу"), () => Seek(StartSeconds, false));
        trim = JournalStyle.IconButton("\uE8C6", T("Trim recording", "Обрезать запись"), () =>
        {
            Pause();
            RangeEditor.Begin();
            Seek(StartSeconds, false);
        });
        play.IsEnabled = stop.IsEnabled = trim.IsEnabled = false;
        Visibility = Visibility.Collapsed;
        body.Children.Add(play);
        body.Children.Add(stop);
        body.Children.Add(trim);
        time.Margin = new Thickness(10, 0, 6, 0);
        body.Children.Add(time);
        speed = new ComboBox { Width = 80, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        foreach (var rate in new[] { 0.75, 1, 1.25, 1.5, 2 }) speed.Items.Add(new ComboBoxItem { Content = rate.ToString("0.##") + "×", Tag = rate });
        speed.SelectedIndex = 1;
        System.Windows.Automation.AutomationProperties.SetName(speed, T("Playback speed", "Скорость воспроизведения"));
        speed.SelectionChanged += (_, _) =>
        {
            if (speed.SelectedItem is not ComboBoxItem { Tag: double rate }) return;
            playbackSpeed = rate;
            if (clock?.CurrentTime.HasValue == true) clock.Controller!.SpeedRatio = rate;
        };

        volume = new Slider { Minimum = 0, Maximum = 1, Value = .5, Width = 56, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        System.Windows.Automation.AutomationProperties.SetName(volume, T("Playback volume", "Громкость воспроизведения"));
        volume.ValueChanged += (_, _) => { playbackVolume = volume.Value; foreach (var player in players) player.Volume = playbackVolume; };
        body.Children.Add(volume);
        body.Children.Add(speed);
        position.ValueChanged += (_, _) => { if (!refreshing) Seek(position.Value, playing); };
        var content = new StackPanel();
        content.Children.Add(waveform);
        var axis = new DockPanel { Margin = new Thickness(8, 0, 8, 5) };
        var zero = Ui.Status("0:00");
        DockPanel.SetDock(zero, Dock.Left);
        axis.Children.Add(zero);
        axisEnd.HorizontalAlignment = HorizontalAlignment.Right;
        axis.Children.Add(axisEnd);
        content.Children.Add(axis);
        content.Children.Add(body);
        RangeEditor.Changed += OnRangeChanged;
        RangeEditor.Closed += () =>
        {
            Seek(StartSeconds, false);
            if (IsVisible) trim.Focus();
        };
        content.Children.Add(RangeEditor);
        content.Children.Add(saved);
        content.Children.Add(error);
        Child = content;
        timer.Tick += (_, _) => Refresh();
        Unloaded += (_, _) => Pause();
    }

    internal static IReadOnlyList<(string Path, double Offset)> Tracks(string directory)
    {
        var paths = RecordingsWindow.AudioFiles(directory);
        var archive = paths.FirstOrDefault(path => Path.GetFileName(path) == "audio.m4a");
        if (archive is not null) return [(archive, 0)];
        var raw = paths.Where(path => Path.GetFileName(path) is "mic.wav" or "system.wav").ToArray();
        if (raw.Length == 0) return paths.Take(1).Select(path => (path, 0d)).ToArray();
        var offsets = new Dictionary<string, double>();
        var metadata = Path.Combine(directory, "meta.json");
        if (File.Exists(metadata))
        {
            using var json = JsonDocument.Parse(File.ReadAllText(metadata));
            if (json.RootElement.TryGetProperty("start_offset_ms", out var values))
                foreach (var key in new[] { "mic", "system" })
                    if (values.ValueKind == JsonValueKind.Object && values.TryGetProperty(key, out var value) && value.TryGetDouble(out var ms) && double.IsFinite(ms))
                        offsets[key] = Math.Max(0, ms / 1000);
        }
        return raw.Select(path => (path, offsets.GetValueOrDefault(Path.GetFileNameWithoutExtension(path)))).ToArray();
    }

    public void Load(string? value)
    {
        if (directory == value) return;
        DisposeMedia();
        directory = value;
        rangeSource = null;
        error.Text = "";
        Refresh();
        Visibility = Visibility.Collapsed;
        RangeEditor.SetDuration(null);
        RangeEditor.Accept(RecordingRange.Full);
        RangeEditor.SetSegments([]);
        if (value is null) return;
        try
        {
            var tracks = Tracks(value);
            loading = new CancellationTokenSource();
            var token = loading.Token;
            RangeEditor.Accept(RecordingFragments.ReadMarkers(value));
            if (tracks.Count == 0) return;
            _ = LoadWaveformAsync(tracks, token);
            var timeline = new ParallelTimeline { Duration = Duration.Forever };
            foreach (var track in tracks)
                timeline.Children.Add(new MediaTimeline(new Uri(track.Path)) { BeginTime = TimeSpan.FromSeconds(track.Offset) });
            clock = MakeClock(timeline);
            for (var index = 0; index < tracks.Count; index++)
            {
                var player = new MediaPlayer { Volume = playbackVolume };
                var offset = tracks[index].Offset;
                player.MediaOpened += (_, _) =>
                {
                    if (!players.Contains(player)) return;
                    if (player.NaturalDuration.HasTimeSpan) position.Maximum = Math.Max(position.Maximum, offset + player.NaturalDuration.TimeSpan.TotalSeconds);
                    if (players.All(track => track.NaturalDuration.HasTimeSpan) && position.Maximum > 0)
                    {
                        RangeEditor.SetDuration((long)Math.Round(position.Maximum * 1000));
                        trim.IsEnabled = true;
                        if (!playing && pendingSeek is null && (clock?.CurrentTime?.TotalSeconds ?? 0) < StartSeconds)
                            Seek(StartSeconds, false);
                    }
                    if (players.All(track => track.NaturalDuration.HasTimeSpan) && pendingSeek is { } request)
                    {
                        pendingSeek = null;
                        Seek(request.Seconds, request.Start);
                    }
                };
                player.MediaFailed += (_, args) => { if (!players.Contains(player)) return; Pause(); error.Text = T("Cannot play audio: ", "Не удалось воспроизвести звук: ") + args.ErrorException.Message; };
                players.Add(player);
                player.Clock = (MediaClock)clock.Children[index];
            }
            play.IsEnabled = stop.IsEnabled = position.IsEnabled = tracks.Count > 0;
            Visibility = tracks.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException or InvalidDataException)
        {
            DisposeMedia();
            error.Text = exception.Message;
            Visibility = Visibility.Visible;
        }
    }

    internal void ShowRange(TranscriptVersion? version)
    {
        if (directory is null || loading is null || players.Count == 0) return;
        var source = (version?.Directory ?? directory, version?.CreatedAt, version is { State: not ProcessingStep.Done }, version?.Request);
        if (rangeSource == source) return;
        rangeSource = source;
        _ = LoadSegmentsAsync(directory, ++sourceGeneration, loading.Token);
    }

    private async Task LoadSegmentsAsync(string meeting, int generation, CancellationToken token)
    {
        try
        {
            var segments = await Task.Run(async () =>
            {
                var full = await RecordingFragments.FullSourceAsync(meeting, token);
                if (full is null) return Array.Empty<TranscriptSegment>();
                using var stream = File.OpenRead(Path.Combine(full.Directory, "transcript.json"));
                var document = await JsonSerializer.DeserializeAsync<TranscriptDocument>(stream, cancellationToken: token);
                return document?.Segments?.Where(s => !string.IsNullOrWhiteSpace(s.Text)).ToArray() ?? [];
            }, token).ConfigureAwait(false);
            await Dispatcher.InvokeAsync(() =>
            {
                if (!token.IsCancellationRequested && sourceGeneration == generation) RangeEditor.SetSegments(segments);
            });
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            await Dispatcher.InvokeAsync(() =>
            {
                if (token.IsCancellationRequested || sourceGeneration != generation) return;
                RangeEditor.SetSegments([]);
                error.Text = T("Cannot read utterance boundaries: ", "Не удалось прочитать границы реплик: ") + ex.Message;
            });
        }
    }

    private async Task LoadWaveformAsync(IReadOnlyList<(string Path, double Offset)> tracks, CancellationToken token)
    {
        try
        {
            var data = await Task.Run(() => RecordingWaveform.ReadPeaks(tracks, token), token).ConfigureAwait(false);
            await Dispatcher.InvokeAsync(() =>
            {
                if (!token.IsCancellationRequested) waveform.SetPeaks(data);
            });
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or
            ArgumentException or NotSupportedException or FormatException or System.Runtime.InteropServices.COMException or NAudio.MmException)
        {
            await Dispatcher.InvokeAsync(() =>
            {
                if (!token.IsCancellationRequested) error.Text = T("Waveform unavailable: ", "Не удалось построить волну: ") + ex.Message;
            });
        }
    }

    private double StartSeconds => Math.Min(position.Maximum, playbackRange.StartMs / 1000d);
    private double EndSeconds => Math.Clamp(playbackRange.EndMs / 1000d ?? position.Maximum, StartSeconds, position.Maximum);

    private void OnRangeChanged()
    {
        var before = playbackRange;
        playbackRange = RangeEditor.PlaybackRange;
        trim.Visibility = RangeEditor.Editing ? Visibility.Collapsed : Visibility.Visible;
        saved.Visibility = !RangeEditor.Editing && playbackRange != RecordingRange.Full ? Visibility.Visible : Visibility.Collapsed;
        saved.Text = T("Transcription fragment: ", "Фрагмент для расшифровки: ") + RecordingRangeEditor.Format(playbackRange.StartMs)
            + " – " + RecordingRangeEditor.Format(playbackRange.EndMs ?? (long)Math.Round(position.Maximum * 1000));
        if (before == playbackRange || pendingSeek is not null || position.Maximum <= 0) return;
        if (RangeEditor.Editing)
        {
            Seek(StartSeconds, false);
            return;
        }
        var value = clock?.CurrentTime?.TotalSeconds ?? position.Value;
        if (playing || value < StartSeconds || value > EndSeconds)
            Seek(Math.Clamp(value, StartSeconds, EndSeconds), playing && value < EndSeconds);
    }

    private void Toggle()
    {
        if (playing) Pause();
        else Seek(position.Value >= EndSeconds ? StartSeconds : position.Value, true);
    }

    // Limit the native clock itself. A dispatcher tick may arrive late under UI load.
    private ClockGroup MakeClock(ParallelTimeline timeline)
    {
        var group = (ClockGroup)timeline.CreateClock(true);
        group.CurrentTimeInvalidated += (_, _) =>
        {
            if (group != clock) return;
            // WPF's interactive speed adjustment needs a resolved begin time. A new
            // media clock may still be waiting for its decoder on the first seek.
            if (group.CurrentTime.HasValue && group.Controller!.SpeedRatio != playbackSpeed)
                group.Controller.SpeedRatio = playbackSpeed;
            if (!playing) Refresh();
        };
        group.Completed += (_, _) => { if (group == clock && playing) Pause(); };
        group.Controller!.Pause();
        return group;
    }

    private void LimitClock()
    {
        long end = playbackRange.EndMs ?? (long)Math.Round(position.Maximum * 1000);
        if (clock is null || clockEndMs == end) return;
        var timeline = (ParallelTimeline)clock.Timeline.Clone();
        clockEndMs = end;
        timeline.Duration = new Duration(TimeSpan.FromMilliseconds(end));
        clock.Controller!.Stop();
        clock = MakeClock(timeline);
        for (int i = 0; i < players.Count; i++) players[i].Clock = (MediaClock)clock.Children[i];
    }

    internal System.Text.Json.Nodes.JsonObject McpState(string root, string id)
    {
        if (directory == null || clock == null || Verbemo.Core.MCP.McpContract.MeetingId(root, System.IO.Path.GetFileName(directory)) != id)
            throw new Verbemo.Core.MCP.McpFailure("artifact_not_ready");
        return new() { ["position_ms"] = Math.Round(position.Value * 1000), ["duration_ms"] = Math.Round(position.Maximum * 1000),
            ["playing"] = playing, ["speed"] = playbackSpeed, ["volume"] = playbackVolume };
    }

    internal void Control(string root, string id, Verbemo.Core.MCP.McpArguments args)
    {
        var invalid = new Verbemo.Core.MCP.McpFailure("invalid_params");
        if (directory == null || clock == null || Verbemo.Core.MCP.McpContract.MeetingId(root, System.IO.Path.GetFileName(directory)) != id)
            throw new Verbemo.Core.MCP.McpFailure("artifact_not_ready");
        switch (args.String("operation"))
        {
            case "play": if (!playing) Toggle(); break;
            case "pause": Pause(); break;
            case "stop": Seek(StartSeconds, false); break;
            case "seek" or "play_from":
                var seconds = (args.Integer("start_ms", null, 0, int.MaxValue) ?? throw invalid) / 1000d;
                if (seconds > position.Maximum) throw invalid;
                Seek(seconds, args.String("operation") == "play_from" || playing);
                break;
            case "speed":
                if (!double.TryParse(args.String("value"), System.Globalization.CultureInfo.InvariantCulture, out var rate)) throw invalid;
                speed.SelectedItem = speed.Items.Cast<ComboBoxItem>().FirstOrDefault(i => (double)i.Tag == rate) ?? throw invalid;
                break;
            case "volume":
                if (!double.TryParse(args.String("value"), System.Globalization.CultureInfo.InvariantCulture, out var level)
                    || !double.IsFinite(level) || level is < 0 or > 1) throw invalid;
                volume.Value = level;
                break;
            default: throw invalid;
        }
    }

    public void Seek(double seconds, bool start = true)
    {
        if (clock is null || players.Count == 0) return;
        seconds = Math.Max(0, double.IsFinite(seconds) ? seconds : 0);
        if (position.Maximum <= 0 || players.Any(player => !player.NaturalDuration.HasTimeSpan))
        {
            pendingSeek = (seconds, start);
            return;
        }
        seconds = Math.Clamp(seconds, StartSeconds, EndSeconds);
        if (start || clockEndMs is long previousEnd && seconds * 1000 > previousEnd) LimitClock();
        var controller = clock.Controller!;
        if (clock.CurrentState == ClockState.Stopped) controller.Begin();
        controller.Seek(TimeSpan.FromSeconds(seconds), TimeSeekOrigin.BeginTime);
        if (start && seconds < EndSeconds) { controller.Resume(); playing = true; timer.Start(); }
        else { controller.Pause(); playing = false; timer.Stop(); }
        Refresh();
    }

    private void Pause()
    {
        if (pendingSeek is { } request) pendingSeek = (request.Seconds, false);
        playing = false;
        clock?.Controller?.Pause();
        timer.Stop();
        Refresh();
    }

    private void Refresh()
    {
        var elapsed = Math.Clamp(clock?.CurrentTime?.TotalSeconds ?? 0, StartSeconds, EndSeconds);
        refreshing = true;
        position.Value = elapsed;
        refreshing = false;
        time.Text = Format(elapsed) + " / " + Format(position.Maximum);
        axisEnd.Text = Format(position.Maximum);
        ((TextBlock)play.Content).Text = playing ? "\uE769" : "\uE768";
        var label = playing ? T("Pause", "Приостановить") : T("Play", "Слушать");
        System.Windows.Automation.AutomationProperties.SetName(play, label);
        play.ToolTip = label;
    }
    private static string Format(double seconds) => TimeSpan.FromSeconds(Math.Max(0, seconds)).ToString(seconds >= 3600 ? @"hh\:mm\:ss" : @"mm\:ss");
    private void DisposeMedia()
    {
        loading?.Cancel(); loading?.Dispose(); loading = null;
        sourceGeneration++;
        waveform.SetPeaks([]);
        clockEndMs = null;
        timer.Stop(); playing = false; pendingSeek = null;
        clock?.Controller?.Stop(); clock = null;
        foreach (var player in players) { player.Clock = null; player.Close(); }
        players.Clear();
        refreshing = true; position.Maximum = 0; position.Value = 0; refreshing = false;
        play.IsEnabled = stop.IsEnabled = trim.IsEnabled = position.IsEnabled = false;
    }
    public void Dispose() { DisposeMedia(); directory = null; }
}
