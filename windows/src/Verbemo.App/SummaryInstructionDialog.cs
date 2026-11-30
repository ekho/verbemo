using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Verbemo.Core.Localization.Localized;

namespace Verbemo.App;

internal sealed class SummaryInstructionDialog : Window
{
    internal string Instruction { get; private set; } = "";

    internal SummaryInstructionDialog(Window? owner, string theme)
    {
        Owner = owner;
        Title = T("Create a new summary", "Создать новую сводку");
        Width = Math.Min(460, SystemParameters.WorkArea.Width);
        SizeToContent = SizeToContent.Height;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ResizeMode = ResizeMode.NoResize;
        JournalStyle.Apply(this, theme);
        SetResourceReference(BackgroundProperty, "JournalPaper");
        var content = new StackPanel { Margin = new Thickness(20) };
        var field = new SummaryInstructionField(88);
        field.Margin = new Thickness(0, 0, 0, 14);
        content.Children.Add(field);
        var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var cancel = Ui.Button(T("Cancel", "Отмена"), () => DialogResult = false);
        cancel.IsCancel = true;
        cancel.Margin = new Thickness(0, 0, 8, 0);
        var create = Ui.Button(T("Create summary", "Создать сводку"), () =>
        {
            Instruction = field.Box.Text.Trim();
            DialogResult = true;
        }, accent: true);
        create.IsDefault = true;
        actions.Children.Add(cancel);
        actions.Children.Add(create);
        content.Children.Add(actions);
        Content = content;
        Loaded += (_, _) => field.Box.Focus();
    }
}

internal sealed class SummaryInstructionField : StackPanel
{
    internal TextBox Box { get; }

    internal SummaryInstructionField(double minHeight)
    {
        var label = T("Summary instructions (optional)", "Инструкция для сводки (необязательно)");
        Children.Add(Ui.Title(label));
        var field = Ui.Field(T("For example, omit the conversation about the weekend.",
            "Например, пропусти разговор о выходных."), multiline: true);
        Box = field.Box;
        Box.MinHeight = minHeight;
        Box.MaxHeight = 144;
        field.View.Margin = new Thickness(0, 4, 0, 0);
        AutomationProperties.SetName(Box, label);
        Children.Add(field.View);
    }
}
