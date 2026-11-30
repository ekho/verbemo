using System.Windows;
using System.Windows.Automation;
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
    public void Markers_are_drafts_until_apply_and_the_full_recording_can_be_restored() => ApplicationWindowTests.OnSta(() =>
    {
        long playhead = 1234;
        var editor = new RecordingRangeEditor(() => playhead);
        editor.SetDuration(45000);
        editor.SetAvailability(null, true);
        var content = (StackPanel)editor.Content;
        var markers = (WrapPanel)content.Children[0];
        var groups = markers.Children.Cast<StackPanel>().Select(group => group.Children.OfType<StackPanel>().Single()).ToArray();
        var mark = groups.Select(group => group.Children.OfType<Button>().Single()).ToArray();
        var actions = content.Children.OfType<WrapPanel>().Last().Children.Cast<Button>().ToArray();
        var instruction = content.Children.OfType<SummaryInstructionField>().Single().Box;
        var requests = new List<(RecordingRange Range, string? Instruction)>();
        editor.ApplyRequested += (range, text) => requests.Add((range, text));

        Assert.False(actions[0].IsEnabled);
        Assert.NotEqual(AutomationProperties.GetName(mark[0]), AutomationProperties.GetName(mark[1]));
        Click(mark[0]);
        playhead = 300;
        Click(mark[1]);
        Assert.False(actions[0].IsEnabled);
        playhead = 12345;
        Click(mark[1]);
        instruction.Text = "  Skip the icebreaker. ";
        Assert.Empty(requests);
        Assert.True(actions[0].IsEnabled);
        Click(actions[0]);
        var first = Assert.Single(requests);
        Assert.Equal(new RecordingRange(1234, 12345), first.Range);
        Assert.Equal("Skip the icebreaker.", first.Instruction);

        editor.Load(first.Range);
        Assert.False(actions[0].IsEnabled);
        Assert.Empty(instruction.Text);
        Click(actions[1]);
        editor.SetAvailability("Busy", false);
        Assert.False(actions[0].IsEnabled);
        editor.SetAvailability(null, false);
        Assert.True(actions[0].IsEnabled);
        Click(actions[0]);
        Assert.Equal(RecordingRange.Full, requests[1].Range);
        Assert.Null(requests[1].Instruction);
    });

    [Theory]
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
