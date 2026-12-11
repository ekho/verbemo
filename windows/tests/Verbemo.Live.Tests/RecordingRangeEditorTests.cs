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
        start.Text = "0:02,1";
        Assert.Equal(2100, editor.PlaybackRange.StartMs);
        Assert.Equal(Visibility.Visible, RecordingActionsTests.Field<TextBlock>(editor, "problem").Visibility);
        Assert.Equal(42900, RecordingRangeEditor.Parse(RecordingActionsTests.Field<TextBlock>(editor, "length").Text));
        var actions = editor.Children.OfType<WrapPanel>().Last().Children.Cast<Button>().ToArray();
        Assert.Equal(2, actions.Length);
        RecordingRange? submitted = null;
        string? submittedInstruction = null;
        editor.SetAvailability(null, true);
        var options = RecordingActionsTests.Field<Expander>(editor, "instructionOptions");
        Assert.False(options.IsExpanded);
        options.IsExpanded = true;
        RecordingActionsTests.Field<TextBox>(editor, "instruction").Text = "  Omit greetings.  ";
        editor.ApplyRequested += (range, text) => (submitted, submittedInstruction) = (range, text);
        editor.SetAvailability("Busy", true);
        Assert.False(actions[1].IsEnabled);
        editor.SetAvailability(null, true);
        Click(actions[1]);
        Assert.Equal(new RecordingRange(2100, null), submitted);
        Assert.Equal("Omit greetings.", submittedInstruction);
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
        editor.SetAvailability(null, true);
        RecordingActionsTests.Field<Expander>(editor, "instructionOptions").IsExpanded = true;
        var fields = new[] { "start", "end", "instruction" }
            .Select(name => RecordingActionsTests.Field<TextBox>(editor, name)).ToArray();
        var window = new Window { Content = editor, Width = 480, Height = 410, ShowInTaskbar = false };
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
    [InlineData("4,5", 4500L)]
    [InlineData("75.5", 75500L)]
    [InlineData("01:00:02.073", 3602073L)]
    [InlineData("59:59,3", 3599300L)]
    [InlineData("27:00:04", 97204000L)]
    [InlineData("1:60", null)]
    [InlineData("1:02:60", null)]
    [InlineData("1:01.0001", null)]
    public void Marker_times_round_trip(string text, long? expected)
    {
        Assert.Equal(expected, RecordingRangeEditor.Parse(text));
        if (expected.HasValue) Assert.Equal(expected, RecordingRangeEditor.Parse(RecordingRangeEditor.Format(expected.Value)));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void Summary_dialog_focuses_the_optional_field_and_only_submits_on_create(bool accept) => ApplicationWindowTests.OnSta(() =>
    {
        var dialog = new SummaryInstructionDialog(null, "light");
        var content = (StackPanel)dialog.Content;
        var field = content.Children.OfType<SummaryInstructionField>().Single().Box;
        var buttons = content.Children.OfType<WrapPanel>().Single().Children.Cast<Button>().ToArray();
        bool fieldFocused = false;
        dialog.Loaded += (_, _) => dialog.Dispatcher.InvokeAsync(() =>
        {
            fieldFocused = FocusManager.GetFocusedElement(dialog) == field;
            field.Text = "  Omit the greetings.  ";
            Click(buttons.Single(button => accept ? button.IsDefault : button.IsCancel));
        }, DispatcherPriority.ContextIdle);
        Assert.Equal(accept, dialog.ShowDialog());
        Assert.True(fieldFocused);
        Assert.Equal(accept ? "Omit the greetings." : "", dialog.Instruction);
    });

    private static void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
}
