using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Verbemo.Core.Configuration;
using static Verbemo.Core.Localization.Localized;
using CheckBox = System.Windows.Controls.CheckBox;
using MessageBox = System.Windows.MessageBox;
using Orientation = System.Windows.Controls.Orientation;
using FontFamily = System.Windows.Media.FontFamily;

namespace Verbemo.App;

internal sealed class EventActionsEditor : StackPanel
{
    private readonly Func<AppSettings> settings;
    private readonly Func<Action<List<EventActionSettings>>, bool> save;
    private readonly (string Code, string Title)[] events = [
        ("meeting.created", T("Meeting created","Встреча создана")),
        ("meeting.updated", T("Meeting edited","Встреча изменена")),
        ("meeting.before_delete", T("Before meeting deletion","Перед удалением встречи")),
        ("transcript.ready", T("Transcript ready","Расшифровка готова")),
        ("summary.ready", T("Summary ready","Сводка готова")),
        ("audio.saved", T("Audio saved","Аудио сохранено")),
        ("speakers.ready", T("Speakers separated","Говорящие разделены")),
        ("processing.failed", T("Processing failed","Ошибка обработки"))
    ];

    private readonly Func<string, bool> deleting;
    private readonly string dataDirectory;

    internal EventActionsEditor(Func<AppSettings> settings, Func<Action<List<EventActionSettings>>, bool> save,
        Func<string, bool>? deleting = null, string? dataDirectory = null)
    {
        this.settings = settings;
        this.save = save;
        this.deleting = deleting ?? (_ => false);
        this.dataDirectory = dataDirectory ?? MCP.McpProfile.Current().DataDirectory;
        Loaded += (_, _) => { displayed = []; Refresh(); };
    }

    private string Example(string script) =>
        $"\"{script}\" {T("<event code>", "<код события>")} \"{Path.Combine(settings().RecordingsDirectory, T("<record folder>", "<папка записи>"))}\"";

    private EventActionSettings[] displayed = [];
    internal static bool SameAction(EventActionSettings a, EventActionSettings b) =>
        a.Id == b.Id && a.BackfillRate == b.BackfillRate &&
        a.Webhook == b.Webhook && a.Name == b.Name && a.Script == b.Script && a.Enabled == b.Enabled && a.Events.SequenceEqual(b.Events);

