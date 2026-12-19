using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal enum DialogRoute { None, Existing, Offer }

internal static class BackfillDialog
{
    internal static Action<Guid>? ShowDetails { get; set; }
    internal static string Title => T("Send existing recordings?", "Отправить существующие записи?");
    internal static bool CanConfirm(BackfillPreview preview) => preview.Events.Count > 0;
    internal static DialogRoute Route(EventActionSettings? previous, EventActionSettings? saved,
        bool active = false, bool empty = false, bool manual = false)
    {
        if (saved?.Enabled != true) return DialogRoute.None;
        if (!manual && previous?.Enabled == true && previous.RecipientFingerprint == saved.RecipientFingerprint &&
            saved.BackfillSections.IsSubsetOf(previous.BackfillSections)) return DialogRoute.None;
        if (active) return DialogRoute.Existing;
        return empty && !manual ? DialogRoute.None : DialogRoute.Offer;
    }

    internal static string Count(int n)
    {
        var noun = (n % 100) is >= 11 and <= 14 ? "событий" : (n % 10) switch
        { 1 => "событие", 2 or 3 or 4 => "события", _ => "событий" };
        return $"{n} " + T(n == 1 ? "event" : "events", noun);
    }

    internal static async Task<List<BackfillMeeting>> Inventory(string root, EventActionSettings action,
        Func<string, bool> deleting, bool historyUnknown)
    {
        List<BackfillMeeting> meetings = [];
        if (!Directory.Exists(root)) return meetings;
        foreach (var path in Directory.EnumerateDirectories(root).Where(SessionInventory.IsSession))
        {
            try
            {
                if (deleting(path) || File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) continue;
                using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(path, "meta.json")));
                var meta = document.RootElement;
                // SessionInventory.StartedAt falls back to directory creation time for undated imports.
                DateTimeOffset? Date(string key) => meta.TryGetProperty(key, out var value) &&
                    value.ValueKind == JsonValueKind.String && value.TryGetDateTimeOffset(out var date) ? date : null;
                var title = meta.TryGetProperty("title", out var name) && name.ValueKind == JsonValueKind.String
                    ? name.GetString() : null;
                bool audio = false;
                if (action.Events.Contains("audio.saved"))
                {
                    try { audio = (await SessionInventory.ReadAsync(path)).HasAudio; }
                    catch (JsonException) { }
                }
                meetings.Add(BackfillMeeting.Current(path, title ?? Path.GetFileName(path), Date("started_at") ?? Date("started"),
                    audio, historyUnknown, action.Events));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
            { /* An incomplete recording must not hide independent meetings. */ }
        }
        return meetings;
    }

    internal static async Task Open(Window owner, Func<AppSettings> settings, EventActionSettings? previous,
        EventActionSettings? saved, Func<string, bool> deleting, string dataDirectory, bool manual = false)
    {
        try
        {
            var runner = new BackfillRunner(dataDirectory);
            if (saved is null)
            {
                if (previous != null) runner.Purge(previous.Id);
                return;
            }
            var run = runner.Runs().FirstOrDefault(r => r.ActionId == saved.Id && r.Active);
            if (run != null && run.Recipient != saved.RecipientFingerprint)
                run = runner.Transition(run.Id, BackfillCommand.Recipient);
            if (run != null && !manual && previous?.Enabled != saved.Enabled)
                run = runner.Transition(run.Id, saved.Enabled ? BackfillCommand.Enable : BackfillCommand.Disable);
            if (Route(previous, saved, active: run != null, manual: manual) == DialogRoute.None) return;
            var root = settings().RecordingsDirectory;
            if (run == null && !manual && !Directory.Exists(root)) return;
            // Leave the editor's modal loop before presenting another window.
            await Task.Yield();
            bool Current() => owner.IsVisible && settings().EventActions.Any(a => EventActionsEditor.SameAction(a, saved));
            if (!Current()) return;
            if (run != null)
            {
                if (run.Recipient != saved.RecipientFingerprint || run.Pauses.Contains(BackfillPause.Recipient))
                {
                    var answer = MessageBox.Show(owner, T("Send remaining events to the new recipient? Already sent data stays with the previous recipient. No cancels the run. Cancel leaves it paused.",
                        "Отправить остаток новому получателю? Отправленные данные останутся у прежнего. «Нет» завершит отправку, «Отмена» оставит её на паузе.")
                        + "\n" + (saved.Webhook?.Url ?? saved.Script), Title, MessageBoxButton.YesNoCancel,
                        MessageBoxImage.Warning, MessageBoxResult.Cancel);
                    if (answer == MessageBoxResult.Yes && Current())
                    {
                        var changed = runner.Transition(run.Id, BackfillCommand.Redirect, saved);
                        if (changed.Recipient != saved.RecipientFingerprint || changed.Pauses.Contains(BackfillPause.Recipient))
                            MessageBox.Show(owner, T("Wait for pending requests before retrying.",
                                "Дождитесь завершения запросов перед повтором."));
                    }
                    if (answer == MessageBoxResult.No) runner.Transition(run.Id, BackfillCommand.Cancel);
                }
                ShowDetails?.Invoke(run.Id);
                return;
            }
            var meetings = await Task.Run(() => Inventory(root, saved, deleting, previous != null));
            if (!Current() || Route(previous, saved, empty: meetings.Count == 0, manual: manual) == DialogRoute.None) return;
            Show(owner, settings(), saved, manual, meetings, Current, dataDirectory);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException)
        { if (owner.IsVisible) MessageBox.Show(owner, T("Could not update archive delivery.", "Не удалось обновить отправку архива.")); }
    }

    private static void Show(Window owner, AppSettings settings, EventActionSettings action, bool manual,
        List<BackfillMeeting> meetings, Func<bool> current, string dataDirectory)
    {
        var dialog = new Window { Owner = owner, Title = Title, Width = 510, Height = 600, MinWidth = 340,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        JournalStyle.ApplyDialog(dialog, settings.InterfaceTheme);
        var body = new StackPanel { Margin = new Thickness(16) };
        dialog.Content = new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        body.Children.Add(Ui.Title(action.Name));
        body.Children.Add(Ui.Detail(action.Webhook?.Url ?? action.Script));
        var sections = action.BackfillSections.Select(s => s switch {
            "metadata" => T("Metadata", "Метаданные"), "summary" => T("Summary", "Сводка"),
            "transcript" => T("Transcript", "Расшифровка"), "speakers" => T("Speakers", "Говорящие"),
            "details" => T("Extended metadata", "Подробные метаданные"),
            "calendar" => T("Calendar and link", "Календарь и ссылка"),
            "participants" => T("Invitees and emails", "Участники и почта"), _ => s });
        body.Children.Add(Ui.Detail(action.Webhook == null ? T("Meeting folder", "Папка встречи") :
            string.Join(" · ", sections.DefaultIfEmpty(T("No sections", "Без разделов")))));
        string[] labels = [T("24 hours","24 часа"), T("7 days","7 дней"), T("30 days","30 дней"),
            T("90 days","90 дней"), T("Since","С даты"), T("All time","За всё время")];
        var period = new ComboBox { ItemsSource = labels, SelectedIndex = 1 };
        AutomationProperties.SetName(period, T("Recording period","Период записи"));
        var date = new DatePicker { SelectedDate = DateTime.Today, DisplayDateEnd = DateTime.Today, Visibility = Visibility.Collapsed };
        AutomationProperties.SetName(date, labels[4]);
        var repeat = new CheckBox { Content = T("Send again","Отправить повторно") };
        var totals = Ui.Detail("");
        var checklist = new StackPanel();
        var search = new TextBox();
        AutomationProperties.SetName(search, T("Search by title","Поиск по названию"));
        var list = new StackPanel();
        var cancel = Ui.Button(manual ? T("Cancel","Отмена") : T("New recordings only","Только новые записи"), dialog.Close);
        cancel.IsCancel = true;
        var confirm = Ui.Button("", () => { }, accent: true);
        BackfillPreview? preview = null;
        HashSet<string> excluded = new(StringComparer.OrdinalIgnoreCase);
        int sequence = 0;
        var now = DateTimeOffset.UtcNow;
        void Populate()
        {
            list.Children.Clear();
            if (preview == null) return;
            foreach (var row in preview.Visible(search.Text))
            {
                var check = new CheckBox { Content = row.Title, IsChecked = !excluded.Contains(row.Id) };
                check.Click += (_, _) =>
                {
                    if (check.IsChecked == true) excluded.Remove(row.Id); else excluded.Add(row.Id);
                    Update(false);
                };
                list.Children.Add(check);
            }
        }
        async void Update(bool rebuild = true)
        {
            var request = ++sequence;
            confirm.IsEnabled = false;
            checklist.IsEnabled = false;
            var range = (BackfillPeriod)period.SelectedIndex;
            date.Visibility = range == BackfillPeriod.Since ? Visibility.Visible : Visibility.Collapsed;
            if (range == BackfillPeriod.Since && date.SelectedDate == null) { totals.Text = labels[4]; return; }
            var start = DateOnly.FromDateTime(date.SelectedDate ?? DateTime.Today);
            var again = repeat.IsChecked == true;
            var skip = excluded.ToArray();
            try
            {
                var next = await Task.Run(() => BackfillSelection.Preview(action, meetings, now,
                    new BackfillLedger(dataDirectory).Contains, range, again, skip, start));
                if (request != sequence || !dialog.IsVisible) return;
                preview = next;
                totals.Text = T($"Found {next.Found} · Sent {next.Sent} · Unavailable {next.Unavailable} · Selected meetings {next.MeetingCount}",
                    $"Найдено {next.Found} · Отправлено {next.Sent} · Без результатов {next.Unavailable} · Выбрано встреч {next.MeetingCount}");
                if (next.MissingDate > 0) totals.Text += T($"\nUndated, only in All time: {next.MissingDate}", $"\nБез даты, только за всё время: {next.MissingDate}");
                if (next.HistoryUnknown) totals.Text += T("\nEarlier deliveries may be missing from history. Duplicates are possible.", "\nИстория старых отправок может быть неполной. Возможны дубли.");
                if (!CanConfirm(next)) totals.Text += T("\nNo events selected. Check the period and selection.", "\nНет событий для отправки. Проверьте период и выбор встреч.");
                confirm.Content = T("Send ", "Отправить ") + Count(next.Events.Count);
                confirm.IsEnabled = CanConfirm(next);
                if (rebuild) Populate();
                checklist.IsEnabled = true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
            { if (request == sequence) totals.Text = T("Cannot read history", "Не удалось прочитать историю"); }
        }
        period.SelectionChanged += (_, _) => Update();
        date.SelectedDateChanged += (_, _) => Update();
        repeat.Click += (_, _) => Update();
        search.TextChanged += (_, _) => Populate();
        checklist.Children.Add(Ui.Detail(T("Search by title","Поиск по названию")));
        checklist.Children.Add(search);
        checklist.Children.Add(Ui.Button(T("Select all","Выбрать все"), () => { excluded.Clear(); Update(); }));
        checklist.Children.Add(Ui.Button(T("Deselect all","Снять выбор"), () =>
        { excluded.UnionWith(meetings.Select(m => m.Id)); Update(); }));
        checklist.Children.Add(new ScrollViewer { Content = list, MaxHeight = 170 });
        body.Children.Add(period);
        body.Children.Add(date);
        body.Children.Add(repeat);
        body.Children.Add(totals);
        body.Children.Add(new Expander { Header = T("Meetings","Встречи"), Content = checklist });
        body.Children.Add(cancel);
        body.Children.Add(confirm);
        confirm.Click += (_, _) =>
        {
            if (preview == null || !confirm.IsEnabled) return;
            if (!current()) { dialog.Close(); return; }
            var label = labels[period.SelectedIndex] + (period.SelectedIndex == 4 ? $" {date.SelectedDate:d}" : "");
            try
            {
                var id = new BackfillRunner(dataDirectory).Start(action, preview, repeatSent: repeat.IsChecked == true, period: label);
                dialog.Close();
                ShowDetails?.Invoke(id);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
            { MessageBox.Show(dialog, T("Cannot start delivery", "Не удалось начать отправку")); }
        };
        dialog.Loaded += (_, _) => Update();
        dialog.ShowDialog();
    }
}
