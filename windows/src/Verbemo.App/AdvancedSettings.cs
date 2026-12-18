using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Verbemo.Core.Configuration;
using Verbemo.Core.Processing;
using static Verbemo.Core.Localization.Localized;
using CheckBox = System.Windows.Controls.CheckBox;
using ComboBox = System.Windows.Controls.ComboBox;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using TextBox = System.Windows.Controls.TextBox;

namespace Verbemo.App;

/// <summary>
/// Every setting setup does not ask, drawn from <see cref="SettingsSchema"/>: the
/// window holds no list of its own, so the two cannot drift. Each row is a label,
/// its control, and one line saying what it does; an empty field shows in grey
/// what happens when nothing is set.
/// </summary>
/// <remarks>
/// A value equal to its default is cleared rather than written, and an emptied
/// field means "unset": config.json then reads as the list of the person's own
/// decisions, and a default that improves in a later version still reaches them.
/// </remarks>
internal sealed class AdvancedSettings
{
    private readonly VerbemoRuntime runtime;
    private readonly List<Action> refreshers = [];
    private bool refreshing;

    public StackPanel View { get; } = new() { Margin = new Thickness(Ui.Gutter, 20, Ui.Gutter, 16), MaxWidth = 860, HorizontalAlignment = HorizontalAlignment.Left };

    public AdvancedSettings(VerbemoRuntime runtime, IEnumerable<SettingEntry>? entries = null)
    {
        this.runtime = runtime;
        foreach (var section in entries is null ? SettingsSchema.AdvancedSections : new[] { new SettingSection("", entries.ToArray()) })
        {
            var heading = Ui.Heading(section.Title);
            heading.FontSize = 16;
            heading.Margin = new Thickness(0, View.Children.Count == 0 ? 0 : 20, 0, 4);
            if (section.Title.Length > 0) View.Children.Add(heading);
            foreach (var entry in section.Entries) View.Children.Add(Row(entry));
        }
        runtime.SettingsChanged += OnSettingsChanged;
        Refresh();
    }

    public void Detach() => runtime.SettingsChanged -= OnSettingsChanged;

    private void OnSettingsChanged(object? sender, EventArgs e) => View.Dispatcher.InvokeAsync(Refresh);

    private void Refresh()
    {
        refreshing = true;
        try { foreach (var refresh in refreshers) refresh(); }
        finally { refreshing = false; }
    }

