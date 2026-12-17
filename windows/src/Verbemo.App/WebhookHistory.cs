using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal static class WebhookHistory
{
    internal static void Show(Window owner, VerbemoRuntime runtime)
    {
        var queue = runtime.Webhooks;
        var dialog = new Window { Owner = owner, Title = T("Webhook deliveries","Доставка вебхуков"),
            Width = 530, Height = 510, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        JournalStyle.ApplyDialog(dialog, runtime.Settings.InterfaceTheme);
        var body = new DockPanel { Margin = new Thickness(14) };
        dialog.Content = body;
        var labels = new Dictionary<string, string>
        {
            ["all"] = T("All","Все"), ["waiting"] = T("Pending","Ожидают"),
            ["delivered"] = T("Delivered","Доставлены"), ["failed"] = T("Failed","Ошибки"),
            ["cancelled"] = T("Cancelled","Отменены")
        };
        var filter = new ComboBox { ItemsSource = labels.Values, SelectedIndex = 0 };
        System.Windows.Automation.AutomationProperties.SetName(filter, T("Status","Статус"));
        DockPanel.SetDock(filter, Dock.Top);
        body.Children.Add(filter);
        var retention = new WrapPanel();
        var (field, days) = Ui.Field(T("History days (1–365)", "Хранить историю, дней (1–365)"));
        days.Text = queue.Retention.ToString();
        System.Windows.Automation.AutomationProperties.SetName(days, T("History days", "Дней хранения"));
        retention.Children.Add(field);
        retention.Children.Add(Ui.Button(T("Apply","Применить"), () =>
        {
            if (!int.TryParse(days.Text, out var value) || value is < 1 or > 365) { MessageBox.Show(dialog, "1–365"); return; }
            try { queue.Retention = value; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            { MessageBox.Show(dialog, T("Cannot save","Не удалось сохранить")); }
        }));
        DockPanel.SetDock(retention, Dock.Bottom);
        body.Children.Add(retention);
        var list = new StackPanel();
        body.Children.Add(new ScrollViewer { Content = list });
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        (WebhookDelivery Row, bool Running)[]? previous = null;
        void Change(Guid id, bool cancel)
        {
            if (!queue.Change(id, cancel)) MessageBox.Show(dialog, T("Could not save changes","Не удалось сохранить изменения"));
            Update();
        }
        void Update()
        {
            var key = labels.Keys.ElementAtOrDefault(filter.SelectedIndex);
            var rows = queue.History().Where(r => key == "all" || key == r.State).Select(r => (r, queue.IsActive(r.Id))).ToArray();
            if (previous != null && previous.SequenceEqual(rows)) return;
            previous = rows;
            list.Children.Clear();
            if (rows.Length == 0) list.Children.Add(Ui.Detail(T("No deliveries","Нет отправок")));
            var settings = queue.Settings();
            foreach (var (row, running) in rows)
            {
                var action = settings.EventActions.FirstOrDefault(a => a.Webhook?.Id == row.Handler);
                list.Children.Add(Ui.Title(Path.GetFileName(row.Meeting) + " → " + (action?.Name ?? "—")));
                list.Children.Add(Ui.Detail($"{row.Event} · {row.Created.LocalDateTime:g}"));
                var status = running ? T("Sending","Отправка") : labels.GetValueOrDefault(row.State, "—");
                var next = row.State != "waiting" || running ? "" : action?.Enabled == true
                    ? T(" · Next ", " · Далее ") + row.Next.LocalDateTime.ToString("g") : T(" · Paused", " · Приостановлено");
                list.Children.Add(Ui.Detail(status + T(" · Attempts ", " · Попыток ") + row.Attempts + " · " + row.Result + next));
                var buttons = new WrapPanel { IsEnabled = !running };
                var send = Ui.Button(T("Send now", "Отправить сейчас"), () => Change(row.Id, false));
                send.IsEnabled = action?.Enabled == true;
                buttons.Children.Add(send);
                if (row.State == "waiting") buttons.Children.Add(Ui.Button(T("Cancel","Отменить"), () => Change(row.Id, true)));
                list.Children.Add(buttons);
            }
        }
        filter.SelectionChanged += (_, _) => Update();
        timer.Tick += (_, _) => Update();
        Update();
        timer.Start();
        try { dialog.ShowDialog(); }
        finally { timer.Stop(); }
    }
}
