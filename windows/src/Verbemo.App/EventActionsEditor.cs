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

    internal EventActionsEditor(Func<AppSettings> settings, Func<Action<List<EventActionSettings>>, bool> save)
    {
        this.settings = settings;
        this.save = save;
    }

    private string Example(string script) =>
        $"\"{script}\" {T("<event code>", "<код события>")} \"{Path.Combine(settings().RecordingsDirectory, T("<record folder>", "<папка записи>"))}\"";

    private EventActionSettings[] displayed = [];
    private string? displayedExample;
    private static bool SameAction(EventActionSettings a, EventActionSettings b) =>
        a.Name == b.Name && a.Script == b.Script && a.Enabled == b.Enabled && a.Events.SequenceEqual(b.Events);

    internal void Refresh()
    {
        var actions = settings().EventActions.ToArray();
        var example = Example(@"C:\path\to\script.cmd");
        if (Children.Count > 0 && displayedExample == example && actions.Length == displayed.Length && actions.Zip(displayed).All(pair => SameAction(pair.First, pair.Second))) return;
        displayed = actions;
        displayedExample = example;
        Children.Clear();
        foreach (var action in actions)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal };
            var title = string.Join(" · ", events.Where(e => action.Events.Contains(e.Code)).Select(e => e.Title));
            var edit = Ui.Button(action.Name, () => Edit(action));
            edit.Content = new TextBlock { Text = action.Name + Environment.NewLine + title, TextWrapping = TextWrapping.Wrap, MaxWidth = 280 };
            row.Children.Add(edit);
            var toggle = Ui.Switch(action.Name);
            toggle.IsChecked = action.Enabled;
            toggle.Click += (_, _) => Replace(action, new EventActionSettings { Name = action.Name, Script = action.Script, Events = action.Events, Enabled = toggle.IsChecked == true });
            row.Children.Add(toggle);
            var remove = Ui.Button("🗑", () => Remove(action, Window.GetWindow(this)));
            AutomationProperties.SetName(remove, T("Delete action", "Удалить действие") + " «" + action.Name + "»");
            row.Children.Add(remove);
            Children.Add(row);
        }
        Children.Add(Ui.Button(T("Add action","Добавить действие"), () => Edit(null)));
        var sample = Ui.Detail(example);
        sample.FontFamily = new FontFamily("Consolas");
        Children.Add(new Expander { Header = T("What the script receives", "Что получает скрипт"), Content = sample });
    }

    private bool Replace(EventActionSettings? previous, EventActionSettings? next)
    {
        var index = previous is null ? -1 : Array.FindIndex(displayed, action => ReferenceEquals(action, previous));
        return save(list =>
        {
            if (previous is null && next is not null) { list.Add(next); return; }
            if (previous is null || index < 0 || index >= list.Count ||
                !SameAction(previous, list[index]))
                throw new InvalidOperationException(T("This action changed. Reopen it to edit the current settings.",
                    "Действие изменилось. Откройте его заново, чтобы изменить текущие настройки."));
            if (next is null) list.RemoveAt(index); else list[index] = next;
        });
    }

    private bool Remove(EventActionSettings action, Window owner)
    {
        if (MessageBox.Show(owner, T("Delete action", "Удалить действие") + " «" + action.Name + "»?",
            T("Delete action", "Удалить действие"), MessageBoxButton.YesNo, MessageBoxImage.Question,
            MessageBoxResult.No) != MessageBoxResult.Yes) return false;
        return Replace(action, null);
    }

    private void Edit(EventActionSettings? previous)
    {
        var dialog = new Window { Owner = Window.GetWindow(this), Width = 500, Height = 680,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Title = previous is null ? T("New action","Новое действие") : T("Edit action","Редактировать действие") };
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
        body.Children.Add(Ui.Title(T("Script path","Путь к скрипту")));
        body.Children.Add(pathField);
        body.Children.Add(Ui.Title(T("Run for events","Вызывать при событиях")));
        var choices = new List<CheckBox>();
        foreach (var e in events)
        {
            var box = new CheckBox { Content = e.Title + " · " + e.Code, Tag = e.Code,
                Margin = new Thickness(0,4,0,4), IsChecked = previous?.Events.Contains(e.Code) == true };
            body.Children.Add(box);
            choices.Add(box);
        }
        body.Children.Add(Ui.Title(T("Example","Пример вызова")));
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
        if (previous is not null) body.Children.Add(Ui.Button(T("Delete action…","Удалить действие…"), () => { if (Remove(previous, dialog)) dialog.Close(); }));
        var cancel = Ui.Button(T("Cancel","Отмена"), dialog.Close);
        cancel.IsCancel = true;
        body.Children.Add(cancel);
        var apply = Ui.Button(T("Save","Сохранить"), () =>
        {
            if (Replace(previous, new EventActionSettings { Name = name.Text.Trim(), Script = path.Text.Trim(),
                Events = choices.Where(b => b.IsChecked == true).Select(b => (string)b.Tag).ToList(), Enabled = enabled.IsChecked == true })) dialog.Close();
        }, accent: true);
        void Validate() => apply.IsEnabled = !string.IsNullOrWhiteSpace(name.Text) && !string.IsNullOrWhiteSpace(path.Text) && choices.Any(b => b.IsChecked == true);
        name.TextChanged += (_, _) => Validate();
        path.TextChanged += (_, _) => Validate();
        foreach (var box in choices) box.Click += (_, _) => Validate();
        Validate();
        body.Children.Add(apply);
        dialog.Loaded += (_, _) => name.Focus();
        dialog.ShowDialog();
    }
}