    private Grid Row(SettingEntry entry)
    {
        var grid = new Grid { Margin = new Thickness(0, 12, 0, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.RowDefinitions.Add(new RowDefinition());
        grid.RowDefinitions.Add(new RowDefinition());
        grid.RowDefinitions.Add(new RowDefinition());

        var label = Ui.Title(entry.Label);
        label.Margin = new Thickness(0, 4, 16, 0);
        grid.Children.Add(label);

        var control = Control(entry);
        if (entry.Kind is SettingKind.Toggle or SettingKind.Choice) control.HorizontalAlignment = HorizontalAlignment.Left;
        Grid.SetRow(control, 1);
        grid.Children.Add(control);

        var help = Ui.Detail(entry.NeedsRestart
            ? entry.Help + " " + T("Takes effect at the next launch.", "Подействует при следующем запуске.")
            : entry.Help);
        help.MaxWidth = 600;
        help.HorizontalAlignment = HorizontalAlignment.Left;
        help.Margin = new Thickness(0, 4, 0, 0);
        Grid.SetRow(help, 2);
        if (entry.Path != "event_action_timeout_seconds") grid.Children.Add(help);
        return grid;
    }

    private FrameworkElement Control(SettingEntry entry) => entry.Kind switch
    {
        _ when entry.Path == "user_email" => Emails(entry),
        SettingKind.Toggle => Toggle(entry),
        SettingKind.Choice => Choice(entry),
        SettingKind.EventActions => ActionEditor(entry),
        _ => Text(entry),
    };

    private FrameworkElement Emails(SettingEntry entry)
    {
        var editor = new EmailAddressesEditor();
        editor.Save = addresses => Ui.TryUpdate(Ui.OwnerOf(View), () =>
            runtime.SetValue(entry.Path, JsonSerializer.SerializeToNode(addresses, AppSettings.JsonOptions)));
        refreshers.Add(() => editor.Show(runtime.Settings.UserEmails));
        return editor;
    }

    private FrameworkElement Toggle(SettingEntry entry)
    {
        var toggle = Ui.Switch(entry.Label);
        refreshers.Add(() => toggle.IsChecked = runtime.GetValue(entry.Path)?.GetValue<bool>() == true);
        toggle.Click += (_, _) => Commit(entry, JsonValue.Create(toggle.IsChecked == true));
        return toggle;
    }

    private FrameworkElement Choice(SettingEntry entry)
    {
        var combo = new ComboBox { MinWidth = 240, ItemsSource = entry.Options };
        if(entry.Path == "interface_theme")
        {
            combo.ItemsSource = new[] { (Value:"system",Label:T("System", "Системная")), (Value:"light",Label:T("Light", "Светлая")), (Value:"dark",Label:T("Dark", "Тёмная")) }
                .Select(option => new ComboBoxItem { Content = option.Label, Tag = option.Value }).ToArray();
            refreshers.Add(() => combo.SelectedItem = combo.Items.Cast<ComboBoxItem>().FirstOrDefault(item => (string)item.Tag == runtime.Settings.InterfaceTheme));
            combo.SelectionChanged += (_, _) => { if(!refreshing && combo.SelectedItem is ComboBoxItem item) Commit(entry,JsonValue.Create((string)item.Tag)); };
            return combo;
        }
        System.Windows.Automation.AutomationProperties.SetName(combo, entry.Label);
        refreshers.Add(() => combo.SelectedItem = runtime.GetValue(entry.Path)?.ToString());
        combo.SelectionChanged += (_, _) =>
        {
            if (!refreshing && combo.SelectedItem is string value) Commit(entry, JsonValue.Create(value));
        };
        return combo;
    }

    private FrameworkElement Text(SettingEntry entry)
    {
        var multiline = entry.Kind is SettingKind.MultilineText or SettingKind.List;
        var (view, box) = Ui.Field(Placeholder(entry), entry.Kind == SettingKind.Number ? 140 : double.NaN, multiline);
        // Wide enough for a path or a URL, never wider than the column: a fixed
        // width ran past the window's right edge at 150% scaling.
        if (entry.Kind != SettingKind.Number) view.MaxWidth = multiline ? 520 : 420;
        if (entry.Kind == SettingKind.List) box.MinHeight = 90;
        System.Windows.Automation.AutomationProperties.SetName(box, entry.Label);
        if (entry.Path == "event_action_timeout_seconds")
        {
            var stack = new StackPanel();
            stack.Children.Add(view);
            var warning = Ui.Detail(entry.Help);
            stack.Children.Add(warning);
            void UpdateTimeout(bool persist)
            {
                var raw = box.Text;
                var valid = int.TryParse(raw, out var seconds) && raw.All(char.IsAsciiDigit) && seconds is >= 1 and <= 600;
                var invalid = raw.Length > 0 && !valid;
                var caution = valid && seconds > 20;
                warning.Text = invalid ? T("Enter a whole number from 1 to 600.", "Введите целое число от 1 до 600.")
                    : entry.Help;
                if (invalid || caution)
                {
                    warning.SetResourceReference(TextBlock.ForegroundProperty, Ui.Caution);
                    box.SetResourceReference(System.Windows.Controls.Control.BorderBrushProperty, Ui.Caution);
                }
                else
                {
                    warning.ClearValue(TextBlock.ForegroundProperty);
                    box.ClearValue(System.Windows.Controls.Control.BorderBrushProperty);
                }
                if (persist && !invalid) Commit(entry, valid && seconds != 5 ? JsonValue.Create(seconds) : null);
            }
            box.TextChanged += (_, _) => UpdateTimeout(!refreshing);
            refreshers.Add(() => { if (!box.IsKeyboardFocusWithin) box.Text = Display(entry, runtime.GetValue(entry.Path)); });
            return stack;
        }
        refreshers.Add(() =>
        {
            if (box.IsKeyboardFocusWithin) return;
            var value = runtime.GetValue(entry.Path);
            box.Text = Display(entry, value);
        });
        void Leave()
        {
            if (refreshing) return;
            var stored = Display(entry, runtime.GetValue(entry.Path));
            if (box.Text == stored) return;
            switch (Resolve(entry, box.Text))
            {
                case (true, JsonValue { } server) when KeyRouting.ServerSettings.Contains(entry.Path)
                                                     && !KeyRouting.AcceptableServer(server.ToString()):
                    SetupForm.RefuseServer(Ui.OwnerOf(View));
                    box.Text = stored;
                    break;
                case (true, var value):
                    Commit(entry, value);
                    break;
                default:
                    box.Text = stored;
                    break;
            }
        }
        box.LostKeyboardFocus += (_, _) => Leave();
        if (!multiline) box.KeyDown += (_, args) => { if (args.Key == Key.Enter) Leave(); };
        return view;
    }

    private FrameworkElement ActionEditor(SettingEntry entry)
    {
        var editor = new EventActionsEditor(() => runtime.Settings,
            change => Ui.TryUpdate(Ui.OwnerOf(View), () => runtime.Update(target => change(target.EventActions))), runtime.Deletions.IsPending, runtime.DataDirectory);
        refreshers.Add(editor.Refresh);
        return editor;
    }

    private string Placeholder(SettingEntry entry) => runtime.DescribeDefault(entry);

    /// <summary>What the field shows: nothing when the value is the default, so the grey default can be read.</summary>
    private string Display(SettingEntry entry, JsonNode? value)
    {
        var fallback = runtime.DefaultFor(entry.Path);
        if (value is null || JsonNode.DeepEquals(value, fallback)) return "";
        return entry.Kind == SettingKind.List && value is JsonArray list
            ? string.Join(Environment.NewLine, list.Select(item => item?.ToString()))
            : value.ToString();
    }

    /// <summary>
    /// A control's contents in the schema's terms: a value to write, null to clear,
    /// or unusable — letters in a number field — which changes nothing.
    /// </summary>
    private static (bool Usable, JsonNode? Value) Resolve(SettingEntry entry, string raw)
    {
        var text = raw.Trim();
        switch (entry.Kind)
        {
            case SettingKind.Number:
                if (text.Length == 0) return (true, null);
                return int.TryParse(text, out var number) && number >= 0 ? (true, JsonValue.Create(number)) : (false, null);
            case SettingKind.List:
                var items = Lines(raw);
                return (true, items.Count == 0 ? null : new JsonArray([.. items.Select(item => (JsonNode)JsonValue.Create(item)!)]));
            default:
                return (true, text.Length == 0 ? null : JsonValue.Create(text));
        }
    }

    private static List<string> Lines(string text) =>
        text.Split(['\r', '\n', ','], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    private void Commit(SettingEntry entry, JsonNode? value)
    {
        if (!Ui.TryUpdate(Ui.OwnerOf(View), () => runtime.SetValue(entry.Path, value))) Refresh();
    }
}
