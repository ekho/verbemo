using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Windows.UI.Notifications;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class BackfillSummary(BackfillRun run)
{
    private int Count(BackfillState state) => run.Items.Count(item => item.State == state);
    internal bool NeedsRefresh => (run.Active && !run.Paused) || Count(BackfillState.Sending) > 0;
    internal IEnumerable<BackfillPause> VisiblePauses => run.Active && !run.Cancelled ? run.Pauses : [];
    internal int Success => Count(BackfillState.Success);
    internal int Unknown => Count(BackfillState.Unknown);
    internal int Cancelled => Count(BackfillState.Cancelled);
    internal int Failed => Count(BackfillState.Failed);
    internal int Remaining => Count(BackfillState.Pending) + Count(BackfillState.Sending);
    public override string ToString() =>
        T("Sent", "Отправлено") + $" {Success} · " + T("Failed", "Ошибок") + $" {Failed} · " +
        T("Remaining", "Осталось") + $" {Remaining}\n" + T("Skipped", "Пропущено") +
        $" {Count(BackfillState.Skipped)} · " + T("Cancelled", "Отменено") + $" {Cancelled} · " +
        T("Unknown", "Результат неизвестен") + $" {Unknown}";
}

// One background loop per confirmed run. A wake racing loop exit must not be lost.
internal sealed class BackfillWorker(VerbemoRuntime runtime, CancellationToken token)
{
    private readonly BackfillRunner runner = new(runtime.DataDirectory);
    private readonly Dictionary<Guid, bool> workers = [];
    private readonly TaskCompletionSource ready = new(TaskCreationOptions.RunContinuationsAsynchronously);

    internal void Start() => _ = Task.Run(() =>
    {
        try
        {
            runner.Recover();
            var runs = runner.Runs();
            ready.SetResult();
            foreach (var run in runs.Where(r => r.Active || !r.CompletionHandled)) Wake(run.Id);
        }
        catch (Exception ex) { ready.TrySetCanceled(); Trace.WriteLine(ex); }
    });

    internal void Wake(Guid id)
    {
        lock (workers)
        {
            if (!workers.TryAdd(id, false)) { workers[id] = true; return; }
        }
        _ = Task.Run(async () =>
        {
            try
            {
                await ready.Task.WaitAsync(token);
                await Process(id);
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested || ready.Task.IsCanceled) { }
            catch (Exception ex) { Trace.WriteLine(ex); }
            finally
            {
                lock (workers)
                    if (workers.Remove(id, out var again) && again && !token.IsCancellationRequested) Wake(id);
            }
        });
    }

    private void Notify(BackfillRun run)
    {
        var title = T("Archive","Архив") + " · " + run.Name;
        var body = new BackfillSummary(run).ToString();
        if (runtime.Settings.TrayIcon)
        {
            runtime.Notify(title, body, NotificationKind.Information);
            return;
        }

        // Without a tray icon, ask Windows directly. An unregistered portable
        // build or denied permission can suppress this. Processing keeps totals.
        try
        {
            var notifier = ToastNotificationManager.CreateToastNotifier("Verbemo");
            if (notifier.Setting != NotificationSetting.Enabled) return;
            var xml = ToastNotificationManager.GetTemplateContent(ToastTemplateType.ToastText02);
            var text = xml.GetElementsByTagName("text");
            text[0].InnerText = title;
            text[1].InnerText = body;
            notifier.Show(new ToastNotification(xml));
        }
        catch (Exception ex) { Trace.WriteLine(ex); }
    }