    internal void Refresh()
    {
        var actions = settings().EventActions.ToArray();
        if (Children.Count > 0 && actions.Length == displayed.Length && actions.Zip(displayed).All(pair => SameAction(pair.First, pair.Second))) return;
        displayed = actions;
        Children.Clear();
        foreach (var action in actions)
        {
            var row = new WrapPanel { Orientation = Orientation.Horizontal };
            var title = string.Join(" · ", events.Where(e => action.Events.Contains(e.Code)).Select(e => e.Title));
            var edit = Ui.Button(action.Name, () => Edit(action));
            edit.Content = new TextBlock { Text = action.Name + Environment.NewLine + (action.Webhook is null ? T("Script", "Скрипт") : T("Webhook", "Вебхук")) + " · " + title, TextWrapping = TextWrapping.Wrap, MaxWidth = 280 };
            row.Children.Add(edit);
            var toggle = Ui.Switch(action.Name);
            toggle.IsChecked = action.Enabled;
            toggle.Click += (_, _) => { if (!Replace(action, new EventActionSettings { ScriptId = action.ScriptId, BackfillRate = action.BackfillRate,
                Name = action.Name, Webhook = action.Webhook, Script = action.Script, Events = action.Events, Enabled = toggle.IsChecked == true })) toggle.IsChecked = action.Enabled; };
            row.Children.Add(toggle);
            if (action.Enabled)
            {
                var menu = new ContextMenu();
                var send = new MenuItem { Header = T("Send existing recordings…", "Отправить существующие записи…") };
                send.Click += async (_, _) => await BackfillDialog.Open(Window.GetWindow(this), settings, action, action, deleting, dataDirectory, true);
                menu.Items.Add(send);
                var more = Ui.Button("…", () => menu.IsOpen = true);
                more.MinWidth = 34;
                more.ContextMenu = menu;
                menu.PlacementTarget = more;
                AutomationProperties.SetName(more, T("More actions", "Другие действия") + " " + action.Name);
                row.Children.Add(more);
            }
            var remove = Ui.Button("🗑", () => Remove(action, Window.GetWindow(this)));
            AutomationProperties.SetName(remove, T("Delete action", "Удалить действие") + " «" + action.Name + "»");
            remove.MinWidth = 34;
            row.Children.Add(remove);
            try
            {
                var latest = new BackfillRunner(dataDirectory).Runs().Where(r => r.ActionId == action.Id).MaxBy(r => (r.Active, r.Started));
                if (latest != null)
                {
                    var status = !latest.Active ? T("Finished","Завершено") :
                        latest.Paused ? T("Paused","Пауза") : T("Sending","Отправка");
                    var done = latest.Items.Count(item => item.State is not (BackfillState.Pending or BackfillState.Sending));
                    row.Children.Add(Ui.Button($"{status} · {done}/{latest.Items.Count} →", () => BackfillDialog.ShowDetails?.Invoke(latest.Id)));
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            { row.Children.Add(Ui.Detail(T("History unavailable","История недоступна"))); }
            Children.Add(row);
        }
        Children.Add(Ui.Button(T("Add action","Добавить действие"), () => Edit(null)));
    }

    private bool Replace(EventActionSettings? previous, EventActionSettings? next)
    {
        var owner = Window.GetWindow(this);
        var index = previous is null ? -1 : Array.FindIndex(displayed, action => ReferenceEquals(action, previous));
        var saved = save(list =>
        {
            if (previous is null && next is not null) { list.Add(next); return; }
            if (previous is null || index < 0 || index >= list.Count ||
                !SameAction(previous, list[index]))
                throw new InvalidOperationException(T("This action changed. Reopen it to edit the current settings.",
                    "Действие изменилось. Откройте его заново, чтобы изменить текущие настройки."));
            if (next is null) list.RemoveAt(index); else list[index] = next;
        });
        var unused = saved ? previous?.Webhook?.Credential : next?.Webhook?.Credential;
        if (unused is Guid id && previous?.Webhook?.Credential != next?.Webhook?.Credential)
        {
            try { new SecretStore(MCP.McpProfile.Current().CredentialPrefix).Set(WebhookClient.Key(id), null); }
            catch (System.ComponentModel.Win32Exception) { MessageBox.Show(T("Could not remove the old credential.", "Не удалось удалить прежний секрет.")); }
        }
        if (saved) _ = BackfillDialog.Open(owner, settings, previous, next, deleting, dataDirectory);
        return saved;
    }

    private bool Remove(EventActionSettings action, Window owner)
    {
        int count;
        try
        {
            count = new BackfillRunner(dataDirectory).Runs().Where(run => run.ActionId == action.Id)
                .Sum(run => run.Items.Count(item => item.State is BackfillState.Pending or BackfillState.Sending));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        { MessageBox.Show(owner, T("History unavailable","История недоступна")); return false; }
        if (MessageBox.Show(owner, T("Delete action", "Удалить действие") + " «" + action.Name + "»?\n" +
            T($"Outstanding submissions: {count}. Sent data cannot be recalled.",
              $"Незавершённых отправок: {count}. Переданные данные вернуть нельзя."),
            T("Delete action", "Удалить действие"), MessageBoxButton.YesNo, MessageBoxImage.Question,
            MessageBoxResult.No) != MessageBoxResult.Yes) return false;
        return Replace(action, null);
    }

    private void Edit(EventActionSettings? previous)
    {
        var dialog = new Window { Owner = Window.GetWindow(this), Width = 500, Height = 680,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Title = previous is null ? T("New action","Новое действие") : T("Edit action","Редактировать действие") };
        JournalStyle.ApplyDialog(dialog, settings().InterfaceTheme);
        var body = new StackPanel { Margin = new Thickness(16) };
        dialog.Content = new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var (nameField, name) = Ui.Field(T("Name", "Название"));
        var (pathField, path) = Ui.Field(T("Script path", "Путь к скрипту"));
        AutomationProperties.SetName(name, T("Name", "Название"));
        AutomationProperties.SetName(path, T("Script path", "Путь к скрипту"));
        name.Text = previous?.Name ?? "";
        path.Text = previous?.Script ?? "";
        body.Children.Add(Ui.Title(T("Name","Название")));
        body.Children.Add(nameField);
        var type = new ComboBox { ItemsSource = new[] { T("Script","Скрипт"), T("Webhook","Вебхук") },
            SelectedIndex = previous?.Webhook is null ? 0 : 1, IsEnabled = previous is null };
        AutomationProperties.SetName(type, T("Type","Тип"));
        body.Children.Add(type);
        var scriptTitle = Ui.Title(T("Script path","Путь к скрипту"));
        body.Children.Add(scriptTitle);
        body.Children.Add(pathField);
        var hookPanel = new StackPanel();
        body.Children.Add(hookPanel);
        var (urlField, url) = Ui.Field("https://…");
        AutomationProperties.SetName(url, "URL");
        url.Text = previous?.Webhook?.Url ?? "";
        hookPanel.Children.Add(urlField);
        hookPanel.Children.Add(Ui.Detail(T("Pending deliveries will use this URL.", "Ожидающие отправки уйдут на этот адрес.")));
        var id = previous?.Webhook?.Id ?? Guid.NewGuid();
        CheckBox Include(string title, bool selected)
        {
            var box = new CheckBox { Content = title, IsChecked = selected };
            hookPanel.Children.Add(box);
            return box;
        }
        hookPanel.Children.Add(Ui.Title(T("Include in webhook","Отправляемые данные")));
        var metadata = Include(T("Metadata","Метаданные"), previous?.Webhook?.Metadata ?? true);
        var transcript = Include(T("Transcript","Расшифровка"), previous?.Webhook?.Transcript == true);
        var summary = Include(T("Summary","Сводка"), previous?.Webhook?.Summary == true);
        var speakers = Include(T("Speakers","Говорящие"), previous?.Webhook?.Speakers == true);
        var calendar = Include(T("Calendar and link","Календарь и ссылка"), previous?.Webhook?.Calendar == true);
        var participants = Include(T("Invitees and emails","Участники и почта"), previous?.Webhook?.Participants == true);
        var details = Include(T("Extended metadata","Подробные метаданные"), previous?.Webhook?.Details == true);
        var modes = new[] { "none", "header", "basic" };
        var auth = new ComboBox { ItemsSource = new[] { T("None","Нет"), "Header Auth", "Basic Auth" },
            SelectedIndex = Array.IndexOf(modes, previous?.Webhook?.Auth ?? "none") };
        AutomationProperties.SetName(auth, T("Authentication","Авторизация"));
        hookPanel.Children.Add(auth);
        var field = new TextBox { Text = previous?.Webhook?.Field ?? "Authorization" };
        var secret = new PasswordBox();
        var caption = Ui.Detail("");
        hookPanel.Children.Add(caption);
        hookPanel.Children.Add(field);
        hookPanel.Children.Add(secret);
        AutomationProperties.SetName(secret, T("Secret","Секрет"));
        var credential = previous?.Webhook?.Credential;
        WebhookSettings? Hook() => type.SelectedIndex == 1 ? new(id, url.Text.Trim(), metadata.IsChecked == true,
            transcript.IsChecked == true, summary.IsChecked == true, speakers.IsChecked == true,
            auth.SelectedIndex < 0 ? "" : modes[auth.SelectedIndex], field.Text, credential,
            details.IsChecked == true, calendar.IsChecked == true, participants.IsChecked == true) : null;
        body.Children.Add(Ui.Title(T("Run for events","Вызывать при событиях")));
        var choices = new List<CheckBox>();
        foreach (var e in events)
        {
            var box = new CheckBox { Content = e.Title + " · " + e.Code, Tag = e.Code,
                Margin = new Thickness(0,4,0,4), IsChecked = previous?.Events.Contains(e.Code) == true };
            body.Children.Add(box);
            choices.Add(box);
        }
        var result = Ui.Detail("");
        var test = Ui.Button(T("Test webhook","Проверить вебхук"), () => { });
        test.Click += async (_, _) =>
        {
            if (Hook() is not { } hook) return;
            test.IsEnabled = false;
            result.Text = "";
            var clock = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                var code = choices.FirstOrDefault(b => b.IsChecked == true)?.Tag as string ?? "meeting.created";
                var bodyJson = WebhookClient.Snapshot(hook, code, Guid.NewGuid(), Guid.NewGuid(), DateTimeOffset.UtcNow, "", "", true);
                var response = await WebhookClient.Post(hook, bodyJson, secret.Password.Length == 0 ? null : secret.Password, true);
                result.Text = $"HTTP {response.Code} · {clock.ElapsedMilliseconds} ms\n{response.Preview}";
            }
            catch (Exception ex) when (ex is System.Net.Http.HttpRequestException or OperationCanceledException or InvalidOperationException or FormatException or IOException or ArgumentException)
            { result.Text = T("Check URL, network and credentials", "Проверьте URL, сеть и авторизацию"); }
            finally { test.IsEnabled = true; }
        };
        hookPanel.Children.Add(test);
        hookPanel.Children.Add(result);
        var exampleTitle = Ui.Title(T("Example","Пример вызова"));
        body.Children.Add(exampleTitle);
        var preview = Ui.Detail("");
        preview.FontFamily = new FontFamily("Consolas");
        void Preview() => preview.Text = Example(string.IsNullOrWhiteSpace(path.Text) ? @"C:\path\to\script.cmd" : path.Text.Trim());
        path.TextChanged += (_, _) => Preview();
        Preview();
        body.Children.Add(preview);
        var enabled = new CheckBox { IsChecked = previous?.Enabled ?? true };
        void Label() => enabled.Content = enabled.IsChecked == true ? T("Action enabled","Действие включено") : T("Action disabled","Действие выключено");
        enabled.Click += (_, _) => Label();
        Label();
        body.Children.Add(enabled);
        int[] rates = [1, 5, 10, 0];
        var rate = new ComboBox { ItemsSource = new[] { "1", "5", "10", T("Unlimited", "Без ограничения") },
            SelectedIndex = Math.Max(0, Array.IndexOf(rates, previous?.BackfillRate ?? 1)) };
        var rateLabel = T("Archive events per second","Событий архива в секунду");
        AutomationProperties.SetName(rate, rateLabel);
        body.Children.Add(new Expander { Header = T("Advanced","Дополнительно") + " · " + rateLabel, Content = rate });
        if (previous is not null) body.Children.Add(Ui.Button(T("Delete action…","Удалить действие…"), () => { if (Remove(previous, dialog)) dialog.Close(); }));
        var cancel = Ui.Button(T("Cancel","Отмена"), dialog.Close);
        cancel.IsCancel = true;
        body.Children.Add(cancel);
        var apply = Ui.Button(T("Save","Сохранить"), () =>
        {
            var hook = Hook();
            if (hook is { Auth: not "none" } && secret.Password.Length > 0)
            {
                var key = Guid.NewGuid();
                try { new SecretStore(MCP.McpProfile.Current().CredentialPrefix).Set(WebhookClient.Key(key), secret.Password); }
                catch (System.ComponentModel.Win32Exception) { MessageBox.Show(dialog, T("Cannot save secret", "Не удалось сохранить секрет")); return; }
                hook = hook with { Credential = key };
            }
            if (Replace(previous, new EventActionSettings { ScriptId = previous?.ScriptId ?? Guid.NewGuid(),
                BackfillRate = rates[rate.SelectedIndex], Name = name.Text.Trim(), Webhook = hook, Script = Hook() is null ? path.Text.Trim() : "",
                Events = choices.Where(b => b.IsChecked == true).Select(b => (string)b.Tag).ToList(), Enabled = enabled.IsChecked == true })) dialog.Close();
        }, accent: true);
        void Validate()
        {
            var hook = Hook();
            hookPanel.Visibility = hook is null ? Visibility.Collapsed : Visibility.Visible;
            pathField.Visibility = scriptTitle.Visibility = exampleTitle.Visibility = preview.Visibility =
                hook is null ? Visibility.Visible : Visibility.Collapsed;
            field.Visibility = secret.Visibility = caption.Visibility = auth.SelectedIndex > 0 ? Visibility.Visible : Visibility.Collapsed;
            var label = auth.SelectedIndex == 1 ? T("Header","Заголовок") : T("Username","Логин");
            AutomationProperties.SetName(field, label);
            caption.Text = label + (credential is null ? T(" and secret"," и секрет") : T(" · Blank keeps secret"," · Пустое поле сохранит секрет"));
            apply.IsEnabled = !string.IsNullOrWhiteSpace(name.Text) &&
                (hook is null ? !string.IsNullOrWhiteSpace(path.Text) : hook.Endpoint is not null && WebhookClient.ValidAuth(hook) &&
                    (hook.Auth == "none" || credential.HasValue || !string.IsNullOrWhiteSpace(secret.Password))) && choices.Any(b => b.IsChecked == true);
        }
        auth.SelectionChanged += (_, _) =>
        {
            credential = null;
            secret.Clear();
            field.Text = auth.SelectedIndex == 1 ? "Authorization" : "";
            Validate();
        };
        field.TextChanged += (_, _) => Validate();
        secret.PasswordChanged += (_, _) => Validate();
        type.SelectionChanged += (_, _) => Validate();
        url.TextChanged += (_, _) => Validate();
        name.TextChanged += (_, _) => Validate();
        path.TextChanged += (_, _) => Validate();
        foreach (var box in choices) box.Click += (_, _) => Validate();
        Validate();
        body.Children.Add(apply);
        dialog.Loaded += (_, _) => name.Focus();
        dialog.ShowDialog();
    }
}
