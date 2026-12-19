using System.Text.Json.Nodes;
using Verbemo.App;
using Verbemo.App.MCP;
using Verbemo.Core.Configuration;
using Verbemo.Core.MCP;
using Xunit;
using Verbemo.Core.Recording;

namespace Verbemo.Live.Tests;

public sealed class McpActionsTests
{
    [Theory]
    [InlineData(AutoRecordPhase.StandingDown, true, false, "waiting_for_call_end")]
    [InlineData(AutoRecordPhase.BackingOff, true, false, "retrying")]
    [InlineData(AutoRecordPhase.Watching, true, true, "monitor_failed")]
    [InlineData(AutoRecordPhase.Watching, false, false, "disabled")]
    public void Automation_reports_only_safe_codes(AutoRecordPhase phase, bool enabled, bool failed, string state)
        => Assert.Equal(state, McpStatus.Automation(phase, enabled, failed));

    [Fact]
    public async Task Journal_reserves_before_dispatch_and_never_replays_after_restart()
    {
        var home = Directory.CreateTempSubdirectory();
        try
        {
            var journal = new McpJournal(home.FullName);
            var key = Guid.NewGuid().ToString();
            var args = new McpArguments(new JsonObject { ["secret"] = "private-marker", ["idempotency_key"] = key });
            var gate = new TaskCompletionSource<JsonObject>(TaskCreationOptions.RunContinuationsAsynchronously);
            var first = journal.Run(home.FullName, "set_provider_secret", args, () => gate.Task);
            var busy = await journal.Run(home.FullName, "set_provider_secret", args, () => throw new InvalidOperationException());
            Assert.Equal("running", busy["receipt"]!["state"]!.GetValue<string>());
            gate.SetResult(new JsonObject { ["configured"] = true, ["private"] = "private-marker" });
            await first;
            var reopened = new McpJournal(home.FullName);
            var repeated = await reopened.Run(home.FullName, "set_provider_secret", args, () => throw new InvalidOperationException());
            Assert.True(repeated["duplicate"]!.GetValue<bool>());
            Assert.Equal("returned", repeated["receipt"]!["state"]!.GetValue<string>());
            var file = Assert.Single(home.GetFiles("*.json", SearchOption.AllDirectories));
            Assert.DoesNotContain("private-marker", await File.ReadAllTextAsync(file.FullName));
        }
        finally { home.Delete(true); }
    }

    [Fact]
    public async Task Probe_rejects_external_destinations_and_header_injection_before_network()
    {
        foreach (var (provider, secret) in new[] { ("https://example.invalid", "marker"), ("openai", "marker\nheader") })
        {
            var args = new McpArguments(new JsonObject { ["provider"] = provider, ["secret"] = secret });
            var error = await Assert.ThrowsAsync<McpFailure>(() => McpPreferences.CheckProvider(args, default));
            Assert.DoesNotContain("marker", error.Message);
        }
    }

