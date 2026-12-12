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
        var status = new StatusWindow(runtime, embedded: true);
        var host = new ApplicationWindow(runtime, status) { Width = 900, ShowInTaskbar = false };
        Exception? error = null;
        try
        {
            host.Show();
            var settingsButton = Descendants(host.Content).OfType<Button>()
                .Single(b => b.Content is string title && title.StartsWith("⚙", StringComparison.Ordinal));
            settingsButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            var menu = Descendants(host.Content).OfType<ComboBox>().Single(box =>
                box.Items.OfType<ComboBoxItem>().Any(item => Equals(item.Tag, ApplicationDestination.EventActions)));
            Assert.True(menu.IsVisible);
            menu.SelectedItem = menu.Items.OfType<ComboBoxItem>().Single(item => Equals(item.Tag, ApplicationDestination.EventActions));
            Assert.Equal(ApplicationDestination.EventActions, host.Navigation.Destination);
            var add = Descendants(host.Content).OfType<EventActionsEditor>().Single().Children.OfType<Button>().Single();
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
            host.AllowClose();
            host.Close();
            status.AllowClose();
            status.Close();
            runtime.DisposeAsync().AsTask().GetAwaiter().GetResult();
            // The journal can still be finishing a background metadata read after its window closes.
            ApplicationWindowTests.Until(() =>
            {
                try { Directory.Delete(root, true); return true; }
                catch (DirectoryNotFoundException) { return true; }
                catch (IOException) { return false; }
            });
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
