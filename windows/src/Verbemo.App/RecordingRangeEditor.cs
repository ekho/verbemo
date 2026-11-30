using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class RecordingRangeEditor : Expander
{
    private readonly TextBox start;
    private readonly TextBox end;
    private readonly TextBlock problem = Ui.Status("", Ui.Caution);
    private readonly SummaryInstructionField instruction = new(48) { Visibility = Visibility.Collapsed, Margin = new Thickness(0, 0, 0, 6) };
    private readonly Button apply;
    private RecordingRange appliedRange = RecordingRange.Full;
    private string appliedInstruction = "";
    private bool allowReapply;
    private long? durationMs;
    private string? blockedReason;
    internal event Action<RecordingRange, string?>? ApplyRequested;
    internal event Action<RecordingRange?>? MarkersChanged;

    public RecordingRangeEditor(Func<long> playhead)
    {
        Margin = new Thickness(0, 6, 0, 0);
        var content = new StackPanel { Margin = new Thickness(4, 4, 0, 0) };
        var markers = new WrapPanel();
        start = AddMarker(markers, T("Start", "Начало"), "00:00", playhead);
        end = AddMarker(markers, T("End", "Конец"), T("Recording end", "Конец записи"), playhead);
        content.Children.Add(markers);
        content.Children.Add(instruction);
        var actions = new WrapPanel();
        apply = Ui.Button(T("Apply and transcribe", "Применить и расшифровать"), () =>
        {
            if (TryRead(out var range, out _))
                ApplyRequested?.Invoke(range, instruction.Visibility == Visibility.Visible ? instruction.Box.Text.Trim() : null);
        });
        apply.Margin = new Thickness(0, 2, 8, 2);
        ToolTipService.SetShowOnDisabled(apply, true);
        actions.Children.Add(apply);
        var reset = Ui.Button(T("Full recording", "Вся запись"), () => Show(RecordingRange.Full));
        reset.Margin = new Thickness(0, 2, 0, 2);
        actions.Children.Add(reset);
        content.Children.Add(actions);
        AutomationProperties.SetLiveSetting(problem, AutomationLiveSetting.Polite);
        content.Children.Add(problem);
        Content = content;
        start.TextChanged += (_, _) => Validate();
        end.TextChanged += (_, _) => Validate();
        instruction.Box.TextChanged += (_, _) => Validate();
        Load(RecordingRange.Full);
    }

    private static TextBox AddMarker(Panel markers, string label, string placeholder, Func<long> playhead)
    {
        var group = new StackPanel { Margin = new Thickness(0, 0, 12, 4) };
        group.Children.Add(Ui.Detail(label));
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        var field = Ui.Field(placeholder, 108);
        field.Box.ToolTip = T("Minutes:seconds or hours:minutes:seconds", "Минуты:секунды или часы:минуты:секунды");
        AutomationProperties.SetName(field.Box, label);
        row.Children.Add(field.View);
        var mark = Ui.Button(T("Set here", "Поставить здесь"), () => field.Box.Text = Format(playhead()));
        mark.Margin = new Thickness(4, 0, 0, 0);
        var markName = label + T(" at playback position", " в позиции воспроизведения");
        AutomationProperties.SetName(mark, markName);
        mark.ToolTip = markName;
        row.Children.Add(mark);
        group.Children.Add(row);
        markers.Children.Add(group);
        return field.Box;
    }

    internal void Load(RecordingRange range, string? summaryInstruction = null, bool allowReapply = false)
    {
        appliedRange = range;
        this.allowReapply = allowReapply;
        appliedInstruction = summaryInstruction?.Trim() ?? "";
        instruction.Box.Text = appliedInstruction;
        IsExpanded = false;
        Header = range == RecordingRange.Full ? T("Transcription range", "Границы расшифровки")
            : T("Transcription range · ", "Границы расшифровки · ") + Format(range.StartMs) + " – "
                + (range.EndMs is long ms ? Format(ms) : T("recording end", "конец записи"));
        Show(range);
    }

    internal void SetDuration(long? milliseconds)
    {
        durationMs = milliseconds;
        Validate();
    }

    internal void SetAvailability(string? reason, bool summariesEnabled)
    {
        blockedReason = reason;
        instruction.Visibility = summariesEnabled ? Visibility.Visible : Visibility.Collapsed;
        Validate();
    }

    private void Show(RecordingRange range)
    {
        start.Text = Format(range.StartMs);
        end.Text = range.EndMs is long ms ? Format(ms) : "";
        Validate();
    }

    private void Validate()
    {
        var valid = TryRead(out var range, out var why);
        problem.Text = why;
        problem.Visibility = valid ? Visibility.Collapsed : Visibility.Visible;
        var instructionChanged = instruction.Visibility == Visibility.Visible && instruction.Box.Text.Trim() != appliedInstruction;
        apply.IsEnabled = valid && (allowReapply || range != appliedRange || instructionChanged) && blockedReason is null;
        apply.ToolTip = blockedReason;
        MarkersChanged?.Invoke(valid ? range : null);
    }

    private bool TryRead(out RecordingRange range, out string why)
    {
        range = RecordingRange.Full;
        why = "";
        var from = Parse(start.Text);
        var until = Parse(end.Text);
        if (from is null || (until is null && !string.IsNullOrWhiteSpace(end.Text)))
            why = T("Use a time such as 02:15 or 1:02:15.", "Введите время в формате 02:15 или 1:02:15.");
        else if (until <= from)
            why = T("End must be later than start.", "Конец должен быть позже начала.");
        else if (durationMs is long duration && (from >= duration || until > duration))
            why = T("Choose a time within the recording.", "Укажите время в пределах записи.");
        else
        {
            range = new RecordingRange(from.Value, until == durationMs ? null : until);
            return true;
        }
        return false;
    }

    internal static long? Parse(string value)
    {
        var parts = value.Trim().Replace(',', '.').Split(':');
        if (parts.Length is not (2 or 3)) return null;
        if (!int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out var leading)) return null;
        long minutes = leading;
        if (parts.Length == 3)
        {
            if (parts[1].Length != 2 || !int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var remainder)
                || remainder >= 60) return null;
            minutes = minutes * 60 + remainder;
        }
        var seconds = parts[^1].Split('.');
        if (seconds.Length > 2 || seconds[0].Length != 2
            || !int.TryParse(seconds[0], NumberStyles.None, CultureInfo.InvariantCulture, out var whole) || whole >= 60)
            return null;
        var fraction = 0;
        if (seconds.Length == 2 && (seconds[1].Length is < 1 or > 3 || !int.TryParse(seconds[1].PadRight(3, '0'),
                NumberStyles.None, CultureInfo.InvariantCulture, out fraction))) return null;
        var total = (minutes * 60 + whole) * 1000 + fraction;
        return total <= int.MaxValue ? total : null;
    }

    internal static string Format(long milliseconds)
    {
        var seconds = milliseconds / 1000;
        string clock = seconds >= 3600 ? $"{seconds / 3600}:{seconds / 60 % 60:00}:{seconds % 60:00}"
            : $"{seconds / 60:00}:{seconds % 60:00}";
        return milliseconds % 1000 == 0 ? clock : $"{clock}.{milliseconds % 1000:000}";
    }
}