    [Fact]
    public void Stage_lookup_hides_paths_and_settings_do_not_grant_access()
    {
        var runtime = new McpLibrary.Runtime(Path.GetTempPath(), processing:
            new Dictionary<string, IReadOnlyDictionary<string,string>> {
                ["private-name"] = new Dictionary<string,string> { ["summary"] = "running" } });
        var result = McpStatus.Call("list_jobs", new(new()), runtime, false, true, []);
        Assert.DoesNotContain("private-name", result.ToJsonString());
        var job = result["items"]![0]!;
        Assert.Equal("summary", job["stage"]!.GetValue<string>());
        var args = new McpArguments(new() { ["job_id"] = job["job_id"]!.DeepClone() });
        Assert.True(JsonNode.DeepEquals(job, McpStatus.Call("get_job", args, runtime, false, true, [])));
        foreach (var key in new[] { "mcp.token", "mcp.allow_event_changes", "event_actions", "summary.openai_base_url", "recordings_dir" })
            Assert.DoesNotContain(key, McpPreferences.Editable);
    }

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
    public async Task Archive_requires_fresh_single_use_confirmation()
    {
        var root = Directory.CreateTempSubdirectory("mcp-archive-");
        try
        {
            var store = new AppSettingsStore(Path.Combine(root.FullName, "config.json"), root.FullName);
            void Update(Action<AppSettings> change)
            {
                var settings = store.Load().Settings;
                change(settings);
                store.Save(settings);
            }
            var library = Path.Combine(root.FullName, "library");
            Directory.CreateDirectory(Path.Combine(library, "qa"));
            File.WriteAllText(Path.Combine(library, "qa", "meta.json"), """{"title":"Synthetic"}""");
            Update(s => { s.Mcp.AllowEventChanges = true; s.RecordingsDirectory = library; });
            var queue = new WebhookQueue(store, root.FullName);
            var woken = new List<Guid>();
            var service = new McpActions(store, new SecretStore(Guid.NewGuid().ToString()), queue, Update, wake: woken.Add);
            var item = await service.Call("create_event_action", new() { ["kind"]="webhook", ["name"]="test",
                ["url"]="https://example.invalid/private", ["events"]=new JsonArray("meeting.created"),
                ["enabled"]=true, ["backfill_rate"]=5 }, default);
            Assert.Equal(5, item["backfill_rate"]!.GetValue<int>());
            await service.Call("update_event_settings", new() { ["retention_days"]=12 }, default);
            Assert.Equal(12, queue.Retention);
            var id = item["handler_id"]!.GetValue<string>();
            var request = new JsonObject { ["handler_id"]=id, ["period"]="all" };
            var filter = request.DeepClone().AsObject();
            filter["title_contains"] = "no-match-qa";
            var narrowed = await service.Call("preview_event_backfill", filter, default);
            Assert.Equal(0, narrowed["matching"]!.GetValue<int>());
            Assert.Equal(1, narrowed["events"]!.GetValue<int>());
            Assert.Equal(1, narrowed["found"]!.GetValue<int>());
            var preview = await service.Call("preview_event_backfill", request, default);
            Assert.Equal(1, preview["events"]!.GetValue<int>());
            var runner = new BackfillRunner(root.FullName);
            Assert.Empty(runner.Runs());
            var consent = new JsonObject { ["preview_id"]=preview["preview_id"]!.DeepClone(), ["confirm"]=false };
            await Assert.ThrowsAsync<McpFailure>(() => service.Call("start_event_backfill", consent, default));
            await service.Call("update_event_action", new() { ["handler_id"]=id, ["url"]="https://example.invalid/new" }, default);
            consent["confirm"]=true;
            await Assert.ThrowsAsync<McpFailure>(() => service.Call("start_event_backfill", consent, default));
            Assert.Empty(runner.Runs());
            var fresh = await service.Call("preview_event_backfill", request, default);
            consent["preview_id"]=fresh["preview_id"]!.DeepClone();
            var result = await service.Call("start_event_backfill", consent, default);
            await Assert.ThrowsAsync<McpFailure>(() => service.Call("start_event_backfill", consent, default));
            var run = result["run_id"]!.GetValue<string>();
            Assert.Equal(Guid.Parse(run), Assert.Single(woken));
            var detail = await service.Call("get_event_backfill", new() { ["run_id"]=run }, default);
            Assert.Equal(1, detail["total"]!.GetValue<int>());
            foreach (var op in new[] { "pause","resume","cancel" })
                await service.Call("change_event_backfill", new() { ["run_id"]=run, ["operation"]=op, ["confirm"]=true }, default);
            Assert.True(Assert.Single(runner.Runs()).Cancelled);
        }
        finally { root.Delete(true); }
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
            foreach (var name in McpWorkspace.Scopes.Keys)
            {
                var denied = await Assert.ThrowsAsync<McpFailure>(() => service.Call(name, new(), default));
                Assert.Equal("permission_denied", denied.Code);
            }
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
