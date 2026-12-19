using System.Text.Json.Nodes;
using Verbemo.App;
using Verbemo.App.MCP;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;
using Xunit;

namespace Verbemo.Live.Tests;

public sealed class McpActionsTests
{
    [Fact]
    public void Credential_is_write_only_and_cannot_follow_a_changed_destination()
    {
        var first = Guid.NewGuid();
        var action = McpActions.Patch(new JsonObject { ["kind"]="webhook", ["name"]="Test",
            ["events"]=new JsonArray("summary.ready"), ["url"]="https://example.invalid/private",
            ["auth"]="header", ["secret"]="synthetic-secret" }, null, _ => first);
        var text = McpActions.Project(action).ToJsonString();
        Assert.DoesNotContain("synthetic-secret", text);
        Assert.DoesNotContain("private", text);
        Assert.DoesNotContain(first.ToString(), text);
        foreach (var key in new[] { "url", "field", "auth" })
            Assert.Throws<McpFailure>(() => McpActions.Patch(new JsonObject {
                [key]=key == "url" ? "https://example.invalid/other" : key == "auth" ? "basic" : "X-Test"
            }, action, _ => throw new InvalidOperationException()));
        var second = Guid.NewGuid();
        var rotated = McpActions.Patch(new JsonObject { ["secret"]="new" }, action, _ => second);
        Assert.Equal(second, rotated.Webhook!.Credential);
    }

    [Fact]
    public async Task Credential_rotation_and_deletion_use_the_isolated_platform_store()
    {
        var root = Directory.CreateTempSubdirectory("mcp-webhook-");
        var secrets = new SecretStore("Verbemo.Test/" + Guid.NewGuid() + "/");
        var keys = new List<string>();
        try
        {
            var store = new AppSettingsStore(Path.Combine(root.FullName, "config.json"), root.FullName);
            void Update(Action<AppSettings> change)
            {
                var settings = store.Load().Settings;
                change(settings);
                store.Save(settings);
            }
            Update(s => s.Mcp.AllowEventChanges = true);
            var service = new McpActions(store, secrets, new WebhookQueue(store, root.FullName), Update);
            var args = new JsonObject { ["kind"]="webhook", ["name"]="test", ["auth"]="header",
                ["url"]="https://example.invalid/hidden", ["events"]=new JsonArray("summary.ready") };
            string? id = null;
            foreach (var secret in new[] { "synthetic-first", "synthetic-next" })
            {
                args["secret"] = secret;
                var item = await service.Call(id == null ? "create_event_action" : "update_event_action", args, default);
                var key = WebhookClient.Key(Assert.Single(store.Load().Settings.EventActions).Webhook!.Credential!.Value);
                keys.Add(key);
                Assert.Equal(secret, secrets.GetStrict(key));
                var list = await service.Call("list_event_actions", new(), default);
                Assert.True(JsonNode.DeepEquals(item, Assert.Single(list["items"]!.AsArray())));
                Assert.DoesNotContain(secret, list.ToJsonString());
                Assert.DoesNotContain("hidden", list.ToJsonString());
                id = item["handler_id"]!.GetValue<string>();
                args = new JsonObject { ["handler_id"]=id };
            }
            Assert.NotEqual(keys[0], keys[1]);
            Assert.Null(secrets.GetStrict(keys[0]));
            await service.Call("delete_event_action", args, default);
            Assert.Null(secrets.GetStrict(keys[1]));
        }
        finally
        {
            foreach (var key in keys) secrets.Set(key, null);
            root.Delete(true);
        }
    }

    [Fact]
    public async Task Script_changes_require_live_permission()
    {
        var root = Directory.CreateTempSubdirectory("mcp-actions-");
        try
        {
            var store = new AppSettingsStore(Path.Combine(root.FullName, "config.json"), root.FullName);
            void Update(Action<AppSettings> change)
            {
                var settings = store.Load().Settings;
                change(settings);
                store.Save(settings);
            }
            var service = new McpActions(store, new SecretStore(Guid.NewGuid().ToString()), new WebhookQueue(store, root.FullName), Update);
            foreach (var pair in McpActions.Commands.Where(c => c.Value.Writes))
            {
                var error = await Assert.ThrowsAsync<McpFailure>(() => service.Call(pair.Key, new(), default));
                Assert.Equal("permission_denied", error.Code);
            }
            Update(s => s.Mcp.AllowEventChanges = true);
            var created = await service.Call("create_event_action", new() { ["kind"]="script", ["name"]="test",
                ["script"]=@"C:\QA\synthetic.cmd", ["events"]=new JsonArray("audio.saved") }, default);
            var id = created["handler_id"]!.GetValue<string>();
            Assert.False(created["enabled"]!.GetValue<bool>());
            await service.Call("update_event_action", new() { ["handler_id"]=id, ["enabled"]=true }, default);
            Assert.True(Assert.Single(store.Load().Settings.EventActions).Enabled);
            Update(s => s.Mcp.AllowEventChanges = false);
            await Assert.ThrowsAsync<McpFailure>(() => service.Call("delete_event_action", new() { ["handler_id"]=id }, default));
            Update(s => s.Mcp.AllowEventChanges = true);
            await service.Call("delete_event_action", new() { ["handler_id"]=id }, default);
            Assert.Empty(store.Load().Settings.EventActions);
        }
        finally { root.Delete(true); }
    }
}
