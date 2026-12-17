using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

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

    [Fact]
    public void Saved_native_action_receives_the_edited_meeting() => ApplicationWindowTests.OnSta(() =>
    {
        var root = Directory.CreateTempSubdirectory("verbemo-event-editor-").FullName;
        var store = new AppSettingsStore(Path.Combine(root, "config.json"), root);
        var settings = AppSettings.CreateConservative(root);
        settings.RecordingsDirectory = Path.Combine(root, "QA recordings");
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
        try
        {
            host.Show();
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
            var saved = Assert.Single(store.Load().Settings.EventActions);
            Assert.Equal(script, saved.Script);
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
