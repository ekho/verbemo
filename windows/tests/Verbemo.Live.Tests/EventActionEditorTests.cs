using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

// ApplicationWindow also installs the process-wide BackfillDialog.ShowDetails handler.
[CollectionDefinition("EventActionEditor", DisableParallelization = true)]
public sealed class EventActionEditorCollection { }

[Collection("EventActionEditor")]
public sealed class EventActionEditorTests
{
    [Theory]
    [InlineData("light")]
    [InlineData("dark")]
    public void Webhook_dialog_uses_journal_theme_and_saves_selection(string theme) => ApplicationWindowTests.OnSta(() =>
    {
        var settings = AppSettings.CreateConservative(Path.GetTempPath());
        settings.InterfaceTheme = theme;
        var editor = new EventActionsEditor(() => settings, update => { update(settings.EventActions); return true; });
        var host = new Window { Content = editor, Width = 430, Height = 480, ShowInTaskbar = false };
        Exception? error = null;
        try
        {
            host.Show();
            editor.Refresh();
            host.Dispatcher.BeginInvoke(DispatcherPriority.Background, () =>
            {
                var dialog = host.OwnedWindows.Cast<Window>().Single();
                try
                {
                    Assert.Same(dialog.Resources["JournalPaper"], dialog.Background);
                    Assert.Same(dialog.Resources["JournalInk"], dialog.Foreground);
                    var controls = Descendants(dialog.Content).ToArray();
                    var type = controls.OfType<ComboBox>().First();
                    type.SelectedIndex = 1;
                    var fields = controls.OfType<TextBox>().ToArray();
                    fields[0].Text = "n8n";
                    fields[2].Text = "https://example.invalid/qa";
                    var selected = controls.OfType<CheckBox>().Single(b => Equals(b.Tag, "summary.ready"));
                    selected.IsChecked = true;
                    selected.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
                    var save = controls.OfType<Button>().Last();
                    Assert.True(save.IsEnabled);
                    save.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
                catch (Exception ex) { error = ex; dialog.Close(); }
            });
            editor.Children.OfType<Button>().Single().RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert.Null(error);
            var saved = Assert.Single(settings.EventActions);
            Assert.Equal("https://example.invalid/qa", saved.Webhook?.Url);
            Assert.Equal("summary.ready", Assert.Single(saved.Events));
        }
        finally { host.Close(); }
    });

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void Saved_native_action_receives_the_edited_meeting(bool acceptArchive) => ApplicationWindowTests.OnSta(() =>
    {
        var root = Directory.CreateTempSubdirectory("verbemo-event-editor-").FullName;
        var store = new AppSettingsStore(Path.Combine(root, "config.json"), root);
        var settings = AppSettings.CreateConservative(root);
        settings.RecordingsDirectory = Path.Combine(root, "QA recordings");
        var otherReceipt = Path.Combine(root, "other.txt");
        if (acceptArchive)
        {
            var otherScript = Path.Combine(root, "other.cmd");
            File.WriteAllText(otherScript, "@echo off\r\n>>\"%~dp0other.txt\" echo %~1\r\n");
            settings.EventActions.Add(new EventActionSettings
                { Name = "Other", Script = otherScript, Events = ["meeting.updated"], Enabled = true });
        }
        File.WriteAllText(store.ConfigPath, JsonSerializer.Serialize(settings, AppSettings.JsonOptions));
        var runtime = (VerbemoRuntime)typeof(VerbemoRuntime).GetConstructors(BindingFlags.NonPublic | BindingFlags.Instance)
            .Single().Invoke([store, store.Load(), root]);
        var receipt = Path.Combine(root, "receipt.txt");
        var script = Path.Combine(root, "write receipt.cmd");
        File.WriteAllText(script, "@echo off\r\nif not exist \"%~2\\meta.json\" exit /b 9\r\n(echo %~1&echo %~2)> \"%~dp0receipt.tmp\"\r\nmove /y \"%~dp0receipt.tmp\" \"%~dp0receipt.txt\" > nul\r\n");
        var entry = SettingsSchema.Entries.Single(e => e.Path == "event_actions");
        var advanced = new AdvancedSettings(runtime, [entry]);
        var host = new Window { Content = advanced.View, Width = 480, Height = 520, ShowInTaskbar = false };
        Exception? error = null;
        var previousHandler = BackfillDialog.ShowDetails;
        var opened = new List<Guid>();
        try
        {
            if (acceptArchive)
            {
                runtime.Archive.Start();
                BackfillDialog.ShowDetails = id =>
                {
                    opened.Add(id);
                    runtime.Archive.Wake(id);
                };
            }
            host.Show();
            var existing = Directory.CreateDirectory(Path.Combine(settings.RecordingsDirectory, "older recording")).FullName;
            File.WriteAllText(Path.Combine(existing, "meta.json"), "{}");
            Verbemo.Core.Processing.TranscriptVersions.RecordBackfillRevision("meeting.updated", existing);
            if (acceptArchive)
            {
                var excluded = Directory.CreateDirectory(Path.Combine(settings.RecordingsDirectory, "excluded")).FullName;
                File.WriteAllText(Path.Combine(excluded, "meta.json"), "{}");
                Verbemo.Core.Processing.TranscriptVersions.RecordBackfillRevision("meeting.updated", excluded);
            }
            var add = Descendants(advanced.View).OfType<EventActionsEditor>().Single().Children.OfType<Button>().Single();
            host.Dispatcher.BeginInvoke(DispatcherPriority.Background, () =>
            {
                var dialog = host.OwnedWindows.Cast<Window>().Single();
                try
                {
                    var fields = Descendants(dialog.Content).OfType<TextBox>().ToArray();
                    fields[0].Text = "Journal";
                    fields[1].Text = script;
                    var events = Descendants(dialog.Content).OfType<CheckBox>().Where(b => b.Tag is string).ToArray();
                    Assert.Equal(8, events.Length);
                    var edited = events.Single(b => Equals(b.Tag, "meeting.updated"));
                    edited.IsChecked = true;
                    edited.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
                    var save = Descendants(dialog.Content).OfType<Button>().Last();
                    Assert.True(save.IsEnabled);
                    save.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                }
                catch (Exception ex) { error = ex; dialog.Close(); }
            });
            add.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert.Null(error);
            var actions = store.Load().Settings.EventActions;
            var saved = Assert.Single(actions, action => action.Script == script);
            Assert.Equal(script, saved.Script);
            bool dismissed = false;
            var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(20) };
            timer.Tick += (_, _) =>
            {
                var prompt = host.OwnedWindows.Cast<Window>().FirstOrDefault(w => w.Title == BackfillDialog.Title);
                if (prompt == null) return;
                timer.Stop();
                try
                {
                    var buttons = Descendants(prompt.Content).OfType<Button>().ToList();
                    Assert.False(buttons.Last().IsEnabled);
                    var controls = Descendants(prompt.Content).ToArray();
                    var checklist = Assert.IsType<StackPanel>(controls.OfType<Expander>().Single().Content);
                    controls.OfType<ComboBox>().Single().SelectedIndex = 5;
                    if (!checklist.IsEnabled) Assert.False(buttons.Last().IsEnabled);
                    ApplicationWindowTests.Until(() => checklist.IsEnabled);
                    Assert.True(buttons.Last().IsEnabled);
                    var boxes = Descendants(checklist).OfType<CheckBox>().ToList();
                    var meetingBox = acceptArchive ? boxes.Single(b => Equals(b.Content, "excluded")) : boxes.Single();
                    if (acceptArchive) Assert.True(boxes.Single(b => Equals(b.Content, "older recording")).IsChecked);
                    Assert.True(meetingBox.IsChecked);
                    meetingBox.IsChecked = false;
                    meetingBox.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
                    ApplicationWindowTests.Until(() => checklist.IsEnabled);
                    Assert.Equal(acceptArchive, buttons.Last().IsEnabled);
                    var decision = acceptArchive ? buttons.Last() : buttons.Single(b => b.IsCancel);
                    decision.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    dismissed = true;
                }
                catch (Exception ex) { error = ex; prompt.Close(); }
            };
            timer.Start();
            try { ApplicationWindowTests.Until(() => dismissed || error != null); }
            finally { timer.Stop(); }
            Assert.Null(error);
            Assert.True(saved.Enabled);
            var runner = new BackfillRunner(root);
            if (acceptArchive)
            {
                var other = Assert.Single(actions, action => action.Id != saved.Id);
                Assert.True(other.Enabled);
                Assert.Contains("meeting.updated", other.Events);
                var id = Assert.Single(opened);
                ApplicationWindowTests.Until(() => !runner.Read(id).Active);
                var run = Assert.Single(runner.Runs());
                Assert.Equal(saved.Id, run.ActionId);
                var item = Assert.Single(run.Items);
                Assert.Equal(BackfillState.Success, item.State);
                Assert.Equal(1, item.Attempts);
                Assert.Equal(existing, item.Key.Meeting);
                Assert.Equal(new[] { "meeting.updated", existing }, File.ReadAllLines(receipt));
                Assert.False(File.Exists(otherReceipt));
                return;
            }
            Assert.Empty(runner.Runs());
            var meeting = Directory.CreateDirectory(Path.Combine(settings.RecordingsDirectory, "meeting one")).FullName;
            File.WriteAllText(Path.Combine(meeting, "meta.json"), "{}");
            var rename = runtime.RenameSessionAsync(meeting, "Edited title");
            ApplicationWindowTests.Until(() => rename.IsCompleted);
            rename.GetAwaiter().GetResult();
            ApplicationWindowTests.Until(() => File.Exists(receipt));
            Assert.Equal(new[] { "meeting.updated", meeting }, File.ReadAllLines(receipt));
        }
        finally
        {
            BackfillDialog.ShowDetails = previousHandler;
            host.Close();
            advanced.Detach();
            runtime.DisposeAsync().AsTask().GetAwaiter().GetResult();
            Directory.Delete(root, true);
        }
    });

    private static IEnumerable<DependencyObject> Descendants(object? element)
    {
        if (element is not DependencyObject parent) yield break;
        yield return parent;
        foreach (var child in LogicalTreeHelper.GetChildren(parent))
            foreach (var descendant in Descendants(child)) yield return descendant;
    }
}
