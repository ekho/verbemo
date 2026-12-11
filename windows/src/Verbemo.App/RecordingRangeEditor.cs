using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class RecordingRangeEditor : StackPanel
{
    private readonly TextBox start;
    private readonly TextBox end;
    private readonly TextBlock length = Ui.Status();
    private readonly TextBlock problem = Ui.Status("", Ui.Caution);
    private readonly Button apply;
    private readonly Expander instructionOptions = new();
    private readonly TextBox instruction;
    private string savedInstruction = "";
    private readonly List<(Button Button, bool Start, int Direction)> steps = [];
    private IReadOnlyList<TranscriptSegment> segments = [];
    private long[] starts = [0], ends = [];
    private RecordingRange applied = RecordingRange.Full;
    private string? blockedReason;
    private long? duration;
    private bool updating;
    internal bool Editing => Visibility == Visibility.Visible;
    internal RecordingRange PlaybackRange { get; private set; } = RecordingRange.Full;
    internal event Action<RecordingRange, string?>? ApplyRequested;
    internal event Action? Changed;
    internal event Action? Closed;

    public RecordingRangeEditor()
    {
        Resources.MergedDictionaries.Add(new ResourceDictionary
            { Source = new Uri("/Verbemo;component/FragmentFields.xaml", UriKind.Relative) });
        Visibility = Visibility.Collapsed;
        Margin = new Thickness(0, 10, 0, 0);
        Children.Add(Ui.Heading(T("Transcription fragment", "Фрагмент для расшифровки")));
        Children.Add(Ui.Status(T("Drag the handles or enter a time, e.g. 0:04.5.", "Перетащите края или введите время, например 0:04,5.")));
        var fields = new WrapPanel { Margin = new Thickness(0, 6, 0, 4) };
        start = Marker(true, T("Start", "Начало"));
        end = Marker(false, T("End", "Конец"));
        var durationGroup = new StackPanel();
        durationGroup.Children.Add(Ui.Detail(T("Duration", "Длительность")));
        durationGroup.Children.Add(length);
        fields.Children.Add(durationGroup);
        Children.Add(fields);
        AutomationProperties.SetLiveSetting(problem, AutomationLiveSetting.Polite);
        Children.Add(problem);
        var field = Ui.Field(T("For example, omit the conversation about the weekend.",
            "Например, пропусти разговор о выходных."), multiline: true);
        instruction = field.Box;
        instruction.SetResourceReference(StyleProperty, "FragmentField");
        foreach (var hint in field.View.Children.OfType<TextBlock>()) hint.SetResourceReference(TextBlock.ForegroundProperty, "JournalMuted");
        instruction.MinHeight = 48;
        var instructionLabel = T("Summary instructions (optional)", "Инструкция для сводки (необязательно)");
        AutomationProperties.SetName(instruction, instructionLabel);
        instructionOptions.Header = instructionLabel;
        instructionOptions.Content = field.View;
        instructionOptions.Margin = new Thickness(0, 3, 0, 5);
        Children.Add(instructionOptions);
        var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        actions.Children.Add(Ui.Button(T("Cancel", "Отмена"), () =>
        {
            instruction.Text = savedInstruction;
            Accept(applied);
        }));
        apply = Ui.Button(T("Apply", "Применить"), () =>
        {
            if (apply!.IsEnabled && TryRead(out var range, out _))
                ApplyRequested?.Invoke(range, instructionOptions.Visibility == Visibility.Visible ? instruction.Text.Trim() : null);
        }, accent: true);
        apply.Margin = new Thickness(6, 0, 0, 0);
        ToolTipService.SetShowOnDisabled(apply, true);
        actions.Children.Add(apply);
        Children.Add(actions);
        start.TextChanged += (_, _) => Validate();
        end.TextChanged += (_, _) => Validate();
        Accept(RecordingRange.Full);

        TextBox Marker(bool first, string label)
        {
            var group = new StackPanel { Margin = new Thickness(0, 0, 12, 4) };
            group.Children.Add(Ui.Detail(label));
            var row = new StackPanel { Orientation = Orientation.Horizontal };
            var box = new TextBox { Width = 100, VerticalContentAlignment = VerticalAlignment.Center };
            box.SetResourceReference(StyleProperty, "FragmentField");
            AutomationProperties.SetName(box, label);
            box.PreviewKeyDown += (_, e) =>
            {
                if (e.Key is not (Key.Up or Key.Down)) return;
                Step(first, e.Key == Key.Up ? -1 : 1);
                e.Handled = true;
            };
            row.Children.Add(box);
            var arrows = new StackPanel();
            foreach (var direction in new[] { -1, 1 })
            {
                var name = first
                    ? direction < 0 ? T("Previous utterance start or recording start", "Предыдущее начало реплики или начало записи") : T("Next utterance start", "Следующее начало реплики")
                    : direction < 0 ? T("Previous utterance end", "Предыдущий конец реплики") : T("Next utterance end or recording end", "Следующий конец реплики или конец записи");
                var step = new Button { Content = direction < 0 ? "⌃" : "⌄", ToolTip = name, Width = 28, Height = 20,
                    Padding = new Thickness(0), MinHeight = 0 };
                AutomationProperties.SetName(step, name);
                step.Click += (_, _) => Step(first, direction);
                arrows.Children.Add(step);
                steps.Add((step, first, direction));
            }
            row.Children.Add(arrows);
            group.Children.Add(row);
            fields.Children.Add(group);
            return box;
        }
    }

    internal void Begin()
    {
        Visibility = Visibility.Visible;
        Show(applied);
        start.Focus();
    }

    internal void Accept(RecordingRange range)
    {
        bool wasEditing = Editing;
        if (wasEditing) savedInstruction = instruction.Text.Trim();
        applied = range;
        Visibility = Visibility.Collapsed;
        instructionOptions.IsExpanded = false;
        Show(range);
        if (wasEditing) Closed?.Invoke();
    }

    internal void SetInstruction(string? value)
    {
        if (Editing) return;
        instruction.Text = savedInstruction = value?.Trim() ?? "";
    }

    internal void SetSegments(IReadOnlyList<TranscriptSegment> value)
    {
        segments = value;
        var timed = segments.Where(s => s.StartMs >= 0 && s.EndMs > s.StartMs);
        starts = timed.Select(s => s.StartMs).Append(0).Distinct().Order().ToArray();
        ends = timed.Select(s => s.EndMs).Distinct().Order().ToArray();
        Validate();
    }

    internal void SetDuration(long? value)
    {
        bool atEnd = string.IsNullOrWhiteSpace(end.Text) || Parse(end.Text) == duration;
        duration = value;
        if (atEnd && value.HasValue) end.Text = Format(value.Value);
        Validate();
    }

    internal void SetAvailability(string? reason, bool summariesEnabled)
    {
        blockedReason = reason;
        instructionOptions.Visibility = summariesEnabled ? Visibility.Visible : Visibility.Collapsed;
        Validate();
    }

    private void Show(RecordingRange range)
    {
        updating = true;
        start.Text = Format(range.StartMs);
        end.Text = (range.EndMs ?? duration) is long until ? Format(until) : "";
        updating = false;
        PlaybackRange = range;
        Validate();
    }

    internal void MoveHandle(bool first, long target)
    {
        if (!Editing || duration is not long total || total <= 0) return;
        var last = PlaybackRange.EndMs ?? total;
        long ms = first ? Math.Clamp(target, 0, last - 1) : Math.Clamp(target, PlaybackRange.StartMs + 1, total);
        (first ? start : end).Text = Format(ms);
    }

    private void Step(bool first, int direction)
    {
        if (Target(first, direction) is long next) MoveHandle(first, next);
    }

    private long? Target(bool first, int direction)
    {
        if (duration is not long total || !TryRead(out var range, out _)) return null;
        long last = range.EndMs ?? total, current = first ? range.StartMs : last;
        var values = first ? starts : ends;
        int index = Array.BinarySearch(values, current);
        index = index >= 0 ? index + direction : ~index - (direction < 0 ? 1 : 0);
        if (index >= 0 && index < values.Length)
        {
            var next = values[index];
            if (first ? next >= 0 && next < last : next > range.StartMs && next <= total) return next;
        }
        return !first && direction > 0 && current < total ? total : null;
    }

    private void Validate()
    {
        if (updating) return;
        bool valid = TryRead(out var range, out var why);
        if (valid) PlaybackRange = range;
        var size = valid && (range.EndMs ?? duration) is long until ? Format(until - range.StartMs) : "—";
        length.Text = size;
        if (valid && Editing && range != RecordingRange.Full)
        {
            bool cutsStart = RecordingFragments.CutsSpeech(new RecordingRange(range.StartMs, null), segments);
            bool cutsEnd = RecordingFragments.CutsSpeech(new RecordingRange(0, range.EndMs), segments);
            string reason = (cutsStart, cutsEnd) switch
            {
                (true, true) => T("Both boundaries cut through utterances.", "Обе границы проходят внутри реплик."),
                (true, false) => T("The fragment starts inside an utterance.", "Начало фрагмента внутри реплики."),
                (false, true) => T("The fragment ends inside an utterance.", "Конец фрагмента внутри реплики."),
                _ when RecordingFragments.HasUntimedSpeech(segments) => T("Some utterances have no time boundaries.",
                    "У части реплик нет временных границ."),
                _ => ""
            };
            if (reason.Length > 0) why = reason + T(" A new transcription will be needed.", " Потребуется повторная расшифровка.");
        }
        problem.Text = why;
        problem.Visibility = why.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        apply.IsEnabled = valid && duration.HasValue && blockedReason is null;
        apply.ToolTip = blockedReason;
        foreach (var step in steps) step.Button.IsEnabled = valid && Target(step.Start, step.Direction).HasValue;
        Changed?.Invoke();
    }

    private bool TryRead(out RecordingRange range, out string why)
    {
        range = applied;
        why = "";
        var from = Parse(start.Text);
        var until = Parse(end.Text);
        if (from is null || (until is null && (duration.HasValue || !string.IsNullOrWhiteSpace(end.Text))))
            why = T("Enter a time such as 0:04.5 or 1:02:15.", "Введите время, например 0:04,5 или 1:02:15.");
        else if (until <= from)
            why = T("End must be later than start.", "Конец должен быть позже начала.");
        else if (duration is long total && (from >= total || until > total))
            why = T("Choose a time within the recording.", "Укажите время в пределах записи.");
        else
        {
            range = new RecordingRange(from.Value, until == duration ? null : until);
            return true;
        }
        return false;
    }

    internal static long? Parse(string value)
    {
        var parts = value.Trim().Replace(',', '.').Split(':');
        if (parts.Length == 1)
        {
            var secondsOnly = parts[0].Split('.');
            if (secondsOnly.Length > 2 || secondsOnly[0].Length == 0
                || (secondsOnly.Length == 2 && secondsOnly[1].Length is < 1 or > 3)) return null;
            if (!decimal.TryParse(parts[0], NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var rawSeconds)
                || rawSeconds > int.MaxValue / 1000m) return null;
            return (long)(rawSeconds * 1000);
        }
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
        var fraction = (milliseconds % 1000).ToString("000", CultureInfo.InvariantCulture).TrimEnd('0');
        return clock + CultureInfo.CurrentCulture.NumberFormat.NumberDecimalSeparator + (fraction.Length == 0 ? "0" : fraction);
    }
}