    private async Task Process(Guid id)
    {
        var queue = runtime.Webhooks;
        while (!token.IsCancellationRequested)
        {
            var run = runner.Read(id);
            if (!run.Active)
            {
                var app = Application.Current;
                if (app == null) return;
                var foreground = await app.Dispatcher.InvokeAsync(() => app.Windows.OfType<Window>().Any(w => w.IsActive));
                if (runner.ClaimNotification(id, foreground))
                    await app.Dispatcher.InvokeAsync(() => Notify(run));
                return;
            }
            var action = queue.Settings().EventActions.SingleOrDefault(a => a.Id == run.ActionId);
            if (action == null) return;
            if (run.Pauses.Contains(BackfillPause.Disabled) && action.Enabled)
                run = runner.Transition(id, BackfillCommand.Enable);
            if (run.Paused) return;
            var delay = (run.NextAt ?? DateTimeOffset.MinValue) - DateTimeOffset.UtcNow;
            if (delay > TimeSpan.Zero) { await Task.Delay(delay, token); continue; }
            var sent = run.Webhook ? await queue.Step(id, action, runner)
                : await BackfillScript.Step(id, action, runner, () => queue.Settings());
            if (!sent) await Task.Delay(1000, token);
        }
    }
}

internal static class BackfillHistory
{
    private static string? Reason(string? value) => value switch
    {
        "expired" => T("Retry window expired", "Истекло время повторов"),
        "unsubscribed" => T("Event no longer selected", "Событие больше не выбрано"),
        "unavailable" => T("Data unavailable", "Данные недоступны"),
        "delivered" => T("Already sent", "Уже отправлено"),
        "authorization" => T("Authorization failed", "Ошибка доступа"),
        "retry stopped" => T("Retries stopped", "Повторы остановлены"),
        "Configuration" => T("Configuration error", "Ошибка настройки"),
        "timed out" => T("Timed out", "Превышено время ожидания"),
        "Launch failed" => T("Launch failed", "Не удалось запустить"),
        _ => value
    };

