using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using NAudio.Wave;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

/// <summary>A seek slider drawn on the recording timeline. Handles share the same scale, including capture offsets.</summary>
internal sealed class RecordingWaveform : Grid
{
    private readonly WaveSlider wave = new();
    private readonly Canvas overlay = new();
    private readonly RangeHandle first;
    private readonly RangeHandle last;
    private readonly RecordingRangeEditor editor;
    internal Slider Position => wave;
    private const double Grip = 18;

    internal RecordingWaveform(RecordingRangeEditor editor)
    {
        this.editor = editor;
        Height = 62;
        Margin = new Thickness(0, 3, 0, 5);
        Children.Add(wave);
        Children.Add(overlay);
        first = AddHandle(true);
        last = AddHandle(false);
        SizeChanged += (_, _) => Update();
        editor.Changed += Update;
        AutomationProperties.SetName(wave, T("Meeting playback position", "Позиция воспроизведения встречи"));
    }

    private RangeHandle AddHandle(bool start)
    {
        var handle = new RangeHandle(value => editor.MoveHandle(start, (long)Math.Round(value * 1000)))
            { Width = Grip, Height = Height, Cursor = Cursors.SizeWE, Focusable = true };
        var name = start ? T("Fragment start", "Начало фрагмента") : T("Fragment end", "Конец фрагмента");
        AutomationProperties.SetName(handle, name);
        handle.ToolTip = name;
        // The entire grip accepts a drag, including the transparent area around its vertical line.
        var grip = new FrameworkElementFactory(typeof(Grid));
        grip.SetValue(Panel.BackgroundProperty, Brushes.Transparent);
        var line = new FrameworkElementFactory(typeof(Border));
        line.SetValue(WidthProperty, 4d);
        line.SetResourceReference(Border.BackgroundProperty, "JournalAccent");
        grip.AppendChild(line);
        var center = new FrameworkElementFactory(typeof(Border));
        center.SetValue(WidthProperty, 12d);
        center.SetValue(HeightProperty, 18d);
        center.SetValue(Border.CornerRadiusProperty, new CornerRadius(3));
        center.SetResourceReference(Border.BackgroundProperty, "JournalAccent");
        grip.AppendChild(center);
        handle.Template = new ControlTemplate(typeof(Thumb)) { VisualTree = grip };
        double dragOffset = 0;
        handle.DragStarted += (_, _) =>
        {
            handle.Focus();
            Panel.SetZIndex(handle, 1);
            dragOffset = Mouse.GetPosition(this).X - (Canvas.GetLeft(handle) + Grip / 2);
        };
        handle.DragCompleted += (_, _) => Panel.SetZIndex(handle, 0);
        handle.DragDelta += (_, _) =>
        {
            var seconds = wave.SecondsAt(Mouse.GetPosition(this).X - dragOffset);
            var ms = (long)Math.Round(seconds * 10) * 100;
            if (start && seconds == 0) ms = 0;
            if (!start && seconds >= wave.Maximum) ms = (long)Math.Round(wave.Maximum * 1000);
            editor.MoveHandle(start, ms);
        };
        handle.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (Key.Left or Key.Right)) return;
            long delta = (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? 1000 : 100) * (e.Key == Key.Right ? 1 : -1);
            var value = start ? editor.PlaybackRange.StartMs : editor.PlaybackRange.EndMs ?? (long)Math.Round(wave.Maximum * 1000);
            editor.MoveHandle(start, value + delta);
            e.Handled = true;
        };
        overlay.Children.Add(handle);
        return handle;
    }

    internal void Update()
    {
        wave.Range = editor.PlaybackRange;
        wave.Marked = editor.Editing || wave.Range != RecordingRange.Full;
        wave.InvalidateVisual();
        double maximum = wave.Maximum;
        PositionGrip(first, wave.Range.StartMs / 1000d);
        PositionGrip(last, wave.Range.EndMs / 1000d ?? maximum);
        void PositionGrip(RangeHandle handle, double seconds)
        {
            handle.Seconds = seconds;
            handle.Minimum = handle == first ? 0 : (wave.Range.StartMs + 1) / 1000d;
            handle.Maximum = handle == last ? maximum : Math.Max(0, (wave.Range.EndMs / 1000d ?? maximum) - .001);
            handle.Visibility = editor.Editing && maximum > 0 ? Visibility.Visible : Visibility.Collapsed;
            AutomationProperties.SetItemStatus(handle, RecordingRangeEditor.Format((long)Math.Round(seconds * 1000)));
            Canvas.SetLeft(handle, wave.XAt(seconds) - Grip / 2);
        }
    }

    internal void SetPeaks(float[] data)
    {
        wave.Peaks = data;
        wave.InvalidateVisual();
    }

    internal static float[] ReadPeaks(IReadOnlyList<(string Path, double Offset)> tracks, CancellationToken token)
    {
        const int bins = 1600;
        var peaks = new float[bins];
        var readers = new List<(AudioFileReader Reader, double Offset)>();
        try
        {
            foreach (var track in tracks)
            {
                token.ThrowIfCancellationRequested();
                readers.Add((new AudioFileReader(track.Path), track.Offset));
            }
            double duration = readers.Max(t => t.Offset + t.Reader.TotalTime.TotalSeconds);
            if (duration <= 0) return peaks;
            foreach (var (reader, offset) in readers)
            {
                int channels = reader.WaveFormat.Channels, rate = reader.WaveFormat.SampleRate;
                var buffer = new float[4096 * channels];
                long frame = 0;
                ISampleProvider samples = reader;
                int count;
                while ((count = samples.Read(buffer.AsSpan())) > 0)
                {
                    token.ThrowIfCancellationRequested();
                    for (int i = 0; i < count; i += channels, frame++)
                    {
                        int bin = Math.Clamp((int)((offset + frame / (double)rate) * bins / duration), 0, bins - 1);
                        for (int ch = 0; ch < channels && i + ch < count; ch++)
                            peaks[bin] = Math.Max(peaks[bin], Math.Abs(buffer[i + ch]));
                    }
                }
            }
            return peaks;
        }
        finally { foreach (var track in readers) track.Reader.Dispose(); }
    }

    private sealed class RangeHandle(Action<double> move) : Thumb
    {
        internal double Seconds, Minimum, Maximum;
        protected override AutomationPeer OnCreateAutomationPeer() => new HandlePeer(this, move);

        private sealed class HandlePeer(RangeHandle handle, Action<double> set) : FrameworkElementAutomationPeer(handle), IRangeValueProvider
        {
            private RangeHandle Handle => (RangeHandle)Owner;
            protected override string GetClassNameCore() => nameof(Slider);
            protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Slider;
            public override object GetPattern(PatternInterface patternInterface) =>
                patternInterface == PatternInterface.RangeValue ? this : base.GetPattern(patternInterface)!;
            public bool IsReadOnly => !Handle.IsEnabled;
            public double Value => Handle.Seconds;
            public double Minimum => Handle.Minimum;
            public double Maximum => Handle.Maximum;
            public double SmallChange => .1;
            public double LargeChange => 1;
            public void SetValue(double value)
            {
                if (IsReadOnly) throw new ElementNotEnabledException();
                if (!double.IsFinite(value) || value < Minimum || value > Maximum) throw new ArgumentOutOfRangeException(nameof(value));
                set(value);
            }
        }
    }

    private sealed class WaveSlider : Slider
    {
        internal float[] Peaks = [];
        internal RecordingRange Range = RecordingRange.Full;
        internal bool Marked;
        internal WaveSlider()
        {
            Minimum = Maximum = 0;
            SmallChange = .1;
            LargeChange = 1;
            Template = new ControlTemplate(typeof(Slider));
            Focusable = true;
        }

        private double PlotWidth => Math.Max(0, ActualWidth - Grip);
        internal double XAt(double seconds) => Grip / 2 + (Maximum > 0 ? Math.Clamp(seconds / Maximum, 0, 1) * PlotWidth : 0);
        internal double SecondsAt(double x) => PlotWidth == 0 ? 0 : Math.Clamp((x - Grip / 2) / PlotWidth, 0, 1) * Maximum;

        protected override void OnPreviewMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            Focus();
            CaptureMouse();
            Value = SecondsAt(e.GetPosition(this).X);
            e.Handled = true;
        }
        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (IsMouseCaptured) Value = SecondsAt(e.GetPosition(this).X);
        }
        protected override void OnPreviewMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (IsMouseCaptured) { ReleaseMouseCapture(); e.Handled = true; }
        }
        protected override void OnValueChanged(double oldValue, double newValue)
        {
            base.OnValueChanged(oldValue, newValue);
            InvalidateVisual();
        }

        protected override void OnRender(DrawingContext dc)
        {
            var ink = TryFindResource("JournalMuted") as Brush ?? SystemColors.WindowTextBrush;
            var accent = TryFindResource("JournalAccent") as Brush ?? SystemColors.HighlightBrush;
            var wash = TryFindResource("JournalPaper") as Brush ?? SystemColors.WindowBrush;
            var selection = TryFindResource("JournalSelection") as Brush ?? SystemColors.ControlBrush;
            dc.DrawRectangle(Brushes.Transparent, null, new Rect(RenderSize));
            dc.DrawRectangle(wash, null, new Rect(Grip / 2, 0, PlotWidth, ActualHeight));
            double left = XAt(Range.StartMs / 1000d), right = XAt(Range.EndMs / 1000d ?? Maximum);
            if (Marked) dc.DrawRectangle(selection, null, new Rect(left, 0, Math.Max(0, right - left), ActualHeight));
            double mid = ActualHeight / 2;
            var bars = new Pen(ink, 1.5);
            int columns = Math.Max(1, (int)PlotWidth / 3);
            for (int i = 0; i < columns && Peaks.Length > 0; i++)
            {
                int from = i * Peaks.Length / columns;
                int to = Math.Min(Peaks.Length, Math.Max(from + 1, (i + 1) * Peaks.Length / columns));
                float peak = 0;
                for (int bin = from; bin < to; bin++) peak = Math.Max(peak, Peaks[bin]);
                double amplitude = Math.Max(.7, Math.Min(1, peak) * (mid - 3));
                double x = Grip / 2 + (i + .5) * PlotWidth / columns;
                dc.DrawLine(bars, new Point(x, mid - amplitude), new Point(x, mid + amplitude));
            }
            double head = XAt(Value);
            dc.DrawLine(new Pen(accent, 2), new Point(head, 0), new Point(head, ActualHeight));
        }
    }
}
