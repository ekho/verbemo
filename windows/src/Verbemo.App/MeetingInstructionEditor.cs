using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class MeetingInstructionEditor : Expander
{
    internal TextBox Box { get; }
    private readonly TextBlock problem = Ui.Status("", Ui.Caution);
    private readonly Func<string, string, Task> save;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(350) };
    private readonly Dictionary<string, Draft> drafts = new(StringComparer.OrdinalIgnoreCase);
    private string? directory;
    private bool loading;
    private int selection;
    internal Task Ready { get; private set; } = Task.CompletedTask;

    private sealed class Draft(string text)
    {
        public string Text = text;
        public bool Dirty = true;
        public Task Write = Task.CompletedTask;
    }

    internal MeetingInstructionEditor(Func<string, string, Task> save)
    {
        this.save = save;
        Visibility = Visibility.Collapsed;
        Resources.MergedDictionaries.Add(new ResourceDictionary
            { Source = new Uri("/Verbemo;component/FragmentFields.xaml", UriKind.Relative) });
        Header = T("Summary instructions (optional)", "Инструкция для сводки (необязательно)");
        Margin = new Thickness(0, 0, 0, 6);
        var field = Ui.Field(T("For example, omit the conversation about the weekend.",
            "Например, пропусти разговор о выходных."), multiline: true);
        Box = field.Box;
        Box.MinHeight = 48;
        Box.SetResourceReference(StyleProperty, "FragmentField");
        AutomationProperties.SetName(Box, (string)Header);
        foreach (var hint in field.View.Children.OfType<TextBlock>()) hint.SetResourceReference(TextBlock.ForegroundProperty, "JournalMuted");
        var content = new StackPanel();
        content.Children.Add(field.View);
        ShowProblem("");
        content.Children.Add(problem);
        Content = content;
        Box.TextChanged += (_, _) =>
        {
            if (loading || directory is null) return;
            ShowProblem("");
            if (!drafts.TryGetValue(directory, out var draft)) drafts[directory] = draft = new Draft(Box.Text);
            draft.Text = Box.Text;
            draft.Dirty = true;
            timer.Stop();
            timer.Start();
        };
        timer.Tick += async (_, _) => await SaveQuietlyAsync();
        Box.LostKeyboardFocus += async (_, _) => await SaveQuietlyAsync();
        Unloaded += async (_, _) => await SaveQuietlyAsync();
    }

    internal void SelectMeeting(string? next)
    {
        if (directory == next) return;
        _ = SaveQuietlyAsync();
        directory = next;
        loading = true;
        Box.Text = "";
        ShowProblem("");
        Box.IsEnabled = false;
        IsExpanded = false;
        Visibility = next is null ? Visibility.Collapsed : Visibility.Visible;
        selection++;
        Ready = next is null ? Task.CompletedTask : LoadAsync(next, selection);
    }

    private async Task LoadAsync(string meeting, int generation)
    {
        try
        {
            string value = drafts.TryGetValue(meeting, out var draft) ? draft.Text
                : await Task.Run(() => MeetingSummaryInstruction.Read(meeting)).ConfigureAwait(false);
            await Dispatcher.InvokeAsync(() =>
            {
                if (selection != generation) return;
                Box.Text = value;
                Box.IsEnabled = true;
                loading = false;
            });
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            await Dispatcher.InvokeAsync(() => { if (selection == generation) ShowProblem(ex.Message); });
        }
    }

    internal Task FlushAsync()
    {
        timer.Stop();
        foreach (var (meeting, draft) in drafts.ToArray())
        {
            if (!draft.Dirty && draft.Write.IsCompletedSuccessfully)
            {
                drafts.Remove(meeting);
                continue;
            }
            if (!draft.Dirty && !draft.Write.IsFaulted) continue;
            draft.Write = WriteAfterAsync(draft.Write, meeting, draft.Text);
            draft.Dirty = false;
        }
        return Task.WhenAll(drafts.Values.Select(draft => draft.Write));
    }

    private async Task WriteAfterAsync(Task previous, string meeting, string value)
    {
        // A later edit to this meeting supersedes a failed write and must be allowed to retry.
        try { await previous.ConfigureAwait(false); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        await save(meeting, value).ConfigureAwait(false);
    }

    private async Task SaveQuietlyAsync()
    {
        try { await FlushAsync(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            await Dispatcher.InvokeAsync(() => ShowProblem(
                T("Could not save summary instructions: ", "Не удалось сохранить инструкцию для сводки: ") + ex.Message));
        }
    }

    private void ShowProblem(string text)
    {
        problem.Text = text;
        problem.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
}