    internal static void Show(Window owner, VerbemoRuntime runtime, Guid? selected = null)
    {
        var runner = new BackfillRunner(runtime.DataDirectory);
        var dialog = new Window { Owner = owner, Title = T("Archive deliveries", "Отправка архива"),
            Width = 560, Height = 530, MinWidth = 390, MinHeight = 370, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        JournalStyle.ApplyDialog(dialog, runtime.Settings.InterfaceTheme);
        var layout = new DockPanel { Margin = new Thickness(14) };
        dialog.Content = layout;
        var picker = new ComboBox();
        System.Windows.Automation.AutomationProperties.SetName(picker, T("Run","Запуск"));
        DockPanel.SetDock(picker, Dock.Top);
        layout.Children.Add(picker);
        var close = Ui.Button(T("Close","Закрыть"), dialog.Close);
        close.IsCancel = true;
        DockPanel.SetDock(close, Dock.Bottom);
        layout.Children.Add(close);
        var content = new StackPanel();
        layout.Children.Add(new ScrollViewer { Content = content });
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        var version = 0;
        string? previous = null;
        void Error()
        {
            content.Children.Clear();
            content.Children.Add(Ui.Detail(T("Could not load or update this run","Не удалось загрузить или изменить отправку")));
            previous = null;
        }
        async Task Update()
        {
            if (picker.SelectedItem is not ComboBoxItem { Tag: Guid id }) return;
            var request = ++version;
            try
            {
                var run = await Task.Run(() => runner.Read(id));
                if (request != version) return;
                var summary = new BackfillSummary(run);
                var state = $"{id} {summary} {string.Join(",", run.Pauses)} {run.Cancelled} {run.Items.Sum(i => i.Attempts)} {run.Items.Any(i => i.State == BackfillState.Sending)}";
                if (previous == state) return;
                previous = state;
                timer.Stop();
                content.Children.Clear();
                content.Children.Add(Ui.Title(run.Name + " · " + run.Period));
                content.Children.Add(Ui.Detail(summary.ToString()));
                var progress = new ProgressBar { Height = 8, Maximum = Math.Max(1, run.Items.Count), Value = run.Items.Count - summary.Remaining };
                System.Windows.Automation.AutomationProperties.SetName(progress, T("Progress","Выполнено"));
                content.Children.Add(progress);
                foreach (var pause in summary.VisiblePauses) content.Children.Add(Ui.Detail(pause switch
                {
                    BackfillPause.Authorization => T("Check credentials before resuming","Проверьте доступ перед продолжением"),
                    BackfillPause.Disabled => T("Action disabled","Действие выключено"),
                    BackfillPause.Review => T("Check permissions and selected data before resuming","Проверьте разрешения и состав данных перед продолжением"),
                    BackfillPause.Recipient => T("Confirm recipient in action settings","Подтвердите получателя в настройках действия"),
                    _ => T("Paused","Приостановлено")
                }));
                var controls = new WrapPanel();
                content.Children.Add(controls);
                async void Change(BackfillCommand command, Guid? delivery = null)
                {
                    if (!run.Webhook && (command is BackfillCommand.RetryFailed or BackfillCommand.Retry) &&
                        MessageBox.Show(dialog, T("Files may have changed. Repeating the script can duplicate its effects. Continue?",
                            "Файлы могли измениться. Скрипт может повторить уже выполненные действия. Продолжить?"),
                            dialog.Title, MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
                    try
                    {
                        var changed = await Task.Run(() => runner.Transition(id, command, deliveryId: delivery));
                        if ((command is BackfillCommand.RetryFailed or BackfillCommand.Retry) && !changed.Active)
                            MessageBox.Show(dialog, T("Finish the other run first.","Сначала завершите другую отправку."));
                        runtime.Archive.Wake(id);
                        await Update();
                    }
                    catch (Exception) { Error(); }
                }
                if (run.Active && !run.Cancelled)
                {
                    if (!run.Paused) controls.Children.Add(Ui.Button(T("Pause","Пауза"), () => Change(BackfillCommand.Pause)));
                    else if (!run.Pauses.Overlaps([BackfillPause.Disabled, BackfillPause.Recipient]))
                        controls.Children.Add(Ui.Button(T("Resume","Продолжить"), () => Change(BackfillCommand.Resume)));
                    controls.Children.Add(Ui.Button(T("Cancel delivery","Отменить отправку"), () => Change(BackfillCommand.Cancel)));
                }
                if (!run.Active && !run.Cancelled && summary.Failed > 0)
                    controls.Children.Add(Ui.Button(T("Retry failed","Повторить неудачные"), () => Change(BackfillCommand.RetryFailed)));
                foreach (var item in run.Items)
                {
                    var name = Path.GetFileName(item.Key.Meeting) + " · " + item.Key.Event;
                    var status = item.State switch
                    {
                        BackfillState.Pending => T("Pending","Ожидает"),
                        BackfillState.Sending => T("Sending","Отправка"),
                        BackfillState.Success => T("Sent","Отправлено"),
                        BackfillState.Failed => T("Failed","Ошибка"),
                        BackfillState.Skipped => T("Skipped","Пропущено"),
                        BackfillState.Cancelled => T("Cancelled","Отменено"),
                        _ => T("Result unknown","Результат неизвестен")
                    };
                    content.Children.Add(Ui.Detail(name + " · " + status + " " + Reason(item.Reason)));
                    if (!run.Cancelled && item.State is BackfillState.Failed or BackfillState.Unknown)
                    {
                        var retry = Ui.Button(T("Retry","Повторить"), () => Change(BackfillCommand.Retry, item.DeliveryId));
                        System.Windows.Automation.AutomationProperties.SetName(retry, retry.Content + " " + name);
                        content.Children.Add(retry);
                    }
                }
                if (summary.NeedsRefresh && dialog.IsVisible) timer.Start();
            }
            catch (Exception) { Error(); }
        }
        picker.SelectionChanged += async (_, _) => { timer.Stop(); await Update(); };
        timer.Tick += async (_, _) => await Update();
        dialog.Loaded += async (_, _) =>
        {
            try
            {
                var runs = await Task.Run(runner.Runs);
                foreach (var run in runs) picker.Items.Add(new ComboBoxItem
                    { Tag = run.Id, Content = $"{run.Name} · {run.Period} · {run.Started.LocalDateTime:g}" });
                if (runs.Count == 0) content.Children.Add(Ui.Detail(T("No deliveries","Нет отправок")));
                else picker.SelectedIndex = Math.Max(0, runs.FindIndex(run => run.Id == selected));
            }
            catch (Exception) { Error(); }
        };
        try { dialog.ShowDialog(); }
        finally { timer.Stop(); }
    }
}
