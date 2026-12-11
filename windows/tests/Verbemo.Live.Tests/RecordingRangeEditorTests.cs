using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls.Primitives;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Verbemo.App;
using Verbemo.Core.Processing;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class RecordingRangeEditorTests
{
    [Fact]
    public void Steps_use_the_corresponding_speech_boundary_and_cancel_restores_the_saved_range() => ApplicationWindowTests.OnSta(() =>
    {
        var editor = new RecordingRangeEditor();
        editor.SetDuration(45000);
        editor.SetSegments([new(1000, 3500, "One"), new(5300, 8300, "Two")]);
        editor.Begin();
        var arrows = RecordingActionsTests.Field<List<(Button Button, bool Start, int Direction)>>(editor, "steps");
        Button Step(bool first, int direction) => arrows.Single(s => s.Start == first && s.Direction == direction).Button;
        Click(Step(true, 1));
        Assert.Equal(1000, editor.PlaybackRange.StartMs);
        Click(Step(true, -1));
        Click(Step(false, -1));
        Assert.Equal(new RecordingRange(0, 8300), editor.PlaybackRange);
        Click(Step(false, 1));
        Assert.Equal(RecordingRange.Full, editor.PlaybackRange);
        var start = RecordingActionsTests.Field<TextBox>(editor, "start");
        var end = RecordingActionsTests.Field<TextBox>(editor, "end");
        var actions = editor.Children.OfType<WrapPanel>().Last().Children.Cast<Button>().ToArray();
        start.Text = "0:02,1";
        Assert.False(actions[1].IsEnabled);
        start.Text = "0:02";
        Assert.Equal(2000, editor.PlaybackRange.StartMs);
        Assert.Equal(Visibility.Visible, RecordingActionsTests.Field<TextBlock>(editor, "problem").Visibility);
        Assert.Equal("00:43", RecordingActionsTests.Field<TextBlock>(editor, "length").Text);
        Click(Step(false, -1));
        Assert.Equal("00:08", end.Text);
        start.Text = "0:03";
        RecordingRange? submitted = null;
        editor.ApplyRequested += range => submitted = range;
        editor.SetAvailability("Busy");
        Assert.False(actions[1].IsEnabled);
        editor.SetAvailability(null);
        Click(actions[1]);
        Assert.Equal(new RecordingRange(3000, 8300), submitted);
        Assert.All(new[] { start, end }, field =>
        {
            Assert.Equal(TextAlignment.Right, field.TextAlignment);
            Assert.Equal(VerticalAlignment.Center, field.VerticalContentAlignment);
        });
        Click(actions[0]);
        Assert.Equal(RecordingRange.Full, editor.PlaybackRange);
        Assert.False(editor.Editing);
    });

    [Fact]
    public void Waveform_handles_expose_adjustable_seconds_to_UI_automation() => ApplicationWindowTests.OnSta(() =>
    {
        var editor = new RecordingRangeEditor();
        var wave = new RecordingWaveform(editor);
        wave.Position.Maximum = 5;
        editor.SetDuration(5000);
        editor.Begin();
        var grips = wave.Children.OfType<Canvas>().Single().Children.OfType<Thumb>().ToArray();
        var peers = grips.Select(grip => UIElementAutomationPeer.CreatePeerForElement(grip)!).ToArray();
        Assert.All(peers, peer => Assert.Equal(AutomationControlType.Slider, peer.GetAutomationControlType()));
        Assert.NotEqual(peers[0].GetName(), peers[1].GetName());
        var first = Assert.IsAssignableFrom<IRangeValueProvider>(peers[0].GetPattern(PatternInterface.RangeValue));
        var last = Assert.IsAssignableFrom<IRangeValueProvider>(peers[1].GetPattern(PatternInterface.RangeValue));
        first.SetValue(.8);
        last.SetValue(4.2);
        Assert.Equal(new RecordingRange(800, 4200), editor.PlaybackRange);
        Assert.Equal(.8, first.Value);
        Assert.Equal(4.2, last.Value);
        Assert.Equal(.1, first.SmallChange);
        Assert.Throws<ArgumentOutOfRangeException>(() => last.SetValue(.5));
    });

    [Fact]
    public void Fields_keep_the_journal_surface_with_and_without_keyboard_focus() => ApplicationWindowTests.OnSta(() =>
    {
        var editor = new RecordingRangeEditor();
        editor.Begin();
        editor.SetDuration(12000);
        var settings = new MeetingInstructionEditor((_, _) => Task.CompletedTask) { Visibility = Visibility.Visible, IsExpanded = true };
        settings.Box.IsEnabled = true;
        var fields = new[] { RecordingActionsTests.Field<TextBox>(editor, "start"),
            RecordingActionsTests.Field<TextBox>(editor, "end"), settings.Box };
        var panel = new StackPanel();
        panel.Children.Add(editor);
        panel.Children.Add(settings);
        var window = new Window { Content = panel, Width = 480, Height = 410, ShowInTaskbar = false };
        try
        {
            window.Show();
            window.Activate();
            foreach (var theme in new[] { "dark", "light", "dark" })
            {
                JournalStyle.Apply(window, theme);
                foreach (var focused in fields)
                {
                    Keyboard.Focus(focused);
                    window.Dispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
                    Assert.True(focused.IsKeyboardFocusWithin);
                    foreach (var field in fields)
                    {
                        var frame = Assert.IsType<Border>(field.Template.FindName("Frame", field));
                        Assert.Same(window.FindResource("JournalPaper"), frame.Background);
                        Assert.Same(window.FindResource(field == focused ? "JournalAccent" : "JournalLine"), frame.BorderBrush);
                        Assert.Same(window.FindResource("JournalInk"), field.Foreground);
                        Assert.Same(window.FindResource("JournalInk"), field.CaretBrush);
                        Assert.Same(window.FindResource("JournalAccent"), field.SelectionBrush);
                        Assert.Same(window.FindResource("JournalPaper"), field.SelectionTextBrush);
                    }
                }
            }
        }
        finally { window.Close(); }
    });

    [Theory]
    [InlineData("4,5", null)]
    [InlineData("75.5", null)]
    [InlineData("01:00:02.073", null)]
    [InlineData("59:59,3", null)]
    [InlineData("75", 75000L)]
    [InlineData("59:59", 3599000L)]
    [InlineData("27:00:04", 97204000L)]
    [InlineData("1:60", null)]
    [InlineData("1:02:60", null)]
    [InlineData("1:01.0001", null)]
    public void Marker_times_round_trip(string text, long? expected)
    {
        Assert.Equal(expected, RecordingRangeEditor.Parse(text));
        if (expected.HasValue) Assert.Equal(expected, RecordingRangeEditor.Parse(RecordingRangeEditor.Format(expected.Value)));
    }

    [Fact]
    public void Reopening_drafts_and_adjacent_subsecond_utterances_keeps_both_exact_markers() => ApplicationWindowTests.OnSta(() =>
    {
        var editor = new RecordingRangeEditor();
        editor.Accept(new RecordingRange(1180, 5937));
        editor.SetDuration(12075);
        editor.SetSegments([new(1180, 2930, "One"), new(1640, 5937, "Two")]);
        editor.Begin();
        var start = RecordingActionsTests.Field<TextBox>(editor, "start");
        var end = RecordingActionsTests.Field<TextBox>(editor, "end");
        Assert.Equal("00:01", start.Text);
        Assert.Equal("00:05", end.Text);
        var arrows = RecordingActionsTests.Field<List<(Button Button, bool Start, int Direction)>>(editor, "steps");
        Click(arrows.Single(arrow => arrow.Start && arrow.Direction > 0).Button);
        Assert.Equal("00:01", start.Text);
        Assert.Equal(new RecordingRange(1640, 5937), editor.PlaybackRange);
        end.Text = "00:07";
        Assert.Equal(new RecordingRange(1640, 7000), editor.PlaybackRange);
    });

    [Fact]
    public void Meeting_instruction_survives_switch_during_autosave_and_clearing() =>
        ApplicationWindowTests.OnSta(() => InterfaceRegressionTests.RunAsync(async () =>
        {
            var root = Directory.CreateTempSubdirectory("verbemo-meeting-instructions-");
            try
            {
                var a = root.CreateSubdirectory("first").FullName;
                var b = root.CreateSubdirectory("second").FullName;
                var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var editor = new MeetingInstructionEditor(async (meeting, value) =>
                {
                    if (value == "First draft") await release.Task.ConfigureAwait(false);
                    await MeetingSummaryInstruction.WriteAsync(meeting, value);
                });
                editor.SelectMeeting(a);
                await editor.Ready;
                editor.Box.Text = "First draft";
                editor.SelectMeeting(b);
                await editor.Ready;
                Assert.Equal("", editor.Box.Text);
                editor.Box.Text = "Second meeting";
                editor.SelectMeeting(a);
                await editor.Ready;
                Assert.Equal("First draft", editor.Box.Text);
                editor.Box.Text = "Latest edit";
                release.SetResult();
                await editor.FlushAsync();
                Assert.Equal("Latest edit", MeetingSummaryInstruction.Read(a));
                Assert.Equal("Second meeting", MeetingSummaryInstruction.Read(b));
                editor.Box.Text = "";
                await editor.FlushAsync();
                Assert.Equal("", MeetingSummaryInstruction.Read(a));
            }
            finally { root.Delete(true); }
        }));

    private static void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
}
