using Verbemo.App;
using Verbemo.Core.Configuration;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class BackfillDialogTests
{
    [Fact]
    public void RoutingAfterSave()
    {
        var action = new EventActionSettings { Script = "/tool", Enabled = true };
        var previous = new EventActionSettings { Script = "/tool", Enabled = false };
        Assert.Equal(DialogRoute.None, BackfillDialog.Route(null, null));
        Assert.Equal(DialogRoute.Offer, BackfillDialog.Route(null, action));
        Assert.Equal(DialogRoute.Offer, BackfillDialog.Route(previous, action));
        Assert.Equal(DialogRoute.None, BackfillDialog.Route(action, action));
        Assert.Equal(DialogRoute.Existing, BackfillDialog.Route(previous, action, active: true, empty: true));
        Assert.Equal(DialogRoute.None, BackfillDialog.Route(null, action, empty: true));
        Assert.Equal(DialogRoute.Offer, BackfillDialog.Route(action, action, manual: true, empty: true));
        Assert.False(BackfillDialog.CanConfirm(new()));
        previous.Enabled = true;
        previous.Script = "/old";
        Assert.Equal(DialogRoute.Offer, BackfillDialog.Route(previous, action));
        Assert.True(action.Enabled);
    }

    [Fact]
    public void RedirectPreservesPauseAndScope()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var runner = new BackfillRunner(root.FullName);
            var now = DateTimeOffset.UtcNow;
            var hook = new WebhookSettings(Guid.NewGuid(), "https://example.invalid");
            var action = new EventActionSettings { Webhook = hook, Events = ["meeting.created"], Enabled = true };
            var row = new BackfillMeeting("test", "", now, new() { ["meeting.created"] = "1" });
            var id = runner.Start(action, BackfillSelection.Preview(action, [row], now, _ => false));
            var changed = new EventActionSettings { Webhook = hook with { Summary = true }, Enabled = true, Events = action.Events };
            Assert.Equal(DialogRoute.Offer, BackfillDialog.Route(action, changed));
            Assert.Equal(DialogRoute.None, BackfillDialog.Route(changed, action));
            changed.Webhook = changed.Webhook with { Url = "https://new.invalid" };
            runner.Transition(id, BackfillCommand.Pause);
            runner.Transition(id, BackfillCommand.Recipient);
            var redirected = runner.Transition(id, BackfillCommand.Redirect, changed);
            Assert.Equal(BackfillPause.Manual, Assert.Single(redirected.Pauses));
            Assert.Equal(changed.RecipientFingerprint, redirected.Recipient);
            Assert.True(redirected.Items.Single().Key.Sections.SetEquals(action.BackfillSections));
            runner.Transition(id, BackfillCommand.Resume);
            Assert.NotNull(runner.Next(id, changed));
        }
        finally { root.Delete(true); }
    }
}
